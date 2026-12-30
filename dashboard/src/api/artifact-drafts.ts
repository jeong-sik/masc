/**
 * Typed HTTP client & strict decoders for shared Markdown artifact block drafts
 * (`POST /api/v1/artifact-drafts`, `GET /api/v1/artifact-drafts/:id`,
 * `POST /api/v1/artifact-drafts/:id/{saves,discussion,publications,exports}`,
 * `POST /api/v1/artifact-drafts/imports`).
 *
 * Zero Yjs / zero browser Office bundle bloat.
 */

import { isArtifactFormat, type ArtifactFormat } from './artifact-format'
import type { ObserverFrame } from '../core/observer'
import { type ApiError, apiGet, apiMutate, decodeFailed } from '../core/transport'
import { confirmDiscussion, type DiscussionSubmission } from './draft-discussion-receipt'
import { err, ok, type Result } from '../lib/result'
import {
  DOCUMENT_RENDERER_SETUP_COMMAND,
  DOCUMENT_FORMAT_WIRE_MIME,
  decodeStoredAttachment,
  parseDocumentFormat,
  type AttachmentRef,
  type DocumentFormat,
} from './attachments'
import { isRecord } from '../lib/type-guards'
import { asCount, asSafeInt } from '../lib/json-coerce'
import { isCanonicalUuidV7, uuidV7 } from '../lib/uuid'
import { isValidPublishedArtifactId, isWorkspaceAttachmentId, isWorkspaceMediaSha256 } from '../lib/keeper-media'

export interface DraftTarget {
  readonly artifact_id: string
  readonly generation: string
}

export type InlineSpan =
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'mention'; readonly keeper: string }

export type HeadingLevel = 'h1' | 'h2' | 'h3'
export type CalloutTone = 'note' | 'warning' | 'decision'

export interface ChecklistItem {
  readonly checked: boolean
  readonly text: readonly InlineSpan[]
}

export type DraftBlockBody =
  | { readonly kind: 'heading'; readonly level: HeadingLevel; readonly text: readonly InlineSpan[] }
  | { readonly kind: 'paragraph'; readonly text: readonly InlineSpan[] }
  | { readonly kind: 'bullets'; readonly items: readonly (readonly InlineSpan[])[] }
  | { readonly kind: 'numbered'; readonly items: readonly (readonly InlineSpan[])[] }
  | { readonly kind: 'checklist'; readonly items: readonly ChecklistItem[] }
  | {
      readonly kind: 'table'
      readonly header: readonly (readonly InlineSpan[])[]
      readonly rows: readonly (readonly (readonly InlineSpan[])[])[]
    }
  | { readonly kind: 'code'; readonly language: string | null; readonly text: string }
  | { readonly kind: 'quote'; readonly text: readonly InlineSpan[] }
  | { readonly kind: 'callout'; readonly tone: CalloutTone; readonly text: readonly InlineSpan[] }
  | { readonly kind: 'toggle'; readonly summary: readonly InlineSpan[] }
  | { readonly kind: 'media'; readonly attachment: string; readonly caption: readonly InlineSpan[] }
  | { readonly kind: 'youtube'; readonly id: string; readonly start_sec: number | null }
  | { readonly kind: 'math'; readonly text: string }
  | { readonly kind: 'divider' }

export interface DraftBlock {
  readonly id: string
  readonly parent: string | null
  readonly body: DraftBlockBody
  readonly rev: number
  readonly edited_by: string
  readonly edited_at: string
}

export interface DraftPosition {
  readonly parent: string | null
  readonly after: string | null
}

export type DraftAuthorOp =
  | { readonly op: 'insert'; readonly id: string; readonly at: DraftPosition; readonly body: unknown }
  | { readonly op: 'update'; readonly id: string; readonly body: unknown }
  | { readonly op: 'move'; readonly id: string; readonly at: DraftPosition }
  | { readonly op: 'delete'; readonly id: string }

export type DraftHunk =
  | { readonly kind: 'same'; readonly lines: readonly string[] }
  | {
      readonly kind: 'changed'
      readonly base: readonly string[]
      readonly ours: readonly string[]
      readonly theirs: readonly string[]
    }

export type DraftStructureProblem = 'parent_not_toggle' | 'has_children' | 'cycle'

export type DraftConflictReason =
  | { readonly kind: 'overlap'; readonly hunks: readonly DraftHunk[] }
  | { readonly kind: 'kind_changed' }
  | { readonly kind: 'deleted_meanwhile' }
  | { readonly kind: 'changed_meanwhile' }
  | { readonly kind: 'anchor_gone' }
  | { readonly kind: 'structure'; readonly problem: DraftStructureProblem }

export interface DraftBlockConflict {
  readonly block: string
  readonly reason: DraftConflictReason
}

export type DraftSaveResult =
  | {
      readonly status: 'saved'
      readonly target: DraftTarget
      readonly expected: number
      readonly request: string
      readonly rev: number
      readonly blocks: readonly DraftBlock[]
      readonly merged: readonly string[]
      readonly next_request_id: string
    }
  | {
      readonly status: 'conflict'
      readonly current_rev: number
      readonly conflicts: readonly DraftBlockConflict[]
      readonly merged: readonly DraftBlock[]
    }
  | { readonly status: 'generation_changed'; readonly target: DraftTarget }
  | { readonly status: 'invalid'; readonly message: string }
  | { readonly status: 'unavailable'; readonly message: string }
  | { readonly status: 'commit_uncertain' }

export interface DraftAnchor {
  readonly block: string
  readonly quote: string
  readonly prefix: string
  readonly suffix: string
}

export type DraftAnchorState =
  | { readonly state: 'anchored'; readonly start: number; readonly stop: number }
  | { readonly state: 'anchor_lost' }
  | { readonly state: 'anchor_ambiguous'; readonly matches: number }
  | { readonly state: 'block_gone' }

export type MentionDeliveryKind =
  | 'passive'
  | 'pending'
  | 'accepted'
  | 'already_accepted'
  | 'deferred'
  | 'rejected'
  | 'not_recorded'
  | 'lookup_unavailable'

export interface MentionDeliveryStatus {
  readonly kind: MentionDeliveryKind
  readonly reason: string | null
}

export interface DraftMentionReceipt {
  readonly keeper: string
  readonly request_id: string
  readonly delivery: MentionDeliveryStatus | null
}

export interface DraftReply {
  readonly id: string
  readonly actor: string
  readonly at: string
  readonly body: readonly InlineSpan[]
  readonly body_text: string
  readonly mentions: readonly DraftMentionReceipt[]
}

export interface DraftAnswer {
  readonly draft_revision: number
  readonly actor: string
  readonly at: string
}

export interface DraftThread {
  readonly id: string
  readonly anchor: DraftAnchor
  readonly anchor_state: DraftAnchorState
  readonly author: string
  readonly created_at: string
  readonly body: readonly InlineSpan[]
  readonly body_text: string
  readonly mentions: readonly DraftMentionReceipt[]
  readonly proposal: string | null
  readonly proposal_status: 'none' | 'pending' | 'accepted' | 'rejected'
  readonly applied_revision: number | null
  readonly status: 'open' | 'resolved'
  readonly replies: readonly DraftReply[]
  readonly answers: readonly DraftAnswer[]
}

export const DRAFT_EXPORT_FORMATS = ['docx', 'pptx', 'pdf', 'xlsx', 'hwpx', 'hwp'] as const
export type DraftExportFormat = (typeof DRAFT_EXPORT_FORMATS)[number]

export interface DraftExportReceipt {
  readonly format: DraftExportFormat
  readonly attachment: string
  readonly draft_revision: number
  readonly actor: string
  readonly at: string
}

export interface PublishedArtifactSummary {
  readonly id: string
  readonly revision: number
  readonly title: string
  readonly summary: string
  readonly format: ArtifactFormat
  readonly author: string
  readonly created_at: string
  readonly sha256: string
  readonly bytes: number | null
  readonly task_id: string | null
  readonly goal_id: string | null
  readonly url: string | null
}

export interface DraftFullView {
  readonly mode: 'full'
  readonly target: DraftTarget
  readonly base_publication: number
  readonly base_sha256: string
  readonly rev: number
  readonly blocks: readonly DraftBlock[]
  readonly content: string
  readonly threads: readonly DraftThread[]
  readonly exports?: readonly DraftExportReceipt[]
  readonly next_request_id: string
}

