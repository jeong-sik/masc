import { html } from '../../lib/html'
import { useEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { isEpochCurrent } from '../../core/auth'
import { subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { apiGet, apiMutate } from '../../core/transport'
import { formatTimeHms } from '../../lib/format-time'
import type { RoomSend } from '../../lib/play-room-receipt.mjs'
import { isImeComposing } from '../../lib/keyboard'
import {
  decodeRoomPage, isPlayRoomChange, mergeMessages, roomIdentifier, ROOM_TEXT_MAX_BYTES,
  type PlayMachine, type RoomMember, type RoomMessage, type RoomPage,
} from './play-wire'

const ROOM_PATH = '/api/v1/play/room'
// How close to the bottom, in pixels, still counts as reading the newest line.
const PINNED_SLACK_PX = 8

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
      /** Counts the times the held messages were replaced instead of extended. */
      readonly generation: number
      /** Why the latest read failed, while the messages above are the last ones read. */
      readonly readFailure: string | null
    }

// The newest page joins what is held unless messages it skipped could lie
// between them; then the held ones are dropped rather than shown with a gap.
function withLatest(room: Room, page: RoomPage): Room {
  const fresh = (generation: number): Room => ({
    kind: 'read', viewer: page.viewer, messages: page.messages, members: page.members,
    olderAvailable: page.hasMore, generation, readFailure: null,
  })
  if (room.kind !== 'read') return fresh(0)
  if (room.messages.length === 0) return fresh(room.generation + 1)
  const newestHeld = room.messages.at(-1)!.id
  const oldestNew = page.messages[0]?.id
  const gap = page.hasMore && oldestNew !== undefined && newestHeld < oldestNew - 1
  return gap
    ? fresh(room.generation + 1)
    : { ...room, viewer: page.viewer, messages: mergeMessages(room.messages, page.messages), members: page.members, readFailure: null }
}

// A read that fails after one succeeded keeps the conversation it read and says
// why the newer lines are missing; before any read succeeds there is nothing to keep.
function withFailedRead(room: Room, reason: string): Room {
  return room.kind === 'read' ? { ...room, readFailure: reason } : { kind: 'unreadable', reason }
}

function memberLine(members: readonly RoomMember[], viewer: string | null): string {
  const names = [...new Set(members.map(member =>
    member.name + (member.name === viewer ? ' (나)' : member.speaker === 'keeper' ? ' (Keeper)' : '')))]
  return names.length === 0 ? '지금 함께 보는 사람이 없습니다.' : '함께 보는 사람: ' + names.join(', ')
}

const encoder = new TextEncoder()

/**
 * The workspace's shared game conversation beside a machine screen. It reads
 * the room when it opens, when the observer stream says the room changed, and
 * after that stream reconnects or reports a gap. It does not open the guest
 * page's `/api/v1/play/events`: that stream advances MSX while it is open.
 */
export function PlayRoomPanel({ machine, label, epoch }: { machine: PlayMachine; label: string; epoch: number }) {
  const [clientId] = useState(() => roomIdentifier('dashboard'))
  const [room, setRoom] = useState<Room>({ kind: 'loading' })
  const [draft, setDraft] = useState('')
  const [sending, setSending] = useState(false)
  const [status, setStatus] = useState('')
  const [readingOlder, setReadingOlder] = useState(false)
  // The editor can already hold the next draft when the previous reply is lost.
  const [pending, setPending] = useState<RoomSend | null>(null)
  const list = useRef<HTMLOListElement>(null)
  const pinned = useRef(true)
  const mountedRef = useRef(true)
  const sendingRef = useRef(false)
  const readingOlderRef = useRef(false)
  const readOlderAbortRef = useRef<AbortController | null>(null)
  const prevEpochRef = useRef(epoch)
  // The effect below owns the one-at-a-time read; the retry button asks it for one.
  const readAgain = useRef<() => void>(() => {})

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      readOlderAbortRef.current?.abort()
      readOlderAbortRef.current = null
    }
  }, [])

  useEffect(() => {
    if (prevEpochRef.current !== epoch) {
      prevEpochRef.current = epoch
      setPending(null)
      setDraft('')
      setStatus('')
      setRoom({ kind: 'loading' })
      readingOlderRef.current = false
      sendingRef.current = false
      setReadingOlder(false)
      setSending(false)
    }
    let disposed = false
    let inFlight: AbortController | null = null
    let again = false
    // One read at a time. A change heard while one runs starts one more read
    // when it ends, so the last read always starts after the last change.
    const read = async (): Promise<void> => {
      if (inFlight !== null) {
        again = true
        return
      }
      const controller = new AbortController()
      inFlight = controller
      const result = await apiGet<unknown>(ROOM_PATH, { signal: controller.signal })
      inFlight = null
      if (disposed || !mountedRef.current || !isEpochCurrent(epoch)) return
      if (!result.ok) {
        if (result.error.kind !== 'aborted') {
          setRoom(held => withFailedRead(held, result.error.message))
        }
      } else {
        const page = decodeRoomPage(result.value)
        setRoom(held => page !== null ? withLatest(held, page)
          : withFailedRead(held, '대화 응답의 형식을 읽을 수 없습니다.'))
      }
      if (again) {
        again = false
        void read()
      }
    }
    const readSoon = () => { void read() }
    readAgain.current = readSoon
    readSoon()
    const unsubscribeFrames = subscribeObserverFrames((frame) => { if (isPlayRoomChange(frame.data)) readSoon() })
    const unsubscribeReconnect = subscribeObserverReconnect(readSoon)
    const unsubscribeResync = subscribeObserverResync(readSoon)
    return () => {
      disposed = true
      inFlight?.abort()
      readOlderAbortRef.current?.abort()
      readOlderAbortRef.current = null
      readingOlderRef.current = false
      sendingRef.current = false
      unsubscribeFrames()
      unsubscribeReconnect()
      unsubscribeResync()
    }
  }, [epoch])

  const readOlder = async () => {
    if (room.kind !== 'read' || room.messages.length === 0 || readingOlderRef.current || readingOlder) return
    const { generation } = room
    const oldest = room.messages[0]!.id
    const controller = new AbortController()
    readOlderAbortRef.current = controller
    readingOlderRef.current = true
    setReadingOlder(true)
    try {
      const result = await apiGet<unknown>(ROOM_PATH + '?before=' + oldest, { signal: controller.signal })
      if (!mountedRef.current || controller.signal.aborted || !isEpochCurrent(epoch)) return
      const page = result.ok ? decodeRoomPage(result.value) : null
      if (page === null) {
        if (!result.ok && (result.error.kind === 'aborted' || result.error.kind === 'epoch_stale')) return
        setStatus('이전 대화를 읽지 못했습니다.' + (result.ok ? '' : ' ' + result.error.message))
        return
      }
      // A page asked for before the held messages were replaced belongs to them, not to these.
      setRoom(held => held.kind === 'read' && held.generation === generation && held.messages[0]?.id === oldest
        ? { ...held, messages: mergeMessages(page.messages, held.messages), olderAvailable: page.hasMore }
        : held)
    } finally {
      if (readOlderAbortRef.current === controller) {
        readOlderAbortRef.current = null
      }
      if (isEpochCurrent(epoch)) {
        readingOlderRef.current = false
        if (mountedRef.current) setReadingOlder(false)
      }
    }
  }

  const send = async () => {
    const text = pending?.text ?? draft
    if (sendingRef.current || sending || text.trim() === '') return
    if (encoder.encode(text).length > ROOM_TEXT_MAX_BYTES) {
      setStatus('한 번에 ' + ROOM_TEXT_MAX_BYTES + '바이트까지 보낼 수 있습니다.')
      return
    }
    const request = pending ?? { client_id: clientId, message_id: roomIdentifier('say'), text, machine }
    sendingRef.current = true
    setSending(true)
    setStatus('보내는 중…')
    try {
      const result = await apiMutate('POST', ROOM_PATH, { action: 'say', ...request }, {
        decode: (raw, status) => status === 200 ? decodeRoomPage(raw, request) : null,
      })
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      if (!result.ok || result.value === null) {
        const code = result.ok ? null : result.error.status
        // A rejected retry alone says nothing about the first attempt.
        if (!result.ok && code !== null && code >= 400 && code < 500 && code !== 408
            && (pending === null || code === 409)) {
          setPending(null)
          setStatus('보내지 못했습니다. ' + result.error.message)
        } else {
          setPending(request)
          setStatus('전송 결과를 확인하지 못했습니다. 이전 전송을 먼저 확인하세요. 새 초안은 남습니다.')
        }
        return
      }
      const page = result.value
      setPending(null)
      pinned.current = true
      setDraft(current => current === text ? '' : current)
      setStatus('')
      setRoom(held => withLatest(held, page))
    } finally {
      if (isEpochCurrent(epoch)) {
        sendingRef.current = false
        if (mountedRef.current) setSending(false)
      }
    }
  }

  // Keep the newest message in sight when one arrives, unless the person scrolled up to read.
  const newestId = room.kind === 'read' ? room.messages.at(-1)?.id : undefined
  useEffect(() => {
    const element = list.current
    if (element && newestId !== undefined && pinned.current) element.scrollTop = element.scrollHeight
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
        <button type="button" className="btn-ghost" style=${{ justifySelf: 'start' }}
          onClick=${() => { readAgain.current() }}>다시 불러오기</button>
      `}
      ${room.kind === 'read' && room.readFailure !== null && html`
        <div role="alert" style=${{ fontSize: 'var(--fs-12)' }}>
          새 대화를 읽지 못해 아래는 마지막으로 읽은 대화입니다: ${room.readFailure}
        </div>
        <button type="button" className="btn-ghost" style=${{ justifySelf: 'start' }}
          onClick=${() => { readAgain.current() }}>다시 불러오기</button>
      `}
      ${room.kind === 'read' && html`
        ${room.olderAvailable && html`
          <button type="button" className="btn-ghost" style=${{ justifySelf: 'start' }} disabled=${readingOlder}
            onClick=${() => { void readOlder() }}>이전 대화</button>
        `}
        ${room.messages.length === 0
          ? html`<div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>아직 대화가 없습니다.</div>`
          : html`
            <ol ref=${list} aria-label=${label + ' 대화 기록'}
              onScroll=${(event: { currentTarget: HTMLOListElement }) => {
                const element = event.currentTarget
                pinned.current = element.scrollHeight - element.scrollTop - element.clientHeight <= PINNED_SLACK_PX
              }}
              style=${{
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
      <textarea aria-label=${label + ' 대화 입력'} rows=${2} value=${draft} className="ap-input"
        placeholder="함께 보는 사람에게 말합니다. Enter로 보내고 Shift+Enter로 줄을 바꿉니다."
        onChange=${(event: { currentTarget: HTMLTextAreaElement }) => setDraft(event.currentTarget.value)}
        onKeyDown=${(event: ReactKeyboardEvent<HTMLTextAreaElement>) => {
          if (event.key !== 'Enter' || event.shiftKey || isImeComposing(event)) return
          event.preventDefault()
          void send()
        }} />
      <div style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center' }}>
        <button type="button" className="btn-ghost" disabled=${sending || (pending === null && draft.trim() === '')}
          onClick=${() => { void send() }}>${pending ? '이전 전송 확인' : '대화 보내기'}</button>
        <span aria-live="polite" style=${{ fontSize: 'var(--fs-12)' }}>${status}</span>
      </div>
    </section>
  `
}
