import { describe, expect, it } from 'vitest'
import {
  decodeDeclarationDocument, decodeDeclarationReceipt, enabledOf, enabledToGoBy, runIdOf, withEnabled, withRunId,
} from './addon-declaration'

const document = (sourceText: string) => ({
  file_name: 'quiz.toml', source_path: '/cfg/lane-addons/quiz.toml', source_text: sourceText,
  source_revision: 'a'.repeat(64), desired_revision: null, validation: { valid: true, messages: [] },
  run_id: 'quiz', binding: { sources: [] },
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

describe('withRunId', () => {
  it('names another run in place and keeps the comment, the other lines and the line endings', () => {
    const text = 'id = "quiz"\nrun_id = "quiz"  # alone\r\nenabled = true\n\n[binding]\nsources = []\n'
    expect(runIdOf(text)).toEqual({ ok: true, value: 'quiz' })
    expect(withRunId(text, 'study')).toEqual({
      ok: true, value: 'id = "quiz"\nrun_id = "study"  # alone\r\nenabled = true\n\n[binding]\nsources = []\n',
    })
  })

  it('writes a name that needs escaping as a string TOML reads, and reads it back', () => {
    const moved = withRunId("run_id = 'old'\n", 'a "b" \\ c')
    expect(moved).toEqual({ ok: true, value: 'run_id = "a \\"b\\" \\\\ c"\n' })
    expect(runIdOf(moved.ok ? moved.value : '')).toEqual({ ok: true, value: 'a "b" \\ c' })
    // A literal string has no escapes: what stands between the quotes is the name.
    expect(runIdOf("run_id = 'a\\b'  # literal\n")).toEqual({ ok: true, value: 'a\\b' })
  })

  it('refuses a blank name, a control character and a text it cannot read with certainty', () => {
    expect(withRunId('run_id = "a"\n', '  ').ok).toBe(false)
    expect(withRunId('run_id = "a"\n', 'a\nb').ok).toBe(false)
    // A declaration must name its run: a text that does not is not given one here.
    expect(withRunId('id = "q"\n', 'b').ok).toBe(false)
    expect(withRunId('"run_id" = "a"\n', 'b').ok).toBe(false)
    expect(withRunId('run_id = "a"\nrun_id = "b"\n', 'c').ok).toBe(false)
    expect(withRunId('run_id = """a"""\n', 'b').ok).toBe(false)
    expect(withRunId('run_id = 7\n', 'b').ok).toBe(false)
    // The key of the same name inside a table is not the declaration's run.
    expect(withRunId('id = "q"\n\n[binding]\nrun_id = "a"\n', 'b').ok).toBe(false)
    // An escape JSON does not have is not read here, nor one TOML does not have: `\\/`, and a surrogate.
    expect(runIdOf('run_id = "a\\e"\n').ok).toBe(false)
    expect(runIdOf('run_id = "a\\/b"\n').ok).toBe(false)
    expect(runIdOf('run_id = "\\ud83d\\ude00"\n').ok).toBe(false)
    expect(runIdOf('run_id = "\\u00e9"\n')).toEqual({ ok: true, value: 'é' })
    // Half of a surrogate pair cannot be written; a whole pair is written as it is.
    expect(withRunId('run_id = "a"\n', 'a\ud83d').ok).toBe(false)
    expect(withRunId('run_id = "a"\n', 'a\ud83d\ude00')).toEqual({ ok: true, value: 'run_id = "a\ud83d\ude00"\n' })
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

describe('decodeDeclarationDocument', () => {
  it('reads the run and the binding the server\'s loader read from the text', () => {
    const decoded = decodeDeclarationDocument({ ...document('id = "quiz"\n'), binding: { sources: [{ source_id: 'a', kind: 'msx_capture' }] } }, 'test')
    expect(decoded.runId).toBe('quiz')
    expect(decoded.binding).toEqual({ sources: [{ source_id: 'a', kind: 'msx_capture' }] })
  })

  it('reads both as null for a text the loader refuses', () => {
    const decoded = decodeDeclarationDocument({ ...document('id = ['), run_id: null, binding: null }, 'test')
    expect(decoded.runId).toBeNull()
    expect(decoded.binding).toBeNull()
  })

  it('refuses a document that leaves either out or sends another kind of value', () => {
    const { run_id: _runId, ...withoutRun } = document('id = "quiz"\n')
    const { binding: _binding, ...withoutBinding } = document('id = "quiz"\n')
    expect(() => decodeDeclarationDocument(withoutRun, 'test')).toThrow(/run_id/)
    expect(() => decodeDeclarationDocument(withoutBinding, 'test')).toThrow(/binding/)
    expect(() => decodeDeclarationDocument({ ...document('id = "quiz"\n'), run_id: 7 }, 'test')).toThrow(/run_id/)
    expect(() => decodeDeclarationDocument({ ...document('id = "quiz"\n'), binding: [] }, 'test')).toThrow(/binding/)
  })
})
