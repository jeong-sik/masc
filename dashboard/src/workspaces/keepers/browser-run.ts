/**
 * Reads the record of one BrowserInteract workflow as its steps: what each one
 * did, what its click hit, the picture it took and where the run stopped.
 *
 * Either half of a record can be missing. A call that still runs has no answer
 * yet, and a turn that a Keeper took on its own is recorded without its calls.
 */

import type { AttachmentRef } from '../../api/attachments'
import { redactJsonValue } from '../../components/primitives/structured-payload'
import { formatMs } from '../../lib/format-metrics'
import {
  asCount, asFiniteNumber, asNonBlankStrings, asNonEmptyString, asRecord, asRecordArray, parseJsonOrNull,
} from '../../lib/json-coerce'
import { summarizeCompact } from './chat-blocks'
import { browserAttachment } from './connector-media'
import type { Row } from './connector-model'

/** The name a model calls and the one the server registers. */
const TOOL_NAMES: ReadonlySet<string> = new Set(['BrowserInteract', 'masc_browser_interact'])
const LINE_CHARS = 160

/** `planned`: nothing is recorded of it. `skipped`: the run stopped before it. */
export type StepStanding = 'planned' | 'done' | 'stopped' | 'skipped'

export interface StepNote {
  readonly tone: 'plain' | 'warn'
  readonly text: string
}

/** The place of a click on the picture that the server marks it on. */
export interface PictureClick {
  /** The numbers of the steps that clicked there. */
  readonly steps: readonly number[]
  readonly element: string | null
  readonly xPercent: number
  readonly yPercent: number
}

export type StepPicture =
  | {
      readonly kind: 'stored'
      readonly attachment: AttachmentRef
      readonly title: string | null
      readonly url: string | null
      readonly clicks: readonly PictureClick[]
    }
  | { readonly kind: 'missing'; readonly reason: string | null }

export interface BrowserStep {
  readonly number: number
  readonly action: string
  /** What it was aimed at, as the call wrote it. */
  readonly target: string | null
  readonly standing: StepStanding
  readonly notes: readonly StepNote[]
  readonly picture: StepPicture | null
}

export interface BrowserStop {
  /** The step it stopped at. `before`: it is of no step, as when the call was refused.
   *  `after`: every step ran, and reading the last page failed. */
  readonly at: number | 'before' | 'after'
  readonly message: string | null
  readonly dialog: string | null
}

export interface BrowserRun {
  readonly steps: readonly BrowserStep[]
  /** Whether the answer was read, and not the call alone. */
  readonly answered: boolean
  readonly stop: BrowserStop | null
  /** The page it ended on. A run that stopped does not say. */
  readonly page: { readonly url: string; readonly title: string | null } | null
}

interface Method {
  readonly action: string
  readonly target?: (step: Row) => string | null
  /** The receipt is what the step was for, and one line can say it. */
  readonly answers?: true
}

function joined(separator: string, ...parts: readonly (string | null)[]): string | null {
  const said = parts.filter((part) => part !== null)
  return said.length > 0 ? said.join(separator) : null
}

function digits(value: unknown): string | null {
  const number = asFiniteNumber(value)
  return number === null ? null : String(number)
}

const field = (name: string) => (step: Row) => asNonEmptyString(step[name])
const quoted = (value: unknown) => (typeof value === 'string' ? `"${value}"` : null)
const point = (step: Row) => joined(', ', digits(step.x), digits(step.y))
const waiting = (step: Row) => {
  const limit = asFiniteNumber(step.milliseconds)
  return limit === null ? null : formatMs(limit)
}
const urlPattern = (step: Row) => {
  const pattern = asRecord(step.urlRegex)
  return typeof pattern?.source === 'string' ? `/${pattern.source}/${asNonEmptyString(pattern.flags) ?? ''}` : null
}
const partOfPage = (step: Row) => {
  const region = asRecord(step.region)
  const zoom = digits(step.zoom)
  return joined(' · ',
    region && joined(' · ', point(region), joined('×', digits(region.width), digits(region.height))),
    zoom && `${zoom}배`)
}