export interface DraftDeltaView {
  readonly mode: 'delta'
  readonly target: DraftTarget
  readonly base_publication: number
  readonly base_sha256: string
  readonly from_rev: number
  readonly rev: number
  readonly changed_blocks: readonly DraftBlock[]
  readonly deleted_blocks: readonly string[]
  readonly block_order: readonly string[]
  readonly threads: readonly DraftThread[]
  readonly exports?: readonly DraftExportReceipt[]
  readonly next_request_id: string
}

export type DraftExportResult =
  | {
      readonly status: 'exported'
      readonly target: DraftTarget
      readonly export_id: string
      readonly format: DraftExportFormat
      readonly draft_revision: number
      readonly attachment: AttachmentRef
      readonly export: DraftExportReceipt
      readonly exports: readonly DraftExportReceipt[]
    }
  | { readonly status: 'no_table'; readonly message: string }
  | { readonly status: 'unsupported_hwpx_export'; readonly message: string }
  | { readonly status: 'document_refused'; readonly message: string }
  | { readonly status: 'image_missing'; readonly message: string; readonly setup_command: string }
  | { readonly status: 'renderer_unavailable'; readonly message: string }
  | { readonly status: 'draft_generation_changed'; readonly target: DraftTarget | null; readonly message: string }

export type DraftImportResult =
  | {
      readonly status: 'imported'
      readonly source_attachment_id: string
      readonly source_format: DocumentFormat
      readonly artifact: PublishedArtifactSummary
      readonly draft: DraftFullView
    }
  | { readonly status: 'draft_open_failed'; readonly artifact: PublishedArtifactSummary; readonly message: string }
  | { readonly status: 'attachment_not_found'; readonly message: string }
  | { readonly status: 'unsupported_import_format'; readonly message: string }
  | { readonly status: 'empty_document'; readonly message: string }
  | { readonly status: 'document_refused'; readonly message: string }
  | { readonly status: 'image_missing'; readonly message: string; readonly setup_command: string }
  | { readonly status: 'renderer_unavailable'; readonly message: string }

export type DraftReadView = DraftFullView | DraftDeltaView

export interface DraftDiscussionResponse {
  readonly view: DraftFullView
  readonly replayed: boolean
  readonly mention_deliveries: readonly DraftMentionReceipt[]
}

export interface DraftPublicationRecovery {
  readonly target: DraftTarget
  readonly draft_revision: number
  readonly recover_publication: number
}

export type DraftPublishResult =
  | {
      readonly status: 'published'
      readonly already_current: boolean
      readonly draft_revision: number
      readonly base_publication: number
      readonly base_sha256: string
      readonly rev: number
      readonly target: DraftTarget
      readonly next_request_id: string
    }
  | { readonly status: 'publication_moved'; readonly latest: number; readonly message: string }
  | { readonly status: 'base_uncertain'; readonly recovery: DraftPublicationRecovery; readonly message: string }
  | { readonly status: 'generation_changed'; readonly target: DraftTarget; readonly message: string }

export type DraftDiscussionCommand =
  | { readonly kind: 'comment'; readonly anchor: DraftAnchor; readonly body: string; readonly proposal?: string }
  | { readonly kind: 'reply'; readonly thread_id: string; readonly body: string }
  | { readonly kind: 'resolve'; readonly thread_id: string }
  | { readonly kind: 'reopen'; readonly thread_id: string }
  | { readonly kind: 'accept'; readonly thread_id: string }
  | { readonly kind: 'reject'; readonly thread_id: string }

// ── UUIDv7 generator (RFC 9562 lowercase) ─────────────────────────────────

export function generateUuidV7(): string {
  const bytes = new Uint8Array(16)
  if (typeof crypto !== 'undefined' && typeof crypto.getRandomValues === 'function') {
    crypto.getRandomValues(bytes)
  } else {
    for (let i = 0; i < 16; i += 1) {
      bytes[i] = Math.floor(Math.random() * 256)
    }
  }
  const now = BigInt(Date.now())
  bytes[0] = Number((now >> 40n) & 0xffn)
  bytes[1] = Number((now >> 32n) & 0xffn)
  bytes[2] = Number((now >> 24n) & 0xffn)
  bytes[3] = Number((now >> 16n) & 0xffn)
  bytes[4] = Number((now >> 8n) & 0xffn)
  bytes[5] = Number(now & 0xffn)
  bytes[6] = (bytes[6]! & 0x0f) | 0x70
  bytes[8] = (bytes[8]! & 0x3f) | 0x80
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('')
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`
}

// ── Inline & Block Markdown helpers ───────────────────────────────────────

export function inlineSpansToText(spans: readonly InlineSpan[]): string {
  return spans.map((s) => (s.kind === 'mention' ? `@${s.keeper}` : s.text)).join('')
}

/**
 * Escapes `\` and `|` inside a Markdown table cell for lossless editor
 * round-tripping (`validateAndBuildAuthorBodyPayload` unescapes the exact pair).
 */
export function escapeTableCellText(cell: string): string {
  return cell
    .replace(/\r?\n/g, ' ')
    .replace(/\\/g, '\\\\')
    .replace(/\|/g, '\\|')
}

function escapeAnchorTableCellText(cell: string): string {
  const flat = cell.replace(/\r?\n/g, ' ')
  let out = ''
  let backslashes = 0
  for (let i = 0; i < flat.length; i++) {
    const ch = flat[i]!
    if (ch === '`' && backslashes % 2 === 0) {
      let j = i
      while (j < flat.length && flat[j] === '`') j++
      const ticks = j - i
      let closeEnd = -1
      for (let k = j; k < flat.length; ) {
        if (flat[k] === '`') {
          let m = k
          while (m < flat.length && flat[m] === '`') m++
          if (m - k === ticks) {
            closeEnd = m
            break
          }
          k = m
        } else {
          k++
        }
      }
      if (closeEnd !== -1) {
        out += flat.slice(i, closeEnd)
        i = closeEnd - 1
        backslashes = 0
        continue
      }
      out += flat.slice(i, j)
      i = j - 1
      backslashes = 0
      continue
    }
    if (ch === '\\') {
      out += '\\'
      backslashes++
    } else if (ch === '|') {
      out += backslashes % 2 === 0 ? '\\|' : '|'
      backslashes = 0
    } else {
      out += ch
      backslashes = 0
    }
  }
  return out
}

function parseEscapedTableRow(line: string): string[] {
  let s = line.trim()
  if (s.startsWith('|')) {
    s = s.slice(1)
  }
  if (s.endsWith('|')) {
    let bs = 0
    for (let i = s.length - 2; i >= 0 && s[i] === '\\'; i--) bs++
    if (bs % 2 === 0) {
      s = s.slice(0, -1)
    }
  }
  const cells: string[] = []
  let cur = ''
  for (let i = 0; i < s.length; i++) {
    const ch = s[i]!
    if (ch === '\\' && i + 1 < s.length && (s[i + 1] === '|' || s[i + 1] === '\\')) {
      cur += s[i + 1]!
      i++
    } else if (ch === '|') {
      cells.push(cur.trim())
      cur = ''
    } else {
      cur += ch
    }
  }
  cells.push(cur.trim())
  return cells
}

function isTableHeaderSeparatorRow(line: string, expectedCols: number): boolean {
  const cells = parseEscapedTableRow(line)
  return cells.length === expectedCols && cells.every((c) => /^:?-{3,}:?$/.test(c))
}

export function renderDraftBlockToMarkdown(body: DraftBlockBody): string {
  switch (body.kind) {
    case 'heading': {
      const hashes = body.level === 'h1' ? '#' : body.level === 'h2' ? '##' : '###'
      return `${hashes} ${inlineSpansToText(body.text)}`
    }
    case 'paragraph':
      return inlineSpansToText(body.text)
    case 'bullets':
      return body.items.map((it) => `- ${inlineSpansToText(it)}`).join('\n')
    case 'numbered':
      return body.items.map((it, idx) => `${idx + 1}. ${inlineSpansToText(it)}`).join('\n')
    case 'checklist':
      return body.items.map((it) => `- [${it.checked ? 'x' : ' '}] ${inlineSpansToText(it.text)}`).join('\n')
    case 'table': {
      const head = `| ${body.header.map((c) => escapeTableCellText(inlineSpansToText(c))).join(' | ')} |`
      const sep = `| ${body.header.map(() => '---').join(' | ')} |`
      const rows = body.rows.map((r) => `| ${r.map((c) => escapeTableCellText(inlineSpansToText(c))).join(' | ')} |`)
      return [head, sep, ...rows].join('\n')
    }
    case 'code':
      return `\`\`\`${body.language ?? ''}\n${body.text}\n\`\`\``
    case 'quote':
      return inlineSpansToText(body.text).split('\n').map((l) => `> ${l}`).join('\n')
    case 'callout': {
      const tag = body.tone === 'warning' ? 'WARNING' : body.tone === 'decision' ? 'DECISION' : 'NOTE'
      const lines = inlineSpansToText(body.text).split('\n').map((l) => `> ${l}`)
      return [`> [!${tag}]`, ...lines].join('\n')
    }
    case 'toggle':
      return inlineSpansToText(body.summary)
    case 'media':
      return `![${inlineSpansToText(body.caption)}](/api/v1/attachments/${body.attachment})`
    case 'youtube': {
      const t = body.start_sec !== null && body.start_sec > 0 ? `&t=${body.start_sec}` : ''
      return `![youtube](https://www.youtube.com/watch?v=${body.id}${t})`
    }
    case 'math':
      return `\`\`\`math\n${body.text}\n\`\`\``
    case 'divider':
      return '---'
  }
}

