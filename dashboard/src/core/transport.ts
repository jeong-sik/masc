/**
 * Epoch-fenced HTTP transport client for cookie-authenticated MASC sessions.
 *
 * - Always uses `credentials: 'same-origin'`, zero Bearer headers, auto `x-masc-csrf-token`
 *   on unsafe methods (POST/PUT/PATCH/DELETE), one CSRF refresh and retry on a typed token rejection.
 * - Epoch fence: captures `sessionEpoch` before dispatch; aborts automatically and drops
 *   stale responses (`kind: 'epoch_stale'`) if the Account or Workspace changed mid-flight.
 * - Typed wire envelope unwrappers matching live OCaml serializers (V2, `{ ok, data }`, flat).
 */

import { signal, type ReadonlySignal } from '@preact/signals-react'
import { parseUniqueJson } from '../lib/json-unique'
import { OBSERVER_INSTANCE_HEADER } from '../lib/observer-protocol'
import { ok, err, type Result } from '../lib/result'
import {
  SERVER_BOOTING_CODE,
  SERVER_BOOTING_MESSAGE,
  decodeBootingRefusal,
  setServerBoot,
} from './server-boot'
import {
  activeWorkspaceId,
  authSession,
  currentSessionEpoch,
  getActiveCsrfToken,
  isEpochCurrent,
  recheckSession,
  refreshSessionCsrf,
  resolveWorkspaceUrl,
  SESSION_CSRF_HEADER,
  SESSION_LOGOUT_PATH,
  sessionEpoch,
  workspaceTargets,
  type AuthSession,
} from './auth'
import { isRecord } from '../lib/type-guards'

export type HttpMethod = 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE'

export type ApiErrorKind =
  | 'aborted'
  | 'epoch_stale'
  | 'timeout'
  | 'network'
  | 'unauthorized'
  | 'forbidden'
  | 'csrf_rejected'
  | 'not_found'
  | 'conflict_cas'
  | 'validation'
  | 'server'
  | 'decode'

export interface ApiError {
  readonly kind: ApiErrorKind
  readonly status: number | null
  readonly code: string | null
  readonly message: string
  readonly retryable: boolean
  readonly field?: string
  readonly body?: unknown
  readonly cause?: unknown
}

/** Whether the session may no longer read what it asked for, so what it read before must go too. */
export function accessLost(error: ApiError | null): boolean {
  return error?.kind === 'unauthorized' || error?.kind === 'forbidden' || error?.kind === 'epoch_stale'
}

/** The server answered, but not in a shape this build reads. */
export function decodeFailed(message: string, code = 'decode_failed'): ApiError {
  return { kind: 'decode', status: 200, code, message, retryable: false }
}

/** An answer that a newer read or another session made moot: nothing to tell the person. */
export function isMoot(error: ApiError): boolean {
  return error.kind === 'aborted' || error.kind === 'epoch_stale'
}

/** A caller can run out of time at the transport or while waiting for
 * its subscription to a shared query. Both expose the same retry contract. */
export function requestTimeoutError(
  timeoutMs: number,
  phase: 'request' | 'body' = 'request',
  cause?: unknown,
): ApiError {
  return {
    kind: 'timeout',
    status: null,
    code: 'request_timeout',
    message: `${phase === 'body' ? 'Response body' : 'Request'} timed out after ${timeoutMs}ms`,
    retryable: true,
    ...(cause === undefined ? {} : { cause }),
  }
}

export interface ApiRequestOptions<T> {
  readonly method?: HttpMethod
  readonly path: string
  readonly body?: unknown
  readonly cache?: RequestCache
  readonly headers?: Record<string, string>
  readonly signal?: AbortSignal
  readonly fetchImpl?: typeof fetch
  /** Instance and status describe the body. Headers come from the current
   * response, including a 304 revalidating a previously cached body. */
  readonly decode?: (
    raw: unknown, status: number, observerInstance?: string | null, headers?: Pick<Headers, 'get'>,
  ) => T
  readonly envelope?: 'flat' | 'v2' | 'ok_data'
  /** Optional per-attempt total deadline (headers + body). Disabled (0) by default. */
  readonly timeoutMs?: number
}

const UNSAFE_METHODS: ReadonlySet<HttpMethod> = new Set(['POST', 'PUT', 'PATCH', 'DELETE'])

interface EtagCacheEntry {
  readonly observerInstance: string | null
  readonly epoch: number
  readonly scopeGen: number
  readonly authScope: string
  readonly permissionRevision: number
  readonly etag: string
  readonly parsedBody: unknown
  readonly status: number
}

interface RawGetOutcome {
  readonly headers: Pick<Headers, 'get'>
  readonly observerInstance: string | null
  readonly status: number
  readonly ok: boolean
  readonly parsedBody: unknown
  readonly fromCache304: boolean
}

interface SharedGetFlight {
  readonly controller: AbortController
  refCount: number
  readonly promise: Promise<Result<RawGetOutcome, ApiError>>
}

