/**
 * The logins of one service that Keepers share, in a Keeper's settings.
 *
 * Each login says who uses it and whether it has ended. From here the operator adds Keepers, lets this Keeper use a
 * login that others have, and deletes a login. A Keeper's own login becomes a shared one in the same form
 * ([sharingOwn]). None of this opens a login window.
 */

import { useEffect, useId, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type ReactElement, type SyntheticEvent } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { deleteSharedLogin, shareKeeperLogin } from '../../core/keeper-login-sharing'
import { whyNotRevoked } from '../../core/keeper-oauth-flow'
import { sharingProblem } from '../../core/shared-login-change'
import { formatTimestampKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { pushShellToast } from '../../shell/shell-state'
import { RevokeChoice } from './keeper-identity-accounts'
import { KeeperSharePicker, chosenForLogin, useShareChoices } from './keeper-share-picker'
import type { KeeperAttachedProvider, SharedLogin } from './types'

/** The shared login of this name, when the Keeper uses it. */
export function sharedLoginUsedBy(
  prov: KeeperAttachedProvider,
  keeper: string,
  account: string,
): Extract<SharedLogin, { readonly kind: 'known' }> | null {
  for (const login of prov.shared_logins) {
    if (login.account === account && login.kind === 'known' && login.keepers.includes(keeper)) return login
  }
  return null
}

/**
 * Whether the Keeper's own login of this name can become a shared one: masc keeps its tokens, it still works, and no
 * shared login has the name already.
 */
export function canShareOwnLogin(prov: KeeperAttachedProvider, account: string): boolean {
  return prov.login_kept_here
    && prov.shared_logins_problem === undefined
    && !prov.shared_logins.some(login => login.account === account)
    && prov.accounts.some(entry => entry.account === account && entry.loginEndedAt === undefined)
}

function loginName(prov: KeeperAttachedProvider, account: string): string {
  return account === DEFAULT_ACCOUNT ? prov.provider_label : `${prov.provider_label} ${account} 계정`
}

interface ShareFormProps {
  readonly provider: string
  readonly name: string
  readonly account: string
  /** The Keeper whose own login becomes the shared one. */
  readonly owner?: string
  readonly busy: boolean
  readonly onSubmit: (keepers: readonly string[]) => void
  readonly onCancel: () => void
}

function ShareForm({ provider, name, account, owner, busy, onSubmit, onCancel }: ShareFormProps): ReactElement {
  const [chosen, setChosen] = useState<ReadonlySet<string>>(new Set())
  const form = useRef<HTMLFormElement>(null)
  // The form opens under the button that asked for it, and gives the focus back when it closes.
  useEffect(() => {
    const opener = document.activeElement
    form.current?.focus()
    return () => { if (opener instanceof HTMLElement && opener.isConnected) opener.focus() }
  }, [])
  const read = useShareChoices(provider, account)
  const keepers = chosenForLogin(read.state, chosen, owner) ?? []
  const waits = busy || keepers.length === 0
  return html`
    <form
      ref=${form}
      tabIndex=${-1}
      className="kp-identity-account-add"
      aria-label=${`${name} 로그인 같이 쓰기`}
      onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        if (!waits) onSubmit(keepers)
      }}
    >
      <span className="kp-identity-account-hint">
        ${owner === undefined
          ? '고른 Keeper가 이 로그인을 씁니다. 새로 로그인하지 않습니다.'
          : `고른 Keeper가 ${owner}의 로그인을 같이 씁니다. 새로 로그인하지 않습니다. 끊기면 한 번만 다시 로그인하면 됩니다.`}
      </span>
      <${KeeperSharePicker} read=${read} except=${owner} chosen=${chosen} onChange=${setChosen} />
      <div className="ap-service-actions">
        <button type="submit" className="btn-primary" aria-disabled=${waits}>${busy ? '붙이는 중…' : '같이 쓰기'}</button>
        <button type="button" className="btn-ghost" onClick=${onCancel}>취소</button>
      </div>
    </form>
  `
}

export interface SharedLoginsProps {
  readonly prov: KeeperAttachedProvider
  readonly keeper: string
  readonly canChange: boolean
  /** Asked again in the click, since the session may have changed since the draw. */
  readonly mayChange: () => boolean
  /** The account of this Keeper's own login that is to be shared, while its form is open. */
  readonly sharingOwn: string | null
  readonly onCloseSharingOwn: () => void
  /** Shown where the card shows its failures; `null` clears it. */
  readonly onProblem: (problem: string | null) => void
  readonly onChanged: () => void
}

type Open =
  | { readonly kind: 'add'; readonly account: string }
  | { readonly kind: 'delete'; readonly account: string }

export function SharedLogins(props: SharedLoginsProps): ReactElement | null {
  const { prov, keeper, canChange, sharingOwn } = props
  const [open, setOpen] = useState<Open | null>(null)
  const [revoke, setRevoke] = useState(false)
  const [busy, setBusy] = useState(false)
  const busyRef = useRef(false)
  const mounted = useRef(true)
  const headingId = useId()
  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  // [send] runs inside the click. Its outcome is told only to the screen and session that asked.
  const change = async (
    send: () => Promise<{ readonly problem: string | null; readonly close?: 'open' | 'own'; readonly toast?: string }>,
  ) => {
    if (busyRef.current || !props.mayChange()) return
    const epoch = currentSessionEpoch()
    busyRef.current = true
    setBusy(true)
    try {
      const outcome = await send()
      if (!mounted.current || !isEpochCurrent(epoch)) return
      if (outcome.close === 'open') setOpen(null)
      else if (outcome.close === 'own') props.onCloseSharingOwn()
      if (outcome.toast !== undefined) pushShellToast(outcome.toast, 'success')
      props.onProblem(outcome.problem)
      props.onChanged()
    } finally {
      busyRef.current = false
      if (mounted.current) setBusy(false)
    }
  }

  const give = (account: string, keepers: readonly string[], owner?: string) => change(async () => {
    const res = await shareKeeperLogin({ provider: prov.provider, account, owner, keepers })
    if (!res.ok) return { problem: `${loginName(prov, account)}: ${res.error.message}` }
    const close = owner === undefined ? 'open' as const : 'own' as const
    const problem = sharingProblem(res.value)
    if (problem !== null) return { problem: `${loginName(prov, account)}: ${problem}`, close }
    return {
      problem: null,
      close,
      toast: `${loginName(prov, account)} 로그인을 Keeper ${res.value.keepers.length}명이 같이 씀`,
    }
  })

  const remove = (account: string) => change(async () => {
    const res = await deleteSharedLogin(prov.provider, account, revoke)
    if (!res.ok) return { problem: `${loginName(prov, account)}: ${res.error.message}` }
    if (res.value.kind === 'stopped') {
      const { stillUsedBy, why } = res.value
      return {
        close: 'open',
        problem: `${loginName(prov, account)} 로그인을 다 지우지 못했습니다. ${stillUsedBy.length > 0
          ? `${stillUsedBy.join(', ')}에서 아직 씁니다.`
          : '쓰는 Keeper는 없습니다.'} 다시 지우면 이어서 합니다. (${why})`,
      }
    }
    const stillGood = revoke ? whyNotRevoked(res.value.revocation) : null
    if (stillGood !== null) {
      return {
        close: 'open',
        problem: `${loginName(prov, account)} 로그인은 지웠지만 서비스에서 폐기되지 않았습니다. 서비스의 계정 설정에서 끊으세요. (${stillGood})`,
      }
    }
    return {
      close: 'open',
      problem: null,
      toast: `${loginName(prov, account)} 로그인을 ${revoke ? '지우고 폐기함' : '지움'}`,
    }
  })

  const ownForm = canChange && sharingOwn !== null && html`
    <${ShareForm}
      key=${`own:${sharingOwn}`}
      provider=${prov.provider}
      name=${loginName(prov, sharingOwn)}
      account=${sharingOwn}
      owner=${keeper}
      busy=${busy}
      onSubmit=${(keepers: readonly string[]) => void give(sharingOwn, keepers, keeper)}
      onCancel=${props.onCloseSharingOwn}
    />
  `
  if (prov.shared_logins.length === 0 && prov.shared_logins_problem === undefined) return ownForm || null

  const row = (login: SharedLogin) => {
    const users = login.kind === 'known' ? login.keepers : []
    const usedHere = users.includes(keeper)
    const hasOwn = !usedHere && prov.accounts.some(entry => entry.account === login.account)
    const name = loginName(prov, login.account)
    const isOpen = (kind: Open['kind']) => open?.kind === kind && open.account === login.account
    const toggle = (kind: Open['kind']) => {
      setRevoke(false)
      setOpen(isOpen(kind) ? null : { kind, account: login.account })
    }
    return html`
      <li key=${login.account} className="kp-shared-login" data-state=${login.loginEndedAt !== undefined ? 'ended' : login.kind}>
        <div className="kp-shared-login-row">
          <span className="kp-identity-account-name">${login.account}</span>
          ${login.kind === 'unreadable'
            ? html`<span className="kp-identity-account-note">· ⚠ ${login.problem}</span>`
            : users.length === 0
              ? html`<span className="kp-identity-account-note">· 쓰는 Keeper 없음</span>`
              : html`
                <details className="kp-shared-login-users">
                  <summary>Keeper ${users.length}명</summary>
                  ${users.join(', ')}
                </details>
              `}
          ${canChange && html`
            ${login.kind === 'known' && !usedHere && html`
              <button
                type="button"
                className="btn-ghost"
                aria-disabled=${busy}
                aria-label=${`${name} 로그인을 이 Keeper도 쓰기`}
                onClick=${() => void give(login.account, [keeper])}
              >
                이 Keeper도 쓰기
              </button>
            `}
            <button
              type="button"
              className="btn-ghost"
              aria-expanded=${isOpen('add')}
              aria-label=${`${name} 로그인에 Keeper 더하기`}
              onClick=${() => toggle('add')}
            >
              Keeper 더하기
            </button>
            <button
              type="button"
              className="kp-btn-danger"
              aria-expanded=${isOpen('delete')}
              aria-label=${`${name} 로그인 지우기`}
              onClick=${() => toggle('delete')}
            >
              지우기
            </button>
          `}
        </div>
        ${login.loginEndedAt !== undefined && html`
          <span className="kp-identity-account-problem">
            ⚠ 다시 로그인 필요 · ${formatTimestampKo(login.loginEndedAt)}부터 · 쓰는 Keeper 하나에서 로그인하면 모두 풀립니다.
          </span>
        `}
        ${canChange && hasOwn && html`
          <span className="kp-identity-account-hint">이 Keeper가 따로 한 ${login.account} 로그인은, 이 로그인을 쓰면 이것으로 바뀝니다.</span>
        `}
        ${canChange && isOpen('add') && html`
          <${ShareForm}
            provider=${prov.provider}
            name=${name}
            account=${login.account}
            busy=${busy}
            onSubmit=${(keepers: readonly string[]) => void give(login.account, keepers)}
            onCancel=${() => setOpen(null)}
          />
        `}
        ${canChange && isOpen('delete') && html`
          <div
            className="kp-shared-login-delete"
            role="group"
            aria-label=${`${name} 로그인 지우기 확인`}
            onKeyDown=${(event: ReactKeyboardEvent) => {
              if (!isDismissEscape(event)) return
              event.preventDefault()
              event.stopPropagation()
              event.nativeEvent.stopPropagation()
              if (busyRef.current || busy) return
              setOpen(null)
            }}
          >
            <span className="kp-identity-account-problem">
              ${login.kind === 'unreadable'
                ? '이 로그인을 쓰는 Keeper 모두에서 연결이 끊깁니다.'
                : users.length === 0
                  ? '쓰는 Keeper가 없는 로그인을 지웁니다.'
                  : `Keeper ${users.length}명에서 연결이 끊깁니다: ${users.join(', ')}`}
            </span>
            <${RevokeChoice} providerLabel=${name} when="지울 때" checked=${revoke} onChange=${setRevoke} />
            <div className="ap-service-actions">
              <button
                type="button"
                className="kp-btn-danger"
                disabled=${busy}
                aria-busy=${busy}
                onKeyDown=${preventRepeatedEnter}
                onClick=${() => void remove(login.account)}
              >
                ${busy ? '지우는 중…' : '로그인 지우기'}
              </button>
              <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => setOpen(null)}>취소</button>
            </div>
          </div>
        `}
      </li>
    `
  }

  return html`
    <div className="kp-shared-logins">
      <span id=${headingId} className="kp-identity-account-hint">같이 쓰는 로그인</span>
      ${prov.shared_logins_problem !== undefined && html`
        <span className="kp-identity-account-problem" role="alert">⚠ 목록을 읽지 못했습니다 · ${prov.shared_logins_problem}</span>
      `}
      <ul aria-labelledby=${headingId}>${prov.shared_logins.map(row)}</ul>
      ${ownForm}
    </div>
  `
}
