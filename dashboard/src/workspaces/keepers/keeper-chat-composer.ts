import { ArrowDownToLine, ChevronsDown } from 'lucide-react'
import { useLayoutEffect, useRef, type KeyboardEvent as ReactKeyboardEvent, type ReactNode, type RefObject, type SyntheticEvent } from 'react'
import { AttachmentComposer, type ComposerAttachmentItem } from '../../components/attachments'
import { VoiceInput } from '../../components/common/voice-input'
import { authSession, canAccessAdmin, isSharedWorkspaceReadOnly, sessionEpoch } from '../../core/auth'
import { formatObserved } from '../../core/resource-cache'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { isDismissEscape, isImeComposing } from '../../lib/keyboard'
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import { ShellIcon } from '../../shell/icons'
import { isMobileViewport } from '../../shell/shell-state'
import type { LiveTurn } from './chat-live-turn'
import { ContextGauge } from './context-gauge'
import { KeeperChatApprovals, type KeeperChatApprovalsHandle } from './keeper-chat-approvals'
import { discardUnsent, typeMessage, writeAgain, type KeeperChatDraft } from './keeper-chat-draft'
import { TurnProgressLine } from './keeper-chat-live-turn'
import type { ChatMark } from './use-chat-landmark'
import type { TranscriptScroll } from './keeper-chat-scroll'
import type { SendIntent } from './keeper-chat-send'
import { formatContextDetail, observeRosterContextPct } from './keeper-roster-view'
import type { KeeperRosterItem } from './types'

export const KEEPER_CHAT_INPUT_LABEL = 'Keeper 대화 입력'

/** How full the Keeper's context is, as a ring and a number. */
function ContextRing({ keeper, isLabelHidden }: { readonly keeper: KeeperRosterItem; readonly isLabelHidden: boolean }) {
  const observed = observeRosterContextPct(keeper)
  const detail = formatContextDetail(keeper)
  return html`
    <span className="kp-ctx-ring" title=${detail.tooltip}>
      <${ContextGauge} pct=${observed.kind === 'value' ? observed.data : null} />
      <span className=${isLabelHidden ? 'sr-only' : undefined}>Ctx ${observed.kind === 'value' ? detail.label : formatObserved(observed, (v) => `${v}%`)}</span>
    </span>
  `
}

/**
 * Whether what is typed now would go nowhere: nothing has the focus, or what has it was pressed with a pointer.
 * On a touch screen the focus would raise the keyboard over the conversation.
 */
function isTypingFree(): boolean {
  return window.matchMedia?.('(pointer: fine)').matches === true
    && !hasOpenModalDialog()
    && document.activeElement?.matches(':focus-visible') !== true
}

