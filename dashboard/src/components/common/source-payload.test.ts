import { describe, expect, it } from 'vitest'
import { parseCodeLanguageTag } from './code-highlighter'
import {
  PATH_LANGUAGE_EXTENSIONS,
  decodeSourcePayload,
  editBody,
  languageTagOfPath,
  sourceBody,
  sourceLines,
} from './source-payload'

const json = (value: unknown) => JSON.stringify(value)

describe('decodeSourcePayload', () => {
  it('reads a Read result as file text numbered from its offset, keeping the other fields in order', () => {
    const decoded = decodeSourcePayload(json({
      ok: true,
      path: 'lib/a.ml',
      bytes: 12,
      offset: 40,
      content: 'let x = 1\n',
      via: 'sandbox',
    }))
    expect(decoded).toEqual({
      source: { kind: 'file_text', path: 'lib/a.ml', firstLine: 40, text: 'let x = 1\n' },
      rest: [['ok', true], ['path', 'lib/a.ml'], ['bytes', 12], ['offset', 40], ['via', 'sandbox']],
    })
  })

  it('reads an Edit input as an edit and drops both texts from the other fields', () => {
    const decoded = decodeSourcePayload(json({
      file_path: 'q.sql',
      old_string: '-- a',
      new_string: '-- b',
      replace_all: false,
    }))
    expect(decoded).toEqual({
      source: { kind: 'file_edit', path: 'q.sql', oldText: '-- a', newText: '-- b' },
      rest: [['file_path', 'q.sql'], ['replace_all', false]],
    })
  })

  it('reads a Write input as file text with no line numbers', () => {
    expect(decodeSourcePayload(json({ file_path: 'a.ts', content: 'x' }))?.source)
      .toEqual({ kind: 'file_text', path: 'a.ts', firstLine: null, text: 'x' })
  })

  it('names the file by file_path before path', () => {
    expect(decodeSourcePayload(json({ file_path: 'a.ml', path: 'b.ts', content: 'x' }))?.source.path).toBe('a.ml')
  })

  it('falls back to content when only one side of an edit is present', () => {
    expect(decodeSourcePayload(json({ path: 'a.ml', old_string: 'x', content: 'y' }))?.source)
      .toEqual({ kind: 'file_text', path: 'a.ml', firstLine: null, text: 'y' })
  })

  it('numbers no rows for an offset that is not a line number', () => {
    for (const offset of [0, -3, 1.5, '4', null]) {
      expect(decodeSourcePayload(json({ path: 'a.ml', offset, content: 'x' }))?.source)
        .toMatchObject({ kind: 'file_text', firstLine: null })
    }
  })

  it.each([
    ['no path', json({ content: 'x' })],
    ['a non-string path', json({ path: 3, content: 'x' })],
    ['no text', json({ path: 'a.ml', bytes: 3 })],
    ['empty content', json({ path: 'a.ml', content: '' })],
    ['non-string content', json({ path: 'a.ml', content: { lines: [] } })],
    ['an array', json([{ path: 'a.ml', content: 'x' }])],
    ['plain text', 'path: a.ml'],
    ['truncated JSON', '{"path":"a.ml","content":"x'],
  ])('refuses %s', (_label, raw) => {
    expect(decodeSourcePayload(raw)).toBeNull()
  })
})

describe('languageTagOfPath', () => {
  it('names a tag the highlighter reads for every extension it knows', () => {
    for (const extension of PATH_LANGUAGE_EXTENSIONS) {
      const tag = languageTagOfPath(`dir/file.${extension}`)
      expect(tag).toBe(extension)
      expect(parseCodeLanguageTag(tag!)).not.toBeNull()
    }
  })

  it('reads the extension of the file name, case-insensitively', () => {
    expect(languageTagOfPath('lib/A.ML')).toBe('ml')
    expect(languageTagOfPath('a.test.ts')).toBe('ts')
  })

  it.each(['Makefile', '.bashrc', 'dir.ml/README', 'notes.txt'])('names no language for %s', (path) => {
    expect(languageTagOfPath(path)).toBeNull()
  })
})

describe('sourceBody', () => {
  it('ends the last line at the final newline and reads CRLF as LF', () => {
    expect(sourceBody('a\r\nb\r\n')).toBe('a\nb')
    expect(sourceLines(sourceBody('a\nb\n'))).toEqual(['a', 'b'])
    expect(sourceLines(sourceBody('a\n\n'))).toEqual(['a', ''])
    expect(sourceLines(sourceBody(''))).toEqual([])
    expect(sourceLines(sourceBody('\n'))).toEqual([])
  })
})

describe('editBody', () => {
  it('keeps a newline at the end of an edit as an empty row', () => {
    expect(sourceLines(editBody('x\r\n'))).toEqual(['x', ''])
    expect(sourceLines(editBody('x'))).toEqual(['x'])
    expect(sourceLines(editBody('\n'))).toEqual(['', ''])
    expect(sourceLines(editBody(''))).toEqual([])
  })
})
