/**
 * Pure TypeScript parser and helpers for `Ide_memo` annotations written by
 * Keepers (`keeper_ide_annotate`) and operators directly in source files.
 *
 * Mirrors `lib/ide_memo/ide_memo.ml` and `lib/lsp_client/lsp_process_manager.ml`
 * 1:1: strict closed-sum kinds, single-line control-char rejection, and block
 * comment break guards (including HTML `--!>`).
 */

import { parseUnifiedDiffRows, type UnifiedDiffLineKind } from '../components/common/unified-diff'

export const IDE_MEMO_KINDS = ['comment', 'decision', 'question', 'bookmark'] as const
export type IdeMemoKind = (typeof IDE_MEMO_KINDS)[number]

export const IDE_MEMO_KIND_LABELS: Readonly<Record<IdeMemoKind, string>> = {
  comment: '메모',
  decision: '결정',
  question: '질문',
  bookmark: '북마크',
}

export interface IdeMemo {
  readonly author: string
  readonly kind: IdeMemoKind
  readonly text: string
}

export interface LineIdeMemo {
  readonly line: number
  readonly memo: IdeMemo
}

export interface DiffIdeMemo {
  readonly rowIndex: number
  readonly oldLine: number | null
  readonly newLine: number | null
  readonly diffKind: UnifiedDiffLineKind
  readonly memo: IdeMemo
}

export type DiffAnchorKind = 'uncommitted' | 'since_fork' | 'commit'

export type DiffAnchor =
  | { readonly kind: 'uncommitted'; readonly file_revision?: string }
  | { readonly kind: 'since_fork'; readonly base_ref: string; readonly file_revision?: string }
  | { readonly kind: 'commit'; readonly commit: string; readonly file_revision?: string }

export interface CodeLineSteerTarget {
  readonly path: string
  readonly line: number
  readonly text: string
  readonly revision?: string | null
}

export interface DiffLineSteerTarget {
  readonly path: string
  readonly diffKind: UnifiedDiffLineKind
  readonly oldLine: number | null
  readonly newLine: number | null
  readonly text: string
  readonly anchor?: DiffAnchor | null
}

const LINE_MARKERS = ['//', '#', '--'] as const

const BLOCK_MARKERS: readonly { readonly opens: string; readonly closes: string }[] = [
  { opens: '(*', closes: '*)' },
  { opens: '/*', closes: '*/' },
  { opens: '<!--', closes: '-->' },
]

const HORIZONTAL_TRIM_RE = /^[ \t]+|[ \t]+$/g
const MEMO_BODY_RE = /^masc\(([A-Za-z0-9_.-]+)\)(?:[ \t]+([a-z]+))?:[ \t]*(.+)$/

function kindOfWord(word: string | undefined): IdeMemoKind | null {
  if (word === undefined) return 'comment'
  switch (word) {
    case 'comment':
    case 'decision':
    case 'question':
    case 'bookmark':
      return word
    default:
      return null
  }
}

/**
 * Mirrors `line_break_in` in `lib/ide_memo/ide_memo.ml`:
 * rejects C0 controls except tab (`\t`), DEL (`0x7f`), NEL (`U+0085`),
 * Line Separator (`U+2028`), and Paragraph Separator (`U+2029`).
 */
function hasLineBreakOrControlChar(text: string): boolean {
  for (let i = 0; i < text.length; i += 1) {
    const code = text.charCodeAt(i)
    if (
      (code < 0x20 && code !== 0x09)
      || code === 0x7f
      || code === 0x85
      || code === 0x2028
      || code === 0x2029
    ) {
      return true
    }
  }
  return false
}

/**
 * Mirrors `breaks_comment` in `lib/ide_memo/ide_memo.ml`:
 * rejects an early closer (including HTML `--!>`) or a nested opener inside a
 * block comment body.
 */
function breaksBlockComment(marker: { readonly opens: string; readonly closes: string }, inner: string): boolean {
  if (inner.includes(marker.closes)) return true
  if (marker.closes === '-->' && inner.includes('--!>')) return true
  if (inner.includes(marker.opens)) return true
  return false
}

/** Parse a stripped comment body `masc(<author>)[ <kind>]: <text>`. */
export function parseIdeMemoBody(body: string): IdeMemo | null {
  if (hasLineBreakOrControlChar(body)) return null
  const trimmed = body.replace(HORIZONTAL_TRIM_RE, '')
  const match = MEMO_BODY_RE.exec(trimmed)
  if (!match) return null
  const author = match[1]
  const kind = kindOfWord(match[2])
  const text = (match[3] ?? '').trim()
  if (!author || kind === null || text.length === 0) return null
  return { author, kind, text }
}

