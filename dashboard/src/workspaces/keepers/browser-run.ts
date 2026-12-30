/** Reads the record of one BrowserInteract workflow as the steps of a run. */

import { formatMs } from '../../lib/format-metrics'
import { asCount, asFiniteNumber, asNonBlankStrings, asNonEmptyString, asRecord, asRecordArray } from '../../lib/json-coerce'
import { browserAttachment } from './connector-media'
import type { Row } from './connector-model'
import {
  byIndex, digits, joined, marksOn, oneLine, planOf, point, quoted, readRecord, readSteps, refusalOf, regionOf,
  type RunStop, type StepNote, type StepPicture, type StepRun, type StepWords,
} from './step-run'

/** The name a model calls and the one the server registers. */
const TOOL_NAMES: ReadonlySet<string> = new Set(['BrowserInteract', 'masc_browser_interact'])

interface Method extends StepWords {
  /** The receipt is what the step was for, and one line can say it. */
  readonly answers?: true
}

const field = (name: string) => (step: Row) => asNonEmptyString(step[name])
const waiting = (step: Row) => {
  const limit = asFiniteNumber(step.milliseconds)
  return limit === null ? null : formatMs(limit)
}
const urlPattern = (step: Row) => {
  const pattern = asRecord(step.urlRegex)
  return typeof pattern?.source === 'string' ? `/${pattern.source}/${asNonEmptyString(pattern.flags) ?? ''}` : null
}
const partOfPage = (step: Row) => {
  const zoom = digits(step.zoom)
  return joined(' · ', regionOf(step), zoom && `${zoom}배`)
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

/** The steps a call asked for, when it was a run. */
function workflowOf(call: Row | null): readonly Row[] | null {
  return call?.action === 'workflow' ? planOf(call) : null
}

/** Whether a call was a run, or what it asked for is missing or cut, so that only
 *  its answer tells. */
export function mayBeBrowserRun(name: string, input: unknown): boolean {
  if (!TOOL_NAMES.has(name)) return false
  const call = readRecord(input)
  return call === null || workflowOf(call) !== null
}

function pageName(url: string): string {
  return oneLine(url.replace(/^https?:\/\//, ''))
}

/** A finished run is the answer itself. One that stopped is inside the failure
 *  the tool reported, and a refused call's failure has no steps in it. */
function outcomeOf(answer: Row | null): Row | null {
  if (Array.isArray(answer?.completed)) return answer
  const payload = asRecord(asRecord(asRecord(answer?.data)?.answer)?.payload)
  const stopped = asRecord(payload?.data)
  return Array.isArray(stopped?.completed) ? stopped : null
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

function notesOf(row: Row): readonly StepNote[] {
  const receipt = asRecord(row.receipt)
  return [landingNote(asRecord(row.landed)), quietNote(receipt), popupNote(receipt), answerNote(row)]
    .filter((note) => note !== null)
}

function pictureOf(entry: Row | undefined, rows: ReadonlyMap<number, Row>): StepPicture | null {
  if (!entry) return null
  const attachment = browserAttachment(entry)
  if (!attachment) {
    return { kind: 'missing', reason: asNonEmptyString(entry.notStored) ?? asNonEmptyString(entry.unavailable) }
  }
  const url = asNonEmptyString(entry.url)
  return {
    kind: 'stored', attachment,
    place: joined(' · ', asNonEmptyString(entry.title), url && pageName(url)),
    marks: marksOn(entry, rows),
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

function stopOf(failure: Row, failedAt: number | null, steps: number): RunStop {
  return {
    at: failedAt === null ? 'before' : failedAt < steps ? failedAt + 1 : 'after',
    message: asNonEmptyString(failure.message),
    dialog: asNonEmptyString(asRecord(failure.dialog)?.message),
  }
}

/** The run that a call and its answer record, each as JSON text or as the value it
 *  holds. Null for another tool or another action of this one. */
export function browserRun(name: string, input: unknown, answer: unknown): StepRun | null {
  if (!TOOL_NAMES.has(name)) return null
  const call = readRecord(input)
  const plan = workflowOf(call)
  const reply = readRecord(answer)
  const outcome = outcomeOf(reply)
  if (plan === null && (call !== null || outcome === null)) return null

  const rows = byIndex(outcome?.completed)
  const pictures = byIndex(outcome?.pictures)
  const failure = asRecord(outcome?.failure)
  const failedAt = failure ? failedStep(failure) : null
  const steps = readSteps({
    plan, rows: outcome && rows, failure, failedAt, words: METHODS,
    kindOf: (row) => asNonEmptyString(row.method),
    notesOf: (_, row) => notesOf(row),
    pictureOf: (index) => pictureOf(pictures.get(index), rows),
  })
  const stop = failure ? stopOf(failure, failedAt, steps.length) : outcome === null ? refusalOf(reply) : null

  // A run that stopped does not say what page it ended on.
  const url = asNonEmptyString(outcome?.url)
  const title = asNonEmptyString(outcome?.title)
  const address = url && pageName(url)
  const lastPicture = pictures.get(steps.length - 1)
  const isInLastPicture = steps.at(-1)?.picture?.kind === 'stored'
    && asNonEmptyString(lastPicture?.url) === url && asNonEmptyString(lastPicture?.title) === title
  const isUnread = stop?.at === 'after'
  return {
    name: '브라우저 실행',
    steps,
    answered: outcome !== null || stop !== null,
    stop,
    place: url && (title ?? address),
    end: isUnread || (url !== null && !isInLastPicture)
      ? { title: isUnread ? '마지막 페이지 읽기' : title ?? '마지막 페이지', detail: address, picture: null }
      : null,
  }
}
