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

// Keep the short answer and its evidence on precisely the same join.
// A follow-up can contain other approvals and unrelated posts.
export function deliveryProofs(decisions: readonly TurnApproval[], calls?: TurnCalls | null,
  follow?: TurnCalls | null, linked?: readonly TurnApproval[]) {
  const seen = new Set<string>()
  const ambiguous = new Set<string>()
  for (const row of decisions) {
    if (row.kind !== 'decided' || !row.approvalRef) continue
    if (seen.has(row.approvalRef)) ambiguous.add(row.approvalRef)
    seen.add(row.approvalRef)
  }
  return decisions.map(row => {
    const inFollow = linked?.some(item => item.id === row.id) === true
    const grants = row.kind === 'decided' ? row.steps?.filter(step => step.kind !== 'REQUESTED') ?? [] : []
    const unused = grants.some(step => step.kind === 'CLOSED_UNUSED')
    const exact = unused || (row.kind === 'decided' && row.approvalRef && ambiguous.has(row.approvalRef))
      ? null : postForApproval(row, [...(calls?.entries ?? []), ...(inFollow ? follow?.entries ?? [] : [])])
    return { row, inFollow, grants, unused, exact }
  })
}

type Proof = ReturnType<typeof deliveryProofs>[number]

function lastConfirmed({ row, inFollow, grants, unused, exact }: Proof) {
  if (row.kind === 'pending') return { stage: 'pending', label: '승인 대기', note: '시간순 기록에서 요청을 열 수 있습니다.' }
  if (row.decision === 'reject') return { stage: 'rejected', label: '승인 거절', note: '이 요청에 실행 권한이 부여되지 않았습니다.' }
  if (unused) return { stage: 'unused', label: '승인권 미사용 종료', note: '이 승인권은 사용되지 않았습니다.' }
  if (exact?.post?.kind === 'posted') return exact.post.hasReceipt
    ? { stage: 'confirmed', label: receiptLabel(exact), note: '수신자의 열람 여부는 알 수 없습니다.' }
    : { stage: 'posted', label: receiptLabel(exact), note: '다시 보내기 전에 대상 대화를 확인하세요.' }
  const last = grants.some(step => step.kind === 'ALLOWED') ? { stage: 'allowed', label: 'Gate 통과' }
    : grants.some(step => step.kind === 'CONSUMED') ? { stage: 'consumed', label: '승인권 사용' }
    : inFollow ? { stage: 'received', label: '후속 턴이 판정을 받음' } : { stage: 'approved', label: '승인' }
  return { ...last, note: row.tool === 'keeper_surface_post'
    ? '게시 결과 미확인 · 다시 보내기 전에 후속 턴과 대상 대화를 확인하세요.'
    : '실행 여부는 턴별 기록에서 확인하세요.' }
}

export function LastApproval({ proof, index, target }: { proof: Proof; index: number; target: string }) {
  const { stage, label, note } = lastConfirmed(proof)
  return html`
    <div className="pb-last-stage" data-last-stage=${stage}>
      <span>${index + 1} · ${proof.row.tool}</span>
      <strong>${label}</strong>
      <span>${note}</span>
      <button type="button" className="pb-btn" aria-controls=${target}
        onClick=${() => document.getElementById(target)?.focus()}>근거 보기</button>
    </div>
  `
}

export function DeliveryTrail({ proofs, prefix }: { proofs: readonly Proof[]; prefix: string }) {
  if (!proofs.length) return null
  return html`
    <section className="pb-delivery" aria-label="승인별 실행과 발신">
      <strong>승인에서 발신까지</strong>
      ${proofs.map(({ row, grants: grant, inFollow, exact, unused }, index) => {
        const decided = row.kind === 'decided' ? row : null
        const steps = decided?.steps ?? []
        const requested = steps.filter(step => step.kind === 'REQUESTED')
        const stopped = row.kind === 'pending' || row.decision === 'reject' || unused
        const posted = row.tool === 'keeper_surface_post'
        return html`
          <article key=${row.id} id=${prefix + index} tabIndex=${-1}>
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
