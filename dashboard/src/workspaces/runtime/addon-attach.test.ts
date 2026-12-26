import { describe, expect, it } from 'vitest'
import { EMPTY_BINDING_TEXT, decodePackagePreview, parseBindingText } from './addon-attach'

const manifestPath = '/w/.masc/packages/workspace-curator-0.1.7/lane.toml'

/** `package_preview_payload` as a 0.83.26 server answered it, cut to the fields the tab reads. */
function preview(bindingSchema: unknown) {
  return {
    manifest_path: manifestPath,
    execution_revision: 'preview-version',
    package: { id: 'workspace-curator', title: 'Workspace curator', revision: '0.1.7', binding_schema: bindingSchema },
    execution: { kind: 'container', image_name: 'masc-lane-workspace-curator:0.1.7', image: { state: 'available', digest: 'sha256:x' } },
  }
}

describe('parseBindingText', () => {
  it('starts from a binding with no observation sources', () => {
    expect(parseBindingText(EMPTY_BINDING_TEXT)).toEqual({ kind: 'binding', binding: { sources: [] } })
  })

  it('carries every field written, for the server to judge against the package schema', () => {
    expect(parseBindingText('{"sources": [], "language": "ko", "timezone": "Asia/Seoul"}')).toEqual({
      kind: 'binding',
      binding: { sources: [], language: 'ko', timezone: 'Asia/Seoul' },
    })
  })

  it('refuses text that is not JSON', () => {
    expect(parseBindingText('{"sources": [').kind).toBe('invalid')
  })

  it('refuses JSON that is not an object', () => {
    for (const text of ['[]', 'null', '"sources"', '3']) {
      expect(parseBindingText(text).kind).toBe('invalid')
    }
  })
})

describe('decodePackagePreview', () => {
  it('keeps the object schema the package gives', () => {
    const schema = { type: 'object', required: ['sources'] }
    expect(decodePackagePreview(preview(schema))).toEqual({
      manifest_path: manifestPath,
      execution_revision: 'preview-version',
      package: { id: 'workspace-curator', revision: '0.1.7', title: 'Workspace curator', binding_schema: schema },
      execution: { kind: 'container', imageIssue: null },
    })
  })

  it('reads a package without a schema as null', () => {
    expect(decodePackagePreview(preview(null)).package.binding_schema).toBeNull()
  })

  it('refuses a schema that is not an object or null', () => {
    expect(() => decodePackagePreview(preview('{"type":"object"}'))).toThrow(/binding_schema/)
    expect(() => decodePackagePreview(preview(undefined))).toThrow(/binding_schema/)
  })

  it('refuses an image state it does not know, and names it', () => {
    const answer = preview(null)
    const execution = { ...answer.execution, image: { state: 'pulling' } }
    expect(() => decodePackagePreview({ ...answer, execution })).toThrow(/pulling/)
  })
})
