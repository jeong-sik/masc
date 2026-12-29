/**
 * What this computer can connect at once, and every service there is to connect.
 * The server looks for it anew at each read, so it is read when the window opens, and again after a change here.
 * It names who is signed in where, so no cache keeps it.
 */

import { graphql } from 'relay-runtime'
import type { connectionsReadQuery, connectionsReadQuery$data } from '../../../__generated__/connectionsReadQuery.graphql'
import { fetchRelaySnapshot } from '../../../core/relay-environment'
import type { ApiError } from '../../../core/transport'
import { ok, type Result } from '../../../lib/result'
import type { ModelOffer } from '../model-types'

/** One press connects it. */
export type FoundWay =
  /**
   * The program of the service is ready to answer for whoever runs the server. `variable` names what it goes by instead
   * of a login: a key, a token, or the switch to a cloud provider. It is `null` for one that is signed in.
   */
  | { readonly kind: 'own_login'; readonly variable: string | null }
  /** A login made through MASC that no account uses. `id` is what connects or removes it. */
  | { readonly kind: 'kept_login'; readonly id: string }
  | { readonly kind: 'variable'; readonly name: string }
  | { readonly kind: 'local_server' }

export interface Found {
  readonly service: string
  readonly label: string
  readonly way: FoundWay
  /** Who is signed in, when the login says it. */
  readonly login: string | null
  /** The accounts that share its limit, being signed in as the same person. */
  readonly sameLoginAs: readonly string[]
}

export type ServiceWay =
  | { readonly kind: 'login' }
  /** The command signs in on the computer the server runs on. */
  | { readonly kind: 'terminal'; readonly command: string }
  | { readonly kind: 'key' }
  | { readonly kind: 'open' }

export interface FirstModel {
  readonly model: string
  readonly effort: string | null
}

export interface ConnectableService {
  readonly service: string
  readonly label: string
  readonly billing: connectionsReadQuery$data['modelConnections']['services'][number]['billing']
  readonly way: ServiceWay
  /** `null` for a service that needs no program here. */
  readonly installed: boolean | null
  /** Its accounts that are on and whose own command finds no program. */
  readonly misdirectedAccounts: readonly string[]
  /** Where its program is installed from, or where its keys are made. */
  readonly page: string | null
  readonly connected: number
  /** `false` for one that keeps a single login, once it has it. */
  readonly takesAnother: boolean
  /** What goes into an order, or makes the first one, unless a person says otherwise. */
  readonly suggested: FirstModel | null
  readonly offers: readonly ModelOffer[]
}

/** A model server a person runs, reached by its address. Any number can be connected. */
export interface OwnServer {
  readonly label: string
  readonly connected: number
}

export interface Connections {
  readonly found: readonly Found[]
  /** In the order the server gives them. */
  readonly services: readonly ConnectableService[]
  readonly ownServer: OwnServer | null
}

type ReadConnections = connectionsReadQuery$data['modelConnections']
type ReadFound = ReadConnections['found'][number]
type ReadService = ReadConnections['services'][number]

/** `null` for a way this build does not know, or one that came without what connects it. */
function foundWay({ source, keptLogin, variable }: ReadFound): FoundWay | null {
  switch (source) {
    case 'OWN_LOGIN':
      return { kind: 'own_login', variable: variable ?? null }
    case 'KEPT_LOGIN':
      return typeof keptLogin === 'string' ? { kind: 'kept_login', id: keptLogin } : null
    case 'ENVIRONMENT':
      return typeof variable === 'string' ? { kind: 'variable', name: variable } : null
    case 'LOCAL_SERVER':
      return { kind: 'local_server' }
    default: {
      const unnamed: '%future added value' = source
      void unnamed
      return null
    }
  }
}

/** `null` for a server of one's own, and as for what was found. */
function serviceWay({ by, command }: ReadService): ServiceWay | null {
  switch (by) {
    case 'LOGIN':
      return { kind: 'login' }
    case 'TERMINAL':
      return typeof command === 'string' ? { kind: 'terminal', command } : null
    case 'KEY':
      return { kind: 'key' }
    case 'OPEN':
      return { kind: 'open' }
    case 'ADDRESS':
      return null
    default: {
      const unnamed: '%future added value' = by
      void unnamed
      return null
    }
  }
}

function readService(read: ReadService): ConnectableService | null {
  const way = serviceWay(read)
  if (way === null || typeof read.service !== 'string') return null
  const { label, billing, installed, misdirectedAccounts, page, connected, takesAnother, suggested, offers } = read
  return {
    service: read.service,
    label,
    billing,
    way,
    installed: installed ?? null,
    misdirectedAccounts,
    page: page ?? null,
    connected,
    takesAnother,
    suggested: suggested ? { model: suggested.model, effort: suggested.effort ?? null } : null,
    offers,
  }
}

/** A row this build cannot connect is left out: it has no way in to offer. */
export function readConnections({ found, services }: ReadConnections): Connections {
  const own = services.find((service) => service.by === 'ADDRESS')
  return {
    found: found.flatMap((read) => {
      const way = foundWay(read)
      return way ? [{ service: read.service, label: read.label, way, login: read.login ?? null, sameLoginAs: read.sameLoginAs }] : []
    }),
    services: services.flatMap((read) => readService(read) ?? []),
    ownServer: own ? { label: own.label, connected: own.connected } : null,
  }
}

const connectionsReadQueryNode = graphql`
  query connectionsReadQuery {
    modelConnections {
      found {
        service
        label
        source
        keptLogin
        variable
        login
        sameLoginAs
      }
      services {
        service
        label
        billing
        by
        command
        installed
        misdirectedAccounts
        page
        connected
        takesAnother
        suggested {
          model
          effort
        }
        offers {
          model
          window
          efforts
          unverifiedEfforts
          thinkingSwitch
          takesTools
          takesImages
          makesImages
          described
        }
      }
    }
  }
`

export async function fetchConnections(signal: AbortSignal): Promise<Result<Connections, ApiError>> {
  const read = await fetchRelaySnapshot<connectionsReadQuery>(connectionsReadQueryNode, {}, { signal, noStore: true })
  return read.ok ? ok(readConnections(read.value.modelConnections)) : read
}
