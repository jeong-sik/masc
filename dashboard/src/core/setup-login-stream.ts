/**
 * Mode-aware, epoch-fenced SSE client for Provider Subscription CLI OAuth Login
 * (`POST /api/v1/setup/accounts/login`, `/input`, `/cancel`).
 *
 * Reads the events `Server_setup_account_login` sends (`started`, `output`, `screen`, `auth_url`,
 * `device_code`, `input_ready`, `complete`, `error`). The page and the code are the ones the server
 * names in `auth_url` and `device_code`; `output` and `screen` are only shown.
 */

import {
  currentSessionEpoch,
  isEpochCurrent,
  resolveWorkspaceUrl,
  sessionEpoch,
} from './auth'
import { apiMutate, ssePostHeaders } from './transport'
import { stripAnsi } from '../lib/ansi-sgr'
import { parseUrl } from '../lib/parse-url'
import { isSseResponse, readSse } from '../lib/sse-reader'
import { isRecord } from '../lib/type-guards'
import { asNonEmptyString } from '../lib/json-coerce'

export interface SetupLoginReceipt {
  readonly loginId: string
  readonly integrationId: string
  readonly status: string
  readonly accountRef: string | null
  readonly authentication: string | null
}

export type SetupLoginInputPayload =
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'key'; readonly key: 'enter' | 'up' | 'down' | 'tab' | 'eof' }

export interface SetupLoginStreamCallbacks {
  readonly onStarted?: (receipt: SetupLoginReceipt) => void
  readonly onOutput?: (stream: 'stdout' | 'stderr', text: string) => void
  readonly onScreen?: (text: string) => void
  readonly onAuthUrl?: (url: string) => void
  readonly onDeviceCode?: (code: string, url?: string | null) => void
  readonly onInputReady?: () => void
  readonly onComplete?: (receipt: SetupLoginReceipt) => void
  readonly onError?: (message: string, receipt?: SetupLoginReceipt | null) => void
}

export interface StreamSetupLoginOutcome {
  readonly terminal: boolean
  readonly completed: boolean
  readonly loginId: string | null
  readonly error: string | null
}

export { stripAnsi }

export function parseHttpsUrl(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  if (!trimmed) return null
  const parsed = parseUrl(trimmed)
  return parsed?.protocol === 'https:' ? parsed.toString() : null
}

export function decodeSetupLoginReceipt(
  raw: unknown,
  fallbackIntegrationId: string,
  fallbackLoginId = '',
): SetupLoginReceipt {
  const rec = isRecord(raw) ? raw : {}
  const account = isRecord(rec.account) ? rec.account : null
  const accountRef =
    asNonEmptyString(rec.account_ref)
    ?? asNonEmptyString(rec.provider_account_id)
    ?? (account ? (asNonEmptyString(account.reference) ?? asNonEmptyString(account.account_ref)) : null)
  return {
    loginId: asNonEmptyString(rec.login_id) ?? fallbackLoginId,
    integrationId: asNonEmptyString(rec.integration_id) ?? fallbackIntegrationId,
    status: asNonEmptyString(rec.status) ?? 'running',
    accountRef,
    authentication: asNonEmptyString(rec.authentication),
  }
}

export type SetupLoginScope = 'personal' | 'host'

export function setupLoginBasePath(scope: SetupLoginScope = 'personal'): string {
  return scope === 'host'
    ? '/api/v1/setup/host-accounts/login'
    : '/api/v1/setup/accounts/login'
}

/**
 * Streams `POST /api/v1/setup/accounts/login`, the login of a person's own account, as SSE
 * (`text/event-stream`) with epoch-fenced cancellation.
 */
