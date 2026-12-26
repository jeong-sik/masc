/**
 * What Account → 초대 and Account → 허용 목록 share. Both let somebody in from outside, so both can put a permission set
 * on the person from the first sign-in on, and neither is of use while the server has no GitHub or Google sign-in.
 */

import { html } from '../../lib/html'
import { type ReactElement, useEffect, useState, type SyntheticEvent } from 'react'
import type { AuthSession } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { useLatestRead } from '../../lib/use-request'
import { listPermissionSets, type EntryPermissionSet, type PermissionSetList } from './wire'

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

/** The choice of the set a new person comes in with. Without the list of sets the first choice still stands, and so
 *  does one made before: what the form shows is what it sends. */
export function PermissionSetField({ value, onChange }: {
  /** `null` is the whole Member role. */
  readonly value: string | null
  readonly onChange: (permissionSetId: string | null) => void
}): ReactElement {
  const [list, setList] = useState<Result<PermissionSetList, ApiError> | null>(null)
  const { run: read } = useLatestRead()

  useEffect(() => {
    void read(async (signal, wanted) => {
      const res = await listPermissionSets(undefined, signal)
      if (wanted()) setList(res)
    })
  }, [read])

  const sets = list?.ok ? list.value.sets : []
  return html`
    <label className="ap-field">
      <span>권한 묶음</span>
      <select
        className="ap-input"
        name="permission_set_id"
        value=${value ?? ''}
        onChange=${(e: SyntheticEvent) => {
          const id = (e.currentTarget as HTMLSelectElement).value
          onChange(id === '' ? null : id)
        }}
      >
        <option value="">묶음 없음 (구성원 권한 전부)</option>
        ${value !== null && !sets.some((set) => set.id === value) && html`<option value=${value}>${value}</option>`}
        ${sets.map((set) => html`<option key=${set.id} value=${set.id}>${set.name}</option>`)}
      </select>
      ${list !== null && !list.ok && html`
        <span className="ap-field-error" role="alert">묶음 목록을 읽지 못했습니다: ${list.error.message}</span>
      `}
    </label>
  `
}

/** The set a row puts on the person it lets in; nothing for a row without one. */
export function EntrySetBadge({ set }: { readonly set: EntryPermissionSet | null }): ReactElement | null {
  return set && html`
    <span className="ap-badge ap-badge--muted" data-entry-permission-set=${set.id}>묶음: ${set.name ?? '지운 묶음'}</span>
  `
}
