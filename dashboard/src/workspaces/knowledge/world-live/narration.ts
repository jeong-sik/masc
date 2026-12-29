import { apiMutate } from '../../../core/transport'
import { asNonEmptyString, asRecord, asSafeInt } from '../../../lib/json-coerce'
import { excerpt, PLACES_IN_ORDER, trail, type Place, type RecordView, type Scene } from './scene'

export type Mode = 'observe' | 'imagine'
export interface Selection {
  readonly place: Place
  /** A place follows its lead story. An individual stops on that exact record. */
  readonly key: string | null
}

export function findFocus(scene: Scene, pick: Selection | null) {
  if (!pick) return null
  const rows = scene[pick.place].records
  return (pick.key === null ? rows[0] : rows.find(item => item.key === pick.key)) ?? null
}

/** A small front page, or the chosen record and its explicit links. Never
 * put present-day activity into the evidence of a historical scene. */
export function evidence(scene: Scene, pick: Selection | null): RecordView[] {
  if (pick) {
    const focus = findFocus(scene, pick)
    if (!focus) return []
    const links = trail(scene, focus)
    if (focus.place === 'task' || focus.place === 'goal') {
      const other = focus.place === 'task' ? scene.turn : scene.task
      links.push(...other.records.filter(row => row.next === focus.key).slice(0, 3))
    }
    return links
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

export function description(row: RecordView) {
  return [
    row.at === null ? null : new Date(row.at).toISOString(),
    row.line,
    row.before && `앞 문장 «${excerpt(row.before)}»`,
    excerpt(row.title),
    row.detail && excerpt(row.detail),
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
  ])
}

export interface Story {
  readonly text: string
  readonly model: string
  readonly sources: readonly RecordView[]
}

function readStory(raw: unknown, rows: readonly RecordView[], focused: boolean): Story {
  const value = asRecord(raw)
  const text = asNonEmptyString(value?.text)
  const model = asNonEmptyString(value?.runtime_id)
  const refs = value?.sources
  if (!text || !model || !Array.isArray(refs) || refs.length === 0
    || new Set(refs).size !== refs.length || (focused && !refs.includes(1))) {
    throw new Error('선택한 기록의 출처를 확인할 수 없습니다.')
  }
  const sources = refs.map(raw => {
    const n = asSafeInt(raw)
    const row = n !== null ? rows[n - 1] : undefined
    if (!row) throw new Error('해설이 이 장면에 없는 기록을 가리킵니다.')
    return row
  })
  return { text, model, sources }
}

export function narrate(rows: readonly RecordView[], focused: boolean, theme: string,
  mode: Mode, question: string | null, signal: AbortSignal) {
  return apiMutate<Story>('POST', '/api/v1/dashboard/world-observer', {
    mode, theme, question, focus: focused ? 1 : null,
    evidence: rows.map(item => ({ kind: item.place, text: description(item) })),
  }, { signal, decode: raw => readStory(raw, rows, focused) })
}
