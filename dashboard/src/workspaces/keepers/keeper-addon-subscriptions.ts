/**
 * Which Add-ons each Keeper subscribes to (`Query.keeperAddonSubscriptions`).
 *
 * A subscription lets a Keeper's turn find what an Add-on's worker observed, and may wake the Keeper for
 * it. The Add-ons tab lists the subscriptions by module for an admin; its read also asks every producer
 * and takes the lock a Keeper's turn reads its subscriptions under. The roster and the header only mark
 * the Keeper, so this reads the saved subscriptions and nothing else, grouped by Keeper and then by
 * Add-on.
 *
 * The server announces nothing when subscriptions are saved, and no timer reads them again. The read is
 * taken when the workspace opens (one younger than its TTL answers without asking) and after the Add-ons
 * tab saves, which marks this read stale. A save made elsewhere, by a Keeper's own tool or in another
 * browser, shows the next time the workspace opens past the TTL. A refresh that fails for a reason that
 * may pass keeps the marks of the last read; the roster says the refresh failed and offers to read again.
 *
 * A mark is named, drawn and judged from the Add-on list every Add-on view shares
 * (`GET /api/v1/lane-addons`). That list is asked for when there is a subscription to draw, and is not
 * followed here: the marks show it as it was last read by any view. Until it answers, and for an Add-on
 * it does not hold, the mark shows the installation id and the glyph of the Add-ons without a category,
 * and says its state is not known.
 */

