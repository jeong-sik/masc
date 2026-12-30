import { describe, expect, it } from 'vitest'
import { decodeDeclarationDocument, decodeDeclarationReceipt, enabledToGoBy } from './addon-declaration'

const document = (sourceText: string, overrides: Record<string, unknown> = {}) => ({
  file_name: 'quiz.toml', source_path: '/cfg/lane-addons/quiz.toml', source_text: sourceText,
  source_revision: 'a'.repeat(64), desired_revision: null, validation: { valid: true, messages: [] },
  enabled: true, run_id: 'quiz', binding: { sources: [] },
  ...overrides,
})

describe('enabledToGoBy', () => {
  const file = (enabled: boolean | null, revision: string) =>
    decodeDeclarationDocument(document('id = "q"\n', { enabled, source_revision: revision }), 'test')

  it('goes by the server loader reading when the file is ahead of the list, and by the list otherwise', () => {
    // No file read yet: the list.
    expect(enabledToGoBy(null, 'r0', true)).toBe(true)
    // The file is ahead of what the server applied: the file's loader reading.
    expect(enabledToGoBy(file(false, 'r1'), 'r0', true)).toBe(false)
    expect(enabledToGoBy(file(true, 'r1'), 'r0', false)).toBe(true)
    // The server read this very file: the list stands.
    expect(enabledToGoBy(file(false, 'r1'), 'r1', true)).toBe(true)
    // Ahead, and the loader refused the file (enabled = null): the list.
    expect(enabledToGoBy(file(null, 'r1'), 'r0', true)).toBe(true)
    expect(enabledToGoBy(file(null, 'r1'), 'r0', false)).toBe(false)
    // A list that carries no revision cannot say it read the file.
    expect(enabledToGoBy(file(false, 'r1'), null, true)).toBe(false)
  })
})

describe('declaration receipts', () => {
  const oldText = 'id = "quiz"\n'
  const newText = oldText + 'enabled = false\n'
  const from = decodeDeclarationDocument(document(oldText), 'test')
  const change = { mode: 'save', from, sourceText: newText } as const
  const saved = document(newText, { source_revision: 'b'.repeat(64), enabled: false })
  const posted = (doc: unknown, overrides: Record<string, unknown> = {}) => ({
    document: doc, application: 'pending_reconciliation',
    write: { state: 'saved', durability: 'durable', detail: null, owner_recheck_required: false, ...overrides },
  })

  it('accepts create, save, no change and removal of the original unparseable file', () => {
    expect(decodeDeclarationReceipt(posted(saved, { state: 'created' }),
      { mode: 'create', fileName: 'quiz.toml', sourceText: newText }).kind).toBe('confirmed')
    expect(decodeDeclarationReceipt(posted(saved), change)).toMatchObject({
      kind: 'confirmed', state: 'saved', document: { sourceText: newText, sourceRevision: 'b'.repeat(64) },
    })
    expect(decodeDeclarationReceipt(posted(document(oldText), { state: 'unchanged' }),
      { ...change, sourceText: oldText }).kind).toBe('confirmed')
    const broken = document('id = [', { validation: { valid: false, messages: ['invalid id'] },
      installation_id: null, binding: null, enabled: null, run_id: null })
    expect(decodeDeclarationReceipt(posted(broken, { state: 'removed' }),
      { mode: 'remove', from: decodeDeclarationDocument(broken, 'test') }).kind).toBe('confirmed')
  })

  it('refuses the wrong file, operation, contents, revision, validation or application result', () => {
    for (const raw of [
      posted({ ...saved, file_name: 'else.toml' }),
      posted({ ...saved, source_path: '/else/quiz.toml' }),
      posted({ ...saved, source_text: oldText }),
      posted({ ...saved, source_revision: from.sourceRevision }),
      posted({ ...saved, validation: { valid: false, messages: ['invalid'] } }),
      posted(saved, { state: 'removed' }), posted(saved, { state: 'unchanged' }),
      posted(saved, { durability: 'durable', detail: 'uncertain' }),
      posted(saved, { durability: 'unconfirmed' }),
      posted(null), { ...posted(saved), application: 'applied' }, { ...posted(saved), error: 'failed' },
    ]) expect(() => decodeDeclarationReceipt(raw, change)).toThrow()
    expect(() => decodeDeclarationReceipt(posted(saved), {
      mode: 'create', fileName: 'quiz.toml', sourceText: newText,
    })).toThrow()
    expect(() => decodeDeclarationReceipt(posted(saved, { state: 'removed' }), { mode: 'remove', from })).toThrow()
    expect(() => decodeDeclarationReceipt(posted({ ...saved, source_text: oldText }, { state: 'removed' }),
      { mode: 'remove', from })).toThrow()
  })

  it('does not hand an uncertain or withheld publication to a caller as a confirmed document', () => {
    for (const raw of [
      posted(saved, { durability: 'unconfirmed', detail: 'fsync failed' }),
      posted(saved, { owner_recheck_required: true }),
      posted(null, { owner_recheck_required: true, durability: 'unconfirmed' }),
    ]) {
      const result = decodeDeclarationReceipt(raw, change)
      expect(result.kind).toBe('recheck')
      expect(result).not.toHaveProperty('document')
    }
  })
})

