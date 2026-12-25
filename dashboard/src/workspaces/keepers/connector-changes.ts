import { githubChangeLink } from './connector-github-identity'
import { parsePatch } from 'diff'
import { unifiedDiffStats } from '../../components/common/unified-diff'
import { asRecord, asString } from '../../lib/json-coerce'
import { hasError, operations, type ChangeSet, type FileChange, type Registration, type Template, type Row } from './connector-model'
import { isCount } from '../../lib/type-guards'

const statuses = new Map([
  ['added', '추가'], ['removed', '삭제'], ['renamed', '이름 변경'], ['copied', '복사'],
  ['modified', '수정'], ['changed', '변경'], ['unchanged', '변경 없음'],
])

function count(value: unknown) {
  return isCount(value) ? value : undefined
}

type RecordedFile = FileChange & { readonly partial?: boolean }

function withTotals(file: FileChange, reported: RecordedFile): RecordedFile {
  const { added, deleted } = reported
  return {
    ...file, added: added ?? file.added, deleted: deleted ?? file.deleted,
    partial: reported.partial || (added !== undefined && added !== file.added)
      || (deleted !== undefined && deleted !== file.deleted),
  }
}

function filenameOf(value: unknown) {
  return typeof value === 'string' && value.trim() ? value : undefined
}

