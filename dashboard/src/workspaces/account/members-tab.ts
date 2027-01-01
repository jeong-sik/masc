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
 * - `POST /api/v1/auth/members/:id/end-credentials` (credentials-wire.ts)
 * - `GET /api/v1/auth/members/:id/access` (member-access.ts)
 */

import { html } from '../../lib/html'
import { matchesEveryWord } from '../../lib/match-words'
import {
  type ReactElement,
  useCallback,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, bootstrapAuthSession, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import { classifyOutboxApiError } from '../../core/mutation-outbox'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { pushShellToast } from '../../shell/shell-state'
import { ShortId } from '../../components/common/short-id'
import './account-ux.css'
import {
  AccountFilterBar,
  useAccountListNav,
  useAccountSlashSearchFocus,
} from './account-keyboard'
import { credentialsEndedBefore, endMemberCredentials, listStandingCredentials, type EndedCredentials } from './credentials-wire'
import { MemberAccessPanel } from './member-access'
import { MemberLeavingLists } from './member-leaving'
import {
  CAUSE_WORDS,
  HELD_WORDS,
  LOCAL_OPERATOR_WORDS,
  ROLE_WORDS,
  THIS_BROWSER_ENDS_WORDS,
  endedWords,
  formatUtcTime,
  letInByLabel,
  memberLastUseWords,
} from './words'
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
  type MemberStatus,
  type MembersList,
  type PermissionSetRecord,
  type RevokeAdminCause,
} from './wire'

const STATUS_WORDS: Readonly<Record<MemberStatus, string>> = Object.freeze({
  active: '활성',
  disabled: '비활성',
  unrecognised: '알 수 없는 상태',
})

// The row actions that wait for a second click. One confirmation is open at a
// time, so opening one closes whichever was open.
type Recheck = 'member' | 'permissions' | 'credentials'
type ConfirmAction = 'disable' | 'end-credentials' | 'grant-admin' | 'revoke-admin' | 'detach-permission-set' | 'delete'

interface Confirming {
  readonly action: ConfirmAction
  readonly userId: string
}

/** What a person who stops being an Admin takes along: the server ends the invitations they issued. */
const INVITES_END_WORDS = '이 관리자가 낸, 아직 쓰지 않은 초대도 끝납니다.'

/** What becomes of a person without their set. An Admin only keeps one for the time after. The block of an attachment that
 *  did not reach the record stays: only another attachment ends it. */
function detachWords(role: MemberRecord['role'], attachPending: boolean): string {
  if (role === 'admin') return '관리자인 동안에는 달라지는 것이 없고, 관리자에서 내리면 구성원 권한을 모두 갖습니다.'
  return attachPending
    ? '권한 묶음 붙이기가 보류 중이라, 떼어도 이 구성원은 계속 아무 작업도 할 수 없습니다. 먼저 묶음을 다시 붙여 보류를 푸세요.'
    : '이 구성원은 구성원 권한을 모두 다시 갖습니다. 계속 제한하려면 떼지 말고 다른 묶음으로 바꾸세요.'
}

const NO_MEMBERS: MembersList = Object.freeze({ recordedSinceMs: null, members: [] })

function endCredentialsFailedWords(error: ApiError, ended: EndedCredentials): string {
  return ended.sessions + ended.pats === 0
    ? `로그인과 토큰을 끝내지 못했습니다: ${error.message}`
    : `${endedWords(ended)}를 끝낸 뒤 멈췄습니다. 나머지는 남아 있습니다: ${error.message}`
}

