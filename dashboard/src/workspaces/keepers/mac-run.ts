/**
 * Reads the records of the Mac apps add-on as runs: `mac_run` does several
 * steps in an app, and `mac_look` sees one window without a step.
 */

import { formatMs } from '../../lib/format-metrics'
import { asCount, asFiniteNumber, asNonBlankStrings, asNonEmptyString, asRecord, asRecordArray } from '../../lib/json-coerce'
import { addonPicture } from './connector-media'
import type { Row } from './connector-model'
import {
  byIndex, joined, marksOn, planOf, point, quoted, readRecord, readSteps, refusalOf, regionOf,
  type RunStop, type StepNote, type StepPicture, type StepRun, type StepWords,
} from './step-run'

const RUN = 'mac_run'
const LOOK = 'mac_look'

interface Kind extends StepWords {
  /** What the element that it touched is to it. */
  readonly touched?: string
  /** What the step says of itself is what it was for. */
  readonly says?: true
}

const BUTTONS: ReadonlyMap<unknown, string> = new Map([['right', '오른쪽 버튼'], ['middle', '가운데 버튼']])

const field = (name: string) => (step: Row) => asNonEmptyString(step[name])
const text = (name: string) => (step: Row) => quoted(step[name])
const element = (at: Row) => {
  const number = asCount(at.element)
  return number === null ? null : `[${number}]`
}
const place = (at: Row | null) => at && (element(at) ?? point(at))
const times = (value: unknown) => {
  const count = asCount(value) ?? 1
  return count > 1 ? `${count}번` : null
}
const press = (step: Row) => joined(' · ',
  place(step), BUTTONS.get(step.button) ?? null, times(step.count), asNonBlankStrings(step.modifiers).join('+') || null)
const distance = (value: unknown, onward: string, back: string) => {
  const far = asFiniteNumber(value) ?? 0
  return far === 0 ? null : `${far > 0 ? onward : back} ${Math.abs(far)}`
}
const limit = (step: Row) => {
  const wait = asFiniteNumber(step.milliseconds)
  return wait === null ? null : formatMs(wait)
}

const KINDS: ReadonlyMap<string, Kind> = new Map<string, Kind>([
  ['open', { action: '열기', target: (step) => joined(' · ', field('app')(step), field('file')(step)), says: true }],
  ['click', { action: '누르기', target: press, touched: '눌린 요소' }],
  ['drag', {
    action: '끌어다 놓기', touched: '놓은 곳',
    target: (step) => joined(' → ', place(asRecord(step.from)), place(asRecord(step.to))),
  }],
  ['hover', { action: '마우스 올리기', target: place, touched: '마우스 아래' }],
  ['scroll', {
    action: '스크롤', touched: '스크롤한 곳',
    target: (step) => joined(' · ', place(step), distance(step.down, '아래로', '위로'), distance(step.right, '오른쪽으로', '왼쪽으로')),
  }],
  ['fill', { action: '입력', target: (step) => joined(' ← ', element(step), quoted(step.text)), touched: '입력한 곳' }],
  ['keyboard.type', { action: '글자 입력', target: text('text'), says: true }],
  ['keyboard.press', { action: '키 누르기', target: (step) => joined(' · ', field('key')(step), times(step.times)) }],
  ['menu', {
    action: '메뉴 고르기',
    target: (step) => joined(' · ', element(step), asNonBlankStrings(step.path).join(' > ') || null),
  }],
  ['waitForQuiet', { action: '멈출 때까지 기다리기', says: true }],
  ['waitForTimeout', { action: '기다리기', target: limit }],
  ['waitForText', { action: '글자 기다리기', target: text('text'), says: true }],
  ['waitForWindow', { action: '창 기다리기', target: text('title'), says: true }],
  ['screenshot', { action: '화면', target: regionOf }],
])

/** Whether a call was a run, or only its answer can tell. A look at a menu has no picture. */
export function mayBeMacRun(name: string, input: unknown): boolean {
  return name === RUN || (name === LOOK && readRecord(input)?.menu === undefined)
}

