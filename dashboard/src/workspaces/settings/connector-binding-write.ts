import { apiMutate } from '../../core/transport'
import { pushShellToast } from '../../shell/shell-state'

import { bindingObservation, type BindingAction, type BindingBody, type BindingObservation } from '../runtime/connector-bindings'

type BindingWrite =
  | { ok: true; refresh: true; observed: BindingObservation }
  | { ok: false; refresh: boolean; message: string }

export async function changeBinding(connector: string, action: BindingAction, sent: BindingBody): Promise<BindingWrite> {
  const reply = await apiMutate<unknown>('POST',
    `/api/v1/gate/connector/${action}?name=${encodeURIComponent(connector)}`, sent)
  if (reply.ok) {
    const observed = bindingObservation(reply.value, connector, action, sent)
    if (observed !== null) return { ok: true, observed, refresh: true }
  } else {
    const { status } = reply.error
    if (status !== null && status >= 400 && status < 500 && status !== 408) {
      return { ok: false, refresh: action === 'unbind' && (status === 409 || status === 404), message: `HTTP ${status} · ${reply.error.message}` }
    }
  }
  return { ok: false, refresh: true, message: '저장 여부를 확인하지 못했습니다. 다시 요청하기 전에 연결 목록을 확인하세요.' }
}

export interface CommittedBinding {
  readonly connector: string
  readonly action: BindingAction
  readonly body: BindingBody
  readonly saved: string
}

export function reportBindingChange(
  change: CommittedBinding, observed: BindingObservation,
  onBindingCommitted: ((change: CommittedBinding) => void) | undefined,
  onMutated: () => void,
): void {
  if (onBindingCommitted) onBindingCommitted(change)
  else {
    onMutated()
    showBindingChange(change.saved, observed)
  }
}

export function showBindingChange(saved: string, observed: BindingObservation): void {
  switch (observed) {
    case 'as-written': pushShellToast(saved, 'success'); break
    case 'different': pushShellToast(`${saved} 다시 읽은 설정은 다릅니다.`, 'warning'); break
    case 'unavailable': pushShellToast(`${saved} 최신 연결 목록은 확인하지 못했습니다.`, 'warning'); break
  }
}
