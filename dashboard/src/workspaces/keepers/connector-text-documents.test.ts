// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render } from '@testing-library/react'
import { html } from '../../lib/html'
import { connectorResult } from './connector-results'
import { ConnectorOutput } from './connector-result-cards'

const uri = 'file:///private/workspace/never-read.md'
const md = { type: 'resource', name: 'Notes', resource: { uri, mimeType: 'Text/Markdown; charset=UTF-8', text: '# Morning\n\n**Hello**\n\n![pixel](https://example.org/pixel)' } }
const diff = { type: 'resource', resource: { uri, mime_type: 'text/x-diff', text: '@@ -1 +1 @@\n-before\n+after\n' } }
const source = { type: 'resource', resource: { uri, mimeType: 'text/x-rust', text: '    fn main() {}' } }
function view(tool: string, value: unknown, input?: unknown) {
  const result = connectorResult(tool, JSON.stringify(value), input)
  if (!result) throw new Error('No result')
  return render(html`<${ConnectorOutput} result=${result}>Original<//>`)
}

describe('Public text resources in file results', () => {
  afterEach(() => { cleanup(); vi.unstubAllGlobals() })

  it('reads named resources in delivery order without treating a URI as navigation, a title or a fetch', () => {
    vi.stubGlobal('fetch', vi.fn())
    const reader = view('docs_read_document', { jsonrpc: '2.0', id: 0, result: {
      resultType: 'complete', content: [md, { type: 'resource_link', name: 'hidden ref', uri }, source, diff],
    } })
    expect(reader.getByRole('heading', { name: 'Morning' })).toBeTruthy()
    expect(reader.getByText('Hello').tagName).toBe('STRONG')
    expect(reader.container.querySelector('a,img,iframe')).toBeNull()
    expect(reader.container.innerHTML).not.toMatch(/private|never-read|hidden ref/)
    const next = reader.getByRole('button', { name: '다음 페이지' })
    fireEvent.click(next)
    expect(reader.container.querySelector('.rich-code-line')?.textContent).toBe('    fn main() {}')
    fireEvent.click(next)
    fireEvent.click(reader.getByRole('button', { name: '나란히 보기' }))
    expect(reader.getByText('변경 후')).toBeTruthy()
    expect(fetch).not.toHaveBeenCalled()
  })

  it('does not promote a private, partial, ambiguous or wrong-tool response to a document', () => {
    const read = (value: unknown) => connectorResult('github_fetch_file', JSON.stringify(value))
    const annotations = { audience: ['assistant'] }
    for (const raw of [
      { content: [{ ...md, annotations }] }, { content: [{ ...md, resource: { ...md.resource, annotations } }] },
      { content: [md], structuredContent: null }, { content: [md], structuredContent: { error: 'failed' } },
      { content: [md], isError: true }, { content: [md], resultType: 'input_required' },
      { content: [{ type: 'resource_link', uri, name: 'Read me' }] },
      { content: [{ ...md, resource: { ...md.resource, blob: 'also data' } }] },
      { content: [{ ...md, resource: { ...md.resource, text: 'ghp_' + 'a'.repeat(36) } }] },
      { content: [{ ...md, resource: { uri: 'attachment:file.md', text: 'Hello' } }] },
      { content: [{ ...diff, resource: { ...diff.resource, text: '@@ -1,3 +1 @@\n-old\n+new' } }] },
    ]) expect(read(raw)).toBeNull()
    expect(connectorResult('slack_search_messages', JSON.stringify({ content: [md] }))).toBeNull()
    expect(connectorResult('other_fetch_file', JSON.stringify({ content: [md] }))).toBeNull()
    expect(connectorResult('docs_read_document', 'MCP resource reference: ' + JSON.stringify({ uri }) + '\n# Notes')).toBeNull()
    expect(read({ content: [diff] })).toMatchObject({ kind: 'changes', files: [{ added: 1, deleted: 1 }] })
  })

  it('never shortens a mixed resource response into an apparently complete document', () => {
    const missing = { type: 'resource', resource: { uri: 'attachment:extra', text: 'Second chapter' } }
    const read = (content: unknown[]) => connectorResult('docs_read_document', JSON.stringify({ content }))
    expect.soft(read([md, missing, source])).toBeNull()
    expect.soft(read([missing, md])).toBeNull()
    const structured = view('docs_read_document', {
      content: [md, missing], structuredContent: { title: 'Full text', text: 'Complete' },
    })
    expect(structured.getByText('Complete')).toBeTruthy()
    fireEvent.click(structured.getByText('결과 원문'))
    expect(structured.getByText('Original')).toBeTruthy()
  })

  it('checks revision coordinates before choosing a formatter', () => {
    const input = { fileId: 'demo', revisionId: 'r1' }
    const revision = { ...input, content: 'First draft', url: 'https://drive.google.com/file/d/other/view' }
    for (const fields of [{ title: 'Guide', mimeType: 'text/plain' }, { title: 'Guide.md' }]) {
      const read = (url: string) => connectorResult('googledrive_fetch_file_revision',
        JSON.stringify({ ...revision, ...fields, url }), input)
      expect.soft(read(revision.url)).toBeNull()
      expect(read('https://drive.google.com/file/d/demo/view')).toMatchObject({
        kind: 'document', href: null, pages: [{ text: revision.content }],
      })
    }
  })

  it('keeps the structured page authoritative and never interprets a text copy twice', () => {
    const reader = view('docs_read_document', {
      content: [md], structuredContent: { title: 'Book', pages: [
        { title: 'Opening', markdown: '## Welcome' },
        { title: 'Code', text: '    let x = 1', mimeType: 'text/x-ocaml' },
      ] },
    })
    expect(reader.getByRole('heading', { name: 'Welcome' })).toBeTruthy()
    expect(reader.queryByText('Morning')).toBeNull()
    fireEvent.click(reader.getByRole('button', { name: '다음 페이지' }))
    expect(reader.container.querySelector('.rich-code-line')?.textContent).toBe('    let x = 1')
  })

  it('recognizes only the Drive fetch projection containing provider text and an empty structuredContent', () => {
    const url = 'https://drive.google.com/file/d/demo/view'
    const file = {
      id: 'demo', title: 'Notes', display_title: 'Notes', display_url: url,
      content: 'hello', mime_type: 'text/plain', structuredContent: {},
    }
    const reader = view('googledrive_fetch', file, { url })
    expect(reader.getByText('hello')).toBeTruthy()
    expect(reader.getByRole('link', { name: 'Notes' }).getAttribute('href')).toBe(url)
    const read = (raw: unknown, input?: unknown) => connectorResult('googledrive_fetch', JSON.stringify(raw), input)
    const native = { ...file, url, file_uri: null, b64_string: null, parent_ids: ['root'], is_empty: false }
    expect(connectorResult('googledrive_fetch', 'structuredContent: ' + JSON.stringify(native))).toEqual(read(file))
    expect(read({ resultType: 'complete', content: [], structuredContent: native })).toEqual(read(file))
    expect(read(file, { url: url.replace('demo', 'other') })).toBeNull()
    expect(read(file, { download_raw_file: true })).toBeNull()
    expect(read({ jsonrpc: '2.0', id: 1, result: file })).toBeNull()
    expect(connectorResult('docs_read_document', JSON.stringify(file))).toBeNull()
    for (const fields of [
      { title: undefined }, { display_title: null }, { display_url: 42 }, { id: 'other' },
      { url: url.replace('demo', 'other') }, { display_url: 'https://drive.google.com/drive/folders/demo' },
      { structuredContent: { unrelated: true } }, { structuredContent: [] }, { structuredContent: null },
      { isError: false }, { isError: true }, { resultType: 'input_required' }, { resultType: 'complete' },
      { error: 'failed' }, { partial: true }, { annotations: { audience: ['assistant'] } }, { _meta: {} },
      { content: 42 }, { content: '[REDACTED]' }, { content: 'ghp_' + 'x'.repeat(36) },
      { file_uri: { file_id: 'demo' } }, { b64_string: 'YWJj' }, { is_empty: true },
      { mime_type: 'application/vnd.google-apps.folder' }, { mime_type: 'application/octet-stream' },
      { mimeType: 'image/png' }, { parent_ids: [23] },
    ]) expect(read({ ...file, ...fields })).toBeNull()
  })

  it.each([null, undefined])('keeps an extensionless Drive revision with mimeType %s as literal text', mimeType => {
    const revision = { title: 'Plan', fileId: 'demo', revisionId: 'r1', content: '## hello', mimeType }
    const reader = view('googledrive_fetch_file_revision', revision, { fileId: 'demo', revisionId: 'r1' })
    expect(reader.getByText('## hello')).toBeTruthy()
    expect(reader.queryByRole('link')).toBeNull()
    const read = (raw: unknown, input?: unknown) => connectorResult('googledrive_fetch_file_revision', JSON.stringify(raw), input)
    expect(read(revision, { fileId: 'other' })).toBeNull()
    expect(read(revision, { revisionId: 'r2' })).toBeNull()
    for (const fields of [
      { fileId: undefined }, { revisionId: undefined }, { title: 'Plan.png' },
      { url: 'https://drive.google.com/file/d/other/view' }, { mimeType: false }, { mimeType: '' },
      { mimeType: 'application/vnd.google-apps.folder' }, { mimeType: 'application/octet-stream' },
      { content: 'abc\u0000xyz' }, { b64_string: 'YWJj' }, { file_uri: {} }, { truncated: true },
      { annotations: { audience: ['assistant'] } },
    ]) expect(read({ ...revision, ...fields })).toBeNull()
  })

  it('requires the requested Drive file and revision and keeps a historical version separate from current navigation', () => {
    const url = 'https://drive.google.com/file/d/demo/view'
    const file = { id: 'demo', display_title: 'Notes.md', content: '## Door', mime_type: 'text/markdown', display_url: url }
    const current = view('googledrive_fetch', { structuredContent: file }, { url })
    expect(current.getByRole('link', { name: 'Notes.md' }).getAttribute('href')).toBe(url)
    expect(current.getByRole('heading', { name: 'Door' })).toBeTruthy()
    current.unmount()
    const old = { fileId: 'demo', title: 'Notes.md', mimeType: 'text/plain', revisionId: 'r1', content: '## Hall', url }
    const revision = view('googledrive_fetch_file_revision', old, JSON.stringify({ fileId: url, revisionId: 'r1' }))
    expect(revision.getByRole('heading', { name: 'Hall' })).toBeTruthy()
    expect(revision.queryByRole('link')).toBeNull()
    expect(connectorResult('googledrive_fetch_file_revision', JSON.stringify(old), { revisionId: 'r2' })).toBeNull()
    expect(connectorResult('googledrive_fetch', JSON.stringify(file), { url: url.replace('demo', 'other') })).toBeNull()
    for (const flags of [{ file_uri: { download_url: url } }, { b64_string: 'YWJj' }, { truncated: true },
      { mime_type: 'application/vnd.google-apps.folder' }]) {
      expect(connectorResult('googledrive_fetch', JSON.stringify({ ...file, ...flags }))).toBeNull()
    }
  })
})
