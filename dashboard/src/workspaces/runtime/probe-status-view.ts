/**
 * How the Lanes probe list words what it found
 * (GET /api/v1/dashboard/runtime-probe).
 *
 * The server sends a probe row's status as one of a closed set of strings
 * (lib/server/server_dashboard_http_runtime_info.ml). A string outside the
 * set is shown as itself and said to be unknown, never read as one of them.
 */

import type { RuntimeProbePayload } from './types'

const PROBE_STATUSES = [
  'reachable',
  'auth_failed',
  'endpoint_not_found',
  'server_error',
  'http_error',
  'unknown_http_status',
  'network_error',
  'refused',
  'missing_auth',
  'invalid_endpoint',
  'invalid_execution_transport',
  'skipped_cli',
  'skipped_native_auth',
] as const

export type RuntimeProbeStatus = (typeof PROBE_STATUSES)[number]

/** `ok`: it answered; `skipped`: the probe does not call it; `failed`: it did
 *  not answer, or the status is unknown. */
export type ProbeTone = 'ok' | 'skipped' | 'failed'

export interface ProbeStatusView {
  readonly label: string
  readonly tone: ProbeTone
}

function isProbeStatus(raw: string): raw is RuntimeProbeStatus {
  return (PROBE_STATUSES as readonly string[]).includes(raw)
}

export function probeStatusView(raw: string): ProbeStatusView {
  if (!isProbeStatus(raw)) return { label: `모르는 상태 (${raw})`, tone: 'failed' }
  switch (raw) {
    case 'reachable':
      return { label: '응답함', tone: 'ok' }
    case 'auth_failed':
      return { label: '인증 거절', tone: 'failed' }
    case 'endpoint_not_found':
      return { label: '주소 없음', tone: 'failed' }
    case 'server_error':
      return { label: '제공자 서버 오류', tone: 'failed' }
    case 'http_error':
      return { label: 'HTTP 오류', tone: 'failed' }
    case 'unknown_http_status':
      return { label: '응답 코드 모름', tone: 'failed' }
    case 'network_error':
      return { label: '연결 안 됨', tone: 'failed' }
    // The account seal refused the probe's credential before anything was
    // sent (for example a Runtime registered to a person, probed as the
    // operator). The server marks it skipped, not failed.
    case 'refused':
      return { label: '이 계정으로는 확인 안 함', tone: 'skipped' }
    case 'missing_auth':
      return { label: '인증 정보 없음', tone: 'failed' }
    case 'invalid_endpoint':
      return { label: '주소 설정 오류', tone: 'failed' }
    case 'invalid_execution_transport':
      return { label: '실행 방식 설정 오류', tone: 'failed' }
    case 'skipped_cli':
      return { label: 'CLI 라 확인 안 함', tone: 'skipped' }
    case 'skipped_native_auth':
      return { label: '로그인 계정이라 확인 안 함', tone: 'skipped' }
  }
}

export function probeTonePillStyle(tone: ProbeTone) {
  switch (tone) {
    case 'ok':
      return { background: 'var(--ok-soft)', border: '1px solid var(--ok-border)', color: 'var(--ok-fg)' }
    case 'skipped':
      return { background: 'var(--info-soft)', border: '1px solid var(--info-border)', color: 'var(--info-fg)' }
    case 'failed':
      return { background: 'var(--err-soft)', border: '1px solid var(--err-border)', color: 'var(--err-fg)' }
  }
}

/** How fresh the probe answer is. */
export function probeRefreshLabel(state: RuntimeProbePayload['refresh_state']): string {
  switch (state) {
    case 'fresh':
      return '방금 확인했어요'
    case 'recent':
      return '조금 전에 확인했어요'
    case 'served_stale':
      return '이전 확인 결과예요'
    case 'warming_up':
      return '확인하는 중이에요'
  }
}
