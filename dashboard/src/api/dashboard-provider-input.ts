import { isRecord } from '../lib/type-guards'
import { asCount } from '../lib/json-coerce'

export type ProviderInputWire = {
  phase: 'Pre_dispatch_serialization'
  captureId: string | null
  provider: string
  model: string
  httpCodec: string
  stream: boolean
  bodyBytes: number
  bodySha256: string
}

export type ProviderInputMessageOrigin =
  | 'conversation'
  | 'system_context'
  | 'historical_system_context'
  | 'recovery_instruction'
  | 'tool_result_followup'
  | 'agent_instruction'
  | 'outside_context'

// One retained part of the request, in the order the request carries them:
// the system prompt, the messages, the tool schemas. `index` is the position
// the server numbers for /provider-input/part?index=.
export type ProviderInputPart =
  | { kind: 'system_prompt'; index: number; bytes: number; sha256: string }
  | { kind: 'message'; role: string; origin?: ProviderInputMessageOrigin; index: number; bytes: number; sha256: string }
  | { kind: 'tool_schema'; name: string; index: number; bytes: number; sha256: string }

export type ReplyProviderInputPart = {
  readonly text: string
  readonly memorySearchToolUseId: string | null
}

export type AutomaticMemoryDigest = {
  readonly partIndex: number
  readonly snapshotRevision: number
  readonly facts: readonly { readonly memoryId: string; readonly factVersion: string }[]
}

export type CapturedWorldFactVersion = {
  readonly factId: string
  readonly revision: number
  readonly updatedSeq: number
}

export type AutomaticWorldRecall = {
  readonly partIndex: number
  readonly facts: readonly CapturedWorldFactVersion[]
}

// The parts list carries no text. A part's text is read with
// fetchKeeperProviderInputPartApi when a reader opens it.
export type ProviderInputSnapshot = {
  keeper: string
  traceId: string
  absoluteTurn: number
  turnRef: string
  runtimeProfile: string
  capturedAt: number
  // Absent on older rows, null when no prompt write was committed.
  // wire.captureId identifies the raw trace run, not this preparation.
  readonly promptCaptureId?: string | null
  wire: ProviderInputWire
  parts: ProviderInputPart[]
  // Exact reply manifests can name which archived messages contributed to each
  // serialized messages[] row. Only a Chat System prefix can have no source
  // message. A split tool result can supply several consecutive Chat rows.
  readonly wireMessageRows?: readonly (readonly number[])[]
  // The server supplies this when the captured request produced the turn's reply.
  replyRequest: { nodeId: string } | null
  // Null means the capture did not prove which automatic memories were used.
  automaticMemoryDigest: AutomaticMemoryDigest | null
  automaticWorldRecall: AutomaticWorldRecall | null
}

export type ReplyEvidence =
  | { readonly status: 'captured'; readonly turnRef: string; readonly snapshot: ProviderInputSnapshot }
  | { readonly status: 'unobserved' | 'storage_failed' | 'legacy' | 'capture_unavailable'; readonly turnRef: string | null }

function hasExactKeys(value: Record<string, unknown>, expected: readonly string[]): boolean {
  const actual = Object.keys(value).sort()
  const wanted = [...expected].sort()
  return actual.length === wanted.length && actual.every((key, index) => key === wanted[index])
}

function nonEmptyString(value: unknown): string | null {
  return typeof value === 'string' && value.length > 0 ? value : null
}

function finiteNonNegative(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0
    ? value
    : null
}

function sha256(value: unknown): string | null {
  return typeof value === 'string' && /^[0-9a-f]{64}$/.test(value) ? value : null
}

function memoryDigestToken(value: unknown): value is string {
  return typeof value === 'string' && /^sha256:[0-9a-f]{64}$/.test(value)
}

const WORLD_FACT_ID = /^wf-[0-9a-f]{24}$/

export function isCapturedWorldFactId(value: unknown): value is string {
  return typeof value === 'string' && WORLD_FACT_ID.test(value)
}

