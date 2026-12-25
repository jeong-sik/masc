
import { asInt, asNonEmptyString, asNumber, asString } from '../lib/json-coerce'
import { isRecord } from '../lib/type-guards'
import { normalizeKeeperApprovalOrigin, normalizeKeeperApprovalContinuationChannel } from '../lib/keeper-approval-origin'
import { decodeApprovalQueuePhase } from '../lib/gate-approval-labels'
import type {
    BoardAttachment, BoardAttachmentDecode, BoardAttachmentKind,
    KeeperApprovalCableHandover, KeeperApprovalQueueItem, KeeperExactAttemptState,
    KeeperExactAttemptStatus, KeeperExactAttemptQuarantineCause,
    KeeperSummaryAttemptDisposition,
  GateJudgment, HitlContextSummary, HitlSummaryStatus,
} from '../types'

export function asNullableIsoTimestamp(value: unknown): string | null {
  if (typeof value === 'string') {
    const trimmed = value.trim()
    return trimmed ? trimmed : null
  }
  if (typeof value === 'number' && Number.isFinite(value)) {
    const ms = value < 1_000_000_000_000 ? value * 1000 : value
    const date = new Date(ms)
    return Number.isFinite(date.getTime()) ? date.toISOString() : null
  }
  return null
}

function normalizeGateJudgment(raw: unknown): GateJudgment | null {
  return raw === 'approve' || raw === 'deny' || raw === 'require_human' ? raw : null
}

const CURRENT_HITL_CONTEXT_SUMMARY_VERSION = 2

function normalizeHitlContextSummary(raw: unknown): HitlContextSummary | null {
  if (
    !isRecord(raw)
    || !hasOnlyKeys(raw, [
      'summary_version',
      'generated_at',
      'model_run_id',
      'context_summary',
      'key_questions',
      'judgment',
      'rationale',
    ])
  ) return null
  const summaryVersion = asInt(raw.summary_version)
  const generatedAt = asNullableIsoTimestamp(raw.generated_at)
  const modelRunId = asString(raw.model_run_id, '').trim()
  const summaryText = asString(raw.context_summary, '').trim()
  const judgment = normalizeGateJudgment(raw.judgment)
  const keyQuestions = Array.isArray(raw.key_questions)
    && raw.key_questions.every(value => typeof value === 'string')
    ? raw.key_questions
    : null
  const rationale = typeof raw.rationale === 'string' ? raw.rationale.trim() : null
  if (
    summaryVersion !== CURRENT_HITL_CONTEXT_SUMMARY_VERSION
    || generatedAt === null
    || !modelRunId
    || !summaryText
    || !judgment
    || keyQuestions === null
    || rationale === null
  ) return null
  return {
    summary_version: summaryVersion,
    generated_at: generatedAt,
    model_run_id: modelRunId,
    context_summary: summaryText,
    key_questions: keyQuestions,
    judgment,
    rationale,
  }
}

/** Parse the backend `summary_status` wire value into the typed union. Returns
 *  `null` for an absent or contract-violating shape — a malformed status must
 *  not silently read as `not_requested`, which would hide a wiring fault. */
export function normalizeHitlSummaryStatus(raw: unknown): HitlSummaryStatus | null {
  if (raw === 'not_requested') return { status: 'not_requested' }
  if (raw === 'pending') return { status: 'pending' }
  if (!isRecord(raw)) return null
  switch (raw.status) {
    case 'available': {
      if (!hasOnlyKeys(raw, ['status', 'summary'])) return null
      const summary = normalizeHitlContextSummary(raw.summary)
      return summary ? { status: 'available', summary } : null
    }
    case 'failed': {
      // `retryable` was removed producer-side (#26094): it was write-only
      // `false` in OCaml, and requiring that exact value here turned one
      // drifted row into a blank approval queue. The server no longer sends
      // the field, so its presence is a contract violation for this row.
      if (!hasOnlyKeys(raw, ['status', 'reason'])) return null
      const reason = asString(raw.reason, '').trim()
      return reason ? { status: 'failed', reason } : null
    }
    default:
      return null
  }
}