export async function streamSetupAccountLogin(params: {
  readonly integrationId: string
  readonly signal?: AbortSignal
  readonly fetchImpl?: typeof fetch
  readonly callbacks: SetupLoginStreamCallbacks
}): Promise<StreamSetupLoginOutcome> {
  const fetchImpl = params.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  if (params.signal?.aborted) {
    return { terminal: false, completed: false, loginId: null, error: 'aborted' }
  }

  const controller = new AbortController()
  const onExternalAbort = () => controller.abort(params.signal?.reason)
  params.signal?.addEventListener('abort', onExternalAbort, { once: true })
  const unsubEpoch = sessionEpoch.subscribe((ep) => {
    if (ep !== startEpoch && !controller.signal.aborted) {
      controller.abort('session_epoch_changed')
    }
  })

  const body: Record<string, string> = { integration_id: params.integrationId }

  let currentLoginId: string | null = null
  let terminal = false
  let completed = false
  let lastError: string | null = null
  let announcedUrl: string | null = null
  let announcedCode: string | null = null

  const handleEvent = (eventName: string, rawData: string) => {
    if (!isEpochCurrent(startEpoch) || controller.signal.aborted) return
    let parsed: unknown = null
    try {
      parsed = JSON.parse(rawData)
    } catch {
      parsed = null
    }

    if (eventName === 'started') {
      const receipt = decodeSetupLoginReceipt(parsed, params.integrationId)
      if (receipt.loginId) currentLoginId = receipt.loginId
      params.callbacks.onStarted?.(receipt)
      return
    }
    if (eventName === 'output' && isRecord(parsed)) {
      const stream = parsed.stream === 'stderr' ? 'stderr' : 'stdout'
      const text = typeof parsed.text === 'string' ? stripAnsi(parsed.text) : ''
      if (text) params.callbacks.onOutput?.(stream, text)
      return
    }
    if (eventName === 'screen' && isRecord(parsed)) {
      const text = typeof parsed.text === 'string' ? stripAnsi(parsed.text) : ''
      if (text) params.callbacks.onScreen?.(text)
      return
    }
    if (eventName === 'auth_url' && isRecord(parsed)) {
      const url = parseHttpsUrl(parsed.url)
      if (url && url !== announcedUrl) {
        announcedUrl = url
        params.callbacks.onAuthUrl?.(url)
      }
      return
    }
    if (eventName === 'device_code' && isRecord(parsed)) {
      const code = asNonEmptyString(parsed.code)
      const url = parseHttpsUrl(parsed.verification_uri) ?? announcedUrl
      if (url && url !== announcedUrl) {
        announcedUrl = url
        params.callbacks.onAuthUrl?.(url)
      }
      if (code && code !== announcedCode) {
        announcedCode = code
        params.callbacks.onDeviceCode?.(code, url)
      }
      return
    }
    if (eventName === 'input_ready') {
      params.callbacks.onInputReady?.()
      return
    }
    if (eventName === 'complete') {
      const receipt = decodeSetupLoginReceipt(parsed, params.integrationId, currentLoginId ?? '')
      if (receipt.loginId) currentLoginId = receipt.loginId
      terminal = true
      completed = true
      params.callbacks.onComplete?.({ ...receipt, status: 'complete' })
      return
    }
    if (eventName === 'error') {
      const rec = isRecord(parsed) ? parsed : {}
      const msg = asNonEmptyString(rec.message) ?? asNonEmptyString(rec.error) ?? 'CLI OAuth 로그인이 완료되지 않았습니다.'
      const receipt = isRecord(parsed) && (rec.login_id || rec.status)
        ? decodeSetupLoginReceipt(parsed, params.integrationId, currentLoginId ?? '')
        : null
      if (receipt?.loginId) currentLoginId = receipt.loginId
      terminal = true
      lastError = msg
      params.callbacks.onError?.(msg, receipt)
    }
  }

  try {
    const res = await fetchImpl(resolveWorkspaceUrl(setupLoginBasePath()), {
      method: 'POST',
      credentials: 'same-origin',
      headers: ssePostHeaders(true),
      body: JSON.stringify(body),
      signal: controller.signal,
    })

    if (!isEpochCurrent(startEpoch)) {
      return { terminal: false, completed: false, loginId: currentLoginId, error: 'session_epoch_changed' }
    }

    if (!res.ok) {
      let msg = `HTTP ${res.status}`
      try {
        const text = await res.text()
        let json: unknown = null
        try {
          json = JSON.parse(text)
        } catch {
          json = null
        }
        if (isRecord(json)) {
          msg = asNonEmptyString(json.error) ?? asNonEmptyString(json.message) ?? msg
        } else if (text.trim()) {
          msg = text.trim()
        }
      } catch {
        // keep HTTP status fallback
      }
      params.callbacks.onError?.(msg, null)
      return { terminal: true, completed: false, loginId: null, error: msg }
    }

    if (!isSseResponse(res)) {
      const msg = '로그인 SSE 스트림을 받을 수 없습니다.'
      params.callbacks.onError?.(msg, null)
      return { terminal: true, completed: false, loginId: currentLoginId, error: msg }
    }

    await readSse(
      res.body,
      (eventName, rawData) => {
        handleEvent(eventName, rawData)
      },
      { signal: controller.signal },
    )

    if (!terminal && !controller.signal.aborted && isEpochCurrent(startEpoch)) {
      const msg = '로그인 스트림이 완료 확인 없이 종료되었습니다. 영수증 상태를 새로고침하거나 다시 시도하세요.'
      lastError = msg
      params.callbacks.onError?.(msg, null)
      return { terminal: false, completed: false, loginId: currentLoginId, error: msg }
    }

    return { terminal, completed, loginId: currentLoginId, error: lastError }
  } catch (e: unknown) {
    if (controller.signal.aborted) {
      return { terminal: false, completed: false, loginId: currentLoginId, error: 'aborted' }
    }
    const msg = e instanceof Error ? e.message : String(e)
    params.callbacks.onError?.(msg, null)
    return { terminal: true, completed: false, loginId: currentLoginId, error: msg }
  } finally {
    params.signal?.removeEventListener('abort', onExternalAbort)
    unsubEpoch()
  }
}

/** Admission alone says nothing about whether a key reached the program
 * or how a login ended. Only that login's stream can tell us. */
export type LoginControl =
  | { readonly kind: 'accepted' }
  | { readonly kind: 'refused'; readonly message: string }
  | { readonly kind: 'unconfirmed' }

async function control(
  loginId: string,
  scope: SetupLoginScope,
  action: 'input' | 'cancel',
  payload: SetupLoginInputPayload | Record<string, never>,
): Promise<LoginControl> {
  if (!loginId || loginId !== loginId.trim()) return { kind: 'unconfirmed' }
  const answer = await apiMutate<boolean>(
    'POST',
    `${setupLoginBasePath(scope)}/${encodeURIComponent(loginId)}/${action}`,
    payload,
    { decode: (value, status) => status === 202 && isRecord(value)
      && value.accepted === true && value.login_id === loginId && value.action === action
      && Object.keys(value).length === 3 },
  )
  if (!answer.ok) {
    const { status, message } = answer.error
    if (status === 400 || status === 401 || status === 403 || status === 404 || status === 409) {
      return { kind: 'refused', message }
    }
    return { kind: 'unconfirmed' }
  }
  return answer.value ? { kind: 'accepted' } : { kind: 'unconfirmed' }
}

export function sendSetupLoginInput(
  loginId: string,
  payload: SetupLoginInputPayload,
  scope: SetupLoginScope = 'personal',
): Promise<LoginControl> {
  return control(loginId, scope, 'input', payload)
}

export function cancelSetupLogin(
  loginId: string,
  scope: SetupLoginScope = 'personal',
): Promise<LoginControl> {
  return control(loginId, scope, 'cancel', {})
}
