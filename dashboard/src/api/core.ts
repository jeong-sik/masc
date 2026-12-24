// Requests for callers that take the value or a thrown error.
//
// `core/transport.ts` sends them: it holds the session cookie, the CSRF token and
// its one retry, the session epoch and the shared reads. This module turns the
// answer into a value or an `ApiRequestError`, and reads the bodies that are not JSON.

import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../config/constants'
import { apiGet, apiMutate, type ApiError, type HttpMethod } from '../core/transport'
import { isAbortError } from '../lib/async-state'
import type { Result } from '../lib/result'

export { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../config/constants'

export function isLoopbackHostname(hostname: string): boolean {
  if (hostname === 'localhost' || hostname === '::1' || hostname === '[::1]') return true
  const octets = hostname.split('.')
  if (octets.length === 4 && octets.every(part => part !== '' && Number.isInteger(Number(part))
    && String(Number(part)) === part && Number(part) >= 0 && Number(part) <= 255)) return Number(octets[0]) === 127
  // URL.hostname canonicalizes IPv4-mapped IPv6 into two hexadecimal words.
  const host = hostname.startsWith('[') && hostname.endsWith(']') ? hostname.slice(1, -1) : hostname
  if (!host.startsWith('::ffff:')) return false
  const words = host.slice('::ffff:'.length).split(':')
  if (words.length !== 2 || words.some(word => word.length === 0 || word.length > 4)) return false
  const first = Number(`0x${words[0]}`)
  const second = Number(`0x${words[1]}`)
  return Number.isInteger(first) && first >= 0x7f00 && first <= 0x7fff
    && Number.isInteger(second) && second >= 0 && second <= 0xffff
}

/** [runtime_sync] on a refused config POST: the lane restart failed, or the
 *  write never reached the point of trying one. */
export type ConfigRuntimeSyncRefusal = 'failed' | 'not_attempted'

export class ApiRequestError extends Error {
  method: string
  path: string
  status?: number
  statusText?: string
  timeout: boolean
  detail?: string
  errorCode?: string
  authErrorCode?: string
  responseData?: unknown
  configApplied?: boolean
  configApplicationState?: 'indeterminate'
  runtimeSync?: ConfigRuntimeSyncRefusal
  authoritativeReloadRequired: boolean

  constructor(opts: {
    method: string
    path: string
    status?: number
    statusText?: string
    timeout?: boolean
    timeoutMs?: number
    detail?: string
    errorCode?: string
    authErrorCode?: string
    responseData?: unknown
    configApplied?: boolean
    configApplicationState?: 'indeterminate'
    runtimeSync?: ConfigRuntimeSyncRefusal
    authoritativeReloadRequired?: boolean
  }) {
    const method = opts.method.toUpperCase()
    const timeout = opts.timeout === true
    const detail = opts.detail?.trim()
    const message = timeout
      ? `${method} ${opts.path}: timeout${opts.timeoutMs === undefined ? '' : ` after ${opts.timeoutMs}ms`}`
      : detail
        ? `${method} ${opts.path}: ${detail}`
        : `${method} ${opts.path}: ${opts.status ?? 'unknown'} ${opts.statusText ?? ''}`.trim()
    super(message)
    this.name = 'ApiRequestError'
    this.method = method
    this.path = opts.path
    this.status = opts.status
    this.statusText = opts.statusText
    this.timeout = timeout
    this.detail = detail
    this.errorCode = opts.errorCode?.trim() || undefined
    this.authErrorCode = opts.authErrorCode?.trim() || undefined
    this.responseData = opts.responseData
    this.configApplied = opts.configApplied
    this.configApplicationState = opts.configApplicationState
    this.runtimeSync = opts.runtimeSync
    this.authoritativeReloadRequired = opts.authoritativeReloadRequired === true
  }
}

/** The value of an answered request. A failure is thrown: an `AbortError` when the
 *  caller or a session change ended the request, an `ApiRequestError` otherwise. */
export function valueOrThrow<T>(
  method: HttpMethod,
  path: string,
  answer: Result<T, ApiError>,
  timeoutMs?: number,
): T {
  if (answer.ok) return answer.value
  const { kind, status, code, message, body } = answer.error
  if (kind === 'aborted' || kind === 'epoch_stale') throw new DOMException(message, 'AbortError')
  throw new ApiRequestError({
    method,
    path,
    status: status ?? undefined,
    timeout: kind === 'timeout',
    timeoutMs,
    detail: message,
    errorCode: code ?? undefined,
    responseData: body,
  })
}

/** The transport hands over a body that is not JSON as text, and an empty one as
 *  null. These routes answer in JSON, so neither is an answer. */
function jsonBody<T>(raw: unknown): T {
  if (typeof raw !== 'object' || raw === null) throw new Error('응답이 JSON 형식이 아닙니다.')
  return raw as T
}

export type AbortableRequestOptions = {
  signal?: AbortSignal
}

type WriteOptions = {
  headers?: Record<string, string>
}

export async function get<T>(path: string, opts: AbortableRequestOptions = {}): Promise<T> {
  const timeoutMs = DEFAULT_GET_TIMEOUT_MS
  return valueOrThrow('GET', path, await apiGet<T>(path, { ...opts, timeoutMs, cache: 'no-store', decode: jsonBody<T> }), timeoutMs)
}

export async function post<T>(path: string, body: unknown, opts: WriteOptions = {}): Promise<T> {
  const timeoutMs = DEFAULT_POST_TIMEOUT_MS
  return valueOrThrow('POST', path, await apiMutate<T>('POST', path, body, { ...opts, timeoutMs, decode: jsonBody<T> }), timeoutMs)
}

export async function del<T>(path: string): Promise<T> {
  const timeoutMs = DEFAULT_POST_TIMEOUT_MS
  return valueOrThrow('DELETE', path, await apiMutate<T>('DELETE', path, undefined, { timeoutMs, decode: jsonBody<T> }), timeoutMs)
}

type RawReadInit = Omit<RequestInit, 'method' | 'body'>

/** A read whose body the caller takes apart: an image, a stream, a public answer.
 *  With `consume`, the deadline and the caller's abort hold until it returns. */
export function fetchWithTimeout(path: string, init: RawReadInit, timeoutMs: number): Promise<Response>
export function fetchWithTimeout<T>(
  path: string,
  init: RawReadInit,
  timeoutMs: number,
  consume: (response: Response) => Promise<T>,
): Promise<T>
export async function fetchWithTimeout<T>(
  path: string,
  init: RawReadInit,
  timeoutMs: number,
  consume?: (response: Response) => Promise<T>,
): Promise<Response | T> {
  const caller = init.signal
  const controller = new AbortController()
  const abort = () => controller.abort()
  const timer = setTimeout(abort, timeoutMs)
  if (caller?.aborted) abort()
  else caller?.addEventListener('abort', abort, { once: true })

  try {
    const response = await fetch(path, { ...init, cache: init.cache ?? 'no-store', signal: controller.signal })
    if (controller.signal.aborted) throw new DOMException('Request cancelled', 'AbortError')
    return consume ? await consume(response) : response
  } catch (error) {
    if (!isAbortError(error) || caller?.aborted) throw error
    throw new ApiRequestError({ method: 'GET', path, timeout: true, timeoutMs })
  } finally {
    clearTimeout(timer)
    caller?.removeEventListener('abort', abort)
  }
}

/** A read without the session cookie: the answer is what anyone may see. */
export function getPublic<T>(path: string, opts: AbortableRequestOptions = {}): Promise<T> {
  return fetchWithTimeout(path, { credentials: 'omit', signal: opts.signal }, DEFAULT_GET_TIMEOUT_MS, async response => {
    if (!response.ok) {
      throw new ApiRequestError({ method: 'GET', path, status: response.status, statusText: response.statusText })
    }
    return jsonBody<T>(await response.json())
  })
}
