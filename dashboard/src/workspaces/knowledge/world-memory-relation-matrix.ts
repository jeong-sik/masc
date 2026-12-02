import './world-memory-relation-matrix.css'
import { html } from 'htm/preact'
import { useMemo, useState } from 'preact/hooks'
import type { GraphEdgePath, GraphNodeBox, MemoryGraphLayout } from './memory-graph-model'

interface RelationMatrixProps {
  readonly layout: MemoryGraphLayout
  /** When set, both claims must have a recorded change in the selected period. */
  readonly changedClaimIds: ReadonlySet<string> | null
  readonly selectedClaimId: string | null
  readonly onSelectClaim: (claimId: string) => void
}

interface MatrixRelation {
  readonly edge: GraphEdgePath
  readonly source: GraphNodeBox
  readonly result: GraphNodeBox
}

interface RelationCell {
  readonly key: string
  readonly sourceCategory: string
  readonly resultCategory: string
  readonly relations: MatrixRelation[]
}

const AXIS_PAGE_SIZE = 6
const RELATION_PAGE_SIZE = 6
const NUMBER = new Intl.NumberFormat('ko-KR')
const categoryName = (category: string) => category.replaceAll('_', ' ')
const cellKey = (source: string, result: string) => JSON.stringify([source, result])

function projectMatrix(layout: MemoryGraphLayout, changedClaimIds: ReadonlySet<string> | null) {
  const nodes = new Map(layout.nodes.map((node) => [node.id, node]))
  const categories = new Set<string>()
  const cells = new Map<string, RelationCell>()
  const cellsByClaimId = new Map<string, Set<RelationCell>>()
  let maxCount = 0

  for (const edge of layout.edges) {
    if (edge.kind !== 'refines' && edge.kind !== 'supersedes' && edge.kind !== 'synthesizes_from') continue
    const source = nodes.get(edge.fromId)
    const result = nodes.get(edge.toId)
    if (!source || !result) continue

    categories.add(source.category)
    categories.add(result.category)
    if (changedClaimIds && (!changedClaimIds.has(source.rawId) || !changedClaimIds.has(result.rawId))) continue

    const key = cellKey(source.category, result.category)
    let cell = cells.get(key)
    if (!cell) {
      cell = { key, sourceCategory: source.category, resultCategory: result.category, relations: [] }
      cells.set(key, cell)
    }
    cell.relations.push({ edge, source, result })
    maxCount = Math.max(maxCount, cell.relations.length)
    for (const { rawId } of [source, result]) {
      const existing = cellsByClaimId.get(rawId)
      if (existing) existing.add(cell)
      else cellsByClaimId.set(rawId, new Set([cell]))
    }
  }

  return { categories: [...categories].sort((a, b) => a.localeCompare(b)), cells, cellsByClaimId, maxCount }
}

interface PagerProps {
  readonly label: string
  readonly page: number
  readonly total: number
  readonly pageSize: number
  readonly onChange: (page: number) => void
}

function MatrixPager({ label, page, total, pageSize, onChange }: PagerProps) {
  const end = Math.min((page + 1) * pageSize, total)
  if (total <= pageSize) return null
  return html`
    <div class="wm-matrix-pager" role="group" aria-label=${label}>
      <span aria-live="polite">${label} ${NUMBER.format(page * pageSize + 1)}–${NUMBER.format(end)} / ${NUMBER.format(total)}</span>
      <button type="button" class="wm-matrix-page-control" aria-disabled=${page === 0}
        onClick=${() => { if (page > 0) onChange(page - 1) }}>이전</button>
      <button type="button" class="wm-matrix-page-control" aria-disabled=${end === total}
        onClick=${() => { if (end < total) onChange(page + 1) }}>다음</button>
    </div>
  `
}

function MatrixEvidence({
  cell, selectedClaimId, onSelectClaim,
}: {
  readonly cell: RelationCell
  readonly selectedClaimId: string | null
  readonly onSelectClaim: (claimId: string) => void
}) {
  const [page, setPage] = useState(0)
  const activePage = Math.min(page, Math.ceil(cell.relations.length / RELATION_PAGE_SIZE) - 1)
  const start = activePage * RELATION_PAGE_SIZE

  return html`
    <section class="wm-matrix-evidence" aria-label="관계 근거">
      <h5 class="wm-matrix-evidence-title">
        <span>${categoryName(cell.sourceCategory)} → ${categoryName(cell.resultCategory)}</span>
        <strong>${NUMBER.format(cell.relations.length)}건</strong>
      </h5>
      <ul class="wm-matrix-relations" aria-label="선택한 카테고리 사이의 관계">
        ${cell.relations.slice(start, start + RELATION_PAGE_SIZE).map(({ edge, source, result }) => html`
          <li key=${edge.id}>
            <button class="wm-matrix-claim" type="button" aria-pressed=${source.rawId === selectedClaimId}
              onClick=${() => onSelectClaim(source.rawId)} aria-label=${`출처 기억 · ${source.fullClaim}`}>
              ${source.fullClaim}
            </button>
            <span class="wm-matrix-kind">${edge.label} <span aria-hidden="true">→</span></span>
            <button class="wm-matrix-claim" type="button" aria-pressed=${result.rawId === selectedClaimId}
              onClick=${() => onSelectClaim(result.rawId)} aria-label=${`결과 기억 · ${result.fullClaim}`}>
              ${result.fullClaim}
            </button>
            ${edge.reason && html`<p class="wm-matrix-reason">${edge.reason}</p>`}
          </li>
        `)}
      </ul>
      <${MatrixPager} label="관계 목록" page=${activePage} total=${cell.relations.length}
        pageSize=${RELATION_PAGE_SIZE} onChange=${setPage} />
    </section>
  `
}

