/**
 * Which outside services each Keeper on the roster is attached to (`Query.keeperIdentityConnections`).
 *
 * The Config tab lists one Keeper's attachments. The roster and the header show a mark per attachment, and
 * the connector timeline lists the services of every Keeper, so this asks the server once for every listed
 * Keeper. The server reads the identity catalogs and the switch list, the same record the Config tab reads,
 * and nothing is stored for it.
 *
 * The read is taken when the workspace or its list of services opens, when the listed Keepers change, and
 * after a change:
 * - this session attaches, detaches, switches or refreshes a service (`KEEPER_IDENTITY_TOPIC`), wherever
 *   the call is made;
 * - the server announces that an OAuth login attempt of a Keeper started, ended or expired
 *   (`KEEPER_OAUTH_ATTEMPTS_DATASET`), so a login finished in another tab or browser is followed while
 *   this read holds a value. A read that failed holds nothing to mark: it waits for one of the reads
 *   above or for a manual read.
 * The server announces nothing for a switch, a refresh, a disconnect, or an attachment made without a
 * login attempt (GitHub through the CLI), so one of those made in another browser shows at the next read.
 *
 * A refresh that fails for a reason that may pass keeps the marks of the last read; the roster and the list of
 * services say the refresh failed and offer to read again.
 */