describe('decodeDeclarationDocument', () => {
  it('ties a read to one direct TOML file at the requested path', () => {
    const read = (overrides: Record<string, unknown>) => decodeDeclarationDocument(
      document('id = "quiz"', overrides), 'read', '/cfg/lane-addons/quiz.toml')
    expect(read({}).fileName).toBe('quiz.toml')
    expect(() => read({ source_path: '/elsewhere/quiz.toml' })).toThrow()
    expect(() => read({ file_name: 'other.toml' })).toThrow()
    expect(() => read({ source_revision: '' })).toThrow()
    expect(() => decodeDeclarationDocument(document('', { file_name: 'file', source_path: 'file' }), 'read')).toThrow()
  })

  it('keeps saved webhook ports distinct from an unavailable projection', () => {
    const ports = [
      { id: 'alerts', direction: 'inbound', port: 'received' },
      { id: 'report', direction: 'outbound', port: 'send' },
    ]
    const read = (webhook_ports: unknown) => decodeDeclarationDocument(document('', { webhook_ports }), 'test').webhookPorts
    expect(read(ports)).toEqual(ports)
    expect(read([])).toEqual([])
    expect(read(null)).toBeNull()
    expect(decodeDeclarationDocument(document(''), 'test').webhookPorts).toBeNull()
    expect(() => read([{ ...ports[0], direction: 'other' }])).toThrow()
    expect(() => read([{ id: 'missing', direction: 'outbound' }])).toThrow()
  })

  it('reads enabled, run_id, and binding the server loader read from the text', () => {
    const decoded = decodeDeclarationDocument(
      document('id = "quiz"\n', { enabled: false, binding: { sources: [{ source_id: 'a', kind: 'msx_capture' }] } }),
      'test',
    )
    expect(decoded.enabled).toBe(false)
    expect(decoded.runId).toBe('quiz')
    expect(decoded.binding).toEqual({ sources: [{ source_id: 'a', kind: 'msx_capture' }] })
  })

  it('reads enabled, run_id, and binding as null for a text the loader refuses', () => {
    const decoded = decodeDeclarationDocument(document('id = [', { enabled: null, run_id: null, binding: null }), 'test')
    expect(decoded.enabled).toBeNull()
    expect(decoded.runId).toBeNull()
    expect(decoded.binding).toBeNull()
  })

  it('refuses a document that leaves enabled, run_id, or binding out or sends the wrong type', () => {
    const { enabled: _enabled, ...withoutEnabled } = document('id = "quiz"\n')
    const { run_id: _runId, ...withoutRun } = document('id = "quiz"\n')
    const { binding: _binding, ...withoutBinding } = document('id = "quiz"\n')
    expect(() => decodeDeclarationDocument(withoutEnabled, 'test')).toThrow(/enabled/)
    expect(() => decodeDeclarationDocument(withoutRun, 'test')).toThrow(/run_id/)
    expect(() => decodeDeclarationDocument(withoutBinding, 'test')).toThrow(/binding/)
    expect(() => decodeDeclarationDocument(document('id = "quiz"\n', { enabled: 'yes' }), 'test')).toThrow(/enabled/)
    expect(() => decodeDeclarationDocument(document('id = "quiz"\n', { enabled: 1 }), 'test')).toThrow(/enabled/)
    expect(() => decodeDeclarationDocument(document('id = "quiz"\n', { run_id: 7 }), 'test')).toThrow(/run_id/)
    expect(() => decodeDeclarationDocument(document('id = "quiz"\n', { binding: [] }), 'test')).toThrow(/binding/)
  })
})
