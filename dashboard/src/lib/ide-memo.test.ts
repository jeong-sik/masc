// @vitest-environment happy-dom

import { describe, expect, it } from 'vitest'
import {
  appendMemoSteerDraft,
  extractDiffIdeMemos,
  extractIdeMemos,
  formatCodeLineSteerDraft,
  formatDiffLineSteerDraft,
  formatMemoSteerDraft,
  parseIdeMemoBody,
  parseIdeMemoLine,
} from './ide-memo'

describe('parseIdeMemoBody', () => {
  it('parses plain comments and all closed-sum kinds matching lib/ide_memo/ide_memo.ml', () => {
    expect(parseIdeMemoBody('masc(alpha): x')).toEqual({
      author: 'alpha',
      kind: 'comment',
      text: 'x',
    })
    expect(parseIdeMemoBody('masc(alpha) comment: explicit plain')).toEqual({
      author: 'alpha',
      kind: 'comment',
      text: 'explicit plain',
    })
    expect(parseIdeMemoBody('masc(alpha) question: why not batch this')).toEqual({
      author: 'alpha',
      kind: 'question',
      text: 'why not batch this',
    })
    expect(parseIdeMemoBody('masc(alpha) decision: batch later')).toEqual({
      author: 'alpha',
      kind: 'decision',
      text: 'batch later',
    })
    expect(parseIdeMemoBody('masc(ci.bot-2) bookmark: start here')).toEqual({
      author: 'ci.bot-2',
      kind: 'bookmark',
      text: 'start here',
    })
    expect(parseIdeMemoBody('masc(a_1): see: this, and: that')).toEqual({
      author: 'a_1',
      kind: 'comment',
      text: 'see: this, and: that',
    })
    expect(parseIdeMemoBody('  masc(alpha):   padded\ttext  ')).toEqual({
      author: 'alpha',
      kind: 'comment',
      text: 'padded\ttext',
    })
  })

  it('rejects unknown kinds, invalid authors, empty text, and line-break/control chars', () => {
    expect(parseIdeMemoBody('masc(alpha) todo: unknown kind')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha) DECISION: uppercase kind')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha) extra words: nope')).toBeNull()
    expect(parseIdeMemoBody('masc(): empty author')).toBeNull()
    expect(parseIdeMemoBody('masc(al pha): space in author')).toBeNull()
    expect(parseIdeMemoBody('masc(a)): paren in author')).toBeNull()
    expect(parseIdeMemoBody('masc(a/b): slash in author')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha):   ')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha):')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha) missing colon')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha): one\ntwo')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha): one\rtwo')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha): null\x00byte')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha): del\x7fchar')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha): nel\u0085char')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha): ls\u2028char')).toBeNull()
    expect(parseIdeMemoBody('masc(alpha): ps\u2029char')).toBeNull()
  })
})

