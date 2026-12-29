// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { fetchKeeperChatHistoryPageApi } from './chat-history-api'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import { toolResultMarkdownPreview } from './chat-blocks'
import type { KeeperToolCallEntry } from './types'
import { setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('the tool call inspector', () => {
  setUpKeeperScreens()

  it('renders an explicit Markdown preview in the tool inspector and preserves literal logs', async () => {
    const source = `[masc:blob sha256=${'a'.repeat(64)} bytes=64 mime=text/markdown preview="**Report**"]`
    const entry: KeeperToolCallEntry = {
      ts: 100,
      record_kind: 'tool_call',
      keeper: 'code-reviewer-sister',
      tool: 'publish_artifact',
      duration_ms: 1,
      outcome: 'succeeded',
      input: null,
      output: source,
    }
    const view = render(html`<${KeeperToolCallInspector} keeperName=${entry.keeper} ownership=${{ kind: 'operator' }} entry=${entry} />`)
    expect(view.container.querySelector('.markdown-content strong')?.textContent).toBe('Report')
    expect(view.getByTestId('tool-call-inspector-output').textContent).toBe(source)

    const log = '[WARN]: phase\n  * worker[2]\n'
    view.rerender(html`<${KeeperToolCallInspector} keeperName=${entry.keeper} ownership=${{ kind: 'operator' }} entry=${{ ...entry, output: log }} />`)
    expect(view.container.querySelector('.markdown-content')).toBeNull()
    expect(view.getByTestId('tool-call-inspector-output').textContent).toBe(log)
  })

  it('distinguishes missing evidence, measured zero and a submillisecond observation', () => {
    const fetch = vi.fn()
    vi.stubGlobal('fetch', fetch)
    const preview: KeeperToolCallEntry = {
      ts: null, record_kind: 'unknown', keeper: null, tool: 'read', duration_ms: null,
      outcome: 'succeeded', execution_id: 'unverified-id', input: null, output: 'preview',
    }
    const inspector = (entry: KeeperToolCallEntry) => html`<${KeeperToolCallInspector} keeperName="studio" ownership=${{ kind: 'operator' }} entry=${entry} />`
    const view = render(inspector(preview))
    const meta = () => view.getByTestId('tool-call-inspector-meta').textContent
    for (const label of ['미측정', '종류 미확인', '출처 미확인', '시각 미보고']) expect(meta()).toContain(label)
    expect(meta()).not.toContain('0ms')
    expect(fetch).not.toHaveBeenCalled()
    const measured: KeeperToolCallEntry = { ...preview, ts: 100, keeper: 'studio', record_kind: 'tool_call', execution_id: undefined, duration_ms: 0 }
    view.rerender(inspector(measured))
    expect(meta()).toContain('0ms')
    expect(meta()).not.toContain('미측정')
    view.rerender(inspector({ ...measured, duration_ms: 0.2 }))
    expect(meta()).toContain('<1ms')
  })

  it('shows only recorded metadata for a delegation status lookup', () => {
    const entry: KeeperToolCallEntry = {
      ts: 100,
      record_kind: 'tool_call',
      keeper: 'code-reviewer-sister',
      tool: 'masc_keeper_delegate_status',
      duration_ms: 12,
      outcome: 'succeeded',
      input: { operation_id: 'delegated-request' },
      output: { state: 'queued' },
    }
    const view = render(html`<${KeeperToolCallInspector} keeperName=${entry.keeper} ownership=${{ kind: 'operator' }} entry=${entry} />`)
    const labels = [...view.getByTestId('tool-call-inspector-meta').querySelectorAll('.kp-pill')]
      .map((label) => label.textContent?.trim())
    expect(labels).toEqual(['masc_keeper_delegate_status', 'succeeded', '12ms'])
  })

  it('preserves literal tool output and honors stored Markdown in history', async () => {
    const log = '[WARN]: phase\n  * worker[2]\n\n<log>\n'
    const marker = `[masc:blob sha256=${'a'.repeat(64)} bytes=64 mime=text/markdown preview="**report**"]`
    const results = [log, marker, '{\n  "ok": true\n}']
    const toolCalls = [
      { id: 'log', name: 'shell', result: log },
      { id: 'report', name: 'artifact', result: marker },
      { id: 'json', name: 'status', result: { ok: true } },
    ]
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({
      messages: [{ id: 'saved', role: 'assistant', content: 'History', tool_calls: toolCalls }],
      has_more: false,
    }), { headers: { 'Content-Type': 'application/json' } })))

    const history = await fetchKeeperChatHistoryPageApi('code-reviewer-sister')
    expect(history.ok && history.value.messages[0]?.toolCalls?.map((tool) => tool.result))
      .toEqual(results)
    expect(results.map(toolResultMarkdownPreview)).toEqual([null, '**report**', null])
  })
})
