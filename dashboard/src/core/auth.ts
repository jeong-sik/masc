/**
 * Core Auth Session, Capability-Gated Bootstrap, Monotonic Epoch Fence & Workspace Registry.
 *
 * Invariants:
 * - A valid browser session can be refused workspace access. It has no active role or CSRF capability.
 * - `/health` accepts an absent or `"Multi_account"` account mode. Unsupported modes are unavailable.
 * - `/auth/session` authenticates with a same-origin browser cookie and supplies the CSRF token.
 *   The Dashboard ignores `?token=` URL parameters.
 * - `/api/v1/auth/whoami`: strict closed `UserRole = 'admin' | 'worker' | 'player'` (unknown roles
 *   fail closed; `player` holds only `CanPlayMachine` and is denied workspace/admin access).
 * - Loopback `POST /api/v1/auth/local-login`: exchanges `local-operator.key` (`{"key": "..."}`) for
 *   an HttpOnly session cookie without bearer tokens or Web Storage secrets.
 * - Monotonic `sessionEpoch` increments on every Account change, Role change, Workspace switch, or
 *   sign-out so in-flight reads and HITL actions fail closed when stale.
 * - Cross-tab storage/visibility detection catches account switches across tabs.
 * - `pagehide` wipes transient in-memory secrets cleanly.
 */

import { batch, computed, signal } from '@preact/signals-react'
import { readObserverCursor, type ObserverCursor } from '../lib/observer-protocol'
import { asNonEmptyString } from '../lib/json-coerce'

export type UserRole = 'admin' | 'worker' | 'player'

export interface AuthMethods {
  readonly google: boolean
  readonly github: boolean
  readonly local_operator: boolean
}

export interface WorkspaceTarget {
  readonly id: string
  readonly label: string
  readonly baseUrl?: string
  readonly workspaceRoot?: string
}

export type AuthSession =
  | { readonly kind: 'probing' }
  | {
      readonly kind: 'signed_out'
      readonly authMethods: AuthMethods
    }
  | {
      readonly kind: 'access_denied'
      /** Only for detecting a switch before retry or logout. Consumers
       * use the presence of accountId to scope signed-in content. */
      readonly lastAccountId: string
      readonly authMethods: AuthMethods
    }
  | {
      readonly kind: 'signed_in'
      readonly accountId: string
      readonly email: string | null
      readonly displayName: string
      readonly role: UserRole
      readonly csrfToken: string
      readonly authMethods: AuthMethods
      readonly workspaceId: string
      readonly contentAccess?: 'shared_read_only'
    }
  | {
      readonly kind: 'account_changed'
      readonly previousAccountId: string | null
      readonly nextAccountId: string
      readonly authMethods: AuthMethods
    }
  | {
      readonly kind: 'unavailable'
      readonly reason: string
    }

const ACCOUNT_MARKER_STORAGE_KEY = 'masc.core.account_marker'
export const SESSION_CSRF_HEADER = 'x-masc-csrf-token'
const DEFAULT_BOOTSTRAP_TIMEOUT_MS = 12_000
const RECHECK_COOLDOWN_MS = 5_000
const DEFAULT_AUTH_METHODS: AuthMethods = Object.freeze({
  google: false,
  github: false,
  local_operator: false,
})

// Volatile in-memory CSRF secret — wiped on pagehide / sign-out / epoch change.
let activeCsrfToken: string | null = null
let lastRecheckAt = 0
let recheckInFlight: Promise<void> | null = null

export const authSession = signal<AuthSession>({ kind: 'probing' })
export const sessionEpoch = signal<number>(1)
export const workspaceTargets = signal<readonly WorkspaceTarget[]>([
  { id: 'default', label: 'Default Workspace' },
])
export const activeWorkspaceId = signal<string>('default')

export const isAuthenticated = computed<boolean>(() => authSession.value.kind === 'signed_in')

/**
 * Fail-closed admin capability check:
 * - Admits ONLY `signed_in` sessions with `role === 'admin'`.
 * - ALL `worker`, `player`, unauthenticated, probing, unavailable, and `account_changed` states return `false`.
 */
export function canAccessAdmin(session: AuthSession): boolean {
  return session.kind === 'signed_in' && session.role === 'admin'
}

/**
 * Checks whether the current session may access member workspace routes and
 * `Workspace_read` / `CanReadState` endpoints (`/pulse`, `/work`, `/knowledge`,
 * `/keepers`, `/runtime`, observer SSE, HITL queues).
 * - `signed_in`: allowed for `'admin'` and `'worker'`; strictly denied for `'player'`
 *   (`Player` holds only `CanPlayMachine`).
 * - All unauthenticated / probing / unavailable / account_changed states: denied.
 */
export function canAccessMemberWorkspace(session: AuthSession): boolean {
  return session.kind === 'signed_in' && (session.role === 'admin' || session.role === 'worker')
}

export function isSharedWorkspaceReadOnly(session: AuthSession): boolean {
  return session.kind === 'signed_in' && session.contentAccess === 'shared_read_only'
}