/** The input, its actions and the approvals and turn status above it. */
export function KeeperChatComposer(props: {
  readonly progressMark?: ChatMark
  readonly latest: TranscriptScroll['latest']
  readonly keeper: KeeperRosterItem
  readonly draft: KeeperChatDraft
  readonly draftScope: string | null
  readonly turn: LiveTurn
  readonly isQueueing: boolean
  readonly inputRef: RefObject<HTMLTextAreaElement | null>
  readonly approvalsRef: RefObject<KeeperChatApprovalsHandle | null>
  readonly onSubmit: (intent: SendIntent) => Promise<void>
  /** What stands right above the input. */
  readonly children?: ReactNode
}) {
  const { keeper, draft, draftScope, turn, inputRef, isQueueing, latest } = props
  const latestLabel = resolveCopy(latest?.hasUnseen
    ? { ko: '새 응답 보기', en: 'Show new replies' }
    : { ko: '맨 아래로', en: 'Jump to latest' })
  // A phone composes like a message thread: iOS dictation replaces the
  // server-side microphone, and the debug tools stay on a keyboard device.
  const mobile = isMobileViewport.value
  const session = authSession.value
  const canAttach = !isSharedWorkspaceReadOnly(session)
  const text = draft.text.value
  const items = draft.attachments.value
  const problem = draft.problem.value
  const unsent = draft.unsent.value
  const openPicker = useRef<(() => void) | null>(null)

  useLayoutEffect(() => {
    const input = inputRef.current
    if (!input || !(draft.focusOnOpen || isTypingFree())) return
    draft.focusOnOpen = false
    input.focus()
    input.setSelectionRange(input.value.length, input.value.length)
  }, [draft, inputRef])

  const onKeyDown = (e: ReactKeyboardEvent) => {
    // Enter also ends a Korean, Japanese or Chinese syllable being composed.
    if (isImeComposing(e)) return
    if (isDismissEscape(e)) inputRef.current?.blur()
    if (e.key !== 'Enter' || e.shiftKey) return
    e.preventDefault()
    void props.onSubmit(e.metaKey || e.ctrlKey ? 'steer' : 'queue')
  }

  return html`
    <${AttachmentComposer}
      className="kp-composer"
      items=${items}
      onChange=${(update: (cur: readonly ComposerAttachmentItem[]) => readonly ComposerAttachmentItem[]) => {
        draft.attachments.value = update(draft.attachments.peek())
      }}
      disabled=${!canAttach}
      showTrigger=${false}
      pickerRef=${openPicker}
      onError=${(message: string) => {
        draft.problem.value = message
      }}
    >
      <${KeeperChatApprovals}
        key=${`approvals:${sessionEpoch.value}:${keeper.name}`}
        keeperName=${keeper.name}
        draft=${text}
        handleRef=${props.approvalsRef}
      />
      ${turn.isObserved && html`<${TurnProgressLine} turn=${turn} mark=${props.progressMark} />`}
      ${unsent.length > 0 && html`
        <div className="kp-unsent-list">
          ${unsent.map((message) => {
            const wrote = message.text || message.attachments.map((item) => item.filename).join(', ')
            return html`
              <div
                key=${message.operationId}
                className=${`kp-unsent${message.reason === null ? '' : ' ap-error'}`}
                role=${message.reason === null ? 'status' : 'alert'}
              >
                <div>
                  <div className="kp-unsent-text" title=${wrote}>${wrote}</div>
                  ${message.reason ?? '보내기를 취소했습니다.'}
                </div>
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => {
                    writeAgain(draft, message)
                    inputRef.current?.focus()
                  }}
                >입력칸으로 되돌리기</button>
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => {
                    discardUnsent(draft, message)
                    inputRef.current?.focus()
                  }}
                >지우기</button>
              </div>
            `
          })}
        </div>
      `}
      ${problem !== null && html`<div className="ap-error" role="alert">${problem}</div>`}
      ${props.children}

      <textarea
        ref=${inputRef}
        className="kp-textarea"
        rows=${mobile ? 1 : 3}
        enterKeyHint="send"
        placeholder=${mobile ? '메시지' : `${keeper.name}에게 메시지 입력…`}
        aria-label=${KEEPER_CHAT_INPUT_LABEL}
        value=${text}
        onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => typeMessage(draft, e.currentTarget.value)}
        onKeyDown=${onKeyDown}
      />

      <div className="kp-composer-footer">
        <div className="kp-composer-meta">
          <${ContextRing} keeper=${keeper} isLabelHidden=${mobile} />
          ${canAttach && html`
            <button
              type="button"
              className=${mobile ? 'btn-ghost btn-icon' : 'btn-ghost'}
              aria-label=${mobile ? '첨부' : undefined}
              onClick=${() => openPicker.current?.()}
            >
              ${mobile ? html`<${ShellIcon} name="plus" size=${22} />` : '첨부'}
            </button>
          `}
          ${canAccessAdmin(session) && !mobile && draftScope !== null && html`
            <${VoiceInput}
              key=${draftScope}
              onTranscript=${(heard: string) => {
                const written = draft.text.peek().trim()
                draft.text.value = written ? `${written} ${heard}` : heard
              }}
            />
          `}
        </div>

        ${latest && html`
          <button type="button" className="kp-scroll-bottom-btn"
            data-testid="chat-scroll-bottom" data-has-unseen=${latest.hasUnseen}
            aria-label=${latestLabel} title=${latestLabel} onClick=${latest.go}>
            <${latest.hasUnseen ? ChevronsDown : ArrowDownToLine} size=${mobile ? 20 : 16} aria-hidden="true" />
            ${!mobile && latestLabel}
          </button>
        `}
        <div className="kp-composer-actions">
          <button
            type="button"
            className=${mobile ? 'btn-primary btn-icon kp-composer-send' : 'btn-ghost'}
            disabled=${isQueueing}
            title="턴이 돌고 있으면 끝난 뒤 보냅니다."
            aria-label=${mobile ? '보내기' : undefined}
            aria-keyshortcuts=${isQueueing ? undefined : 'Enter'}
            onClick=${() => void props.onSubmit('queue')}
          >
            ${mobile ? html`<${ShellIcon} name="send" size=${20} />` : '보내기 ↵'}
          </button>
          ${(!mobile || turn.isLive) && html`
            <button
              type="button"
              className=${mobile ? 'btn-ghost' : 'btn-primary'}
              disabled=${isQueueing}
              title="돌고 있는 턴을 끊어 보고 보냅니다. 끊지 못하면 차례를 기다립니다."
              aria-keyshortcuts=${isQueueing ? undefined : 'Meta+Enter Control+Enter'}
              onClick=${() => void props.onSubmit('steer')}
            >
              ${mobile ? '끼어들기' : '끼어들기 ⌘↵'}
            </button>
          `}
        </div>
      </div>
    <//>
  `
}
