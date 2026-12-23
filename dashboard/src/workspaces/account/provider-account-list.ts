/**
 * The person's connected provider accounts, one row each, for one decision:
 * which account to sign in to again or to remove. A login account signs in
 * again; a key account is removed and connected anew. A row names the account by its provider and how it connects, with
 * its number when another account shares both, and says what stopped on it
 * when something did (lib/auth_preview.ml,
 * `provider_accounts`). The list carries no check result, so a row with
 * nothing stopped on it says nothing about whether the account answers.
 */

import './account-ux.css'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { useState, type ReactElement, type SyntheticEvent } from 'react'
import {
  accountNumberWord,
  accountNumbers,
  keyStateOf,
  knownCode,
  type AccountNumber,
  type KeyState,
} from '../provider-credentials/account-facts'
import type { MultiAccountIntegration, MultiAccountProviderAccount } from '../runtime/types'

const ACCOUNT_KINDS = ['login', 'key'] as const
/** The codes lib/auth_preview.ml writes (`removal_code`, `start_given_up`). */
const REMOVAL_STOPS = ['start_given_up', 'key_not_removed', 'home_not_removed'] as const
const REPLACEMENT_STOPS = ['start_given_up'] as const

type AccountKind = typeof ACCOUNT_KINDS[number]
type RemovalStop = typeof REMOVAL_STOPS[number] | 'unrecognised'
type ReplacementStop = typeof REPLACEMENT_STOPS[number] | 'unrecognised'
type KeyTrouble = Exclude<KeyState, 'readable'>

/** What stopped on an account, or what is wrong with its key. A code this
    page does not know is kept apart as `unrecognised`. */
type AccountTrouble =
  | { readonly kind: 'removal'; readonly stop: RemovalStop }
  | { readonly kind: 'replacement'; readonly stop: ReplacementStop }
  | { readonly kind: 'key'; readonly key: KeyTrouble }

/** The server sends at most one of these: a removal shows over a replacement
    (lib/auth/authz_provider_account.mli, `blocked`). */
function accountTrouble(acc: MultiAccountProviderAccount): AccountTrouble | null {
  if (acc.removal) return { kind: 'removal', stop: knownCode(REMOVAL_STOPS, acc.removal) }
  if (acc.replacement) return { kind: 'replacement', stop: knownCode(REPLACEMENT_STOPS, acc.replacement) }
  if (!acc.key) return null
  const key = keyStateOf(acc.key)
  return key === 'readable' ? null : { kind: 'key', key }
}

function removalWords(stop: RemovalStop): string {
  switch (stop) {
    case 'start_given_up':
      return resolveCopy({ ko: '제거가 중간에 중단되었습니다.', en: 'The removal stopped halfway.' })
    case 'key_not_removed':
      return resolveCopy({ ko: '키가 남아 있어 제거가 완료되지 않았습니다.', en: 'The removal is not done: the key is still there.' })
    case 'home_not_removed':
      return resolveCopy({ ko: '계정 파일이 남아 있어 제거가 완료되지 않았습니다.', en: 'The removal is not done: files of the account are still there.' })
    case 'unrecognised':
      return resolveCopy({ ko: '제거가 완료되지 않았습니다.', en: 'The removal is not done.' })
  }
}

function replacementWords(stop: ReplacementStop): string {
  switch (stop) {
    case 'start_given_up':
      return resolveCopy({ ko: '키 교체가 중간에 중단되었습니다.', en: 'Replacing the key stopped halfway.' })
    case 'unrecognised':
      return resolveCopy({ ko: '키 교체가 완료되지 않았습니다.', en: 'Replacing the key is not done.' })
  }
}

function keyWords(key: KeyTrouble): string {
  switch (key) {
    case 'key_missing':
      return resolveCopy({ ko: '키 파일이 없습니다.', en: 'The key file is missing.' })
    case 'key_unreadable':
      return resolveCopy({ ko: '키 파일을 읽을 수 없습니다.', en: 'The key file cannot be read.' })
    case 'not_looked_at':
      return resolveCopy({ ko: '키 파일을 확인하지 못했습니다.', en: 'The key file was not checked.' })
    case 'unrecognised':
      return resolveCopy({ ko: '키 상태를 알 수 없습니다.', en: 'The state of the key is not known.' })
  }
}

function troubleWords(trouble: AccountTrouble): string {
  switch (trouble.kind) {
    case 'removal':
      return removalWords(trouble.stop)
    case 'replacement':
      return replacementWords(trouble.stop)
    case 'key':
      return keyWords(trouble.key)
  }
}

function kindWord(kind: AccountKind): string {
  switch (kind) {
    case 'login':
      return resolveCopy({ ko: '로그인', en: 'Sign-in' })
    case 'key':
      return resolveCopy({ ko: 'API 키', en: 'API key' })
  }
}

/** What the page calls an account: its provider's name, or the provider's
    id when the integrations were not read. */
export function accountName(integrationId: string, integrations: readonly MultiAccountIntegration[]): string {
  return integrations.find((i) => i.integration_id === integrationId)?.display_name ?? integrationId
}

function refOf(acc: MultiAccountProviderAccount): string | undefined {
  return acc.provider_account_id ?? acc.account_ref ?? acc.id
}

/** Each account's number among the accounts of its provider and kind, by ref. */
export function accountNumbersOf(accounts: readonly MultiAccountProviderAccount[]): ReadonlyMap<string, AccountNumber> {
  return accountNumbers(accounts.flatMap((acc) => {
    const id = refOf(acc)
    const provider = acc.integration_id ?? acc.provider
    const kind = ACCOUNT_KINDS.find((k) => k === acc.kind)
    return id === undefined || provider === undefined || kind === undefined ? [] : [{ id, provider, kind }]
  }))
}

