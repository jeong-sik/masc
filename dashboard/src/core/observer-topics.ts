/**
 * Single Source of Truth for Observer SSE wire notices and `resourceCache` topic aliases.
 *
 * Strictly acyclic leaf module (`observer-topics.ts` <- `observer.ts` <- `observer-notice.ts`):
 * - `TOPIC_READS`, `DATASET_READS`, and `EVENT_READS` pair every server notice name
 *   with the `ServerRead`s it can change (`observer-notice.test.ts` holds `TOPIC_READS`
 *   and `DATASET_READS` equal to `lib/sse_event/sse_event.atd`).
 * - `SERVER_TOPIC_ALIASES` derives `resourceCache.invalidateTopics` aliases directly
 *   from `TOPIC_READS`, `DATASET_READS`, and `EVENT_READS` via the exhaustive
 *   `SERVER_READ_CACHE_TOPICS` map, plus `ATD_EXTRA_CACHE_ALIASES` for ATD notices
 *   without `followReads` readers yet.
 * - Legacy non-ATD wire events emitted directly by OCaml `lib/` broadcasters are
 *   isolated in `LEGACY_EVENT_ALIASES` and verified against real OCaml emitters
 *   by `observer-topics.test.ts`.
 */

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
export const EVENT_READS: ReadsByName = {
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

// The two HTTP sources joined by the Keeper view. Only wire topics that can
// change a source invalidate its cache, including while the view is unmounted.
export const keeperRosterSources = { listing: 'keepers:roster', turns: 'keepers:turns' } as const

/**
 * Exhaustive mapping from each canonical `ServerRead` to the `resourceCache`
 * topic names invalidated when an ATD notice or `EVENT_READS` event names that read.
 *
 * Exhaustiveness over `ServerRead` ensures that adding a read cannot silently
 * drift from `resourceCache.invalidateTopics`. Note that immutable per-turn
 * prompt captures/diffs intentionally subscribe to `'keeper-prompt'`, while
 * mutable prompt timelines subscribe via `noticeNamesFor(['keeper_prompts'])`,
 * so `keeper_prompts` maps to `['keeper_prompts']` without wiping immutable turns.
 */
export const SERVER_READ_CACHE_TOPICS: Readonly<Record<ServerRead, readonly string[]>> = {
  patchbay: ['patchbay'],
  host_disk: ['host_disk'],
  tool_approvals: ['tool_approval', 'approval', 'tool_approvals'],
  tool_approval_modes: ['tool_approval', 'approval', 'tool_approval_modes'],
  keeper_asks: ['keeper_ask', 'ask', 'keeper_asks'],
  gate_queue: ['approval', 'gate_queue'],
  gate_policy: ['gate_policy'],
  gate_connectors: ['gate_connectors'],
  lane_addon_asks: ['lane_addon_asks'],
  lane_addon_workers: ['lane_addon', 'lane_addon_workers'],
  lane_addon_impact: ['lane_addon_impact'],
  goals: ['goal', 'goals'],
  verification_requests: ['verification', 'verification_requests'],
  harness_corrections: ['harness_corrections'],
  tasks: ['task', 'tasks'],
  // Screens that follow per-Keeper queue holds subscribe via `noticeNamesFor(['schedules'])`
  // (which matches both `scheduled_automation` and `keeper_queue` directly). Keeping
  // `schedules` empty here ensures `keeper_queue` does not expand to `'schedules'` and
  // starve/refire ⌘T `QueueContextOverlayBody` or `shell/notifications/install.ts`;
  // `scheduled_automation` still aliases to `'schedules'` via `ATD_EXTRA_CACHE_ALIASES`.
  schedules: [],
  pulse_keepers: ['pulse_keepers'],
  shell: ['shell'],
  runtime_resolved: ['runtime', 'config', 'runtime_resolved'],
  settings: ['settings'],
  model_settings: ['model_settings'],
  // `noticeNamesFor(['provider_accounts'])` subscribes directly to both
  // `'provider_accounts'` and `'runtime_resolved'`; emitting `'provider_accounts'`
  // as an alias on `runtime_resolved` would over-trigger `quotas-tab` listeners.
  provider_accounts: [],
  personal_keepers: ['personal_keepers'],
  candle_ledger: ['candle', 'candle_ledger'],
  candle_shop_receipts: ['candle_shop_receipts'],
  connector_turns: ['keeper', 'keeper_turn', 'cost', keeperRosterSources.turns, 'connector_turns'],
  keeper_prompts: ['keeper_prompts'],
  cable_queue_membership: ['cable_queue_membership'],
  cable_queue_sample: ['cable_queue_sample'],
  ask_followup: ['ask_followup'],
  published_artifacts: ['published_artifacts'],
  artifact_checks: ['artifact_checks'],
  world_memory: ['memory', 'world_memory'],
  world_writers: ['keeper', 'memory', 'world_writers'],
  memory_curator: ['memory_curator'],
  memory_sources: ['memory_sources'],
  tool_catalog: ['tools', 'tool_catalog'],
  tool_calls: ['tools', 'tool_calls'],
  skill_catalog: ['skills', 'skill_catalog'],
  mcp_clients: ['clients', 'mcp_clients'],
}

/**
 * Additional cache invalidation aliases for ATD topics/datasets whose `TOPIC_READS`
 * or `DATASET_READS` list is empty (`[]`), because their subscribers listen on
 * `resourceCache` topics directly rather than `followReads`.
 *
 * Every key MUST exist in `TOPIC_READS` or `DATASET_READS` (`observer-topics.test.ts`).
 */
export const ATD_EXTRA_CACHE_ALIASES: Readonly<Record<string, readonly string[]>> = {
  scheduled_automation: ['schedules'],
  provider_standing: ['provider', 'quota', 'keeper', keeperRosterSources.listing],
  provider_usage: ['provider', 'quota'],
  lane_addons: ['lane_addon'],
  model_metrics: ['model_metrics', 'keeper_costs', 'keeper_efficiency'],
  telemetry: ['model_metrics', 'tool_metrics', 'keeper_costs', 'keeper_efficiency'],
  skill_usage: ['skills', 'tools'],
  skill_activations: ['skills', 'tools'],
  async_requests: ['tools'],
}

/**
 * Legacy non-ATD wire event aliases mapped by `extractObserverTopics`.
 *
 * Note: `lib/server/server_account_dashboard_bridge.ml` (`observer_event_visible_to`)
 * forwards Keeper-, Operator-, and opaque Board-scoped events to `/api/v1/auth/events`
 * while filtering out `Workspace`-scoped non-ATD events (such as
 * `schedule_store_invalidated`, whose updates arrive via ATD `scheduled_automation`).
 * Entries here are strictly non-ATD event names declared in OCaml `lib/` modules
 * that active dashboard readers or legacy test paths still handle.
 */
export const LEGACY_EVENT_ALIASES: Readonly<Record<string, readonly string[]>> = {
  // lib/keeper/keeper_row_broadcast.ml
  keeper_row_changed: ['keeper', 'keeper_lifecycle'],
  keeper_roster_changed: ['keeper', 'keeper_lifecycle', keeperRosterSources.listing, keeperRosterSources.turns],
  // lib/keeper/keeper_turn_broadcast.ml
  keeper_turn_changed: ['keeper', 'keeper_turn', keeperRosterSources.turns],
  keeper_turn_succeeded: ['keeper', 'keeper_turn', keeperRosterSources.listing, keeperRosterSources.turns],
  // lib/keeper/keeper_hooks_agent_core.ml
  keeper_turn_complete: ['keeper', 'keeper_turn', 'cost', keeperRosterSources.listing, keeperRosterSources.turns],
  // lib/keeper/keeper_waiting_inventory_broadcast.ml
  keeper_waiting_inventory_changed: ['keeper', 'keeper_turn', 'tool_approval', 'approval', keeperRosterSources.turns],
  // lib/keeper/keeper_tool_approval_broadcast.ml
  keeper_tool_approval_waits_changed: ['tool_approval', 'approval', 'keeper_turn', keeperRosterSources.turns],
  keeper_tool_approval_mode_changed: ['keeper', 'tool_approval', 'approval'],
  // lib/keeper/keeper_ask_broadcast.ml
  keeper_asks_changed: ['keeper_ask', 'ask'],
  // lib/keeper/keeper_approval_queue_projection.ml
  'approval:pending': ['approval', 'tool_approval'],
  'approval:resolved': ['approval', 'tool_approval'],
  'approval:summary_updated': ['approval', 'tool_approval'],
  // lib/pending_confirm_invalidation_event.ml (Operator-scoped on /api/v1/auth/events)
  operator_pending_confirm_invalidated: ['goal', 'goals', 'approval'],
  // lib/goal_projection_broadcast.ml
  goal_projection_changed: ['goal', 'goals', 'task', 'tasks'],
  // lib/server/server_bootstrap_loops.ml & lib/sse_event/sse_event.ml
  board_changed: ['board'],
  'notifications/board': ['board'],
  // lib/runtime_config_changed_event.ml
  runtime_config_changed: ['runtime_config'],
  // lib/lane_addon/lane_addon_ask_broadcast.ml
  lane_addon_asks_changed: ['lane_addon', 'lane_addon_asks'],
  // lib/lane_addon/lane_addon_exports_broadcast.ml
  lane_addon_exports_changed: ['lane_addon'],
  // lib/skill_catalog_published_event.ml
  skill_catalog_published: ['skills'],
}

function appendUnique(out: string[], values: readonly string[] | undefined): void {
  if (!values) return
  for (let i = 0; i < values.length; i++) {
    const value = values[i]!
    if (!out.includes(value)) out.push(value)
  }
}

/**
 * Builds the full alias table by combining ATD notices (`TOPIC_READS`, `DATASET_READS`)
 * and `EVENT_READS` derived via `SERVER_READ_CACHE_TOPICS` with
 * `ATD_EXTRA_CACHE_ALIASES` and `LEGACY_EVENT_ALIASES`.
 */
export function buildServerTopicAliases(): Readonly<Record<string, readonly string[]>> {
  const aliases: Record<string, string[]> = Object.create(null) as Record<string, string[]>

  const ensureList = (key: string): string[] => {
    let list = aliases[key]
    if (!list) {
      list = []
      aliases[key] = list
    }
    return list
  }

  for (const table of [TOPIC_READS, DATASET_READS, EVENT_READS]) {
    for (const [noticeName, reads] of Object.entries(table)) {
      if (reads.length === 0) continue
      const list = ensureList(noticeName)
      for (let i = 0; i < reads.length; i++) {
        appendUnique(list, SERVER_READ_CACHE_TOPICS[reads[i]!])
      }
    }
  }

  for (const [noticeName, extra] of Object.entries(ATD_EXTRA_CACHE_ALIASES)) {
    appendUnique(ensureList(noticeName), extra)
  }

  for (const [eventName, legacyAliases] of Object.entries(LEGACY_EVENT_ALIASES)) {
    appendUnique(ensureList(eventName), legacyAliases)
  }

  return aliases
}

export const SERVER_TOPIC_ALIASES: Readonly<Record<string, readonly string[]>> = buildServerTopicAliases()

export function aliasesForObserverTopic(topic: string): readonly string[] | undefined {
  return Object.hasOwn(SERVER_TOPIC_ALIASES, topic) ? SERVER_TOPIC_ALIASES[topic] : undefined
}
