// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { render } from 'preact'
import { html } from 'htm/preact'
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
    render(null, container)
    container.remove()
  })

  it('adds ap-scroll-shadow on scroll wrapper and renders EmptyState when data is empty', () => {
    render(
      html`<${DataTable} data=${[]} columns=${COLUMNS} emptyLabel="비어 있음" />`,
      container,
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
      container,
    )
    expect(container.querySelector('.dtable-absent')?.textContent).toBe('없음')
  })
})

describe('DataTable order when its columns change', () => {
  let container: HTMLElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, container)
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
    container,
  )
  const names = () => [...container.querySelectorAll('tbody tr')].map((tr) => tr.querySelector('td')?.textContent?.trim())
  const settle = () => new Promise((resolve) => setTimeout(resolve, 0))

  it('goes back to its opening order when the column it sorts on leaves, and keeps the table', async () => {
    const errors = vi.spyOn(console, 'error')
    draw(SORTABLE)
    const valueSort = [...container.querySelectorAll<HTMLButtonElement>('.dtable-sort-btn')]
      .find((button) => button.textContent?.includes('Value'))!
    valueSort.click()
    await settle()
    // A number column sorts highest first on its first press.
    expect(names()).toEqual(['Alpha', 'Charlie', 'Bravo'])
    const table = container.querySelector('table')

    draw(SORTABLE.filter((column) => column.id !== 'value'))
    await settle()

    expect(names()).toEqual(['Alpha', 'Bravo', 'Charlie'])
    expect(container.querySelector('table')).toBe(table)
    expect(errors).not.toHaveBeenCalled()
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
})
