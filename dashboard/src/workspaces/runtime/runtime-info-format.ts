/**
 * Shared formatting and visual tone helpers for runtime info surfaces.
 *
 * Uses exhaustive closed-sum switches over the wire union types in `./types`
 * so unknown values never slip through via string or regex heuristics.
 */

import {
  formatCompactNumber,
  type ExactSlotKind,
  type RuntimeAttemptFailure,
  type RuntimeCredentialState,
  type RuntimeResolution,
  type RuntimeStanding,
} from './types'
import type { CommittedRuntimeExactOutputRegistryApplication } from '../../api/dashboard-runtime'

export type RuntimeStandingTone = 'ok' | 'warn' | 'bad' | 'idle'
export type RuntimeStatusTone = RuntimeStandingTone | 'info'

export interface CredentialStateDisplay {
  readonly label: string
  readonly tone: RuntimeStatusTone
}

export interface RuntimeIdentityParts {
  readonly primaryModel: string
  readonly providerLabel: string | null
  readonly technicalId: string
  readonly showTechnicalId: boolean
  readonly isLocal: boolean
  readonly slotKind: ExactSlotKind | null
}

function compactTokenCount(value: number): string {
  return formatCompactNumber(value).replace(/\.0([kMB])$/, '$1')
}

/** Why a saved runtime.toml runs no internal job. A file that has none leaves nothing to say. */
export function idleJobsNotice(registry: CommittedRuntimeExactOutputRegistryApplication): string | null {
  return registry.status === 'unpublished' && registry.reason !== null
    ? `내부 작업은 아직 돌지 않습니다: ${registry.reason}`
    : null
}

export function standingTone(standing: RuntimeStanding | null): RuntimeStandingTone {
  if (standing === null) return 'idle'
  switch (standing.state) {
    case 'verified':
      return 'ok'
    case 'deferred':
      return 'warn'
    case 'blocked':
    case 'blocked_account':
      return 'bad'
    case 'unverified':
      return 'idle'
    default: {
      const unreachable: never = standing.state
      return unreachable
    }
  }
}

export function credentialStateLabel(
  state: RuntimeCredentialState | undefined,
): CredentialStateDisplay | null {
  if (state === undefined) return null
  switch (state) {
    case 'configured':
      return { label: '설정됨', tone: 'ok' }
    case 'not_required':
      return { label: '불필요', tone: 'idle' }
    case 'client_managed':
      return { label: '클라이언트 인증', tone: 'info' }
    case 'person_scoped':
      return { label: '개인 인증', tone: 'info' }
    case 'missing':
      return { label: '키 없음', tone: 'bad' }
    case 'unconfigured':
      return { label: '미설정', tone: 'warn' }
    default: {
      const unreachable: never = state
      return unreachable
    }
  }
}

export function shouldHighlightCredentialState(
  state: RuntimeCredentialState | undefined,
): boolean {
  if (state === undefined) return false
  switch (state) {
    case 'missing':
    case 'unconfigured':
    case 'client_managed':
    case 'person_scoped':
      return true
    case 'configured':
    case 'not_required':
      return false
    default: {
      const unreachable: never = state
      return unreachable
    }
  }
}

export function contextWindowLabel(
  effectiveMaxContext: number | null | undefined,
  maxOutputTokens?: number | null,
): string | null {
  const hasContext =
    typeof effectiveMaxContext === 'number'
    && Number.isFinite(effectiveMaxContext)
    && effectiveMaxContext > 0
  const hasOutput =
    typeof maxOutputTokens === 'number'
    && Number.isFinite(maxOutputTokens)
    && maxOutputTokens > 0

  if (hasContext && hasOutput) {
    return `${compactTokenCount(effectiveMaxContext)} ctx · 출력 ${compactTokenCount(maxOutputTokens)}`
  }
  if (hasContext) {
    return `${compactTokenCount(effectiveMaxContext)} ctx`
  }
  if (hasOutput) {
    return `출력 ${compactTokenCount(maxOutputTokens)}`
  }
  return null
}

export function runtimeIdentityParts(
  runtimeId: string,
  rt: RuntimeResolution | undefined,
): RuntimeIdentityParts {
  if (rt === undefined) {
    return {
      primaryModel: runtimeId,
      providerLabel: null,
      technicalId: runtimeId,
      showTechnicalId: false,
      isLocal: false,
      slotKind: null,
    }
  }
  const model = rt.model.trim()
  const primaryModel = model.length > 0 ? model : runtimeId
  const provider = rt.provider.trim()
  const providerFallback = rt.provider_id.trim()
  const providerLabel = provider.length > 0 ? provider : (providerFallback.length > 0 ? providerFallback : null)
  return {
    primaryModel,
    providerLabel,
    technicalId: runtimeId,
    showTechnicalId: primaryModel !== runtimeId,
    isLocal: rt.is_local,
    slotKind: rt.exact_slot_kind ?? null,
  }
}

export function failedAttemptReasonLabel(failure: RuntimeAttemptFailure): string {
  switch (failure) {
    case 'server_error':
      return '제공사 서버 오류'
    case 'provider_capacity':
      return '제공사 용량 부족'
    case 'network_transient':
      return '일시적 네트워크 오류'
    case 'provider_timeout':
      return '제공사 응답 시간 초과'
    default: {
      const unreachable: never = failure
      return unreachable
    }
  }
}
