import type { ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import { namedOutputs, type Ports } from './ports'
import { events, modules, recipes, referenceKinds, steps, type Recipe, type Signal } from './catalog'

const areas = [...new Set(recipes.map(r => r.area))]
const axes = [...new Set(Object.values(modules).map(([axis]) => axis))]
const parts = Object.entries(modules)
const axisTerms = new Map([
  ['도구', '툴'], ['돈', '비용 예산'], ['하드웨어', '장비'], ['기억', '메모리'],
])
const methods = [
  { label: '모든 판단', accepts: (_r: Recipe) => true },
  { label: '규칙만', accepts: (r: Recipe) => !r.steps.some(([kind]) => kind === 'M' || kind === 'H') },
  { label: '모델 검토 포함', accepts: (r: Recipe) => r.steps.some(([kind]) => kind === 'M') },
  { label: '사람 결정 포함', accepts: (r: Recipe) => r.steps.some(([kind]) => kind === 'H') },
]
const usedSignals = new Set(recipes.flatMap(recipe => recipe.wires.map(([kind]) => kind)))
const index = recipes.map(recipe => ({
  recipe, text: [
    recipe.id, recipe.area, recipe.title, recipe.when, recipe.stop, recipe.proof,
    recipe.reference?.source, recipe.reference?.observed, recipe.reference?.experiment,
    ...recipe.parts.flatMap(key => {
      const [axis, status] = modules[key]
      return [key, axis, status, axisTerms.get(axis) ?? '']
    }),
    ...recipe.steps.map(([kind, text]) => steps[kind] + ' ' + text),
    ...recipe.wires.map(([kind, role]) => events[kind] + ' ' + role),
    ...namedOutputs.filter(out => recipe.wires.some(([kind]) => kind === out.signal))
      .flatMap(out => [out.package, out.outputId]),
  ].join(' ').normalize().toLowerCase(),
}))

export const empty = { signal: null as Signal | null, query: '', area: '', part: '', method: 0, reference: '', offered: false, noExtension: false }
type Input = ChangeEvent<HTMLInputElement>
type Select = ChangeEvent<HTMLSelectElement>

type SourceCounts = ReadonlyMap<Recipe, number>

export function findRecipes(filter: typeof empty, matches?: SourceCounts) {
  const terms = filter.query.trim().normalize().toLowerCase().split(/\s+/)
  return index.filter(({ recipe, text }) =>
    (!filter.area || recipe.area === filter.area)
    && (!filter.signal || recipe.wires.some(([kind]) => kind === filter.signal))
    && (!filter.part || recipe.parts.some(key => filter.part === `axis/${modules[key][0]}` || filter.part === key))
    && methods[filter.method]?.accepts(recipe)
    && (!filter.reference || (recipe.reference?.kind ?? 'none') === filter.reference)
    && (!filter.noExtension || recipe.parts.every(key => modules[key][1] !== '확장 제안'))
    && (!matches || !filter.offered || matches.get(recipe) === recipe.wires.length)
    && terms.every(word => text.includes(word))).map(item => item.recipe)
}

export function RecipeFilters({ filter, change, count, liveOutputs, sources }: {
  readonly filter: typeof empty
  readonly change: (patch: Partial<typeof empty>) => void
  readonly count: number
  readonly liveOutputs: boolean
  readonly sources?: Ports['from']
}) {
  const offered = sources && [...sources.keys()].filter(kind => usedSignals.has(kind)).sort((a, b) => events[a].localeCompare(events[b], 'ko'))
  const extra = [filter.area, filter.part, filter.method, filter.reference].filter(Boolean).length
  const categories = html`
    <div className="pb-recipe-pair">
      <select aria-label="업무 영역" value=${filter.area} onChange=${(e: Select) => change({ area: e.currentTarget.value })}>
        <option value="">모든 업무</option>
        ${areas.map(area => html`<option key=${area} value=${area}>${area}</option>`)}
      </select>
      <select aria-label="모듈 분야와 기능" value=${filter.part} onChange=${(e: Select) => change({ part: e.currentTarget.value })}>
        <option value="">모든 모듈</option>
        <optgroup label="분야별">
          ${axes.map(axis => html`<option key=${axis} value=${`axis/${axis}`}>${axis} 전체</option>`)}
        </optgroup>
        ${axes.map(axis => html`
          <optgroup key=${axis} label=${axis}>
            ${parts.filter(([, [category]]) => category === axis).map(([key, [, status]]) => html`
              <option key=${key} value=${key}>${key} · ${status}</option>
            `)}
          </optgroup>
        `)}
      </select>
    </div>
    <div className="pb-recipe-pair pb-recipe-scope">
      <select aria-label="판단 방식" value=${filter.method} onChange=${(e: Select) => change({ method: e.currentTarget.selectedIndex })}>
        ${methods.map(({ label }, i) => html`<option key=${label} value=${i}>${label}</option>`)}
      </select>
      <select aria-label="참고 자료" value=${filter.reference} onChange=${(e: Select) => change({ reference: e.currentTarget.value })}>
        <option value="">전체 조합</option>
        ${Object.entries(referenceKinds).map(([kind, label]) => html`<option key=${kind} value=${kind}>${label}</option>`)}
        <option value="none">참고 링크 없음</option>
      </select>
    </div>
  `
  return html`
    <div className="pb-recipe-filters">
      <input type="search" aria-label="업무 조합 검색" data-testid="recipe-search" placeholder="번호, 업무, 모듈 검색"
        value=${filter.query} onChange=${(e: Input) => change({ query: e.currentTarget.value })} />
      ${sources && offered && html`<select aria-label="현재 출력으로 조합 찾기" data-testid="recipe-source-filter" value=${filter.signal ?? ''}
        onChange=${(e: Select) => change({ signal: offered.find(key => key === e.currentTarget.value) ?? null })}>
        <option value="">${offered.length ? `현재 출력으로 찾기 · 사건 ${offered.length}종` : '추천 알림에 맞는 출력 없음'}</option>
        ${filter.signal && !sources.has(filter.signal) && html`<option value=${filter.signal} disabled>
          ${events[filter.signal]} · 출력 사라짐</option>`}
        ${offered.map(kind => html`<option key=${kind} value=${kind}>${events[kind]} · 출력 ${sources.get(kind)?.length}개</option>`)}
      </select>`}
      ${sources ? html`
        <details className="pb-setup-further">
          <summary data-testid="recipe-more-filters">업무·모듈·판단·출처${extra ? ` · 조건 ${extra}개` : ''}</summary>
          ${categories}
        </details>
      ` : categories}
      <div className="pb-recipe-availability">
        ${liveOutputs && html`<label className="pb-recipe-check">
          <input type="checkbox" checked=${filter.offered} onChange=${(e: Input) => change({ offered: e.currentTarget.checked })} />
          추천 출력 모두 있음
        </label>`}
        <label className="pb-recipe-check">
          <input type="checkbox" checked=${filter.noExtension} onChange=${(e: Input) => change({ noExtension: e.currentTarget.checked })} />
          확장 제안 없음
        </label>
      </div>
      <div className="pb-recipe-counter">
        <span role="status">${count}개 조합</span>
        <button type="button" className="pb-btn pb-btn--quiet" onClick=${() => change(empty)}>초기화</button>
      </div>
    </div>
  `
}
