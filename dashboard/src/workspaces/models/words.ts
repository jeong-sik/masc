/** The names the Models screen gives to things. Ids a service calls its models by are shown as they are. */

import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { daysAhead, SECONDS_PER_DAY, SECONDS_PER_HOUR, SECONDS_PER_MINUTE } from '../../lib/format-time'
import { seatName, type Caller, type ChainRef, type ModelAccount, type ModelMediaSeat, type ModelOrder, type ModelSettings, type ModelStep, type SeatName } from './model-types'
import type { PlaceIn } from './parts'
import { same } from './connect/check-words'

/** A sentence in the language of the screen. A component that calls it follows the language. */
export const say = (ko: string, en: string): string => resolveCopy({ ko, en })

/** A number with its noun, in English: `1 Keeper`, `34 Keepers`. */
export const counted = (count: number, one: string): string => `${count} ${one}${count === 1 ? '' : 's'}`

/** Said of what a person was changing when somebody else has removed it. */
export const GONE: BilingualCopy = { ko: '바꾸려던 것이 그 사이에 없어졌습니다.', en: 'What you were changing is gone.' }

/** Said of a save that got no answer, while the settings cannot be read either. */
export const UNHEARD: BilingualCopy = {
  ko: '저장됐는지 아직 모릅니다. 서버와 다시 이어지거나 [다시 불러오기]를 누르면 확인합니다.',
  en: 'It is not known yet whether this was saved. It is checked when the server is back, or when you press Reload.',
}

/** Who goes by an order, as the subject of a sentence. `null` when nobody does. */
export function usersWords(keepers: number, jobs: number): BilingualCopy | null {
  const ofJobs: BilingualCopy = { ko: `내부 작업 ${jobs}개가`, en: counted(jobs, 'internal job') }
  if (keepers === 0) return jobs === 0 ? null : ofJobs
  return jobs === 0
    ? { ko: `Keeper ${keepers}명이`, en: counted(keepers, 'Keeper') }
    : { ko: `Keeper ${keepers}명과 ${ofJobs.ko}`, en: `${counted(keepers, 'Keeper')} and ${ofJobs.en}` }
}

/** `null` is the choice that leaves the effort to the service. */
export function effortWords(effort: string | null): BilingualCopy {
  return effort === null ? { ko: '제공자에 맡기기', en: 'Up to the service' } : same(effort)
}

/** The effort that turns thinking off. */
export const NO_EFFORT = 'none'

export const EFFORT_NOT_TAKEN: BilingualCopy = {
  ko: '이 모델이 지원하지 않는 추론 강도입니다. 다른 값을 선택하세요.',
  en: 'This model does not support this reasoning effort. Choose another one.',
}
export const CANNOT_JUDGE: BilingualCopy = { ko: '이 모델은 이 일을 할 수 없습니다.', en: 'This model cannot do this job.' }

export const THINKING_ON: BilingualCopy = { ko: '사고 켬', en: 'thinking on' }

/** What is said after a model's name: how hard it thinks, when the step sets that. */
export function modelManner({ effort, thinking }: { readonly effort?: string | null; readonly thinking?: boolean | null }): BilingualCopy | null {
  if (effort === NO_EFFORT || thinking === false) return { ko: '사고 끔', en: 'thinking off' }
  return typeof effort === 'string' ? same(effort) : null
}

export function modelWords(step: { readonly model: string; readonly effort?: string | null; readonly thinking?: boolean | null }): BilingualCopy {
  const manner = modelManner(step)
  return manner === null ? same(step.model) : { ko: `${step.model} ${manner.ko}`, en: `${step.model} ${manner.en}` }
}

/** Said of what a step had set, when the model chosen for it does not take that. */
export const mannerLostWords = ({ ko, en }: BilingualCopy): string =>
  say(`이 모델은 지금 단계의 추론 설정(${ko})을 받지 않습니다. 그 설정은 빠집니다.`, `This model does not take the reasoning setting of this step (${en}). It is left out.`)

/** What a step sends along with each call belongs to its service, so it is left behind when the step goes to another one. */
export function leftBehindWords(values: ModelStep['request']): string {
  const list = [...new Set(values.map(({ key, valueJson }) => `${key} ${valueJson}`))].join(', ')
  return say(`요청 옵션(${list})은 새 제공자로 가져가지 않습니다.`, `The request options (${list}) do not go to another service.`)
}

