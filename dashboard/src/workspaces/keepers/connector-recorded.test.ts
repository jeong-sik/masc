import { describe, expect, it } from 'vitest'
import { connectorPresentation } from './connector-recorded'
import { decodeToolPresentation, type McpPart } from './tool-result-presentation'
import { applyToolResultPage } from './tool-result-state'

const digest = 'b'.repeat(64)
const sourceId = 'a'.repeat(64)
const bytes = (s: string) => new TextEncoder().encode(s).length
const keeper = 'review'
const id = 'read'
const epoch = 4
const table = JSON.stringify({ items: [{ 팀: '봄', 건수: 0, 완료: false, 날짜: null, password: 'secret' }] })
const typed = 'structuredContent: ' + table
const resource = (meta: unknown) => 'MCP resource reference: ' + JSON.stringify(meta)

function result(parts: readonly [McpPart | 'omitted', string][], override: Record<string, unknown> = {}, split = false) {
  const raw = parts.map(([, text]) => text).join('\n')
  const total = bytes(raw)
  let pos = 0
  const spans = parts.flatMap(([kind, text]) => {
    const n = bytes(text)
    const at = pos
    pos += n + 1
    return kind === 'omitted' ? [] : [[kind, at, n]]
  })
  const layout = { version: 1, schema_check: 'validated', content_digest: digest, parts: spans,
    ...(spans.length !== parts.length && { omitted: true }), ...override }
  const page = (content: string, offset: number, changes: Record<string, unknown> = {}) => {
    const nextOffset = offset + bytes(content)
    const eof = nextOffset === total
    const presentationPage = decodeToolPresentation({
      state: 'page', execution_id: id, keeper, is_error: false, body_sha256: digest, source_id: sourceId,
      ...(offset === 0 && { mcp_view: layout }),
      page: { ok: true, encoding: 'utf-8', offset, next_offset: nextOffset, total_bytes: total, content, sha256: digest, eof },
      ...changes,
    }, keeper, id, epoch, offset)
    return { state: 'page' as const, executionId: id, presentationPage, sourceId, isError: false,
      bodySha256: digest, encoding: 'utf-8', content, offset, nextOffset, recordedBytes: total, totalBytes: total, eof }
  }
  const prefix = split ? parts[0]![1] : raw
  const initial = applyToolResultPage(undefined, page(prefix, 0))
  const append = (changes?: Record<string, unknown>) =>
    applyToolResultPage(initial, page(raw.slice(prefix.length), bytes(prefix), changes), { append: true })
  const read = (name = 'studio_data', input: unknown = {}, state = initial, current = epoch) =>
    connectorPresentation(name, input, state.displayContent!, state, keeper, id, current, true)
  return { initial, append, read }
}

