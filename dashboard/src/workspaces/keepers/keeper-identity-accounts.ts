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
import { OAuthRegistrationChoice, useRegistrationChoice } from '../../components/common/oauth-client'
import { formatTimestampKo } from '../../lib/format-time'
import { DEFAULT_ACCOUNT, accountNameProblem } from '../../lib/oauth-account'
import { appSetupNeeded, loginApp, type OAuthProviderApp } from '../../lib/oauth-provider-apps'
import { KeeperSharePicker, chosenForLogin, useShareChoices } from './keeper-share-picker'
import { heldUnderAnyAccount } from '../../components/common/oauth-service-list'
import type { KeeperAttachedAccount, KeeperAttachedProvider } from './types'
import './keeper-identity-accounts.css'

/** Which app a login would use: its own, `default`'s, or one to check first. */
export type AppNote = 'own' | 'default' | 'check' | 'default_check'

export const APP_NOTE_TEXT: Readonly<Record<AppNote, string>> = {
  own: '자기 앱',
  default: 'default 앱',
  check: '앱 확인 필요',
  default_check: 'default 앱 확인 필요',
}

/**
 * Which operator app an account logs in with, when that is worth saying: its own, or the `default` account's when it
 * has none. A login stops on an app that does not read, so that is said too, and so is a list of apps that could not
 * be read whole ([appsProblem]): an account missing from it may still have an app of its own. Null when neither has
 * an app on file, where discovery determines how MASC identifies itself.
 */
export function appNoteFor(apps: readonly OAuthProviderApp[], account: string, appsProblem?: string): AppNote | null {
  const app = loginApp(apps, account, appsProblem)
  if (!app || app.state === 'none') return null
  const own = app.account === account
  if (app.state !== 'on_file') return own ? 'check' : 'default_check'
  return account === DEFAULT_ACCOUNT ? null : own ? 'own' : 'default'
}

/** Account names worth offering when an app is filed: the attached accounts, then those with an app. */
export function accountChoicesOf(provider: {
  readonly accounts: readonly KeeperAttachedAccount[]
  readonly apps: readonly OAuthProviderApp[]
}): readonly string[] {
  return [...new Set([DEFAULT_ACCOUNT, ...provider.accounts.map(entry => entry.account), ...provider.apps.map(app => app.account)])]
}

export interface IdentityAccountChipsProps {
  readonly providerLabel: string
  readonly accounts: readonly KeeperAttachedAccount[]
  /** The service's operator apps, to say which one each account logs in with. */
  readonly apps?: readonly OAuthProviderApp[]
  /** Why the apps could not be listed whole. */
  readonly appsProblem?: string
  /** How many Keepers use the login of an account together; null when the account is this Keeper's alone. */
  readonly sharedBy?: (account: string) => number | null
  /** Without it the chips only show the accounts. */
  readonly actions?: {
    /**
     * The account whose refresh or detach is under way. Every button waits for it, staying focusable: a disabled
     * button drops the focus to the page, and the focus could not then come back after the chip goes.
     */
    readonly busy: string | null
    readonly onRefresh: (account: string) => void
    readonly onDetach: (account: string) => void
    /** Logs the account in again. Called inside the click, so its window is not blocked. */
    readonly onLogin: (account: string) => void
    /** Offers the account's login to other Keepers; null where that cannot be done. */
    readonly onShare: (account: string) => (() => void) | null
  }
}

function chipAppNote(apps: readonly OAuthProviderApp[], account: string, appsProblem?: string) {
  const note = appNoteFor(apps, account, appsProblem)
  return note !== null && html`
    <span className="kp-identity-account-note" data-note="app" data-app=${note}>· ${APP_NOTE_TEXT[note]}</span>
  `
}

