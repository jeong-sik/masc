/**
 * The person's connected provider accounts, one row each, for one decision:
 * which account to sign in to again or to remove. A login account signs in
 * again (Re-auth); a key account is removed and connected anew, so it has no
 * Re-auth. A row names the account by its provider and how it connects, with
 * its number when another account shares both, and says what stopped on it
 * when something did (lib/auth_preview.ml,
 * `provider_accounts`). The list carries no check result, so a row with
 * nothing stopped on it says nothing about whether the account answers.
 */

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
      return '제거가 중간에 멈췄어요.'
    case 'key_not_removed':
      return '키가 남아 있어서 제거가 끝나지 않았어요.'
    case 'home_not_removed':
      return '계정 파일이 남아 있어서 제거가 끝나지 않았어요.'
    case 'unrecognised':
      return '제거가 끝나지 않았어요.'
  }
}

function replacementWords(stop: ReplacementStop): string {
  switch (stop) {
    case 'start_given_up':
      return '키 바꾸기가 중간에 멈췄어요.'
    case 'unrecognised':
      return '키 바꾸기가 끝나지 않았어요.'
  }
}

function keyWords(key: KeyTrouble): string {
  switch (key) {
    case 'key_missing':
      return '키 파일이 없어요.'
    case 'key_unreadable':
      return '키 파일을 읽을 수 없어요.'
    case 'not_looked_at':
      return '키 파일을 확인하지 못했어요.'
    case 'unrecognised':
      return '키 상태를 알 수 없어요.'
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
      return '로그인'
    case 'key':
      return 'API 키'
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
  return shown === null ? `${name} 계정` : `${name} ${accountNumberWord(shown)}`
}

/** The model the server lists first for checking an account of the provider. */
export function listedModel(integrationId: string, integrations: readonly MultiAccountIntegration[]): string | null {
  return integrations.find((i) => i.integration_id === integrationId)?.models[0] ?? null
}

export interface ProviderAccountListProps {
  readonly accounts: readonly MultiAccountProviderAccount[]
  readonly integrations: readonly MultiAccountIntegration[]
  readonly onVerify: (integrationId: string, providerAccountId: string | undefined, model: string) => void
  readonly onLogin: (integrationId: string) => void
  readonly onRemove: (accountRef: string, integrationId: string) => void
}

export function ProviderAccountList({ accounts, integrations, onVerify, onLogin, onRemove }: ProviderAccountListProps): ReactElement {
  // The row whose check is being set up, and the model it will be checked against.
  const [checking, setChecking] = useState<{ readonly ref: string; readonly model: string } | null>(null)
  const numbers = accountNumbersOf(accounts)
  return html`
    <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
      ${accounts.map((acc, i) => {
        const pid = acc.integration_id ?? acc.provider ?? acc.provider_account_id ?? acc.id ?? `acct-${i}`
        const ref = refOf(acc) ?? pid
        const kind = ACCOUNT_KINDS.find((k) => k === acc.kind) ?? null
        const number = shownNumber(numbers.get(ref))
        const trouble = accountTrouble(acc)
        const draft = checking !== null && checking.ref === ref ? checking.model : null
        return html`
          <div key=${ref} data-testid="provider-account-row" style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', padding: 'var(--sp-2)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)', flexWrap: 'wrap' }}>
            <div>
              <div style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }}>${accountName(pid, integrations)}</div>
              ${(kind !== null || trouble !== null) && html`
                <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                  ${kind !== null && kindWord(kind)}
                  ${number !== null && ` · ${accountNumberWord(number)}`}
                  ${kind !== null && trouble !== null && ' · '}
                  ${trouble !== null && html`<span style=${{ color: 'var(--warn-fg)' }}>${troubleWords(trouble)}</span>`}
                </div>
              `}
            </div>
            <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
              ${draft === null && html`
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => setChecking({ ref, model: listedModel(pid, integrations) ?? '' })}
                >검증</button>
              `}
              ${acc.kind === 'login' && html`
                <button type="button" className="btn-ghost" onClick=${() => onLogin(pid)}>Re-auth</button>
              `}
              ${acc.kind !== 'login' && html`
                <button type="button" className="btn-ghost" onClick=${() => onRemove(ref, pid)} style=${{ color: 'var(--err-fg)' }}>제거</button>
              `}
            </div>
            ${draft !== null && html`
              <form
                style=${{ flexBasis: '100%', display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}
                onSubmit=${(ev: SyntheticEvent) => {
                  ev.preventDefault()
                  const model = draft.trim()
                  if (!model) return
                  setChecking(null)
                  onVerify(pid, acc.provider_account_id ?? acc.account_ref, model)
                }}
              >
                <span style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>검증할 모델</span>
                <input
                  type="text"
                  aria-label="검증할 모델"
                  placeholder="모델 이름"
                  value=${draft}
                  onInput=${(e: SyntheticEvent<HTMLInputElement>) => setChecking({ ref, model: e.currentTarget.value })}
                  className="mono"
                  style=${{ flex: '1 1 200px', minWidth: 0, minHeight: 'var(--btn-h, 32px)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)', fontSize: 'var(--fs-12)' }}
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
