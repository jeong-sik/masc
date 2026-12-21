/**
 * Pure TypeScript syntax tokenizer mirroring OCaml `Masc_tui_ui.Code_lexer`
 * across supported languages (`ocaml`, `rocq`, `bash`, `json`, `diff[:lang]`,
 * `yaml`, `toml`, `sql`, `c_like`, `python`, `css`, `html`, `markdown`).
 *
 * Dynamically imported by `rich-code-preview.ts`, `unified-diff.ts`, and
 * `structured-payload.ts` so the main bundle stays flat.
 */

export type BaseCodeLanguage =
  | 'ocaml'
  | 'rocq'
  | 'bash'
  | 'json'
  | 'yaml'
  | 'toml'
  | 'sql'
  | 'c_like'
  | 'python'
  | 'css'
  | 'html'
  | 'markdown'

export type CodeLanguage =
  | { readonly kind: 'base'; readonly lang: BaseCodeLanguage }
  | { readonly kind: 'diff'; readonly inner: BaseCodeLanguage | null }

export type CodeTokenKind =
  | 'plain'
  | 'keyword'
  | 'string'
  | 'comment'
  | 'number'
  | 'type'
  | 'json_key'
  | 'json_number'
  | 'json_literal'
  | 'json_punct'
  | 'diff_add'
  | 'diff_del'
  | 'diff_hunk'

export interface CodeToken {
  readonly text: string
  readonly kind: CodeTokenKind
}

const OCAML_KEYWORDS = new Set([
  'and', 'as', 'assert', 'begin', 'class', 'constraint', 'do', 'done', 'downto',
  'else', 'end', 'exception', 'external', 'false', 'for', 'fun', 'function',
  'functor', 'if', 'in', 'include', 'inherit', 'initializer', 'lazy', 'let',
  'match', 'method', 'module', 'mutable', 'new', 'nonrec', 'object', 'of',
  'open', 'or', 'private', 'rec', 'sig', 'struct', 'then', 'to', 'true', 'try',
  'type', 'val', 'virtual', 'when', 'while', 'with',
])

const ROCQ_KEYWORDS = new Set([
  'Abort', 'Admitted', 'Arguments', 'Axiom', 'Check', 'CoFixpoint', 'CoInductive',
  'Compute', 'Context', 'Corollary', 'Defined', 'Definition', 'End', 'Example',
  'Export', 'Fact', 'Fixpoint', 'From', 'Function', 'Goal', 'Hypotheses',
  'Hypothesis', 'Implicit', 'Import', 'Inductive', 'Instance', 'Lemma', 'Let',
  'Load', 'Local', 'Ltac', 'Module', 'Notation', 'Parameter', 'Parameters',
  'Print', 'Program', 'Proof', 'Proposition', 'Qed', 'Record', 'Remark',
  'Require', 'Reserved', 'Section', 'Show', 'Structure', 'Theorem', 'Typeclasses',
  'Unset', 'Variable', 'Variables', 'Variant',
  'as', 'at', 'by', 'cofix', 'else', 'end', 'exists', 'fix', 'for', 'forall',
  'fun', 'if', 'in', 'let', 'match', 'mod', 'return', 'struct', 'then', 'with',
  'apply', 'assert', 'assumption', 'auto', 'case', 'cbn', 'cbv', 'change',
  'clear', 'compute', 'congruence', 'constructor', 'destruct', 'discriminate',
  'eapply', 'eauto', 'econstructor', 'exact', 'f_equal', 'fold', 'generalize',
  'hnf', 'induction', 'injection', 'intro', 'intros', 'inversion', 'left',
  'lia', 'pose', 'red', 'reflexivity', 'remember', 'rename', 'replace', 'revert',
  'rewrite', 'right', 'ring', 'set', 'simpl', 'specialize', 'split', 'subst',
  'symmetry', 'transitivity', 'trivial', 'unfold',
])

const ROCQ_TYPES = new Set([
  'Prop', 'Set', 'Type', 'nat', 'bool', 'list', 'option', 'unit', 'sum', 'prod',
  'string', 'positive', 'Z', 'N', 'Q',
])