/** For write operations absent from the shared account server's route table. */
export function canWriteWorkspaceContent(session: AuthSession): boolean {
  return canAccessMemberWorkspace(session) && !isSharedWorkspaceReadOnly(session)
}

export function canManageWorkspaceContent(session: AuthSession): boolean {
  return canAccessAdmin(session) && !isSharedWorkspaceReadOnly(session)
}

export function currentSessionEpoch(): number {
  return sessionEpoch.peek()
}

export function isEpochCurrent(epoch: number): boolean {
  return sessionEpoch.peek() === epoch
}

export function bumpSessionEpoch(): number {
  clearBootstrapHandoffs()
  const next = sessionEpoch.peek() + 1
  sessionEpoch.value = next
  return next
}

interface BootstrapHealthHandoff {
  readonly epoch: number
  readonly payload: Record<string, unknown>
  readonly capturedAt: number
}

const BOOTSTRAP_HANDOFF_TTL_MS = 5_000
let bootstrapHealthHandoff: BootstrapHealthHandoff | null = null

interface BootstrapObserverCursorHandoff {
  readonly epoch: number
  readonly cursor: ObserverCursor
}

let bootstrapObserverCursorHandoff: BootstrapObserverCursorHandoff | null = null

function clearBootstrapHandoffs(): void {
  bootstrapHealthHandoff = null
  bootstrapObserverCursorHandoff = null
}

/** One-shot handoff of the `/health` JSON parsed during `bootstrapAuthSession`. */
export function consumeBootstrapHealthPayload(epoch: number): Record<string, unknown> | null {
  const entry = bootstrapHealthHandoff
  if (!entry || entry.epoch !== epoch || Date.now() - entry.capturedAt > BOOTSTRAP_HANDOFF_TTL_MS) {
    return null
  }
  bootstrapHealthHandoff = null
  return entry.payload
}

/**
 * One-shot handoff of the observer stream position that `/api/v1/auth/whoami`
 * sent when `bootstrapAuthSession` committed `epoch`. The views of that epoch
 * read after the commit, so a stream resumed from this position replays every
 * change their reads could miss.
 */
export function consumeBootstrapObserverCursor(epoch: number): ObserverCursor | null {
  const entry = bootstrapObserverCursorHandoff
  bootstrapObserverCursorHandoff = null
  return entry !== null && entry.epoch === epoch ? entry.cursor : null
}

export function getActiveCsrfToken(): string | null {
  const s = authSession.peek()
  if (s.kind === 'signed_in') {
    return activeCsrfToken ?? s.csrfToken
  }
  return null
}

export function wipeTransientSecrets(): void {
  activeCsrfToken = null
}

export function registerWorkspaceTargets(targets: readonly WorkspaceTarget[]): void {
  const list = targets.length > 0 ? [...targets] : [{ id: 'default', label: 'Default Workspace' }]
  batch(() => {
    workspaceTargets.value = Object.freeze(list)
    if (!list.some((t) => t.id === activeWorkspaceId.peek())) {
      selectWorkspace(list[0]!.id)
    }
  })
}

export function selectWorkspace(workspaceId: string): boolean {
  const trimmed = workspaceId.trim()
  if (!trimmed || trimmed === activeWorkspaceId.peek()) return false
  batch(() => {
    activeWorkspaceId.value = trimmed
    bumpSessionEpoch()
    const cur = authSession.peek()
    if (cur.kind === 'signed_in') {
      authSession.value = { ...cur, workspaceId: trimmed }
    }
  })
  return true
}

// Stands in for the page's origin where there is no page (a server-side import, a test without a DOM).
const NO_PAGE_ORIGIN = 'http://same-origin.invalid'

/**
 * The path prefix a workspace `baseUrl` stands for, or `null` when it leads off this page's origin.
 * The URL parser decides, not the first characters: `/\host` and `/` followed by a tab or
 * newline and `/host` start like a path and resolve to another host.
 * A prefix that begins with `//` is refused as well. `/.//host` and `<this origin>//host` stay on this
 * origin, but their path, put in front of a request path, is a URL of its own that names `host`.
 */
export function sameOriginBasePath(baseUrl: string): string | null {
  const origin = typeof window !== 'undefined' && window.location?.origin ? window.location.origin : NO_PAGE_ORIGIN
  try {
    const parsed = new URL(baseUrl, origin)
    if (parsed.origin !== origin) return null
    const prefix = parsed.pathname.replace(/\/+$/, '')
    return prefix.startsWith('//') ? null : prefix
  } catch {
    return null
  }
}

/**
 * Resolves a dashboard API/SSE path against the active `WorkspaceTarget.baseUrl`
 * when configured as a same-origin path prefix (e.g. `"/ws/alpha"`).
 * A `baseUrl` that leads to another origin is refused fail-closed so same-origin
 * session cookies and CSRF headers are never leaked across origins.
 */
