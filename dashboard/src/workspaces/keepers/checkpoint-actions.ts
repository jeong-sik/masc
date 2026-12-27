import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { activeWorkspaceId, authSession, canManageWorkspaceContent, isEpochCurrent } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { html } from '../../lib/html'
import {
  applyCheckpointCleanup, previewCheckpointCleanup,
  type CleanupPreview, type CleanupReceipt, type ReviewedCleanup,
} from './checkpoint-cleanup-api'
import { canAdminOperatorKeeper } from './keeper-access'
import type { CheckpointInventoryData, KeeperOwnership } from './types'

interface Props {
  readonly keeper: string
  readonly epoch: number
  readonly workspace: string
  readonly ownership?: KeeperOwnership
  readonly inventory: CheckpointInventoryData | null
  readonly clear: () => Promise<void>
  readonly reset: () => Promise<void>
  readonly refresh: (applied: boolean) => void
}

type State =
  | { readonly kind: 'idle' }
  | { readonly kind: 'confirm', readonly action: 'clear' | 'reset', readonly revision: string }
  | { readonly kind: 'working', readonly message: string }
  | { readonly kind: 'failed', readonly message: string }
  | { readonly kind: 'preview', readonly plan: CleanupPreview, readonly source: CheckpointInventoryData }
  | CleanupReceipt

function failure(error: ApiError, applying: boolean): State {
  if (error.status === 409) {
    return { kind: 'failed', message: `현재 상태에서는 정리할 수 없습니다. ${error.message}` }
  }
  const summary = applying
    ? '정리 결과를 확인하지 못했습니다. 현재 체크포인트와 백업을 확인하세요.'
    : '정리할 내용을 불러오지 못했습니다.'
  return { kind: 'failed', message: `${summary} ${error.message}` }
}

function Summary({ plan }: { readonly plan: CleanupPreview | CleanupReceipt }) {
  const { report, keeper, history, warnings } = plan
  const count = (value: number) => value.toLocaleString('ko-KR')
  return html`
    <div className="kp-cleanup">
      <strong>${keeper} · ${plan.kind === 'applied' ? '정리 결과' : '정리 미리보기'}</strong>
      <dl>
        <dt>메시지</dt><dd>${count(report.before)} → ${count(report.after)}개</dd>
        <dt>저장 크기</dt><dd>${count(report.bytesBefore)} → ${count(report.bytesAfter)} B</dd>
        <dt>추론 기록 삭제</dt><dd>${count(report.reasoning)}개</dd>
        <dt>도구 결과 비우기</dt><dd>${count(report.tools)}개</dd>
        <dt>이력 삭제 대상</dt><dd>${count(history)}개</dd>
      </dl>
      ${report.dropped > 0 && html`
        <div className="kp-notice" data-tone="warn" role="alert">
          도구 호출과 응답이 맞지 않는 지점부터 메시지 ${count(report.dropped)}개를 ${plan.kind === 'applied' ? '삭제했습니다.' : '삭제합니다.'}
        </div>
      `}
      ${warnings.length > 0 && html`<div role="alert" className="kp-notice" data-tone="warn">${warnings.join('\n')}</div>`}
    </div>
  `
}

function ConfirmCleanup({ plan, submit }: {
  readonly plan: ReviewedCleanup
  readonly submit: () => void
}) {
  const [name, setName] = useState('')
  return html`
    <div className="kp-cleanup">
      <div className="kp-notice" data-tone="warn">
        ${plan.history > 0
          ? '목록에서 생략한 사본도 이력에 포함됩니다. 현재 체크포인트만 백업합니다. 삭제한 과거 이력은 백업으로 복구할 수 없습니다.'
          : '현재 체크포인트를 백업합니다.'}
      </div>
      <label>
        정리할 Keeper 이름을 입력하세요
        <input type="text" value=${name} autoComplete="off" spellCheck=${false}
          placeholder=${plan.keeper} onChange=${(event: ChangeEvent<HTMLInputElement>) => setName(event.currentTarget.value)} />
      </label>
      <button type="button" className="kp-btn-danger" disabled=${name !== plan.keeper}
        onClick=${() => { if (name === plan.keeper) submit() }}>백업 후 청소</button>
    </div>
  `
}

