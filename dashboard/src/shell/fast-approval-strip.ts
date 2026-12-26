/**
 * The line under the top bar: the first thing that waits on the operator, handled where they are.
 *
 * - A tool approval comes first, then a Keeper's question, a Channel Gate request and a Goal to confirm.
 *   With nothing waiting there is no line.
 * - Wraps every approve/deny mutation in `TargetLockedAction` displaying immutable
 *   `(workspace_id, keeper, request_id, revision)` and auto-locking on revision or epoch drift.
 * - A question is answered here (`ask-strip.ts`). A phone answers it in the Inbox. A look on the Lanes screen shows
 *   the questions itself, and an answer begun here goes on there.
 * - Supports `[Y]` Approve, `[N]` Deny, `[Shift+J]` open the question or the Inbox (`Alt+Y` / `Alt+N` / `Alt+J` while typing).
 *   A decision never lands on a request that has just taken the place of another.
 */

import { html } from '../lib/html'
import {
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactElement,
  useEffect,
  useRef,
  useState,
} from 'react'
import { decisionFailureText } from '../api/keeper-tool-approvals'
import { KeeperBadge } from '../components/keeper-badge'
import { NAV_SUBTAB_COPY, resolveCopy } from '../lib/copy'
import { isDismissEscape, isEditableTarget, preventRepeatedEnter } from '../lib/keyboard'
import { useSettled } from '../lib/settled-press'
import {
  activeWorkspaceId,
  sessionEpoch,
} from '../core/auth'
import { TargetLockedAction, type TargetLockState } from '../components/primitives/target-locked-action'
import { navigate } from '../routes/router'
import { AskStripForm, AskStripRow, useAskStrip } from './ask-strip'
import {
  asksOnStage,
  commandPaletteOpen,
  inboxPendingCount,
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
  visibleInboxAsk,
  type PendingApprovalItem,
} from './shell-state'
import { KEEPER_ANSWER_LOCKED } from '../lib/gate-approval-labels'
import { ROUTE, entityPath } from '../routes/paths'

/** A row another person answers must not hide one this session can answer. */
function firstToAnswer<T extends { readonly viewerCanAnswer: boolean }>(rows: readonly T[]): T | null {
  return rows.find(row => row.viewerCanAnswer) ?? rows[0] ?? null
}