const BASH_KEYWORDS = new Set([
  'if', 'then', 'else', 'elif', 'fi', 'for', 'in', 'do', 'done', 'while',
  'until', 'case', 'esac', 'function', 'local', 'export', 'return', 'exit',
  'readonly', 'set', 'unset', 'shift', 'true', 'false',
])

const CLIKE_KEYWORDS = new Set([
  'async', 'await', 'break', 'case', 'catch', 'class', 'const', 'continue',
  'default', 'defer', 'delete', 'do', 'else', 'enum', 'export', 'extends',
  'false', 'finally', 'fn', 'for', 'from', 'func', 'function', 'go', 'if',
  'impl', 'import', 'in', 'interface', 'let', 'match', 'mut', 'new', 'null',
  'package', 'private', 'protected', 'pub', 'public', 'readonly', 'return',
  'self', 'static', 'struct', 'super', 'switch', 'this', 'throw', 'trait',
  'true', 'try', 'type', 'typeof', 'undefined', 'use', 'var', 'void', 'while',
  'yield',
])

const PYTHON_KEYWORDS = new Set([
  'False', 'None', 'True', 'and', 'as', 'assert', 'async', 'await', 'break',
  'case', 'class', 'continue', 'def', 'del', 'elif', 'else', 'except',
  'finally', 'for', 'from', 'global', 'if', 'import', 'in', 'is', 'lambda',
  'match', 'nonlocal', 'not', 'or', 'pass', 'raise', 'return', 'try', 'while',
  'with', 'yield',
])

const SQL_KEYWORDS = new Set([
  'select', 'from', 'where', 'join', 'inner', 'left', 'right', 'outer', 'full',
  'on', 'as', 'and', 'or', 'not', 'in', 'is', 'null', 'order', 'by', 'group',
  'having', 'limit', 'offset', 'insert', 'into', 'values', 'update', 'set',
  'delete', 'create', 'table', 'index', 'view', 'drop', 'alter', 'with',
  'distinct', 'union', 'all', 'case', 'when', 'then', 'else', 'end', 'asc',
  'desc', 'true', 'false',
])

function parseBaseLanguage(raw: string): BaseCodeLanguage | null {
  switch (raw) {
    case 'ocaml':
    case 'ml':
    case 'mli':
    case 'dune':
      return 'ocaml'
    case 'rocq':
    case 'coq':
    case 'gallina':
    case 'v':
      return 'rocq'
    case 'bash':
    case 'sh':
    case 'zsh':
    case 'shell':
    case 'console':
      return 'bash'
    case 'json':
    case 'jsonc':
      return 'json'
    case 'yaml':
    case 'yml':
      return 'yaml'
    case 'toml':
      return 'toml'
    case 'sql':
    case 'postgresql':
    case 'sqlite':
      return 'sql'
    case 'ts':
    case 'tsx':
    case 'typescript':
    case 'js':
    case 'jsx':
    case 'javascript':
    case 'mjs':
    case 'cjs':
    case 'c':
    case 'cc':
    case 'cpp':
    case 'cxx':
    case 'h':
    case 'hpp':
    case 'rs':
    case 'rust':
    case 'go':
    case 'java':
    case 'kt':
    case 'kotlin':
    case 'swift':
    case 'cs':
    case 'csharp':
    case 'scala':
    case 'php':
    case 'dart':
      return 'c_like'
    case 'py':
    case 'python':
      return 'python'
    case 'css':
    case 'scss':
      return 'css'
    case 'html':
    case 'htm':
    case 'xml':
    case 'svg':
      return 'html'
    case 'md':
    case 'markdown':
      return 'markdown'
    default:
      return null
  }
}