const ETAG_CACHE_MAX_ENTRIES = 256
const inflightGetsByFetch = new WeakMap<typeof fetch, Map<string, SharedGetFlight>>()
let etagCacheByFetch = new WeakMap<typeof fetch, Map<string, EtagCacheEntry>>()
const mutationGenByFetch = new WeakMap<typeof fetch, number>()

function authSessionScopeKey(session: AuthSession): string {
  switch (session.kind) {
    case 'signed_in':
      return `signed_in:${session.accountId}:${session.role}:${session.workspaceId}:${session.reportedWorkspaceId ?? ''}:${session.contentAccess ?? ''}`
    case 'account_changed':
      return `account_changed:${session.previousAccountId ?? ''}:${session.nextAccountId ?? ''}`
    case 'access_denied':
      return `access_denied:${session.lastAccountId}`
    case 'probing':
    case 'signed_out':
    case 'unavailable':
      return session.kind
  }
}

function activeWorkspaceBaseUrl(): string {
  const activeId = activeWorkspaceId.peek()
  return workspaceTargets.peek().find((t) => t.id === activeId)?.baseUrl?.trim() ?? ''
}

function currentPageOrigin(): string {
  return typeof window !== 'undefined' && window.location?.origin
    ? window.location.origin
    : ''
}

let etagScopeGen = 0
const permissionRevisionState = signal<number>(0)
let lastObservedEpoch = sessionEpoch.peek()
let lastObservedWorkspaceId = activeWorkspaceId.peek()
let lastObservedBaseUrl = activeWorkspaceBaseUrl()
let lastObservedAuthScope = authSessionScopeKey(authSession.peek())
let lastObservedOrigin = currentPageOrigin()

function resetEtagCaches(): void {
  etagScopeGen += 1
  etagCacheByFetch = new WeakMap()
}

/** Reactive client-side permission/role revision signal bound into 304 ETag,
 *  ResourceCache, and MutationOutbox isolation scopes. */
export const permissionRevision: ReadonlySignal<number> = permissionRevisionState

/** Current client-side permission/role revision counter bound into 304 ETag keys. */
export function currentPermissionRevision(): number {
  return permissionRevisionState.peek()
}

/** Explicitly invalidates client 304 ETag entries, read caches, and outbox
 *  state on in-session permission/role revision updates. */
export function bumpPermissionRevision(): number {
  const next = permissionRevisionState.peek() + 1
  permissionRevisionState.value = next
  resetEtagCaches()
  return next
}

function hasNoStoreDirective(headers: Headers): boolean {
  const raw = headers.get('cache-control')
  if (!raw) return false
  const parts = raw.split(',')
  for (let i = 0; i < parts.length; i += 1) {
    if (parts[i]!.trim().toLowerCase() === 'no-store') return true
  }
  return false
}

/** Validates a single HTTP entity-tag (`"..."` or `W/"..."`), rejecting `*` and lists. */
function isValidSingleEntityTag(raw: string): boolean {
  const trimmed = raw.trim()
  const start = trimmed.startsWith('W/') ? 2 : 0
  if (trimmed.length - start < 2) return false
  if (trimmed[start] !== '"' || trimmed[trimmed.length - 1] !== '"') return false
  for (let i = start + 1; i < trimmed.length - 1; i += 1) {
    const code = trimmed.charCodeAt(i)
    if (code === 0x22 || code < 0x21 || code === 0x7f) return false
  }
  return true
}

function opaqueEntityTag(raw: string): string {
  const trimmed = raw.trim()
  return trimmed.startsWith('W/') ? trimmed.slice(2) : trimmed
}

function weakEntityTagMatches(a: string, b: string): boolean {
  return isValidSingleEntityTag(a) && isValidSingleEntityTag(b) && opaqueEntityTag(a) === opaqueEntityTag(b)
}

function syncOriginScope(): number {
  const origin = currentPageOrigin()
  const authScope = authSessionScopeKey(authSession.peek())
  const baseUrl = activeWorkspaceBaseUrl()
  const workspaceId = activeWorkspaceId.peek()
  if (
    origin !== lastObservedOrigin
    || authScope !== lastObservedAuthScope
    || baseUrl !== lastObservedBaseUrl
    || workspaceId !== lastObservedWorkspaceId
  ) {
    lastObservedOrigin = origin
    lastObservedAuthScope = authScope
    lastObservedBaseUrl = baseUrl
    lastObservedWorkspaceId = workspaceId
    resetEtagCaches()
  }
  return etagScopeGen
}

// Immediately discard cached ETags on auth, role, account, workspace, baseUrl,
// or session-epoch transitions (including test resets back to epoch 1 / probing)
// so no cached response body can ever cross caller, workspace, or origin boundaries.
let epochSubscribed = false
sessionEpoch.subscribe((epoch) => {
  if (!epochSubscribed) {
    epochSubscribed = true
    lastObservedEpoch = epoch
    return
  }
  if (epoch !== lastObservedEpoch) {
    lastObservedEpoch = epoch
    resetEtagCaches()
  }
})

