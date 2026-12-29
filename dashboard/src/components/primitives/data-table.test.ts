// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { act, fireEvent, render } from '@testing-library/react'
import { setUiLang } from '../../lib/copy'
import { html } from '../../lib/html'
import { DataTable, type DataTableColumn } from './data-table'

interface Row {
  readonly id: string
  readonly name: string
  readonly value: number | null
}

const COLUMNS: readonly DataTableColumn<Row>[] = [
  { id: 'name', header: 'Name', accessor: (r) => r.name, sortable: true },
  { id: 'value', header: 'Value', accessor: (r) => r.value, numeric: true },
]

describe('DataTable polish & empty state', () => {
  let container: HTMLElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    setUiLang(null)
    delete document.documentElement.dataset.lang
  })

  it('adds ap-scroll-shadow on scroll wrapper and renders EmptyState when data is empty', () => {
    render(
      html`<${DataTable} data=${[]} columns=${COLUMNS} emptyLabel="비어 있음" />`,
      { container },
    )
    expect(container.querySelector('.dtable-scroll')?.classList.contains('ap-scroll-shadow')).toBe(true)
    const empty = container.querySelector('[data-feedback-kind="empty"]')
    expect(empty).not.toBeNull()
    expect(empty?.textContent).toContain('비어 있음')
  })

  it('renders localized absent cell label for null values', () => {
    render(
      html`<${DataTable}
        data=${[{ id: '1', name: 'Alpha', value: null }]}
        columns=${COLUMNS}
        getRowId=${(r: Row) => r.id}
      />`,
      { container },
    )
    expect(container.querySelector('.dtable-absent')?.textContent).toBe('없음')
  })

  it('prevents page scroll on held Space repeat without re-invoking onRowClick', () => {
    const onRowClick = vi.fn()
    const rowData: Row = { id: '1', name: 'Alpha', value: 1 }
    render(
      html`<${DataTable}
        data=${[rowData]}
        columns=${COLUMNS}
        getRowId=${(r: Row) => r.id}
        onRowClick=${onRowClick}
      />`,
      { container },
    )
    const tr = container.querySelector<HTMLTableRowElement>('tbody tr')!
    expect(fireEvent.keyDown(tr, { key: ' ', repeat: true })).toBe(false)
    expect(onRowClick).not.toHaveBeenCalled()

    expect(fireEvent.keyDown(tr, { key: ' ' })).toBe(false)
    expect(onRowClick).toHaveBeenCalledTimes(1)
    expect(onRowClick).toHaveBeenLastCalledWith(rowData)

    expect(fireEvent.keyDown(tr, { key: ' ', altKey: true })).toBe(true)
    expect(onRowClick).toHaveBeenCalledTimes(1)
  })

  it('gives .dtable-scroll a distinct accessible name suffix when caption is provided', () => {
    render(html`<${DataTable} data=${[]} columns=${COLUMNS} caption="기억 정리" />`, { container })
    expect(container.querySelector('.dtable-scroll')?.getAttribute('role')).toBe('group')
    expect(container.querySelector('.dtable-scroll')?.getAttribute('aria-label')).toBe('기억 정리 표')

    render(html`<${DataTable} data=${[]} columns=${COLUMNS} caption="요약 표" />`, { container })
    expect(container.querySelector('.dtable-scroll')?.getAttribute('aria-label')).toBe('요약 표 스크롤')

    render(html`<${DataTable} data=${[]} columns=${COLUMNS} caption="Metrics Table" />`, { container })
    expect(container.querySelector('.dtable-scroll')?.getAttribute('aria-label')).toBe('Metrics Table 스크롤')

    render(html`<${DataTable} data=${[]} columns=${COLUMNS} />`, { container })
    expect(container.querySelector('.dtable-scroll')?.getAttribute('aria-label')).toBe('데이터 표')

    try {
      act(() => setUiLang('en'))
      render(html`<${DataTable} data=${[]} columns=${COLUMNS} caption="Internal Job Runs" />`, { container })
      expect(container.querySelector('.dtable-scroll')?.getAttribute('aria-label')).toBe('Internal Job Runs table')

      render(html`<${DataTable} data=${[]} columns=${COLUMNS} caption="Metrics Table" />`, { container })
      expect(container.querySelector('.dtable-scroll')?.getAttribute('aria-label')).toBe('Metrics Table scroll')

      render(html`<${DataTable} data=${[]} columns=${COLUMNS} />`, { container })
      expect(container.querySelector('.dtable-scroll')?.getAttribute('aria-label')).toBe('Data table')
    } finally {
      act(() => setUiLang('ko'))
    }
  })
})