/** Strict fence info tag parser matching OCaml `Code_lexer.language_of_tag`. */
export function parseCodeLanguageTag(rawTag: string): CodeLanguage | null {
  const tag = rawTag.trim().toLowerCase()
  if (!tag) return null
  if (tag === 'diff' || tag === 'patch') {
    return { kind: 'diff', inner: null }
  }
  if (tag.startsWith('diff:')) {
    const inner = parseBaseLanguage(tag.slice(5).trim())
    return { kind: 'diff', inner }
  }
  const base = parseBaseLanguage(tag)
  return base ? { kind: 'base', lang: base } : null
}

function isIdentStart(ch: string): boolean {
  return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch === '_'
}

function isIdentPart(ch: string): boolean {
  return isIdentStart(ch) || (ch >= '0' && ch <= '9') || ch === '\''
}

function isDigit(ch: string): boolean {
  return ch >= '0' && ch <= '9'
}

function pushToken(out: CodeToken[], text: string, kind: CodeTokenKind): void {
  if (!text) return
  const prev = out[out.length - 1]
  if (prev && prev.kind === kind) {
    out[out.length - 1] = { text: prev.text + text, kind }
  } else {
    out.push({ text, kind })
  }
}

function scanQuoted(source: string, start: number, quote: string): number {
  let i = start + 1
  while (i < source.length) {
    const ch = source[i]!
    if (ch === '\\') {
      i += 2
      continue
    }
    if (ch === quote) return i + 1
    if (ch === '\n') return i
    i += 1
  }
  return source.length
}

function scanNumber(source: string, start: number): number {
  let i = start
  if (source[i] === '-' && isDigit(source[i + 1] ?? '')) i += 1
  while (i < source.length) {
    const ch = source[i]!
    if (isDigit(ch) || ch === '_' || ch === '.' || ch === 'x' || ch === 'X' || ch === 'e' || ch === 'E'
      || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F')) {
      i += 1
    } else if ((ch === '+' || ch === '-') && (source[i - 1] === 'e' || source[i - 1] === 'E')) {
      i += 1
    } else {
      break
    }
  }
  return i
}

function tokenizeJson(source: string): CodeToken[] {
  const out: CodeToken[] = []
  let i = 0
  while (i < source.length) {
    const ch = source[i]!
    if (ch === '"') {
      const end = scanQuoted(source, i, '"')
      let look = end
      while (look < source.length && (source[look] === ' ' || source[look] === '\t')) look += 1
      const isKey = source[look] === ':'
      pushToken(out, source.slice(i, end), isKey ? 'json_key' : 'string')
      i = end
      continue
    }
    if (ch === '/' && source[i + 1] === '/') {
      const nl = source.indexOf('\n', i)
      const end = nl === -1 ? source.length : nl
      pushToken(out, source.slice(i, end), 'comment')
      i = end
      continue
    }
    if (isDigit(ch) || (ch === '-' && isDigit(source[i + 1] ?? ''))) {
      const end = scanNumber(source, i)
      pushToken(out, source.slice(i, end), 'json_number')
      i = end
      continue
    }
    if (isIdentStart(ch)) {
      let end = i + 1
      while (end < source.length && isIdentPart(source[end]!)) end += 1
      const word = source.slice(i, end)
      const kind: CodeTokenKind = (word === 'true' || word === 'false' || word === 'null') ? 'json_literal' : 'plain'
      pushToken(out, word, kind)
      i = end
      continue
    }
    if ('{}[],:'.includes(ch)) {
      pushToken(out, ch, 'json_punct')
      i += 1
      continue
    }
    pushToken(out, ch, 'plain')
    i += 1
  }
  return out
}

