import { describe, expect, it } from 'vitest'
import { decodeDeclarationReceipt, enabledOf, pendingWrites, withEnabled, type DeclarationWrites } from './addon-declaration'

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

describe('pendingWrites', () => {
  it('keeps a write until the list shows another revision than it showed at the write', () => {
    const writes: DeclarationWrites = new Map([
      ['a', { enabled: false, listedRevision: 'r0' }],
      ['b', { enabled: true, listedRevision: 'r5' }],
    ])
    // Nothing moved: the same map, so a caller can tell there is nothing to store.
    expect(pendingWrites(writes, new Map([['a', 'r0'], ['b', 'r5']]))).toBe(writes)
    expect([...pendingWrites(writes, new Map([['a', 'r1'], ['b', 'r5']])).keys()]).toEqual(['b'])
    // A module the list no longer has is over too.
    expect([...pendingWrites(writes, new Map([['a', 'r0']])).keys()]).toEqual(['a'])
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
