import { html } from '../../../lib/html'
import { patchbayCoursePath } from '../../../routes/paths'
import { modules, recipes, referenceKinds, type Part, type Recipe } from '../recipes/catalog'
import { empty, findRecipes, RecipeFilters } from '../recipes/filters'
import { lessons } from './syllabus'

const parts = Object.keys(modules) as Part[]
const axes = [...new Set(parts.map(part => modules[part][0]))]
const extensions = (recipe: Recipe) => recipe.parts.filter(part => modules[part][1] === '확장 제안')
const initial = recipes.filter(r => !extensions(r).length).length
export const byId = new Map(recipes.map(r => [r.id, r]))

export function LessonList({ solved }: { readonly solved: ReadonlySet<string> }) {
  return html`
    <ol className="pc-list pc-lessons" aria-label="추천 강의">
      ${lessons.map(({ id, title }, i) => {
        const recipe = byId.get(id)!
        return html`
          <li key=${id}>
            <a href=${'#' + patchbayCoursePath(id)} data-lesson=${id} data-solved=${solved.has(id)}>
              <b>${i + 1}강</b>
              <span>${title}<small>${recipe.area} · ${recipe.title}</small></span>
              <span>${solved.has(id) ? '완료' : '→'}</span>
            </a>
          </li>
        `
      })}
    </ol>
  `
}

export function PracticeList({ solved, filter, update }: {
  readonly solved: ReadonlySet<string>
  readonly filter: typeof empty
  readonly update: (value: typeof empty) => void
}) {
  const visible = findRecipes(filter)
  return html`
    <div className="pc-browser">
      <div>
        <${RecipeFilters} filter=${filter} count=${visible.length} liveOutputs=${false}
          change=${(patch: Partial<typeof empty>) => update({ ...filter, ...patch })} />
      </div>
      <ul className="pc-list" aria-label="업무별 실습">
        ${visible.map(r => html`
          <li key=${r.id}>
            <a href=${'#' + patchbayCoursePath(r.id)} data-lesson=${r.id} data-solved=${solved.has(r.id)}>
              <b>${r.id}</b>
              <span>${r.title}<small>${r.area} · ${r.reference ? referenceKinds[r.reference.kind] : '설계 예시'}</small></span>
              <span>${solved.has(r.id) ? '완료' : '→'}</span>
            </a>
          </li>
        `)}
        ${!visible.length && html`<li>해당하는 조합이 없습니다. 조건을 줄이거나 초기화하세요.</li>`}
      </ul>
    </div>
  `
}

export function ModulePlan({ selected, select, open }: {
  readonly selected: ReadonlySet<Part>
  readonly select: (next: ReadonlySet<Part>) => void
  readonly open: (part: Part) => void
}) {
  const covered = recipes.filter(r => extensions(r).every(key => selected.has(key)))
  const added = covered.filter(r => extensions(r).length)
  return html`
    <section className="pc-stack" aria-label="모듈 지도">
      <div className="pc-box pc-stack">
        <h3>어떤 기능을 더 만들면 될까요?</h3>
        <p>확장 제안 중 구현했다고 가정할 기능을 선택하세요. 각 업무에 필요한 확장 제안을 모두 고르면 그 업무가 집계에 들어옵니다.</p>
        <p>설계상의 개수입니다. 실제 설치, 외부 연동, 운영 권한, 실행 결과는 따로 확인하세요.</p>
        <div className="pc-actions">
          <button type="button" className="pb-btn" disabled=${!selected.size} onClick=${() => select(new Set())}>선택 초기화</button>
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
                  onChange=${() => {
                    const next = new Set(selected)
                    if (next.has(part)) next.delete(part)
                    else next.add(part)
                    select(next)
                  }} />
                가정
              </label>`}
            </div>`
          })}
        </section>`)}
      </div>
    </section>
  `
}
