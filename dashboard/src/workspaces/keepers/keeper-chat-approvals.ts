/**
 * The approvals one Keeper waits on, answered above the chat composer.
 *
 * The rows are the Shell's own lists (`pendingApprovals`, `pendingGateApprovals`), so a decision made in the
 * Inbox or in another browser takes the card away here too. A Gate row in those lists does not say what the
 * call would do, so the request is read when a Gate card opens. Every card shows its request, and takes no
 * decision before it does.
 */

import { html } from '../../lib/html'
import {
  useEffect,
  useImperativeHandle,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type RefObject,
  type SyntheticEvent,
} from 'react'
import { batch } from '@preact/signals-react'
import { decisionFailureText } from '../../api/keeper-tool-approvals'
import { mapRelayApprovalQueuePhase, readDashboardGateRaw, readRelaySummaryStatusData } from '../../api/dashboard-gate-read'
import { decodeResolveGateApprovalResponse, type ResolveGateApprovalResponse } from '../../api/dashboard-gate'
import { gateDecisionPath, type GateDecisionRoute } from '../../lib/gate-decision-route'
import { proseHoldsSecret } from '../../components/primitives/structured-payload'
import { TargetLockedAction, type TargetLockState } from '../../components/primitives/target-locked-action'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { noticeNamesFor } from '../../core/observer-notice'
import { resourceCache } from '../../core/resource-cache'
import { type ApiError, apiMutate, decodeFailed } from '../../core/transport'
import { earliestFirst } from '../../lib/earliest-first'
import { formatDuration } from '../../lib/format-time'
import { ADMIN_DECISION_LOCKED, GATE_DECISION_LOCKED, gateDecisionLabel, KEEPER_ANSWER_LOCKED } from '../../lib/gate-approval-labels'
import { isDismissEscape, isImeComposing } from '../../lib/keyboard'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { err, ok, type Result } from '../../lib/result'
import { useSettled } from '../../lib/settled-press'
import { toolDecisionPhase } from '../../shell/inbox-decisions'
import { ApprovalRecheck } from '../../shell/approval-recheck'
import {
  isMobileViewport,
  pendingApprovals,
  pendingGateApprovals,
  pushShellToast,
  refreshPendingHitl,
  rereadHitlAfterDecision,
  submitFastToolApproval,
  type PendingApprovalItem,
  type PendingGateItem,
} from '../../shell/shell-state'
import { approvalRuleLabel } from '../../lib/patchbay-approval-labels'
import { drawnText, formatCallArguments } from './argument-fields'
import { ApprovalInputPreview, GateInputPreview } from '../work/approval-input-preview'
import type { KeeperApprovalCableHandover } from '../../types/gate'
import { cableHandoverText, readCableHandover } from '../work/cable-handover'
import { outsideTextQuestion } from '../work/outside-text-question'

// ── The composer commands ────────────────────────────────────────────────

export type ApprovalCommand =
  | { readonly kind: 'approve' }
  | { readonly kind: 'deny'; readonly reason: string | null }
  | { readonly kind: 'malformed'; readonly message: string }

const APPROVAL_COMMAND = /^\/(승인|거절)(?:\s+([\s\S]+))?$/
const OTHER_COMMAND = /^\s*\/[a-z]/i

/** `/승인`, `/거절` and `/거절 <이유>`; null for any other text, which stays a message to the Keeper. */
export function parseApprovalCommand(text: string): ApprovalCommand | null {
  const match = APPROVAL_COMMAND.exec(text.normalize('NFC').trim())
  if (match === null) return null
  const rest = match[2]?.trim() || null
  if (match[1] === '거절') return { kind: 'deny', reason: rest }
  return rest === null
    ? { kind: 'approve' }
    : { kind: 'malformed', message: '/승인 뒤에는 글을 붙일 수 없습니다. 「/승인」만 입력하세요.' }
}

// ── Rows ─────────────────────────────────────────────────────────────────

export type ChatApproval =
  | { readonly kind: 'tool'; readonly id: string; readonly askedAt: number | null; readonly item: PendingApprovalItem }
  | { readonly kind: 'gate'; readonly id: string; readonly askedAt: number | null; readonly item: PendingGateItem }

