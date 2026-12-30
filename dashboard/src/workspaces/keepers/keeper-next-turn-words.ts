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
import { failureOutcome } from '../runtime/write-outcome'
import { canAdminOperatorKeeper } from './keeper-access'
import { keeperEvent } from './keeper-observer-events'
import { fetchKeeperOperatorNoteApi, saveKeeperOperatorNoteApi } from './keeper-operator-note-api'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import type { KeeperOwnership } from './types'

/**
 * A turn of this Keeper began or let go of its place. Words count as read once a turn has built its request with them,
 * so a turn that then fails or is stopped has read them too, and `keeper_turn_complete` comes only from one that did not.
 */
function movesTurnOf(data: unknown, keeperName: string): boolean {
  const event = keeperEvent(data)
  return event?.type === 'keeper_turn_changed' && event.keeper === keeperName
}

/** Follow the same managed read as the initial load. A save supersedes
 * every earlier read, even when both notes have the same timestamp. */
function useFollowUntilRead(keeperName: string, waiting: boolean, refresh: () => Promise<unknown>) {
  useEffect(() => {
    if (!waiting) return undefined
    const ask = () => { void refresh() }
    const stops = [
      subscribeObserverFrames((frame) => { if (movesTurnOf(frame.data, keeperName)) ask() }),
      subscribeObserverReconnect(ask),
      subscribeObserverResync(ask),
    ]
    return () => { for (const stop of stops) stop() }
  }, [keeperName, waiting, refresh])
}

type NoteProps = {
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
}

export function KeeperNextTurnWords(props: NoteProps) {
  return html`<${NextTurnEditor} key=${JSON.stringify([sessionEpoch.value, props.keeperName])} ...${props} />`
}

function NextTurnEditor({ keeperName, ownership }: NoteProps) {
  const errId = useId()
  const locked = !canAdminOperatorKeeper(ownership, authSession.value)
  const read = useKeeperRead(useCallback(
    (signal: AbortSignal) => fetchKeeperOperatorNoteApi(keeperName, signal), [keeperName],
  ), true)
  const waiting = read.data?.pending ? read.data : null
  const delivered = read.data && !read.data.pending ? read.data : null
  useFollowUntilRead(keeperName, waiting !== null, read.refresh)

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
  // A matching pending read confirms the desired state, never which
  // request wrote it. A historical delivery with the same text cannot.
  const [uncertain, setUncertain] = useState<string | null>(null)
  useEffect(() => {
    if (!read.received || uncertain === null || waiting?.text !== uncertain) return
    setEdited((current) => current === uncertain ? null : current)
    setProblem(null)
    setUncertain(null)
  }, [read.received, waiting, uncertain])

  const save = async () => {
    if (!canAdminOperatorKeeper(ownership, authSession.peek()) || request.current || edited === null || words.trim() === '') return
    const startEpoch = currentSessionEpoch()
    const controller = new AbortController()
    request.current = controller
    setSaving(true)
    setProblem(null)
    setUncertain(null)
    const reconcile = () => {
      void read.refresh()
      setUncertain(words)
      setProblem('저장 여부를 확인할 수 없습니다. 다시 보내기 전에 저장된 메모를 확인하세요.')
    }
    try {
      const result = await saveKeeperOperatorNoteApi(keeperName, words, controller.signal)
      if (controller.signal.aborted || !mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!result.ok) {
        if (failureOutcome(result.error.kind) === 'refused') {
          setProblem(`저장 거절 · ${result.error.message}`)
        } else {
          reconcile()
        }
        return
      }
      read.accept(result.value)
      setEdited((current) => current === words ? null : current)
      pushShellToast('다음 턴에 전할 말을 저장했습니다.', 'success')
    } catch {
      if (controller.signal.aborted || !mountedRef.current || !isEpochCurrent(startEpoch)) return
      reconcile()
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
      ${!(read.loading && read.data !== null) && html`<${KeeperReadNotice} label="전할 말" read=${read} />`}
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
              <button type="button" className="btn-primary" disabled=${saving || edited === null || words.trim() === ''} onClick=${() => void save()}>
                ${saving ? html`<${InlineSpinner} size="xs" /> 저장 중…` : '다음 턴에 전하기'}
              </button>
            `}
        ${saving && html`<span className="sr-only" role="status">저장 중…</span>`}
        ${problem !== null && html`<span id=${errId} className="ap-error" role="alert">${problem}</span>`}
      </div>
      ${waiting && edited !== null && edited !== waiting.text && html`
        <div className="kp-kv-box" data-testid="keeper-words-waiting">
          <span className="kp-kv-k">저장된 말 · 다음 턴 대기</span>
          <span style=${{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>${waiting.text}</span>
        </div>
      `}
      ${delivered && html`
        <div className="kp-kv-box" data-testid="keeper-words-delivered">
          <span className="kp-kv-k">턴 #${delivered.consumed_turn} 요청에 포함된 말</span>
          <span style=${{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>${delivered.text}</span>
        </div>
      `}
    </section>
  `
}
