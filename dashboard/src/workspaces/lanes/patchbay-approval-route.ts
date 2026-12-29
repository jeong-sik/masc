/** A saved rule can ask the workspace Gate for a decision. This path has
 *  no jacks, cable ID, passage count or place in the editable document. */
import { useEffect, useId, useMemo, useReducer, useRef, useState, type KeyboardEvent, type MouseEvent, type Ref } from 'react'
import type { ConfigSchemaData } from '../../api/config-schema'
import type { ApprovalRoute } from '../../api/dashboard-gate-read'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import { useFollowedReads } from '../../core/followed-reads'
import { resourceCache } from '../../core/resource-cache'
import { formatDateTimeKo } from '../../lib/format-time'
import { decisionSourceBadge, gateDecisionLabel } from '../../lib/gate-approval-labels'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { parseModuleAddr } from '../../lib/patchbay-address'
import {
  humanFilterLabel, type PatchbayCable, type PatchbayOutsideTextRule, type PatchbayPatch,
} from '../../patchbay/patchbay-model'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { jobRunsPath, modelJobPath, patchbayManualPath, patchbayPath, ROUTE, settingsSearchPath } from '../../routes/paths'
import { ShellIcon } from '../../shell/icons'
import { ShellPart } from '../../shell/shell-part'
import { connectorReplies } from './patchbay-guest-path'
import type { GateJudgeLane } from '../../types/gate'
import { JUDGE_READS_MORE } from '../settings/judge-reading-name'
import { loadRuntimeSettings, RUNTIME_SETTINGS_KEY, SETTINGS_READS } from '../settings/runtime-settings'
import { ApprovalEdge, ApprovalNode, gateTemplate } from './patchbay-approval-nodes'
import { approvalSummary } from './patchbay-approval-rules'
import type { Topic } from './handbook/chapters'
import { rackScopeOf } from './patchbay-rack-scope'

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
  readonly patch: Pick<PatchbayPatch, 'enabled' | 'cables'>
  readonly sources: readonly Source[]
  readonly partial: boolean
  readonly state: 'off' | 'loading' | 'unreadable' | 'enabled'
  readonly edited: boolean
  readonly isAdmin: boolean
  readonly read: Read
  readonly refreshToken?: number
  readonly onShowRules?: () => void
  readonly editsRules?: boolean
  readonly replyAction?: (cable: PatchbayCable) => { readonly draft: boolean; readonly open: () => void } | undefined
  readonly routeRef?: Ref<HTMLElement>
  readonly returnToOrder?: () => void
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

function useRoute({ state, read, isAdmin, refreshToken }: Props, open: boolean) {
  const epoch = sessionEpoch.value
  const [policy, reload] = useReducer((n: number) => n + 1, 0)
  const [history, refreshHistory] = useReducer((n: number) => n + 1, 0)
  // Keep the prompt and model links mounted while refreshing just the queue.
  // A policy, session or patch refresh invalidates the entire answer immediately.
  const request = useMemo(() => ({ state, read, isAdmin, epoch, policy, refreshToken }), [state, read, isAdmin, epoch, policy, refreshToken])
  const [answer, setAnswer] = useState<{ request: typeof request; history: number; route: Route } | null>(null)
  const historyChanged = useRef(false)
  useFollowedReads(POLICY_READS, () => reload())
  // A collapsed path need not read the queue on every decision.
  useFollowedReads(HISTORY_READS, () => {
    if (open) refreshHistory()
    else historyChanged.current = true
  })
  useEffect(() => {
    if (open && historyChanged.current) refreshHistory()
  }, [open])
  useEffect(() => {
    historyChanged.current = false
    if (request.state !== 'enabled') return
    const controller = new AbortController()
    const accept = (route: Route) => {
      if (!controller.signal.aborted && isEpochCurrent(request.epoch)) setAnswer({ request, history, route })
    }
    void request.read(controller.signal, request.isAdmin).then(
      result => accept(result.ok ? reviewRoute(result.value) : { kind: 'failed' }),
      () => accept({ kind: 'failed' }),
    )
    return () => controller.abort()
  }, [request, history])
  const current = answer?.request === request ? answer : null
  const route: Route = state === 'enabled' ? current?.route ?? { kind: 'loading' } : { kind: state }
  return { route, reload, refreshing: current !== null && current.history !== history }
}

