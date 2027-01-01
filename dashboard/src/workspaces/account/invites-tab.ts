/**
 * Account → Admin-Only Invitations Tab.
 * Wired to `GET/POST/DELETE /api/v1/auth/invites`.
 */

import { html } from '../../lib/html'
import { canRestoreFocus } from '../../lib/focus-scope'
import { preventRepeatedEnter } from '../../lib/keyboard'
import {
  type ReactElement,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, currentSessionEpoch, isEpochCurrent, workspacePrefix } from '../../core/auth'
import { classifyOutboxApiError } from '../../core/mutation-outbox'
import { pushShellToast } from '../../shell/shell-state'
import { ShortId } from '../../components/common/short-id'
import { tryUuidV7 } from '../../lib/uuid'
import { finishIssue, pendingIssue, sendIssue, type Attempt } from './invite-attempt'
import { stillOpen, useEntryChanges, type CheckedInvite } from './entry-changes'
import { EntryForm, EntrySetBadge, NoSignInYet, nobodyCanComeIn } from './way-in'
import { LOCAL_OPERATOR_WORDS, consumedBy, formatUtcTime, inviteRoleWords, inviteStatusWords } from './words'
import {
  listInvites,
  revokeInvite,
  type InviteRole,
} from './wire'

export function InvitesTab(): ReactElement {
  const { epoch, rows: invites, loading, loadedOnce, blocked, error, setError, reload, create, submitting: issuing } =
    useEntryChanges('invite', listInvites)
  const [role, setRole] = useState<InviteRole>('member')
  const [permissionSetId, setPermissionSetId] = useState<string | null>(null)
  const [issued, setIssued] = useState<CheckedInvite | null>(null)
  const visit = useRef(0)
  const [revokingIds, setRevokingIds] = useState<ReadonlySet<string>>(() => new Set())
  const revokingIdsRef = useRef<Set<string>>(new Set())
  const mountedRef = useRef(true)
  const submitRef = useRef<HTMLButtonElement>(null)
  const listRef = useRef<HTMLUListElement>(null)
  const restoreIssuedFocusRef = useRef(false)
  const pendingRevokeFocusRef = useRef<{ readonly nextId: string | null; readonly origin: HTMLButtonElement; readonly epoch: number } | null>(null)

  useEffect(() => {
    mountedRef.current = true
    revokingIdsRef.current.clear()
    setRevokingIds(new Set())
    setIssued(null)
    restoreIssuedFocusRef.current = false
    pendingRevokeFocusRef.current = null
    return () => { mountedRef.current = false }
  }, [epoch])

  useEffect(() => {
    const hide = () => {
      visit.current++
      setIssued(null)
    }
    window.addEventListener('pagehide', hide)
    return () => window.removeEventListener('pagehide', hide)
  }, [])

  useEffect(() => {
    if (!issued) return
    if (!invites.some(row => stillOpen(row, issued))) {
      setIssued(null)
      return
    }
    const timer = setTimeout(() => setIssued(old => old === issued ? null : old), Math.max(0, issued.expiresAtMs - Date.now()))
    return () => clearTimeout(timer)
  }, [invites, issued])

  const waiting = pendingIssue()
  useEffect(() => {
    if (!waiting || blocked || issuing || !invites.some(row => row.id === waiting.id)) return
    finishIssue(waiting.id)
    setError(`발급 요청 ${waiting.id}의 항목이 목록에 있습니다. 링크를 받지 못했다면 미사용 초대를 해지하세요.`)
  }, [waiting, invites, blocked, issuing, setError])

  const send = (attempt: Attempt) => {
    const started = visit.current
    const gift = attempt.gift
    void create(
      () => sendIssue(attempt),
      (reply, row, actor) => {
        const checked = { ...reply, actor, set: gift.role === 'member' ? gift.permissionSetId : null }
        if (!stillOpen(row, checked) || started !== visit.current) return false
        finishIssue(attempt.id)
        setIssued(checked)
        pushShellToast(`초대를 만들었습니다 (${inviteRoleWords(gift.role)}).`, 'success')
        return true
      },
      '이번 초대 링크를 확인하지 못했습니다. 새로고침으로 요청 ID를 확인하세요. 이미 발급한 링크는 다시 볼 수 없습니다.',
    )
  }

  const handleIssue = (event: SyntheticEvent) => {
    event.preventDefault()
    if (issued || pendingIssue() || blocked || issuing) return
    const id = tryUuidV7()
    if (!id) {
      setError('요청 ID를 만들 수 없어 초대를 보내지 않았습니다.')
      return
    }
    send({ id, gift: role === 'admin' ? { role } : { role, permissionSetId } })
  }

  useEffect(() => {
    if (issued !== null || !restoreIssuedFocusRef.current) return
    restoreIssuedFocusRef.current = false
    if (submitRef.current?.isConnected) {
      submitRef.current.focus()
    }
  }, [issued])

  useEffect(() => {
    if (loading || revokingIds.size > 0) return
    const pending = pendingRevokeFocusRef.current
    if (!pending) return
    pendingRevokeFocusRef.current = null
    if (!isEpochCurrent(pending.epoch) || !canRestoreFocus(pending.origin)) return
    if (pending.nextId !== null) {
      const buttons = listRef.current?.querySelectorAll<HTMLButtonElement>('[data-invite-id] > button')
      const match = buttons
        ? Array.from(buttons).find((btn) => btn.closest<HTMLElement>('[data-invite-id]')?.dataset.inviteId === pending.nextId)
        : undefined
      const target = match ?? buttons?.[0] ?? null
      if (target?.isConnected) {
        target.focus()
        return
      }
    }
    if (submitRef.current?.isConnected) {
      submitRef.current.focus()
    }
  }, [invites, loading, revokingIds])

  const handleRevoke = async (id: string, origin: HTMLButtonElement) => {
    if (blocked || revokingIdsRef.current.has(id)) return
    const revocable = invites.filter(
      (inv) =>
        inv.status.kind === 'open'
        || inv.status.kind === 'expired'
        || inv.status.kind === 'revocation_pending'
        || inv.status.kind === 'issuer_ended',
    )
    const idx = revocable.findIndex((inv) => inv.id === id)
    const remaining = revocable.filter((inv) => inv.id !== id)
    const nextInvite = idx >= 0
      ? (remaining[idx] ?? remaining[idx - 1] ?? null)
      : (remaining[0] ?? null)
    const startEpoch = currentSessionEpoch()
    setError(null)
    revokingIdsRef.current.add(id)
    setRevokingIds((prev) => new Set(prev).add(id))
    try {
      const res = await revokeInvite(id)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        const uncertain = classifyOutboxApiError(res.error) === 'reconciling'
        setError(uncertain ? `초대 해제 결과를 확인하지 못했습니다 (${id}). 최신 목록을 확인하세요.` : res.error.message)
        await reload()
        return
      }
      setIssued(current => current?.id === id ? null : current)
      pushShellToast(`초대를 해지했습니다 (${id}).`, 'info')
      if (await reload() && mountedRef.current && isEpochCurrent(startEpoch)) {
        pendingRevokeFocusRef.current = { nextId: nextInvite?.id ?? null, origin, epoch: startEpoch }
      }
    } finally {
      if (isEpochCurrent(startEpoch)) {
        revokingIdsRef.current.delete(id)
        if (mountedRef.current) {
          setRevokingIds((prev) => {
            if (!prev.has(id)) return prev
            const next = new Set(prev)
            next.delete(id)
            return next
          })
        }
      }
    }
  }

  const creatingBlocked = blocked || issuing || issued !== null || waiting !== null
  // A mounted API does not identify the server's public login origin.
  // SignInGate likewise directs users to the operator's login address.
  const mounted = !!workspacePrefix()
  const fullInviteUrl = issued && !mounted && typeof window !== 'undefined'
    ? new URL(issued.link, window.location.origin).href
    : issued?.link ?? ''

  return html`
    <div className="ap-acct-stack" data-testid="account-invites-tab">
      <section className="ap-card">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">초대 만들기</h2>
            <p className="ap-card-sub">
              새 구성원·관리자용 일회용 초대 링크입니다. 토큰은 한 번만 표시합니다.
            </p>
          </div>
        </header>

        ${nobodyCanComeIn(authSession.value) ? html`<${NoSignInYet} />` : html`
          <${EntryForm} role=${role} value=${permissionSetId} onChange=${setPermissionSetId} busy=${creatingBlocked}
            onSubmit=${(e: SyntheticEvent) => { void handleIssue(e) }}
            submit=${(disabled: boolean) => html`<button ref=${submitRef} type="submit" className="btn-primary" disabled=${disabled} aria-busy=${issuing}>
              ${issuing ? '만드는 중…' : '초대 링크 만들기'}
            </button>`}>
            <label className="ap-field">
              <span>역할</span>
              <select
                className="ap-input"
                name="role"
                value=${role}
                disabled=${creatingBlocked}
                onChange=${(e: SyntheticEvent) => setRole((e.currentTarget as HTMLSelectElement).value as InviteRole)}
              >
                <option value="member">구성원</option>
                <option value="admin">관리자</option>
              </select>
            </label>
          <//>
        `}

        ${waiting && !issuing && html`
          <div className="ap-inline-panel" role="alert" data-testid="invite-waiting">
            <p>초대 발급 결과를 기다리고 있습니다. 빈 목록만으로는 이전 요청이 끝났는지 알 수 없습니다.</p>
            <p>요청 ID <code>${waiting.id}</code> · ${inviteRoleWords(waiting.gift.role)}
              ${waiting.gift.role === 'member' && (waiting.gift.permissionSetId
                ? ` · 권한 묶음 ${waiting.gift.permissionSetId}` : ' · 구성원 권한 전부')}</p>
            <button type="button" className="btn-ghost" data-action="retry-issue"
              disabled=${blocked || invites.some(row => row.id === waiting.id)}
              onClick=${() => { if (pendingIssue()?.id === waiting.id) send(waiting) }}>
              같은 초대 요청 다시 보내기
            </button>
          </div>
        `}

        ${issued && !blocked && invites.some(row => stillOpen(row, issued)) && html`
          <div className="ap-secret-box" role="status" data-testid="issued-invite-link">
            <div className="ap-secret-head">
              <strong>일회용 초대 ${mounted ? '경로' : '링크'} (${inviteRoleWords(issued.role)})</strong>
              <button
                type="button"
                className="btn-ghost"
                onClick=${() => {
                  restoreIssuedFocusRef.current = true
                  setIssued(null)
                }}
              >닫기</button>
            </div>
            ${mounted && html`<p className="ap-muted">이 작업 공간의 공개 로그인 주소는 여기서 확인할 수 없습니다. 운영자가 안내한 서버 주소 뒤에 이 경로를 붙여 전달하세요.</p>`}
            <div className="ap-secret-value">
              <code className="mono">${fullInviteUrl}</code>
              <button
                type="button"
                className="btn-primary"
                onClick=${() => {
                  void copyToClipboard(fullInviteUrl).then((copied) => {
                    if (copied) {
                      pushShellToast(mounted ? '초대 경로를 복사했습니다.' : '초대 링크를 복사했습니다.', 'success')
                    } else {
                      pushShellToast('클립보드 복사에 실패했습니다. 표시된 값을 직접 선택해 복사하세요.', 'error')
                    }
                  })
                }}
              >
                ${mounted ? '경로 복사' : '복사'}
              </button>
            </div>
          </div>
        `}
      </section>

      <section className="ap-card">
        <header className="ap-card-head">
          <h2 className="ap-card-title">초대 (${invites.length})</h2>
          <${RefreshButton} onRefresh=${async () => { await reload() }} />
        </header>

        ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}
        <div role="status">
          ${loading && html`<p className="ap-muted">초대 목록을 불러오는 중…</p>`}
        </div>
        ${loading
          ? null
          : invites.length === 0
            ? (error || !loadedOnce ? null : html`<p className="ap-muted">발급된 초대가 없습니다.</p>`)
            : html`
                <ul ref=${listRef} className="ap-acct-list">
                  ${invites.map((inv) => {
                    const canRevoke =
                      inv.status.kind === 'open'
                      || inv.status.kind === 'expired'
                      || inv.status.kind === 'revocation_pending'
                      || inv.status.kind === 'issuer_ended'
                    const joined = consumedBy(inv.status)
                    const isRevoking = revokingIds.has(inv.id)
                    return html`
                      <li key=${inv.id} className="ap-acct-row" data-invite-id=${inv.id}>
                        <div>
                          <div className="ap-acct-row-top">
                            <${ShortId} value=${inv.id} what="초대 ID" />
                            <span className=${`ap-badge ap-badge--${inv.role === 'admin' ? 'brass' : 'muted'}`}>
                              ${inviteRoleWords(inv.role)}
                            </span>
                            <${EntrySetBadge} set=${inv.permissionSet} />
                            <span className=${`ap-badge ap-badge--${inv.status.kind === 'open' ? 'ok' : inv.status.kind === 'revocation_pending' || inv.status.kind === 'issuer_ended' ? 'warn' : 'muted'}`}>
                              ${inviteStatusWords(inv.status)}
                            </span>
                            ${joined !== null && html`<${ShortId} value=${joined} what="사용한 계정 ID" />`}
                          </div>
                          <div className="ap-muted mono">
                            발급: ${inv.issuer.kind === 'local_operator' ? LOCAL_OPERATOR_WORDS : html`<${ShortId} value=${inv.issuer.userId} what="발급자 ID" />`} ·
                            만료 ${formatUtcTime(inv.expiresAtMs)}
                          </div>
                        </div>
                        ${canRevoke && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            disabled=${isRevoking || blocked}
                            aria-busy=${isRevoking}
                            onKeyDown=${preventRepeatedEnter}
                            onClick=${(event: { currentTarget: HTMLButtonElement }) => { void handleRevoke(inv.id, event.currentTarget) }}
                          >
                            ${isRevoking ? '해지하는 중…' : '해지'}
                          </button>
                        `}
                      </li>
                    `
                  })}
                </ul>
              `}
      </section>
    </div>
  `
}
