import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { authSession, canAccessAdmin, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { apiGet, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { keeperOwnershipKey } from './keeper-access'
import type { KeeperListing } from './keepers-api'
import type { KeeperRosterItem } from './types'

export function sameKeeperListingScope(a: KeeperListing, b: KeeperListing): boolean {
  return a.observerInstance === b.observerInstance && a.hasCandleProjection === b.hasCandleProjection
}

export const listingScopeChanged: ApiError = {
  kind: 'conflict_cas', status: null, code: 'keeper_listing_scope_changed',
  message: 'Keeper 목록 조회 범위가 변경되었습니다.', retryable: false,
}

const changed: ApiError = {
  kind: 'decode', status: 200, code: 'keeper_roster_page_changed', retryable: false,
  message: '조회 중 Keeper 목록이나 조회 범위가 달라졌습니다. 목록을 다시 불러오세요.',
}

/** A failed continuation may retire the cached rows even for a transient
 * failure. Keep the draft hidden until a fresh roster confirms its owner. */
export function rosterAwaitingConfirmation(error: ApiError): boolean {
  return error === listingScopeChanged || error === changed
    || error.kind === 'timeout' || error.kind === 'network' || error.kind === 'server'
}

// A single logical listing has one read order. Never expose a prefix while
// appending rows from an unconfirmed observer or ownership projection.
export async function readKeeperRosterPages(
  path: string, signal: AbortSignal, decode: (raw: unknown) => KeeperListing,
  previous?: KeeperListing,
): Promise<Result<KeeperListing, ApiError>> {
  const epoch = currentSessionEpoch()
  const read = (offset: number) => apiGet(offset ? path + '&offset=' + offset : path, {
    signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    decode: raw => {
      const data = isRecord(raw) ? raw : {}
      return {
        listing: decode(raw), revision: data.roster_revision, offset: data.offset,
        limit: data.limit, next: data.next_offset,
      }
    },
  })
  const response = await read(0)
  if (!response.ok) return response
  const first = response.value
  const { listing, limit, revision } = first
  // Older servers report truncation without a continuation. The timeline
  // keeps the partial-coverage warning rather than guessing another page.
  if (!canAccessAdmin(authSession.peek())) return ok(listing)
  if (first.offset !== undefined && first.offset !== 0) return err(changed)
  if (first.next === undefined) return ok(listing)
  const total = listing.total
  if (!listing.observerInstance || total === undefined || typeof revision !== 'string' || !revision.trim()
    || typeof limit !== 'number' || !Number.isSafeInteger(limit) || limit < 1 || total <= limit) return err(changed)
  // Retire the old listing *before* waiting for a second page. Reuse the
  // named-read recovery path, which also replaces the old turns snapshot.
  if (previous && (!sameKeeperListingScope(previous, listing) || previous.rosterRevision !== revision
    || previous.total !== total || previous.truncated !== false)) return err(listingScopeChanged)
  const active = () => !signal.aborted && isEpochCurrent(epoch) && canAccessAdmin(authSession.peek())
  const owners = new Map(previous?.rows.map(row => [row.name, keeperOwnershipKey(row.ownership)]))
  const rows: KeeperRosterItem[] = []
  const names = new Set<string>()
  let page = first
  for (let offset = 0; ; offset += limit) {
    if (!active()) {
      return err({ kind: 'aborted', status: null, code: null, retryable: false, message: '목록 조회가 취소되었습니다.' })
    }
    const current = page.listing
    const end = Math.min(total, offset + limit)
    if (page.revision !== revision || !sameKeeperListingScope(current, listing) || current.total !== total
      || page.offset !== offset || page.limit !== limit || current.rows.length > end - offset
      || current.truncated !== (end < total) || page.next !== (end < total ? end : undefined)) return err(changed)
    for (const row of current.rows) {
      if (names.has(row.name)) return err(changed)
      // Check the actual row too. A named refresh can change ownership
      // independently of the revision of the last complete listing.
      const owner = owners.get(row.name)
      if (owner !== undefined && owner !== keeperOwnershipKey(row.ownership)) return err(listingScopeChanged)
      names.add(row.name)
      rows.push(row)
    }
    if (end === total) return ok({ ...listing, rows, truncated: false, rosterRevision: revision })
    // A missing metadata row consumes a name position too. Never derive the
    // next offset from the number of readable rows.
    const next = await read(end)
    // Only a complete roster at the same revision can remain visible
    // during a transient failure.
    if (!next.ok) return previous?.rows.length === total && active() ? next : err({ ...next.error, retryable: false })
    page = next.value
  }
}