const EXACT_ATTEMPT_STATUSES: ReadonlySet<string> = new Set([
  'dispatch_uncertain',
  'released_before_dispatch',
  'released_recovery_required',
  'quarantined',
  'restart_quarantined',
  'completed',
])

const EXACT_ATTEMPT_QUARANTINE_CAUSES: ReadonlySet<string> = new Set([
  'flow_execution_failed',
  'cancellation',
  'attempt_replay',
  'domain_invalid_output',
  'terminal_persistence_failure',
])

function exactAttemptQuarantineSummaryReason(cause: string): string {
  return `Auto Judge exact attempt quarantined: ${cause}`
}

function hasOnlyKeys(raw: Record<string, unknown>, allowed: readonly string[]): boolean {
  const keys = Object.keys(raw)
  return keys.length === allowed.length && keys.every(key => allowed.includes(key))
}

export function normalizeKeeperExactAttempt(raw: unknown): KeeperExactAttemptState | null {
  if (!isRecord(raw)) return null
  if (raw.state === 'unbound') {
    return hasOnlyKeys(raw, ['state']) ? { state: 'unbound' } : null
  }
  if (
    raw.state !== 'bound'
    || !hasOnlyKeys(raw, [
      'state',
      'approval_id',
      'input_hash',
      'sequence',
      'slot_id',
      'call_id',
      'plan_fingerprint',
      'request_body_sha256',
      'status',
      'quarantine_cause',
    ])
  ) return null
  const approvalId = asString(raw.approval_id, '').trim()
  const inputHash = asString(raw.input_hash, '').trim()
  const sequence = asInt(raw.sequence)
  const slotId = asString(raw.slot_id, '').trim()
  const callId = asString(raw.call_id, '').trim()
  const planFingerprint = asString(raw.plan_fingerprint, '').trim()
  const requestBodySha256 = asString(raw.request_body_sha256, '').trim()
  const status = typeof raw.status === 'string' && EXACT_ATTEMPT_STATUSES.has(raw.status)
    ? raw.status as KeeperExactAttemptStatus
    : null
  const quarantineCause =
    typeof raw.quarantine_cause === 'string'
    && EXACT_ATTEMPT_QUARANTINE_CAUSES.has(raw.quarantine_cause)
      ? raw.quarantine_cause as KeeperExactAttemptQuarantineCause
      : null
  if (
    !approvalId
    || !/^[0-9a-f]{64}$/.test(inputHash)
    || typeof sequence !== 'number'
    || sequence <= 0
    || !slotId
    || !callId
    || !planFingerprint
    || !/^[0-9a-f]{64}$/.test(requestBodySha256)
    || !status
    || (status === 'quarantined'
      ? quarantineCause === null
      : raw.quarantine_cause !== null)
  ) return null
  return {
    state: 'bound',
    approval_id: approvalId,
    input_hash: inputHash,
    sequence,
    slot_id: slotId,
    call_id: callId,
    plan_fingerprint: planFingerprint,
    request_body_sha256: requestBodySha256,
    status,
    quarantine_cause: quarantineCause,
  }
}

