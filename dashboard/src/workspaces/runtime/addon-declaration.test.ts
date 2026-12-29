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

describe('declaration wire', () => {
  it('reads a receipt and says when the server could not confirm the write', () => {
    const receipt = (write: Record<string, unknown>) =>
      decodeDeclarationReceipt({ document: document('id = "quiz"\n'), write, application: 'pending_reconciliation' })
    expect(receipt({ state: 'saved', durability: 'durable', detail: null })).toMatchObject({
      state: 'saved', unconfirmed: null, document: { fileName: 'quiz.toml', sourceRevision: 'a'.repeat(64), enabled: true, messages: [] },
    })
    expect(receipt({ state: 'unchanged', durability: 'unconfirmed', detail: 'fsync failed' }).unconfirmed).toBe('fsync failed')
    expect(receipt({ state: 'removed', durability: 'durable', owner_recheck_required: true })).toMatchObject({
      state: 'removed', unconfirmed: null, ownerRecheckRequired: true,
    })
    expect(() => receipt({ state: 'queued', durability: 'durable', detail: null })).toThrow()
  })
})

describe('decodeDeclarationDocument', () => {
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