export function resolveWorkspaceUrl(path: string): string {
  const activeId = activeWorkspaceId.peek()
  const target = workspaceTargets.peek().find((t) => t.id === activeId)
  const rawBase = target?.baseUrl?.trim()
  if (!rawBase) return path

  const normalizedPath = path.startsWith('/') ? path : `/${path}`
  const prefix = sameOriginBasePath(rawBase)
  return prefix === null ? normalizedPath : `${prefix}${normalizedPath}`
}

function isSupportedAccountMode(raw: unknown): boolean {
  if (raw === undefined || raw === null) return true
  return raw === 'Multi_account' || raw === 'multi_account'
}

function parseAuthMethods(raw: unknown): AuthMethods {
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) return DEFAULT_AUTH_METHODS
  const rec = raw as Record<string, unknown>
  return Object.freeze({
    google: rec.google === true,
    github: rec.github === true,
    local_operator: rec.local_operator === true,
  })
}

function parseRole(raw: unknown): UserRole | null {
  const val = typeof raw === 'string' ? raw.trim().toLowerCase() : ''
  if (val === 'admin') return 'admin'
  if (val === 'worker') return 'worker'
  if (val === 'player') return 'player'
  return null
}

function readAccountMarker(): string | null {
  try {
    if (typeof localStorage === 'undefined') return null
    return asNonEmptyString(localStorage.getItem(ACCOUNT_MARKER_STORAGE_KEY))
  } catch {
    return null
  }
}

function writeAccountMarker(accountId: string | null): void {
  try {
    if (typeof localStorage === 'undefined') return
    if (accountId === null) localStorage.removeItem(ACCOUNT_MARKER_STORAGE_KEY)
    else localStorage.setItem(ACCOUNT_MARKER_STORAGE_KEY, accountId)
  } catch { /* storage unavailable */ }
}

interface AuthSessionWirePayload {
  readonly user_id?: unknown
  readonly expires_at_ms?: unknown
  readonly csrf_token?: unknown
  readonly reads_shared_source?: unknown
  readonly workspace_id?: unknown
}

interface AuthWhoamiWirePayload {
  readonly principal?: {
    readonly kind?: unknown
    readonly id?: unknown
  }
  readonly role?: unknown
  readonly binding?: unknown
  readonly workspace_id?: unknown
}

async function withBootstrapTimeout<T>(
  run: (signal?: AbortSignal) => Promise<T>,
  timeoutMs: number,
  cancelSignal?: AbortSignal,
): Promise<T> {
  if (typeof AbortController === 'undefined' || (timeoutMs <= 0 && !cancelSignal)) {
    return run()
  }
  const controller = new AbortController()
  let timer: ReturnType<typeof setTimeout> | undefined
  const onCancel = () => controller.abort()
  if (cancelSignal) {
    if (cancelSignal.aborted) controller.abort()
    else cancelSignal.addEventListener('abort', onCancel, { once: true })
  }
  try {
    const pending = run(controller.signal)
    if (timeoutMs <= 0) return await pending
    // A body reader may outlive the abort. Its late answer must never reach the session.
    const deadline = new Promise<never>((_, reject) => {
      timer = setTimeout(() => {
        const secs = Math.max(1, Math.round(timeoutMs / 1000))
        reject(new Error(`서버 응답 시간 초과 (${secs}초) — 서버가 일시적으로 바쁘거나 read_pool이 포화 상태일 수 있습니다.`))
        controller.abort()
      }, timeoutMs)
    })
    return await Promise.race([pending, deadline])
  } finally {
    if (timer !== undefined) clearTimeout(timer)
    if (cancelSignal) cancelSignal.removeEventListener('abort', onCancel)
  }
}

function fetchWithBootstrapTimeout(
  fetchImpl: typeof fetch,
  url: string,
  init: RequestInit,
  timeoutMs: number,
  cancelSignal?: AbortSignal,
): Promise<Response> {
  return withBootstrapTimeout(
    (signal) => fetchImpl(url, signal ? { ...init, signal } : init),
    timeoutMs,
    cancelSignal,
  )
}

type SessionProbe = Pick<Response, 'ok' | 'status' | 'headers'> & { readonly payload: unknown }

/** A refusal needs only its status. A successful probe needs its body within the same deadline. */
function readSessionProbe(
  fetchImpl: typeof fetch,
  path: '/auth/session' | '/api/v1/auth/whoami',
  timeoutMs: number,
  cancelSignal?: AbortSignal,
): Promise<SessionProbe> {
  return withBootstrapTimeout(async (signal) => {
    const response = await fetchImpl(path, {
      method: 'GET',
      credentials: 'same-origin',
      headers: { Accept: 'application/json' },
      signal,
    })
    const payload: unknown = response.ok ? await response.json().catch(() => null) : null
    return { ok: response.ok, status: response.status, headers: response.headers, payload }
  }, timeoutMs, cancelSignal)
}

