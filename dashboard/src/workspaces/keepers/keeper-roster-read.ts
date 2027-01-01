/** The Keeper roster: the listing and the running turns, joined when both came from one server instance. */

import { computed } from '@preact/signals-react'
import type { KeeperRosterRelayQuery } from '../../__generated__/KeeperRosterRelayQuery.graphql'
import type { KeeperTurnsRelayQuery } from '../../__generated__/KeeperTurnsRelayQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { keeperOwnershipKey } from './keeper-access'
import {
  type KeeperRosterPageSlice,
  listingScopeChanged,
  readKeeperRosterPages,
  sameKeeperListingScope,
} from './keeper-roster-pages'
import { err, ok, type Result } from '../../lib/result'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { keeperRosterSources } from '../../core/observer'
import { type FetchReason, type Observed, observedLoading, resourceCache } from '../../core/resource-cache'
import type { KeeperRosterItem } from './types'
import type { SavedKeeperGroup } from './keeper-group-moves'
import { keeperRosterRelayQuery, mapRelayKeeperRosterPage } from './keeper-roster-relay'
import {
  keeperTurnsRelayQuery,
  type KeeperTurns,
  mapRelayKeeperTurnsSnapshot,
  type TurnListItem,
} from './keeper-turns-relay'

export type KeeperRosterSource = keyof typeof keeperRosterSources

export interface KeeperListing {
  readonly rows: readonly KeeperRosterItem[]
  readonly total?: number
  readonly truncated?: boolean
  readonly rosterRevision?: string
  readonly observerInstance: string | null
  readonly hasCandleProjection: boolean
  readonly readOrder: number
}

let keeperReadOrder = 0

function displacedKeeperSource(listing?: Observed<KeeperListing>, turns?: Observed<KeeperTurns>) {
  if (listing?.kind !== 'value' || turns?.kind !== 'value') return null
  const listed = listing.data
  const active = turns.data
  if (!listed.observerInstance || !active.observerInstance || listed.observerInstance === active.observerInstance) return null
  return listed.readOrder < active.readOrder
    ? { source: 'listing' as const, expected: active.observerInstance, previous: listed.observerInstance, readOrder: active.readOrder }
    : { source: 'turns' as const, expected: listed.observerInstance, readOrder: listed.readOrder }
}

function withinKeeperInstance<T extends { readonly observerInstance: string | null }>(
  result: Result<T, ApiError>, expected?: string,
): Result<T, ApiError> {
  if (expected === undefined || !result.ok || result.value.observerInstance === expected) return result
  return err({ kind: 'conflict_cas', status: null, code: 'keeper_observer_changed',
    message: 'Keeper 목록과 턴을 조회한 작업 공간이 달라졌습니다.', retryable: false })
}

function loadKeeperTurns(reason: FetchReason, expected?: string) {
  return resourceCache.fetch<KeeperTurns>(
    keeperRosterSources.turns,
    async (signal) => {
      const readOrder = ++keeperReadOrder
      const res = await fetchRelaySnapshot<KeeperTurnsRelayQuery>(
        keeperTurnsRelayQuery,
        {},
        { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, keeperTurnPreparation: 'addonStartWait' },
      )
      const result = res.ok
        ? mapRelayKeeperTurnsSnapshot(res.value.keeperTurns, readOrder)
        : res
      return withinKeeperInstance(result, expected)
    },
    { ttlMs: 10_000, topics: [keeperRosterSources.turns], reason },
  )
}

const visibleKeeperListing = computed(() => {
  const listing = resourceCache.observe<KeeperListing>(keeperRosterSources.listing).value
  const turns = resourceCache.observe<KeeperTurns>(keeperRosterSources.turns).value
  return displacedKeeperSource(listing, turns)?.source === 'listing' ? observedLoading<KeeperListing>() : listing
})

const listingInstance = computed(() => {
  const listing = visibleKeeperListing.value
  return listing.kind === 'value' ? listing.data.observerInstance : undefined
})

const listingTurns = computed<Observed<ReadonlyMap<string, TurnListItem>>>(() => {
  const turns = resourceCache.observe<KeeperTurns>(keeperRosterSources.turns).value
  if (turns.kind !== 'value') return turns
  return turns.data.observerInstance === listingInstance.value
    ? { ...turns, data: turns.data.rows } : observedLoading()
})

export function readKeeperRosterSources() {
  return {
    roster: visibleKeeperListing.value,
    turns: listingTurns.value,
  }
}

export type KeeperRosterRead = 'settled' | 'scope_changed'

/** Apply only the membership the server acknowledged. A failed re-read can retain
 * this row. A newer listing, including revocation or a different scope, wins. */