export function normalizeKeeperSummaryAttemptDisposition(
  raw: unknown,
): KeeperSummaryAttemptDisposition | null {
  if (!isRecord(raw) || typeof raw.code !== 'string') return null
  switch (raw.code) {
    case 'ready':
    case 'in_flight':
    case 'settled':
      return hasOnlyKeys(raw, ['code']) ? { code: raw.code } : null
    case 'identity_unbound':
    case 'persistence_uncertain': {
      const operatorDetail = asString(raw.operator_detail, '').trim()
      const expectedDetail = raw.code === 'identity_unbound'
        ? 'Exact-output terminalization stopped before an attempt identity was bound.'
        : 'Exact-output terminalization durability is not confirmed.'
      return operatorDetail === expectedDetail
        && hasOnlyKeys(raw, ['code', 'operator_detail'])
        ? { code: raw.code, operator_detail: operatorDetail }
        : null
    }
    case 'pre_worker_unavailable': {
      const reasonCode = raw.reason_code
      const operatorDetail = raw.operator_detail
      return (
        reasonCode === 'auto_judge_unavailable'
        || reasonCode === 'mode_state_invalid'
        || reasonCode === 'start_reserved'
      )
        && typeof operatorDetail === 'string'
        && operatorDetail.length > 0
        && operatorDetail.trim() === operatorDetail
        && hasOnlyKeys(raw, ['code', 'reason_code', 'operator_detail'])
        ? {
            code: raw.code,
            reason_code: reasonCode,
            operator_detail: operatorDetail,
          }
        : null
    }
    default:
      return null
  }
}

export { decodeApprovalQueuePhase }

function normalizeCableHandover(raw: unknown): KeeperApprovalCableHandover | null {
  if (!isRecord(raw)) return null
  switch (raw.kind) {
    case 'patches_unread':
      return hasOnlyKeys(raw, ['kind']) ? { kind: raw.kind } : null
    case 'judge_asks': {
      const { kind, patch_id, judge_id, note } = raw
      return hasOnlyKeys(raw, ['kind', 'patch_id', 'judge_id', 'note'])
        && typeof patch_id === 'string' && typeof judge_id === 'string' && typeof note === 'string'
        ? { kind, patch_id, judge_id, note }
        : null
    }
    default:
      return null
  }
}

