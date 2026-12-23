/**
 * What GET /api/v1/auth/provider-accounts says of one account, read the same
 * way by the two screens that show it: Account → 모델 계정 lists the
 * accounts, and the personal Keeper's model select names the models on them. Both read a key code and number an account here, so one account reads
 * the same on both.
 */

import { resolveCopy } from '../../lib/copy'

/** The codes lib/auth_preview.ml `key_code` writes for the key of a key account. */
const KEY_STATES = ['readable', 'key_missing', 'key_unreadable', 'not_looked_at'] as const

/** A key code; one this page does not know stays `unrecognised`. */
export type KeyState = typeof KEY_STATES[number] | 'unrecognised'

export function knownCode<T extends string>(codes: readonly T[], code: string): T | 'unrecognised' {
  return codes.find((c) => c === code) ?? 'unrecognised'
}

export function keyStateOf(code: string): KeyState {
  return knownCode(KEY_STATES, code)
}

export interface AccountPlace {
  readonly id: string
  readonly provider: string
  readonly kind: 'login' | 'key'
}

/** An account's place among the accounts of its provider and kind. */
export interface AccountNumber {
  /** Counted from 1 in the order the list gives the accounts. */
  readonly number: number
  /** How many accounts share the provider and kind. */
  readonly among: number
}

/** The number of each account, by id. A repeated key POST makes a second
    account of the same provider and kind (lib/server/server_key_account.mli),
    and the two rows read alike without it. Both screens count from the one
    list the server sends, so an account carries one number on both. */
export function accountNumbers(accounts: readonly AccountPlace[]): ReadonlyMap<string, AccountNumber> {
  return new Map(accounts.map((account) => {
    const same = accounts.filter((other) => other.provider === account.provider && other.kind === account.kind)
    return [account.id, { number: same.indexOf(account) + 1, among: same.length }]
  }))
}

/** What a check asked of a model, by name. Two of one model can stand on an
    account, so an effort or a switch the person chose is part of the name. */
export function askedName({ model, effort, thinking }: {
  readonly model: string
  readonly effort: string | null
  readonly thinking: boolean | null
}): string {
  if (effort !== null) return `${model} ${effort}`
  if (thinking === null) return model
  return thinking
    ? resolveCopy({ ko: `${model} 생각 켬`, en: `${model} thinking on` })
    : resolveCopy({ ko: `${model} 생각 끔`, en: `${model} thinking off` })
}

/** Why no model of an account can be called once its service left the settings. */
export function serviceGoneWords(): string {
  return resolveCopy({ ko: '이 계정의 서비스가 이 서버의 설정에서 빠졌습니다.', en: 'The service of this account is no longer set up on this server.' })
}

export function accountNumberWord(number: number): string {
  return resolveCopy({ ko: `${number}번 계정`, en: `account ${number}` })
}
