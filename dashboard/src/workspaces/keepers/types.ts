import type { KeeperGroupObservation } from '../../lib/keeper-group'
import type { OAuthClientSetup } from '../../lib/oauth-client-setup'
import type { OAuthAppRequirement, OAuthProviderApp } from '../../lib/oauth-provider-apps'
import type { ServiceCategory } from '../../lib/service-category'
import type { DiscordReplyOrigin } from './discord-reply'
import type { ToolPresentationPage } from './tool-result-presentation'
import type { RecordedToolOutcome } from '../../lib/recorded-tool-outcome'
/**
 * Keepers Workspace wire types (#36).
 */

import type { AttachmentRef } from '../../api/attachments'
import type { KeeperEquipment, KeeperPortraitReading, PortraitSlot } from '../../lib/keeper-portrait'
import type { KeeperChatDeliveryProvenance } from '../../keeper-delivery-provenance'
import type { TelemetryFreshnessMetadata } from '../../api/dashboard-shared'
import type { SandboxInternet } from '../infra/sandboxes-model'
import type {
  KeeperAttention,
  KeeperTerminalFailure,
  SharedKeeperLaneFailure,
  SharedKeeperPathRest,
} from '../../api/keeper-diagnostics'

export type RosterMode = 'companies' | 'attention' | 'wall24h'

export type DebugCompanionTab = 'trace' | 'context' | 'memory' | 'config-diff'

export interface ChatRuntimeAttempt {
  readonly runtimeId: string | null
  readonly attemptIndex: number | null
}

export interface ChatProviderRetry {
  readonly runtimeId: string
  readonly attempt: number
  readonly maxRetries: number
  readonly delayMs: number
  readonly errorStatus: number | null
}

export interface ChatStreamNotice {
  readonly kind: 'protocol_error' | 'checkpoint' | 'interrupt'
  readonly text: string
}

/** Which part of a model response is still arriving. */
export type TurnResponseChannel = 'none' | 'thinking' | 'text'

/** Where agent core planned a call: its batch within one model response,
 *  how many calls that batch holds, and whether they run at once. */
export interface TurnToolCohort {
  readonly batch_index: number
  readonly batch_size: number
  readonly concurrent: boolean
}

/** Where a call reaches: MASC state, the Keeper sandbox, the network or a
 *  model provider. */
export type TurnToolReach = 'masc_state' | 'sandbox' | 'network' | 'model_provider'

/** One piece of work still open in a running turn (server
 *  `Keeper_turn_preview.open_activity_to_json`). `since_unix` is when it
 *  entered its current stage. */
export type TurnOpenActivity =
  | {
      readonly kind: 'response'
      readonly channel: TurnResponseChannel
      readonly started_at_unix: number
      readonly since_unix: number
      readonly prefill?: { readonly processed_tokens: number; readonly total_tokens: number }
    }
  | {
      readonly kind: 'tool'
      readonly tool_use_id: string | null
      readonly name: string
      readonly stage: 'requested' | 'executing'
      readonly started_at_unix: number
      readonly since_unix: number
      readonly cohort: TurnToolCohort | null
      readonly reach: TurnToolReach | null
    }

/** What a running turn is doing, as the server's [Keeper_turn_preview.activity]
 *  says it. The stream and GraphQL spell it differently; both decode to this. */
export type TurnActivity = 'preparing' | 'waiting' | 'streaming' | 'tool' | 'failed'

export interface KeeperActiveTurnPreview {
  readonly status_text: string
  readonly activity: TurnActivity
  /** The turn's open work, one entry each. `null` when the server did not
   *  send the list or sent one this dashboard cannot read. */
  readonly open_activities: readonly TurnOpenActivity[] | null
  /** The turn's preparation phase and how it ended, when it is preparing or
   *  just finished preparing. */
  readonly preparation: KeeperTurnPreparation | null
  /** Why the turn started and the task it had at the start. */
  readonly work_context: KeeperTurnWorkContext | null
  readonly text_tail: string
  readonly last_tool: string | null
  /** Why an attempt of the turn failed, as the server words it. It outlasts
   *  the attempt: a later attempt of the same turn still carries it. */
  readonly last_failure: string | null
  /** The runtime of the turn's latest candidate: the one an attempt was
   *  dispatched to, or the one whose failure was recorded last, a candidate
   *  refused before dispatch included. `null` before the first candidate and
   *  from a server that does not name it. */
  readonly runtime_id: string | null
  readonly updated_at_unix: number
  readonly revision: number | null
}

