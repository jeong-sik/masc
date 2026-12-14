import { parsePatch } from 'diff'
import { asRecord, asString } from '../../lib/json-coerce'
import { hasError, operations, serviceLink, type ChangeSet, type FileChange, type Registration, type Row } from './connector-model'

const statuses = new Map([
  ['added', '추가'], ['removed', '삭제'], ['renamed', '이름 변경'], ['copied', '복사'],
  ['modified', '수정'], ['changed', '변경'], ['unchanged', '변경 없음'],
])

function count(value: unknown) {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : undefined
}

// Keep the original patch text for copying. Reformatting a parsed hunk
// would lose the function name and change the zero-length ranges.
function filePatch(text: string, source?: Row): FileChange | null {
  const name = asString(source?.filename)
  const previous = asString(source?.previous_filename)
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
    const original = previous ?? (file.isRename || file.isCopy ? before : undefined)
    if (!file.hunks.length) return filename ? {
      filename, previous: original, status: status ?? change, added, deleted,
    } : null
    let plus = 0
    let minus = 0
    for (const hunk of file.hunks) {
      for (const line of hunk.lines) {
        if (line.startsWith('+')) plus++
        if (line.startsWith('-')) minus++
      }
    }
    return { filename, previous: original, status: status ?? change, patch: text, added: plus, deleted: minus }
  } catch {
    return null
  }
}

function diffs(text: string): FileChange[] | null {
  const first = text.search(/^diff --git /m)
  if (first < 0 && !/^(?:@@ |--- )/.test(text)) return null
  const parts = first < 0 ? [text] : text.slice(first).split(/(?=^diff --git )/m)
  const files: FileChange[] = []
  for (const part of parts) {
    const file = filePatch(part)
    if (!file) return null
    files.push(file)
  }
  return files
}

function namedFiles(raw: unknown) {
  if (!Array.isArray(raw)) return null
  const files: FileChange[] = []
  for (const entry of raw) {
    const row = asRecord(entry)
    if (!row || hasError(row) || !asString(row.filename) || (row.patch != null && typeof row.patch !== 'string')) return null
    const file = filePatch(typeof row.patch === 'string' ? row.patch : '', row)
    if (!file) return null
    files.push(file)
  }
  return files
}

function changes(files: FileChange[] | null, row: Row | null): ChangeSet | null {
  if (!files?.length || hasError(row)) return null
  const url = serviceLink(row?.display_url ?? row?.html_url ?? row?.url, 'github.com')
  const href = url && /^\/[\w.-]+\/[\w.-]+\/(?:pull\/\d+|commit\/[a-f\d]{7,64}|compare\/[^/]+)\/?$/i.test(new URL(url).pathname)
    ? url : undefined
  return {
    kind: 'changes', files, href, title: asString(row?.display_title) ?? asString(row?.title),
    incomplete: row?.too_large === true || row?.truncated === true || row?.has_more === true,
  }
}

// A PR may carry a diff without file names. Keep that as one series of
// hunks and never guess which file a line belongs to based on its order.
export function recordedChanges(row: Row): ChangeSet | null {
  if (hasError(row)) return null
  const files = namedFiles(row.files)
  if (files?.some(file => file.patch)) return changes(files, row)
  const raw = typeof row.diff === 'string' && diffs(row.diff)
  return changes(raw || files, row)
}

export const changeTemplates: Registration[] = [
  ...operations('github', ['get_pr_diff'], '코드 변경', (value, row) => {
    const text = typeof value === 'string' ? value : row?.diff
    return typeof text === 'string' ? changes(diffs(text), row) : null
  }),
  ...operations('github', ['fetch_pr_patch'], '파일별 변경', (_, row) => changes(namedFiles(row?.patches), row)),
  ...operations('github', ['fetch_pr_file_patch'], '파일 변경', (_, row) => changes(namedFiles([row?.patch]), row)),
  ...operations('github', ['list_pull_request_files', 'get_pull_request_files', 'compare_commits'], '변경 파일',
    (value, row) => changes(namedFiles(row?.files ?? value), row)),
  ...operations('github', ['fetch_commit', 'get_commit'], '커밋 변경', (_, row) => {
    const commit = asRecord(row?.commit)
    if (!row || hasError(commit)) return null
    return recordedChanges({ ...row, files: row.files ?? commit?.files, diff: row.diff ?? commit?.diff,
      title: row.title ?? asString(commit?.message)?.split('\n')[0] })
  }),
]
