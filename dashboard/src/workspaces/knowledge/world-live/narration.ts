import { apiMutate } from '../../../core/transport'
import { asNonEmptyString, asRecord, asSafeInt } from '../../../lib/json-coerce'
import { participants, PLACES_IN_ORDER, trail, type Place, type RecordView, type Scene } from './scene'

export type Mode = 'observe' | 'imagine'
export interface Selection {
  readonly place: Place
  /** A place follows its lead story. An individual stops on that exact record. */
  readonly key: string | null
  /** A comparison pins both endpoints. Do not silently slide it forward. */
  readonly compareTo?: string
}

export function findFocus(scene: Scene, pick: Selection | null) {
  if (!pick) return null
  const rows = scene[pick.place].records
  return (pick.key === null ? rows[0] : rows.find(item => item.key === pick.key)) ?? null
}

/** Only a later revision of this same claim is eligible. The order of log
 * timestamps, matching titles and intervening edge events are irrelevant. */
export function laterChange(scene: Scene, focus: RecordView, target?: string) {
  const claim = focus.memory
  if (!claim) return null
  let latest: RecordView | null = null
  let revision = claim.revision
  for (const row of scene.memory.records) {
    if (target && row.key !== target) continue
    if (row.memory?.factId === claim.factId && row.memory.revision > revision) {
      revision = row.memory.revision
      latest = row
    }
  }
  return latest
}

/** A historical question only sees the chosen change. A comparison needs
 * both pinned records in the current read, even during a manual refresh. */
export function evidence(scene: Scene, pick: Selection | null): RecordView[] {
  if (pick) {
    const focus = findFocus(scene, pick)
    if (!focus) return []
    if (pick.compareTo) {
      const after = laterChange(scene, focus, pick.compareTo)
      return after ? [focus, after] : []
    }
    return [...trail(scene, focus), ...participants(scene, focus).slice(0, 3)]
  }
  const rows = new Map<string, RecordView>()
  for (const place of PLACES_IN_ORDER) {
    const district = scene[place]
    const lead = place === 'turn' || place === 'memory' ? 3 : 1
    for (const row of district.records.slice(0, lead)) {
      for (const item of trail(scene, row)) rows.set(item.key, item)
    }
  }
  return Array.from(rows.values())
}

export function description(row: RecordView, comparisonIndex?: number) {
  const when = row.at === null ? null : new Date(row.at).toJSON()
  return [
    comparisonIndex === undefined ? null : comparisonIndex === 0 ? '같은 기억 · 기준 변경' : '같은 기억 · 후속 변경',
    when,
    row.line,
    row.title,
    row.before && `이전 문장 «${row.before}»`,
    row.opposing && `충돌하는 주장 «${row.opposing}»`,
    row.detail,
  ].filter(Boolean).join(' · ')
}

/** A turn can send many token previews. Only a change of cast, a new
 * World entry, or a changed public record warrants another dispatch. */
export function newsKey(scene: Scene) {
  return JSON.stringify([
    scene.turn.records.map(row => row.key).sort(),
    scene.memory.records[0]?.key,
    scene.board.records[0]?.key, scene.board.records[0]?.at,
    scene.task.records[0]?.key, scene.task.records[0]?.line,
    scene.goal.records[0]?.key, scene.goal.records[0]?.line,
    scene.candle.records[0]?.line,
  ])
}

export interface Story {
  readonly text: string
  readonly model: string
  readonly sources: readonly RecordView[]
}

function readStory(raw: unknown, rows: readonly RecordView[], pick: Selection | null): Story {
  const value = asRecord(raw)
  const text = asNonEmptyString(value?.text)
  const model = asNonEmptyString(value?.runtime_id)
  const refs = value?.sources
  if (!text || !model || !Array.isArray(refs) || refs.length === 0
    || new Set(refs).size !== refs.length || (pick && !refs.includes(1))) {
    throw new Error('선택한 기록의 출처를 확인할 수 없습니다.')
  }
  if (pick?.compareTo && !refs.includes(2)) throw new Error('비교할 두 변경을 모두 인용한 해설을 받지 못했습니다.')
  const sources = refs.map(raw => {
    const n = asSafeInt(raw)
    const row = n !== null ? rows[n - 1] : undefined
    if (!row) throw new Error('해설이 이 장면에 없는 기록을 가리킵니다.')
    return row
  })
  return { text, model, sources }
}

export function narrate(rows: readonly RecordView[], pick: Selection | null, theme: string,
  mode: Mode, question: string | null, signal: AbortSignal) {
  return apiMutate<Story>('POST', '/api/v1/dashboard/world-observer', {
    mode, theme, question, focus: pick ? 1 : null,
    ...(pick?.compareTo && { compare_to: 2 }),
    evidence: rows.map((item, i) => ({ kind: item.place, text: description(item, pick?.compareTo ? i : undefined) })),
  }, { signal, decode: raw => readStory(raw, rows, pick) })
}
