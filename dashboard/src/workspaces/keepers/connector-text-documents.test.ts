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