function notesOf(row: Row, hasPicture: boolean): readonly StepNote[] {
  const kind = asNonEmptyString(row.kind) ?? ''
  const words = KINDS.get(kind)
  const landedOn = asNonEmptyString(asRecord(row.landed)?.element)
  const said = words?.says ? asNonEmptyString(row.said) : null
  const doubt = asNonEmptyString(row.doubt)
  const notes: (StepNote | null)[] = [
    words?.touched && landedOn ? { tone: 'plain', text: `${words.touched} · ${landedOn}` } : null,
    said === null ? null : { tone: 'plain', text: said },
    // A picture that is the same as the one before is not sent again.
    kind === 'screenshot' && !hasPicture ? { tone: 'plain', text: '앞 화면과 같습니다' } : null,
    doubt === null ? null : { tone: 'warn', text: doubt },
  ]
  return notes.filter((note) => note !== null)
}

interface Taken {
  /** The step that took it, counted from 0. The one of how it ended is of none. */
  readonly index: number | null
  readonly title: string | null
  readonly picture: StepPicture
}

/** Every picture that the answer tells of. Those that it has are its image blocks, in the same order. */
function picturesOf(reply: Row | null, outcome: Row | null, rows: ReadonlyMap<number, Row>): readonly Taken[] {
  const blocks = asRecordArray(reply?.content).filter((block) => block.type === 'image').values()
  return asRecordArray(outcome?.pictures).map((entry): Taken => {
    const reason = asNonEmptyString(entry.missing)
    const attachment = reason === null ? addonPicture(blocks.next().value) : null
    const title = asNonEmptyString(entry.title)
    const app = asNonEmptyString(entry.app)
    return {
      index: asCount(entry.index),
      title: title ?? app,
      picture: attachment
        ? { kind: 'stored', attachment, place: joined(' · ', title, app), marks: marksOn(entry, rows) }
        : { kind: 'missing', reason },
    }
  })
}

/** What a look was asked to see. The answer has the title of the window. */
function askedOf(call: Row | null): string | null {
  const window = asCount(call?.window)
  return asNonEmptyString(call?.app) ?? (window === null ? null : `창 ${window}`)
}

/** The run that a call and its answer record, each as JSON text or as the value it
 *  holds. Null for another tool, and for a look whose answer has no picture. */
export function macRun(name: string, input: unknown, answer: unknown): StepRun | null {
  if (!mayBeMacRun(name, input)) return null
  const isLook = name === LOOK
  const call = readRecord(input)
  const plan = isLook ? null : planOf(call)
  const reply = readRecord(answer)
  const told = asRecord(reply?.structuredContent)
  const outcome = Array.isArray(told?.completed) ? told : null
  const rows = byIndex(outcome?.completed)
  const pictures = picturesOf(reply, outcome, rows)
  const failure = asRecord(outcome?.failure)
  const failedAt = asCount(failure?.index)
  const pictureOf = (index: number | null) => pictures.find((taken) => taken.index === index)?.picture ?? null
  const steps = readSteps({
    plan, rows: outcome && rows, failure, failedAt, words: KINDS,
    kindOf: (row) => asNonEmptyString(row.kind),
    notesOf: (index, row) => notesOf(row, pictureOf(index) !== null),
    pictureOf,
  })
  const stop: RunStop | null = failure
    ? { at: failedAt === null ? 'before' : failedAt + 1, message: asNonEmptyString(failure.message), dialog: null }
    : outcome === null ? refusalOf(reply) : null
  const hasNothingToShow = isLook
    ? reply !== null && stop === null && pictures.length === 0
    : plan === null && outcome === null
  if (hasNothingToShow) return null
  const ended = pictureOf(null)
  return {
    name: isLook ? '맥 앱 보기' : '맥 앱 실행',
    steps,
    answered: outcome !== null || stop !== null,
    stop,
    place: pictures.at(-1)?.title ?? (isLook ? askedOf(call) : null),
    end: ended && { title: isLook ? '화면' : '마지막 화면', detail: null, picture: ended },
  }
}
