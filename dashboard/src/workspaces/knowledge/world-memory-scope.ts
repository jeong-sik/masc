import { html } from 'htm/preact'
import type { ComponentChildren } from 'preact'
import { useState } from 'preact/hooks'
import { KeeperBadge } from '../../components/keeper-badge'
import type { WorldMemoryTopology } from './memory-graph-model'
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
    readonly content: ComponentChildren
    readonly onToggle: () => void
  }
}

const GROUPS = [
  { id: 'categories', label: '카테고리' },
  { id: 'bundles', label: '기억 묶음' },
  { id: 'keepers', label: 'Keeper 연결' },
] as const

export function WorldMemoryScopePanel(props: ScopePanelProps) {
  const [open, setOpen] = useState<ScopeChoice | null>(null)
  const { scope, onChange, projection, keeperComparison, clearKeeperLink } = props
  const options = open === 'categories'
    ? props.categories.map(({ category, count }) => ({ id: category, label: category, count }))
    : open === 'bundles'
      ? props.bundles.map(({ id, label, nodeCount }) => ({ id, label, count: nodeCount }))
      : open === 'keepers'
        ? props.keepers.map(({ id, claimCount }) => ({ id, label: id, count: claimCount }))
        : []
  const hasSelection = projection !== null || scope.pinned.size > 0

  return html`
    <section class="mg-world-scope" aria-label="월드 메모리 탐색 범위">
      <div class="mg-controls-row">
        <div class="mg-cat-chips">
          ${GROUPS.map(({ id, label }) => html`
            <button key=${id} type="button" class="mg-cat-chip"
              data-testid=${`world-scope-${id}`} aria-expanded=${open === id}
              onClick=${() => setOpen(open === id ? null : id)}>
              ${label}${scope[id].size > 0 && html`<span class="mg-seg-count">${scope[id].size}</span>`}
            </button>
          `)}
          ${scope.pinned.size > 0 && html`
            <button type="button" class="mg-cat-chip" data-testid="world-scope-pins"
              aria-pressed=${scope.pinnedOnly}
              onClick=${() => onChange({ ...scope, pinnedOnly: !scope.pinnedOnly })}>
              고정 기억 <span class="mg-seg-count">${scope.pinned.size}</span>
            </button>
          `}
        </div>
        ${clearKeeperLink ? html`
          <a class="mg-zoom-btn" href=${clearKeeperLink}>전체 보기</a>
        ` : hasSelection && html`
          <button type="button" class="mg-zoom-btn" data-testid="world-scope-reset"
            onClick=${() => onChange(emptyWorldMemoryScope)}>선택 초기화</button>
        `}
        ${keeperComparison && html`
          <button type="button" class="mg-cat-chip" aria-expanded=${keeperComparison.content != null}
            onClick=${keeperComparison.onToggle}>두 Keeper 비교</button>
        `}
      </div>
      ${open !== null && html`
        <div class="mg-world-scope-options" data-testid=${`world-scope-${open}-choices`}>
          ${options.length === 0 && html`<p class="mg-subtitle">선택할 항목이 없습니다.</p>`}
          ${options.map(({ id, label, count }) => html`
            <button key=${id} type="button" class="mg-cat-chip" aria-pressed=${scope[open].has(id)}
              onClick=${() => {
                const selection = toggleWorldMemorySelection(scope[open], id)
                onChange({ ...scope, [open]: selection, commonOnly: scope.commonOnly && (open !== 'keepers' || selection.size > 1) })
              }}>
              ${open === 'keepers' ? html`<${KeeperBadge} id=${id} size="sm" />` : label}
              <span class="mg-seg-count">${count}</span>
            </button>
          `)}
        </div>
      `}
      ${scope.keepers.size > 1 && html`
        <div class="mg-controls-row">
          <span class="mg-subtitle">선택한 모든 Keeper의 공동 기여 기억 ${projection?.commonCount ?? 0}건</span>
          <button type="button" class="mg-cat-chip" data-testid="world-scope-common"
            aria-pressed=${scope.commonOnly} onClick=${() => onChange({ ...scope, commonOnly: !scope.commonOnly })}>
            공동 기여만 보기
          </button>
        </div>
      `}
      ${projection && html`
        <p class="mg-subtitle mg-world-scope-count" role="status" data-testid="world-scope-match-count">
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