async function readBrowserSession(
  fetchImpl: typeof fetch,
  authMethods: AuthMethods,
  previousAccountId: string | null,
  timeoutMs: number = DEFAULT_BOOTSTRAP_TIMEOUT_MS,
  isCurrent: () => boolean = () => true,
  prefetched?: {
    readonly sessionPromise: Promise<SessionProbe>
    readonly whoamiPromise?: Promise<SessionProbe>
    readonly startWhoami?: () => Promise<SessionProbe>
    readonly cancelWhoami?: () => void
  },
): Promise<AuthSession> {
  // 1. Live OCaml Server_login_http route: GET /auth/session
  //    -> { user_id, expires_at_ms, csrf_token [, reads_shared_source] }
  // 2. Live OCaml Auth_preview route: GET /api/v1/auth/whoami
  //    -> { principal: { kind: "human", id }, role: "admin" | "worker" | "player", binding }
  // Reuse prefetched probes started by bootstrapAuthSession; direct callers
  // (e.g. CSRF refresh after a 403) keep strict /auth/session -> /whoami order
  // so an expired or switched session never sends an extra /whoami probe.
  // A bootstrap that did not prefetch /whoami sends it through `startWhoami`
  // after /auth/session, so it keeps the answer it commits.
  const sessionPromise = prefetched?.sessionPromise ?? readSessionProbe(fetchImpl, '/auth/session', timeoutMs)
  let whoamiPromise = prefetched?.whoamiPromise ?? null
  // Prevent unhandled rejections if session fails before whoami is awaited.
  if (whoamiPromise) void whoamiPromise.catch(() => undefined)
  const cancelUnusedWhoami = () => {
    prefetched?.cancelWhoami?.()
  }

  let whoamiConsumed = false
  try {
    const res = await sessionPromise
    if (!isCurrent()) return authSession.peek()
    if (res.status === 401 || res.status === 403) {
      activeCsrfToken = null
      writeAccountMarker(null)
      return { kind: 'signed_out', authMethods }
    }
    if (!res.ok) {
      return { kind: 'unavailable', reason: `GET /auth/session failed (${res.status})` }
    }
    const sessionBody = res.payload as AuthSessionWirePayload | null
    const userId = asNonEmptyString(sessionBody?.user_id)
    const csrfToken = asNonEmptyString(sessionBody?.csrf_token)
    const rawShared = sessionBody?.reads_shared_source
    if (sessionBody === null || userId === null || csrfToken === null) {
      activeCsrfToken = null
      return { kind: 'unavailable', reason: 'GET /auth/session returned malformed payload' }
    }
    if (rawShared !== undefined && typeof rawShared !== 'boolean') {
      activeCsrfToken = null
      return { kind: 'unavailable', reason: 'GET /auth/session returned malformed reads_shared_source' }
    }

    if (previousAccountId !== null && previousAccountId !== userId) {
      activeCsrfToken = null
      writeAccountMarker(userId)
      return {
        kind: 'account_changed',
        previousAccountId,
        nextAccountId: userId,
        authMethods,
      }
    }

    if (whoamiPromise === null && prefetched?.startWhoami) {
      whoamiPromise = prefetched.startWhoami()
    }
    if (whoamiPromise === null) {
      whoamiPromise = readSessionProbe(fetchImpl, '/api/v1/auth/whoami', timeoutMs)
    }
    whoamiConsumed = true
    const whoRes = await whoamiPromise
    if (!isCurrent()) return authSession.peek()
    if (whoRes.status === 401) {
      activeCsrfToken = null
      writeAccountMarker(null)
      return { kind: 'signed_out', authMethods }
    }
    if (whoRes.status === 403) {
      activeCsrfToken = null
      writeAccountMarker(userId)
      return { kind: 'access_denied', lastAccountId: userId, authMethods }
    }
    if (!whoRes.ok) {
      activeCsrfToken = null
      return { kind: 'unavailable', reason: `GET /api/v1/auth/whoami failed (${whoRes.status})` }
    }
    const whoBody = whoRes.payload as AuthWhoamiWirePayload | null
    if (whoBody === null) {
      activeCsrfToken = null
      return { kind: 'unavailable', reason: 'GET /api/v1/auth/whoami returned malformed payload' }
    }
    const principalKind = whoBody.principal?.kind
    const principalId = asNonEmptyString(whoBody.principal?.id)
    if (principalKind !== 'human' || principalId === null) {
      activeCsrfToken = null
      return { kind: 'unavailable', reason: 'GET /api/v1/auth/whoami did not return a human principal' }
    }
    const role = parseRole(whoBody.role)
    if (role === null) {
      activeCsrfToken = null
      return { kind: 'unavailable', reason: 'GET /api/v1/auth/whoami returned unsupported role' }
    }
    if (principalId !== userId) {
      activeCsrfToken = null
      writeAccountMarker(principalId)
      return {
        kind: 'account_changed',
        previousAccountId: userId,
        nextAccountId: principalId,
        authMethods,
      }
    }

    if (!isCurrent()) return authSession.peek()
    activeCsrfToken = csrfToken
    const prevWorkspaceId = activeWorkspaceId.peek()
    const serverWorkspaceId = asNonEmptyString(whoBody.workspace_id) ?? asNonEmptyString(sessionBody.workspace_id)
    const workspaceId = serverWorkspaceId ?? prevWorkspaceId
    // Bootstrap commits its workspace with the session and stream position.
    // An earlier epoch notification would start a fresh stream without them.
    if (!prefetched && workspaceId !== prevWorkspaceId) {
      batch(() => {
        activeWorkspaceId.value = workspaceId
        bumpSessionEpoch()
      })
    }
    writeAccountMarker(userId)
    return {
      kind: 'signed_in',
      accountId: userId,
      email: null,
      displayName: userId,
      role,
      csrfToken,
      authMethods,
      workspaceId,
      ...(rawShared === true ? { contentAccess: 'shared_read_only' } : {}),
    }
  } finally {
    if (!whoamiConsumed) cancelUnusedWhoami()
  }
}

