import { useRef } from 'react'
import { html } from '../../../lib/html'
import { patchbayCoursePath } from '../../../routes/paths'
import { events, modules, recipes, referenceKinds, type Part, type Recipe, type Signal } from '../recipes/catalog'
import { empty, findRecipes, RecipeFilters } from '../recipes/filters'
import { activity } from './activity'
import { extensions, RequiredModules, toggled, type BusinessSelection } from './requirements'
import { lessons } from './syllabus'

const parts = Object.keys(modules) as Part[]
const axes = [...new Set(parts.map(part => modules[part][0]))]
const initial = recipes.filter(r => !extensions(r).length).length
export const byId = new Map(recipes.map(r => [r.id, r]))

// Count the actual cables, including switch inlets and alternate recipients.
// Both course lists share the immutable example wiring.
const topology = new Map(recipes.map(recipe => {
  const task = activity(recipe)
  const tags: string[] = []
  if (task.ok) {
    const { added, verdictSplit } = task.built
    tags.push(`배선 ${added.length}`)
    if (task.selections.routes.some(route => route.otherwise && route.idleOnly)) tags.push('그룹 · 조건 분기')
    else if (verdictSplit) tags.push('판정 분기')
    else if (new Set(added.map(line => line.fromJack)).size < added.length) tags.push('동시 분기')
    if (task.selections.scope) tags.push('목표 필터')
  }
  return [recipe.id, tags] as const
}))

function topologyTags(recipe: Recipe, incoming?: Signal): readonly string[] {
  const tags = topology.get(recipe.id) ?? []
  return incoming ? [events[incoming], ...tags] : tags
}

export function LessonList({ solved }: { readonly solved: ReadonlySet<string> }) {
  return html`
    <ol className="pc-list pc-lessons" aria-label="추천 강의">
      ${lessons.map(({ id, title, signal }, i) => {
        const recipe = byId.get(id)!
        const tags = topologyTags(recipe, signal)
        return html`
          <li key=${id}>
            <a href=${'#' + patchbayCoursePath(id)} data-lesson=${id} data-solved=${solved.has(id)}>
              <b>${i + 1}강</b>
              <span>
                ${title}
                <small>${recipe.area} · ${recipe.title}</small>
                <span className="pc-list-tags" aria-hidden="true">
                  ${tags.map(tag => html`<span key=${tag} className="pc-list-tag">${tag}</span>`)}
                </span>
              </span>
              <span>${solved.has(id) ? '완료' : '→'}</span>
            </a>
          </li>
        `
      })}
    </ol>
  `
}

export function PracticeList({ solved, filter, update, selection, compare }: {
  readonly solved: ReadonlySet<string>
  readonly filter: typeof empty
  readonly update: (value: typeof empty) => void
  readonly selection: BusinessSelection
  readonly compare: () => void
}) {
  const visible = findRecipes(filter)
  const { chosen, toggle, clear } = selection
  const filters = useRef<HTMLDivElement>(null)
  const clearSelection = () => {
    // Both buttons and even "select all" can be disabled after clearing.
    filters.current?.querySelector<HTMLInputElement>('input[type="search"]')?.focus()
    clear()
  }
  const included = visible.filter(r => chosen.has(r.id)).length
  const all = visible.length > 0 && included === visible.length
  return html`
    <div className="pc-browser">
      <div ref=${filters}>
        <${RecipeFilters} filter=${filter} count=${visible.length} liveOutputs=${false}
          change=${(patch: Partial<typeof empty>) => update({ ...filter, ...patch })} />
      </div>
      <div className="pc-practice">
        <div className="pc-actions pc-pick-bar">
          <strong aria-live="polite">선택 ${chosen.size}개</strong>
          <button type="button" className="pb-btn pb-btn--primary" disabled=${!chosen.size}
            onClick=${compare}>모듈 비교 →</button>
          <button type="button" className="pb-btn" disabled=${!chosen.size} aria-label="업무 선택 해제"
            onClick=${clearSelection}>해제</button>
        </div>
        <small>제목을 눌러 풀거나 여러 업무를 골라 필요한 모듈을 비교하세요. 검색을 바꿔도 선택은 유지됩니다.</small>
        <label className="pc-pick-all">
          <input type="checkbox" checked=${all} disabled=${!visible.length} aria-label="검색 결과 전체 선택"
            ref=${(el: HTMLInputElement | null) => { if (el) el.indeterminate = included > 0 && !all }}
            onChange=${() => selection.include(visible.map(r => r.id), !all)} />
          검색 결과 전체 선택 · ${included} / ${visible.length}
        </label>
        <ul className="pc-list" aria-label="업무별 실습">
          ${visible.map(r => {
            const tags = topologyTags(r)
            return html`
              <li key=${r.id} className="pc-pick-row">
                <a href=${'#' + patchbayCoursePath(r.id)} data-lesson=${r.id} data-solved=${solved.has(r.id)}>
                  <b>${r.id}</b>
                  <span>
                    ${r.title}
                    <small>${r.area} · ${r.reference ? referenceKinds[r.reference.kind] : '설계 예시'}</small>
                    <span className="pc-list-tags" aria-hidden="true">
                      ${tags.map(tag => html`<span key=${tag} className="pc-list-tag">${tag}</span>`)}
                    </span>
                  </span>
                  <span>${solved.has(r.id) ? '완료' : '→'}</span>
                </a>
                <label className="pc-pick">
                  <input type="checkbox" checked=${chosen.has(r.id)} aria-label=${`${r.id} ${r.title} 비교`}
                    onChange=${() => toggle(r.id)} />
                  비교
                </label>
              </li>
            `
          })}
          ${!visible.length && html`<li>해당하는 조합이 없습니다. 조건을 줄이거나 초기화하세요.</li>`}
        </ul>
      </div>
    </div>
  `
}

