/**
 * Which server reads a notice on the observer stream says changed, and the one way a read follows them
 * (RFC a-notice-names-the-read-that-changed §3.3).
 *
 * The server announces a change by name and sends no rows. The tables below pair every name it can send
 * with the reads whose answer that change can alter, so a read cannot listen for a name the server does
 * not send. `observer-notice.test.ts` holds the names equal to the server's own lists in
 * `lib/sse_event/sse_event.atd`.
 */

import { isRecord } from '../lib/type-guards'
import { subscribeObserverFrames, subscribeObserverReconnect } from './observer'

/** A server read that is sent again when a notice names it. */
export type ServerRead =
  | 'patchbay'
  | 'host_disk'
  | 'tool_approvals'
  | 'tool_approval_modes'
  | 'keeper_asks'
  | 'gate_queue'
  | 'gate_policy'
  | 'gate_connectors'
  | 'lane_addon_asks'
  /** Which installation has which worker. The list of plugins says that among much else. */
  | 'lane_addon_workers'
  /** The selected installation's wiring and active schedule targets. */
  | 'lane_addon_impact'
  | 'goals'
  | 'verification_requests'
  | 'harness_corrections'
  /** The Task backlog: `Query.tasks`, the Task feed and the read of one Task. */
  | 'tasks'
  /** The schedule ledger: its pages and the history of one schedule. */
  | 'schedules'
  /** The Keeper rows Pulse lists. */
  | 'pulse_keepers'
  /** The Shell, `Query.dashboardShell`. */
  | 'shell'
  /** The runtime document, `Query.runtimeResolved`: runtime.toml, the quota cells in memory and the Keeper names. */
  | 'runtime_resolved'
  /** The settings and their values, `/api/v1/config/schema`. */
  | 'settings'
  /** What the Models screen shows, `Query.modelSettings`: runtime.toml, the standing of its accounts, the Keeper names and the patches that call its orders. */
  | 'model_settings'
  /** A person's provider accounts and the Runtimes on them, `Query.providerAccounts`. */
  | 'provider_accounts'
  /** The Keepers a person made, `Query.personalKeepers`. */
  | 'personal_keepers'
  /**
   * What the Candle ledger replays to: `Query.candleLedger`, and a Keeper's items and gift windows. The ledger
   * page and the items also read candle.toml, which only the operator edits on disk, and decay balances to the
   * time of the read. No notice names either.
   */
  | 'candle_ledger'
  /** A Keeper's purchase receipts, from the index the receipt worker publishes once it reaches the ledger's tip. */
  | 'candle_shop_receipts'
  /** The finished turns that used a connected service, `Query.connectorTurns`. */
  | 'connector_turns'
  /** A Keeper's prompt preparations and the usage settled for those turns. */
  | 'keeper_prompts'
  /** Held row and current turn are separately readable on Query.patchbayCablePassages. */
  | 'cable_queue_membership'
  | 'cable_queue_sample'
  /** What the turn that took an answer did, `KeeperAskAnswered.turn` and `toolResults`. */
  | 'ask_followup'
  /** The published artifacts, `Query.publishedArtifacts`, and one of them with its text, revisions and share state. */
  | 'published_artifacts'
  /** The artifact revisions an operator marked as read, `Query.publishedArtifactChecks`. */
  | 'artifact_checks'
  /** The memory the Keepers share: `Query.worldMemory`, and what changed in it over a time window. */
  | 'world_memory'
  /** The writer health rows of `Query.worldMemory` also follow individual Keeper activity. */
  | 'world_writers'
  /** Live state from the workspace Curator status endpoint. */
  | 'memory_curator'
  /** On-demand classifications and sources visible to the current reader. */
  | 'memory_sources'
  /** The tools and how often each was called, `Query.dashboardTools`. */
  | 'tool_catalog'
  /** The tool calls of a time window: `Query.toolSeries` and `Query.toolQuality`. */
  | 'tool_calls'
  /** The snapshot the server published last, `Query.skills`. It counts no use of a skill. */
  | 'skill_catalog'
  /** The MCP clients, `Query.mcpClients`. */
  | 'mcp_clients'

