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
