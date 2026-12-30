import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ConnectorTimeline } from './connector-timeline'
import { connectorCalls, type TimelineCall, type TimelineSource } from './connector-timeline-model'
import { timelinePageReader } from './connector-timeline-read'
import { useTimelinePreferences } from './connector-timeline-preferences'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import { viewportWidth } from '../../shell/shell-state'

function openRow(output: unknown, execution = 'first', tool = 'github_get_pr_info') {
  const entry = {
    record_kind: 'tool_call', keeper: 'demo', tool, ts: 1, duration_ms: 1,
    outcome: 'succeeded', input: null, output, execution_id: execution,
  }
  return render(html`<${KeeperToolCallInspector} entry=${entry} keeperName="demo"
    ownership=${{ kind: 'operator' }} timelineRead=${timelinePageReader(new AbortController().signal).read} />`)
}

const id = { keeper: 'demo', execution_id: 'first' }
const page = (content: string) => {
  const size = new TextEncoder().encode(content).length
  return Response.json({ ...id, state: 'page', recorded_bytes: size,
    page: { ok: true, encoding: 'utf-8', content, offset: 0, next_offset: size, total_bytes: size, eof: true } })
}

describe('Timeline output provenance', () => {
  beforeEach(() => { authSession.value = makeSignedInSession({ role: 'admin' }) })
  afterEach(() => {
    cleanup()
    resetPortraitCacheForTests()
    resetAuthStateForTests()
    vi.unstubAllGlobals()
  })

  it('shows unindexed service fields only for a complete, unambiguous original', async () => {
    const content = JSON.stringify({ rows: [{ title: 'Supplier activity', status: 'open' }] })
    vi.stubGlobal('fetch', () => Promise.resolve(page(content)))
    const view = openRow(null, 'first', 'vendor_report')
    expect((await view.findByRole('region', { name: '구조화 결과 미리보기' })).textContent).toContain('Supplier activity')
  })

  it.each(['invalid', 'omitted', 'duplicate'])('does not recover a table from an %s projection', async kind => {
    const content = kind === 'duplicate' ? '{"title":"original","title":"superseded"}' : '{"title":"example"}'
    vi.stubGlobal('fetch', async () => {
      const value = await page(content).json()
      if (kind === 'duplicate') return Response.json(value)
      const digest = 'd'.repeat(64)
      return Response.json({ ...value, body_sha256: digest, source_id: 'e'.repeat(64), is_error: false,
        page: { ...value.page, sha256: digest }, mcp_view: { version: 1, omitted: true, parts: [],
          schema_check: 'undeclared', content_digest: kind === 'invalid' ? 'e'.repeat(64) : digest } })
    })
    const view = openRow(null, 'first', 'vendor_report')
    fireEvent.click(await view.findByText('결과 원문'))
    await view.findByTestId('tool-call-inspector-output')
    expect(view.container.querySelector('.ct-structured')).toBeNull()
  })

  it('follows the inspected execution across insertions without opening the new occupant of its slot', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    vi.stubGlobal('fetch', async () => new Response(null, { status: 404 }))
    const source: TimelineSource = { name: 'demo', ownership: { kind: 'operator' },
      connections: [{ providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } }] }
    const records = (ids: number[]) => connectorCalls(source, ids.map(n => ({
      ts: n, record_kind: 'tool_call', keeper: 'demo', tool: 'github_get_pr_info', execution_id: 'example-' + n,
      duration_ms: 100, outcome: 'succeeded', input: null, output: null,
    })))
    const show = (row: TimelineCall) => html`<output data-execution=${row.entry.execution_id} />`
    const focus = vi.fn()
    const feed = (ids: number[]) => html`<${ConnectorTimeline} sources=${[source]} rows=${records(ids)}
      renderResult=${show} onFilter=${focus} />`
    const view = render(feed([2, 1]))
    fireEvent.click(view.getByRole('button', { name: '목록' }))
    fireEvent.click(view.getByRole('button', { name: '결과 패널' }))
    const execution = () => view.getByRole('dialog').querySelector('output')?.dataset.execution
    expect(execution()).toBe('example-2')
    expect(focus).toHaveBeenLastCalledWith([expect.objectContaining({ entry: expect.objectContaining({ execution_id: 'example-2' }) })])
    view.rerender(feed([3, 2, 1]))
    expect(execution()).toBe('example-2')
    fireEvent.click(view.getByRole('button', { name: '다음 기록' }))
    expect(execution()).toBe('example-1')
    view.rerender(feed([3, 2]))
    expect(view.queryByRole('dialog')).toBeNull()
    expect(focus).toHaveBeenLastCalledWith([])
    view.rerender(feed([3, 2, 1]))
    expect(view.queryByRole('dialog')).toBeNull()
  })

  it('filters stored logs by the recorded level and preserves the original rows and query warnings', async () => {
    // "rows" belongs to RailQL. Only the enclosing MCP call is "complete".
    const result = {
      resultType: 'rows', warnings: ['partial window'], environment: { name: 'staging' },
      rows: { columns: [{ name: 'message' }, { name: 'level' }, { name: 'timestamp' }],
        rows: [['no error found', 'info', '12:10:04.3'], ['upstream timeout', 'ERROR', '12:10:04.4'],
          ['fatal', null, '12:10:04.5'], ['service offline', 'emergency', '12:10:04.6']], hasMore: { newer: false, older: true } },
    }
    const content = JSON.stringify({ resultType: 'complete', content: [], structuredContent: result })
    vi.stubGlobal('fetch', async () => page(content))
    const view = openRow(null, 'first', 'railway_railql-query')
    const filter = await view.findByRole('button', { name: /오류만/ })
    fireEvent.click(filter)
    expect(view.getByText('upstream timeout')).toBeTruthy()
    expect(view.getByText('service offline')).toBeTruthy()
    expect(view.getByText('12:10:04.4')).toBeTruthy()
    expect(view.queryByText('no error found')).toBeNull()
    expect(view.queryByText('fatal')).toBeNull()
    expect(view.getByText('partial window')).toBeTruthy()
    fireEvent.click(filter)
    expect(view.getByText('no error found')).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(view.getByRole('table').textContent).toContain('12:10:04.5')
    fireEvent.click(view.getByRole('radio', { name: '로그' }))
    expect(view.getByRole('region', { name: '조회한 로그' }).textContent).toContain('no error found')
  })

  it('releases folded reads to the requested result and keeps other expanded results alive', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    // The result reader below owns the tool reads. A missing Keeper portrait
    // must leave the timeline interactive without touching a live server.
    const reads = new Set<string>()
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      reads.add(new URL(input instanceof Request ? input.url : String(input), window.location.href).pathname)
      return new Response(null, { status: 404 })
    })
    const source: TimelineSource = { name: 'demo', ownership: { kind: 'operator' },
      connections: [{ providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } }] }
    const rows = connectorCalls(source, Array.from({ length: 6 }, (_, i) => ({
      ts: 10 - i, record_kind: 'tool_call', keeper: 'demo', tool: 'github_get_pr_info', execution_id: 'rev' + i,
      duration_ms: 25, outcome: 'succeeded', input: null, output: null,
    })))
    const scope = new AbortController()
    const active = new Map<string, AbortSignal>()
    const reader = timelinePageReader(scope.signal, async (_keeper, executionId, _bytes, signal) => {
      if (!signal) throw new Error('Missing cancellation signal for a tool result')
      active.set(executionId, signal)
      if (executionId === 'rev5') {
        const content = JSON.stringify({ number: 73, title: 'Selected', state: 'open' })
        return { ok: true, value: { state: 'page', executionId, content, totalBytes: content.length,
          recordedBytes: content.length, offset: 0, nextOffset: content.length, eof: true, encoding: 'utf-8', isError: false } }
      }
      await new Promise(resolve => signal.addEventListener('abort', resolve, { once: true }))
      return { ok: false, error: { kind: 'aborted', message: 'cancelled', retryable: false, status: null, code: null } }
    })
    const inspector = (row: TimelineCall) => html`<${KeeperToolCallInspector} entry=${row.entry} keeperName="demo"
      ownership=${source.ownership} timelineRead=${reader.read} />`
    const view = render(html`<${ConnectorTimeline} sources=${[source]} rows=${rows}
      renderResult=${inspector} onFilter=${reader.focus} />`)
    await waitFor(() => expect(active.has('rev0')).toBe(true))
    const first = active.get('rev0')!
    fireEvent.click(view.getByRole('button', { name: '목록' }))
    expect(first.aborted).toBe(true)
    const open = view.getAllByRole('button', { name: '결과 보기' })
    fireEvent.click(open.at(-1)!)
    await view.findByText('#73 · Selected')
    fireEvent.click(open[0]!)
    fireEvent.click(open[1]!)
    await waitFor(() => expect(active.get('rev1')?.aborted).toBe(false))
    fireEvent.click(view.getAllByRole('button', { name: '결과 닫기' })[0]!)
    expect(active.get('rev0')?.aborted).toBe(true)
    expect(active.get('rev1')?.aborted).toBe(false)
    expect([...reads]).toEqual(['/api/v1/keepers/demo/portrait.png'])
    expect(view.getAllByRole('button', { name: 'demo Keeper만 보기' })[0]?.textContent).toContain('DE')
    scope.abort()
  })

  it.each(['{}', '{ }', '[]', 'null', '""'])('says a complete successful answer %s is empty instead of boxing it', async content => {
    vi.stubGlobal('fetch', () => Promise.resolve(page(content)))
    const view = openRow(null, 'first', 'slack_add_reaction')
    expect((await view.findByText(/빈 응답/)).textContent).toBe(`빈 응답 ${JSON.stringify(JSON.parse(content))}`)
    expect(view.queryByText('결과 원문')).toBeNull()
    expect(view.queryByRole('region', { name: '구조화 결과 미리보기' })).toBeNull()
  })

  it.each([['a string that only looks empty', '"{}"', false], ['an empty answer recorded as an error', '{}', true]])(
    'keeps the box for %s', async (_name, content, isError) => {
      vi.stubGlobal('fetch', async () => Response.json({ ...await page(content).json(), is_error: isError }))
      const view = openRow(null, 'first', 'slack_add_reaction')
      await view.findByText('결과 원문')
      expect(view.queryByText(/빈 응답/)).toBeNull()
    })

  it('keeps the masked log preview while pending and replaces it after retry', async () => {
    const read = vi.fn().mockResolvedValueOnce(Response.json({ ...id, state: 'pending' }))
      .mockResolvedValueOnce(page('{"number":73,"title":"Ready for review","state":"open"}'))
    vi.stubGlobal('fetch', read)
    const view = openRow('{"number":42,"title":"from the log","state":"open","password":"hide-this"}')
    const retry = await view.findByRole('button', { name: '다시 확인' })
    const open = view.getByText(/호출 기록 미리보기/)
    expect(view.queryByTestId('tool-call-inspector-output')).toBeNull()
    fireEvent.click(open)
    const output = await view.findByTestId('tool-call-inspector-output')
    expect(output.textContent).toContain('from the log')
    expect(output.textContent).not.toContain('hide-this')
    expect(view.queryByText('#42 · from the log')).toBeNull()
    fireEvent.click(retry)
    await view.findByText('#73 · Ready for review')
    expect(view.container.textContent).not.toContain('from the log')
    expect(read).toHaveBeenCalledTimes(2)
  })

  it('says why an original is gone for good and offers no retry, keeping the log preview', async () => {
    const read = vi.fn(() => Promise.resolve(Response.json({ ...id, state: 'unavailable', reason: 'turn_untraced' })))
    vi.stubGlobal('fetch', read)
    const view = openRow('first part of the log')
    await view.findByText('이 호출이 든 턴이 원본 기록 없이 끝나서 원본이 없습니다.')
    expect(view.queryByRole('button', { name: '다시 확인' })).toBeNull()
    fireEvent.click(view.getByText(/호출 기록 미리보기/))
    expect((await view.findByTestId('tool-call-inspector-output')).textContent).toContain('first part of the log')
    expect(read).toHaveBeenCalledTimes(1)
  })

  it('refuses an unavailable answer whose reason it does not know and keeps the retry', async () => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(Response.json({ ...id, state: 'unavailable', reason: 'gone' }))))
    const view = openRow('old row')
    await view.findByRole('button', { name: '다시 확인' })
    expect(view.getByText('저장된 원본을 확인할 수 없습니다.')).toBeTruthy()
  })

  it('does not recover a preview for an unrelated execution or an access refusal', async () => {
    const read = vi.fn().mockResolvedValueOnce(Response.json({ ...id, execution_id: 'other', state: 'unavailable' }))
      .mockResolvedValueOnce(new Response(null, { status: 403 }))
    vi.stubGlobal('fetch', read)
    const view = openRow('old row')
    const retry = await view.findByRole('button', { name: '다시 확인' })
    expect(view.container.querySelector('details')).toBeNull()
    fireEvent.click(retry)
    await waitFor(() => expect(read).toHaveBeenCalledTimes(2))
    await view.findByRole('button', { name: '다시 확인' })
    expect(view.container.querySelector('details')).toBeNull()
  })

  it('asks for the artifact a stored reference names by execution and sends no digest', async () => {
    const digest = 'c'.repeat(64)
    const read = vi.fn()
      .mockResolvedValueOnce(page(`[masc:blob sha256=${digest} bytes=81920 mime=text/plain preview=""]`))
      .mockResolvedValueOnce(page('{"threads":[{"id":"t1"}]}'))
    vi.stubGlobal('fetch', read)
    const view = openRow(null)
    fireEvent.click(await view.findByText('결과 원문'))
    const output = await view.findByTestId('tool-call-inspector-output')
    expect(output.textContent).toContain('"threads"')
    expect(output.textContent).not.toContain('masc:blob')
    const urls = read.mock.calls.map(([input]) => String(input))
    expect(urls).toHaveLength(2)
    expect(urls[1]).toContain('/api/v1/keeper-tool-result-artifacts/demo?execution_id=first')
    expect(urls.join('\n')).not.toContain(digest)
  })

  it('keeps the stored reference and says so when the artifact read fails', async () => {
    const marker = `[masc:blob sha256=${'c'.repeat(64)} bytes=81920 mime=text/plain preview=""]`
    const read = vi.fn()
      .mockResolvedValueOnce(page(marker))
      .mockImplementation(() => Promise.resolve(new Response('unreadable', { status: 500 })))
    vi.stubGlobal('fetch', read)
    const view = openRow(null)
    fireEvent.click(await view.findByText(/저장 참조.*80\.0 KB/))
    expect((await view.findByTestId('tool-call-inspector-output')).textContent).toContain('masc:blob')
    expect((await view.findByRole('alert')).textContent).toContain('저장된 원본을 불러오지 못했습니다')
  })

  it('reports a reference the server returned unresolved instead of treating it as followed', async () => {
    const upper = `[masc:blob sha256=${'C'.repeat(64)} bytes=81920 mime=text/plain preview=""]`
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(page(upper))))
    const view = openRow(null)
    fireEvent.click(await view.findByText(/저장 참조.*80\.0 KB/))
    expect((await view.findByRole('alert')).textContent).toContain('서버가 저장 참조를 풀지 못했습니다')
  })

  it('does not ask the operator route for an owner who is not an administrator', async () => {
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-owner' })
    const read = vi.fn((_input: RequestInfo | URL) =>
      Promise.resolve(page(`[masc:blob sha256=${'c'.repeat(64)} bytes=81920 mime=text/plain preview=""]`)))
    vi.stubGlobal('fetch', read)
    const entry = {
      record_kind: 'tool_call', keeper: 'demo', tool: 'github_get_pr_info', ts: 1, duration_ms: 1,
      outcome: 'succeeded', input: null, output: null, execution_id: 'first',
    }
    const view = render(html`<${KeeperToolCallInspector} entry=${entry} keeperName="demo"
      ownership=${{ kind: 'person', ownerAccountId: 'acct-owner' }} />`)
    fireEvent.click(await view.findByText(/저장 참조.*80\.0 KB/))
    expect((await view.findByTestId('tool-call-inspector-output')).textContent).toContain('masc:blob')
    expect(read).toHaveBeenCalledTimes(1)
    expect(String(read.mock.calls[0]?.[0])).toContain('/api/v1/keepers/demo/tool-result')
  })

  it('keeps the stored reference and reports an artifact it cannot read', async () => {
    const read = vi.fn()
      .mockResolvedValueOnce(page(`[masc:blob sha256=${'c'.repeat(64)} bytes=81920 mime=text/plain preview=""]`))
      .mockResolvedValueOnce(Response.json({ ...id, state: 'unavailable', reason: 'original_not_retained' }))
    vi.stubGlobal('fetch', read)
    const view = openRow(null)
    fireEvent.click(await view.findByText(/저장 참조.*80\.0 KB/))
    expect((await view.findByTestId('tool-call-inspector-output')).textContent).toContain('masc:blob')
    expect(await view.findByRole('alert')).toBeTruthy()
    expect(read).toHaveBeenCalledTimes(2)
  })

  it('distinguishes the log’s exact reference envelope from a normal response that mentions a blob', () => {
    const ref = { _blob: { sha256: 'e'.repeat(64), bytes: 0, mime: 'text/plain', preview: '' } }
    const view = openRow(ref, '')
    expect(view.getByText(/저장 참조.*0 B/)).toBeTruthy()
    view.unmount()
    const other = openRow({ ...ref, title: 'regular result' }, '')
    expect(other.queryByText(/저장 참조/)).toBeNull()
  })

  it('never promotes a log with no execution identity to an original card even when the JSON parses', async () => {
    const read = vi.fn()
    vi.stubGlobal('fetch', read)
    const view = openRow('{"number":42,"title":"log only","state":"open"}', '')
    expect(view.queryByText('#42 · log only')).toBeNull()
    fireEvent.click(view.getByText(/호출 기록 미리보기/))
    expect((await view.findByTestId('tool-call-inspector-output')).textContent).toContain('log only')
    expect(read).not.toHaveBeenCalled()
  })

  it.each([false, true])('shows what a call sent when its whole answer is empty (validated view: %s)', async validated => {
    const digest = 'd'.repeat(64)
    vi.stubGlobal('fetch', async () => {
      const value = await page('{}').json()
      if (!validated) return Response.json(value)
      return Response.json({ ...value, body_sha256: digest, source_id: 'e'.repeat(64), is_error: false,
        page: { ...value.page, sha256: digest }, mcp_view: { version: 1, parts: [['structured', 0, 2]],
          schema_check: 'validated', content_digest: digest } })
    })
    const entry = {
      record_kind: 'tool_call', keeper: 'demo', tool: 'gmail_label_thread', ts: 1, duration_ms: 1,
      outcome: 'succeeded', input: { threadId: 'thread-7', labelIds: ['Label_5', 'INBOX'], auth: { token: 'tok-1234567890abcdef' } },
      output: '{}', execution_id: 'first',
    }
    const view = render(html`<${KeeperToolCallInspector} entry=${entry} keeperName="demo"
      ownership=${{ kind: 'operator' }} timelineRead=${timelinePageReader(new AbortController().signal).read} />`)
    const list = await view.findByLabelText('보낸 값')
    expect(list.textContent).toContain('threadId')
    expect(list.textContent).toContain('thread-7')
    expect(list.textContent).toContain('Label_5, INBOX')
    expect(list.textContent).toContain('[REDACTED]')
    expect(list.textContent).not.toContain('tok-1234567890abcdef')
    expect(view.getByText(/빈 응답/)).toBeTruthy()
    expect(view.queryByText('출력 스키마 일치')).toBeNull()
  })

  it('keeps the view of an empty answer that names an app to show', async () => {
    const digest = 'd'.repeat(64)
    vi.stubGlobal('fetch', async () => {
      const value = await page('{}').json()
      return Response.json({ ...value, body_sha256: digest, source_id: 'e'.repeat(64), is_error: false,
        page: { ...value.page, sha256: digest }, mcp_view: { version: 1, parts: [['structured', 0, 2]],
          schema_check: 'validated', content_digest: digest, app_resource: 'ui://studio/table' } })
    })
    const entry = {
      record_kind: 'tool_call', keeper: 'demo', tool: 'studio_open_table', ts: 1, duration_ms: 1,
      outcome: 'succeeded', input: { table: 'orders' }, output: '{}', execution_id: 'first',
    }
    const view = render(html`<${KeeperToolCallInspector} entry=${entry} keeperName="demo"
      ownership=${{ kind: 'operator' }} timelineRead=${timelinePageReader(new AbortController().signal).read} />`)
    expect(await view.findByText('출력 스키마 일치')).toBeTruthy()
    expect(view.queryByLabelText('보낸 값')).toBeNull()
  })

  it('keeps an empty log with no execution identity as a log preview', () => {
    vi.stubGlobal('fetch', vi.fn())
    const view = openRow('{}', '', 'slack_add_reaction')
    expect(view.getByText(/호출 기록 미리보기/)).toBeTruthy()
    expect(view.queryByText(/빈 응답/)).toBeNull()
  })
})