/**
 * Exact wire-matched block source matching server `Draft_block_markdown.render_body`
 * (used for block-anchored comment `quote`/`prefix`/`suffix` extraction).
 */
export function renderDraftBlockAnchorSource(body: DraftBlockBody): string {
  if (body.kind === 'toggle') {
    return `:::toggle ${inlineSpansToText(body.summary)}\n:::`
  }
  if (body.kind === 'table') {
    const head = `| ${body.header.map((c) => escapeAnchorTableCellText(inlineSpansToText(c))).join(' | ')} |`
    const sep = `| ${body.header.map(() => '---').join(' | ')} |`
    const rows = body.rows.map((r) => `| ${r.map((c) => escapeAnchorTableCellText(inlineSpansToText(c))).join(' | ')} |`)
    return [head, sep, ...rows].join('\n')
  }
  return renderDraftBlockToMarkdown(body)
}

export function blockKindLabel(body: DraftBlockBody): string {
  switch (body.kind) {
    case 'heading':
      return body.level.toUpperCase()
    case 'paragraph':
      return 'P'
    case 'bullets':
      return 'UL'
    case 'numbered':
      return 'OL'
    case 'checklist':
      return 'TODO'
    case 'table':
      return 'TABLE'
    case 'code':
      return body.language ? `CODE:${body.language}` : 'CODE'
    case 'quote':
      return 'QUOTE'
    case 'callout':
      return body.tone.toUpperCase()
    case 'toggle':
      return 'TOGGLE'
    case 'media':
      return 'MEDIA'
    case 'youtube':
      return 'YOUTUBE'
    case 'math':
      return 'MATH'
    case 'divider':
      return 'HR'
  }
}

/**
 * Validates and converts edited block text back into the server's strict
 * authoring JSON body payload for `POST /api/v1/artifact-drafts/:id/saves`.
 * Never silently drops or truncates table cells/rows.
 */
export function validateAndBuildAuthorBodyPayload(
  prev: DraftBlockBody,
  editedText: string,
): Result<Record<string, unknown>, string> {
  const lines = editedText.replace(/\r\n/g, '\n').split('\n')
  switch (prev.kind) {
    case 'heading': {
      const m = /^(#{1,3})\s+(.*)$/.exec(editedText.trim())
      const level: HeadingLevel = m ? (m[1]!.length === 1 ? 'h1' : m[1]!.length === 2 ? 'h2' : 'h3') : prev.level
      const text = m ? m[2]! : editedText.trim()
      return ok({ kind: 'heading', level, text })
    }
    case 'paragraph':
      return ok({ kind: 'paragraph', text: editedText })
    case 'bullets': {
      const items = lines
        .map((l) => l.replace(/^\s*[-*+]\s+/, '').trim())
        .filter((l) => l.length > 0)
      return ok({ kind: 'bullets', items: items.length > 0 ? items : [''] })
    }
    case 'numbered': {
      const items = lines
        .map((l) => l.replace(/^\s*\d+[.)]\s+/, '').trim())
        .filter((l) => l.length > 0)
      return ok({ kind: 'numbered', items: items.length > 0 ? items : [''] })
    }
    case 'checklist': {
      const items = lines
        .map((l) => l.trim())
        .filter((l) => l.length > 0)
        .map((l) => {
          const m = /^-\s*\[([ xX])\]\s*(.*)$/.exec(l)
          if (m) return { checked: m[1]!.toLowerCase() === 'x', text: m[2]! }
          return { checked: false, text: l.replace(/^[-*+]\s+/, '') }
        })
      return ok({ kind: 'checklist', items: items.length > 0 ? items : [{ checked: false, text: '' }] })
    }
    case 'table': {
      const nonEmpty = lines.filter((l) => l.trim().length > 0)
      if (nonEmpty.length === 0) {
        return err('표 헤더 행이 비어 있습니다.')
      }
      const header = parseEscapedTableRow(nonEmpty[0]!)
      if (header.length === 0) {
        return err('표에는 최소 1개 이상의 열이 필요합니다.')
      }
      // Strip ONLY the 2nd line when it is a header separator row (`---`),
      // preserving data rows such as `["-", "-"]` or `["", ""]` intact!
      const bodyStartIdx =
        nonEmpty.length >= 2 && isTableHeaderSeparatorRow(nonEmpty[1]!, header.length)
          ? 2
          : 1
      const rows: string[][] = []
      for (let idx = bodyStartIdx; idx < nonEmpty.length; idx++) {
        const cols = parseEscapedTableRow(nonEmpty[idx]!)
        if (cols.length !== header.length) {
          return err(
            `표 ${rows.length + 1}번째 데이터 행의 열 수(${cols.length})가 헤더 열 수(${header.length})와 다릅니다. 셀 안의 | 는 \\| 로 이스케이프하세요.`,
          )
        }
        rows.push(cols)
      }
      return ok({ kind: 'table', header, rows })
    }
    case 'code': {
      const fence = /^```([A-Za-z0-9_+.#-]*)\n([\s\S]*?)\n```$/.exec(editedText.trim())
      const language = fence ? (fence[1] || null) : prev.language
      const text = fence ? fence[2]! : editedText
      return ok({ kind: 'code', language, text })
    }
    case 'quote': {
      const text = lines.map((l) => l.replace(/^>\s?/, '')).join('\n')
      return ok({ kind: 'quote', text })
    }
    case 'callout': {
      let tone: CalloutTone = prev.tone
      const stripped: string[] = []
      for (const l of lines) {
        const clean = l.replace(/^>\s?/, '')
        const tm = /^\[!(NOTE|WARNING|DECISION)\]$/i.exec(clean.trim())
        if (tm) {
          tone = tm[1]!.toLowerCase() as CalloutTone
        } else {
          stripped.push(clean)
        }
      }
      return ok({ kind: 'callout', tone, text: stripped.join('\n') })
    }
    case 'toggle': {
      const trimmed = editedText.trim()
      const wrapped = /^:::toggle[ \t]+([^\n]+)\n:::$/.exec(trimmed)
      const rawSummary = wrapped ? wrapped[1]! : trimmed
      const singleLine = rawSummary.replace(/\s*\n+\s*/g, ' ').trim()
      return ok({ kind: 'toggle', summary: singleLine || 'Details' })
    }
    case 'media': {
      const m = /^!\[(.*?)\]\(\/api\/v1\/attachments\/(att_[0-9a-f]{64})\)$/.exec(editedText.trim())
      return ok({
        kind: 'media',
        attachment: m ? m[2]! : prev.attachment,
        caption: m ? m[1]! : editedText.trim(),
      })
    }
    case 'youtube':
      return ok({ kind: 'youtube', id: prev.id, start_sec: prev.start_sec })
    case 'math': {
      const fence = /^```math\n([\s\S]*?)\n```$/.exec(editedText.trim())
      return ok({ kind: 'math', text: fence ? fence[1]! : editedText })
    }
    case 'divider':
      return ok({ kind: 'divider' })
  }
}

// ── Strict Wire Decoders ──────────────────────────────────────────────────

function asStr(v: unknown): string | null {
  return typeof v === 'string' ? v : null
}

function decodeTarget(raw: unknown): DraftTarget | null {
  if (!isRecord(raw)) return null
  const artifact_id = asStr(raw.artifact_id)
  const generation = asStr(raw.generation)
  if (!isValidPublishedArtifactId(artifact_id) || !isCanonicalUuidV7(generation)) return null
  return { artifact_id, generation }
}

