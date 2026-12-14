import { parsePatch } from 'diff'
import { unifiedDiffStats } from '../../components/common/unified-diff'
import { asRecord, asString } from '../../lib/json-coerce'
import { hasError, operations, serviceLink, type ChangeSet, type FileChange, type Registration, type Row } from './connector-model'

const statuses = new Map([
  ['added', '추가'], ['removed', '삭제'], ['renamed', '이름 변경'], ['copied', '복사'],
  ['modified', '수정'], ['changed', '변경'], ['unchanged', '변경 없음'],
])

function count(value: unknown) {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : undefined
}

type RecordedFile = FileChange & { readonly partial?: boolean }

function withTotals(file: FileChange, reported: FileChange): RecordedFile {
  const { added, deleted } = reported
  return {
    ...file, added: added ?? file.added, deleted: deleted ?? file.deleted,
    partial: (added !== undefined && added !== file.added) || (deleted !== undefined && deleted !== file.deleted),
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

function diffs(text: string): RecordedFile[] | null {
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
    files.push(file)
  }
  return files
}

function truncated(row: Row | null) {
  return row?.too_large === true || row?.truncated === true || row?.has_more === true
}

function changes(files: RecordedFile[] | null, row: Row | null): ChangeSet | null {
  if (!files?.length || hasError(row)) return null
  const url = serviceLink(row?.display_url ?? row?.html_url ?? row?.url, 'github.com')
  const href = url && /^\/[\w.-]+\/[\w.-]+\/(?:pull\/\d+|commit\/[a-f\d]{7,64}|compare\/[^/]+)\/?$/i.test(new URL(url).pathname)
    ? url : undefined
  return {
    kind: 'changes', files: files.map(({ partial: _partial, ...file }) => file),
    href, title: asString(row?.display_title) ?? asString(row?.title),
    incomplete: truncated(row) || files.some(file => file.partial),
  }
}

// A PR may carry a diff without file names. Keep that as one series of
// hunks and never guess which file a line belongs to based on its order.
export function recordedChanges(row: Row): ChangeSet | null {
  if (hasError(row)) return null
  const files = namedFiles(row.files)
  if (files?.length && files.every(file => file.patch)) return changes(files, row)
  const raw = typeof row.diff === 'string' ? diffs(row.diff) : null
  if (!files?.length || !raw) return changes(raw ?? files, row)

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
  if (!files.some(file => file.patch)) merged.push(...raw.filter(file => !file.filename))
  return changes(merged, row)
}

export const changeTemplates: Registration[] = [
  ...operations('github', ['get_pr_diff'], '코드 변경', (value, row) => {
    const text = typeof value === 'string' ? value : row?.diff
    return typeof text === 'string' ? changes(diffs(text), row) : null
  }),
  ...operations('github', ['fetch_pr_patch'], '파일별 변경', (_, row) => changes(namedFiles(row?.patches), row)),
  ...operations('github', ['fetch_pr_file_patch'], '파일 변경', (_, row) => changes(namedFiles([row?.patch], true), row)),
  ...operations('github', ['list_pull_request_files', 'get_pull_request_files', 'compare_commits'], '변경 파일',
    (value, row) => changes(namedFiles(row?.files ?? value), row)),
  ...operations('github', ['fetch_commit', 'get_commit'], '커밋 변경', (_, row) => {
    const commit = asRecord(row?.commit)
    if (!row || hasError(commit)) return null
    return recordedChanges({ ...row, files: row.files ?? commit?.files, diff: row.diff ?? commit?.diff,
      truncated: truncated(row) || truncated(commit),
      title: row.title ?? asString(commit?.message)?.split('\n')[0] })
  }),
]
