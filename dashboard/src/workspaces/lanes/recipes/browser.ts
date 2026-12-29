import { useLayoutEffect, useMemo, useRef, useState, type ChangeEvent, type KeyboardEvent } from 'react'
import { html } from '../../../lib/html'
import { keyboardNavigationIndex } from '../../../lib/keyboard'
import { events, modules, recipes, referenceKinds, steps, type Recipe } from './catalog'
import { Composer, type DraftOptions, type Selections } from './composer'
import { CopyText, Guide, instructions } from './guide'
import { indexPorts, type Inventory } from './ports'
import { panelsOf } from './wiring'
import './recipes.css'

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
  ].join(' ').normalize().toLowerCase(),
}))

const empty = { query: '', area: '', part: '', method: 0, reference: '', offered: false, noExtension: false }
type Input = ChangeEvent<HTMLInputElement>
type Select = ChangeEvent<HTMLSelectElement>

export interface BrowserProps extends DraftOptions {
  readonly inventory: Inventory
  readonly canWrite: boolean
  readonly onClose?: () => void
}

/** Used by the live rack and the self-contained, offline Patchbay example. */
export function RecipeBrowser(props: BrowserProps) {
  const { inventory } = props
  const ports = useMemo(() => indexPorts(inventory), [inventory])
  const matches = useMemo(() => new Map(recipes.map(recipe =>
    [recipe, recipe.wires.filter(([kind]) => ports.from.has(kind)).length])), [ports])
  const panels = useMemo(() => panelsOf(inventory.templates), [inventory.templates])
  const [filter, setFilter] = useState(empty)
  const [picked, pick] = useState<string | null>(null)
  const [detail, showDetail] = useState(false)
  const [editing, edit] = useState<Recipe | null>(null)
  const [selections, remember] = useState<ReadonlyMap<string, Selections>>(() => new Map())
  const results = useRef<HTMLDivElement>(null)
  const detailHeader = useRef<HTMLHeadingElement>(null)
  const focusAfterMove = useRef<'result' | 'detail' | 'editor' | null>(null)
  const editor = useRef<HTMLDivElement>(null)
  const visible = useMemo(() => {
    const terms = filter.query.trim().normalize().toLowerCase().split(/\s+/)
    return index.filter(({ recipe, text }) =>
      (!filter.area || recipe.area === filter.area)
      && (!filter.part || recipe.parts.some(key => filter.part === `axis/${modules[key][0]}` || filter.part === key))
      && methods[filter.method]?.accepts(recipe)
      && (!filter.reference || (recipe.reference?.kind ?? 'none') === filter.reference)
      && (!filter.noExtension || recipe.parts.every(key => modules[key][1] !== '확장 제안'))
      && (!filter.offered || matches.get(recipe) === recipe.wires.length)
      && terms.every(word => text.includes(word))).map(item => item.recipe)
  }, [filter, matches])
  const selected = visible.find(item => item.id === picked) ?? visible[0]

  useLayoutEffect(() => {
    if (focusAfterMove.current === 'result') {
      results.current?.querySelector<HTMLButtonElement>('[aria-current="true"]')?.focus()
    } else if (focusAfterMove.current === 'detail') detailHeader.current?.focus()
    else if (focusAfterMove.current === 'editor') editor.current?.querySelector('button')?.focus()
    focusAfterMove.current = null
  }, [detail, editing, selected])

  const change = (next: Partial<typeof empty>) => {
    setFilter(prev => ({ ...prev, ...next }))
    pick(null)
    showDetail(false)
    if (results.current) results.current.scrollTop = 0
  }
  const choose = (item: Recipe) => {
    focusAfterMove.current = 'detail'
    pick(item.id)
    showDetail(true)
    if (item === selected && detail) detailHeader.current?.focus()
  }
  const navigate = (e: KeyboardEvent<HTMLButtonElement>, idx: number) => {
    const next = keyboardNavigationIndex(e, 'vertical', idx, visible.length)
    if (next === null) return
    e.preventDefault()
    const choice = visible[next]
    if (choice) {
      pick(choice.id)
      results.current?.querySelectorAll('button')[next]?.focus()
    }
  }
  return html`
    <div className="pb-recipes" data-detail=${detail && !!selected}>
      <div className="pb-recipe-head">
        <h2>업무 조합 <span>${recipes.length}</span></h2>
        ${props.onClose && html`<button type="button" className="pb-btn" onClick=${props.onClose}>닫기</button>`}
      </div>
      <div className="pb-recipe-browse" hidden=${!!editing}>
        <div className="pb-recipe-library">
          <div className="pb-recipe-filters">
            <input type="search" aria-label="업무 조합 검색" data-testid="recipe-search" placeholder="번호, 업무, 모듈 검색"
              value=${filter.query} onChange=${(e: Input) => change({ query: e.currentTarget.value })} />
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
            <div className="pb-recipe-availability">
              <label className="pb-recipe-check">
                <input type="checkbox" checked=${filter.offered} onChange=${(e: Input) => change({ offered: e.currentTarget.checked })} />
                추천 출력 모두 있음
              </label>
              <label className="pb-recipe-check">
                <input type="checkbox" checked=${filter.noExtension} onChange=${(e: Input) => change({ noExtension: e.currentTarget.checked })} />
                확장 제안 없음
              </label>
            </div>
            <div className="pb-recipe-counter">
              <span role="status">${visible.length}개 조합</span>
              <button type="button" className="pb-btn pb-btn--quiet" onClick=${() => change(empty)}>초기화</button>
            </div>
          </div>
          <div className="pb-recipe-results" ref=${results} role="group" aria-label="업무 조합 목록">
            ${visible.map((item, i) => html`
              <button key=${item.id} type="button" data-testid=${`recipe-${item.id}`}
                aria-current=${item === selected ? 'true' : undefined} tabIndex=${item === selected ? 0 : -1}
                onKeyDown=${(e: KeyboardEvent<HTMLButtonElement>) => navigate(e, i)} onClick=${() => choose(item)}>
                <span>${item.id}</span>
                <span><b>${item.title}</b><small>${item.area} ·
                  <span className=${matches.get(item) !== item.wires.length ? 'pb-recipe-warn' : ''}>
                    ${`출력 있음 ${matches.get(item)}/${item.wires.length}`}
                  </span>${item.reference && ' · ' + referenceKinds[item.reference.kind]}${selections.has(item.id) && ' · 편집 중'}</small></span>
              </button>
            `)}
            ${!visible.length && html`<p>맞는 조합이 없습니다. 검색어나 필터를 줄여 보세요.</p>`}
          </div>
        </div>
        ${selected && html`
          <div className="pb-recipe-detail" key=${selected.id}>
            <div className="pb-recipe-scroll" tabIndex=${0}>
              <button type="button" className="pb-btn pb-recipe-back"
                onClick=${() => { focusAfterMove.current = 'result'; showDetail(false) }}>‹ 목록으로</button>
              <p className="pb-recipe-category">${selected.id} · ${selected.area}</p>
              <h3 ref=${detailHeader} tabIndex=${-1}>${selected.title}</h3>
              <${Guide} recipe=${selected} ports=${ports} />
            </div>
            <div className="pb-recipe-actions">
              <${CopyText} key=${selected.id} label="업무안 복사" text=${instructions(selected)} />
              ${props.canWrite ? html`
                <button type="button" className="pb-btn pb-btn--primary" data-testid="recipe-configure"
                  onClick=${() => { focusAfterMove.current = 'editor'; edit(selected) }}>
                  ${selections.has(selected.id) ? '이어서 편집 →' : '연결 고르기 →'}
                </button>
              ` : html`<span>연결하려면 쓰기 권한이 필요합니다.</span>`}
            </div>
          </div>
        `}
        ${!selected && html`<div className="pb-recipe-empty">업무 영역이나 판단 방식을 바꿔 보세요.</div>`}
      </div>
      ${editing && html`
        <div ref=${editor} className="pb-recipe-editor">
          <${Composer} ...${props} recipe=${editing} ports=${ports} panels=${panels}
            resume=${selections.get(editing.id)}
            back=${(choices: Selections) => {
              remember(current => new Map(current).set(editing.id, choices))
              focusAfterMove.current = 'detail'
              edit(null)
              showDetail(true)
            }} />
        </div>
      `}
    </div>
  `
}
