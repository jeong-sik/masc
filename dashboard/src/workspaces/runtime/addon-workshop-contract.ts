// These capabilities are advertised by the worker. An installation name never selects a workflow.
import { isRecord } from '../../lib/type-guards'

type Json = Record<string, unknown>
const text = (x: unknown): x is string => typeof x === 'string' && !!x.trim()
const count = (x: unknown): x is number => typeof x === 'number' && Number.isSafeInteger(x) && x > 0
const digest = (x: unknown): x is string => typeof x === 'string' && /^[a-f0-9]{64}$/.test(x)
const unique = (values: readonly string[]) => new Set(values).size === values.length
const strings = (values: unknown): values is string[] => Array.isArray(values) && values.every(text) && unique(values)
const exact = (list: unknown, keys: string[]) => strings(list) && list.length === keys.length && keys.every(k => list.includes(k))
function object(raw: unknown, required: string[], optional: string[] = []): Json | null {
  if (!isRecord(raw) || raw.type !== 'object' || raw.additionalProperties !== false || !isRecord(raw.properties)
    || !exact(raw.required, required) || !exact(Object.keys(raw.properties), [...required, ...optional])) return null
  return raw.properties
}
const fixed = (raw: unknown, value: string) => isRecord(raw) && raw.type === 'string' && raw.const === value
const options = (raw: unknown, values: string[]) => isRecord(raw) && raw.type === 'string' && exact(raw.enum, values)
const bounded = (x: unknown) => isRecord(x) && x.type === 'string' && x.minLength === 1 && count(x.maxLength)

export const briefSchema = 'masc.lane.workshop.brief.v1'
export const followKind = 'workshop_followup_v1'
export const replanKind = 'workshop_replan_v1'
export const replanScope = 'external_review_planning'
export const replanSchema = 'masc.lane.workshop.replan.v1'
export const operations = ['revise', 'resume', 'reopen', 'show_plans', 'stop'] as const
export type Operation = typeof operations[number]
export function offersBrief(raw: unknown) {
  const b = object(raw, ['schema', 'revision', 'mode'], ['reader', 'reference', 'note'])
  const reader = object(b?.reader, [], ['who', 'stuck', 'goal', 'want', 'presentation'])
  return !!b && !!reader && fixed(b.schema, briefSchema) && bounded(b.revision)
    && options(b.mode, ['delegate', 'propose']) && bounded(b.note) && bounded(b.reference)
    && [reader.who, reader.stuck, reader.goal, reader.want].every(bounded)
    && isRecord(reader.presentation) && reader.presentation.type === 'array' && bounded(reader.presentation.items)
}
export function offersControls(raw: unknown, scope: string) {
  const fields = object(raw, ['kind', 'run', 'operation', 'expected_seq', 'confirm'], ['note'])
  return !!fields && fixed(fields.kind, followKind) && options(fields.operation, [...operations])
    && bounded(fields.run) && bounded(fields.note) && isRecord(fields.expected_seq)
    && fields.expected_seq.type === 'integer' && fields.expected_seq.minimum === 1
    && options(fields.confirm, ['decline', 'confirm_action', scope])
}

/** A separate variant keeps older follow-up forms usable and prevents
 * production consent from ever doubling as permission to send feedback. */
export function replanLimit(raw: unknown): number | undefined {
  const f = object(raw, ['kind', 'run', 'expected_seq', 'confirm', 'note'])
  if (!f || !fixed(f.kind, replanKind) || !bounded(f.run) || !isRecord(f.note)
    || !bounded(f.note) || !count(f.note.maxLength) || !isRecord(f.expected_seq)
    || f.expected_seq.type !== 'integer' || f.expected_seq.minimum !== 1
    || !options(f.confirm, ['decline', replanScope])) return
  return f.note.maxLength
}

export interface Brief {
  schema: typeof briefSchema
  revision: string
  mode: 'delegate' | 'propose'
  reader?: { stuck?: string; who?: string; goal?: string; want?: string; presentation?: readonly string[] }
  note?: string
  reference?: string
}
interface Item { id: string; name: string }
interface Goal extends Item { question: string; check: string; example: string }
interface Template extends Item { goal: string; presentation: string[] }
export interface Outlet { port: string; label: string }
function outletList(value: unknown): value is Outlet[] {
  return Array.isArray(value) && value.every(o => isRecord(o) && text(o.port) && !/[.\s]/u.test(o.port) && text(o.label))
    && unique(value.map(o => o.port))
}
export interface Catalog {
  outlets: Outlet[]
  revision: string
  goals: Goal[]
  templates: Template[]
  ways: Item[]
  levels: Record<string, Item[]>
  limits: { who: number; want: number; note: number }
}
function items(x: unknown): x is Item[] {
  return Array.isArray(x) && x.length > 0 && x.every(row => isRecord(row) && text(row.id) && text(row.name)) && unique(x.map(row => row.id))
}
const goalsOf = (raw: unknown): raw is Goal[] => items(raw) && raw.every(row =>
  isRecord(row) && text(row.question) && text(row.check) && text(row.example))
const templatesOf = (raw: unknown): raw is Template[] => items(raw) && raw.every(row =>
  isRecord(row) && text(row.goal) && strings(row.presentation))
