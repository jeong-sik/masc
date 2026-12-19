import { cleanup, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

function show(name: string, response: unknown) {
  const result = connectorResult(name, JSON.stringify(response))
  if (!result) throw new Error('No view for ' + name)
  return render(html`<${ConnectorOutput} result=${result}><pre>원문</pre><//>`)
}

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
})

const hit = {
  content: { id: '501', type: 'page', title: 'Spring schedule', _links: { webui: '/spaces/D/pages/501' } },
  resultGlobalContainer: { title: 'Studio' },
  lastModified: '2026-05-22T09:15:00Z', excerpt: 'Review @@@hl@@@cut@@@endhl@@@ B', url: '/wiki/spaces/D/pages/501',
}
const jira = {
  id: '2', key: 'CAST-2', webUrl: 'https://studio.atlassian.net/browse/CAST-2',
  fields: { summary: 'Render', priority: { name: 'High' }, issuetype: { name: 'Task' },
    project: { name: 'Studio' }, status: { name: 'Review' }, assignee: { displayName: 'Jin' } },
}
const slack = [
  '# Search Results for: review', '', '## Messages (1 result)', '### Result 1 of 1',
  'Channel: #release (ID: C1)', 'From: Mira <example@example.org> (ID: U1) ',
  'Time: 2026-03-01 00:00:00 UTC', 'Message_ts: 1772323200.000000',
  'Permalink: [Open](https://studio.slack.com/archives/C1/p1772323200000000)',
  'Text: ', '> First line', '>', '> Second line', '', '---', '',
].join('\n')

