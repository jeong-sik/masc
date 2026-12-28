/** A saved rule can ask the workspace Gate for a decision. This path has
 *  no jacks, cable ID, passage count or place in the editable document. */
import { useEffect, useMemo, useReducer, useRef, useState } from 'react'
import type { ApprovalRoute } from '../../api/dashboard-gate-read'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import { useFollowedReads } from '../../core/followed-reads'
import { formatDateTimeKo } from '../../lib/format-time'
import { decisionSourceBadge, gateDecisionLabel } from '../../lib/gate-approval-labels'
import { html } from '../../lib/html'
import { parseModuleAddr } from '../../lib/patchbay-address'
import type { PatchbayOutsideTextRule, PatchbayPatch } from '../../patchbay/patchbay-model'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { jobRunsPath, modelJobPath, patchbayPath, ROUTE } from '../../routes/paths'
import type { GateJudgeLane } from '../../types/gate'
import { approvalSummary } from './patchbay-approval-rules'
import { rackScopeOf } from './patchbay-rack-scope'
import './patchbay-approval-route.css'

type Read = NonNullable<PatchbayTransport['approvalRoute']>
type Route =
  | { kind: 'off' | 'loading' | 'unreadable' | 'failed' }
  | { kind: 'manual'; recent: ApprovalRoute['recent'] }
  | { kind: 'judge'; mode: 'auto_judge' | 'always_allow'; lane: GateJudgeLane | null; recent: ApprovalRoute['recent'] }

interface Source {
  readonly rule: PatchbayOutsideTextRule
  readonly from: Pick<PatchbayPatch, 'id' | 'name'> | null
}

// Approval rules can live in a separate patch. Keep each row's writer
// and effect together. Group membership alone does not identify a caller.
export function savedApprovalPath(stored: PatchbayPatch, patches: readonly PatchbayPatch[]) {
  const own = stored.outsideText ?? []
  const keepers = new Set(own.map(rule => rule.keeper))
  for (const key of rackScopeOf(stored.cables)) {
    const endpoint = parseModuleAddr(key)
    if (endpoint?.kind === 'keeper') keepers.add(endpoint.name)
  }
  if (!keepers.size) return null
  const sources: Source[] = []
  for (const patch of patches) {
    if (!patch.enabled) continue
    for (const rule of patch.outsideText ?? []) {
      if (keepers.has(rule.keeper)) sources.push({ rule, from: patch.id === stored.id ? null : patch })
    }
  }
  if (sources.length > 0) return { sources, enabled: true }
  if (own.length === 0) return null
  return { sources: own.map(rule => ({ rule, from: null })), enabled: false }
}

interface Props {
  readonly sources: readonly Source[]
  readonly partial: boolean
  readonly state: 'off' | 'loading' | 'unreadable' | 'enabled'
  readonly edited: boolean
  readonly isAdmin: boolean
  readonly read: Read
  readonly refreshToken?: number
}

// Gate policy and runtime.toml can change without a patch write. A notice
// that a cable fired, on the other hand, says nothing about either.
const POLICY_READS = ['gate_policy', 'settings'] as const
const HISTORY_READS = ['gate_queue'] as const

// Scoped_review_laws.mode_lets_judge_review: an outside-text request
// can go to a judge even in always_allow. Only the actual call identifies
// the requester and decides whether a person must answer it.
function reviewRoute({ mode, lane, recent }: ApprovalRoute): Route {
  switch (mode) {
    case null: return { kind: 'failed' }
    case 'manual': return { kind: 'manual', recent }
    case 'auto_judge':
    case 'always_allow': return { kind: 'judge', mode, lane, recent }
  }
}

function useRoute({ state, read, refreshToken }: Props) {
  const epoch = sessionEpoch.value
  const [policy, reload] = useReducer((n: number) => n + 1, 0)
  const [history, refreshHistory] = useReducer((n: number) => n + 1, 0)
  // Keep the prompt and model links mounted while refreshing just the queue.
  // A policy, session or patch refresh invalidates the entire answer immediately.
  const request = useMemo(() => ({ state, read, epoch, policy, refreshToken }), [state, read, epoch, policy, refreshToken])
  const [answer, setAnswer] = useState<{ request: typeof request; history: number; route: Route } | null>(null)
  const details = useRef<HTMLDetailsElement>(null)
  const historyChanged = useRef(false)
  useFollowedReads(POLICY_READS, () => reload())
  // A collapsed path need not read the queue on every decision.
  useFollowedReads(HISTORY_READS, () => {
    if (details.current?.open) refreshHistory()
    else historyChanged.current = true
  })
  const onToggle = () => {
    if (details.current?.open && historyChanged.current) refreshHistory()
  }
  useEffect(() => {
    historyChanged.current = false
    if (request.state !== 'enabled') return
    const controller = new AbortController()
    const accept = (route: Route) => {
      if (!controller.signal.aborted && isEpochCurrent(request.epoch)) setAnswer({ request, history, route })
    }
    void request.read(controller.signal).then(
      result => accept(result.ok ? reviewRoute(result.value) : { kind: 'failed' }),
      () => accept({ kind: 'failed' }),
    )
    return () => controller.abort()
  }, [request, history])
  const current = answer?.request === request ? answer : null
  const route: Route = state === 'enabled' ? current?.route ?? { kind: 'loading' } : { kind: state }
  return { route, reload, details, onToggle, refreshing: current !== null && current.history !== history }
}