export type KeeperTurnLane = 'autonomous' | 'chat_operation' | 'maintenance'

export interface KeeperActiveTurn {
  readonly lane: KeeperTurnLane
  /** Scoped to the slot occupant observed in this row. Never substitute a newer one. */
  readonly interrupt_token?: string | null
  readonly turn_ref?: string | null
  readonly owner_key?: string | null
  readonly preview_observed_through?: number | null
  readonly started_at_unix: number
  readonly preview?: KeeperActiveTurnPreview | null
}

/** One event in a Keeper's queue, as the operator route names it. */
export interface QueuedEvent {
  readonly source_ref: string
  readonly source_incarnation: string
}

export interface KeeperWaitingRow {
  readonly source: string
  readonly waiting_on: string
  readonly what: string
  readonly since: number | null
  readonly due_at: number | null
  readonly next_action: string
  /** Why the row is blocked, read from the server's `detail`: a rejection
   *  or cancellation reason, a blocked shutdown stage, spent-quota
   *  candidates and when they come back. */
  readonly detail_lines: readonly string[]
  /** The queued events the row stands for. None when it waits outside the event queue. */
  readonly events: readonly QueuedEvent[]
}

export interface KeeperWaitingInventoryData {
  readonly total_row_count: number
  readonly oldest_age_seconds: number | null
  readonly rows: readonly KeeperWaitingRow[]
}

export interface KeeperTurnBreakdown {
  readonly ok: number
  readonly rested: number
  readonly failed: number
  /** What started those turns. The server's causes add up to its outcomes
   *  (`Keeper_tool_surface_ops` recent_turns slots). */
  readonly causes: KeeperTurnCauses
}

/** How many turns ended in each half hour of the last day. A half hour without a turn has no slot. */
export interface KeeperRecentTurns {
  /** Unix seconds: when the server began to count. */
  readonly known_since: number
  readonly slots: readonly {
    readonly starts_at: number
    readonly ok: number
    readonly rested: number
    readonly failed: number
  }[]
}

export interface KeeperTurnCauses {
  readonly scheduled: number
  readonly reacted: number
  readonly chat: number
  readonly own: number
  readonly unknown: number
}

export interface KeeperTurnPreparation {
  readonly phase: string
  readonly state: 'active' | 'prepared' | 'rejected' | 'raised' | 'cancelled'
  /** When the step began. `null` when the frame did not say. */
  readonly started_at_unix: number | null
}

export interface KeeperTurnWorkContext {
  readonly task_id: string | null
  readonly start_reasons: readonly string[]
}

/** One kind of waiting (server `waiting_head_json`): its first row. */
export interface KeeperWaitingHead {
  readonly source: string
  /** The operator sentence for what the Keeper waits on. */
  readonly what: string
  readonly next_action: string
  readonly due_at: string | null
}

/** A Keeper's waiting (`Query.keeperTurns`). */
export interface KeeperWaitingSummary {
  readonly state: 'idle' | 'busy' | 'waiting' | 'deferred'
  readonly count: number
  /** Rows that hold Keeper state, excluding scheduled rows that are listed for reference. */
  readonly state_holding_count?: number
  /** Diagnostic rows hold state. Missing on old servers, null for inconsistent source counts. */
  readonly diagnostics?: {
    readonly read_error: number
    readonly observation_unavailable: number
    readonly runtime_quota_spent?: number
  } | null
  /** The first head's `what`. */
  readonly primary_reason: string | null
  /** The earliest due time over all rows, never an action name. */
  readonly due_at: string | null
  readonly heads: readonly KeeperWaitingHead[]
}

/** The turns read could not read the waiting inventory: an unknown, not
 *  "nothing waiting". */
export interface KeeperWaitingUnavailable {
  readonly unavailable: true
  readonly reason: string | null
}
export type KeeperOwnership =
  | { readonly kind: 'operator' }
  | { readonly kind: 'person'; readonly ownerAccountId: string }
  | { readonly kind: 'unknown' }

/** What a Keeper declared in config and never started still needs before it
 *  can start (server `Keeper_declared_roster.requirement`). */
