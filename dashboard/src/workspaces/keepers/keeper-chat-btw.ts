import { useCallback, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { authSession } from '../../core/auth'
import { html } from '../../lib/html'
import { isImeComposing } from '../../lib/keyboard'
import { randomUuid } from '../../lib/uuid'
import type { ChatOperations } from './chat-operations'
import { acceptedReplyState } from './chat-stream-notices'
import { canAccessKeeperPrivateContent } from './keeper-access'
import type { ChatScope } from './keeper-chat-scope'
import { recoverCutReplyFromJournal } from './chat-reply-journal'
import { streamKeeperChat } from './chat-stream'
import type { BtwQueryState, KeeperRosterItem } from './types'

const IDLE: BtwQueryState = { status: 'idle', prompt: '', reply: '', error: null }
const CUT_OFF = '작업이 끝나기 전에 스트림 연결이 끊어졌습니다.'

/** `/btw`: one question beside the conversation. Its answer never joins the transcript. */
export interface BtwQuery {
  readonly state: BtwQueryState
  readonly isOpen: boolean
  readonly setOpen: (open: boolean) => void
  /** The question being written. It stays when the box closes. */
  readonly input: string
  readonly setInput: (text: string) => void
  readonly ask: (prompt: string) => Promise<void>
  readonly abort: (reason?: string) => void
  readonly reset: () => void
}

export function useBtwQuery(keeper: KeeperRosterItem, scope: ChatScope, operations: ChatOperations): BtwQuery {
  const [state, setState] = useState<BtwQueryState>(IDLE)
  const [isOpen, setOpen] = useState(false)
  const [input, setInput] = useState('')
  const asking = useRef<AbortController | null>(null)

  const abort = useCallback((reason?: string) => asking.current?.abort(reason), [])
  const reset = useCallback(() => {
    abort()
    setOpen(false)
    setState(IDLE)
  }, [abort])

  const ask = async (promptText: string) => {
    const prompt = promptText.trim()
    if (!prompt) return
    const stillShown = scope.hold(keeper.name)
    abort()
    const controller = new AbortController()
    asking.current = controller
    const isCurrent = () => stillShown() && !controller.signal.aborted
    const update = (change: (cur: BtwQueryState) => Partial<BtwQueryState>) => {
      if (isCurrent()) setState((cur) => ({ ...cur, ...change(cur) }))
    }
    setOpen(true)
    setState({ status: 'streaming', prompt, reply: '', error: null })
    const operationId = `btw-${randomUuid()}`
    operations.claim(operationId)
    const outcome = await streamKeeperChat({
      keeper: keeper.name,
      message: prompt,
      operationId,
      mode: { kind: 'btw' },
      signal: controller.signal,
      callbacks: {
        onTurnStarted: () => update(() => ({ reply: '' })),
        onTextDelta: (delta) => update((cur) => ({ reply: cur.reply + delta })),
        onReplyDetails: (reply) => update((cur) => ({ reply: reply || cur.reply })),
        onError: (error) => update(() => ({ status: 'error', error })),
        onFinished: () => update((cur) => ({ status: cur.status === 'error' ? 'error' : 'done' })),
        onCancelled: () => update(() => ({ status: 'error', error: acceptedReplyState('Cancelled').detail })),
      },
    })
    if (outcome.terminal || !isCurrent()) return
    if (outcome.error) {
      const { error } = outcome
      if (error !== 'aborted' && error !== 'session_epoch_changed') {
        update((cur) => (cur.status === 'error' ? {} : { status: 'error', error }))
      }
      return
    }
    if (!canAccessKeeperPrivateContent(keeper.ownership, authSession.peek())) {
      update(() => ({ status: 'error', error: CUT_OFF }))
      return
    }
    const recovered = await recoverCutReplyFromJournal(keeper.name, operationId, { ownership: keeper.ownership })
    if (recovered.ok) {
      const { state: ended, text, failureDetail } = recovered.value
      const succeeded = ended === 'Succeeded'
      update((cur) => ({
        status: succeeded ? 'done' : 'error',
        reply: text || cur.reply,
        error: succeeded ? null : failureDetail ?? acceptedReplyState(ended).detail ?? CUT_OFF,
      }))
    } else if (recovered.error.kind !== 'aborted' && recovered.error.kind !== 'epoch_stale') {
      const { message } = recovered.error
      update(() => ({ status: 'error', error: message }))
    }
  }

  return { state, isOpen, setOpen, input, setInput, ask, abort, reset }
}

export function KeeperChatBtwBox({ btw }: { readonly btw: BtwQuery }) {
  const { state, input } = btw
  const isAsking = state.status === 'streaming'
  const ask = () => {
    btw.setInput('')
    void btw.ask(input)
  }
  return html`
    <section className="kp-btw-box" aria-label="/btw 사이드 질의">
      <div className="kp-card-head">
        <h3>/btw Ephemeral Side-Query</h3>
        <button type="button" className="btn-ghost" onClick=${() => btw.setOpen(false)}>닫기</button>
      </div>
      <div className="kp-lifecycle-bar">
        <input
          type="text"
          className="kp-input"
          placeholder="임시 사이드 질문을 입력하세요…"
          value=${input}
          onInput=${(e: SyntheticEvent<HTMLInputElement>) => btw.setInput(e.currentTarget.value)}
          onKeyDown=${(e: ReactKeyboardEvent) => {
            if (isImeComposing(e)) return
            if (e.key === 'Escape') {
              e.preventDefault()
              e.stopPropagation()
              btw.setOpen(false)
              return
            }
            if (e.key === 'Enter') {
              e.preventDefault()
              if (isAsking || !input.trim()) return
              ask()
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
            : isAsking && html`<div>응답 수신 중…</div>`}
          ${state.error && html`<div className="ap-error">${state.error}</div>`}
        </div>
      `}
    </section>
  `
}
