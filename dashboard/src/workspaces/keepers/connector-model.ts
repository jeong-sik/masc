import type { MessageBlock } from './connector-slack-text'
import type { Recording } from './connector-recordings'
import type { Letter } from './connector-mail'
import type { Agenda } from './connector-calendar'
import type { AttachmentRef } from '../../api/attachments'
import type { WorkspaceRasterMime } from '../../lib/keeper-media'
import { asRecord, asString } from '../../lib/json-coerce'
import { isSecretJsonKey, isSecretJsonValue } from '../../components/primitives/structured-payload'
import { parseUrl } from '../../lib/parse-url'
import { isCount } from '../../lib/type-guards'

// A service here names a result schema, never an account or a grant.
export const serviceName = {
  cloudevents: 'CloudEvents',
  atlassian: 'Atlassian', github: 'GitHub', googledrive: 'Google Drive', googlesheets: 'Google Sheets',
  slack: 'Slack', asana: 'Asana', notion: 'Notion', gmail: 'Gmail', resend: 'Resend',
  railway: 'Railway', runpod: 'RunPod', cloudflare: 'Cloudflare', aws: 'AWS', sentry: 'Sentry',
  linear: 'Linear', pagerduty: 'PagerDuty', vercel: 'Vercel', zendesk: 'Zendesk',
  datadog: 'Datadog', amplitude: 'Amplitude', supabase: 'Supabase',
  spotify: 'Spotify', applemusic: 'Apple Music', youtube: 'YouTube', daw: 'DAW', figma: 'Figma',
  mcp: 'MCP', masc: 'MASC', vscode: 'VS Code', ide: 'IDE', xcode: 'Xcode', adb: 'ADB', playwright: 'Playwright', 'ego-lite': 'ego-lite',
  microsoft: 'Microsoft', google: 'Google', googledocs: 'Google Docs', googleslides: 'Google Slides',
  googlechat: 'Google Chat', googlecontacts: 'Google Contacts', googletasks: 'Google Tasks',
  googlecalendar: 'Google Calendar', dropbox: 'Dropbox', icloud: 'iCloud', ppt: 'PowerPoint', hwp: '한글', docs: 'Docs',
}
export type Service = keyof typeof serviceName
export type Row = Record<string, unknown>
export type ResultKind = 'page' | 'issue' | 'pull_request' | 'file' | 'reference'
  | 'track' | 'video' | 'design' | 'diagnostic' | 'device' | 'browser' | 'test'
  | 'deployment' | 'instance' | 'log' | 'alert' | 'database'
  | 'task' | 'message' | 'mail' | 'event' | 'folder'

export const columnNames = {
  mediaType: '콘텐츠 유형',
  status: '상태', project: '프로젝트', space: '공간', type: '유형', assignee: '담당자',
  author: '작성자', reviewer: '리뷰 요청', owner: '소유자', updated: '날짜', due: '기한', channel: '채널',
  service: '서비스', environment: '환경', region: '리전', instance: '사양', rate: '시간당 비용',
  firstSeen: '처음 감지', lastSeen: '마지막 감지', commit: '커밋', runNumber: '실행 번호',
  branch: '브랜치', level: '등급', count: '건수', users: '사용자 수',
  subtasks: '하위 작업', parent: '상위 작업', approval: '승인 상태',
  artist: '아티스트', album: '앨범', duration: '길이', instrument: '악기', clips: '클립',
  released: '발매', genre: '장르', show: '프로그램', likes: '좋아요', font: '글꼴', layout: '배치',
  actor: '실행자', elapsed: '소요 시간', event: '이벤트', attempt: '시도', step: '단계', source: '출처',
  path: '파일', code: '코드', model: '모델', host: '호스트', screen: '크기 (px)',
  words: '단어 수', views: '조회 수', sections: '섹션', messages: '대화 메일 수', attachments: '첨부 파일',
  editor: '마지막 편집자', access: '접근', organizer: '주최자', guests: '참석 대상',
  reporter: '보고자', priority: '우선순위', version: '버전', comments: '댓글', replies: '답글', files: '파일 수',
  head: '변경 브랜치', base: '대상 브랜치', added: '추가', deleted: '삭제', labels: '라벨',
  email: '이메일', timeZone: '시간대', unread: '읽지 않음',
  sender: '보낸 사람', recipient: '받는 사람', size: '크기', start: '시작', end: '종료', endExclusive: '종료일(미포함)', location: '위치',
}
export type Dimension = keyof typeof columnNames