export function acceptSavedKeeperGroup(epoch: number, before: KeeperListing, saved: SavedKeeperGroup): void {
  const key = keeperRosterSources.listing
  const current = resourceCache.peek<KeeperListing>(key)
  if (!isEpochCurrent(epoch) || current?.kind !== 'value' || !sameKeeperListingScope(before, current.data)) return
  const prior = before.rows.find(row => row.name === saved.keeperName)
  const row = current.data.rows.find(item => item.name === saved.keeperName)
  if (!row || !prior || row.group !== prior.group || keeperOwnershipKey(row.ownership) !== keeperOwnershipKey(prior.ownership)) return
  const rows = current.data.rows.map(item => item === row ? { ...item, group: saved.groupId } : item)
  // The page revision belongs to the names and their owners. This one-field
  // update does not change either or make the rest of the listing fresh.
  resourceCache.invalidateKey(key)
  resourceCache.acceptFrame<KeeperListing>(key, epoch, { ...current.data, rows })
}

function preserveRowOwnership(
  prevRow: KeeperRosterItem | undefined,
  nextRow: KeeperRosterItem,
): KeeperRosterItem {
  if (
    prevRow !== undefined
    && prevRow.ownership !== nextRow.ownership
    && keeperOwnershipKey(prevRow.ownership) === keeperOwnershipKey(nextRow.ownership)
  ) {
    return { ...nextRow, ownership: prevRow.ownership }
  }
  return nextRow
}

