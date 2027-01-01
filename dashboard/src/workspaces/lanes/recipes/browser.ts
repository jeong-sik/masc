import { useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent } from 'react'
import { html } from '../../../lib/html'
import { keyboardNavigationIndex } from '../../../lib/keyboard'
import { patchbayCoursePath, patchbayStudyPath } from '../../../routes/paths'
import { recipes, referenceKinds, type Recipe } from './catalog'
import { Composer, type DraftOptions, type Selections } from './composer'
import { RecipeFilters, empty, findRecipes } from './filters'
import { CopyText, Guide, instructions } from './guide'
import { indexPorts, type Inventory } from './ports'
import { resourceNote } from './wizard'
import { SourceNeeds } from './source-needs'
import { panelsOf } from './panels'
import './recipes.css'

export interface BrowserProps extends DraftOptions {
  readonly refresh?: { readonly read: () => void | Promise<void>; readonly busy: boolean; readonly stale: boolean }
  readonly initialId?: string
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
  const panels = useMemo(() => props.isAdmin ? panelsOf(inventory.templates) : [], [inventory.templates, props.isAdmin])
  const [filter, setFilter] = useState(empty)
  const [picked, pick] = useState<string | null>(props.initialId ?? null)
  const [detail, showDetail] = useState(!!props.initialId)
  const [editing, edit] = useState<{ recipe: Recipe; guided: boolean } | null>(null)
  const [selections, remember] = useState<ReadonlyMap<string, Selections>>(() => new Map())
  const results = useRef<HTMLDivElement>(null)
  const detailHeader = useRef<HTMLHeadingElement>(null)
  const focusAfterMove = useRef<'result' | 'detail' | 'editor' | null>(null)
  const editor = useRef<HTMLDivElement>(null)
  const visible = useMemo(() => findRecipes(filter, matches), [filter, matches])
  // A refresh can drop a recipe from “추천 출력 모두 있음” while its editor
  // is open. Keep its detail, and leave a keyboard entry to the filtered list.
  const selected = recipes.find(item => item.id === picked) ?? visible[0]
  const outside = selected && !visible.includes(selected)
  const firstTab = outside ? visible[0] : selected

  useLayoutEffect(() => {
    if (focusAfterMove.current === 'result') {
      const row = results.current?.querySelector<HTMLButtonElement>('button[tabindex="0"]')
      const search = results.current?.parentElement?.querySelector<HTMLInputElement>('input[type="search"]')
      ;(row ?? search)?.focus()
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
  const configure = (recipe: Recipe, guided: boolean) => {
    focusAfterMove.current = 'editor'
    pick(recipe.id)
    edit({ recipe, guided })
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
        <div className="pb-setup-scope">
          <h2>업무 조합 <span>${recipes.length}개</span></h2>
          ${(!editing || !props.canWrite) && html`<b>${props.trial?.kind === 'example' ? '실습 · 예시 명단' : props.canWrite ? '내 작업공간' : '읽기 전용'}</b>`}
        </div>
        ${props.refresh?.stale && html`<span className="pb-recipe-warn" role="alert">갱신 실패 · 이전 목록</span>`}
        ${props.refresh && html`<button type="button" className="pb-btn" data-testid="recipe-refresh" disabled=${props.refresh.busy}
          onClick=${props.refresh.read}>${props.refresh.busy ? '읽는 중…' : '목록 갱신'}</button>`}
        ${props.onClose && html`<button type="button" className="pb-btn" onClick=${props.onClose}>닫기</button>`}
      </div>
      <div className="pb-recipe-browse" hidden=${!!editing}>
        <div className="pb-recipe-library">
          <${RecipeFilters} filter=${filter} change=${change} count=${visible.length} liveOutputs=${true} sources=${ports.from} />
          <div className="pb-recipe-results" ref=${results} role="group" aria-label="업무 조합 목록">
            ${visible.map((item, i) => html`
              <button key=${item.id} type="button" data-testid=${`recipe-${item.id}`}
                aria-current=${item === selected ? 'true' : undefined} tabIndex=${item === firstTab ? 0 : -1}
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
              ${props.trial?.kind !== 'example' && html`
                <a className="pb-btn" href=${'#' + patchbayCoursePath(selected.id)} target="_blank" rel="noopener">이 조합 강좌로 열기 ↗</a>
                <a className="pb-btn" href=${'#' + patchbayStudyPath(selected.id)} target="_blank" rel="noopener">업무 성과 비교 ↗</a>`}
              ${outside && html`<p className="pb-recipe-warn" role="status">
                출력이 바뀌어 이 조합은 필터에서 빠졌습니다. 선택한 조합과 입력은 유지합니다.
              </p>`}
              <p className="pb-setup-facts">${resourceNote(ports)}</p>
              ${props.trial?.kind !== 'example' && html`
                <${SourceNeeds} signals=${selected.wires.map(([signal]) => signal)} ports=${ports} admin=${props.isAdmin} />`}
              <${Guide} recipe=${selected} ports=${ports} />
              <${CopyText} key=${selected.id} label="업무안 복사" text=${instructions(selected)} />
            </div>
            <div className="pb-recipe-actions">
              ${props.canWrite ? html`
                <button type="button" className="pb-btn" data-testid="recipe-configure"
                  onClick=${() => configure(selected, false)}>
                  ${selections.has(selected.id) ? '이어서 편집 →' : '연결 고르기 →'}
                </button>
                <button type="button" className="pb-btn pb-btn--primary" data-testid="recipe-wizard"
                  onClick=${() => configure(selected, true)}>설정 마법사 →</button>
              ` : html`<span>연결하려면 쓰기 권한이 필요합니다.</span>`}
            </div>
          </div>
        `}
        ${!selected && html`<div className="pb-recipe-empty">업무 영역이나 판단 방식을 바꿔 보세요.</div>`}
      </div>
      ${editing && html`
        <div ref=${editor} className="pb-recipe-editor">
          <${Composer} ...${props} recipe=${editing.recipe} guided=${editing.guided} ports=${ports} panels=${panels}
            resume=${selections.get(editing.recipe.id)}
            back=${(choices: Selections) => {
              remember(current => new Map(current).set(editing.recipe.id, choices))
              focusAfterMove.current = 'detail'
              edit(null)
              showDetail(true)
            }} />
        </div>
      `}
    </div>
  `
}
