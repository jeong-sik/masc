/**
 * Account → Members: the people of the installation, for an Admin.
 *
 * Wired to `lib/auth/login_member_routes.mli`:
 * - `GET /api/v1/auth/members`
 * - `POST /api/v1/auth/members/:id/disable`
 * - `POST /api/v1/auth/members/:id/enable`
 * - `POST /api/v1/auth/members/:id/grant-admin`
 * - `POST /api/v1/auth/members/:id/revoke-admin` (strict closed-sum `cause: 'security_incident' | 'operational'`)
 * - `DELETE /api/v1/auth/members/:id`
 * - `GET /api/v1/auth/members/:id/access` (member-access.ts)
 */

import { html } from '../../lib/html'
import {
  type ReactElement,
  useCallback,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import { ShortId } from '../../components/common/short-id'
import { MemberAccessPanel } from './member-access'
import {
  REVOKE_ADMIN_CAUSES,
  attachMemberPermissionSet,
  deleteMember,
  detachMemberPermissionSet,
  disableMember,
  grantAdminMember,
  enableMember,
  formatIdentity,
  listMembers,
  listPermissionSets,
  revokeAdminMember,
  type MemberRecord,
  type MemberRole,
  type MemberStatus,
  type PermissionSetRecord,
  type RevokeAdminCause,
} from './wire'

const CAUSE_LABELS: Readonly<Record<RevokeAdminCause, string>> = Object.freeze({
  security_incident: '보안 사고 대응',
  operational: '운영 권한 조정',
})

const ROLE_WORDS: Readonly<Record<MemberRole, string>> = Object.freeze({
  admin: '관리자',
  member: '구성원',
  player: '플레이어',
  unrecognised: '알 수 없는 역할',
})

const STATUS_WORDS: Readonly<Record<MemberStatus, string>> = Object.freeze({
  active: '활성',
  disabled: '비활성',
  unrecognised: '알 수 없는 상태',
})

// The row actions that wait for a second click. One confirmation is open at a
// time, so opening one closes whichever was open.
type ConfirmAction = 'grant-admin' | 'revoke-admin' | 'delete'

interface Confirming {
  readonly action: ConfirmAction
  readonly userId: string
}

export function MembersTab(): ReactElement {
  const epoch = sessionEpoch.value
  const [members, setMembers] = useState<readonly MemberRecord[]>([])
  const [permissionSets, setPermissionSets] = useState<readonly PermissionSetRecord[]>([])
  const [selectedSetByUser, setSelectedSetByUser] = useState<Readonly<Record<string, string>>>({})
  const [accessRefreshSeq, setAccessRefreshSeq] = useState(0)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [busyUserIds, setBusyUserIds] = useState<ReadonlySet<string>>(() => new Set())
  const [confirming, setConfirming] = useState<Confirming | null>(null)
  const [revokeCause, setRevokeCause] = useState<RevokeAdminCause | ''>('')
  const [loadedOnce, setLoadedOnce] = useState(false)
  const [accessOpenFor, setAccessOpenFor] = useState<string | null>(null)
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)

  const reload = useCallback(async () => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setLoading(true)
    setError(null)
    const [membersRes, setsRes] = await Promise.all([
      listMembers(undefined, ctrl.signal),
      listPermissionSets(undefined, ctrl.signal),
    ])
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (membersRes.ok) {
      setMembers(membersRes.value)
      setLoadedOnce(true)
    } else if (membersRes.error.kind !== 'epoch_stale' && membersRes.error.kind !== 'aborted') {
      setError(membersRes.error.message)
    }
    if (setsRes.ok) {
      const liveIds = new Set(setsRes.value.map((ps) => ps.id))
      setPermissionSets(setsRes.value)
      setSelectedSetByUser((prev) => {
        let changed = false
        const next: Record<string, string> = {}
        for (const [uid, sid] of Object.entries(prev)) {
          if (liveIds.has(sid)) next[uid] = sid
          else changed = true
        }
        return changed ? next : prev
      })
    } else if (
      membersRes.ok
      && setsRes.error.kind !== 'epoch_stale'
      && setsRes.error.kind !== 'aborted'
    ) {
      setPermissionSets([])
      setError(`권한 묶음 목록을 불러오지 못했어요: ${setsRes.error.message}`)
    }
    setLoading(false)
  }, [])

  useEffect(() => {
    mountedRef.current = true
    setMembers([])
    setPermissionSets([])
    setSelectedSetByUser({})
    setAccessRefreshSeq(0)
    setLoadedOnce(false)
    setError(null)
    setBusyUserIds(new Set())
    setConfirming(null)
    setRevokeCause('')
    setAccessOpenFor(null)
    void reload()
    return () => {
      mountedRef.current = false
      loadAbortRef.current?.abort()
    }
  }, [reload, epoch])

  const runAction = async (userId: string, label: string, fn: () => Promise<{ readonly ok: boolean; readonly error?: { readonly message: string } }>) => {
    const startEpoch = currentSessionEpoch()
    setBusyUserIds((prev) => {
      const next = new Set(prev)
      next.add(userId)
      return next
    })
    setError(null)
    try {
      const res = await fn()
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setError(res.error?.message ?? `${label} 실패`)
        return
      }
      pushShellToast(`${label}: ${userId}`, 'success')
      setConfirming(null)
      setRevokeCause('')
      setAccessRefreshSeq((prev) => prev + 1)
      await reload()
    } finally {
      if (mountedRef.current) {
        setBusyUserIds((prev) => {
          if (!prev.has(userId)) return prev
          const next = new Set(prev)
          next.delete(userId)
          return next
        })
      }
    }
  }

  const toggleConfirm = (action: ConfirmAction, userId: string) => {
    setRevokeCause('')
    setConfirming((prev) => (prev !== null && prev.action === action && prev.userId === userId ? null : { action, userId }))
  }

  const holderToSet = new Map<string, PermissionSetRecord>()
  for (const ps of permissionSets) {
    for (const holder of ps.holders) {
      holderToSet.set(holder, ps)
    }
  }

  return html`
    <section className="ap-card" data-testid="account-members-tab">
      <header className="ap-card-head">
        <div>
          <h2 className="ap-card-title">구성원 (${members.length})</h2>
          <p className="ap-card-sub">
            관리자만 보는 화면이에요. 사람을 관리자로 올리거나 내리고, 비활성화하거나 지울 수 있어요.
            마지막으로 남은 관리자는 내리거나 지울 수 없어요. '권한 보기'를 누르면 그 사람이 할 수 있는 일이 나와요.
          </p>
        </div>
        <button type="button" className="btn-ghost" onClick=${() => { void reload() }}>새로 읽기</button>
      </header>

      ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}

      ${loading
        ? html`<p className="ap-muted">구성원 목록을 불러오는 중…</p>`
        : members.length === 0
          ? (error || !loadedOnce ? null : html`<p className="ap-muted">등록된 구성원이 없습니다.</p>`)
          : html`
              <ul className="ap-acct-list">
                ${members.map((member) => {
                  const busy = busyUserIds.has(member.userId)
                  const confirmingHere = confirming !== null && confirming.userId === member.userId ? confirming.action : null
                  const attachedSet = member.role === 'player' ? undefined : holderToSet.get(member.userId)
                  const rawSelected = selectedSetByUser[member.userId]
                  const chosenSetId = (rawSelected !== undefined && permissionSets.some((ps) => ps.id === rawSelected))
                    ? rawSelected
                    : (permissionSets[0]?.id ?? '')
                  return html`
                    <li key=${member.userId} className="ap-acct-row ap-acct-row--col" data-member-id=${member.userId}>
                      <div className="ap-acct-row-split">
                        <div>
                          <div className="ap-acct-row-top">
                            <${ShortId} value=${member.userId} what="구성원 ID" />
                            <span className=${`ap-badge ap-badge--${member.role === 'admin' ? 'brass' : 'muted'}`} data-role=${member.role}>
                              ${ROLE_WORDS[member.role]}
                            </span>
                            <span className=${`ap-badge ap-badge--${member.status === 'active' ? 'ok' : 'warn'}`} data-status=${member.status}>
                              ${STATUS_WORDS[member.status]}
                            </span>
                            ${attachedSet && member.role === 'member' && html`
                              <span className="ap-badge ap-badge--muted" data-member-permission-set=${attachedSet.id}>
                                묶음: ${attachedSet.name}
                              </span>
                            `}
                            ${attachedSet && member.role === 'admin' && html`
                              <span
                                className="ap-badge ap-badge--muted"
                                data-member-permission-set=${attachedSet.id}
                                title="관리자 동안에는 쓰지 않고, 관리자를 내리면 다시 적용돼요."
                              >
                                묶음: ${attachedSet.name} (관리자라 쓰지 않음)
                              </span>
                            `}
                            ${member.held.map((h) => html`
                              <span key=${h} className="ap-badge ap-badge--err" title="기록되지 않은 변경이에요. 같은 변경을 한 번 더 하면 끝나요.">보류: ${h}</span>
                            `)}
                          </div>
                          <div className="ap-muted mono">${formatIdentity(member.identity)}</div>
                        </div>

                        <div className="ap-acct-actions">
                          <button
                            type="button"
                            className="btn-ghost"
                            data-action="toggle-access"
                            aria-expanded=${accessOpenFor === member.userId ? 'true' : 'false'}
                            onClick=${() => setAccessOpenFor((prev) => (prev === member.userId ? null : member.userId))}
                          >
                            권한 보기
                          </button>
                          ${attachedSet && (member.role === 'member' || member.role === 'admin') && html`
                            <button
                              type="button"
                              className="btn-ghost"
                              disabled=${busy}
                              data-action="detach-permission-set"
                              onClick=${() => {
                                void runAction(member.userId, `권한 묶음 떼기 (${attachedSet.name})`, () => detachMemberPermissionSet(member.userId))
                              }}
                            >
                              묶음 떼기
                            </button>
                          `}
                          ${!attachedSet && member.role === 'member' && permissionSets.length > 0 && html`
                            <select
                              className="ap-input"
                              aria-label="붙일 권한 묶음"
                              data-action="select-permission-set"
                              disabled=${busy}
                              value=${chosenSetId}
                              onChange=${(e: SyntheticEvent) => {
                                const value = (e.currentTarget as HTMLSelectElement).value
                                setSelectedSetByUser((prev) => ({ ...prev, [member.userId]: value }))
                              }}
                            >
                              ${permissionSets.map((ps) => html`
                                <option key=${ps.id} value=${ps.id}>${ps.name}</option>
                              `)}
                            </select>
                            <button
                              type="button"
                              className="btn-ghost"
                              disabled=${busy || chosenSetId.length === 0}
                              data-action="attach-permission-set"
                              onClick=${() => {
                                const targetSet = permissionSets.find((ps) => ps.id === chosenSetId)
                                const setName = targetSet ? targetSet.name : chosenSetId
                                void runAction(member.userId, `권한 묶음 붙이기 (${setName})`, () => attachMemberPermissionSet(member.userId, chosenSetId))
                              }}
                            >
                              묶음 붙이기
                            </button>
                          `}
                          ${member.status === 'active'
                            ? html`
                                <button
                                  type="button"
                                  className="btn-ghost"
                                  disabled=${busy}
                                  data-action="disable"
                                  onClick=${() => { void runAction(member.userId, '비활성화', () => disableMember(member.userId)) }}
                                >
                                  비활성화
                                </button>
                              `
                            : member.status === 'disabled'
                              ? html`
                                  <button
                                    type="button"
                                    className="btn-ghost"
                                    disabled=${busy}
                                    data-action="enable"
                                    onClick=${() => { void runAction(member.userId, '다시 켜기', () => enableMember(member.userId)) }}
                                  >
                                    다시 켜기
                                  </button>
                                `
                              : null}

                          ${member.role === 'member' && member.status === 'active' && member.held.length === 0 && html`
                            <button
                              type="button"
                              className="btn-ghost"
                              disabled=${busy}
                              data-action="open-grant-admin"
                              onClick=${() => toggleConfirm('grant-admin', member.userId)}
                            >
                              관리자로 올리기
                            </button>
                          `}

                          ${member.role === 'admin' && html`
                            <button
                              type="button"
                              className="btn-ghost"
                              disabled=${busy}
                              data-action="open-revoke-admin"
                              onClick=${() => toggleConfirm('revoke-admin', member.userId)}
                            >
                              관리자 내리기
                            </button>
                          `}

                          <button
                            type="button"
                            className="btn-ghost ap-danger-btn"
                            disabled=${busy}
                            data-action="open-delete"
                            onClick=${() => toggleConfirm('delete', member.userId)}
                          >
                            삭제
                          </button>
                        </div>
                      </div>

                      ${accessOpenFor === member.userId && html`<${MemberAccessPanel} key=${`${member.userId}-${accessRefreshSeq}`} userId=${member.userId} />`}

                      ${confirmingHere === 'grant-admin' && html`
                        <div className="ap-inline-panel" data-testid="grant-admin-confirm">
                          <span>
                            <code className="mono">${member.userId}</code> 을(를) 관리자로 올려요. 이 사람도 구성원과 초대를 관리하고, 다른 관리자를 내릴 수 있어요.
                          </span>
                          <div className="ap-acct-actions">
                            <button
                              type="button"
                              className="btn-primary"
                              disabled=${busy}
                              data-action="confirm-grant-admin"
                              onClick=${() => { void runAction(member.userId, '관리자로 올리기', () => grantAdminMember(member.userId)) }}
                            >
                              관리자로 올리기 확인
                            </button>
                            <button type="button" className="btn-ghost" onClick=${() => setConfirming(null)}>
                              취소
                            </button>
                          </div>
                        </div>
                      `}

                      ${confirmingHere === 'revoke-admin' && html`
                        <form
                          className="ap-inline-panel"
                          data-testid="revoke-admin-form"
                          onSubmit=${(e: SyntheticEvent) => {
                            e.preventDefault()
                            if (revokeCause !== 'security_incident' && revokeCause !== 'operational') return
                            void runAction(member.userId, `관리자 내리기 (${CAUSE_LABELS[revokeCause]})`, () => revokeAdminMember(member.userId, revokeCause))
                          }}
                        >
                          <label className="ap-field">
                            <span>관리자를 내리는 이유</span>
                            <select
                              className="ap-input"
                              required
                              aria-label="관리자를 내리는 이유"
                              value=${revokeCause}
                              onChange=${(e: SyntheticEvent) => setRevokeCause((e.currentTarget as HTMLSelectElement).value as RevokeAdminCause | '')}
                            >
                              <option value="">이유를 고르세요…</option>
                              ${REVOKE_ADMIN_CAUSES.map((c) => html`
                                <option key=${c} value=${c}>${CAUSE_LABELS[c]}</option>
                              `)}
                            </select>
                          </label>
                          <div className="ap-acct-actions">
                            <button
                              type="submit"
                              className="btn-primary"
                              disabled=${busy || (revokeCause !== 'security_incident' && revokeCause !== 'operational')}
                            >
                              관리자 내리기 확인
                            </button>
                            <button type="button" className="btn-ghost" onClick=${() => { setConfirming(null); setRevokeCause('') }}>
                              취소
                            </button>
                          </div>
                        </form>
                      `}

                      ${confirmingHere === 'delete' && html`
                        <div className="ap-inline-panel ap-inline-panel--err" data-testid="delete-member-confirm">
                          <span>
                            <code className="mono">${member.userId}</code> 을(를) 지워요. 되돌릴 수 없어요. 마지막으로 남은 관리자는 지울 수 없어요.
                          </span>
                          <div className="ap-acct-actions">
                            <button
                              type="button"
                              className="btn-primary ap-danger-solid"
                              disabled=${busy}
                              onClick=${() => { void runAction(member.userId, '삭제', () => deleteMember(member.userId)) }}
                            >
                              삭제 확인
                            </button>
                            <button type="button" className="btn-ghost" onClick=${() => setConfirming(null)}>
                              취소
                            </button>
                          </div>
                        </div>
                      `}
                    </li>
                  `
                })}
              </ul>
            `}
    </section>
  `
}
