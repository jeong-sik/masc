import { html } from '../../lib/html'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import { useEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { isEpochCurrent } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import { apiGet, apiMutate } from '../../core/transport'
import { inputStyle } from './addon-instance-detail'
import { decodeInvites, decodeIssuedInvite, decodeRevokedInvite, type Invite, type IssuedInvite } from './play-wire'

const INVITES_PATH = '/api/v1/play/invites'
// What the form starts with; the server decides the allowed range.
const DEFAULT_INVITE_HOURS = '24'
// lib/play/play_invite.ml `max_name_length`; the server refuses a longer name.
const INVITE_NAME_MAX = 32

type InviteList =
  | { readonly kind: 'unread' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'unreadable'; readonly reason: string }
  | { readonly kind: 'read'; readonly invites: readonly Invite[] }

function expiryText(invite: Invite): string {
  const at = new Date(invite.expiresAt)
  const when = Number.isNaN(at.getTime())
    ? invite.expiresAt
    : at.toLocaleString('ko-KR', { month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' })
  return invite.expired ? when + '에 끝났습니다' : when + '까지'
}

// The server revokes by name: every open invite with that name at once. So
// one row per name carries the button, the live one when there is one; an
// expired row beside a live one of the same name has none.
function actionRows(invites: readonly Invite[]): ReadonlySet<Invite> {
  const chosen = new Map<string, Invite>()
  for (const invite of invites) {
    const held = chosen.get(invite.name)
    if (held === undefined || (held.expired && !invite.expired)) chosen.set(invite.name, invite)
  }
  return new Set(chosen.values())
}

/**
 * Invitations to the shared game room, for an administrator. A guest opens
 * the link the issue answer returns; the list never shows a link again.
 */
export function PlayInvitesPanel({ epoch }: { epoch: number }) {
  const [list, setList] = useState<InviteList>({ kind: 'unread' })
  const [name, setName] = useState('')
  const [hours, setHours] = useState(DEFAULT_INVITE_HOURS)
  const [busy, setBusy] = useState(false)
  const [issued, setIssued] = useState<IssuedInvite | null>(null)
  const [confirming, setConfirming] = useState<string | null>(null)
  const [status, setStatus] = useState('')
  // A revoke that let the invite go but not the DOS controller: sending it again releases again.
  const [unreleased, setUnreleased] = useState<string | null>(null)
  const loads = useRef(0)
  const mountedRef = useRef(true)
  const busyRef = useRef(false)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const load = async () => {
    const reading = ++loads.current
    setList(held => held.kind === 'read' ? held : { kind: 'loading' })
    const result = await apiGet<unknown>(INVITES_PATH)
    if (!mountedRef.current || !isEpochCurrent(epoch) || reading !== loads.current) return
    const invites = result.ok ? decodeInvites(result.value) : null
    setList(invites !== null
      ? { kind: 'read', invites }
      : { kind: 'unreadable', reason: result.ok ? '초대 목록의 형식을 읽을 수 없습니다.' : result.error.message })
  }

  useUnnamedReads(() => { if (list.kind !== 'unread') void load() })

  const issue = async () => {
    if (busyRef.current) return
    const count = Number(hours)
    if (!Number.isInteger(count)) {
      setStatus('유효 시간은 정수 시간으로 적어 주세요.')
      return
    }
    busyRef.current = true
    setBusy(true)
    setStatus('초대를 만드는 중…')
    try {
      const result = await apiMutate<unknown>('POST', INVITES_PATH, { name: name.trim(), hours: count })
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      const invite = result.ok ? decodeIssuedInvite(result.value) : null
      if (invite === null) {
        setStatus('초대를 만들지 못했습니다: ' + (result.ok ? '응답의 형식을 읽을 수 없습니다.' : result.error.message))
        // An answer that was lost or unreadable may still have made the invite; the list shows it.
        void load()
        return
      }
      setIssued(invite)
      setName('')
      setStatus('')
      void load()
    } finally {
      busyRef.current = false
      if (mountedRef.current && isEpochCurrent(epoch)) setBusy(false)
    }
  }

  const revoke = async (target: string) => {
    if (busyRef.current) return
    busyRef.current = true
    setBusy(true)
    setStatus(target + ' 초대를 취소하는 중…')
    try {
      const result = await apiMutate<unknown>('DELETE', INVITES_PATH + '/' + encodeURIComponent(target))
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      setConfirming(null)
      const revoked = result.ok ? decodeRevokedInvite(result.value) : null
      if (!result.ok && result.error.status === 404) {
        // Nothing open and no controller held under that name: nothing is left to let go.
        setUnreleased(held => held === target ? null : held)
        setStatus(target + ' 이름으로 열린 초대도 쥔 조종권도 없습니다.')
      } else if (revoked === null) {
        setStatus(target + ' 초대를 취소하지 못했습니다: '
          + (result.ok ? '응답의 형식을 읽을 수 없습니다.' : result.error.message))
      } else if (revoked.releaseError !== null) {
        setUnreleased(target)
        setStatus(target + ' 초대는 취소했지만 DOS 조종권을 놓지 못했습니다: ' + revoked.releaseError)
      } else {
        setUnreleased(held => held === target ? null : held)
        setStatus(target + ' 초대를 취소했습니다.')
      }
      if (result.ok && issued?.name === target) setIssued(null)
      void load()
    } finally {
      busyRef.current = false
      if (mountedRef.current && isEpochCurrent(epoch)) setBusy(false)
    }
  }

  const copy = async (link: string) => {
    if (await copyToClipboard(link)) {
      setStatus('링크를 복사했습니다.')
    } else {
      setStatus('링크를 복사하지 못했습니다. 직접 선택해 복사해 주세요.')
    }
  }

  const withAction = list.kind === 'read' ? actionRows(list.invites) : new Set<Invite>()

  return html`
    <details aria-label="같이 하기 초대" onToggle=${(event: { currentTarget: HTMLDetailsElement }) => {
      if (event.currentTarget.open) void load()
    }}>
      <summary style=${{ cursor: 'pointer', fontSize: 'var(--fs-12)' }}>같이 하기 초대</summary>
      <div style=${{ display: 'grid', gap: 'var(--sp-2)', marginTop: 'var(--sp-2)' }}>
        <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
          초대 링크를 받은 사람은 로그인 없이 화면을 보고, 공용 대화에 말하고, 차례가 오면 DOS를 조종합니다.
        </div>
        <form style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)', alignItems: 'center' }}
          onSubmit=${(event: { preventDefault(): void }) => { event.preventDefault(); void issue() }}>
          <input aria-label="초대할 사람 이름" placeholder="이름" value=${name} maxLength=${INVITE_NAME_MAX} style=${inputStyle}
            onChange=${(event: { currentTarget: HTMLInputElement }) => setName(event.currentTarget.value)} />
          <input aria-label="유효 시간(시간)" type="number" min=${1} step=${1} value=${hours} style=${{ ...inputStyle, width: '6em' }}
            onChange=${(event: { currentTarget: HTMLInputElement }) => setHours(event.currentTarget.value)} />
          <span style=${{ fontSize: 'var(--fs-12)' }}>시간</span>
          <button type="submit" className="btn-ghost" disabled=${busy || name.trim() === ''}>초대 링크 만들기</button>
        </form>
        ${issued !== null && html`
          <div role="group" aria-label="새 초대 링크" style=${{ display: 'grid', gap: 'var(--sp-1)' }}>
            <div style=${{ fontSize: 'var(--fs-12)' }}>
              ${issued.name} 님 초대 링크입니다. 이 링크는 지금 한 번만 보입니다.
            </div>
            <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
              <input aria-label="초대 링크" readOnly value=${issued.link} style=${{ ...inputStyle, flex: 1, minWidth: 0 }}
                onFocus=${(event: { currentTarget: HTMLInputElement }) => event.currentTarget.select()} />
              <button type="button" className="btn-ghost" onClick=${() => { void copy(issued.link) }}>복사</button>
            </div>
          </div>
        `}
        ${list.kind === 'loading' && html`<div style=${{ fontSize: 'var(--fs-12)' }}>초대 목록을 읽고 있습니다.</div>`}
        ${list.kind === 'unreadable' && html`
          <div role="alert" style=${{ fontSize: 'var(--fs-12)' }}>초대 목록을 읽지 못했습니다: ${list.reason}</div>
        `}
        ${unreleased !== null && html`
          <button type="button" className="btn-ghost" style=${{ justifySelf: 'start' }} disabled=${busy}
            onClick=${() => { void revoke(unreleased) }}>${unreleased} 님의 조종권 다시 놓기</button>
        `}
        ${list.kind === 'read' && (list.invites.length === 0
          ? html`<div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>열린 초대가 없습니다.</div>`
          : html`
            <ul aria-label="열린 초대" style=${{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 'var(--sp-1)' }}>
              ${list.invites.map((invite, index) => html`
                <li
                  key=${invite.name + '\0' + invite.expiresAt + '\0' + index}
                  style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center', fontSize: 'var(--fs-12)' }}
                  onKeyDown=${confirming === invite.name ? (e: ReactKeyboardEvent) => {
                    if (!isDismissEscape(e)) return
                    e.preventDefault()
                    e.stopPropagation()
                    e.nativeEvent.stopPropagation()
                    if (busy) return
                    setConfirming(null)
                  } : undefined}
                >
                  <span style=${{ flex: 1 }}>${invite.name}
                    <span style=${{ color: 'var(--fg-2)' }}>${' · ' + expiryText(invite)}</span></span>
                  ${!withAction.has(invite) ? null : confirming === invite.name
                    ? html`
                      <button type="button" className="btn-ghost" disabled=${busy}
                        onKeyDown=${preventRepeatedEnter}
                        onClick=${() => { void revoke(invite.name) }}>취소 확정</button>
                      <button type="button" className="btn-ghost" disabled=${busy}
                        onClick=${() => setConfirming(null)}>그대로 두기</button>
                    `
                    : html`<button type="button" className="btn-ghost" disabled=${busy}
                        onClick=${() => setConfirming(invite.name)}>${invite.expired ? '목록에서 지우기' : '초대 취소'}</button>`}
                </li>
              `)}
            </ul>
          `)}
        <div aria-live="polite" style=${{ fontSize: 'var(--fs-12)' }}>${status}</div>
      </div>
    </details>
  `
}