function decodeInline(raw: unknown): readonly InlineSpan[] | null {
  if (!Array.isArray(raw)) return null
  const spans: InlineSpan[] = []
  for (const item of raw) {
    if (!isRecord(item)) return null
    if (item.kind === 'text' && typeof item.text === 'string') {
      spans.push({ kind: 'text', text: item.text })
    } else if (item.kind === 'mention' && typeof item.keeper === 'string') {
      spans.push({ kind: 'mention', keeper: item.keeper })
    } else {
      return null
    }
  }
  return spans
}

function decodeInlineList(raw: unknown): readonly (readonly InlineSpan[])[] | null {
  if (!Array.isArray(raw)) return null
  const out: (readonly InlineSpan[])[] = []
  for (const item of raw) {
    const dec = decodeInline(item)
    if (!dec) return null
    out.push(dec)
  }
  return out
}

export function decodeDraftBlockBody(raw: unknown): DraftBlockBody | null {
  if (!isRecord(raw)) return null
  const kind = asStr(raw.kind)
  switch (kind) {
    case 'heading': {
      const level = raw.level === 'h1' || raw.level === 'h2' || raw.level === 'h3' ? raw.level : null
      const text = decodeInline(raw.text)
      return level && text ? { kind: 'heading', level, text } : null
    }
    case 'paragraph': {
      const text = decodeInline(raw.text)
      return text ? { kind: 'paragraph', text } : null
    }
    case 'bullets': {
      const items = decodeInlineList(raw.items)
      return items ? { kind: 'bullets', items } : null
    }
    case 'numbered': {
      const items = decodeInlineList(raw.items)
      return items ? { kind: 'numbered', items } : null
    }
    case 'checklist': {
      if (!Array.isArray(raw.items)) return null
      const items: ChecklistItem[] = []
      for (const it of raw.items) {
        if (!isRecord(it) || typeof it.checked !== 'boolean') return null
        const text = decodeInline(it.text)
        if (!text) return null
        items.push({ checked: it.checked, text })
      }
      return { kind: 'checklist', items }
    }
    case 'table': {
      const header = decodeInlineList(raw.header)
      if (!header || !Array.isArray(raw.rows)) return null
      const rows: (readonly (readonly InlineSpan[])[])[] = []
      for (const row of raw.rows) {
        const decRow = decodeInlineList(row)
        if (!decRow) return null
        rows.push(decRow)
      }
      return { kind: 'table', header, rows }
    }
    case 'code': {
      const text = asStr(raw.text)
      let language: string | null = null
      if (raw.language !== null && raw.language !== undefined) {
        language = asStr(raw.language)
        if (language === null) return null
      }
      return text !== null ? { kind: 'code', language, text } : null
    }
    case 'quote': {
      const text = decodeInline(raw.text)
      return text ? { kind: 'quote', text } : null
    }
    case 'callout': {
      const tone = raw.tone === 'note' || raw.tone === 'warning' || raw.tone === 'decision' ? raw.tone : null
      const text = decodeInline(raw.text)
      return tone && text ? { kind: 'callout', tone, text } : null
    }
    case 'toggle': {
      const summary = decodeInline(raw.summary)
      return summary ? { kind: 'toggle', summary } : null
    }
    case 'media': {
      const attachment = asStr(raw.attachment)
      const caption = decodeInline(raw.caption)
      return attachment && caption ? { kind: 'media', attachment, caption } : null
    }
    case 'youtube': {
      const id = asStr(raw.id)
      let start_sec: number | null = null
      if (raw.start_sec !== null && raw.start_sec !== undefined) {
        start_sec = asSafeInt(raw.start_sec)
        if (start_sec === null) return null
      }
      return id ? { kind: 'youtube', id, start_sec } : null
    }
    case 'math': {
      const text = asStr(raw.text)
      return text !== null ? { kind: 'math', text } : null
    }
    case 'divider':
      return { kind: 'divider' }
    default:
      return null
  }
}

export function decodeDraftBlock(raw: unknown): DraftBlock | null {
  if (!isRecord(raw)) return null
  const { id, parent } = raw
  if (!isCanonicalUuidV7(id) || (parent !== null && !isCanonicalUuidV7(parent)) || parent === id) return null
  const body = decodeDraftBlockBody(raw.body)
  const rev = asCount(raw.rev)
  const edited_by = asStr(raw.edited_by)
  const edited_at = asStr(raw.edited_at)
  if (!body || rev === null || !edited_by?.trim() || !edited_at?.trim()) return null
  return { id, parent, body, rev, edited_by, edited_at }
}

function decodeMentionDelivery(raw: unknown): MentionDeliveryStatus | null {
  if (!isRecord(raw)) return null
  const kind = asStr(raw.kind)
  const validKinds: readonly MentionDeliveryKind[] = [
    'passive', 'pending', 'accepted', 'already_accepted',
    'deferred', 'rejected', 'not_recorded', 'lookup_unavailable',
  ]
  if (!kind || !(validKinds as readonly string[]).includes(kind)) return null
  return {
    kind: kind as MentionDeliveryKind,
    reason: asStr(raw.reason),
  }
}

function decodeMentionReceipt(raw: unknown): DraftMentionReceipt | null {
  if (!isRecord(raw)) return null
  const keeper = asStr(raw.keeper)
  const request_id = asStr(raw.request_id)
  if (!keeper || !request_id) return null
  let delivery: MentionDeliveryStatus | null = null
  if (raw.delivery !== undefined && raw.delivery !== null) {
    delivery = decodeMentionDelivery(raw.delivery)
    if (!delivery) return null
  }
  return { keeper, request_id, delivery }
}

function decodeAnchorState(raw: unknown): DraftAnchorState | null {
  if (!isRecord(raw)) return null
  switch (raw.state) {
    case 'anchored': {
      const start = asSafeInt(raw.start)
      const stop = asSafeInt(raw.stop)
      return start !== null && stop !== null ? { state: 'anchored', start, stop } : null
    }
    case 'anchor_lost':
      return { state: 'anchor_lost' }
    case 'anchor_ambiguous': {
      const matches = asSafeInt(raw.matches)
      return matches !== null && matches >= 2 ? { state: 'anchor_ambiguous', matches } : null
    }
    case 'block_gone':
      return { state: 'block_gone' }
    default:
      return null
  }
}

function decodeThread(raw: unknown): DraftThread | null {
  if (!isRecord(raw) || !isRecord(raw.anchor)) return null
  const id = asStr(raw.id)
  const block = asStr(raw.anchor.block)
  const quote = asStr(raw.anchor.quote)
  const author = asStr(raw.author)
  const created_at = asStr(raw.created_at)
  const body = decodeInline(raw.body)
  const anchor_state = decodeAnchorState(raw.anchor_state)
  if (!id || !block || quote === null || !author || !created_at || !body || !anchor_state) return null
  const mentions: DraftMentionReceipt[] = []
  if (raw.mentions !== undefined) {
    if (!Array.isArray(raw.mentions)) return null
    for (const m of raw.mentions) {
      const dec = decodeMentionReceipt(m)
      if (!dec) return null
      mentions.push(dec)
    }
  }
  const replies: DraftReply[] = []
  if (raw.replies !== undefined) {
    if (!Array.isArray(raw.replies)) return null
    for (const r of raw.replies) {
      if (!isRecord(r)) return null
      const rid = asStr(r.id)
      const actor = asStr(r.actor)
      const at = asStr(r.at)
      const rbody = decodeInline(r.body)
      if (!rid || !actor || !at || !rbody) return null
      const rmentions: DraftMentionReceipt[] = []
      if (r.mentions !== undefined) {
        if (!Array.isArray(r.mentions)) return null
        for (const m of r.mentions) {
          const dec = decodeMentionReceipt(m)
          if (!dec) return null
          rmentions.push(dec)
        }
      }
      replies.push({
        id: rid,
        actor,
        at,
        body: rbody,
        body_text: asStr(r.body_text) ?? inlineSpansToText(rbody),
        mentions: rmentions,
      })
    }
  }
  const answers: DraftAnswer[] = []
  if (raw.answers !== undefined) {
    if (!Array.isArray(raw.answers)) return null
    for (const a of raw.answers) {
      if (!isRecord(a)) return null
      const rev = asSafeInt(a.draft_revision)
      const actor = asStr(a.actor)
      const at = asStr(a.at)
      if (rev === null || !actor || !at) return null
      answers.push({ draft_revision: rev, actor, at })
    }
  }
  const pstatus = raw.proposal_status
  if (pstatus !== 'none' && pstatus !== 'pending' && pstatus !== 'accepted' && pstatus !== 'rejected') {
    return null
  }
  if (raw.status !== 'open' && raw.status !== 'resolved') return null
  return {
    id,
    anchor: {
      block,
      quote,
      prefix: asStr(raw.anchor.prefix) ?? '',
      suffix: asStr(raw.anchor.suffix) ?? '',
    },
    anchor_state,
    author,
    created_at,
    body,
    body_text: asStr(raw.body_text) ?? inlineSpansToText(body),
    mentions,
    proposal: asStr(raw.proposal),
    proposal_status: pstatus,
    applied_revision: asSafeInt(raw.applied_revision),
    status: raw.status,
    replies,
    answers,
  }
}

