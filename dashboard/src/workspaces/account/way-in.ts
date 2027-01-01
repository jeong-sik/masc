/**
 * What Account → 초대 and Account → 허용 목록 share. Both let somebody in from outside, so both can put a permission set
 * on the person from the first sign-in on, and neither is of use while the server has no GitHub or Google sign-in.
 */

import { html } from '../../lib/html'
import { type ReactElement, type ReactNode, useCallback, useEffect, useState, type SyntheticEvent } from 'react'
import type { AuthSession } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { useLatestRead } from '../../lib/use-request'
import { ROUTE } from '../../routes/paths'
import { listPermissionSets, type EntryPermissionSet, type InviteRole, type PermissionSetList } from './wire'
import { WorldAccessSummary } from './world-access'
import './account-ux.css'

/** Whether nobody can take up an invitation or an allowlist entry: both wait for a GitHub or a Google account. */
export function nobodyCanComeIn(session: AuthSession): boolean {
  return session.kind === 'signed_in' && !session.authMethods.github && !session.authMethods.google
}

/** Stands in the place of a form whose result nobody could use. */
export function NoSignInYet(): ReactElement {
  return html`
    <p className="ap-muted" data-testid="no-sign-in-yet">
      이 서버에는 GitHub·Google 로그인이 없어서 초대 링크나 허용 목록으로는 아직 아무도 들어올 수 없습니다.${' '}
      <code>docs/guides/account-server-setup.md</code>를 보고 로그인을 먼저 설정하세요.
    </p>
  `
}

/** The selector and its preview share one read. Preserve the selected id
 * across a failed read or a deletion. Only the operator can clear it. */
export function EntryForm({ role, value, onChange, onSubmit, busy, submit, children }: {
  readonly role: InviteRole
  /** `null` is the whole Member role. */
  readonly value: string | null
  readonly onChange: (permissionSetId: string | null) => void
  readonly onSubmit: (event: SyntheticEvent) => void
  readonly busy: boolean
  readonly submit: (disabled: boolean) => ReactNode
  readonly children: ReactNode
}): ReactElement {
  const [list, setList] = useState<Result<PermissionSetList, ApiError> | null>(null)
  const { run: read, loading } = useLatestRead()

  const reload = useCallback(() => {
    setList(null)
    void read(async (signal, wanted) => {
      const res = await listPermissionSets(undefined, signal)
      if (wanted()) setList(res)
    })
  }, [read])
  useEffect(reload, [reload])
  useUnnamedReads(reload)

  const catalog = list?.ok ? list.value : null
  const sets = catalog?.sets ?? []
  const selected = role === 'member' && value !== null
  const set = selected ? sets.find(item => item.id === value) : undefined
  const preview = selected ? set?.worldAccess : catalog?.worldAccess[role]
  const blocked = busy || (selected && !set)
  const submitEntry = (event: SyntheticEvent) => {
    if (blocked) event.preventDefault()
    else onSubmit(event)
  }
  return html`
    <form className="ap-entry-form" onSubmit=${submitEntry}>
      <div className="ap-form-row">
        ${children}
        ${role === 'member' && html`
          <label className="ap-field">
            <span>권한 묶음</span>
            <select className="ap-input" name="permission_set_id" value=${value ?? ''} disabled=${busy}
              onChange=${(e: SyntheticEvent) => {
                const id = (e.currentTarget as HTMLSelectElement).value
                onChange(id === '' ? null : id)
              }}>
              <option value="">묶음 없음 (구성원 권한 전부)</option>
              ${selected && !set && html`<option value=${value}>${value}</option>`}
              ${sets.map(item => html`<option key=${item.id} value=${item.id}>${item.name}</option>`)}
            </select>
          </label>
        `}
      </div>
      <section className="ap-entry-scope" aria-label="월드 권한 미리보기">
        <header>
          <strong>월드 권한 미리보기</strong>
          <button type="button" className="btn-ghost btn-sm" onClick=${reload} disabled=${loading || busy}>
            권한 다시 확인
          </button>
        </header>
        <div role="status" aria-atomic="true">
          ${list === null ? '권한을 확인하는 중…'
            : !list.ok ? html`<span className="ap-field-error">묶음 목록을 읽지 못했습니다. ${list.error.message}</span>`
            : selected && !set ? '현재 목록에 없는 묶음입니다. 적용할 묶음을 다시 선택해 주세요.'
            : preview ? html`<${WorldAccessSummary} access=${preview} />`
            : '서버에서 월드 권한을 확인할 수 없습니다.'}
          ${set?.revocationPending && html`<p className="ap-field-error">변경이 보류된 묶음입니다. 다시 저장할 때까지 권한을 사용할 수 없습니다.</p>`}
        </div>
        <p className="ap-muted">${role === 'admin'
          ? '관리자는 구성원과 모델 설정도 변경할 수 있습니다.'
          : html`상태 읽기에는 작업과 목표도 포함됩니다. ${selected ? '가입할 때의 묶음 설정을 따릅니다.' : '현재 선택은 구성원 권한 전부를 줍니다.'}`}
        </p>
        ${role === 'member' && html`<div>
          <a href=${'#' + ROUTE.accountPermissionSets} target="_blank" rel="noopener noreferrer">권한 묶음 관리 (새 탭)</a>
        </div>`}
      </section>
      ${submit(blocked)}
    </form>
  `
}

/** The set a row puts on the person it lets in; nothing for a row without one. */
export function EntrySetBadge({ set }: { readonly set: EntryPermissionSet | null }): ReactElement | null {
  return set && html`
    <span className="ap-badge ap-badge--muted" data-entry-permission-set=${set.id}>묶음: ${set.name ?? '지운 묶음'}</span>
  `
}
