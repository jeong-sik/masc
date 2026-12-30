/** One opening of the connect window: what there is to connect, which row is unfolded, and what each row is doing. */

import { signal, type ReadonlySignal } from '@preact/signals-react'
import { sessionEpoch } from '../../../core/auth'
import { createConnectFlow, type ConnectFlow, type FlowServer } from './connect-flow'
import type { ConnectableService, Connections, Found, FoundWay, fetchConnections, OwnServer } from './connections-read'
import { createLoginRemovalGuard, type LoginRemovalGuard } from './kept-logins'
import { tellMissed } from './opening'
import { plain } from '../model-groups'

export interface Look {
  /** `null` until the first look has ended well. */
  readonly connections: Connections | null
  readonly isLooking: boolean
  /** Why the last look came to nothing. What an earlier one found stays. */
  readonly trouble: string | null
}

export interface ConnectSession {
  readonly flow: ConnectFlow
  readonly loginRemoval: LoginRemovalGuard
  readonly look: ReadonlySignal<Look>
  /** The row that is unfolded, by its key. */
  readonly unfolded: ReadonlySignal<string | null>
  /** The account the window was opened for. */
  readonly account: string | null
  /** Unfolds a row and folds the one before. A login that runs in that one ends. */
  unfold(row: string | null): void
  /** Has the settings read again as well. */
  lookAgain(): Promise<void>
  close(): void
}

export const OWN_SERVER_ROW = 'own_server'
export const serviceRow = ({ service }: Pick<ConnectableService, 'service'>): string => `service/${service}`
/** An account that is here already, and is signed in to again or given another key. */
export const accountRow = (account: string): string => `account/${account}`

const wayKey = (way: FoundWay): string => {
  switch (way.kind) {
    case 'own_login':
    case 'local_server':
      return way.kind
    case 'kept_login':
      return `${way.kind}/${way.id}`
    case 'variable':
      return `${way.kind}/${way.name}`
  }
}
export const foundRow = ({ service, way }: Pick<Found, 'service' | 'way'>): string => `found/${service}/${wayKey(way)}`

/** What a row is about, `null` for a server of one's own. */
const labelOf = (connections: Connections | null, row: string): string | null =>
  connections?.services.find((service) => serviceRow(service) === row)?.label ?? connections?.found.find((one) => foundRow(one) === row)?.label ?? null

/** The rows of a new look, each where it was. One that has something to say stays, though it is no longer there to be found. */
export function inPlace(before: readonly Found[], after: readonly Found[], isHeld: (row: string) => boolean): readonly Found[] {
  const found = new Map(after.map((one) => [foundRow(one), one]))
  const kept = before.flatMap((one) => {
    const row = foundRow(one)
    const now = found.get(row) ?? (isHeld(row) ? one : null)
    found.delete(row)
    return now ?? []
  })
  return [...kept, ...found.values()]
}

export function openConnectSession(server: FlowServer, fetch: typeof fetchConnections, first: string | null = null, account: string | null = null): ConnectSession {
  const look = signal<Look>({ connections: null, isLooking: false, trouble: null })
  const unfolded = signal(first)
  const loginRemoval = createLoginRemovalGuard()
  let looking: AbortController | null = null
  let closed = false
  const epoch = sessionEpoch.peek()

  const flow = createConnectFlow(server, {
    onChanged: (row) => {
      if (unfolded.peek() === row) unfolded.value = null
      const kept = look.peek().connections?.found.find((one) => one.way.kind === 'kept_login' && foundRow(one) === row)
      if (kept) flow.forgetLogin(serviceRow(kept))
      void find()
    },
    onFailed: () => { void find() },
    onMissed: (row, outcome) => {
      // Whoever has signed in since did not begin it.
      if (sessionEpoch.peek() === epoch) tellMissed({ service: labelOf(look.peek().connections, row), outcome })
    },
  })

  const isHeld = (row: string): boolean => {
    const state = flow.rows.peek().get(row)
    return state !== undefined && (state.account !== null || state.outcome?.kind === 'undone' || state.outcome?.kind === 'perhaps')
  }

  async function find(): Promise<void> {
    if (closed || sessionEpoch.peek() !== epoch) return
    looking?.abort()
    const mine = new AbortController()
    looking = mine
    look.value = { ...look.peek(), isLooking: true, trouble: null }
    const confirmRemoval = loginRemoval.confirmAfterRead()
    const read = await fetch(mine.signal)
    if (closed || looking !== mine || sessionEpoch.peek() !== epoch) return
    const { connections } = look.peek()
    if (read.ok) confirmRemoval(read.value.found.flatMap(({ service, way }) =>
      way.kind === 'kept_login' ? [{ service, id: way.id }] : []))
    // A service that is not among those to connect is a server of one's own.
    if (read.ok && connections === null && first !== null && !read.value.services.some((service) => serviceRow(service) === first)) unfolded.value = OWN_SERVER_ROW
    look.value = read.ok
      ? {
          connections: { ...read.value, found: inPlace(connections?.found ?? [], read.value.found, isHeld) },
          isLooking: false,
          trouble: null,
        }
      : { connections, isLooking: false, trouble: read.error.message }
  }

  return {
    flow,
    loginRemoval,
    look,
    unfolded,
    account,
    unfold(row) {
      if (unfolded.peek() !== row) flow.leave()
      unfolded.value = row
    },
    // No notice comes of a program that was installed, and the screen behind goes by the settings. The window does not wait for them.
    lookAgain() {
      if (sessionEpoch.peek() !== epoch) return Promise.resolve()
      void server.reread()
      return closed ? Promise.resolve() : find()
    },
    close() {
      closed = true
      looking?.abort()
      looking = null
      flow.close()
    },
  }
}

const has = (query: string, text: string): boolean => query.split(/\s+/).every((word) => plain(text).includes(plain(word)))

export const findsFound = (query: string, { service, label, way, login }: Found): boolean =>
  has(query, [label, service, way.kind === 'variable' ? way.name : '', login ?? ''].join(' '))
export const findsService = (query: string, { service, label }: ConnectableService): boolean => has(query, `${label} ${service}`)
export const findsOwnServer = (query: string, { label }: OwnServer): boolean => has(query, `${label} 내 서버 주소 address`)
