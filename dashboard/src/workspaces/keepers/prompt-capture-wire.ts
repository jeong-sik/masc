/**
 * Per-turn assembled prompt captures, lightweight multi-turn capture index,
 * and structural/line-level prompt diffs as the server keeps them
 * (`Keeper_prompt_capture`: `/prompt-captures`, `/prompt-capture`, `/prompt-diff`).
 *
 * Every block id, destination, diff line kind, block diff status, and carrier
 * diff status is a closed sum type matching the server. Unknown values fail
 * decoding loudly instead of falling back to generic strings or defaults.
 */

import type { ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import { PROMPT_BLOCK_IDS, type PromptBlockId } from '../../api/dashboard-turn-records'
import { isCount, isRecord } from '../../lib/type-guards'
import { Schema } from '../../lib/wire-schema'

export const PROMPT_CAPTURE_SCHEMA = 'masc.prompt-capture.v1' as const
export const PROMPT_CAPTURE_INDEX_SCHEMA = 'masc.prompt-capture-index.v1' as const
export const PROMPT_DIFF_SCHEMA = 'masc.prompt-diff.v1' as const

export const BLOCK_DESTINATIONS = ['system_prompt', 'extra_context', 'unverified'] as const

const PromptBlockIdSchema = Schema.Literal(...PROMPT_BLOCK_IDS)
const BlockDestinationSchema = Schema.Literal(...BLOCK_DESTINATIONS)

export type BlockDestination = (typeof BLOCK_DESTINATIONS)[number]

export function movedBlock(from: BlockDestination, to: BlockDestination): boolean {
  return from !== 'unverified' && to !== 'unverified' && from !== to
}

// `Keeper_context_assembly.system_prompt_receipt_to_json`: where each byte of
// the system prompt came from. A `block` span is a System observation the
// server put into the system prompt. The issuer records the location of each
// block separately. A prefix alone cannot establish a block's location.
const SystemPromptSpanSchema = Schema.Struct({
  source: Schema.Union(
    Schema.Struct({ kind: Schema.Literal('block'), block: PromptBlockIdSchema }),
    Schema.Struct({ kind: Schema.Literal('unattributed'), reason: Schema.Literal('existing_prefix', 'separator') }),
  ),
  bytes: Schema.Int,
})

const SystemPromptPartitionSchema = Schema.Struct({
  carrier: Schema.Literal('system_prompt'),
  partition: Schema.Struct({
    bytes: Schema.Int,
    spans: Schema.Array(SystemPromptSpanSchema),
  }),
})

const Sha256 = Schema.String.pipe(Schema.pattern(/^[a-f0-9]{64}$/))

const PromptBlockSchema = Schema.Struct({
  id: PromptBlockIdSchema,
  bytes: Schema.Int,
  text: Schema.String,
  sha256: Sha256,
  destination: BlockDestinationSchema,
})

const CaptureId = Sha256

const cacheInput = {
  input_tokens: Schema.Int,
  cache_read_input_tokens: Schema.Int,
  cache_creation_input_tokens: Schema.optional(Schema.NullOr(Schema.Int)),
}
const settled = {
  state: Schema.Literal('measured'),
  capture_link: Schema.optional(Schema.Literal('exact', 'turn')),
  runtime_id: Schema.String,
  excluded_attempts: Schema.optional(Schema.Int),
  excluded_readings: Schema.optional(Schema.Int),
  first_request: Schema.optional(Schema.NullOr(Schema.Struct(cacheInput))),
  ...cacheInput,
}
const conversation = {
  ...settled,
  scope: Schema.Literal('conversation_delta'),
  turn_boundary: Schema.optional(Schema.Literal('aligned', 'discontinuous', 'unverified')),
}
const CodexStartSchema = Schema.Literal(
  'ephemeral_thread', 'no_saved_thread', 'no_settled_thread', 'recovery_restart', 'binding_changed',
)
export type CodexStart = Schema.Schema.Type<typeof CodexStartSchema>
const DeliveredBlocks = Schema.Array(Schema.Struct({
  id: PromptBlockIdSchema,
  action: Schema.Literal('whole', 'partial', 'held'),
})).pipe(Schema.filter(blocks => new Set(blocks.map(b => b.id)).size === blocks.length))

const CodexResumeSchema = Schema.Struct({
  system_refresh: Schema.Literal('none', 'observations', 'full'),
  blocks: DeliveredBlocks,
})
export type CodexResume = Schema.Schema.Type<typeof CodexResumeSchema>

const AcpStartSchema = Schema.Struct({ mode: Schema.Literal('start') })
const AcpResumeSchema = Schema.Struct({ mode: Schema.Literal('resume'), blocks: DeliveredBlocks })
const AcpDeliverySchema = Schema.Union(AcpStartSchema, AcpResumeSchema)
export type AcpDelivery = Schema.Schema.Type<typeof AcpDeliverySchema>
const decodeAcpDelivery = Schema.decodeUnknownResult(AcpDeliverySchema, { onExcessProperty: 'error' })

const ClaudeDeliverySchema = Schema.Union(
  Schema.Struct({ mode: Schema.Literal('start', 'start_unsaved'), compacted: Schema.Boolean }),
  Schema.Struct({ mode: Schema.Literal('resume'), blocks: DeliveredBlocks, compacted: Schema.Boolean }),
)
export type ClaudeDelivery = Schema.Schema.Type<typeof ClaudeDeliverySchema>
const decodeClaudeDelivery = Schema.decodeUnknownResult(ClaudeDeliverySchema, { onExcessProperty: 'error' })

// A client's resolved delta or a single attempt's complete request sum.
// No raw conversation counter is used as a denominator.
const ClientCacheSchema = Schema.Union(
  Schema.Struct({ state: Schema.Literal('unreported', 'unreadable', 'capture_unmatched') }),
  Schema.Struct({
    state: Schema.Literal('unresolved'),
    reason: Schema.Literal('baseline_missing', 'counter_regressed', 'invalid_observation', 'scope_unavailable'),
  }),
  Schema.Struct({
    ...settled,
    scope: Schema.Literal('client_turn'),
    claude_code_delivery: Schema.optional(ClaudeDeliverySchema),
    acp_delivery: Schema.optional(AcpDeliverySchema),
  }),
  // A resume and an older record with no position carry no start decision.
  Schema.Struct({
    ...conversation,
    position: Schema.Literal('fresh'),
    codex_start: Schema.optional(CodexStartSchema),
    acp_delivery: Schema.optional(AcpStartSchema),
  }),
  Schema.Struct({
    ...conversation,
    position: Schema.optional(Schema.Literal('resumed')),
    codex_resume: Schema.optional(CodexResumeSchema),
    acp_delivery: Schema.optional(AcpResumeSchema),
  }),
)
const RequestCacheSchema = Schema.Union(
  Schema.Struct({ state: Schema.Literal('unresolved'), reason: Schema.Literal('incomplete_requests') }),
  Schema.Struct({
    ...settled,
    scope: Schema.Literal('request_series'),
    request_count: Schema.Int,
    first_request: Schema.Struct(cacheInput),
  }),
)

// A new usage scope cannot invalidate the separately captured prompt.
// Decode each optional observation after validating the enclosing row.
const cacheFields = {
  capture_id: Schema.optional(CaptureId),
  client_cache: Schema.optional(Schema.Unknown),
  request_cache: Schema.optional(Schema.Unknown),
}
type CacheFields = {
  readonly client_cache?: Schema.Schema.Type<typeof ClientCacheSchema>
  readonly request_cache?: Schema.Schema.Type<typeof RequestCacheSchema>
}
export type PromptCacheReading = CacheFields[keyof CacheFields]
type WithCache<T> = Omit<T, keyof CacheFields> & CacheFields
const decodeClientCache = Schema.decodeUnknownResult(ClientCacheSchema)
const decodeRequestCache = Schema.decodeUnknownResult(RequestCacheSchema)

const receiptKeys = ['codex_start', 'codex_resume', 'claude_code_delivery', 'acp_delivery'] as const
function validReceipt(row: Record<string, unknown>, key: typeof receiptKeys[number]): boolean {
  const turn = row.scope === 'client_turn' && !('position' in row)
  const conversation = row.scope === 'conversation_delta'
  switch (key) {
    case 'codex_start': return conversation && row.position === 'fresh'
    case 'codex_resume': return conversation && row.position === 'resumed'
    case 'claude_code_delivery': return turn && decodeClaudeDelivery(row[key]).ok
    case 'acp_delivery': {
      const result = decodeAcpDelivery(row[key])
      return result.ok && (turn || (conversation
        && row.position === (result.value.mode === 'start' ? 'fresh' : 'resumed')))
    }
  }
}

function decodedCache(client: unknown, requests: unknown): CacheFields {
  if (client === undefined && requests === undefined) return {}
  if (requests === undefined) {
    // Count independent of the optional, mutually exclusive delivery receipt.
    const keys = isRecord(client) ? receiptKeys.filter(key => key in client) : []
    const conflict = isRecord(client) && (keys.length > 1 || keys.some(key => !validReceipt(client, key)))
    if (!conflict) {
      const result = decodeClientCache(client)
      if (result.ok) return { client_cache: result.value }
    }
    if (keys.length && isRecord(client)) {
      const stripped = { ...client }
      for (const key of keys) delete stripped[key]
      const counts = decodeClientCache(stripped)
      if (counts.ok) return { client_cache: counts.value }
    }
  } else if (client === undefined) {
    const result = decodeRequestCache(requests)
    if (result.ok) return { request_cache: result.value }
  }
  return { client_cache: { state: 'unreadable' } }
}

function readCache<T extends { capture_id?: string; client_cache?: unknown; request_cache?: unknown }>(row: T): WithCache<T> {
  const { client_cache, request_cache, ...capture } = row
  const decoded = decodedCache(client_cache, request_cache)
  const reading = decoded.request_cache ?? decoded.client_cache
  if (reading?.state === 'measured' && reading.capture_link === 'exact' && row.capture_id === undefined) {
    return { ...capture, client_cache: { state: 'capture_unmatched' } }
  }
  return { ...capture, ...decoded }
}

const PromptCaptureSchema = Schema.Struct({
  schema: Schema.Literal(PROMPT_CAPTURE_SCHEMA),
  keeper: Schema.String,
  turn_ref: Schema.String,
  captured_at: Schema.Number,
  ...cacheFields,
  trace_id: Schema.String,
  absolute_turn: Schema.Int,
  blocks: Schema.Array(PromptBlockSchema),
  assembled: Schema.NullOr(Schema.String),
  assembled_bytes: Schema.Int,
  system_prompt: Schema.NullOr(Schema.String),
  system_prompt_partition: Schema.NullOr(SystemPromptPartitionSchema),
})

const PromptCaptureIndexBlockSchema = Schema.Struct({
  id: PromptBlockIdSchema,
  bytes: Schema.Int,
  sha256: Sha256,
  destination: BlockDestinationSchema,
})

const PromptCaptureIndexEntrySchema = Schema.Struct({
  turn_ref: Schema.String,
  ...cacheFields,
  ordinary_memory_ids: Schema.optional(Schema.NullOr(Schema.Array(Schema.String.pipe(Schema.pattern(/^sha256:[a-f0-9]{64}$/))))),
  trace_id: Schema.String,
  absolute_turn: Schema.Int,
  captured_at: Schema.Number,
  block_count: Schema.Int,
  total_block_bytes: Schema.Int,
  assembled_bytes: Schema.Int,
  has_assembled: Schema.Boolean,
  system_prompt_bytes: Schema.Int,
  has_system_prompt: Schema.Boolean,
  blocks: Schema.Array(PromptCaptureIndexBlockSchema),
})

const PromptCaptureIndexPageSchema = Schema.Struct({
  schema: Schema.Literal(PROMPT_CAPTURE_INDEX_SCHEMA),
  keeper: Schema.String,
  count: Schema.Int,
  skipped_rows: Schema.Int,
  entries: Schema.Array(PromptCaptureIndexEntrySchema),
})

const DiffLineSchema = Schema.Union(
  Schema.Struct({
    kind: Schema.Literal('context'),
    old_line: Schema.Int,
    new_line: Schema.Int,
    text: Schema.String,
  }),
  Schema.Struct({
    kind: Schema.Literal('removed'),
    old_line: Schema.Int,
    text: Schema.String,
  }),
  Schema.Struct({
    kind: Schema.Literal('added'),
    new_line: Schema.Int,
    text: Schema.String,
  }),
)

const DiffHunkSchema = Schema.Struct({
  old_start: Schema.Int,
  old_count: Schema.Int,
  new_start: Schema.Int,
  new_count: Schema.Int,
  lines: Schema.Array(DiffLineSchema),
})

const BlockDiffSchema = Schema.Union(
  Schema.Struct({
    status: Schema.Literal('added'),
    id: PromptBlockIdSchema,
    to_bytes: Schema.Int,
    to_sha256: Schema.String,
    to_destination: BlockDestinationSchema,
    added_lines: Schema.Int,
    hunks: Schema.Array(DiffHunkSchema),
  }),
  Schema.Struct({
    status: Schema.Literal('removed'),
    id: PromptBlockIdSchema,
    from_bytes: Schema.Int,
    from_sha256: Schema.String,
    from_destination: BlockDestinationSchema,
    removed_lines: Schema.Int,
    hunks: Schema.Array(DiffHunkSchema),
  }),
  Schema.Struct({
    status: Schema.Literal('changed'),
    id: PromptBlockIdSchema,
    from_bytes: Schema.Int,
    to_bytes: Schema.Int,
    delta_bytes: Schema.Int,
    from_sha256: Schema.String,
    to_sha256: Schema.String,
    from_destination: BlockDestinationSchema,
    to_destination: BlockDestinationSchema,
    added_lines: Schema.Int,
    removed_lines: Schema.Int,
    hunks: Schema.Array(DiffHunkSchema),
  }),
  Schema.Struct({
    status: Schema.Literal('unchanged'),
    id: PromptBlockIdSchema,
    bytes: Schema.Int,
    sha256: Schema.String,
    destination: BlockDestinationSchema,
  }),
)

const CarrierDiffSchema = Schema.Union(
  Schema.Struct({ status: Schema.Literal('both_absent') }),
  Schema.Struct({
    status: Schema.Literal('same'),
    bytes: Schema.Int,
    sha256: Schema.String,
  }),
  Schema.Struct({
    status: Schema.Literal('added'),
    to_bytes: Schema.Int,
    to_sha256: Schema.String,
    added_lines: Schema.Int,
    hunks: Schema.Array(DiffHunkSchema),
  }),
  Schema.Struct({
    status: Schema.Literal('removed'),
    from_bytes: Schema.Int,
    from_sha256: Schema.String,
    removed_lines: Schema.Int,
    hunks: Schema.Array(DiffHunkSchema),
  }),
  Schema.Struct({
    status: Schema.Literal('changed'),
    from_bytes: Schema.Int,
    to_bytes: Schema.Int,
    delta_bytes: Schema.Int,
    common_prefix_bytes: Schema.optional(Schema.Int),
    from_sha256: Schema.String,
    to_sha256: Schema.String,
    added_lines: Schema.Int,
    removed_lines: Schema.Int,
    hunks: Schema.Array(DiffHunkSchema),
  }),
)

const PromptDiffSchema = Schema.Struct({
  schema: Schema.Literal(PROMPT_DIFF_SCHEMA),
  keeper: Schema.String,
  from_turn_ref: Schema.String,
  to_turn_ref: Schema.String,
  from_capture_id: Schema.optional(CaptureId),
  to_capture_id: Schema.optional(CaptureId),
  from_captured_at: Schema.Number,
  to_captured_at: Schema.Number,
  summary: Schema.Struct({
    from_total_bytes: Schema.Int,
    to_total_bytes: Schema.Int,
    delta_bytes: Schema.Int,
    blocks_added: Schema.Int,
    blocks_removed: Schema.Int,
    blocks_changed: Schema.Int,
    blocks_unchanged: Schema.Int,
  }),
  blocks: Schema.Array(BlockDiffSchema),
  system_prompt: CarrierDiffSchema,
  assembled: CarrierDiffSchema,
})

export type PromptCapture = WithCache<Schema.Schema.Type<typeof PromptCaptureSchema>>
export type PromptCaptureIndexBlock = Schema.Schema.Type<typeof PromptCaptureIndexBlockSchema>
export type PromptCaptureIndexEntry = WithCache<Schema.Schema.Type<typeof PromptCaptureIndexEntrySchema>>
export type PromptCaptureIndexPage = Omit<Schema.Schema.Type<typeof PromptCaptureIndexPageSchema>, 'entries'> & {
  readonly entries: readonly PromptCaptureIndexEntry[]
}
export type DiffHunk = Schema.Schema.Type<typeof DiffHunkSchema>
export type BlockDiff = Schema.Schema.Type<typeof BlockDiffSchema>
export type CarrierDiff = Schema.Schema.Type<typeof CarrierDiffSchema>
export type PromptDiff = Schema.Schema.Type<typeof PromptDiffSchema>

const decodeCaptureShape = Schema.decodeUnknownSync(PromptCaptureSchema)
const decodeIndexShape = Schema.decodeUnknownSync(PromptCaptureIndexPageSchema)
const decodeDiffShape = Schema.decodeUnknownSync(PromptDiffSchema)

function validateBlocks(entry: PromptCaptureIndexEntry | PromptCapture) {
  if (!Number.isFinite(entry.captured_at) || entry.captured_at < 0
    || !isCount(entry.assembled_bytes) || !isCount(entry.absolute_turn) || entry.turn_ref !== `${entry.trace_id}#${entry.absolute_turn}`) {
    throw new Error('prompt-capture: inconsistent turn reference')
  }
  const seen = new Set<PromptBlockId>()
  for (const block of entry.blocks) {
    if (!isCount(block.bytes) || seen.has(block.id)) throw new Error('prompt-capture: invalid or repeated block')
    seen.add(block.id)
  }
}

/**
 * The server writes a system prompt and its partition together, and refuses
 * a stored capture that has one without the other (`row_of_json`).
 */
export function decodePromptCapture(input: unknown): PromptCapture {
  const capture = readCache(decodeCaptureShape(input))
  validateBlocks(capture)
  if ((capture.system_prompt === null) !== (capture.system_prompt_partition === null)) {
    throw new Error('prompt-capture: system_prompt and system_prompt_partition must be present together')
  }
  const encoder = new TextEncoder()
  const partition = capture.system_prompt_partition?.partition
  if (encoder.encode(capture.assembled ?? '').byteLength !== capture.assembled_bytes
    || capture.blocks.some(block => encoder.encode(block.text).byteLength !== block.bytes)
    // The receipt describes issued System bytes, before redaction.
    // Only its own spans must add up to the issued length.
    || (partition && (!isCount(partition.bytes) || partition.spans.some(span => !isCount(span.bytes))
      || partition.bytes !== partition.spans.reduce((sum, span) => sum + span.bytes, 0)))) {
    throw new Error('prompt-capture: inconsistent UTF-8 byte counts')
  }
  return capture
}

// A retry can change just System, a block location, or the set of
// included memory IDs. Historical rows may lack a preparation ID on
// both sides. A verified detail can resolve an unstamped destination.
export function matchesCapture(entry: PromptCaptureIndexEntry, body: PromptCapture): boolean {
  return entry.turn_ref === body.turn_ref && entry.captured_at === body.captured_at
    && entry.capture_id === body.capture_id
    && entry.has_assembled === (body.assembled !== null)
    && entry.assembled_bytes === body.assembled_bytes
    && entry.has_system_prompt === (body.system_prompt !== null)
    && entry.system_prompt_bytes === new TextEncoder().encode(body.system_prompt ?? '').byteLength
    && entry.blocks.length === body.blocks.length
    && entry.blocks.every((block, position) => {
      const actual = body.blocks[position]
      return actual?.id === block.id && actual.bytes === block.bytes
        && actual.sha256 === block.sha256
        && (actual.destination === block.destination || block.destination === 'unverified')
    })
}

// A request may have been serialized much later than its first-round
// prompt. Its wire.captureId is the tracing run id, not a preparation id.
// Time can disprove a legacy link, but cannot establish an exact one.
export function providerPreparation(
  entry: PromptCaptureIndexEntry | null | undefined,
  provider: ProviderInputSnapshot,
): 'exact' | 'turn' | 'unverified' | 'different' {
  if (!entry) return 'turn'
  if (provider.turnRef !== entry.turn_ref) return 'different'
  if (provider.promptCaptureId === null) return 'unverified'
  if (provider.promptCaptureId === undefined) {
    if (provider.capturedAt < entry.captured_at) return 'different'
    return entry.capture_id === undefined ? 'turn' : 'unverified'
  }
  if (!entry.capture_id) return 'unverified'
  return entry.capture_id === provider.promptCaptureId ? 'exact' : 'different'
}

export function decodePromptCaptureIndex(input: unknown): PromptCaptureIndexPage {
  const page = decodeIndexShape(input)
  const turns = new Set<string>()
  const entries = page.entries.map(raw => {
    const entry = readCache(raw)
    validateBlocks(entry)
    if (turns.has(entry.turn_ref) || entry.blocks.length !== entry.block_count
      || !isCount(entry.total_block_bytes) || !isCount(entry.system_prompt_bytes)
      || (!entry.has_system_prompt && entry.system_prompt_bytes !== 0)
      || (!entry.has_assembled && entry.assembled_bytes !== 0)
      || entry.total_block_bytes !== entry.blocks.reduce((total, block) => total + block.bytes, 0)) {
      throw new Error('prompt-captures: inconsistent turn or block totals')
    }
    turns.add(entry.turn_ref)
    return entry
  })
  return { ...page, entries }
}

export function decodePromptDiff(input: unknown): PromptDiff {
  const diff = decodeDiffShape(input)
  for (const text of [diff.system_prompt, diff.assembled]) {
    if (text.status === 'same' && !isCount(text.bytes)) throw new Error('prompt-diff: invalid byte count')
    if (text.status !== 'changed') continue
    const { from_bytes: before, to_bytes: after, common_prefix_bytes: prefix } = text
    if (!isCount(before) || !isCount(after) || text.delta_bytes !== after - before) {
      throw new Error('prompt-diff: inconsistent text sizes')
    }
    // A strict extension or truncation can share all of the shorter text.
    if (prefix !== undefined && (!isCount(prefix) || prefix > Math.min(before, after)
      || (before === after && prefix === after))) {
      throw new Error('prompt-diff: impossible common prefix')
    }
  }
  return diff
}

export type BlockChangeBadge = 'added' | 'removed' | 'changed' | 'unchanged'

export interface IndexDiffSummary {
  readonly added: number
  readonly removed: number
  readonly changed: number
  readonly unchanged: number
  readonly deltaBytes: number
  /** Whole leading blocks in assembly order. Separators and client-side
   * projection are not captured as block payload. This is not a cache offset. */
  readonly leading: {
    readonly count: number
    readonly bytes: number
    readonly before: PromptCaptureIndexBlock | null
    readonly after: PromptCaptureIndexBlock | null
  }
  readonly byBlock: ReadonlyMap<PromptBlockId, { readonly status: BlockChangeBadge; readonly deltaBytes: number }>
}

/**
 * Compare two capture index entries by block SHA-256 and destination without
 * opening any blob text. Drives instant timeline badges and block-tab markers.
 */
export function compareIndexEntries(
  base: PromptCaptureIndexEntry,
  target: PromptCaptureIndexEntry,
): IndexDiffSummary {
  const baseById = new Map<PromptBlockId, PromptCaptureIndexBlock>()
  for (const b of base.blocks) baseById.set(b.id, b)
  const targetIds = new Set<PromptBlockId>()
  const byBlock = new Map<PromptBlockId, { readonly status: BlockChangeBadge; readonly deltaBytes: number }>()
  let added = 0
  let removed = 0
  let changed = 0
  let unchanged = 0

  for (const b of target.blocks) {
    targetIds.add(b.id)
    const prev = baseById.get(b.id)
    if (prev === undefined) {
      added += 1
      byBlock.set(b.id, { status: 'added', deltaBytes: b.bytes })
    } else if (prev.sha256 === b.sha256 && prev.bytes === b.bytes && !movedBlock(prev.destination, b.destination)) {
      unchanged += 1
      byBlock.set(b.id, { status: 'unchanged', deltaBytes: 0 })
    } else {
      changed += 1
      byBlock.set(b.id, { status: 'changed', deltaBytes: b.bytes - prev.bytes })
    }
  }
  for (const b of base.blocks) {
    if (!targetIds.has(b.id)) {
      removed += 1
      byBlock.set(b.id, { status: 'removed', deltaBytes: -b.bytes })
    }
  }
  let count = 0
  let bytes = 0
  for (const block of target.blocks) {
    if (base.blocks[count]?.id !== block.id || byBlock.get(block.id)?.status !== 'unchanged') break
    count += 1
    bytes += block.bytes
  }
  return {
    added,
    removed,
    changed,
    unchanged,
    deltaBytes: target.total_block_bytes - base.total_block_bytes,
    leading: { count, bytes, before: base.blocks[count] ?? null, after: target.blocks[count] ?? null },
    byBlock,
  }
}
