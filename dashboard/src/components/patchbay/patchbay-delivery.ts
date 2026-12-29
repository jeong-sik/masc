import type { ApprovalStep, TurnApproval } from '../../api/patchbay-turn-approvals'
import { formatTimeHms } from '../../lib/format-time'
import { html } from '../../lib/html'
import type { RunCall, TurnCalls } from '../../patchbay/passage-evidence'
import './patchbay-delivery.css'

export const stepLabel: Record<ApprovalStep['kind'], string> = {
  REQUESTED: '승인 요청', CONSUMED: '승인권 사용', ALLOWED: 'Gate 통과', CLOSED_UNUSED: '미사용 종료',
}

export function elapsed(from: number, to: number | null) {
  if (to === null) return '시각 미보고'
  if (to < from || !Number.isFinite(to - from)) return '시각 역전'
  return `${(to - from).toLocaleString('ko-KR', { maximumFractionDigits: 3 })}초`
}

export function receiptLabel(call: RunCall) {
  if (call.tool !== 'keeper_surface_post') return null
  switch (call.post?.kind) {
    case 'posted': {
      const name = call.post.service === 'slack' ? 'Slack' : 'Discord'
      return call.post.hasReceipt ? `${name} 접수 확인` : `${name} 발신 보고 · 접수 ID 없음`
    }
    case 'not_sent': return '발신 전 중단'
    case 'applied_with_failure': return '발신 후 오류 · 재전송 주의'
    case 'unconfirmed': return '발신 여부 불명 · 재전송 주의'
    case undefined: return '외부 접수 미확인'
  }
}

// A Hitl stimulus joins a decision to a *turn*. It cannot attribute any
// particular tool in that turn. A post must also carry the one-shot id.
export function postForApproval(row: TurnApproval, calls: readonly RunCall[]) {
  if (row.kind !== 'decided' || row.decision !== 'approve' || !row.approvalRef
    || row.tool !== 'keeper_surface_post') return null
  const found = calls.filter(call => call.tool === row.tool && call.outcome === 'succeeded'
    && call.post?.kind === 'posted' && call.post.approvalRef === row.approvalRef)
  return found.length === 1 ? found[0] : null
}

export function DeliveryTrail({ decisions, calls, follow, linked }: {
  readonly decisions: readonly TurnApproval[]
  readonly calls?: TurnCalls | null
  readonly follow?: TurnCalls | null
  readonly linked?: readonly TurnApproval[]
}) {
  if (!decisions.length) return null
  return html`
    <section className="pb-delivery" aria-label="승인별 실행과 발신">
      <strong>승인에서 발신까지</strong>
      ${decisions.map((row, index) => {
        const decided = row.kind === 'decided' ? row : null
        const steps = decided?.steps ?? []
        const requested = steps.filter(step => step.kind === 'REQUESTED')
        const grant = steps.filter(step => step.kind !== 'REQUESTED')
        const inFollow = linked?.some(item => item.id === row.id)
        const exact = postForApproval(row, [...(calls?.entries ?? []), ...(inFollow ? follow?.entries ?? [] : [])])
        const stopped = row.kind === 'pending' || row.decision === 'reject'
          || grant.some(step => step.kind === 'CLOSED_UNUSED')
        const posted = row.tool === 'keeper_surface_post'
        return html`
          <article key=${row.id}>
            <div>
              <strong>${index + 1} · ${row.tool}</strong>
              <span>${decided ? decided.decision === 'approve' ? '승인' : '거절' : '승인 대기'} · ${formatTimeHms(row.at)}</span>
              ${decided && requested.length === 1 && html`<span>판정까지 ${elapsed(requested[0]!.at, row.at)}</span>`}
            </div>
            <div>
              <strong>승인권</strong>
              ${grant.length ? grant.map((step, i) => html`<span key=${i}>${stepLabel[step.kind]} · ${formatTimeHms(step.at)}</span>`)
                : html`<span>${stopped ? '해당 없음' : decided?.steps ? '최근 사용 기록 없음' : '사용 기록 미확인'}</span>`}
            </div>
            <div>
              <strong>실행 연결</strong>
              <span>${exact ? '이 승인으로 발신 도구 실행' : inFollow ? '판정을 받은 후속 턴' : stopped ? '해당 없음' : '연결 미확인'}</span>
              ${exact && html`<span>판정 후 결과까지 ${elapsed(row.at, exact.at)}</span>`}
            </div>
            <div data-ack=${exact?.post?.kind === 'posted' && exact.post.hasReceipt ? 'confirmed' : undefined}>
              <strong>외부 접수</strong>
              <span>${exact ? receiptLabel(exact) : !posted ? '발신 도구 아님' : stopped ? '해당 없음' : '이 승인과 직접 연결된 접수 기록 없음'}</span>
            </div>
          </article>
        `
      })}
      <p>외부 접수는 커넥터가 ID를 반환한 경우입니다. 수신자의 열람 여부는 알 수 없습니다.
        승인 참조값이 없는 발신은 아래에서 턴별로 확인하세요.</p>
    </section>
  `
}