export interface Clip {
  readonly name: string
  readonly start: number
  readonly duration: number
}
export interface DesignBounds {
  readonly x: number
  readonly y: number
  readonly width: number
  readonly height: number
}
export interface DesignLayout {
  readonly width: number
  readonly height: number
  readonly layers: readonly (DesignBounds & { readonly key: string; readonly fill: string; readonly opacity: number; readonly label?: string })[]
}

type ItemPreview =
  | { readonly kind: 'video'; readonly videoId: string; readonly poster?: string }
  | { readonly kind: 'swatches'; readonly colors: readonly string[]; readonly layout?: DesignLayout }
  | { readonly kind: 'occurrences'; readonly period: string; readonly buckets: readonly (readonly [string, number])[] }
  | { readonly kind: 'timeline'; readonly end: number; readonly clips: readonly Clip[] }
  | { readonly kind: 'code'; readonly source: string }

export interface ConnectorPerson {
  readonly field: 'assignee' | 'reporter' | 'author' | 'editor' | 'owner' | 'sender' | 'reviewer' | 'actor'
  readonly name: string
  readonly avatar?: string
  readonly handle?: string
  readonly href?: string
}

export interface ConnectorFile {
  readonly name: string
  readonly bytes?: number
  readonly inline?: boolean
  readonly href?: string
  readonly thumbnail?: string
}

export type ConnectorBody =
  | { readonly format: 'markdown' | 'html'; readonly text: string }
  | { readonly format: 'adf'; readonly content: readonly unknown[] }

export interface ConnectorComment {
  readonly id?: string
  readonly parentId?: string
  readonly restrictions?: readonly string[]
  readonly author?: ConnectorPerson
  readonly body: ConnectorBody
  readonly created?: string
}

export interface FileChange {
  readonly filename?: string
  readonly previous?: string
  readonly status?: string
  readonly patch?: string
  readonly added?: number
  readonly deleted?: number
}
export interface ChangeSet {
  readonly kind: 'changes'
  readonly page?: ListResult['page']
  readonly files: readonly FileChange[]
  readonly title?: string
  readonly href?: string
  readonly incomplete?: boolean
}

export interface ProjectField {
  readonly name: string
  readonly values: readonly { readonly text: string; readonly color?: string }[]
  readonly checked?: boolean
}

export interface ActionStep {
  readonly name: string
  readonly number: string
  readonly status: string
  readonly elapsed?: string
}

// Private chart identity, excluded from visible metadata and JSON output.
export const assigneeIdentity = Symbol('assigneeIdentity')

