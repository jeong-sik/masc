import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import type { KeeperToolCallEntry } from './types'

const base = 'https://demo.atlassian.net/wiki'
const page = {
  id: '27', title: 'Recording notes',
  space: { name: 'Studio' },
  version: { by: { displayName: 'Hana' }, when: '2026-04-03T12:00:00Z' },
  _links: { webui: '/spaces/TEST/pages/27' },
}
const search = {
  results: [{ content: page, excerpt: 'The @@@hl@@@recording@@@endhl@@@ is ready.' }],
  _links: { base },
}

function inspect(tool: string, output: unknown, overrides: Partial<KeeperToolCallEntry> = {}) {
  const entry: KeeperToolCallEntry = {
    keeper: 'studio', ts: 1, record_kind: 'tool_call', tool, duration_ms: 20,
    wire_outcome: 'ok', disposition: 'completed', input: {}, output, ...overrides,
  }
  return render(html`<${KeeperToolCallInspector} keeperName="studio" ownership=${{ kind: 'operator' }} entry=${entry} />`)
}

describe('Connected service results in tool details', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession()
  })
  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it('uses the public structured projection with the original result still accessible', () => {
    const text = 'One match\nstructuredContent: ' + JSON.stringify(search)
    const view = inspect('atlassian_searchConfluenceUsingCql', text)
    const cards = within(view.getByRole('region', { name: 'Atlassian Confluence 검색' }))
    const link = cards.getByRole('link', { name: page.title })
    expect(link.getAttribute('href')).toBe(base + page._links.webui)
    expect(link.getAttribute('rel')).toContain('noreferrer')
    expect(cards.getByText('Hana')).toBeTruthy()
    expect(cards.getByText('Studio')).toBeTruthy()
    expect(cards.getByText('2026-04-03')).toBeTruthy()
    expect(cards.getByText('The recording is ready.')).toBeTruthy()
    fireEvent.click(view.getByText('결과 원문'))
    expect(view.getByTestId('tool-call-inspector-output').textContent).toContain('One match')
  })

  it('groups all pages and keeps later results available without another request', () => {
    const results = Array.from({ length: 5 }, (_, i) => ({
      title: 'Track ' + i, url: base + '/pages/' + i, excerpt: 'Notes ' + i,
    }))
    const fetch = vi.fn()
    vi.stubGlobal('fetch', fetch)
    const view = inspect('atlassian_searchConfluence', { results })
    const cards = within(view.getByRole('region', { name: 'Atlassian Confluence 검색' }))
    fireEvent.click(cards.getByText(/나머지/))
    expect(cards.getByRole('link', { name: 'Track 4' }).getAttribute('href')).toBe(base + '/pages/4')
    expect(fetch).not.toHaveBeenCalled()
  })

  it('reads a single deduplicated structured block surrounded by other public text', () => {
    const text = 'Found 1 item\n' + JSON.stringify(search, null, 2) + '\nEnd of results'
    const view = inspect('atlassian_searchConfluence', text)
    expect(view.getByRole('link', { name: page.title }).getAttribute('href')).toBe(base + page._links.webui)
  })

  it('keeps an unencodable work item key as text', () => {
    const view = inspect('atlassian_getJiraIssue', {
      key: '\ud800', self: 'https://demo.atlassian.net/rest/api/3/issue/42', fields: { summary: 'Unlinked' },
    })
    const cards = within(view.getByRole('region', { name: 'Atlassian Jira 이슈' }))
    expect(cards.getByText(/Unlinked/)).toBeTruthy()
    expect(cards.queryByRole('link')).toBeNull()
  })

  it('shows the status and owner of a Jira work item', () => {
    const issue = { key: 'DEMO-1', self: 'https://demo.atlassian.net/rest/api/3/issue/42',
      fields: { summary: 'Review mix', status: { name: 'Open' }, assignee: { displayName: 'Alex' } } }
    const view = inspect('atlassian_searchJiraIssuesUsingJql', { issues: [issue] })
    const cards = within(view.getByRole('region', { name: 'Atlassian Jira 검색' }))
    expect(cards.getByRole('link', { name: 'DEMO-1 · Review mix' }).getAttribute('href'))
      .toBe('https://demo.atlassian.net/browse/DEMO-1')
    expect(cards.getByText('Open')).toBeTruthy()
    expect(cards.getByText('Alex')).toBeTruthy()
  })

  it('displays GitHub pull requests and Drive files using their own fields', () => {
    const pulls = inspect('github_list_pull_requests', [{
      title: 'Track filters', number: 16, user: { login: 'demo' }, html_url: 'https://github.com/demo/repo/pull/16',
    }])
    expect(pulls.getByRole('link', { name: '#16 · Track filters' }).getAttribute('href'))
      .toBe('https://github.com/demo/repo/pull/16')
    pulls.unmount()
    const drive = inspect('googledrive_search_files', { structuredContent: {
      files: [{ id: 'abc', name: 'Mix.wav', owners: [{ displayName: 'Mina' }], webViewLink: 'https://drive.google.com/open?id=abc' }],
    } })
    const cards = within(drive.getByRole('region', { name: 'Google Drive 파일 검색' }))
    expect(cards.getByRole('link', { name: 'Mix.wav' }).getAttribute('href')).toBe('https://drive.google.com/open?id=abc')
    expect(cards.getByText('Mina')).toBeTruthy()
  })

  it('uses only service links and never renders remote markup or images', () => {
    const results = ['javascript:alert(1)', 'https://demo.atlassian.net.example.org/', 'https://me:pass@demo.atlassian.net/']
      .map((url, i) => ({ url, title: 'Page ' + i, excerpt: '<img src="https://example.org/image">' }))
    const view = inspect('atlassian_searchConfluence', { results })
    const cards = view.getByRole('region', { name: 'Atlassian Confluence 검색' })
    expect(cards.querySelector('img,a')).toBeNull()
    expect(cards.textContent).toContain('<img')
  })

  it('keeps malformed, unknown, truncated, and failed responses in the original viewer', () => {
    const tool = 'atlassian_searchConfluence'
    for (const view of [
      inspect('third_party_' + tool, search),
      inspect(tool, { results: [search.results[0], null] }),
      inspect(tool, { isError: true, structuredContent: search }),
      inspect(tool, { error: 'unavailable', structuredContent: { results: [] } }),
      inspect(tool, { results: [], errors: [{ message: 'unavailable' }] }),
      inspect(tool, [search, search].map(item => JSON.stringify(item)).join('\n')),
      inspect(tool, JSON.stringify(search) + '\n{"results":'),
      inspect(tool, search, { truncated_to: 100 }),
      inspect(tool, search, { disposition: 'failed' }),
      inspect(tool, search, { disposition: 'deferred' }),
    ]) {
      expect(view.container.querySelector('.connector-results')).toBeNull()
      expect(view.container.querySelector('[data-testid="tool-call-inspector-output"]')).toBeTruthy()
    }
  })

  it('does not infer a search hit until the last page arrives', async () => {
    const body = JSON.stringify(search)
    const source = 'a'.repeat(64)
    const first = body.slice(0, 8)
    vi.stubGlobal('fetch', async (request: RequestInfo | URL) => {
      const next = new URL(String(request), 'http://localhost').searchParams.has('offset')
      return Response.json({
        keeper: 'studio', execution_id: 'result-a', state: 'page', source_id: source, is_error: false,
        recorded_bytes: body.length, page: { ok: true, offset: next ? first.length : 0,
          next_offset: next ? body.length : first.length, total_bytes: body.length,
          eof: next, content: next ? body.slice(first.length) : first, encoding: 'utf-8' },
      })
    })
    const view = inspect('atlassian_searchConfluenceUsingCql', search, { execution_id: 'result-a' })
    const more = await view.findByRole('button', { name: /더 불러오기/ })
    expect(view.queryByRole('link')).toBeNull()
    fireEvent.click(more)
    await view.findByRole('link', { name: page.title })
  })
})
