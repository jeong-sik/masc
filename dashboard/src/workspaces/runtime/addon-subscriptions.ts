/**
 * Runtime → Add-ons: Keeper subscriptions to module outputs, as the server
 * keeps them (`Lane_addon_subscription`, `lane-subscriptions.toml`).
 *
 * A subscription names a Keeper, a run, an installation and one of its
 * outputs. The Keeper finds references to the unread observations of that
 * output in its next turn. A subscription does not wake the Keeper.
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
import { modulesOf, type Rack } from './addon-rack'

export const SUBSCRIPTIONS_PATH = '/api/v1/lane-addons/subscriptions'

export interface LaneSubscription {
  readonly keeperName: string
  readonly runId: string
  readonly installationId: string
  readonly outputId: string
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

function decodeSubscription(raw: unknown, context: string): LaneSubscription {
  const record = expectWireRecord(raw, context)
  return {
    keeperName: expectRequiredStringField(record, 'keeper_name', context),
    runId: expectRequiredStringField(record, 'run_id', context),
    installationId: expectRequiredStringField(record, 'installation_id', context),
    outputId: expectRequiredStringField(record, 'output_id', context),
  }
}

function expectFlag(record: Record<string, unknown>, field: string, context: string): boolean {
  const value = record[field]
  if (typeof value !== 'boolean') throw new Error(`${context}: ${field} 는 boolean 이어야 합니다 (${describeWireType(value)} 수신).`)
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
    throw new Error(`${context}: source_revision 은 문자열이나 null 이어야 합니다 (${describeWireType(revision)} 수신).`)
  }
  const readings = new Map<string, SubscriptionReading>()
  for (const [index, state] of expectRequiredArrayField<unknown>(record, 'reader_states', context).entries()) {
    const stateContext = `${context} reader_states[${index}]`
    const stateRecord = expectWireRecord(state, stateContext)
    readings.set(keyOf(decodeSubscription(stateRecord.subscription, `${stateContext}.subscription`)), decodeReading(stateRecord, stateContext))
  }
  return {
    sourceRevision: revision,
    entries: expectRequiredArrayField<unknown>(record, 'subscriptions', context).map((row, index) => {
      const subscription = decodeSubscription(row, `${context} subscriptions[${index}]`)
      return { subscription, reading: readings.get(keyOf(subscription)) ?? null }
    }),
  }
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
    })),
  }
}

/** A subscription as the rack draws it: from one output of a module to a Keeper. */
export interface SubscriptionPatch extends SubscriptionEntry {
  /** The module of the installation and run the subscription names; null when the rack has none. */
  readonly moduleId: string | null
}

/** Each subscription beside the module it reads. The run is part of the name: the same installation in another run is another reader. */
export function subscriptionPatches(rack: Rack, config: SubscriptionConfig): readonly SubscriptionPatch[] {
  const modules = modulesOf(rack)
  return config.entries.map((entry) => {
    const named = modules.filter((module) =>
      module.installationId === entry.subscription.installationId && module.runId === entry.subscription.runId)
    const module = named.find((candidate) => candidate.live) ?? named[0]
    return { ...entry, moduleId: module === undefined ? null : module.id }
  })
}

/** The Keepers that hold a subscription, in the order the configuration first names them. */
export function subscribedKeepers(patches: readonly SubscriptionPatch[]): readonly string[] {
  return [...new Set(patches.map((patch) => patch.subscription.keeperName))]
}

export type SubscriptionState = 'unread' | 'read' | 'unavailable' | 'unknown'

/** `unread`: the worker left observations the Keeper has not acknowledged. `unknown`: the server sent no reader state. */
export function subscriptionState(patch: SubscriptionPatch): SubscriptionState {
  if (patch.reading === null) return 'unknown'
  if (patch.reading.kind === 'unavailable') return 'unavailable'
  return patch.reading.newObservations ? 'unread' : 'read'
}
