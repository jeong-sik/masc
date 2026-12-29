import { useLayoutEffect, useMemo, useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import { PATCH_SLUG_MAX_LEN } from '../../../lib/patchbay-slug'
import { nextUniqueSlug, type PatchbayPatch } from '../../../patchbay/patchbay-model'
import { ROUTE } from '../../../routes/paths'
import { type Recipe } from './catalog'
import { CopyText, Guide } from './guide'
import type { Ports } from './ports'
import { Endpoint, RouteEditor } from './route-editor'
import { Trial, type TrialContext, type TrialInputs } from './trial'
import { TrialRoute } from './trial-results'
import { canSplit, compose, newRoute, scopedSignals, type Field, type Panel, type PanelChoice, type RecipientField, type Route } from './wiring'

export interface DraftOptions {
  /** Null when there is no editable patch. A new patch is still possible. */
  readonly base: PatchbayPatch | null
  readonly taken: readonly string[]
  readonly isAdmin: boolean
  readonly blocked: string | null
  readonly trial: TrialContext | null
  readonly onDraft: (patch: PatchbayPatch, append: boolean) => void
}

type Change = ChangeEvent<HTMLSelectElement>

/** Store only explicit choices in the open sheet. Live ports and permissions
 * are re-evaluated even when the user returns to a previously edited recipe. */
export interface Selections {
  readonly id: string
  readonly append: boolean
  readonly scope: string
  readonly routes: readonly Route[]
  readonly panel: PanelChoice | null
  readonly split: boolean
}

function focusControl(fields: HTMLDivElement | null, field: Field) {
  const control = fields?.querySelector<HTMLElement>(`[name="recipe-${field}"]`)
  const more = control?.closest('details')
  if (more) more.open = true
  control?.focus()
}

export function Composer(props: DraftOptions & {
  readonly recipe: Recipe
  readonly ports: Ports
  readonly panels: readonly Panel[]
  readonly resume: Selections | undefined
  readonly back: (choices: Selections) => void
}) {
  const { recipe, ports, panels, base, taken, isAdmin, resume } = props
  const fields = useRef<HTMLDivElement>(null)
  const [id, setId] = useState(() => {
    if (resume) return resume.id
    const prefix = `recipe-${recipe.id}`
    return taken.includes(prefix) ? nextUniqueSlug(prefix, taken) : prefix
  })
  const [append, setAppend] = useState(resume?.append ?? false)
  const [scope, setScope] = useState(resume?.scope ?? '')
  const [routes, setRoutes] = useState(() => resume?.routes ?? recipe.wires.map(([event, role], i) => newRoute(i, role, event, ports)))
  const [panel, setPanel] = useState<Selections['panel']>(resume?.panel ?? null)
  const [split, setSplit] = useState(resume?.split ?? false)
  const [testing, test] = useState(false)
  const [retry, setRetry] = useState<TrialInputs | null>(null)
  const returnTo = useRef<RecipientField | null>(null)
  const recipients = useMemo(() => [...ports.targets.values()], [ports])
  const active = routes.filter(row => row.included)
  const update = (key: number, changes: Partial<Route>) => {
    setRoutes(previous => previous.map(row => row.key === key ? { ...row, ...changes } : row))
    if (changes.included === false && panel?.route === key) setPanel(null)
    if (panel?.route === key && changes.target === panel.failureTarget) setPanel({ ...panel, failureTarget: null })
  }
  const canScope = active.some(row => scopedSignals.has(row.signal))
  const fillMissing = (chosen: Route) => {
    const needsSource = (row: Route) => row.included && row.signal === chosen.signal && !row.source
    if (!chosen.included || !chosen.source || !ports.from.get(chosen.signal)?.some(item => item.value === chosen.source)
      || !active.some(needsSource)) return null
    return () => setRoutes(previous => previous.map(row => needsSource(row) ? { ...row, source: chosen.source } : row))
  }
  const hasVerdicts = active.some(row => row.signal === 'pass') && active.some(row => row.signal === 'reject')
  const readyToSplit = canSplit(active, ports)
  const result = compose({ recipe, ports, routes, id, base: append ? base : null, taken, panel, panels, isAdmin, split,
    goal: canScope ? scope : '' })
  const blocked = props.blocked ?? (append && !base ? '현재 패치를 더 이상 편집할 수 없습니다.'
    : !recipients.length ? '받을 대상이 없습니다. Keeper를 등록하거나 그룹을 만든 뒤 다시 여세요.'
    : null)
  const problem = blocked ?? (result.ok ? null : result.reason)
  const missing = blocked || result.ok ? undefined : result.field
  useLayoutEffect(() => {
    if (problem || !props.trial) test(false)
  }, [problem, props.trial])
  useLayoutEffect(() => {
    if (testing || !returnTo.current) return
    focusControl(fields.current, returnTo.current)
    returnTo.current = null
  }, [testing])
  const revise = (field: RecipientField, inputs: TrialInputs) => {
    returnTo.current = field
    setRetry(inputs)
    test(false)
  }
  const choosePanel = (e: Change) => {
    const value = e.currentTarget.value
    const row = active.find(item => item.key === panel?.route) ?? active[0]
    setPanel(value && row ? { templateId: value, route: row.key, failureTarget: panel?.failureTarget ?? null } : null)
  }
  const apply = () => {
    if (!problem && result.ok) props.onDraft(result.patch, append)
  }
  return html`
    <div className="pb-recipe-compose">
      <div className="pb-recipe-nav">
        <button type="button" className="pb-btn" data-testid="recipe-back"
          onClick=${() => props.back({ id, append, scope, routes, panel, split })}>‹ 조합 보기</button>
        <h3>${recipe.title}</h3>
      </div>
      ${testing && props.trial && !problem && result.ok ? html`
        <${Trial} trial=${props.trial} composition=${result} routes=${active} ports=${ports}
          append=${append} scope=${scope} revise=${revise} retry=${retry} />
      ` : html`<div className="pb-recipe-scroll" tabIndex=${0}>
        <div className="pb-recipe-column" ref=${fields}>
          <div className="pb-recipe-controls">
            <label>반영 위치
              <select value=${append ? 'append' : 'new'} data-testid="recipe-mode"
                onChange=${(e: Change) => {
                  setAppend(e.currentTarget.value === 'append')
                  setPanel(null)
                }}>
                <option value="new">새 패치 · 꺼진 초안</option>
                ${(base || append) && html`<option value="append" disabled=${!base}>
                  ${base ? `현재 패치에 추가 · ${base.name || base.id}` : '편집할 수 없는 패치'}
                </option>`}
              </select>
            </label>
            ${canScope && (ports.goals.size > 0 || scope) && html`<label>작업·검사·판정의 목표 범위
              <select value=${scope} name="recipe-goal" data-testid="recipe-goal" onChange=${(e: Change) => setScope(e.currentTarget.value)}>
                <option value="">목표로 제한하지 않음</option>
                ${scope && !ports.goals.has(scope) && html`<option value=${scope} disabled>선택한 목표 없음</option>`}
                ${[...ports.goals].map(goal => html`<option key=${goal} value=${goal}>${goal}</option>`)}
              </select>
            </label>`}
          </div>
          <p>${canScope && scope
            ? '목표 범위는 작업·검사·판정에만 적용합니다. 다른 알림은 출력을 따로 확인하세요.'
            : '‘전체’는 같은 종류의 모든 사건을 받습니다. 필요 없는 연결은 체크를 빼세요.'}</p>
          ${(split || hasVerdicts) && html`
            <div className="pb-recipe-section">
              <label className="pb-recipe-check">
                <input type="checkbox" name="recipe-split" data-testid="recipe-split" checked=${split} disabled=${!split && !readyToSplit}
                  onChange=${(e: ChangeEvent<HTMLInputElement>) => setSplit(e.currentTarget.checked)} />
                검증 승인과 반려를 판정 분기(Switch)로 묶기
              </label>
              <p>${readyToSplit
                ? '전체 판정에서 승인과 반려를 나눕니다. 진척 없는 반려는 반려 경로와 별도 알림에 모두 해당합니다.'
                : ports.verdictSource
                  ? '두 알림의 출력에서 모두 ‘전체’를 고르면 묶을 수 있습니다. Keeper와 그룹의 출력은 개별 범위를 유지합니다.'
                  : '서버에 작업 공간 전체 검증 판정 출력이 없습니다.'}</p>
            </div>
          `}
          ${routes.map(row => html`<${RouteEditor} key=${row.key} row=${row} ports=${ports} recipients=${recipients} isAdmin=${isAdmin}
            panel=${panel?.route === row.key} change=${(changes: Partial<Route>) => update(row.key, changes)}
            fillMissing=${fillMissing(row)}
            setup=${isAdmin ? '#' + ROUTE.lanesAddons : null} />`)}
          <button type="button" className="pb-btn" onClick=${() => setRoutes(rows => [
            ...rows, newRoute(rows.length, `추가 알림 ${rows.length - recipe.wires.length + 1}`, 'create', ports),
          ])}>+ 알림 추가</button>
          ${!append && html`<div className="pb-recipe-controls"><label>새 패치 ID
            <input value=${id} name="recipe-id" maxLength=${PATCH_SLUG_MAX_LEN} spellCheck=${false}
              onChange=${(e: ChangeEvent<HTMLInputElement>) => setId(e.currentTarget.value)} />
          </label></div>`}
          ${(isAdmin && !append && panels.length > 0) || panel ? html`
            <div className="pb-recipe-section">
              <div className="pb-recipe-controls">
                <label>패널 심의
                  <select name="recipe-panel" value=${panel?.templateId ?? ''} onChange=${choosePanel}
                    disabled=${!active.length} data-testid="recipe-panel">
                    <option value="">심의 없이 알림</option>
                    ${panel && (!isAdmin || !panels.some(p => p.templateId === panel.templateId))
                      && html`<option value=${panel.templateId} disabled>사용할 수 없는 심의</option>`}
                    ${isAdmin && panels.map(p => html`<option key=${p.templateId} value=${p.templateId}>${p.label}</option>`)}
                  </select>
                </label>
                ${panel && isAdmin && html`<label>심의를 거칠 연결
                  <select value=${panel.route} onChange=${(e: Change) => {
                    const route = Number(e.currentTarget.value)
                    const target = active.find(row => row.key === route)?.target
                    setPanel({ ...panel, route, failureTarget: target === panel.failureTarget ? null : panel.failureTarget })
                  }}>
                    ${active.map(row => html`<option key=${row.key} value=${row.key}>${row.role}</option>`)}
                  </select>
                </label>`}
                ${panel && isAdmin && html`
                  <${Endpoint} id="recipe-failure" label="심의 실패를 받을 곳" empty="종합 답과 같은 곳"
                    choices=${recipients.filter(option => option.value !== active.find(row => row.key === panel.route)?.target)}
                    value=${panel.failureTarget ?? ''} onPick=${(value: string) => setPanel({ ...panel, failureTarget: value || null })} />
                `}
              </div>
              ${panel && isAdmin && html`<p>운영자 패치가 됩니다. 답을 종합하지 못한 경우만 따로 보낼 수 있습니다. 다른 그룹을 고르면 한 명에게 보냅니다. 모델과 지시문은 랙에서 바꿀 수 있습니다.</p>`}
            </div>
          ` : recipe.parts.includes('Fusion') && html`<p>패널 심의에는 운영자 권한과 서버가 제공하는 Fusion 템플릿이 필요합니다. 새 패치로 만들 때 선택할 수 있습니다.</p>`}
          <details>
            <summary>판단 순서와 필요 기능</summary>
            <${Guide} recipe=${recipe} ports=${ports} />
          </details>
          ${result.ok && html`
            <div className="pb-recipe-section">
              <h4>초안에 들어갈 연결</h4>
              <ul className="pb-recipe-wires">
                ${result.added.filter(c => result.labels.has(c.id)).map(c => html`
                  <li key=${c.id}><${TrialRoute} cable=${c} composition=${result} ports=${ports} /></li>`)}
              </ul>
              <details>
                <summary>전체 TOML 보기</summary>
                <pre>${result.patch.toml}</pre>
                <${CopyText} text=${result.patch.toml} label="TOML 복사" />
              </details>
            </div>
          `}
        </div>
      </div>`}
      <div className="pb-recipe-actions">
        <p role="status" className=${problem ? 'pb-recipe-warn' : ''}>${problem ?? (append
          ? base?.enabled ? '현재 초안에 추가합니다. 저장하면 켜진 패치에 반영됩니다.' : '기존 연결과 꺼짐 상태를 유지합니다.'
          : '초안에 연결을 만듭니다. 저장하거나 켜지 않습니다.')}</p>
        ${missing && html`<button type="button" className="pb-btn" data-testid="recipe-fix"
          onClick=${() => focusControl(fields.current, missing)}>해당 항목으로</button>`}
        ${props.trial && !problem && html`
          <button type="button" className="pb-btn" data-testid="recipe-trial" aria-pressed=${testing}
            onClick=${() => { if (testing) setRetry(null); test(!testing) }}>
            ${testing ? '‹ 연결 수정' : props.trial.kind === 'server' ? '경로 시험' : '조건 실습'}
          </button>
        `}
        <button className="pb-btn pb-btn--primary" type="button" disabled=${!!problem} data-testid="recipe-apply"
          onClick=${apply}>${append ? '현재 초안에 추가' : '꺼진 초안 만들기'}</button>
      </div>
    </div>
  `
}