export function IdentityAccountChips({ providerLabel, accounts, apps = [], appsProblem, sharedBy, actions }: IdentityAccountChipsProps): ReactElement {
  const chip = (entry: KeeperAttachedAccount) => {
    const users = sharedBy?.(entry.account) ?? null
    const share = actions?.onShare(entry.account) ?? null
    return html`
        <li key=${entry.account} className="kp-identity-account" data-state=${entry.loginEndedAt !== undefined ? 'ended' : entry.kind}>
          <span className="kp-identity-account-name">${entry.account}</span>
          <span className="kp-identity-account-note">
            ${entry.kind === 'held' ? `· 도구 ${entry.toolCount}개` : `· ⚠ ${entry.problem}`}
          </span>
          ${entry.loginEndedAt !== undefined && html`
            <span className="kp-identity-account-note" data-note="ended">
              · ⚠ 다시 로그인 필요 · ${formatTimestampKo(entry.loginEndedAt)}부터
            </span>
          `}
          ${users !== null && html`<span className="kp-identity-account-note" data-note="shared">· Keeper ${users}명이 같이 씀</span>`}
          ${chipAppNote(apps, entry.account, appsProblem)}
          ${actions && entry.loginEndedAt !== undefined && html`
            <button
              type="button"
              className="btn-primary"
              aria-disabled=${actions.busy !== null}
              aria-label=${`${providerLabel} ${entry.account} 계정 다시 로그인`}
              onClick=${() => { if (actions.busy === null) actions.onLogin(entry.account) }}
            >
              다시 로그인
            </button>
          `}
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
            ${share !== null && html`
              <button
                type="button"
                className="btn-ghost"
                aria-disabled=${actions.busy !== null}
                aria-label=${`${providerLabel} ${entry.account} 계정 같이 쓰기`}
                onClick=${() => { if (actions.busy === null) share() }}
              >
                같이 쓰기
              </button>
            `}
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
      `
  }
  return html`<ul className="kp-identity-accounts" aria-label=${`${providerLabel} 계정`}>${accounts.map(chip)}</ul>`
}

export interface RevokeChoiceProps {
  readonly providerLabel: string
  readonly checked: boolean
  readonly onChange: (checked: boolean) => void
  /** The act that the choice goes with. */
  readonly when?: '해제할 때' | '지울 때'
  /** What the choice does not cover, said with either answer. */
  readonly limit?: string
}

/** Whether a detach, or deleting a shared login, also asks the service to revoke it. The hint says what the present choice leads to. */
export function RevokeChoice({ providerLabel, checked, onChange, when = '해제할 때', limit }: RevokeChoiceProps): ReactElement {
  const hintId = useId()
  return html`
    <div className="kp-identity-revoke">
      <label>
        <input
          type="checkbox"
          checked=${checked}
          aria-label=${`${providerLabel} ${when} 서비스에도 폐기 요청`}
          aria-describedby=${hintId}
          onChange=${(event: SyntheticEvent<HTMLInputElement>) => onChange(event.currentTarget.checked)}
        />
        ${when} 서비스에도 폐기 요청
      </label>
      ${checked
        ? html`<span id=${hintId} className="kp-identity-account-problem">같은 앱으로 로그인한 다른 Keeper도 끊길 수 있습니다.</span>`
        : html`<span id=${hintId} className="kp-identity-account-note">고르지 않으면 서비스에는 로그인이 남습니다.</span>`}
      ${limit !== undefined && html`<span className="kp-identity-account-note">${limit}</span>`}
    </div>
  `
}

/** What was typed in the form of an account. */
export interface AccountDraft {
  readonly name: string
  readonly shares: boolean
  readonly chosen: ReadonlySet<string>
  readonly registration?: string
}

export interface AddIdentityAccountProps {
  /** For the opening button's `aria-controls`. */
  readonly id: string
  readonly providerLabel: string
  /** The accounts the Keeper holds; naming one logs it in again. */
  readonly held: readonly string[]
  /** Why the held accounts could not be listed whole: then any name but those in [held] may be held too. */
  readonly heldProblem?: string
  /** The service's operator apps: names with an app come first, and the form says which app a name logs in with. */
  readonly apps?: readonly OAuthProviderApp[]
  readonly appsProblem?: string
  readonly registrationNames?: readonly string[]
  /** How many Keepers use the login of a held account together; null when it is this Keeper's alone. */
  readonly sharedBy?: (account: string) => number | null
  /** Where the login can be given to other Keepers as well. */
  readonly sharing?: {
    readonly provider: string
    readonly keeper: string
    /** The form was opened to log in for several Keepers: it starts with this name and the choice open. */
    readonly startWith?: string
  }
  /**
   * Called inside the submit's click, so a login window it opens is not blocked. A name already held logs that
   * account in again.
   */
  readonly onLogin: (account: string, registrationName?: string, shareWith?: readonly string[]) => void
  readonly onCancel: () => void
  /** What the form starts with, when it was typed before another service was shown. */
  readonly draft?: AccountDraft
  readonly onDraft?: (draft: AccountDraft) => void
}