let workspaceSubscribed = false
activeWorkspaceId.subscribe((workspaceId) => {
  if (!workspaceSubscribed) {
    workspaceSubscribed = true
    lastObservedWorkspaceId = workspaceId
    lastObservedBaseUrl = activeWorkspaceBaseUrl()
    return
  }
  const nextBaseUrl = activeWorkspaceBaseUrl()
  if (workspaceId !== lastObservedWorkspaceId || nextBaseUrl !== lastObservedBaseUrl) {
    lastObservedWorkspaceId = workspaceId
    lastObservedBaseUrl = nextBaseUrl
    resetEtagCaches()
  }
})

let targetsSubscribed = false
workspaceTargets.subscribe(() => {
  const nextBaseUrl = activeWorkspaceBaseUrl()
  if (!targetsSubscribed) {
    targetsSubscribed = true
    lastObservedBaseUrl = nextBaseUrl
    return
  }
  if (nextBaseUrl !== lastObservedBaseUrl) {
    lastObservedBaseUrl = nextBaseUrl
    resetEtagCaches()
  }
})

let authSubscribed = false
authSession.subscribe((session) => {
  const nextScope = authSessionScopeKey(session)
  if (!authSubscribed) {
    authSubscribed = true
    lastObservedAuthScope = nextScope
    return
  }
  if (nextScope !== lastObservedAuthScope || session.kind === 'probing') {
    lastObservedAuthScope = nextScope
    resetEtagCaches()
  }
})

function currentMutationGen(fetchImpl: typeof fetch): number {
  return mutationGenByFetch.get(fetchImpl) ?? 0
}

function bumpMutationGenFor(fetchImpl: typeof fetch): void {
  mutationGenByFetch.set(fetchImpl, currentMutationGen(fetchImpl) + 1)
  // Drop in-flight pre-mutation GET flights so post-mutation reads start fresh,
  // but preserve ETag entries: every subsequent GET still revalidates against
  // the server via `If-None-Match` (getting 200 on mutated resources and 304 on
  // unchanged ones).
  inflightGetsByFetch.get(fetchImpl)?.clear()
}

function inflightMapFor(fetchImpl: typeof fetch): Map<string, SharedGetFlight> {
  let map = inflightGetsByFetch.get(fetchImpl)
  if (!map) {
    map = new Map()
    inflightGetsByFetch.set(fetchImpl, map)
  }
  return map
}

function etagCacheFor(fetchImpl: typeof fetch): Map<string, EtagCacheEntry> {
  let map = etagCacheByFetch.get(fetchImpl)
  if (!map) {
    map = new Map()
    etagCacheByFetch.set(fetchImpl, map)
  }
  return map
}

function putEtagEntry(fetchImpl: typeof fetch, key: string, entry: EtagCacheEntry): void {
  const map = etagCacheFor(fetchImpl)
  map.delete(key)
  map.set(key, entry)
  if (map.size > ETAG_CACHE_MAX_ENTRIES) {
    const oldest = map.keys().next().value
    if (oldest !== undefined) map.delete(oldest)
  }
}

function headerSignature(headers: Record<string, string>): string {
  const keys = Object.keys(headers).sort()
  let out = ''
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i]!
    out += `${k.toLowerCase()}=${headers[k]!}\0`
  }
  return out
}

function hasHeaderCI(headers: Record<string, string> | undefined, targetLower: string): boolean {
  if (!headers) return false
  for (const key of Object.keys(headers)) {
    if (key.toLowerCase() === targetLower) return true
  }
  return false
}

export function classifyHttpError(status: number, body: unknown): ApiError {
  let code: string | null = null
  let message = `HTTP ${status}`
  let field: string | undefined

  if (isRecord(body)) {
    if (isRecord(body.error)) {
      if (typeof body.error.code === 'string') code = body.error.code
      if (typeof body.error.message === 'string') message = body.error.message
      if (typeof body.error.field === 'string') field = body.error.field
    } else {
      // Beside a `message`, `error` is a short title ("Too Many Requests").
      if (typeof body.message === 'string') message = body.message
      else if (typeof body.error === 'string') message = body.error
      if (typeof body.code === 'string') code = body.code
    }
  }

  const bodyField = body !== null && body !== undefined ? { body } : {}

  if (status === 401) {
    return { kind: 'unauthorized', status, code, message, retryable: false, field, ...bodyField }
  }
  if (status === 403) {
    // Login_routes.session_refused is emitted before the requested operation.
    // A sentence, or conflicting codes across envelopes, cannot attest to that.
    const conflicting = isRecord(body) && isRecord(body.error) && 'code' in body && body.code !== code
    const isCsrf = !conflicting && (code === 'csrf_invalid' || code === 'csrf_missing')
    return { kind: isCsrf ? 'csrf_rejected' : 'forbidden', status, code, message, retryable: false, field, ...bodyField }
  }
  if (status === 404) {
    return { kind: 'not_found', status, code, message, retryable: false, field, ...bodyField }
  }
  if (status === 409) {
    return { kind: 'conflict_cas', status, code, message, retryable: false, field, ...bodyField }
  }
  if (status >= 400 && status < 500) {
    return { kind: 'validation', status, code, message, retryable: false, field, ...bodyField }
  }
  return { kind: 'server', status, code, message, retryable: status >= 500, field, ...bodyField }
}

