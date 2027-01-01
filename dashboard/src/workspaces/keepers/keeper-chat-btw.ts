import {
  useCallback,
  useLayoutEffect,
  useRef,
  useState,
  type ClipboardEvent as ReactClipboardEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type RefObject,
  type SyntheticEvent,
} from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { authSession } from '../../core/auth'
import { html } from '../../lib/html'
import { isImeComposing, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { randomUuid } from '../../lib/uuid'
import type { ChatOperations } from './chat-operations'
import { acceptedReplyState } from './chat-stream-notices'
import { canAccessKeeperPrivateContent } from './keeper-access'
import { typeSideQuestion, type KeeperChatDraft } from './keeper-chat-draft'
import type { ChatScope } from './keeper-chat-scope'
import { recoverCutReplyFromJournal } from './chat-reply-journal'
import { streamKeeperChat } from './chat-stream'
import type { BtwQueryState, KeeperRosterItem } from './types'

const IDLE: BtwQueryState = { status: 'idle', prompt: '', reply: '', error: null }
const CUT_OFF = '작업이 끝나기 전에 스트림 연결이 끊어졌습니다.'

/** `/btw` displays a short answer beside the conversation. It uses the same recorded chat. */
export interface BtwQuery {
  readonly state: BtwQueryState
  readonly inputRef: RefObject<HTMLInputElement | null>
  readonly open: () => void
  readonly ask: (prompt: string) => Promise<void>
  /** The box asked its last question with this request, and takes that question back itself. */
  readonly hasAsked: (operationId: string) => boolean
  /** Puts a question in its box to be asked again, in front of what is written there. */
  readonly takeBack: (question: string, takesFocus: boolean) => void
  readonly abort: (reason?: string) => void
  readonly reset: () => void
}

/** The box has one line, which would join the words around a line break. */
const inOneLine = (question: string) => question.replace(/\s*\n\s*/g, ' ')

export function useBtwQuery(keeper: KeeperRosterItem, chat: {
  readonly scope: ChatScope
  readonly operations: ChatOperations
  readonly draft: KeeperChatDraft
}): BtwQuery {
  const { scope, operations, draft } = chat
  const [state, setState] = useState<BtwQueryState>(IDLE)
  const inputRef = useRef<HTMLInputElement>(null)
  const asked = useRef<{ readonly operationId: string; readonly controller: AbortController } | null>(null)

  const show = (takesFocus: boolean) => {
    const input = inputRef.current
    draft.focusSideOnOpen = takesFocus && input === null
    draft.isSideOpen.value = true
    if (takesFocus) input?.focus()
  }
  const abort = useCallback((reason?: string) => asked.current?.controller.abort(reason), [])
  const reset = useCallback(() => {
    abort()
    setState(IDLE)
  }, [abort])

  const ask = async (promptText: string) => {
    const prompt = promptText.trim()
    if (!prompt) return
    const stillShown = scope.hold(keeper.name)
    abort()
    const controller = new AbortController()
    const returned = draft.returnedQuestion
    draft.returnedQuestion = null
    // Asked again unchanged it is the same request. The server runs a request once, and tells its answer again.
    const { operationId, message } = returned !== null && inOneLine(returned.message) === prompt
      ? returned
      : { operationId: `btw-${randomUuid()}`, message: prompt }
    asked.current = { operationId, controller }
    const isCurrent = () => stillShown() && !controller.signal.aborted
    const update = (change: (cur: BtwQueryState) => Partial<BtwQueryState>) => {
      if (isCurrent()) setState((cur) => ({ ...cur, ...change(cur) }))
    }
    /**
     * The question goes back to its box, to be asked again, unless the next one is being written there. The server does
     * not run a request again that has ended, so after that the question goes out as another one.
     */
    const fail = (error: string | null, hasEnded: boolean) => {
      if (!isCurrent()) return
      setState((cur) => ({ ...cur, status: 'error', error }))
      if (!draft.sideQuestion.peek()) {
        draft.sideQuestion.value = inOneLine(message)
        draft.returnedQuestion = hasEnded ? null : { operationId, message }
      }
      show(false)
    }
    show(false)
    setState({ status: 'streaming', prompt: message, reply: '', error: null })
    operations.claim(operationId)
    let isAccepted = false
    const outcome = await streamKeeperChat({
      keeper: keeper.name,
      message,
      operationId,
      mode: { kind: 'btw' },
      signal: controller.signal,
      callbacks: {
        onAccepted: () => { isAccepted = true },
        onTurnStarted: () => update(() => ({ reply: '' })),
        onTextDelta: (delta) => update((cur) => ({ reply: cur.reply + delta })),
        onReplyDetails: (reply) => update((cur) => ({ reply: reply || cur.reply })),
        onError: (error) => fail(error, isAccepted),
        onFinished: () => update((cur) => ({ status: cur.status === 'error' ? 'error' : 'done' })),
        onCancelled: () => fail(acceptedReplyState('Cancelled').detail, true),
      },
    })
    if (outcome.terminal || !isCurrent()) return
    if (outcome.error) {
      const { error } = outcome
      if (error !== 'aborted' && error !== 'session_epoch_changed') fail(error, false)
      return
    }
    if (!canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())) {
      fail(CUT_OFF, false)
      return
    }
    const recovered = await recoverCutReplyFromJournal(keeper.name, operationId, { ownership: keeper.ownership })
    if (recovered.ok) {
      const { state: ended, text, failureDetail } = recovered.value
      update((cur) => ({ reply: text || cur.reply }))
      const { detail } = acceptedReplyState(ended)
      if (ended === 'Succeeded') update(() => ({ status: 'done' }))
      else fail(failureDetail ?? detail ?? CUT_OFF, detail !== null)
    } else if (recovered.error.kind !== 'aborted' && recovered.error.kind !== 'epoch_stale') {
      fail(recovered.error.message, false)
    }
  }

  return {
    state,
    inputRef,
    open: () => show(true),
    ask,
    hasAsked: (operationId) => {
      const last = asked.current
      return last?.operationId === operationId && !last.controller.signal.aborted
    },
    takeBack: (question, takesFocus) => {
      draft.sideQuestion.value = [inOneLine(question), draft.sideQuestion.peek()].filter(Boolean).join(' ')
      show(takesFocus)
    },
    abort,
    reset,
  }
}

