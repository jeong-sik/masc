/**
 * Hand-made answers of the session, token and credential routes (lib/auth/login_credential_answers.mli), shared by the
 * tests of the decoders and of the screens that draw them. There is no live server behind them.
 */

import { vi } from 'vitest'

const DAY_MS = 86_400_000
// Every time of a row differs, so a test that finds one in a text finds the one it means.
export const RECORDED_SINCE_MS = 1_790_000_000_000
const ISSUED_AT_MS = RECORDED_SINCE_MS - DAY_MS
const EXPIRES_AT_MS = RECORDED_SINCE_MS + DAY_MS

type Fields = Readonly<Record<string, unknown>>

const USED = { last_used_at_ms: RECORDED_SINCE_MS + 60_000, client: 'browser-1' }

/** What the server says of the last use of a credential that nobody used since it began to record. */
export const UNUSED = { last_used_at_ms: null, client: null } as const

export function wireSession(id: string, fields: Fields = {}): Fields {
  return {
    session_id: id,
    issued_at_ms: ISSUED_AT_MS,
    expires_at_ms: EXPIRES_AT_MS,
    status: 'open',
    current: false,
    ...USED,
    ...fields,
  }
}

export function wirePat(id: string, fields: Fields = {}): Fields {
  return {
    pat_id: id,
    name: `name of ${id}`,
    scope: { runtimes: 'all', channels: ['direct'], allowed_effects: ['read_state'] },
    issued_at_ms: ISSUED_AT_MS,
    expires_at_ms: null,
    status: 'open',
    ...USED,
    ...fields,
  }
}

export function wireServiceCredential(id: string, fields: Fields = {}): Fields {
  return {
    credential_id: id,
    service_id: `service of ${id}`,
    issued_at_ms: ISSUED_AT_MS,
    status: 'open',
    ...USED,
    ...fields,
  }
}

export function wirePlayerCredential(id: string, fields: Fields = {}): Fields {
  return {
    credential_id: id,
    player_name: `player of ${id}`,
    issued_at_ms: ISSUED_AT_MS,
    expires_at_ms: EXPIRES_AT_MS,
    status: 'open',
    ...USED,
    ...fields,
  }
}

export function wirePerson(id: string, fields: Fields = {}): Fields {
  return { user_id: id, identity: { provider: 'google', sub: `sub-of-${id}` }, role: 'member', ...fields }
}

/** One Slack guest of an Operator Keeper. */
export function wireSlackGuest(grantId: string, fields: Fields = {}): Fields {
  return {
    grant_id: grantId,
    keeper: `keeper of ${grantId}`,
    let_in_by: 'u-admin',
    let_in_at_ms: ISSUED_AT_MS,
    status: 'open',
    ...fields,
  }
}

/** How many Slack guests the Keeper of a person has. */
export function wireSlackGuestCount(keeper: string, owner: string, guests: number): Fields {
  return { keeper, owner, guests }
}

export function wireCredentials(fields: Fields = {}): Fields {
  return {
    recorded_since_ms: RECORDED_SINCE_MS,
    people: [],
    sessions: [],
    pats: [],
    service_credentials: [],
    player_credentials: [],
    slack_guests: [],
    ...fields,
  }
}

export function answer(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })
}

export const NO_CONTENT = 204

export interface SentRequest {
  /** `METHOD path`, as the answers are named. */
  readonly route: string
  readonly csrf: string | undefined
  readonly body: string | undefined
}

/** Answers each request by its `METHOD path`, and refuses one that has no answer. The list it gives back holds what
 *  was asked, in order. */
export function answering(
  answers: Readonly<Record<string, () => Response | Promise<Response>>>,
): readonly SentRequest[] {
  const sent: SentRequest[] = []
  vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
    const path = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    const route = `${init?.method ?? 'GET'} ${path}`
    const headers = (init?.headers ?? {}) as Record<string, string>
    sent.push({
      route,
      csrf: headers['x-masc-csrf-token'],
      body: typeof init?.body === 'string' ? init.body : undefined,
    })
    return answers[route]?.() ?? answer({ error: `no answer for ${route}` }, 500)
  })
  return sent
}

/** The requests that change something. */
export function writes(sent: readonly SentRequest[]): readonly string[] {
  return sent.map((request) => request.route).filter((route) => !route.startsWith('GET '))
}