/**
 * The failure of an answer that is not a success. A `server_booting` refusal
 * also tells the shell the server is starting, so it can say so once instead
 * of every tab printing the refusal.
 */
function httpFailure(status: number, body: unknown): ApiError {
  const booting = decodeBootingRefusal(status, body)
  if (booting === null) return classifyHttpError(status, body)
  setServerBoot(booting)
  return {
    kind: 'server',
    status,
    code: SERVER_BOOTING_CODE,
    message: SERVER_BOOTING_MESSAGE,
    retryable: true,
    body,
  }
}

/** Inspect member names before a duplicate can change a receipt, or turn a
 * refusal into permission to repeat a write. This also applies to uploads. */
export async function readWriteJson(response: Response): Promise<unknown> {
  return parseUniqueJson(await response.text())
}

/** Why the server turned a request down whose success would have been a stream. */
export async function streamRefusal(response: Response): Promise<ApiError> {
  const body = await readWriteJson(response).catch(() => null)
  return httpFailure(response.status, body)
}

export function unwrapV2Envelope<T>(raw: unknown): Result<T, ApiError> {
  if (!isRecord(raw)) {
    return err(decodeFailed('Expected V2 JSON object', 'invalid_envelope'))
  }
  if (isRecord(raw.error)) {
    const code = typeof raw.error.code === 'string' ? raw.error.code : 'v2_error'
    const message = typeof raw.error.message === 'string' ? raw.error.message : 'Server error'
    const field = typeof raw.error.field === 'string' ? raw.error.field : undefined
    const kind: ApiErrorKind = code === 'conflict_cas' ? 'conflict_cas'
      : code === 'unauthorized' ? 'unauthorized'
      : code === 'not_found' ? 'not_found'
      : code === 'store_unavailable' ? 'server'
      : 'validation'
    return err({ kind, status: null, code, message, retryable: kind === 'server', field })
  }
  if (!('data' in raw)) {
    return err(decodeFailed('V2 envelope missing data field', 'missing_data'))
  }
  return ok(raw.data as T)
}

export function unwrapOkData<T>(raw: unknown): Result<T, ApiError> {
  if (!isRecord(raw) || typeof raw.ok !== 'boolean') {
    return err(decodeFailed('Expected { ok, data } object', 'invalid_ok_envelope'))
  }
  if (!raw.ok) {
    return err({
      kind: 'validation',
      status: 200,
      code: typeof raw.code === 'string' ? raw.code : 'not_ok',
      message: typeof raw.error === 'string' ? raw.error : 'Request failed',
      retryable: false,
    })
  }
  return ok(raw.data as T)
}

function buildHeaders(
  method: HttpMethod,
  hasBody: boolean,
  extra?: Record<string, string>,
): Record<string, string> {
  const headers: Record<string, string> = {
    Accept: 'application/json',
    ...extra,
  }
  if (hasBody && !('Content-Type' in headers)) {
    headers['Content-Type'] = 'application/json'
  }
  const session = authSession.peek()
  if (session.kind === 'signed_in' && UNSAFE_METHODS.has(method)) {
    const csrf = getActiveCsrfToken()
    if (csrf) headers[SESSION_CSRF_HEADER] = csrf
  }
  return headers
}

/** The same session and CSRF policy as JSON mutations, without a retry of
 * the POST when an SSE stream is interrupted. */
export function ssePostHeaders(hasJsonBody: boolean) {
  return buildHeaders('POST', hasJsonBody, { Accept: 'text/event-stream' })
}

function decodeWirePayload<T>(
  status: number,
  parsedBody: unknown,
  opts: ApiRequestOptions<T>,
  observerInstance: string | null,
  headers: Pick<Headers, 'get'>,
): Result<T, ApiError> {
  let payload: unknown = parsedBody
  if (opts.envelope === 'v2') {
    const unwrapped = unwrapV2Envelope<unknown>(parsedBody)
    if (!unwrapped.ok) return unwrapped
    payload = unwrapped.value
  } else if (opts.envelope === 'ok_data') {
    const unwrapped = unwrapOkData<unknown>(parsedBody)
    if (!unwrapped.ok) return unwrapped
    payload = unwrapped.value
  }

  if (opts.decode) {
    try {
      return ok(opts.decode(payload, status, observerInstance, headers))
    } catch (cause) {
      return err({
        kind: 'decode',
        status,
        code: 'schema_drift',
        message: cause instanceof Error ? cause.message : String(cause),
        retryable: false,
        cause,
      })
    }
  }
  return ok(payload as T)
}

export function apiRequest<T>(opts: ApiRequestOptions<T>): Promise<Result<T, ApiError>> {
  const method = opts.method ?? 'GET'
  return method === 'GET'
    ? executeRequest<T>({ ...opts, method, kind: 'shared-get' })
    : executeRequest<T>({ ...opts, method, kind: 'mutation' })
}

type IndependentRead =
  // A receipt read that may authorize another POST cannot accept duplicate JSON keys.
  | { method: 'GET'; path: string; cache: 'no-store'; uniqueJson?: true }
  | { method: 'POST'; path: string; body: unknown; cache?: RequestCache }

