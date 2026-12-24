import { html } from '../../lib/html'
import {
  type ReactNode,
  useId,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import { isDismissEscape, isImeComposing } from '../../lib/keyboard'
import { KeeperBadge } from '../../components/keeper-badge'
import type { WorldMemoryTopology } from './memory-graph-model'
import { GraphPageControls } from './memory-graph-relations'
import type { indexWorldMemoryBundles } from './world-memory-bundles'
import type { indexWorldMemoryParticipation } from './world-memory-participation'

type ScopeChoice = 'categories' | 'bundles' | 'keepers'

export interface WorldMemoryScope {
  readonly categories: ReadonlySet<string>
  readonly bundles: ReadonlySet<string>
  readonly keepers: ReadonlySet<string>
  readonly pinned: ReadonlySet<string>
  readonly pinnedOnly: boolean
  readonly commonOnly: boolean
}

export const emptyWorldMemoryScope: WorldMemoryScope = {
  categories: new Set(),
  bundles: new Set(),
  keepers: new Set(),
  pinned: new Set(),
  pinnedOnly: false,
  commonOnly: false,
}

export function toggleWorldMemorySelection(selection: ReadonlySet<string>, id: string): ReadonlySet<string> {
  const next = new Set(selection)
  if (next.has(id)) next.delete(id)
  else next.add(id)
  return next
}

type BundleIndex = ReturnType<typeof indexWorldMemoryBundles>
type ParticipationIndex = ReturnType<typeof indexWorldMemoryParticipation>

function retainSelection(selection: ReadonlySet<string>, available: { has(id: string): boolean }): ReadonlySet<string> {
  const retained = [...selection].filter((id) => available.has(id))
  return retained.length === selection.size ? selection : new Set(retained)
}

export function reconcileWorldMemoryScope(
  scope: WorldMemoryScope,
  categories: readonly { category: string }[],
  bundles: BundleIndex,
  participation: ParticipationIndex,
): WorldMemoryScope {
  const nextCategories = retainSelection(scope.categories, new Set(categories.map(({ category }) => category)))
  const nextBundles = retainSelection(scope.bundles, new Set(bundles.bundles.map(({ id }) => id)))
  const keepers = retainSelection(scope.keepers, new Set(participation.keepers.map(({ id }) => id)))
  const pinned = retainSelection(scope.pinned, bundles.bundleByClaim)
  if (nextCategories === scope.categories && nextBundles === scope.bundles
      && keepers === scope.keepers && pinned === scope.pinned) return scope
  return {
    categories: nextCategories,
    bundles: nextBundles,
    keepers,
    pinned,
    commonOnly: scope.commonOnly && keepers.size > 1,
    pinnedOnly: scope.pinnedOnly && pinned.size > 0,
  }
}

export function hasWorldMemoryFilter(scope: WorldMemoryScope): boolean {
  return scope.categories.size > 0 || scope.bundles.size > 0 || scope.keepers.size > 0 || scope.pinnedOnly
}

export function projectWorldMemoryScope(
  layout: Pick<WorldMemoryTopology, 'nodes'>,
  scope: WorldMemoryScope,
  bundles: BundleIndex,
  participation: ParticipationIndex,
) {
  const keeperIds = [...scope.keepers]
  const commonOnly = scope.commonOnly && keeperIds.length > 1
  if (!hasWorldMemoryFilter(scope)) return null

  const matched = new Set<string>()
  const visibleBundles = new Set<string>()
  let commonCount = 0
  for (const node of layout.nodes) {
    const bundle = bundles.bundleByClaim.get(node.rawId)
    if (!bundle || (scope.bundles.size > 0 && !scope.bundles.has(bundle))) continue
    if (scope.categories.size > 0 && !scope.categories.has(node.category)) continue
    if (scope.pinnedOnly && !scope.pinned.has(node.rawId)) continue
    const keepers = participation.byClaim.get(node.rawId)
    const common = keeperIds.length > 1 && keeperIds.every((keeper) => keepers?.has(keeper))
    if (common) commonCount += 1
    if (keeperIds.length > 0 && !(commonOnly ? common : keeperIds.some((keeper) => keepers?.has(keeper)))) {
      continue
    }
    matched.add(node.rawId)
    visibleBundles.add(bundle)
  }

  // Keep the full connected bundles of the direct matches so intermediary
  // memories can still be followed after a category or Keeper is selected.
  const visible = new Set<string>()
  for (const [claimId, bundleId] of bundles.bundleByClaim) {
    if (visibleBundles.has(bundleId)) visible.add(claimId)
  }
  return { matched, visible, commonCount }
}

interface ScopePanelProps {
  readonly scope: WorldMemoryScope
  readonly onChange: (scope: WorldMemoryScope) => void
  readonly categories: readonly { category: string; count: number }[]
  readonly bundles: BundleIndex['bundles']
  readonly keepers: ParticipationIndex['keepers']
  readonly projection: ReturnType<typeof projectWorldMemoryScope>
  readonly clearKeeperLink?: string
  readonly keeperComparison?: {
    readonly content: ReactNode
    readonly onToggle: () => void
  }
}

const GROUPS = [
  { id: 'categories', label: '카테고리' },
  { id: 'bundles', label: '기억 묶음' },
  { id: 'keepers', label: 'Keeper 연결' },
] as const

interface ScopeOption {
  readonly id: string
  readonly label: string
  readonly count: number
}

const SCOPE_OPTIONS_PER_PAGE = 8

function WorldMemoryScopeOptions({ group, id, label, options, selection, onToggle, onClose, onFocusTrigger }: {
  readonly group: ScopeChoice
  readonly id: string
  readonly label: string
  readonly options: readonly ScopeOption[]
  readonly selection: ReadonlySet<string>
  readonly onToggle: (id: string) => void
  readonly onClose: () => void
  readonly onFocusTrigger: () => void
}) {
  const [query, setQuery] = useState('')
  const [searchFocused, setSearchFocused] = useState(false)
  const [selectedOnly, setSelectedOnly] = useState(false)
  const [page, setPage] = useState(0)
  const selectedToggle = useRef<HTMLButtonElement>(null)
  const searchInput = useRef<HTMLInputElement>(null)
  const term = query.trim().normalize().toLowerCase()
  const selectedFilter = selectedOnly ? selection : null
  const matches = useMemo(() => {
    if (!term && selectedFilter === null) return options
    return options.filter(({ id, label }) => (selectedFilter === null || selectedFilter.has(id))
      && (!term || label.normalize().toLowerCase().includes(term)))
  }, [options, term, selectedFilter])
  const activePage = Math.min(page, Math.max(0, Math.ceil(matches.length / SCOPE_OPTIONS_PER_PAGE) - 1))
  const offset = activePage * SCOPE_OPTIONS_PER_PAGE
  const hasMultiplePages = options.length > SCOPE_OPTIONS_PER_PAGE
  const searchNeeded = hasMultiplePages || query !== ''
  const showSearch = searchNeeded || searchFocused
  const showSelected = selectedOnly || (searchNeeded && selection.size > 0)

  return html`
    <div id=${id} className="mg-world-scope-picker" onKeyDown=${(event: ReactKeyboardEvent) => {
      if (event.key !== 'Escape' || isImeComposing(event) || event.defaultPrevented) return
      event.preventDefault()
      event.stopPropagation()
      onClose()
    }}>
      ${(showSearch || showSelected) && html`
        <div className="mg-world-scope-tools">
          ${showSearch && html`
            <input ref=${searchInput} className="mg-search-input" type="search" aria-label=${`${label} 검색`}
              onFocus=${() => setSearchFocused(true)} onBlur=${() => setSearchFocused(false)}
              placeholder=${`${label} 검색`} value=${query} onInput=${(event: SyntheticEvent) => {
                setQuery((event.currentTarget as HTMLInputElement).value)
                setPage(0)
              }} onKeyDown=${(event: ReactKeyboardEvent<HTMLInputElement>) => {
                if (!isDismissEscape(event)) return
                if (query !== '') {
                  event.preventDefault()
                  event.stopPropagation()
                  setQuery('')
                  setPage(0)
                }
              }} />
          `}
          ${showSelected && html`
            <button ref=${selectedToggle} type="button" className="mg-cat-btn" aria-pressed=${selectedOnly} onClick=${() => {
              if (selectedOnly && (!hasMultiplePages || selection.size === 0)) {
                if (hasMultiplePages) searchInput.current?.focus({ preventScroll: true })
                else onFocusTrigger()
              }
              setSelectedOnly(!selectedOnly)
              setQuery('')
              setPage(0)
            }}>선택한 항목만 <span className="mg-seg-count">${selection.size}</span></button>
          `}
        </div>
      `}
      <div className="mg-world-scope-options" data-testid=${`world-scope-${group}-choices`}>
        ${matches.length === 0 && html`
          <p className="mg-subtitle" role="status">${term ? '검색 결과가 없습니다.'
            : selectedOnly ? '선택한 항목이 없습니다.' : '선택할 항목이 없습니다.'}</p>
        `}
        ${matches.slice(offset, offset + SCOPE_OPTIONS_PER_PAGE).map(({ id, label, count }) => html`
          <button key=${id} type="button" className="mg-cat-btn" aria-pressed=${selection.has(id)}
            onClick=${() => {
              if (selectedOnly) selectedToggle.current?.focus({ preventScroll: true })
              onToggle(id)
            }}>
            ${group === 'keepers' ? html`<${KeeperBadge} id=${id} />` : label}
            <span className="mg-seg-count">${count}</span>
          </button>
        `)}
      </div>
      ${term && matches.length > 0 && matches.length <= SCOPE_OPTIONS_PER_PAGE && html`
        <p className="mg-subtitle mg-world-scope-count" role="status">검색 결과 ${matches.length}건</p>
      `}
      <${GraphPageControls} label=${`${label} 페이지`} count=${matches.length}
        page=${activePage} pageSize=${SCOPE_OPTIONS_PER_PAGE} onPage=${setPage} />
    </div>
  `
}

export function WorldMemoryScopePanel(props: ScopePanelProps) {
  const [open, setOpen] = useState<ScopeChoice | null>(null)
  const optionsId = useId()
  const groupButtons = useRef<Partial<Record<ScopeChoice, HTMLButtonElement | null>>>({})
  const { scope, onChange, projection, keeperComparison, clearKeeperLink } = props
  const currentGroup = GROUPS.find(({ id }) => id === open)
  const options = useMemo(() => {
    switch (open) {
      case 'categories': return props.categories.map(({ category, count }) => ({ id: category, label: category, count }))
      case 'bundles': return props.bundles.map(({ id, label, nodeCount }) => ({ id, label, count: nodeCount }))
      case 'keepers': return props.keepers.map(({ id, claimCount }) => ({ id, label: id, count: claimCount }))
      case null: return []
    }
  }, [open, props.categories, props.bundles, props.keepers])
  const hasSelection = projection !== null || scope.pinned.size > 0
  const focusOpenGroup = () => {
    if (open !== null) groupButtons.current[open]?.focus({ preventScroll: true })
  }

  return html`
    <section className="mg-world-scope" aria-label="월드 메모리 탐색 범위">
      <div className="mg-controls-row">
        <div className="mg-cat-row">
          ${GROUPS.map(({ id, label }) => html`
            <button key=${id} type="button" className="mg-cat-btn"
              data-testid=${`world-scope-${id}`} aria-expanded=${open === id}
              aria-controls=${open === id ? optionsId : undefined}
              ref=${(button: HTMLButtonElement | null) => { groupButtons.current[id] = button }}
              onClick=${() => setOpen(open === id ? null : id)}>
              ${label}${scope[id].size > 0 && html`<span className="mg-seg-count">${scope[id].size}</span>`}
            </button>
          `)}
          ${scope.pinned.size > 0 && html`
            <button type="button" className="mg-cat-btn" data-testid="world-scope-pins"
              aria-pressed=${scope.pinnedOnly}
              onClick=${() => onChange({ ...scope, pinnedOnly: !scope.pinnedOnly })}>
              고정 기억 <span className="mg-seg-count">${scope.pinned.size}</span>
            </button>
          `}
        </div>
        ${clearKeeperLink ? html`
          <a className="mg-zoom-btn" href=${clearKeeperLink}>전체 보기</a>
        ` : hasSelection && html`
          <button type="button" className="mg-zoom-btn" data-testid="world-scope-reset"
            onClick=${() => onChange(emptyWorldMemoryScope)}>선택 초기화</button>
        `}
        ${keeperComparison && html`
          <button type="button" className="mg-cat-btn" aria-expanded=${keeperComparison.content != null}
            onClick=${keeperComparison.onToggle}>두 Keeper 비교</button>
        `}
      </div>
      ${currentGroup && html`
        <${WorldMemoryScopeOptions} key=${currentGroup.id} group=${currentGroup.id} id=${optionsId}
          label=${currentGroup.label} options=${options} selection=${scope[currentGroup.id]}
          onToggle=${(id: string) => {
            const group = currentGroup.id
            const selection = toggleWorldMemorySelection(scope[group], id)
            onChange({ ...scope, [group]: selection, commonOnly: scope.commonOnly && (group !== 'keepers' || selection.size > 1) })
          }}
          onFocusTrigger=${focusOpenGroup}
          onClose=${() => {
            focusOpenGroup()
            setOpen(null)
          }} />
      `}
      ${scope.keepers.size > 1 && html`
        <div className="mg-controls-row">
          <span className="mg-subtitle">선택한 모든 Keeper의 공동 기여 기억 ${projection?.commonCount ?? 0}건</span>
          <button type="button" className="mg-cat-btn" data-testid="world-scope-common"
            aria-pressed=${scope.commonOnly} onClick=${() => onChange({ ...scope, commonOnly: !scope.commonOnly })}>
            공동 기여만 보기
          </button>
        </div>
      `}
      ${projection && html`
        <p className="mg-subtitle mg-world-scope-count" role="status" data-testid="world-scope-match-count">
          ${clearKeeperLink
            ? html`<span data-testid="world-memory-linked-keeper">공개 기여 ${projection.matched.size}건</span>`
            : `직접 일치 ${projection.matched.size}건`}
          ${` · 연결된 기억 ${projection.visible.size - projection.matched.size}건`}
        </p>
      `}
      ${keeperComparison?.content}
    </section>
  `
}