export function decodeCapturedWorldFactVersion(raw: unknown): CapturedWorldFactVersion | null {
  if (!isRecord(raw) || !isCapturedWorldFactId(raw.fact_id)) return null
  const revision = asCount(raw.revision)
  const updatedSeq = asCount(raw.updated_seq)
  return revision === null || revision === 0 || updatedSeq === null || updatedSeq === 0
    ? null : { factId: raw.fact_id, revision, updatedSeq }
}

function decodeAutomaticWorldRecall(raw: unknown, parts: readonly ProviderInputPart[]): AutomaticWorldRecall | null {
  if (!isRecord(raw) || !hasExactKeys(raw, ['part_index', 'facts'])
    || !Array.isArray(raw.facts) || raw.facts.length === 0) return null
  const partIndex = asCount(raw.part_index)
  if (partIndex === null) return null
  const part = parts[partIndex]
  if (part?.kind !== 'message' || part.role !== 'user') return null
  const facts: CapturedWorldFactVersion[] = []
  const seen = new Set<string>()
  for (const rawFact of raw.facts) {
    if (!isRecord(rawFact) || !hasExactKeys(rawFact, ['fact_id', 'revision', 'updated_seq'])) return null
    const fact = decodeCapturedWorldFactVersion(rawFact)
    if (fact === null || seen.has(fact.factId)) return null
    seen.add(fact.factId)
    facts.push(fact)
  }
  return { partIndex, facts }
}

function decodeAutomaticMemoryDigest(raw: unknown, parts: readonly ProviderInputPart[]): AutomaticMemoryDigest | null {
  if (
    !isRecord(raw)
    || !hasExactKeys(raw, ['part_index', 'snapshot_revision', 'facts'])
    || !Array.isArray(raw.facts)
    || raw.facts.length === 0
  ) return null
  const partIndex = asCount(raw.part_index)
  const snapshotRevision = asCount(raw.snapshot_revision)
  if (partIndex === null || snapshotRevision === null) return null
  const part = parts[partIndex]
  if (part?.kind !== 'message' || part.role !== 'user') return null
  const facts: { memoryId: string; factVersion: string }[] = []
  for (const fact of raw.facts) {
    if (!isRecord(fact) || !hasExactKeys(fact, ['memory_id', 'fact_version'])
      || !memoryDigestToken(fact.memory_id) || !memoryDigestToken(fact.fact_version)) return null
    facts.push({ memoryId: fact.memory_id, factVersion: fact.fact_version })
  }
  return { partIndex, snapshotRevision, facts }
}

function decodeWire(raw: unknown): ProviderInputWire | null {
  if (!isRecord(raw) || !hasExactKeys(raw, [
    'phase',
    'capture_id',
    'provider',
    'model',
    'http_codec',
    'stream',
    'body_bytes',
    'body_sha256',
  ])) return null
  const captureId = raw.capture_id === null ? null : nonEmptyString(raw.capture_id)
  const provider = nonEmptyString(raw.provider)
  const model = nonEmptyString(raw.model)
  const httpCodec = nonEmptyString(raw.http_codec)
  const bodyBytes = asCount(raw.body_bytes)
  const bodySha256 = sha256(raw.body_sha256)
  if (
    raw.phase !== 'Pre_dispatch_serialization'
    || (raw.capture_id !== null && captureId === null)
    || provider === null
    || model === null
    || httpCodec === null
    || typeof raw.stream !== 'boolean'
    || bodyBytes === null
    || bodySha256 === null
  ) return null
  return {
    phase: raw.phase,
    captureId,
    provider,
    model,
    httpCodec,
    stream: raw.stream,
    bodyBytes,
    bodySha256,
  }
}

function isMessageOrigin(raw: unknown): raw is ProviderInputMessageOrigin {
  switch (raw) {
    case 'conversation':
    case 'system_context':
    case 'historical_system_context':
    case 'recovery_instruction':
    case 'tool_result_followup':
    case 'agent_instruction':
    case 'outside_context':
      return true
    default:
      return false
  }
}