export function parseDraftExportFormat(raw: unknown): DraftExportFormat | null {
  if (typeof raw !== 'string') return null
  const normalized = raw.trim().toLowerCase()
  for (const fmt of DRAFT_EXPORT_FORMATS) {
    if (fmt === normalized) return fmt
  }
  return null
}

export function decodeDraftExportReceipt(raw: unknown): DraftExportReceipt | null {
  if (!isRecord(raw)) return null
  const format = parseDraftExportFormat(raw.format)
  const attachment = raw.attachment
  const draft_revision = asCount(raw.draft_revision)
  const actor = asStr(raw.actor)
  const at = asStr(raw.at)
  if (!format || raw.format !== format || !isWorkspaceAttachmentId(attachment)
    || draft_revision === null || !actor?.trim() || !at?.trim()) {
    return null
  }
  return { format, attachment, draft_revision, actor, at }
}

function decodeDraftExportReceiptList(raw: unknown, allowOmitted: boolean): readonly DraftExportReceipt[] | null {
  if (raw === undefined) return allowOmitted ? [] : null
  if (!Array.isArray(raw)) return null
  const out: DraftExportReceipt[] = []
  for (const item of raw) {
    const dec = decodeDraftExportReceipt(item)
    if (!dec) return null
    out.push(dec)
  }
  return out
}

export function decodePublishedArtifactSummary(raw: unknown): PublishedArtifactSummary | null {
  if (!isRecord(raw) || !isRecord(raw.body) || !isRecord(raw.body._blob)) return null
  const { id, title, author, summary, created_at, task_id, goal_id } = raw
  const revision = asCount(raw.revision)
  const { sha256 } = raw.body._blob
  const bytes = asCount(raw.body._blob.bytes)
  if (!isValidPublishedArtifactId(id) || !revision || !isArtifactFormat(raw.format)
    || typeof title !== 'string' || !title.trim() || typeof author !== 'string' || !author.trim()
    || typeof created_at !== 'string' || !created_at.trim() || typeof summary !== 'string'
    || (task_id !== null && typeof task_id !== 'string') || (goal_id !== null && typeof goal_id !== 'string')
    || !isWorkspaceMediaSha256(sha256) || !bytes) return null
  const url = asStr(raw.url)?.trim() || null
  return {
    id,
    revision,
    title,
    summary,
    format: raw.format,
    author,
    created_at,
    sha256,
    bytes,
    task_id,
    goal_id,
    url,
  }
}

// A full block tree has unique IDs and each parent chain reaches a root through
// toggles. Resolve each chain once, independently of the response order.
function validBlockTree(blocks: readonly DraftBlock[], revision: number): boolean {
  const byId = new Map(blocks.map(block => [block.id, block]))
  if (byId.size !== blocks.length) return false
  const resolved = new Set<string>()
  for (const block of blocks) {
    if (block.rev > revision) return false
    if (resolved.has(block.id)) continue
    let node = block
    const path = new Set<string>()
    while (node.parent !== null && !resolved.has(node.id)) {
      if (path.has(node.id)) return false
      path.add(node.id)
      const parent = byId.get(node.parent)
      if (parent?.body.kind !== 'toggle') return false
      node = parent
    }
    resolved.add(node.id)
    for (const id of path) resolved.add(id)
  }
  return true
}

function blockIds(raw: unknown): string[] | null {
  if (!Array.isArray(raw) || !raw.every(isCanonicalUuidV7) || new Set(raw).size !== raw.length) return null
  return raw
}

export function decodeDraftReadView(raw: unknown): DraftReadView | null {
  if (!isRecord(raw) || (raw.mode !== 'full' && raw.mode !== 'delta')) return null
  const target = decodeTarget(raw.target)
  const base_publication = asCount(raw.base_publication)
  const base_sha256 = raw.base_sha256
  const rev = asCount(raw.rev)
  const next_request_id = raw.next_request_id
  if (!target || !base_publication || !isWorkspaceMediaSha256(base_sha256)
    || rev === null || !isCanonicalUuidV7(next_request_id) || !Array.isArray(raw.threads)) return null

  const threads: DraftThread[] = []
  for (const thread of raw.threads) {
    const dec = decodeThread(thread)
    if (!dec) return null
    threads.push(dec)
  }

  const exports = decodeDraftExportReceiptList(raw.exports, true)
  if (!exports || exports.some(item => item.draft_revision > rev)) return null

  if (raw.mode === 'delta') {
    const from_rev = asCount(raw.from_rev)
    const deleted_blocks = blockIds(raw.deleted_blocks)
    const block_order = blockIds(raw.block_order)
    if (from_rev === null || from_rev > rev || !deleted_blocks || !block_order
      || !Array.isArray(raw.changed_blocks)) return null
    const survivors = new Set(block_order)
    if (deleted_blocks.some(id => survivors.has(id))) return null
    const changed_blocks: DraftBlock[] = []
    for (const b of raw.changed_blocks) {
      const dec = decodeDraftBlock(b)
      if (!dec || dec.rev > rev || !survivors.delete(dec.id)) return null
      changed_blocks.push(dec)
    }
    return {
      mode: 'delta',
      target,
      base_publication,
      base_sha256,
      from_rev,
      rev,
      changed_blocks,
      deleted_blocks,
      block_order,
      threads,
      exports,
      next_request_id,
    }
  }

  if (!Array.isArray(raw.blocks)) return null
  const blocks: DraftBlock[] = []
  for (const b of raw.blocks) {
    const dec = decodeDraftBlock(b)
    if (!dec) return null
    blocks.push(dec)
  }
  const content = asStr(raw.content)
  if (content === null || !validBlockTree(blocks, rev)) return null
  return {
    mode: 'full',
    target,
    base_publication,
    base_sha256,
    rev,
    blocks,
    content,
    threads,
    exports,
    next_request_id,
  }
}

function decodeHunk(raw: unknown): DraftHunk | null {
  if (!isRecord(raw)) return null
  const strList = (v: unknown) =>
    Array.isArray(v) && v.every((x) => typeof x === 'string') ? (v as string[]) : null
  if (raw.kind === 'same') {
    const lines = strList(raw.lines)
    return lines ? { kind: 'same', lines } : null
  }
  if (raw.kind === 'changed') {
    const base = strList(raw.base)
    const ours = strList(raw.ours)
    const theirs = strList(raw.theirs)
    return base && ours && theirs ? { kind: 'changed', base, ours, theirs } : null
  }
  return null
}

function decodeBlockConflict(raw: unknown): DraftBlockConflict | null {
  if (!isRecord(raw) || !isRecord(raw.reason)) return null
  const block = asStr(raw.block)
  const kind = asStr(raw.reason.kind)
  if (!block || !kind) return null
  switch (kind) {
    case 'overlap': {
      if (!Array.isArray(raw.reason.hunks)) return null
      const hunks: DraftHunk[] = []
      for (const h of raw.reason.hunks) {
        const dec = decodeHunk(h)
        if (!dec) return null
        hunks.push(dec)
      }
      return { block, reason: { kind: 'overlap', hunks } }
    }
    case 'kind_changed':
    case 'deleted_meanwhile':
    case 'changed_meanwhile':
    case 'anchor_gone':
      return { block, reason: { kind } }
    case 'structure': {
      const p = raw.reason.problem
      if (p === 'parent_not_toggle' || p === 'has_children' || p === 'cycle') {
        return { block, reason: { kind: 'structure', problem: p } }
      }
      return null
    }
    default:
      return null
  }
}