export function MembersTab(): ReactElement {
  const epoch = sessionEpoch.value
  const session = authSession.value
  const myUserId = session.kind === 'signed_in' ? session.accountId : null
  const [{ recordedSinceMs, members }, setList] = useState<MembersList>(NO_MEMBERS)
  // Null while the sets are not read, or could not be.
  const [readSets, setReadSets] = useState<readonly PermissionSetRecord[] | null>(null)
  const permissionSets = readSets ?? []
  const [selectedSetByUser, setSelectedSetByUser] = useState<Readonly<Record<string, string>>>({})
  const [accessRefreshSeq, setAccessRefreshSeq] = useState(0)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [busyUserIds, setBusyUserIds] = useState<ReadonlySet<string>>(() => new Set())
  const activeWrites = useRef(new Map<string, symbol>())
  // The lock outlives the HTTP write if its follow-up read also failed.
  const unresolved = useRef(new Map<string, Recheck>())
  const [blocked, setBlocked] = useState<ReadonlySet<string>>(() => new Set())
  const [confirming, setConfirming] = useState<Confirming | null>(null)
  const [revokeCause, setRevokeCause] = useState<RevokeAdminCause | ''>('')
  const [loadedOnce, setLoadedOnce] = useState(false)
  const [accessOpenFor, setAccessOpenFor] = useState<string | null>(null)
  const [query, setQuery] = useState('')
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)
  const sectionRef = useRef<HTMLElement | null>(null)
  const searchInputRef = useRef<HTMLInputElement | null>(null)

  const reload = useCallback(async () => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setLoading(true)
    setError(null)
    const checking = new Map(unresolved.current)
    const [membersRes, setsRes, credentials] = await Promise.all([
      listMembers(undefined, ctrl.signal),
      listPermissionSets(undefined, ctrl.signal),
      [...checking.values()].includes('credentials') ? listStandingCredentials(ctrl.signal) : null,
    ])
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (membersRes.ok) {
      setList(membersRes.value)
      setLoadedOnce(true)
      for (const [userId, need] of checking) {
        const member = membersRes.value.members.find(row => row.userId === userId)
        if (member) {
          if (need === 'permissions' && !setsRes.ok) continue
          if (need === 'credentials') {
            if (!credentials?.ok) continue
            if (credentials.value.identities.has(userId)) {
              const person = credentials.value.people.find(row => row.userId === userId)
              const counts = { sessions: person?.sessions.length ?? 0, pats: person?.pats.length ?? 0 }
              pushShellToast(`${userId} · 다시 확인한 현재 로그인 ${counts.sessions}개, 토큰 ${counts.pats}개`, 'info')
            } else if (member.status === 'active' && member.held.length === 0) continue
          }
        }
        unresolved.current.delete(userId)
      }
      if (checking.size) setBlocked(new Set(unresolved.current.keys()))
    } else if (membersRes.error.kind !== 'epoch_stale' && membersRes.error.kind !== 'aborted') {
      setError(membersRes.error.message)
    }
    if (setsRes.ok) {
      const liveIds = new Set(setsRes.value.sets.map((ps) => ps.id))
      setReadSets(setsRes.value.sets)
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
      setReadSets(null)
      setError(`권한 묶음 목록을 불러오지 못했습니다: ${setsRes.error.message}`)
    }
    setLoading(false)
  }, [])

  useEffect(() => {
    mountedRef.current = true
    setList(NO_MEMBERS)
    setReadSets(null)
    setSelectedSetByUser({})
    setAccessRefreshSeq(0)
    setLoadedOnce(false)
    setError(null)
    activeWrites.current.clear()
    unresolved.current.clear()
    setBlocked(new Set())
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
  useUnnamedReads(() => { void reload() })

  // The buttons of a person are off while something is done to them. What an Admin does to themselves can end the session
  // of this browser or take the Admin role from it, also when the answer is an error or comes after this screen closed. So
  // who is signed in is read again first, as after 로그아웃. `shown` says whether this screen is still there.
  const actOn = async <T>(
    userId: string,
    send: () => Promise<Result<T, ApiError>>,
    tell: (res: Result<T, ApiError>, shown: boolean) => Promise<void>,
  ) => {
    if (!mountedRef.current || !isEpochCurrent(epoch) || activeWrites.current.has(userId) || unresolved.current.has(userId)) return
    const startEpoch = currentSessionEpoch()
    const token = Symbol()
    activeWrites.current.set(userId, token)
    setBusyUserIds((prev) => {
      const next = new Set(prev)
      next.add(userId)
      return next
    })
    setError(null)
    try {
      const res = await send()
      if (!isEpochCurrent(startEpoch)) return
      if (userId === myUserId) await bootstrapAuthSession()
      else if (!mountedRef.current) return
      await tell(res, mountedRef.current && isEpochCurrent(startEpoch))
    } finally {
      if (mountedRef.current && activeWrites.current.get(userId) === token) {
        activeWrites.current.delete(userId)
        setBusyUserIds((prev) => {
          if (!prev.has(userId)) return prev
          const next = new Set(prev)
          next.delete(userId)
          return next
        })
      }
    }
  }

  const finishAction = async (userId: string, said: string, shown: boolean, confirmed: boolean) => {
    pushShellToast(said, confirmed ? 'success' : 'warning')
    if (!shown) return
    setConfirming((prev) => prev?.userId === userId ? null : prev)
    setSelectedSetByUser((prev) => {
      if (!Object.hasOwn(prev, userId)) return prev
      const next = { ...prev }
      delete next[userId]
      return next
    })
    setAccessRefreshSeq((prev) => prev + 1)
    // A response can disappear after the change has committed. Reread
    // both lists and let the operator decide whether to act again.
    await reload()
  }

  const unknownAction = (userId: string, label: string, error: ApiError, shown: boolean, need: Recheck) => {
    if (shown) {
      unresolved.current.set(userId, need)
      setBlocked(new Set(unresolved.current.keys()))
    }
    const detail = error.kind === 'server' ? ' ' + error.message : ''
    return finishAction(userId, `${userId} · ${label} 결과를 확인하지 못했습니다. 다시 시도하기 전에 현재 상태를 확인하세요.${detail}`, shown, false)
  }

  const runAction = (userId: string, label: string, send: () => Promise<Result<unknown, ApiError>>, need: Recheck = 'member') =>
    actOn(userId, send, async (res, shown) => {
      if (res.ok) await finishAction(userId, `${label}: ${userId}`, shown, true)
      else if (classifyOutboxApiError(res.error) === 'reconciling') await unknownAction(userId, label, res.error, shown, need)
      else if (shown) setError(res.error.message)
      else pushShellToast(`${label} 실패: ${res.error.message}`, 'error')
    })

  const endCredentials = (userId: string) => actOn(userId, () => endMemberCredentials(userId), async (res, shown) => {
    if (res.ok) {
      await finishAction(userId, `로그인과 토큰을 모두 끝냈습니다 (${endedWords(res.value)}): ${userId}`, shown, true)
      return
    }
    const ended = credentialsEndedBefore(res.error)
    if (!ended && classifyOutboxApiError(res.error) === 'reconciling') {
      await unknownAction(userId, '로그인과 토큰 종료', res.error, shown, 'credentials')
      return
    }
    const said = ended ? endCredentialsFailedWords(res.error, ended) : res.error.message
    if (shown) {
      // Some may have ended before it stopped, and an open 권한 보기 counts the tokens.
      setAccessRefreshSeq((prev) => prev + 1)
      setError(said)
    } else {
      pushShellToast(said, 'error')
    }
  })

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

  const filteredMembers = members.filter((member) => {
    const attachedSet = member.role === 'player' ? undefined : holderToSet.get(member.userId)
    return matchesEveryWord(query, [
      member.userId,
      formatIdentity(member.identity),
      ROLE_WORDS[member.role],
      member.role,
      STATUS_WORDS[member.status],
      member.status,
      attachedSet?.name,
      attachedSet?.id,
      ...member.held.flatMap((change) => [change, HELD_WORDS[change]]),
    ])
  })

  const navEnabled = !loading && filteredMembers.length > 0
  useAccountSlashSearchFocus(searchInputRef, !loading && members.length > 0)
  const { cursorKey } = useAccountListNav({
    keys: filteredMembers.map((m) => m.userId),
    rowAttr: 'data-member-id',
    containerRef: sectionRef,
    enabled: navEnabled,
    onActivate: (userId) => {
      setAccessOpenFor((prev) => (prev === userId ? null : userId))
    },
  })

  return html`
    <section ref=${sectionRef} className="ap-card" data-testid="account-members-tab">
      <header className="ap-card-head">
        <div>
          <h2 className="ap-card-title">구성원 (${members.length})</h2>
          <p className="ap-card-sub">
            관리자 전용 화면입니다. 역할 변경·비활성화·삭제를 관리합니다. 마지막 관리자는 해제하거나 삭제할 수 없습니다.
            마지막 사용은 열린 로그인과 모든 토큰에서 읽습니다. 끝난 로그인의 사용 기록은 남지 않습니다.
          </p>
        </div>
        <${RefreshButton} onRefresh=${reload} />
      </header>

      ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}

      ${!loading && members.length > 0 && html`
        <${AccountFilterBar}
          inputRef=${searchInputRef}
          value=${query}
          onChange=${setQuery}
          shown=${filteredMembers.length}
          total=${members.length}
          label="구성원 필터"
          placeholder="구성원 필터 (ID, 계정, 역할, 상태, 묶음)"
          testId="members-filter-bar"
        />
        <p className="ap-acct-filter-hint">J / K 이동 · Enter 권한 보기 토글 · / 필터</p>
      `}

      ${loading
        ? html`<p className="ap-muted">구성원 목록을 불러오는 중…</p>`
        : members.length === 0
          ? (error || !loadedOnce ? null : html`<p className="ap-muted">등록된 구성원이 없습니다.</p>`)
          : filteredMembers.length === 0
            ? html`<p className="ap-muted">검색 조건에 맞는 구성원이 없습니다.</p>`
            : html`
              <ul className="ap-acct-list">
                ${filteredMembers.map((member) => {
                  const waiting = blocked.has(member.userId)
                  const busy = waiting || busyUserIds.has(member.userId)
                  const confirmingHere = confirming !== null && confirming.userId === member.userId ? confirming.action : null
                  const attachedSet = member.role === 'player' ? undefined : holderToSet.get(member.userId)
                  const rawSelected = selectedSetByUser[member.userId]
                  const chosenSetId = (rawSelected !== undefined && permissionSets.some((ps) => ps.id === rawSelected))
                    ? rawSelected
                    : (attachedSet?.id ?? '')
                  // The set they hold is written again only to close an attachment that did not reach the record.
                  const attachPending = member.held.includes('policy_revoke')
                  const holdsChosen = chosenSetId === attachedSet?.id
                  const attachWord = attachedSet === undefined
                    ? '묶음 붙이기'
                    : holdsChosen && attachPending ? '묶음 다시 붙이기' : '묶음 바꾸기'
                  // A log restored from before they became an Admin can hold a revocation of somebody who is none. Only
                  // the same change ends that block.
                  const revokePending = member.held.includes('revoke')
                  return html`
                    <li
                      key=${member.userId}
                      className="ap-acct-row ap-acct-row--col"
                      data-member-id=${member.userId}
                      data-kbd-cursor=${cursorKey === member.userId ? 'true' : undefined}
                    >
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
                                title="관리자 권한 동안 적용하지 않으며, 해제 시 다시 적용합니다."
                              >
                                묶음: ${attachedSet.name} (관리자라 쓰지 않음)
                              </span>
                            `}
                            ${member.held.map((h) => html`
                              <span key=${h} className="ap-badge ap-badge--err" data-held=${h} title="기록되지 않은 변경입니다. 같은 변경을 다시 실행하세요.">보류: ${HELD_WORDS[h]}</span>
                            `)}
                          </div>
                          <div className="ap-muted mono">${formatIdentity(member.identity)}</div>
                          <div className="ap-muted mono" data-testid="member-joined">
                            가입 ${formatUtcTime(member.joinedAtMs)} · ${letInByLabel(member.joinedThrough)}: ${member.letInBy === null
                              ? LOCAL_OPERATOR_WORDS
                              : html`<${ShortId} value=${member.letInBy} what="구성원 ID" />`}
                          </div>
                          <div className="ap-muted mono" data-testid="member-last-use">
                            ${memberLastUseWords(member.lastUsedAtMs, recordedSinceMs)}
                          </div>
                          ${attachPending && member.role === 'member' && readSets?.length === 0 && html`
                            <div className="ap-muted">붙일 권한 묶음이 없습니다. 「권한 묶음」 화면에서 먼저 만드세요.</div>
                          `}
                        </div>

                        ${waiting && html`<p role="status">변경 후 상태를 읽지 못했습니다. 새로고침하면 다시 확인합니다.</p>`}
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
                              data-action="open-detach-permission-set"
                              onClick=${() => toggleConfirm('detach-permission-set', member.userId)}
                            >
                              묶음 떼기
                            </button>
                          `}
                          ${member.role === 'member' && permissionSets.length > 0 && html`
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
                              ${!attachedSet && html`<option value="">권한 묶음을 선택하세요</option>`}
                              ${permissionSets.map((ps) => html`
                                <option key=${ps.id} value=${ps.id}>${ps.name}</option>
                              `)}
                            </select>
                            <button
                              type="button"
                              className="btn-ghost"
                              disabled=${busy || !chosenSetId || (holdsChosen && !attachPending)}
                              data-action="attach-permission-set"
                              onClick=${() => {
                                const targetSet = permissionSets.find((ps) => ps.id === chosenSetId)
                                if (!targetSet) return
                                const setName = targetSet.name
                                void runAction(member.userId, `권한 ${attachWord} (${setName})`, () => attachMemberPermissionSet(member.userId, chosenSetId), 'permissions')
                              }}
                            >
                              ${attachWord}
                            </button>
                          `}
                          ${member.status === 'active'
                            ? html`
                                <button
                                  type="button"
                                  className="btn-ghost"
                                  disabled=${busy}
                                  data-action="open-disable"
                                  onClick=${() => toggleConfirm('disable', member.userId)}
                                >
                                  비활성화
                                </button>
                                <button
                                  type="button"
                                  className="btn-ghost"
                                  disabled=${busy}
                                  data-action="open-end-credentials"
                                  onClick=${() => toggleConfirm('end-credentials', member.userId)}
                                >
                                  로그인과 토큰 모두 끝내기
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

                          ${(member.role === 'admin' || revokePending) && html`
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

                      ${confirmingHere === 'detach-permission-set' && attachedSet && html`
                        <div className="ap-inline-panel" data-testid="detach-permission-set-confirm">
                          <span>
                            <code className="mono">${member.userId}</code> 계정에서 묶음 <strong>${attachedSet.name}</strong> 항목을 뗍니다. ${detachWords(member.role, attachPending)}
                          </span>
                          <div className="ap-acct-actions">
                            <button
                              type="button"
                              className="btn-primary"
                              disabled=${busy}
                              data-action="confirm-detach-permission-set"
                              onClick=${() => {
                                void runAction(member.userId, `권한 묶음 떼기 (${attachedSet.name})`, () => detachMemberPermissionSet(member.userId), 'permissions')
                              }}
                            >
                              묶음 떼기 확인
                            </button>
                            <button type="button" className="btn-ghost" onClick=${() => setConfirming(null)}>
                              취소
                            </button>
                          </div>
                        </div>
                      `}

                      ${confirmingHere === 'disable' && html`
                        <div className="ap-inline-panel ap-inline-panel--err ap-inline-panel--col">
                          <span role="alert">
                            <code className="mono">${member.userId}</code> 계정을 비활성화합니다. 로그인과 토큰이 모두 끝나고, 다시 켜도 돌아오지 않습니다. 다시 켤 때까지 로그인할 수 없습니다.
                            ${member.role === 'admin' && ` ${INVITES_END_WORDS}`}
                            ${member.userId === myUserId && ` ${THIS_BROWSER_ENDS_WORDS}`}
                          </span>
                          <${MemberLeavingLists} userId=${member.userId} leaving="disable" />
                          <div className="ap-acct-actions">
                            <button
                              type="button"
                              className="btn-primary ap-danger-solid"
                              disabled=${busy}
                              data-action="confirm-disable"
                              onClick=${() => { void runAction(member.userId, '비활성화', () => disableMember(member.userId)) }}
                            >
                              비활성화 확인
                            </button>
                            <button type="button" className="btn-ghost" onClick=${() => setConfirming(null)}>
                              취소
                            </button>
                          </div>
                        </div>
                      `}

                      ${confirmingHere === 'end-credentials' && html`
                        <div className="ap-inline-panel ap-inline-panel--err">
                          <span role="alert">
                            <code className="mono">${member.userId}</code> 계정의 로그인과 토큰을 모두 끝냅니다. 구성원으로 남고 다시 로그인할 수 있습니다. 이 계정이 낸 초대와 연결한 Slack 계정은 그대로 남습니다. 들어오지 못하게 하려면 비활성화하세요.
                            ${member.userId === myUserId && ` ${THIS_BROWSER_ENDS_WORDS}`}
                          </span>
                          <div className="ap-acct-actions">
                            <button
                              type="button"
                              className="btn-primary ap-danger-solid"
                              disabled=${busy}
                              data-action="confirm-end-credentials"
                              onClick=${() => { void endCredentials(member.userId) }}
                            >
                              로그인과 토큰 모두 끝내기 확인
                            </button>
                            <button type="button" className="btn-ghost" onClick=${() => setConfirming(null)}>
                              취소
                            </button>
                          </div>
                        </div>
                      `}

                      ${confirmingHere === 'grant-admin' && html`
                        <div className="ap-inline-panel" data-testid="grant-admin-confirm">
                          <span>
                            <code className="mono">${member.userId}</code> 계정을 관리자로 올립니다. 구성원·초대 관리 및 다른 관리자 해제 권한이 부여됩니다.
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
                            void runAction(member.userId, `관리자 내리기 (${CAUSE_WORDS[revokeCause]})`, () => revokeAdminMember(member.userId, revokeCause))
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
                              <option value="">이유를 선택하세요…</option>
                              ${REVOKE_ADMIN_CAUSES.map((c) => html`
                                <option key=${c} value=${c}>${CAUSE_WORDS[c]}</option>
                              `)}
                            </select>
                          </label>
                          <span>
                            ${member.role === 'admin'
                              ? INVITES_END_WORDS
                              : '지금은 관리자가 아닙니다. 기록되지 않은 관리자 내리기를 다시 기록해서 보류를 풉니다.'}
                          </span>
                          ${revokeCause === 'security_incident' && html`
                            <span data-testid="revoke-admin-ends-credentials">
                              이 구성원의 로그인과 토큰도 모두 끝나고 돌아오지 않습니다. 일반 구성원으로 다시 로그인할 수 있습니다.
                              ${member.userId === myUserId && ` ${THIS_BROWSER_ENDS_WORDS}`}
                            </span>
                          `}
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
                        <div className="ap-inline-panel ap-inline-panel--err ap-inline-panel--col" data-testid="delete-member-confirm">
                          <span role="alert">
                            <code className="mono">${member.userId}</code> 계정을 삭제합니다. 로그인과 토큰도 모두 끝납니다. 되돌릴 수 없으며, 마지막 관리자는 삭제할 수 없습니다.
                            ${member.role === 'admin' && ` ${INVITES_END_WORDS}`}
                            ${member.userId === myUserId && ` ${THIS_BROWSER_ENDS_WORDS}`}
                          </span>
                          <${MemberLeavingLists} userId=${member.userId} leaving="delete" />
                          <div className="ap-acct-actions">
                            <button
                              type="button"
                              className="btn-primary ap-danger-solid"
                              disabled=${busy}
                              data-action="confirm-delete"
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
