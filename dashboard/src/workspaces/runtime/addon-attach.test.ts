import { describe, expect, it } from 'vitest'
import { EMPTY_BINDING_TEXT, decodePackagePreview, parseBindingText } from './addon-attach'

const manifestPath = '/w/.masc/packages/workspace-curator-0.1.7/lane.toml'

const impact = { complete: true, items: [{ kind: 'output', name: 'recap', detail: null, effect: 'provided' }] }

function preview(bindingSchema: unknown) {
  return {
    manifest_path: manifestPath,
    execution_revision: 'preview-version',
    impact,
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
      impact,
      package: { id: 'workspace-curator', revision: '0.1.7', title: 'Workspace curator', binding_schema: schema },
      execution: { kind: 'container', imageIssue: null },
    })
  })

  it('reads a package without a schema as null', () => {
    expect(decodePackagePreview(preview(null)).package.binding_schema).toBeNull()
  })

  it('refuses an absent impact and unknown changes instead of claiming the package has no effects', () => {
    const pack = preview(null)
    const item = { kind: 'action', name: 'route', detail: null, effect: 'provided' }
    expect(() => decodePackagePreview({ ...pack, impact: undefined })).toThrow()
    for (const change of [{ kind: 'next-kind' }, { effect: 'next-effect' }, { detail: false }, { name: '' }]) {
      const invalid = { complete: true, items: [{ ...item, ...change }] }
      expect(() => decodePackagePreview({ ...pack, impact: invalid })).toThrow()
    }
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

  it('requires the image inspection for a container and distinguishes a host process', () => {
    const answer = preview(null)
    for (const execution of [
      { kind: 'remote' }, { kind: 'container' },
      { kind: 'container', image: { state: 'unverified', detail: '   ' } },
    ]) expect(() => decodePackagePreview({ ...answer, execution })).toThrow()
    expect(decodePackagePreview({ ...answer, execution: { kind: 'host_process' } }).execution)
      .toEqual({ kind: 'host_process', imageIssue: null })
  })
})