describe('host-indexed MCP results', () => {
  it('waits for an exact complete result and uses byte offsets, not formatted JSON offsets', () => {
    const { read, append } = result([['text', '💬 표'], ['omitted', '[REDACTED]'], ['structured', typed]],
      { app_resource: 'ui://studio/table' }, true)
    expect(read()).toBeUndefined()
    expect(read(undefined, {}, append())).toMatchObject({
      view: { schemaCheck: 'validated', appResource: 'ui://studio/table' },
      result: { service: 'mcp', kind: 'sheet', columns: ['팀', '건수', '완료', '날짜'], rows: [['봄', 0, false, 'null']] },
    })
    expect(read(undefined, {}, append(), epoch + 1)).toBeUndefined()
    for (const changes of [
      { keeper: 'other' }, { execution_id: 'other' }, { source_id: digest },
      { body_sha256: sourceId }, { mcp_view: {} }, { mcp_images: [] },
    ]) expect(read(undefined, {}, append(changes))).toBeUndefined()
    for (const value of [false, 0, null, '']) {
      expect(result([['structured', JSON.stringify(value)]]).read()?.result).toMatchObject({
        rows: [[value === null ? 'null' : value]],
      })
    }
  })

  it('rejects conflicting declarations, unsafe labels, audience gaps and malformed byte ranges', () => {
    const first = '⏳'
    for (const overrides of [
      { version: 2 }, { schema_check: 'passed' }, { app_resource: 'javascript:evil' },
      { app_resource: 'ui://app/view?token=x' }, { extra: {} }, { content_digest: sourceId },
      { parts: [['structured', -1, 2]] }, { parts: [['text', 0, 1], ['structured', 2, bytes(typed) + 2]] },
      { parts: [['text', 0, 5], ['structured', 4, bytes(typed)]] },
      { parts: [['structured', 4, bytes(typed)]] }, { parts: [['other', 0, bytes(first) + bytes(typed) + 1]] },
    ]) expect(result([['text', first], ['structured', typed]], overrides).read()).toBeUndefined()
    expect(result([['text', typed]], { schema_check: 'undeclared' }).read()).toBeUndefined()
    expect(result([['omitted', typed]], { schema_check: 'undeclared' }).read()).toBeUndefined()
    expect(result([['structured', table], ['structured', '0']]).read()).toBeUndefined()
    expect(result([['structured', '{"items":[],"items":[{"title":"wrong"}]}']]).read()).toBeUndefined()
    expect(result([['text', 'structuredContent: {"issues":[]}']], { parts: [], omitted: true, schema_check: 'undeclared' })
      .read('github_search_issues')).toBeUndefined()
    expect(result([['structured', '{"a":1,"b":2}'], ['text', '{"b":2,"a":1}']]).read()?.result)
      .toMatchObject({ kind: 'sheet', columns: ['a', 'b'], rows: [[1, 2]] })
    // A malformed index must not fall back to the permissive log preview.
    expect(result([['structured', '{"issues":[]}']], { version: 0 }).read('github_search_issues')).toBeUndefined()
  })

  it('does not promote errors, unsupported methods, nested envelopes or private metadata', () => {
    for (const data of [
      Number.MAX_SAFE_INTEGER + 1,
      { _meta: 'private', count: 1 }, { success: false }, { items: [{ resultType: 'input_required' }] },
      { isError: true }, { items: [{ a: 1 }, { b: 2 }] }, { big: Number.MAX_SAFE_INTEGER + 1 },
      { jsonrpc: '2.0', id: 1 }, { nested: { token: 'secret' } },
    ]) expect(result([['structured', JSON.stringify(data)]]).read()?.result).toBeNull()
    expect(result([['structured', '1e400']]).read()?.result).toBeNull()
    expect(result([['structured', table]]).read('github_pull_request_read', { method: 'invented' })?.result).toBeNull()
    expect(result([['text', JSON.stringify({ content: [{ type: 'text', text: table }], structuredContent: { count: 1 } })]])
      .read()?.result).toBeNull()
  })

  it('keeps resource references inert and uses the declared document MIME', () => {
    const meta = { uri: 'https://example.org/doc?private=key', name: '문서', mimeType: 'text/markdown' }
    expect(result([['resource_link', resource(meta)]]).read()?.result).toMatchObject({
      kind: 'list', items: [{ title: '문서', href: null, metadata: { path: 'https://example.org/doc' } }],
    })
    expect(result([['resource', resource(meta) + '\n# 책']]).read()?.result).toMatchObject({
      kind: 'document', pages: [{ format: 'markdown', text: '# 책' }],
    })
    expect(result([['resource', resource({ ...meta, mimeType: 'text/html' }) + '\n<script>']]).read()?.result).toBeNull()
    expect(result([['text', resource(meta) + '\n# 책']]).read()?.result).toBeNull()
    expect(result([['media', '[MCP image: image/png, 300 bytes]']]).read()?.gallery).toBeUndefined()
  })

  it('uses only the matching GitHub file, the recorded Figma block and a typed GitHub diff', () => {
    const meta = { uri: 'repo://team/design/contents/cards.ts', mimeType: 'text/plain' }
    const code = 'const count = 3'
    const args = { owner: 'team', repo: 'design', path: 'cards.ts' }
    const body = resource(meta) + '\n' + code
    const copy = (text: string) => JSON.stringify({ content: [{ type: 'resource', resource: { text, ...meta } }] })
    const read = (text: string) => result([['resource', body], ['structured', copy(text)]]).read('github_get_file_contents', args)
    expect(read(code)?.result).toMatchObject({ kind: 'document', title: 'cards.ts', pages: [{ text: code, format: 'code' }] })
    expect(read('other')).toBeUndefined()
    expect(result([['resource', body]]).read('github_get_file_contents', { ...args, owner: 'other' })).toBeUndefined()
    const other = resource({ ...meta, uri: 'https://github.com/other/repo/blob/main/wrong.ts' }) + '\n' + code
    expect(result([['resource', other]]).read('github_get_file_contents', args)).toBeUndefined()
    const frame = '<frame id="1:2" name="Opening" x="0" y="0" width="390" height="840" />'
    expect(result([['text', frame]]).read('figma_get_metadata', { nodeId: '1:2' })?.result).toMatchObject({ kind: 'list' })
    const diff = 'diff --git a/a.ts b/a.ts\n--- a/a.ts\n+++ b/a.ts\n@@ -1 +1 @@\n-old\n+new\n'
    expect(result([['text', diff]]).read('github_pull_request_read', { method: 'get_diff' })?.result)
      .toMatchObject({ kind: 'changes' })
  })
  it('reads Figma layers with the note for the model after them', () => {
    const xml = '<frame id="1:2" name="Card" x="0" y="0" width="100" height="40">\n'
      + '  <text id="1:3" name="Title" x="0" y="0" width="80" height="20" />\n</frame>'
    const note = 'IMPORTANT: After you call this tool, you MUST call get_design_context if trying to implement the design.'
    const layers = result([['text', xml], ['text', note]]).read('figma_get_metadata', { fileKey: 'k', nodeId: '1:2' })
    expect(layers?.result).toMatchObject({ kind: 'list' })
    // A second XML document, a blank block or prose that holds XML is not a note: the blocks stay unread.
    for (const second of [xml, '', 'Currently selected nodes: 1:9\n' + xml])
      expect(result([['text', xml], ['text', second]]).read('figma_get_metadata', { fileKey: 'k' })?.result ?? null).toBeNull()
  })

  it('reads a Railway log query as log rows', () => {
    const table = (columns: string[], rows: unknown[][], resultType = 'rows', extra: { warnings?: string[]; older?: boolean } = {}) =>
      'structuredContent: ' + JSON.stringify({
        environment: { id: 'env-1', name: 'production' }, range: { start: '2026-12-18T03:58:00.000Z', end: '2026-12-18T05:35:00.000Z' },
        resultType, warnings: extra.warnings ?? [],
        rows: { columns: columns.map(name => ({ name, type: 'text' })), rows, hasMore: { older: extra.older ?? false, newer: false } },
      })
    const query = { query: 'logs{service="api"}', columns: ['timestamp', 'level', 'message'] }
    const logs = result([['text', 'log table'], ['structured', table(['timestamp', 'level', 'message'], [
      ['2026-12-18 04:33:11.709', 'info', 'done mode=daily'], ['2026-12-18 04:30:52.490', null, 'start failed\n  at step 2'],
    ])]]).read('railway_railql-query', query)?.result
    expect(logs).toMatchObject({ kind: 'list', page: { more: false }, items: [
      { kind: 'log', title: 'production', excerpt: 'done mode=daily',
        metadata: { updated: '2026-12-18 04:33:11.709', level: 'info', environment: 'production' } },
      { kind: 'log', excerpt: 'start failed\n  at step 2', metadata: { updated: '2026-12-18 04:30:52.490' } },
    ] })
    // Older rows and the query's warnings are said with the rows.
    expect(result([['text', 't'], ['structured', table(['timestamp', 'message'], [['t', 'm']], 'rows',
      { warnings: ['row limit reached'], older: true })]]).read('railway_railql-query', query)?.result)
      .toMatchObject({ page: { more: true }, note: 'row limit reached' })
    expect(result([['text', '(no rows)'], ['structured', table(['timestamp', 'message'], [])]])
      .read('railway_railql-query', query)?.result).toMatchObject({ kind: 'list', items: [] })
    // Columns other than a log's, a series and a row that does not fit its columns stay unread.
    for (const other of [table(['timestamp', 'cpu'], [['t', '1']]), table(['timestamp', 'message'], [], 'series'),
      table(['timestamp', 'message'], [['t']]), table(['timestamp', 'message'], [[1766030000, 'm']])])
      expect(result([['text', 't'], ['structured', other]]).read('railway_railql-query', query)?.result ?? null).toBeNull()
  })
})