export interface BootstrapAuthOptions {
  readonly fetchImpl?: typeof fetch
  readonly timeoutMs?: number
}

export type LocalOperatorLoginResult =
  | { readonly ok: true; readonly session: Extract<AuthSession, { readonly kind: 'signed_in' }> }
  | { readonly ok: false; readonly error: string }

/**
 * Loopback-only local-operator sign-in via `POST /api/v1/auth/local-login`.
 * Exchanges the host `local-operator.key` (`{"key": "..."}`) for an HttpOnly
 * browser session cookie, then refreshes `authSession` via `bootstrapAuthSession`.
 * Stores zero bearer tokens in memory or Web Storage.
 */
export async function localOperatorLogin(
  rawKey: string,
  opts: BootstrapAuthOptions = {},
): Promise<LocalOperatorLoginResult> {
  const key = rawKey.trim()
  if (!key) {
    return { ok: false, error: '로컬 운영자 키를 입력해 주세요.' }
  }
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch
  const timeoutMs = opts.timeoutMs ?? DEFAULT_BOOTSTRAP_TIMEOUT_MS
  const startEpoch = currentSessionEpoch()

  try {
    const res = await fetchWithBootstrapTimeout(
      fetchImpl,
      resolveWorkspaceUrl('/api/v1/auth/local-login'),
      {
        method: 'POST',
        credentials: 'same-origin',
        headers: {
          Accept: 'application/json',
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ key }),
      },
      timeoutMs,
    )
    if (!isEpochCurrent(startEpoch)) {
      return { ok: false, error: '로그인 중 다른 인증 변경이 발생했습니다. 다시 시도하세요.' }
    }
    if (!res.ok) {
      let detail: string | null = null
      try {
        const parsed = (await res.json()) as { error?: unknown; message?: unknown } | null
        if (parsed && typeof parsed === 'object') {
          if (typeof parsed.error === 'string' && parsed.error.trim()) detail = parsed.error.trim()
          else if (typeof parsed.message === 'string' && parsed.message.trim()) detail = parsed.message.trim()
        }
      } catch { /* non-JSON error body */ }
      return {
        ok: false,
        error: detail ?? `로컬 운영자 로그인 실패 (HTTP ${res.status})`,
      }
    }
    const session = await bootstrapAuthSessionInternal({ fetchImpl, timeoutMs }, true)
    if (session.kind === 'signed_in') {
      return { ok: true, session }
    }
    return {
      ok: false,
      error: session.kind === 'unavailable'
        ? session.reason
        : '로그인 후 세션을 확인하지 못했습니다.',
    }
  } catch (error) {
    return {
      ok: false,
      error: error instanceof Error ? error.message : String(error),
    }
  }
}

/**
 * Capability-gated auth bootstrap:
 * 1. Reads `GET /health` to confirm supported server mode and advertised `auth_methods`.
 * 2. Reads `GET /auth/session` + `GET /api/v1/auth/whoami` with `credentials: 'same-origin'`.
 */
export async function bootstrapAuthSession(
  opts: BootstrapAuthOptions = {},
): Promise<AuthSession> {
  return bootstrapAuthSessionInternal(opts, false)
}

