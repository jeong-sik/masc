// @vitest-environment jsdom
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

const repo = { owner: 'Team', repo: 'Demo' }
const base = 'https://github.com/team/demo'
const pull = base + '/pull/7'
const pr = { ...repo, pullNumber: 7 }
const issue = { ...repo, issue_number: 7 }
const author = { login: 'Jo', profile_url: 'https://github.com/Jo' }
const comment = { id: 1, html_url: pull + '#issuecomment-12', user: author, body: '**Ready**' }
const sha = 'a'.repeat(40)
const read = (tool: string, input: unknown, output: unknown) =>
  connectorResult('github_' + tool, { resultType: 'complete', content: [], structuredContent: output }, input)

describe('GitHub MCP method-specific results', () => {
  afterEach(cleanup)
  it('reads structured and compact issue details with the same identity', () => {
    const item = { number: 7, title: 'Guide', html_url: base + '/issues/7', body: '# Details' }
    const expected = { kind: 'list', items: [{ title: '#7 · Guide', href: item.html_url }] }
    expect(read('issue_read', { ...issue, method: 'get' }, item)).toMatchObject(expected)
    const wrapped = { method: 'get', issue: item }
    expect(connectorResult('github_issue_read', JSON.stringify(item) + '\nstructuredContent: ' + JSON.stringify(wrapped),
      { ...issue, method: 'get' })).toMatchObject(expected)
    expect(read('issue_read', { ...issue, method: 'get' }, { ...wrapped, method: 'get_comments' })).toBeNull()
    expect(read('issue_read', { ...issue, method: 'get' }, { ...wrapped, issue: { ...item, isError: true } })).toBeNull()
    expect(read('issue_read', { ...issue, method: 'get' }, { ...wrapped, ...item })).toBeNull()
    expect(read('list_issues', repo, { issues: [], totalCount: 12, pageInfo: { hasNextPage: true } })).toMatchObject({
      items: [], page: { total: 12, more: true },
    })
    expect(read('list_issues', repo, { issues: [item], items: [item] })).toBeNull()
    for (const [method, result] of [
      ['get_sub_issues', { sub_issues: [{ ...item, number: 2, html_url: base + '/issues/2' }] }],
      ['get_parent', { parent: { ...item, number: 3, html_url: base + '/issues/3', repository: 'Team/Demo' } }],
      ['get_labels', { labels: [{ name: 'docs' }] }], ['get_comments', { comments: [comment] }],
    ] as const) {
      expect(read('issue_read', { ...issue, method }, { method, ...result })).toMatchObject({ kind: 'list', items: [{}] })
    }
    expect(read('issue_read', { ...issue, method: 'get_parent' }, { parent: null })).toMatchObject({ items: [] })
  })

  it('keeps discussion context, replies, code locations and independent thread counts', () => {
    const result = read('pull_request_read', { ...pr, method: 'get_review_comments' }, {
      totalCount: 4, pageInfo: { hasNextPage: true }, review_threads: [{
        id: 't', is_resolved: false, comments: [
          { author: 'Jo', body: '**Question**', path: 'app.ts', line: 23, html_url: pull + '#discussion_r4' },
          { author: 'Kim', body: 'Done', path: 'app.ts', line: 23, html_url: pull + '#discussion_r5' },
        ], total_count: 2,
      }],
    })
    expect(result).toMatchObject({ kind: 'list', items: [{ title: '@Jo', metadata: { path: 'app.ts:23' } }] })
    const view = render(html`<${ConnectorOutput} result=${result}>Original<//>`)
    expect(view.getByText('현재 페이지 1건 · 전체 4건')).toBeTruthy()
    expect(view.getByText('Question').tagName).toBe('STRONG')
    expect(view.getByText('미해결')).toBeTruthy()
    fireEvent.click(view.getByText('답글 1개'))
    expect(view.getByRole('link', { name: '@Kim' }).getAttribute('href')).toBe(pull + '#discussion_r5')
    expect(view.getByText('Done')).toBeTruthy()
  })

  it('distinguishes every PR read even when an array could also resemble files', () => {
    const run = (method: string, result: unknown) => read('pull_request_read', { ...pr, method }, result)
    const list = (method: string, result: unknown, title: string) =>
      expect(run(method, result)).toMatchObject({ kind: 'list', items: [{ title }] })
    list('get', { number: 7, title: 'Demo', html_url: pull }, '#7 · Demo')
    list('get_comments', [comment], '@Jo')
    list('get_reviews', [{ ...comment, state: 'APPROVED' }], '@Jo')
    list('get_commits', [{ sha, message: 'Guide\n\nText' }], 'Guide')
    list('get_check_runs', { check_runs: [{ id: 6, name: 'Test', status: 'completed', conclusion: 'success' }] }, 'Test')
    list('get_status', { sha, state: 'success', statuses: [{ state: 'success', context: 'build' }] }, '커밋 상태')
    const files = [{ filename: 'x.ts', patch: '@@ -1 +1 @@\n-a\n+b' }]
    expect(run('get_files', files)).toMatchObject({ kind: 'changes' })
    expect(run('get_diff', { diff: files[0]!.patch })).toMatchObject({ kind: 'changes' })
    expect(run('get_reviews', files)).toBeNull()
    expect(run('get', files)).toBeNull()
    expect(run('get_files', { number: 7, title: 'Other' })).toBeNull()
    expect(run('get_diff', { number: 7, title: 'Other' })).toBeNull()
    expect(run('get_diff', files)).toBeNull()
    expect(run('get_files', { files, diff: 'not a patch' })).toBeNull()
    expect(run('get_diff', { files, diff: 'not a patch' })).toBeNull()
    expect(run('unregistered', files)).toBeNull()
  })

  it('preserves method page evidence and checks identities on every level', () => {
    const other = { repository_full_name: 'team/other' }
    const check = { id: 6, name: 'Test', status: 'completed', html_url: base + '/runs/6' }
    for (const check_runs of [[{ ...check, ...other }], [check]]) {
      expect(read('pull_request_read', { ...pr, method: 'get_check_runs' },
        { check_runs, ...(check_runs[0] === check ? other : {}) })).toMatchObject({ items: [{ href: null }] })
    }
    expect(read('issue_read', { ...issue, method: 'get' },
      { issue: { number: 7, title: 'Guide', html_url: base + '/issues/7' }, ...other }))
      .toMatchObject({ items: [{ href: null }] })
    const changed = [{ filename: 'one.ts' }]
    const request = { ...pr, method: 'get_files' }
    for (const page of [{ totalCount: 2 }, { pageInfo: { hasNextPage: true } }, { pageInfo: { hasPreviousPage: true } }]) {
      expect(read('pull_request_read', request, { files: changed, ...page })).toMatchObject({ incomplete: true })
    }
    const view = render(html`<${ConnectorOutput} result=${read('pull_request_read', request,
      { files: changed, totalCount: 2, pageInfo: { hasNextPage: true, endCursor: 'private' } })}>Original<//>`)
    expect(view.getByText('전체 2개')).toBeTruthy()
    expect(view.getByText('다음 페이지가 있습니다.')).toBeTruthy()
    expect(view.container.textContent).not.toContain('private')
    view.unmount()
    expect(read('pull_request_read', { ...request, page: 2 }, changed)).toMatchObject({ incomplete: true })
    expect(read('pull_request_read', { ...request, perPage: 1 }, changed)).toMatchObject({ incomplete: false })
    const files = read('pull_request_read', { ...request, page: 2 }, [])
    expect(files).toMatchObject({ items: [], page: { more: false, incomplete: false } })
    expect(render(html`<${ConnectorOutput} result=${files}>Original<//>`)
      .getByText('이 페이지에는 항목이 없습니다.')).toBeTruthy()
    for (const key of ['comments', 'sub_issues']) {
      expect(read('issue_read', { ...issue, method: 'get_' + key },
        { [key]: [], pageInfo: { hasNextPage: true }, totalCount: 5 }))
        .toMatchObject({ items: [], page: { more: true, total: 5 } })
    }
  })

  it('keeps the text but drops links when a parent page or review thread names another target', () => {
    const other = { repository_full_name: 'team/other' }
    const method = 'get_review_comments'
    const thread = { id: 't', is_resolved: false, comments: [comment, { ...comment, id: 2 }] }
    for (const page of [
      { ...other, review_threads: [thread] }, { pr_number: 9, review_threads: [thread] },
      { review_threads: [{ ...thread, ...other }] }, { review_threads: [{ ...thread, pr_number: 9 }] },
    ]) {
      expect(read('pull_request_read', { ...pr, method }, page)).toMatchObject({
        items: [{ title: '@Jo', href: null, replies: [{ href: null }] }],
      })
    }
    const item = { title: 'Test', number: 7, html_url: base + '/issues/7' }
    expect(read('list_issues', repo, { ...other, items: [item] })).toMatchObject({ items: [{ href: null }] })
  })

  it('uses the canonical slug for chart groups and validates each result against the selected repositories', () => {
    const selector = { repository_full_name: ['team/demo', 'team/show'] }
    const items = [pull, 'https://github.com/Team/Demo/pull/7/files', 'https://github.com/team/other/pull/7']
      .map(html_url => ({ number: 7, title: 'Demo', html_url }))
    expect(read('search_prs', selector, { items })).toMatchObject({ items: [
      { href: pull, metadata: { project: 'team/demo' } }, { href: items[1]!.html_url, metadata: { project: 'team/demo' } },
      { href: null },
    ] })
    const wrong = { repo_full_name: 'other/demo', pr_number: 7 }
    expect(read('fetch_pr_comments', wrong, { comments: [comment], display_url: pull })).toMatchObject({ items: [{ href: null }] })
    expect(read('fetch_pr_patch', wrong, { display_url: pull, patches: [{ filename: 'a.ts' }] })).toMatchObject({ href: undefined })
    expect(read('issue_read', JSON.stringify({ ...issue, method: 'get' }),
      { number: 7, title: 'Demo', html_url: 'https://github.com/team/other/issues/7' })).toMatchObject({ items: [{ href: null }] })
  })

  it('interprets Actions list and get method fields while retaining the inner total', () => {
    const run = { id: 8, name: 'CI', status: 'completed', conclusion: 'failure', html_url: base + '/actions/runs/8' }
    const job = { ...run, run_id: 8, id: 77, html_url: run.html_url + '/job/77' }
    const method = 'list_workflow_jobs'
    const response = { method, workflow_jobs: { total_count: 2, jobs: [job] } }
    expect(read('actions_list', { ...repo, method, resource_id: '8' }, response)).toMatchObject({
      kind: 'list', page: { total: 2, more: false }, items: [{ href: job.html_url }],
    })
    expect(read('actions_list', { ...repo, method, resource_id: '9' }, response)).toMatchObject({ items: [{ href: null }] })
    const other = { repository_full_name: 'team/other' }
    expect(read('actions_list', { ...repo, method }, { ...response, ...other })).toMatchObject({ items: [{ href: null }] })
    expect(read('actions_list', { ...repo, method }, { method, workflow_jobs: { ...other, jobs: [job] } }))
      .toMatchObject({ items: [{ href: null }] })
    expect(read('actions_get', { ...repo, method: 'get_workflow_run' }, { workflow_run: run, ...other }))
      .toMatchObject({ items: [{ title: 'CI', href: null }] })
    expect(read('actions_list', { method: 'list_workflow_runs' }, response)).toBeNull()
    expect(read('actions_list', { method: 'list_workflow_runs' }, { workflow_runs: { workflow_runs: [run] } }))
      .toMatchObject({ items: [{ title: 'CI', href: run.html_url }] })
    expect(read('actions_get', { method: 'get_workflow_run', resource_id: '8' }, { workflow_run: run }))
      .toMatchObject({ items: [{ title: 'CI', href: run.html_url }] })
  })
})