describe('Timeline on a phone', () => {
  afterEach(() => { cleanup() })

  it('opens with its filters folded, unless a link or a saved filter picked something to show', async () => {
    const width = viewportWidth.value
    const key = 'ct-phone-test'
    const Saved = () => html`<${ConnectorTimeline} sources=${[]} rows=${[]} renderResult=${() => null}
      preferences=${useTimelinePreferences(key)} />`
    const folded = (target?: { kind: 'receipt'; id: string }, saved = false) => {
      const view = render(saved ? html`<${Saved} />`
        : html`<${ConnectorTimeline} sources=${[]} rows=${[]} renderResult=${() => null} target=${target} />`)
      const value = view.container.querySelector('.ct-view')?.getAttribute('data-focused')
      cleanup()
      return value
    }
    try {
      viewportWidth.value = 428
      expect(folded()).toBe('true')
      expect(folded({ kind: 'receipt', id: 'r1' })).toBe('false')
      window.localStorage.setItem(key, JSON.stringify({ compact: false, webhooks: 'all', filters: {} }))
      expect(folded(undefined, true)).toBe('true')
      window.localStorage.setItem(key, JSON.stringify({ compact: false, webhooks: 'all', filters: { flow: 'tool' } }))
      expect(folded(undefined, true)).toBe('false')
      await act(async () => { viewportWidth.value = 1024 })
      expect(folded()).toBe('true')
      window.localStorage.setItem(key, JSON.stringify({ compact: false, focused: false, webhooks: 'all', filters: {} }))
      expect(folded(undefined, true)).toBe('false')
    } finally {
      window.localStorage.removeItem(key)
      await act(async () => { viewportWidth.value = width })
    }
  })
})