const METHODS: ReadonlyMap<string, Method> = new Map<string, Method>([
  ['goto', { action: '열기', target: field('url') }],
  ['reload', { action: '새로고침' }],
  ['click', { action: '누르기', target: field('selector') }],
  ['dblclick', { action: '두 번 누르기', target: field('selector') }],
  ['clickAndWaitForPopup', { action: '눌러서 새 창 열기', target: field('selector') }],
  ['mouse.click', { action: '누르기', target: point }],
  ['mouse.move', { action: '마우스 옮기기', target: point }],
  ['mouse.wheel', { action: '스크롤', target: point }],
  ['hover', { action: '마우스 올리기', target: field('selector') }],
  ['dragAndDrop', {
    action: '끌어다 놓기',
    target: (step) => joined(' → ', asNonEmptyString(step.selector), asNonEmptyString(step.destination)),
  }],
  ['focus', { action: '커서 두기', target: field('selector') }],
  ['fill', {
    action: '입력',
    target: (step) => joined(' ← ', asNonEmptyString(step.selector), quoted(step.text)),
  }],
  ['press', {
    action: '키 누르기',
    target: (step) => joined(' ← ', asNonEmptyString(step.selector), asNonEmptyString(step.key)),
  }],
  ['keyboard.press', { action: '키 누르기', target: field('key') }],
  ['keyboard.type', { action: '글자 입력', target: (step) => quoted(step.text) }],
  ['keyboard.insertText', { action: '글자 입력', target: (step) => quoted(step.text) }],
  ['keyboard.paste', { action: '붙여넣기', target: (step) => quoted(step.text) }],
  ['selectOption', {
    action: '고르기',
    target: (step) => joined(' ← ', asNonEmptyString(step.selector), asNonEmptyString(step.selectionJson)),
  }],
  ['waitForURL', { action: '주소 기다리기', target: (step) => asNonEmptyString(step.url) ?? urlPattern(step) }],
  ['waitForSelector', {
    action: '요소 기다리기',
    target: (step) => joined(' · ', asNonEmptyString(step.selector), asNonEmptyString(step.state)),
  }],
  ['waitForLoadState', { action: '불러오기 기다리기', target: field('state') }],
  ['waitForTimeout', { action: '기다리기', target: waiting }],
  ['waitForQuiet', {
    action: '멈출 때까지 기다리기',
    target: (step) => { const most = waiting(step); return most && `최대 ${most}` },
  }],
  ['waitForFunction', { action: '조건 기다리기', target: field('source'), answers: true }],
  ['evaluate', { action: '스크립트 실행', target: field('source'), answers: true }],
  ['fetch', { action: '요청 보내기', target: field('url') }],
  ['url', { action: '주소 읽기', answers: true }],
  ['title', { action: '제목 읽기', answers: true }],
  ['info', { action: '페이지 정보 읽기' }],
  ['snapshot', { action: '페이지 읽기' }],
  ['events', { action: '이벤트 읽기' }],
  ['screenshot', { action: '화면', target: partOfPage }],
  ['download.cancel', { action: '다운로드 취소', target: field('downloadId') }],
])

function record(value: unknown): Row | null {
  return asRecord(redactJsonValue(typeof value === 'string' ? parseJsonOrNull(value) : value))
}

function byIndex(value: unknown): ReadonlyMap<number, Row> {
  return new Map(asRecordArray(value).flatMap((row) => {
    const index = asCount(row.index)
    return index === null ? [] : [[index, row] as const]
  }))
}

/** The steps a call asked for, when it was a run. */
function planOf(call: Row | null): readonly Row[] | null {
  return call?.action === 'workflow' && Array.isArray(call.steps)
    ? call.steps.map((step): Row => asRecord(step) ?? {})
    : null
}

/** Whether a call was a run, or what it asked for is missing or cut, so that only
 *  its answer tells. */
export function mayBeBrowserRun(name: string, input: unknown): boolean {
  if (!TOOL_NAMES.has(name)) return false
  const call = record(input)
  return call === null || planOf(call) !== null
}

/** One line of a text that may be a page's address or a whole script. */
export function oneLine(value: unknown): string {
  return summarizeCompact(value, LINE_CHARS)
}

/** A finished run is the answer itself. One that stopped is inside the failure
 *  the tool reported, and a refused call's failure has no steps in it. */
function outcomeOf(answer: Row | null): Row | null {
  if (Array.isArray(answer?.completed)) return answer
  const payload = asRecord(asRecord(asRecord(answer?.data)?.answer)?.payload)
  const stopped = asRecord(payload?.data)
  return Array.isArray(stopped?.completed) ? stopped : null
}

function refusalOf(answer: Row | null): BrowserStop | null {
  if (answer?.['masc.tool_disposition'] !== 'failed') return null
  return { at: 'before', message: asNonEmptyString(answer.message), dialog: null }
}

function landingNote(landed: Row | null): StepNote | null {
  if (!landed) return null
  const element = asNonEmptyString(landed.element)
  const note = (tone: StepNote['tone'], text: string, detail = element): StepNote =>
    ({ tone, text: detail === null ? text : `${text} · ${detail}` })
  switch (landed.outcome) {
    case 'clicked': return note('plain', '눌린 요소')
    case 'pressed': return note('warn', '눌렀지만 클릭으로 이어지지 않았습니다')
    case 'unseen': return note('warn', '페이지가 클릭을 받지 않았습니다')
    case 'left': return note('plain', '누르자 페이지 이동이 시작됐습니다')
    default: return note('plain', '눌린 요소를 확인하지 못했습니다', asNonEmptyString(landed.reason))
  }
}

