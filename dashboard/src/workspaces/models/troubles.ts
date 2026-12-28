/**
 * What keeps a Keeper from answering or an internal job from running now. The Models screen and 「지금 실행」 both say it
 * from here, so they count the same Keepers and jobs.
 */

import { countToSettle, countWaiting } from './job-gap'
import { haltOf, isStuck, walksAnOrder, type Halt, type ModelSettings } from './model-types'
import { outlookOfTurn } from './walk'
import { counted, say } from './words'

export interface Trouble {
  /**
   * `keepers` is about some that have a model, `unassigned` about those without one, `halt` about all of them and every
   * job, `jobs` about the internal jobs that need something, `waiting` about those that only wait for the default order.
   */
  readonly about: 'halt' | 'keepers' | 'unassigned' | 'jobs' | 'waiting'
  /** `rest` may pass without anybody's help, `bad` waits for a person. `new` is a workspace where nothing has gone wrong and nothing is set up. */
  readonly tone: 'new' | 'rest' | 'bad'
  readonly says: string
}

function haltWords(halt: Halt, { services }: ModelSettings): string {
  switch (halt.kind) {
    case 'no_model':
      return services.length === 0
        ? say('아직 모델이 없습니다. 구독이나 API 키를 하나 연결하면 Keeper가 응답합니다.', 'There is no model yet. Connect a subscription or an API key, and your Keepers can answer.')
        : say('아직 모델 순서가 없습니다. 하나 만들면 Keeper가 응답합니다.', 'There is no model order yet. Make one, and your Keepers can answer.')
    case 'refused':
      return say('서버가 이 설정을 받지 않아서 Keeper가 응답하지 않습니다.', 'The server refuses these settings, so no Keeper answers.')
    case 'unread':
      return say(
        '설정 파일은 괜찮은데 서버가 아직 읽지 않아서 Keeper가 응답하지 않습니다.',
        'The settings file is fine, but the server has not read it yet, so no Keeper answers.',
      )
  }
}

export function troublesOf(settings: ModelSettings): readonly Trouble[] {
  const halt = haltOf(settings)
  const keepers = settings.keepers.filter(walksAnOrder)
  const all = keepers.length
  // While the server runs no settings nobody answers, whatever the accounts could do.
  const walking = halt === null ? keepers : []
  const outlooks = walking.map((keeper) => outlookOfTurn(settings, keeper))
  const stuck = walking.filter(isStuck).length
  const unsure = outlooks.filter((outlook) => outlook === 'retried').length
  const unknown = outlooks.filter((outlook) => outlook === 'unknown').length
  // Before the first order nobody has one, and the Models screen says that there is none.
  const without = settings.orders.length > 0 ? settings.keepers.length - all : 0
  const undone = halt === null ? countToSettle(settings) : 0
  const waiting = halt === null ? countWaiting(settings) : 0
  const troubles: Trouble[] = []
  if (halt !== null) troubles.push({ about: 'halt', tone: halt.kind === 'no_model' ? 'new' : 'bad', says: haltWords(halt, settings) })
  if (stuck > 0) {
    troubles.push({ about: 'keepers', tone: 'bad', says: say(
      `Keeper ${all}명 가운데 ${stuck}명은 지금 응답할 수 없습니다.`,
      `${stuck} of ${counted(all, 'Keeper')} cannot answer right now.`,
    ) })
  }
  if (without > 0) {
    troubles.push({ about: 'unassigned', tone: 'bad', says: say(
      `Keeper ${without}명은 아직 모델이 없습니다.`,
      `${counted(without, 'Keeper')} ${without === 1 ? 'has' : 'have'} no model yet.`,
    ) })
  }
  if (unsure > 0) {
    troubles.push({ about: 'keepers', tone: 'rest', says: say(
      `Keeper ${all}명 가운데 ${unsure}명은 지난번에 응답하지 못한 계정만 남아 응답이 안 올 수 있습니다.`,
      `Only accounts that did not answer last time are left for ${unsure} of ${counted(all, 'Keeper')}, so there may be no answer.`,
    ) })
  }
  if (unknown > 0) {
    troubles.push({ about: 'keepers', tone: 'rest', says: say(
      `Keeper ${all}명 가운데 ${unknown}명은 호출할 계정의 상태를 알 수 없습니다. 화면을 새로고침하세요.`,
      `This page does not know the state of the accounts it takes to answer ${unknown} of ${counted(all, 'Keeper')}. Reload the page.`,
    ) })
  }
  if (undone > 0) {
    troubles.push({ about: 'jobs', tone: 'rest', says: say(
      `내부 작업 ${undone}개는 지금 돌지 않습니다.`,
      `${counted(undone, 'internal job')} cannot run right now.`,
    ) })
  }
  if (waiting > 0) {
    troubles.push({ about: 'waiting', tone: 'rest', says: say(
      `기본 순서가 지금 응답하지 못해 내부 작업 ${waiting}개도 기다립니다.`,
      `Nobody in the default order answers now, so ${counted(waiting, 'internal job')} ${waiting === 1 ? 'waits' : 'wait'} too.`,
    ) })
  }
  return troubles
}

/** Whether every Keeper that has a model can answer. `false` too when none has one. */
export const allCanAnswer = (settings: ModelSettings): boolean =>
  haltOf(settings) === null && settings.keepers.some(walksAnOrder)
  && settings.keepers.filter(walksAnOrder).every((keeper) => !isStuck(keeper) && outlookOfTurn(settings, keeper) === 'answers')