/** Parse a single source line containing a standalone `Ide_memo` comment. */
export function parseIdeMemoLine(line: string): IdeMemo | null {
  if (hasLineBreakOrControlChar(line)) return null
  const trimmed = line.replace(HORIZONTAL_TRIM_RE, '')
  if (trimmed.length === 0) return null

  for (const marker of BLOCK_MARKERS) {
    if (trimmed.startsWith(marker.opens)) {
      if (!trimmed.endsWith(marker.closes) || trimmed.length < marker.opens.length + marker.closes.length) {
        return null
      }
      const inner = trimmed.slice(marker.opens.length, trimmed.length - marker.closes.length)
      if (breaksBlockComment(marker, inner)) return null
      return parseIdeMemoBody(inner)
    }
  }

  for (const prefix of LINE_MARKERS) {
    if (trimmed.startsWith(prefix)) {
      return parseIdeMemoBody(trimmed.slice(prefix.length))
    }
  }

  return null
}

/** Extract all `Ide_memo` lines from a source string (1-based line numbers). */
export function extractIdeMemos(source: string): readonly LineIdeMemo[] {
  if (source.length === 0) return []
  const lines = source.replace(/\r\n/g, '\n').split('\n')
  const memos: LineIdeMemo[] = []
  for (let i = 0; i < lines.length; i += 1) {
    const memo = parseIdeMemoLine(lines[i]!)
    if (memo !== null) memos.push({ line: i + 1, memo })
  }
  return memos
}

/** Extract all `Ide_memo` annotations from hunk lines of a unified diff. */
export function extractDiffIdeMemos(diffText: string): readonly DiffIdeMemo[] {
  if (diffText.length === 0) return []
  const rows = parseUnifiedDiffRows(diffText)
  const memos: DiffIdeMemo[] = []
  for (let rowIndex = 0; rowIndex < rows.length; rowIndex += 1) {
    const row = rows[rowIndex]!
    if (row.kind === 'hunk') continue
    if (row.oldLine === null && row.newLine === null) continue
    let rawLine = row.text
    if (row.kind === 'add' && rawLine.startsWith('+')) rawLine = rawLine.slice(1)
    else if (row.kind === 'del' && rawLine.startsWith('-')) rawLine = rawLine.slice(1)
    else if (row.kind === 'ctx' && rawLine.startsWith(' ')) rawLine = rawLine.slice(1)
    const memo = parseIdeMemoLine(rawLine)
    if (memo !== null) {
      memos.push({
        rowIndex,
        oldLine: row.oldLine,
        newLine: row.newLine,
        diffKind: row.kind,
        memo,
      })
    }
  }
  return memos
}

export function indexLineIdeMemos(memos: readonly LineIdeMemo[]): ReadonlyMap<number, IdeMemo> {
  const map = new Map<number, IdeMemo>()
  for (const entry of memos) map.set(entry.line, entry.memo)
  return map
}

export function indexDiffIdeMemos(memos: readonly DiffIdeMemo[]): ReadonlyMap<number, DiffIdeMemo> {
  const map = new Map<number, DiffIdeMemo>()
  for (const entry of memos) map.set(entry.rowIndex, entry)
  return map
}

const LINE_SNIPPET_MAX_CHARS = 140
const REVISION_DISPLAY_CHARS = 12
const HEX_SHA_RE = /^[0-9a-f]{16,}$/i

function sanitizeSingleLine(raw: string): string {
  let out = ''
  let prevSpace = false
  for (let i = 0; i < raw.length; i += 1) {
    const code = raw.charCodeAt(i)
    if (
      code === 0x0a
      || code === 0x0d
      || code === 0x85
      || code === 0x2028
      || code === 0x2029
    ) {
      if (!prevSpace) {
        out += ' '
        prevSpace = true
      }
      continue
    }
    if (code === 0x09) {
      out += '  '
      prevSpace = false
      continue
    }
    if (code < 0x20 || code === 0x7f) continue
    out += raw[i]!
    prevSpace = code === 0x20
  }
  return out.trim()
}

function clipLineSnippet(raw: string): string {
  const single = sanitizeSingleLine(raw)
  if (single.length <= LINE_SNIPPET_MAX_CHARS) return single
  return `${single.slice(0, LINE_SNIPPET_MAX_CHARS - 1).trimEnd()}…`
}

function formatShortRevision(revision: string | null | undefined): string | null {
  if (!revision) return null
  const clean = sanitizeSingleLine(revision)
  if (clean.length === 0) return null
  return clean.length > REVISION_DISPLAY_CHARS ? clean.slice(0, REVISION_DISPLAY_CHARS) : clean
}

function formatShortRef(ref: string): string {
  const clean = sanitizeSingleLine(ref)
  if (HEX_SHA_RE.test(clean) && clean.length > REVISION_DISPLAY_CHARS) {
    return clean.slice(0, REVISION_DISPLAY_CHARS)
  }
  if (clean.length > 48) return `${clean.slice(0, 47)}…`
  return clean
}

function stripDiffPrefix(diffKind: UnifiedDiffLineKind, text: string): string {
  if (diffKind === 'add' && text.startsWith('+')) return text.slice(1)
  if (diffKind === 'del' && text.startsWith('-')) return text.slice(1)
  if (diffKind === 'ctx' && text.startsWith(' ')) return text.slice(1)
  return text
}

