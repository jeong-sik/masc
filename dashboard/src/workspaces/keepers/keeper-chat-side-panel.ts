import { Suspense, useCallback, useEffect, useId, useRef, useState, type RefObject } from 'react'
import type { WorkspaceInspectPayload } from '../types'
import { html } from '../../lib/html'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { SplitHandle, useSplitSize } from '../../components/primitives/split-handle'
import { findRecordedOperationReply, parseChatMessageBlocks, summarizeCompact } from './chat-blocks'
import { chatInstant } from './chat-message-labels'
import type { DebugCompanionFocusTurn } from './keeper-debug-companion'
import type { ReplyEvidenceTarget } from './keeper-reply-evidence'
import type { ChatTranscriptEntry, KeeperRosterItem } from './types'

const debugCompanion = createPreloadableLazy(async () => (await import('./keeper-debug-companion')).KeeperDebugCompanion)
const replyEvidence = createPreloadableLazy(async () => (await import('./keeper-reply-evidence')).KeeperReplyEvidence)

const PANEL_ID = 'keeper-debug-companion'
const PANEL_DEFAULT_PX = 380
const PANEL_MIN_PX = 280
const PANEL_MAX_PX = 680
const REPLY_PREVIEW_CHARS = 200

interface ReplyEvidence {
  readonly keeperName: string
  readonly epoch: number
  readonly messageId: string
  readonly target: ReplyEvidenceTarget
  readonly preview: string
  readonly time: Date | null
}

/** The panel beside the conversation. It shows the evidence of one reply or
 *  the Debug Companion; opening one closes the other. */
export interface ChatSidePanel {
  readonly isOpen: boolean
  readonly evidence: ReplyEvidence | null
  readonly evidenceId: string
  /** The row whose evidence is open. */
  readonly evidenceMessageId: string | undefined
  /** The button that opened the evidence; closing gives the focus back to it. */
  readonly evidenceTriggerRef: RefObject<HTMLButtonElement | null>
  readonly openEvidence: (msg: ChatTranscriptEntry, bodyText: string) => void
  readonly closeEvidence: () => void
  readonly isCompanionOpen: boolean
  readonly companionTurn: DebugCompanionFocusTurn | null
  readonly toggleCompanion: () => void
  readonly closeCompanion: () => void
  readonly openCompanionForTurn: (turnRef: string) => void
}

function evidenceTarget(msg: ChatTranscriptEntry): ReplyEvidenceTarget {
  const turnRef = msg.turnRef ?? null
  const operationId = msg.replyOperationId ?? msg.operationId
  if (msg.deliveryProvenance?.transcript_slot.kind === 'terminal_result') {
    return { kind: 'reply', replyId: msg.id, turnRef }
  }
  if (msg.deliveryProvenance === undefined && operationId !== undefined) {
    return { kind: 'pending', operationId, turnRef }
  }
  return { kind: 'turn', turnRef }
}

/** The recorded reply that a reply opened while it was still a local row has become. */
function recordedEvidence(
  evidence: ReplyEvidence,
  entries: readonly ChatTranscriptEntry[],
): Pick<ReplyEvidence, 'target' | 'preview' | 'time'> | null {
  if (evidence.target.kind !== 'pending') return null
  const live = entries.find((entry) =>
    entry.id === evidence.messageId && entry.deliveryProvenance === undefined)
  const turnRef = evidence.target.turnRef ?? live?.turnRef
  if (turnRef === undefined) return null
  const operationId = live?.replyOperationId ?? evidence.target.operationId
  const recorded = findRecordedOperationReply(entries, operationId, turnRef)
  if (recorded === null) return null
  return {
    target: { kind: 'reply', replyId: recorded.id, turnRef },
    preview: summarizeCompact(parseChatMessageBlocks(recorded).bodyText, REPLY_PREVIEW_CHARS),
    time: chatInstant(recorded.ts),
  }
}