function gateLabel(route: Route, available: boolean) {
  switch (route.kind) {
    case 'off': return '패치 꺼짐'
    case 'loading': return '승인 방식 확인 중'
    case 'unreadable': return '규칙 확인 불가'
    case 'failed': return '승인 방식 확인 불가'
    case 'manual': return '사람이 승인'
    case 'judge': return available ? '자동 판정 가능' : '자동 판정 설정'
  }
}

// This is a workspace setting. Read it only when an administrator inspects
// the Judge and share the Settings screen's refresh and session boundaries.
const READING_KEY = 'approval.judge_reads_instructions_and_results'
const preview = createPreloadableLazy(async () => (await import('../runtime/prompts-tab')).SavedPromptPreview)

// Opening the rack or looking at a verdict must not fetch the prompt catalog.
function JudgeTemplate() {
  const [shown, show] = useState(false)
  const id = useId()
  return html`
    <div className="pb-template-control">
      <h4>공용 판정 지시문</h4>
      <p>이 지시문은 같은 Judge를 쓰는 모든 패치에 적용됩니다.</p>
      <div className="pb-route-links">
        <button type="button" className="pb-btn" aria-expanded=${shown} aria-controls=${id}
          onClick=${() => show(!shown)}>${shown ? '본문 닫기' : '본문 보기'}</button>
        <a href=${gateTemplate.href}>${gateTemplate.key} 열기</a>
      </div>
    </div>
    <div id=${id} className="pb-route-template" hidden=${!shown}>
      ${shown && html`
        <p>서버는 요청자와 목적지 등을 해석하는 지침을 템플릿에 넣습니다. 도구 호출과 대화는 따로 보냅니다.</p>
        <${ShellPart} name="판정 프롬프트" onFail=${() => show(false)}>
          <${preview.Component} promptKey=${gateTemplate.key} />
        <//>
      `}
    </div>
  `
}

