// MASC Dashboard — Keeper deletions that stopped partway: list them and retry
// their cleanup.

import { isRecord } from '../lib/type-guards'
import { apiGet, apiMutate, type ApiError } from '../core/transport'
import type { Result } from '../lib/result'

// Both retry routes accept with the receipt the purge route returns: the
// Keeper name and the id of the deletion operation.
export interface KeeperPurgeResponse {
  ok: true
  accepted: true
  target_kind: 'keeper'
  keeper_name: string
  operation_id: string
  operation_kind?: 'configuration_removal'
}

export function decodeKeeperPurgeResponse(value: unknown, requestedName: string): KeeperPurgeResponse {
  if (!isRecord(value) || value.ok !== true || value.accepted !== true
      || value.target_kind !== 'keeper' || value.keeper_name !== requestedName.trim()
      || 'error' in value || 'error_code' in value
      || ('operation_kind' in value && value.operation_kind !== 'configuration_removal')
      || typeof value.operation_id !== 'string' || !value.operation_id.trim()
      || value.operation_id !== value.operation_id.trim()) {
    throw new Error('Keeper 삭제 접수 응답의 대상 또는 작업 ID가 올바르지 않습니다')
  }
  return {
    ok: true, accepted: true, target_kind: 'keeper',
    keeper_name: value.keeper_name, operation_id: value.operation_id,
    ...(value.operation_kind === 'configuration_removal' ? { operation_kind: value.operation_kind } : {}),
  }
}

const purgePhaseLabels = {
  prepared: '종료 접수',
  joining_lanes: '실행 중인 레인 종료 대기',
  joined_idle: '레인 종료 확인',
  finalizing_tasks: '소유한 Task 정리 중',
  cleanup_ready: '파일 정리 준비',
  reconciliation_required: '진행 중이던 도구 실행 결과 확인 필요',
  finalized: '종료 처리됨 · 추가 정리 완료 확인 중',
  owner_absent: '실행 소유자 부재',
  operator_absence_acknowledged: '운영자가 소유자 부재 확인',
  blocked: '종료 작업 중단',
  superseded: '다른 운영 작업으로 대체됨',
  cleanup_required: '설정 정리 실패',
  artifacts_removed: '설정 파일 제거 대기',
  removed: '설정 삭제 및 정리 완료',
} as const

export interface KeeperPurgeStatus {
  kind: 'runtime_shutdown' | 'configuration_removal'
  source: { path: string; sha256: string } | null
  keeperName: string
  operationId: string
  completed: boolean
  canRetry: boolean
  phase: keyof typeof purgePhaseLabels
  description: string
}

function decodeKeeperPurgeStatus(value: unknown): KeeperPurgeStatus {
  if (!isRecord(value) || !isRecord(value.operation)
    || !isRecord(value.operation.phase) || value.operation.phase.kind !== value.phase
    || typeof value.operation.keeper_name !== 'string' || !value.operation.keeper_name.trim()
    || typeof value.operation.operation_id !== 'string' || !value.operation.operation_id.trim()
    || typeof value.completed !== 'boolean'
    || typeof value.can_retry !== 'boolean'
    || typeof value.phase !== 'string'
    || !Object.prototype.hasOwnProperty.call(purgePhaseLabels, value.phase)
    || !(value.failure === null || typeof value.failure === 'string')
    || (value.completed && (value.phase !== 'finalized' || value.failure !== null))
    || (value.can_retry && (value.completed || value.phase !== 'finalized'))) {
    throw new Error('삭제 상태 응답의 작업 식별자 또는 상태가 올바르지 않습니다')
  }
  if (value.phase === 'cleanup_required' || value.phase === 'artifacts_removed' || value.phase === 'removed') {
    throw new Error('런타임 종료 기록에 설정 전용 삭제 상태가 들어 있습니다')
  }
  let completed = false
  let canRetry = false
  if (value.phase === 'finalized') {
    const evidence = value.operation.phase.evidence
    if (!isRecord(evidence) || !isRecord(evidence.completion)
      || evidence.completion.action !== 'dashboard_keeper_purged') {
      throw new Error('런타임 삭제 완료 영수증이 없습니다')
    }
    const kind = evidence.completion.kind
    if (kind !== 'delivered' && kind !== 'pending' && kind !== 'delivery_failed') {
      throw new Error('알 수 없는 삭제 정리 영수증 상태입니다')
    }
    completed = kind === 'delivered'
    canRetry = kind === 'pending' || kind === 'delivery_failed'
  }
  if (value.completed !== completed || value.can_retry !== canRetry) {
    throw new Error('삭제 표시 상태가 종료 원장과 모순됩니다')
  }
  const label = value.completed ? '삭제 및 정리 완료'
    : value.phase === 'finalized' && value.failure !== null ? '파일·설정 정리 실패'
    : purgePhaseLabels[value.phase as keyof typeof purgePhaseLabels]
  return { kind: 'runtime_shutdown', source: null, keeperName: value.operation.keeper_name, operationId: value.operation.operation_id,
    phase: value.phase as keyof typeof purgePhaseLabels,
    completed: value.completed, canRetry: value.can_retry,
    description: value.failure ? `${label}: ${value.failure}` : label }
}