import { useEffect, useRef, useState } from 'react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { graphql } from 'relay-runtime'
import type {
  KeeperIdentityConnectionsQuery,
  KeeperIdentityConnectionsQuery$data,
} from '../../__generated__/KeeperIdentityConnectionsQuery.graphql'
import { authSession, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import {
  KEEPER_IDENTITY_TOPIC,
  KEEPER_OAUTH_ATTEMPTS_DATASET,
  keeperIdentityChanges,
} from '../../core/keeper-oauth-flow'
import { fetchRelayQuery, fetchRelaySnapshot } from '../../core/relay-environment'
import { observedAbsent, observedLoading, resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { readKeeperRosterSources } from './keeper-roster-read'
import { decodeFailed } from '../../core/transport'

const keeperIdentityConnectionsQuery = graphql`
  query KeeperIdentityConnectionsQuery($keepers: [String!]!) {
    keeperIdentityConnections(keepers: $keepers) {
      keeper
      connections {
        providerId
        providerLabel
        state
        detail
      }
    }
  }
`

export async function readPersonalConnections(keepers: readonly string[], signal: AbortSignal) {
  if (!keepers.length) return new Map<string, readonly IdentityConnection[]>()
  const res = await fetchRelaySnapshot<KeeperIdentityConnectionsQuery>(
    keeperIdentityConnectionsQuery, { keepers }, { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS })
  if (!res.ok) throw new Error(res.error.message)
  const decoded = decodeKeeperIdentityConnections(res.value.keeperIdentityConnections)
  if (!decoded.ok || keepers.some(name => !decoded.value.has(name))) throw new Error('개인 연결 정보를 확인할 수 없습니다.')
  return decoded.value
}

const CONNECTIONS_KEY_PREFIX = 'keepers:identity-connections:'

/**
 * The cache entry of one set of Keeper names, whatever order the roster lists them in. Each set has its
 * own entry, so an answer about one roster is never taken for the answer about another and a read that is
 * still out when the roster changes is not joined by the read for the new names.
 */
export function keeperIdentityConnectionsKey(keepers: readonly string[], observerInstance: string | null = null): string {
  return CONNECTIONS_KEY_PREFIX + JSON.stringify([observerInstance, [...keepers].sort()])
}

const SIGNED_OUT = 'signed_out'
const ROSTER_NOT_READ = 'roster_not_read'

/** How long a read answers a workspace that opens again without asking the server. */
const CONNECTIONS_TTL_MS = 60_000

// Relay can join identical variables even across different resource-cache
// keys. Track only in-flight subscriptions, never the connection data.
const pending = new Map<string, { instance: string | null; signal: AbortSignal }>()

export type IdentityConnectionState =
  /** Attached, and the Keeper's turns are handed the service's tools. */
  | { readonly kind: 'on' }
  /** Attached, and an operator switched it off for this Keeper. */
  | { readonly kind: 'off' }
  /** A catalog is on file and the server could not read what decides the state. Never drawn as on. */
  | { readonly kind: 'unreadable'; readonly detail: string }

export interface IdentityConnection {
  /** The id of `config/identity/<id>.toml`. */
  readonly providerId: string
  readonly providerLabel: string
  readonly state: IdentityConnectionState
}

export interface KeeperIdentityConnections {
  readonly byKeeper: ReadonlyMap<string, readonly IdentityConnection[]>
}

type Payload = KeeperIdentityConnectionsQuery$data['keeperIdentityConnections']
type ConnectionPayload = Payload[number]['connections'][number]

function decodeState(row: ConnectionPayload): Result<IdentityConnectionState, string> {
  switch (row.state) {
    case 'ON':
    case 'OFF':
      if (row.detail != null) return err(`${row.providerId}: ${row.state} carries a detail`)
      return ok(row.state === 'ON' ? { kind: 'on' } : { kind: 'off' })
    case 'UNREADABLE':
      if (row.detail == null) return err(`${row.providerId}: UNREADABLE carries no detail`)
      return ok({ kind: 'unreadable', detail: row.detail })
    default:
      return err(`Unknown KeeperIdentityConnectionState: ${row.state}`)
  }
}

/** A row the client cannot read fails the whole read: a shorter list would look like a Keeper with fewer services. */
export function decodeKeeperIdentityConnections(
  payload: Payload,
): Result<ReadonlyMap<string, readonly IdentityConnection[]>, string> {
  const byKeeper = new Map<string, readonly IdentityConnection[]>()
  for (const row of payload) {
    const connections: IdentityConnection[] = []
    for (const connection of row.connections) {
      const state = decodeState(connection)
      if (!state.ok) return err(`${row.keeper}: ${state.error}`)
      connections.push({
        providerId: connection.providerId,
        providerLabel: connection.providerLabel,
        state: state.value,
      })
    }
    byKeeper.set(row.keeper, connections)
  }
  return ok(byKeeper)
}

function listedConnections() {
  const { roster } = readKeeperRosterSources()
  if (roster.kind !== 'value') return null
  const keepers = roster.data.rows.map(keeper => keeper.name)
  const instance = roster.data.observerInstance ?? null
  return { keepers, instance, key: keeperIdentityConnectionsKey(keepers, instance) }
}

/**
 * Reads the attachments of the Keepers the roster lists now. A read of the same Keepers inside its TTL
 * sends no request unless a change marked it stale; `manual` asks the server whatever the last read says.
 */
export function loadKeeperIdentityConnections(reason: FetchReason): Promise<Observed<KeeperIdentityConnections>> {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(observedAbsent(SIGNED_OUT))
  const listed = listedConnections()
  if (!listed?.keepers.length) return Promise.resolve(observedAbsent(ROSTER_NOT_READ))
  return resourceCache.fetch<KeeperIdentityConnections>(
    listed.key,
    async (signal) => {
      for (const [key, running] of pending) {
        if (running.instance !== listed.instance && !running.signal.aborted) resourceCache.clearKey(key)
      }
      pending.set(listed.key, { instance: listed.instance, signal })
      try {
        const res = await fetchRelayQuery<KeeperIdentityConnectionsQuery>(
          keeperIdentityConnectionsQuery,
          { keepers: listed.keepers },
          { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
        )
        if (!res.ok) return res
        const byKeeper = decodeKeeperIdentityConnections(res.value.keeperIdentityConnections)
        return byKeeper.ok ? ok({ byKeeper: byKeeper.value }) : err(decodeFailed(byKeeper.error))
      } finally {
        if (pending.get(listed.key)?.signal === signal) pending.delete(listed.key)
      }
    },
    { ttlMs: CONNECTIONS_TTL_MS, topics: [KEEPER_IDENTITY_TOPIC, KEEPER_OAUTH_ATTEMPTS_DATASET], reason },
  )
}

/**
 * The last read about the Keepers the roster lists now, for a component to draw from. A refresh that
 * failed for a reason that may pass leaves the last value, stale, with the failure as `refreshError`.
 * A session that is not a member, and a roster that answered without a value, see none. While the roster's
 * first read is out the answer is loading, so a reader does not take the wait for a read that cannot be made.
 */
export function readKeeperIdentityConnections(): Observed<KeeperIdentityConnections> {
  if (!canAccessMemberWorkspace(authSession.value)) return observedAbsent(SIGNED_OUT)
  if (readKeeperRosterSources().roster.kind === 'loading') return observedLoading()
  const listed = listedConnections()
  if (!listed?.keepers.length) return observedAbsent(ROSTER_NOT_READ)
  return resourceCache.observeKeepingLastValue<KeeperIdentityConnections>(listed.key).value
}

/** The failure of the last read, when it failed or when its refresh failed and the last value is kept. */
export function identityConnectionsFailure(read: Observed<KeeperIdentityConnections>): ApiError | null {
  if (read.kind === 'failed') return read.error
  return read.kind === 'value' ? read.refreshError ?? null : null
}

/**
 * Keeps the marks read while a workspace that draws them is open: when it opens, when the listed Keepers
 * change, after each attachment change this session makes, and each time the cache publishes a stale
 * read. A change marks the read stale, and so does an answer that was already out when the change was
 * made, so the read that follows a change is the one drawn.
 *
 * A read that failed is not read again by itself: a value kept through a failed refresh is stale too,
 * and following it would ask a failing server without end. The next change this session makes reads
 * again, and the roster and the list of services offer a manual read.
 */
export function useKeeperIdentityConnections(enabled: boolean): void {
  const epoch = sessionEpoch.value
  const changes = keeperIdentityChanges.value
  const key = listedConnections()?.key ?? null
  const read = readKeeperIdentityConnections()
  const staleRead = read.kind === 'value' && read.stale && read.refreshError === undefined ? read : null
  useEffect(() => {
    if (!enabled || key === null) return
    void loadKeeperIdentityConnections('mount')
  }, [enabled, epoch, key, changes])
  useEffect(() => {
    if (!enabled || staleRead === null) return
    void loadKeeperIdentityConnections('mount')
  }, [enabled, staleRead])
}

/**
 * [read] for a list that is already on screen. A Keeper added or removed, somebody else's too, makes another
 * roster, whose entry has no answer yet. What the last answer says of a Keeper is still the last thing read
 * about it, so that answer stays, stale, while the new roster is read and when that read fails for a reason
 * that may pass. It has to come from the same server instance. A Keeper it does not name has not been read:
 * the list must not draw it as one without services.
 *
 * An entry the list has left is let go. The same Keepers can be listed again, and its answer would be the older
 * one: it is read anew, and the last answer stays until then.
 */
export function useLastIdentityConnections(
  read: Observed<KeeperIdentityConnections>,
): Observed<KeeperIdentityConnections> {
  const listed = listedConnections()
  // The entry the list is drawn from. The answer itself stays in the cache.
  const [drawn, drawFrom] = useState(listed)
  const drawnKey = drawn?.key ?? null
  const heldKey = useRef(drawnKey)
  useEffect(() => {
    const left = heldKey.current
    heldKey.current = drawnKey
    if (left !== null && left !== drawnKey) resourceCache.clearKey(left)
  }, [drawnKey])
  const waiting = read.kind === 'loading' || (read.kind === 'failed' && read.retryable)
  if (!waiting && drawn?.key !== listed?.key) drawFrom(listed)
  if (!waiting || drawn === null || drawn.key === listed?.key || drawn.instance !== listed?.instance) return read
  const last = resourceCache.observeKeepingLastValue<KeeperIdentityConnections>(drawn.key).value
  if (last.kind !== 'value') return read
  return { ...last, stale: true, ...(read.kind === 'failed' && { refreshError: read.error }) }
}

const NO_CONNECTIONS: readonly IdentityConnection[] = []

/**
 * A Keeper's attachments in the last read. None while the first read is out, after a read failed with no
 * earlier value to keep, or when the read does not name the Keeper.
 */
export function identityConnectionsOf(
  read: Observed<KeeperIdentityConnections>,
  keeperName: string,
): readonly IdentityConnection[] {
  if (read.kind !== 'value') return NO_CONNECTIONS
  return read.data.byKeeper.get(keeperName) ?? NO_CONNECTIONS
}