export type KeeperPreparationRequirement =
  | 'runtime_check_required'
  | 'sandbox_check_required'
  | 'declaration_invalid'

/** A Keeper declared in config that has never started: the server sends its
 *  row with `declaration_only: true` and no runtime record. */
export interface KeeperDeclaration {
  readonly requirements: readonly KeeperPreparationRequirement[]
}

export interface KeeperRosterItem {
  readonly name: string
  /** Absent or null for a Keeper with a runtime record. */
  readonly declaration?: KeeperDeclaration | null
  readonly ownership?: KeeperOwnership
  readonly status: string
  readonly phase: string
  readonly health: string
  readonly paused: boolean
  readonly keepalive_running: boolean
  /** Null where the roster row does not carry it: the Keeper never started, or its record could not be read. */
  readonly activation_mode: string | null
  /** The order an operator's Keeper goes by, or the runtime a person's Keeper was given. `null` when it has neither. */
  readonly runtime_id: string | null
  readonly sandbox_profile: string | null
  readonly group: KeeperGroupObservation
  readonly context_ratio: number | null
  readonly context_tokens: number | null
  readonly context_max: number | null
  readonly context_provenance?: 'measured' | 'estimated' | 'unavailable' | null
  readonly estimated_context_ratio?: number | null
  readonly context_unavailable_reason: string | null
  /** The one fault verdict every Keeper surface shows. */
  readonly attention: KeeperAttention
  readonly runtime_blocker_summary: string | null
  readonly runtime_blocker_signature?: string | null
  /** Why the server refused to start the Keeper. Null for one that runs and for one that is off on purpose. */
  readonly boot_refusal?: string | null
  readonly runtime_path_rest?: SharedKeeperPathRest | null
  readonly operator_disposition?: string | null
  readonly operator_disposition_reason?: string | null
  /** Null means no usable receipt. */
  readonly receipt_disposition?: { readonly kind: string; readonly reason: string } | null
  readonly failing_since?: number | null
  readonly next_action?: string | null
  readonly runtime_lane_failures?: readonly SharedKeeperLaneFailure[]
  readonly last_terminal_failure?: KeeperTerminalFailure | null
  readonly last_failure: { readonly cause: string; readonly at_unix: number | null } | null
  readonly directory_issue: string | null
  readonly turns_24h: number | null
  readonly turns_24h_breakdown?: KeeperTurnBreakdown | null
  readonly recent_turns?: KeeperRecentTurns | null
  readonly candle_account_revision?: string | null
  readonly candle_balance_milli: string | number | null
  readonly portrait_equipment: KeeperEquipment | null
  readonly chat_control_token: string | null
  readonly waiting_summary?: KeeperWaitingSummary | KeeperWaitingUnavailable | null
  readonly active_turn: KeeperActiveTurn | null
  /** Set where the turns read left this Keeper out: `active_turn` null then means "not read". */
  readonly turn_unread?: true
}

// ── Chat Delivery & Transcript ────────────────────────────────────────────

export type ChatDeliveryState =
  | 'Queued'
  | 'Sending'
  | 'Pending_processing'
  | 'Confirming_delivery'
  | 'Streaming'
  | 'Delivered'
  | 'Cut_recovered'
  | 'Failed'

export interface ChatToolBlock {
  readonly id?: string
  /** Provider call IDs can repeat. Only the exact approval can update this decision. */
  readonly approval?: { readonly id: string; readonly outcome?: import('./tool-approval-outcome').Settlement }
  /** Set when the tool name came only from JSON in a message body. */
  readonly inferredName?: true
  /** The trajectory can clip this field. An execution id addresses the original. */
  readonly tracePreview?: true
  readonly streamKey?: string
  readonly executionId?: string
  readonly name: string
  readonly args?: string
  readonly result?: string
  readonly status?: string
  readonly progressLabel?: string
  readonly duration?: string
  readonly attachments?: readonly AttachmentRef[]
}

/** Why the server can never serve an execution's original. Both are final,
 *  so asking again returns the same answer. */
export type ToolResultUnavailable = 'turn_untraced' | 'original_not_retained'

