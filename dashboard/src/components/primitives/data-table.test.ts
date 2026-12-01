// @vitest-environment happy-dom
import { describe, it, expect, beforeEach, afterEach } from 'vitest'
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
