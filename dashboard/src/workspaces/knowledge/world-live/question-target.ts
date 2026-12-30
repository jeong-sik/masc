import { timeWindow, type TimeWindow } from '../../../core/time-window'
import { evidence, sameRecord, sameSelection, type Mode, type Selection } from './narration'
import type { RecordView, Scene } from './scene'

type Period = Scene['memory']['memoryPeriod']

export interface Draft {
  readonly words: string
  readonly answered?: boolean
  readonly mode?: Mode
  readonly target: {
    readonly pick: Selection
    readonly records: readonly RecordView[]
    readonly range?: TimeWindow | 'current'
    readonly period?: Period
    readonly readGap?: boolean
  } | null
}

export function memoryRange(scene: Scene): TimeWindow | 'current' {
  return scene.memory.memoryScope === 'current' ? 'current' : timeWindow.value
}

/** A collection is exactly the read the author saw, not a moving time window. */
export function bind(scene: Scene, pick: Selection | null, rows: readonly RecordView[]): Draft['target'] {
  if (pick?.collection) return {
    pick, records: rows, range: memoryRange(scene), period: scene.memory.memoryPeriod, readGap: scene.memory.readGap,
  }
  if (!pick || !rows[0]) return null
  return { pick: { ...pick, key: rows[0].key }, records: pick.compareTo ? rows : [rows[0]] }
}

/** Only an explicit collection choice changes the question's scope.
 * Reading a row never narrows the range a question was written about. */
export function draftAfterSelection(scene: Scene, pick: Selection, draft: Draft | null): Draft | null {
  if (!draft) return null
  if (!pick.collection || sameSelection(pick, draft.target?.pick ?? null)) return draft.answered ? null : draft
  const { words, mode } = draft
  return { words, mode, target: words.trim() ? bind(scene, pick, evidence(scene, pick)) : null }
}

function samePeriod(a: Period, b: Period) {
  return a?.bounds.from_unix === b?.bounds.from_unix && a?.bounds.to_unix === b?.bounds.to_unix
    && a?.missing === b?.missing
}

function changed(scene: Scene, target: NonNullable<Draft['target']>, rows: readonly RecordView[]) {
  if (!target.pick.collection) {
    // A current claim's immutable version includes its direct edges and the
    // revision at the other end of each edge. Their rendering order can vary.
    return target.records.some((record, i) => !rows[i] || !sameRecord(record, rows[i]))
  }
  // A result selection carries explicit addresses and never asserts
  // period coverage. An unrelated arrival cannot move that selection.
  if (target.range !== memoryRange(scene) || (!target.pick.matches && !samePeriod(target.period, scene.memory.memoryPeriod))
    || target.readGap !== scene.memory.readGap || target.records.length !== rows.length) return true
  const current = new Map(rows.map(row => [row.key, row]))
  return target.records.some(record => {
    const latest = current.get(record.key)
    return !latest || !sameRecord(record, latest)
  })
}

// Only offer text obtained from the current, authorized read. Keeping a
// draft after a withdrawal never permits displaying its former subject.
export function checkTarget(scene: Scene, target: Draft['target'] | undefined,
  requested: Selection | null, rows: readonly RecordView[]) {
  if (!target) return { moved: false, fresh: [] }
  const edited = changed(scene, target, rows)
  if (!requested) return { moved: edited, fresh: [] }
  const original = target.pick
  const rangeChanged = (requested.collection || original.collection) && !sameSelection(requested, original)
  const elsewhere = requested.place === 'memory' && original.place === 'memory' && (rangeChanged
    || (requested.key !== null && (requested.key !== original.key || requested.compareTo !== original.compareTo)))
  if (elsewhere) return {
    moved: true, fresh: evidence(scene, requested),
    origin: !edited && rows[0] ? {
      pick: original, label: original.collection
        ? original.matches ? `검색 결과 ${original.matches.length}건` : '기억 전체'
        : rows[0].publicRef ?? rows[0].title,
    } : null,
  }
  if (requested.collection || (edited && rows.length)) return { moved: edited, fresh: edited ? rows : [] }
  if (requested.compareTo || (!edited && requested.key !== null)) return { moved: edited, fresh: [] }
  // A post may have been withdrawn, or a newer post may now lead its place.
  return { moved: edited, fresh: evidence(scene, { place: requested.place, key: null }) }
}