function tokenizeMlFamily(source: string, dialect: 'ocaml' | 'rocq'): CodeToken[] {
  const out: CodeToken[] = []
  let i = 0
  while (i < source.length) {
    const ch = source[i]!
    if (ch === '(' && source[i + 1] === '*') {
      let depth = 1
      let j = i + 2
      while (j < source.length && depth > 0) {
        if (source[j] === '(' && source[j + 1] === '*') {
          depth += 1
          j += 2
        } else if (source[j] === '*' && source[j + 1] === ')') {
          depth -= 1
          j += 2
        } else {
          j += 1
        }
      }
      pushToken(out, source.slice(i, j), 'comment')
      i = j
      continue
    }
    if (ch === '"') {
      const end = scanQuoted(source, i, '"')
      pushToken(out, source.slice(i, end), 'string')
      i = end
      continue
    }
    if (isDigit(ch)) {
      const end = scanNumber(source, i)
      pushToken(out, source.slice(i, end), 'number')
      i = end
      continue
    }
    if (isIdentStart(ch)) {
      let end = i + 1
      while (end < source.length && isIdentPart(source[end]!)) end += 1
      const word = source.slice(i, end)
      let kind: CodeTokenKind = 'plain'
      if (dialect === 'rocq') {
        if (ROCQ_KEYWORDS.has(word)) kind = 'keyword'
        else if (ROCQ_TYPES.has(word) || (word[0]! >= 'A' && word[0]! <= 'Z')) kind = 'type'
      } else {
        if (OCAML_KEYWORDS.has(word)) kind = 'keyword'
        else if (word[0]! >= 'A' && word[0]! <= 'Z') kind = 'type'
      }
      pushToken(out, word, kind)
      i = end
      continue
    }
    pushToken(out, ch, 'plain')
    i += 1
  }
  return out
}

function isHtmlNameChar(ch: string): boolean {
  return isIdentStart(ch) || isDigit(ch) || ch === '-' || ch === ':' || ch === '.'
}

function tokenizeHtml(source: string): CodeToken[] {
  const out: CodeToken[] = []
  let i = 0
  while (i < source.length) {
    if (source.startsWith('<!--', i)) {
      const close = source.indexOf('-->', i + 4)
      const end = close === -1 ? source.length : close + 3
      pushToken(out, source.slice(i, end), 'comment')
      i = end
      continue
    }
    if (source[i] === '<') {
      const next = source[i + 1] ?? ''
      if (next === '/' || next === '!' || (next >= 'a' && next <= 'z') || (next >= 'A' && next <= 'Z')) {
        const prefixLen = next === '/' || next === '!' ? 2 : 1
        let nameEnd = i + prefixLen
        while (nameEnd < source.length && isHtmlNameChar(source[nameEnd]!)) nameEnd += 1
        if (nameEnd > i + prefixLen) {
          pushToken(out, source.slice(i, i + prefixLen), 'json_punct')
          pushToken(out, source.slice(i + prefixLen, nameEnd), 'keyword')
          i = nameEnd
          while (i < source.length) {
            const ch = source[i]!
            if (ch === '>') {
              pushToken(out, '>', 'json_punct')
              i += 1
              break
            }
            if (ch === '/' && source[i + 1] === '>') {
              pushToken(out, '/>', 'json_punct')
              i += 2
              break
            }
            if (ch === '"' || ch === '\'') {
              let end = i + 1
              while (end < source.length && source[end] !== ch) end += 1
              if (end < source.length) end += 1
              pushToken(out, source.slice(i, end), 'string')
              i = end
              continue
            }
            if (ch === '=') {
              pushToken(out, '=', 'json_punct')
              i += 1
              continue
            }
            if (isIdentStart(ch) || ch === ':' || ch === '@' || ch === '?') {
              let attrEnd = i + 1
              while (attrEnd < source.length && isHtmlNameChar(source[attrEnd]!)) attrEnd += 1
              pushToken(out, source.slice(i, attrEnd), 'json_key')
              i = attrEnd
              continue
            }
            pushToken(out, ch, 'plain')
            i += 1
          }
          continue
        }
      }
    }
    const nextLt = source.indexOf('<', i + 1)
    const end = nextLt === -1 ? source.length : nextLt
    pushToken(out, source.slice(i, end), 'plain')
    i = end
  }
  return out
}

