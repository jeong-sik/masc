/**
 * Conditional 1-Row Fast-Path Approval Strip (`Proposal A+` + `code-reviewer-sister` K4).
 *
 * - Shows pending actions or incomplete Inbox reads and collapses after a confirmed empty read.
 * - Wraps every approve/deny mutation in `TargetLockedAction` displaying immutable
 *   `(workspace_id, keeper, request_id, revision)` and auto-locking on revision or epoch drift.
 * - Supports `[Y]` Approve, `[N]` Deny, `[Shift+J]` Jump to Inbox (`Alt+Y` / `Alt+N` / `Alt+J` while typing).
 * - Adapts cleanly to the phone layout as a 1-line compact triage banner (`<=2` taps).
 */

import { html } from '../lib/html'
import {
  type MouseEvent as ReactMouseEvent,
  type ReactElement,
  useCallback,
  useEffect,
  useRef,
  useState,
} from 'react'
import { NAV_SUBTAB_COPY, resolveCopy } from '../lib/copy'
import { isEditableTarget, preventRepeatedEnter } from '../lib/keyboard'
import {
  activeWorkspaceId,
  authSession,
  canAccessMemberWorkspace,
  sessionEpoch,
} from '../core/auth'
import { TargetLockedAction, type TargetLockState } from '../components/primitives/target-locked-action'
import { navigate } from '../routes/router'
import {
  commandPaletteOpen,
  formatInboxPendingCount,
  hitlLoading,
  inboxUncheckedSources,
  isMobileViewport,
  isPhoneOnItsSide,
  mobileMoreOpen,
  pendingApprovals,
  pendingAsks,
  pendingGateApprovals,
  pendingGoalConfirmations,
  pushShellToast,
  readPendingHitlNow,
  submitFastToolApproval,
  toggleQueueContextOverlay,
  uncheckedHitlStatusLabel,
  visibleInboxAsk,
  type PendingApprovalItem,
} from './shell-state'
import { KEEPER_ANSWER_LOCKED } from '../lib/gate-approval-labels'
import { ROUTE, entityPath } from '../routes/paths'