export interface ConnectorItem {
  readonly [assigneeIdentity]?: string
  readonly durationMs?: number
  readonly portrait?: string
  readonly grids?: readonly SheetResult[]
  readonly steps?: readonly ActionStep[]
  readonly replies?: readonly ConnectorItem[]
  readonly quote?: {
    readonly author?: string
    readonly source?: string
    readonly text?: string
    readonly files: readonly ConnectorFile[]
  }
  readonly message?: readonly MessageBlock[]
  readonly recording?: Recording
  readonly properties?: readonly ProjectField[]
  readonly missingBlocks?: boolean
  readonly kind: ResultKind
  readonly changes?: ChangeSet
  readonly agenda?: Agenda
  readonly mail?: Letter
  readonly code?: string
  readonly title: string
  readonly href: string | null
  readonly metadata: Readonly<Partial<Record<Dimension, string>>>
  readonly excerpt?: string
  readonly bodyFormat?: 'markdown' | 'html'
  readonly bodyText?: string
  readonly textLabel?: string
  readonly timestamp?: string
  readonly preview?: ItemPreview
  readonly people?: readonly ConnectorPerson[]
  readonly files?: readonly ConnectorFile[]
  readonly comment?: ConnectorComment
  readonly comments?: readonly ConnectorComment[]
  readonly body?: ConnectorBody
  readonly tags?: readonly string[]
  readonly reactions?: readonly { readonly name: string; readonly count: number }[]
  /** Present on Jira issues even when the workflow category was not reported. */
  readonly statusCategory?: 'new' | 'indeterminate' | 'done' | 'unknown'
  readonly titleEmoji?: string
  readonly parentTitle?: string
}

export type SheetCell = string | number | boolean | null
export function isSheetCell(value: unknown): value is SheetCell {
  // The parsed number may already have lost its last digits. Large IDs
  // represented as strings are safe to show verbatim.
  return value === null || typeof value === 'string' || typeof value === 'boolean'
    || (typeof value === 'number' && Number.isFinite(value) && Math.abs(value) <= Number.MAX_SAFE_INTEGER)
}
export interface SheetResult {
  readonly kind: 'sheet'
  readonly range: string
  readonly columns?: readonly string[]
  readonly rows: readonly (readonly SheetCell[])[]
}
export interface ListResult {
  readonly kind: 'list'
  readonly note?: string
  readonly emptyLabel?: string
  readonly items: readonly ConnectorItem[]
  readonly page?: {
    readonly more: boolean
    readonly incomplete: boolean
    readonly total?: number
    readonly unreadCount?: number
    readonly excluded?: { readonly drafts?: boolean; readonly minimum?: number; readonly reasons?: readonly string[] }
  }
}
export interface DocumentPage {
  readonly format?: 'markdown' | 'code'
  readonly language?: string
  readonly title: string
  readonly text: string
}
export interface DocumentResult {
  readonly kind: 'document'
  readonly note?: string
  readonly layout: 'slides' | 'document'
  readonly title: string
  readonly href: string | null
  readonly pages: readonly DocumentPage[]
}
export type Measurement = readonly [string, number | null]
export interface MetricSeries {
  readonly name: string
  readonly points: readonly Measurement[]
}
export interface MetricsResult {
  readonly kind: 'metrics'
  readonly series: readonly MetricSeries[]
}
export interface InlineImage {
  readonly src: string
  readonly mime: WorkspaceRasterMime
  readonly title: string
}
export interface ImageResult {
  readonly kind: 'images'
  readonly images: readonly InlineImage[]
}
export interface AttachmentResult {
  readonly kind: 'attachments'
  readonly title?: string
  readonly attachments: readonly AttachmentRef[]
}
export type Presentation = ChangeSet | SheetResult | ListResult | DocumentResult | MetricsResult | ImageResult | AttachmentResult

export interface Template {
  readonly resolve?: (input: unknown) => { name: string; args: Row } | undefined
  readonly methods?: ReadonlyMap<string, Pick<Template, 'operation' | 'decode' | 'diff'>>
  readonly diff?: boolean
  readonly visibleText?: (blocks: readonly string[]) => Row | undefined
  readonly documentSource?: 'embedded' | 'drive'
  readonly service: Service
  readonly operation: string
  readonly decode: (value: unknown, envelope: Row | null, input?: unknown, images?: readonly InlineImage[]) => Presentation | null
}
export type ConnectorResult = Pick<Template, 'service' | 'operation'> & Presentation & {
  readonly supplementalImages?: readonly InlineImage[]
  readonly truncated?: boolean
}
export type Registration = readonly [string, Template]