function JudgeInputs() {
  const epoch = sessionEpoch.value
  const setting = resourceCache.observe<ConfigSchemaData>(RUNTIME_SETTINGS_KEY).value
  useEffect(() => { void loadRuntimeSettings() }, [epoch])
  useFollowedReads(SETTINGS_READS, () => { void loadRuntimeSettings() })
  const field = setting.kind === 'value' && !setting.stale && !setting.refreshError
    ? setting.data.categories.flatMap(group => group.fields).find(f => f.full_key === READING_KEY) : null
  const readsMore = field?.kind.type === 'boolean' && !field.problem ? field.current_value : null
  const reading = setting.kind === 'loading' || (setting.kind === 'value' && setting.stale && !setting.refreshError)
  return html`
    <div>
      <h4>판정 입력</h4>
      <p>도구 호출 한 건과 그 턴의 대화</p>
      <p className="pb-route-input" role="status">
        ${readsMore === true ? 'Keeper·그룹 지시문과 도구 결과도 보냅니다.'
          : readsMore === false ? 'Keeper·그룹 지시문과 도구 결과는 제외합니다.'
            : reading ? '추가 입력 설정 확인 중' : '추가 입력 설정을 확인할 수 없습니다.'}
      </p>
      <a href=${`#${settingsSearchPath(READING_KEY)}`}>${JUDGE_READS_MORE}</a>
    </div>
  `
}

function lastReview(recent: ApprovalRoute['recent'], keepers: string[], isAdmin: boolean, refreshing: boolean) {
  if (recent === null) return html`<p>최근 승인 기록을 읽지 못했습니다.</p>`
  const rows = keepers.flatMap(keeper => {
    const entry = recent.byKeeper.get(keeper)
    if (!entry) return []
    const evidence = isAdmin ? entry.evidence : undefined
    return [html`<article key=${keeper} className="pb-route-decision" data-decision=${entry.decision}>
      <div className="pb-decision-identity"><strong>${keeper}</strong><time>${formatDateTimeKo(entry.resolvedAt)}</time></div>
      <div className="pb-decision-path">
        <div><span>도구 호출</span><code>${entry.tool}</code></div>
        <div><span>판정 주체</span><strong>${decisionSourceBadge(entry.source)?.label ?? '미확인'}</strong>
          ${evidence?.slot && html`<span>판정한 모델 <code>${evidence.slot}</code></span>`}</div>
        <div><span>결정</span><strong>${gateDecisionLabel(entry.decision)}</strong></div>
      </div>
      ${evidence?.reason && html`<p className="pb-route-reason">${evidence.reason}</p>`}
    </article>`]
  })
  return html`
    <div className="pb-route-history" aria-busy=${refreshing}>
      <h4>Keeper별 최근 결정 <span>다른 패치 포함${recent.partial && ' · 일부 기록'}${refreshing && ' · 갱신 중'}</span></h4>
      ${rows.length ? rows : html`<p>불러온 기록에 이 Keeper의 외부 글 승인 결과가 없습니다.</p>`}
      ${rows.length > 0 && html`<p>도구의 실행 결과는 이 승인 기록에서 확인할 수 없습니다.</p>`}
    </div>
  `
}

type View = 'rules' | 'gate' | 'judge' | 'history'

const panels: Record<View, { title: string; chapter: Topic; exercise: string }> = {
  rules: { title: '승인을 요청하는 규칙', chapter: 'approval', exercise: '게시 승인 실습' },
  gate: { title: '승인 방식', chapter: 'approval', exercise: '승인 규칙 실습' },
  judge: { title: '자동 판정', chapter: 'judges', exercise: '작업별 심판 분리 실습' },
  history: { title: '도구 승인 기록', chapter: 'trace', exercise: '판정 기록 읽기 실습' },
}

function gateExplanation(route: Route) {
  switch (route.kind) {
    case 'off': return '이 패치의 규칙은 꺼져 있습니다.'
    case 'loading': return '서버에서 승인 방식을 확인하고 있습니다.'
    case 'unreadable': return '저장된 규칙을 읽지 못했습니다. 패치를 다시 읽어 주세요.'
    case 'failed': return '작업 공간의 승인 방식을 확인하지 못했습니다.'
    case 'manual': return '규칙에 해당하는 호출은 실행 전에 사람에게 묻습니다.'
    case 'judge': return route.mode === 'always_allow'
      ? '승인 방식이 「모두 자동으로 허용」이어도 이 규칙에 해당하는 호출은 따로 검토합니다.'
      : '자동 판정이 켜져 있습니다. 요청자와 글의 출처에 따라 사람에게 바로 물을 수도 있습니다.'
  }
}

export function PatchbayApprovalRoute(props: Props) {
  const [selected, select] = useState<View | null>(null)
  const { route, reload, refreshing } = useRoute(props, selected !== null)
  const panelId = useId()
  const trigger = useRef<HTMLButtonElement | null>(null)
  const sources = route.kind === 'unreadable' ? [] : props.sources
  const keepers = [...new Set(sources.map(({ rule }) => rule.keeper))]
  const judge = route.kind === 'judge'
  const readyRoute = route.kind === 'judge' || route.kind === 'manual' ? route : null
  const lane = judge ? route.lane : null
  const available = lane?.status === 'available' && lane.slots.length > 0
  const retry = route.kind === 'failed' || (judge && !available)
  const viewing = (selected === 'judge' && !judge) || (selected === 'history' && !readyRoute) ? 'gate' : selected
  const inspect = (view: View) => ({
    click: (e: MouseEvent<HTMLButtonElement>) => {
      trigger.current = e.currentTarget
      select(viewing === view ? null : view)
    },
    controls: panelId,
    expanded: viewing === view,
  })
  const close = () => {
    select(null)
    trigger.current?.focus()
  }
  const showRules = props.onShowRules && html`
    <button type="button" className="pb-btn" onClick=${props.onShowRules}>
      ${props.editsRules ? '이 패치 규칙 편집' : '이 패치 규칙 보기'}
    </button>
  `
  const replies = props.patch.enabled && keepers.length ? connectorReplies(props.patch.cables, keepers) : []
  return html`
    <section className="pb-route" data-testid="pb-approval-route" aria-label="도구 승인 경로" ref=${props.routeRef} tabIndex=${-1}
      onKeyDown=${(event: KeyboardEvent<HTMLElement>) => {
        if (isDismissEscape(event) && viewing) {
          event.stopPropagation()
          close()
        }
      }}>
      <div className="pb-path-title">
        <strong>도구 승인 경로${props.edited && ' · 저장본'}</strong>
        <span>서버 공용 · 도구 실행 전</span>
        ${props.returnToOrder && html`
          <button type="button" className="pb-btn" onClick=${props.returnToOrder}>실행 순서 6단계로 돌아가기</button>
        `}
        ${readyRoute && html`<button type="button" className="pb-btn pb-route-history-button"
          onClick=${inspect('history').click} aria-expanded=${viewing === 'history'} aria-controls=${panelId}>
          최근 승인 기록
        </button>`}
      </div>
      <div className="pb-node-path pb-shared-path">
        <${ApprovalNode} title="도구 호출" icon="keepers" action=${inspect('rules')}
          value=${keepers.length === 1 ? keepers[0] : keepers.length ? `Keeper ${keepers.length}명` : '규칙 확인 불가'} />
        <${ApprovalEdge} />
        <${ApprovalNode} title="승인 Gate" icon="lock" action=${inspect('gate')}
          value=${html`<span aria-live="polite">${gateLabel(route, available)}</span>`} />
        ${readyRoute && html`
          <${ApprovalEdge} />
          <div className="pb-approval-branches" data-branch=${judge ? 'true' : undefined}>
            ${judge && html`
              <div className="pb-approval-branch">
                <${ApprovalNode} title="공용 Judge" icon="models" action=${inspect('judge')}
                  value=${available ? html`<code>${lane.lane_id}</code>` : '판정 모델 확인 불가'} />
                <${ApprovalEdge} input=${true} />
                <${ApprovalNode} title="판정 프롬프트" icon="knowledge" action=${gateTemplate}
                  value=${html`<code>${gateTemplate.key}</code>`} />
              </div>
            `}
            <div className="pb-approval-branch">
              <${ApprovalNode} title=${judge ? '사람에게 확인' : '운영자'} icon="inbox"
                action=${{ href: `#${ROUTE.workInbox}` }} value=${judge ? '직접 확인 · 추가 확인' : '승인 · 질문'} />
            </div>
          </div>
        `}
      </div>
      ${props.partial && html`<p role="note">일부 패치나 도구 설정을 읽지 못해 확인한 규칙만 표시합니다.</p>`}
      ${props.edited && html`<p>공용 경로에는 저장한 규칙이 적용됩니다.</p>`}
      <div className="pb-route-detail" id=${panelId} hidden=${viewing === null}>
        ${viewing && html`
          <div className="pb-inspector-title">
            <div className="pb-route-links">
              <strong>${panels[viewing].title}</strong>
              <a href=${`#${patchbayManualPath(panels[viewing].chapter)}`} target="_blank" rel="noopener noreferrer">
                ${panels[viewing].exercise} ↗
              </a>
            </div>
            <button type="button" onClick=${close} aria-label="승인 경로 상세 닫기"><${ShellIcon} name="x" /></button>
          </div>
          ${viewing === 'rules' && html`
            <p>같은 Keeper에 적용되는 도구 승인 규칙입니다. 글의 출처와 작업을 한 줄씩 함께 봅니다.</p>
            ${sources.map(({ rule, from }, i) => html`<div key=${i} className="pb-route-source">
              ${from ? html`<a href=${`#${patchbayPath(from.id)}`}>${from.name || from.id}</a>` : html`<span>이 패치</span>`}
              <p>${approvalSummary(rule)}</p>
            </div>`)}
            ${showRules}
            ${replies.length > 0 && html`
              <div className="pb-route-history">
                <h4>별도 경로 · 채널 답변 → 채널로 답장</h4>
                ${replies.map(({ keeper, cable }) => {
                  const reply = props.replyAction?.(cable)
                  return html`<div key=${cable.id} className="pb-route-reply">
                    <p>${keeper} · ${humanFilterLabel(cable.whenFilter)} · ${cable.review ? `답장 검토 ${cable.review}` : '답장 검토 없음'}</p>
                    ${reply && html`<button type="button" className="pb-btn" onClick=${reply.open}>
                      ${reply.draft ? '초안의 답장 케이블 보기' : '이 답장 케이블 보기'}
                    </button>`}
                  </div>`
                })}
                <p>이 케이블은 턴의 마지막 답장을 보냅니다. 위 규칙은 도구를 호출할 때 적용됩니다.</p>
              </div>
            `}
          `}
          ${viewing === 'gate' && html`
            <p>${gateExplanation(route)}</p>
            ${judge && html`<p>도구 호출이 규칙에 해당하면 요청자와 출처를 확인합니다. 사람에게 바로 묻거나 공용 Judge에 판정을 요청합니다.</p>`}
            ${props.isAdmin && route.kind === 'failed' && html`
              <a href=${`#${ROUTE.workInbox}`}>승인 방식 열기</a>
            `}
          `}
          ${viewing === 'judge' && judge && html`
            <p>요청자와 출처에 따라 Gate가 사람에게 바로 묻거나 공용 Judge에 판정을 요청합니다.</p>
            <div className="pb-route-outcomes">
              <span>승인 → 실행 허용</span><span>거절 → 중단</span><span>추가 확인 → 사람에게</span>
            </div>
            <p>공용 설정은 여러 패치에 적용됩니다. 이 패치에서 코드 실행만 다른 심판에게 맡기려면 도구 호출 선에서 작업을 분리하세요.</p>
            <div className="pb-judge-setup">
              ${props.isAdmin && html`
                <div>
                  <h4>Exact Output Lane · 현재 모델 순서</h4>
                  ${available ? html`<ol>${lane.slots.map((slot, i) => html`<li key=${i}><code>${slot}</code></li>`)}</ol>`
                    : html`<p role="alert">${lane?.status === 'unavailable' ? lane.reason : '모델 순서를 확인하지 못했습니다.'}</p>`}
                  ${lane && html`<div className="pb-route-links">
                    <a href=${`#${modelJobPath(lane.lane_id)}`}>모델 설정</a>
                    <a href=${`#${jobRunsPath(lane.lane_id)}`}>공용 판정 기록</a>
                  </div>`}
                </div>
                <${JudgeInputs} />
              `}
              <${JudgeTemplate} />
            </div>
          `}
          ${viewing === 'history' && readyRoute && html`
            ${lastReview(readyRoute.recent, keepers, props.isAdmin, refreshing)}
            ${showRules}
          `}
        `}
      </div>
      ${retry && html`<button type="button" className="pb-btn pb-route-retry" onClick=${reload}>승인 방식 다시 읽기</button>`}
    </section>
  `
}