type Transfer<T> = ApiRequestOptions<T> & (
  | { kind: 'shared-get'; method: 'GET'; bodyFormat?: 'auto' | 'text' }
  | ({ kind: 'independent-read' } & IndependentRead)
  | { kind: 'logout'; method: 'POST'; path: typeof SESSION_LOGOUT_PATH }
  | { kind: 'mutation'; method: Exclude<HttpMethod, 'GET'>; readBody?: (response: Response, signal: AbortSignal) => Promise<T> }
)

async function executeRequest<T>(opts: Transfer<T>): Promise<Result<T, ApiError>> {
  const readMutationBody = opts.kind === 'mutation' ? opts.readBody : undefined
  const getBodyFormat = opts.kind === 'shared-get' ? opts.bodyFormat ?? 'auto' : 'auto'
  const { method } = opts
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  const controller = new AbortController()

  const onCallerAbort = () => controller.abort(opts.signal?.reason)
  if (opts.signal) {
    if (opts.signal.aborted) {
      return err({ kind: 'aborted', status: null, code: null, message: 'Request aborted', retryable: false })
    }
    opts.signal.addEventListener('abort', onCallerAbort, { once: true })
  }

  const unsubEpoch = sessionEpoch.subscribe((epoch) => {
    if (epoch !== startEpoch) {
      controller.abort('epoch_stale')
    }
  })

  // Shared in-flight GET coalescing + ETag 304 response reuse (epoch- and header-scoped).
  const executeCoalescedGet = async (): Promise<Result<T, ApiError>> => {
    if (!isEpochCurrent(startEpoch)) {
      return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Session epoch changed', retryable: false })
    }
    if (controller.signal.aborted) {
      return err({ kind: 'aborted', status: null, code: null, message: 'Request aborted', retryable: false })
    }

    const startScopeGen = syncOriginScope()
    const startAuthScope = authSessionScopeKey(authSession.peek())
    const startPermRev = currentPermissionRevision()
    const baseHeaders = buildHeaders('GET', false, opts.headers)
    const resolvedUrl = resolveWorkspaceUrl(opts.path)
    const hdrSig = getBodyFormat + '\0' + headerSignature(baseHeaders)
    const etagEligible = opts.cache !== 'no-store' && !hasHeaderCI(opts.headers, 'if-none-match')
    const etagKey = `${lastObservedOrigin}\0e=${startEpoch}\0${startAuthScope}\0p=${startPermRev}\0${resolvedUrl}\0${hdrSig}`

    const flightGen = currentMutationGen(fetchImpl)
    const flightKey = `${startEpoch}\0${startScopeGen}\0${startAuthScope}\0p=${startPermRev}\0${flightGen}\0${resolvedUrl}\0${opts.cache ?? ''}\0${hdrSig}`
    const flights = inflightMapFor(fetchImpl)
    let flight = flights.get(flightKey)
    if (flight && flight.controller.signal.aborted) {
      flights.delete(flightKey)
      flight = undefined
    }
    if (!flight) {
      const flightController = new AbortController()
      const unsubFlightEpoch = sessionEpoch.subscribe((epoch) => {
        if (epoch !== startEpoch) {
          if (flights.get(flightKey)?.controller === flightController) {
            flights.delete(flightKey)
          }
          flightController.abort('epoch_stale')
        }
      })
      const cachedEtag = etagEligible ? etagCacheFor(fetchImpl).get(etagKey) : undefined
      const validCachedEtag =
        cachedEtag
        && cachedEtag.epoch === startEpoch
        && cachedEtag.scopeGen === startScopeGen
        && cachedEtag.authScope === startAuthScope
        && cachedEtag.permissionRevision === startPermRev
          ? cachedEtag
          : undefined
      const wireHeaders = validCachedEtag
        ? { ...baseHeaders, 'If-None-Match': validCachedEtag.etag }
        : baseHeaders
      const init: RequestInit = {
        method: 'GET',
        credentials: 'same-origin',
        headers: wireHeaders,
        signal: flightController.signal,
        ...(opts.cache && { cache: opts.cache }),
      }

      const promise = (async (): Promise<Result<RawGetOutcome, ApiError>> => {
        try {
          let response: Response
          try {
            response = await fetchImpl(resolvedUrl, init)
          } catch (cause) {
            if (!isEpochCurrent(startEpoch)) {
              return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Session epoch changed', retryable: false, cause })
            }
            if (flightController.signal.aborted) {
              return err({ kind: 'aborted', status: null, code: null, message: 'Request aborted', retryable: false, cause })
            }
            return err({
              kind: 'network',
              status: null,
              code: 'network_error',
              message: cause instanceof Error ? cause.message : String(cause),
              retryable: true,
              cause,
            })
          }

          if (!isEpochCurrent(startEpoch) || currentPermissionRevision() !== startPermRev) {
            return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Dropped stale response after epoch change', retryable: false })
          }

          if (response.status === 304 && validCachedEtag) {
            if (syncOriginScope() !== startScopeGen) {
              etagCacheByFetch.get(fetchImpl)?.delete(etagKey)
              return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Dropped 304 response after auth scope change', retryable: false })
            }
            const responseEtag = response.headers.get('etag')
            if (responseEtag !== null && !weakEntityTagMatches(responseEtag, validCachedEtag.etag)) {
              etagCacheByFetch.get(fetchImpl)?.delete(etagKey)
              return err(decodeFailed('304 response ETag did not match cached validator', 'etag_mismatch'))
            }
            const responseInstance = response.headers.get(OBSERVER_INSTANCE_HEADER)
            if (
              responseInstance !== null
              && validCachedEtag.observerInstance !== null
              && responseInstance !== validCachedEtag.observerInstance
            ) {
              etagCacheByFetch.get(fetchImpl)?.delete(etagKey)
              return err(decodeFailed('304 response observer instance changed', 'observer_instance_mismatch'))
            }
            if (hasNoStoreDirective(response.headers)) {
              etagCacheByFetch.get(fetchImpl)?.delete(etagKey)
            } else if (
              currentMutationGen(fetchImpl) === flightGen
              && syncOriginScope() === startScopeGen
              && currentPermissionRevision() === startPermRev
            ) {
              putEtagEntry(fetchImpl, etagKey, validCachedEtag)
            }
            return ok({
              headers: response.headers,
              observerInstance: validCachedEtag.observerInstance,
              status: validCachedEtag.status,
              ok: true,
              parsedBody: validCachedEtag.parsedBody,
              fromCache304: true,
            })
          }

          let parsedBody: unknown = null
          if (response.status !== 204 && response.status !== 304) {
            const contentType = response.headers.get('content-type') ?? ''
            try {
              parsedBody = (!response.ok || getBodyFormat === 'auto') && (contentType.includes('application/json') || contentType === '')
                ? await response.json()
                : await response.text()
            } catch (cause) {
              if (!isEpochCurrent(startEpoch)) {
                return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Session epoch changed', retryable: false, cause })
              }
              if (flightController.signal.aborted) {
                return err({ kind: 'aborted', status: null, code: null, message: 'Request aborted', retryable: false, cause })
              }
              if (!response.ok) {
                return err(classifyHttpError(response.status, null))
              }
              return err({
                kind: 'decode',
                status: response.status,
                code: 'invalid_json',
                message: 'Failed to parse JSON response',
                retryable: false,
                cause,
              })
            }
          }

          if (!isEpochCurrent(startEpoch)) {
            return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Dropped stale response after epoch change', retryable: false })
          }

          if (
            response.ok
            && etagEligible
            && currentMutationGen(fetchImpl) === flightGen
            && syncOriginScope() === startScopeGen
            && currentPermissionRevision() === startPermRev
          ) {
            const responseEtag = response.headers.get('etag')
            if (
              responseEtag
              && isValidSingleEntityTag(responseEtag)
              && !hasNoStoreDirective(response.headers)
            ) {
              putEtagEntry(fetchImpl, etagKey, {
                epoch: startEpoch,
                scopeGen: startScopeGen,
                authScope: startAuthScope,
                permissionRevision: startPermRev,
                etag: responseEtag.trim(),
                observerInstance: response.headers.get(OBSERVER_INSTANCE_HEADER),
                parsedBody,
                status: response.status,
              })
            } else {
              etagCacheByFetch.get(fetchImpl)?.delete(etagKey)
            }
          } else if (response.status === 401 || response.status === 403) {
            etagCacheByFetch.get(fetchImpl)?.delete(etagKey)
          }

          return ok({
            status: response.status,
            ok: response.ok,
            parsedBody,
            observerInstance: response.headers.get(OBSERVER_INSTANCE_HEADER),
            headers: response.headers,
            fromCache304: false,
          })
        } finally {
          unsubFlightEpoch()
          if (flights.get(flightKey)?.controller === flightController) {
            flights.delete(flightKey)
          }
        }
      })()

      flight = { controller: flightController, refCount: 0, promise }
      flights.set(flightKey, flight)
    }

    flight.refCount += 1
    let detached = false
    const detachFlight = (abortIfEmpty: boolean, reason?: unknown): void => {
      if (detached) return
      detached = true
      flight!.refCount -= 1
      if (abortIfEmpty && flight!.refCount <= 0) {
        if (flights.get(flightKey) === flight) {
          flights.delete(flightKey)
        }
        flight!.controller.abort(reason)
      }
    }

    const timeoutMs = opts.timeoutMs ?? 0
    let timeoutTimer: ReturnType<typeof setTimeout> | null = null
    let onAbortWait: (() => void) | null = null

    try {
      const waitRace = new Promise<Result<RawGetOutcome, ApiError>>((resolve) => {
        onAbortWait = () => {
          detachFlight(true, controller.signal.reason)
          if (!isEpochCurrent(startEpoch)) {
            resolve(err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Session epoch changed', retryable: false }))
          } else {
            resolve(err({ kind: 'aborted', status: null, code: null, message: 'Request aborted', retryable: false }))
          }
        }
        if (controller.signal.aborted) {
          onAbortWait()
          return
        }
        controller.signal.addEventListener('abort', onAbortWait, { once: true })
        if (timeoutMs > 0) {
          timeoutTimer = setTimeout(() => {
            detachFlight(true, 'timeout')
            resolve(err(requestTimeoutError(timeoutMs)))
          }, timeoutMs)
        }
      })

      const rawResult = await Promise.race([flight.promise, waitRace])
      if (!isEpochCurrent(startEpoch)) {
        return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Dropped stale response after epoch change', retryable: false })
      }
      if (!rawResult.ok) return rawResult
      const outcome = rawResult.value
      if (!outcome.ok) {
        return err(httpFailure(outcome.status, outcome.parsedBody))
      }
      return decodeWirePayload(outcome.status, outcome.parsedBody, opts, outcome.observerInstance, outcome.headers)
    } finally {
      if (timeoutTimer !== null) clearTimeout(timeoutTimer)
      if (onAbortWait !== null) controller.signal.removeEventListener('abort', onAbortWait)
      detachFlight(false)
    }
  }

  const executeOnce = async (): Promise<Result<T, ApiError>> => {
    if (!isEpochCurrent(startEpoch)) {
      return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Session epoch changed', retryable: false })
    }
    if (controller.signal.aborted) {
      return err({ kind: 'aborted', status: null, code: null, message: 'Request aborted', retryable: false })
    }

    const timeoutMs = opts.timeoutMs ?? 0
    const attemptController = new AbortController()
    let timedOut = false
    const onParentAbort = () => attemptController.abort(controller.signal.reason)
    controller.signal.addEventListener('abort', onParentAbort, { once: true })

    let timeoutTimer: ReturnType<typeof setTimeout> | null = null
    const deadlinePromise = new Promise<never>((_resolve, reject) => {
      const onAttemptAbort = () => {
        reject(new Error(timedOut ? requestTimeoutError(timeoutMs).message : 'Request aborted'))
      }
      attemptController.signal.addEventListener('abort', onAttemptAbort, { once: true })
      if (timeoutMs > 0) {
        timeoutTimer = setTimeout(() => {
          timedOut = true
          attemptController.abort('timeout')
        }, timeoutMs)
      }
    })
    // Prevent unhandled rejection when request finishes before abort/timeout
    deadlinePromise.catch(() => {})

    const hasBody = opts.body !== undefined
    const init: RequestInit = {
      method,
      credentials: 'same-origin',
      headers: buildHeaders(method, hasBody, opts.headers),
      signal: attemptController.signal,
      ...(opts.cache && { cache: opts.cache }),
      ...(hasBody ? { body: typeof opts.body === 'string' ? opts.body : JSON.stringify(opts.body) } : {}),
    }

    try {
      let response: Response
      try {
        response = await Promise.race([
          fetchImpl(resolveWorkspaceUrl(opts.path), init),
          deadlinePromise,
        ])
      } catch (cause) {
        if (!isEpochCurrent(startEpoch)) {
          return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Session epoch changed', retryable: false, cause })
        }
        if (timedOut) return err(requestTimeoutError(timeoutMs, 'request', cause))
        if (attemptController.signal.aborted || controller.signal.aborted) {
          return err({ kind: 'aborted', status: null, code: null, message: 'Request aborted', retryable: false, cause })
        }
        return err({
          kind: 'network',
          status: null,
          code: 'network_error',
          message: cause instanceof Error ? cause.message : String(cause),
          retryable: true,
          cause,
        })
      }

      if (!isEpochCurrent(startEpoch)) {
        return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Dropped stale response after epoch change', retryable: false })
      }

      let parsedBody: unknown = null
      if (response.status !== 204 || (response.ok && readMutationBody)) {
        const contentType = response.headers.get('content-type') ?? ''
        try {
          const json = contentType.includes('application/json') || contentType === ''
          const requireUnique = opts.kind === 'mutation' || opts.kind === 'logout'
            || (opts.kind === 'independent-read' && opts.method === 'GET' && opts.uniqueJson)
          const bodyRead = response.ok && readMutationBody
            ? readMutationBody(response, attemptController.signal)
            : !json ? response.text()
            : requireUnique ? readWriteJson(response)
            : response.json()
          parsedBody = await Promise.race([
            bodyRead,
            deadlinePromise,
          ])
        } catch (cause) {
          if (!isEpochCurrent(startEpoch)) {
            return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Session epoch changed', retryable: false, cause })
          }
          if (timedOut) return err(requestTimeoutError(timeoutMs, 'body', cause))
          if (attemptController.signal.aborted || controller.signal.aborted) {
            return err({ kind: 'aborted', status: null, code: null, message: 'Request aborted', retryable: false, cause })
          }
          if (!response.ok) {
            return err(classifyHttpError(response.status, null))
          }
          return err({
            kind: 'decode',
            status: response.status,
            code: readMutationBody ? 'response_read_failed' : 'invalid_json',
            message: readMutationBody ? 'Failed to read response body' : 'Failed to parse JSON response',
            retryable: false,
            cause,
          })
        }
      }

      if (!isEpochCurrent(startEpoch)) {
        return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Dropped stale response after epoch change', retryable: false })
      }

      if (!response.ok) {
        return err(httpFailure(response.status, parsedBody))
      }

      return decodeWirePayload(
        response.status, parsedBody, opts, response.headers.get(OBSERVER_INSTANCE_HEADER), response.headers,
      )
    } finally {
      // The server can commit even if the reply is lost or unreadable. A
      // reconciliation GET must never join a read from before this attempt.
      if ((opts.kind === 'mutation' || opts.kind === 'logout') && isEpochCurrent(startEpoch)) {
        bumpMutationGenFor(fetchImpl)
      }
      if (timeoutTimer !== null) clearTimeout(timeoutTimer)
      controller.signal.removeEventListener('abort', onParentAbort)
    }
  }

  try {
    const prevCsrf = method === 'GET' ? null : getActiveCsrfToken()
    let result = opts.kind === 'shared-get' ? await executeCoalescedGet() : await executeOnce()
    if (
      !result.ok
      && result.error.kind === 'csrf_rejected'
      && UNSAFE_METHODS.has(method)
      && authSession.peek().kind === 'signed_in'
      && isEpochCurrent(startEpoch)
    ) {
      const refreshed = await refreshSessionCsrf(fetchImpl)
      if (refreshed && refreshed !== prevCsrf && isEpochCurrent(startEpoch)) {
        result = await executeOnce()
      }
    }
    if (
      !result.ok
      // signOut checks the session after both 204 and 401. A second
      // whoami here can retire that check before it reports the result.
      && (result.error.kind === 'forbidden' || (result.error.kind === 'unauthorized' && opts.kind !== 'logout'))
      && authSession.peek().kind === 'signed_in'
      && isEpochCurrent(startEpoch)
      && opts.path !== '/auth/session'
      && opts.path !== '/api/v1/auth/whoami'
    ) {
      recheckSession(fetchImpl)
    }
    return result
  } finally {
    unsubEpoch()
    if (opts.signal) opts.signal.removeEventListener('abort', onCallerAbort)
  }
}

export function postLogout(fetchImpl?: typeof fetch): Promise<Result<null, ApiError>> {
  return executeRequest<null>({ kind: 'logout', method: 'POST', path: SESSION_LOGOUT_PATH, fetchImpl })
}

export function apiGet<T>(
  path: string,
  opts: Omit<ApiRequestOptions<T>, 'method' | 'path' | 'body'> & { readonly bodyFormat?: 'auto' | 'text' } = {},
): Promise<Result<T, ApiError>> {
  return executeRequest<T>({ ...opts, method: 'GET', path, kind: 'shared-get' })
}

/** A private GET or a query too large for a URL. A read sent by POST
 * still follows POST header and retry rules. Its answer changes no data,
 * so other readers can keep their pending GETs and validators. */
export function apiReadOnce<T>(
  request: IndependentRead,
  options: Pick<ApiRequestOptions<T>, 'headers' | 'signal' | 'timeoutMs' | 'fetchImpl' | 'decode'> = {},
): Promise<Result<T, ApiError>> {
  return executeRequest<T>({ ...options, ...request, kind: 'independent-read' })
}

export function apiGetV2<T>(
  path: string,
  opts: Omit<ApiRequestOptions<T>, 'method' | 'path' | 'body' | 'envelope'> = {},
): Promise<Result<T, ApiError>> {
  return apiRequest<T>({ ...opts, method: 'GET', path, envelope: 'v2' })
}

export function apiMutate<T>(
  method: Exclude<HttpMethod, 'GET'>,
  path: string,
  body?: unknown,
  opts: Omit<ApiRequestOptions<T>, 'method' | 'path' | 'body'> = {},
): Promise<Result<T, ApiError>> {
  return apiRequest<T>({ ...opts, method, path, body })
}

/** One POST with a streamed reply. Keep the session, CSRF gate and abort
 * signal through the last byte. Never reconnect a successful POST. */
export function apiPostStream<T>(
  path: string,
  body: unknown,
  signal: AbortSignal,
  readBody: (response: Response, signal: AbortSignal) => Promise<T>,
): Promise<Result<T, ApiError>> {
  return executeRequest<T>({
    method: 'POST', path, body, kind: 'mutation', signal, readBody,
    headers: { Accept: 'text/event-stream' }, cache: 'no-store',
  })
}

/** Read a successful mutation's wire representation when the protocol negotiates its media type. */
export function apiMutateText(
  method: Exclude<HttpMethod, 'GET'>,
  path: string,
  body: unknown,
  opts: Pick<ApiRequestOptions<unknown>, 'headers' | 'signal' | 'timeoutMs'> = {},
): Promise<Result<{ status: number; contentType: string | null; text: string }, ApiError>> {
  return executeRequest({
    ...opts, method, path, body, kind: 'mutation',
    readBody: async response => ({
      status: response.status,
      contentType: response.headers.get('content-type'),
      text: await response.text(),
    }),
  })
}

export function apiMutateV2<T>(
  method: Exclude<HttpMethod, 'GET'>,
  path: string,
  body?: unknown,
  opts: Omit<ApiRequestOptions<T>, 'method' | 'path' | 'body' | 'envelope'> = {},
): Promise<Result<T, ApiError>> {
  return apiRequest<T>({ ...opts, method, path, body, envelope: 'v2' })
}