export function normalizeKeeperApprovalQueueItem(raw: unknown): KeeperApprovalQueueItem | null {
  if (!isRecord(raw)) return null
  const canonicalKeys = [
    'id',
    'keeper_name',
    'tool_name',
    'input_hash',
    'sequence',
    'requested_at',
    'waiting_s',
    'turn_id',
    'origin',
    'continuation_channel',
    'task_id',
    'goal_id',
    'cable_handover',
    'phase',
    'summary_status',
    'exact_attempt',
    'summary_attempt_disposition',
  ]
  const hasInput = Object.prototype.hasOwnProperty.call(raw, 'input')
  const hasInputPreview = Object.prototype.hasOwnProperty.call(raw, 'input_preview')
  if (hasInput !== hasInputPreview || hasInput !== (typeof raw.input_masked === 'boolean')) return null
  if (
    !hasOnlyKeys(
      raw,
      hasInput ? [...canonicalKeys, 'input', 'input_preview', 'input_masked', 'original_input'] : canonicalKeys,
    )
  ) return null
  const origin = normalizeKeeperApprovalOrigin(raw.origin)
  const continuationChannel = normalizeKeeperApprovalContinuationChannel(raw.continuation_channel)
  if (origin === null || continuationChannel === null) return null
  const cableHandover = raw.cable_handover == null ? null : normalizeCableHandover(raw.cable_handover)
  if (raw.cable_handover != null && cableHandover === null) return null
  const id = asString(raw.id, '').trim()
  const keeperName = asString(raw.keeper_name, '').trim()
  const toolName = asString(raw.tool_name, '').trim()
  const inputHash = asString(raw.input_hash, '').trim()
  const sequence = asInt(raw.sequence)
  if (
    !id
    || !keeperName
    || !toolName
    || !/^[0-9a-f]{64}$/.test(inputHash)
    || typeof sequence !== 'number'
    || sequence <= 0
  ) return null
  const phase = decodeApprovalQueuePhase(raw.phase)
  if (!phase) return null
  const summaryStatus = normalizeHitlSummaryStatus(raw.summary_status)
  const exactAttempt = normalizeKeeperExactAttempt(raw.exact_attempt)
  const disposition =
    normalizeKeeperSummaryAttemptDisposition(raw.summary_attempt_disposition)
  if (!summaryStatus || !exactAttempt || !disposition) return null
  if (
    exactAttempt.state === 'bound'
    && (
      exactAttempt.approval_id !== id
      || exactAttempt.input_hash !== inputHash
      || exactAttempt.sequence !== sequence
    )
  ) return null
  const validPair = (() => {
    switch (disposition.code) {
      case 'ready':
        return exactAttempt.state === 'unbound'
          && (summaryStatus.status === 'not_requested' || summaryStatus.status === 'pending')
      case 'identity_unbound':
        return exactAttempt.state === 'unbound'
          && summaryStatus.status === 'pending'
      case 'pre_worker_unavailable':
        return exactAttempt.state === 'unbound'
          && (
            summaryStatus.status === 'not_requested'
            || summaryStatus.status === 'pending'
          )
      case 'in_flight':
        return exactAttempt.state === 'bound'
          && summaryStatus.status === 'pending'
          && (
            exactAttempt.status === 'dispatch_uncertain'
            || exactAttempt.status === 'released_before_dispatch'
          )
      case 'settled':
        return exactAttempt.state === 'bound'
          && (
            (exactAttempt.status === 'completed' && summaryStatus.status === 'available')
            || (
              exactAttempt.status === 'quarantined'
              && exactAttempt.quarantine_cause !== null
              && summaryStatus.status === 'failed'
              && summaryStatus.reason
                === exactAttemptQuarantineSummaryReason(exactAttempt.quarantine_cause)
            )
          )
      case 'persistence_uncertain':
        if (exactAttempt.state === 'unbound') return summaryStatus.status === 'pending'
        if (exactAttempt.status === 'completed') return summaryStatus.status === 'available'
        if (exactAttempt.status === 'quarantined') {
          return exactAttempt.quarantine_cause !== null
            && summaryStatus.status === 'failed'
            && summaryStatus.reason
              === exactAttemptQuarantineSummaryReason(exactAttempt.quarantine_cause)
        }
        return summaryStatus.status === 'pending'
          && (
            exactAttempt.status === 'dispatch_uncertain'
            || exactAttempt.status === 'released_before_dispatch'
            || exactAttempt.status === 'released_recovery_required'
            || exactAttempt.status === 'restart_quarantined'
          )
      default: {
        const _never: never = disposition
        return _never
      }
    }
  })()
  if (!validPair) return null
  return {
    origin,
    continuation_channel: continuationChannel,
    id,
    keeper_name: keeperName,
    tool_name: toolName,
    input_hash: inputHash,
    sequence,
    requested_at: asNullableIsoTimestamp(raw.requested_at),
    waiting_s: asNumber(raw.waiting_s),
    turn_id: asInt(raw.turn_id),
    // Not trimmed: an id with a space around it names no Task and no Goal.
    task_id: typeof raw.task_id === 'string' ? raw.task_id : null,
    goal_id: typeof raw.goal_id === 'string' ? raw.goal_id : null,
    cable_handover: cableHandover,
    input: raw.input,
    input_preview: asNonEmptyString(raw.input_preview),
    ...(typeof raw.input_masked === 'boolean' ? { input_masked: raw.input_masked } : {}),
    original_input: typeof raw.original_input === 'string' ? raw.original_input : null,
    phase,
    summary_status: summaryStatus,
    exact_attempt: exactAttempt,
    summary_attempt_disposition: disposition,
  }
}

// Board post entries use the handler's closed {kind,url|artifact} carrier
// plus an optional string `name` label. Every other stored value becomes a
// failure card.
const BOARD_ATTACHMENT_KINDS: ReadonlySet<string> = new Set([
  'image',
  'video',
  'youtube',
  'external_link',
  'file',
  'audio',
  'score',
  'midi',
])