/** The approvals `keeperName` waits on a person for, longest wait first. A row the Auto Judge still takes is not one. */
export function chatApprovalsOf(
  keeperName: string,
  tools: readonly PendingApprovalItem[],
  gates: readonly PendingGateItem[],
): readonly ChatApproval[] {
  const rows: ChatApproval[] = []
  for (const item of tools) {
    if (item.keeper === keeperName) rows.push({ kind: 'tool', id: item.approvalId, askedAt: item.askedAt, item })
  }
  for (const item of gates) {
    if (item.keeper === keeperName && item.waitsForPerson && item.phase !== 'judging') {
      rows.push({ kind: 'gate', id: item.id, askedAt: item.requestedAt, item })
    }
  }
  return earliestFirst(rows, (row) => row.askedAt)
}

interface GateRequest {
  readonly sequence: number
  readonly decisionRoute: GateDecisionRoute
  /** The row's phase when it was read. A judge that has since handed the row over has added its summary. */
  readonly phase: string
  readonly tool: string
  readonly effect: string | null
  readonly sources: readonly string[]
  /** Set when a patch's tool cable left the call to a person. */
  readonly cableHandover: KeeperApprovalCableHandover | null
  /** The input with its secret values masked by the server. Of a call held over outside text, that call's arguments. */
  readonly input: string | null
  readonly inputMasked: boolean
  /** Null when nothing is masked, and for a reader that may not decide. */
  readonly original: string | null
  /** The whole input of a call held over outside text, for the card draws only parts of it. */
  readonly whole: { readonly masked: string; readonly original: string | null } | null
  /** What the Auto Judge wrote for the person it handed the row to: its summary, its questions, its reason. */
  readonly judge: readonly string[]
}

const GATE_REQUESTS_KEY = 'keeper-chat:gate-requests'
const GATE_REQUESTS_TTL_MS = 8_000
// What `pendingGateApprovals` calls a phase this build does not know.
const UNKNOWN_PHASE = 'unknown'
// This read wants the queue. The decision history comes with it, so it asks for the shortest one.
const RESOLVED_ROWS = 1

async function readGateRequests(signal: AbortSignal): Promise<Result<ReadonlyMap<string, GateRequest>, ApiError>> {
  const res = await readDashboardGateRaw({ signal, limit: RESOLVED_ROWS })
  if (!res.ok) return res
  const queue = res.value.approvalQueue
  if (queue.__typename !== 'DashboardGateApprovalQueueReady') {
    return err(decodeFailed(queue.__typename === 'DashboardGateApprovalQueueUnavailable'
        ? queue.operatorDetail
        : '응답에서 대기 목록을 확인할 수 없습니다.', 'gate_queue_unavailable'))
  }
  const requests = new Map<string, GateRequest>()
  for (const row of queue.items) {
    const input = row.inputJson || null
    const original = row.originalInputJson ?? null
    const held = outsideTextQuestion(row.toolName, input)
    const status = row.summaryStatus ? readRelaySummaryStatusData(row.summaryStatus) : null
    const judged = status?.__typename === 'DashboardGateSummaryAvailable' ? status.summary : null
    requests.set(row.approvalId, {
      sequence: row.sequence,
      decisionRoute: row.decisionRoute ?? null,
      phase: mapRelayApprovalQueuePhase(row.phase) ?? UNKNOWN_PHASE,
      tool: held?.tool ?? row.toolName,
      effect: held?.effect ?? null,
      sources: held?.sources ?? [],
      cableHandover: readCableHandover(row.cableHandover),
      input: held?.args ?? input,
      inputMasked: row.inputMasked,
      original: outsideTextQuestion(row.toolName, original)?.args ?? original,
      whole: held?.args && input !== null ? { masked: input, original } : null,
      judge: judged ? [judged.contextSummary, ...judged.keyQuestions, judged.rationale] : [],
    })
  }
  return ok(requests)
}

function loadGateRequests(): void {
  void resourceCache.fetch<ReadonlyMap<string, GateRequest>>(GATE_REQUESTS_KEY, readGateRequests, {
    ttlMs: GATE_REQUESTS_TTL_MS,
    topics: noticeNamesFor(['gate_queue']),
    reason: 'manual',
  })
}

// ── Decisions ────────────────────────────────────────────────────────────

type Decision =
  | { readonly kind: 'approve' }
  | { readonly kind: 'deny'; readonly reason: string }