function tokenizeCLikeOrSqlOrPyOrBash(source: string, lang: 'c_like' | 'sql' | 'python' | 'bash' | 'css'): CodeToken[] {
  const out: CodeToken[] = []
  let i = 0
  while (i < source.length) {
    const ch = source[i]!
    if ((lang === 'c_like' || lang === 'css') && ch === '/' && source[i + 1] === '*') {
      const close = source.indexOf('*/', i + 2)
      const end = close === -1 ? source.length : close + 2
      pushToken(out, source.slice(i, end), 'comment')
      i = end
      continue
    }
    if (lang === 'c_like' && ch === '/' && source[i + 1] === '/') {
      const nl = source.indexOf('\n', i)
      const end = nl === -1 ? source.length : nl
      pushToken(out, source.slice(i, end), 'comment')
      i = end
      continue
    }
    if (lang === 'sql' && ch === '-' && source[i + 1] === '-') {
      const nl = source.indexOf('\n', i)
      const end = nl === -1 ? source.length : nl
      pushToken(out, source.slice(i, end), 'comment')
      i = end
      continue
    }
    if ((lang === 'python' || lang === 'bash') && ch === '#') {
      const nl = source.indexOf('\n', i)
      const end = nl === -1 ? source.length : nl
      pushToken(out, source.slice(i, end), 'comment')
      i = end
      continue
    }
    if (ch === '"' || ch === '\'' || (lang === 'c_like' && ch === '`')) {
      const end = scanQuoted(source, i, ch)
      pushToken(out, source.slice(i, end), 'string')
      i = end
      continue
    }
    if (lang === 'css' && ch === '@' && isIdentStart(source[i + 1] ?? '')) {
      let end = i + 2
      while (end < source.length && (isIdentPart(source[end]!) || source[end] === '-')) end += 1
      pushToken(out, source.slice(i, end), 'keyword')
      i = end
      continue
    }
    if (isDigit(ch)) {
      const end = scanNumber(source, i)
      pushToken(out, source.slice(i, end), 'number')
      i = end
      continue
    }
    if (isIdentStart(ch)) {
      let end = i + 1
      while (end < source.length && (isIdentPart(source[end]!) || (lang === 'css' && source[end] === '-'))) end += 1
      const word = source.slice(i, end)
      let kind: CodeTokenKind = 'plain'
      if (lang === 'c_like') {
        if (CLIKE_KEYWORDS.has(word)) kind = 'keyword'
        else if (word[0]! >= 'A' && word[0]! <= 'Z') kind = 'type'
      } else if (lang === 'python') {
        if (PYTHON_KEYWORDS.has(word)) kind = 'keyword'
        else if (word[0]! >= 'A' && word[0]! <= 'Z') kind = 'type'
      } else if (lang === 'bash') {
        if (BASH_KEYWORDS.has(word)) kind = 'keyword'
      } else if (lang === 'sql') {
        if (SQL_KEYWORDS.has(word.toLowerCase())) kind = 'keyword'
      } else if (lang === 'css') {
        let look = end
        while (look < source.length && source[look] === ' ') look += 1
        if (source[look] === ':') kind = 'json_key'
      }
      pushToken(out, word, kind)
      i = end
      continue
    }
    pushToken(out, ch, 'plain')
    i += 1
  }
  return out
}

function tokenizeConfigLine(line: string, mode: 'yaml' | 'toml'): CodeToken[] {
  const out: CodeToken[] = []
  const trimmed = line.trimStart()
  if (trimmed.startsWith('#')) {
    return [{ text: line, kind: 'comment' }]
  }
  if (mode === 'toml' && trimmed.startsWith('[')) {
    return [{ text: line, kind: 'type' }]
  }
  const sep = mode === 'toml' ? '=' : ':'
  const idx = line.indexOf(sep)
  if (idx > 0) {
    const keyPart = line.slice(0, idx)
    const rest = line.slice(idx + 1)
    pushToken(out, keyPart, 'json_key')
    pushToken(out, sep, 'json_punct')
    const valTokens = tokenizeJson(rest)
    for (const tok of valTokens) pushToken(out, tok.text, tok.kind)
    return out
  }
  return [{ text: line, kind: 'plain' }]
}

