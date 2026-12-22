/** The names the Models screen gives to things. Ids a service calls its models by are shown as they are. */

import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { SECONDS_PER_DAY, SECONDS_PER_HOUR, SECONDS_PER_MINUTE } from '../../lib/format-time'
import type { ChainRef, ModelAccount, ModelSettings, ModelStep, SeatName } from './model-types'

/** A sentence in the language of the screen. A component that calls it follows the language. */
export const say = (ko: string, en: string): string => resolveCopy({ ko, en })

/** A number with its noun, in English: `1 Keeper`, `34 Keepers`. */
export const counted = (count: number, one: string): string => `${count} ${one}${count === 1 ? '' : 's'}`

const same = (text: string): BilingualCopy => ({ ko: text, en: text })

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
  return effort === null ? { ko: '서비스에 맡기기', en: 'Up to the service' } : same(effort)
}

export function thinkingWords(thinking: boolean): BilingualCopy {
  return thinking ? { ko: '생각 켬', en: 'thinking on' } : { ko: '생각 끔', en: 'thinking off' }
}

/** What is said after a model's name: how hard it thinks, when the step sets that. */
export function modelManner(step: { readonly effort?: string | null; readonly thinking?: boolean | null }): BilingualCopy | null {
  if (typeof step.effort === 'string') return same(step.effort)
  return typeof step.thinking === 'boolean' ? thinkingWords(step.thinking) : null
}

export function modelWords(step: { readonly model: string; readonly effort?: string | null; readonly thinking?: boolean | null }): BilingualCopy {
  const manner = modelManner(step)
  return manner === null ? same(step.model) : { ko: `${step.model} ${manner.ko}`, en: `${step.model} ${manner.en}` }
}

/** What a step sends along with each call belongs to its service, so it is left behind when the step goes to another one. */
export function leftBehindWords(values: ModelStep['request']): string {
  const list = [...new Set(values.map(({ key, valueJson }) => `${key} ${valueJson}`))].join(', ')
  return say(`함께 보내던 값(${list})은 새 서비스로 가져가지 않습니다.`, `The values sent along (${list}) do not go to another service.`)
}

/** What an account costs, by who sends the bill. */
export function billingWords(billing: ModelAccount['billing']): BilingualCopy {
  switch (billing) {
    case 'SUBSCRIPTION':
      return { ko: '구독', en: 'Subscription' }
    case 'API_KEY':
      return { ko: 'API 요금', en: 'Pay per use' }
    case 'LOCAL':
      return { ko: '내 컴퓨터', en: 'Your machine' }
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

/** An internal job by its id. An Add-on's job is named after the Add-on, and an id this build does not know is shown as it is. */
export function jobWords(id: string): Named {
  switch (id) {
    case 'librarian_exact':
      return {
        name: { ko: '하던 일 적어 두기', en: 'Working notes' },
        about: { ko: 'Keeper가 하던 일을 짧게 적어 둡니다.', en: 'Notes what a Keeper is doing.' },
      }
    case 'librarian_memory':
      return {
        name: { ko: '기억 정리', en: 'Memory' },
        about: { ko: 'Keeper가 오래 기억할 것을 고릅니다.', en: 'Picks what a Keeper remembers.' },
      }
    case 'workspace_memory_curator':
      return {
        name: { ko: '함께 쓰는 기억 정리', en: 'Shared memory' },
        about: { ko: '모든 Keeper가 보는 기억을 다듬습니다.', en: 'Tidies the memory every Keeper reads.' },
      }
    case 'verifier_exact':
      return {
        name: { ko: '일 검증', en: 'Checking work' },
        about: { ko: '끝냈다는 일을 다시 확인합니다.', en: 'Checks that finished work is done.' },
      }
    case 'hitl_auto_judge':
      return {
        name: { ko: '도구 승인', en: 'Tool approval' },
        about: { ko: '도구를 써도 되는지 대신 판단합니다.', en: 'Decides whether a tool may be used.' },
      }
    case 'board_attention_exact':
      return {
        name: { ko: '게시판 글 전하기', en: 'Board delivery' },
        about: { ko: '새 글을 어느 Keeper가 볼지 고릅니다.', en: 'Picks which Keeper should see a new post.' },
      }
    case 'candle_appraiser':
      return {
        name: { ko: 'Candle 보상', en: 'Candle rewards' },
        about: { ko: '끝난 일의 보상을 매깁니다.', en: 'Sets the reward for finished work.' },
      }
    default: {
      const [addon, output] = id.split('/')
      return addon && output
        ? { name: same(output), about: { ko: `Add-on 「${addon}」 작업입니다.`, en: `A job of the Add-on “${addon}”.` } }
        : { name: same(id), about: null }
    }
  }
}

export function seatWords(seat: SeatName): { readonly name: BilingualCopy; readonly about: BilingualCopy } {
  switch (seat) {
    case 'reads_images':
      return {
        name: { ko: '그림 읽기', en: 'Reading images' },
        about: { ko: '그림을 못 보는 모델에게 말로 알려 줍니다.', en: 'Puts an image into words for a model that cannot see it.' },
      }
    case 'makes_images':
      return {
        name: { ko: '그림 만들기', en: 'Making images' },
        about: { ko: 'Keeper가 그림을 그릴 때 부릅니다.', en: 'Called when a Keeper draws.' },
      }
  }
}

/** An account by its service and the name a person gave it: several services can have one of the same name. */
export function accountName(settings: ModelSettings, name: string): BilingualCopy {
  for (const service of settings.services) {
    const account = service.accounts.find((entry) => entry.name === name)
    if (account) return { ko: `${service.label} 「${account.label}」`, en: `${service.label} account “${account.label}”` }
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

const THOUSAND = 1_000
const MILLION = 1_000_000

/** A window in tokens: `272k`, `1M`, `1.05M`. */
export function tokenWords(tokens: number): string {
  if (tokens >= MILLION) return `${Number((tokens / MILLION).toFixed(2))}M`
  return tokens >= THOUSAND ? `${Math.round(tokens / THOUSAND)}k` : String(tokens)
}

/** Reads what a person types for a window: `200k`, `1M`, `262,144`. `null` when it is no positive whole number of tokens. */
export function readTokens(text: string): number | null {
  const [, digits, unit] = /^([0-9]+(?:\.[0-9]+)?)\s*(k|m)?$/i.exec(text.replaceAll(',', '').trim()) ?? []
  if (digits === undefined) return null
  const scale = unit === undefined ? 1 : unit.toLowerCase() === 'k' ? THOUSAND : MILLION
  const tokens = Number(digits) * scale
  return Number.isInteger(tokens) && tokens > 0 ? tokens : null
}

/** A clock time as seen from `now`, both in Unix seconds: `14:20`, `내일 09:00`, `12월 26일 09:00`. */
export function clockWords(at: number, now: number): BilingualCopy {
  const target = new Date(at * 1000)
  const today = new Date(now * 1000)
  const time = `${String(target.getHours()).padStart(2, '0')}:${String(target.getMinutes()).padStart(2, '0')}`
  const midnight = (date: Date) => new Date(date.getFullYear(), date.getMonth(), date.getDate()).getTime()
  const days = Math.round((midnight(target) - midnight(today)) / 86_400_000)
  if (days === 0) return same(time)
  if (days === 1) return { ko: `내일 ${time}`, en: `tomorrow ${time}` }
  return {
    ko: `${target.getMonth() + 1}월 ${target.getDate()}일 ${time}`,
    en: `${target.toLocaleDateString('en-US', { month: 'short', day: 'numeric' })} ${time}`,
  }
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
