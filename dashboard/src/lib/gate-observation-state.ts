import type { KeeperApprovalQueueState } from '../types'
import { isRecord } from './type-guards'

export function decodeKeeperApprovalQueueState(
  raw: unknown,
): Exclude<KeeperApprovalQueueState, { state: 'observation_error' }> | null {
  if (!isRecord(raw)) return null
  if (raw.state === 'ready' && Object.keys(raw).length === 1) {
    return { state: 'ready' }
  }
  if (
    raw.state === 'unavailable'
    && raw.code === 'reset_required'
    && typeof raw.title === 'string'
    && raw.title.trim() !== ''
    && typeof raw.operator_detail === 'string'
    && raw.operator_detail.trim() !== ''
    && raw.severity === 'bad'
    && raw.icon === '!'
    && Object.keys(raw).length === 6
  ) {
    return {
      state: 'unavailable',
      code: 'reset_required',
      title: raw.title.trim(),
      operator_detail: raw.operator_detail.trim(),
      severity: 'bad',
      icon: '!',
    }
  }
  return null
}