async function decideGate(item: PendingGateItem, request: GateRequest | undefined, decision: Decision): Promise<boolean> {
  if (!request) return false
  const path = gateDecisionPath(request.decisionRoute, authSession.peek())
  if (path === null) return false
  const epoch = currentSessionEpoch()
  const wire = decision.kind === 'approve' ? 'approve' : 'reject'
  const label = gateDecisionLabel(wire)
  const res = await apiMutate<ResolveGateApprovalResponse>('POST', path, {
    id: item.id,
    decision: wire,
    remember_rule: false,
    ...(decision.kind === 'deny' ? { reason: decision.reason } : {}),
  }, { decode: (raw) => decodeResolveGateApprovalResponse(raw, item.id, wire, path) })
  if (!isEpochCurrent(epoch)) return false
  if (res.ok) {
    const unrecorded = res.value.audit_receipts.some((receipt) => receipt.recorded === false)
    batch(() => {
      pendingGateApprovals.value = pendingGateApprovals.peek().filter((row) => row.id !== item.id)
      rereadHitlAfterDecision(['gate'])
    })
    pushShellToast(
      `${item.keeper} · ${request.tool} ${label}했습니다.${unrecorded ? ' 감사 기록은 저장하지 못했습니다.' : ''}`,
      unrecorded || decision.kind === 'deny' ? 'warning' : 'success',
    )
  } else {
    pushShellToast(decisionFailureText(label, res.error), 'error')
  }
  // A refusal can mean that someone else answered first, so the list is read again either way.
  void refreshPendingHitl(undefined, { sources: ['gate'] })
  return res.ok
}

async function decideTool(item: PendingApprovalItem, decision: Decision): Promise<boolean> {
  const res = await submitFastToolApproval(item, decision.kind)
  if (!res.ok) pushShellToast(res.message, res.tone)
  return res.ok
}

// ── View ─────────────────────────────────────────────────────────────────

export interface KeeperChatApprovalsHandle {
  /** Applies a composer command to the card it was typed for. True when the command was used and its text can go. */
  readonly run: (command: ApprovalCommand) => Promise<boolean>
}

function WaitedFor({ askedAt }: { readonly askedAt: number }) {
  useNowSecondsTicker()
  return html`<span className="kp-waiting-age">${formatDuration(Math.max(0, nowSecondsSignal.value - askedAt))}째 대기</span>`
}

const preview = {
  label: '요청 내용', testId: 'chat-approval-input', formatMasked: formatCallArguments, drawRaw: drawnText,
} as const

/** What the Auto Judge wrote. The server masks nothing in it, so a note that holds a secret is hidden whole until the
 *  operator asks for it. */
function JudgeNote({ text }: { readonly text: string }) {
  const [hidden, setHidden] = useState(() => proseHoldsSecret(text))
  return html`
    <div className="kp-approval-note">
      ${hidden ? html`
        이 글에 민감값이 있어 가렸습니다.
        <button type="button" className="btn-ghost ap-fast-btn" onClick=${() => setHidden(false)}>글 표시</button>
      ` : drawnText(text)}
    </div>
  `
}