/** The number to show: only when another account shares the provider and kind. */
function shownNumber(number: AccountNumber | undefined): number | null {
  return number !== undefined && number.among > 1 ? number.number : null
}

/** What a message calls an account, ending in 계정: its provider's name, and
    its number when another account shares its provider and kind. */
export function accountPhrase(name: string, number: AccountNumber | undefined): string {
  const shown = shownNumber(number)
  return shown === null ? resolveCopy({ ko: `${name} 계정`, en: `${name} account` }) : `${name} ${accountNumberWord(shown)}`
}

/** The model the server lists first for checking an account of the provider. */
export function listedModel(integrationId: string, integrations: readonly MultiAccountIntegration[]): string | null {
  return integrations.find((i) => i.integration_id === integrationId)?.models[0] ?? null
}

export function providerAccountRefOf(acc: MultiAccountProviderAccount, fallback: string): string {
  return refOf(acc) ?? fallback
}

export function providerAccountSearchFields(
  acc: MultiAccountProviderAccount,
  integrations: readonly MultiAccountIntegration[],
  fallbackId: string,
): readonly (string | null | undefined)[] {
  const pid = acc.integration_id ?? acc.provider ?? acc.provider_account_id ?? acc.id ?? fallbackId
  const kind = ACCOUNT_KINDS.find((k) => k === acc.kind) ?? null
  const trouble = accountTrouble(acc)
  return [
    pid,
    accountName(pid, integrations),
    acc.provider_account_id,
    acc.account_ref,
    acc.id,
    kind,
    kind === null ? null : kindWord(kind),
    trouble === null ? null : troubleWords(trouble),
  ]
}

export interface ProviderAccountListProps {
  readonly accounts: readonly MultiAccountProviderAccount[]
  readonly integrations: readonly MultiAccountIntegration[]
  readonly cursorRef?: string | null
  readonly onVerify: (integrationId: string, providerAccountId: string | undefined, model: string) => void
  readonly onLogin: (integrationId: string) => void
  readonly onRemove: (accountRef: string, integrationId: string) => void
}

export function ProviderAccountList({ accounts, integrations, cursorRef = null, onVerify, onLogin, onRemove }: ProviderAccountListProps): ReactElement {
  // The row whose check is being set up, and the model it will be checked against.
  const [checking, setChecking] = useState<{ readonly ref: string; readonly model: string } | null>(null)
  const numbers = accountNumbersOf(accounts)
  return html`
    <div className="ap-provider-list">
      ${accounts.map((acc, i) => {
        const pid = acc.integration_id ?? acc.provider ?? acc.provider_account_id ?? acc.id ?? `acct-${i}`
        const ref = refOf(acc) ?? pid
        const kind = ACCOUNT_KINDS.find((k) => k === acc.kind) ?? null
        const number = shownNumber(numbers.get(ref))
        const trouble = accountTrouble(acc)
        const draft = checking !== null && checking.ref === ref ? checking.model : null
        return html`
          <div
            key=${ref}
            className="ap-provider-row"
            data-testid="provider-account-row"
            data-provider-account-ref=${ref}
            data-kbd-cursor=${cursorRef === ref ? 'true' : undefined}
          >
            <div>
              <div className="ap-provider-row-name">${accountName(pid, integrations)}</div>
              ${(kind !== null || trouble !== null) && html`
                <div className="ap-provider-row-meta">
                  ${kind !== null && kindWord(kind)}
                  ${number !== null && ` · ${accountNumberWord(number)}`}
                  ${kind !== null && trouble !== null && ' · '}
                  ${trouble !== null && html`<span className="ap-provider-row-trouble">${troubleWords(trouble)}</span>`}
                </div>
              `}
            </div>
            <div className="ap-provider-row-actions">
              ${draft === null && html`
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => setChecking({ ref, model: listedModel(pid, integrations) ?? '' })}
                >${resolveCopy({ ko: '검증', en: 'Check' })}</button>
              `}
              ${acc.kind === 'login' && html`
                <button type="button" className="btn-ghost" onClick=${() => onLogin(pid)}>${resolveCopy({ ko: '다시 로그인', en: 'Sign in again' })}</button>
              `}
              ${acc.kind !== 'login' && html`
                <button type="button" className="btn-ghost ap-provider-row-remove" onClick=${() => onRemove(ref, pid)}>${resolveCopy({ ko: '제거', en: 'Remove' })}</button>
              `}
            </div>
            ${draft !== null && html`
              <form
                className="ap-provider-verify-form"
                onSubmit=${(ev: SyntheticEvent) => {
                  ev.preventDefault()
                  const model = draft.trim()
                  if (!model) return
                  setChecking(null)
                  onVerify(pid, acc.provider_account_id ?? acc.account_ref, model)
                }}
              >
                <span className="ap-provider-verify-label">검증할 모델</span>
                <input
                  type="text"
                  aria-label="검증할 모델"
                  placeholder="모델 이름"
                  value=${draft}
                  onInput=${(e: SyntheticEvent<HTMLInputElement>) => setChecking({ ref, model: e.currentTarget.value })}
                  className="ap-input mono ap-provider-verify-model"
                />
                <button type="submit" className="btn-primary" disabled=${!draft.trim()}>검증하기</button>
                <button type="button" className="btn-ghost" onClick=${() => setChecking(null)}>닫기</button>
              </form>
            `}
          </div>
        `
      })}
    </div>
  `
}