export function FastApprovalStrip(): ReactElement | null {
  const epoch = sessionEpoch.value
  const mobile = isMobileViewport.value
  const [submittingId, setSubmittingId] = useState<string | null>(null)
  const submittingRef = useRef<string | null>(null)
  const [capturedEpoch, setCapturedEpoch] = useState<number>(() => sessionEpoch.peek())
  const [capturedApprovalId, setCapturedApprovalId] = useState<string | null>(null)
  const [capturedRevision, setCapturedRevision] = useState<string | null>(null)

  const headApproval = firstToAnswer(pendingApprovals.value)
  const displayed = visibleInboxAsk.value
  const shownInInbox = displayed?.epoch === epoch ? displayed.askId : null
  const askStrip = useAskStrip(epoch, shownInInbox)
  const onStage = asksOnStage.value?.epoch === epoch
  const openAsk = mobile || onStage ? null : askStrip.openAsk
  const headAsk = onStage ? null : openAsk ?? firstToAnswer(pendingAsks.value.filter(ask => ask.askId !== shownInInbox))
  const headGate = pendingGateApprovals.value[0] ?? null
  // A phone shows the line only while a Keeper waits. A Goal to confirm waits in Inbox, which its Work tab counts.
  const headGoalConfirm = mobile ? null : pendingGoalConfirmations.value[0] ?? null

  // Called for a click React hands over and for a key the window listener below hears.
  const jump = (event: Pick<Event, 'preventDefault'>) => {
    if (sessionEpoch.peek() !== epoch) return
    event.preventDefault()
    if (openAsk) askStrip.close()
    else if (headApproval || !headAsk) navigate(ROUTE.workInbox)
    else if (mobile) navigate(entityPath(ROUTE.workInbox, headAsk.askId))
    else void askStrip.show(headAsk)
  }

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
        if (res.ok) return
        const label = decision === 'approve' ? '승인' : '거절'
        pushShellToast(res.error ? decisionFailureText(label, res.error) : `${label} 실패: ${res.message}`, 'error')
      })
      .finally(() => {
        if (submittingRef.current === approvalId) {
          submittingRef.current = null
        }
        setSubmittingId((cur) => (cur === approvalId ? null : cur))
      })
  }

  // The next request takes the place of an answered one at once, and the first one comes under a resting hand.
  const settled = useSettled(headApproval?.approvalId ?? '')
  const decide = (approval: PendingApprovalItem, decision: 'approve' | 'deny') => {
    if (settled()) submitDecision(approval, decision)
    else pushShellToast('요청이 방금 바뀌어 누른 것을 받지 않았습니다. 확인하고 다시 누르세요.', 'warning')
  }

  const empty = !headApproval && !headAsk && !headGate && !headGoalConfirm

  useEffect(() => {
    if (empty) return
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
      // A Korean keyboard gives ㅛ for Y. With Shift it counts by its place, as Shift+J does. Alone it does not, so
      // that Korean typed outside a field decides nothing.
      const byPlace = event.altKey || (event.shiftKey && !/^[a-z]$/i.test(event.key))
      const key = byPlace && codeKey ? codeKey : event.key.toLowerCase()
      const typing = isEditableTarget(event.target)

      // An Escape pressed in the side drawer closes the drawer.
      const inDrawer = event.target instanceof Element && event.target.closest('[role="complementary"]') !== null
      if (openAsk && !typing && !inDrawer && isDismissEscape(event)) {
        jump(event)
        return
      }
      const jumpNotTyping = !typing && event.shiftKey && !event.altKey && (codeKey === 'j' || key === 'j')
      const jumpWhileTyping = event.altKey && !event.shiftKey && codeKey === 'j'
      if (jumpNotTyping || jumpWhileTyping) {
        // A held key is one press.
        if (event.repeat) event.preventDefault()
        else jump(event)
        return
      }
      if (!headApproval) return
      // A letter meant for an open question, here or on the page, must not decide the approval above it.
      const answering = typing || (event.target instanceof Element && event.target.closest('[data-answering]') !== null)
      const allowedWhileTyping = event.altKey && !event.shiftKey && (key === 'y' || key === 'n')
      if (answering && !allowedWhileTyping) return
      if (!answering && event.altKey && key !== 'y' && key !== 'n') return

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

      if (key !== 'y' && key !== 'n') return
      event.preventDefault()
      // A held key is one press.
      if (!event.repeat) decide(headApproval, key === 'y' ? 'approve' : 'deny')
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  })

  if (empty) return null

  const kind = headApproval ? '도구 승인' : headAsk ? '질문' : headGate ? '채널 게이트' : '목표 확정'
  const pending = inboxPendingCount.value
  const tag = html`<span className="ap-fast-pill">${pending > 1 ? `${kind} · ${pending}건 대기` : kind}</span>`
  const jumpsToForm = openAsk !== null || (!mobile && !headApproval && headAsk !== null)

  /** What Shift+J does, as the line's last button. While a form is open it closes it. */
  const jumpButton = (label: string, tone: 'btn-primary' | 'btn-ghost') => html`
    <button
      ref=${askStrip.openerRef}
      type="button"
      className=${`${openAsk ? 'btn-ghost' : tone} ap-fast-btn`}
      aria-expanded=${jumpsToForm ? openAsk !== null : undefined}
      aria-controls=${jumpsToForm ? askStrip.panelId : undefined}
      onKeyDown=${preventRepeatedEnter}
      onClick=${jump}
    >
      ${openAsk ? '접기' : label}${!mobile && html` <kbd className="ap-kbd">Shift+J</kbd>`}
    </button>
  `

  const approvalLine = (approval: PendingApprovalItem) => {
    const busy = submittingId === approval.approvalId
    return html`
      <${TargetLockedAction}
        className="ap-fast-tla"
        target=${{
          workspaceId: approval.workspaceId,
          keeper: approval.keeper,
          requestId: approval.approvalId,
          revision: lockedRevision ?? approval.revision,
        }}
        currentRevision=${approval.revision}
        lockedEpoch=${capturedEpoch}
        onRefresh=${() => {
          setCapturedRevision(approval.revision)
          setCapturedEpoch(sessionEpoch.peek())
          void readPendingHitlNow()
        }}
      >
        ${(lockState: TargetLockState) => html`
          <div className="ap-fast-row">
            <div className="ap-fast-summary">
              ${tag}
              <${KeeperBadge} id=${approval.keeper} portrait=${true} />
              <code className="ap-fast-tool">${approval.tool || approval.toolCallId}</code>
              ${!mobile && approval.question && html`
                <span className="ap-fast-question">${approval.question}</span>
              `}
            </div>
            <div className="ap-fast-actions" onKeyDown=${preventRepeatedEnter}>
              ${approval.viewerCanAnswer
                ? html`
                    <button
                      type="button"
                      className="btn-primary ap-fast-btn"
                      disabled=${lockState.locked || busy}
                      onClick=${() => decide(approval, 'approve')}
                    >
                      승인${!mobile && html` <kbd className="ap-kbd">Y</kbd>`}
                    </button>
                    <button
                      type="button"
                      className="btn-ghost ap-fast-btn ap-fast-deny"
                      disabled=${lockState.locked || busy}
                      onClick=${() => decide(approval, 'deny')}
                    >
                      거절${!mobile && html` <kbd className="ap-kbd">N</kbd>`}
                    </button>
                  `
                : html`<span className="ap-fast-question" data-testid="fast-approval-locked" title=${KEEPER_ANSWER_LOCKED}>답할 권한 없음</span>`}
              ${jumpButton(resolveCopy(NAV_SUBTAB_COPY.inbox), 'btn-ghost')}
            </div>
          </div>
        `}
      <//>
    `
  }

  return html`
    <section
      ref=${askStrip.sectionRef}
      tabIndex=${-1}
      className=${`ap-fast-strip${headApproval || (headGate && !headAsk) ? '' : ' ap-fast-strip--ask'}${mobile ? ' is-mobile' : ''}${isPhoneOnItsSide.value ? ' is-sideways' : ''}`}
      role="region"
      aria-label=${`${kind} 대기`}
      data-testid="fast-approval-strip"
      onKeyDown=${(event: ReactKeyboardEvent) => {
        // Before the page's own listeners on the window, which clear a list's selection or close a drawer.
        if (openAsk && isDismissEscape(event)) jump(event)
      }}
    >
      ${headApproval
        ? approvalLine(headApproval)
        : headAsk
          ? html`<${AskStripRow} ask=${headAsk} tag=${tag} strip=${askStrip} jumpButton=${jumpButton} />`
          : html`
              <div className="ap-fast-row">
                <div className="ap-fast-summary">
                  ${tag}
                  ${headGate && html`<${KeeperBadge} id=${headGate.keeper} portrait=${true} />`}
                  ${headGate
                    ? html`<code className="ap-fast-tool">${headGate.toolName}</code>`
                    : html`<span className="ap-fast-question">${headGoalConfirm?.title}</span>`}
                </div>
                <div className="ap-fast-actions">${jumpButton(resolveCopy(NAV_SUBTAB_COPY.inbox), 'btn-primary')}</div>
              </div>
            `}
      ${openAsk && html`<${AskStripForm} ask=${openAsk} strip=${askStrip} />`}
    </section>
  `
}