/** Mount it with a key of the session epoch and the Keeper: a card never outlives either. */
export function KeeperChatApprovals(props: {
  readonly keeperName: string
  /** The composer's text. A draft that starts with `/` holds the card its command will answer. */
  readonly draft: string
  readonly handleRef: RefObject<KeeperChatApprovalsHandle | null>
}) {
  const rows = chatApprovalsOf(props.keeperName, pendingApprovals.value, pendingGateApprovals.value)
  const mobile = isMobileViewport.value
  const session = authSession.value
  const observed = resourceCache.observeKeepingLastValue<ReadonlyMap<string, GateRequest>>(GATE_REQUESTS_KEY).value
  const requests = observed.kind === 'value' ? observed.data : null
  const canDecide = (row: ChatApproval) => row.kind === 'tool'
    ? row.item.viewerCanAnswer
    : gateDecisionPath(requests?.get(row.id)?.decisionRoute ?? null, session) !== null
  const lockedReason = (row: ChatApproval) => {
    if (row.kind === 'tool') return KEEPER_ANSWER_LOCKED
    const request = requests?.get(row.id)
    if (!request) return '요청을 읽은 뒤에 결정할 수 있습니다.'
    return request.decisionRoute === 'DASHBOARD_GATE' ? ADMIN_DECISION_LOCKED : GATE_DECISION_LOCKED
  }
  const readFailure = observed.kind === 'failed' ? observed.error : observed.kind === 'value' ? observed.refreshError : null

  const unread = rows.flatMap((row) => (
    row.kind === 'gate' && requests?.get(row.id)?.phase !== row.item.phase ? [`${row.id}:${row.item.phase}`] : []
  )).join(' ')
  useEffect(() => {
    if (unread !== '') loadGateRequests()
  }, [unread])

  // What a card showed when it opened. A held tool call can be asked again under its id, and then the buttons lock.
  // A Gate id names one request for good: the server makes a new id for each entry (keeper_approval_queue_submit.ml)
  // and later writes only its summary and judging state, so a decision by id lands on the request that was shown.
  const [shownRevisions, setShownRevisions] = useState<Readonly<Record<string, string>>>({})
  const revisionOf = (row: ChatApproval): string | null => {
    if (row.kind === 'tool') return row.item.revision
    const request = requests?.get(row.id)
    return request === undefined ? null : String(request.sequence)
  }
  const unseen = rows.flatMap((row) => {
    const revision = revisionOf(row)
    return revision === null || Object.hasOwn(shownRevisions, row.id) ? [] : [[row.id, revision] as const]
  })
  const unseenKey = unseen.map(([id]) => id).join(' ')
  useEffect(() => {
    if (unseenKey !== '') setShownRevisions((shown) => ({ ...Object.fromEntries(unseen), ...shown }))
  }, [unseenKey])

  const [sending, setSending] = useState<ReadonlySet<string>>(new Set())
  const sendingRef = useRef(new Set<string>())
  const [reasonFor, setReasonFor] = useState<string | null>(null)
  const [reasons, setReasons] = useState<Readonly<Record<string, string>>>({})
  const reasonInput = useRef<HTMLInputElement>(null)
  const denyBtnRefs = useRef<Map<string, HTMLButtonElement>>(new Map())
  const closeReason = (id: string) => {
    setReasonFor(null)
    queueMicrotask(() => {
      const btn = denyBtnRefs.current.get(id)
      if (btn?.isConnected) btn.focus()
    })
  }
  useEffect(() => {
    if (reasonFor !== null) reasonInput.current?.focus()
  }, [reasonFor])

  // The top card can be answered elsewhere, or an older request can arrive above it, while a command is typed. The
  // command stays with the card that was on top when it began. Once that card is gone the command answers nothing
  // until it is typed again: a second Enter must not land on a request the operator has not read.
  // The draft outlives this component while another tab is open. A command that was already there on mount began in
  // front of a card nobody remembers now, so it has no target: only a `/` that arrives after mount picks one.
  const top = rows[0]?.id ?? null
  const typing = props.draft.trimStart().startsWith('/')
  const [target, setTarget] = useState<string | null>(null)
  const wasTyping = useRef(typing)
  useEffect(() => {
    if (wasTyping.current === typing) return
    wasTyping.current = typing
    setTarget(typing ? top : null)
  }, [typing])
  const command = parseApprovalCommand(props.draft)
  // The card a command would answer now, for the hint on its buttons. `/help` and `/btw` are not on their way to one.
  const answers = OTHER_COMMAND.test(props.draft) ? null : typing ? target : top

  // A card that is answered here or elsewhere lets the next one move up under the pointer, and a request that has
  // just been read makes its card taller, as does the line for a reason, which can open with an old reason in it.
  const layout = [
    reasonFor,
    ...rows.map((row) => `${row.id}:${revisionOf(row)}:${requests?.get(row.id)?.phase}`),
  ].join(' ')
  const settled = useSettled(layout)
  const press = (act: () => void) => () => {
    if (settled()) act()
    else pushShellToast('카드가 방금 바뀌어 누른 것을 받지 않았습니다. 요청을 확인하고 다시 누르세요.', 'warning')
  }

  const replaced = (row: ChatApproval) => (shownRevisions[row.id] ?? revisionOf(row)) !== revisionOf(row)
  const decide = async (row: ChatApproval, decision: Decision): Promise<boolean> => {
    if (row.kind === 'tool' && toolDecisionPhase(row.item) !== undefined) return false
    if (!canDecide(row) || revisionOf(row) === null || replaced(row)) return false
    if (row.kind === 'tool') return decideTool(row.item, decision)
    if (sendingRef.current.has(row.id)) return false
    sendingRef.current.add(row.id)
    setSending(new Set(sendingRef.current))
    try {
      return await decideGate(row.item, requests?.get(row.id), decision)
    } finally {
      sendingRef.current.delete(row.id)
      setSending(new Set(sendingRef.current))
    }
  }

  const askReason = (id: string) => {
    if (reasonFor === id) reasonInput.current?.focus()
    else setReasonFor(id)
  }
  const sendReason = (row: ChatApproval) => {
    const text = (reasons[row.id] ?? '').trim()
    if (text === '') return
    void decide(row, { kind: 'deny', reason: text }).then((done) => {
      if (done) setReasonFor((open) => (open === row.id ? null : open))
    })
  }

  const run = async (typed: ApprovalCommand): Promise<boolean> => {
    if (typed.kind === 'malformed') {
      pushShellToast(typed.message, 'warning')
      return false
    }
    if (rows.length === 0) {
      pushShellToast('이 Keeper가 기다리는 승인이 없습니다.', 'warning')
      return false
    }
    if (target === null) {
      pushShellToast('이 명령을 어느 요청에 입력했는지 알 수 없어 보내지 않았습니다. 명령을 지우고 다시 입력하세요.', 'warning')
      return false
    }
    const row = rows.find((each) => each.id === target)
    if (row === undefined) {
      pushShellToast('입력하는 동안 맨 위 요청이 바뀌어 보내지 않았습니다. 명령을 지우고 다시 입력하세요.', 'warning')
      return false
    }
    if (revisionOf(row) === null) {
      pushShellToast('요청 내용을 아직 읽지 못했습니다. 카드에 내용이 보이면 다시 보내세요.', 'warning')
      return false
    }
    if (!canDecide(row)) {
      pushShellToast(lockedReason(row), 'warning')
      return false
    }
    if (replaced(row)) {
      pushShellToast('요청이 다른 것으로 바뀌었습니다. 카드에서 「대상 새로고침」을 누르고 다시 보내세요.', 'warning')
      return false
    }
    if (typed.kind === 'approve') return decide(row, typed)
    if (row.kind === 'gate') {
      if (typed.reason !== null) return decide(row, { kind: 'deny', reason: typed.reason })
      askReason(row.id)
      return true
    }
    if (typed.reason !== null) {
      pushShellToast('이 요청의 거절은 이유를 받지 않습니다. 「/거절」만 입력하세요.', 'warning')
      return false
    }
    return decide(row, { kind: 'deny', reason: '' })
  }
  useImperativeHandle(props.handleRef, () => ({ run }))

  if (rows.length === 0) return null

  return html`
    <section className="kp-approvals" aria-label="승인 대기" data-testid="chat-approvals">
      <span className="kp-pill" data-tone="warn">승인 대기 ${rows.length}건</span>
      <ul className="kp-approval-list">
        ${rows.map((row) => {
          const request = row.kind === 'gate' ? requests?.get(row.id) : undefined
          const revision = revisionOf(row)
          const tool = row.kind === 'tool' ? row.item.tool || row.item.toolCallId : request?.tool ?? row.item.toolName
          const input = row.kind === 'tool' ? row.item.args : request?.input ?? null
          const unreadRow = row.kind === 'gate' && request?.phase !== row.item.phase
          const phase = row.kind === 'tool' ? toolDecisionPhase(row.item) : undefined
          const busy = row.kind === 'tool' ? phase === 'sending' : sending.has(row.id)
          const hint = answers === row.id && !mobile
          return html`
            <li
              key=${row.id}
              className="kp-approval"
              data-approval-id=${row.id}
              data-target=${command !== null && target === row.id ? 'true' : undefined}
            >
              <${TargetLockedAction}
                className="ap-fast-tla"
                target=${{
                  workspaceId: row.item.workspaceId,
                  keeper: row.item.keeper,
                  requestId: row.id,
                  revision: shownRevisions[row.id] ?? revision ?? '',
                }}
                currentRevision=${revision ?? ''}
                onRefresh=${() => {
                  setShownRevisions(({ [row.id]: _replaced, ...rest }) => rest)
                  if (row.kind === 'gate') loadGateRequests()
                }}
              >
                ${({ locked }: TargetLockState) => html`
                  <div className="ap-fast-row">
                    <div className="ap-fast-summary">
                      <code className="ap-fast-tool">${drawnText(tool)}</code>
                      ${request?.effect && html`<span>${approvalRuleLabel(request.effect)}</span>`}
                      ${row.askedAt !== null && html`<${WaitedFor} askedAt=${row.askedAt} />`}
                    </div>
                    <div className="ap-fast-actions">
                      ${phase === 'rechecking' ? html`<${ApprovalRecheck} />` : revision === null || canDecide(row) ? html`
                        <button
                          type="button"
                          className="btn-primary ap-fast-btn"
                          disabled=${locked || busy || revision === null}
                          aria-busy=${busy}
                          onClick=${press(() => void decide(row, { kind: 'approve' }))}
                        >
                          승인${hint && html` <kbd className="ap-kbd">/승인</kbd>`}
                        </button>
                        <button
                          ref=${(el: HTMLButtonElement | null) => {
                            if (el) denyBtnRefs.current.set(row.id, el)
                            else denyBtnRefs.current.delete(row.id)
                          }}
                          type="button"
                          className="btn-ghost ap-fast-btn ap-fast-deny"
                          disabled=${locked || busy || revision === null}
                          aria-busy=${busy}
                          onClick=${press(() => {
                            if (row.kind === 'gate') askReason(row.id)
                            else void decide(row, { kind: 'deny', reason: '' })
                          })}
                        >
                          거절${hint && html` <kbd className="ap-kbd">/거절</kbd>`}
                        </button>
                      ` : html`<span className="ap-fast-question">${lockedReason(row)}</span>`}
                    </div>
                  </div>
                  ${reasonFor === row.id && html`
                    <div className="kp-approval-reason">
                      <input
                        ref=${reasonInput}
                        type="text"
                        className="kp-input"
                        aria-label="거절 이유"
                        placeholder="거절 이유. Keeper가 읽습니다."
                        value=${reasons[row.id] ?? ''}
                        onInput=${(e: SyntheticEvent) => {
                          const text = (e.currentTarget as HTMLInputElement).value
                          setReasons((all) => ({ ...all, [row.id]: text }))
                        }}
                        onKeyDown=${(e: ReactKeyboardEvent) => {
                          if (isImeComposing(e)) return
                          if (e.key === 'Enter') {
                            e.preventDefault()
                            // A second or a held Enter on 거절 lands here, on a reason that may be an old one.
                            if (!e.repeat) press(() => sendReason(row))()
                          } else if (isDismissEscape(e)) {
                            e.preventDefault()
                            e.stopPropagation()
                            closeReason(row.id)
                          }
                        }}
                      />
                      <button
                        type="button"
                        className="btn-ghost ap-fast-btn ap-fast-deny"
                        disabled=${busy || (reasons[row.id] ?? '').trim() === ''}
                        aria-busy=${busy}
                        onClick=${press(() => sendReason(row))}
                      >거절 보내기</button>
                      <button type="button" className="btn-ghost ap-fast-btn" onClick=${() => closeReason(row.id)}>취소</button>
                    </div>
                  `}
                `}
              <//>
              ${unreadRow && (readFailure
                ? html`
                    <div className="ap-error">
                      <span role="alert">${request ? '판정 결과를' : '요청 내용을'} 읽지 못했습니다: ${readFailure.message}</span>
                      <button type="button" className="btn-ghost ap-fast-btn" onClick=${loadGateRequests}>다시 불러오기</button>
                    </div>
                  `
                : html`<div className="kp-block-status" role="status">${request ? '판정 결과를' : '요청 내용을'} 읽는 중…</div>`)}
              ${row.kind === 'tool' && row.item.because && html`
                <div className="kp-approval-note">${drawnText(row.item.because)}</div>
              `}
              ${request?.cableHandover && html`
                <div className="kp-block-status">${cableHandoverText(request.cableHandover)}</div>
                ${request.cableHandover.kind === 'judge_asks' && html`<${JudgeNote} text=${request.cableHandover.note} />`}
              `}
              ${request?.judge.map((note, i) => note && html`<${JudgeNote} key=${`${i}:${note}`} text=${note} />`)}
              ${request && request.sources.length > 0 && html`
                <div className="kp-block-status">이 대화에서 읽은 글: ${request.sources.join(' · ')}</div>
              `}
              ${input && html`
                <div className="kp-approval-request">
                  ${request
                    ? html`<${GateInputPreview} ...${preview} input=${input} inputMasked=${request.inputMasked}
                        original=${request.original} whole=${request.whole} />`
                    : html`<${ApprovalInputPreview} ...${preview} source=${input} />`}
                </div>
              `}
            </li>
          `
        })}
      </ul>
    </section>
  `
}
