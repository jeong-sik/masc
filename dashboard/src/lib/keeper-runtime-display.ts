import type { Keeper, KeeperRuntimeBlockerClass } from '../types'
import { firstNonEmptyString } from './format-string'
import { isKeeperPaused } from './keeper-predicates'
// `fleet-tone` is leaf-level (it imports only `format-string`), so this
// direction introduces no cycle.
import { toKeeperPhaseToken, type KeeperPhaseToken } from './fleet-tone'

interface KeeperRuntimeDisplay {
  label: string
  value: string
}

type KeeperRuntimeDisplaySource = {
  runtime_id?: string | null
  runtime_canonical?: string | null
  selected_runtime_canonical?: string | null
}

function trimmed(value: string | null | undefined): string | null {
  const text = value?.trim()
  return text ? text : null
}

export function normalizeKeeperBlockerText(value: string | null | undefined): string | null {
  return trimmed(value)
}

export function keeperDisplayRuntime(
  source: KeeperRuntimeDisplaySource | null | undefined,
): KeeperRuntimeDisplay | null {
  const canonical = firstNonEmptyString(
    source?.runtime_canonical,
    source?.selected_runtime_canonical,
  )
  if (canonical) return { label: 'Runtime', value: canonical }

  const runtimeId = trimmed(source?.runtime_id)
  if (runtimeId) return { label: 'Runtime', value: runtimeId }

  return null
}

/** The keeper status token every display surface keys on.
 *
 *  Returns `KeeperPhaseToken`, not `string`. Until 2026-07-27 this returned
 *  `string` and passed unmodelled values (`'idle'`, `'listening'`,
 *  `'handingoff'`, `'offline'`, and any unrecognized `keeper.status`)
 *  straight through; `phaseTokenFromKeeper` then collapsed them to
 *  `'unknown'`, which the roster and chat header render as `확인 필요`.
 *  Narrowing the return type moves that from a runtime collapse to a
 *  compile error at whichever arm produces a new value. */
export function keeperDisplayStatus(
  keeper: Keeper | null | undefined,
  fallbackStatus?: string | null,
): KeeperPhaseToken {
  if (keeper && isKeeperPaused(keeper)) return 'paused'
  const lifecycleStatus = keeperLifecycleStatus(keeper?.lifecycle_phase)
  // Honor the FSM phase first: a Running keeper whose status field says
  // 'idle' should still read as running, not collapse to idle.
  if (lifecycleStatus) return lifecycleStatus
  const status = keeper?.status ?? fallbackStatus
  const normalized = (status ?? '').trim().toLowerCase()

  // Refine generic offline/inactive into specific sub-states
  if (normalized === 'offline' || normalized === 'inactive') {
    return refineOfflineStatus(keeper)
  }

  return toKeeperPhaseToken(status) ?? 'unknown'
}

function keeperLifecycleStatus(
  phase: Keeper['lifecycle_phase'] | string | null | undefined,
): KeeperPhaseToken | null {
  switch (phase) {
    case 'Offline':
      return 'unbooted'
    case 'Running':
      return 'running'
    case 'Draining':
      return 'draining'
    case 'Paused':
      return 'paused'
    case 'Stopped':
      return 'stopped'
    case 'Crashed':
      return 'crashed'
    case 'Restarting':
      return 'restarting'
    default:
      return null
  }
}

/** Distinguish "never booted" from "was running but stopped" keepers.
 *  Reached only when no lifecycle phase named the state. The registry phase
 *  is the authority for a process that is up; without one, the turn counter
 *  separates a cold start from a stopped process. */
function refineOfflineStatus(keeper: Keeper | null | undefined): KeeperPhaseToken {
  if (!keeper) return 'offline'

  // `keeper.phase` carries the typed `KeeperPhase` PascalCase token,
  // normalised by `toKeeperPhase` at the wire boundary. Route it through
  // `keeperLifecycleStatus` so only the closed vocabulary reaches the display
  // token layer; `Offline` is the case being refined, so it falls through.
  const phase = keeper.phase?.trim()
  if (phase && phase !== 'Offline') {
    const status = keeperLifecycleStatus(phase) ?? toKeeperPhaseToken(phase)
    if (status) return status
  }

  const turnCount = keeper.turn_count ?? 0

  // Never ran a single turn — never booted
  if (turnCount === 0) {
    return 'unbooted'
  }

  // Had activity before but now offline — stopped/crashed
  return 'stopped'
}

const runtimeBlockerLabels = {
  heartbeat_failures: '하트비트 실패',
  turn_failures: '턴 실패 반복',
  runtime_exhausted: '런타임 후보 소진',
  provider_runtime_error: '런타임 호출 오류',
  official_client_recovery_required: '공식 클라이언트 세션 복구 필요',
  turn_configuration_error: '실행 설정 오류',
  fiber_unresolved: 'Fiber 미해결',
  exception: '런타임 예외',
  operator_interrupt: '운영자가 턴을 멈춤',
} satisfies Record<KeeperRuntimeBlockerClass, string>

export function keeperRuntimeBlockerLabel(
  blockerClass: Keeper['runtime_blocker_class'] | null | undefined,
): string | null {
  if (!blockerClass) return null
  return runtimeBlockerLabels[blockerClass] ?? null
}

export function keeperRuntimeBlockerHint(keeper: Keeper | null | undefined): string | null {
  if (!keeper) return null
  const blockerClass = keeper.runtime_blocker_class
  const runtimeBlocker = normalizeKeeperBlockerText(keeper.runtime_blocker_summary)
  if (runtimeBlocker && runtimeBlocker !== blockerClass) {
    return runtimeBlocker
  }
  if (blockerClass === 'runtime_exhausted') {
    return '런타임 후보가 모두 소진되어 runtime 상태 확인이 필요합니다.'
  }
  if (blockerClass === 'provider_runtime_error') {
    return '런타임 호출 경계가 keeper 진행 전에 실패했습니다.'
  }
  if (blockerClass === 'fiber_unresolved') {
    return 'Keeper fiber가 종료 상태를 확정하지 못해 supervisor 확인이 필요합니다.'
  }
  if (blockerClass === 'heartbeat_failures') {
    return '하트비트 실패가 누적되어 keeper 생존 상태 확인이 필요합니다.'
  }
  if (blockerClass === 'turn_failures') {
    return '턴 실패가 반복되어 최근 실행 오류 확인이 필요합니다.'
  }
  if (blockerClass === 'exception') {
    return 'Keeper 런타임 예외가 기록되어 로그와 최근 turn 상태 확인이 필요합니다.'
  }
  return null
}

/** One-line "what is this keeper doing" preview, shared by every keeper roster
 *  and summary surface so they agree on precedence.
 *
 *  Precedence: a real message output (recent_output/input_preview) first, then
 *  the most recent proactive turn's preview, then the current-task
 *  fallbacks. The proactive preview matters because a proactive-only keeper
 *  never broadcasts — `recent_output_preview` is message-bus derived and stays
 *  empty for it — so its work surfaces solely through `last_proactive_preview`.
 *  Reading only the message fields left every proactive keeper rendering the
 *  bare "최근 작업 요약 없음" placeholder while the live signal sat unread on the
 *  same card. Returns null when no signal exists. */
export function keeperWorkPreview(keeper: Keeper | null | undefined): string | null {
  if (!keeper) return null
  return firstNonEmptyString(
    keeper.recent_output_preview,
    keeper.recent_input_preview,
    keeper.last_proactive_preview,
  )
}
