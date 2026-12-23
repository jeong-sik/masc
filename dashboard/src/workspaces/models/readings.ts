/** Reads the numbers a person types. */

import { readTokens, say } from './words'

/** `says` is what is wrong with the text. It is `null` while there is nothing to say yet, as with an empty field. */
export type Reading<T> = { readonly ok: true; readonly value: T } | { readonly ok: false; readonly says: string | null }

export function readCount(text: string): Reading<number> {
  const count = Number(text.trim())
  if (text.trim() === '') return { ok: false, says: null }
  return Number.isInteger(count) && count > 0
    ? { ok: true, value: count }
    : { ok: false, says: say('1 이상인 수를 적어 주세요.', 'Write a whole number from 1 up.') }
}

/** How long an answer may be, in tokens. */
export function readLength(text: string): Reading<number> {
  const tokens = readTokens(text)
  if (tokens !== null) return { ok: true, value: tokens }
  return { ok: false, says: text.trim() === '' ? null : say('8k, 16000 처럼 적어 주세요.', 'Write it like 8k or 16000.') }
}

/** What stands under the field of that length, by the limit there is now. */
export function lengthNote(limit: number | null): string {
  const what = say('한 번 부를 때 받는 가장 긴 답입니다. 토큰으로 셉니다.', 'The longest answer one call may give, in tokens.')
  const how = limit === null
    ? say('8k 처럼 적으세요.', 'Write it like 8k.')
    : say('비우면 모델에 맡깁니다.', 'Leave it empty to leave it to the model.')
  return `${what} ${how}`
}
