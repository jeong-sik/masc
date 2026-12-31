/**
 * Single Source of Truth for Observer SSE topic -> `resourceCache` invalidation aliases.
 *
 * - ATD wire notices (`dashboard_observation_topic` and `workspace_dataset_named`)
 *   derive their cache invalidation aliases from `TOPIC_READS` and `DATASET_READS`
 *   in `observer-notice.ts` (held equal to `lib/sse_event/sse_event.atd` by
 *   `observer-notice.test.ts`).
 * - Legacy non-ATD wire events emitted directly by OCaml `lib/` broadcasters are
 *   isolated in `LEGACY_EVENT_ALIASES` and verified against real OCaml emitters
 *   by `observer-topics.test.ts`.
 */

import { DATASET_READS, TOPIC_READS, type ServerRead } from './observer-notice'

// The two HTTP sources joined by the Keeper view. Only wire topics that can
// change a source invalidate its cache, including while the view is unmounted.
export const keeperRosterSources = { listing: 'keepers:roster', turns: 'keepers:turns' } as const

/**
 * Exhaustive mapping from each canonical `ServerRead` (from `observer-notice.ts`)
 * to the `resourceCache` topic names invalidated when an ATD notice names that read.
 *
 * Exhaustiveness over `ServerRead` ensures that adding a read in `observer-notice.ts`
 * cannot silently drift from `resourceCache.invalidateTopics`.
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
  lane_addon_asks: ['lane_addon', 'lane_addon_asks'],
  lane_addon_workers: ['lane_addon', 'lane_addon_workers'],
  lane_addon_impact: ['lane_addon_impact'],
  goals: ['goal', 'goals'],
  verification_requests: ['verification', 'verification_requests'],
  harness_corrections: ['harness_corrections'],
  tasks: ['task', 'tasks'],
  schedules: ['schedules'],
  pulse_keepers: ['pulse_keepers'],
  shell: ['shell'],
  runtime_resolved: ['runtime', 'config', 'runtime_resolved'],
  settings: ['settings'],
  model_settings: ['model_settings'],
  provider_accounts: ['provider_accounts'],
  personal_keepers: ['personal_keepers'],
  candle_ledger: ['candle', 'candle_ledger'],
  candle_shop_receipts: ['candle_shop_receipts'],
  connector_turns: ['keeper', 'keeper_turn', 'cost', keeperRosterSources.turns, 'connector_turns'],
  keeper_prompts: ['keeper-prompt', 'keeper_prompts'],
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
 * Legacy non-ATD wire events emitted directly by OCaml server broadcasters in `lib/`.
 *
 * Every key MUST exist in an active OCaml server emitter under `lib/` (excluding
 * `lib/masc_tui/`), enforced by `observer-topics.test.ts`.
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
  // lib/pending_confirm_invalidation_event.ml (broadcast in lib/server/server_pending_confirm_expiry.ml)
  operator_pending_confirm_invalidated: ['goal', 'goals', 'approval'],
  // lib/schedule_invalidation_event.ml (broadcast in lib/server/server_schedule_invalidation.ml)
  schedule_store_invalidated: ['schedules'],
  // lib/goal_projection_broadcast.ml
  goal_projection_changed: ['goal', 'goals', 'task', 'tasks'],
  // lib/server/server_bootstrap_loops.ml & lib/sse_event/sse_event.ml
  board_changed: ['board'],
  'notifications/board': ['board'],
  // lib/runtime_config_changed_event.ml (broadcast in lib/server/server_runtime_config_broadcast.ml)
  runtime_config_changed: ['runtime_config', 'settings', 'memory', 'world_memory', 'memory_sources'],
  // lib/lane_addon/lane_addon_ask_broadcast.ml
  lane_addon_asks_changed: ['lane_addon', 'lane_addon_asks'],
  // lib/lane_addon/lane_addon_exports_broadcast.ml
  lane_addon_exports_changed: ['lane_addon', 'lane_addon_workers'],
  // lib/skill_catalog_published_event.ml (broadcast in lib/server/server_skill_catalog_broadcast.ml)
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
 * Builds the full alias table by combining ATD notices derived from `TOPIC_READS`
 * and `DATASET_READS` with `ATD_EXTRA_CACHE_ALIASES` and `LEGACY_EVENT_ALIASES`.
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

  for (const table of [TOPIC_READS, DATASET_READS]) {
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

// Memoized lazily because `observer-notice.ts` imports `./observer` which imports
// this module: reading `TOPIC_READS`/`DATASET_READS` on first lookup avoids any
// ESM temporal-dead-zone hazard regardless of import order.
let cachedServerTopicAliases: Readonly<Record<string, readonly string[]>> | null = null

export function getServerTopicAliases(): Readonly<Record<string, readonly string[]>> {
  if (cachedServerTopicAliases === null) {
    cachedServerTopicAliases = buildServerTopicAliases()
  }
  return cachedServerTopicAliases
}

export function aliasesForObserverTopic(topic: string): readonly string[] | undefined {
  const table = getServerTopicAliases()
  return Object.hasOwn(table, topic) ? table[topic] : undefined
}