function fetchKeeperListing(
  reason: FetchReason, keeperName: string | null = null, recovery?: { expected: string; previous: string },
) {
  const key = keeperRosterSources.listing
  const previous = resourceCache.peek<KeeperListing>(key)
  return resourceCache.fetch<KeeperListing>(key, async (signal) => {
    const readRosterPage = async (
      vars: { readonly fresh?: boolean; readonly name?: string; readonly offset?: number },
      readOrder: number,
    ): Promise<Result<KeeperRosterPageSlice, ApiError>> => {
      const res = await fetchRelaySnapshot<KeeperRosterRelayQuery>(
        keeperRosterRelayQuery,
        vars,
        { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      )
      if (!res.ok) return res
      return mapRelayKeeperRosterPage(res.value.keepers, readOrder)
    }
    if (keeperName && previous?.kind === 'value' && previous.data.observerInstance && !previous.refreshError) {
      const index = previous.data.rows.findIndex(row => row.name === keeperName)
      if (index >= 0) {
        const readOrder = ++keeperReadOrder
        const result = await readRosterPage({ name: keeperName }, readOrder)
        if (!result.ok && result.error.kind !== 'not_found') return result
        if (result.ok) {
          const next = result.value.listing
          if (!sameKeeperListingScope(previous.data, next)) {
            // A retryable full-read failure must not retain another workspace
            // or an earlier operator's Candle projection.
            return err(listingScopeChanged)
          }
          if (next.rows.length === 1 && next.rows[0]?.name === keeperName) {
            const rows = [...previous.data.rows]
            rows[index] = preserveRowOwnership(rows[index], next.rows[0])
            // The named response describes one Keeper, never roster coverage.
            return ok({ ...previous.data, rows, readOrder: next.readOrder })
          }
        }
      }
    }
    // The complete endpoint owns membership, order and truncation. A
    // disappeared or previously unlisted name must reconcile there.
    const fresh = reason === 'sse' || reason === 'manual' ? true : undefined
    const readOrder = ++keeperReadOrder
    const rawFull = await readKeeperRosterPages(
      signal,
      (offset) => readRosterPage(
        {
          ...(fresh !== undefined ? { fresh } : {}),
          ...(offset !== undefined ? { offset } : {}),
        },
        readOrder,
      ),
      previous?.kind === 'value' ? previous.data : undefined,
    )
    const full = rawFull.ok && previous?.kind === 'value'
      ? (() => {
          const prevByName = new Map(previous.data.rows.map((row) => [row.name, row]))
          let changed = false
          const rows = rawFull.value.rows.map((row) => {
            const nextRow = preserveRowOwnership(prevByName.get(row.name), row)
            if (nextRow !== row) changed = true
            return nextRow
          })
          return changed ? ok({ ...rawFull.value, rows }) : rawFull
        })()
      : rawFull
    // Server capture order may differ from client launch order. An independent
    // full read can confirm the first listing's owner and retire the old turns.
    if (recovery && full.ok && full.value.observerInstance === recovery.previous) return full
    return withinKeeperInstance(full, recovery?.expected)
  }, { ttlMs: 10_000, topics: [key, 'keeper_row_changed'], reason, retainOnRetryableError: true })
}

async function settleKeeperRoster(epoch: number): Promise<KeeperRosterRead> {
  let recoveredThrough = 0
  while (isEpochCurrent(epoch)) {
    const displaced = displacedKeeperSource(resourceCache.peek(keeperRosterSources.listing),
      resourceCache.peek(keeperRosterSources.turns))
    if (!displaced || displaced.readOrder <= recoveredThrough) break
    recoveredThrough = displaced.readOrder
    resourceCache.clearKey(keeperRosterSources[displaced.source])
    const replacement = displaced.source === 'listing'
      ? await fetchKeeperListing('sse', null, displaced)
      : await loadKeeperTurns('sse', displaced.expected)
    // The full read can confirm its original owner, or a newer observation
    // can arrive while it runs. A failed read leaves the old answer retired.
    if (replacement.kind !== 'value') break
  }
  return recoveredThrough === 0 ? 'settled' : 'scope_changed'
}

export async function loadKeeperRosterSource(
  source: KeeperRosterSource, reason: FetchReason, keeperName: string | null = null,
): Promise<KeeperRosterRead> {
  const epoch = currentSessionEpoch()
  const key = keeperRosterSources.listing
  const previous = resourceCache.peek<KeeperListing>(key)
  const result = source === 'turns' ? await loadKeeperTurns(reason) : await fetchKeeperListing(reason, keeperName)
  if (!isEpochCurrent(epoch)) return 'settled'
  if (source === 'listing' && result.kind === 'failed' && result.error === listingScopeChanged) {
    // A view that joined the named read during a remount shares its refusal.
    if (resourceCache.peek(key) === result) resourceCache.clearKey(keeperRosterSources.turns)
    await Promise.all([loadKeeperRosterSource('listing', 'sse'), loadKeeperRosterSource('turns', 'sse')])
    return 'scope_changed'
  }

  const listing = resourceCache.peek<KeeperListing>(key)
  const turns = resourceCache.peek<KeeperTurns>(keeperRosterSources.turns)
  if (source === 'listing' && result === listing && previous?.kind === 'value' && listing?.kind === 'value'
    && !sameKeeperListingScope(previous.data, listing.data) && !displacedKeeperSource(listing, turns)
    && (turns?.kind !== 'value' || !listing.data.observerInstance
      || previous.data.hasCandleProjection !== listing.data.hasCandleProjection
      || turns.data.observerInstance !== listing.data.observerInstance)) {
    resourceCache.clearKey(keeperRosterSources.turns)
    await loadKeeperTurns('sse', listing.data.observerInstance ?? undefined)
    await settleKeeperRoster(epoch)
    return 'scope_changed'
  }
  return settleKeeperRoster(epoch)
}

export async function loadKeeperRoster(reason: FetchReason = 'mount'): Promise<void> {
  if (reason === 'sse') {
    resourceCache.invalidateKey(keeperRosterSources.listing)
    resourceCache.invalidateKey(keeperRosterSources.turns)
  }
  await Promise.all([loadKeeperRosterSource('listing', reason), loadKeeperRosterSource('turns', reason)])
}

interface KeeperChatControl {
  readonly controlToken: string | null
  /** Set only while the Keeper runs an autonomous turn, as read just now. */
  readonly autonomousTurnToken: string | null
}

/** Why the turn row did not confirm the Steer control:
 * - `workspace_unconfirmed`: the workspace moved, or this Keeper is not in it.
 * - `turns_unread`: the turn read failed or is stale, or the server could not
 *   read this Keeper's row. The workspace has not been shown to change. */
type KeeperChatControlError = 'workspace_unconfirmed' | 'turns_unread'

export async function fetchKeeperChatControl(keeperName: string): Promise<Result<KeeperChatControl, KeeperChatControlError>> {
  const epoch = currentSessionEpoch()
  const expected = listingInstance.peek()
  const outcome = await loadKeeperRosterSource('turns', 'manual')
  if (outcome === 'scope_changed' || !isEpochCurrent(epoch) || listingInstance.peek() !== expected) {
    return err('workspace_unconfirmed')
  }
  const turns = resourceCache.peek<KeeperTurns>(keeperRosterSources.turns)
  if (turns?.kind !== 'value' || turns.stale) return err('turns_unread')
  // A scoped token belongs to the listing the operator acted on. Older
  // servers can supply an unscoped token before the first listing is read.
  if (turns.data.observerInstance !== (expected ?? null)) return err('workspace_unconfirmed')
  const row = turns.data.rows.get(keeperName)
  if (turns.data.observerInstance !== null && row === undefined) return err('workspace_unconfirmed')
  if (turns.data.observerInstance !== null && row?.status !== 'ok') return err('turns_unread')
  return ok({
    controlToken: row?.chat_control_token ?? null,
    autonomousTurnToken: row?.autonomous_interrupt_token ?? null,
  })
}
