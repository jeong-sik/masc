import { useContext, useLayoutEffect, useMemo, useReducer, useRef, useState, type RefObject } from 'react'
import { choose, type View } from './map'
import type { District, RecordView } from './scene'
import { WorldReviews, type ReviewFilter } from './world-review'

export const READING_PAGE = 8

/** Remember keys only. Text, visibility and relationship endpoints always
 * come from the new answer, even while the reader defers new arrivals. */
function inOrder(rows: readonly RecordView[], order: readonly string[] | null) {
  if (!order) return rows
  const latest = new Map(rows.map(row => [row.key, row]))
  return order.flatMap(key => latest.get(key) ?? [])
}

// Fold whitespace only for this local phrase filter. Keep the input, the
// records, and the IDs selected for a question exactly as received.
function phrase(value: string) {
  return value.normalize().replace(/\p{White_Space}+/gu, ' ').trim()
}

// String_util.Memory_term uses runs of ASCII letters and digits. Check
// the outer ends of the whole phrase, including in mixed Korean text.
// An interior occurrence must not hide a later complete one in the field.
const asciiWord = /[a-z0-9]/

function memoryFilter(term: string, history: boolean) {
  if (!term) return { boundaries: false, apply: (rows: readonly RecordView[]) => rows }
  if (history && /^r\d+$/i.test(term)) {
    const key = 'memory:' + term.slice(1)
    return { boundaries: false, apply: (rows: readonly RecordView[]) => rows.filter(row => row.key === key) }
  }
  const needle = term.toLowerCase()
  const left = asciiWord.test(needle.charAt(0))
  const right = asciiWord.test(needle.charAt(needle.length - 1))
  function matches(field: string | null | undefined) {
    if (!field) return false
    const text = phrase(field).toLowerCase()
    for (let at = text.indexOf(needle); at !== -1; at = text.indexOf(needle, at + 1)) {
      if (left && asciiWord.test(text.charAt(at - 1))) continue
      if (right && asciiWord.test(text.charAt(at + needle.length))) continue
      return true
    }
    return false
  }
  return {
    boundaries: left || right,
    apply: (rows: readonly RecordView[]) =>
      rows.filter(row => [row.line, row.title, row.before, row.opposing, row.detail].some(matches)),
  }
}

export interface ReadingPosition {
  filter: string
  reviewFilter: ReviewFilter
  count: number
}

interface Options {
  district: District
  focus: RecordView | null
  history: boolean
  pinned: boolean
  select: View['select']
  searchRef: RefObject<HTMLInputElement | null>
  initial?: ReadingPosition
}

/** Rows, keyboard neighbours and the position in the list share one result. */
export function useReadingResults({ district, focus, history, pinned, select, searchRef, initial }: Options) {
  const { records: rows, state } = district
  const [filter, setFilter] = useState(initial?.filter ?? '')
  const term = phrase(filter)
  const reviews = useContext(WorldReviews)
  const [choice, setChoice] = useState<ReviewFilter>(initial?.reviewFilter ?? 'ALL')
  const reviewFilter = reviews?.enabled ? choice : 'ALL'
  const [count, setCount] = useState(initial?.count ?? READING_PAGE)
  const [order, setOrder] = useState<readonly string[] | null>(null)
  const [origin, setOrigin] = useState<string | null>(null)
  const returnFocus = useRef<{ key: string; reveal: boolean } | null>(null)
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
  const query = useMemo(() => memoryFilter(term, history), [term, history])
  const matches = useMemo(() => query.apply(visible), [visible, query])
  const { found, additions, unknownMarks } = useMemo(() => {
    const narrow = (items: readonly RecordView[]) => reviewFilter === 'ALL' ? items
      : items.filter(row => reviews?.lookup(row)?.decision === reviewFilter)
    const found = narrow(matches)
    const additions = visible === rows ? 0 : narrow(query.apply(rows)).length - found.length
    const unknownMarks = reviewFilter === 'ALL' ? 0 : matches.filter(row => !reviews?.lookup(row)?.decision).length
    return { found, additions, unknownMarks }
  }, [matches, reviewFilter, reviews, rows, visible, query])
  const index = focus ? found.indexOf(focus) : -1
  const source = origin && index < 0 ? found.find(row => row.key === origin) : undefined
  const outsideReview = !!focus && !source && index < 0 && matches.includes(focus)
  // Keep reading the chosen record when marking it removes it from this
  // filter. Only an explicit step moves to another result.
  const nextMatch = useMemo(() => {
    if (!focus || !outsideReview) return undefined
    const candidates = new Set(found)
    return matches.slice(matches.indexOf(focus) + 1).find(row => candidates.has(row)) ?? found[0]
  }, [outsideReview, found, matches, focus])
  useLayoutEffect(() => {
    if (state !== 'ready') return
    const destination = returnFocus.current
    if (!destination) return
    // Expanding a page moves keyboard focus to the first newly visible
    // result. The selected document and its draft must stay where they are.
    const position = found.findIndex(row => row.key === destination.key)
    if (position >= count) {
      setCount(position + 1)
      return
    }
    returnFocus.current = null
    const node = position >= 0 ? list.current?.children[position]?.querySelector('button') : null
    const target = node ?? searchRef.current
    target?.focus({ preventScroll: true })
    // A refresh can interrupt someone scrolling far past the focused
    // button. Only a deliberate navigation should reveal that button.
    if (destination.reveal) target?.scrollIntoView?.({ block: 'nearest', behavior: 'instant' })
  }, [state, found, count, index, searchRef, restoration])

  function filterBy(value: string) {
    setFilter(value)
    if (phrase(value) === term) return
    setOrigin(null)
    setCount(READING_PAGE)
  }
  function filterReviews(next: ReviewFilter) {
    setChoice(next)
    setOrigin(null)
    setCount(READING_PAGE)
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
      returnFocus.current = { key: source.key, reveal: true }
      pick(source)
    } else {
      searchRef.current?.focus({ preventScroll: true })
    }
  }
  function focusRow({ key = focus?.key, reveal = true } = {}) {
    if (!key || !found.some(row => row.key === key)) searchRef.current?.focus({ preventScroll: true })
    else {
      returnFocus.current = { key, reveal }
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
    boundaries: query.boundaries,
    older: index < 0 ? undefined : found[index + 1],
    newer: index < 1 ? undefined : found[index - 1],
    additions, reveal, focusRow, reviewFilter, filterReviews, reviews, outsideReview, nextMatch, unknownMarks,
    more() {
      const next = found[count]
      returnFocus.current = next ? { key: next.key, reveal: true } : null
      setCount(count + READING_PAGE)
    },
  }
}

export type ReadingResults = ReturnType<typeof useReadingResults>
