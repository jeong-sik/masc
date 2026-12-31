/**
 * One tool call that did several steps, read from its record: what each step
 * did, where it touched the screen, the picture it took and where the call
 * stopped. Each tool that works in steps reads its own record into this.
 *
 * Either half of a record can be missing. A call that still runs has no answer
 * yet, and a turn that a Keeper took on its own is recorded without its calls.
 */

import type { AttachmentRef } from '../../api/attachments'
import { redactJsonValue } from '../../components/primitives/structured-payload'
import {
  asCount, asFiniteNumber, asNonEmptyString, asRecord, asRecordArray, parseJsonOrNull,
} from '../../lib/json-coerce'
import { summarizeCompact } from './chat-blocks'
import type { Row } from './connector-model'

const LINE_CHARS = 160
const NOT_KEPT = '화면을 남기지 못했습니다'

/** `planned`: nothing is recorded of it. `skipped`: the run stopped before it. */
export type StepStanding = 'planned' | 'done' | 'stopped' | 'skipped'

export interface StepNote {
  readonly tone: 'plain' | 'warn'
  readonly text: string
}

/** A place that steps touched, on the picture that the server marks it on. */
export interface PictureMark {
  /** The numbers of the steps that touched it. */
  readonly steps: readonly number[]
  readonly element: string | null
  readonly xPercent: number
  readonly yPercent: number
}

export type StepPicture =
  | {
      readonly kind: 'stored'
      readonly attachment: AttachmentRef
      /** The page or the window that it shows. */
      readonly place: string | null
      readonly marks: readonly PictureMark[]
    }
  /** The note says why. */
  | { readonly kind: 'missing'; readonly note: StepNote }

export interface RunStep {
  readonly number: number
  readonly action: string
  /** What it was aimed at, as the call wrote it. */
  readonly target: string | null
  readonly standing: StepStanding
  readonly notes: readonly StepNote[]
  readonly picture: StepPicture | null
}

export interface RunStop {
  /** The step it stopped at. `before`: it is of no step, as when the call was refused.
   *  `after`: every step ran, and reading how it ended failed. */
  readonly at: number | 'before' | 'after'
  readonly message: string | null
  readonly dialog: string | null
}

export interface StepRun {
  /** What it is called on its card. */
  readonly name: string
  readonly steps: readonly RunStep[]
  /** Whether the answer was read, and not the call alone. */
  readonly answered: boolean
  readonly stop: RunStop | null
  /** The page or the window it ended on, when it says. */
  readonly place: string | null
  /** What there is to see of how it ended, beyond its last step. */
  readonly end: { readonly title: string; readonly detail: string | null; readonly picture: StepPicture | null } | null
}

/** How one kind of step reads. */
export interface StepWords {
  readonly action: string
  readonly target?: (step: Row) => string | null
}

export function joined(separator: string, ...parts: readonly (string | null)[]): string | null {
  const said = parts.filter((part) => part !== null)
  return said.length > 0 ? said.join(separator) : null
}

export function digits(value: unknown): string | null {
  const number = asFiniteNumber(value)
  return number === null ? null : String(number)
}

export const quoted = (value: unknown): string | null => (typeof value === 'string' ? `"${value}"` : null)

export const point = (at: Row): string | null => joined(', ', digits(at.x), digits(at.y))

/** A picture that was to be there, and that the server has not. */
export function notKept(why: string | null): StepPicture {
  return { kind: 'missing', note: { tone: 'warn', text: why === null ? NOT_KEPT : `${NOT_KEPT} · ${why}` } }
}

/** The part of a page or a window that a picture was asked of. */
export function regionOf(step: Row): string | null {
  const region = asRecord(step.region)
  return region && joined(' · ', point(region), joined('×', digits(region.width), digits(region.height)))
}

/** One line of a text that may be a page's address or a whole script. */
export function oneLine(value: unknown): string {
  return summarizeCompact(value, LINE_CHARS)
}

