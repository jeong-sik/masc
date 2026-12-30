/** A selection only lives inside this review. Checking it runs no model;
 * the rack receives a document only after explicit confirmation. */
import { useEffect, useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { useLatestRead } from '../../lib/use-request'
import { accessLost, type ApiError } from '../../core/transport'
import type { PatchPlanner, PlanSample } from '../../api/patchbay-plan-wire'
import { describeCableFlow, renderPatchToml, shortJackLabel, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import type { GoalItem } from '../work/types'
import { readCheckedSelection, selectedDraft, type CheckedPlan, type CheckedSelection } from './patchbay-plan'
import { ConnectionChanges } from './patchbay-plan-diff'
import { trialInput, type TrialCatalog } from './patchbay-trial-input'
import { Endpoint } from './recipes/endpoint'
import { outcomes, stopReasons, trialFilter } from './patchbay-trial-outcomes'

interface SelectionProps {
  readonly plan: CheckedPlan
  readonly account: string
  readonly runtimeId: string
  readonly revision: string | null
  readonly groups: ReadonlyMap<string, string>
  readonly catalog: TrialCatalog
  readonly goals: readonly GoalItem[]
  readonly planner: PatchPlanner
  readonly view: NonNullable<PatchbayTransport['viewDraft']>
  readonly problem: string | null
  readonly writing: boolean
  readonly cancel: () => void
  readonly reject: (error: ApiError) => void
  readonly apply: (patch: PatchbayPatch) => void
  readonly reuse: (text: string) => void
}

function TrialResult({ checked, groups }: {
  readonly checked: CheckedSelection
  readonly groups: ReadonlyMap<string, string>
}) {
  const { patch, sample } = checked
  if (!sample) return null
  const utilities = new Map(patch.utilities.map(u => [u.id, u]))
  const paths = new Map(patch.cables.map(c => [
    c.id, [describeCableFlow(c, groups, utilities), trialFilter(c)].filter(Boolean).join(' · '),
  ] as const))
  return html`
    <section className="pb-plan-trial" aria-label="가상 사건 결과">
      <strong>${shortJackLabel(sample.from, groups)} · 시험 결과</strong>
      ${(sample.actor || sample.producer || sample.toolName || sample.goalId) && html`
        <p>${[sample.actor && 'Keeper ' + sample.actor, sample.producer && '작업한 Keeper ' + sample.producer,
          sample.toolName && '도구 ' + sample.toolName, sample.goalId && 'Goal ' + sample.goalId].filter(Boolean).join(' · ')}</p>
      `}
      ${sample.effects.length === 0 ? html`<p>이 조건에서 전달될 연결이 없습니다.</p>` : html`
        <ul>
          ${sample.effects.map((effect, index) => html`
            <li key=${index}>
              <b>${outcomes[effect.kind]}</b>
              ${effect.cables.map(id => html`<p key=${id}>${paths.get(id)}</p>`)}
              ${effect.kind === 'wake' && effect.cables.length > 1 && html`<p>같은 수신자에게 한 번만 보냅니다.</p>`}
            </li>
          `)}
        </ul>
      `}
      ${!!sample.skipped?.length && html`
        <ul>
          ${sample.skipped.map(({ cable, reason }) => html`
            <li key=${cable} data-skip=${reason}><b>${stopReasons[reason]}</b><p>${paths.get(cable)}</p></li>
          `)}
        </ul>
      `}
      <p className="pb-plan-note">이 초안만 켰다고 가정한 결과입니다. 실제 전달이나 실행은 없습니다.</p>
    </section>
  `
}

type Step =
  | { page: 'choose' }
  | { page: 'trial'; selection: ReturnType<typeof selectedDraft> }
  | { page: 'result'; checked: CheckedSelection; requested: PlanSample | null }

export function PlanSelection(props: SelectionProps) {
  const { plan, catalog, goals, groups, problem } = props
  const [selected, select] = useState(() => new Set(plan.sources.keys()))
  const [from, pick] = useState('')
  const [keeper, setKeeper] = useState('')
  const [goal, setGoal] = useState('')
  const [tool, setTool] = useState('')
  const [step, move] = useState<Step>({ page: 'choose' })
  const checked = step.page === 'result' ? step.checked : null
  const trial = step.page === 'trial'
  const [error, report] = useState<string | null>(null)
  const content = useRef<HTMLDivElement>(null)
  const { run, drop, loading } = useLatestRead()
  const locked = loading || problem !== null
  useEffect(() => {
    if (problem !== null) {
      drop()
      move({ page: 'choose' })
    }
  }, [drop, problem])
  useEffect(() => {
    if (!content.current) return
    content.current.scrollTop = 0
    content.current.focus({ preventScroll: true })
  }, [step])

  const direct = new Set<string>(step.page === 'trial' ? step.selection.patch.cables.map(c => c.fromJack) : [])
  const chosen = trial ? plan.examples.find(choice => choice.from === from) : undefined
  const context = chosen?.context
  const { approval, requiredActor, chooseActor, fixedWorker, choices, keeperLabel, canScope, note, sampleFor } =
    trialInput(from, context, catalog)
  const performer = fixedWorker ?? keeper
  const complete = !trial || (!!chosen && (performer ? choices.includes(performer) : !requiredActor)
    && (!tool || catalog.tools.includes(tool)) && (goal ? goals.some(g => g.id === goal) : context !== 'goal'))
  const all = selected.size === plan.sources.size
  const used = new Set<string>()
  const cited = new Set<string>()
  for (const [id, lines] of plan.sources) {
    for (const line of lines) {
      cited.add(line.id)
      if (selected.has(id)) used.add(line.id)
    }
  }
  const missing = plan.lines.filter(line => !used.has(line.id))
  const toggle = (id: string) => {
    if (locked) return
    const next = new Set(selected)
    if (next.has(id)) next.delete(id)
    else next.add(id)
    select(next)
    report(null)
  }
  const cancel = () => {
    drop()
    props.cancel()
  }
  const choose = () => {
    drop()
    report(null)
    move({ page: 'choose' })
  }
  const prepare = () => {
    if (locked || !selected.size) return
    report(null)
    move({ page: 'trial', selection: selectedDraft(plan, selected) })
  }
  const check = () => {
    if (locked || !selected.size || !complete || step.page === 'result') return
    const selection = (step.page === 'trial' ? step.selection : selectedDraft(plan, selected)).patch
    const sample = chosen ? sampleFor(performer, goal, tool) : null
    report(null)
    const fail = (cause: ApiError | string) => {
      if (typeof cause === 'string') report(cause)
      else if (cause.kind === 'conflict_cas' || accessLost(cause)) props.reject(cause)
      else report(cause.message)
    }
    void run(async (signal, wanted) => {
      try {
        const answer = await props.planner.review(props.account, {
          runtimeId: props.runtimeId, patchId: plan.base.id, draftToml: renderPatchToml(plan.base),
          expectedRevision: props.revision, selectionToml: selection.toml, sample,
        }, signal)
        if (!wanted()) return
        if (!answer.ok) return fail(answer.error)
        const verified = await readCheckedSelection(props.view, plan.base, selection, sample, answer.value, signal)
        if (!wanted()) return
        if (!verified.ok) return fail(verified.error)
        move({ page: 'result', checked: verified.value, requested: sample })
      } catch {
        if (wanted()) report('선택을 검사할 수 없습니다. 연결을 확인한 뒤 다시 시도하세요.')
      }
    })
  }
  const remaining = missing.length > 0 && html`
    <details className="pb-plan-missing">
      <summary>인용 안 된 원문 ${missing.length}줄</summary>
      ${missing.map(line => html`
        <div key=${line.id}>
          <p><b>요청 ${line.id}</b> ${line.text}</p>
          <small>${cited.has(line.id) ? '연결을 선택에서 뺐습니다.' : 'AI가 변경 근거로 인용하지 않았습니다.'}</small>
          ${!checked && all && html`
            <button type="button" className="pb-btn" disabled=${locked}
              onClick=${() => props.reuse(line.text)}>수정 요청에 담기</button>
          `}
        </div>
      `)}
    </details>
  `
  return html`
    <div ref=${content} tabIndex=${-1} className="pb-plan-body"><div className="pb-plan-flow">
      ${checked ? html`
        <strong role="status">검사한 변경 · 추가 ${checked.added.length}개 · 제거 ${checked.removed.length}개</strong>
        ${checked.activationBlocked && html`
          <p role="alert">
            ${step.page === 'result' && step.requested
              ? shortJackLabel(step.requested.from, groups) + ' 사건은 시험하지 않았습니다. ' : ''}
            이 패치를 켤 수 없습니다. ${checked.activationBlocked}
          </p>
        `}
        <${TrialResult} checked=${checked} groups=${groups} />
        ${remaining}
        <${ConnectionChanges} before=${plan.base} ...${checked} groups=${groups} />
        ${!checked.activationBlocked && html`<p className="pb-plan-note">${checked.patch.enabled
          ? '켜진 패치입니다. 저장한 뒤 다음 신호부터 적용됩니다.'
          : '꺼진 패치입니다. 랙에서 켜고 저장해야 전달됩니다.'}</p>`}
      ` : step.page === 'trial' ? html`
        <strong role="status">선택한 변경 ${selected.size}개로 사건 시험</strong>
        <section className="pb-plan-trial" aria-label="가상 사건">
          <label>시험할 사건
            <select disabled=${locked} value=${from} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
              report(null); pick(e.currentTarget.value); setKeeper(''); setGoal(''); setTool('')
            }}>
              <option value="">사건을 선택하세요</option>
              ${plan.examples.map(example => html`<option key=${example.from} value=${example.from}>
                ${shortJackLabel(example.from, groups)}${direct.has(example.from) ? '' : ' · 직접 연결 없음'}
              </option>`)}
            </select>
          </label>
          ${(chooseActor || canScope || context === 'goal') && html`
            <div className="pb-plan-trial-fields">
              ${fixedWorker ? html`<p>작업한 Keeper · ${fixedWorker}</p>` : chooseActor && html`
                <label>${keeperLabel}
                  <select disabled=${locked} value=${keeper}
                    onChange=${(e: ChangeEvent<HTMLSelectElement>) => { report(null); setKeeper(e.currentTarget.value) }}>
                    <option value="">${requiredActor ? 'Keeper 선택' : 'Keeper 지정 안 함'}</option>
                    ${choices.map(name => html`<option key=${name} value=${name}>${name}</option>`)}
                  </select>
                </label>
              `}
              ${approval && html`
                <${Endpoint} label="승인 요청 도구" id="pb-plan-trial-tool" disabled=${locked}
                  choices=${catalog.tools.map(value => ({ value, label: value }))} value=${tool} empty="가상 도구"
                  onPick=${(value: string) => { report(null); setTool(value) }} />
              `}
              ${(canScope || context === 'goal') && html`
                <label>${context === 'goal' ? '사건이 생긴 Goal' : '연결된 Goal'}
                  <select disabled=${locked} value=${goal}
                    onChange=${(e: ChangeEvent<HTMLSelectElement>) => { report(null); setGoal(e.currentTarget.value) }}>
                    <option value="">${context === 'goal' ? 'Goal 선택' : approval ? '작업 연결 없음' : '연결 없음'}</option>
                    ${goals.map(item => html`<option key=${item.id} value=${item.id}>${item.title} · ${item.id}</option>`)}
                  </select>
                </label>
              `}
            </div>
          `}
          ${note && html`<p className="pb-plan-note">${note}</p>`}
          ${chosen && !direct.has(chosen.from) && html`
            <p className="pb-plan-note">이 출력의 직접 연결은 뺐습니다. 같은 사건을 받는 다른 연결도 확인합니다.</p>
          `}
        </section>
        <p className="pb-plan-note">이 초안만 켠 상태에서 전달 기록이 없는 새 사건 한 건을 시험합니다.</p>
        <details className="pb-plan-missing">
          <summary>선택한 변경 보기</summary>
          <${ConnectionChanges} before=${plan.base} ...${step.selection} groups=${groups} />
        </details>
      ` : html`
        <div className="pb-plan-counts">
          <strong role="status">변경 ${selected.size}개 선택</strong>
          <button className="pb-btn" type="button" disabled=${locked}
            onClick=${() => { report(null); select(new Set(all ? [] : plan.sources.keys())) }}>
            ${all ? '전체 해제' : '전체 선택'}
          </button>
        </div>
        <p className="pb-plan-note">AI가 근거로 든 줄을 확인하세요. 요청 2.1은 두 번째 글의 첫 줄입니다.</p>
        ${remaining}
        <${ConnectionChanges} before=${plan.base} ...${plan} groups=${groups}
          pick=${{ selected, sources: plan.sources, disabled: locked, toggle }} />
        ${!plan.examples.length && html`<p className="pb-plan-note">시험할 수 있는 개별 사건이 없습니다. 연결만 검사할 수 있습니다.</p>`}
      `}
    </div></div>
    <footer>
      <div className="pb-plan-caption">
        ${(problem || error) && html`<p role="alert">${problem || error}</p>`}
        ${loading ? html`<p role="status">선택한 연결을 검사하고 있습니다.</p>`
          : checked ? html`<p>${props.writing ? '선택으로 돌아가 취소한 뒤 작성 중인 글을 보내거나 비워 주세요.'
            : '검사한 변경만 초안으로 옮깁니다. 저장은 랙에서 따로 합니다.'}</p>`
          : html`<p>${!selected.size ? '검사할 변경을 선택하세요.'
            : trial && !chosen ? '시험할 사건을 선택하세요. 실제 신호는 보내지 않습니다.'
            : !complete ? '사건에 필요한 Keeper와 목표, 도구 선택을 확인하세요.'
            : '모델을 호출하거나 실제 신호를 보내지 않습니다.'}</p>`}
      </div>
      ${checked ? html`
        <button type="button" className="pb-btn" onClick=${choose}>다시 선택</button>
        ${!checked.activationBlocked && plan.examples.length > 0 && html`
          <button type="button" className="pb-btn" disabled=${locked} onClick=${prepare}>
            ${checked.sample ? '다른 사건' : '사건 시험'}
          </button>
        `}
        <button type="button" className="pb-btn pb-btn--primary"
          disabled=${locked || props.writing} onClick=${() => props.apply(checked.patch)}>초안에 반영</button>
      ` : html`
        <button type="button" className="pb-btn" onClick=${trial ? choose : cancel}>${trial ? '다시 선택' : '선택 취소'}</button>
        ${!trial && plan.examples.length > 0 && html`
          <button type="button" className="pb-btn" disabled=${locked || !selected.size} onClick=${prepare}>사건 시험</button>
        `}
        <button type="button" className="pb-btn pb-btn--primary"
          disabled=${locked || !selected.size || !complete} onClick=${check}>
          ${loading ? '검사 중…' : trial ? '시험하기' : '선택 검사'}
        </button>
      `}
    </footer>
  `
}