export type KeeperToolResultResponse =
  | { readonly state: 'pending'; readonly executionId: string }
  | { readonly state: 'unavailable'; readonly executionId: string; readonly reason: ToolResultUnavailable }
  | {
      readonly state: 'page'
      readonly executionId: string
      readonly sourceId?: string
      readonly bodySha256?: string
      readonly presentationPage?: ToolPresentationPage | null
      readonly offset: number
      readonly nextOffset: number
      readonly encoding: string
      readonly content: string
      readonly isError: boolean
      readonly recordedBytes: number
      readonly totalBytes: number
      readonly eof: boolean
    }

export type ChatEntryKind =
  | 'chat'
  | 'tool_call'
  | 'tool_result'
  | 'memory_recall'
  | 'autonomous'
  | 'system_internal'

// `agent_session`: a tool caller that is not a Keeper's own turn (an MCP
// client, an HTTP tool route). The server records the name it gave without
// verifying it.
export type ChatSpeakerAuthority = 'owner' | 'keeper' | 'external' | 'agent_session'

export interface ConnectorLocation {
  readonly serverName: string | null
  readonly channelName: string | null
}

export type ChatSurface =
  | { readonly kind: 'dashboard' }
  | { readonly kind: 'agent' }
  | { readonly kind: 'broadcast' }
  | { readonly kind: 'discord'; readonly location: ConnectorLocation }
  | { readonly kind: 'slack'; readonly location: ConnectorLocation }
  | { readonly kind: 'telegram'; readonly location: ConnectorLocation }
  | { readonly kind: 'webhook'; readonly source: string | null }
  | { readonly kind: 'gate'; readonly label: string; readonly location: ConnectorLocation }

export type KeeperToolApprovalMode = 'auto' | 'yolo'

export interface KeeperToolApprovalModesData {
  readonly defaultMode: KeeperToolApprovalMode
  readonly overrides: Readonly<Record<string, KeeperToolApprovalMode>>
  readonly restoreError: string | null
}

export interface RetainedChatImage {
  readonly path: string
  readonly caption?: string
  readonly workspaceEpoch: number
}

export interface ChatTranscriptEntry {
  readonly id: string
  readonly role: 'user' | 'assistant' | 'system' | 'tool' | 'request_failure'
  readonly speakerLabel?: string
  readonly content: string
  readonly attachments?: readonly AttachmentRef[]
  readonly retainedImages?: readonly RetainedChatImage[]
  readonly thinking?: string
  readonly ts: number
  readonly operationId?: string
  readonly replyOperationId?: string
  readonly deliveryProvenance?: KeeperChatDeliveryProvenance
  readonly turnRef?: string
  readonly executionId?: string
  readonly toolName?: string
  readonly kind?: ChatEntryKind
  readonly toolCalls?: readonly ChatToolBlock[]
  readonly memoryItems?: readonly string[]
  readonly autonomousTurn?: boolean
  readonly deliveryState?: ChatDeliveryState
  readonly cutStream?: boolean
  /** The observer brings this reply, or the rest of it, so this screen can lack a part of what it said. */
  readonly isFollowed?: boolean
  readonly errorDetail?: string
  /** A person stopped the turn, which is no failure. `content` is what it had said by then, when this screen has it. */
  readonly stoppedTurn?: boolean
  /** The row ends a request without an answer, and `content` is what the turn had said by then. */
  readonly hasLastWords?: boolean
  /** Nothing more can be read of what the turn had said: this screen heard it to its end, or asked the journal. */
  readonly areWordsSettled?: boolean
  /** The runtime attempt now streaming this reply, from
   *  KEEPER_RUNTIME_ATTEMPT_STARTED. */
  readonly runtimeAttempt?: ChatRuntimeAttempt
  /** The latest provider retry while no reply text has arrived yet. Cleared
   *  by the next attempt or the first text. */
  readonly providerRetry?: ChatProviderRetry
  /** What the stream reported beside the reply: protocol breaks, a
   *  continuation checkpoint, an interrupt that did not land. */
  readonly streamNotices?: readonly ChatStreamNotice[]
  readonly speakerAuthority?: ChatSpeakerAuthority | null
  readonly speakerName?: string | null
  readonly speakerId?: string | null
  readonly surface?: ChatSurface | null
  /** The Keeper ids a history row names. [] when the row names none;
   *  absent when the row did not come from history or its list was
   *  malformed, so nothing can be said about it. */
  readonly mentions?: readonly string[]
  readonly discordReplyOrigin?: DiscordReplyOrigin | null
}