function decodePart(raw: unknown): ProviderInputPart | null {
  if (!isRecord(raw)) return null
  const index = asCount(raw.index)
  const bytes = asCount(raw.bytes)
  const digest = sha256(raw.sha256)
  if (index === null || bytes === null || digest === null) return null
  if (raw.kind === 'system_prompt') {
    if (!hasExactKeys(raw, ['index', 'kind', 'bytes', 'sha256'])) return null
    return { kind: 'system_prompt', index, bytes, sha256: digest }
  }
  if (raw.kind === 'message') {
    const role = nonEmptyString(raw.role)
    const hasOrigin = Object.hasOwn(raw, 'origin')
    if (role === null || !hasExactKeys(raw, ['index', 'kind', 'role', 'bytes', 'sha256', ...(hasOrigin ? ['origin'] : [])])) return null
    const part = { kind: 'message', role, index, bytes, sha256: digest } as const
    if (!hasOrigin) return part
    return isMessageOrigin(raw.origin) ? { ...part, origin: raw.origin } : null
  }
  if (raw.kind === 'tool_schema') {
    const name = nonEmptyString(raw.name)
    if (!hasExactKeys(raw, ['index', 'kind', 'name', 'bytes', 'sha256']) || name === null) return null
    return { kind: 'tool_schema', name, index, bytes, sha256: digest }
  }
  return null
}

function decodeParts(raw: unknown): ProviderInputPart[] | null {
  if (!Array.isArray(raw)) return null
  const decoded: ProviderInputPart[] = []
  for (let index = 0; index < raw.length; index += 1) {
    const part = decodePart(raw[index])
    if (part === null || part.index !== index) return null
    decoded.push(part)
  }
  return decoded
}

function samePart(left: ProviderInputPart, right: ProviderInputPart): boolean {
  if (
    left.index !== right.index
    || left.bytes !== right.bytes
    || left.sha256 !== right.sha256
  ) return false
  switch (left.kind) {
    case 'system_prompt':
      return right.kind === 'system_prompt'
    case 'message':
      return right.kind === 'message' && right.role === left.role && right.origin === left.origin
    case 'tool_schema':
      return right.kind === 'tool_schema' && right.name === left.name
  }
}

function decodeWireMessageRows(raw: unknown, parts: readonly ProviderInputPart[], codec: string): readonly (readonly number[])[] | undefined {
  const messages = parts.filter((part) => part.kind === 'message')
  const messageCount = messages.length
  const rows: number[][] = []
  let previousIndex: number | undefined
  if (codec === 'openai-chat' || codec === 'glm-chat') {
    if (!isRecord(raw) || !hasExactKeys(raw, ['chat']) || !isRecord(raw.chat)) return undefined
    const chat = raw.chat
    if (!hasExactKeys(chat, ['history_length', 'system_prefix', 'source_by_row'])
      || chat.history_length !== messageCount || typeof chat.system_prefix !== 'boolean'
      || !Array.isArray(chat.source_by_row)) return undefined
    if (chat.system_prefix) rows.push([])
    for (const value of chat.source_by_row) {
      const index = asCount(value)
      if (index === null || index >= messageCount) return undefined
      if (previousIndex !== undefined && (index < previousIndex
        || (index === previousIndex && messages[index]?.role !== 'tool'))) return undefined
      rows.push([index])
      previousIndex = index
    }
    return rows
  }
  if (codec !== 'anthropic-messages' || !Array.isArray(raw)) return undefined
  for (const row of raw) {
    if (!Array.isArray(row) || row.length === 0) return undefined
    const indexes: number[] = []
    for (const value of row) {
      const index = asCount(value)
      if (index === null || index >= messageCount || (previousIndex !== undefined && index <= previousIndex)) return undefined
      indexes.push(index)
      previousIndex = index
    }
    rows.push(indexes)
  }
  return rows
}

export function decodeProviderInputSnapshot(raw: unknown): ProviderInputSnapshot | null {
  return decodeProviderInputManifest(raw, false, true)
}

export function decodeProviderInputSnapshotGraphql(raw: unknown): ProviderInputSnapshot | null {
  return decodeProviderInputManifest(raw, false, false)
}

