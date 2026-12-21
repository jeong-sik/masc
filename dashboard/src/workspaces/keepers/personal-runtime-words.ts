/**
 * What the Keeper page says of the runtime a Keeper holds (the hero's pill,
 * the roster row, the select's held option and why) and of a select with
 * nothing to offer. The hero and the roster read the same words, so they
 * agree on whether a runtime is fine.
 */

import type { EmptyMenu, HeldRuntime, NotOffered, RuntimeMenu } from './personal-runtime-choices'

const NO_RUNTIME = '런타임 미지정'
const HELD_RUNTIME = '지금 런타임'
const PICK_ANOTHER_RUNTIME = '다른 런타임을 골라 주세요.'
const SETTINGS_UNREAD = '서버가 지금 런타임 설정을 읽지 못합니다'

type Tone = 'ok' | 'info' | 'warn'

interface NotOfferedWords {
  readonly tone: Tone
  readonly short: string
  readonly reason: string | null
}

function notOfferedWords(why: NotOffered): NotOfferedWords {
  switch (why) {
    case 'unchecked':
      return { tone: 'info', short: '상태를 아직 모릅니다', reason: null }
    case 'settings_unread':
      return { tone: 'warn', short: '설정을 읽지 못했습니다', reason: `${SETTINGS_UNREAD}.` }
    case 'model_unknown':
      return { tone: 'warn', short: '모델을 알 수 없습니다', reason: `이 런타임이 쓸 모델을 알 수 없습니다. ${PICK_ANOTHER_RUNTIME}` }
    case 'key_missing':
      return { tone: 'warn', short: '키 파일이 없습니다', reason: `이 런타임 계정의 키 파일이 없습니다. ${PICK_ANOTHER_RUNTIME}` }
    case 'key_unreadable':
      return { tone: 'warn', short: '키 파일을 못 읽습니다', reason: `이 런타임 계정의 키 파일을 읽을 수 없습니다. ${PICK_ANOTHER_RUNTIME}` }
    case 'calls_refused':
      return { tone: 'warn', short: '호출이 막혔습니다', reason: `서버가 이 제공자의 호출을 막고 있습니다. ${PICK_ANOTHER_RUNTIME}` }
    case 'state_unknown':
      return { tone: 'warn', short: '계정 상태를 모릅니다', reason: `이 런타임 계정을 쓸 수 있는지 알 수 없습니다. ${PICK_ANOTHER_RUNTIME}` }
    case 'not_listed':
      return { tone: 'warn', short: '재연결 필요', reason: `이 런타임의 계정을 지금 쓸 수 없습니다. ${PICK_ANOTHER_RUNTIME}` }
  }
}

export interface HeldWords {
  readonly tone: Tone
  /** The hero's pill. */
  readonly pill: string
  /** The roster row's badge. */
  readonly badge: string
  /** The roster row's second line. */
  readonly line: string
  /** The select's option for a held runtime it does not offer. */
  readonly option: { readonly runtimeId: string; readonly text: string } | null
  /** Why, under the select. */
  readonly reason: string | null
}

export function heldWords(held: HeldRuntime): HeldWords {
  switch (held.kind) {
    case 'none':
      return { tone: 'warn', pill: NO_RUNTIME, badge: '미지정', line: NO_RUNTIME, option: null, reason: null }
    case 'offered':
      return { tone: 'ok', pill: `런타임: ${held.label}`, badge: '연결됨', line: held.label, option: null, reason: null }
    case 'not_offered': {
      const words = notOfferedWords(held.why)
      const name = held.provider ?? HELD_RUNTIME
      return {
        tone: words.tone,
        pill: `런타임: ${words.short}`,
        badge: words.short,
        line: name,
        option: { runtimeId: held.runtimeId, text: `${name} (${words.short})` },
        reason: words.reason,
      }
    }
  }
}

export interface MenuWords {
  /** The select's empty option. */
  readonly placeholder: string
  /** Whether connecting an account in Account → 제공자 계정 is the way on. */
  readonly connect: boolean
}

function emptyWords(why: EmptyMenu): MenuWords {
  switch (why) {
    case 'unchecked':
      return { placeholder: '런타임 목록을 아직 읽지 못했습니다', connect: false }
    case 'settings_unread':
      return { placeholder: SETTINGS_UNREAD, connect: false }
    case 'nothing_ready':
      return { placeholder: '고를 수 있는 개인 런타임이 없습니다', connect: true }
  }
}

export function menuWords(menu: RuntimeMenu): MenuWords {
  switch (menu.kind) {
    case 'choices':
      return { placeholder: '런타임 선택…', connect: false }
    case 'empty':
      return emptyWords(menu.why)
  }
}
