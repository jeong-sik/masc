import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { apiGet, ssePostHeaders } from '../../core/transport'
import { accountNameProblem } from '../../lib/oauth-account'
import { isObserverInstance, OBSERVER_INSTANCE_HEADER, readObserverIdleTimeout } from '../../lib/observer-protocol'
import { isSseResponse, readSse } from '../../lib/sse-reader'
import { Schema } from '../../lib/wire-schema'

const path = '/api/v1/connector-changes'

export const endingLabels = {
  unavailable: '이 연결을 사용할 수 없습니다.',
  login_required: '로그인을 확인해 주세요.',
  refused: '서비스에서 접근을 허용하지 않았습니다.',
  delegated: '원격 장비의 로그인으로는 알림을 받을 수 없습니다.',
  discovery_failed: '서비스가 제공하는 알림을 확인하지 못했습니다.',
  unsupported: '서비스가 선택한 변경 알림을 지원하지 않습니다.',
  selection_changed: '계정이나 도구 목록이 바뀌었습니다. 다시 선택해 주세요.',
  access_changed: '연결 또는 조회 권한이 바뀌었습니다.',
  opening_timeout: '구독 확인 시간이 지났습니다.',
  invalid_stream: '알림 형식을 확인할 수 없어 중단했습니다.',
  frame_too_large: '알림 크기가 허용 범위를 넘었습니다.',
  disconnected: '연결이 끊겼습니다. 끊긴 동안의 변경은 복구되지 않습니다.',
  cancelled: '서비스에서 구독을 취소했습니다.',
  completed: '서비스에서 전송을 마쳤습니다.',
  stopped: '알림을 껐습니다.',
  invalid_request: '계정과 리소스 주소를 다시 확인해 주세요.',
} as const
export type EndReason = keyof typeof endingLabels
function isReason(value: string): value is EndReason {
  return Object.hasOwn(endingLabels, value)
}
const strict = { onExcessProperty: 'error' } as const
const coordinate = { keeper: Schema.NonEmptyString, provider: Schema.NonEmptyString }
const account = Schema.String.pipe(Schema.filter(value => accountNameProblem(value) === null))
const positiveInt = Schema.Int.pipe(Schema.filter(value => Number.isSafeInteger(value) && value > 0))
const at = Schema.Finite.pipe(Schema.filter(value => value > 0 && Number.isFinite(new Date(value * 1000).getTime())))
const named = { account, revision: Schema.NonEmptyString }
const choice = Schema.Struct({ ...named, discovered_at: at, tools: Schema.NonNegativeInt })
const unavailable = Schema.Struct({ account, unavailable: Schema.NonEmptyString })
const decodePicker = Schema.decodeUnknownSync(Schema.Struct({
  ...coordinate, instance: Schema.NonEmptyString,
  limits: Schema.Struct({ max_resources: positiveInt, max_uri_bytes: positiveInt }),
  accounts: Schema.Array(Schema.Union(choice, unavailable)),
}), strict)

export type AccountList = ReturnType<typeof decodePicker>
export type Selection = Pick<AccountList, 'keeper' | 'provider' | 'instance'>
  & Omit<Schema.Schema.Type<typeof choice>, 'tools'>
export interface Observation extends Selection {
  readonly resources: readonly string[]
}

export async function changeAccounts(
  keeper: string, provider: string, signal: AbortSignal, observerInstance?: string | null,
): Promise<AccountList | null> {
  const result = await apiGet<unknown>(path + '?' + new URLSearchParams({ keeper, provider }), {
    signal, cache: 'no-store', timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    headers: observerInstance ? { [OBSERVER_INSTANCE_HEADER]: observerInstance } : undefined,
  })
  if (!result.ok || signal.aborted) return null
  try {
    const data = decodePicker(result.value)
    const names = new Set(data.accounts.map(item => item.account))
    return data.keeper === keeper && data.provider === provider && isObserverInstance(data.instance)
      && (!observerInstance || data.instance === observerInstance)
      && data.accounts.length === names.size ? data : null
  } catch { return null }
}

