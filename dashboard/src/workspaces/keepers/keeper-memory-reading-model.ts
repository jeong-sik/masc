import { memoryDateKey, memoryInstant } from '../knowledge/memory-time'
import type { KeeperGraphEvent } from '../knowledge/memory-graph-model'
import type { RichOrdinaryMemoryFact } from './keeper-memory-graph-api'
import type { PromptCaptureIndexEntry } from './prompt-capture-wire'

export type MemoryReadingOrder = 'recent' | 'search' | 'changes'

export interface MemoryTurnAppearance {
  readonly turn: PromptCaptureIndexEntry
  readonly included: boolean
  readonly searches: number
}

interface MemoryReadingRow {
  readonly id: string
  claim: string | null
  fact: RichOrdinaryMemoryFact | null
  appearances: MemoryTurnAppearance[]
  changes: KeeperGraphEvent[]
  searches: number
}

/** A turn link requires an exact retained capture or delivered-search identity.
 * Journal revisions and timestamps describe change, never turn membership. */
export function memoryReadingRows(
  facts: readonly RichOrdinaryMemoryFact[],
  captures: readonly PromptCaptureIndexEntry[],
  activity: readonly KeeperGraphEvent[],
) {
  const rows = new Map<string, MemoryReadingRow>()
  const byRef = new Map(captures.map(turn => [turn.turn_ref, turn]))
  const get = (id: string): MemoryReadingRow => {
    let row = rows.get(id)
    if (!row) {
      row = { id, claim: null, fact: null, appearances: [], changes: [], searches: 0 }
      rows.set(id, row)
    }
    return row
  }
  for (const fact of facts) {
    const row = get(fact.memory_id)
    row.claim = fact.claim
    row.fact = fact
  }
  for (const event of [...activity].sort((a, b) => b.revision - a.revision || memoryDateKey(b.recordedAt) - memoryDateKey(a.recordedAt))) {
    const changed = event.after.length ? event.after : event.before
    for (const ref of [...event.before, ...event.after]) {
      if (ref.claim) get(ref.memoryId).claim ??= ref.claim
    }
    for (const id of new Set(changed.map(ref => ref.memoryId))) get(id).changes.push(event)
  }
  const searches = new Map<string, Map<string, number>>()
  for (const fact of facts) {
    for (const evidence of fact.searchTurns ?? []) {
      if (!byRef.has(evidence.turn_ref)) continue
      let hits = searches.get(evidence.turn_ref)
      if (!hits) searches.set(evidence.turn_ref, hits = new Map())
      hits.set(fact.memory_id, evidence.count)
    }
  }
  for (const turn of captures) {
    const included = new Set(turn.ordinary_memory_ids ?? [])
    const hits = searches.get(turn.turn_ref)
    for (const id of new Set([...included, ...(hits?.keys() ?? [])])) {
      const row = get(id)
      const count = hits?.get(id) ?? 0
      row.appearances.push({ turn, included: included.has(id), searches: count })
      row.searches += count
    }
  }
  return [...rows.values()]
}

export function orderMemoryRows(
  rows: ReturnType<typeof memoryReadingRows>, order: MemoryReadingOrder, query: string,
) {
  const term = query.trim().toLocaleLowerCase()
  const matching = rows.filter(row => !term || row.claim?.toLocaleLowerCase().includes(term)
    || row.fact?.category.toLocaleLowerCase().includes(term) || row.id.toLowerCase().includes(term))
  // Captures are newest first. Leave their identities and selection order intact.
  const latest = (row: MemoryReadingRow) =>
    row.appearances.find(a => memoryInstant(a.turn.captured_at) !== null)?.turn.captured_at ?? 0
  const recent = (a: MemoryReadingRow, b: MemoryReadingRow) =>
    latest(b) - latest(a)
    || b.searches - a.searches || b.changes.length - a.changes.length || a.id.localeCompare(b.id)
  switch (order) {
    case 'recent': return matching.filter(row => row.appearances.length > 0).sort(recent)
    case 'search': return matching.filter(row => row.searches > 0).sort((a, b) => b.searches - a.searches || recent(a, b))
    case 'changes': return matching.filter(row => row.changes.length > 0)
      .sort((a, b) => b.changes.length - a.changes.length || b.changes[0]!.revision - a.changes[0]!.revision || recent(a, b))
  }
}
