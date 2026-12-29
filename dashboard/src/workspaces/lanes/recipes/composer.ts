import { useMemo, useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import { PATCH_SLUG_MAX_LEN } from '../../../lib/patchbay-slug'
import { describeCableFlow, nextUniqueSlug, parseInJack, parseOutJack, type PatchbayPatch } from '../../../patchbay/patchbay-model'
import { ROUTE } from '../../../routes/paths'
import { type Recipe } from './catalog'
import { CopyText, Guide } from './guide'
import type { Ports } from './ports'
import { RouteEditor } from './route-editor'
import { compose, newRoute, scopedSignals, type Panel, type Route } from './wiring'

export interface DraftOptions {
  /** Null when there is no editable patch. A new patch is still possible. */
  readonly base: PatchbayPatch | null
  readonly taken: readonly string[]
  readonly isAdmin: boolean
  readonly blocked: string | null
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
  readonly panel: { readonly templateId: string; readonly route: number } | null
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
  const recipients = useMemo(() => [...ports.targets.values()], [ports])
  const active = routes.filter(row => row.included)
  const update = (key: number, changes: Partial<Route>) => {
    setRoutes(previous => previous.map(row => row.key === key ? { ...row, ...changes } : row))
    if (changes.included === false && panel?.route === key) setPanel(null)
  }
  const canScope = active.some(row => scopedSignals.has(row.signal))
  const result = compose({ recipe, ports, routes, id, base: append ? base : null, taken, panel, panels, isAdmin,
    goal: canScope ? scope : '' })
  const blocked = props.blocked ?? (append && !base ? '현재 패치를 더 이상 편집할 수 없습니다.'
    : !recipients.length ? '받을 대상이 없습니다. Keeper를 등록하거나 그룹을 만든 뒤 다시 여세요.'
    : null)
  const problem = blocked ?? (result.ok ? null : result.reason)
  const missing = blocked || result.ok ? undefined : result.field
  const goToField = () => {
    if (!missing) return
    const control = fields.current?.querySelector<HTMLElement>(`[name="recipe-${missing}"]`)
    const more = control?.closest('details')
    if (more) more.open = true
    control?.focus()
  }
  const choosePanel = (e: Change) => {
    const value = e.currentTarget.value
    const row = active.find(item => item.key === panel?.route) ?? active[0]
    setPanel(value && row ? { templateId: value, route: row.key } : null)
  }
  const apply = () => {
    if (!problem && result.ok) props.onDraft(result.patch, append)
  }
  return html`
    <div className="pb-recipe-compose">
      <div className="pb-recipe-nav">
        <button type="button" className="pb-btn" data-testid="recipe-back"
          onClick=${() => props.back({ id, append, scope, routes, panel })}>‹ 조합 보기</button>
        <h3>${recipe.title}</h3>
      </div>
      <div className="pb-recipe-scroll" tabIndex=${0}>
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
          ${routes.map(row => html`<${RouteEditor} key=${row.key} row=${row} ports=${ports} recipients=${recipients}
            panel=${panel?.route === row.key} change=${(changes: Partial<Route>) => update(row.key, changes)}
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
                  <select value=${panel.route} onChange=${(e: Change) => setPanel({ ...panel, route: Number(e.currentTarget.value) })}>
                    ${active.map(row => html`<option key=${row.key} value=${row.key}>${row.role}</option>`)}
                  </select>
                </label>`}
              </div>
              ${panel && isAdmin && html`<p>운영자 패치가 됩니다. 선택한 사건을 패널에 보내고, 종합 답과 심의 실패는 각각 같은 수신자에게 연결합니다. 모델과 지시문은 랙에서 바꿀 수 있습니다.</p>`}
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
                ${result.added.filter(c => parseOutJack(c.fromJack)?.owner.kind !== 'utility').map(c => html`
                  <li key=${c.id}>${describeCableFlow(c, ports.names, new Map())}
                    ${parseInJack(c.toJack)?.port.kind === 'fusion_deliberate' && ' · 심의 내부 배선 포함'}
                  </li>`)}
              </ul>
              <details>
                <summary>전체 TOML 보기</summary>
                <pre>${result.patch.toml}</pre>
                <${CopyText} text=${result.patch.toml} label="TOML 복사" />
              </details>
            </div>
          `}
        </div>
      </div>
      <div className="pb-recipe-actions">
        <p role="status" className=${problem ? 'pb-recipe-warn' : ''}>${problem ?? (append
          ? base?.enabled ? '현재 초안에 추가합니다. 저장하면 켜진 패치에 반영됩니다.' : '기존 연결과 꺼짐 상태를 유지합니다.'
          : '저장하거나 켜지 않습니다. 알림과 선택한 심의만 배선합니다.')}</p>
        ${missing && html`<button type="button" className="pb-btn" data-testid="recipe-fix" onClick=${goToField}>해당 항목으로</button>`}
        <button className="pb-btn pb-btn--primary" type="button" disabled=${!!problem} data-testid="recipe-apply"
          onClick=${apply}>${append ? '현재 초안에 추가' : '꺼진 초안 만들기'}</button>
      </div>
    </div>
  `
}
