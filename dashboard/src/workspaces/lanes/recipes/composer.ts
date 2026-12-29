import { useMemo, useState, type ChangeEvent } from 'react'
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
  const update = (key: number, fields: Partial<Route>) => {
    setRoutes(previous => previous.map(row => row.key === key ? { ...row, ...fields } : row))
    if (fields.included === false && panel?.route === key) setPanel(null)
  }
  const canScope = active.some(row => scopedSignals.has(row.signal))
  const result = compose({ recipe, ports, routes, id, base: append ? base : null, taken, panel, panels, isAdmin,
    goal: canScope ? scope : '' })
  const problem = props.blocked ?? (append && !base ? '현재 패치를 더 이상 편집할 수 없습니다.'
    : !recipients.length ? '받을 대상이 없습니다. Keeper를 등록하거나 그룹을 만든 뒤 다시 여세요.'
    : !result.ok ? result.reason : null)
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
        <div className="pb-recipe-column">
          <details className="pb-recipe-overview">
            <summary>판단 순서와 필요 기능</summary>
            <${Guide} recipe=${recipe} ports=${ports} />
          </details>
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
            ${!append && html`<label>새 패치 ID
              <input value=${id} maxLength=${PATCH_SLUG_MAX_LEN} spellCheck=${false}
                onChange=${(e: ChangeEvent<HTMLInputElement>) => setId(e.currentTarget.value)} />
            </label>`}
            ${canScope && (ports.goals.size > 0 || scope) && html`<label>작업·검사·판정의 목표 범위
              <select value=${scope} data-testid="recipe-goal" onChange=${(e: Change) => setScope(e.currentTarget.value)}>
                <option value="">목표로 제한하지 않음</option>
                ${scope && !ports.goals.has(scope) && html`<option value=${scope} disabled>선택한 목표 없음</option>`}
                ${[...ports.goals].map(goal => html`<option key=${goal} value=${goal}>${goal}</option>`)}
              </select>
            </label>`}
          </div>
          ${canScope && scope && html`<p>선택한 목표는 작업·검사·검증 판정에만 적용합니다. 도구·게시판·Add-on 알림은 따로 확인하세요.</p>`}
          <p>실제 출력을 고르고 역할마다 받을 곳을 정하세요. ‘전체’는 같은 종류의 모든 사건에 적용됩니다. 목적에 맞지 않는 연결은 체크를 빼세요.</p>
          ${!ports.from.has('reviews') && active.some(row => row.signal === 'reviews') && html`
            <div className="pb-recipe-section">
              <h4>합의 대조를 연결하려면</h4>
              <p>운영자가 review-join에 원장 한 개를 연결하고 켜야 합니다. 지금은 합의 현황 알림을 빼고 검토 요청부터 연결할 수 있습니다.</p>
              ${isAdmin && html`<div>
                <a className="pb-btn" href=${'#' + ROUTE.lanesAddons} target="_blank" rel="noopener">Add-on 설정 열기 ↗</a>
              </div>`}
            </div>
          `}
          ${routes.map(row => html`<${RouteEditor} key=${row.key} row=${row} ports=${ports} recipients=${recipients}
            panel=${panel?.route === row.key} change=${(fields: Partial<Route>) => update(row.key, fields)} />`)}
          <button type="button" className="pb-btn" onClick=${() => setRoutes(rows => [
            ...rows, newRoute(rows.length, `추가 알림 ${rows.length - recipe.wires.length + 1}`, 'create', ports),
          ])}>+ 알림 추가</button>
          ${isAdmin && !append && (panels.length > 0 || panel) ? html`
            <div className="pb-recipe-section">
              <div className="pb-recipe-controls">
                <label>패널 심의
                  <select value=${panel?.templateId ?? ''} onChange=${choosePanel}
                    disabled=${!active.length} data-testid="recipe-panel">
                    <option value="">심의 없이 알림</option>
                    ${panel && !panels.some(p => p.templateId === panel.templateId)
                      && html`<option value=${panel.templateId} disabled>서버에서 사라진 심의</option>`}
                    ${panels.map(p => html`<option key=${p.templateId} value=${p.templateId}>${p.label}</option>`)}
                  </select>
                </label>
                ${panel && html`<label>심의를 거칠 연결
                  <select value=${panel.route} onChange=${(e: Change) => setPanel({ ...panel, route: Number(e.currentTarget.value) })}>
                    ${active.map(row => html`<option key=${row.key} value=${row.key}>${row.role}</option>`)}
                  </select>
                </label>`}
              </div>
              ${panel && html`<p>운영자 패치가 됩니다. 선택한 사건을 패널에 보내고, 종합 답과 심의 실패는 각각 같은 수신자에게 연결합니다. 모델과 지시문은 랙에서 바꿀 수 있습니다.</p>`}
            </div>
          ` : recipe.parts.includes('Fusion') && html`<p>패널 심의에는 운영자 권한과 서버가 제공하는 Fusion 템플릿이 필요합니다. 새 패치로 만들 때 선택할 수 있습니다.</p>`}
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
        <button className="pb-btn pb-btn--primary" type="button" disabled=${!!problem} data-testid="recipe-apply"
          onClick=${apply}>${append ? '현재 초안에 추가' : '꺼진 초안 만들기'}</button>
      </div>
    </div>
  `
}