async function bootstrapAuthSessionInternal(
  opts: BootstrapAuthOptions,
  expectSession: boolean,
): Promise<AuthSession> {
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch
  const timeoutMs = opts.timeoutMs ?? DEFAULT_BOOTSTRAP_TIMEOUT_MS
  const prev = authSession.peek()
  const prevAccountId = prev.kind === 'signed_in' || prev.kind === 'access_denied' ? browserAccountId(prev) : null
  const epoch = currentSessionEpoch()
  const isCurrent = () => isEpochCurrent(epoch)

  const sessionCancel = typeof AbortController !== 'undefined' ? new AbortController() : null
  const whoamiCancel = typeof AbortController !== 'undefined' ? new AbortController() : null
  const prefetchWhoami = expectSession || prevAccountId !== null || readAccountMarker() !== null
  let handedOffToSessionReader = false

  try {
    // Launch /health and /auth/session concurrently (plus /api/v1/auth/whoami
    // when a session is already expected) so cold page loads over high-RTT
    // tunnels pay 1 round-trip instead of 3, while still validating results in
    // strict /health -> /auth/session -> /whoami order and avoiding extra 401
    // probes on signed-out browsers.
    const requestHealth = (credentials: RequestCredentials) => fetchWithBootstrapTimeout(
      fetchImpl,
      '/health',
      {
        method: 'GET',
        credentials,
        headers: { Accept: 'application/json' },
      },
      timeoutMs,
    )
    const healthPromise = requestHealth('same-origin')
    const sessionPromise = readSessionProbe(fetchImpl, '/auth/session', timeoutMs, sessionCancel?.signal)
    const requestWhoami = () => readSessionProbe(fetchImpl, '/api/v1/auth/whoami', timeoutMs, whoamiCancel?.signal)
    // The /whoami answer this bootstrap commits, prefetched or sent after
    // /auth/session, so the observer position beside it can be read.
    let whoamiPromise = prefetchWhoami ? requestWhoami() : undefined
    void sessionPromise.catch(() => undefined)
    if (whoamiPromise) void whoamiPromise.catch(() => undefined)

    let healthRes = await healthPromise
    if (!isCurrent()) return authSession.peek()
    if (healthRes.status === 401 || healthRes.status === 403) {
      // The server refuses the session cookie, an expired one for example,
      // before it answers this public route. It is up: ask without the cookie,
      // and /auth/session below says that nobody is signed in.
      healthRes = await requestHealth('omit')
      if (!isCurrent()) return authSession.peek()
    }
    if (!healthRes.ok) {
      const next: AuthSession = { kind: 'unavailable', reason: `GET /health failed (${healthRes.status})` }
      authSession.value = next
      return next
    }
    const rawHealth = await healthRes.json().catch(() => null)
    if (!isCurrent()) return authSession.peek()
    if (typeof rawHealth !== 'object' || rawHealth === null || Array.isArray(rawHealth)) {
      const next: AuthSession = { kind: 'unavailable', reason: 'GET /health returned malformed payload' }
      authSession.value = next
      return next
    }
    const health = rawHealth as Record<string, unknown>
    if (!isSupportedAccountMode(health.account_mode)) {
      const next: AuthSession = {
        kind: 'unavailable',
        reason: `Unsupported account_mode: ${String(health.account_mode)}`,
      }
      authSession.value = next
      return next
    }
    const authMethods = parseAuthMethods(health.auth_methods)
    handedOffToSessionReader = true
    const next = await readBrowserSession(
      fetchImpl,
      authMethods,
      prevAccountId,
      timeoutMs,
      isCurrent,
      {
        sessionPromise,
        whoamiPromise,
        startWhoami: () => {
          whoamiPromise = requestWhoami()
          return whoamiPromise
        },
        cancelWhoami: () => whoamiCancel?.abort(),
      },
    )
    if (!isCurrent()) return authSession.peek()
    const whoamiAnswer = next.kind === 'signed_in' ? await whoamiPromise : undefined
    const observerCursor = whoamiAnswer ? readObserverCursor(whoamiAnswer.headers) : null
    if (!isCurrent()) return authSession.peek()

    const workspace = next.kind === 'signed_in' && next.workspaceId !== activeWorkspaceId.peek()
      ? next.workspaceId : null
    const shouldBumpEpoch = workspace !== null || (
      next.kind === 'account_changed'
      || (prevAccountId !== null && next.kind === 'signed_out')
      || (next.kind === 'access_denied' && prev.kind !== 'access_denied')
      || (next.kind === 'signed_in' && (
        prev.kind === 'signed_out'
        || prev.kind === 'access_denied'
        || prev.kind === 'account_changed'
        || prev.kind === 'unavailable'
        || (prev.kind === 'signed_in' && (
          prev.accountId !== next.accountId
          || prev.role !== next.role
          || prev.contentAccess !== next.contentAccess
        ))
      ))
    )

    batch(() => {
      if (workspace !== null) activeWorkspaceId.value = workspace
      if (shouldBumpEpoch) {
        bumpSessionEpoch()
      }
      if (fetchImpl === globalThis.fetch) {
        bootstrapHealthHandoff = { epoch: currentSessionEpoch(), payload: health, capturedAt: Date.now() }
      }
      // Views read for a session only after it is committed. A commit that
      // starts the reads of an epoch read this position before any of them.
      // A signed-in session that keeps its epoch keeps views that read before
      // this answer, so it hands nothing over.
      bootstrapObserverCursorHandoff =
        observerCursor !== null && (prev.kind !== 'signed_in' || shouldBumpEpoch)
          ? { epoch: currentSessionEpoch(), cursor: observerCursor }
          : null
      authSession.value = next
    })
    return next
  } catch (error) {
    if (!isCurrent()) return authSession.peek()
    const next: AuthSession = {
      kind: 'unavailable',
      reason: error instanceof Error ? error.message : String(error),
    }
    authSession.value = next
    return next
  } finally {
    if (!handedOffToSessionReader) {
      sessionCancel?.abort()
      whoamiCancel?.abort()
    }
  }
}

