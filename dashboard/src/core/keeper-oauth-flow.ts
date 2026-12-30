/**
 * Zero-Manual Keeper OAuth Flow Engine (`#131` Flow 2).
 *
 * Runs the logins of a Keeper's settings (`4 Keepers > Config`):
 * 1. Open the popup on click and navigate to the validated `authorize_url`.
 *    The current attempt's status is read when the popup reports back, when
 *    the server announces a change to the Keeper's attempts, when the
 *    observer reconnects, and once the consent window the server gave has
 *    passed: the server does not announce an expiry.
 * 2. Verify the GitHub CLI login already held by this Keeper, or stream a
 *    new device login only when explicitly requested.
 * 3. Custom OAuth App registration (`POST /api/v1/keepers/oauth/client`) and
 *    explicit disconnect (`POST /api/v1/keepers/oauth/disconnect`).
 * 4. The on/off switch and the tool list refresh of one attached service.
 *
 * Every call here that changes what a Keeper is attached to marks `KEEPER_IDENTITY_TOPIC` stale as
 * soon as the server confirms the change, before the flow asks whether anyone still watches it. A read
 * drawn elsewhere (the roster's service marks) then follows the change after the calling tab is left.
 */

import {
  currentSessionEpoch,
  isEpochCurrent,
  resolveWorkspaceUrl,
  sessionEpoch,
} from './auth'
import { signal } from '@preact/signals-react'
import { subscribeObserverFrames, subscribeObserverReconnect, type ObserverFrame } from './observer'
import { resourceCache } from './resource-cache'
import { apiGet, apiMutate, apiReadOnce, decodeFailed, ssePostHeaders, type ApiError } from './transport'
import { parseHttpsUrl, stripAnsi } from './setup-login-stream'
import { decodeSharedLoginChange, sharingProblem, type SharedLoginChange } from './shared-login-change'
import type { Result } from '../lib/result'
import { DEFAULT_ACCOUNT } from '../lib/oauth-account'
import { isSseResponse, readSse } from '../lib/sse-reader'
import { isRecord } from '../lib/type-guards'
import { Schema } from '../lib/wire-schema'

/** Cache topic of the reads that say which services a Keeper is attached to. */
export const KEEPER_IDENTITY_TOPIC = 'keeper_identity'

/**
 * The dataset the server announces when an OAuth attempt of a Keeper starts, ends or expires. The
 * observer marks the cache topic of the same name stale for each announcement.
 */
export const KEEPER_OAUTH_ATTEMPTS_DATASET = 'keeper_oauth_attempts'

/**
 * Revision for confirmed or possibly changed attachments. Marking the topic stale reaches a read that holds
 * a value. A read that failed holds nothing to mark, so a view that reads again after each change
 * follows this count as well.
 */
export const keeperIdentityChanges = signal(0)

function keeperIdentityChanged(): void {
  resourceCache.invalidateTopic(KEEPER_IDENTITY_TOPIC)
  keeperIdentityChanges.value += 1
}

/** Marks the attachment reads stale when the server confirmed a change. */
export function markingIdentityChange<T>(res: Result<T, ApiError>): Result<T, ApiError> {
  if (res.ok) keeperIdentityChanged()
  return res
}

export type OAuthAttemptKind =
  | 'awaiting_consent'
  | 'callback_admitted'
  | 'completed'
  | 'failed'
  | 'credential_publication_incomplete'
  | 'expired'
  | 'superseded'
  | 'unavailable'

export interface OAuthAttemptStatus {
  readonly kind: OAuthAttemptKind
  /** Seconds left to consent, counted by the server when it answered. */
  readonly expiresIn?: number
  readonly toolCount?: number
  readonly discoveryFailed?: boolean
  /**
   * What the login came to for other Keepers, when they use it. A `failed` attempt that has it did store the login:
   * only the Keeper that asked for it was not added.
   */
  readonly shared?: SharedLoginChange
  readonly raw?: Record<string, unknown>
}

export interface ActiveKeeperOAuthFlow {
  readonly keeper: string
  readonly provider: string
  readonly providerLabel: string
  readonly mode: 'oauth_popup' | 'github_device' | 'github_existing'
  readonly phase: 'starting' | 'awaiting_user' | 'completing' | 'completed' | 'failed'
  readonly authorizeUrl: string | null
  readonly deviceCode: string | null
  readonly attemptId: string | null
  readonly popupBlocked: boolean
  readonly message: string
  readonly logTail: string
  /**
   * Present while a login that names masc's client document waits for consent. A service that
   * cannot read the document stops on its own page and never sends the browser back, so only the
   * operator sees the refusal. Calling it records that refusal for the waiting attempt and starts
   * the login again inside the same click; the service then gets an app registered for it.
   */
  readonly registerInstead: (() => KeeperOAuthFlowHandle) | null
}

export interface KeeperOAuthFlowHandle {
  readonly cancel: () => void
}