// Some APIs encode a secret as { name: "password", value: "..." } or
// the equivalent columns in a table. Masking JSON properties alone misses it.
const descriptors = new Set(['key', 'name', 'label', 'header', 'field', 'identifier', 'type', 'title'])
export function secretDescriptor(field: string, value: unknown): boolean {
  if (!descriptors.has(field.trim().toLowerCase()) || typeof value !== 'string') return false
  const label = value.trim().replace(/:$/, '').trim()
  return label === '[REDACTED]' || isSecretJsonValue(label)
    || isSecretJsonKey(label.replaceAll(/\s+/g, '_')) || isSecretJsonKey(label.replaceAll(/\s+/g, '-'))
}

// Exact names from Keeper_identity_tools.model_tool_name. Only the host's
// recorded tool name chooses a renderer. Results cannot nominate one.
export function operations(service: Service, names: readonly string[], operation: string,
  decode: Template['decode']): Registration[] {
  return names.map(name => [`${service}_${name}`, { service, operation, decode }])
}

export function recordedArgs(input: unknown): Row | null {
  if (typeof input !== 'string') return asRecord(input)
  try { return asRecord(JSON.parse(input)) } catch { return null }
}

export function hasError(row: Row | null) {
  return !!row && ((Object.hasOwn(row, 'isError') && row.isError !== false)
    || row.partial === true || row.ok === false || row.success === false || row.error != null
    || (row.errors != null && (!Array.isArray(row.errors) || row.errors.length > 0)))
}

export type ItemDecoder = (row: Row, envelope: Row | null, index: number) => ConnectorItem | null

export function list(raw: unknown, decode: ItemDecoder, envelope: Row | null = null): ListResult | null {
  if (!Array.isArray(raw)) return null
  const items: ConnectorItem[] = []
  for (const entry of raw) {
    const row = asRecord(entry)
    if (!row || hasError(row)) return null
    const item = decode(row, envelope, items.length)
    if (!item) return null
    items.push(item)
  }
  return { kind: 'list', items }
}

export function collection(key: string, decode: ItemDecoder): Template['decode'] {
  return (value, envelope) => list(Array.isArray(value) ? value : envelope?.[key], decode, envelope)
}

export function single(decode: ItemDecoder): Template['decode'] {
  return (value, envelope) => list([value], decode, envelope)
}

export function nonnegativeInt(value: unknown): string | undefined {
  return isCount(value) ? String(value) : undefined
}

export function meta(fields: Partial<Record<Dimension, unknown>>): ConnectorItem['metadata'] {
  return Object.fromEntries(Object.entries(fields).flatMap(([key, raw]) => {
    const value = asString(raw)
    return value === undefined ? [] : [[key, value]]
  }))
}

export function markdownBody(value: unknown) {
  // Leading spaces and trailing hard breaks have meaning in Markdown.
  if (typeof value !== 'string') return
  const text = value.trim()
  return text && text !== '[REDACTED]' ? value : undefined
}

export function date(value: unknown): string | undefined {
  const text = asString(value)
  if (!text || !Number.isFinite(Date.parse(text))) return undefined
  return /^\d{4}-\d{2}-\d{2}T/.test(text) ? text.slice(0, 10) : text
}

// Link to an explicitly named service host. A leading dot permits tenant
// subdomains. Never fetch content or load remote icons as a side effect.
export function serviceLink(raw: unknown, ...hosts: string[]): string | null {
  const url = typeof raw === 'string' ? parseUrl(raw) : null
  if (!url || url.protocol !== 'https:' || url.username || url.password || url.port) return null
  for (const [key, value] of url.searchParams) {
    if (isSecretJsonKey(key) || isSecretJsonValue(value)) return null
  }
  if (isSecretJsonValue(url.href)) return null
  return hosts.some(host => host.startsWith('.') ? url.hostname.endsWith(host) : url.hostname === host)
    ? url.href : null
}