export function ModulePlan({ selected, select, open, selection }: {
  readonly selected: ReadonlySet<Part>
  readonly select: (next: ReadonlySet<Part>) => void
  readonly open: (part?: Part) => void
  readonly selection: BusinessSelection
}) {
  if (selection.chosen.size) return html`<${RequiredModules} selection=${selection} assumed=${selected}
    setAssumed=${select} chooseMore=${() => open()} />`
  const covered = recipes.filter(r => extensions(r).every(key => selected.has(key)))
  const added = covered.filter(r => extensions(r).length)
  return html`
    <section className="pc-stack" aria-label="모듈 지도">
      <div className="pc-box pc-stack">
        <h3>어떤 기능을 더 만들면 될까요?</h3>
        <p>확장 제안 중 구현했다고 가정할 기능을 선택하세요. 각 업무에 필요한 확장 제안을 모두 고르면 그 업무가 집계에 들어옵니다.</p>
        <p>설계상의 개수입니다. 실제 설치, 외부 연동, 운영 권한, 실행 결과는 따로 확인하세요.</p>
        <div className="pc-actions">
          <button type="button" className="pb-btn pb-btn--primary" onClick=${() => open()}>업무를 골라 비교하기 →</button>
          <button type="button" className="pb-btn" disabled=${!selected.size} onClick=${() => select(new Set<Part>())}>선택 초기화</button>
        </div>
        ${added.length > 0 && html`<details>
          <summary>새로 포함된 업무</summary>
          <div className="pc-actions">${added.map(r => html`
            <a key=${r.id} className="pb-btn" href=${'#' + patchbayCoursePath(r.id)}>${r.id} · ${r.title}</a>
          `)}</div>
        </details>`}
      </div>
      <div className="pc-plan-summary" role="status" data-covered=${covered.length}>
        <strong>남은 확장 제안이 없는 조합 ${covered.length} / ${recipes.length}</strong>
        <small>선택 ${selected.size}개 · 처음 ${initial}개에서 ${added.length}개 증가</small>
      </div>
      <div className="pc-categories">
        ${axes.map(axis => html`<section className="pc-box" key=${axis}>
          <h3>${axis}</h3>
          ${parts.filter(p => modules[p][0] === axis).map(part => {
            const [, status, info] = modules[part]
            const count = recipes.filter(r => r.parts.includes(part)).length
            return html`<div className="pc-part" key=${part}>
              <details>
                <summary>${part} <span>${status}</span></summary>
                <p>${info}</p>
                ${count > 0 && html`<button className="pb-btn" type="button" onClick=${() => open(part)}>
                  ${part} 관련 업무 ${count}개 보기
                </button>`}
              </details>
              ${status === '확장 제안' && html`<label>
                <input type="checkbox" aria-label=${part + ' 구현 가정'} checked=${selected.has(part)}
                  onChange=${() => select(toggled(selected, part))} />
                가정
              </label>`}
            </div>`
          })}
        </section>`)}
      </div>
    </section>
  `
}