/** Names with an app of their own that the Keeper does not hold yet: the accounts an operator readied for a login. */
export function readiedAccountsOf(held: readonly string[], apps: readonly OAuthProviderApp[]): readonly string[] {
  return apps
    .filter(app => app.state === 'on_file' && app.account !== DEFAULT_ACCOUNT && !held.includes(app.account))
    .map(app => app.account)
}

/**
 * A saved app still needs a login. Offer named apps directly when the
 * default cannot sign in. An incomplete account list could hide a login
 * that the new consent would replace, so keep the form's warning then.
 */
export function keeperLoginOptions(provider: KeeperAttachedProvider) {
  const held = heldUnderAnyAccount(provider)
  const setup = held ? undefined : appSetupNeeded(provider)
  const named = !held && provider.several_accounts ? readiedAccountsOf([], provider.apps) : []
  const known = provider.login_kept_here && provider.accounts_problem === undefined
  const readied = known && setup ? named : []
  const editAccount = setup?.state === 'none' && readied.length === 1 && !provider.apps_problem
    ? readied[0] : DEFAULT_ACCOUNT
  const promptSetup = setup?.state === 'problem' || (setup?.state === 'none' && !readied.length)
  const consentNeeded = !held && known && provider.app_requirement !== undefined
    && loginApp(provider.apps, DEFAULT_ACCOUNT)?.state === 'on_file'

  let form: { label: string; startWith?: string } | undefined
  if (provider.several_accounts) {
    if (held) form = { label: '계정 추가' }
    else if (known && named.length) form = { label: '다른 계정·공유' }
    else if (provider.login_kept_here && !setup) form = { label: '여러 Keeper로 로그인', startWith: DEFAULT_ACCOUNT }
    else if ((provider.login_kept_here && provider.apps_problem) || named.length) form = { label: '계정 추가' }
  }
  return { held, setup, readied, editAccount, promptSetup, consentNeeded, form }
}