export interface ChatHistoryPage {
  readonly messages: readonly ChatTranscriptEntry[]
  readonly hasMore: boolean
  readonly nextCursor: string | null
  /** Fleet broadcasts naming no Keeper that the server left out of this page. */
  readonly omittedBroadcasts: number
}

export interface ChatJournalCursor {
  readonly lastSeq: number
  readonly nextOffset: number
}

// The provider response a journal text delta belongs to, or text the server
// wrote itself.
export type ChatJournalTextOwner =
  | { readonly kind: 'observed_response'; readonly contentGeneration: number; readonly streamScope: number }
  | { readonly kind: 'server_text' }

export type ChatJournalEvent =
  | { readonly kind: 'run_started' }
  | { readonly kind: 'batch_bound'; readonly executionId: string }
  | { readonly kind: 'runtime_attempt_started' }
  | { readonly kind: 'text_delta'; readonly text: string; readonly owner: ChatJournalTextOwner }
  | { readonly kind: 'run_finished' }
  | { readonly kind: 'error'; readonly detail: string }
  | { readonly kind: 'other' }

/** An attempt of a model that the journal has. Each one starts the reply over. */
export interface ChatJournalAttempt extends ChatRuntimeAttempt {
  readonly seq: number
}

export interface ChatJournalPage {
  readonly operationId: string
  readonly events: readonly ChatJournalEvent[]
  /** The position of the last event read, on this page or an earlier one. Null for a journal without events. */
  readonly lastSeq: number | null
  /** The last attempt that began on this page. */
  readonly attempt: ChatJournalAttempt | null
  readonly next: ChatJournalCursor | null
}

export interface QueuedChatOperation {
  readonly operationId: string
  readonly sequence: string
  readonly createdAt: number
  readonly message: string
  /** What its writer wrote. It is empty for files alone, where the server's `message` names the files. */
  readonly written: string
  /** Asked beside the conversation, with `/btw`. */
  readonly isSideQuestion: boolean
  readonly attachments: readonly AttachmentRef[]
  /** The account that wrote it on a dashboard. Null for a message from elsewhere. */
  readonly writer: string | null
  readonly state: string
}

export interface BtwQueryState {
  readonly status: 'idle' | 'streaming' | 'done' | 'error'
  readonly prompt: string
  readonly reply: string
  readonly error: string | null
}

// ── Turn Records, Tool Calls, Prompt & Provider Input (#36) ──────────────

export type PostObservation =
  | { readonly kind: 'posted'; readonly service: 'slack' | 'discord'; readonly hasReceipt: boolean
      readonly approvalRef?: string }
  | { readonly kind: 'not_sent' | 'applied_with_failure' | 'unconfirmed' }

export interface KeeperToolCallEntry {
  readonly post?: PostObservation
  /** Display filter hint only. Read the execution page for the actual view. */
  readonly hasMcpView?: boolean
  readonly ts: number | null
  readonly record_kind: 'tool_call' | 'lifecycle_event' | 'unknown'
  /** The Keeper named by the row. The request path cannot identify its source. */
  readonly keeper: string | null
  readonly tool: string
  readonly duration_ms: number | null
  readonly outcome: RecordedToolOutcome
  readonly failure_class?: string
  readonly execution_id?: string
  readonly trace_id?: string
  readonly turn?: number
  /** The Keeper's own turn counter, shared by every call that turn made. */
  readonly keeper_turn_id?: number
  /** The server's sha256 of the call input: equal inputs have equal values. */
  readonly input_fingerprint?: string
  readonly task_id?: string
  readonly model?: string
  readonly result_bytes?: number
  readonly truncated_to?: number
  readonly input: unknown
  readonly output: unknown
}

export interface KeeperRetainedProjection {
  readonly lastSuccessAt: string | null
  readonly reason: string | null
}

export interface KeeperToolSource extends TelemetryFreshnessMetadata {
  readonly health: string
  readonly retained: KeeperRetainedProjection | null
}

export interface KeeperToolCallsData extends KeeperToolSource {
  readonly keeper: string
  readonly count: number
  readonly entries: readonly KeeperToolCallEntry[]
  // Present when a period was asked: whether the period held more rows than came back.
  readonly window?: {
    readonly truncated: boolean
    readonly clockReversed?: boolean
    readonly scope?: 'connector_failures'
    readonly partial?: boolean
  }
}

