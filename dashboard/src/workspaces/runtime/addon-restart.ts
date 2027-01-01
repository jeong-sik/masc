/**
 * Restart of a declared Lane Add-on worker (`POST /api/v1/lane-addons/restart`,
 * RFC a-declared-worker-restarts-without-touching-its-declaration §3.6).
 *
 * The server records the request on the running worker and returns. A later
 * configuration pass stops the worker and attaches a new one from the same
 * declaration. While the declaration is not admitted or the package is not
 * ready the worker keeps running and the request waits; `held_by` is the
 * refusal the last pass that could replace the worker saw. Nothing withdraws
 * a request, so the tab asks first.
 */
import { formatDateTimeKo } from '../../lib/format-time'
import { configurationOf } from './addon-rack'
import type { LaneAddonInstanceRow } from './types'
import { isRecord } from '../../lib/type-guards'

export const RESTART_PATH = '/api/v1/lane-addons/restart'

export interface RestartRequest {
  /** Unix seconds on the server clock. */
  readonly requestedAt: number
  readonly heldBy: string | null
}

/** The worker a confirmation was opened for. */
export interface RestartTarget {
  readonly instanceId: string
  readonly incarnation: string
  readonly name: string
}

/** The request a live worker row carries, or null when it carries none or not in the server's shape. */
export const restartRequestOf = (instance: Pick<LaneAddonInstanceRow, 'restart_request'>): RestartRequest | null => {
  const request = instance.restart_request
  if (!isRecord(request)) return null
  const { requested_at: requestedAt, held_by: heldBy } = request
  if (typeof requestedAt !== 'number' || !Number.isFinite(requestedAt)) return null
  if (heldBy !== null && typeof heldBy !== 'string') return null
  return { requestedAt, heldBy }
}

/** Phases of a worker the server still holds as running or failed in place. */
export const WORKER_PHASES_BEFORE_STOP: ReadonlySet<string> = new Set(['attached', 'observing', 'failed'])

/**
 * The server takes a restart for a worker in its live list that a declaration
 * started and that is not stopping. A failed worker that still runs qualifies:
 * the pass keeps it as it is. A failed worker being retired reads `failed`
 * too, so `stopping` decides; a row without it is not offered.
 */
export const canRestart = (instance: LaneAddonInstanceRow): boolean =>
  instance.runtime_presence === 'live'
  && instance.stopping === false
  && configurationOf(instance) !== null
  && WORKER_PHASES_BEFORE_STOP.has(instance.phase.kind)

/** The four things RFC §3.6 says before a request is sent. */
export const RESTART_CONFIRM_LINES: readonly string[] = [
  '서버가 설정을 다시 읽을 때 이 워커를 내리고, 그때의 선언으로 새 워커를 시작합니다. 그동안 이 워커의 출력은 멈춥니다.',
  '선언을 지금 받아들일 수 없거나 패키지가 준비되지 않았으면 이 워커는 계속 돌고 요청은 기다립니다. 막힌 것이 풀리면 그때 다시 시작합니다. 요청은 취소할 수 없습니다.',
  '진행 중인 exact 호출과 액션은 결과를 확인하지 못할 수 있습니다. 다시 실행하기 전에 이전 워커의 영수증을 확인하세요.',
  '새 워커가 시작되지 못하면 워커가 없는 채 선언에 문제가 남고, 서버가 설정을 읽을 때마다 다시 시도합니다.',
]

export const restartConfirmTitle = (target: RestartTarget): string =>
  `${target.name} (${target.instanceId}) 을(를) 다시 시작합니다.`

/** What the worker control card says while a request waits. */
export const restartWaitingText = (request: RestartRequest): string => {
  const asked = `다시 시작을 기다립니다. ${formatDateTimeKo(request.requestedAt)}에 요청했습니다.`
  return request.heldBy === null
    ? `${asked} 서버가 설정을 다시 읽으면 이 워커를 내리고 새 워커를 시작합니다.`
    : `${asked} 앞서 설정을 읽을 때 막힌 원인: ${request.heldBy}. 그 뒤 선언 파일을 읽지 못하게 되면 그 문제는 선언 카드와 랙의 「읽히지 않음」 줄에 나옵니다.`
}
