import { describe, expect, it } from 'vitest'
import { decodeDeclarationDocument, decodeDeclarationReceipt, enabledOf, enabledToGoBy, withEnabled } from './addon-declaration'

const document = (sourceText: string) => ({
  file_name: 'quiz.toml', source_path: '/cfg/lane-addons/quiz.toml', source_text: sourceText,
  source_revision: 'a'.repeat(64), desired_revision: null, validation: { valid: true, messages: [] },
})

describe('withEnabled', () => {
  it('changes the value in place and keeps the comment, the order and the line endings', () => {
    const text = '# quiz\nid = "quiz"\nenabled = true  # on for the demo\r\nrun_id = "quiz"\n\n[binding]\nsources = []\n'
    expect(withEnabled(text, false)).toEqual({
      ok: true,
      value: '# quiz\nid = "quiz"\nenabled = false  # on for the demo\r\nrun_id = "quiz"\n\n[binding]\nsources = []\n',
    })
  })

  it('reads a missing key as enabled: turning on changes nothing, turning off adds the key before any table', () => {
    const text = 'id = "quiz"\n\n[binding]\nsources = []\n'
    expect(withEnabled(text, true)).toEqual({ ok: true, value: text })
    expect(withEnabled(text, false)).toEqual({ ok: true, value: `enabled = false\n${text}` })
  })

  it('leaves a key of the same name inside a table alone', () => {
    const text = 'id = "quiz"\n\n[exact_outputs.grade]\nenabled = true\n'
    expect(withEnabled(text, false)).toEqual({ ok: true, value: `enabled = false\n${text}` })
  })

  it('follows an array that is still open: its rows are no tables, and the key after it is the one it changes', () => {
    const text = 'id = "quiz"\nmatrix = [\n  [1, 2],\n  ["enabled = true]", 3], # ]\n]\nenabled = false\n\n[binding]\nsources = []\n'
    expect(enabledOf(text)).toEqual({ ok: true, value: false })
    expect(withEnabled(text, true)).toEqual({ ok: true, value: text.replace('enabled = false', 'enabled = true') })
    expect(withEnabled(text, false)).toEqual({ ok: true, value: text })
  })

  it('keeps a byte-order mark first when it adds the key', () => {
    expect(withEnabled('﻿id = "quiz"\n', false)).toEqual({ ok: true, value: '﻿enabled = false\nid = "quiz"\n' })
  })

  it('refuses a text it cannot read with certainty', () => {
    expect(withEnabled('id = "q"\n"enabled" = true\n', false).ok).toBe(false)
    expect(withEnabled('id = "q"\nenabled = "yes"\n', false).ok).toBe(false)
    expect(withEnabled('enabled = true\nenabled = false\n', false).ok).toBe(false)
    expect(withEnabled('note = """\nenabled = true\n"""\n', false).ok).toBe(false)
  })
})

describe('enabledOf', () => {
  it('reads the top-level key, a missing key as enabled, and refuses a form it does not edit', () => {
    expect(enabledOf('id = "q"\nenabled = false # off\r\n')).toEqual({ ok: true, value: false })
    expect(enabledOf('id = "q"\n\n[exact_outputs.grade]\nenabled = false\n')).toEqual({ ok: true, value: true })
    expect(enabledOf('id = "q"\nenabled = "no"\n').ok).toBe(false)
  })
})

describe('enabledToGoBy', () => {
  const file = (sourceText: string, revision: string) =>
    decodeDeclarationDocument({ ...document(sourceText), source_revision: revision }, 'test')

  it('goes by the file where it is ahead of the list, and by the list where the server has read that file', () => {
    // No file read yet: the list.
    expect(enabledToGoBy(null, 'r0', true)).toBe(true)
    // The file is ahead of what the server read: the file.
    expect(enabledToGoBy(file('id = "q"\nenabled = false\n', 'r1'), 'r0', true)).toBe(false)
    // The server read this very file. Its reading stands even where this would read the text otherwise.
    expect(enabledToGoBy(file('id = "q"\n"en\\u0061bled" = false\n', 'r1'), 'r1', false)).toBe(false)
    // Ahead, in a form this does not read: the list.
    expect(enabledToGoBy(file('id = "q"\n"enabled" = false\n', 'r1'), 'r0', true)).toBe(true)
    // A list that carries no revision cannot say it read the file.
    expect(enabledToGoBy(file('id = "q"\nenabled = false\n', 'r1'), null, true)).toBe(false)
  })
})

describe('declaration wire', () => {
  it('reads a receipt and says when the server could not confirm the write', () => {
    const receipt = (write: Record<string, unknown>) =>
      decodeDeclarationReceipt({ document: document('id = "quiz"\n'), write, application: 'pending_reconciliation' })
    expect(receipt({ state: 'saved', durability: 'durable', detail: null })).toMatchObject({
      state: 'saved', unconfirmed: null, document: { fileName: 'quiz.toml', sourceRevision: 'a'.repeat(64), messages: [] },
    })
    expect(receipt({ state: 'unchanged', durability: 'unconfirmed', detail: 'fsync failed' }).unconfirmed).toBe('fsync failed')
    expect(() => receipt({ state: 'queued', durability: 'durable', detail: null })).toThrow()
  })
})
