/** Why an account was not connected, or did not list its models: the reasons only these two have, besides those of a save. */

import { isRecord } from '../../../lib/type-guards'
import type { ModelSettings } from '../model-types'
import { reasonsOf } from '../refusal-reasons'
import { readRefusals, type Refusal } from '../refusals'
import { accountName, say } from '../words'

export type ConnectRefusal =
  | Refusal
  /** The login, the key or the address belongs to an account that is here already. */
  | { readonly code: 'already_connected'; readonly account: string }
  /** A program, a variable or a login that the server found when the window opened is gone. */
  | { readonly code: 'not_on_this_computer'; readonly missing: string }
  | { readonly code: 'not_a_model_server'; readonly detail: string }
  | { readonly code: 'login_not_finished' | 'not_a_key' | 'key_refused' }

function readOwn(raw: Readonly<Record<string, unknown>>): ConnectRefusal | null {
  switch (raw.code) {
    case 'already_connected':
      return typeof raw.account === 'string' ? { code: raw.code, account: raw.account } : null
    case 'not_on_this_computer':
      return typeof raw.missing === 'string' ? { code: raw.code, missing: raw.missing } : null
    case 'not_a_model_server':
      return typeof raw.detail === 'string' ? { code: raw.code, detail: raw.detail } : null
    case 'login_not_finished':
    case 'not_a_key':
    case 'key_refused':
      return { code: raw.code }
    default:
      return null
  }
}

/** The refusals of a 400 answer. Like those of a save, one that cannot be read stands as the server's sentence. */
export function readConnectRefusals(body: unknown, sentence: string): readonly ConnectRefusal[] {
  const listed: readonly unknown[] = isRecord(body) && Array.isArray(body.refusals) ? body.refusals : []
  return listed.flatMap((raw): readonly ConnectRefusal[] => {
    const own = isRecord(raw) ? readOwn(raw) : null
    return own ? [own] : readRefusals({ refusals: [raw] }, sentence)
  })
}

/** Whether another key would do: the field that holds it is where the person puts it right. */
export function isOfTheKey({ code }: ConnectRefusal): boolean {
  return code === 'not_a_key' || code === 'key_refused'
}

/** Whether the login itself was turned down, so that it takes a new one. */
export function isOfTheLogin({ code }: ConnectRefusal): boolean {
  return code === 'login_not_finished' || code === 'already_connected' || code === 'not_on_this_computer'
}

/** A reason of a save comes with the place it holds for. */
export function connectRefusalWords(refusal: ConnectRefusal, settings: ModelSettings): string {
  switch (refusal.code) {
    case 'already_connected': {
      const { ko, en } = accountName(settings, refusal.account)
      return say(`${ko} 계정으로 이미 연결돼 있습니다.`, `This is connected already, as the ${en}.`)
    }
    case 'login_not_finished':
      return say('로그인이 끝나지 않았습니다. 다시 로그인하세요.', 'The login did not finish. Sign in again.')
    case 'not_on_this_computer':
      return say(`이 컴퓨터에 없습니다: ${refusal.missing}`, `Not on this computer: ${refusal.missing}`)
    case 'not_a_key':
      return say('올바른 API 키 형식이 아닙니다. 키만 한 줄로 붙여 넣으세요.', 'Invalid API key format. Paste the key alone, on one line.')
    case 'key_refused':
      return say('서버가 키를 받아 주지 않습니다. 맞는 키를 넣으세요.', 'The server does not accept the key. Paste the right one.')
    case 'not_a_model_server':
      return say(`모델 서버로 응답하지 않습니다: ${refusal.detail}`, `It does not answer as a model server: ${refusal.detail}`)
    default:
      return reasonsOf({ kind: 'refused', refusals: [refusal], sent: null }, settings).join(' ')
  }
}
