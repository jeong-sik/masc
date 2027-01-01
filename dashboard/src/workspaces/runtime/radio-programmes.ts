/** What station.toml says about each programme, as the Radio operator reads and saves it. */
import { Schema } from '../../lib/wire-schema'

const name = Schema.NonEmptyString
const revision = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
/** The texts of a programme, in the order the page asks for them. */
export const TEXTS = ['title', 'concept', 'aim', 'topic', 'audience', 'sound', 'lens', 'direction', 'credit'] as const
export type TextKey = (typeof TEXTS)[number]

const texts = {
  title: Schema.String, concept: Schema.String, aim: Schema.String, topic: Schema.String, audience: Schema.String,
  sound: Schema.String, lens: Schema.String, direction: Schema.String, credit: Schema.String,
} satisfies Record<TextKey, unknown>
const limits = {
  title: Schema.Int, concept: Schema.Int, aim: Schema.Int, topic: Schema.Int, audience: Schema.Int,
  sound: Schema.Int, lens: Schema.Int, direction: Schema.Int, credit: Schema.Int,
} satisfies Record<TextKey, unknown>
const programme = Schema.Struct({
  start_hour: Schema.Int, end_hour: Schema.Int, format: Schema.Literal('hosted', 'reading'),
  ...texts, host: Schema.String, panelists: Schema.Array(name),
})
const timetable = Schema.Struct({
  revision, limits: Schema.Struct(limits),
  people: Schema.Array(Schema.Struct({ name, credit: name, host: Schema.Boolean, panel: Schema.Boolean })),
  channels: Schema.Array(Schema.Struct({
    id: name, name, default_host: Schema.String, programmes: Schema.Array(programme),
  })),
})

export type Timetable = Schema.Schema.Type<typeof timetable>
export type Programme = Schema.Schema.Type<typeof programme>
export type Channel = Timetable['channels'][number]
/** Only what the operator typed differently. The rest follows the file. */
export type ProgrammeDraft = Partial<Record<TextKey | 'host', string>> & { readonly panelists?: readonly string[] }
export type ProgrammeChange =
  | { readonly key: TextKey | 'host'; readonly text: string }
  | { readonly key: 'panelists'; readonly names: readonly string[] }
export type ProgrammePlan =
  | { readonly kind: 'valid'; readonly changes: readonly ProgrammeChange[] }
  | { readonly kind: 'untitled' }
  | { readonly kind: 'too_long'; readonly key: TextKey; readonly length: number; readonly limit: number }

export function parseTimetable(value: unknown): Timetable {
  const parsed = Schema.decodeUnknownResult(timetable, { onExcessProperty: 'error' })(value)
  if (!parsed.ok) throw new Error('편성표 형식을 확인할 수 없습니다. Add-on 버전을 확인해 주세요.')
  return parsed.value
}

/** The station counts characters, and a string's length counts UTF-16 units. */
export function lengthOf(text: string) {
  return [...text].length
}

export function planOf(saved: Programme, draft: ProgrammeDraft, longest: Timetable['limits']): ProgrammePlan {
  const changes: ProgrammeChange[] = []
  for (const key of TEXTS) {
    const text = draft[key]
    if (text === undefined || text === saved[key]) continue
    if (key === 'title' && !text.trim()) return { kind: 'untitled' }
    if (lengthOf(text) > longest[key]) return { kind: 'too_long', key, length: lengthOf(text), limit: longest[key] }
    changes.push({ key, text })
  }
  if (draft.host !== undefined && draft.host !== saved.host) changes.push({ key: 'host', text: draft.host })
  const names = draft.panelists
  if (names && (names.length !== saved.panelists.length || names.some((who, at) => who !== saved.panelists[at]))) {
    changes.push({ key: 'panelists', names })
  }
  return { kind: 'valid', changes }
}
