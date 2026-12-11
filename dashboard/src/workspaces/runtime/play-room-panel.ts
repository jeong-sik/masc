import { html } from '../../lib/html'
import { useEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { apiGet, apiMutate } from '../../core/transport'
import { formatTimeHms } from '../../lib/format-time'
import { inputStyle } from './addon-instance-detail'
import { isSseResponse, readSse, scheduleSseRetry } from '../../lib/sse-reader'
import {
  decodePlayChange, decodeRoomPage, mergeMessages, roomIdentifier,
  type PlayMachine, type RoomMember, type RoomMessage, type RoomPage,
} from './play-wire'

const ROOM_PATH = '/api/v1/play/room'

type Room =
  | { readonly kind: 'loading' }
  | { readonly kind: 'unreadable'; readonly reason: string }
  | {
      readonly kind: 'read'
      readonly viewer: string | null
      readonly messages: readonly RoomMessage[]
      readonly members: readonly RoomMember[]
      /** Messages older than the oldest one held exist on the server. */
      readonly olderAvailable: boolean
    }

// The newest page joins what is held unless messages it skipped could lie
// between them; then the held ones are dropped rather than shown with a gap.
function withLatest(room: Room, page: RoomPage): Room {
  if (room.kind !== 'read') {
    return { kind: 'read', viewer: page.viewer, messages: page.messages, members: page.members, olderAvailable: page.hasMore }
  }
  const newestHeld = room.messages.at(-1)?.id
  const oldestNew = page.messages[0]?.id
  const gap = page.hasMore && newestHeld !== undefined && oldestNew !== undefined && newestHeld < oldestNew - 1
  return gap
    ? { kind: 'read', viewer: page.viewer, messages: page.messages, members: page.members, olderAvailable: true }
    : { ...room, viewer: page.viewer, messages: mergeMessages(room.messages, page.messages), members: page.members }
}

function memberLine(members: readonly RoomMember[], viewer: string | null): string {
  const names = [...new Set(members.map(member =>
    member.name + (member.name === viewer ? ' (나)' : member.speaker === 'keeper' ? ' (Keeper)' : '')))]
  return names.length === 0 ? '지금 함께 보는 사람이 없습니다.' : '함께 보는 사람: ' + names.join(', ')
}

/**
 * The workspace's shared game conversation beside a machine screen. It joins
 * the room as this page's own client, so others see the operator watching,
 * and reads the room again whenever the room's event stream says it changed.
 */
export function PlayRoomPanel({ machine, label, epoch }: { machine: PlayMachine; label: string; epoch: number }) {
  const clientId = useRef(roomIdentifier('dashboard'))
  const [room, setRoom] = useState<Room>({ kind: 'loading' })
  const [draft, setDraft] = useState('')
  const [sending, setSending] = useState(false)
  const [status, setStatus] = useState('')
  const [readingOlder, setReadingOlder] = useState(false)
  // A failed send keeps its id: the same text sent again is posted once.
  const pending = useRef<{ readonly id: string; readonly text: string } | null>(null)
  const reads = useRef(0)
  const list = useRef<HTMLOListElement>(null)

  const readLatest = async (current: () => boolean) => {
    const read = ++reads.current
    const result = await apiGet<unknown>(ROOM_PATH)
    if (read !== reads.current || !current()) return
    if (!result.ok) {
      setRoom(held => held.kind === 'read' ? held : { kind: 'unreadable', reason: result.error.message })
      return
    }
    const page = decodeRoomPage(result.value)
    if (page === null) setRoom({ kind: 'unreadable', reason: '대화 응답의 형식을 읽을 수 없습니다.' })
    else setRoom(held => withLatest(held, page))
  }

  const readOlder = async () => {
    if (room.kind !== 'read' || room.messages.length === 0 || readingOlder) return
    setReadingOlder(true)
    const result = await apiGet<unknown>(ROOM_PATH + '?before=' + room.messages[0]!.id)
    setReadingOlder(false)
    if (!isEpochCurrent(epoch)) return
    const page = result.ok ? decodeRoomPage(result.value) : null
    if (page === null) {
      setStatus('이전 대화를 읽지 못했습니다.' + (result.ok ? '' : ' ' + result.error.message))
      return
    }
    setRoom(held => held.kind === 'read'
      ? { ...held, messages: mergeMessages(page.messages, held.messages), olderAvailable: page.hasMore }
      : held)
  }

  const send = async () => {
    const text = draft
    if (sending || text.trim() === '') return
    const id = pending.current?.text === text ? pending.current.id : roomIdentifier('say')
    pending.current = { id, text }
    setSending(true)
    setStatus('보내는 중…')
    const result = await apiMutate<unknown>('POST', ROOM_PATH, {
      action: 'say', client_id: clientId.current, machine, message_id: id, text,
    })
    setSending(false)
    if (!isEpochCurrent(epoch)) return
    if (!result.ok) {
      setStatus('보내지 못했습니다: ' + result.error.message + ' 같은 글을 다시 보내도 한 번만 올라갑니다.')
      return
    }
    pending.current = null
    setDraft('')
    setStatus('')
    const page = decodeRoomPage(result.value)
    if (page !== null) setRoom(held => withLatest(held, page))
  }

  useEffect(() => {
    const controller = new AbortController()
    const { signal } = controller
    const current = () => !signal.aborted && isEpochCurrent(epoch)
    let retry: (() => void) | undefined
    const target = '/api/v1/play/events?machine=' + machine + '&client_id=' + encodeURIComponent(clientId.current)
    const connect = async (attempt: number) => {
      if (!current()) return
      let next = attempt + 1
      try {
        const response = await fetch(resolveWorkspaceUrl(target), {
          signal, credentials: 'same-origin', cache: 'no-store', headers: { Accept: 'text/event-stream' },
        })
        const isStream = isSseResponse(response)
        if (!current()) {
          if (isStream) void response.body.cancel().catch(() => {})
          return
        }
        if (response.status === 401 || response.status === 403) {
          setRoom({ kind: 'unreadable', reason: '공용 대화를 볼 권한이 없습니다.' })
          return
        }
        if (!isStream) throw new Error('play events unavailable')
        await readSse(response.body, (event, data) => {
          if (!current() || event !== 'play') return
          next = 0
          const change = decodePlayChange(data)
          if (change === 'snapshot' || change === 'room') void readLatest(current)
        }, { signal })
      } catch {
        if (!current()) return
      }
      if (!current()) return
      retry = scheduleSseRetry(next, null, () => { void connect(next) })
    }
    void connect(0)
    return () => { controller.abort(); retry?.() }
  }, [machine, epoch])

  // Keep the newest message in sight when one arrives.
  const newestId = room.kind === 'read' ? room.messages.at(-1)?.id : undefined
  useEffect(() => {
    const element = list.current
    if (element && newestId !== undefined) element.scrollTop = element.scrollHeight
  }, [newestId])

  return html`
    <section aria-label=${label + ' 공용 대화'} style=${{ display: 'grid', gap: 'var(--sp-2)' }}>
      <div className="wka-h">
        <h4 style=${{ margin: 0, fontSize: 'var(--fs-13)' }}>공용 게임 대화</h4>
        ${room.kind === 'read' && html`
          <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>${memberLine(room.members, room.viewer)}</span>
        `}
      </div>
      <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
        이 방에 보낸 말은 Keeper와 초대된 참여자 모두에게 보입니다.
      </div>
      ${room.kind === 'loading' && html`<div style=${{ fontSize: 'var(--fs-12)' }}>대화를 읽고 있습니다.</div>`}
      ${room.kind === 'unreadable' && html`
        <div role="alert" style=${{ fontSize: 'var(--fs-12)' }}>공용 대화를 읽지 못했습니다: ${room.reason}</div>
      `}
      ${room.kind === 'read' && html`
        ${room.olderAvailable && html`
          <button type="button" className="btn-ghost" style=${{ justifySelf: 'start' }} disabled=${readingOlder} onClick=${() => { void readOlder() }}>이전 대화</button>
        `}
        ${room.messages.length === 0
          ? html`<div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>아직 대화가 없습니다.</div>`
          : html`
            <ol ref=${list} aria-label=${label + ' 대화 기록'} style=${{
              listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 'var(--sp-1)',
              maxHeight: '260px', overflowY: 'auto', fontSize: 'var(--fs-12)',
            }}>
              ${room.messages.map(message => html`
                <li key=${message.id}>
                  <time dateTime=${new Date(message.at * 1000).toISOString()}
                    style=${{ color: 'var(--fg-3)', fontVariantNumeric: 'tabular-nums' }}>${formatTimeHms(message.at)}</time>
                  ${' '}<strong>${message.who === room.viewer ? message.who + ' (나)' : message.who}</strong>
                  <span style=${{ color: 'var(--fg-2)' }}>${
                    ' · ' + message.machine.toUpperCase() + (message.speaker === 'keeper' ? ' · Keeper' : '')
                  }</span>
                  <div style=${{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>${message.text}</div>
                </li>
              `)}
            </ol>
          `}
      `}
      <textarea aria-label=${label + ' 대화 입력'} rows=${2} value=${draft} style=${inputStyle}
        placeholder="함께 보는 사람에게 말합니다. Enter로 보내고 Shift+Enter로 줄을 바꿉니다."
        onChange=${(event: { currentTarget: HTMLTextAreaElement }) => setDraft(event.currentTarget.value)}
        onKeyDown=${(event: ReactKeyboardEvent<HTMLTextAreaElement>) => {
          if (event.key !== 'Enter' || event.shiftKey || event.nativeEvent.isComposing) return
          event.preventDefault()
          void send()
        }} />
      <div style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center' }}>
        <button type="button" className="btn-ghost" disabled=${sending || draft.trim() === ''}
          onClick=${() => { void send() }}>대화 보내기</button>
        <span aria-live="polite" style=${{ fontSize: 'var(--fs-12)' }}>${status}</span>
      </div>
    </section>
  `
}