/** Said of the accounts some steps name, which are of the service they go away from. */
export function accountsLeftWords(labels: readonly string[]): string {
  const list = [...new Set(labels)].join(', ')
  return say(`단계에 따로 적은 계정(${list})은 새 제공자로 가져가지 않습니다.`, `The accounts that steps name (${list}) do not go to another service.`)
}

/** What an account costs, by who sends the bill. */
export function billingWords(billing: ModelAccount['billing']): BilingualCopy {
  switch (billing) {
    case 'SUBSCRIPTION':
      return { ko: '구독', en: 'Subscription' }
    case 'API_KEY':
      return { ko: 'API 요금', en: 'Pay per use' }
    case 'LOCAL':
      return { ko: '로컬', en: 'Local' }
    default: {
      const unnamed: '%future added value' = billing
      void unnamed
      return { ko: '요금 모름', en: 'Billing unknown' }
    }
  }
}

export interface Named {
  readonly name: BilingualCopy
  readonly about: BilingualCopy | null
}

/** An internal job by its id. One of an Add-on goes by the whole of it, `<add-on>/<job>`, since two Add-ons can name a job alike. */
export function jobWords(id: string): Named {
  switch (id) {
    case 'librarian_exact':
      return {
        name: { ko: '작업 요약 기록', en: 'Working notes' },
        about: { ko: 'Keeper가 하던 일을 짧게 적어 둡니다.', en: 'Notes what a Keeper is doing.' },
      }
    case 'librarian_memory':
      return {
        name: { ko: '기억 정리', en: 'Memory' },
        about: { ko: 'Keeper가 오래 기억할 것을 고릅니다.', en: 'Picks what a Keeper remembers.' },
      }
    case 'workspace_memory_curator':
      return {
        name: { ko: '공유 기억 정리', en: 'Shared memory' },
        about: { ko: '모든 Keeper가 보는 기억을 다듬습니다.', en: 'Tidies the memory every Keeper reads.' },
      }
    case 'verifier_exact':
      return {
        name: { ko: '작업 검증', en: 'Work verification' },
        about: { ko: '끝냈다는 일을 다시 확인합니다.', en: 'Checks that finished work is done.' },
      }
    case 'hitl_auto_judge':
      return {
        name: { ko: '도구 승인', en: 'Tool approval' },
        about: { ko: '도구를 써도 되는지 대신 판단합니다.', en: 'Decides whether a tool may be used.' },
      }
    case 'board_attention_exact':
      return {
        name: { ko: 'Board 글 전달', en: 'Board delivery' },
        about: { ko: '새 글을 어느 Keeper가 볼지 고릅니다.', en: 'Picks which Keeper should see a new post.' },
      }
    case 'candle_appraiser':
      return {
        name: { ko: 'Candle 보상', en: 'Candle rewards' },
        about: { ko: '끝난 일의 보상을 매깁니다.', en: 'Sets the reward for finished work.' },
      }
    default:
      return { name: same(id), about: id.includes('/') ? { ko: 'Add-on이 하는 작업입니다.', en: 'A job of an Add-on.' } : null }
  }
}

/** What a model that deals with images is called for. */
export function seatWords(seat: SeatName): { readonly name: BilingualCopy; readonly about: BilingualCopy } {
  switch (seat) {
    case 'reads_images':
      return {
        name: { ko: '이미지 읽기', en: 'Reading images' },
        about: { ko: '이미지를 읽지 못하는 모델에게 말로 알려 줍니다.', en: 'Puts an image into words for a model that cannot see it.' },
      }
    case 'makes_images':
      return {
        name: { ko: '이미지 만들기', en: 'Making images' },
        about: {
          ko: 'Keeper가 이미지를 생성할 때 호출합니다. Keeper의 모델이 직접 생성할 수 있으면 그 모델이 먼저입니다.',
          en: 'Called when a Keeper generates images. The Keeper’s own model comes first when it can.',
        },
      }
  }
}

/** The same by the server's name of the seat. One this build does not know is shown as the server names it. */
export function seatKindWords(kind: ModelMediaSeat['seat']): Named {
  const seat = seatName(kind)
  return seat === null ? { name: same(kind), about: null } : seatWords(seat)
}

