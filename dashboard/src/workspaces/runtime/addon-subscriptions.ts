/**
 * Lanes → Add-ons: Keeper subscriptions to module outputs, as the server
 * keeps them (`Lane_addon_subscription`, `lane-subscriptions.toml`).
 *
 * A subscription names a Keeper, a run, an installation, one of its outputs,
 * and an optional `wake` flag (default `false`). When `wake` is `true`, unread
 * observations enqueue an idempotent one-shot Keeper wake; when `false`, the
 * Keeper only finds references to unread observations in its next turn.
 *
 * The server answers `operation = inspect` on the same POST route as a save,
 * so reading the configuration is a POST too.
 */

import {
  describeWireType,
  expectRequiredArrayField,
  expectRequiredNumberField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'
import { modulesOf, type Rack, type RackVisibility } from './addon-rack'

export const SUBSCRIPTIONS_PATH = '/api/v1/lane-addons/subscriptions'

export interface LaneSubscription {
  readonly keeperName: string
  readonly runId: string
  readonly installationId: string
  readonly outputId: string
  readonly wake: boolean
}

/** What the server says of the reader of one subscription. */
export type SubscriptionReading =
  | {
      readonly kind: 'reading'
      /** The worker whose observations are counted; a new worker starts its own sequence. */
      readonly instanceId: string
      /** The last observation the Keeper acknowledged, and the last one the worker left. */
      readonly afterSequence: number
      readonly latestSequence: number
      readonly newObservations: boolean
      /** The worker was replaced since the Keeper last acknowledged one. */
      readonly replaced: boolean
    }
  | { readonly kind: 'unavailable'; readonly reason: string }

export interface SubscriptionEntry {
  readonly subscription: LaneSubscription
  /** null when the server sent no reader state for the subscription. */
  readonly reading: SubscriptionReading | null
}

export interface SubscriptionConfig {
  /** Revision of the configuration file, which a save names; null when there is no file. */
  readonly sourceRevision: string | null
  readonly entries: readonly SubscriptionEntry[]
}

function decodeOptionalFlag(record: Record<string, unknown>, field: string, context: string): boolean {
  const value = record[field]
  if (value === undefined) return false
  if (typeof value !== 'boolean') throw new Error(`${context}: ${field}은(는) boolean이어야 합니다 (${describeWireType(value)} 수신).`)
  return value
}

function decodeSubscription(raw: unknown, context: string): LaneSubscription {
  const record = expectWireRecord(raw, context)
  return {
    keeperName: expectRequiredStringField(record, 'keeper_name', context),
    runId: expectRequiredStringField(record, 'run_id', context),
    installationId: expectRequiredStringField(record, 'installation_id', context),
    outputId: expectRequiredStringField(record, 'output_id', context),
    wake: decodeOptionalFlag(record, 'wake', context),
  }
}

function expectFlag(record: Record<string, unknown>, field: string, context: string): boolean {
  const value = record[field]
  if (typeof value !== 'boolean') throw new Error(`${context}: ${field}은(는) boolean이어야 합니다 (${describeWireType(value)} 수신).`)
  return value
}

function decodeReading(record: Record<string, unknown>, context: string): SubscriptionReading {
  if (typeof record.unavailable === 'string') return { kind: 'unavailable', reason: record.unavailable }
  return {
    kind: 'reading',
    instanceId: expectRequiredStringField(record, 'instance_id', context),
    afterSequence: expectRequiredNumberField(record, 'after_sequence', context),
    latestSequence: expectRequiredNumberField(record, 'latest_sequence', context),
    newObservations: expectFlag(record, 'new_observations', context),
    replaced: expectFlag(record, 'replaced', context),
  }
}

const keyOf = (subscription: LaneSubscription): string =>
  JSON.stringify([subscription.keeperName, subscription.runId, subscription.installationId, subscription.outputId])

export function decodeSubscriptionConfig(raw: unknown): SubscriptionConfig {
  const context = `POST ${SUBSCRIPTIONS_PATH} inspect`
  const record = expectWireRecord(raw, context)
  const revision = record.source_revision
  if (revision !== null && typeof revision !== 'string') {
    throw new Error(`${context}: source_revision은 문자열이나 null이어야 합니다 (${describeWireType(revision)} 수신).`)
  }
  const readings = new Map<string, SubscriptionReading>()
  for (const [index, state] of expectRequiredArrayField(record, 'reader_states', context).entries()) {
    const stateContext = `${context} reader_states[${index}]`
    const stateRecord = expectWireRecord(state, stateContext)
    readings.set(keyOf(decodeSubscription(stateRecord.subscription, `${stateContext}.subscription`)), decodeReading(stateRecord, stateContext))
  }
  return {
    sourceRevision: revision,
    entries: expectRequiredArrayField(record, 'subscriptions', context).map((row, index) => {
      const subscription = decodeSubscription(row, `${context} subscriptions[${index}]`)
      return { subscription, reading: readings.get(keyOf(subscription)) ?? null }
    }),
  }
}

/** A published file can be visible before its directory is durably synced. */
export function decodeSubscriptionWrite(raw: unknown): { durability: 'durable' | 'unconfirmed'; revision: string } {
  const context = `POST ${SUBSCRIPTIONS_PATH} save`
  const record = expectWireRecord(raw, context)
  const write = expectWireRecord(record.write, `${context} write`)
  if (write.published !== true || (write.durability !== 'durable' && write.durability !== 'unconfirmed')) {
    throw new Error('구독 저장 결과를 확인할 수 없습니다.')
  }
  return { durability: write.durability, revision: expectRequiredStringField(record, 'source_revision', context) }
}

/**
 * The configuration with one more subscription, as the list a save sends; null when it is there already (the
 * server refuses a duplicate).
 */
export function withSubscription(config: SubscriptionConfig, added: LaneSubscription): readonly LaneSubscription[] | null {
  const held = config.entries.map((entry) => entry.subscription)
  return held.some((subscription) => keyOf(subscription) === keyOf(added)) ? null : [...held, added]
}

export function withoutSubscription(config: SubscriptionConfig, removed: LaneSubscription): readonly LaneSubscription[] {
  return config.entries.map((entry) => entry.subscription).filter((subscription) => keyOf(subscription) !== keyOf(removed))
}

export function subscriptionAtDestination(
  entries: readonly SubscriptionEntry[], moved: LaneSubscription, runId: string,
): LaneSubscription | undefined {
  const destination = keyOf({ ...moved, runId })
  return entries.find(entry => keyOf(entry.subscription) === destination)?.subscription
}

/** The destination owns both its saved reading position and its wake setting, in either file order. */
export function withSubscriptionMoved(config: SubscriptionConfig, moved: LaneSubscription, runId: string): readonly LaneSubscription[] {
  if (runId !== moved.runId && subscriptionAtDestination(config.entries, moved, runId)) {
    return withoutSubscription(config, moved)
  }
  const from = keyOf(moved)
  return config.entries.map(({ subscription }) => keyOf(subscription) === from ? { ...subscription, runId } : subscription)
}

export function withSubscriptionWake(
  config: SubscriptionConfig,
  target: LaneSubscription,
  wake: boolean,
): readonly LaneSubscription[] {
  const targetKey = keyOf(target)
  return config.entries.map((entry) =>
    keyOf(entry.subscription) === targetKey ? { ...entry.subscription, wake } : entry.subscription,
  )
}

/**
 * The body of a save. A save replaces the whole configuration and names the revision it was read at, so a
 * configuration that changed in between is not written over; a configuration without a file has no revision to name.
 */
export function saveRequest(config: SubscriptionConfig, subscriptions: readonly LaneSubscription[]): Record<string, unknown> {
  return {
    operation: 'save',
    ...(config.sourceRevision === null ? {} : { expected_source_revision: config.sourceRevision }),
    subscriptions: subscriptions.map((subscription) => ({
      keeper_name: subscription.keeperName,
      run_id: subscription.runId,
      installation_id: subscription.installationId,
      output_id: subscription.outputId,
      wake: subscription.wake,
    })),
  }
}

/** A subscription as the rack draws it: from one output of a module to a Keeper. */
export interface SubscriptionLink extends SubscriptionEntry {
  readonly liveInstanceId: string | null
  /** The cached reading belongs to another worker. */
  readonly workerChanged: boolean
  /**
   * The module the subscription names: the one of its installation and run, or the one of its installation whose
   * run no worker record states. null when the rack has neither.
   */
  readonly moduleId: string | null
  /** The module has no worker record, so the rack cannot say whether the subscription names its run. */
  readonly runUnknown: boolean
  /**
   * Whether the subscribing Keeper may read the module. The reading the server sends was made with the operator's
   * access; the Keeper's own turn reads with the Keeper's. null when the module's read visibility is not known.
   */
  readonly keeperMayRead: boolean | null
}

/** Mirrors `Lane_addon_visibility.can_read` for a Keeper: everyone reads a shared worker, and a Keeper-only one its Keeper. */
function keeperMayRead(visibility: RackVisibility, keeperName: string): boolean {
  switch (visibility.kind) {
    case 'shared':
      return true
    case 'keeper':
      return visibility.keeper === keeperName
    case 'operator':
      return false
  }
}

/** Each subscription beside the module it reads. The run is part of the name: the same installation in another run is another reader. */
export function linkSubscriptions(rack: Rack, config: SubscriptionConfig): readonly SubscriptionLink[] {
  const modules = modulesOf(rack)
  return config.entries.map((entry) => {
    const installed = modules.filter((module) => module.installationId === entry.subscription.installationId)
    const inRun = installed.filter((module) => module.runId === entry.subscription.runId)
    const module = inRun.find((candidate) => candidate.live) ?? inRun[0] ?? installed.find((candidate) => candidate.runId === null)
    if (module === undefined) return {
      ...entry, moduleId: null, runUnknown: false, keeperMayRead: null, liveInstanceId: null, workerChanged: false,
    }
    const visibility = module.wiring !== null && module.wiring.ok ? module.wiring.value.visibility : null
    const differentWorker = entry.reading?.kind === 'reading' && entry.reading.instanceId !== module.instance?.instance_id
    return {
      ...entry,
      reading: differentWorker ? null : entry.reading,
      liveInstanceId: module.live ? module.instance?.instance_id ?? null : null,
      workerChanged: differentWorker && module.live,
      moduleId: module.id,
      runUnknown: module.runId === null,
      keeperMayRead: visibility === null ? null : keeperMayRead(visibility, entry.subscription.keeperName),
    }
  })
}

/** The Keepers that hold a subscription, in the order the configuration first names them. */
export function subscribedKeepers(links: readonly SubscriptionLink[]): readonly string[] {
  return [...new Set(links.map((link) => link.subscription.keeperName))]
}

export type SubscriptionState = 'unread' | 'read' | 'unavailable' | 'keeper_cannot_read' | 'unknown'

/**
 * `unread`: the worker left observations the Keeper has not acknowledged. `keeper_cannot_read`: the operator reads
 * the module and the subscribing Keeper may not, so its turn finds the subscription unavailable. `unknown`: the
 * server sent no reader state for this worker.
 */
export function subscriptionState(link: SubscriptionLink): SubscriptionState {
  if (link.reading !== null && link.reading.kind === 'unavailable') return 'unavailable'
  if (link.keeperMayRead === false) return 'keeper_cannot_read'
  if (link.reading === null) return 'unknown'
  return link.reading.newObservations ? 'unread' : 'read'
}

/** Whether the Keeper finds references to new observations through the subscription in its next turn. */
export function reachesKeeper(link: SubscriptionLink): boolean {
  const state = subscriptionState(link)
  return state === 'unread' || state === 'read'
}
