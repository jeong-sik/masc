import { describe, expect, it } from 'vitest'
import { connectorResult } from './connector-results'

const uri = 'attachment:document'
const reference = 'MCP resource reference: ' + JSON.stringify({ uri, mimeType: 'text/markdown' })
const sdk = { content: [{ type: 'resource', resource: { uri, text: '# Private note', mimeType: 'text/markdown' } }] }
const drive = { id: 'note', display_title: 'note.md', mime_type: 'text/markdown', content: 'Private' }

describe('Resource boundaries in Keeper projections', () => {
  it('does not treat the text following a flattened resource as another result envelope', () => {
    for (const [tool, value] of [
      ['docs_read_document', sdk],
      ['googledrive_fetch', drive],
      ['github_fetch_file', { display_title: 'note.md', encoding: 'utf-8', content: '# Private note' }],
    ] as const) {
      const body = JSON.stringify(value)
      expect(connectorResult(tool, body)?.kind).toBe('document')
      expect(connectorResult(tool, reference + '\n' + body)).toBeNull()
      expect(connectorResult(tool, 'Summary\n' + reference + '\nstructuredContent: ' + body)).toBeNull()
    }
  })

  it('requires a Drive file record even when a message embeds readable text', () => {
    const content = JSON.stringify(sdk)
    for (const fields of [
      { annotations: { audience: ['assistant'] } }, { mimeType: 'image/jpeg' }, { mime_type: false }, { content: 'part\0part' },
    ]) expect(connectorResult('googledrive_fetch', JSON.stringify({ ...drive, ...fields }))).toBeNull()
    const url = 'https://drive.google.com/file/d/note/view'
    expect(connectorResult('googledrive_fetch', content, { url, download_raw_file: true })).toBeNull()
    expect(connectorResult('googledrive_fetch_file_revision', content, { fileId: 'note', revisionId: 'r1' })).toBeNull()
  })

  it('keeps explicit envelope audiences and literal resource markers inside trusted document fields separate', () => {
    const content = [{ ...sdk.content[0], annotations: { audience: ['assistant'] } }]
    expect(connectorResult('docs_read_document', JSON.stringify({ content }))).toBeNull()
    const text = reference + '\nExample'
    const page = connectorResult('docs_read_document', JSON.stringify({ title: 'Notes', markdown: text }))
    expect(page).toMatchObject({ kind: 'document', pages: [{ text }] })
  })
})
