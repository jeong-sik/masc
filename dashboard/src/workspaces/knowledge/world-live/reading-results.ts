import { useLayoutEffect, useMemo, useReducer, useRef, useState, type RefObject } from 'react'
import { matchesSearchQuery } from '../../../lib/shortcut-search'
import { choose, type View } from './map'
import type { District, RecordView } from './scene'

const PAGE = 8

/** Remember keys only. Text, visibility and relationship endpoints always
 * come from the new answer, even while the reader defers new arrivals. */
function inOrder(rows: readonly RecordView[], order: readonly string[] | null) {
  if (!order) return rows
  const latest = new Map(rows.map(row => [row.key, row]))
  return order.flatMap(key => latest.get(key) ?? [])
}

function search(rows: readonly RecordView[], term: string, history: boolean) {
  if (!term) return rows
  if (history && /^r\d+$/i.test(term)) return rows.filter(row => row.key === 'memory:' + term.slice(1))
  return rows.filter(row => matchesSearchQuery(term,
    [row.line, row.title, row.before, row.opposing, row.detail].map(text => text?.normalize())))
}

interface Options {
  district: District
  focus: RecordView | null
  history: boolean
  pinned: boolean
  select: View['select']
  searchRef: RefObject<HTMLInputElement | null>
  initial?: { filter: string; count: number }
}

/** Rows, keyboard neighbours and the position in the list share one result. */
export function useReadingResults({ district, focus, history, pinned, select, searchRef, initial }: Options) {
  const { records: rows, state } = district
  const [filter, setFilter] = useState(initial?.filter ?? '')
  const term = filter.trim().normalize()
  const [count, setCount] = useState(initial?.count ?? PAGE)
  const [order, setOrder] = useState<readonly string[] | null>(null)
  const [origin, setOrigin] = useState<string | null>(null)
  const returnFocus = useRef<string | null>(null)
  const [restoration, restore] = useReducer((token: number) => token + 1, 0)
  const list = useRef<HTMLOListElement>(null)

  useLayoutEffect(() => {
    if (!pinned || state !== 'ready') setOrder(null)
    else if (district.onlyAdditions) setOrder(previous => previous ?? rows.map(row => row.key))
  }, [state, pinned, rows, district.onlyAdditions])

  // A map pin or a link can deliberately open a deferred row. Admit just
  // that row, without pulling unrelated arrivals into the list.
  useLayoutEffect(() => {
    if (term || !order || !focus || !pinned || order.includes(focus.key) || !rows.includes(focus)) return
    const admitted = new Set([...order, focus.key])
    setOrder(rows.filter(row => admitted.has(row.key)).map(row => row.key))
  }, [term, order, focus, rows, pinned])

  const visible = useMemo(() => inOrder(rows, pinned && state === 'ready' ? order : null),
    [rows, pinned, state, order])
  const found = useMemo(() => search(visible, term, history), [visible, term, history])
  const additions = useMemo(() => {
    if (visible === rows || !term) return rows.length - visible.length
    return search(rows, term, history).length - found.length
  }, [rows, visible, term, history, found])
  const index = focus ? found.indexOf(focus) : -1
  const source = origin && index < 0 ? found.find(row => row.key === origin) : undefined
  useLayoutEffect(() => {
    if (state !== 'ready') return
    if (returnFocus.current && index >= count) {
      setCount(index + 1)
      return
    }
    const key = returnFocus.current
    if (!key) return
    returnFocus.current = null
    const node = index >= 0 && found[index]?.key === key
      ? list.current?.children[index]?.querySelector('button') : null
    const target = node ?? searchRef.current
    target?.focus({ preventScroll: true })
    target?.scrollIntoView?.({ block: 'nearest', behavior: 'instant' })
  }, [state, found, count, index, searchRef, restoration])

  function filterBy(value: string) {
    setFilter(value)
    setOrigin(null)
    setCount(PAGE)
  }
  function pick(row: RecordView) {
    const position = found.indexOf(row)
    if (position >= count) setCount(position + 1)
    setOrigin(null)
    select(choose(row))
  }
  const related: View['select'] = next => {
    if (next?.place === 'memory' && focus && index >= 0 && !found.some(row => row.key === next.key)) {
      setOrigin(focus.key)
    }
    select(next)
  }
  function back() {
    if (source) {
      returnFocus.current = source.key
      pick(source)
    } else {
      searchRef.current?.focus({ preventScroll: true })
    }
  }
  function focusRow() {
    if (!focus || index < 0) searchRef.current?.focus({ preventScroll: true })
    else {
      returnFocus.current = focus.key
      restore()
    }
  }
  function reveal() {
    // Another read may already be pending. Release only what we can show now.
    setOrder(rows.map(row => row.key))
    searchRef.current?.focus({ preventScroll: true })
  }
  return {
    found, index, source, back, related, pick, filter, filterBy, term, count, setCount, list,
    older: index < 0 ? undefined : found[index + 1],
    newer: index < 1 ? undefined : found[index - 1],
    additions, reveal, focusRow,
    more: () => setCount(count + PAGE),
  }
}

export type ReadingResults = ReturnType<typeof useReadingResults>
