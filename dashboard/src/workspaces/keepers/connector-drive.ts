import { asRecord, asString } from '../../lib/json-coerce'
import { googleCollection, googleSingle } from './connector-google'
import { resultImage } from './connector-media'
import {
  collection,
  date,
  hasError,
  isSheetCell,
  list,
  meta,
  nonnegativeInt,
  operations,
  recordedArgs,
  serviceLink,
  type ConnectorItem,
  type ConnectorPerson,
  type Registration,
  type Row,
  type SheetCell,
  type SheetResult,
  type Template,
} from './connector-model'
import { isCount } from '../../lib/type-guards'

function sheet(_: unknown, envelope: Row | null): SheetResult | null {
  const range = asString(envelope?.range)
  const rows = envelope?.values
  if (!range || !Array.isArray(rows)
    || (envelope?.majorDimension !== undefined && envelope.majorDimension !== 'ROWS')
    || !rows.every(row => Array.isArray(row) && row.every(isSheetCell))) return null
  return { kind: 'sheet', range, rows }
}

function driveFile(row: Row): ConnectorItem | null {
  // Drive MCP uses title, viewUrl and fileSize. The REST projection uses
  // name, webViewLink and size. A file reference alone is not a download.
  const title = asString(row.title) ?? asString(row.name)
  if (!title || !asString(row.id)) return null
  const owners = Array.isArray(row.owners) ? asRecord(row.owners[0]) : null
  const mime = asString(row.mimeType) ?? asString(row.mime_type)
  const folder = mime === 'application/vnd.google-apps.folder' || row.file_or_folder === 'folder'
  const owner = asString(row.ownerName) ?? asString(owners?.displayName) ?? asString(row.owner)
  const editor = asRecord(row.lastModifyingUser)
  const lastEditor = asString(row.lastModifyingUserName) ?? asString(editor?.displayName)
  const people: ConnectorPerson[] = []
  const addPerson = (field: 'editor' | 'owner', name: string | undefined, user: Row | null) => {
    if (!name || name === '[REDACTED]') return
    const avatar = name === asString(user?.displayName) && !hasError(user)
      ? resultImage(user?.photoLink, '.googleusercontent.com') : undefined
    people.push({ field, name, avatar })
  }
  addPerson('owner', owner, owners)
  addPerson('editor', lastEditor, editor)
  const thumbnail = !folder ? resultImage(row.thumbnailLink, '.googleusercontent.com', 'drive.google.com') : undefined
  const bytes = row.fileSize ?? row.size
  const size = typeof bytes === 'string' && /^\d+$/.test(bytes) ? bytes : nonnegativeInt(bytes)
  return {
    kind: folder ? 'folder' : 'file', title,
    href: serviceLink(row.viewUrl ?? row.webViewLink ?? row.display_url ?? row.url, 'drive.google.com', 'docs.google.com'),
    people,
    files: thumbnail ? [{ name: title, thumbnail }] : [],
    metadata: meta({
      owner,
      updated: date(row.modifiedTime ?? row.modified_time), type: folder ? '폴더' : mime,
      size: size && size + ' B', access: row.readOnly === true ? '읽기 전용' : undefined,
      editor: lastEditor,
    }),
    excerpt: asString(row.contentSnippet) ?? asString(row.description),
    textLabel: asString(row.description) && asString(row.contentSnippet) ? '파일 설명과 검색 발췌'
      : asString(row.description) ? '파일 설명' : '검색 발췌',
    bodyText: [...new Set([asString(row.description), asString(row.contentSnippet)])].filter(Boolean).join('\n\n') || undefined,
  }
}

function sharedDrive(row: Row): ConnectorItem | null {
  const title = asString(row.name)
  if (!title || !asString(row.id)) return null
  const restrictions = asRecord(row.restrictions)
  if (hasError(restrictions)) return null
  const access = [restrictions?.driveMembersOnly === true && '구성원 전용',
    restrictions?.domainUsersOnly === true && '조직 전용'].filter(Boolean).join(' · ')
  return { kind: 'folder', title, href: null, metadata: meta({
    author: row.creator, updated: date(row.createTime), status: row.hidden === true ? '숨김' : undefined, access,
  }) }
}

function revision(row: Row): ConnectorItem | null {
  const version = asString(row.id)
  if (!version) return null
  return { kind: 'file', title: '수정본 ' + version, href: null, metadata: meta({
    editor: row.lastModifyingUserName, type: row.mimeType, updated: row.modifiedTime,
    status: row.pinned === true ? '고정됨' : undefined,
  }) }
}

const roles = new Map([
  ['owner', '소유자'], ['organizer', '관리자'], ['fileOrganizer', '콘텐츠 관리자'], ['writer', '편집자'],
  ['commenter', '댓글 작성자'], ['reader', '뷰어'],
])