export function AddIdentityAccount({ id, providerLabel, held, heldProblem, apps = [], appsProblem, registrationNames = [], sharedBy, sharing, onLogin, onCancel, draft, onDraft }: AddIdentityAccountProps): ReactElement {
  const [name, setName] = useState(draft?.name ?? sharing?.startWith ?? '')
  const [shares, setShares] = useState(draft?.shares ?? sharing?.startWith !== undefined)
  const [chosen, setChosen] = useState<ReadonlySet<string>>(() => draft?.chosen ?? new Set())
  const input = useRef<HTMLInputElement>(null)
  // The form opens where its button asked for it; the name is the first thing to type. One that is drawn again
  // with its text was not asked for now, and leaves the focus on the service that was picked.
  const isNew = useRef(draft === undefined)
  useEffect(() => { if (isNew.current) input.current?.focus() }, [])
  const [problem, setProblem] = useState<string | null>(null)
  // The login was asked for while the choice of Keepers did not stand: why not is said until it does.
  const [askedToShare, setAskedToShare] = useState(false)
  const inputId = useId()
  const hintId = useId()
  const problemId = useId()
  const listId = useId()
  const notesId = useId()
  // An unlisted account may hold any readied name, so none is offered as new.
  const readied = heldProblem === undefined ? readiedAccountsOf(held, apps) : []
  const typed = name.trim()
  // What the typed name would do, said before the login opens: a typo of a
  // readied name would otherwise log in with the default app unseen.
  const named = accountNameProblem(typed) === null
  const heldNote: 'held' | 'unknown' | null =
    !named ? null : held.includes(typed) ? 'held' : heldProblem !== undefined ? 'unknown' : null
  const heldUsers = heldNote === 'held' ? sharedBy?.(typed) ?? null : null
  const registration = useRegistrationChoice(registrationNames, loginApp(apps, typed, appsProblem), draft?.registration)
  const keep = useRef(onDraft)
  keep.current = onDraft
  useEffect(() => {
    keep.current?.({ name, shares, chosen, registration: registration.selected })
  }, [name, shares, chosen, registration.selected])
  const appNote = named && !registration.selected ? appNoteFor(apps, typed, appsProblem) : null
  const noted = heldNote !== null || appNote !== null
  const read = useShareChoices(sharing?.provider ?? '', sharing !== undefined && shares && named ? typed : null)
  const sharers = chosenForLogin(read.state, chosen, sharing?.keeper)
  const sharesProblem = !shares || !named ? null
    : read.state.kind === 'reading' ? 'Keeper들이 이 이름으로 쓰는 로그인을 읽는 중입니다. 다 읽은 뒤에 로그인하세요.'
    : read.state.kind === 'failed' ? 'Keeper들이 이 이름으로 쓰는 로그인을 읽지 못해 로그인을 시작하지 않았습니다.'
    : sharers?.length === 0 ? '같이 쓸 Keeper를 고르세요. 혼자 쓰려면 「다른 Keeper와 같이 쓰기」를 끄세요.'
    : null
  const describedBy = [hintId, ...(noted ? [notesId] : []), ...(problem !== null ? [problemId] : [])]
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
        if (found !== null) return
        if (!shares) {
          onLogin(typed, registration.selected)
          return
        }
        setAskedToShare(sharesProblem !== null)
        if (sharesProblem === null && sharers !== null) onLogin(typed, registration.selected, sharers)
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
        list=${readied.length > 0 ? listId : undefined}
        aria-invalid=${problem !== null}
        aria-describedby=${describedBy.join(' ')}
        onInput=${(event: SyntheticEvent<HTMLInputElement>) => {
          setName(event.currentTarget.value)
          registration.setChoice(undefined)
          setProblem(null)
        }}
      />
      ${readied.length > 0 && html`
        <datalist id=${listId}>
          ${readied.map(account => html`<option key=${account} value=${account} />`)}
        </datalist>
      `}
      <span id=${hintId} className="kp-identity-account-hint">
        로그인 창에서 고르는 계정에 붙일 이름입니다. 예: work, home
      </span>
      ${noted && html`
        <span id=${notesId} className="kp-identity-account-hint">
          ${heldNote === 'held' && html`<span data-note="held">${heldUsers === null
            ? '이미 있는 계정 이름입니다. 로그인하면 이 계정의 연결을 새로 받습니다. '
            : `Keeper ${heldUsers}명이 같이 쓰는 로그인입니다. 로그인하면 모두의 로그인이 바뀝니다. `}</span>`}
          ${heldNote === 'unknown' && html`
            <span data-note="held-unknown">계정 목록을 읽지 못해 이 이름이 이미 있는지 알 수 없습니다. 있는 이름이면 로그인이 그 연결을 새로 받습니다. </span>
          `}
          ${appNote !== null && html`<span data-note="app" data-app=${appNote}>로그인에 쓸 앱: ${APP_NOTE_TEXT[appNote]}</span>`}
        </span>
      `}
      ${problem !== null && html`<span id=${problemId} className="kp-identity-account-problem" role="alert">${problem}</span>`}
      <${OAuthRegistrationChoice} providerLabel=${providerLabel} registration=${registration} />
      ${sharing && html`
        <label className="kp-share-toggle">
          <input type="checkbox" checked=${shares} onChange=${(event: SyntheticEvent<HTMLInputElement>) => setShares(event.currentTarget.checked)} />
          다른 Keeper와 같이 쓰기
        </label>
        ${shares && named && html`
          <${KeeperSharePicker} read=${read} except=${sharing.keeper} chosen=${chosen} onChange=${setChosen} />
        `}
        ${askedToShare && sharesProblem !== null && html`<span className="kp-identity-account-problem" role="alert">${sharesProblem}</span>`}
      `}
      <div className="ap-service-actions">
        <button type="submit" className="btn-primary">로그인</button>
        <button type="button" className="btn-ghost" onClick=${onCancel}>취소</button>
      </div>
    </form>
  `
}