describe('Provider response shapes', () => {
  it('keeps Confluence site-relative links, space, date, text and continuation on a data page', () => {
    const view = show('atlassian_searchConfluence', { data: { results: [hit],
      _links: { base: 'https://studio.atlassian.net/wiki', next: '/wiki/next?cursor=PRIVATE' } } })
    const region = within(view.getByRole('region'))
    expect(region.getByRole('link', { name: hit.content.title }).getAttribute('href'))
      .toBe('https://studio.atlassian.net/wiki/spaces/D/pages/501')
    for (const value of ['Studio', '2026-05-22', 'Review cut B', '다음 페이지가 있습니다.']) {
      expect(region.getByText(value)).toBeTruthy()
    }
    expect(view.container.textContent).not.toContain('PRIVATE')
  })

  it('uses the actual summary and last editor without building a tenant link from an ID', () => {
    const view = show('atlassian_getConfluenceContent', { data: {
      id: '2', title: 'Session', detail: 'summary', summary: { excerpt: 'Scene changes', wordCount: 90 },
      metadata: { version: { number: 6, author: { displayName: 'Hana' }, createdAt: '2026-03-01T00:50:01Z' } },
      snapshotToken: 'not-part-of-the-card',
    } })
    for (const value of ['Hana', 'Scene changes', '2026-03-01']) expect(view.getByText(value)).toBeTruthy()
    expect(view.queryByRole('link')).toBeNull()
    expect(view.container.textContent).not.toContain('not-part-of-the-card')
  })

  it('reads compact Jira text and structured nodes with the issue web URL and page info', () => {
    const tree = show('atlassian_searchJiraIssuesUsingJql', { structuredContent: {
      issues: { nodes: [jira], pageInfo: { hasNextPage: true, endCursor: 'internal' } },
    } })
    expect(tree.getByRole('link', { name: 'CAST-2 · Render' }).getAttribute('href')).toBe(jira.webUrl)
    expect(tree.getByText('High')).toBeTruthy()
    expect(tree.getByText('다음 페이지가 있습니다.')).toBeTruthy()
    tree.unmount()
    const compact = show('atlassian_searchJiraIssuesUsingJql', { data: {
      issues: [{ key: jira.key, fields: jira.fields }], isLast: true,
    } })
    expect(compact.getByText('CAST-2 · Render')).toBeTruthy()
    expect(compact.queryByRole('link')).toBeNull()
    expect(compact.queryByText('다음 페이지가 있습니다.')).toBeNull()
  })

  it('shows a Jira search that asked only for status and due date as issue cards', () => {
    // A daily digest asks `fields: ["status", "duedate"]`: each row has no summary.
    const view = show('atlassian_searchJiraIssuesUsingJql', { data: {
      isLast: true, appliedContentFormat: 'markdown', issues: [
        { id: '7', key: 'CAST-7', fields: { status: { name: 'Review', statusCategory: { name: 'In Progress' } }, duedate: '2026-12-24' } },
        { id: '8', key: 'CAST-8', fields: { status: { name: 'Done', statusCategory: { name: 'Done' } } } },
      ],
    } })
    expect(view.getByText('CAST-7')).toBeTruthy()
    expect(view.getByText('CAST-8')).toBeTruthy()
    expect(view.getByText('Review')).toBeTruthy()
    expect(view.getByText('기한 2026-12-24')).toBeTruthy()
    expect(connectorResult('atlassian_getJiraIssue', JSON.stringify({ key: 'CAST-9' }))).toBeNull()
  })

  it('lists the keys a Jira search asked for alone', () => {
    // A poll asks `fields: ["key"]`: Jira answers each issue with its id and key only.
    const answer = JSON.stringify({ data: { isLast: true, issues: [{ id: '7', key: 'CAST-7' }, { id: '8', key: 'CAST-8' }] } })
    const keys = connectorResult('atlassian_searchJiraIssuesUsingJql', answer, { cloudId: 'c', jql: 'project = CAST', fields: ['key'] })
    expect(keys).toMatchObject({ kind: 'list', items: [{ kind: 'issue', title: 'CAST-7' }, { kind: 'issue', title: 'CAST-8' }] })
    // Without that request a bare key is not read as an issue.
    for (const input of [{ cloudId: 'c', jql: 'x' }, { cloudId: 'c', jql: 'x', fields: ['status'] }, undefined])
      expect(connectorResult('atlassian_searchJiraIssuesUsingJql', answer, input)).toBeNull()
    const keyOnly = { cloudId: 'c', jql: 'x', fields: ['key'] }
    // An issue that still carries fields is read as before; a key that is not an issue key is not an issue.
    expect(connectorResult('atlassian_searchJiraIssuesUsingJql',
      JSON.stringify({ data: { isLast: true, issues: [{ id: '7', key: 'CAST-7', fields: {} }] } }), keyOnly))
      .toMatchObject({ items: [{ title: 'CAST-7' }] })
    expect(connectorResult('atlassian_searchJiraIssuesUsingJql',
      JSON.stringify({ data: { isLast: true, issues: [{ id: '7', key: 'not an issue' }] } }), keyOnly)).toBeNull()
  })

  it('keeps GitHub search and PR details including merged state and change counts', () => {
    const basic = { issue_number: 34, title: 'Keep the take', display_url: 'https://github.com/org/app/pull/34' }
    const results = show('github_search_pull_requests', { issues: [basic] })
    expect(results.getByRole('link', { name: '#34 · Keep the take' }).getAttribute('href')).toBe(basic.display_url)
    results.unmount()
    const single = show('github_pull_request_read', {
      ...basic, number: 34, state: 'closed', merged: true, additions: 0, deletions: 53,
      head: { ref: 'session' }, base: { ref: 'main' },
    })
    expect(single.container.textContent).toContain('merged')
    expect(single.container.textContent).toContain('session')
    expect(single.container.textContent).toContain('main')
    expect(single.container.textContent).toContain('+0')
    expect(single.container.textContent).toContain('−53')
  })

  it('keeps Slack search message bodies and avoids carrying the sender email or pagination cursor', () => {
    const view = show('slack_slack_search_public', { results: slack, pagination_info: 'opaque-123' })
    const body = view.getByRole('region')
    expect(within(body).getByRole('link', { name: 'Mira' }).getAttribute('href')).toContain('/archives/C1/')
    expect(body.textContent).toContain('First line\n\nSecond line')
    expect(body.textContent).toContain('#release')
    expect(body.textContent).not.toContain('example@example.org')
    expect(body.textContent).not.toContain('opaque-123')
  })

  it.each(['<someone@example.org>', 'someone@example.org', '<@U123>'])('leaves an absent sender unnamed in %s', from => {
    const results = slack.replace('Mira <example@example.org>', from)
    const view = show('slack_slack_search_public', { results })
    expect(view.getByRole('link', { name: '메시지' })).toBeTruthy()
    expect(view.getByRole('region').textContent).not.toContain(from)
  })

  it.each([
    ['https://studio.atlassian.net/wiki', 'https://other.atlassian.net/wiki', '/pages/501'],
    ['https://studio.atlassian.net//', undefined, '/'],
  ])('keeps a document readable when its link base conflicts or is malformed', (base, inner, webui) => {
    const view = show('atlassian_searchConfluence', { results: [{
      ...hit, content: { ...hit.content, _links: { base: inner, webui } },
    }], _links: { base } })
    expect(view.getByText(hit.content.title)).toBeTruthy()
    expect(view.queryByRole('link')).toBeNull()
  })

  it('uses a verified absolute URL when a Confluence page lacks a site base', () => {
    const webUrl = 'https://studio.atlassian.net/wiki/pages/2'
    const view = show('atlassian_searchConfluence', { data: { results: [
      { title: 'Session', webUrl },
      { ...hit, content: { ...hit.content, id: '2', _links: { webui: '/pages/2' } }, url: webUrl },
    ] } })
    expect(view.getAllByRole('link').map(link => link.getAttribute('href'))).toEqual([webUrl, webUrl])
  })

  it('distinguishes merged and closed pull requests in GitHub issue results', () => {
    const row = { title: 'Song', state: 'closed' }
    const view = show('github_search_issues', { items: [
      { ...row, number: 3, pull_request: { merged_at: '2026-01-03T09:00:00Z' } },
      { ...row, number: 4, pull_request: { merged_at: null } },
    ] })
    expect(view.getByText('merged')).toBeTruthy()
    expect(view.getByText('closed')).toBeTruthy()
  })

  it('does not treat a summary, error, ambiguous data or invalid scope as cards', () => {
    for (const input of [{ isError: true, data: { results: [hit] } }, { data: { ok: false, results: [hit] } },
      { results: [], data: { results: [hit] } }]) {
      expect(connectorResult('atlassian_searchConfluence', JSON.stringify(input))).toBeNull()
    }
    expect(connectorResult('atlassian_searchJiraIssuesUsingJql',
      JSON.stringify({ issues: { nodes: [jira], error: 'incomplete' } }))).toBeNull()
    expect(connectorResult('slack_slack_search_public', JSON.stringify({ results: slack + 'unparsed result' }))).toBeNull()
    expect(connectorResult('atlassian_searchConfluence', JSON.stringify({
      data: [{ id: '2', title: 'Other', url: 'https://other.atlassian.net/wiki/pages/2' }],
      _links: { base: 'https://studio.atlassian.net/wiki' },
    }))).toBeNull()
    expect(connectorResult('other_search', JSON.stringify({ data: { results: [hit] } }))).toBeNull()
    const view = show('atlassian_searchConfluence', { data: { results: [hit], _links: { base: 'https://fake.example.org/wiki' } } })
    expect(view.queryByRole('link')).toBeNull()
    view.unmount()
    const injected = show('atlassian_searchConfluence', { results: [{
      ...hit, content: { ...hit.content, _links: { webui: 'https://other.atlassian.net/wiki/1' } },
    }], _links: { base: 'https://studio.atlassian.net/wiki' } })
    expect(injected.queryByRole('link')).toBeNull()
  })
})
