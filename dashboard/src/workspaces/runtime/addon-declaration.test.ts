import { describe, expect, it } from 'vitest'
import { decodeDeclarationReceipt, withEnabled } from './addon-declaration'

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

  it('refuses a text it cannot read with certainty', () => {
    expect(withEnabled('id = "q"\n"enabled" = true\n', false).ok).toBe(false)
    expect(withEnabled('id = "q"\nenabled = "yes"\n', false).ok).toBe(false)
    expect(withEnabled('enabled = true\nenabled = false\n', false).ok).toBe(false)
    expect(withEnabled('note = """\nenabled = true\n"""\n', false).ok).toBe(false)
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