describe('parseIdeMemoLine', () => {
  it('strips all supported line and block comment syntaxes', () => {
    expect(parseIdeMemoLine('  // masc(ts-keeper) decision: keep linear stack')).toEqual({
      author: 'ts-keeper',
      kind: 'decision',
      text: 'keep linear stack',
    })
    expect(parseIdeMemoLine('\t# masc(py-keeper) question: retry on 429?')).toEqual({
      author: 'py-keeper',
      kind: 'question',
      text: 'retry on 429?',
    })
    expect(parseIdeMemoLine('-- masc(lua-keeper) bookmark: hot loop')).toEqual({
      author: 'lua-keeper',
      kind: 'bookmark',
      text: 'hot loop',
    })
    expect(parseIdeMemoLine('  (* masc(ocaml-dev) decision: closed sum *)  ')).toEqual({
      author: 'ocaml-dev',
      kind: 'decision',
      text: 'closed sum',
    })
    expect(parseIdeMemoLine('/* masc(c-dev): check alignment */')).toEqual({
      author: 'c-dev',
      kind: 'comment',
      text: 'check alignment',
    })
    expect(parseIdeMemoLine('<!-- masc(doc-bot) bookmark: section 4 -->')).toEqual({
      author: 'doc-bot',
      kind: 'bookmark',
      text: 'section 4',
    })
  })

  it('rejects non-comment lines, trailing code, and comment-breaking block bodies', () => {
    expect(parseIdeMemoLine('masc(alpha): bare body')).toBeNull()
    expect(parseIdeMemoLine('const x = 1 // masc(alpha): after code')).toBeNull()
    expect(parseIdeMemoLine('/// masc(alpha): doc comment extra slash')).toBeNull()
    expect(parseIdeMemoLine('(* masc(alpha): unclosed')).toBeNull()
    expect(parseIdeMemoLine('(* masc(alpha): ok *) trailing')).toBeNull()
    expect(parseIdeMemoLine('(*)')).toBeNull()
    expect(parseIdeMemoLine('(* masc(alpha): early *) closer *)')).toBeNull()
    expect(parseIdeMemoLine('(* masc(alpha): nested (* opener *)')).toBeNull()
    expect(parseIdeMemoLine('/* masc(alpha): early */ closer */')).toBeNull()
    expect(parseIdeMemoLine('/* masc(alpha): nested /* opener */')).toBeNull()
    expect(parseIdeMemoLine('<!-- masc(alpha): early --> closer -->')).toBeNull()
    expect(parseIdeMemoLine('<!-- masc(alpha): html --!> bang closer -->')).toBeNull()
    expect(parseIdeMemoLine('<!-- masc(alpha): nested <!-- opener -->')).toBeNull()
    expect(parseIdeMemoLine('<!-- masc(alpha): bang end --!>')).toBeNull()
    expect(parseIdeMemoLine('// masc(alpha): lone\rcr')).toBeNull()
  })
})

describe('extractIdeMemos and extractDiffIdeMemos', () => {
  it('extracts 1-based line memos from source with LF and CRLF', () => {
    const source = [
      'let x = 1',
      '  (* masc(ocaml-dev) decision: keep CAS check *)',
      '(* ordinary comment *)',
      '  // masc(reviewer) question: is epoch checked?',
      '// masc(bad): lone\rcarriage',
    ].join('\r\n')

    expect(extractIdeMemos(source)).toEqual([
      { line: 2, memo: { author: 'ocaml-dev', kind: 'decision', text: 'keep CAS check' } },
      { line: 4, memo: { author: 'reviewer', kind: 'question', text: 'is epoch checked?' } },
    ])
  })

  it('extracts memos from unified diff hunk rows while ignoring headers', () => {
    const diff = [
      '--- a/src/app.lua',
      '+++ b/src/app.lua',
      '@@ -10,3 +10,4 @@',
      ' -- masc(ctx-bot) bookmark: entry',
      '--- masc(old-bot) question: remove this?',
      '+-- masc(new-bot) decision: keep fast path',
      '+local x = 1',
      '\\ No newline at end of file',
    ].join('\n')

    expect(extractDiffIdeMemos(diff)).toEqual([
      {
        rowIndex: 3,
        oldLine: 10,
        newLine: 10,
        diffKind: 'ctx',
        memo: { author: 'ctx-bot', kind: 'bookmark', text: 'entry' },
      },
      {
        rowIndex: 4,
        oldLine: 11,
        newLine: null,
        diffKind: 'del',
        memo: { author: 'old-bot', kind: 'question', text: 'remove this?' },
      },
      {
        rowIndex: 5,
        oldLine: null,
        newLine: 11,
        diffKind: 'add',
        memo: { author: 'new-bot', kind: 'decision', text: 'keep fast path' },
      },
    ])
  })
})