export function WorldMemoryRelationMatrix({ layout, changedClaimIds, selectedClaimId, onSelectClaim }: RelationMatrixProps) {
  const matrix = useMemo(() => projectMatrix(layout, changedClaimIds), [layout, changedClaimIds])
  const [chosenKey, setChosenKey] = useState<string | null>(null)
  const [rowPage, setRowPage] = useState<number | null>(null)
  const [columnPage, setColumnPage] = useState<number | null>(null)
  const relatedCells = selectedClaimId ? matrix.cellsByClaimId.get(selectedClaimId) : undefined
  const chosen = (chosenKey === null ? undefined : matrix.cells.get(chosenKey)) ?? relatedCells?.values().next().value
  const pageContaining = (category: string | undefined) => category
    ? Math.floor(matrix.categories.indexOf(category) / AXIS_PAGE_SIZE)
    : 0
  const lastAxisPage = Math.max(0, Math.ceil(matrix.categories.length / AXIS_PAGE_SIZE) - 1)
  const activeRow = Math.min(rowPage ?? pageContaining(chosen?.sourceCategory), lastAxisPage)
  const activeColumn = Math.min(columnPage ?? pageContaining(chosen?.resultCategory), lastAxisPage)
  const axes = (page: number) => matrix.categories.slice(page * AXIS_PAGE_SIZE, (page + 1) * AXIS_PAGE_SIZE)
  const columns = axes(activeColumn)

  return html`
    <section class="wm-matrix" aria-label="관계 행렬" data-testid="world-memory-relation-matrix">
      <header class="wm-matrix-heading">
        <h4>카테고리 사이의 관계</h4>
        <p>${changedClaimIds
          ? '조회 기간에 변경 기록이 있는 기억 사이의 현재 관계입니다. 행에서 열 방향으로 읽습니다.'
          : '현재 공개 기억 사이의 관계입니다. 행에서 열 방향으로 읽습니다.'}</p>
      </header>
      ${matrix.maxCount === 0 ? html`<p class="mg-empty" role="status">
        ${changedClaimIds ? '이 기간의 변경 기록에서 표시할 방향 관계가 없습니다.' : '현재 표시할 방향 관계가 없습니다.'}
      </p>` : html`
        <div class="wm-matrix-body">
          <div class="wm-matrix-chart">
            <div class="wm-matrix-scroll" role="region" aria-label="출처와 결과 카테고리 표" tabIndex="0">
              <table aria-label="방향 있는 카테고리 관계 행렬">
                <thead><tr>
                  <th scope="col" class="wm-matrix-axis"><span>결과 →</span><span>출처 ↓</span></th>
                  ${columns.map((category) => html`
                    <th scope="col" key=${category} data-chosen=${category === chosen?.resultCategory}>
                      ${categoryName(category)}
                    </th>
                  `)}
                </tr></thead>
                <tbody>${axes(activeRow).map((sourceCategory) => html`
                  <tr key=${sourceCategory}>
                    <th scope="row" data-chosen=${sourceCategory === chosen?.sourceCategory}>${categoryName(sourceCategory)}</th>
                    ${columns.map((resultCategory) => {
                      const key = cellKey(sourceCategory, resultCategory)
                      const cell = matrix.cells.get(key)
                      if (!cell) return html`
                        <td key=${key}>
                          <span class="wm-matrix-zero" aria-hidden="true">–</span><span class="sr-only">0</span>
                        </td>
                      `
                      const count = cell.relations.length
                      const magnitude = Math.sqrt(count / matrix.maxCount)
                      return html`<td key=${key}>
                        <button type="button" class=${`wm-matrix-tally${relatedCells?.has(cell) ? ' contains-memory' : ''}`}
                          aria-pressed=${cell.key === chosen?.key}
                          aria-label=${`${categoryName(sourceCategory)}에서 ${categoryName(resultCategory)}까지 ${NUMBER.format(count)}건`}
                          style=${{ '--wm-matrix-dot-scale': magnitude }}
                          onClick=${() => setChosenKey(cell.key)}>
                          <span class="wm-matrix-dot" aria-hidden="true"></span>
                          <span class="wm-matrix-number">${NUMBER.format(count)}</span>
                        </button>
                      </td>`
                    })}
                  </tr>
                `)}</tbody>
              </table>
            </div>
            <div class="wm-matrix-axes">
              <${MatrixPager} label="출처 카테고리" page=${activeRow} total=${matrix.categories.length}
                pageSize=${AXIS_PAGE_SIZE} onChange=${setRowPage} />
              <${MatrixPager} label="결과 카테고리" page=${activeColumn} total=${matrix.categories.length}
                pageSize=${AXIS_PAGE_SIZE} onChange=${setColumnPage} />
            </div>
            <p class="wm-matrix-key">큰 점일수록 관계가 많습니다. ‘–’는 0건입니다.</p>
          </div>
          ${chosen
            ? html`<${MatrixEvidence} key=${chosen.key} cell=${chosen} selectedClaimId=${selectedClaimId} onSelectClaim=${onSelectClaim} />`
            : html`<p class="wm-matrix-evidence wm-matrix-instruction">관계가 있는 칸을 선택하면 두 기억과 근거를 확인할 수 있습니다.</p>`}
        </div>
      `}
      <p class="wm-matrix-conflicts">충돌 기록은 하단의 충돌 검사에서 확인할 수 있습니다.</p>
    </section>
  `
}