export function useChatSidePanel(owner: {
  readonly keeperName: string
  readonly epoch: number
  readonly canReadPrivate: boolean
  readonly entries: readonly ChatTranscriptEntry[]
  readonly composerRef: RefObject<HTMLTextAreaElement | null>
}): ChatSidePanel {
  const { keeperName, epoch, canReadPrivate, entries, composerRef } = owner
  const [isCompanionOpen, setCompanionOpen] = useState(false)
  const [companionTurn, setCompanionTurn] = useState<DebugCompanionFocusTurn | null>(null)
  const companionTurnSeq = useRef(0)
  const [opened, setOpened] = useState<ReplyEvidence | null>(null)
  const evidenceId = useId()
  const evidenceTriggerRef = useRef<HTMLButtonElement>(null)
  const evidence = opened !== null && canReadPrivate && opened.keeperName === keeperName && opened.epoch === epoch
    ? opened : null

  useEffect(() => {
    const recorded = evidence && recordedEvidence(evidence, entries)
    if (recorded) setOpened((current) => (current === evidence ? { ...evidence, ...recorded } : current))
  }, [evidence, entries])
  useEffect(() => {
    setCompanionTurn(null)
    setOpened(null)
  }, [keeperName, epoch])

  const closeEvidence = useCallback(() => {
    setOpened(null)
    const trigger = evidenceTriggerRef.current
    if (trigger?.isConnected) trigger.focus({ preventScroll: true })
    else composerRef.current?.focus({ preventScroll: true })
  }, [composerRef])
  const closeCompanion = useCallback(() => {
    setCompanionOpen(false)
    setCompanionTurn(null)
  }, [])
  const toggleCompanion = useCallback(() => {
    setOpened(null)
    setCompanionTurn(null)
    setCompanionOpen((prev) => !prev)
  }, [])
  const openCompanionForTurn = useCallback((turnRef: string) => {
    companionTurnSeq.current += 1
    setOpened(null)
    setCompanionTurn({ turnRef, tab: 'context', seq: companionTurnSeq.current })
    setCompanionOpen(true)
  }, [])

  return {
    isOpen: isCompanionOpen || evidence !== null,
    evidence,
    evidenceId,
    evidenceMessageId: evidence?.target.kind === 'reply' ? evidence.target.replyId : evidence?.messageId,
    evidenceTriggerRef,
    openEvidence: (msg, bodyText) => {
      closeCompanion()
      setOpened({
        keeperName,
        epoch,
        messageId: msg.id,
        target: evidenceTarget(msg),
        preview: summarizeCompact(bodyText, REPLY_PREVIEW_CHARS),
        time: chatInstant(msg.ts),
      })
    },
    closeEvidence,
    isCompanionOpen,
    companionTurn,
    toggleCompanion,
    closeCompanion,
    openCompanionForTurn,
  }
}

export function useSidePanelWidth() {
  return useSplitSize({ id: PANEL_ID, defaultSize: PANEL_DEFAULT_PX, min: PANEL_MIN_PX, max: PANEL_MAX_PX })
}

export function KeeperChatSidePanel(props: {
  readonly panel: ChatSidePanel
  readonly keeper: KeeperRosterItem
  readonly canOpenSourceTurn: boolean
  readonly shellRef: RefObject<HTMLDivElement | null>
  readonly width: number
  readonly onWidth: (px: number) => void
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
  readonly onMutated: () => void
}) {
  const { panel, keeper } = props
  const { evidence } = panel
  return html`
    ${panel.isOpen && html`
      <${SplitHandle}
        id=${PANEL_ID}
        orientation="vertical"
        reverse=${true}
        value=${props.width}
        defaultSize=${PANEL_DEFAULT_PX}
        min=${PANEL_MIN_PX}
        max=${PANEL_MAX_PX}
        cssVar="--kp-companion-w"
        targetRef=${props.shellRef}
        onChange=${props.onWidth}
        label="Debug 패널 너비 조절"
        className="kp-companion-split-handle"
        testId="keeper-companion-split-handle"
      />
    `}
    ${evidence !== null && html`
      <${ErrorBoundary} label="답변의 근거" resetKey=${evidence.messageId} fallback=${() => html`
        <aside className="kp-companion">
          <div className="kp-companion-head">
            <span role="alert">답변의 근거를 불러오지 못했습니다.</span>
            <button type="button" className="btn-ghost" onClick=${panel.closeEvidence}>닫기</button>
          </div>
        </aside>
      `}>
        <${Suspense} fallback=${html`
          <aside className="kp-companion" role="status">
            <div className="kp-companion-head">답변의 근거 불러오는 중…</div>
          </aside>
        `}>
          <${replyEvidence.Component}
            key=${evidence.messageId}
            id=${panel.evidenceId}
            keeperName=${evidence.keeperName}
            target=${evidence.target}
            replyPreview=${evidence.preview}
            replyTime=${evidence.time}
            onClose=${panel.closeEvidence}
            onOpenSourceTurn=${props.canOpenSourceTurn ? panel.openCompanionForTurn : undefined}
          />
        </${Suspense}>
      </${ErrorBoundary}>
    `}
    ${panel.isCompanionOpen && html`
      <${ErrorBoundary} label="Keeper Debug" resetKey=${panel.companionTurn} fallback=${() => html`
        <aside className="kp-companion" aria-label="Debug Companion (⌘.)">
          <div className="kp-companion-head">
            <span role="alert">Debug 패널을 불러오지 못했습니다.</span>
            <button type="button" className="btn-ghost" onClick=${panel.closeCompanion}>닫기</button>
          </div>
        </aside>
      `}>
        <${Suspense} fallback=${html`
          <aside className="kp-companion" role="status">
            <div className="kp-companion-head">Debug 불러오는 중…</div>
          </aside>
        `}>
          <${debugCompanion.Component}
            keeperName=${keeper.name}
            ownership=${keeper.ownership}
            focusTurn=${panel.companionTurn}
            onClose=${panel.closeCompanion}
            onInspect=${props.onInspect}
            onMutated=${props.onMutated}
          />
        </${Suspense}>
      </${ErrorBoundary}>
    `}
  `
}