function decodeProviderInputManifest(
  raw: unknown,
  exactReply: boolean,
  requireSurface = true,
): ProviderInputSnapshot | null {
  if (!isRecord(raw)) return null
  const hasPromptLink = !exactReply && Object.hasOwn(raw, 'prompt_capture_id')
  const promptCaptureId = sha256(raw.prompt_capture_id)
  if (hasPromptLink && raw.prompt_capture_id !== null && promptCaptureId === null) return null
  const hasReplyRequest = Object.hasOwn(raw, 'reply_request')
  const hasAutomaticMemoryDigest = Object.hasOwn(raw, 'automatic_memory_digest')
  const hasAutomaticWorldRecall = Object.hasOwn(raw, 'automatic_world_recall')
  const hasWireMessageRows = exactReply && Object.hasOwn(raw, 'wire_message_rows')
  if (!hasExactKeys(raw, [
    ...(requireSurface ? ['dashboard_surface'] : []),
    'schema',
    'keeper',
    'trace_id',
    'absolute_turn',
    'turn_ref',
    'runtime_profile',
    'captured_at',
    'wire',
    'parts',
    ...(hasPromptLink ? ['prompt_capture_id'] : []),
    ...(hasReplyRequest ? ['reply_request'] : []),
    ...(hasAutomaticMemoryDigest ? ['automatic_memory_digest'] : []),
    ...(hasAutomaticWorldRecall ? ['automatic_world_recall'] : []),
    ...(hasWireMessageRows ? ['wire_message_rows'] : []),
  ])) return null
  const request = raw.reply_request
  const nodeId = isRecord(request) && hasExactKeys(request, ['node_id']) ? nonEmptyString(request.node_id) : null
  const keeper = nonEmptyString(raw.keeper)
  const traceId = nonEmptyString(raw.trace_id)
  const absoluteTurn = asCount(raw.absolute_turn)
  const turnRef = nonEmptyString(raw.turn_ref)
  const runtimeProfile = nonEmptyString(raw.runtime_profile)
  const capturedAt = finiteNonNegative(raw.captured_at)
  const wire = decodeWire(raw.wire)
  const parts = decodeParts(raw.parts)
  const automaticMemoryDigest = parts === null ? null : decodeAutomaticMemoryDigest(raw.automatic_memory_digest, parts)
  const automaticWorldRecall = parts === null ? null : decodeAutomaticWorldRecall(raw.automatic_world_recall, parts)
  if (
    (requireSurface && raw.dashboard_surface !== '/api/v1/keepers/:name/provider-input')
    || raw.schema !== 'masc.provider-input-manifest.v1'
    || keeper === null
    || traceId === null
    || absoluteTurn === null
    || turnRef === null
    || turnRef !== `${traceId}#${absoluteTurn}`
    || runtimeProfile === null
    || capturedAt === null
    || wire === null
    || parts === null
    || (hasReplyRequest && nodeId === null)
    || (hasAutomaticMemoryDigest && raw.automatic_memory_digest !== null
      && (nodeId === null || automaticMemoryDigest === null))
    || (hasAutomaticWorldRecall && raw.automatic_world_recall !== null
      && (nodeId === null || automaticWorldRecall === null))
    || (automaticWorldRecall !== null && automaticWorldRecall.partIndex === automaticMemoryDigest?.partIndex)
  ) return null
  const wireMessageRows = hasWireMessageRows ? decodeWireMessageRows(raw.wire_message_rows, parts, wire.httpCodec) : undefined
  return {
    keeper,
    traceId,
    absoluteTurn,
    turnRef,
    runtimeProfile,
    capturedAt,
    ...(hasPromptLink ? { promptCaptureId } : {}),
    wire,
    parts,
    ...(wireMessageRows === undefined ? {} : { wireMessageRows }),
    replyRequest: nodeId === null ? null : { nodeId },
    automaticMemoryDigest,
    automaticWorldRecall,
  }
}

type ExpectedProviderInputPart = { keeper: string; turnRef: string; part: ProviderInputPart }