export function retryKeeperDeletion(
  operation: Pick<KeeperPurgeStatus, 'kind' | 'keeperName' | 'operationId'>,
): Promise<Result<KeeperPurgeResponse, ApiError>> {
  const path = operation.kind === 'configuration_removal'
    ? '/api/v1/dashboard/keepers/configuration-deletions/retry'
    : '/api/v1/dashboard/keepers/deletions/retry'
  return apiMutate<KeeperPurgeResponse>('POST', path, {
    keeper_name: operation.keeperName,
    operation_id: operation.operationId,
  }, {
    decode: (raw) => {
      const receipt = decodeKeeperPurgeResponse(raw, operation.keeperName)
      if (receipt.operation_id !== operation.operationId) throw new Error('재시도 응답의 삭제 작업 ID가 다릅니다')
      return receipt
    },
  })
}

export interface KeeperDeletionInventory {
  configurationErrors: string[]
  operations: KeeperPurgeStatus[]
  errors: { keeperName: string; operationId: string; error: string }[]
}

/** Resolve just one operation. A missing or ambiguous record cannot confirm
 * cleanup, even if another operation has removed a Keeper of the same name. */
export function keeperDeletionStatus(
  inventory: KeeperDeletionInventory,
  receipt: KeeperPurgeResponse,
): KeeperPurgeStatus | null {
  const kind = receipt.operation_kind ?? 'runtime_shutdown'
  const matches = inventory.operations.filter(row =>
    row.operationId === receipt.operation_id && row.keeperName === receipt.keeper_name)
  if (matches.length !== 1 || matches[0]?.kind !== kind
    || inventory.errors.some(row =>
      row.operationId === receipt.operation_id && row.keeperName === receipt.keeper_name)) return null
  return matches[0]
}

export function fetchKeeperDeletions(signal?: AbortSignal): Promise<Result<KeeperDeletionInventory, ApiError>> {
  return apiGet<KeeperDeletionInventory>('/api/v1/dashboard/keepers/deletions', {
    signal,
    decode: decodeKeeperDeletionInventory,
  })
}

function decodeKeeperDeletionInventory(value: unknown): KeeperDeletionInventory {
  if (!isRecord(value) || !Array.isArray(value.operations) || !Array.isArray(value.errors)
    || !Array.isArray(value.configuration_removals) || !Array.isArray(value.configuration_errors)) {
    throw new Error('삭제 기록 응답 형식이 올바르지 않습니다')
  }
  const configurationRows: KeeperPurgeStatus[] = value.configuration_removals.map((row: unknown) => {
    if (!isRecord(row) || row.kind !== 'configuration_removal' || !isRecord(row.state)
      || typeof row.operation_id !== 'string' || !row.operation_id.trim()
      || typeof row.keeper_name !== 'string' || !row.keeper_name.trim()
      || typeof row.source_path !== 'string' || !row.source_path.trim()
      || typeof row.source_sha256 !== 'string' || !row.source_sha256.trim()
      || !(row.state.error === null || typeof row.state.error === 'string')) {
      throw new Error('설정 삭제 기록 형식이 올바르지 않습니다')
    }
    const phase = row.state.kind
    if (phase !== 'prepared' && phase !== 'cleanup_required' && phase !== 'artifacts_removed' && phase !== 'removed') {
      throw new Error('알 수 없는 설정 삭제 상태입니다')
    }
    if (((phase === 'removed' || phase === 'prepared') && row.state.error !== null)
      || (phase === 'cleanup_required' && (typeof row.state.error !== 'string' || !row.state.error.trim()))) {
      throw new Error('설정 삭제 상태와 오류 정보가 모순됩니다')
    }
    const label = phase === 'prepared' ? '설정 삭제 접수' : purgePhaseLabels[phase]
    return { kind: 'configuration_removal', source: { path: row.source_path, sha256: row.source_sha256 },
      keeperName: row.keeper_name, operationId: row.operation_id, phase,
      completed: phase === 'removed', canRetry: phase !== 'removed',
      description: row.state.error ? `${label}: ${row.state.error}` : label }
  })
  const configurationErrors = value.configuration_errors.map((error: unknown) => {
    if (typeof error !== 'string') throw new Error('설정 삭제 조회 오류 형식이 올바르지 않습니다')
    return error
  })
  const operations = [...value.operations.map(decodeKeeperPurgeStatus), ...configurationRows]
  const errors = value.errors.map((error: unknown) => {
    if (!isRecord(error) || typeof error.keeper_name !== 'string'
      || typeof error.operation_id !== 'string' || typeof error.error !== 'string') {
      throw new Error('삭제 기록 오류 정보가 올바르지 않습니다')
    }
    return { keeperName: error.keeper_name, operationId: error.operation_id, error: error.error }
  })
  return { operations, errors, configurationErrors }
}