type ReadsByName = Readonly<Record<string, readonly ServerRead[]>>

/** `dashboard_observation_topic`: what a commit on the server changed for its readers. */
export const TOPIC_READS: ReadsByName = {
  logs: [],
  keeper_row: ['pulse_keepers'],
  keeper_runtime_trace: ['cable_queue_sample'],
  keeper_sandbox: [],
  keeper_turns: ['connector_turns', 'ask_followup', 'keeper_prompts'],
  keeper_memory_health: ['world_writers'],
  memory_curator: ['memory_curator'],
  // A runtime input or the Keeper roster changed. The account list names the model of each Runtime
  // from runtime.toml.
  runtime_resolved: ['runtime_resolved', 'model_settings', 'provider_accounts'],
  model_metrics: [],
  runtime_observables: [],
  scheduled_automation: ['schedules', 'lane_addon_impact'],
  tools: ['tool_catalog', 'tool_calls'],
  tool_metrics: ['tool_catalog', 'tool_calls'],
  skills: ['skill_catalog'],
  async_requests: [],
  skill_usage: [],
  skill_activations: [],
  telemetry: [],
  published_artifacts: ['published_artifacts'],
  artifact_checks: ['artifact_checks'],
  artifact_draft: [],
  verification_requests: ['verification_requests', 'goals', 'tasks'],
  verification_rocq: [],
  activity: [],
  ide_presence: ['mcp_clients'],
  ide_events: [],
  tool_approval_waits: ['tool_approvals'],
  tool_approval_mode: ['tool_approval_modes'],
  keeper_asks: ['keeper_asks'],
  // A schedule reads its held rows. A selected cable reads the
  // corresponding event's own membership through acknowledgement.
  keeper_queue: ['schedules', 'cable_queue_membership'],
  gate_queue: ['gate_queue'],
  // The approval rules and both Gate modes.
  gate_policy: ['gate_policy'],
  // The questions installed Add-ons ask the operator.
  installation_asks: ['lane_addon_asks'],
  gate_connector: ['gate_connectors'],
  gate_tool_events: [],
  chat_operation: [],
  discord_reply: [],
  connector_inputs: [],
  // The disk changed, or a volume report, a cleanup pass or a cleanup step ended. `hostDisk` measures
  // the disk again on each read.
  host_disk: ['host_disk'],
  provider_accounts: ['provider_accounts'],
  // Includes a change to who can read a personal Keeper. Neither the
  // shared ledger revision nor the visible text has to change with it.
  personal_keepers: ['personal_keepers', 'world_memory', 'memory_sources'],
  // Something the Shell counts changed: the running Keepers, a turn, the Tasks, the agents, the Keeper
  // groups, the Runtimes or the 24-hour cost.
  shell: ['shell'],
}

/** `workspace_dataset_named`: a dataset was written. */
export const DATASET_READS: ReadsByName = {
  repositories: [],
  candle_ledger: ['candle_ledger'],
  candle_shop_receipts: ['candle_shop_receipts'],
  // `Query.verificationRequests` names each request's Task and says when the backlog was not read.
  backlog: ['goals', 'tasks', 'verification_requests'],
  verification_requests: ['verification_requests', 'goals', 'tasks'],
  keeper_metrics: [],
  harness_verdicts: ['harness_corrections'],
  goals: ['goals'],
  runtime_config: [],
  keeper_oauth_attempts: [],
  clients: ['mcp_clients'],
  account_emails: [],
  provider_usage: [],
  // A Keeper row reads no standing. The rest it shows moves with a `keeper_row` notice of its own.
  provider_standing: [],
  runtime_alerts: [],
  keeper_costs: [],
  runtime_metrics: [],
  machine_live: [],
  memory_health: [],
  memory_sources: ['memory_sources'],
  world_memory: ['world_memory'],
  play_seats: [],
  play_room: [],
  lane_addons: [],
  // Current installation visibility and the worker that holds a study
  // result can change without a new question.
  lane_addon_declarations: ['lane_addon_asks', 'lane_addon_workers'],
  browser_observation: [],
  // The Models screen names the patches that call an order.
  patchbay: ['patchbay', 'lane_addon_impact', 'model_settings'],
}