function permission(row: Row): ConnectorItem | null {
  const role = asString(row.role)
  const email = asString(row.emailAddress)
  const title = row.id === 'anyoneWithLink' ? '링크가 있는 모든 사용자'
    : asString(row.displayName) ?? email ?? (row.type === 'anyone' ? '모든 사용자' : asString(row.type))
  const scope = row.view === 'metadata' ? '메타데이터만' : row.view === 'published' ? '게시된 버전' : asString(row.view)
  if (!title || !role) return null
  return { kind: 'reference', title, href: null, metadata: meta({
    access: [roles.get(role) ?? role, scope].filter(Boolean).join(' · '), email: email !== title ? email : undefined, due: date(row.expirationTime),
    status: row.pendingOwner === true ? '소유권 이전 대기' : undefined,
  }) }
}

// Use the formatted cells as displayed by Sheets. A formula is never evaluated.
// Multiple GridData ranges keep their own offsets rather than being concatenated.
function grid(block: Row, title: string, masked: boolean): SheetResult | null {
  const { startRow: firstRow = 0, startColumn: firstCol = 0 } = block
  if (!isCount(firstRow) || !isCount(firstCol) || !Array.isArray(block.rowData)) return null
  const rows: SheetCell[][] = []
  for (const raw of block.rowData) {
    const record = asRecord(raw)
    if (!record || hasError(record)) return null
    const values = record.values ?? []
    if (!Array.isArray(values)) return null
    const row: SheetCell[] = []
    for (const rawCell of values) {
      const cell = asRecord(rawCell)
      if (!cell || hasError(cell)) return null
      const value = asRecord(cell.effectiveValue)
      const shown = cell.formattedValue ?? value?.stringValue ?? value?.numberValue ?? value?.boolValue ?? null
      if (shown == null && (cell.effectiveValue != null || cell.userEnteredValue != null)) return null
      if (!isSheetCell(shown)) return null
      row.push(shown)
    }
    rows.push(row)
  }
  const located = !masked || (block.startRow !== undefined && block.startColumn !== undefined)
  const range = located ? title + ' · R' + (firstRow + 1) + 'C' + (firstCol + 1) : title + ' · 시작 위치 미제공'
  return { kind: 'sheet', range, rows }
}

const spreadsheet: Template['decode'] = (_, row, input) => {
  const doc = asRecord(row?.content) ?? row
  if (!doc || hasError(doc) || hasError(asRecord(doc.properties))) return null
  const id = asString(doc.spreadsheetId)
  const args = recordedArgs(input)
  const request = args?.spreadsheetId
  const book = asString(asRecord(doc.properties)?.title)
  if (request != null && id && request !== id) return null
  const results = list(doc.sheets, sheet => {
    const properties = asRecord(sheet.properties)
    const title = asString(properties?.title)
    if (!properties || hasError(properties) || !title) return null
    const tab = properties.sheetId
    const config = asRecord(properties.gridProperties)
    const blocks = sheet.data ?? []
    if (!Array.isArray(blocks) || hasError(config)) return null
    const grids = []
    for (const raw of blocks) {
      const block = asRecord(raw)
      if (!block || hasError(block)) return null
      const cells = grid(block, title, args?.fields != null)
      if (cells) grids.push(cells)
      else if (block.rowData != null) return null
    }
    const rows = nonnegativeInt(config?.rowCount)
    const cols = nonnegativeInt(config?.columnCount)
    return { kind: 'file', title, grids, metadata: meta({ parent: book, type: properties.sheetType,
      size: rows && cols ? rows + '행 × ' + cols + '열' : undefined,
      status: properties.hidden === true ? '숨김' : undefined }),
    href: id && /^[\w-]+$/.test(id) && isCount(tab)
      ? 'https://docs.google.com/spreadsheets/d/' + id + '/edit#gid=' + tab : null }
  })
  return results
}

export const driveTemplates: Registration[] = [
  ...operations('googlesheets', ['get_values'], '범위 조회', sheet),
  ...operations('googlesheets', ['get_spreadsheet'], '스프레드시트', spreadsheet),
  ...operations('googledrive', ['search_files', 'list_recent_files'], '파일 검색', collection('files', driveFile)),
  ...operations('googledrive', ['get_file_metadata'], '파일 정보', googleSingle('fileId', driveFile)),
  ...operations('googledrive', ['get_file_permissions'], '공유 권한', googleCollection('permissions', permission)),
  ...operations('googledrive', ['list_file_revisions'], '수정 기록', googleCollection('revisions', revision)),
  ...operations('googledrive', ['list_shared_drives'], '공유 드라이브', googleCollection('sharedDrives', sharedDrive)),
  ...operations('googledrive', ['get_shared_drive_metadata'], '공유 드라이브 정보', googleSingle('sharedDriveId', sharedDrive)),
]
