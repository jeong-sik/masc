/**
 * Mode-aware, epoch-fenced SSE client for Provider Subscription CLI OAuth Login
 * (`POST /api/v1/setup/accounts/login`, `/input`, `/cancel`).
 *
 * Authoritative wire contract: `lib/server/server_setup_account_login.ml:251-414`
 * & `lib/runtime/runtime_setup_login_session.ml:34-47`.
 * - Reads `text/event-stream` (`started`, `output`, `screen`, `auth_url`,
 *   `device_code`, `input_ready`, `complete`, `error`).
 * - Relies on server-emitted structured `auth_url` & `device_code` SSE events
 *   rather than client-side regex extraction over raw CLI output.
 */

import {
  currentSessionEpoch,
  isEpochCurrent,
  resolveWorkspaceUrl,
  sessionEpoch,
} from './auth'
import { apiMutate, ssePostHeaders, type ApiError } from './transport'
import type { Result } from '../lib/result'
import { isSseResponse, readSse } from '../lib/sse-reader'
import { isRecord } from '../lib/type-guards'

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

const ANSI_ESCAPE_RE = /\x1b(?:\][^\x07\x1b]*(?:\x07|\x1b\\)|\[[0-9;?]*[ -/]*[@-~])/g

export function stripAnsi(text: string): string {
  return text.replace(ANSI_ESCAPE_RE, '')
}

export function parseHttpsUrl(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  if (!trimmed) return null
  try {
    const parsed = new URL(trimmed)
    return parsed.protocol === 'https:' ? parsed.toString() : null
  } catch {
    return null
  }
}

function asNonEmptyStr(v: unknown): string | null {
  return typeof v === 'string' && v.trim().length > 0 ? v.trim() : null
}

export function decodeSetupLoginReceipt(
  raw: unknown,
  fallbackIntegrationId: string,
  fallbackLoginId = '',
): SetupLoginReceipt {
  const rec = isRecord(raw) ? raw : {}
  const account = isRecord(rec.account) ? rec.account : null
  const accountRef =
    asNonEmptyStr(rec.account_ref)
    ?? asNonEmptyStr(rec.provider_account_id)
    ?? (account ? (asNonEmptyStr(account.reference) ?? asNonEmptyStr(account.account_ref)) : null)
  return {
    loginId: asNonEmptyStr(rec.login_id) ?? fallbackLoginId,
    integrationId: asNonEmptyStr(rec.integration_id) ?? fallbackIntegrationId,
    status: asNonEmptyStr(rec.status) ?? 'running',
    accountRef,
    authentication: asNonEmptyStr(rec.authentication),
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
 * (`text/event-stream`) with epoch-fenced cancellation and server-emitted `auth_url` & `device_code`
 * events.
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
      if (text) {
        params.callbacks.onOutput?.(stream, text)
      }
      return
    }
    if (eventName === 'screen' && isRecord(parsed)) {
      const text = typeof parsed.text === 'string' ? stripAnsi(parsed.text) : ''
      if (text) {
        params.callbacks.onScreen?.(text)
      }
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
      const code = asNonEmptyStr(parsed.code ?? parsed.user_code)
      const rawUri = typeof parsed.verification_uri === 'string'
        ? parsed.verification_uri
        : typeof parsed.url === 'string'
          ? parsed.url
          : null
      const url = rawUri ? parseHttpsUrl(rawUri) : announcedUrl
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
      const msg = asNonEmptyStr(rec.message) ?? asNonEmptyStr(rec.error) ?? 'CLI OAuth 로그인이 완료되지 않았습니다.'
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
          msg = asNonEmptyStr(json.error) ?? asNonEmptyStr(json.message) ?? msg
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

export function sendSetupLoginInput(
  loginId: string,
  payload: SetupLoginInputPayload,
  scope: SetupLoginScope = 'personal',
): Promise<Result<{ readonly accepted?: boolean }, ApiError>> {
  return apiMutate<{ readonly accepted?: boolean }>(
    'POST',
    `${setupLoginBasePath(scope)}/${encodeURIComponent(loginId)}/input`,
    payload,
  )
}

export function cancelSetupLogin(
  loginId: string,
  scope: SetupLoginScope = 'personal',
): Promise<Result<{ readonly accepted?: boolean }, ApiError>> {
  return apiMutate<{ readonly accepted?: boolean }>(
    'POST',
    `${setupLoginBasePath(scope)}/${encodeURIComponent(loginId)}/cancel`,
    {},
  )
}