function formatAnchorTag(anchor: DiffAnchor | null | undefined): string {
  if (!anchor) return 'diff'
  const parts: string[] = []
  switch (anchor.kind) {
    case 'uncommitted':
      parts.push('diff:uncommitted')
      break
    case 'since_fork': {
      const ref = formatShortRef(anchor.base_ref)
      parts.push(ref ? `diff:since_fork:${ref}` : 'diff:since_fork')
      break
    }
    case 'commit': {
      const sha = formatShortRef(anchor.commit)
      parts.push(sha ? `diff:commit:${sha}` : 'diff:commit')
      break
    }
  }
  const rev = formatShortRevision(anchor.file_revision)
  if (rev !== null) parts.push(`rev:${rev}`)
  return parts.join(' ')
}

function formatCodeLineEntry(target: CodeLineSteerTarget): string {
  const path = sanitizeSingleLine(target.path)
  const loc = Number.isInteger(target.line) && target.line > 0 ? `${path}:${target.line}` : path
  const rev = formatShortRevision(target.revision)
  const header = rev !== null ? `[${loc} rev:${rev}]` : `[${loc}]`
  const snippet = clipLineSnippet(target.text)
  return snippet.length > 0 ? `${header} ${snippet}` : header
}

function formatDiffLineEntry(target: DiffLineSteerTarget): string {
  const path = sanitizeSingleLine(target.path)
  const primaryLine = target.newLine ?? target.oldLine
  const loc = primaryLine !== null && primaryLine > 0 ? `${path}:${primaryLine}` : path
  const meta: string[] = [loc, formatAnchorTag(target.anchor)]
  if (target.oldLine !== null && target.oldLine > 0) meta.push(`old:${target.oldLine}`)
  if (target.newLine !== null && target.newLine > 0) meta.push(`new:${target.newLine}`)
  const header = `[${meta.join(' ')}]`
  const snippet = clipLineSnippet(stripDiffPrefix(target.diffKind, target.text))
  const marker = target.diffKind === 'add' ? '+' : target.diffKind === 'del' ? '-' : ''
  if (marker !== '') {
    return snippet.length > 0 ? `${header} ${marker} ${snippet}` : `${header} ${marker}`
  }
  return snippet.length > 0 ? `${header} ${snippet}` : header
}

/**
 * Format a one-click steer/question draft snippet referencing an `Ide_memo`.
 * Starts with `[` and ends with `→ ` so it never triggers `/` or `@` menus.
 */
export function formatMemoSteerDraft(input: {
  readonly path: string
  readonly line?: number | null
  readonly memo: IdeMemo
}): string {
  const path = sanitizeSingleLine(input.path)
  const loc = input.line != null && input.line > 0 ? `${path}:${input.line}` : path
  return `[${loc}] (${input.memo.kind} · ${input.memo.author}): ${input.memo.text}\n→ `
}

/**
 * Format one or more arbitrary source lines into a `(C-1)` steer draft snippet.
 * Includes `file:line`, optional file `revision`, and clipped line text; always
 * starts with `[` (never `/` or `@`) and ends with `\n→ `.
 */
export function formatCodeLineSteerDraft(
  targets: CodeLineSteerTarget | readonly CodeLineSteerTarget[],
): string {
  const list = Array.isArray(targets) ? targets : [targets]
  if (list.length === 0) return ''
  const ordered = [...list].sort((a, b) => a.line - b.line || a.path.localeCompare(b.path))
  return `${ordered.map(formatCodeLineEntry).join('\n')}\n→ `
}

/**
 * Format one or more unified diff lines into a `(C-1)` steer draft snippet.
 * Includes `file:line`, diff `anchor` (`uncommitted` | `since_fork` | `commit`,
 * `base_ref`, `commit`, `file_revision`), `oldLine`/`newLine`, and clipped line
 * text; always starts with `[` (never `/` or `@`) and ends with `\n→ `.
 */
export function formatDiffLineSteerDraft(
  targets: DiffLineSteerTarget | readonly DiffLineSteerTarget[],
): string {
  const list = Array.isArray(targets) ? targets : [targets]
  if (list.length === 0) return ''
  return `${list.map(formatDiffLineEntry).join('\n')}\n→ `
}

/**
 * Append a formatted memo/line steer snippet while preserving any unsent draft.
 * Guarantees an empty draft never starts with `/` or `@` (slash/mention menus).
 */
export function appendMemoSteerDraft(existing: string, snippet: string): string {
  if (snippet.trim().length === 0) return existing
  if (existing.trim().length === 0) {
    const trimmedStart = snippet.trimStart()
    if (trimmedStart.startsWith('/') || trimmedStart.startsWith('@')) {
      return `> ${trimmedStart}`
    }
    return snippet
  }
  return `${existing.replace(/\s+$/, '')}\n\n${snippet}`
}