export function decodeDraftSaveResult(raw: unknown): DraftSaveResult | null {
  if (!isRecord(raw)) return null
  switch (raw.status) {
    case 'saved': {
      const target = decodeTarget(raw.target)
      const expected = asCount(raw.expected)
      const rev = asCount(raw.rev)
      const { request, next_request_id } = raw
      if (!target || !isCanonicalUuidV7(target.generation)
        || !isCanonicalUuidV7(request) || !isCanonicalUuidV7(next_request_id)
        || request === next_request_id
        || expected === null || rev === null || rev <= expected
        || !Array.isArray(raw.blocks) || !Array.isArray(raw.merged)
        || (raw.ok !== undefined && raw.ok !== true) || raw.error !== undefined || raw.errors !== undefined
        || raw.conflicts !== undefined) return null
      const seen = new Set<string>()
      const blocks: DraftBlock[] = []
      for (const item of raw.blocks) {
        const block = decodeDraftBlock(item)
        if (!block || !isCanonicalUuidV7(block.id) || seen.has(block.id) || block.rev !== rev) return null
        seen.add(block.id)
        blocks.push(block)
      }
      const merged = new Set<string>()
      for (const id of raw.merged) {
        if (!isCanonicalUuidV7(id) || !seen.has(id) || merged.has(id)) return null
        merged.add(id)
      }
      return { status: 'saved', target, expected, request, rev, blocks, merged: [...merged], next_request_id }
    }
    case 'conflict': {
      const current_rev = asSafeInt(raw.current_rev)
      if (current_rev === null || !Array.isArray(raw.conflicts)) return null
      const conflicts: DraftBlockConflict[] = []
      for (const c of raw.conflicts) {
        const dec = decodeBlockConflict(c)
        if (!dec) return null
        conflicts.push(dec)
      }
      if (!Array.isArray(raw.merged)) return null
      const merged: DraftBlock[] = []
      for (const m of raw.merged) {
        const dec = decodeDraftBlock(m)
        if (!dec) return null
        merged.push(dec)
      }
      return { status: 'conflict', current_rev, conflicts, merged }
    }
    case 'generation_changed': {
      const target = decodeTarget(raw.target)
      return target ? { status: 'generation_changed', target } : null
    }
    case 'invalid':
      return { status: 'invalid', message: asStr(raw.message) ?? '잘못된 저장 요청입니다.' }
    case 'unavailable':
      return { status: 'unavailable', message: asStr(raw.message) ?? '초안 저장소를 사용할 수 없습니다.' }
    case 'commit_uncertain':
      return { status: 'commit_uncertain' }
    default:
      return null
  }
}

// ── Delta Application & SSE Scope Matching ────────────────────────────────

/**
 * Applies a server `DraftDeltaView` onto the local `DraftFullView`:
 * removes `deleted_blocks`, upserts `changed_blocks`, and reconstructs exact
 * tree order from `block_order`. Returns `null` if generation mismatches or
 * any ID in `block_order` is absent locally, signaling a full `GET` fallback.
 */
export function applyDraftDelta(current: DraftFullView, delta: DraftDeltaView): DraftFullView | null {
  if (
    current.target.artifact_id !== delta.target.artifact_id
    || current.target.generation !== delta.target.generation
    || delta.from_rev !== current.rev || delta.rev < current.rev
    || (delta.rev === current.rev && (delta.changed_blocks.length > 0 || delta.deleted_blocks.length > 0
      || delta.block_order.some((id, index) => current.blocks[index]?.id !== id)))
  ) {
    return null
  }
  const byId = new Map<string, DraftBlock>()
  for (const b of current.blocks) {
    byId.set(b.id, b)
  }
  const removed = new Set<string>()
  for (const id of delta.deleted_blocks) {
    if (!byId.delete(id)) return null
    removed.add(id)
  }
  const changed = new Set<string>()
  for (const block of delta.changed_blocks) {
    if (changed.has(block.id) || removed.has(block.id)) return null
    changed.add(block.id)
    byId.set(block.id, block)
  }
  const ordered: DraftBlock[] = []
  for (const id of delta.block_order) {
    const found = byId.get(id)
    if (!found) return null
    byId.delete(id)
    ordered.push(found)
  }
  if (byId.size !== 0 || !validBlockTree(ordered, delta.rev)) return null
  return {
    mode: 'full',
    target: delta.target,
    base_publication: delta.base_publication,
    base_sha256: delta.base_sha256,
    rev: delta.rev,
    blocks: ordered,
    content: ordered.map((b) => renderDraftBlockToMarkdown(b.body)).join('\n\n'),
    threads: delta.threads,
    exports: delta.exports ?? current.exports ?? [],
    next_request_id: delta.next_request_id,
  }
}

/**
 * Matches a live Observer SSE invalidation frame targeting `artifact_draft`
 * scoped to `["artifact", artifactId]`.
 */
export function isArtifactDraftInvalidation({ data }: ObserverFrame, artifactId: string): boolean {
  if (!isRecord(data) || data.topic !== 'artifact_draft') return false
  const { scope } = data
  return Array.isArray(scope) && scope[0] === 'artifact' && scope[1] === artifactId
}

// ── HTTP API Client Functions ─────────────────────────────────────────────

export async function openArtifactDraft(
  artifactId: string,
  revision: number,
  signal?: AbortSignal,
): Promise<Result<DraftFullView, ApiError>> {
  const res = await apiMutate<unknown>(
    'POST',
    '/api/v1/artifact-drafts',
    { artifact_id: artifactId, revision },
    { signal },
  )
  if (!res.ok) return res
  const view = decodeDraftReadView(res.value)
  if (!view || view.mode !== 'full' || view.target.artifact_id !== artifactId) {
    return err(decodeFailed('요청한 문서의 초안을 확인할 수 없습니다.'))
  }
  return ok(view)
}

export async function fetchArtifactDraft(
  artifactId: string,
  opts?: { readonly generation?: string; readonly since?: number; readonly signal?: AbortSignal },
): Promise<Result<DraftReadView, ApiError>> {
  const params = new URLSearchParams()
  if (opts?.generation) params.set('generation', opts.generation)
  if (opts?.since !== undefined) params.set('since', String(opts.since))
  const qs = params.toString()
  const path = `/api/v1/artifact-drafts/${encodeURIComponent(artifactId)}${qs ? `?${qs}` : ''}`
  const res = await apiGet<unknown>(path, { signal: opts?.signal })
  if (!res.ok) return res
  const view = decodeDraftReadView(res.value)
  if (!view || view.target.artifact_id !== artifactId
    || (view.mode === 'delta' && (view.target.generation !== opts?.generation || view.from_rev !== opts?.since))) {
    return err(decodeFailed('요청한 문서의 초안과 변경 내역을 확인할 수 없습니다.'))
  }
  return ok(view)
}

interface DraftSaveCommand {
  readonly target: DraftTarget
  readonly expected: number
  readonly request: string
  readonly ops: readonly DraftAuthorOp[]
  readonly answering?: string | null
}

function confirmsSave(
  artifactId: string,
  submitted: DraftSaveCommand,
  receipt: Extract<DraftSaveResult, { status: 'saved' }>,
): boolean {
  if (receipt.target.artifact_id !== artifactId || receipt.target.artifact_id !== submitted.target.artifact_id
    || receipt.target.generation !== submitted.target.generation || receipt.request !== submitted.request
    || receipt.expected !== submitted.expected || submitted.ops.length === 0) return false
  // The journal stores each touched block still present after the batch once.
  // Deleted blocks have no replacement body. Only updates can be auto-merged.
  const survivors = new Set<string>()
  const parents = new Map<string, string | null>()
  const updates = new Set<string>()
  for (const op of submitted.ops) {
    if (op.op === 'delete') survivors.delete(op.id)
    else survivors.add(op.id)
    if (op.op === 'insert' || op.op === 'move') parents.set(op.id, op.at.parent)
    if (op.op === 'update') updates.add(op.id)
  }
  return receipt.blocks.length === survivors.size
    && receipt.blocks.every(block => survivors.has(block.id)
      && (!parents.has(block.id) || block.parent === parents.get(block.id)))
    && receipt.merged.every(id => updates.has(id))
}

function matchesRefusal(status: number | null, result: DraftSaveResult, submitted: DraftSaveCommand): boolean {
  switch (result.status) {
    case 'saved': return false
    case 'invalid': return status === 400
    case 'unavailable':
    case 'commit_uncertain': return status === 503
    case 'generation_changed':
      return status === 409 && result.target.artifact_id === submitted.target.artifact_id
        && isCanonicalUuidV7(result.target.generation) && result.target.generation !== submitted.target.generation
    case 'conflict': {
      const submittedIds = new Set(submitted.ops.map(op => op.id))
      const updates = new Set(submitted.ops.filter(op => op.op === 'update').map(op => op.id))
      return status === 409 && result.current_rev >= submitted.expected && result.conflicts.length > 0
        && result.conflicts.every(c => submittedIds.delete(c.block))
        && result.merged.every(b => b.rev === result.current_rev && updates.has(b.id) && submittedIds.delete(b.id))
    }
  }
}

