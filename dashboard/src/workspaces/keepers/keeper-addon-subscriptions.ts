/**
 * Which Add-ons each Keeper has a saved subscription to (`Query.keeperAddonSubscriptions`).
 *
 * A mark states what is saved: the Keeper, the Add-on, the outputs the subscription names, and whether
 * it asks for a wake. It does not say whether the Keeper's turn finds the Add-on's observations. The
 * server decides that with the Keeper's own authority, over the worker records, the outputs of the
 * worker's package and the Keeper's cursors, and no read made here states the answer: the saved
 * subscriptions are intent, and the Add-on list is filtered and judged for the session that asked for
 * it. So a mark takes from that list only what its declaration states: the title, the category, and
 * whether the Add-on is switched off.
 *
 * The server announces nothing when subscriptions are saved, and no timer reads them again. The read is
 * taken when the workspace opens (one younger than its TTL answers without asking) and after the Add-ons
 * tab saves, which marks this read stale. A save made elsewhere, by a Keeper's own tool or in another
 * browser, shows the next time the workspace opens past the TTL. A refresh that fails for a reason that
 * may pass keeps the marks of the last read; the roster says the refresh failed and offers to read again.
 *
 * The Add-on list is the one every Add-on view shares (`GET /api/v1/lane-addons`). It is asked for when
 * there is a subscription to draw, and is not followed here: the marks show it as it was last read by
 * any view. For an Add-on that list does not name, the mark shows the installation id and the glyph of
 * the Add-ons without a category, and says nothing more: the list may hold no value yet, the server may
 * not have read the declaration folder or may have read part of it, or this session may not be shown the
 * declaration. None of those says the Add-on is gone.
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

/** One output a saved subscription names, in one run of the Add-on. */
export interface KeeperAddonOutput {
  readonly runId: string
  readonly outputId: string
  /** The saved wake flag: the subscription asks for a wake when this output holds what the Keeper has not read. */
  readonly wake: boolean
}

/** One Add-on a Keeper has saved subscriptions to, with the outputs they name in the order they are saved. */
export interface KeeperAddonSubscription {
  readonly installationId: string
  readonly outputs: readonly KeeperAddonOutput[]
}

/** By Keeper name, in the order the subscriptions are saved. A Keeper that subscribes to nothing has no entry. */
export type KeeperAddonSubscriptions = ReadonlyMap<string, readonly KeeperAddonSubscription[]>

type Payload = KeeperAddonSubscriptionsQuery$data['keeperAddonSubscriptions']

/** One entry per Keeper and Add-on. The saved rows name one run and one output each, and no row twice. */
export function groupKeeperAddonSubscriptions(rows: Payload): KeeperAddonSubscriptions {
  const byKeeper = new Map<string, { installationId: string; outputs: KeeperAddonOutput[] }[]>()
  for (const row of rows) {
    const addons = byKeeper.get(row.keeperName) ?? []
    byKeeper.set(row.keeperName, addons)
    const output = { runId: row.runId, outputId: row.outputId, wake: row.wake }
    const addon = addons.find((known) => known.installationId === row.installationId)
    if (addon === undefined) addons.push({ installationId: row.installationId, outputs: [output] })
    else addon.outputs.push(output)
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
 * What the Add-on list, as last read, states of the declaration a subscription names.
 *
 * - `enabled`, `disabled`: the declaration's switch. A switched-off Add-on may still have left
 *   observations a Keeper reads, so `disabled` is not "the Keeper finds nothing".
 * - `unknown`: that list names no declaration of the id, for any of the reasons this file's header gives.
 */
export type KeeperAddonDeclaration = 'enabled' | 'disabled' | 'unknown'

/** One Add-on a Keeper has saved subscriptions to, as a mark draws it. */
export interface KeeperAddonMark extends KeeperAddonSubscription {
  /** The Add-on's title, or its installation id while the Add-on list does not name it. */
  readonly title: string
  readonly category: LaneAddonCategoryOrNone
  readonly declaration: KeeperAddonDeclaration
}

/** The declarations the shared Add-on list names, by installation id. Empty while that list holds no value. */
export type LaneAddonDeclarations = ReadonlyMap<string, LaneAddonMenuEntry>

const NO_DECLARATIONS: LaneAddonDeclarations = new Map()

export function readLaneAddonDeclarations(): LaneAddonDeclarations {
  const observed = resourceCache.observeKeepingLastValue<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  if (observed.kind !== 'value') return NO_DECLARATIONS
  return new Map(laneAddonMenuEntries(observed.data.configuration).map((entry) => [entry.installationId, entry]))
}

function declarationOf(entry: LaneAddonMenuEntry | undefined): KeeperAddonDeclaration {
  if (entry === undefined) return 'unknown'
  return entry.enabled ? 'enabled' : 'disabled'
}

const NO_MARKS: readonly KeeperAddonMark[] = []

/**
 * The marks of the Add-ons a Keeper has saved subscriptions to in the last read. None while the first
 * read is out, after a read failed with no earlier value to keep, or when the Keeper subscribes to nothing.
 */
export function addonMarksOf(
  read: Observed<KeeperAddonSubscriptions>,
  keeperName: string,
  declarations: LaneAddonDeclarations,
): readonly KeeperAddonMark[] {
  if (read.kind !== 'value') return NO_MARKS
  const subscriptions = read.data.get(keeperName)
  if (subscriptions === undefined) return NO_MARKS
  return subscriptions.map((subscription) => {
    const entry = declarations.get(subscription.installationId)
    return {
      ...subscription,
      title: entry === undefined ? subscription.installationId : entry.title,
      category: entry === undefined ? LANE_ADDON_UNCATEGORIZED : entry.uiCategory,
      declaration: declarationOf(entry),
    }
  })
}
