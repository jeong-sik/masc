/**
 * The accounts of one attached service in a Keeper's settings.
 *
 * A Keeper can hold several accounts of a service, such as `default` and `work`. Each account is a chip with its
 * tool count, or why its tool list does not read, and its own refresh and detach. A new account is named in a
 * small form before its login window opens; the name is the operator's word for the account, since masc does not
 * learn which real account the browser signed in as.
 */

import { useEffect, useId, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import type { KeeperAttachedAccount } from './types'
import './keeper-identity-accounts.css'

/** The server's name rule: lowercase letters, digits and `-`, 1 to 24 characters, the first not `-`. */
const ACCOUNT_NAME = /^[a-z0-9][a-z0-9-]{0,23}$/

/** Why a typed account name cannot be used, or null when it can. */
export function accountNameProblem(name: string): string | null {
  if (name === '') return '계정 이름을 적어 주세요.'
  if (!ACCOUNT_NAME.test(name)) return '영문 소문자, 숫자, -로 24자까지 적어 주세요. 첫 글자는 영문 소문자나 숫자입니다.'
  return null
}

export interface IdentityAccountChipsProps {
  readonly providerLabel: string
  readonly accounts: readonly KeeperAttachedAccount[]
  /** Without it the chips only show the accounts. */
  readonly actions?: {
    /**
     * The account whose refresh or detach is under way. Every button waits for it, staying focusable: a disabled
     * button drops the focus to the page, and the focus could not then come back after the chip goes.
     */
    readonly busy: string | null
    readonly onRefresh: (account: string) => void
    readonly onDetach: (account: string) => void
  }
}

export function IdentityAccountChips({ providerLabel, accounts, actions }: IdentityAccountChipsProps): ReactElement {
  return html`
    <ul className="kp-identity-accounts" aria-label=${`${providerLabel} 계정`}>
      ${accounts.map(entry => html`
        <li key=${entry.account} className="kp-identity-account" data-state=${entry.kind}>
          <span className="kp-identity-account-name">${entry.account}</span>
          <span className="kp-identity-account-note">
            ${entry.kind === 'held' ? `· 도구 ${entry.toolCount}개` : `· ⚠ ${entry.problem}`}
          </span>
          ${actions && html`
            <button
              type="button"
              className="btn-ghost"
              aria-disabled=${actions.busy !== null}
              aria-label=${`${providerLabel} ${entry.account} 계정 도구 갱신`}
              onClick=${() => { if (actions.busy === null) actions.onRefresh(entry.account) }}
            >
              갱신
            </button>
            <button
              type="button"
              className="kp-btn-danger"
              aria-disabled=${actions.busy !== null}
              aria-label=${`${providerLabel} ${entry.account} 계정 연결 해제`}
              onClick=${() => { if (actions.busy === null) actions.onDetach(entry.account) }}
            >
              해제
            </button>
          `}
        </li>
      `)}
    </ul>
  `
}

export interface AddIdentityAccountProps {
  /** For the opening button's `aria-controls`. */
  readonly id: string
  readonly providerLabel: string
  /**
   * Called inside the submit's click, so a login window it opens is not blocked. A name already held logs that
   * account in again.
   */
  readonly onLogin: (account: string) => void
  readonly onCancel: () => void
}

export function AddIdentityAccount({ id, providerLabel, onLogin, onCancel }: AddIdentityAccountProps): ReactElement {
  const [name, setName] = useState('')
  const input = useRef<HTMLInputElement>(null)
  // The form opens where its button asked for it; the name is the first thing to type.
  useEffect(() => { input.current?.focus() }, [])
  const [problem, setProblem] = useState<string | null>(null)
  const inputId = useId()
  const hintId = useId()
  const problemId = useId()
  return html`
    <form
      id=${id}
      className="kp-identity-account-add"
      aria-label=${`${providerLabel} 계정 추가`}
      onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        const typed = name.trim()
        const found = accountNameProblem(typed)
        setProblem(found)
        if (found === null) onLogin(typed)
      }}
    >
      <label htmlFor=${inputId}>계정 이름</label>
      <input
        ref=${input}
        id=${inputId}
        className="ap-input"
        value=${name}
        placeholder="work"
        autoComplete="off"
        spellCheck=${false}
        aria-invalid=${problem !== null}
        aria-describedby=${problem !== null ? `${hintId} ${problemId}` : hintId}
        onInput=${(event: SyntheticEvent<HTMLInputElement>) => {
          setName(event.currentTarget.value)
          setProblem(null)
        }}
      />
      <span id=${hintId} className="kp-identity-account-hint">
        로그인 창에서 고르는 계정에 붙일 이름입니다. 예: work, home
      </span>
      ${problem !== null && html`<span id=${problemId} className="kp-identity-account-problem" role="alert">${problem}</span>`}
      <div className="ap-service-actions">
        <button type="submit" className="btn-primary">로그인</button>
        <button type="button" className="btn-ghost" onClick=${onCancel}>취소</button>
      </div>
    </form>
  `
}