function destination(route: Route, available: boolean): string {
  switch (route.kind) {
    case 'off': return '패치 꺼짐'
    case 'loading': return '승인 방식 확인 중'
    case 'unreadable': return '규칙 확인 불가'
    case 'failed': return '승인 방식 확인 불가'
    case 'manual': return '사람이 승인'
    case 'judge': return available ? '자동 판정 가능' : '판정 모델 확인 불가'
  }
}

function lastReview(recent: ApprovalRoute['recent'], keepers: string[], refreshing: boolean) {
  if (recent === null) return html`<p>최근 승인 기록을 읽지 못했습니다.</p>`
  const rows = keepers.flatMap(keeper => {
    const entry = recent.byKeeper.get(keeper)
    if (!entry) return []
    return [html`<div key=${keeper} className="pb-route-decision">
      <time>${formatDateTimeKo(entry.resolvedAt)}</time>
      ${keepers.length > 1 && html`<span>${keeper}</span>`}
      <code>${entry.tool}</code>
      <span>${decisionSourceBadge(entry.source)?.label ?? '판정 주체 미확인'} · ${gateDecisionLabel(entry.decision)}</span>
    </div>`]
  })
  if (!rows.length) return html`<p>불러온 기록에 이 Keeper의 외부 글 승인 결과가 없습니다.</p>`
  return html`
    <div className="pb-route-history" aria-busy=${refreshing}>
      <span>Keeper별 최근 외부 글 승인 · 다른 패치 포함${recent.partial && ' · 일부 기록'}${refreshing && ' · 갱신 중'}</span>
      ${rows}
    </div>
  `
}

export function PatchbayApprovalRoute(props: Props) {
  const { route, reload, details, onToggle, refreshing } = useRoute(props)
  const sources = route.kind === 'unreadable' ? [] : props.sources
  const keepers = [...new Set(sources.map(({ rule }) => rule.keeper))]
  const judge = route.kind === 'judge'
  const lane = judge ? route.lane : null
  const available = lane?.status === 'available' && lane.slots.length > 0
  const retry = route.kind === 'failed' || (judge && !available)
  return html`
    <details className="pb-route" data-testid="pb-approval-route" ref=${details} onToggle=${onToggle}>
      <summary>
        <span className="pb-route-label">승인 경로${props.edited && ' · 저장본'}</span>
        <span className="pb-route-line">
          <span className="pb-route-source">${keepers.length === 1 ? keepers[0] : '도구 실행 승인'}</span>
          <span className="pb-route-wire" aria-hidden="true"></span>
          <span>Gate</span>
          <span className="pb-route-wire" aria-hidden="true"></span>
          <span className="pb-route-target" data-judge=${available ? 'true' : 'false'} aria-live="polite">
            ${destination(route, available)}
            ${available && html`<code>${lane.lane_id}</code>`}
          </span>
        </span>
      </summary>
      <div className="pb-route-detail">
        <p>점선은 서버가 처리하는 승인 경로입니다. ${props.edited && '편집 중인 규칙은 저장 후 반영됩니다.'}</p>
        ${sources.map(({ rule, from }, i) => html`<p key=${i}>
          ${approvalSummary(rule)}
          ${from && html` · <a href=${`#${patchbayPath(from.id)}`}>규칙을 둔 패치 · ${from.name || from.id}</a>`}
        </p>`)}
        ${props.partial && html`<p role="note">일부 패치나 도구 설정을 읽지 못해 확인한 규칙만 표시합니다.</p>`}
        ${route.kind === 'off' && html`<p>이 패치의 규칙은 현재 적용되지 않습니다.</p>`}
        ${route.kind === 'unreadable' && html`<p role="alert">저장된 규칙을 확인할 수 없습니다. 패치를 다시 읽어 주세요.</p>`}
        ${route.kind === 'manual' && html`<p>규칙에 해당하는 호출은 실행 전에 사람에게 묻습니다.</p>`}
        ${judge && route.mode === 'always_allow' && html`<p>작업 공간의 승인 방식이 「모두 자동으로 허용」이어도 이 규칙에 해당하는 호출은 따로 검토합니다.</p>`}
        ${judge && html`
          <p>요청자와 글의 출처에 따라 사람에게 바로 묻거나 공용 판정 모델에 보냅니다. 모델은 호출 한 건을 승인하거나 거절하거나 사람에게 넘깁니다.</p>
          ${props.isAdmin && available && html`
            <div className="pb-route-order">
              <span>Exact Output Lane · 모델 순서</span>
              <ol>${lane.slots.map((slot, i) => html`<li key=${i}><code>${slot}</code></li>`)}</ol>
            </div>
          `}
          ${props.isAdmin && lane?.status === 'unavailable' && html`<p role="alert">${lane.reason}</p>`}
        `}
        ${(judge || route.kind === 'manual') && lastReview(route.recent, keepers, refreshing)}
        <div className="pb-route-links">
          <a href=${`#${ROUTE.workInbox}`}>${props.isAdmin ? '승인 방식' : '승인 · 질문'}</a>
          ${judge && html`<a href=${`#${ROUTE.settingsPrompts}?prompt=judge.effect`}>판정 프롬프트 · judge.effect</a>`}
          ${props.isAdmin && lane && html`
            <a href=${`#${modelJobPath(lane.lane_id)}`}>모델 설정</a>
            <a href=${`#${jobRunsPath(lane.lane_id)}`}>공용 판정 기록</a>
          `}
          ${retry && html`<button type="button" onClick=${reload}>승인 방식 다시 읽기</button>`}
        </div>
      </div>
    </details>
  `
}