/** A seat of Fusion by its key in the settings. */
function fusionSeatWords(key: string): BilingualCopy | null {
  switch (key) {
    case 'panel':
      return { ko: '패널', en: 'panel' }
    case 'judges':
      return { ko: '1차 심판', en: 'first judges' }
    case 'judge':
      return { ko: '심판', en: 'judge' }
    default:
      return null
  }
}

/** Seats of Fusion, by the preset they are in. The server names one `trio.panel`, and one this build does not know is shown as that. */
export function fusionWords(seats: readonly string[]): BilingualCopy {
  const inPresets = new Map<string, BilingualCopy[]>()
  const unknown: BilingualCopy[] = []
  for (const seat of seats) {
    const dot = seat.lastIndexOf('.')
    const words = fusionSeatWords(seat.slice(dot + 1))
    const preset = seat.slice(0, Math.max(dot, 0))
    if (words === null || preset === '') unknown.push({ ko: `패널 심의 ${seat}`, en: `panel deliberation ${seat}` })
    else inPresets.set(preset, [...(inPresets.get(preset) ?? []), words])
  }
  const all: readonly BilingualCopy[] = [
    ...[...inPresets].map(([preset, words]) => ({
      ko: `패널 심의 「${preset}」의 ${words.map(({ ko }) => ko).join(' · ')}`,
      en: `the ${words.map(({ en }) => en).join(' and ')} of panel deliberation “${preset}”`,
    })),
    ...unknown,
  ]
  return { ko: all.map(({ ko }) => ko).join(', '), en: all.map(({ en }) => en).join(', ') }
}

const presetOf = (seat: string): string => seat.slice(0, Math.max(seat.lastIndexOf('.'), 0))

/** The presets with a seat on the order. */
export const fusionPresets = ({ fusionSeats }: Pick<ModelOrder, 'fusionSeats'>): readonly string[] => [...new Set(fusionSeats.map(presetOf))]

/** Said of the order the seats go by. A preset with every seat on it is named once; one with a seat on another order says which it has here. */
export function fusionUses({ name, fusionSeats: seats }: ModelOrder, orders: readonly ModelOrder[]): BilingualCopy {
  const elsewhere = orders.filter((other) => other.name !== name).flatMap(({ fusionSeats }) => fusionSeats)
  const split = new Set(['', ...elsewhere.map(presetOf)])
  const whole = fusionPresets({ fusionSeats: seats }).filter((preset) => !split.has(preset))
  const parts = seats.filter((seat) => split.has(presetOf(seat)))
  const all: readonly BilingualCopy[] = [
    ...(whole.length > 0 ? [{ ko: `패널 심의 ${whole.map((preset) => `「${preset}」`).join(', ')}`, en: `panel deliberation ${whole.map((preset) => `“${preset}”`).join(', ')}` }] : []),
    ...(parts.length > 0 ? [fusionWords(parts)] : []),
  ]
  const [ko, en] = [all.map((copy) => copy.ko).join(', '), all.map((copy) => copy.en).join(', ')]
  return { ko: `여러 모델에게 함께 묻는 ${ko}도 이 순서를 씁니다.`, en: `Also used by ${en}, which asks several models.` }
}

/** An account by its service and the name a person gave it: several services can have one of the same name. A name that says the service itself stands alone. */
export function accountName(settings: ModelSettings, name: string): BilingualCopy {
  for (const service of settings.services) {
    const account = service.accounts.find((entry) => entry.name === name)
    if (!account) continue
    const named = account.label.includes(service.label) ? '' : `${service.label} `
    return { ko: `${named}「${account.label}」`, en: `${named}account “${account.label}”` }
  }
  return { ko: `「${name}」`, en: `account “${name}”` }
}

export function chainWords(chain: ChainRef): BilingualCopy {
  switch (chain.kind) {
    case 'order':
      return { ko: `「${chain.name}」 순서`, en: `“${chain.name}”` }
    case 'job': {
      const { name } = jobWords(chain.name)
      return { ko: `「${name.ko}」 작업`, en: `“${name.en}”` }
    }
  }
}

export function callerWords(caller: Caller): BilingualCopy {
  if (caller.kind !== 'seat') return chainWords(caller)
  const { ko, en } = seatWords(caller.seat).name
  return { ko: `「${ko}」`, en: `“${en}”` }
}