export interface KeeperToolStatsData extends KeeperToolSource {
  readonly keeper: string
  readonly window_hours: number | null
  readonly total_entries: number | null
  readonly tools: readonly {
    readonly name: string
    readonly call_count: number | null
    readonly success_count: number | null
    readonly failure_count: number | null
    readonly deferred_count: number | null
    readonly unknown_count: number | null
    readonly avg_duration_ms: number | null
    readonly p95_duration_ms: number | null
  }[]
}

export interface RawTraceTurnItem {
  readonly file: string
  readonly trace_id: string | null
  readonly bytes: number
  readonly records: number | null
  readonly modified_at: number
}

export interface CheckpointInventoryData {
  readonly keeper: string
  readonly trace_id: string
  readonly current_status: 'available' | 'missing' | 'unavailable'
  /** Why the current checkpoint could not be read, in the server's words. */
  readonly current_error: string | null
  readonly current: {
    readonly snapshot_id: string
    readonly message_count: number
    readonly created_at: number
    readonly latest_preview: string | null
  } | null
  readonly history: readonly {
    readonly snapshot_id: string
    readonly message_count: number
    readonly created_at: number
    readonly latest_preview: string | null
  }[]
  /** Older checkpoints that could not be read. They are not in `history`. */
  readonly unreadable_history: number
}

// ── Memory OS ─────────────────────────────────────────────────────────────

export interface OrdinaryMemoryFact {
  readonly memory_id: string
  readonly claim: string
  readonly category: string
  readonly first_seen: number
  readonly last_seen: number
}

export interface SourceBoundMemoryFact {
  readonly claim: string
  readonly first_seen: number
  readonly path: string
  readonly sha256: string
}

export interface SourceBoundInvalidation {
  readonly source_path: string
  readonly invalidated_at: number
  readonly reason: 'source_changed' | 'source_unavailable' | string
}

export type SourceBoundMemoryBranch =
  | { readonly state: 'absent' }
  | { readonly state: 'read_error'; readonly read_error: string }
  | {
      readonly state: 'present'
      readonly revision: number
      readonly updated_at: number
      readonly facts: readonly SourceBoundMemoryFact[]
      readonly invalidations: readonly SourceBoundInvalidation[]
    }

// ── Portrait & Candle (#36) ───────────────────────────────────────────────

export type { PortraitSlot }

export interface CandleBalanceRow {
  readonly keeper: string
  readonly balance_milli: string
  readonly decayed_milli: string
  readonly last_event_unix: number | null
  readonly owned_items: readonly string[]
}

export interface CandleLedgerEventRow {
  readonly seq: number
  readonly at_unix: number
  readonly at_rfc3339: string
  readonly kind: string
  readonly summary: string
}

export interface KeeperCandleLedgerData {
  readonly ledger_state: 'missing' | 'present'
  readonly total_events: number
  readonly policy_configuration: 'off' | 'disabled' | 'enabled'
  readonly disabled_reason: string | null
  readonly pricing_mode: string
  readonly half_life_hours: number | null
  readonly balance_error: string | null
  readonly supply: {
    readonly issued_milli: string
    readonly burned_milli: string
    readonly circulating_milli: string
  } | null
  readonly balance: CandleBalanceRow | null
  readonly recent_events: readonly CandleLedgerEventRow[]
}

export interface KeeperCatalogItem {
  readonly id: KeeperEquipment[PortraitSlot]
  readonly slot: PortraitSlot
  readonly price_status: 'priced' | 'unpriced'
  readonly price_milli: string | null
}

export type KeeperItemsData =
  | { readonly status: 'off'; readonly portrait: KeeperPortraitReading }
  | { readonly status: 'disabled'; readonly reason: string; readonly portrait: KeeperPortraitReading }
  | {
      readonly status: 'ready'
      readonly equipment: KeeperEquipment
      readonly balance_milli: string
      readonly owned_items: readonly string[]
      readonly catalog: readonly KeeperCatalogItem[]
    }

// ── Work & Sandbox ────────────────────────────────────────────────────────

