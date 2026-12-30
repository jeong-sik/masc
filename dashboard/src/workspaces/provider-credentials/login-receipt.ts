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
    loginId: started.loginId,
    integrationId: started.integrationId,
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
    loginId: done.loginId,
    integrationId: done.integrationId,
    status: 'complete',
    accountRef: done.accountRef,
    authentication: done.authentication,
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
export function receiptRead(cur: LoginReceipt | null, payload: SetupLoginReceipt): LoginReceipt | null {
  if (!cur || cur.loginId !== payload.loginId || cur.integrationId !== payload.integrationId) return cur
  return { ...cur, ...payload, inputReady: payload.status === 'running' && cur.inputReady }
}
