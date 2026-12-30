import { isNonBlank, isRecord } from '../../lib/type-guards'
import { isUuid } from '../../lib/uuid'
import { parseKeeperPhase, type KeeperPhase } from './keeper-health'

export type KeeperCommand =
  | { readonly action: 'boot' | 'shutdown' | 'pause' | 'reset' }
  | { readonly action: 'clear'; readonly reason: string }
  | { readonly action: 'resume'; readonly operation: string }
  | { readonly action: 'interrupt'; readonly token: string }

export type KeeperReceipt =
  | { readonly kind: 'applied' | 'already_live' | 'already_absent' | 'signalled' }
  | { readonly kind: 'submitted' | 'already_pending'; readonly operation: string }
  | { readonly kind: 'pause'; readonly phase: KeeperPhase | 'unregistered' }
  | { readonly kind: 'resume'; readonly phase: KeeperPhase }
  | { readonly kind: 'projection_failed'; readonly reason: string }
  | { readonly kind: 'observed_turn_changed' | 'settling' | 'maintenance_running' | 'slot_held_by_autonomous_turn' }
  | { readonly kind: 'interrupt_failed'; readonly detail: string; readonly incident: string }

function check(condition: unknown): asserts condition {
  if (!condition) throw new Error('요청한 Keeper와 작업의 처리 결과를 확인할 수 없습니다.')
}

function absent(value: Record<string, unknown>, ...keys: string[]) {
  check(keys.every(key => !(key in value)))
}

// An observed-turn command is scoped by its token. The server echoes that
// token even when the selected turn gave up its slot before the POST.
function interrupt(raw: Record<string, unknown>, token: string): KeeperReceipt {
  check(isUuid(token) && raw.interrupt_token === token)
  absent(raw, 'request_id', 'paused', 'cancelled', 'action', 'name', 'committed', 'error')
  if (raw.reason === 'cancel_failed' || raw.reason === 'interrupt_failed') {
    check(raw.signalled === false && isNonBlank(raw.detail) && isNonBlank(raw.incident_id)
      && isNonBlank(raw.error_code))
    return { kind: 'interrupt_failed', detail: raw.detail, incident: raw.incident_id }
  }
  check(isNonBlank(raw.chat_control_token))
  absent(raw, 'detail', 'error_code', 'incident_id')
  if (raw.signalled === true) {
    absent(raw, 'reason')
    return { kind: 'signalled' }
  }
  check(raw.signalled === false)
  switch (raw.reason) {
    case 'observed_turn_changed':
    case 'settling':
    case 'maintenance_running':
    case 'slot_held_by_autonomous_turn':
      return { kind: raw.reason }
    default: throw new Error('턴을 중단할 수 없었던 이유가 확인되지 않습니다.')
  }
}

function directive(raw: Record<string, unknown>, status: number, command: KeeperCommand): KeeperReceipt {
  check(raw.committed === true)
  if (command.action === 'resume') {
    const proof = raw.receipt
    check(raw.operation === 'resume_owner'
      && (raw.commit_status === 'committed' || raw.commit_status === 'already_committed')
      && isRecord(proof) && proof.operation === raw.operation && proof.keeper_name === raw.name
      && isNonBlank(command.operation) && proof.operator_operation_id === command.operation
      && isNonBlank(proof.expected_trace_id)
      && typeof proof.requested_at === 'number' && Number.isFinite(proof.requested_at) && proof.requested_at >= 0)
  } else {
    absent(raw, 'receipt', 'operation', 'commit_status')
  }
  if (status === 202) {
    check(raw.ok === false && raw.projection === 'committed_followup_failed' && isNonBlank(raw.error))
    return { kind: 'projection_failed', reason: raw.error }
  }
  if (command.action === 'pause' && raw.projection === 'unregistered') {
    return { kind: 'pause', phase: 'unregistered' }
  }
  const phase = typeof raw.projection === 'string' ? parseKeeperPhase(raw.projection) : null
  check(phase !== null && phase === raw.projection)
  if (command.action === 'pause') {
    check(phase !== 'running')
    return { kind: 'pause', phase }
  }
  check(command.action === 'resume' && phase !== 'paused')
  return { kind: 'resume', phase }
}

export function decodeKeeperReceipt(raw: unknown, status: number, keeper: string, command: KeeperCommand): KeeperReceipt {
  check(isRecord(raw) && isNonBlank(keeper))
  absent(raw, 'success', 'schema_version')
  if (command.action === 'interrupt') {
    check(status === 200 && raw.keeper_name === keeper && isNonBlank(raw.actor))
    absent(raw, 'ok', 'current_request_id', 'turn_id')
    return interrupt(raw, command.token)
  }
  check(raw.action === command.action && raw.name === keeper)
  if (status === 200) {
    check(raw.ok === true)
    absent(raw, 'error', 'error_code')
  } else {
    check(status === 202 && (command.action === 'resume' || command.action === 'pause'))
  }
  if (command.action !== 'boot') absent(raw, 'already_live', 'signalled')
  if (command.action !== 'shutdown') absent(raw, 'already_absent', 'shutdown_status', 'operation_id')
  if (command.action === 'pause' || command.action === 'resume') return directive(raw, status, command)
  absent(raw, 'receipt', 'operation', 'commit_status', 'committed', 'projection')
  switch (command.action) {
    case 'shutdown':
      if ('already_absent' in raw) {
        check(raw.already_absent === true)
        absent(raw, 'operation_id', 'shutdown_status')
        return { kind: 'already_absent' }
      }
      check(isNonBlank(raw.operation_id) && raw.operation_id.trim() === raw.operation_id
        && (raw.shutdown_status === 'submitted' || raw.shutdown_status === 'already_pending'))
      return { kind: raw.shutdown_status, operation: raw.operation_id }
    case 'boot':
      if ('already_live' in raw || 'signalled' in raw) {
        check(raw.already_live === true && raw.signalled === true)
        return { kind: 'already_live' }
      }
      check('detail' in raw)
      return { kind: 'applied' }
    case 'clear':
      check('detail' in raw)
      return { kind: 'applied' }
    case 'reset':
      return { kind: 'applied' }
  }
}
