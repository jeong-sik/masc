/**
 * What an operator says to a Keeper once (`GET/POST /api/v1/keepers/:k/operator-note`).
 *
 * The next turn reads it, and only that turn. The server keeps one: saving again replaces it, and one that was read
 * stays there as a record. So the box holds only words that no turn has read yet. Words that were read stand under
 * it, where nobody takes them for an instruction that still holds.
 */
import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useId,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { authSession, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { isImeComposing } from '../../lib/keyboard'
import { pushShellToast } from '../../shell/shell-state'
import { canAdminOperatorKeeper } from './keeper-access'
import { keeperEvent } from './keeper-observer-events'
import { fetchKeeperOperatorNoteApi, saveKeeperOperatorNoteApi } from './keeper-operator-note-api'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import type { KeeperOperatorNoteData, KeeperOwnership } from './types'

/**
 * A turn of this Keeper began or let go of its place. Words count as read once a turn has built its request with them,
 * so a turn that then fails or is stopped has read them too, and `keeper_turn_complete` comes only from one that did not.
 */
function movesTurnOf(data: unknown, keeperName: string): boolean {
  const event = keeperEvent(data)
  return event?.type === 'keeper_turn_changed' && event.keeper === keeperName
}

/** While words wait, asks again whenever a turn of this Keeper moves, without a word on screen: they may have been read. */
function useFollowUntilRead(
  keeperName: string,
  waiting: KeeperOperatorNoteData | null,
  accept: (note: KeeperOperatorNoteData) => void,
) {
  const savedAt = waiting?.created_at
  const acceptRef = useRef(accept)
  acceptRef.current = accept
  useEffect(() => {
    if (savedAt === undefined) return undefined
    const controller = new AbortController()
    const ask = async () => {
      const answer = await fetchKeeperOperatorNoteApi(keeperName, controller.signal)
      // Aborted once other words are saved, so an answer about the old ones never takes their place.
      if (!controller.signal.aborted && answer.ok) acceptRef.current(answer.value)
    }
    const stops = [
      subscribeObserverFrames((frame) => { if (movesTurnOf(frame.data, keeperName)) void ask() }),
      subscribeObserverReconnect(() => { void ask() }),
      subscribeObserverResync(() => { void ask() }),
    ]
    return () => {
      controller.abort()
      for (const stop of stops) stop()
    }
  }, [keeperName, savedAt])
}

export function KeeperNextTurnWords({ keeperName, ownership }: {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
}) {
  const epoch = sessionEpoch.value
  const errId = useId()
  const locked = !canAdminOperatorKeeper(ownership, authSession.value)
  const read = useKeeperRead(useCallback(
    (signal: AbortSignal) => fetchKeeperOperatorNoteApi(keeperName, signal), [keeperName],
  ), true)
  const waiting = read.data?.pending ? read.data : null
  const delivered = read.data && !read.data.pending ? read.data : null
  useFollowUntilRead(keeperName, waiting, read.accept)

  const [edited, setEdited] = useState<string | null>(null)
  const words = edited ?? waiting?.text ?? ''
  const [saving, setSaving] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const request = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      request.current?.abort()
      request.current = null
    }
  }, [])
  useEffect(() => {
    request.current?.abort()
    request.current = null
    setSaving(false)
    setProblem(null)
  }, [keeperName, epoch])

  const save = async () => {
    if (!canAdminOperatorKeeper(ownership, authSession.peek()) || request.current || words.trim() === '') return
    const startEpoch = currentSessionEpoch()
    const controller = new AbortController()
    request.current = controller
    setSaving(true)
    setProblem(null)
    try {
      const result = await saveKeeperOperatorNoteApi(keeperName, words, controller.signal)
      if (controller.signal.aborted || !mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!result.ok) {
        setProblem(result.error.message)
        return
      }
      read.accept(result.value)
      setEdited((current) => current === words ? null : current)
      pushShellToast('다음 턴에 전합니다', 'success')
    } catch (error) {
      if (controller.signal.aborted || !mountedRef.current || !isEpochCurrent(startEpoch)) return
      setProblem(error instanceof Error ? error.message : String(error))
    } finally {
      if (request.current === controller) {
        request.current = null
        if (mountedRef.current && isEpochCurrent(startEpoch)) setSaving(false)
      }
    }
  }

  return html`
    <section className="kp-card" aria-label="다음 턴에 전할 말">
      <div className="kp-card-head">
        <h3>다음 턴에 전할 말</h3>
        <div className="kp-pill-row">
          ${waiting && html`<span className="kp-pill" data-tone="brass" role="status">다음 턴을 기다리는 중</span>`}
          ${edited !== null && html`<span className="kp-pill" data-tone="warn">저장되지 않은 초안</span>`}
        </div>
      </div>
      <${KeeperReadNotice} label="전할 말" read=${read} />
      <textarea
        className="kp-textarea"
        rows=${3}
        aria-label="다음 턴에 전할 말 입력"
        aria-describedby=${problem !== null ? errId : undefined}
        placeholder="다음 턴에 한 번만 전합니다 (⌘↵ 저장)"
        readOnly=${locked}
        value=${words}
        onInput=${(e: SyntheticEvent) => {
          if (!locked) setEdited((e.currentTarget as HTMLTextAreaElement).value)
        }}
        onKeyDown=${(e: ReactKeyboardEvent) => {
          if (locked || isImeComposing(e)) return
          if ((e.metaKey || e.ctrlKey) && e.key === 'Enter' && !e.repeat && !saving) {
            e.preventDefault()
            void save()
          }
        }}
      />
      <div className="kp-lifecycle-bar">
        ${locked
          ? html`<span className="kp-roster-sub" data-testid="keeper-note-admin-locked">관리자만 저장할 수 있습니다.</span>`
          : html`
              <button type="button" className="btn-primary" disabled=${saving || words.trim() === ''} onClick=${() => void save()}>
                ${saving ? html`<${InlineSpinner} size="xs" /> 저장 중…` : '다음 턴에 전하기'}
              </button>
            `}
        ${saving && html`<span className="sr-only" role="status">저장 중…</span>`}
        ${problem !== null && html`<span id=${errId} className="ap-error" role="alert">저장 실패 · ${problem}</span>`}
      </div>
      ${delivered && html`
        <div className="kp-kv-box" data-testid="keeper-words-delivered">
          <span className="kp-kv-k">${delivered.consumed_turn === null ? '전에 전한 말' : `턴 #${delivered.consumed_turn}에 전한 말`}</span>
          <span style=${{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>${delivered.text}</span>
        </div>
      `}
    </section>
  `
}
