import { useLayoutEffect, useMemo, useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import { PATCH_SLUG_MAX_LEN } from '../../../lib/patchbay-slug'
import { nextUniqueSlug, type PatchbayPatch } from '../../../patchbay/patchbay-model'
import { ROUTE } from '../../../routes/paths'
import type { KeeperNowIndex } from '../patchbay-keeper-card'
import { events, panelPart, type Recipe } from './catalog'
import { CopyText, Guide } from './guide'
import { PanelPreview } from './panel-preview'
import { panelGroups, selectedPanel, type Panel, type PanelChoice } from './panels'
import type { Ports } from './ports'
import { Endpoint } from './endpoint'
import { RouteEditor } from './route-editor'
import { SourceNeeds } from './source-needs'
import { Trial, type TrialContext, type TrialInputs } from './trial'
import { TrialRoute } from './trial-results'
import { canSplit, compose, newRoute, offersSplit, pairedToolOutput, routeActorExclusion, canScopeRoute, type Field, type RecipientField, type Route } from './wiring'
import { ChooseAlerts, receiverStatus, SignalPath, stepForField, WizardSteps, type WizardStep } from './wizard'

export interface DraftOptions {
  readonly keeperNow?: KeeperNowIndex | null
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
  readonly scopedRoutes?: readonly number[]
  readonly routes: readonly Route[]
  readonly panel: PanelChoice | null
  readonly split: boolean
}

function focusControl(fields: HTMLDivElement | null, field: Field) {
  const control = fields?.querySelector<HTMLElement>(`[name="recipe-${field}"]`)
  const more = control?.closest('details')
  if (more) more.open = true
  const focusable = control?.matches(':disabled')
    ? control.closest('.pb-recipe-field')?.querySelector('button') : control
  ;(focusable ?? fields)?.focus()
}

export function Composer(props: DraftOptions & {
  readonly guided?: boolean
  readonly recipe: Recipe
  readonly ports: Ports
  readonly panels: readonly Panel[]
  readonly resume: Selections | undefined
  readonly back: (choices: Selections) => void
}) {
  const { recipe, ports, panels, base, taken, isAdmin, resume } = props
  const fields = useRef<HTMLDivElement>(null)
  const [step, setStep] = useState<WizardStep | null>(props.guided ? 'plan' : null)
  const example = props.trial?.kind === 'example'
  const [id, setId] = useState(() => {
    if (resume) return resume.id
    const prefix = `recipe-${recipe.id}`
    return taken.includes(prefix) ? nextUniqueSlug(prefix, taken) : prefix
  })
  const [append, setAppend] = useState(resume?.append ?? false)
  const [{ goal: scope, scopedRoutes }, setScope] = useState({
    goal: resume?.scope ?? '', scopedRoutes: resume?.scopedRoutes,
  })
  const [routes, setRoutes] = useState(() => resume?.routes ?? recipe.wires.map(([event, role], i) => newRoute(i, role, event, ports)))
  const [panel, setPanel] = useState<Selections['panel']>(resume?.panel ?? null)
  const [split, setSplit] = useState(resume?.split ?? false)
  const [testing, test] = useState(false)
  const [retry, setRetry] = useState<TrialInputs | null>(null)
  const returnTo = useRef<Field | null>(null)
  const recipients = useMemo(() => [...ports.targets.values()], [ports])
  const examples = useMemo(() => panelGroups(panels), [panels])
  const active = routes.filter(row => row.included)
  const availablePanel = isAdmin && !append ? selectedPanel(panels, panel) : null
  const panelRoute = panel && active.find(row => row.key === panel.route)
  const routeIndex = active.findIndex(row => row.key === step)
  const current = active[routeIndex]
  const planning = step === 'plan'
  const reviewing = step === 'review'
  const guided = step !== null
  const canApply = !guided || reviewing
  const targets = guided ? recipients.map(item => ({
    ...item, label: `${item.label} · ${receiverStatus(item, props.keeperNow)}`,
  })) : recipients
  const update = (key: number, changes: Partial<Route>) => {
    setRoutes(previous => previous.map(row => row.key === key ? { ...row, ...changes } : row))
    if (panel?.route === key) {
      if (changes.included === false) setPanel({ ...panel, route: null, failureTarget: null })
      else if (changes.target === panel.failureTarget) setPanel({ ...panel, failureTarget: null })
    }
  }
  const scoped = active.filter(row => canScopeRoute(row, ports, split))
  const unscoped = active.filter(row => !scoped.includes(row))
  const canScope = scoped.length > 0
  const fillMissing = (chosen: Route) => {
    const needsSource = (row: Route) => row.included && row.signal === chosen.signal && !row.source
    if (!chosen.included || !chosen.source || !ports.from.get(chosen.signal)?.some(item => item.value === chosen.source)
      || !active.some(needsSource)) return null
    return () => setRoutes(previous => previous.map(row => needsSource(row) ? { ...row, source: chosen.source } : row))
  }
  const fillPair = (chosen: Route) => {
    const next = pairedToolOutput(chosen, active, ports)
    if (!next) return null
    return {
      label: next.signal === 'success' ? '같은 도구로 빈 성공 출력 채우기' : '같은 도구로 빈 실패 출력 채우기',
      apply: () => {
        setRoutes(previous => previous.map(row =>
          row.included && row.signal === next.signal && !row.source ? { ...row, source: next.source } : row))
        // The action disappears. Keep focus on the output that supplied the tool.
        focusControl(fields.current, `from-${chosen.key}`)
      },
    }
  }
  const hasVerdicts = active.some(row => row.signal === 'pass') && active.some(row => row.signal === 'reject')
  const readyToSplit = canSplit(active, ports)
  const result = compose({ recipe, ports, routes, id, base: append ? base : null, taken, panel, panels, isAdmin, split,
    goal: scope, scopedRoutes })
  const blocked = props.blocked ?? (append && !base ? '현재 패치를 더 이상 편집할 수 없습니다.'
    : !recipients.length ? '받을 대상이 없습니다. Keeper를 등록하거나 그룹을 만든 뒤 다시 여세요.'
    : null)
  const problem = blocked ?? (result.ok ? null : result.reason)
  const missing = blocked || result.ok ? undefined : result.field
  const repairStep = missing && stepForField(missing, active)
  const here = !guided || reviewing || step === repairStep
  const notice = blocked ?? (here ? problem : null)
  const go = (target: WizardStep | null, field?: Field) => {
    if (target === step && !testing) {
      returnTo.current = null
      if (field) focusControl(fields.current, field)
      return
    }
    returnTo.current = field ?? null
    setStep(target)
  }
  const fix = (field: Field) => go(guided ? stepForField(field, active) : null, field)
  useLayoutEffect(() => {
    if (problem || !props.trial) test(false)
  }, [problem, props.trial])
  const lastPage = useRef({ step, testing })
  useLayoutEffect(() => {
    const before = lastPage.current
    lastPage.current = { step, testing }
    if (testing || (before.step === step && !before.testing)) return
    const column = fields.current
    if (column?.parentElement) column.parentElement.scrollTop = 0
    if (returnTo.current) focusControl(column, returnTo.current)
    else column?.focus({ preventScroll: true })
    returnTo.current = null
  }, [step, testing])
  const revise = (field: RecipientField, inputs: TrialInputs) => {
    fix(field)
    setRetry(inputs)
    test(false)
  }
  const choosePanel = (e: Change) => {
    const value = e.currentTarget.value
    const route = panelRoute?.key ?? (active.length === 1 ? active[0]!.key : null)
    setPanel(value ? { key: value, route, failureTarget: panel?.failureTarget ?? null } : null)
  }
  const apply = () => {
    if (canApply && !problem && result.ok) props.onDraft(result.patch, append)
  }
  const editor = (row: Route) => html`
    <${RouteEditor} key=${row.key} row=${row} ports=${ports} recipients=${targets} isAdmin=${isAdmin}
      exclusion=${routeActorExclusion(row, ports, panel, panels)}
      panel=${panel?.route === row.key} change=${(changes: Partial<Route>) => update(row.key, changes)}
      fillMissing=${fillMissing(row)} pair=${fillPair(row)} setup=${isAdmin && !example ? '#' + ROUTE.lanesAddons : null}
      guidance=${guided ? {
        scope: scoped.includes(row) && ports.goals.has(scope) ? scope : '', now: props.keeperNow,
      } : undefined} />
  `
  const path = (row: Route, editable: boolean) => html`
    <${SignalPath} key=${`path-${row.key}`} row=${row} ports=${ports} now=${props.keeperNow}
      panel=${panel} split=${split && readyToSplit} go=${editable ? go : undefined} />
  `
  const prev = active[routeIndex - 1]?.key ?? 'plan'
  const next = planning ? active[0]?.key : active[routeIndex + 1]?.key ?? 'review'
  const unavailable = current && !ports.from.has(current.signal)
  const ready = active.length > 0 && !(notice && repairStep === step && !planning)
  const hint = example ? '예시만 바뀝니다. 실제 랙에 남지 않습니다.'
    : append ? base?.enabled ? '저장하면 켜진 패치에 반영됩니다.' : '기존 연결과 꺼짐 상태를 유지합니다.'
      : '랙에 꺼진 초안을 만듭니다. 저장은 별도입니다.'
  return html`
    <div className="pb-recipe-compose" data-guided=${guided} data-example=${example}>
      <div>
        <div className="pb-recipe-nav">
          <button type="button" className="pb-btn" data-testid="recipe-back"
            onClick=${() => props.back({ id, append, scope, scopedRoutes, routes, panel, split })}>‹ 조합 보기</button>
          <h3>${recipe.title}</h3>
          <span className="pb-setup-mode">${example ? '실습용' : '실제 설정'}</span>
          ${!testing && html`<button type="button" className="pb-btn pb-setup-switch" data-testid="recipe-switch"
            onClick=${() => go(guided ? null : 'plan')}>${guided ? '한 번에 편집' : '설정 마법사'}</button>`}
        </div>
        ${step !== null && !testing && html`<${WizardSteps} active=${active} step=${step} go=${go} />`}
      </div>
      ${testing && props.trial && !problem && result.ok ? html`
        <${Trial} trial=${props.trial} composition=${result} routes=${active} ports=${ports}
          append=${append} scope=${scope} revise=${revise} retry=${retry} />
      ` : html`<div className="pb-recipe-scroll" tabIndex=${0}>
        <div className="pb-recipe-column" ref=${fields} tabIndex=${-1}>
          ${planning && html`<${ChooseAlerts} routes=${routes} ports=${ports} go=${go}
            include=${(key: number, included: boolean) => update(key, { included })} />`}
          ${!example && (planning || canApply) && html`
            <${SourceNeeds} signals=${active.map(row => row.signal)} ports=${ports} rows=${active} admin=${isAdmin} inline=${!guided} />`}
          ${(planning || !guided) && html`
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
              ${(scope || (canScope && ports.goals.size > 0)) && html`<label>신호에 연결된 목표
                <select value=${scope} name="recipe-goal" data-testid="recipe-goal" onChange=${(e: Change) =>
                  setScope({ goal: e.currentTarget.value, scopedRoutes: scoped.map(row => row.key) })}>
                  <option value="">목표로 제한하지 않음</option>
                  ${scope && !ports.goals.has(scope) && html`<option value=${scope} disabled>선택한 목표 없음</option>`}
                  ${[...ports.goals].map(goal => html`<option key=${goal} value=${goal}>${goal}</option>`)}
                </select>
              </label>`}
            </div>
            ${scope && canScope ? html`<p>목표 제한 적용 · ${scoped.map(row => row.role).join(', ')}
              ${unscoped.length > 0 && html`<br />`}
              ${unscoped.length > 0 && '목표 제한 없이 전달 · ' + unscoped.map(row => row.role).join(', ')}
            </p>` : html`<p>‘전체’는 같은 종류의 모든 사건을 받습니다. 필요 없는 연결은 체크를 빼세요.</p>`}
          `}
          ${current && html`
            ${path(current, false)}
            ${editor(current)}
          `}
          ${!guided && routes.map(editor)}
          ${(planning || !guided) && html`
            <button type="button" className="pb-btn" onClick=${() => setRoutes(rows => [
              ...rows, newRoute(rows.length, `추가 알림 ${rows.length - recipe.wires.length + 1}`, 'create', ports),
            ])}>+ 알림 추가</button>
          `}
          ${reviewing && html`
            <div className="pb-setup-summary">
              <h4>${example ? '실습용 초안' : append ? `현재 패치 · ${base?.name || base?.id || '다시 선택'}` : '새 패치 · 꺼진 초안'}</h4>
              <p>${active.length}개 알림 선택 · ${routes.length - active.length}개 제외
                ${canScope && (scope ? ` · 목표 ${scope}` : ' · 목표 제한 없음')}</p>
            </div>
            ${active.map(row => path(row, true))}
          `}
          ${canApply && html`
            ${!append && html`<div className="pb-recipe-controls"><label>새 패치 ID
              <input value=${id} name="recipe-id" maxLength=${PATCH_SLUG_MAX_LEN} spellCheck=${false}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => setId(e.currentTarget.value)} />
            </label></div>`}
            ${(split || hasVerdicts) && html`
              <div className="pb-recipe-section">
                <label className="pb-recipe-check">
                  <input type="checkbox" name="recipe-split" data-testid="recipe-split" checked=${split} disabled=${!split && !readyToSplit}
                    onChange=${(e: ChangeEvent<HTMLInputElement>) => setSplit(e.currentTarget.checked)} />
                  검증 승인과 반려를 판정 분기(Switch)로 묶기
                </label>
                <p>${readyToSplit
                  ? '전체 판정에서 승인과 반려를 나눕니다. 진척 없는 반려는 반려 경로와 별도 알림에 모두 해당합니다.'
                  : offersSplit(ports)
                    ? '두 알림의 출력에서 모두 ‘전체’를 고르면 묶을 수 있습니다. Keeper와 그룹의 출력은 개별 범위를 유지합니다.'
                    : '현재 목록에 분기에 필요한 전체 판정과 개별 승인·반려 출력이 모두 갖춰지지 않았습니다.'}</p>
              </div>
            `}
            ${(isAdmin && !append && panels.length > 0) || panel ? html`
              <div className="pb-recipe-section">
                <div className="pb-recipe-controls">
                  <label>${panelPart}
                    <select name="recipe-panel" value=${panel?.key ?? ''} onChange=${choosePanel}
                      disabled=${!active.length} data-testid="recipe-panel">
                      <option value="">심의 없이 알림</option>
                      ${panel && !availablePanel && html`<option value=${panel.key} disabled>사용할 수 없는 심의</option>`}
                      ${isAdmin && examples.map(group => html`
                        <optgroup key=${group.templateId} label=${group.example}>
                          ${group.options.map(p => html`<option key=${p.key} value=${p.key}
                            data-template=${p.templateId} data-preset=${p.preset}>${p.option}</option>`)}
                        </optgroup>
                      `)}
                    </select>
                  </label>
                  ${panel && availablePanel && html`<label>심의를 거칠 연결
                    <select name="recipe-panel-route" data-testid="recipe-panel-route"
                      value=${panelRoute?.key ?? ''} onChange=${(e: Change) => {
                      const route = active.find(row => String(row.key) === e.currentTarget.value)
                      if (route) setPanel({ ...panel, route: route.key,
                        failureTarget: route.target === panel.failureTarget ? null : panel.failureTarget })
                    }}>
                      ${!panelRoute && html`<option value="" disabled>연결 선택</option>`}
                      ${active.map(row => html`<option key=${row.key} value=${row.key} data-source=${row.source}>
                        ${row.role} · ${events[row.signal]}
                      </option>`)}
                    </select>
                  </label>`}
                  ${panel && availablePanel && panelRoute && html`
                    <${Endpoint} id="recipe-failure" label="심의 실패를 받을 곳" empty="결과를 받는 곳과 동일"
                      choices=${targets.filter(option => option.value !== panelRoute.target)}
                      value=${panel.failureTarget ?? ''} onPick=${(value: string) => setPanel({ ...panel, failureTarget: value || null })} />
                  `}
                </div>
                ${availablePanel && panel && panelRoute && html`
                  <${PanelPreview} panel=${availablePanel} choice=${panel} row=${panelRoute} ports=${ports} />
                `}
              </div>
            ` : recipe.parts.includes(panelPart) && html`<p>
              ${example ? '실습은 알림 경로만 확인합니다. 실제 작업공간에서 운영자가 새 패치를 만들 때 패널 구성을 선택할 수 있습니다.'
                : !isAdmin ? '패널 심의는 운영자가 새 패치를 만들 때 설정합니다.'
                : append ? '패널을 가져오려면 새 패치로 전환하세요.'
                : '가져올 수 있는 예제가 없습니다. 알림을 연결하거나 랙의 「모델 흐름」에서 직접 조립하세요.'}
            </p>`}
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
          `}
        </div>
      </div>`}
      <div className="pb-recipe-actions">
        ${guided && !planning && !testing && html`
          <button type="button" className="pb-btn" data-testid="setup-prev"
            onClick=${() => go(reviewing ? active.at(-1)?.key ?? 'plan' : prev)}>‹ 이전</button>
        `}
        <p role="status" className=${notice ? 'pb-recipe-warn' : ''}>${notice ?? (canApply ? hint
          : planning ? `알림 ${active.length}개 선택` : `${routeIndex + 1} / ${active.length} · ${current?.role}`)}</p>
        ${here && missing && html`<button type="button" className="pb-btn" data-testid="recipe-fix"
          onClick=${() => fix(missing)}>${unavailable ? '사건 변경' : '해당 항목으로'}</button>`}
        ${unavailable ? html`
          <button type="button" className="pb-btn" data-testid="setup-omit"
            onClick=${() => { update(current.key, { included: false }); go('plan') }}>이 알림 제외</button>
        ` : !canApply ? html`<button type="button" className="pb-btn pb-btn--primary" data-testid="setup-next"
          disabled=${!ready} onClick=${() => next !== undefined && go(next)}>
          ${planning ? '배선 시작 →' : next === 'review' ? '검토하기 →' : '다음 배선 →'}
        </button>` : html`
          ${props.trial && !problem && html`
            <button type="button" className="pb-btn" data-testid="recipe-trial" aria-pressed=${testing}
              onClick=${() => { if (testing) setRetry(null); test(!testing) }}>
              ${testing ? '‹ 연결 수정' : props.trial.kind === 'server' ? '경로 시험' : '조건 실습'}
            </button>
          `}
          <button className="pb-btn pb-btn--primary" type="button" disabled=${!!problem} data-testid="recipe-apply"
            onClick=${apply}>${example ? append ? '예시 초안에 추가' : '예시 초안 만들기'
              : append ? '현재 초안에 추가' : '꺼진 초안 만들기'}</button>
        `}
      </div>
    </div>
  `
}
