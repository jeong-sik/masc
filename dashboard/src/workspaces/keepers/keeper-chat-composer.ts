import { useLayoutEffect, useRef, type KeyboardEvent as ReactKeyboardEvent, type RefObject, type SyntheticEvent } from 'react'
import { contextSeverityTone } from '../../api/keeper-diagnostics'
import {
  AttachmentComposer,
  hasFailedAttachments,
  hasUploadingAttachments,
  type ComposerAttachmentItem,
} from '../../components/attachments'
import { VoiceInput } from '../../components/common/voice-input'
import { authSession, canAccessAdmin, isSharedWorkspaceReadOnly, sessionEpoch } from '../../core/auth'
import { formatObserved } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { isImeComposing } from '../../lib/keyboard'
import { ShellIcon } from '../../shell/icons'
import { isMobileViewport } from '../../shell/shell-state'
import type { LiveTurn } from './chat-live-turn'
import { KeeperChatApprovals, type KeeperChatApprovalsHandle } from './keeper-chat-approvals'
import type { KeeperChatDraft } from './keeper-chat-draft'
import { TurnProgressLine } from './keeper-chat-live-turn'
import type { SendIntent } from './keeper-chat-send'
import { formatContextDetail, observeRosterContextPct } from './keeper-roster-view'
import type { KeeperRosterItem } from './types'

const RING_RADIUS = 8.5
const RING_CIRCUMFERENCE = 2 * Math.PI * RING_RADIUS

/** How full the Keeper's context is, as a ring and a number. */
function ContextRing({ keeper, isLabelHidden }: { readonly keeper: KeeperRosterItem; readonly isLabelHidden: boolean }) {
  const observed = observeRosterContextPct(keeper)
  const pct = observed.kind === 'value' ? observed.data : null
  const detail = formatContextDetail(keeper)
  return html`
    <span className="kp-ctx-ring" title=${detail.tooltip}>
      <svg className="kp-ring-svg" viewBox="0 0 22 22" aria-hidden="true">
        <circle className="kp-ring-track" cx="11" cy="11" r=${RING_RADIUS} />
        <circle
          className="kp-ring-fill"
          data-tone=${contextSeverityTone(pct)}
          cx="11"
          cy="11"
          r=${RING_RADIUS}
          strokeDasharray=${RING_CIRCUMFERENCE.toFixed(2)}
          strokeDashoffset=${(pct !== null ? RING_CIRCUMFERENCE * (1 - pct / 100) : RING_CIRCUMFERENCE).toFixed(2)}
        />
      </svg>
      <span className=${isLabelHidden ? 'sr-only' : undefined}>Ctx ${observed.kind === 'value' ? detail.label : formatObserved(observed, (v) => `${v}%`)}</span>
    </span>
  `
}

/** The input with its files, the approvals waiting above it, and the running turn in one line. */
export function KeeperChatComposer(props: {
  readonly keeper: KeeperRosterItem
  readonly draft: KeeperChatDraft
  readonly draftScope: string | null
  readonly turn: LiveTurn
  readonly isQueueing: boolean
  readonly inputRef: RefObject<HTMLTextAreaElement | null>
  readonly approvalsRef: RefObject<KeeperChatApprovalsHandle | null>
  readonly onSubmit: (intent: SendIntent) => Promise<void>
  readonly onProblem: (problem: string) => void
}) {
  const { keeper, draft, draftScope, turn, inputRef } = props
  // A phone composes like a message thread: iOS dictation replaces the
  // server-side microphone, and the debug tools stay on a keyboard device.
  const mobile = isMobileViewport.value
  const session = authSession.value
  const canAttach = !isSharedWorkspaceReadOnly(session)
  const text = draft.text.value
  const items = draft.attachments.value
  const isDisabled = props.isQueueing || hasUploadingAttachments(items) || hasFailedAttachments(items)
  const openPicker = useRef<(() => void) | null>(null)

  useLayoutEffect(() => {
    const input = inputRef.current
    if (!draft.focusOnOpen || !input) return
    draft.focusOnOpen = false
    input.focus()
    input.setSelectionRange(input.value.length, input.value.length)
  }, [draft, inputRef])

  const onKeyDown = (e: ReactKeyboardEvent) => {
    // Enter also ends a Korean, Japanese or Chinese syllable being composed.
    if (isImeComposing(e)) return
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
      onError=${props.onProblem}
    >
      <${KeeperChatApprovals}
        key=${`approvals:${sessionEpoch.value}:${keeper.name}`}
        keeperName=${keeper.name}
        draft=${text}
        handleRef=${props.approvalsRef}
      />
      ${turn.isObserved && html`<${TurnProgressLine} turn=${turn} />`}

      <textarea
        ref=${inputRef}
        className="kp-textarea"
        rows=${mobile ? 1 : 3}
        placeholder=${mobile ? '메시지' : `${keeper.name}에게 메시지 입력…`}
        aria-label="Keeper 채팅 입력"
        value=${text}
        onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => {
          draft.text.value = e.currentTarget.value
        }}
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

        <div className="kp-composer-actions">
          <button
            type="button"
            className=${mobile ? 'btn-primary btn-icon kp-composer-send' : 'btn-ghost'}
            disabled=${isDisabled}
            title="턴이 돌고 있으면 끝난 뒤 보냅니다."
            aria-label=${mobile ? '보내기' : undefined}
            aria-keyshortcuts=${isDisabled ? undefined : 'Enter'}
            onClick=${() => void props.onSubmit('queue')}
          >
            ${mobile ? html`<${ShellIcon} name="send" size=${20} />` : '보내기 ↵'}
          </button>
          ${(!mobile || turn.isLive) && html`
            <button
              type="button"
              className=${mobile ? 'btn-ghost' : 'btn-primary'}
              disabled=${isDisabled}
              title="돌고 있는 턴을 끊어 보고 보냅니다. 끊지 못하면 차례를 기다립니다."
              aria-keyshortcuts=${isDisabled ? undefined : 'Meta+Enter Control+Enter'}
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