export function KeeperChatBtwBox({ btw, draft }: { readonly btw: BtwQuery; readonly draft: KeeperChatDraft }) {
  const { state, inputRef } = btw
  const question = draft.sideQuestion.value
  const isAsking = state.status === 'streaming'
  useLayoutEffect(() => {
    if (!draft.focusSideOnOpen) return
    draft.focusSideOnOpen = false
    inputRef.current?.focus()
  }, [draft, inputRef])

  const ask = () => {
    if (isAsking || !question.trim()) return
    draft.sideQuestion.value = ''
    void btw.ask(question)
  }
  const close = () => { draft.isSideOpen.value = false }
  return html`
    <section
      className="kp-btw-box"
      aria-label="/btw 사이드 질의"
      onPaste=${/* The message box around it would take a pasted file. */ (e: ReactClipboardEvent) => e.stopPropagation()}
    >
      <div className="kp-card-head">
        <h3>/btw 질문</h3>
        <button type="button" className="btn-ghost" onClick=${close}>닫기</button>
      </div>
      <p className="ap-muted">질문과 답변은 Keeper 대화에 기록됩니다. 창을 닫아도 기록은 남습니다.</p>
      <div className="kp-lifecycle-bar">
        <input
          ref=${inputRef}
          type="text"
          className="kp-input"
          aria-label="/btw 질문"
          placeholder="옆 창에서 물어볼 내용을 입력하세요…"
          value=${question}
          onInput=${(e: SyntheticEvent<HTMLInputElement>) => typeSideQuestion(draft, e.currentTarget.value)}
          onKeyDown=${(e: ReactKeyboardEvent) => {
            if (isImeComposing(e)) return
            if (e.key === 'Escape') {
              e.preventDefault()
              e.stopPropagation()
              close()
              return
            }
            if (isUnmodifiedKeyDown(e) && e.key === 'Enter') {
              e.preventDefault()
              if (!e.repeat) ask()
            }
          }}
        />
        <button type="button" className="btn-primary" disabled=${isAsking} onClick=${ask}>질의</button>
      </div>
      ${state.status !== 'idle' && html`
        <div className="kp-msg-body">
          <strong>Q:</strong>
          <${MarkdownContent} text=${state.prompt} />
          ${state.reply
            ? html`<${MarkdownContent} text=${state.reply} streaming=${isAsking} linkPreviews />`
            : isAsking && html`<div role="status">응답 수신 중…</div>`}
          ${state.error && html`<div className="ap-error" role="alert">${state.error}</div>`}
        </div>
      `}
    </section>
  `
}
