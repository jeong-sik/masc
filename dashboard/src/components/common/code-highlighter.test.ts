// @vitest-environment happy-dom

import { describe, expect, it } from 'vitest'
import { parseCodeLanguageTag, tokenClassName, tokenizeCodeLines } from './code-highlighter'

describe('code-highlighter', () => {
  it('parses all 11 supported languages plus diff:<lang> strictly', () => {
    expect(parseCodeLanguageTag('ocaml')).toEqual({ kind: 'base', lang: 'ocaml' })
    expect(parseCodeLanguageTag('ml')).toEqual({ kind: 'base', lang: 'ocaml' })
    expect(parseCodeLanguageTag('bash')).toEqual({ kind: 'base', lang: 'bash' })
    expect(parseCodeLanguageTag('json')).toEqual({ kind: 'base', lang: 'json' })
    expect(parseCodeLanguageTag('yaml')).toEqual({ kind: 'base', lang: 'yaml' })
    expect(parseCodeLanguageTag('toml')).toEqual({ kind: 'base', lang: 'toml' })
    expect(parseCodeLanguageTag('sql')).toEqual({ kind: 'base', lang: 'sql' })
    expect(parseCodeLanguageTag('ts')).toEqual({ kind: 'base', lang: 'c_like' })
    expect(parseCodeLanguageTag('py')).toEqual({ kind: 'base', lang: 'python' })
    expect(parseCodeLanguageTag('css')).toEqual({ kind: 'base', lang: 'css' })
    expect(parseCodeLanguageTag('md')).toEqual({ kind: 'base', lang: 'markdown' })
    expect(parseCodeLanguageTag('diff')).toEqual({ kind: 'diff', inner: null })
    expect(parseCodeLanguageTag('diff:ocaml')).toEqual({ kind: 'diff', inner: 'ocaml' })
    expect(parseCodeLanguageTag('unknown-lang')).toBeNull()
  })

  it('tokenizes nested OCaml comments, keywords, constructors, and strings across lines', () => {
    const rows = tokenizeCodeLines(
      '(* outer (* inner *) *)\nlet x = Some "hi"',
      parseCodeLanguageTag('ocaml'),
    )
    expect(rows).toHaveLength(2)
    expect(rows[0]).toEqual([{ text: '(* outer (* inner *) *)', kind: 'comment' }])
    expect(rows[1]?.some((t) => t.kind === 'keyword' && t.text === 'let')).toBe(true)
    expect(rows[1]?.some((t) => t.kind === 'type' && t.text === 'Some')).toBe(true)
    expect(rows[1]?.some((t) => t.kind === 'string' && t.text === '"hi"')).toBe(true)
  })

  it('distinguishes JSON keys, strings, numbers, literals, and punctuation', () => {
    const rows = tokenizeCodeLines('{"ok": true, "n": 42, "v": "str"}', parseCodeLanguageTag('json'))
    const toks = rows[0] ?? []
    expect(toks.some((t) => t.kind === 'json_key' && t.text === '"ok"')).toBe(true)
    expect(toks.some((t) => t.kind === 'json_literal' && t.text === 'true')).toBe(true)
    expect(toks.some((t) => t.kind === 'json_number' && t.text === '42')).toBe(true)
    expect(toks.some((t) => t.kind === 'string' && t.text === '"str"')).toBe(true)
    expect(tokenClassName('keyword')).toBe('tok-kw')
    expect(tokenClassName('plain')).toBeNull()
  })

  it('tokenizes diff:ocaml with both diff prefix and inner OCaml syntax tokens', () => {
    const rows = tokenizeCodeLines(
      '@@ -1,1 +1,1 @@\n-let old = 1\n+let fresh = 2',
      parseCodeLanguageTag('diff:ocaml'),
    )
    expect(rows[0]?.[0]?.kind).toBe('diff_hunk')
    expect(rows[1]?.[0]).toEqual({ text: '-', kind: 'diff_del' })
    expect(rows[1]?.some((t) => t.kind === 'keyword' && t.text === 'let')).toBe(true)
    expect(rows[2]?.[0]).toEqual({ text: '+', kind: 'diff_add' })
    expect(rows[2]?.some((t) => t.kind === 'number' && t.text === '2')).toBe(true)
  })
})