function isHttpsAttachmentUrl(raw: unknown): raw is string {
  if (typeof raw !== 'string' || raw.trim() !== raw || /[\u0000-\u0020\u007f\\]/.test(raw)) {
    return false
  }
  try {
    const url = new URL(raw)
    return url.protocol === 'https:' && !!url.hostname && !url.username && !url.password
  } catch {
    return false
  }
}

function normalizeBoardAttachment(raw: unknown): BoardAttachmentDecode {
  if (!isRecord(raw)) return { ok: false, raw }
  const kindRaw = raw.kind
  if (typeof kindRaw !== 'string' || !BOARD_ATTACHMENT_KINDS.has(kindRaw)) {
    return { ok: false, raw }
  }
  const kind = kindRaw as BoardAttachmentKind
  // `name` is the only optional key; a non-string label is malformed.
  if (raw.name !== undefined && typeof raw.name !== 'string') {
    return { ok: false, raw }
  }
  const name = typeof raw.name === 'string' ? { name: raw.name } : {}
  const keys = Object.keys(raw).filter((key) => key !== 'name')

  if (keys.length === 2 && keys.includes('url') && isHttpsAttachmentUrl(raw.url)) {
    return { ok: true, attachment: { kind, source: { kind: 'url', url: raw.url, ...name } } }
  }

  if (keys.length === 2 && keys.includes('artifact') && isRecord(raw.artifact)) {
    const wrapper = raw.artifact
    if (Object.keys(wrapper).length === 1 && isRecord(wrapper._blob)) {
      const blob = wrapper._blob
      if (
        Object.keys(blob).length === 4
        && /^[0-9a-f]{64}$/.test(asString(blob.sha256, ''))
        && typeof blob.bytes === 'number'
        && Number.isSafeInteger(blob.bytes)
        && blob.bytes >= 0
        && typeof blob.mime === 'string'
        && !!blob.mime.trim()
        && typeof blob.preview === 'string'
      ) {
        return {
          ok: true,
          attachment: {
            kind,
            source: { kind: 'artifact', sha256: blob.sha256 as string, bytes: blob.bytes, mime: blob.mime, ...name },
          },
        }
      }
    }
  }

  return { ok: false, raw }
}

export function normalizeBoardAttachments(raw: unknown): BoardAttachmentDecode[] | undefined {
  if (raw === undefined || raw === null) return undefined
  if (!Array.isArray(raw)) return [{ ok: false, raw }]
  const entries = raw.map(normalizeBoardAttachment)
  return entries.length > 0 ? entries : undefined
}

export interface BoardTypedMedia {
  readonly kind: 'audio' | 'midi' | 'video' | 'youtube'
  readonly label: string
  readonly source:
    | { readonly kind: 'url'; readonly url: string }
    | { readonly kind: 'artifact'; readonly sha256: string; readonly bytes: number }
}

function typedMediaOf(attachment: BoardAttachment): BoardTypedMedia | null {
  const { kind, source } = attachment
  if (kind !== 'audio' && kind !== 'midi' && kind !== 'video' && kind !== 'youtube') return null
  if (source.kind === 'url') {
    return { kind, label: source.name || source.url, source: { kind: 'url', url: source.url } }
  }
  // A YouTube entry is a link to a video hosted elsewhere. A stored file is
  // not one, so it stays out rather than becoming a card that cannot play.
  if (kind === 'youtube') return null
  return {
    kind,
    label: source.name || `sha256:${source.sha256.slice(0, 12)}`,
    source: { kind: 'artifact', sha256: source.sha256, bytes: source.bytes },
  }
}

/**
 * Keeps the audio, MIDI, video and YouTube entries; other kinds and malformed
 * entries are not drawn here.
 */
export function boardTypedMedia(
  entries: readonly BoardAttachmentDecode[] | undefined,
): readonly BoardTypedMedia[] {
  return (entries ?? []).flatMap((entry) => {
    const media = entry.ok ? typedMediaOf(entry.attachment) : null
    return media ? [media] : []
  })
}
