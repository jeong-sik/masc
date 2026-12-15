/**
 * The account a Keeper's login at a service is under when nobody names one.
 * Some operations must send it explicitly to pin a selection.
 */
export const DEFAULT_ACCOUNT = 'default'

/** The server's name rule: lowercase letters, digits and `-`, 1 to 24 characters, the first not `-`. */
const ACCOUNT_NAME = /^[a-z0-9][a-z0-9-]{0,23}$/

/** Why a typed account name cannot be used, or null when it can. */
export function accountNameProblem(name: string): string | null {
  if (name === '') return '계정 이름을 적어 주세요.'
  if (!ACCOUNT_NAME.test(name)) return '영문 소문자, 숫자, -로 24자까지 적어 주세요. 첫 글자는 영문 소문자나 숫자입니다.'
  return null
}