export function catalogOf(instance: string, rows: readonly Json[]): Catalog | null {
  const sources = rows.filter(row => row.kind === 'value' && typeof row.lane_id === 'string'
    && row.lane_id.startsWith(instance + '/') && isRecord(row.fields) && isRecord(row.fields.catalog)
    && row.fields.catalog.schema === briefSchema)
  const row = sources[0]
  if (sources.length !== 1 || !row || !isRecord(row.fields) || !isRecord(row.fields.catalog)) return null
  const { revision, goals, templates, ways, levels, limits, outlets } = row.fields.catalog
  if (!digest(revision) || !goalsOf(goals) || !templatesOf(templates) || !items(ways)
    || !isRecord(levels) || !isRecord(limits) || !count(limits.who) || !count(limits.want) || !count(limits.note)) return null
  const byGroup: Record<string, Item[]> = Object.create(null)
  for (const [group, choices] of Object.entries(levels)) {
    if (!text(group) || !items(choices)) return null
    byGroup[group] = choices
  }
  const available = [...ways, ...Object.values(byGroup).flat()].map(item => item.id)
  if (!unique(available) || templates.some(t => !goals.some(g => g.id === t.goal)
      || t.presentation.some(id => !available.includes(id))
      || Object.values(byGroup).some(group => group.filter(item => t.presentation.includes(item.id)).length > 1))) return null
  return { revision, goals, templates, ways, levels: byGroup, outlets: outletList(outlets) ? outlets : [], limits: { who: limits.who, want: limits.want, note: limits.note } }
}

function validReader(reader: unknown): reader is NonNullable<Brief['reader']> {
  return isRecord(reader) && Object.keys(reader).length > 0
    && Object.keys(reader).every(k => ['goal', 'want', 'who', 'stuck', 'presentation'].includes(k))
    && (reader.stuck === undefined || text(reader.stuck)) && (reader.who === undefined || text(reader.who))
    && (reader.goal === undefined || text(reader.goal))
    && (reader.want === undefined || text(reader.want) && text(reader.goal))
    && (reader.presentation === undefined || strings(reader.presentation) && reader.presentation.length > 0)
}

export function readBrief(raw: unknown): Brief | undefined {
  if (!isRecord(raw) || raw.schema !== briefSchema || !digest(raw.revision)
    || Object.keys(raw).some(k => !['schema', 'mode', 'reader', 'revision', 'reference', 'note'].includes(k))
    || raw.mode !== 'delegate' && raw.mode !== 'propose'
    || raw.note !== undefined && !text(raw.note) || raw.reference !== undefined && !text(raw.reference)) return
  const reader = raw.reader
  if (reader !== undefined && !validReader(reader)) return
  const brief: Brief = { schema: briefSchema, revision: raw.revision, mode: raw.mode }
  if (raw.note) brief.note = raw.note
  if (raw.reference) brief.reference = raw.reference
  if (reader) brief.reader = reader
  return brief
}

export function sameBrief(a: Brief | undefined, b: Brief | undefined) {
  // The runner sorts the set of presentations into its own order.
  const key = (v: Brief | undefined) => v?.reader?.presentation
    ? { ...v, reader: { ...v.reader, presentation: [...v.reader.presentation].sort() } } : v
  return sameAction(key(a), key(b))
}

interface Plan { label: string; approach: string; move?: string; reader?: Brief['reader'] }
export interface Plans { recommended: Plan; alternative: Plan; reason: string; choice: 'recommended' | 'alternative' | null; originalMove?: string }
export interface Original { run: string; title: string; attempt: number }
export function readOriginal(value: unknown): Original | undefined {
  if (!isRecord(value) || !text(value.run) || !text(value.title) || !count(value.attempt)) return
  return { run: value.run, title: value.title, attempt: value.attempt }
}
export function readPlans(value: unknown): Plans | undefined {
  const plan = (p: unknown): p is Plan => isRecord(p) && text(p.label) && text(p.approach)
    && (p.move === undefined || text(p.move)) && (p.reader === undefined || validReader(p.reader))
  if (!isRecord(value) || !plan(value.recommended) || !plan(value.alternative) || !text(value.reason)
      || (value.choice !== null && value.choice !== 'recommended' && value.choice !== 'alternative')) return
  const { recommended, alternative, reason, choice } = value
  const originalMove = value.original_move
  if (originalMove === undefined && recommended.move === undefined && alternative.move === undefined)
    return { recommended, alternative, reason, choice }
  if (!text(originalMove) || !text(recommended.move) || !text(alternative.move)) return
  return { recommended, alternative, reason, choice, originalMove }
}

export interface Controls {
  sequence: number
  operations: Operation[]
  canCompare?: boolean
  replanRevision?: string
  noteLimit: number
  inConversation: boolean
}
export function readControls(raw: unknown): Controls | undefined {
  if (!isRecord(raw) || raw.schema !== 'masc.lane.workshop.controls.v1' || !count(raw.sequence)
    || !count(raw.note_limit) || typeof raw.in_conversation !== 'boolean' || !strings(raw.operations)) return
  const allowed: Operation[] = []
  for (const input of raw.operations) {
    const found = operations.find(op => op === input)
    if (!found) return
    allowed.push(found)
  }
  return { sequence: raw.sequence, operations: allowed, noteLimit: raw.note_limit, inConversation: raw.in_conversation }
}
export const journalSchema = 'masc.lane.workshop.journal.v1'
export const journalAt = (raw: unknown) => isRecord(raw) && raw.schema === journalSchema && count(raw.sequence) ? raw.sequence : undefined

// The host may order object keys differently. Unknown fields or a different consent must never resolve this action.
export function sameAction(a: unknown, b: unknown): boolean {
  if (a === b) return true
  if (Array.isArray(a)) return Array.isArray(b) && a.length === b.length && a.every((v, i) => sameAction(v, b[i]))
  if (!isRecord(a) || !isRecord(b)) return false
  const keys = Object.keys(a)
  return keys.length === Object.keys(b).length && keys.every(key => Object.hasOwn(b, key) && sameAction(a[key], b[key]))
}
