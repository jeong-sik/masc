import type { MouseEvent as ReactMouseEvent } from 'react'
import { AttachmentGallery } from '../../components/attachments'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { currentSessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { ShellPart } from '../../shell/shell-part'
import type { CallNames } from '../runtime/call-words'
import { summarizeCompact, summarizeToolHistogram, type ChatBlockPrefs, type ParsedTranscriptEntry } from './chat-blocks'
import type { LiveTurn } from './chat-live-turn'
import { isToolInFlight } from './chat-live-tools'
import {
  deliveryBadgeLabel,
  deliveryBadgeTone,
  entryDisplayAttachments,
  formatChatSpeakerLabel,
  formatChatTime,
} from './chat-message-labels'
import { providerRetryLabel, runtimeAttemptLabel, streamNoticePrefix } from './chat-stream-notices'
import { turnToolsKey } from './chat-tool-reading'
import type { DiscordReply } from './keeper-chat-discord-reply'
import { KeeperChatDelegations, type DelegationSource } from './keeper-chat-delegations'
import { OpenWorkRows } from './keeper-chat-live-turn'
import type { ChatSidePanel } from './keeper-chat-side-panel'
import { isToolGroupOpen, KeptDetails, ToolCardList, type ChatToolCards } from './keeper-chat-tool-card'
import { formatChatSurfaceLabel } from './chat-surface'
import {
  formatTurnCacheHitChipLabel,
  formatTurnCacheHitTooltip,
  turnCacheHitPillTone,
  type TurnCacheHitMetric,
} from './turn-cache-hit'
import { canShowEvidence, isAwaitingReply, visibleTrace } from './chat-message-visibility'
import type { ChatMark } from './use-chat-landmark'

const lazyDiscordReplyPanel = createPreloadableLazy(
  async () => (await import('./discord-reply-panel')).DiscordReplyPanel,
)

function preloadDiscordReplyPanel(): void {
  void lazyDiscordReplyPanel.preload().catch(() => {})
}

interface MessageProps {
  readonly mark?: ChatMark
  readonly entry: ParsedTranscriptEntry
  readonly keeperName: string
  readonly prefs: ChatBlockPrefs
  readonly names: CallNames | null
  readonly cards: ChatToolCards
  readonly cacheHit: TurnCacheHitMetric | null
  readonly delegation?: DelegationSource
  readonly panel: ChatSidePanel
  readonly discord: DiscordReply
  readonly turn: LiveTurn
  /** The card at the end of the conversation already shows the running turn's open work. */
  readonly isTurnCardShown: boolean
  /** Asks the server again whether it has a message whose delivery is not known. */
  readonly onCheckDelivery: () => void
}

function CacheHitButton({ metric, onOpen }: { readonly metric: TurnCacheHitMetric; readonly onOpen: () => void }) {
  const tooltip = formatTurnCacheHitTooltip(metric)
  return html`
    <button
      type="button"
      className="kp-turn-cache-trigger"
      data-testid="chat-turn-cache-hit"
      title=${tooltip}
      aria-label=${`${tooltip} — 클릭하여 Debug Context에서 이 턴의 캐시 상세 보기`}
      onClick=${onOpen}
    >
      <span className="kp-pill" data-tone=${turnCacheHitPillTone(metric.hitPct)}>
        ${formatTurnCacheHitChipLabel(metric)}
      </span>
    </button>
  `
}

function MessageHead({ entry, keeperName, prefs, names, cards, cacheHit, panel, discord, surfaceLabel, onCheckDelivery }:
  Pick<MessageProps, 'entry' | 'keeperName' | 'prefs' | 'names' | 'cards' | 'cacheHit' | 'panel' | 'discord' | 'onCheckDelivery'>
  & { readonly surfaceLabel: string | null }) {
  const { msg, blocks } = entry
  const { turnRef } = msg
  const { canReadPrivate } = cards.reader
  const timeLabel = formatChatTime(msg.ts)
  const deliveryLabel = deliveryBadgeLabel(msg.deliveryState)
  const attemptLabel = msg.runtimeAttempt ? runtimeAttemptLabel(msg.runtimeAttempt, names) : null
  const isEvidenceOpen = panel.evidenceMessageId === msg.id
  return html`
    <div className="kp-msg-head">
      <span>
        ${formatChatSpeakerLabel(
          msg,
          keeperName,
          blocks.autonomousSummary,
          blocks.memoryItems.length > 0 && blocks.bodyText.length === 0,
        )}
      </span>
      <div className="kp-pill-row">
        ${timeLabel && html`<time className="kp-msg-time tnum">${timeLabel}</time>`}
        ${prefs.cacheHit === 'shown' && cacheHit && turnRef && html`
          <${CacheHitButton} metric=${cacheHit} onOpen=${() => panel.openCompanionForTurn(turnRef)} />
        `}
        ${surfaceLabel && html`
          <span className="kp-pill" data-tone="info">${surfaceLabel}</span>
        `}
        ${attemptLabel && html`
          <span className="kp-pill" data-tone="info" data-testid="chat-runtime-attempt">${attemptLabel}</span>
        `}
        ${deliveryLabel && html`
          <span className="kp-pill" data-tone=${deliveryBadgeTone(msg.deliveryState)}>${deliveryLabel}</span>
        `}
        ${canShowEvidence(entry, canReadPrivate) && html`
          <button
            type="button"
            className="kp-reply-evidence-trigger"
            data-testid="chat-reply-evidence"
            ref=${isEvidenceOpen ? panel.evidenceTriggerRef : undefined}
            aria-expanded=${isEvidenceOpen}
            aria-controls=${isEvidenceOpen ? panel.evidenceId : undefined}
            onClick=${() => {
              if (isEvidenceOpen) panel.closeEvidence()
              else panel.openEvidence(msg, blocks.bodyText)
            }}
          >
            답변의 근거
          </button>
        `}
        ${discord.authority && msg.discordReplyOrigin && html`
          <button type="button" className="btn-ghost"
            aria-expanded=${discord.openEntryId === msg.id ? 'true' : 'false'}
            onPointerEnter=${preloadDiscordReplyPanel}
            onPointerDown=${preloadDiscordReplyPanel}
            onFocus=${preloadDiscordReplyPanel}
            onClick=${(event: ReactMouseEvent<HTMLButtonElement>) => discord.toggle(msg.id, event.currentTarget)}>
            Discord 답장
          </button>
        `}
        ${canReadPrivate && msg.cutStream && html`
          <button type="button" className="btn-ghost" onClick=${onCheckDelivery}>전송 상태 확인</button>
        `}
      </div>
    </div>
  `
}

/** The calls of one reply: a single card, or a group that says what ran. */
function MessageTools({ entry, cards }: Pick<MessageProps, 'entry' | 'cards'>) {
  const { msg, blocks: { toolBlocks: tools } } = entry
  if (tools.length === 1) {
    return html`
      <div className="kp-block-stack">
        <${ToolCardList} tools=${tools} messageId=${msg.id} cards=${cards} />
      </div>
    `
  }
  const { expansion } = cards
  const groupKey = turnToolsKey(msg.id)
  const isRunning = tools.some(isToolInFlight)
  const isOpen = isToolGroupOpen(cards, groupKey, tools)
  const summary = summarizeToolHistogram(tools)
  return html`
    <${KeptDetails}
      detailsKey=${groupKey} open=${isOpen} expansion=${expansion}
      onToggled=${(open: boolean) => expansion.setCard(groupKey, open)}
      className="kp-tool-subgroup"
      testId="chat-turn-tool-group"
    >
      <summary className="kp-block-summary">
        <span className="kp-pill" data-tone=${isRunning ? 'brass' : 'info'}>
          도구 실행 · ${tools.length}건
        </span>
        ${isRunning && html`
          <span className="kp-pill" data-tone="brass">진행 중</span>
        `}
        <span className="kp-block-preview" title=${summary}>${summary}</span>
      </summary>
      <div className="kp-hierarchy-rail">
        <${ToolCardList} tools=${tools} messageId=${msg.id} isGroupOpen=${isOpen} cards=${cards} />
      </div>
    <//>
  `
}

/** What went into the reply: its thinking, its tool calls, and the memory or event that set it off. */
function MessageTrace({ entry, prefs, cards }: Pick<MessageProps, 'entry' | 'prefs' | 'cards'>) {
  const { msg, blocks } = entry
  const { expansion } = cards
  const { showsThinking, showsTools, showsMemory, showsAutonomous } = visibleTrace(entry, prefs)
  if (!showsThinking && !showsTools && !showsMemory && !showsAutonomous) return null
  const thinkingKey = `${msg.id}:thinking`
  const memoryKey = `${msg.id}:memory`
  const autonomousKey = `${msg.id}:autonomous`
  const thinkingPreview = showsThinking ? summarizeCompact(blocks.thinkingText, 80) : ''
  const memoryPreview = showsMemory ? summarizeCompact(blocks.memoryItems[0], 90) : ''
  return html`
    <div className="kp-turn-trace" data-testid="chat-turn-trace">
      ${showsThinking && html`
        <${KeptDetails}
          detailsKey=${thinkingKey}
          open=${expansion.thinking[thinkingKey] ?? (prefs.thinking === 'expanded')}
          expansion=${expansion}
          onToggled=${(open: boolean) => expansion.setThinking(thinkingKey, open)}
          className="kp-block-card kp-msg-thinking"
          testId="chat-thinking-card"
        >
          <summary className="kp-block-summary">
            <span>추론 (Thinking)</span>
            <span className="kp-block-preview" title=${thinkingPreview}>${thinkingPreview}</span>
          </summary>
          <${MarkdownContent} class="kp-block-content" text=${blocks.thinkingText} streaming=${msg.deliveryState === 'Streaming'} />
        <//>
      `}
      ${showsTools && html`<${MessageTools} entry=${entry} cards=${cards} />`}
      ${showsMemory && html`
        <${KeptDetails}
          detailsKey=${memoryKey}
          open=${expansion.details[memoryKey] ?? false}
          expansion=${expansion}
          onToggled=${(open: boolean) => expansion.setDetail(memoryKey, open)}
          className="kp-block-card kp-block-card--memory"
          testId="chat-memory-card"
        >
          <summary className="kp-block-summary">
            <span className="kp-pill" data-tone="brass">메모리 회상 (${blocks.memoryItems.length})</span>
            <span className="kp-block-preview" title=${memoryPreview}>${memoryPreview}</span>
          </summary>
          <ul className="kp-block-list">
            ${blocks.memoryItems.map((item, idx) => html`<li key=${idx}><${MarkdownContent} text=${item} /></li>`)}
          </ul>
        <//>
      `}
      ${showsAutonomous && html`
        <${KeptDetails}
          detailsKey=${autonomousKey}
          open=${expansion.details[autonomousKey] ?? false}
          expansion=${expansion}
          onToggled=${(open: boolean) => expansion.setDetail(autonomousKey, open)}
          className="kp-block-card kp-block-card--auto"
          testId="chat-autonomous-card"
        >
          <summary className="kp-block-summary">
            <span className="kp-pill" data-tone="warn">자율 턴 (Autonomous)</span>
            <span className="kp-block-preview" title=${blocks.autonomousSummary}>${blocks.autonomousSummary}</span>
          </summary>
          ${blocks.autonomousDetails && html`
            <${StructuredPayloadView}
              value=${blocks.autonomousDetails}
              label="자율 턴 상세"
              testId="chat-autonomous-details"
            />
          `}
        <//>
      `}
    </div>
  `
}

/** The reply's text, or what the turn does while there is none. */
function MessageBody({ entry, turn, isTurnCardShown }: Pick<MessageProps, 'entry' | 'turn' | 'isTurnCardShown'>) {
  const { msg, blocks: { bodyText } } = entry
  const isAwaiting = isAwaitingReply(msg)
  if (!bodyText && !isAwaiting) return null
  const openWork = !isTurnCardShown && turn.openWork !== null && turn.openWork.length > 0 ? turn.openWork : null
  return html`
    ${bodyText
      ? html`<${MarkdownContent} class="kp-msg-body" text=${bodyText} streaming=${msg.deliveryState === 'Streaming'} linkPreviews />`
      : openWork === null && html`
        <div className="kp-msg-body">${msg.deliveryState === 'Pending_processing' ? '요청 처리 준비 중…' : '응답 생성 중…'}</div>
      `}
    ${isAwaiting && openWork !== null && html`
      <${OpenWorkRows} activities=${openWork} live=${turn.isWorking} />
    `}
  `
}

export function KeeperChatMessage(props: MessageProps) {
  const { entry, keeperName, names, discord } = props
  const { msg } = entry
  const surfaceLabel = msg.surface ? formatChatSurfaceLabel(msg.surface) : null
  const attachments = entryDisplayAttachments(msg)
  return html`
    <article ...${props.mark} className="kp-msg" data-role=${msg.role} data-delivery-state=${msg.deliveryState}>
      <${MessageHead}
        entry=${entry}
        keeperName=${keeperName}
        prefs=${props.prefs}
        names=${names}
        cards=${props.cards}
        cacheHit=${props.cacheHit}
        panel=${props.panel}
        discord=${discord}
        surfaceLabel=${surfaceLabel}
        onCheckDelivery=${props.onCheckDelivery}
      />
      <${MessageTrace} entry=${entry} prefs=${props.prefs} cards=${props.cards} />
      <${MessageBody} entry=${entry} turn=${props.turn} isTurnCardShown=${props.isTurnCardShown} />
      ${props.delegation && html`<${KeeperChatDelegations} source=${props.delegation} />`}
      ${attachments.length > 0 && html`
        <${AttachmentGallery}
          attachments=${attachments}
          workspaceEpoch=${msg.retainedImages?.[0]?.workspaceEpoch ?? currentSessionEpoch()}
        />
      `}
      ${msg.providerRetry && html`
        <div className="kp-stream-notice" data-kind="retry" role="status">
          ${providerRetryLabel(msg.providerRetry, names)}
        </div>
      `}
      ${msg.streamNotices?.map((notice, index) => html`
        <div className="kp-stream-notice" data-kind=${notice.kind} key=${`notice:${index}`}
          role=${notice.kind === 'protocol_error' ? 'alert' : 'status'}>
          <strong>${streamNoticePrefix(notice.kind)}</strong> ${notice.text}
        </div>
      `)}
      ${msg.stoppedTurn && html`<div className="kp-stream-notice" role="status">여기서 멈췄습니다.</div>`}
      ${msg.errorDetail && html`<div className="ap-error">${msg.errorDetail}</div>`}
      ${discord.authority && msg.discordReplyOrigin && discord.openEntryId === msg.id && html`
        <${ShellPart} name="Discord 답장" resetKey=${msg.id} onFail=${discord.close}>
          <${lazyDiscordReplyPanel.Component}
            key=${JSON.stringify([discord.authority, msg.id])}
            target=${{ keeperName, chatId: msg.id, origin: msg.discordReplyOrigin }}
            authority=${discord.authority}
            originLabel=${surfaceLabel ?? undefined}
            onClose=${discord.close}
          />
        <//>
      `}
    </article>
  `
}