function applySessionTransition(
  cur: Extract<AuthSession, { readonly kind: 'signed_in' }>,
  next: AuthSession,
): void {
  if (next.kind === 'account_changed' || next.kind === 'signed_out' || next.kind === 'access_denied') {
    activeCsrfToken = null
    batch(() => {
      bumpSessionEpoch()
      authSession.value = next
    })
    return
  }
  if (next.kind === 'signed_in') {
    batch(() => {
      if (cur.role !== next.role || cur.contentAccess !== next.contentAccess) {
        bumpSessionEpoch()
      }
      authSession.value = next
    })
  }
}

/**
 * Re-reads `/auth/session` and `/api/v1/auth/whoami` to refresh an expired CSRF token
 * or detect role/account changes.
 * Returns the fresh token or null if the account changed or session expired.
 */
export async function refreshSessionCsrf(
  fetchImpl: typeof fetch = globalThis.fetch,
): Promise<string | null> {
  const cur = authSession.peek()
  if (cur.kind !== 'signed_in') return null
  const startEpoch = currentSessionEpoch()
  const prevWs = activeWorkspaceId.peek()
  const next = await readBrowserSession(
    fetchImpl,
    cur.authMethods,
    cur.accountId,
    DEFAULT_BOOTSTRAP_TIMEOUT_MS,
    () => isEpochCurrent(startEpoch),
  ).catch(() => null)
  if (next === null) return null
  const workspaceBumpedBySelf = activeWorkspaceId.peek() !== prevWs
  if (!isEpochCurrent(startEpoch) && !workspaceBumpedBySelf) return null
  if (next.kind === 'unavailable') {
    authSession.value = next
    return null
  }
  applySessionTransition(cur, next)
  return next.kind === 'signed_in' ? next.csrfToken : null
}

type BrowserAccount = Extract<AuthSession, { readonly kind: 'signed_in' | 'access_denied' }>

function browserAccountId(session: BrowserAccount) {
  return session.kind === 'signed_in' ? session.accountId : session.lastAccountId
}

/** The browser is signed in as another account now, or as nobody. */
function leaveSession(session: BrowserAccount, nextAccountId: string | null): void {
  const { authMethods } = session
  activeCsrfToken = null
  batch(() => {
    bumpSessionEpoch()
    authSession.value = nextAccountId === null
      ? { kind: 'signed_out', authMethods }
      : { kind: 'account_changed', previousAccountId: browserAccountId(session), nextAccountId, authMethods }
  })
}

/** Only an explicit logout may use a CSRF token while access is denied.
 * Obtain it from the same origin as the session probe, never publish it
 * to the workspace transport, and never retry against another login. */
export async function signOutDeniedSession(fetchImpl: typeof fetch = globalThis.fetch): Promise<boolean> {
  const denied = authSession.peek()
  if (denied.kind !== 'access_denied') return false
  const epoch = currentSessionEpoch()
  const current = () => isEpochCurrent(epoch) && authSession.peek() === denied
  const finish = (account: string | null) => {
    if (!current()) return false
    writeAccountMarker(account)
    leaveSession(denied, account)
    return true
  }
  try {
    const probe = await readSessionProbe(fetchImpl, '/auth/session', DEFAULT_BOOTSTRAP_TIMEOUT_MS)
    if (!current()) return false
    if (probe.status === 401) return finish(null)
    const body = probe.payload as AuthSessionWirePayload | null
    const account = asNonEmptyString(body?.user_id)
    const token = asNonEmptyString(body?.csrf_token)
    if (!probe.ok || !account || !token) return false
    if (account !== denied.lastAccountId) return finish(account)
    const response = await fetchWithBootstrapTimeout(fetchImpl, '/auth/logout', {
      method: 'POST', credentials: 'same-origin', redirect: 'error',
      headers: { [SESSION_CSRF_HEADER]: token },
    }, DEFAULT_BOOTSTRAP_TIMEOUT_MS)
    return (response.status === 204 || response.status === 401) && finish(null)
  } catch {
    return false
  }
}

/**
 * Reconciles an already-fetched `/api/v1/auth/whoami` observation against the
 * active `signed_in` session (fenced by `expectedEpoch`).
 *
 * - Account switch (`observedAccountId !== cur.accountId`) or a login that has
 *   ended (`observedAccountId === null`) wipes transient CSRF state, updates the
 *   cross-tab account marker, bumps `sessionEpoch`, and transitions
 *   `authSession` to `account_changed` or `signed_out`.
 * - Same-account privilege change (`observedRole` differs from `cur.role`)
 *   updates `authSession` and bumps `sessionEpoch` immediately.
 *
 * Returns `true` only when the observed identity still matches the current
 * session without a transition.
 */