// Keep the original patch text for copying. Reformatting a parsed hunk
// would lose the function name and change the zero-length ranges.
function filePatch(text: string, source?: Row): RecordedFile | null {
  const name = filenameOf(source?.filename)
  const previous = filenameOf(source?.previous_filename)
  const status = statuses.get(asString(source?.status) ?? '')
  const added = count(source?.additions)
  const deleted = count(source?.deletions)
  if (!text || text === '[REDACTED]') return name ? { filename: name, previous, status, added, deleted } : null

  try {
    const parsed = parsePatch(text.replaceAll('\r\n', '\n'))
    const file = parsed[0]
    if (parsed.length !== 1 || !file) return null
    const before = file.oldFileName?.replace(/^a\//, '')
    const after = file.newFileName?.replace(/^b\//, '')
    const path = after === '/dev/null' ? before : after
    if ((name && path && name !== path) || (!file.hunks.length && !file.isGit)) return null
    const filename = name ?? path
    const change = file.isCreate ? '추가' : file.isDelete ? '삭제' : file.isRename ? '이름 변경'
      : file.isCopy ? '복사' : file.isBinary ? '바이너리' : undefined
    const prior = file.isRename || file.isCopy ? before : undefined
    if (previous && prior && previous !== prior) return null
    const info = { filename, previous: previous ?? prior, status: status ?? change }
    const modeChange = file.oldMode && file.newMode && file.oldMode !== file.newMode
    if (!file.hunks.length && !modeChange) return filename ? { ...info, added, deleted } : null
    // parsePatch tolerates incomplete counts and trailing prose. The card
    // must account for exactly the same changed lines as the visible diff.
    const stats = unifiedDiffStats(text)
    return stats ? withTotals({ ...info, patch: text, ...stats }, { added, deleted }) : null
  } catch {
    return null
  }
}

// A git format-patch series includes a mail envelope and may have a Git
// version footer. Neither belongs to the preceding file's copy action.
const mailEnvelope = /^From (?:[0-9a-f]{40}|[0-9a-f]{64}) Mon Sep 17 00:00:00 2001\r?$/m

// GitHub MCP get_diff returns the patch verbatim as text and as { diff }
// in structuredContent. Only the recorded diff readers may opt in.
export function githubDiffText(text: string) {
  const unified = /^(?:diff --git |@@ -|--- [^\r\n]+\r?\n\+\+\+ )/.test(text)
  return unified || (text.startsWith('From ') && text.search(mailEnvelope) === 0) ? { diff: text } : undefined
}

function diffs(text: string): RecordedFile[] | null {
  if (!text.startsWith('From ') || text.search(mailEnvelope) !== 0) return patchFiles(text)
  const messages = text.split(mailEnvelope).slice(1)
  const files: RecordedFile[] = []
  for (const [index, message] of messages.entries()) {
    // Git inserts one blank line between emails. Keep the patch's own EOL.
    const body = index === messages.length - 1 ? message : message.replace(/\r?\n$/, '')
    const patch = body.replace(/(\r?\n)-- \r?\n\d+\.\d+[^\r\n]*(?:\r?\n){0,2}$/, '$1')
    const changes = patchFiles(patch)
    if (!changes) return null
    files.push(...changes)
  }
  return files
}

function patchFiles(text: string): RecordedFile[] | null {
  const first = text.search(/^diff --git /m)
  const startsWithPatch = /^(?:@@ |--- )/.test(text)
  if (first < 0 && !startsWithPatch) return null
  const parts = (startsWithPatch ? text : text.slice(first)).split(/(?=^diff --git )/m)
  const files: RecordedFile[] = []
  for (const part of parts) {
    const file = filePatch(part)
    if (!file) return null
    files.push(file)
  }
  return files
}

function namedFiles(raw: unknown, allowAnonymous = false) {
  if (!Array.isArray(raw)) return null
  const files: RecordedFile[] = []
  for (const entry of raw) {
    const row = asRecord(entry)
    if (!row || hasError(row) || (!filenameOf(row.filename) && !(allowAnonymous && row.filename === null))
      || (row.patch != null && typeof row.patch !== 'string')) return null
    const file = filePatch(typeof row.patch === 'string' ? row.patch : '', row)
    if (!file) return null
    files.push(truncated(row) ? { ...file, partial: true } : file)
  }
  return files
}

function truncated(row: Row | null) {
  return row?.too_large === true || row?.truncated === true || row?.has_more === true
}

function changes(files: RecordedFile[] | null, row: Row | null, input?: unknown): ChangeSet | null {
  if (!files?.length || hasError(row)) return null
  const href = row ? githubChangeLink(row, input) : undefined
  const total = count(row?.changed_files)
  // Anonymous hunks may represent several files, so only compare named paths.
  const missing = total !== undefined && files.every(file => file.filename)
    && new Set(files.map(file => file.filename)).size < total
  return {
    kind: 'changes', files: files.map(({ partial: _partial, ...file }) => file),
    href, title: asString(row?.display_title) ?? asString(row?.title),
    incomplete: truncated(row) || missing || files.some(file => file.partial),
  }
}

// A PR may carry a diff without file names. Keep that as one series of
// hunks and never guess which file a line belongs to based on its order.
export function recordedChanges(row: Row, input?: unknown): ChangeSet | null {
  if (hasError(row)) return null
  const files = namedFiles(row.files)
  if (row.files != null && !files) return null
  const raw = typeof row.diff === 'string' ? diffs(row.diff) : null
  if (!files?.length || !raw) return changes(raw ?? files, row, input)

  // A duplicated path is ambiguous. Never bind a patch by order or basename.
  const patches = new Map<string, RecordedFile | null>()
  for (const file of raw) {
    if (file.filename) patches.set(file.filename, patches.has(file.filename) ? null : file)
  }
  const names = new Set<string>()
  for (const file of files) {
    if (!file.filename) continue
    if (names.has(file.filename)) patches.delete(file.filename)
    names.add(file.filename)
  }
  const merged = files.map(file => {
    const match = file.filename && patches.get(file.filename)
    if (file.patch || !match || !match.patch || (file.previous && match.previous && file.previous !== match.previous)) return file
    return withTotals({ ...match, previous: file.previous ?? match.previous, status: file.status ?? match.status }, file)
  })
  const includeAnonymous = !files.some(file => file.patch)
  for (const file of raw) {
    if (file.filename ? !names.has(file.filename) : includeAnonymous) merged.push(file)
  }
  return changes(merged, row, input)
}

export const githubDiff: Template['decode'] = (value, row, input) => {
  if (row?.files != null) return null
  const text = typeof value === 'string' ? value : row?.diff
  return typeof text === 'string' ? changes(diffs(text), row, input) : null
}

export const changeTemplates: Registration[] = [
  ['github_get_pr_diff', { service: 'github', operation: '코드 변경', diff: true, decode: githubDiff }],
  ...operations('github', ['fetch_pr_patch'], '파일별 변경', (_, row, input) => changes(namedFiles(row?.patches), row, input)),
  ...operations('github', ['fetch_pr_file_patch'], '파일 변경', (_, row, input) => changes(namedFiles([row?.patch], true), row, input)),
  ...operations('github', ['list_pull_request_files', 'get_pull_request_files', 'compare_commits'], '변경 파일',
    (value, row, input) => changes(namedFiles(row?.files ?? value), row, input)),
  ...operations('github', ['fetch_commit', 'get_commit'], '커밋 변경', (_, row, input) => {
    const commit = asRecord(row?.commit)
    if (!row || hasError(commit)) return null
    return recordedChanges({ ...row, files: row.files ?? commit?.files, diff: row.diff ?? commit?.diff,
      truncated: truncated(row) || truncated(commit),
      title: row.title ?? asString(commit?.message)?.split('\n')[0] }, input)
  }),
]
