/**
 * Signs in with the program of a service, `POST /api/v1/setup/host-accounts/login`: a new login for a service, or
 * again for an account that is here. `core/setup-login-stream.ts` starts one for an account only.
 *
 * The program opens its page in the browser of the computer the server runs on, so a person who is elsewhere needs the
 * link. The address and the code come as events of their own; nothing is picked out of what the program writes.
 */

import { DEFAULT_GET_TIMEOUT_MS } from '../../../config/constants'
import {
  cancelSetupLogin, readSetupLoginReceipt, sendSetupLoginInput, setupLoginBasePath,
  type SetupLoginInputPayload, type SetupLoginReceipt,
} from '../../../core/setup-login-stream'
import { readLoginEvent, type LoginTarget } from '../../../core/setup-login-receipt'
import { resolveCopy } from '../../../lib/copy'
import { postStream, type StreamOptions } from './post-stream'
import { OVERTAKEN } from './the-account-shown'

/** `scopeId` is what the settings on the screen say of the account. */
export type SignInFor = { readonly service: string } | { readonly account: string; readonly scopeId: string | null; readonly revision: string }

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

/** A cut stream can be recovered only from the original login's record. */
async function recordOf(
  target: LoginTarget, started: SetupLoginReceipt, { signal, fetchImpl }: StreamOptions,
): Promise<SaidEnd | null> {
  const read = await readSetupLoginReceipt(target, started, {
    signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, ...(fetchImpl && { fetchImpl }),
  })
  if (!read.ok) return null
  switch (read.value.status) {
    case 'complete':
      return { kind: 'done', id: read.value.loginId }
    case 'failed':
    case 'cancelled':
    case 'interrupted':
      return { kind: 'failed', message: '' }
    case 'running':
      return null
  }
}

/** Runs one login to its end. Aborting `signal` stops it: the server ends the program behind it. */
export async function signIn(who: SignInFor, { onEvent, ...options }: StreamOptions & {
  readonly onEvent: (event: SignInEvent) => void
}): Promise<SignInEnd> {
  const target: LoginTarget = { scope: 'host', integrationId: 'service' in who ? who.service : who.account }
  let running: SetupLoginReceipt | null = null
  let end = null as SaidEnd | null
  // A proxy can hold the closed stream open, so the server is told as well.
  const cancel = () => { if (running !== null) void cancelSetupLogin(running.loginId, 'host') }
  options.signal.addEventListener('abort', cancel, { once: true })
  const body = 'service' in who
    ? { service: who.service }
    : { integration_id: who.account, expected_revision: who.revision, ...(who.scopeId !== null && { expected_scope_id: who.scopeId }) }
  const stream = await postStream(setupLoginBasePath('host'), body, {
    ...options,
    onEvent: (name, data) => {
      if (end !== null) return
      const read = readLoginEvent(name, data, target, running)
      if (!read) return
      switch (read.kind) {
        case 'started':
          running = read.receipt
          onEvent({ kind: 'started', id: read.receipt.loginId })
          return
        case 'complete':
          end = { kind: 'done', id: read.receipt.loginId }
          return
        case 'error':
          end = { kind: 'failed', message: read.message }
          return
        case 'auth_url': return onEvent({ kind: 'page', url: read.url })
        case 'device_code': return onEvent({ kind: 'code', code: read.code })
        case 'input_ready': return onEvent({ kind: 'delivered' })
        case 'output':
        case 'screen': return onEvent({ kind: read.kind, text: read.text })
      }
    },
    until: () => end !== null,
  })
  options.signal.removeEventListener('abort', cancel)
  if (end !== null) return end
  if (stream.kind === 'stopped') return stream
  if (running === null) {
    if (stream.kind !== 'turned_down') return { kind: 'unheard' }
    return { kind: 'failed', message: stream.code === 'runtime_account_changed' || stream.code === 'revision_conflict' ? resolveCopy(OVERTAKEN) : stream.message }
  }
  const said = await recordOf(target, running, options)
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