const TERMINAL_ATTEMPT_KINDS = new Set<OAuthAttemptKind>([
  'completed',
  'failed',
  'credential_publication_incomplete',
  'expired',
  'superseded',
  'unavailable',
])

function parseSafeHttpUrl(raw: unknown): string | null {
  if (typeof raw !== 'string' || !raw.trim()) return null
  try {
    const parsed = new URL(raw.trim())
    if (parsed.protocol === 'https:' || parsed.protocol === 'http:') {
      return parsed.toString()
    }
    return null
  } catch {
    return null
  }
}

export function decodeOAuthAttemptStatus(raw: unknown): OAuthAttemptStatus {
  if (!isRecord(raw)) return { kind: 'unavailable' }
  const kindRaw = typeof raw.kind === 'string' ? raw.kind : 'unavailable'
  const kind: OAuthAttemptKind =
    kindRaw === 'awaiting_consent'
    || kindRaw === 'callback_admitted'
    || kindRaw === 'completed'
    || kindRaw === 'failed'
    || kindRaw === 'credential_publication_incomplete'
    || kindRaw === 'expired'
    || kindRaw === 'superseded'
      ? kindRaw
      : 'unavailable'
  const td = isRecord(raw.tool_discovery) ? raw.tool_discovery : null
  const toolCount = td && typeof td.count === 'number' ? td.count : undefined
  const discoveryFailed = td ? td.kind === 'failed' : undefined
  const expiresIn = secondsLeft(raw.expires_in) ?? undefined
  const shared = isRecord(raw.shared) ? decodeSharedLoginChange(raw.shared) : undefined
  return { kind, expiresIn, toolCount, discoveryFailed, shared, raw }
}

/**
 * Who else uses the login that [keeper] just made, and who was to and does not. masc cannot tell which user signed in,
 * so they are named: a sign-in with the wrong user is theirs too.
 */
function sharedOutcome(shared: SharedLoginChange, keeper: string): string {
  const others = shared.keepers.filter(name => name !== keeper)
  const problem = sharingProblem(shared)
  return [
    ...(others.length > 0 ? [` 이 로그인을 같이 쓰는 Keeper: ${others.join(', ')}.`] : []),
    ...(problem !== null ? [` ${problem}.`] : []),
    ...(shared.notAdded.length > 0 ? [' 새로 로그인하지 않고 이 화면에서 더할 수 있습니다.'] : []),
  ].join('')
}

function secondsLeft(raw: unknown): number | null {
  return typeof raw === 'number' && Number.isFinite(raw) && raw >= 0 ? raw : null
}

/** The server's word that some OAuth attempt of [keeper] changed. */
export function isKeeperOAuthAttemptsChange(frame: ObserverFrame, keeper: string): boolean {
  const event = frame.data
  return isRecord(event)
    && event.type === 'workspace_dataset_changed'
    && event.dataset === KEEPER_OAUTH_ATTEMPTS_DATASET
    && event.keeper === keeper
}

/** A failed status read is read again after this long. */
const STATUS_RETRY_MS = 1500
const MAX_CONSECUTIVE_STATUS_ERRORS = 5

export function isTerminalOAuthAttemptKind(kind: OAuthAttemptKind): boolean {
  return TERMINAL_ATTEMPT_KINDS.has(kind)
}

/** Which client a login's consent names, as the login start answer says. */
type SignInClient =
  | { readonly kind: 'document' }
  | { readonly kind: 'registered', readonly name: string }
  | { readonly kind: 'operator_app' }

/** `null` is an answer whose `client` this dashboard does not read: no receipt, no offer. */
function decodeSignInClient(answer: Record<string, unknown>): SignInClient | null {
  switch (answer.client) {
    case 'document':
      return { kind: 'document' }
    case 'operator_app':
      return { kind: 'operator_app' }
    case 'registered':
      return typeof answer.registration_client_name === 'string'
        ? { kind: 'registered', name: answer.registration_client_name }
        : null
    default:
      return null
  }
}

/**
 * The account fields of a request: none for the `default` account, which is
 * what the server reads an absent account as, and `account` for any other.
 */
export function accountFields(account: string | undefined): { readonly account?: string } {
  return account === undefined || account === DEFAULT_ACCOUNT ? {} : { account }
}