export function reconcileSessionWhoami(
  expectedEpoch: number,
  observedAccountId: string | null,
  observedRole?: UserRole | 'unrecognised',
): boolean {
  if (!isEpochCurrent(expectedEpoch)) return false
  const cur = authSession.peek()
  if (cur.kind !== 'signed_in') return false

  if (observedAccountId !== cur.accountId) {
    writeAccountMarker(observedAccountId)
    leaveSession(cur, observedAccountId)
    return false
  }

  if (observedRole === 'unrecognised') {
    activeCsrfToken = null
    batch(() => {
      bumpSessionEpoch()
      authSession.value = {
        kind: 'unavailable',
        reason: 'GET /api/v1/auth/whoami returned unsupported role',
      }
    })
    return false
  }

  if (observedRole !== undefined && observedRole !== cur.role) {
    batch(() => {
      bumpSessionEpoch()
      authSession.value = { ...cur, role: observedRole }
    })
    return false
  }
  return true
}

/** Only a refusal of whoami itself closes the whole workspace. A 403
 * on an individual resource merely asks us to check whoami. */
export function reconcileDeniedWhoami(expectedEpoch: number): void {
  const cur = authSession.peek()
  if (isEpochCurrent(expectedEpoch) && cur.kind === 'signed_in') {
    applySessionTransition(cur, { kind: 'access_denied', lastAccountId: cur.accountId, authMethods: cur.authMethods })
  }
}

/**
 * Asks the server who is signed in once it refused a request, at most every few seconds. A login that has ended and a
 * role that was taken away show at once, and not only when the tab is looked at again.
 */
export function recheckSession(fetchImpl: typeof fetch = globalThis.fetch): void {
  if (authSession.peek().kind !== 'signed_in') return
  const now = Date.now()
  if (recheckInFlight !== null || now - lastRecheckAt < RECHECK_COOLDOWN_MS) return
  lastRecheckAt = now
  const startEpoch = currentSessionEpoch()
  recheckInFlight = readSessionProbe(fetchImpl, '/api/v1/auth/whoami', DEFAULT_BOOTSTRAP_TIMEOUT_MS).then((whoRes) => {
    if (whoRes.status === 401) {
      reconcileSessionWhoami(startEpoch, null)
      return
    }
    if (whoRes.status === 403) {
      reconcileDeniedWhoami(startEpoch)
      return
    }
    if (!whoRes.ok) return
    const whoBody = whoRes.payload as AuthWhoamiWirePayload | null
    if (whoBody?.principal?.kind !== 'human') return
    const principalId = asNonEmptyString(whoBody.principal.id)
    if (principalId === null) return
    reconcileSessionWhoami(startEpoch, principalId, parseRole(whoBody.role) ?? 'unrecognised')
  }).catch(() => {
    // The server could not be asked. The session stays as it is.
  }).finally(() => {
    recheckInFlight = null
  })
}

/**
 * Installs cross-tab storage & visibility account-change detection plus `pagehide` secret-wiping.
 * Returns a disposer function.
 */
export function installAuthLifecycleGuards(
  fetchImpl: typeof fetch = globalThis.fetch,
): () => void {
  if (typeof window === 'undefined' || typeof document === 'undefined') {
    return () => {}
  }

  const onPageHide = () => {
    wipeTransientSecrets()
  }

  const onStorage = (event: StorageEvent) => {
    if (event.key !== ACCOUNT_MARKER_STORAGE_KEY) return
    const cur = authSession.peek()
    if (cur.kind !== 'signed_in' && cur.kind !== 'access_denied') return
    if (event.newValue !== browserAccountId(cur)) leaveSession(cur, event.newValue)
  }

  const onVisibilityChange = () => {
    if (document.visibilityState !== 'visible') return
    const cur = authSession.peek()
    if (cur.kind !== 'signed_in') return
    const startEpoch = currentSessionEpoch()
    const prevWs = activeWorkspaceId.peek()
    void readBrowserSession(
      fetchImpl,
      cur.authMethods,
      cur.accountId,
      DEFAULT_BOOTSTRAP_TIMEOUT_MS,
      () => isEpochCurrent(startEpoch),
    ).then((next) => {
      const workspaceBumpedBySelf = activeWorkspaceId.peek() !== prevWs
      if (!isEpochCurrent(startEpoch) && !workspaceBumpedBySelf) return
      applySessionTransition(cur, next)
    }).catch(() => { /* transient offline on tab focus */ })
  }

  window.addEventListener('pagehide', onPageHide)
  window.addEventListener('storage', onStorage)
  document.addEventListener('visibilitychange', onVisibilityChange)

  return () => {
    window.removeEventListener('pagehide', onPageHide)
    window.removeEventListener('storage', onStorage)
    document.removeEventListener('visibilitychange', onVisibilityChange)
  }
}

export function resetAuthStateForTests(): void {
  clearBootstrapHandoffs()
  wipeTransientSecrets()
  lastRecheckAt = 0
  recheckInFlight = null
  batch(() => {
    authSession.value = { kind: 'probing' }
    sessionEpoch.value = 1
    activeWorkspaceId.value = 'default'
    workspaceTargets.value = Object.freeze([{ id: 'default', label: 'Default Workspace' }])
  })
  writeAccountMarker(null)
}