function tokenizeMarkdownLine(line: string): CodeToken[] {
  if (/^\s*#{1,6}\s/.test(line)) return [{ text: line, kind: 'type' }]
  if (/^\s*>/.test(line)) return [{ text: line, kind: 'comment' }]
  if (/^\s*```/.test(line)) return [{ text: line, kind: 'keyword' }]
  return [{ text: line, kind: 'plain' }]
}

function splitTokensIntoLines(tokens: readonly CodeToken[]): CodeToken[][] {
  const rows: CodeToken[][] = [[]]
  for (const tok of tokens) {
    if (!tok.text.includes('\n')) {
      rows[rows.length - 1]!.push(tok)
      continue
    }
    const parts = tok.text.split('\n')
    for (let i = 0; i < parts.length; i += 1) {
      if (i > 0) rows.push([])
      if (parts[i]!.length > 0) {
        rows[rows.length - 1]!.push({ text: parts[i]!, kind: tok.kind })
      }
    }
  }
  return rows
}

function tokenizeBaseLines(normalized: string, lang: BaseCodeLanguage): CodeToken[][] {
  switch (lang) {
    case 'json':
      return splitTokensIntoLines(tokenizeJson(normalized))
    case 'ocaml':
    case 'rocq':
      return splitTokensIntoLines(tokenizeMlFamily(normalized, lang))
    case 'html':
      return splitTokensIntoLines(tokenizeHtml(normalized))
    case 'c_like':
    case 'python':
    case 'bash':
    case 'sql':
    case 'css':
      return splitTokensIntoLines(tokenizeCLikeOrSqlOrPyOrBash(normalized, lang))
    case 'yaml':
    case 'toml':
      return normalized.split('\n').map((line) => tokenizeConfigLine(line, lang))
    case 'markdown':
      return normalized.split('\n').map((line) => tokenizeMarkdownLine(line))
  }
}

export function tokenizeCodeLines(
  source: string,
  language: CodeLanguage | null,
): readonly (readonly CodeToken[])[] {
  const normalized = source.replace(/\r\n/g, '\n')
  if (!language) {
    return normalized.split('\n').map((line) => (line ? [{ text: line, kind: 'plain' }] : []))
  }
  if (language.kind === 'base') {
    return tokenizeBaseLines(normalized, language.lang)
  }
  return normalized.split('\n').map((line) => {
    if (line.startsWith('@@')) return [{ text: line, kind: 'diff_hunk' }]
    if (line.startsWith('+') && !line.startsWith('+++')) {
      if (!language.inner) return [{ text: line, kind: 'diff_add' }]
      const inner = tokenizeBaseLines(line.slice(1), language.inner)[0] ?? []
      return [{ text: '+', kind: 'diff_add' }, ...inner]
    }
    if (line.startsWith('-') && !line.startsWith('---')) {
      if (!language.inner) return [{ text: line, kind: 'diff_del' }]
      const inner = tokenizeBaseLines(line.slice(1), language.inner)[0] ?? []
      return [{ text: '-', kind: 'diff_del' }, ...inner]
    }
    if (line.startsWith('+++') || line.startsWith('---')) {
      return [{ text: line, kind: 'diff_hunk' }]
    }
    if (language.inner && line.startsWith(' ')) {
      const inner = tokenizeBaseLines(line.slice(1), language.inner)[0] ?? []
      return [{ text: ' ', kind: 'plain' }, ...inner]
    }
    return [{ text: line, kind: 'plain' }]
  })
}

export function tokenClassName(kind: CodeTokenKind): string | null {
  switch (kind) {
    case 'plain':
      return null
    case 'keyword':
      return 'tok-kw'
    case 'string':
      return 'tok-str'
    case 'comment':
      return 'tok-cmt'
    case 'number':
      return 'tok-num'
    case 'type':
      return 'tok-type'
    case 'json_key':
      return 'tok-key'
    case 'json_number':
      return 'tok-num'
    case 'json_literal':
      return 'tok-lit'
    case 'json_punct':
      return 'tok-punct'
    case 'diff_add':
      return 'tok-add'
    case 'diff_del':
      return 'tok-del'
    case 'diff_hunk':
      return 'tok-hunk'
  }
}