export interface KeeperLinkedTask {
  readonly id: string
  readonly title: string
  readonly status: string
  readonly priority: number
  readonly goal_id: string | null
  readonly updated_at: string | null
}

export interface KeeperLinkedTasksData {
  readonly tasks: readonly KeeperLinkedTask[]
  readonly workspaceScope: { readonly total: number; readonly shown: number } | null
  readonly retained: KeeperRetainedProjection | null
}

export type KeeperOperatorNoteData = {
  readonly keeper: string
  readonly text: string
  readonly created_by: string
  readonly created_at: number
} & (
  | { readonly pending: true; readonly consumed_at: null; readonly consumed_turn: null }
  | { readonly pending: false; readonly consumed_at: number; readonly consumed_turn: number }
)

export type SandboxToolObservation =
  | {
      readonly state: 'measured'
      readonly coverage: 'all_recorded' | 'attributed_only'
      readonly stats: import('../../lib/tool-series').ToolMetricStat
    }
  | { readonly state: 'unobserved'; readonly reason: 'not_requested' | 'read_failed' | 'caller_omitted' }

export interface KeeperSandboxData {
  readonly toolMetrics: SandboxToolObservation
  readonly keeper: string
  readonly probe_kind: string
  /** Unix seconds. */
  readonly measuredAt: number | null
  readonly backend: string
  /** Null while no environment is known. */
  readonly internet: SandboxInternet | null
  readonly summary: Readonly<Record<string, unknown>>
}

// ── Schema Config CAS & OAuth/Secrets (#36) ───────────────────────────────

/** One account of a service a Keeper holds a catalog for: its tool count, or why its catalog does not read. */
export type KeeperAttachedAccount = {
  /** When the server learned that only a new login brings the account back, in unix seconds. */
  readonly loginEndedAt?: number
} & (
  | { readonly kind: 'held'; readonly account: string; readonly toolCount: number; readonly discoveredAt?: number }
  | { readonly kind: 'unreadable'; readonly account: string; readonly problem: string }
)

/** One login of a service that Keepers share, whether or not this Keeper uses it. */
export type SharedLogin = {
  readonly account: string
  readonly loginEndedAt?: number
} & (
  | { readonly kind: 'known'; readonly keepers: readonly string[] }
  /** Which Keepers use it could not be read. */
  | { readonly kind: 'unreadable'; readonly problem: string }
)

export interface KeeperAttachedProvider {
  readonly provider: string
  readonly provider_label: string
  readonly client_group?: string
  /** Other words the declaration gives for finding it, such as 캘린더. */
  readonly keywords?: readonly string[]
  /** The group it is offered in. */
  readonly category?: ServiceCategory
  /** Whether the `default` account is attached; [tools] are its tools. */
  readonly attached: boolean
  readonly enabled?: boolean
  readonly tools?: readonly string[]
  /** Every account holding a catalog, `default` first, the others by name. */
  readonly accounts: readonly KeeperAttachedAccount[]
  /** Why the accounts could not be listed. */
  readonly accounts_problem?: string
  readonly problem?: string
  readonly switch_problem?: string
  readonly callback_url?: string
  readonly callback_problem?: string
  readonly mcp_url?: string
  /** Where and how to make the operator app, when the declaration says. */
  readonly client_setup?: OAuthClientSetup
  /** Required operator registration, independent of whether an app is already on file. */
  readonly app_requirement?: OAuthAppRequirement
  readonly registration_client_names?: readonly string[]
  /** Whether the service keeps logins under several account names apart; a gh login is one account. */
  readonly several_accounts: boolean
  /**
   * Whether masc makes the login in the browser and keeps its tokens. A `gh` login and an operator's own token are
   * not. Only a login made here uses an OAuth app.
   */
  readonly login_kept_here: boolean
  /** The host of the Keeper's `gh` login that the service uses. Absent for a service that signs in another way. */
  readonly gh_hostname?: string
  /** The logins of the service that Keepers share. */
  readonly shared_logins: readonly SharedLogin[]
  /** Why the shared logins could not be listed. */
  readonly shared_logins_problem?: string
  /** The operator apps filed for this service's group, `default` first. */
  readonly apps: readonly OAuthProviderApp[]
  /** Why the apps directory could not be listed; [apps] then holds `default` alone. */
  readonly apps_problem?: string
}