// The parent keys this view by session, workspace, Keeper and ownership.
// Only one confirmation or write can be active in this card.
export function KeeperCheckpointActions(props: Props) {
  const { keeper, inventory, epoch, workspace, ownership } = props
  const [state, setState] = useState<State>({ kind: 'idle' })
  const mounted = useRef(false)
  const busy = useRef(false)
  useLayoutEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  const current = () => mounted.current && isEpochCurrent(epoch) && activeWorkspaceId.peek() === workspace
  const canClean = (session: typeof authSession.value) =>
    canAdminOperatorKeeper(ownership, session) && canManageWorkspaceContent(session)
  const allowed = canClean(authSession.value)
  const available = inventory !== null && inventory.keeper === keeper
    && inventory.trace_id.trim() !== '' && inventory.current_status === 'available' && inventory.current !== null
  const revision = inventory?.current?.snapshot_id ?? inventory?.trace_id ?? 'none'
  const cancel = () => setState({ kind: 'idle' })

  const run = async (message: string, perform: () => Promise<State>) => {
    if (busy.current || !current()) return
    busy.current = true
    setState({ kind: 'working', message })
    try {
      const result = await perform()
      if (current()) setState(result)
    } finally {
      busy.current = false
    }
  }

  const preview = () => {
    if (!available || !canClean(authSession.peek())) return
    return run('정리할 내용을 확인하고 있습니다.', async () => {
      const result = await previewCheckpointCleanup({ keeper, trace: inventory.trace_id })
      return result.ok
        ? { kind: 'preview', plan: result.value, source: inventory }
        : failure(result.error, false)
    })
  }

  const apply = (plan: ReviewedCleanup) => {
    if (state.kind !== 'preview' || state.plan !== plan || state.source !== inventory
      || !available || !canClean(authSession.peek())) return
    return run('백업을 만든 뒤 체크포인트를 정리하고 있습니다.', async () => {
      const result = await applyCheckpointCleanup(plan)
      if (current() && canClean(authSession.peek())) props.refresh(result.ok)
      return result.ok ? result.value : failure(result.error, true)
    })
  }

  if (state.kind === 'working') return html`<div role="status" className="kp-roster-sub">${state.message}</div>`
  if (allowed && state.kind === 'preview') {
    const plan = state.plan
    const stale = !available || state.source !== inventory
    return html`
      ${stale
        ? html`<div role="alert">체크포인트를 다시 읽었습니다. 정리할 내용을 다시 확인하세요.</div>`
        : html`
            <${Summary} plan=${plan} />
            ${plan.kind === 'registered' && html`<div role="status">일시 정지만으로는 정리할 수 없습니다. Keeper를 완전히 멈추고 다시 미리 보세요.</div>`}
            ${plan.kind === 'unchanged' && html`<div role="status">정리할 내용이 없습니다.</div>`}
            ${plan.kind === 'ready' && html`
              <${TargetLockedAction} lockedEpoch=${epoch} currentRevision=${inventory.trace_id}
                target=${{ workspaceId: workspace, keeper, requestId: plan.previewId, revision: plan.trace }}>
                <${ConfirmCleanup} plan=${plan} submit=${() => apply(plan)} />
              <//>
            `}
          `}
      <div className="kp-lifecycle-bar">
        <button type="button" className="btn-ghost" disabled=${!available} onClick=${preview}>다시 미리보기</button>
        <button type="button" className="btn-ghost" onClick=${cancel}>취소</button>
      </div>
    `
  }

  return html`
    ${allowed && state.kind === 'failed' && html`<div role="alert" className="kp-notice" data-tone="bad">${state.message}</div>`}
    ${allowed && state.kind === 'applied' && html`
      <${Summary} plan=${state} />
      <div className="kp-cleanup" role="status">
        <strong>현재 체크포인트를 정리했습니다.</strong>
        <div>백업 위치</div><code>${state.backup}</code>
      </div>
    `}
    <div className="kp-lifecycle-bar">
      ${allowed && html`<button type="button" className="btn-ghost"
        disabled=${!available} onClick=${preview}>정리 미리보기</button>`}
      ${(['clear', 'reset'] as const).map((action) => html`
        <button key=${action} type="button" className=${action === 'clear' ? 'btn-ghost' : 'kp-btn-danger'}
          onClick=${() => state.kind === 'confirm' && state.action === action
            ? cancel() : setState({ kind: 'confirm', action, revision })}>
          ${action === 'clear' ? 'Clear Context…' : 'Reset Keeper…'}
        </button>
      `)}
    </div>
    ${state.kind === 'confirm' && html`
      <${TargetLockedAction} lockedEpoch=${epoch} currentRevision=${revision}
        target=${{ workspaceId: workspace, keeper, requestId: `${state.action}:${keeper}`, revision: state.revision }}>
        <button type="button" className="kp-btn-danger"
          onClick=${() => run('요청을 보내고 있습니다.', async () => {
            await props[state.action]()
            return { kind: 'idle' }
          })}>
          ${state.action === 'clear' ? 'Clear Context 실행 확인' : 'Reset Keeper 실행 확인'}
        </button>
        <button type="button" className="btn-ghost" onClick=${cancel}>취소</button>
      <//>
    `}
  `
}