function quietNote(receipt: Row | null): StepNote | null {
  const waited = asFiniteNumber(receipt?.waitedMs)
  if (typeof receipt?.quiet !== 'boolean' || waited === null) return null
  return receipt.quiet
    ? { tone: 'plain', text: `${formatMs(waited)} 만에 멈췄습니다` }
    : { tone: 'warn', text: [`${formatMs(waited)} 동안 멈추지 않았습니다`, ...asNonBlankStrings(receipt.still)].join(' · ') }
}

function popupNote(receipt: Row | null): StepNote | null {
  const opened = asRecordArray(receipt?.popups).length
  return opened > 0 ? { tone: 'plain', text: `새 창 ${opened}개가 열렸습니다` } : null
}

function answerNote(row: Row): StepNote | null {
  const answer = METHODS.get(String(row.method))?.answers ? oneLine(row.receipt) : ''
  return answer === '' ? null : { tone: 'plain', text: answer }
}

function notesOf(row: Row | undefined): readonly StepNote[] {
  if (!row) return []
  const receipt = asRecord(row.receipt)
  return [landingNote(asRecord(row.landed)), quietNote(receipt), popupNote(receipt), answerNote(row)]
    .filter((note) => note !== null)
}

/** Where the clicks that this picture is marked with fell on it. */
function clicksOn(entry: Row, rows: ReadonlyMap<number, Row>): readonly PictureClick[] {
  const region = asRecord(entry.region)
  const left = asFiniteNumber(region?.x)
  const top = asFiniteNumber(region?.y)
  const width = asFiniteNumber(region?.width)
  const height = asFiniteNumber(region?.height)
  if (left === null || top === null || !width || !height || !Array.isArray(entry.clicks)) return []
  // A place clicked again, such as a button to the next page, is one place.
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

function pictureOf(entry: Row | undefined, rows: ReadonlyMap<number, Row>): StepPicture | null {
  if (!entry) return null
  const attachment = browserAttachment(entry)
  if (!attachment) {
    return { kind: 'missing', reason: asNonEmptyString(entry.notStored) ?? asNonEmptyString(entry.unavailable) }
  }
  return {
    kind: 'stored', attachment,
    title: asNonEmptyString(entry.title), url: asNonEmptyString(entry.url),
    clicks: clicksOn(entry, rows),
  }
}

/** The step that a failure is of, counted from 0. Trouble right after a step is
 *  recorded under the number of the next one, which has not begun. */
function failedStep({ index, method }: Row): number | null {
  const number = asCount(index)
  switch (method) {
    case 'initialUrl':
    case 'pageIdentity': return null
    case 'nativeCleanup':
    case 'observation': return number === null || number === 0 ? null : number - 1
    default: return number
  }
}

function stopOf(failure: Row, failedAt: number | null, steps: number): BrowserStop {
  return {
    at: failedAt === null ? 'before' : failedAt < steps ? failedAt + 1 : 'after',
    message: asNonEmptyString(failure.message),
    dialog: asNonEmptyString(asRecord(failure.dialog)?.message),
  }
}

/** The run that a call and its answer record, each as JSON text or as the value it
 *  holds. Null for another tool or another action of this one. */
export function browserRun(name: string, input: unknown, answer: unknown): BrowserRun | null {
  if (!TOOL_NAMES.has(name)) return null
  const call = record(input)
  const plan = planOf(call)
  const reply = record(answer)
  const outcome = outcomeOf(reply)
  if (plan === null && (call !== null || outcome === null)) return null

  const rows = byIndex(outcome?.completed)
  const pictures = byIndex(outcome?.pictures)
  const failure = asRecord(outcome?.failure)
  const failedAt = failure ? failedStep(failure) : null
  const count = plan?.length ?? 1 + Math.max(-1, ...rows.keys(), failedAt ?? -1)
  const standing = (index: number): StepStanding => {
    if (outcome === null) return 'planned'
    if (index === failedAt) return 'stopped'
    return rows.has(index) ? 'done' : 'skipped'
  }

  const steps = Array.from({ length: count }, (_, index): BrowserStep => {
    const asked = plan?.[index]
    const row = rows.get(index)
    const method = asNonEmptyString((asked ?? row ?? (index === failedAt ? failure : null))?.method) ?? ''
    const known = METHODS.get(method)
    const target = (asked && known?.target?.(asked)) ?? null
    return {
      number: index + 1,
      action: known?.action ?? method,
      target: target === null ? null : oneLine(target),
      standing: standing(index),
      notes: notesOf(row),
      picture: pictureOf(pictures.get(index), rows),
    }
  })
  const url = asNonEmptyString(outcome?.url)
  const stop = failure ? stopOf(failure, failedAt, count) : outcome === null ? refusalOf(reply) : null
  return {
    steps,
    answered: outcome !== null || stop !== null,
    stop,
    page: url === null ? null : { url, title: asNonEmptyString(outcome?.title) },
  }
}
