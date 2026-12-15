// @vitest-environment jsdom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

function show(tool: string, structuredContent: unknown, input?: unknown) {
  const result = connectorResult('github_' + tool, JSON.stringify({ structuredContent }), input)
  if (!result) throw new Error('Missing GitHub result')
  return render(html`<${ConnectorOutput} result=${result}><pre>Original</pre><//>`)
}

const pr = { number: 7, title: 'Update' }
const pull = 'https://github.com/team/guide/pull/7'
const issue = 'https://github.com/team/guide/issues/7'
const api = 'https://api.github.com/repos/team/guide'

describe('Recorded GitHub results', () => {
  afterEach(cleanup)

  it.each(['author', 'reviewer', 'assignee'])('groups each %s by login while retaining names in cards and tables', field => {
    const rows = ['ji-a', 'ji-b', 'ji-a'].map((login, i) => {
      const person = { login, name: i === 2 ? 'Ji Kim' : 'Ji Park' }
      const role = field === 'author' ? { user: person }
        : field === 'reviewer' ? { requested_reviewers: [person] } : { assignees: [person] }
      return { ...role, number: i + 1, title: 'Change ' + (i + 1) }
    })
    const view = show('list_pull_requests', rows)
    expect(view.getAllByText('Ji Park')).toHaveLength(2)
    expect(view.getByText('@ji-b')).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    expect(view.getByRole('button', { name: '“ji-b” 1건 표로 보기' })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: '“ji-a” 2건 표로 보기' }))
    const table = within(view.getByRole('table'))
    expect(table.getByText('Ji Park')).toBeTruthy()
    expect(table.getByText('Ji Kim')).toBeTruthy()
    expect(table.getAllByText('@ji-a')).toHaveLength(2)
    expect(table.queryByText('#2 · Change 2')).toBeNull()
  })

  it('shows compact login lists and only links the recorded profile matching the author', () => {
    const actor = { login: 'alex', profile_url: 'https://github.com/Alex' }
    const view = show('pull_request_read', { ...pr, user: actor, assignees: ['Jo'],
      requested_reviewers: ['Kim', { login: 'Lee' }, '[REDACTED]'] }, { method: 'get' })
    expect(view.getByRole('link', { name: 'alex' }).getAttribute('href')).toBe(actor.profile_url)
    for (const name of ['Jo', 'Kim', 'Lee']) expect(view.getByText(name)).toBeTruthy()
    expect(view.queryByText('[REDACTED]')).toBeNull()
    view.unmount()
    const conflict = show('get_pr_info', { ...pr, user: { ...actor, login: 'Mina' } })
    expect(conflict.getByText('Mina')).toBeTruthy()
    expect(conflict.queryByRole('link')).toBeNull()
  })

  it('checks alternate project names on files, including conflicting aliases', () => {
    const file = { encoding: 'utf-8', content: '# Opening', display_title: 'guide.md',
      display_url: 'https://github.com/team/show/blob/main/guide.md' }
    const input = { repository_full_name: 'Team/Show', repo_full_name: 'team/other' }
    expect(connectorResult('github_fetch_file', file, input)).toMatchObject({ kind: 'document', href: null })
    expect(connectorResult('github_fetch_file', file, { repo_full_name: 'TEAM/Show' }))
      .toMatchObject({ kind: 'document', href: file.display_url })
  })

  it('uses the outer browser link for an API-only PR and keeps its project', () => {
    const view = show('fetch_pr', {
      pull_request: { ...pr, url: api + '/pulls/7' }, display_url: pull,
    }, JSON.stringify({ repo_full_name: 'Team/Guide', pr_number: 7 }))
    expect(view.getByRole('link', { name: '#7 · Update' }).getAttribute('href')).toBe(pull)
    expect(view.getByText('team/guide')).toBeTruthy()
  })

  it('opens the recorded HTML relation and keeps zero counts and branches available in details', () => {
    const view = show('get_pr_info', {
      ...pr, url: api + '/pulls/7', _links: { html: { href: pull } },
      merged: true, state: 'closed', additions: 0, deletions: 3, changed_files: 1,
      head: { ref: 'fix/labels' }, base: { ref: 'main' }, requested_reviewers: [{ login: 'Mina' }],
    }, { owner: 'team', repo: 'guide', pull_number: 7 })
    const link = view.getByRole('link', { name: '#7 · Update' })
    expect(link.getAttribute('href')).toBe(pull)
    expect(link.getAttribute('target')).toBe('_blank')
    fireEvent.click(view.getByRole('button', { name: '#7 · Update 세부 정보' }))
    for (const field of ['merged', '+0', '−3', 'fix/labels', 'main', 'Mina']) expect(view.getByText(field)).toBeTruthy()
  })

  it.each(['search_issues', 'search_prs'])('follows a nested PR link from %s only when the identities agree', tool => {
    const issueRow = { ...pr, url: api + '/issues/7', html_url: issue, pull_request: { html_url: pull, url: api + '/pulls/7' } }
    const view = show(tool, { items: [issueRow] })
    expect(view.getByRole('link', { name: '#7 · Update' }).getAttribute('href')).toBe(pull)
    view.unmount()
    const conflict = show(tool, { items: [{ ...issueRow, repository_url: 'https://github.com/team/other' }] })
    expect(conflict.queryByRole('link')).toBeNull()
  })

  it('checks issue coordinates on both the wrapper and row without treating the nested PR as an issue', () => {
    const url = api + '/issues/7'
    const result = (outer: string, nested: string) => connectorResult('github_fetch_issue', {
      url: outer, issue: { ...pr, url, html_url: pull, pull_request: { html_url: pull, url: nested } },
    })
    const nested = api + '/pulls/7'
    expect(result(url, nested)).toMatchObject({ items: [{ href: pull }] })
    expect(result(url, url)).toMatchObject({ items: [{ href: null }] })
    expect(result(api + '/issues/8', nested)).toMatchObject({ items: [{ href: null }] })
    expect(result(url + '/files', nested)).toMatchObject({ items: [{ href: null }] })
  })

  it('uses a recorded PR files link only when its REST coordinates agree', () => {
    const result = (url: string, display_url?: string) => connectorResult('github_pull_request_read',
      { display_url, url, files: [{ filename: 'guide.md' }] }, { method: 'get_files', pull_number: 7 })
    const browser = pull + '/files'
    const files = api + '/pulls/7/files'
    expect(result(files, browser)).toMatchObject({ kind: 'changes', href: browser })
    expect(result(files)).toMatchObject({ kind: 'changes', href: undefined })
    for (const url of [api + '/pulls/8/files', api + '/issues/7/files', files.replace('/guide/', '/other/')]) {
      expect(result(url, browser)).toMatchObject({ kind: 'changes', href: undefined })
    }
  })

  it.each([
    { number: 8 },
    { base: { repo: { full_name: 'team/other' } } },
    { url: api + '/pulls/8' },
    { html_url: issue },
    { _links: { html: { href: 'https://github.com/team/other/pull/7' } } },
  ])('keeps the title without a link for a conflicting nested PR %j', fields => {
    const view = show('search_issues', { items: [{
      ...pr, url: api + '/issues/7', pull_request: { html_url: pull, ...fields },
    }] })
    expect(view.getByText('#7 · Update')).toBeTruthy()
    expect(view.queryByRole('link')).toBeNull()
  })

  it('requires the recorded pull relation to identify the same review target as the HTML relation', () => {
    const href = pull + '#discussion_r42'
    const comment = { body: 'Review', url: api + '/pulls/comments/42', _links: { html: { href } } }
    const pullApi = api + '/pulls/7'
    const view = show('fetch_pr_comments', { comments: [
      { ...comment, pull_request_url: pullApi },
      { ...comment, pull_request_url: api + '/pulls/8' },
      { ...comment, _links: { ...comment._links, pull_request: { href: api + '/pulls/8' } } },
      { ...comment, pull_request_url: pullApi.replace('/guide/', '/other/') },
    ] })
    fireEvent.click(view.getByRole('button', { name: '나머지 1건 보기' }))
    expect(view.getAllByText('Review')).toHaveLength(4)
    expect(view.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual([href])
  })

  it('keeps an issue comment on a PR but ignores one recorded for a different issue', () => {
    const href = pull + '#issuecomment-61'
    const comment = { body: 'Question', url: api + '/issues/comments/61', _links: { html: { href } } }
    const comments = [{ ...comment, issue_url: api + '/issues/7' }, { ...comment, issue_url: api + '/issues/8' }]
    expect(connectorResult('github_fetch_pr_comments', { comments })).toMatchObject({ items: [{ href }, { href: null }] })
  })

  it('keeps the recorded files tab when an API response also names the PR page', () => {
    const files = pull + '/files'
    const result = connectorResult('github_pull_request_read',
      { display_url: files, html_url: pull, url: api + '/pulls/7/files', files: [{ filename: 'guide.md' }] },
      { method: 'get_files', pull_number: 7 })
    expect(result).toMatchObject({ kind: 'changes', href: files })
    const patch = { display_url: files, html_url: pull, files: [{ filename: 'guide.md' }], pr_number: 7 }
    expect(connectorResult('github_get_pr_info', patch)).toMatchObject({ kind: 'changes', href: files })
    expect(connectorResult('github_get_pr_info', { ...patch, display_url: pull, html_url: files }))
      .toMatchObject({ kind: 'changes', href: files })
  })

  it('checks pull_number and discussion kind before linking a comment', () => {
    const href = pull + '#issuecomment-23'
    const view = show('fetch_pr_comments', { comments: [
      { body: 'Here', html_url: href },
      { body: 'Other PR', html_url: 'https://github.com/team/guide/pull/8#issuecomment-24' },
      { body: 'Other kind', html_url: issue + '#issuecomment-25' },
    ] }, JSON.stringify({ pull_number: '7' }))
    expect(view.getByText('Other PR')).toBeTruthy()
    expect(view.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual([href])
  })

  it('keeps a recorded comment relation but never builds a browser URL from API coordinates', () => {
    const href = pull + '#discussion_r42'
    const comment = { url: api + '/pulls/comments/42', _links: { html: { href } } }
    const view = show('fetch_pr_comments', { comments: [
      { body: 'Recorded', ...comment },
      { body: 'Conflict', ...comment, html_url: 'https://github.com/team/other/pull/7#discussion_r42' },
      { body: 'Wrong thread', ...comment, url: api + '/pulls/8' },
      { body: 'Wrong project', ...comment, url: 'https://api.github.com/repos/team/other/pulls/comments/42' },
      { body: 'API only', url: api + '/pulls/7/comments' },
    ] }, { pull_number: 7 })
    expect(view.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual([href])
  })

  it('does not link a comment to a different anchor on the same pull request', () => {
    const href = pull + '#discussion_r42'
    const view = show('fetch_pr_comments', { comments: [
      { body: 'Conflicting anchors', url: href, _links: { html: { href: pull + '#discussion_r43' } } },
      { body: 'Matching anchors', url: href, _links: { html: { href } } },
      { body: 'Thread and comment', url: pull + '#discussion_r45', html_url: pull },
    ] }, { pull_number: 7 })
    expect(view.getByText('Conflicting anchors')).toBeTruthy()
    expect(view.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual([href, pull + '#discussion_r45'])
  })

  it('keeps browser anchors on the recorded comment or review of the same PR', () => {
    const entry = (path: string, anchor: string) => ({
      body: 'Review', url: api + path, _links: { html: { href: pull + anchor } },
    })
    const comments = [
      entry('/pulls/comments/42', '#discussion_r43'),
      entry('/pulls/8/reviews/42', '#pullrequestreview-42'),
      entry('/pulls/7/reviews/42', '#pullrequestreview-43'),
      entry('/pulls/7/reviews/42', '#pullrequestreview-42'),
      entry('/issues/comments/42', '#issuecomment-42'),
    ]
    expect(connectorResult('github_fetch_pr_comments', { comments })).toMatchObject({ items: [
      { href: null }, { href: null }, { href: null },
      { href: pull + '#pullrequestreview-42' }, { href: pull + '#issuecomment-42' },
    ] })
  })

  it('does not substitute a commit or comparison for the requested PR changes', () => {
    const changes = (display_url: string, input?: unknown) => connectorResult('github_fetch_pr_patch',
      { display_url, patches: [{ filename: 'guide.md' }] }, input)
    expect(changes(pull, { pull_number: 7 })).toMatchObject({ kind: 'changes', href: pull })
    expect(changes(pull, { pull_number: 8 })).toMatchObject({ kind: 'changes', href: undefined })
    for (const [tool, href] of [
      ['github_compare_commits', 'https://github.com/team/guide/compare/main...next'],
      ['github_get_commit', 'https://github.com/team/guide/commit/abc1234'],
    ] as const) {
      expect(changes(href, { pull_number: 7 })).toMatchObject({ kind: 'changes', href: undefined })
      expect(connectorResult(tool, { display_url: href, files: [{ filename: 'guide.md' }] }))
        .toMatchObject({ kind: 'changes', href })
    }
  })

  it('groups the same reviewer set even if the API reverses the order', () => {
    const a = { login: 'ji-a', name: 'Ji Park' }
    const b = { login: 'ji-b', name: 'Ji Park' }
    const view = show('list_pull_requests', [
      { ...pr, requested_reviewers: [a, b] }, { ...pr, number: 8, requested_reviewers: [b, a] },
    ])
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    expect(view.getByRole('button', { name: '“ji-a, ji-b” 2건 표로 보기' })).toBeTruthy()
  })

  it('uses the outer display URL for an issue without a nested link', () => {
    const view = show('fetch_issue', {
      issue: { issue_number: 7, title: 'Question' }, display_url: issue, url: api + '/issues/7',
    }, { repository_url: api, issue_number: 7 })
    expect(view.getByRole('link', { name: '#7 · Question' }).getAttribute('href')).toBe(issue)
  })

  it('preserves an issue that identifies a PR and a canonical link with a fragment', () => {
    const url = pull + '#issuecomment-123'
    const view = show('fetch_issue', {
      issue: { ...pr, pull_request: {}, repository_url: api, url: api + '/issues/7' }, display_url: '', url,
    }, { repository_url: 'https://github.com/team/guide/tree/main', issue_number: 7 })
    expect(view.getByRole('link', { name: '#7 · Update' }).getAttribute('href')).toBe(url)
  })

  it.each([
    [pull + '0', {}, {}],
    [pull, {}, { pr_number: 8 }],
    [pull, {}, { pull_number: 8 }],
    [pull, { _links: { html: { href: pull + '0' } } }, {}],
    [pull, {}, { repo_full_name: 'team/other' }],
    [pull, { url: api + '/pulls/8' }, {}],
    [pull, { url: 'https://api.github.com/repos/team/other/pulls/7' }, {}],
    [pull, { html_url: pull + '0' }, {}],
    [pull, { base: { repo: { full_name: 'elsewhere/guide' } } }, {}],
    [api + '/pulls/7', {}, {}],
    [issue, {}, {}],
    ['https://github.com/repos/team/guide/pull/7', {}, {}],
  ] as const)('keeps an unverified PR title readable for %s', (display_url, fields, input) => {
    const view = show('fetch_pr', { pull_request: { ...pr, ...fields }, display_url }, input)
    expect(view.getByText('#7 · Update')).toBeTruthy()
    expect(view.queryByRole('link')).toBeNull()
  })

  it('rejects a browser link belonging to another issue repository', () => {
    const view = show('fetch_issue', { issue: pr, display_url: issue }, { repository_full_name: 'team/other' })
    expect(view.queryByRole('link')).toBeNull()
  })
})