/** One step by where it stands: `「main」 순서 2번`. */
export function placeWords(place: PlaceIn): BilingualCopy {
  const { ko, en } = callerWords(place)
  return place.kind === 'seat' ? { ko, en } : { ko: `${ko} ${place.step + 1}번`, en: `number ${place.step + 1} of ${en}` }
}

/** How many names one sentence takes. Of more, the rest are counted. */
const NAMES_LISTED = 3

export function listWords(names: readonly string[]): string {
  const named = names.length > NAMES_LISTED ? names.slice(0, NAMES_LISTED - 1) : names
  const rest = names.length - named.length
  return `${named.join(', ')}${rest > 0 ? say(` 외 ${rest}곳`, ` and ${rest} more`) : ''}`
}

const THOUSAND = 1_000
const MILLION = 1_000_000

/** A window in tokens: `272k`, `1M`, `1.05M`. */
export function tokenWords(tokens: number): string {
  if (tokens >= MILLION) return `${Number((tokens / MILLION).toFixed(2))}M`
  return tokens >= THOUSAND ? `${Math.round(tokens / THOUSAND)}k` : String(tokens)
}

/** The Korean of `to` a size, as it is said aloud: `262k로`, `1M으로`. */
export const toTokens = (tokens: number): string => {
  const text = tokenWords(tokens)
  return `${text}${/[036M]$/.test(text) ? '으로' : '로'}`
}

/** The same as a person would type it: `readTokens` reads the very number again, where the short form is rounded. */
export function tokenText(tokens: number): string {
  const short = tokenWords(tokens)
  return readTokens(short) === tokens ? short : String(tokens)
}

/** Reads what a person types for a window: `200k`, `1M`, `262,144`. `null` when it is no positive whole number of tokens. */
export function readTokens(text: string): number | null {
  const [, digits, unit] = /^([0-9]+(?:\.[0-9]+)?)\s*(k|m)?$/i.exec(text.replaceAll(',', '').trim()) ?? []
  if (digits === undefined) return null
  const scale = unit === undefined ? 1 : unit.toLowerCase() === 'k' ? THOUSAND : MILLION
  const tokens = Number(digits) * scale
  return Number.isInteger(tokens) && tokens > 0 ? tokens : null
}

/** A clock time as seen from `now`, both in Unix seconds: `14:20`, `어제 21:10`, `내일 09:00`, `12월 26일 09:00`. */
export function clockWords(at: number, now: number): BilingualCopy {
  const target = new Date(at * 1000)
  const time = `${String(target.getHours()).padStart(2, '0')}:${String(target.getMinutes()).padStart(2, '0')}`
  const days = daysAhead(at, now)
  if (days === 0) return same(time)
  if (days === 1) return { ko: `내일 ${time}`, en: `tomorrow ${time}` }
  if (days === -1) return { ko: `어제 ${time}`, en: `yesterday ${time}` }
  return {
    ko: `${target.getMonth() + 1}월 ${target.getDate()}일 ${time}`,
    en: `${target.toLocaleDateString('en-US', { month: 'short', day: 'numeric' })} ${time}`,
  }
}

/** When an account that rests is called again, `at` in Unix seconds. */
export function backWords(at: number, now: number): BilingualCopy {
  const when = clockWords(at, now)
  return { ko: `${when.ko}에 다시 사용 가능합니다`, en: `Available again ${when.en}` }
}

const AGO = { ko: new Intl.RelativeTimeFormat('ko'), en: new Intl.RelativeTimeFormat('en') }

/** How long before `now` something was, both in Unix seconds: `6분 전`, `3시간 전`. `null` within the last minute. */
export function agoWords(at: number, now: number): BilingualCopy | null {
  const past = now - at
  if (past < SECONDS_PER_MINUTE) return null
  const [size, unit]: [number, Intl.RelativeTimeFormatUnit] =
    past < SECONDS_PER_HOUR ? [SECONDS_PER_MINUTE, 'minute'] : past < SECONDS_PER_DAY ? [SECONDS_PER_HOUR, 'hour'] : [SECONDS_PER_DAY, 'day']
  const count = -Math.floor(past / size)
  return { ko: AGO.ko.format(count, unit), en: AGO.en.format(count, unit) }
}
