import { ArrowDownToLine, ChevronsDown } from 'lucide-react'
import {
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactNode,
  type RefObject,
  type SyntheticEvent,
} from 'react'
import { AttachmentComposer, type ComposerAttachmentItem } from '../../components/attachments'
import { VoiceInput } from '../../components/common/voice-input'
import {
  SlashCommandMenu,
  filterSlashCommands,
  slashOptionId,
} from '../../components/primitives/slash-command-menu'
import { authSession, canAccessAdmin, isSharedWorkspaceReadOnly, sessionEpoch } from '../../core/auth'
import { formatObserved } from '../../core/resource-cache'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { isDismissEscape, isImeComposing, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import { ShellIcon } from '../../shell/icons'
import { isMobileViewport } from '../../shell/shell-state'
import type { LiveTurn } from './chat-live-turn'
import { ContextGauge } from './context-gauge'
import { KeeperChatApprovals, type KeeperChatApprovalsHandle } from './keeper-chat-approvals'
import {
  buildKeeperMentionItems,
  buildKeeperSlashCommands,
  detectComposerTrigger,
  parseSteerSlashCommand,
  replaceComposerToken,
  useComposerMenuSources,
} from './keeper-chat-composer-menu'
import { discardUnsent, typeMessage, writeAgain, type KeeperChatDraft } from './keeper-chat-draft'
import { TurnProgressLine } from './keeper-chat-live-turn'
import type { ChatMark } from './use-chat-landmark'
import type { TranscriptScroll } from './keeper-chat-scroll'
import type { SendIntent } from './keeper-chat-send'
import { formatContextDetail, observeRosterContextPct } from './keeper-roster-view'
import type { KeeperRosterItem } from './types'

export const KEEPER_CHAT_INPUT_LABEL = 'Keeper 대화 입력'
const COMPOSER_MENU_LIMIT = 20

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
  readonly onToggleDebug?: () => void
  readonly onOpenBtw?: () => void
  readonly onMutated?: () => void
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
  const composingRef = useRef(false)
  const [isComposing, setIsComposing] = useState(false)
  const menuId = useId()
  const [cursor, setCursor] = useState(0)
  const [activeIndex, setActiveIndex] = useState(0)
  const [dismissed, setDismissed] = useState<{
    readonly text: string
    readonly start: number
    readonly trigger: '/' | '@'
  } | null>(null)

  useLayoutEffect(() => {
    const input = inputRef.current
    if (!input || !(draft.focusOnOpen || isTypingFree())) return
    draft.focusOnOpen = false
    input.focus()
    input.setSelectionRange(input.value.length, input.value.length)
  }, [draft, inputRef])

  const trigger = useMemo(
    () => detectComposerTrigger(text, cursor, isComposing),
    [text, cursor, isComposing],
  )
  const isDismissed = trigger !== null
    && dismissed !== null
    && dismissed.text === text
    && dismissed.start === trigger.start
    && dismissed.trigger === trigger.trigger
  const menuOpen = trigger !== null && !isDismissed

  const { pendingApprovalCount, keepers, changedFiles, mentionNotice, moreFolders } = useComposerMenuSources({
    keeper,
    session,
    mentionOpen: menuOpen && trigger.trigger === '@',
  })

  const restoreCaret = (nextCursor: number) => {
    setCursor(nextCursor)
    setActiveIndex(0)
    setDismissed(null)
    queueMicrotask(() => {
      const el = inputRef.current
      if (!el || !el.isConnected) return
      el.focus()
      el.setSelectionRange(nextCursor, nextCursor)
    })
  }

  const insertToken = (token: string) => {
    if (!trigger) return
    const currentText = draft.text.peek()
    const { nextText, nextCursor } = replaceComposerToken(currentText, trigger, token)
    typeMessage(draft, nextText)
    restoreCaret(nextCursor)
  }

  const clearTriggerText = (keepFocus = true) => {
    if (!trigger) return
    const currentText = draft.text.peek()
    const nextText = `${currentText.slice(0, trigger.start)}${currentText.slice(trigger.end)}`.trimStart()
    const nextCursor = Math.min(trigger.start, nextText.length)
    typeMessage(draft, nextText)
    if (keepFocus) {
      restoreCaret(nextCursor)
    } else {
      setCursor(nextCursor)
      setActiveIndex(0)
      setDismissed(null)
    }
  }

  const menuItems = useMemo(() => {
    if (!trigger) return []
    if (trigger.trigger === '/') {
      return buildKeeperSlashCommands({
        keeper,
        session,
        draft,
        pendingApprovalCount,
        onInsertToken: insertToken,
        onClearTriggerText: clearTriggerText,
        onClearDraft: () => restoreCaret(0),
        onOpenBtw: props.onOpenBtw,
        onToggleDebug: props.onToggleDebug,
        onMutated: props.onMutated,
      })
    }
    return buildKeeperMentionItems({
      keepers,
      changedFiles,
      onInsertToken: insertToken,
    })
  }, [
    trigger,
    keeper,
    session,
    draft,
    pendingApprovalCount,
    keepers,
    changedFiles,
    props.onOpenBtw,
    props.onToggleDebug,
    props.onMutated,
  ])

  const menuQuery = trigger?.query ?? ''
  const candidates = useMemo(
    () => (menuOpen ? filterSlashCommands(menuItems, menuQuery, COMPOSER_MENU_LIMIT + 1) : []),
    [menuOpen, menuItems, menuQuery],
  )
  const matches = candidates.slice(0, COMPOSER_MENU_LIMIT)
  const mentionInfo = menuOpen && trigger?.trigger === '@'
    ? [mentionNotice, candidates.length > matches.length
      ? `후보 ${matches.length}개 표시 · 이름을 더 입력해 범위를 좁히세요`
      : null].filter(Boolean).join(' · ')
    : ''
  const clampedActive = matches.length === 0
    ? -1
    : Math.max(0, Math.min(matches.length - 1, activeIndex))

  const submitComposer = async (intent: SendIntent) => {
    const trimmed = draft.text.peek().trim()
    const steer = parseSteerSlashCommand(trimmed)
    if (steer !== null) {
      if (steer.body === '') {
        draft.problem.value = '/steer 뒤에 전달할 메시지를 입력하세요.'
        return
      }
      typeMessage(draft, steer.body)
      await props.onSubmit('steer')
      return
    }
    await props.onSubmit(intent)
  }

  const syncCursor = (e: SyntheticEvent<HTMLTextAreaElement>) => {
    if (composingRef.current) return
    const pos = e.currentTarget.selectionStart
    if (pos !== null) setCursor(pos)
  }

  const onKeyDown = (e: ReactKeyboardEvent<HTMLTextAreaElement>) => {
    // Enter / Escape / arrow keys must never fire while an IME syllable is composing.
    if (composingRef.current || isImeComposing(e)) return

    if (menuOpen && trigger !== null) {
      if (isDismissEscape(e)) {
        e.preventDefault()
        e.stopPropagation()
        setDismissed({ text, start: trigger.start, trigger: trigger.trigger })
        return
      }
      if (matches.length > 0 && isUnmodifiedKeyDown(e)) {
        if (e.key === 'ArrowDown') {
          e.preventDefault()
          setActiveIndex((i) => (i + 1) % matches.length)
          return
        }
        if (e.key === 'ArrowUp') {
          e.preventDefault()
          setActiveIndex((i) => (i - 1 + matches.length) % matches.length)
          return
        }
        if (e.key === 'Tab' || e.key === 'Enter') {
          const chosen = clampedActive >= 0 ? matches[clampedActive]?.item : undefined
          if (chosen && !chosen.disabled) {
            e.preventDefault()
            if (!e.repeat) {
              const normalized = text.normalize('NFC').trim()
              if (
                e.key === 'Enter'
                && trigger.trigger === '/'
                && ((chosen.id === 'slash:approve' && normalized === '/승인')
                  || (chosen.id === 'slash:deny' && normalized === '/거절'))
              ) {
                void submitComposer('queue')
              } else {
                chosen.onSelect()
              }
              setActiveIndex(0)
            }
            return
          }
        }
      }
    }

    if (isDismissEscape(e)) {
      inputRef.current?.blur()
      return
    }
    if (e.key !== 'Enter' || e.shiftKey) return
    e.preventDefault()
    if (!e.repeat) void submitComposer(e.metaKey || e.ctrlKey ? 'steer' : 'queue')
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
                key=${JSON.stringify([message.operationId, !!message.queueCaption])}
                className=${`kp-unsent${message.reason === null ? '' : ' ap-error'}`}
              >
                <div role=${message.reason === null ? 'status' : 'alert'}>
                  <div className="kp-unsent-text" title=${wrote}>${wrote}</div>
                  ${message.queueCaption ? '대기열에 표시된 문구입니다. 서버가 붙인 파일 설명일 수 있습니다.' : message.reason ?? '보내기를 취소했습니다.'}
                </div>
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => {
                    writeAgain(draft, message)
                    inputRef.current?.focus()
                  }}
                >${message.queueCaption ? '문구 넣기' : '입력칸으로 되돌리기'}</button>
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

      ${menuOpen && html`
        <div className="kp-composer-menu-anchor" data-placement="above">
          <${SlashCommandMenu}
            id=${menuId}
            items=${menuItems}
            query=${menuQuery}
            open=${menuOpen}
            activeIndex=${clampedActive < 0 ? 0 : clampedActive}
            onActiveIndexChange=${setActiveIndex}
            onSelect=${() => setActiveIndex(0)}
            ariaLabel=${trigger?.trigger === '@' ? '멘션 대상 선택' : '슬래시 명령 선택'}
            emptyLabel=${trigger?.trigger === '@'
              ? mentionInfo ? '지금 확인한 후보 중에는 일치하는 항목이 없습니다.' : '일치하는 Keeper나 변경된 파일이 없습니다.'
              : '일치하는 슬래시 명령이 없습니다.'}
            limit=${COMPOSER_MENU_LIMIT}
            className="kp-composer-slash-menu"
            testId="keeper-composer-menu"
          />
        </div>
      `}
      ${mentionInfo && html`
        <div className="kp-mention-scope">
          <span id=${menuId + '-scope'} role="status">${mentionInfo}</span>
          ${moreFolders && html`
            <button type="button" className="btn-ghost" onClick=${() => {
              moreFolders.read()
              inputRef.current?.focus()
            }}>다음 ${moreFolders.count}개 폴더 읽기</button>
          `}
        </div>
      `}
      <textarea
        ref=${inputRef}
        className="kp-textarea"
        rows=${mobile ? 1 : 3}
        enterKeyHint="send"
        placeholder=${mobile ? '메시지' : `${keeper.name}에게 메시지 입력… (/ 명령 · @ 멘션)`}
        aria-label=${KEEPER_CHAT_INPUT_LABEL}
        aria-expanded=${menuOpen ? 'true' : undefined}
        aria-controls=${menuOpen ? menuId : undefined}
        aria-describedby=${mentionInfo ? menuId + '-scope' : undefined}
        aria-activedescendant=${menuOpen && clampedActive >= 0 ? slashOptionId(menuId, clampedActive) : undefined}
        value=${text}
        onCompositionStart=${() => {
          composingRef.current = true
          setIsComposing(true)
        }}
        onCompositionEnd=${(e: SyntheticEvent<HTMLTextAreaElement>) => {
          composingRef.current = false
          setIsComposing(false)
          const el = e.currentTarget
          typeMessage(draft, el.value)
          setDismissed(null)
          setActiveIndex(0)
          setCursor(el.selectionStart ?? el.value.length)
        }}
        onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => {
          const el = e.currentTarget
          const val = el.value
          const nativeComposing = Boolean((e.nativeEvent as InputEvent | undefined)?.isComposing)
          typeMessage(draft, val)
          if (!composingRef.current && !nativeComposing) {
            setDismissed(null)
            setActiveIndex(0)
            setCursor(el.selectionStart ?? val.length)
          }
        }}
        onClick=${syncCursor}
        onKeyUp=${syncCursor}
        onSelect=${syncCursor}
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
            onClick=${() => void submitComposer('queue')}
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
              onClick=${() => void submitComposer('steer')}
            >
              ${mobile ? '끼어들기' : '끼어들기 ⌘↵'}
            </button>
          `}
        </div>
      </div>
    <//>
  `
}