export async function saveArtifactDraft(
  artifactId: string,
  payload: DraftSaveCommand,
  signal?: AbortSignal,
): Promise<Result<DraftSaveResult, ApiError>> {
  const body = {
    target: payload.target,
    expected: payload.expected,
    request: payload.request,
    ops: payload.ops,
    ...(payload.answering ? { answering: payload.answering } : {}),
  }
  const res = await apiMutate<unknown>(
    'POST',
    `/api/v1/artifact-drafts/${encodeURIComponent(artifactId)}/saves`,
    body,
    {
      signal,
      decode: (raw, status) => {
        if (status !== 200) throw new Error('초안 저장 완료 응답을 확인할 수 없습니다.')
        return raw
      },
    },
  )
  if (!res.ok) {
    const refusal = decodeDraftSaveResult(res.error.body)
    if (refusal && matchesRefusal(res.error.status, refusal, payload)) return ok(refusal)
    return res
  }
  const decoded = decodeDraftSaveResult(res.value)
  if (!decoded || decoded.status !== 'saved' || !confirmsSave(artifactId, payload, decoded)) {
    return err(decodeFailed('이 요청의 저장 결과를 확인할 수 없습니다. 최신 초안을 확인하세요.'))
  }
  return ok(decoded)
}

export async function sendArtifactDiscussion(
  artifactId: string,
  payload: DiscussionSubmission,
  signal?: AbortSignal,
): Promise<Result<DraftDiscussionResponse, ApiError>> {
  const res = await apiMutate<unknown>(
    'POST',
    `/api/v1/artifact-drafts/${encodeURIComponent(artifactId)}/discussion`,
    payload,
    {
      signal,
      decode: (body, status) => {
        if (status !== 200) throw new Error('댓글 처리 결과를 확인할 수 없습니다.')
        return body
      },
    },
  )
  if (!res.ok) return res
  const raw = res.value
  const view = decodeDraftReadView(raw)
  if (!view || view.mode !== 'full' || view.target.artifact_id !== artifactId
    || !isRecord(raw) || raw.error !== undefined || raw.errors !== undefined || raw.ok === false) {
    return err(decodeFailed('요청한 문서의 댓글 기록을 확인할 수 없습니다.'))
  }
  const deliveries = Array.isArray(raw.mention_deliveries) ? raw.mention_deliveries.map(decodeMentionReceipt) : []
  const result = confirmDiscussion(payload, view, raw.event, raw.replayed, deliveries)
  return result ? ok(result) : err(decodeFailed('보낸 내용과 기록된 댓글이 일치하는지 확인할 수 없습니다. 문서를 다시 읽어 확인하세요.'))
}

export async function publishArtifactDraft(
  artifactId: string,
  payload: {
    readonly target: DraftTarget
    readonly draft_revision: number
    readonly recover_publication?: number
    readonly title?: string
    readonly summary?: string
  },
  signal?: AbortSignal,
): Promise<Result<DraftPublishResult, ApiError>> {
  const res = await apiMutate<{ status: number; body: unknown }>(
    'POST',
    `/api/v1/artifact-drafts/${encodeURIComponent(artifactId)}/publications`,
    payload,
    { signal, decode: (body, status) => ({ body, status }) },
  )
  const raw = res.ok ? res.value.body : res.error.body
  const target = isRecord(raw) ? decodeTarget(raw.target) : null
  const sameDraft = target?.artifact_id === artifactId && payload.target.artifact_id === artifactId
    && target.generation === payload.target.generation
  const samePublication = (revision: number) =>
    payload.recover_publication === undefined || revision === payload.recover_publication

  if (!res.ok) {
    if (!isRecord(raw)) return res
    const message = asStr(raw.error)
    if (!message?.trim()) return res
    if (res.error.status === 409 && raw.status === 'publication_moved' && raw.code === 'publication_moved') {
      const latest = asCount(raw.latest)
      if (latest) return ok({ status: 'publication_moved', latest, message })
    }
    if (res.error.status === 503 && raw.status === 'base_uncertain' && raw.code === 'base_uncertain'
      && sameDraft && target && raw.draft_revision === payload.draft_revision) {
      const publication = asCount(raw.publication)
      if (publication && samePublication(publication)) {
        return ok({
          status: 'base_uncertain',
          recovery: { target, draft_revision: payload.draft_revision, recover_publication: publication },
          message: `r${publication} 발행은 끝났지만 초안의 기준 버전을 확인하지 못했습니다.`,
        })
      }
    }
    if (raw.status === 'base_uncertain') {
      return err(decodeFailed('발행이 반영됐을 수 있습니다. 공개 문서의 이력과 초안 버전을 확인하세요.'))
    }
    if (res.error.status === 409 && raw.status === 'generation_changed' && raw.code === 'draft_generation_changed'
      && target?.artifact_id === artifactId && target.generation !== payload.target.generation) {
      return ok({ status: 'generation_changed', target, message })
    }
    return res
  }
  const invalid = () => err(decodeFailed('이 요청의 발행 결과를 확인할 수 없습니다. 공개 문서의 이력을 확인하세요.'))
  if (!isRecord(raw) || raw.status !== 'published' || !sameDraft || !target
    || typeof raw.already_current !== 'boolean' || res.value.status !== (raw.already_current ? 200 : 201)
    || raw.draft_revision !== payload.draft_revision || !isCanonicalUuidV7(raw.next_request_id)
    || raw.error !== undefined || raw.errors !== undefined || (raw.ok !== undefined && raw.ok !== true)) return invalid()
  const base_publication = asCount(raw.base_publication)
  const rev = asCount(raw.rev)
  const artifact = raw.artifact
  if (!base_publication || !samePublication(base_publication) || !isWorkspaceMediaSha256(raw.base_sha256)
    || rev === null || rev < payload.draft_revision || !isRecord(artifact)
    || artifact.id !== artifactId || artifact.revision !== base_publication || artifact.format !== 'markdown'
    || !isRecord(artifact.body) || !isRecord(artifact.body._blob)
    || artifact.body._blob.sha256 !== raw.base_sha256) return invalid()
  return ok({
    status: 'published',
    already_current: raw.already_current,
    draft_revision: payload.draft_revision,
    base_publication,
    base_sha256: raw.base_sha256,
    rev,
    target,
    next_request_id: raw.next_request_id,
  })
}

function extractStructuredErrorDetails(error: ApiError): {
  readonly code: string | null
  readonly message: string | null
  readonly setupCommand: string | null
  readonly target: DraftTarget | null
} {
  const body = isRecord(error.body) ? error.body : null
  const nested = body && isRecord(body.error) ? body.error : null
  const code =
    (nested ? asStr(nested.code) : null)
    ?? (body ? asStr(body.code) : null)
    ?? error.code
  const message =
    (nested ? asStr(nested.message) : null)
    ?? (body ? asStr(body.error) : null)
    ?? (body ? asStr(body.message) : null)
    ?? (error.message || null)
  const setupCommand =
    (nested ? asStr(nested.setup_command) : null)
    ?? (body ? asStr(body.setup_command) : null)
  const target =
    (nested ? decodeTarget(nested.target) : null)
    ?? (body ? decodeTarget(body.target) : null)
  return { code, message, setupCommand, target }
}

export function decodeDraftExportSuccess(raw: unknown): Extract<DraftExportResult, { readonly status: 'exported' }> | null {
  if (!isRecord(raw) || raw.status !== 'exported') return null
  const format = parseDraftExportFormat(raw.format)
  const draft_revision = asSafeInt(raw.draft_revision)
  const target = decodeTarget(raw.target)
  const attachment = decodeStoredAttachment(raw.attachment)
  const receipt = decodeDraftExportReceipt(raw.export)
  const exports = decodeDraftExportReceiptList(raw.exports, false)
  const last = exports?.at(-1)
  if (!target || !isCanonicalUuidV7(target.generation) || !isCanonicalUuidV7(raw.export_id)
    || !format || raw.format !== format || draft_revision === null || !attachment || !receipt || !exports
    || raw.error !== undefined || raw.errors !== undefined || (raw.ok !== undefined && raw.ok !== true)
    || receipt.attachment !== attachment.id || receipt.format !== format || receipt.draft_revision !== draft_revision
    || attachment.kind !== 'document'
    || (attachment.mime_type !== DOCUMENT_FORMAT_WIRE_MIME[format] && attachment.mime_type !== 'application/octet-stream')
    || last?.attachment !== receipt.attachment || last.format !== format || last.draft_revision !== draft_revision
    || last.actor !== receipt.actor || last.at !== receipt.at) return null
  return {
    status: 'exported',
    target,
    export_id: raw.export_id,
    format,
    draft_revision,
    attachment,
    export: receipt,
    exports,
  }
}