export function startKeeperOAuthPopupFlow(params: {
  readonly keeper: string
  readonly provider: string
  readonly registrationClientName?: string
  /** Which of the Keeper's accounts of the service logs in. Absent is `default`. */
  readonly account?: string
  /** Other Keepers that are to use the login too. When it is a shared one already, everybody on it gets the new one. */
  readonly shareWith?: readonly string[]
  readonly providerLabel: string
  /** The attempt whose client document the service refused, recorded before this login starts. */
  readonly refusedDocumentAttempt?: string
  readonly onUpdate: (state: ActiveKeeperOAuthFlow) => void
  readonly onSettled: (succeeded: boolean) => void
}): KeeperOAuthFlowHandle {
  const startEpoch = currentSessionEpoch()
  let disposed = false
  let deadlineTimer: ReturnType<typeof setTimeout> | null = null
  let retryTimer: ReturnType<typeof setTimeout> | null = null
  let stopObserving: (() => void) | null = null
  let readAttemptStatus: (() => Promise<void>) | undefined
  let popup: Window | null = null

  // Open popup synchronously inside user click event so popup blockers allow it!
  if (typeof window !== 'undefined' && typeof window.open === 'function') {
    try {
      popup = window.open('about:blank', 'masc_keeper_oauth', 'popup=yes,width=640,height=760')
    } catch {
      popup = null
    }
  }
  const popupBlocked = popup === null

  let state: ActiveKeeperOAuthFlow = {
    keeper: params.keeper,
    provider: params.provider,
    providerLabel: params.providerLabel,
    mode: 'oauth_popup',
    phase: 'starting',
    authorizeUrl: null,
    deviceCode: null,
    attemptId: null,
    popupBlocked,
    message: `${params.providerLabel} OAuth 인증 시작 중…`,
    logTail: '',
    registerInstead: null,
  }

  const emit = (patch: Partial<ActiveKeeperOAuthFlow>) => {
    if (disposed) return
    state = { ...state, ...patch }
    params.onUpdate(state)
  }

  let statusAbort: AbortController | null = null
  const cleanup = () => {
    if (disposed) return
    disposed = true
    statusAbort?.abort()
    statusAbort = null
    if (deadlineTimer !== null) clearTimeout(deadlineTimer)
    if (retryTimer !== null) clearTimeout(retryTimer)
    deadlineTimer = null
    retryTimer = null
    stopObserving?.()
    stopObserving = null
    if (typeof window !== 'undefined') {
      window.removeEventListener('message', onPostMessage)
    }
    unsubEpoch()
    try {
      if (popup && !popup.closed) popup.close()
    } catch {
      // cross-origin window close best-effort
    }
  }

  const settle = (succeeded: boolean, patch: Partial<ActiveKeeperOAuthFlow>, changed = succeeded) => {
    if (disposed) return
    state = { ...state, ...patch, registerInstead: null }
    params.onUpdate(state)
    cleanup()
    if (changed) keeperIdentityChanged()
    params.onSettled(succeeded)
  }

  const onPostMessage = (ev: MessageEvent) => {
    if (disposed || !popup || ev.source !== popup || typeof window === 'undefined') return
    if (ev.origin !== window.location.origin) return
    if (!isRecord(ev.data) || ev.data.type !== 'masc:oauth-complete' || typeof ev.data.ok !== 'boolean') return
    if (ev.data.keeper !== params.keeper || ev.data.provider !== params.provider) return
    void readAttemptStatus?.()
  }

  const unsubEpoch = sessionEpoch.subscribe((ep) => {
    if (ep !== startEpoch) cleanup()
  })

  if (typeof window !== 'undefined') {
    window.addEventListener('message', onPostMessage)
  }

  emit({})

  // Subscribe before the login starts: another tab can take over this
  // Keeper's login between the start and its answer, and that change is read
  // once the attempt is known.
  let changedBeforeAttempt = false
  const onAttemptsChanged = () => {
    if (readAttemptStatus) void readAttemptStatus()
    else changedBeforeAttempt = true
  }
  const stopFrames = subscribeObserverFrames(frame => {
    if (isKeeperOAuthAttemptsChange(frame, params.keeper)) onAttemptsChanged()
  })
  // A reconnect may have dropped an announcement.
  const stopReconnect = subscribeObserverReconnect(onAttemptsChanged)
  stopObserving = () => {
    stopFrames()
    stopReconnect()
  }

  void (async () => {
    if (params.refusedDocumentAttempt !== undefined) {
      const refused = await apiMutate<Record<string, unknown>>(
        'POST',
        '/api/v1/keepers/oauth/client-document-refused',
        {
          keeper: params.keeper,
          provider: params.provider,
          attempt_id: params.refusedDocumentAttempt,
          ...accountFields(params.account),
        },
      )
      if (disposed || !isEpochCurrent(startEpoch)) return
      if (!refused.ok) {
        settle(false, {
          phase: 'failed',
          message: `${params.providerLabel} 앱 거절 기록 실패: ${refused.error.message}`,
        })
        return
      }
    }
    const res = await apiMutate<Record<string, unknown>>(
      'POST',
      `/api/v1/keepers/${encodeURIComponent(params.keeper)}/oauth-login`,
      {
        provider: params.provider,
        ...accountFields(params.account),
        ...(params.shareWith?.length ? { keepers: params.shareWith } : {}),
        ...(params.registrationClientName === undefined
          ? {} : { oauth: { client_name: params.registrationClientName } }),
      },
    )
    // An attachment the server made stands whether or not this flow is still watched.
    if (res.ok && res.value.attached === true) keeperIdentityChanged()
    if (disposed || !isEpochCurrent(startEpoch)) return

    if (!res.ok) {
      settle(false, {
        phase: 'failed',
        message: `OAuth 시작 실패: ${res.error.message}`,
      })
      return
    }

    // Attached at once: a service with no sign-in, or one whose token the operator filed.
    if (res.value.attached === true && !res.value.authorize_url) {
      const msg = typeof res.value.message === 'string'
        ? res.value.message
        : `${params.providerLabel} 연결 완료`
      settle(true, { phase: 'completed', message: msg })
      return
    }

    const safeUrl = parseSafeHttpUrl(res.value.authorize_url)
    const attemptId = typeof res.value.attempt_id === 'string' && res.value.attempt_id.trim()
      ? res.value.attempt_id.trim()
      : null
    const expiresIn = secondsLeft(res.value.expires_in)

    if (!safeUrl) {
      settle(false, {
        phase: 'failed',
        message: '유효한 OAuth 인증 URL을 받지 못했습니다.',
      })
      return
    }

    let openedOk = false
    if (popup && !popup.closed) {
      try {
        popup.location.href = safeUrl
        openedOk = true
      } catch {
        openedOk = false
      }
    }

    const client = decodeSignInClient(res.value)
    const registration = client?.kind === 'registered'
      ? `이번 연결에는 ${client.name} 이름으로 새 앱을 등록했습니다. ` : ''
    const documentAttempt = client?.kind === 'document' ? attemptId : null
    emit({
      phase: 'awaiting_user',
      authorizeUrl: safeUrl,
      attemptId,
      popupBlocked: !openedOk,
      message: registration + (openedOk
        ? `${params.providerLabel} 인증 창이 열렸습니다. 승인을 마치면 자동으로 연결됩니다.`
        : `${params.providerLabel} 인증 링크가 준비되었습니다 (팝업이 차단된 경우 아래 버튼을 클릭하세요).`)
        + (documentAttempt === null ? ''
          : ` ${params.providerLabel} 화면이 앱을 찾을 수 없다고 하면 「앱을 등록해 다시 로그인」을 누르세요.`),
      registerInstead: documentAttempt === null ? null : () => {
        cleanup()
        return startKeeperOAuthPopupFlow({ ...params, refusedDocumentAttempt: documentAttempt })
      },
    })

    if (!attemptId) {
      cleanup()
      return
    }
    if (disposed) return

    let reading = false
    let readAgain = false
    let consecutiveErrors = 0

    // The server does not announce an expiry, so the attempt is read once
    // the seconds it gave have passed. They count from the answer, which
    // keeps this clock and the server's clock out of the comparison. An
    // answer without them keeps the deadline already set.
    const armDeadline = (seconds: number | null) => {
      if (seconds === null) return
      if (deadlineTimer !== null) clearTimeout(deadlineTimer)
      deadlineTimer = setTimeout(() => {
        deadlineTimer = null
        void readStatus()
      }, seconds * 1000)
    }

    const readStatus = async (): Promise<void> => {
      if (disposed || !isEpochCurrent(startEpoch)) return
      // A change that arrives during a read is read after it.
      if (reading) {
        readAgain = true
        return
      }
      reading = true
      readAgain = false
      if (retryTimer !== null) {
        clearTimeout(retryTimer)
        retryTimer = null
      }
      const ctrl = new AbortController()
      statusAbort = ctrl
      try {
        const qs = new URLSearchParams({
          keeper: params.keeper,
          provider: params.provider,
          attempt_id: attemptId,
          ...accountFields(params.account),
        })
        const statusRes = await apiGet<unknown>(
          `/api/v1/keepers/oauth/attempt-status?${qs.toString()}`,
          { signal: ctrl.signal },
        )
        if (disposed || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
        if (!statusRes.ok) {
          if (statusRes.error.kind === 'aborted' || statusRes.error.kind === 'epoch_stale') return
          consecutiveErrors += 1
          const terminalHttp = statusRes.error.kind === 'unauthorized'
            || statusRes.error.kind === 'forbidden'
            || statusRes.error.status === 404
          if (terminalHttp || consecutiveErrors >= MAX_CONSECUTIVE_STATUS_ERRORS) {
            settle(false, {
              phase: 'failed',
              message: `${params.providerLabel} OAuth 상태 확인 실패: ${statusRes.error.message}`,
            })
            return
          }
          retryTimer = setTimeout(() => {
            retryTimer = null
            void readStatus()
          }, STATUS_RETRY_MS)
          return
        }
        consecutiveErrors = 0
        const parsed = decodeOAuthAttemptStatus(statusRes.value)
        if (parsed.kind === 'awaiting_consent') {
          armDeadline(parsed.expiresIn ?? null)
          return
        }
        if (parsed.kind === 'callback_admitted') {
          emit({ phase: 'completing', registerInstead: null, message: `${params.providerLabel} 콜백 확인 중 — 도구 목록을 동기화하고 있습니다…` })
          return
        }
        if (!isTerminalOAuthAttemptKind(parsed.kind)) return

        if (parsed.kind === 'completed') {
          const suffix = parsed.discoveryFailed
            ? ' (자격 증명은 저장되었으나 도구 검색이 실패했습니다)'
            : typeof parsed.toolCount === 'number'
              ? ` (도구 ${parsed.toolCount}개 발견)`
              : ''
          settle(true, {
            phase: 'completed',
            message: `${params.providerLabel} 연결 완료${suffix}.${parsed.shared ? sharedOutcome(parsed.shared, params.keeper) : ''}`,
          })
        } else if (parsed.kind === 'failed' && parsed.shared) {
          settle(false, {
            phase: 'failed',
            message: `${params.providerLabel} 로그인은 저장했지만 ${params.keeper}에는 붙지 못했습니다.${sharedOutcome(parsed.shared, params.keeper)}`,
          }, true)
        } else if (parsed.kind === 'expired') {
          settle(false, {
            phase: 'failed',
            message: `${params.providerLabel} OAuth 인증 시간이 초과되었습니다. 다시 시도하세요.`,
          })
        } else {
          settle(false, {
            phase: 'failed',
            message: `${params.providerLabel} OAuth 실패 (${parsed.kind}).`,
          })
        }
      } finally {
        if (statusAbort === ctrl) statusAbort = null
        reading = false
        if (readAgain && !disposed) void readStatus()
      }
    }

    readAttemptStatus = readStatus
    armDeadline(expiresIn)
    if (changedBeforeAttempt) void readStatus()
  })()

  return { cancel: cleanup }
}

function verifiedGithubAccount(receipt: unknown, keeper: string, hostname: string): string | null {
  if (!isRecord(receipt) || receipt.ok !== true || receipt.keeper !== keeper || receipt.hostname !== hostname) return null
  const { stored, effective } = receipt
  return isRecord(stored) && stored.authenticated === true
    && isRecord(effective) && effective.authenticated === true
    && typeof stored.login === 'string' && stored.login.trim().length > 0
    && typeof effective.login === 'string' && stored.login.toLowerCase() === effective.login.toLowerCase()
    ? stored.login : null
}

/** A failed status read never issues a new device login. Only an explicit
 * choice to replace a login opens the verification tab. Both paths require
 * a verified identity before asking the server to discover tools. */
export function startKeeperGithubFlow(params: {
  readonly source: 'existing' | 'device'
  readonly keeper: string
  /** The service to attach once `gh` is signed in. */
  readonly provider: string
  /** The host that `gh` signs in to. */
  readonly hostname: string
  readonly providerLabel?: string
  readonly fetchImpl?: typeof fetch
  readonly onUpdate: (state: ActiveKeeperOAuthFlow) => void
  readonly onSettled: (succeeded: boolean) => void
}): KeeperOAuthFlowHandle {
  const fetchImpl = params.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  const controller = new AbortController()
  let disposed = false
  let openedUrl = false

  let state: ActiveKeeperOAuthFlow = {
    keeper: params.keeper,
    provider: params.provider,
    providerLabel: params.providerLabel ?? 'GitHub',
    mode: params.source === 'existing' ? 'github_existing' : 'github_device',
    phase: 'starting',
    authorizeUrl: null,
    deviceCode: null,
    attemptId: null,
    popupBlocked: false,
    message: params.source === 'existing' ? '저장된 GitHub 계정을 확인하는 중…' : 'GitHub 기기 로그인을 시작하는 중…',
    logTail: '',
    registerInstead: null,
  }

  const emit = (patch: Partial<ActiveKeeperOAuthFlow>) => {
    if (disposed) return
    state = { ...state, ...patch }
    params.onUpdate(state)
  }

  const unsubEpoch = sessionEpoch.subscribe((ep) => {
    if (ep !== startEpoch) {
      disposed = true
      controller.abort('session_epoch_changed')
    }
  })

  emit({})

  const attach = async (login: string) => {
    if (disposed || !isEpochCurrent(startEpoch)) return
    // The gh login attaches nothing by itself. Asked for the login now, the server
    // attaches the service with it (Server_keeper_oauth.start).
    emit({
      phase: 'completing',
      message: 'GitHub CLI 인증 완료 — GitHub MCP 도구를 연결하는 중…',
    })
    const attachRes = await apiMutate<Record<string, unknown>>(
      'POST',
      `/api/v1/keepers/${encodeURIComponent(params.keeper)}/oauth-login`,
      { provider: params.provider, oauth: { github_login: { hostname: params.hostname, login } } },
    )
    // An attachment the server made stands whether or not this flow is still watched.
    if (attachRes.ok && attachRes.value.attached === true) keeperIdentityChanged()
    if (disposed || !isEpochCurrent(startEpoch)) return
    if (!attachRes.ok || attachRes.value.attached !== true || attachRes.value.keeper !== params.keeper
        || attachRes.value.provider !== params.provider) {
      const detail = attachRes.ok ? '이 Keeper에 대한 연결 확인을 받지 못했습니다.' : attachRes.error.message
      emit({ phase: 'failed', message: `GitHub CLI 인증은 완료되었으나 MCP 도구 연결 실패: ${detail}` })
      params.onSettled(false)
      return
    }
    const attachMsg = typeof attachRes.value.message === 'string' && attachRes.value.message.trim()
      ? attachRes.value.message.trim()
      : 'GitHub CLI 인증 및 MCP 도구 연결 완료 — 도구 목록을 자동 갱신합니다.'
    emit({ phase: 'completed', message: attachMsg })
    params.onSettled(true)
  }

  void (async () => {
    let streamError: string | null = null
    let confirmedLogin: string | null = null
    try {
      if (params.source === 'existing') {
        const check = await apiReadOnce<unknown>({
          method: 'GET', cache: 'no-store',
          path: `/api/v1/keepers/${encodeURIComponent(params.keeper)}/github-identity?hostname=${encodeURIComponent(params.hostname)}`,
        }, { signal: controller.signal, fetchImpl })
        if (disposed || !isEpochCurrent(startEpoch)) return
        const login = check.ok ? verifiedGithubAccount(check.value, params.keeper, params.hostname) : null
        if (login === null) {
          emit({ phase: 'failed', message: check.ok
            ? '저장 계정과 실제 사용 계정의 인증을 확인하지 못했습니다. Keeper의 GitHub 설정을 확인하세요.'
            : 'GitHub 계정을 조회하지 못했습니다. Keeper의 실행 환경과 연결 상태를 확인하세요.' })
          params.onSettled(false)
          return
        }
        await attach(login)
        return
      }
      const headers = ssePostHeaders(false)
      const res = await fetchImpl(
        resolveWorkspaceUrl(
          `/api/v1/keepers/${encodeURIComponent(params.keeper)}/github-login?hostname=${encodeURIComponent(params.hostname)}`,
        ),
        {
          method: 'POST',
          credentials: 'same-origin',
          headers,
          signal: controller.signal,
        },
      )
      if (!isEpochCurrent(startEpoch) || disposed) return
      if (!res.ok) {
        const errTxt = (await res.text().catch(() => `HTTP ${res.status}`)).trim() || `HTTP ${res.status}`
        emit({ phase: 'failed', message: `GitHub 로그인 시작 실패: ${errTxt}` })
        params.onSettled(false)
        return
      }
      if (!isSseResponse(res)) {
        emit({ phase: 'failed', message: 'GitHub 로그인 SSE 스트림을 받을 수 없습니다.' })
        params.onSettled(false)
        return
      }

      await readSse(res.body, (evName, data) => {
        if (disposed || !isEpochCurrent(startEpoch) || streamError !== null || confirmedLogin !== null) return
        let parsed: unknown
        try {
          parsed = JSON.parse(data)
        } catch {
          parsed = null
        }

        if (evName === 'complete') {
          const receipt = isRecord(parsed) ? parsed.observation : null
          confirmedLogin = verifiedGithubAccount(receipt, params.keeper, params.hostname)
          if (confirmedLogin === null) {
            streamError = '완료 응답에서 이 Keeper의 저장된 GitHub 로그인을 확인하지 못했습니다.'
            emit({ phase: 'failed', message: streamError })
          }
          return
        }

        if (evName === 'error') {
          const msg = isRecord(parsed) && typeof parsed.message === 'string'
            ? parsed.message
            : 'GitHub 디바이스 로그인이 실패했습니다.'
          streamError = msg
          emit({ phase: 'failed', message: msg })
          return
        }

        const maybeOpenAuthorizeUrl = (url: string | null): boolean => {
          let popupBlocked = state.popupBlocked
          if (url && !openedUrl && typeof window !== 'undefined' && typeof window.open === 'function') {
            openedUrl = true
            try {
              const win = window.open(url, '_blank', 'noopener,noreferrer')
              popupBlocked = win === null
            } catch {
              popupBlocked = true
            }
          }
          return popupBlocked
        }

        if (evName === 'auth_url' && isRecord(parsed)) {
          const url = state.authorizeUrl ?? parseHttpsUrl(parsed.url)
          if (url && url !== state.authorizeUrl) {
            const popupBlocked = maybeOpenAuthorizeUrl(url)
            emit({
              phase: 'awaiting_user',
              authorizeUrl: url,
              popupBlocked,
              message: state.deviceCode
                ? `GitHub 디바이스 코드 ${state.deviceCode}를 인증 페이지에 입력하세요 (완료 시 자동 반영).`
                : 'GitHub 디바이스 인증을 진행하고 있습니다…',
            })
          }
          return
        }

        if (evName === 'device_code' && isRecord(parsed)) {
          const rawCode = typeof parsed.code === 'string' && parsed.code.trim().length > 0
            ? parsed.code.trim()
            : typeof parsed.user_code === 'string' && parsed.user_code.trim().length > 0
              ? parsed.user_code.trim()
              : null
          const rawUri = typeof parsed.verification_uri === 'string'
            ? parsed.verification_uri
            : typeof parsed.url === 'string'
              ? parsed.url
              : null
          const url = state.authorizeUrl ?? parseHttpsUrl(rawUri)
          const code = state.deviceCode ?? rawCode
          const popupBlocked = maybeOpenAuthorizeUrl(url)
          if (code !== state.deviceCode || url !== state.authorizeUrl || popupBlocked !== state.popupBlocked) {
            emit({
              phase: 'awaiting_user',
              authorizeUrl: url,
              deviceCode: code,
              popupBlocked,
              message: code
                ? `GitHub 디바이스 코드 ${code}를 인증 페이지에 입력하세요 (완료 시 자동 반영).`
                : 'GitHub 디바이스 인증을 진행하고 있습니다…',
            })
          }
          return
        }

        if (evName === 'output' && isRecord(parsed) && typeof parsed.text === 'string') {
          const clean = stripAnsi(parsed.text)
          const nextTail = `${state.logTail}${clean}`.slice(-1200)
          emit({
            phase: 'awaiting_user',
            logTail: nextTail,
            message: state.deviceCode
              ? `GitHub 디바이스 코드 ${state.deviceCode}를 인증 페이지에 입력하세요 (완료 시 자동 반영).`
              : 'GitHub 디바이스 인증을 진행하고 있습니다…',
          })
        }
      }, { signal: controller.signal })

      if (disposed || !isEpochCurrent(startEpoch)) return
      if (streamError !== null) {
        params.onSettled(false)
        return
      }
      if (confirmedLogin === null) {
        emit({
          phase: 'failed',
          message: 'GitHub 로그인 스트림이 완료 확인 없이 종료되었습니다. 먼저 기존 로그인으로 연결해 보세요.',
        })
        params.onSettled(false)
        return
      }

      await attach(confirmedLogin)
    } catch (e: unknown) {
      if (disposed || controller.signal.aborted) return
      const msg = e instanceof Error ? e.message : String(e)
      emit({ phase: 'failed', message: `GitHub 로그인 오류: ${msg}` })
      params.onSettled(false)
    } finally {
      unsubEpoch()
    }
  })()

  return {
    cancel: () => {
      disposed = true
      controller.abort('cancelled')
      unsubEpoch()
    },
  }
}

export function saveKeeperOAuthClient(params: {
  readonly provider: string
  /** The account the app is filed under; absent is `default`. */
  readonly account?: string
  readonly clientId: string
  /** A blank field preserves the stored secret. Only an explicit choice of
   * a public app during recovery sends a present, empty secret. */
  readonly clientSecret?: string | null
  /** Send explicitly edited scopes, including blank to ask for all published
   *  scopes. Omit for an untouched import or a form without a scope field so
   *  the server keeps this client ID's existing restrictions. */
  readonly scopes?: string
}): Promise<Result<Record<string, unknown>, ApiError>> {
  const body: Record<string, string> = {
    provider: params.provider.trim(),
    client_id: params.clientId.trim(),
    ...accountFields(params.account?.trim()),
  }
  if (params.clientSecret === null) body.client_secret = ''
  else if (params.clientSecret?.trim()) body.client_secret = params.clientSecret.trim()
  if (params.scopes !== undefined) body.scopes = params.scopes.trim()
  return apiMutate<Record<string, unknown>>('POST', '/api/v1/keepers/oauth/client', body)
}

/** What the service did with the login of a detached account. `unread`: the answer did not say. */
export type LoginRevocation =
  | { readonly kind: 'revoked' | 'not_asked' | 'not_published' | 'unread' }
  | { readonly kind: 'not_sent' | 'failed'; readonly detail: string | null }

export function readLoginRevocation(answer: unknown): LoginRevocation {
  const revocation = isRecord(answer) ? answer.revocation : undefined
  if (!isRecord(revocation)) return { kind: 'unread' }
  const allowed = revocation.kind === 'not_sent' || revocation.kind === 'failed'
    ? ['kind', 'detail'] : ['kind']
  if (Object.keys(revocation).some(key => !allowed.includes(key))) return { kind: 'unread' }
  switch (revocation.kind) {
    case 'revoked':
    case 'not_asked':
    case 'not_published':
      return { kind: revocation.kind }
    case 'not_sent':
    case 'failed':
      return { kind: revocation.kind, detail: typeof revocation.detail === 'string' ? revocation.detail : null }
    default:
      return { kind: 'unread' }
  }
}

/** Why a login that was to be revoked is still good at the service; `null` when it was revoked. */
export function whyNotRevoked(revocation: LoginRevocation): string | null {
  switch (revocation.kind) {
    case 'revoked': return null
    case 'not_asked': return '폐기를 요청하지 않음'
    case 'not_published': return '서비스가 폐기 요청을 받지 않거나, 보낼 토큰이 없었음'
    case 'unread': return '서버 답에 폐기 결과가 없음'
    case 'not_sent': return revocation.detail ?? '폐기를 요청하지 못함'
    case 'failed': return revocation.detail ?? '서비스가 폐기를 거절함'
  }
}

const identityText = Schema.String.pipe(Schema.filter(value => value.trim() !== ''))

export interface KeeperOAuthDetached {
  readonly revocation: LoginRevocation
  readonly leftSharedLogin: boolean
  readonly receiptRecorded: boolean
  readonly registrationReset: boolean
}

const readLocalDetach = Schema.decodeUnknownResult(Schema.Struct({
  keeper: identityText, provider: identityText, account: identityText, provider_label: identityText,
  at: Schema.Finite.pipe(Schema.filter(value => value >= 0)),
  login_kept_here: Schema.Boolean,
  deleted: Schema.Struct({
    refresh_token: Schema.Boolean, tool_catalog: Schema.Boolean, use_of_shared_login: Schema.Boolean,
  }),
  cleared_env: Schema.Array(identityText).pipe(Schema.filter(names => names.length > 0)),
  revocation: Schema.optional(Schema.Unknown),
  receipt_status: Schema.optional(Schema.Unknown),
  registration_reset: Schema.optional(Schema.Unknown),
}), { onExcessProperty: 'error' })

function readDetached(
  answer: unknown, keeper: string, provider: string, account: string,
): KeeperOAuthDetached | null {
  const local = readLocalDetach(answer)
  if (!local.ok || local.value.keeper !== keeper || local.value.provider !== provider
    || local.value.account !== account) return null
  return {
    revocation: readLoginRevocation(answer),
    leftSharedLogin: local.value.deleted.use_of_shared_login,
    receiptRecorded: local.value.receipt_status === 'recorded',
    registrationReset: local.value.registration_reset === 'cleared',
  }
}

/**
 * Detaches one account of a service from a Keeper; absent is `default`. The others stay. The service is asked to
 * revoke the login only with [revoke]: some end every login made with the same app. A detach that succeeds says
 * nothing about the service, so the answer says what the service did.
 */
export function disconnectKeeperOAuth(
  keeper: string,
  provider: string,
  account?: string,
  revoke = false,
): Promise<Result<KeeperOAuthDetached, ApiError>> {
  return apiMutate<unknown>('POST', '/api/v1/keepers/oauth/disconnect', {
    keeper,
    provider,
    ...accountFields(account),
    ...(revoke ? { revoke: true } : {}),
  }).then(res => identityWriteResult(res, raw =>
    readDetached(raw, keeper, provider, account ?? DEFAULT_ACCOUNT)))
}

const readSwitch = Schema.decodeUnknownResult(Schema.Struct({
  ok: Schema.Literal(true), keeper: identityText, provider: identityText, enabled: Schema.Boolean,
}), { onExcessProperty: 'error' })
const readCatalog = Schema.decodeUnknownResult(Schema.Struct({
  keeper: identityText, provider: identityText, provider_label: identityText, account: identityText,
  discovered_at: Schema.Finite.pipe(Schema.filter(value => value >= 0)), tools: Schema.Array(identityText),
}), { onExcessProperty: 'error' })

function identityWriteResult<T>(
  res: Result<unknown, ApiError>, decode: (raw: unknown) => T | null,
): Result<T, ApiError> {
  if (!res.ok) {
    const { status, kind } = res.error
    if (kind !== 'epoch_stale' && (kind === 'decode' || status === null || status === 408 || status >= 500)) {
      keeperIdentityChanged()
    }
    return res
  }
  keeperIdentityChanged()
  const value = decode(res.value)
  return value !== null
    ? { ok: true, value }
    : { ok: false, error: decodeFailed('요청한 서비스 변경을 확인하지 못했습니다. 연결 목록을 다시 확인하세요.') }
}

function confirmIdentityWrite(
  res: Result<unknown, ApiError>, matches: (raw: unknown) => boolean,
): Result<void, ApiError> {
  return identityWriteResult<void>(res, raw => matches(raw) ? undefined : null)
}

/** Turns one attached service on or off for a Keeper. */
export function setKeeperIdentitySwitch(
  keeper: string,
  provider: string,
  enabled: boolean,
): Promise<Result<void, ApiError>> {
  return apiMutate<unknown>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/identity-switch`,
    { provider, enabled },
  ).then(res => confirmIdentityWrite(res, raw => {
    const answer = readSwitch(raw)
    return answer.ok && answer.value.keeper === keeper && answer.value.provider === provider
      && answer.value.enabled === enabled
  }))
}

/** Has the server list one attached account's tools again; absent is `default`. */
export function refreshKeeperIdentityTools(
  keeper: string,
  provider: string,
  account?: string,
): Promise<Result<void, ApiError>> {
  return apiMutate<unknown>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/identity-refresh`,
    { provider, ...accountFields(account) },
  ).then(res => confirmIdentityWrite(res, raw => {
    const answer = readCatalog(raw)
    return answer.ok && answer.value.keeper === keeper && answer.value.provider === provider
      && answer.value.account === (account ?? DEFAULT_ACCOUNT)
  }))
}
