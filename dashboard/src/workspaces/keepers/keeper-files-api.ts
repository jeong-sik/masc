/**
 * A Keeper's files as the Files tab reads them.
 *
 * - GET /api/v1/workspace/children?keeper=<k>&path=<dir>&limit=<n> (flat
 *   list of tree nodes): one level of the Keeper's tree, `path=` for the top.
 *   A microVM or remote_ssh Keeper's tree is read in its sandbox (#57150). A
 *   guest that is not running and a read that failed are two 503 codes.
 * - GET /api/v1/workspace/file?keeper=<k>&path=<p> (`{ ok, content, revision }`).
 * - GET /api/v1/lsp/question?keeper=<k>&question=definition|hover|references
 *   &path=&line=&symbol=&occurrence= (CanAdmin, `{ ok, data }`): the Keeper's
 *   language server, run in its sandbox, about one name on one line.
 *
 * Each level, file and answer is read when the reader opens it.
 */

import {
  apiRequest,
  resourceCache,
  type ApiError,
  type Observed,
} from '../../core'
import { SERVER_BOOTING_CODE } from '../../core/server-boot'
import {
  describeWireType,
  expectRequiredNumberField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'

export interface FilesTreeNode {
  /** Relative to the Keeper's root; what the file and children reads take. */
  readonly path: string
  readonly label: string
  readonly hasChildren: boolean
}

export interface FilesFileRead {
  readonly content: string
  readonly revision: string
}

const CHILDREN_CONTEXT = 'GET /api/v1/workspace/children'
const FILE_CONTEXT = 'GET /api/v1/workspace/file'
const ASK_CONTEXT = 'GET /api/v1/lsp/question'

/** The widest level one read asks for, the server's own cap. */
export const FILES_LEVEL_LIMIT = 2000

const LEVEL_TTL_MS = 15_000
const FILE_TTL_MS = 15_000
const ANSWER_TTL_MS = 30_000

function expectBooleanField(rec: Record<string, unknown>, field: string, context: string): boolean {
  const value = rec[field]
  if (typeof value !== 'boolean') {
    throw new Error(`${context}: "${field}" 필드는 필수 참/거짓입니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

export function decodeTreeLevel(raw: unknown): readonly FilesTreeNode[] {
  if (!Array.isArray(raw)) {
    throw new Error(`${CHILDREN_CONTEXT}: 노드 목록이어야 합니다 (${describeWireType(raw)} 수신).`)
  }
  return raw.map((item) => {
    const rec = expectWireRecord(item, CHILDREN_CONTEXT)
    return {
      path: expectRequiredStringField(rec, 'path', CHILDREN_CONTEXT),
      label: expectRequiredStringField(rec, 'label', CHILDREN_CONTEXT),
      hasChildren: expectBooleanField(rec, 'hasChildren', CHILDREN_CONTEXT),
    }
  })
}

export function decodeFileRead(raw: unknown): FilesFileRead {
  const rec = expectWireRecord(raw, FILE_CONTEXT)
  if (rec['ok'] !== true) {
    throw new Error(`${FILE_CONTEXT}: ok가 true가 아닌 응답입니다.`)
  }
  return {
    content: expectRequiredStringField(rec, 'content', FILE_CONTEXT),
    revision: expectRequiredStringField(rec, 'revision', FILE_CONTEXT),
  }
}

export const levelKey = (keeper: string, dir: string): string => `keepers:files:level:${keeper}:${dir}`
export const fileKey = (keeper: string, path: string): string => `keepers:files:file:${keeper}:${path}`

export function loadLevel(
  keeper: string,
  dir: string,
  reason: 'mount' | 'manual',
): Promise<Observed<readonly FilesTreeNode[]>> {
  const query =
    `keeper=${encodeURIComponent(keeper)}&path=${encodeURIComponent(dir)}&limit=${FILES_LEVEL_LIMIT}`
  return resourceCache.fetch<readonly FilesTreeNode[]>(
    levelKey(keeper, dir),
    (signal) => apiRequest<readonly FilesTreeNode[]>({
      method: 'GET',
      path: `/api/v1/workspace/children?${query}`,
      envelope: 'flat',
      decode: decodeTreeLevel,
      signal,
    }),
    { ttlMs: LEVEL_TTL_MS, reason },
  )
}

export function loadFile(
  keeper: string,
  path: string,
  reason: 'mount' | 'manual',
): Promise<Observed<FilesFileRead>> {
  const query = `keeper=${encodeURIComponent(keeper)}&path=${encodeURIComponent(path)}`
  return resourceCache.fetch<FilesFileRead>(
    fileKey(keeper, path),
    (signal) => apiRequest<FilesFileRead>({
      method: 'GET',
      path: `/api/v1/workspace/file?${query}`,
      envelope: 'flat',
      decode: decodeFileRead,
      signal,
    }),
    { ttlMs: FILE_TTL_MS, reason },
  )
}

/* A 404 never reaches these: the cache keeps it as `absent` (see
   resource-cache.ts), and the tab says what is missing there. */

/** A read the sandbox did not serve, by the server's code: the guest is not
 *  running, or it was not reached or failed. The server's own start-up refusal
 *  is also a 503. `null` when the failure is about something else. */
export function sandboxFailureText(error: ApiError): string | null {
  switch (error.code) {
    case SERVER_BOOTING_CODE:
      return error.message
    case 'workspace_sandbox_not_running':
      return 'Keeper의 샌드박스가 꺼져 있습니다. Keeper가 턴을 돌면 다시 읽을 수 있습니다.'
    case 'workspace_sandbox_not_read':
      return 'Keeper의 샌드박스를 읽지 못했습니다. 까닭은 서버 로그에 있습니다.'
    default:
      return null
  }
}

/** What a failed tree read says. A sandbox that is not running is a fact
 *  about the Keeper, not an empty tree. */
export function treeFailureText(error: ApiError): string {
  const sandbox = sandboxFailureText(error)
  if (sandbox !== null) return sandbox
  if (error.status === 400) return '경로가 올바르지 않습니다.'
  return error.message
}

/** What a failed file read says. */
export function fileFailureText(error: ApiError): string {
  const sandbox = sandboxFailureText(error)
  if (sandbox !== null) return sandbox
  if (error.status === 413) return '파일이 읽기 한도보다 큽니다.'
  if (error.status === 400) return '경로가 올바르지 않습니다.'
  return error.message
}

/** The text a 404 leaves behind as `absent`, said for what was read. */
export const TREE_ABSENT_TEXT = '이 Keeper의 작업 폴더를 찾지 못했습니다.'
/** The same 404 for somebody the server does not show the files to. */
export const TREE_NOT_YOURS_TEXT = '이 Keeper의 파일은 Keeper 주인과 관리자만 볼 수 있습니다.'
export const FILE_ABSENT_TEXT = '파일이 없습니다.'

/* --- which files a language server answers about ----------------------- */

/** The extensions a Keeper's language server covers. Mirrors
 *  `extensions_of_language` / `covered_extensions` in
 *  lib/lsp_client/lsp_process_manager.ml; the server refuses any other with
 *  "no language server covers .x", so the tab does not ask. */
export const LSP_COVERED_EXTENSIONS = [
  '.ml', '.mli', '.ts', '.tsx', '.js', '.jsx', '.mjs', '.cjs', '.py', '.pyi', '.rs', '.go',
  '.c', '.h', '.cc', '.cpp', '.cxx', '.hpp', '.hh', '.hxx', '.swift', '.java', '.kt', '.kts',
  '.rb', '.php', '.lua', '.sh', '.bash', '.zsh', '.json', '.yml', '.yaml', '.zig', '.hs',
  '.ex', '.exs', '.dart', '.scala', '.sc', '.cs', '.md', '.markdown',
] as const

/** A path's extension as the server reads it (OCaml `Filename.extension`,
 *  lowercased): from the last dot of the base name, empty for none and for
 *  a name that only starts with a dot. */
export function fileExtension(path: string): string {
  const base = path.slice(path.lastIndexOf('/') + 1)
  const dot = base.lastIndexOf('.')
  if (dot <= 0 || dot === base.length - 1) return ''
  return base.slice(dot).toLowerCase()
}

export function languageServerCovers(path: string): boolean {
  return (LSP_COVERED_EXTENSIONS as readonly string[]).includes(fileExtension(path))
}

/** What the tab says instead of asking about a file no server covers. */
export function noLanguageServerText(path: string): string {
  const extension = fileExtension(path)
  return extension === ''
    ? '확장자가 없는 파일은 언어 서버가 없습니다.'
    : `${extension} 파일은 언어 서버가 없습니다.`
}

/* --- the names on a line, and what is asked about one ------------------ */

export type NameQuestion = 'definition' | 'hover' | 'references'

export interface LineName {
  readonly name: string
  /** 1-based, among the name's starts on the line, overlapping ones
   *  included: the server finds the asked start by this count. */
  readonly occurrence: number
}

const isNameStart = (c: string): boolean => /[A-Za-z_]/.test(c)
const isNameChar = (c: string): boolean => /[A-Za-z0-9_']/.test(c)

/** The starts of `needle` in `line` before index `upto`, overlapping ones
 *  included, as the server counts them (`Lsp_position.columns_of`). */
export function startsBefore(line: string, needle: string, upto: number): number {
  let count = 0
  for (let i = 0; i < upto && i + needle.length <= line.length; i += 1) {
    if (line.startsWith(needle, i)) count += 1
  }
  return count
}

/** Each name once, at its first start as a whole word, in the order the
 *  line gives them: the TUI's name picker rule (`names_on_line` in
 *  lib/masc_tui/store/infra_store.ml). A name is an ASCII identifier (`_`
 *  and, inside it, digits and `'`); the TUI is ASCII-only too, so a
 *  non-ASCII letter ends a name in both (`café` → `caf`). */
export function namesOnLine(line: string): readonly LineName[] {
  const names: LineName[] = []
  const seen = new Set<string>()
  let i = 0
  while (i < line.length) {
    const c = line.charAt(i)
    if (isNameStart(c) && (i === 0 || !isNameChar(line.charAt(i - 1)))) {
      let j = i + 1
      while (j < line.length && isNameChar(line.charAt(j))) j += 1
      const name = line.slice(i, j)
      if (!seen.has(name)) {
        seen.add(name)
        names.push({ name, occurrence: startsBefore(line, name, i) + 1 })
      }
      i = j
    } else {
      i += 1
    }
  }
  return names
}

export interface AnswerLocation {
  /** Relative to the Keeper's root when `inWorkspace`, else as the server spelled it. */
  readonly path: string
  readonly inWorkspace: boolean
  readonly line: number
  readonly character: number
}

export type NameAnswer =
  | { readonly kind: 'locations'; readonly question: NameQuestion; readonly locations: readonly AnswerLocation[] }
  | { readonly kind: 'hover'; readonly text: string | null }

function decodeLocation(raw: unknown): AnswerLocation {
  const rec = expectWireRecord(raw, ASK_CONTEXT)
  return {
    path: expectRequiredStringField(rec, 'path', ASK_CONTEXT),
    inWorkspace: expectBooleanField(rec, 'in_workspace', ASK_CONTEXT),
    line: expectRequiredNumberField(rec, 'line', ASK_CONTEXT),
    character: expectRequiredNumberField(rec, 'character', ASK_CONTEXT),
  }
}

/** The route's `data` for a question about a name. */
export function decodeNameAnswer(raw: unknown): NameAnswer {
  const rec = expectWireRecord(raw, ASK_CONTEXT)
  const question = expectRequiredStringField(rec, 'question', ASK_CONTEXT)
  switch (question) {
    case 'hover': {
      const text = rec['text']
      if (text !== null && typeof text !== 'string') {
        throw new Error(`${ASK_CONTEXT}: "text" 필드는 문자열이나 null 이어야 합니다 (${describeWireType(text)} 수신).`)
      }
      return { kind: 'hover', text }
    }
    case 'definition':
    case 'references': {
      const locations = rec['locations']
      if (!Array.isArray(locations)) {
        throw new Error(`${ASK_CONTEXT}: "locations" 필드는 목록이어야 합니다 (${describeWireType(locations)} 수신).`)
      }
      return { kind: 'locations', question, locations: locations.map(decodeLocation) }
    }
    default:
      throw new Error(`${ASK_CONTEXT}: 이름에 대한 답이 아닙니다 (question=${question}).`)
  }
}

export interface NameAsk {
  readonly keeper: string
  readonly path: string
  readonly line: number
  readonly name: LineName
  readonly question: NameQuestion
}

export const answerKey = (ask: NameAsk): string =>
  `keepers:files:ask:${ask.keeper}:${ask.question}:${ask.path}:${ask.line}:${ask.name.name}:${ask.name.occurrence}`

export function loadNameAnswer(ask: NameAsk, reason: 'mount' | 'manual'): Promise<Observed<NameAnswer>> {
  const query = [
    `keeper=${encodeURIComponent(ask.keeper)}`,
    `question=${ask.question}`,
    `path=${encodeURIComponent(ask.path)}`,
    `line=${ask.line}`,
    `symbol=${encodeURIComponent(ask.name.name)}`,
    `occurrence=${ask.name.occurrence}`,
  ].join('&')
  return resourceCache.fetch<NameAnswer>(
    answerKey(ask),
    (signal) => apiRequest<NameAnswer>({
      method: 'GET',
      path: `/api/v1/lsp/question?${query}`,
      envelope: 'ok_data',
      decode: decodeNameAnswer,
      signal,
    }),
    { ttlMs: ANSWER_TTL_MS, reason },
  )
}

/** What a failed question says. The route is the operator's. */
export function answerFailureText(error: ApiError): string {
  if (error.kind === 'forbidden') return '언어 서버 질문은 운영자 세션에서만 할 수 있습니다.'
  return error.message
}