export async function exportArtifactDraft(
  artifactId: string,
  payload: {
    readonly target: DraftTarget
    readonly format: DraftExportFormat
    readonly draft_revision: number
  },
  opts?: { readonly signal?: AbortSignal; readonly fetchImpl?: typeof fetch },
): Promise<Result<DraftExportResult, ApiError>> {
  let exportId: string
  try {
    exportId = uuidV7()
  } catch {
    return err({ kind: 'validation', status: null, code: 'export_id_unavailable',
      message: '내보내기 요청을 식별할 수 없어 전송하지 않았습니다.', retryable: false })
  }
  const res = await apiMutate<unknown>(
    'POST',
    `/api/v1/artifact-drafts/${encodeURIComponent(artifactId)}/exports`,
    { ...payload, export_id: exportId },
    {
      signal: opts?.signal,
      fetchImpl: opts?.fetchImpl,
      decode: (raw, status) => {
        if (status !== 201) throw new Error('내보내기 완료 응답을 확인할 수 없습니다.')
        return raw
      },
    },
  )
  if (!res.ok) {
    const details = extractStructuredErrorDetails(res.error)
    switch (details.code) {
      case 'no_table':
        return ok({
          status: 'no_table',
          message: details.message ?? 'XLSX로 내보내려면 문서에 표(Table) 블록이 1개 이상 필요합니다.',
        })
      case 'unsupported_hwpx_export':
        return ok({
          status: 'unsupported_hwpx_export',
          message: details.message ?? '현재 문서는 HWPX 내보내기를 지원하지 않습니다.',
        })
      case 'document_refused':
        return ok({
          status: 'document_refused',
          message: details.message ?? '문서 변환기가 내보내기를 거부했습니다.',
        })
      case 'image_missing':
        return ok({
          status: 'image_missing',
          message: details.message ?? '문서 변환기가 설치되지 않았습니다.',
          setup_command: details.setupCommand || DOCUMENT_RENDERER_SETUP_COMMAND,
        })
      case 'renderer_unavailable':
        return ok({
          status: 'renderer_unavailable',
          message: details.message ?? '문서 변환기를 사용할 수 없습니다.',
        })
      case 'draft_generation_changed':
        return ok({
          status: 'draft_generation_changed',
          target: details.target,
          message: details.message ?? '초안 세대가 변경되었습니다. 최신 초안을 다시 불러옵니다.',
        })
      default:
        return res
    }
  }
  const decoded = decodeDraftExportSuccess(res.value)
  if (!decoded || decoded.target.artifact_id !== artifactId || decoded.target.artifact_id !== payload.target.artifact_id
    || decoded.target.generation !== payload.target.generation || decoded.export_id !== exportId
    || decoded.format !== payload.format || decoded.draft_revision !== payload.draft_revision) {
    return err(decodeFailed('요청한 문서와 내보낸 파일이 일치하는지 확인할 수 없습니다. 내보내기 기록을 확인하세요.'))
  }
  return ok(decoded)
}

export function decodeDraftImportSuccess(raw: unknown): Extract<DraftImportResult, { readonly status: 'imported' }> | null {
  if (!isRecord(raw) || raw.status !== 'imported' || !isCanonicalUuidV7(raw.import_id)
    || raw.error !== undefined || raw.errors !== undefined || (raw.ok !== undefined && raw.ok !== true)) return null
  const source_attachment_id = raw.source_attachment_id
  const source_format = parseDocumentFormat(raw.source_format)
  const artifact = decodePublishedArtifactSummary(raw.artifact)
  const draft = decodeDraftReadView(raw.draft)
  if (!isWorkspaceAttachmentId(source_attachment_id) || !source_format || raw.source_format !== source_format
    || artifact?.format !== 'markdown' || !draft || draft.mode !== 'full'
    || draft.target.artifact_id !== artifact.id || draft.base_publication !== artifact.revision
    || draft.base_sha256 !== artifact.sha256) {
    return null
  }
  return {
    status: 'imported',
    source_attachment_id,
    source_format,
    artifact,
    draft,
  }
}

export async function importDocumentToArtifactDraft(
  payload: {
    readonly attachment_id: string
    readonly title?: string
    readonly summary?: string
    readonly task_id?: string
    readonly goal_id?: string
  },
  opts?: { readonly signal?: AbortSignal; readonly fetchImpl?: typeof fetch },
): Promise<Result<DraftImportResult, ApiError>> {
  const body: Record<string, string> = {
    attachment_id: payload.attachment_id.trim(),
  }
  if (payload.title?.trim()) body.title = payload.title.trim()
  if (payload.summary?.trim()) body.summary = payload.summary.trim()
  if (payload.task_id?.trim()) body.task_id = payload.task_id.trim()
  if (payload.goal_id?.trim()) body.goal_id = payload.goal_id.trim()

  if (!isWorkspaceAttachmentId(body.attachment_id)) {
    return err({ kind: 'validation', status: null, code: 'invalid_attachment_id',
      message: '원본 파일의 첨부 ID를 확인하세요.', retryable: false })
  }
  try {
    body.import_id = uuidV7()
  } catch {
    return err({ kind: 'validation', status: null, code: 'import_id_unavailable',
      message: '가져오기 요청을 식별할 수 없어 전송하지 않았습니다.', retryable: false })
  }
  const matches = (artifact: PublishedArtifactSummary) =>
    artifact.format === 'markdown'
    && (body.title === undefined || body.title === artifact.title)
    && (body.summary === undefined || body.summary === artifact.summary)
    && (body.task_id === undefined || body.task_id === artifact.task_id)
    && (body.goal_id === undefined || body.goal_id === artifact.goal_id)
  const res = await apiMutate<unknown>(
    'POST',
    '/api/v1/artifact-drafts/imports',
    body,
    {
      signal: opts?.signal, fetchImpl: opts?.fetchImpl,
      decode: (raw, status) => {
        if (status !== 201) throw new Error('문서 생성 여부를 확인할 수 없습니다. 목록을 확인하세요.')
        return raw
      },
    },
  )
  if (!res.ok) {
    const details = extractStructuredErrorDetails(res.error)
    const failureBody = res.error.body
    if (isRecord(failureBody) && failureBody.import_status === 'published'
      && failureBody.import_id === body.import_id && failureBody.source_attachment_id === body.attachment_id
      && parseDocumentFormat(failureBody.source_format) !== null && res.error.status !== null
      && [400, 404, 409, 422, 503].includes(res.error.status)) {
      const artifact = decodePublishedArtifactSummary(failureBody.artifact)
      if (artifact && matches(artifact) && failureBody.artifact_id === artifact.id
        && failureBody.revision === artifact.revision) {
        return ok({
          status: 'draft_open_failed',
          artifact,
          message: details.message ?? '발행된 문서의 초안을 열지 못했습니다.',
        })
      }
    }
    switch (details.code) {
      case 'attachment_not_found':
        return ok({
          status: 'attachment_not_found',
          message: details.message ?? '첨부 파일을 찾을 수 없습니다.',
        })
      case 'unsupported_import_format':
        return ok({
          status: 'unsupported_import_format',
          message: details.message ?? '초안으로 가져올 수 없는 문서 형식입니다.',
        })
      case 'empty_document':
        return ok({
          status: 'empty_document',
          message: details.message ?? '문서에서 추출된 텍스트가 없어 초안을 만들 수 없습니다.',
        })
      case 'document_refused':
        return ok({
          status: 'document_refused',
          message: details.message ?? '문서 변환기가 이 문서를 처리하지 못했습니다.',
        })
      case 'image_missing':
        return ok({
          status: 'image_missing',
          message: details.message ?? '문서 변환기가 설치되지 않았습니다.',
          setup_command: details.setupCommand || DOCUMENT_RENDERER_SETUP_COMMAND,
        })
      case 'renderer_unavailable':
        return ok({
          status: 'renderer_unavailable',
          message: details.message ?? '문서 변환기를 사용할 수 없습니다.',
        })
      default:
        return res
    }
  }
  const decoded = decodeDraftImportSuccess(res.value)
  if (!decoded || !isRecord(res.value) || res.value.import_id !== body.import_id
    || decoded.source_attachment_id !== body.attachment_id || !matches(decoded.artifact)) {
    return err(decodeFailed('가져온 문서와 원본을 대조할 수 없습니다. 다시 가져오기 전에 목록을 확인하세요.'))
  }
  return ok(decoded)
}
