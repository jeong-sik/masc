import './world-memory-relation-matrix.css'
import { html } from '../../lib/html'
import { useMemo, useState } from 'react'
import type { TimeWindow } from '../../core/time-window'
import type { GraphEdge, GraphNode, WorldMemoryTopology } from './memory-graph-model'

type MatrixTopology = Pick<WorldMemoryTopology, 'nodes' | 'edges'>

interface RelationMatrixProps {
  readonly layout: MatrixTopology
  /** When set, both claims must have a recorded change in the selected period. */
  readonly changedClaimIds: ReadonlySet<string> | null
  readonly window: TimeWindow
  readonly position?: { current: WorldMemoryMatrixPosition | null }
  readonly selectedClaimId: string | null
  readonly onSelectClaim: (claimId: string) => void
}

export interface WorldMemoryMatrixPosition {
  readonly window: TimeWindow
  readonly claimId: string | null
  readonly cellKey?: string
  readonly rowPage?: number
  readonly columnPage?: number
  readonly evidencePage?: number
  readonly relationId?: string
}

interface MatrixRelation {
  readonly edge: GraphEdge
  readonly source: GraphNode
  readonly result: GraphNode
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

function projectMatrix(layout: MatrixTopology, changedClaimIds: ReadonlySet<string> | null) {
  const nodes = new Map(layout.nodes.map((node) => [node.id, node]))
  const categories = new Set<string>()
  const cells = new Map<string, RelationCell>()
  const cellsByClaimId = new Map<string, Set<RelationCell>>()
  let defaultCell: RelationCell | undefined
  let maxCount = 0

  for (const edge of layout.edges) {
    if (edge.kind !== 'refines' && edge.kind !== 'supersedes') continue
    const source = nodes.get(edge.fromId)
    const result = nodes.get(edge.toId)
    if (!source || !result) continue
    if (changedClaimIds && (!changedClaimIds.has(source.rawId) || !changedClaimIds.has(result.rawId))) continue

    categories.add(source.category)
    categories.add(result.category)

    const key = cellKey(source.category, result.category)
    let cell = cells.get(key)
    if (!cell) {
      cell = { key, sourceCategory: source.category, resultCategory: result.category, relations: [] }
      cells.set(key, cell)
    }
    cell.relations.push({ edge, source, result })
    if (cell.relations.length > maxCount) {
      maxCount = cell.relations.length
      defaultCell = cell
    }
    for (const { rawId } of [source, result]) {
      const existing = cellsByClaimId.get(rawId)
      if (existing) existing.add(cell)
      else cellsByClaimId.set(rawId, new Set([cell]))
    }
  }

  return { categories: [...categories].sort((a, b) => a.localeCompare(b)), cells, cellsByClaimId, defaultCell, maxCount }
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
    <div className="wm-matrix-pager" role="group" aria-label=${label}>
      <span aria-live="polite">${label} ${NUMBER.format(page * pageSize + 1)}–${NUMBER.format(end)} / ${NUMBER.format(total)}</span>
      <button type="button" className="wm-matrix-page-control" aria-disabled=${page === 0}
        onClick=${() => { if (page > 0) onChange(page - 1) }}>이전</button>
      <button type="button" className="wm-matrix-page-control" aria-disabled=${end === total}
        onClick=${() => { if (end < total) onChange(page + 1) }}>다음</button>
    </div>
  `
}

function MatrixEvidence({
  cell, selectedClaimId, page, onPage, onSelectClaim,
}: {
  readonly cell: RelationCell
  readonly selectedClaimId: string | null
  readonly page: number
  readonly onPage: (page: number) => void
  readonly onSelectClaim: (claimId: string, relationId: string) => void
}) {
  const start = page * RELATION_PAGE_SIZE

  return html`
    <section className="wm-matrix-evidence" aria-label="관계 근거">
      <h5 className="wm-matrix-evidence-title">
        <span>${categoryName(cell.sourceCategory)} → ${categoryName(cell.resultCategory)}</span>
        <strong>${NUMBER.format(cell.relations.length)}건</strong>
      </h5>
      <ul className="wm-matrix-relations" aria-label="선택한 카테고리 사이의 관계">
        ${cell.relations.slice(start, start + RELATION_PAGE_SIZE).map(({ edge, source, result }) => html`
          <li key=${edge.id}>
            <button className="wm-matrix-claim" type="button" aria-pressed=${source.rawId === selectedClaimId}
              onClick=${() => onSelectClaim(source.rawId, edge.id)} aria-label=${`출처 기억 · ${source.fullClaim}`}>
              ${source.fullClaim}
            </button>
            <span className="wm-matrix-kind">${edge.label} <span aria-hidden="true">→</span></span>
            <button className="wm-matrix-claim" type="button" aria-pressed=${result.rawId === selectedClaimId}
              onClick=${() => onSelectClaim(result.rawId, edge.id)} aria-label=${`결과 기억 · ${result.fullClaim}`}>
              ${result.fullClaim}
            </button>
            ${edge.reason && html`<p className="wm-matrix-reason">${edge.reason}</p>`}
          </li>
        `)}
      </ul>
      <${MatrixPager} label="관계 목록" page=${page} total=${cell.relations.length}
        pageSize=${RELATION_PAGE_SIZE} onChange=${onPage} />
    </section>
  `
}

export function WorldMemoryRelationMatrix({
  layout, changedClaimIds, window, position, selectedClaimId, onSelectClaim,
}: RelationMatrixProps) {
  const matrix = useMemo(() => projectMatrix(layout, changedClaimIds), [layout, changedClaimIds])
  const [draft, setDraft] = useState(() => position?.current ?? null)
  const manual = draft?.window === window && draft.claimId === selectedClaimId ? draft : null
  const remember = (next: WorldMemoryMatrixPosition) => {
    if (position) position.current = next
    setDraft(next)
  }
  const relatedCells = selectedClaimId ? matrix.cellsByClaimId.get(selectedClaimId) : undefined
  const manualCell = manual?.cellKey === undefined ? undefined : matrix.cells.get(manual.cellKey)
  const relationId = manual?.relationId
  const recorded = useMemo(() => {
    if (relationId === undefined || !relatedCells) return undefined
    for (const cell of relatedCells) {
      const index = cell.relations.findIndex(({ edge }) => edge.id === relationId)
      if (index >= 0) return { cell, index }
    }
    return undefined
  }, [relatedCells, relationId])
  const chosen = recorded?.cell
    ?? (manualCell && (relationId === undefined || relatedCells?.has(manualCell)) ? manualCell : undefined)
    ?? relatedCells?.values().next().value
    ?? matrix.defaultCell
  const relatedEntry = useMemo(() => {
    if (!chosen || selectedClaimId === null) return -1
    return recorded?.index ?? chosen.relations.findIndex(({ source, result }) =>
      source.rawId === selectedClaimId || result.rawId === selectedClaimId)
  }, [chosen, selectedClaimId, recorded])
  const linkedPage = Math.floor(Math.max(0, relatedEntry) / RELATION_PAGE_SIZE)
  const manualEvidencePage = manual?.cellKey === chosen?.key ? manual?.evidencePage : undefined
  const evidencePage = Math.min(manualEvidencePage ?? linkedPage,
    Math.max(0, Math.ceil((chosen?.relations.length ?? 0) / RELATION_PAGE_SIZE) - 1))
  const pageContaining = (category: string | undefined) => category
    ? Math.floor(matrix.categories.indexOf(category) / AXIS_PAGE_SIZE)
    : 0
  const lastAxisPage = Math.max(0, Math.ceil(matrix.categories.length / AXIS_PAGE_SIZE) - 1)
  const activeRow = Math.min(manual?.rowPage ?? pageContaining(chosen?.sourceCategory), lastAxisPage)
  const activeColumn = Math.min(manual?.columnPage ?? pageContaining(chosen?.resultCategory), lastAxisPage)
  const axes = (page: number) => matrix.categories.slice(page * AXIS_PAGE_SIZE, (page + 1) * AXIS_PAGE_SIZE)
  const columns = axes(activeColumn)

  return html`
    <section className="wm-matrix" aria-label="관계 행렬" data-testid="world-memory-relation-matrix">
      <header className="wm-matrix-heading">
        <h4>카테고리 사이의 관계</h4>
        <p>${changedClaimIds
          ? '조회 기간에 변경 기록이 있는 기억 사이의 현재 관계입니다. 행에서 열 방향으로 읽습니다.'
          : '현재 공개 기억 사이의 관계입니다. 행에서 열 방향으로 읽습니다.'}</p>
      </header>
      ${chosen && selectedClaimId !== null && !relatedCells && html`
        <p className="wm-matrix-context" role="status">${changedClaimIds
          ? '선택한 기억과 연결된 방향 관계가 이 조회 기간에 없습니다.'
          : '선택한 기억과 연결된 공개 방향 관계가 없습니다.'}</p>
      `}
      ${!chosen ? html`<p className="mg-empty" role="status">
        ${changedClaimIds ? '이 기간의 변경 기록에서 표시할 방향 관계가 없습니다.' : '현재 표시할 방향 관계가 없습니다.'}
      </p>` : html`
        <div className="wm-matrix-body">
          <div className="wm-matrix-chart">
            <div className="wm-matrix-scroll" role="region" aria-label="출처와 결과 카테고리 표" tabIndex="0">
              <table aria-label="방향 있는 카테고리 관계 행렬">
                <thead><tr>
                  <th scope="col" className="wm-matrix-axis"><span>결과 →</span><span>출처 ↓</span></th>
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
                          <span className="wm-matrix-zero" aria-hidden="true">–</span><span className="sr-only">0</span>
                        </td>
                      `
                      const count = cell.relations.length
                      const magnitude = Math.sqrt(count / matrix.maxCount)
                      return html`<td key=${key}>
                        <button type="button" className=${`wm-matrix-tally${relatedCells?.has(cell) ? ' contains-memory' : ''}`}
                          aria-pressed=${cell.key === chosen?.key}
                          aria-label=${`${categoryName(sourceCategory)}에서 ${categoryName(resultCategory)}까지 ${NUMBER.format(count)}건`}
                          style=${{ '--wm-matrix-dot-scale': magnitude }}
                          onClick=${() => remember({ ...manual, window, claimId: selectedClaimId, cellKey: cell.key,
                            evidencePage: undefined, relationId: undefined })}>
                          <span className="wm-matrix-dot" aria-hidden="true"></span>
                          <span className="wm-matrix-number">${NUMBER.format(count)}</span>
                        </button>
                      </td>`
                    })}
                  </tr>
                `)}</tbody>
              </table>
            </div>
            <div className="wm-matrix-axes">
              <${MatrixPager} label="출처 카테고리" page=${activeRow} total=${matrix.categories.length}
                pageSize=${AXIS_PAGE_SIZE} onChange=${(rowPage: number) => remember({ ...manual, window, claimId: selectedClaimId, rowPage })} />
              <${MatrixPager} label="결과 카테고리" page=${activeColumn} total=${matrix.categories.length}
                pageSize=${AXIS_PAGE_SIZE} onChange=${(columnPage: number) => remember({ ...manual, window, claimId: selectedClaimId, columnPage })} />
            </div>
            <p className="wm-matrix-key">큰 점일수록 관계가 많습니다. ‘–’는 0건입니다.</p>
          </div>
          <${MatrixEvidence} cell=${chosen} selectedClaimId=${selectedClaimId} page=${evidencePage}
            onPage=${(evidencePage: number) => remember({ ...manual, window, claimId: selectedClaimId, cellKey: chosen.key,
              evidencePage, relationId: undefined })}
            onSelectClaim=${(claimId: string, relationId: string) => {
              remember({ window, claimId, cellKey: chosen.key, relationId })
              onSelectClaim(claimId)
            }} />
        </div>
      `}
      <p className="wm-matrix-conflicts">충돌 기록은 하단의 충돌 검사에서 확인할 수 있습니다.</p>
    </section>
  `
}
