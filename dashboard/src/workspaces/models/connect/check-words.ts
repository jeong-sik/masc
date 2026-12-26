/** What came of a question to a step, said. The Models screen says it of an order and an account as the window does. */

import type { BilingualCopy } from '../../../lib/copy'
import type { ModelService, ModelSettings } from '../model-types'
import { refusalWords } from '../refusal-words'
import type { Asked as Credential, Tone } from '../standing-words'
import type { Silence, StepAnswer } from './check-steps'

export interface Verdict {
  readonly tone: Tone
  readonly short: BilingualCopy
  /** Said below it, each as a line of its own. */
  readonly more: readonly BilingualCopy[]
  /** Whether signing in again, or another key, may help. */
  readonly mayGetIn: boolean
}

/** What was asked. The service answers for itself which of its accounts were used up, so its kind decides some of the words. */
export interface Asked {
  readonly model: string
  readonly service: { readonly label: string; readonly kind: ModelService['kind'] }
  /** What the account is let in by. */
  readonly credential: Credential
  /** Whether an order calls the account, so that its model can be changed there. */
  readonly isInOrder: boolean
}

export const same = (text: string): BilingualCopy => ({ ko: text, en: text })

const NO_ANSWER: BilingualCopy = { ko: '응답이 없습니다', en: 'No answer' }

export const ASKING: Verdict = { tone: 'off', short: { ko: '묻는 중입니다', en: 'Asking' }, more: [], mayGetIn: false }

/** Nothing was asked of the account. */
export const notAsked = (message = ''): Verdict => ({
  tone: 'off',
  short: { ko: '물어보지 못했습니다', en: 'Not asked' },
  more: message === '' ? [{ ko: '다시 눌러 주세요.', en: 'Press again.' }] : [same(message)],
  mayGetIn: false,
})

/** Nothing it said reached this page. The request may have been cut off on its way there or back. */
export const NOT_HEARD: Verdict = {
  tone: 'off',
  short: { ko: '응답을 받지 못했습니다', en: 'No answer arrived' },
  more: [{ ko: '이미 물었을 수 있습니다.', en: 'The model may have been asked already.' }],
  mayGetIn: false,
}

/** A program turned the account away. The server does not say whether anybody was ever signed in to it. One can also go by a key or a variable. */
const letInAgain = (credential: Credential): Verdict => noAnswer([credential === 'login'
  ? { ko: '로그인이 필요합니다.', en: 'You need to sign in.' }
  : { ko: '이 계정이 거절됐습니다.', en: 'This account was refused.' }], true)

/** Said as no answer, unless `over` says otherwise. */
function noAnswer(more: readonly BilingualCopy[], mayGetIn: boolean, over: Partial<Verdict> = {}): Verdict {
  return { tone: 'bad', short: NO_ANSWER, more, mayGetIn, ...over }
}

function silent(why: Silence, { model, service, credential, isInOrder }: Asked, message: string): Verdict {
  switch (why) {
    case 'client_not_started':
      return noAnswer([{ ko: `이 컴퓨터에 ${service.label} 프로그램이 없습니다. 먼저 설치하세요.`, en: `${service.label} is not on this computer. Install it first.` }], false)
    case 'client_not_authenticated':
      return letInAgain(credential)
    // A program refuses the model when nobody is signed in to it; a server that takes the key means what it says.
    case 'provider_auth_refused':
      return service.kind === 'CLIENT'
        ? letInAgain(credential)
        : noAnswer([{ ko: '이 계정으로는 이 모델을 호출할 권한이 없습니다.', en: 'This account has no right to call this model.' }, same(message)], true)
    case 'missing_credential':
    case 'invalid_credential':
    case 'key_refused':
      return noAnswer([{ ko: '서버가 키를 받아 주지 않습니다. 키를 교체하세요.', en: 'The server does not accept the key. Replace it.' }], true)
    case 'quota_exhausted':
    case 'rate_limited':
      return noAnswer([{ ko: '연결은 됐습니다. 한도가 돌아오면 다시 호출합니다.', en: 'It is connected, and is called again once the allowance is back.' }], false, {
        tone: 'rest',
        short: { ko: '지금은 한도를 다 썼습니다', en: 'Its allowance is used up right now' },
      })
    case 'model_not_found':
      return noAnswer([
        { ko: `이 계정으로는 ${model} 모델을 호출할 수 없습니다.`, en: `This account cannot call ${model}.` },
        ...(isInOrder ? [{ ko: '순서 카드에서 다른 모델로 바꾸세요.', en: 'Change it to another model on the card of its order.' }] : []),
      ], false)
    case 'provider_unreachable':
      return noAnswer([{ ko: '서버에 닿지 못했습니다.', en: 'Its server could not be reached.' }], true)
    case 'timed_out':
      return noAnswer([{
        ko: '2분 안에 응답하지 않았습니다. 다른 응답을 만드는 중일 수 있습니다.',
        en: 'It did not answer within 2 minutes. It may be busy with another answer.',
      }], false, { tone: 'rest' })
    case 'tool_not_called':
    case 'tool_result_not_consumed':
      return noAnswer([{
        ko: '응답은 왔는데 도구를 쓰지 못했습니다. 이 모델은 Keeper가 쓰기 어렵습니다.',
        en: 'It answered, but could not use a tool. A Keeper will have trouble with it.',
      }], false, { short: { ko: '도구를 못 썼습니다', en: 'Used no tool' } })
    case 'check_not_started':
      return notAsked()
  }
}

export function verdictOf(answer: StepAnswer, asked: Asked, settings: ModelSettings): Verdict {
  switch (answer.kind) {
    case 'answered': {
      const took = answer.seconds.toFixed(1)
      return {
        tone: 'ok',
        short: { ko: `${took}초 만에 응답했습니다`, en: `Answered in ${took} s` },
        more: answer.model !== null && answer.model !== asked.model
          ? [{ ko: `응답한 모델은 ${answer.model}입니다.`, en: `The model that answered is ${answer.model}.` }]
          : [],
        mayGetIn: false,
      }
    }
    case 'silent':
      return answer.why === null
        ? noAnswer([answer.message, answer.detail].flatMap((line) => (line ? [same(line)] : [])), true)
        : silent(answer.why, asked, answer.message)
    case 'unasked':
      return {
        tone: 'bad',
        short: { ko: '호출할 수 없습니다', en: 'Cannot be called' },
        more: answer.refusals.map((refusal) => refusalWords(refusal, settings)).filter((line) => line.ko !== ''),
        mayGetIn: false,
      }
  }
}
