/**
 * What the Keeper page says of the model a Keeper holds (the hero's pill, the
 * roster row, the select's held option and why) and of a select with nothing
 * to offer. The hero and the roster read the same words, so they agree on
 * whether a model is fine.
 */

import { resolveCopy } from '../../lib/copy'
import type { EmptyMenu, HeldRuntime, NotOffered, RuntimeMenu } from './personal-runtime-choices'

const say = (ko: string, en: string): string => resolveCopy({ ko, en })

const noModel = () => say('모델 미지정', 'No model')
const pickAnother = () => say('다른 모델을 고르세요.', 'Choose another model.')
const settingsUnread = () => say('서버가 지금 모델 설정을 읽지 못합니다', 'The server cannot read its model settings now')

type Tone = 'ok' | 'info' | 'warn'

interface NotOfferedWords {
  readonly tone: Tone
  readonly short: string
  readonly reason: string | null
}

const stopped = (short: string, why: string): NotOfferedWords => ({ tone: 'warn', short, reason: `${why} ${pickAnother()}` })

function notOfferedWords(why: NotOffered): NotOfferedWords {
  switch (why) {
    case 'unchecked':
      return { tone: 'info', short: say('상태를 아직 모릅니다', 'Not checked yet'), reason: null }
    case 'settings_unread':
      return { tone: 'warn', short: say('설정을 읽지 못했습니다', 'Settings not read'), reason: `${settingsUnread()}.` }
    case 'service_gone':
      return stopped(
        say('서비스가 빠졌습니다', 'Service removed'),
        say('이 계정의 서비스가 이 서버의 설정에서 빠졌습니다.', 'The service of this account is no longer set up on this server.'),
      )
    case 'model_refused':
      return stopped(
        say('부를 수 없는 모델입니다', 'Cannot be called'),
        say('이 서버가 지금 이 모델을 부를 수 없습니다.', 'This server cannot call this model now.'),
      )
    case 'key_missing':
      return stopped(say('키 파일이 없습니다', 'No key file'), say('이 계정의 키 파일이 없습니다.', 'The key file of this account is missing.'))
    case 'key_unreadable':
      return stopped(say('키 파일을 못 읽습니다', 'Key file not read'), say('이 계정의 키 파일을 읽을 수 없습니다.', 'The key file of this account cannot be read.'))
    case 'calls_refused':
      return stopped(say('호출이 막혔습니다', 'Calls blocked'), say('서버가 이 서비스의 호출을 막고 있습니다.', 'The server blocks calls to this service.'))
    case 'state_unknown':
      return stopped(say('계정 상태를 모릅니다', 'Account state unknown'), say('이 계정을 쓸 수 있는지 알 수 없습니다.', 'It is not known whether this account can be used.'))
    case 'not_listed':
      return stopped(say('재연결 필요', 'Connect again'), say('이 모델의 계정을 지금 쓸 수 없습니다.', 'The account of this model cannot be used now.'))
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
  /** The select's option for a held model it does not offer. */
  readonly option: { readonly runtimeId: string; readonly text: string } | null
  /** Why, under the select. */
  readonly reason: string | null
}

export function heldWords(held: HeldRuntime): HeldWords {
  switch (held.kind) {
    case 'none':
      return { tone: 'warn', pill: noModel(), badge: say('미지정', 'None'), line: noModel(), option: null, reason: null }
    case 'offered':
      return { tone: 'ok', pill: say(`모델: ${held.label}`, `Model: ${held.label}`), badge: say('연결됨', 'Connected'), line: held.label, option: null, reason: null }
    case 'not_offered': {
      const words = notOfferedWords(held.why)
      const name = held.provider ?? say('지금 모델', 'Current model')
      return {
        tone: words.tone,
        pill: say(`모델: ${words.short}`, `Model: ${words.short}`),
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
  /** Whether connecting an account in Account → 모델 계정 is the way on. */
  readonly connect: boolean
}

function emptyWords(why: EmptyMenu): MenuWords {
  switch (why) {
    case 'unchecked':
      return { placeholder: say('모델 목록을 아직 읽지 못했습니다', 'The models are not read yet'), connect: false }
    case 'settings_unread':
      return { placeholder: settingsUnread(), connect: false }
    case 'nothing_ready':
      return { placeholder: say('고를 수 있는 내 모델이 없습니다', 'You have no model to choose'), connect: true }
  }
}

export function menuWords(menu: RuntimeMenu): MenuWords {
  switch (menu.kind) {
    case 'choices':
      return { placeholder: say('모델 선택…', 'Choose a model…'), connect: false }
    case 'empty':
      return emptyWords(menu.why)
  }
}
