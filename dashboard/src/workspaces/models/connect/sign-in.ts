/**
 * Signs in with the program of a service, `POST /api/v1/setup/host-accounts/login`: a new login for a service, or
 * again for an account that is here. `core/setup-login-stream.ts` starts one for an account only.
 *
 * The program opens its page in the browser of the computer the server runs on, so a person who is elsewhere needs the
 * link. The address and the code come as events of their own; nothing is picked out of what the program writes.
 */

import { DEFAULT_GET_TIMEOUT_MS } from '../../../config/constants'
import { cancelSetupLogin, parseHttpsUrl, sendSetupLoginInput, setupLoginBasePath, type SetupLoginInputPayload } from '../../../core/setup-login-stream'
import { apiGet } from '../../../core/transport'
import { resolveCopy } from '../../../lib/copy'
import { isRecord } from '../../../lib/type-guards'
import { postStream, type StreamOptions } from './post-stream'
import { OVERTAKEN } from './the-account-shown'

/** `scopeId` is what the settings on the screen say of the account. */
export type SignInFor = { readonly service: string } | { readonly account: string; readonly scopeId: string | null }

export type SignInEvent =
  /** The login is going on. `id` is what takes a line, ends it, and connects an account once it is done. */
  | { readonly kind: 'started'; readonly id: string }
  | { readonly kind: 'page'; readonly url: string }
  /** What to type on that page. */
  | { readonly kind: 'code'; readonly code: string }
  /** Another piece of what the program writes. */
  | { readonly kind: 'output'; readonly text: string }
  /** The whole screen of a program that runs in a terminal. It replaces the one before. */
  | { readonly kind: 'screen'; readonly text: string }
  /** The line that was sent has reached the program. It does not say that the program asks for another. */
  | { readonly kind: 'delivered' }

export type SignInEnd =
  | { readonly kind: 'done'; readonly id: string }
  | { readonly kind: 'failed'; readonly message: string }
  /** The connection was cut while it ran, and the server does not say how it ended. */
  | { readonly kind: 'unheard' }
  /** It was stopped here. The program may have signed in all the same. */
  | { readonly kind: 'stopped' }

/** What the server says of the end. */
type SaidEnd = Extract<SignInEnd, { readonly kind: 'done' | 'failed' }>

export type SignInRead = SignInEvent | SaidEnd

const text = (value: unknown): string | null => (typeof value === 'string' && value !== '' ? value : null)

/** One event of the stream. `null` for an event that says nothing here, or that this build cannot read. */
export function readSignInEvent(name: string, data: string): SignInRead | null {
  let raw: unknown
  try {
    raw = JSON.parse(data)
  } catch {
    return null
  }
  if (!isRecord(raw)) return null
  switch (name) {
    case 'started': {
      const id = text(raw.login_id)
      return id === null ? null : { kind: 'started', id }
    }
    case 'auth_url': {
      const url = parseHttpsUrl(raw.url)
      return url === null ? null : { kind: 'page', url }
    }
    case 'device_code': {
      const code = text(raw.code)
      return code === null ? null : { kind: 'code', code }
    }
    case 'output':
    case 'screen': {
      const written = text(raw.text)
      return written === null ? null : { kind: name, text: written }
    }
    case 'input_ready':
      return { kind: 'delivered' }
    case 'complete': {
      const id = text(raw.login_id)
      return id === null ? null : { kind: 'done', id }
    }
    case 'error':
      return { kind: 'failed', message: text(raw.message) ?? '' }
    default:
      return null
  }
}

/** How a login ended whose stream did not say so. `null` while the server does not know either, or cannot be asked. */
async function recordOf(id: string, { signal, fetchImpl }: StreamOptions): Promise<SaidEnd | null> {
  const read = await apiGet<unknown>(`${setupLoginBasePath('host')}/${encodeURIComponent(id)}`, {
    signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, ...(fetchImpl && { fetchImpl }),
  })
  switch (read.ok && isRecord(read.value) && read.value.login_id === id ? read.value.status : null) {
    case 'complete':
      return { kind: 'done', id }
    case 'failed':
    case 'cancelled':
    case 'interrupted':
      return { kind: 'failed', message: '' }
    default:
      return null
  }
}

/** Runs one login to its end. Aborting `signal` stops it: the server ends the program behind it. */
export async function signIn(who: SignInFor, { onEvent, ...options }: StreamOptions & {
  readonly onEvent: (event: SignInEvent) => void
}): Promise<SignInEnd> {
  let running: string | null = null
  let end = null as SaidEnd | null
  // A proxy can hold the closed stream open, so the server is told as well.
  const cancel = () => { if (running !== null) void cancelSetupLogin(running, 'host') }
  options.signal.addEventListener('abort', cancel, { once: true })
  const body = 'service' in who
    ? { service: who.service }
    : { integration_id: who.account, ...(who.scopeId !== null && { expected_scope_id: who.scopeId }) }
  const stream = await postStream(setupLoginBasePath('host'), body, {
    ...options,
    onEvent: (name, data) => {
      const read = readSignInEvent(name, data)
      if (read === null || end !== null) return
      if (read.kind === 'done' || read.kind === 'failed') {
        end = read
        return
      }
      if (read.kind === 'started') running = read.id
      onEvent(read)
    },
    until: () => end !== null,
  })
  options.signal.removeEventListener('abort', cancel)
  if (end !== null) return end
  if (stream.kind === 'stopped') return stream
  if (running === null) {
    if (stream.kind !== 'turned_down') return { kind: 'failed', message: '' }
    return { kind: 'failed', message: stream.code === 'runtime_account_changed' ? resolveCopy(OVERTAKEN) : stream.message }
  }
  const said = await recordOf(running, options)
  return options.signal.aborted ? { kind: 'stopped' } : said ?? { kind: 'unheard' }
}

/** A line for the program, or a key it is to see pressed. */
export type LoginInput = SetupLoginInputPayload

/** Only a refusal lets another line go through before the stream reports delivery. */
export async function sayTo(id: string, input: LoginInput): Promise<
  null | { readonly kind: 'not_sent'; readonly why: string } | { readonly kind: 'unconfirmed' }
> {
  const answer = await sendSetupLoginInput(id, input, 'host')
  switch (answer.kind) {
    case 'accepted': return null
    case 'refused': return { kind: 'not_sent', why: answer.message }
    case 'unconfirmed': return answer
  }
}
