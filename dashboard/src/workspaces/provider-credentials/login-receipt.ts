/**
 * What the login panel shows of one CLI OAuth login, and how each stream
 * event or receipt read changes it. Pure: the stream and its abort live in
 * login-flow.ts.
 */

import type { SetupLoginReceipt } from '../../core'

export interface LoginReceipt {
  readonly loginId: string
  readonly integrationId: string
  readonly status: string
  readonly accountRef: string | null
  readonly authentication: string | null
  readonly message?: string
  readonly authUrl: string | null
  readonly deviceCode: string | null
  readonly inputReady: boolean
  readonly outputTail: string
  readonly streaming: boolean
  readonly popupBlocked: boolean
}

/** The CLI output kept on screen, in characters. */
const OUTPUT_TAIL_CHARS = 2000

export function startingReceipt(integrationId: string): LoginReceipt {
  return {
    loginId: '',
    integrationId,
    status: 'starting',
    accountRef: null,
    authentication: null,
    authUrl: null,
    deviceCode: null,
    inputReady: false,
    outputTail: '',
    streaming: true,
    popupBlocked: false,
  }
}

export function receiptStarted(cur: LoginReceipt | null, started: SetupLoginReceipt, integrationId: string): LoginReceipt {
  const base = cur ?? startingReceipt(integrationId)
  return {
    ...base,
    loginId: started.loginId || base.loginId,
    integrationId: started.integrationId || integrationId,
    status: started.status,
    // The server accepts the first reply at "started". "input_ready"
    // acknowledges a subsequent write to the CLI.
    inputReady: started.status === 'running',
    accountRef: started.accountRef ?? base.accountRef,
    authentication: started.authentication ?? base.authentication,
    streaming: true,
  }
}

export function receiptOutput(cur: LoginReceipt, text: string): LoginReceipt {
  return { ...cur, outputTail: `${cur.outputTail}${text}`.slice(-OUTPUT_TAIL_CHARS) }
}

/** A terminal screen replaces the output instead of adding to it. */
export function receiptScreen(cur: LoginReceipt, text: string): LoginReceipt {
  return { ...cur, outputTail: text.slice(-OUTPUT_TAIL_CHARS) }
}

export function receiptCompleted(cur: LoginReceipt | null, done: SetupLoginReceipt, integrationId: string): LoginReceipt {
  const base = cur ?? startingReceipt(integrationId)
  return {
    ...base,
    loginId: done.loginId || base.loginId,
    integrationId: done.integrationId || integrationId,
    status: 'complete',
    accountRef: done.accountRef ?? base.accountRef,
    authentication: done.authentication ?? base.authentication,
    inputReady: false,
    streaming: false,
  }
}

/** A failed login keeps the server's status; a broken stream before any
 *  receipt is a failure of its own. */
export function receiptFailed(cur: LoginReceipt, message: string, failed: SetupLoginReceipt | null | undefined): LoginReceipt {
  return {
    ...cur,
    loginId: failed?.loginId || cur.loginId,
    status: failed?.status ?? (cur.loginId ? cur.status : 'failed'),
    accountRef: failed?.accountRef ?? cur.accountRef,
    message,
    inputReady: false,
    streaming: false,
  }
}

/** A receipt read answers for one login; a read of an older login changes nothing. */
export function receiptRead(cur: LoginReceipt | null, loginId: string, payload: Record<string, unknown>): LoginReceipt | null {
  if (!cur || cur.loginId !== loginId) return cur
  return {
    ...cur,
    status: typeof payload.status === 'string' ? payload.status : cur.status,
    accountRef: typeof payload.account_ref === 'string' ? payload.account_ref : cur.accountRef,
    authentication: typeof payload.authentication === 'string' ? payload.authentication : cur.authentication,
  }
}