describe('formatMemoSteerDraft and appendMemoSteerDraft', () => {
  it('formats steer snippets without triggering / or @ menus and preserves unsent text', () => {
    const snippet = formatMemoSteerDraft({
      path: 'lib/foo.ml',
      line: 42,
      memo: { author: 'ocaml-dev', kind: 'question', text: 'should this retry?' },
    })
    expect(snippet).toBe('[lib/foo.ml:42] (question · ocaml-dev): should this retry?\n→ ')
    expect(snippet.startsWith('[')).toBe(true)
    expect(snippet.endsWith('\n→ ')).toBe(true)

    expect(formatMemoSteerDraft({
      path: 'lib/foo.ml',
      line: null,
      memo: { author: 'ocaml-dev', kind: 'comment', text: 'note' },
    })).toBe('[lib/foo.ml] (comment · ocaml-dev): note\n→ ')

    expect(appendMemoSteerDraft('', snippet)).toBe(snippet)
    expect(appendMemoSteerDraft('   ', snippet)).toBe(snippet)
    expect(appendMemoSteerDraft('기존 질문 초안  \n', snippet)).toBe(`기존 질문 초안\n\n${snippet}`)
    expect(appendMemoSteerDraft('기존 질문 초안', '')).toBe('기존 질문 초안')
    expect(appendMemoSteerDraft('', '/slash-menu')).toBe('> /slash-menu')
    expect(appendMemoSteerDraft('', '@mention-menu')).toBe('> @mention-menu')
  })

  it('formats arbitrary single and multi-line code steer snippets with revision, clipping, and menu guards', () => {
    const longLine = `const payload = "${'x'.repeat(200)}"`
    const single = formatCodeLineSteerDraft({
      path: 'lib/foo.ml',
      line: 42,
      text: longLine,
      revision: 'abcdef1234567890abcdef1234567890',
    })
    expect(single.startsWith('[lib/foo.ml:42 rev:abcdef123456] ')).toBe(true)
    expect(single.endsWith('…\n→ ')).toBe(true)
    expect(single.startsWith('/') || single.startsWith('@')).toBe(false)

    const batch = formatCodeLineSteerDraft([
      { path: '/abs/like.ts', line: 15, text: '  return ok\t(v)\nignored', revision: 'rev-1' },
      { path: '@scope/pkg.ts', line: 3, text: '/slash @user', revision: 'rev-1' },
    ])
    expect(batch).toBe(
      '[@scope/pkg.ts:3 rev:rev-1] /slash @user\n[/abs/like.ts:15 rev:rev-1] return ok  (v) ignored\n→ ',
    )
    expect(batch.startsWith('[')).toBe(true)
    expect(formatCodeLineSteerDraft([])).toBe('')
  })

  it('formats diff line steer snippets with uncommitted, since_fork, and commit anchors plus old/new line numbers', () => {
    const commitBatch = formatDiffLineSteerDraft([
      {
        path: 'lib/run.ml',
        diffKind: 'del',
        oldLine: 10,
        newLine: null,
        text: '-let old_guard = false',
        anchor: { kind: 'commit', commit: '1234567890abcdef1234567890abcdef', file_revision: 'fedcba9876543210' },
      },
      {
        path: 'lib/run.ml',
        diffKind: 'add',
        oldLine: null,
        newLine: 12,
        text: '+let new_guard = true',
        anchor: { kind: 'commit', commit: '1234567890abcdef1234567890abcdef', file_revision: 'fedcba9876543210' },
      },
    ])
    expect(commitBatch).toBe([
      '[lib/run.ml:10 diff:commit:1234567890ab rev:fedcba987654 old:10] - let old_guard = false',
      '[lib/run.ml:12 diff:commit:1234567890ab rev:fedcba987654 new:12] + let new_guard = true',
      '→ ',
    ].join('\n'))

    const sinceFork = formatDiffLineSteerDraft({
      path: 'lib/run.ml',
      diffKind: 'ctx',
      oldLine: 8,
      newLine: 9,
      text: ' let shared = 1',
      anchor: { kind: 'since_fork', base_ref: 'origin/main', file_revision: 'r7' },
    })
    expect(sinceFork).toBe('[lib/run.ml:9 diff:since_fork:origin/main rev:r7 old:8 new:9] let shared = 1\n→ ')

    const uncommitted = formatDiffLineSteerDraft({
      path: 'lib/run.ml',
      diffKind: 'add',
      oldLine: null,
      newLine: 1,
      text: '+@decorator()',
      anchor: { kind: 'uncommitted' },
    })
    expect(uncommitted).toBe('[lib/run.ml:1 diff:uncommitted new:1] + @decorator()\n→ ')
    expect(uncommitted.startsWith('[')).toBe(true)
    expect(formatDiffLineSteerDraft([])).toBe('')
  })
})
