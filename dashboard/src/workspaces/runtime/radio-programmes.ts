/** The timetable in station.toml, as the Radio operator reads, drafts and saves it. */
import { Schema } from '../../lib/wire-schema'

const name = Schema.NonEmptyString
const revision = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
const hour = Schema.Int.pipe(Schema.between(0, 24))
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
  index: Schema.optional(Schema.Int.pipe(Schema.between(0, 999))),
  format: Schema.Literal('hosted', 'reading'), start_hour: hour, end_hour: hour,
  ...texts, host: Schema.String, panelists: Schema.Array(name),
})
/** What somebody does on the station, as the lists of [participants] have it. */
export const ROLES = ['host', 'panel', 'newsroom'] as const
export type Role = (typeof ROLES)[number]
const roles = { host: Schema.Boolean, panel: Schema.Boolean, newsroom: Schema.Boolean } satisfies Record<Role, unknown>
const timetable = Schema.Struct({
  revision, limits: Schema.Struct(limits),
  people: Schema.Array(Schema.Struct({ name, credit: name, ...roles })),
  channels: Schema.Array(Schema.Struct({
    id: name, name, enabled: Schema.Boolean, default_host: Schema.String, programmes: Schema.Array(programme),
  })),
})

export type Timetable = Schema.Schema.Type<typeof timetable>
export type Programme = Schema.Schema.Type<typeof programme>
export type Channel = Timetable['channels'][number]
/** What the page can change. A programme's format is set in the file. */
export type Values = Omit<Programme, 'format' | 'index'>

/** Keep the programme the operator saw, including its original start and booking number. */
export type Draft =
  | { readonly kind: 'change'; readonly channel: string; readonly saved: Programme; readonly values: Partial<Values> }
  | { readonly kind: 'remove'; readonly channel: string; readonly saved: Programme }
  | { readonly kind: 'add'; readonly channel: string; readonly id: string; readonly values: Values }

/** One programme as it will be, with its draft. */
export type Row = {
  readonly key: string
  readonly saved: Programme | null
  readonly now: Programme
  readonly draft: Draft | null
}

type Value =
  | { readonly key: TextKey | 'host'; readonly text: string }
  | { readonly key: 'start_hour' | 'end_hour'; readonly hour: number }
  | { readonly key: 'panelists'; readonly names: readonly string[] }
export type ProgrammeEdit =
  | { readonly channel: string; readonly start_hour: number; readonly values: readonly Value[] }
  | { readonly channel: string; readonly start_hour: number; readonly remove: true }
  | { readonly channel: string; readonly values: readonly Value[] }

/** A Keeper for the lists of the station. Without a credit listeners see the name or the one already there. */
export type NewPerson = { readonly name: string; readonly roles: readonly Role[]; readonly credit?: string }

export type Problem =
  | { readonly kind: 'untitled' }
  | { readonly kind: 'backwards' }
  | { readonly kind: 'overlap'; readonly title: string }
  | { readonly kind: 'too_long'; readonly key: TextKey; readonly length: number; readonly limit: number }
export type Plan = {
  readonly edits: readonly ProgrammeEdit[]
  readonly problems: readonly { readonly channel: string; readonly row: string; readonly problem: Problem }[]
}

export function parseTimetable(value: unknown): Timetable {
  const parsed = Schema.decodeUnknownResult(timetable, { onExcessProperty: 'error' })(value)
  if (!parsed.ok) throw new Error('편성표 형식을 확인할 수 없습니다. Add-on 버전을 확인해 주세요.')
  return parsed.value
}

export function newProgramme(start: number, end: number): Values {
  return {
    start_hour: start, end_hour: end, title: '', concept: '', aim: '', topic: '', audience: '', sound: '', lens: '',
    direction: '', credit: '', host: '', panelists: [],
  }
}

function same(a: Values[keyof Values], b: Values[keyof Values]) {
  if (typeof a !== 'object' || typeof b !== 'object') return a === b
  return a.length === b.length && a.every((who, at) => who === b[at])
}

