/**
 * Reads the records of the Mac apps add-on as runs: `mac_run` does several
 * steps in an app, and `mac_look` sees one window without a step.
 */

import { formatMs } from '../../lib/format-metrics'
import { asCount, asFiniteNumber, asNonBlankStrings, asNonEmptyString, asRecord, asRecordArray } from '../../lib/json-coerce'
import { addonPicture } from './connector-media'
import type { Row } from './connector-model'
import {
  byIndex, joined, marksOn, notKept, oneLine, planOf, point, quoted, readRecord, readSteps, refusalOf, regionOf,
  type RunStop, type StepNote, type StepPicture, type StepRun, type StepWords,
} from './step-run'

const RUN = 'mac_run'
const LOOK = 'mac_look'

interface Kind extends StepWords {
  /** What the element that it touched is to it. */
  readonly touched?: string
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
  ['open', { action: '열기', target: (step) => joined(' · ', field('app')(step), field('file')(step)) }],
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
  ['keyboard.type', { action: '글자 입력', target: text('text'), touched: '입력한 곳' }],
  ['keyboard.press', { action: '키 누르기', target: (step) => joined(' · ', field('key')(step), times(step.times)) }],
  ['menu', {
    action: '메뉴 고르기',
    target: (step) => joined(' · ', element(step), asNonBlankStrings(step.path).join(' > ') || null),
  }],
  ['waitForQuiet', { action: '멈출 때까지 기다리기' }],
  ['waitForTimeout', { action: '기다리기', target: limit }],
  ['waitForText', { action: '글자 기다리기', target: text('text') }],
  ['waitForWindow', { action: '창 기다리기', target: text('title') }],
  ['screenshot', { action: '화면', target: regionOf }],
])

/** Whether a call was a run, or only its answer can tell. A look at a menu has no picture. */
export function mayBeMacRun(name: string, input: unknown): boolean {
  return name === RUN || (name === LOOK && readRecord(input)?.menu === undefined)
}

/** What a step has come to, where there is more to say than that it is done. */
function cameTo(row: Row): string | null {
  const touched = KINDS.get(String(row.kind))?.touched
  const landedOn = asNonEmptyString(asRecord(row.landed)?.element)
  if (touched && landedOn) return `${touched} · ${landedOn}`
  const window = asRecord(row.goes_on_in)
  if (window) return joined(' · ', '창', asNonEmptyString(window.title) ?? asNonEmptyString(window.app))
  if (row.part_opened === true) return '창 안에 시트나 팝오버가 열렸습니다'
  const rested = asFiniteNumber(row.rests_after_ms)
  return rested === null ? null : `${formatMs(rested)} 만에 멈췄습니다`
}

/** What may not have become as a step meant it, or may not be as it looks. */
function doubtOf(doubt: Row): string | null {
  switch (doubt.kind) {
    case 'unheard_in_the_back': return '창이 뒤에 있어서 앱이 이 단계를 무시했을 수 있습니다'
    case 'unanswered': return '앱이 아직 답하지 않았습니다. 메뉴나 대화상자가 열린 것일 수 있습니다'
    case 'unheard_by_its_page': return '페이지가 입력을 알아채지 못했을 수 있습니다'
    case 'caret_unsaid': return '입력 위치가 어디인지 앱이 알려 주지 않습니다'
    case 'insertion_unsaid': return '앱이 입력을 받았지만 글이 들어갔는지 확인하지 못했습니다. 다시 입력하기 전에 확인하세요'
    case 'value_unsaid': return '입력 뒤 값을 읽지 못했습니다. 다시 입력하기 전에 확인하세요'
    case 'hidden_empty': return '입력 뒤에도 앱이 가려진 입력란을 빈 값으로 보고했습니다'
    case 'value_hidden': return '입력란이 값을 가려서 요청한 내용이 들어갔는지 확인할 수 없습니다'
    case 'holds': return joined(' · ', '지금 들어 있는 값', quoted(doubt.text))
    case 'open_before': return '같은 이름의 창이 전부터 열려 있었고, 어느 파일인지 앱이 알려 주지 않습니다'
    case 'file_unsaid': return '이 창에 파일이 열렸는지 앱이 알려 주지 않습니다'
    case 'at_rest': return '창이 화면에 보이지 않아서 페이지가 멈춰 있을 수 있습니다'
    case 'moves': {
      const after = asFiniteNumber(doubt.after_ms)
      return joined(' · ', after === null ? null : `${formatMs(after)} 동안 멈추지 않았습니다`, regionOf(doubt))
    }
    case 'old_picture': return '창이 화면에 보이지 않아서 예전 화면일 수 있습니다'
    default: return oneLine(doubt.kind)
  }
}

function notesOf(row: Row): readonly StepNote[] {
  const outcome = cameTo(row)
  const doubt = asRecord(row.doubt)
  const doubted = doubt && doubtOf(doubt)
  const notes: (StepNote | null)[] = [
    outcome === null ? null : { tone: 'plain', text: outcome },
    doubted === null ? null : { tone: 'warn', text: doubted },
  ]
  return notes.filter((note) => note !== null)
}

const DARK_SCREENS: ReadonlyMap<unknown, string> = new Map([
  ['locked', '맥이 잠겨 있어서 화면을 찍지 못했습니다'],
  ['asleep', '모니터가 꺼져 있어서 화면을 찍지 못했습니다'],
])

/** Null for a picture that the answer has. */
function missingOf(entry: Row): StepPicture | null {
  const missing = (tone: StepNote['tone'], text: string): StepPicture => ({ kind: 'missing', note: { tone, text } })
  switch (entry.missing) {
    case undefined: return null
    case 'same': return missing('plain', '앞 화면과 같습니다')
    case 'no_room': return missing('warn', '답에 자리가 없어서 화면을 뺐습니다')
    case 'untaken':
      return missing('warn', DARK_SCREENS.get(entry.screen)
        ?? ['화면을 찍지 못했습니다', ...asNonBlankStrings([entry.why])].join(' · '))
    default: return notKept(oneLine(entry.missing))
  }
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
    const missing = missingOf(entry)
    const attachment = missing === null ? addonPicture(blocks.next().value) : null
    const title = asNonEmptyString(entry.title)
    const app = asNonEmptyString(entry.app)
    return {
      index: asCount(entry.index),
      title: title ?? app,
      picture: attachment
        ? { kind: 'stored', attachment, place: joined(' · ', title, app), marks: marksOn(entry, rows) }
        : missing ?? notKept(null),
    }
  })
}

/** What a look was asked to see. The answer has the title of the window. */
function askedOf(call: Row | null): string | null {
  const window = asCount(call?.window)
  return asNonEmptyString(call?.app) ?? (window === null ? null : `창 ${window}`)
}

/** The run that a call and its answer record, each as JSON text or as the value it
 *  holds. Null for another tool, and for a look that read a text. */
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
    notesOf: (_, row) => notesOf(row),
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
