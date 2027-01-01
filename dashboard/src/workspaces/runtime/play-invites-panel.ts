import { html } from '../../lib/html'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import { useEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { isEpochCurrent } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import { apiGet, apiMutate } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'
import {
  decodeInvites, decodeIssuedInvite, decodeRevokedInvite, INVITE_NAME_MAX,
  type Invite, type InviteTarget, type IssuedInvite,
} from './play-wire'

const INVITES_PATH = '/api/v1/play/invites'
// What the form starts with; the server decides the allowed range.
const DEFAULT_INVITE_HOURS = '24'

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
  const [confirming, setConfirming] = useState<InviteTarget | null>(null)
  const [status, setStatus] = useState('')
  // A release retry may only run while there is no open invitation.
  const [unreleased, setUnreleased] = useState<readonly string[]>([])
  const operation = useRef(0)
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
    const result = await apiGet(INVITES_PATH, { decode: decodeInvites })
    if (!mountedRef.current || !isEpochCurrent(epoch) || reading !== loads.current) return
    const invites = result.ok ? result.value : null
    setConfirming(held => held && invites?.some(invite =>
      invite.name === held.name && invite.revision === held.revision) ? held : null)
    setList(invites !== null
      ? { kind: 'read', invites }
      : { kind: 'unreadable', reason: result.ok ? '초대 목록의 형식을 읽을 수 없습니다.' : result.error.message })
  }

  useUnnamedReads(() => { if (list.kind !== 'unread') void load() })

  const issue = async () => {
    if (busyRef.current) return
    const count = Number(hours)
    if (!Number.isSafeInteger(count) || count < 1) {
      setStatus('유효 시간은 정수 시간으로 적어 주세요.')
      return
    }
    busyRef.current = true
    setBusy(true)
    operation.current++
    setStatus('초대를 만드는 중…')
    try {
      const sent = { name: name.trim(), hours: count }
      const result = await apiMutate('POST', INVITES_PATH, sent, {
        decode: (raw, status) => decodeIssuedInvite(raw, status, sent),
      })
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      const invite = result.ok ? result.value : null
      if (invite === null) {
        const refused = !result.ok && result.error.status !== null
          && result.error.status >= 400 && result.error.status < 500 && result.error.status !== 408
        setStatus(refused
          ? '초대를 만들지 못했습니다: ' + result.error.message
          : sent.name + ' 초대가 만들어졌는지 확인하지 못했습니다. 다시 만들기 전에 목록을 확인하세요.')
        void load()
        return
      }
      setUnreleased(held => held.filter(guest => guest !== invite.name))
      setIssued(invite)
      setName('')
      setStatus('')
      void load()
    } finally {
      busyRef.current = false
      if (mountedRef.current && isEpochCurrent(epoch)) setBusy(false)
    }
  }

  const revoke = async (target: InviteTarget) => {
    if (busyRef.current) return
    const guest = target.name
    const releaseOnly = target.revision === 'none'
    const done = () => setUnreleased(held => held.filter(item => item !== guest))
    busyRef.current = true
    operation.current++
    setBusy(true)
    setStatus(guest + (releaseOnly ? ' 님의 조종권을 놓는 중…' : ' 초대를 취소하는 중…'))
    try {
      const path = INVITES_PATH + '/' + encodeURIComponent(guest)
        + '?expected_revision=' + encodeURIComponent(target.revision)
      const result = await apiMutate('DELETE', path, undefined, {
        decode: (raw, status) => decodeRevokedInvite(raw, status, target),
      })
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      setConfirming(null)
      const receipt = result.ok ? result.value : null
      if (!result.ok && result.error.status === 409 && result.error.code === 'revision_conflict') {
        done()
        setStatus(guest + ' 초대 목록이 바뀌어 처리하지 않았습니다. 목록을 다시 확인하세요.')
      } else if (!result.ok && result.error.status === 404 && result.error.code === 'no_such_invite'
          && isRecord(result.error.body) && result.error.body.name === guest
          && result.error.body.revision === target.revision && releaseOnly) {
        done()
        setStatus(guest + ' 이름으로 열린 초대도 쥔 조종권도 없습니다.')
      } else if (receipt === null) {
        setStatus(guest + (releaseOnly ? ' 님의 조종권 반환' : ' 초대 취소')
          + ' 결과를 확인하지 못했습니다. 목록을 다시 확인하세요.')
      } else if (receipt.kind === 'release-failed') {
        setUnreleased(held => held.includes(guest) ? held : [...held, guest])
        setStatus(guest + ' 초대는 취소했지만 DOS 조종권을 놓지 못했습니다: ' + receipt.reason)
      } else {
        done()
        setStatus(guest + (receipt.kind === 'released' ? ' 님의 조종권을 놓았습니다.' : ' 초대를 취소했습니다.'))
      }
      if (!releaseOnly && issued?.name === guest) setIssued(null)
      void load()
    } finally {
      busyRef.current = false
      if (mountedRef.current && isEpochCurrent(epoch)) setBusy(false)
    }
  }

  const copy = async (link: string) => {
    const id = ++operation.current
    const copied = await copyToClipboard(link)
    if (mountedRef.current && isEpochCurrent(epoch) && id === operation.current) {
      setStatus(copied ? '링크를 복사했습니다.' : '링크를 복사하지 못했습니다. 직접 선택해 복사해 주세요.')
    }
  }

  const confirms = (invite: Invite) =>
    confirming?.name === invite.name && confirming.revision === invite.revision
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
          <input aria-label="초대할 사람 이름" className="ap-input" placeholder="이름" disabled=${busy} value=${name} maxLength=${INVITE_NAME_MAX}
            onChange=${(event: { currentTarget: HTMLInputElement }) => setName(event.currentTarget.value)} />
          <input aria-label="유효 시간(시간)" className="ap-input" type="number" min=${1} step=${1} disabled=${busy} value=${hours} style=${{ width: '6em' }}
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
              <input aria-label="초대 링크" className="ap-input" readOnly value=${issued.link} style=${{ flex: 1, minWidth: 0 }}
                onFocus=${(event: { currentTarget: HTMLInputElement }) => event.currentTarget.select()} />
              <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => { void copy(issued.link) }}>복사</button>
            </div>
          </div>
        `}
        ${list.kind === 'loading' && html`<div style=${{ fontSize: 'var(--fs-12)' }}>초대 목록을 읽고 있습니다.</div>`}
        ${list.kind === 'unreadable' && html`
          <div role="alert" style=${{ fontSize: 'var(--fs-12)' }}>초대 목록을 읽지 못했습니다: ${list.reason}</div>
        `}
        ${unreleased.map(guest => html`
          <button key=${guest} type="button" className="btn-ghost" style=${{ justifySelf: 'start' }} disabled=${busy}
            onClick=${() => { void revoke({ name: guest, revision: 'none' }) }}>${guest} 님의 조종권 다시 놓기</button>
        `)}
        ${list.kind === 'read' && (list.invites.length === 0
          ? html`<div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>열린 초대가 없습니다.</div>`
          : html`
            <ul aria-label="열린 초대" style=${{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 'var(--sp-1)' }}>
              ${list.invites.map((invite, index) => html`
                <li
                  key=${invite.name + '\0' + invite.expiresAt + '\0' + index}
                  style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center', fontSize: 'var(--fs-12)' }}
                  onKeyDown=${confirms(invite) ? (e: ReactKeyboardEvent) => {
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
                  ${!withAction.has(invite) ? null : confirms(invite)
                    ? html`
                      <button type="button" className="btn-ghost" disabled=${busy}
                        onKeyDown=${preventRepeatedEnter}
                        onClick=${() => { void revoke(invite) }}>취소 확정</button>
                      <button type="button" className="btn-ghost" disabled=${busy}
                        onClick=${() => setConfirming(null)}>그대로 두기</button>
                    `
                    : html`<button type="button" className="btn-ghost" disabled=${busy}
                        onClick=${() => setConfirming(invite)}>${invite.expired ? '목록에서 지우기' : '초대 취소'}</button>`}
                </li>
              `)}
            </ul>
          `)}
        <div aria-live="polite" style=${{ fontSize: 'var(--fs-12)' }}>${status}</div>
      </div>
    </details>
  `
}
