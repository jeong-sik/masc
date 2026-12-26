/** Where an account stands once it is connected: its place in the order it was put into, and among those of its service. */

import type { BilingualCopy } from '../../../lib/copy'
import { serviceNamed, type ModelSettings } from '../model-types'
import { jobWords, seatWords } from '../words'
import { same } from './check-words'
import { callersIn, FIRST_ORDER, isPut, quotedNames, SPREAD, turnOf, type Put } from './connect-plan'

/** The number its step has on the card of the order. `null` when it is not after others there, as somebody has moved it since. */
export function stepNumber({ orders }: ModelSettings, account: string, put: Put): number | null {
  if (put?.kind !== 'join') return null
  const steps = orders.find(({ name }) => name === put.order)?.steps ?? []
  const at = steps.map((step) => isPut(step, put) && step.calls.some((call) => call.account === account)).lastIndexOf(true)
  return at > 0 ? at + 1 : null
}

/** `null` too where every step that calls it names its accounts: those are called in the order the step has them. */
function rankWords(settings: ModelSettings, service: string, account: string): BilingualCopy | null {
  if (!settings.orders.some(({ steps }) => steps.some((step) => !step.ownAccounts && step.calls.some((call) => call.account === account)))) return null
  const turn = turnOf(settings, service, account)
  if (turn === null || turn === 'spread') return turn && SPREAD
  const label = serviceNamed(settings, service)?.label ?? service
  return turn === 2
    ? { ko: `${label}의 2번 계정입니다. 1번 계정이 안 되면, 다음 모델로 넘어가기 전에 씁니다.`, en: `This is account 2 of ${label}. When account 1 cannot answer, it is used before the next model is.` }
    : { ko: `${label}의 ${turn}번 계정입니다. 앞의 계정이 모두 안 되면, 다음 모델로 넘어가기 전에 씁니다.`, en: `This is account ${turn} of ${label}. When none of those before it can answer, it is used before the next model is.` }
}

/** Who calls the account now, and when. */
export function placeWords(settings: ModelSettings, service: string, account: string, put: Put): readonly BilingualCopy[] {
  if (serviceNamed(settings, service)?.accounts.some(({ name, enabled }) => name === account && !enabled)) {
    return [{ ko: '이 계정은 꺼져 있습니다. 켜야 Keeper가 씁니다.', en: 'This account is off. Keepers use it once it is on.' }]
  }
  const { orders, jobs, seats } = callersIn(settings, account)
  const rank = rankWords(settings, service, account)
  const names = quotedNames(orders.map(same))
  const others = quotedNames([...jobs.map((job) => jobWords(job).name), ...seats.map((seat) => seatWords(seat).name)])
  const number = orders.length === 1 ? stepNumber(settings, account, put) : null
  const called = (): BilingualCopy => {
    if (put?.kind === 'begin') {
      return rank
        ? { ko: `첫 순서 「${FIRST_ORDER}」을 만들었습니다. 모든 Keeper가 그 순서를 씁니다.`, en: `Made the first order, “${FIRST_ORDER}”. Every Keeper uses it.` }
        : { ko: `첫 순서 「${FIRST_ORDER}」을 만들었습니다. 모든 Keeper가 이 계정을 씁니다.`, en: `Made the first order, “${FIRST_ORDER}”. Every Keeper uses this account.` }
    }
    if (orders.length === 0) {
      return { ko: '아직 이 계정을 호출하는 순서가 없습니다. 순서에 넣어야 Keeper가 씁니다.', en: 'No order calls this account yet. Keepers use it once it is in one.' }
    }
    return number === null
      ? { ko: `${names.ko} 순서가 이 계정도 씁니다.`, en: `${names.en} ${orders.length === 1 ? 'uses' : 'use'} this account too.` }
      : {
          ko: `${names.ko} 순서의 ${number}번입니다. 앞의 모델이 ${number === 2 ? '' : '모두 '}안 되면 호출합니다.`,
          en: `It is number ${number} in ${names.en}, called when ${number === 2 ? 'the one before it cannot' : 'none of those before it can'} answer.`,
        }
  }
  return [
    called(),
    ...(rank && orders.length > 0 ? [rank] : []),
    ...(jobs.length + seats.length > 0 ? [{ ko: `이 계정도 쓰는 다른 곳: ${others.ko}`, en: `Also used by ${others.en}` }] : []),
  ]
}