/** Half of a call's record, as JSON text or as the value it holds. */
export function readRecord(value: unknown): Row | null {
  return asRecord(redactJsonValue(typeof value === 'string' ? parseJsonOrNull(value) : value))
}

export function byIndex(value: unknown): ReadonlyMap<number, Row> {
  return new Map(asRecordArray(value).flatMap((row) => {
    const index = asCount(row.index)
    return index === null ? [] : [[index, row] as const]
  }))
}

/** The steps that a call asked for. */
export function planOf(call: Row | null): readonly Row[] | null {
  const steps = call?.steps
  return Array.isArray(steps) ? steps.map((step): Row => asRecord(step) ?? {}) : null
}

/** Why a call that ran no step did not. */
export function refusalOf(answer: Row | null): RunStop | null {
  if (answer?.['masc.tool_disposition'] !== 'failed') return null
  return { at: 'before', message: asNonEmptyString(answer.message), dialog: null }
}

/** Where the steps that this picture is marked with touched what it shows. */
export function marksOn(entry: Row, rows: ReadonlyMap<number, Row>): readonly PictureMark[] {
  const region = asRecord(entry.region)
  const left = asFiniteNumber(region?.x)
  const top = asFiniteNumber(region?.y)
  const width = asFiniteNumber(region?.width)
  const height = asFiniteNumber(region?.height)
  if (left === null || top === null || !width || !height || !Array.isArray(entry.clicks)) return []
  // A place touched again, such as a button to the next page, is one place.
  const places = new Map<string, { steps: number[]; element: string | null; xPercent: number; yPercent: number }>()
  for (const value of entry.clicks) {
    const index = asCount(value)
    const landed = index === null ? null : asRecord(rows.get(index)?.landed)
    const x = asFiniteNumber(landed?.x)
    const y = asFiniteNumber(landed?.y)
    if (index === null || x === null || y === null) continue
    const place = places.get(`${x},${y}`)
    if (place) place.steps.push(index + 1)
    else {
      places.set(`${x},${y}`, {
        steps: [index + 1],
        element: asNonEmptyString(landed?.element),
        xPercent: ((x - left) / width) * 100,
        yPercent: ((y - top) / height) * 100,
      })
    }
  }
  return [...places.values()]
}

/** What a tool's record says of its steps, counted from 0. */
export interface StepRecord {
  readonly plan: readonly Row[] | null
  /** The rows of the steps that ended. Null while the answer says nothing of them. */
  readonly rows: ReadonlyMap<number, Row> | null
  readonly failure: Row | null
  readonly failedAt: number | null
  /** What kind of step a row is of. */
  readonly kindOf: (row: Row) => string | null
  readonly words: ReadonlyMap<string, StepWords>
  readonly notesOf: (index: number, row: Row) => readonly StepNote[]
  readonly pictureOf: (index: number) => StepPicture | null
}

export function readSteps(record: StepRecord): readonly RunStep[] {
  const { plan, rows, failure, failedAt } = record
  const count = plan?.length ?? 1 + Math.max(-1, ...(rows?.keys() ?? []), failedAt ?? -1)
  const standing = (index: number): StepStanding => {
    if (rows === null) return 'planned'
    if (index === failedAt) return 'stopped'
    return rows.has(index) ? 'done' : 'skipped'
  }
  return Array.from({ length: count }, (_, index): RunStep => {
    const asked = plan?.[index]
    const row = rows?.get(index)
    const known = asked ?? row ?? (index === failedAt ? failure : null)
    const kind = known && record.kindOf(known)
    const words = kind ? record.words.get(kind) : undefined
    const target = (asked && words?.target?.(asked)) ?? null
    return {
      number: index + 1,
      action: words?.action ?? kind ?? '',
      target: target === null ? null : oneLine(target),
      standing: standing(index),
      notes: row ? record.notesOf(index, row) : [],
      picture: record.pictureOf(index),
    }
  })
}