export function FastApprovalStrip(): ReactElement | null {
  const session = authSession.value
  const approvals = pendingApprovals.value
  const asks = pendingAsks.value
  const gates = pendingGateApprovals.value
  const goalConfirms = pendingGoalConfirmations.value
  const inboxUnchecked = inboxUncheckedSources.value
  const mobile = isMobileViewport.value
  const [submittingId, setSubmittingId] = useState<string | null>(null)
  const submittingRef = useRef<string | null>(null)
  const [capturedEpoch, setCapturedEpoch] = useState<number>(() => sessionEpoch.peek())
  const [capturedApprovalId, setCapturedApprovalId] = useState<string | null>(null)
  const [capturedRevision, setCapturedRevision] = useState<string | null>(null)

  // A row another person answers must not hide one this session can answer.
  const headApproval = approvals.find(row => row.viewerCanAnswer) ?? approvals[0] ?? null
  const inboxEpoch = sessionEpoch.value
  const displayed = visibleInboxAsk.value
  const headAsk = asks.find(ask => displayed?.epoch !== inboxEpoch || displayed.askId !== ask.askId) ?? null
  const inboxPath = !headApproval && headAsk ? entityPath(ROUTE.workInbox, headAsk.askId) : ROUTE.workInbox
  // Called for a click React hands over and for a key the window listener below hears.
  const openInbox = useCallback((event: Pick<Event, 'preventDefault'>) => {
    if (sessionEpoch.peek() !== inboxEpoch) return
    event.preventDefault()
    navigate(inboxPath)
  }, [inboxEpoch, inboxPath])
  const headGate = gates[0] ?? null
  const headGoalConfirm = goalConfirms[0] ?? null

  useEffect(() => {
    if (headApproval && headApproval.approvalId !== capturedApprovalId) {
      setCapturedApprovalId(headApproval.approvalId)
      setCapturedRevision(headApproval.revision)
      setCapturedEpoch(sessionEpoch.peek())
    } else if (!headApproval && capturedApprovalId !== null) {
      setCapturedApprovalId(null)
      setCapturedRevision(null)
    }
  }, [headApproval?.approvalId, headApproval?.revision, capturedApprovalId])

  const lockedRevision = headApproval
    ? (capturedApprovalId === headApproval.approvalId && capturedRevision !== null
        ? capturedRevision
        : headApproval.revision)
    : null

  const submitDecision = (approval: PendingApprovalItem, decision: 'approve' | 'deny') => {
    const approvalId = approval.approvalId
    if (submittingRef.current === approvalId) return
    submittingRef.current = approvalId
    setSubmittingId(approvalId)
    void submitFastToolApproval(approval, decision)
      .then((res) => {
        if (!res.ok) {
          pushShellToast(
            `${decision === 'approve' ? '승인' : '거절'} 실패: ${res.message}`,
            'error',
          )
        }
      })
      .finally(() => {
        if (submittingRef.current === approvalId) {
          submittingRef.current = null
        }
        setSubmittingId((cur) => (cur === approvalId ? null : cur))
      })
  }

  // One press answers one approval. Once it is answered, the next one has the
  // same keys and buttons before anyone has read it, so what is left of the press
  // is not taken: the repeats of a held key, and the second click of a double one.
  const decideOnClick = (approval: PendingApprovalItem, decision: 'approve' | 'deny') => (event: ReactMouseEvent) => {
    if (event.detail <= 1) submitDecision(approval, decision)
  }

  useEffect(() => {
    // The keys follow the strip: a phone hides a Goal confirmation, so Shift+J waits too.
    if (!headApproval && !headAsk && !headGate && (mobile || !headGoalConfirm)) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.isComposing || event.keyCode === 229) return
      if (commandPaletteOpen.peek() || mobileMoreOpen.peek()) return
      if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"]')) return
      if (event.metaKey || event.ctrlKey) return
      const codeKey =
        event.code === 'KeyY' ? 'y'
        : event.code === 'KeyN' ? 'n'
        : event.code === 'KeyJ' ? 'j'
        : ''
      const key = event.altKey && codeKey ? codeKey : event.key.toLowerCase()
      const typing = isEditableTarget(event.target)

      const jumpNotTyping = !typing && event.shiftKey && !event.altKey && (codeKey === 'j' || key === 'j')
      const jumpWhileTyping = event.altKey && !event.shiftKey && codeKey === 'j'
      if (jumpNotTyping || jumpWhileTyping) {
        openInbox(event)
        return
      }
      if (!headApproval) return
      const allowedWhileTyping = event.altKey && !event.shiftKey && (key === 'y' || key === 'n')
      if (typing && !allowedWhileTyping) return
      if (!typing && event.altKey && key !== 'y' && key !== 'n') return

      // Respect the row's answer right + TargetLockedAction epoch, revision & workspace fence before firing keyboard action
      if (!headApproval.viewerCanAnswer) return
      const epochLocked = sessionEpoch.peek() !== capturedEpoch
      const wsLocked = activeWorkspaceId.peek() !== headApproval.workspaceId
      const revisionLocked = lockedRevision !== null && headApproval.revision !== lockedRevision
      if (
        epochLocked
        || wsLocked
        || revisionLocked
        || submittingId === headApproval.approvalId
        || submittingRef.current === headApproval.approvalId
      ) return

      if (key === 'y') {
        event.preventDefault()
        if (!event.repeat) submitDecision(headApproval, 'approve')
      } else if (key === 'n') {
        event.preventDefault()
        if (!event.repeat) submitDecision(headApproval, 'deny')
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [headApproval, headAsk, headGate, headGoalConfirm, mobile, capturedEpoch, lockedRevision, submittingId, openInbox])

  const loadingHitl = hitlLoading.value
  const visibleUnchecked = loadingHitl
    ? inboxUnchecked.filter((source) => source.state.kind !== 'unread')
    : inboxUnchecked
  const totalPending = approvals.length + asks.length + gates.length + goalConfirms.length
  const countTag = formatInboxPendingCount(totalPending, inboxUnchecked.length > 0)

  // A phone shows the strip only while a Keeper waits on the operator: a tool
  // approval, an ask or a gate. Goal confirmations and unread sources wait in
  // Inbox, which the phone's Work tab counts and opens.
  if (mobile && !headApproval && !headAsk && !headGate) return null

  // 0px when genuinely clear with all inbox HITL sources observed, or while initial reads are still in flight.
  if (!headApproval && !headAsk && !headGate && !headGoalConfirm) {
    if (!canAccessMemberWorkspace(session) || visibleUnchecked.length === 0) return null
    const detailText = visibleUnchecked
      .map((source) => `${source.label}(${uncheckedHitlStatusLabel(source.state)})`)
      .join(' · ')
    return html`
      <section
        className="ap-fast-strip ap-fast-strip--ask"
        role="status"
        aria-label="승인 · 질문 일부 미확인"
        data-testid="fast-approval-strip"
        data-hitl-unchecked="true"
      >
        <div className="ap-fast-row">
          <div className="ap-fast-summary">
            <span className="ap-fast-pill">승인 · 질문 · ${countTag}</span>
            <span className="ap-fast-question">
              미확인 소스: ${detailText}
            </span>
          </div>
          <div className="ap-fast-actions">
            <button
              type="button"
              className="btn-ghost ap-fast-btn"
              onClick=${() => toggleQueueContextOverlay()}
            >
              Quick-Peek
            </button>
          </div>
        </div>
      </section>
    `
  }

  if (headApproval) {
    const busy = submittingId === headApproval.approvalId
    return html`
      <section
        className=${`ap-fast-strip${mobile ? ' is-mobile' : ''}`}
        role="region"
        aria-label="긴급 도구 승인 대기"
        data-testid="fast-approval-strip"
      >
        <${TargetLockedAction}
          className="ap-fast-tla"
          target=${{
            workspaceId: headApproval.workspaceId,
            keeper: headApproval.keeper,
            requestId: headApproval.approvalId,
            revision: lockedRevision ?? headApproval.revision,
          }}
          currentRevision=${headApproval.revision}
          lockedEpoch=${capturedEpoch}
          onRefresh=${() => {
            setCapturedRevision(headApproval.revision)
            setCapturedEpoch(sessionEpoch.peek())
            void readPendingHitlNow()
          }}
        >
          ${(lockState: TargetLockState) => html`
            <div className="ap-fast-row">
              <div className="ap-fast-summary">
                <span className="ap-fast-pill">APPROVAL · ${countTag}</span>
                <strong className="ap-fast-keeper">${headApproval.keeper}</strong>
                <code className="ap-fast-tool">${headApproval.tool || headApproval.toolCallId}</code>
                ${!mobile && headApproval.question && html`
                  <span className="ap-fast-question">${headApproval.question}</span>
                `}
              </div>
              <div className="ap-fast-actions" onKeyDown=${preventRepeatedEnter}>
                ${headApproval.viewerCanAnswer
                  ? html`
                      <button
                        type="button"
                        className="btn-primary ap-fast-btn"
                        disabled=${lockState.locked || busy}
                        onClick=${decideOnClick(headApproval, 'approve')}
                      >
                        승인${!mobile && html` <kbd className="ap-kbd">Y</kbd>`}
                      </button>
                      <button
                        type="button"
                        className="btn-ghost ap-fast-btn ap-fast-deny"
                        disabled=${lockState.locked || busy}
                        onClick=${decideOnClick(headApproval, 'deny')}
                      >
                        거절${!mobile && html` <kbd className="ap-kbd">N</kbd>`}
                      </button>
                    `
                  : html`<span className="ap-fast-question" data-testid="fast-approval-locked" title=${KEEPER_ANSWER_LOCKED}>답할 권한 없음</span>`}
                <button
                  type="button"
                  className="btn-ghost ap-fast-btn"
                  onClick=${() => navigate(ROUTE.workInbox)}
                >
                  ${resolveCopy(NAV_SUBTAB_COPY.inbox)}${!mobile && html` <kbd className="ap-kbd">Shift+J</kbd>`}
                </button>
              </div>
            </div>
          `}
        <//>
      </section>
    `
  }

  if (headAsk) {
    return html`
      <section
        className=${`ap-fast-strip ap-fast-strip--ask${mobile ? ' is-mobile' : ''}${isPhoneOnItsSide.value ? ' is-sideways' : ''}`}
        role="region"
        aria-label="Keeper 질문 대기"
        data-testid="fast-approval-strip"
      >
        <div className="ap-fast-row">
          <div className="ap-fast-summary">
            <span className="ap-fast-pill">ASK · ${countTag}</span>
            <strong className="ap-fast-keeper">${headAsk.keeper}</strong>
            <span className="ap-fast-question" title=${headAsk.prompt}>${headAsk.prompt}</span>
          </div>
          <div className="ap-fast-actions">
            <button
              type="button"
              className="btn-primary ap-fast-btn"
              onClick=${openInbox}
            >
              답변하기${!mobile && html` <kbd className="ap-kbd">Shift+J</kbd>`}
            </button>
          </div>
        </div>
      </section>
    `
  }

  if (headGate) {
    return html`
      <section
        className=${`ap-fast-strip${mobile ? ' is-mobile' : ''}`}
        role="region"
        aria-label="Channel Gate 승인 대기"
        data-testid="fast-approval-strip"
      >
        <div className="ap-fast-row">
          <div className="ap-fast-summary">
            <span className="ap-fast-pill">GATE · ${countTag}</span>
            <strong className="ap-fast-keeper">${headGate.keeper}</strong>
            <code className="ap-fast-tool">${headGate.toolName}</code>
          </div>
          <div className="ap-fast-actions">
            <button
              type="button"
              className="btn-primary ap-fast-btn"
              onClick=${() => navigate(ROUTE.workInbox)}
            >
              ${resolveCopy(NAV_SUBTAB_COPY.inbox)}${!mobile && html` <kbd className="ap-kbd">Shift+J</kbd>`}
            </button>
          </div>
        </div>
      </section>
    `
  }

  return html`
    <section
      className="ap-fast-strip ap-fast-strip--ask"
      role="region"
      aria-label="Goal 완료 확인 대기"
      data-testid="fast-approval-strip"
    >
      <div className="ap-fast-row">
        <div className="ap-fast-summary">
          <span className="ap-fast-pill">GOAL CONFIRM · ${countTag}</span>
          <strong className="ap-fast-keeper">${headGoalConfirm!.goalId}</strong>
          <span className="ap-fast-question">${headGoalConfirm!.title}</span>
        </div>
        <div className="ap-fast-actions">
          <button
            type="button"
            className="btn-primary ap-fast-btn"
            onClick=${() => navigate(ROUTE.workInbox)}
          >
            ${resolveCopy(NAV_SUBTAB_COPY.inbox)}${!mobile && html` <kbd className="ap-kbd">Shift+J</kbd>`}
          </button>
        </div>
      </div>
    </section>
  `
}