function valuesOf(now: Values, before: Values | null): Value[] {
  const changed = (key: keyof Values) => !before || !same(now[key], before[key])
  return [
    ...(['start_hour', 'end_hour'] as const).filter(changed).map(key => ({ key, hour: now[key] })),
    ...([...TEXTS, 'host'] as const).filter(key => changed(key) && (before || now[key])).map(key => ({ key, text: now[key] })),
    ...(changed('panelists') && (before || now.panelists.length) ? [{ key: 'panelists' as const, names: now.panelists }] : []),
  ]
}

function sameProgramme(saved: Programme, fresh: Programme) {
  return saved.index === fresh.index && saved.format === fresh.format && valuesOf(fresh, saved).length === 0
}

/** The programmes of a channel with the drafts in them, by the hour they will start. */
export function rowsOf(channel: Channel, drafts: readonly Draft[]): Row[] {
  const own = drafts.filter(draft => draft.channel === channel.id)
  const rows: Row[] = channel.programmes.map(saved => {
    const draft = own.find(item => item.kind !== 'add' && sameProgramme(item.saved, saved)) ?? null
    const now = draft?.kind === 'change' ? { ...saved, ...draft.values } : saved
    return { key: `${saved.start_hour}`, saved, now, draft }
  })
  for (const draft of own) {
    if (draft.kind === 'add') rows.push({ key: draft.id, saved: null, now: { ...draft.values, format: 'hosted' }, draft })
  }
  return rows.sort((a, b) => a.now.start_hour - b.now.start_hour)
}

/** The hours of the day that no programme of these has. */
export function gapsOf(rows: readonly Row[]): { start: number; end: number }[] {
  const gaps: { start: number; end: number }[] = []
  let free = 0
  for (const { now, draft } of rows) {
    if (draft?.kind === 'remove') continue
    if (now.start_hour > free) gaps.push({ start: free, end: now.start_hour })
    free = Math.max(free, now.end_hour)
  }
  return free < 24 ? [...gaps, { start: free, end: 24 }] : gaps
}

/** Without the drafts that say nothing else than the file, or whose programme it no longer has. */
export function liveDrafts(timetable: Timetable, drafts: readonly Draft[]): Draft[] {
  return drafts.filter(draft => {
    const channel = timetable.channels.find(item => item.id === draft.channel)
    if (!channel) return false
    if (draft.kind === 'add') return !channel.programmes.some(item =>
      item.format === 'hosted' && valuesOf(item, draft.values).length === 0)
    const saved = channel.programmes.find(item => sameProgramme(draft.saved, item))
    return !!saved && (draft.kind === 'remove' || valuesOf({ ...saved, ...draft.values }, saved).length > 0)
  })
}

/** The station counts characters, and a string's length counts UTF-16 units. */
function problemOf(now: Values, rows: readonly Row[], key: string, longest: Timetable['limits']): Problem | null {
  if (!now.title.trim()) return { kind: 'untitled' }
  for (const text of TEXTS) {
    const length = [...now[text]].length
    if (length > longest[text]) return { kind: 'too_long', key: text, length, limit: longest[text] }
  }
  if (now.start_hour >= now.end_hour) return { kind: 'backwards' }
  const other = rows.find(row => row.key !== key && row.draft?.kind !== 'remove'
    && row.now.start_hour < now.end_hour && now.start_hour < row.now.end_hour)
  return other ? { kind: 'overlap', title: other.now.title } : null
}

export function planOf(timetable: Timetable, drafts: readonly Draft[]): Plan {
  const live = liveDrafts(timetable, drafts)
  const edits: ProgrammeEdit[] = []
  const problems: Plan['problems'][number][] = []
  for (const channel of timetable.channels) {
    const rows = rowsOf(channel, live)
    for (const { key, saved, now, draft } of rows) {
      if (!draft) continue
      if (draft.kind === 'remove') {
        edits.push({ channel: channel.id, start_hour: draft.saved.start_hour, remove: true })
        continue
      }
      const problem = problemOf(now, rows, key, timetable.limits)
      if (problem) problems.push({ channel: channel.id, row: key, problem })
      const values = valuesOf(now, saved)
      edits.push(saved ? { channel: channel.id, start_hour: saved.start_hour, values } : { channel: channel.id, values })
    }
  }
  return { edits, problems }
}