import { useEffect } from 'react'
import { graphql } from 'relay-runtime'
import type {
  KeeperAddonSubscriptionsQuery,
  KeeperAddonSubscriptionsQuery$data,
} from '../../__generated__/KeeperAddonSubscriptionsQuery.graphql'
import { authSession, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import { observedAbsent, resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { ok } from '../../lib/result'
import {
  LANE_ADDON_UNCATEGORIZED,
  laneAddonMenuEntries,
  type LaneAddonCategoryOrNone,
  type LaneAddonMenuEntry,
} from '../../shell/lane-addon-menu'
import { readLaneAddons } from '../runtime/addon-address'
import { configurationOf, decodeVisibility, type RackVisibility } from '../runtime/addon-rack'
import { keeperMayRead } from '../runtime/addon-subscriptions'
import { KEEPER_ADDON_SUBSCRIPTIONS_KEY, LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from '../runtime/types'

const keeperAddonSubscriptionsQuery = graphql`
  query KeeperAddonSubscriptionsQuery {
    keeperAddonSubscriptions {
      keeperName
      installationId
      runId
      outputId
      wake
    }
  }
`

const SIGNED_OUT = 'signed_out'

/** How long a read answers a workspace that opens again without asking the server. */
const SUBSCRIPTIONS_TTL_MS = 60_000

/**
 * One Add-on a Keeper subscribes to in one run, with what it reads there. The run is part of what a
 * subscription names: the server looks for the Add-on's worker in that run only.
 */
export interface KeeperAddonSubscription {
  readonly installationId: string
  readonly runId: string
  /** The outputs the Keeper reads, each once, in the order the subscriptions are saved. */
  readonly outputs: readonly string[]
  /** Whether a new observation on any of them wakes the Keeper. */
  readonly wakes: boolean
}

/** By Keeper name, in the order the subscriptions are saved. A Keeper that subscribes to nothing has no entry. */
export type KeeperAddonSubscriptions = ReadonlyMap<string, readonly KeeperAddonSubscription[]>

type Payload = KeeperAddonSubscriptionsQuery$data['keeperAddonSubscriptions']

/** One entry per Keeper, Add-on and run: the saved rows name one output each. */
export function groupKeeperAddonSubscriptions(rows: Payload): KeeperAddonSubscriptions {
  const byKeeper = new Map<string, { installationId: string; runId: string; outputs: string[]; wakes: boolean }[]>()
  for (const row of rows) {
    const addons = byKeeper.get(row.keeperName) ?? []
    byKeeper.set(row.keeperName, addons)
    const addon = addons.find((known) => known.installationId === row.installationId && known.runId === row.runId)
    if (addon === undefined) {
      addons.push({ installationId: row.installationId, runId: row.runId, outputs: [row.outputId], wakes: row.wake })
    } else {
      addon.outputs.push(row.outputId)
      addon.wakes = addon.wakes || row.wake
    }
  }
  return byKeeper
}

/**
 * Reads the saved subscriptions. A read inside its TTL sends no request unless a save marked it stale;
 * `manual` asks the server whatever the last read says.
 */
export function loadKeeperAddonSubscriptions(reason: FetchReason): Promise<Observed<KeeperAddonSubscriptions>> {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(observedAbsent(SIGNED_OUT))
  return resourceCache.fetch<KeeperAddonSubscriptions>(
    KEEPER_ADDON_SUBSCRIPTIONS_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<KeeperAddonSubscriptionsQuery>(keeperAddonSubscriptionsQuery, {}, { signal })
      return res.ok ? ok(groupKeeperAddonSubscriptions(res.value.keeperAddonSubscriptions)) : res
    },
    { ttlMs: SUBSCRIPTIONS_TTL_MS, reason },
  )
}

/**
 * The last read, for a component to draw from. A refresh that failed for a reason that may pass leaves
 * the last value, stale, with the failure as `refreshError`. A session that is not a member sees none.
 */
export function readKeeperAddonSubscriptions(): Observed<KeeperAddonSubscriptions> {
  if (!canAccessMemberWorkspace(authSession.value)) return observedAbsent(SIGNED_OUT)
  return resourceCache.observeKeepingLastValue<KeeperAddonSubscriptions>(KEEPER_ADDON_SUBSCRIPTIONS_KEY).value
}

/** The failure of the last read, when it failed or when its refresh failed and the last value is kept. */
export function addonSubscriptionsFailure(read: Observed<KeeperAddonSubscriptions>): ApiError | null {
  if (read.kind === 'failed') return read.error
  return read.kind === 'value' ? read.refreshError ?? null : null
}

/**
 * Keeps the marks read while a workspace that draws them is open: when it opens, and each time a save
 * marks the read stale. With a subscription to draw it also asks for the Add-on list, once: the marks
 * take their names from it, and it is not followed here.
 *
 * A read that failed is not read again by itself: a value kept through a failed refresh is stale too,
 * and following it would ask a failing server without end. The roster offers a manual read.
 */
export function useKeeperAddonSubscriptions(enabled: boolean): void {
  const epoch = sessionEpoch.value
  const read = readKeeperAddonSubscriptions()
  const staleRead = read.kind === 'value' && read.stale && read.refreshError === undefined ? read : null
  const subscribed = read.kind === 'value' && read.data.size > 0
  useEffect(() => {
    if (!enabled) return
    void loadKeeperAddonSubscriptions('mount')
  }, [enabled, epoch])
  useEffect(() => {
    if (!enabled || staleRead === null) return
    void loadKeeperAddonSubscriptions('mount')
  }, [enabled, staleRead])
  useEffect(() => {
    if (!enabled || !subscribed) return
    void readLaneAddons('mount')
  }, [enabled, subscribed, epoch])
}

/**
 * Whether the Keeper finds the Add-on's observations through the subscription, judged from the Add-on
 * list as the server finds a subscription's producer (`Lane_addon_subscription.producer`): among the
 * worker records of the installation, in the run the subscription names, that the Keeper may read and
 * that are attached, observing or failed, exactly one is the producer.
 *
 * - `on`: that one worker is attached or observing.
 * - `failed`: that one worker failed. What it left is still found; nothing new arrives.
 * - `ambiguous`: several such workers. The server serves none of them.
 * - `keeper_cannot_read`: a worker runs in the run, and its read visibility leaves the Keeper out.
 * - `other_run`: the Add-on's worker runs in another run than the subscription names.
 * - `off`: no worker, and the declaration is switched off.
 * - `detached`: no worker, and the declaration is switched on.
 * - `unknown`: the list is not read, does not hold the Add-on, or names a worker it does not show this
 *   session. Nothing is said of the subscription.
 */
export type KeeperAddonMarkState =
  | 'on'
  | 'failed'
  | 'ambiguous'
  | 'keeper_cannot_read'
  | 'other_run'
  | 'off'
  | 'detached'
  | 'unknown'

/** One Add-on a Keeper subscribes to in one run, as a mark draws it. */
export interface KeeperAddonMark extends KeeperAddonSubscription {
  /** The Add-on's title, or its installation id while the Add-on list does not name it. */
  readonly title: string
  readonly category: LaneAddonCategoryOrNone
  readonly state: KeeperAddonMarkState
}

/** A worker record a producer is looked for among: one that is attached, observing or failed. */
interface AddonWorker {
  readonly runId: string
  readonly failed: boolean
  /** null when the record's read visibility does not decode, so who reads it is not known. */
  readonly visibility: RackVisibility | null
}

/** What the shared Add-on list holds, as the marks read it. */
export interface LaneAddonDirectory {
  /** The declarations the list names, by installation id. */
  readonly declarations: ReadonlyMap<string, LaneAddonMenuEntry>
  /** The worker records a producer is looked for among, by the installation they were started from. */
  readonly workers: ReadonlyMap<string, readonly AddonWorker[]>
  /** The instance id of every worker record the list shows this session. */
  readonly listedInstances: ReadonlySet<string>
}

/** The phases the server counts a worker record in when it looks for a producer. */
const PRODUCER_PHASES: ReadonlySet<string> = new Set(['attached', 'observing', 'failed'])

/** The shared Add-on list as the marks read it. Empty while that list holds no value. */
export function readLaneAddonDirectory(): LaneAddonDirectory {
  const observed = resourceCache.observeKeepingLastValue<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const payload = observed.kind === 'value' ? observed.data : null
  const workers = new Map<string, AddonWorker[]>()
  for (const instance of payload?.instances ?? []) {
    const installationId = configurationOf(instance)?.id
    if (installationId === undefined || !PRODUCER_PHASES.has(instance.phase.kind)) continue
    const known = workers.get(installationId) ?? []
    known.push({
      runId: instance.run_id,
      failed: instance.phase.kind === 'failed',
      visibility: decodeVisibility(instance.visibility),
    })
    workers.set(installationId, known)
  }
  return {
    declarations: new Map(
      (payload === null ? [] : laneAddonMenuEntries(payload.configuration)).map((entry) => [entry.installationId, entry]),
    ),
    workers,
    listedInstances: new Set((payload?.instances ?? []).map((instance) => instance.instance_id)),
  }
}

function markStateOf(
  directory: LaneAddonDirectory,
  keeperName: string,
  subscription: KeeperAddonSubscription,
): KeeperAddonMarkState {
  const workers = directory.workers.get(subscription.installationId) ?? []
  const inRun = workers.filter((worker) => worker.runId === subscription.runId)
  const readers = inRun.map((worker) => (worker.visibility === null ? null : keeperMayRead(worker.visibility, keeperName)))
  // A worker whose readers are not known may or may not be the producer.
  if (readers.includes(null)) return 'unknown'
  const [producer, ...others] = inRun.filter((_, index) => readers[index] === true)
  if (producer !== undefined) {
    if (others.length > 0) return 'ambiguous'
    return producer.failed ? 'failed' : 'on'
  }
  const declaration = directory.declarations.get(subscription.installationId)
  if (declaration === undefined) return 'unknown'
  // The declaration names a running worker and the list does not show its record to this session.
  if (declaration.instanceId !== null && !directory.listedInstances.has(declaration.instanceId)) return 'unknown'
  if (inRun.length > 0) return 'keeper_cannot_read'
  if (workers.length > 0) return 'other_run'
  return declaration.enabled ? 'detached' : 'off'
}

const NO_MARKS: readonly KeeperAddonMark[] = []

/**
 * The marks of the Add-ons a Keeper subscribes to in the last read. None while the first read is out,
 * after a read failed with no earlier value to keep, or when the Keeper subscribes to nothing.
 */
export function addonMarksOf(
  read: Observed<KeeperAddonSubscriptions>,
  keeperName: string,
  directory: LaneAddonDirectory,
): readonly KeeperAddonMark[] {
  if (read.kind !== 'value') return NO_MARKS
  const subscriptions = read.data.get(keeperName)
  if (subscriptions === undefined) return NO_MARKS
  return subscriptions.map((subscription) => {
    const declaration = directory.declarations.get(subscription.installationId)
    return {
      ...subscription,
      title: declaration?.title ?? subscription.installationId,
      category: declaration?.uiCategory ?? LANE_ADDON_UNCATEGORIZED,
      state: markStateOf(directory, keeperName, subscription),
    }
  })
}
