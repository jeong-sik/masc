/**
 * Which server reads a notice on the observer stream says changed, and the one way a read follows them
 * (RFC a-notice-names-the-read-that-changed §3.3).
 *
 * The server announces a change by name and sends no rows. The tables below pair every name it can send
 * with the reads whose answer that change can alter, so a read cannot listen for a name the server does
 * not send. `observer-notice.test.ts` holds the names equal to the server's own lists in
 * `lib/sse_event/sse_event.atd`.
 */

import { subscribeObserverFrames, subscribeObserverReconnect } from './observer'

/** A server read that is sent again when a notice names it. */
export type ServerRead =
  | 'patchbay'
  | 'host_disk'
  | 'tool_approvals'
  | 'keeper_asks'
  | 'gate_queue'
  | 'goals'
  | 'verification_requests'

type ReadsByName = Readonly<Record<string, readonly ServerRead[]>>

/** `dashboard_observation_topic`: what a commit on the server changed for its readers. */
export const TOPIC_READS: ReadsByName = {
  logs: [],
  health: [],
  runtime_probe: [],
  attribution: [],
  keeper_composite: [],
  keeper_runtime_trace: [],
  keeper_sandbox: [],
  keeper_turns: [],
  keeper_memory_health: [],
  // Sent with every rebuilt Shell; the disk reading is a field of the Shell.
  runtime_resolved: ['host_disk'],
  model_metrics: [],
  runtime_observables: [],
  scheduled_automation: [],
  tools: [],
  tool_metrics: [],
  skills: [],
  async_requests: [],
  skill_usage: [],
  skill_activations: [],
  telemetry: [],
  published_artifacts: [],
  artifact_checks: [],
  artifact_draft: [],
  verification_requests: ['verification_requests', 'goals'],
  verification_rocq: [],
  activity: [],
  ide_presence: [],
  ide_events: [],
  // One name for the tool-approval waits, the Channel Gate queue and more. The RFC's L2 splits it.
  gate: ['tool_approvals', 'gate_queue'],
  gate_tool_events: [],
  chat_operation: [],
  discord_reply: [],
  connector_inputs: [],
  host_disk: [],
}

/** `workspace_dataset_named`: a dataset was written. */
export const DATASET_READS: ReadsByName = {
  repositories: [],
  candle_ledger: [],
  candle_shop_receipts: [],
  backlog: ['goals'],
  verification_requests: ['verification_requests', 'goals'],
  keeper_metrics: [],
  harness_verdicts: [],
  goals: ['goals'],
  runtime_config: [],
  keeper_oauth_attempts: [],
  clients: [],
  account_emails: [],
  provider_usage: [],
  provider_standing: [],
  runtime_alerts: [],
  keeper_costs: [],
  runtime_probe: [],
  runtime_metrics: [],
  lanes: [],
  machine_live: [],
  memory_health: [],
  world_memory: [],
  play_seats: [],
  play_room: [],
  lane_addons: [],
  browser_observation: [],
  patchbay: ['patchbay'],
}

/** Keeper events whose change has no name of its own above yet. The RFC's L2 gives the questions one. */
const EVENT_READS: ReadsByName = {
  keeper_asks_changed: ['keeper_asks'],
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
): () => void {
  const unsubscribeFrames = subscribeObserverFrames((frame) => {
    const notice = readNotice(frame.data)
    const due = notice.kind === 'unknown_name' ? reads : reads.filter((read) => notice.reads.includes(read))
    if (due.length > 0) reread(due, 'changed')
  })
  const unsubscribeReconnect = subscribeObserverReconnect(() => reread(reads, 'maybe_behind'))
  return () => {
    unsubscribeFrames()
    unsubscribeReconnect()
  }
}