const slot = Schema.NonNegativeInt
const decodeReady = Schema.decodeUnknownSync(Schema.Struct({
  ...coordinate, ...named, tools: Schema.Boolean, prompts: Schema.Boolean,
  resources: Schema.Boolean, slots: Schema.Array(slot),
}), strict)
const decodeChange = Schema.decodeUnknownSync(Schema.Struct({
  at, seq: positiveInt, kind: Schema.Literal('tools', 'prompts', 'resources', 'resource'), slot: Schema.optional(slot),
}), strict)
const decodeEnd = Schema.decodeUnknownSync(Schema.Struct({ reason: Schema.NonEmptyString }), strict)
export type Agreement = Pick<ReturnType<typeof decodeReady>, 'tools' | 'prompts' | 'resources' | 'slots'>
export type Change = ReturnType<typeof decodeChange>
export const changeLabels = {
  tools: '도구 목록', prompts: '프롬프트 목록', resources: '리소스 목록', resource: '개별 리소스',
} satisfies Record<Change['kind'], string>

// The only POST is the user's explicit start. No reconnect, replay, call
// to a provider endpoint or implicit read of a changed resource.
export async function observeChanges(
  selection: Observation, signal: AbortSignal,
  ready: (value: Agreement) => void, change: (value: Change) => void,
): Promise<EndReason> {
  const { keeper, provider, account, instance, revision, discovered_at, resources } = selection
  const epoch = currentSessionEpoch()
  const controller = new AbortController()
  const abort = () => controller.abort()
  if (signal.aborted) return 'stopped'
  signal.addEventListener('abort', abort, { once: true })
  const unsubscribe = sessionEpoch.subscribe(value => { if (value !== epoch) abort() })
  const live = () => !controller.signal.aborted && isEpochCurrent(epoch)
  const timeout = setTimeout(abort, DEFAULT_POST_TIMEOUT_MS)
  let reason: EndReason | undefined
  let agreed: Agreement | undefined
  let seq = 0
  try {
    const response = await fetch(resolveWorkspaceUrl(path), {
      method: 'POST', credentials: 'same-origin', cache: 'no-store', redirect: 'error', signal: controller.signal,
      headers: { ...ssePostHeaders(true), [OBSERVER_INSTANCE_HEADER]: instance },
      body: JSON.stringify({ keeper, provider, account, revision, discovered_at, resources }),
    })
    clearTimeout(timeout)
    if (!isSseResponse(response)) {
      if (response.status === 409) return 'selection_changed'
      if (response.status === 401 || response.status === 403) return 'access_changed'
      return response.status === 400 ? 'invalid_request' : 'unavailable'
    }
    const idleTimeoutMs = readObserverIdleTimeout(response.headers)
    if (!live() || response.headers.get(OBSERVER_INSTANCE_HEADER) !== instance || idleTimeoutMs === undefined) {
      void response.body.cancel().catch(() => {})
      return 'access_changed'
    }
    await readSse(response.body, (event, data) => {
      if (reason || !live()) return
      try {
        const payload: unknown = JSON.parse(data)
        if (event === 'end') {
          const end = decodeEnd(payload).reason
          reason = isReason(end) && (agreed || end !== 'completed') ? end : 'invalid_stream'
          return
        }
        if (event === 'ready' && !agreed) {
          const row = decodeReady(payload)
          const { tools, prompts, resources: list, slots } = row
          if (row.keeper !== keeper || row.provider !== provider || row.account !== account || row.revision !== revision
            || !tools && !prompts && !list && !slots.length
            || new Set(slots).size !== slots.length || slots.some(i => i >= resources.length)) {
            reason = 'invalid_stream'
            return
          }
          agreed = { tools, prompts, resources: list, slots }
          ready(agreed)
          return
        }
        if (event === 'change' && agreed) {
          const row = decodeChange(payload)
          const allowed = row.kind === 'resource'
            ? row.slot !== undefined && agreed.slots.includes(row.slot)
            : row.slot === undefined && agreed[row.kind]
          if (allowed && row.seq === seq + 1) {
            seq = row.seq
            change(row)
            return
          }
        }
      } catch { /* The rejected payload never becomes UI text. */ }
      reason = 'invalid_stream'
    }, { signal: controller.signal, idleTimeoutMs, until: () => !!reason || !live() })
    return reason ?? 'disconnected'
  } catch {
    if (signal.aborted || !isEpochCurrent(epoch)) return 'stopped'
    return controller.signal.aborted ? 'opening_timeout' : 'disconnected'
  } finally {
    clearTimeout(timeout)
    signal.removeEventListener('abort', abort)
    unsubscribe()
    abort()
  }
}