/** Events that change a read no notice above names. */
const EVENT_READS: ReadsByName = {
  // runtime.toml was saved, by any writer, and the values hold. `runtime_resolved` also comes each time the standing
  // of an account moves, which no setting shows.
  // The saved file also sets the operator's [keeper_readers].
  runtime_config_changed: ['settings', 'world_memory', 'memory_sources'],
  // The worker of a plugin with tools for Keepers began to serve, or ended.
  lane_addon_exports_changed: ['lane_addon_workers'],
}

/**
 * The names of the notices that name one of `reads`. `observer.ts` marks every cached answer filed under a
 * name a frame carries stale, so an answer filed under these is read again when its closed screen opens.
 */
export function noticeNamesFor(reads: readonly ServerRead[]): readonly string[] {
  const names = new Set<string>()
  for (const table of [TOPIC_READS, DATASET_READS, EVENT_READS]) {
    for (const [name, named] of Object.entries(table)) {
      if (named.some((read) => reads.includes(read))) names.add(name)
    }
  }
  return [...names]
}

export type NoticeReading =
  /** The reads the frame names: none, for a change no read here answers to and for a frame that is not a notice. */
  | { readonly kind: 'reads'; readonly reads: readonly ServerRead[] }
  /** A notice with a name this build does not have: the page is older than the server. */
  | { readonly kind: 'unknown_name'; readonly name: string }

function readingOf(table: ReadsByName, name: unknown): NoticeReading {
  const reads = typeof name === 'string' && Object.hasOwn(table, name) ? table[name] : undefined
  return reads === undefined ? { kind: 'unknown_name', name: String(name) } : { kind: 'reads', reads }
}

export function readNotice(data: unknown): NoticeReading {
  if (typeof data === 'object' && data !== null) {
    const { type, dataset, topic } = data as Readonly<Record<string, unknown>>
    if (type === 'workspace_dataset_changed') {
      return dataset === 'dashboard_observation' ? readingOf(TOPIC_READS, topic) : readingOf(DATASET_READS, dataset)
    }
    if (typeof type === 'string' && Object.hasOwn(EVENT_READS, type)) return readingOf(EVENT_READS, type)
  }
  return { kind: 'reads', reads: [] }
}

export type RereadCause =
  /** A notice names the read, or has a name this build cannot place, so any read may be meant. */
  | 'changed'
  /** The stream came back without every frame since the last one. */
  | 'maybe_behind'

/**
 * Calls `reread` with those of `reads` that may have a new answer. It is not called when the stream drops:
 * the stream that follows says whether frames were lost, and that is when a read can catch up. The server's
 * gap frame is not listened for either, since it only comes right after a handshake that said the same.
 */
export function followReads(
  reads: readonly ServerRead[],
  reread: (due: readonly ServerRead[], cause: RereadCause) => void,
  keeper?: string | null,
): () => void {
  const unsubscribeFrames = subscribeObserverFrames(({ data }) => {
    const notice = readNotice(data)
    // Only an explicit, different Keeper on a known topic rules out
    // a change. Workspace notices, unknown names and gaps still reach us.
    if (keeper && notice.kind === 'reads' && isRecord(data) && data.type === 'workspace_dataset_changed'
      && data.dataset === 'dashboard_observation'
      && Array.isArray(data.scope) && data.scope[0] === 'keeper'
      && typeof data.scope[1] === 'string' && data.scope[1].length > 0 && data.scope[1] !== keeper) return
    const due = notice.kind === 'unknown_name' ? reads : reads.filter((read) => notice.reads.includes(read))
    if (due.length > 0) reread(due, 'changed')
  })
  const unsubscribeReconnect = subscribeObserverReconnect(() => reread(reads, 'maybe_behind'))
  return () => {
    unsubscribeFrames()
    unsubscribeReconnect()
  }
}