describe('DataTable order when its columns change', () => {
  let container: HTMLElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  // Data order differs from name order, so an order no header names shows.
  const ROWS: readonly Row[] = [
    { id: 'c', name: 'Charlie', value: 2 },
    { id: 'a', name: 'Alpha', value: 3 },
    { id: 'b', name: 'Bravo', value: 1 },
  ]
  const SORTABLE: readonly DataTableColumn<Row>[] = [
    { id: 'name', header: 'Name', accessor: (r) => r.name, sortable: true },
    { id: 'value', header: 'Value', accessor: (r) => r.value, sortable: true, numeric: true },
  ]
  const draw = (columns: readonly DataTableColumn<Row>[]) => render(
    html`<${DataTable} data=${ROWS} columns=${columns} getRowId=${(r: Row) => r.id} initialSort=${{ id: 'name' }} />`,
    { container },
  )
  const names = () => [...container.querySelectorAll('tbody tr')].map((tr) => tr.querySelector('td')?.textContent?.trim())
  const settle = () => new Promise((resolve) => setTimeout(resolve, 0))

  it('goes back to its opening order when the column it sorts on leaves, and the column coming back does not bring its order back', async () => {
    draw(SORTABLE)
    const valueSort = [...container.querySelectorAll<HTMLButtonElement>('.dtable-sort-btn')]
      .find((button) => button.textContent?.includes('Value'))!
    valueSort.click()
    await settle()
    // A number column sorts highest first on its first press.
    expect(names()).toEqual(['Alpha', 'Charlie', 'Bravo'])

    draw(SORTABLE.filter((column) => column.id !== 'value'))
    await settle()
    expect(names()).toEqual(['Alpha', 'Bravo', 'Charlie'])

    draw(SORTABLE)
    await settle()
    expect(names()).toEqual(['Alpha', 'Bravo', 'Charlie'])
    const marks = [...container.querySelectorAll('th')].map((th) => th.getAttribute('aria-sort'))
    expect(marks).toEqual(['ascending', null])
  })

  it('keeps an order on a column that stays when another column leaves', async () => {
    draw(SORTABLE)
    const nameSort = [...container.querySelectorAll<HTMLButtonElement>('.dtable-sort-btn')]
      .find((button) => button.textContent?.includes('Name'))!
    nameSort.click()
    await settle()
    expect(names()).toEqual(['Charlie', 'Bravo', 'Alpha'])

    draw(SORTABLE.filter((column) => column.id !== 'value'))
    await settle()

    expect(names()).toEqual(['Charlie', 'Bravo', 'Alpha'])
  })

  it('sorts by the value a column reads now when its definition changes over the same rows', async () => {
    const countsBefore = new Map([['a', 0], ['b', 0], ['c', 0]])
    const countsAfter = new Map([['a', 1], ['b', 5], ['c', 3]])
    const columnsReading = (counts: ReadonlyMap<string, number>): readonly DataTableColumn<Row>[] => [
      { id: 'name', header: 'Name', accessor: (r) => r.name, sortable: true },
      { id: 'count', header: 'Count', accessor: (r) => counts.get(r.id) ?? 0, sortable: true, numeric: true },
    ]
    const drawWith = (counts: ReadonlyMap<string, number>) => render(
      html`<${DataTable} data=${ROWS} columns=${columnsReading(counts)} getRowId=${(r: Row) => r.id} initialSort=${{ id: 'name' }} />`,
      { container },
    )
    drawWith(countsBefore)
    ;[...container.querySelectorAll<HTMLButtonElement>('.dtable-sort-btn')]
      .find((button) => button.textContent?.includes('Count'))!
      .click()
    await settle()

    // The counts arrive later: same rows, a column that reads them.
    drawWith(countsAfter)
    await settle()

    expect(names()).toEqual(['Bravo', 'Charlie', 'Alpha'])
  })
})