// The answer must name the keeper, turn and part from the manifest and carry
// its recorded byte count. Reply evidence is optional and specific to tool results.
function decodePartResponse(
  raw: unknown,
  expected: ExpectedProviderInputPart,
  replyEvidence: boolean,
  requireSurface = true,
): ReplyProviderInputPart | null {
  if (!isRecord(raw)) return null
  const hasMemorySearch = Object.hasOwn(raw, 'memory_search_tool_use_id')
  if (!hasExactKeys(raw, [
    ...(requireSurface ? ['dashboard_surface'] : []),
    'schema',
    'keeper',
    'turn_ref',
    'part',
    'text',
    ...(replyEvidence && hasMemorySearch ? ['memory_search_tool_use_id'] : []),
  ])) return null
  const part = decodePart(raw.part)
  const memorySearchToolUseId = nonEmptyString(raw.memory_search_tool_use_id)
  if (
    (requireSurface && raw.dashboard_surface !== '/api/v1/keepers/:name/provider-input/part')
    || raw.schema !== 'masc.provider-input-part.v1'
    || raw.keeper !== expected.keeper
    || raw.turn_ref !== expected.turnRef
    || part === null
    || !samePart(part, expected.part)
    || typeof raw.text !== 'string'
    || new TextEncoder().encode(raw.text).length !== part.bytes
    || (hasMemorySearch && (part.kind !== 'message' || part.role !== 'tool' || !memorySearchToolUseId?.trim()))
  ) return null
  return { text: raw.text, memorySearchToolUseId }
}

export function decodeProviderInputPart(raw: unknown, expected: ExpectedProviderInputPart): string | null {
  return decodePartResponse(raw, expected, false, true)?.text ?? null
}

export function decodeProviderInputPartGraphql(raw: unknown, expected: ExpectedProviderInputPart): string | null {
  return decodePartResponse(raw, expected, false, false)?.text ?? null
}

export function decodeReplyProviderInputPart(raw: unknown, expected: ExpectedProviderInputPart): ReplyProviderInputPart | null {
  return decodePartResponse(raw, expected, true, true)
}

export function decodeReplyProviderInputPartGraphql(raw: unknown, expected: ExpectedProviderInputPart): ReplyProviderInputPart | null {
  return decodePartResponse(raw, expected, true, false)
}

export function decodeKeeperReplyEvidence(raw: unknown, keeper: string, replyId: string): ReplyEvidence | null {
  if (!isRecord(raw) || raw.schema !== 'masc.keeper-reply-evidence.v1'
    || raw.keeper !== keeper || raw.reply_id !== replyId) return null
  const turnRef = raw.turn_ref === null ? null : nonEmptyString(raw.turn_ref)
  if (turnRef === null && raw.turn_ref !== null) return null
  const keys = ['schema', 'keeper', 'reply_id', 'turn_ref', 'status']
  switch (raw.status) {
    case 'captured': {
      if (turnRef === null || !hasExactKeys(raw, [...keys, 'manifest'])) return null
      const snapshot = decodeProviderInputManifest(raw.manifest, true)
      return snapshot?.keeper === keeper && snapshot.turnRef === turnRef && snapshot.replyRequest !== null
        ? { status: 'captured', turnRef, snapshot } : null
    }
    case 'unobserved':
    case 'storage_failed':
    case 'legacy':
    case 'capture_unavailable':
      return hasExactKeys(raw, keys) ? { status: raw.status, turnRef } : null
    default:
      return null
  }
}

export function decodeKeeperReplyEvidencePart(
  raw: unknown,
  expected: ExpectedProviderInputPart & { readonly replyId: string },
): ReplyProviderInputPart | null {
  if (!isRecord(raw) || !hasExactKeys(raw, ['schema', 'keeper', 'reply_id', 'turn_ref', 'content'])
    || raw.schema !== 'masc.keeper-reply-evidence-part.v1' || raw.keeper !== expected.keeper
    || raw.reply_id !== expected.replyId || raw.turn_ref !== expected.turnRef) return null
  return decodeReplyProviderInputPart(raw.content, expected)
}

export function keeperProviderInputManifestPath(keeper: string, turnRef: string): string {
  // Strict v1 clients without this opt-in still receive the original manifest.
  return `/api/v1/keepers/${encodeURIComponent(keeper)}/provider-input?turn_ref=${encodeURIComponent(turnRef)}&reply_evidence=1`
}

export function keeperProviderInputPartPath(keeper: string, turnRef: string, index: number, replyEvidence = false): string {
  return `/api/v1/keepers/${encodeURIComponent(keeper)}/provider-input/part?turn_ref=${encodeURIComponent(turnRef)}&index=${index}${replyEvidence ? '&reply_evidence=1' : ''}`
}
