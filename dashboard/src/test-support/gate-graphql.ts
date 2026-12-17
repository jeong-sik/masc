/**
 * Test doubles for `Query.keeperAsks` and `Query.scheduledAutomation`.
 *
 * Relay sends queries as `GET /graphql?query=…&operationName=…` (or POST if
 * over the GET budget), so fetch stubs distinguish each operation via
 * `parseGateGraphqlRequest` or the `is*Read` helpers below.
 */

export interface ParsedGraphqlRequest {
  readonly op: string
  readonly vars: Record<string, unknown>
}

export function parseGateGraphqlRequest(
  input: RequestInfo | URL,
  init?: RequestInit,
): ParsedGraphqlRequest | null {
  const raw = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
  const u = new URL(raw, 'http://local')
  if (!u.pathname.endsWith('/graphql')) return null
  if (typeof init?.body === 'string' && init.body) {
    try {
      const body = JSON.parse(init.body) as { operationName?: unknown; variables?: unknown }
      return {
        op: typeof body.operationName === 'string' ? body.operationName : '',
        vars: body.variables && typeof body.variables === 'object'
          ? (body.variables as Record<string, unknown>)
          : {},
      }
    } catch {
      return { op: '', vars: {} }
    }
  }
  let vars: Record<string, unknown> = {}
  const varsRaw = u.searchParams.get('variables')
  if (varsRaw) {
    try {
      const parsed = JSON.parse(varsRaw) as unknown
      if (parsed && typeof parsed === 'object') vars = parsed as Record<string, unknown>
    } catch {
      vars = {}
    }
  }
  return { op: u.searchParams.get('operationName') ?? '', vars }
}

export function isKeeperAsksOpenRead(url: string): boolean {
  return url.includes('/graphql') && url.includes('KeeperAsksOpenQuery')
}

export function isKeeperAskResolutionRead(url: string): boolean {
  return url.includes('/graphql') && url.includes('KeeperAskResolutionQuery')
}

export function isScheduledAutomationPageRead(url: string): boolean {
  return url.includes('/graphql') && url.includes('ScheduledAutomationPageQuery')
}

export function isScheduledAutomationDetailRead(url: string): boolean {
  return url.includes('/graphql') && url.includes('ScheduledAutomationDetailQuery')
}

export function isDashboardGateRead(url: string): boolean {
  return url.includes('/graphql') && url.includes('DashboardGateQuery')
}

export function isDashboardGateQueueRead(url: string): boolean {
  return url.includes('/graphql') && url.includes('DashboardGateQueueQuery')
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

export function gqlKeeperAsk(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    askId: 'ask-1',
    keeper: 'sangsu',
    askedAt: 1_796_960_000,
    context: null,
    returnsTo: 'KEEPER',
    questions: [
      {
        questionId: 'q1',
        header: '결정',
        prompt: '이 대로 갈까요',
        mode: 'SINGLE',
        freeText: { allowed: false, hint: null },
        choices: [],
      },
    ],
    resolution: { __typename: 'KeeperAskOpen', open: true },
    ...overrides,
  }
}

export function gqlKeeperAskFromRest(raw: Record<string, unknown>): Record<string, unknown> {
  const rawQuestions = Array.isArray(raw.questions) ? raw.questions : []
  const questions = rawQuestions.map((qRaw) => {
    const q = isRecord(qRaw) ? qRaw : {}
    const ft = isRecord(q.free_text) ? q.free_text : null
    const rawChoices = Array.isArray(q.choices) ? q.choices : []
    const modeRaw = typeof q.mode === 'string' ? q.mode.toUpperCase() : 'SINGLE'
    return {
      questionId: typeof q.question_id === 'string' ? q.question_id : '',
      header: typeof q.header === 'string' ? q.header : '',
      prompt: typeof q.prompt === 'string' ? q.prompt : '',
      mode: modeRaw === 'MULTI' ? 'MULTI' : 'SINGLE',
      freeText: {
        allowed: ft?.allowed === true,
        hint: typeof ft?.hint === 'string' ? ft.hint : null,
      },
      choices: rawChoices.map((cRaw) => {
        const c = isRecord(cRaw) ? cRaw : {}
        return {
          choiceId: typeof c.choice_id === 'string' ? c.choice_id : '',
          label: typeof c.label === 'string' ? c.label : '',
          description: typeof c.description === 'string' ? c.description : null,
        }
      }),
    }
  })
  const resRaw = isRecord(raw.resolution) ? raw.resolution : null
  const resState = typeof resRaw?.state === 'string'
    ? resRaw.state
    : typeof raw.state === 'string'
      ? raw.state
      : 'open'
  const resolution = resState === 'answered'
    ? { __typename: 'KeeperAskAnswered', answeredAt: typeof resRaw?.answered_at === 'number' ? resRaw.answered_at : 1_796_960_100 }
    : resState === 'withdrawn'
      ? {
          __typename: 'KeeperAskWithdrawn',
          withdrawnAt: typeof resRaw?.withdrawn_at === 'number' ? resRaw.withdrawn_at : 1_796_960_100,
          reason: typeof resRaw?.reason === 'string' ? resRaw.reason : '',
        }
      : { __typename: 'KeeperAskOpen', open: true }

  const askedAt = typeof raw.asked_at === 'number'
    ? raw.asked_at
    : typeof raw.asked_at === 'string' && Number.isFinite(Date.parse(raw.asked_at))
      ? Date.parse(raw.asked_at) / 1000
      : 0

  return {
    askId: typeof raw.ask_id === 'string' ? raw.ask_id : '',
    keeper: typeof raw.keeper === 'string' ? raw.keeper : '',
    askedAt,
    context: typeof raw.context === 'string' ? raw.context : null,
    questions,
    resolution,
  }
}

export function gqlKeeperAsksListData(
  asks: readonly Record<string, unknown>[] = [],
): { keeperAsks: Record<string, unknown> } {
  return {
    keeperAsks: {
      __typename: 'KeeperAsksList',
      asks,
    },
  }
}

export function gqlKeeperAsksUnavailableData(detail: string): { keeperAsks: Record<string, unknown> } {
  return {
    keeperAsks: {
      __typename: 'KeeperAsksUnavailable',
      detail,
    },
  }
}

function toUpperEnum(raw: unknown, fallback: string): string {
  return typeof raw === 'string' && raw.trim() ? raw.trim().toUpperCase() : fallback
}

function isoFromPair(iso: unknown, sec: unknown): string | null {
  if (typeof iso === 'string' && iso.trim()) return iso
  if (typeof sec === 'number' && Number.isFinite(sec)) return new Date(sec * 1000).toISOString()
  return null
}

function receiptFromRest(raw: unknown): Record<string, unknown> | null {
  if (!isRecord(raw)) return null
  const kindStr = typeof raw.kind === 'string' ? raw.kind : ''
  const kind = kindStr === 'masc.keeper_wake.enqueued'
    ? 'KEEPER_WAKE_ENQUEUED'
    : kindStr === 'masc.lane_act.handed_over'
      ? 'LANE_ACT_HANDED_OVER'
      : kindStr === 'masc.keeper_receipt.delivered'
        ? 'KEEPER_RECEIPT_DELIVERED'
        : kindStr === 'masc.patchbay.tick_emitted'
          ? 'PATCHBAY_TICK_EMITTED'
          : 'UNRECOGNIZED'
  return { kind, rawKind: kindStr || null }
}

function reactionFromRest(raw: unknown): Record<string, unknown> | null {
  if (!isRecord(raw)) return null
  return {
    status: toUpperEnum(raw.projection_status, 'NOT_FOUND'),
    turnStartedRecordedAtIso: isoFromPair(raw.turn_started_recorded_at_iso, raw.turn_started_recorded_at),
    turnFinishedRecordedAtIso: isoFromPair(raw.turn_finished_recorded_at_iso, raw.turn_finished_recorded_at),
    eventQueueAckRecordedAtIso: isoFromPair(raw.event_queue_ack_recorded_at_iso, raw.event_queue_ack_recorded_at),
    eventQueueCancelledRecordedAtIso: isoFromPair(raw.event_queue_cancelled_recorded_at_iso, raw.event_queue_cancelled_recorded_at),
    turnFinishedDisposition: typeof raw.turn_finished_disposition === 'string'
      ? raw.turn_finished_disposition.toUpperCase()
      : null,
    reason: typeof raw.reason === 'string' ? raw.reason : null,
  }
}

export function gqlScheduleWake(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    scheduleId: 'sched-1',
    scheduleInstanceId: 'inst-1',
    attemptId: 'att-1',
    status: 'SUCCEEDED',
    settlementKind: null,
    dueAtIso: '2026-12-08T00:00:00Z',
    startedAtIso: '2026-12-08T00:00:00Z',
    finishedAtIso: '2026-12-08T00:00:01Z',
    error: null,
    dispatchReceipt: null,
    keeperReactionEvidence: null,
    ...overrides,
  }
}

export function gqlScheduleWakeFromRest(
  raw: Record<string, unknown>,
  fallbackReceipt?: unknown,
  fallbackReaction?: unknown,
  fallbackIds?: { readonly scheduleId?: string; readonly scheduleInstanceId?: string },
): Record<string, unknown> {
  const receipt = raw.dispatch_receipt !== undefined ? raw.dispatch_receipt : fallbackReceipt
  const reaction = raw.keeper_reaction_evidence !== undefined ? raw.keeper_reaction_evidence : fallbackReaction
  return gqlScheduleWake({
    scheduleId: typeof raw.schedule_id === 'string' ? raw.schedule_id : (fallbackIds?.scheduleId ?? 'sched-1'),
    scheduleInstanceId: typeof raw.schedule_instance_id === 'string'
      ? raw.schedule_instance_id
      : (fallbackIds?.scheduleInstanceId ?? 'inst-1'),
    attemptId: typeof raw.attempt_id === 'string' ? raw.attempt_id : null,
    status: toUpperEnum(raw.status, 'SUCCEEDED'),
    settlementKind: typeof raw.settlement_kind === 'string' ? raw.settlement_kind.toUpperCase() : null,
    dueAtIso: isoFromPair(raw.due_at_iso, raw.due_at) ?? '2026-12-08T00:00:00Z',
    startedAtIso: isoFromPair(raw.started_at_iso, raw.started_at) ?? '2026-12-08T00:00:00Z',
    finishedAtIso: isoFromPair(raw.finished_at_iso, raw.finished_at),
    error: typeof raw.error === 'string' ? raw.error : null,
    dispatchReceipt: receiptFromRest(receipt),
    keeperReactionEvidence: reactionFromRest(reaction),
  })
}

export function gqlScheduleRequest(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    scheduleId: 'sched-1',
    scheduleInstanceId: 'inst-1',
    status: 'SCHEDULED',
    dueAtIso: '2026-12-08T00:00:00Z',
    nextDueAt: 1_796_688_000,
    nextDueAtIso: '2026-12-08T00:00:00Z',
    requestedAtIso: '2026-12-07T00:00:00Z',
    requestedBy: { actorId: 'operator', kind: 'HUMAN_OPERATOR' },
    createdAtIso: '2026-12-07T00:00:00Z',
    editedAtIso: null,
    expiresAt: null,
    expiresAtIso: null,
    cancelledAtIso: null,
    cancellation: null,
    recurrenceKind: 'one_shot',
    recurrenceSummary: '1회',
    recurrence: { __typename: 'ScheduleRecurrenceOneShot', oneShot: true },
    payloadKind: 'masc.keeper_wake',
    payloadKeeperName: 'sangsu',
    payloadTarget: 'keeper:sangsu',
    payloadSummary: 'Patrol',
    definition: {
      __typename: 'ScheduleKeeperWakeDefinition',
      keeperName: 'sangsu',
      message: 'Check status',
      title: 'Patrol',
      urgency: null,
      delivery: null,
      watch: null,
    },
    lastWake: null,
    keeperQueueEvidence: null,
    runnerHold: null,
    ...overrides,
  }
}

export function gqlScheduleRequestFromRest(raw: Record<string, unknown>): Record<string, unknown> {
  const scheduleId = typeof raw.schedule_id === 'string' ? raw.schedule_id : ''
  const scheduleInstanceId = typeof raw.schedule_instance_id === 'string' ? raw.schedule_instance_id : ''
  const actor = isRecord(raw.requested_by) ? raw.requested_by : null
  const cancellation = isRecord(raw.cancellation) ? raw.cancellation : null
  const canceller = isRecord(cancellation?.cancelled_by) ? cancellation.cancelled_by : null
  const rec = isRecord(raw.recurrence) ? raw.recurrence : null
  const recurrence = rec?.kind === 'interval'
    ? { __typename: 'ScheduleRecurrenceInterval', intervalSec: typeof rec.interval_sec === 'number' ? rec.interval_sec : 60 }
    : rec?.kind === 'daily'
      ? {
          __typename: 'ScheduleRecurrenceDaily',
          hour: typeof rec.hour === 'number' ? rec.hour : 0,
          minute: typeof rec.minute === 'number' ? rec.minute : 0,
          second: typeof rec.second === 'number' ? rec.second : 0,
          timezone: typeof rec.timezone === 'string' ? rec.timezone : 'UTC',
        }
      : rec?.kind === 'cron'
        ? {
            __typename: 'ScheduleRecurrenceCron',
            expression: typeof rec.expression === 'string' ? rec.expression : '* * * * *',
            timezone: typeof rec.timezone === 'string' ? rec.timezone : 'UTC',
          }
        : { __typename: 'ScheduleRecurrenceOneShot', oneShot: true }

  const payload = isRecord(raw.payload) ? raw.payload : null
  const body = isRecord(payload?.body) ? payload.body : null
  let definition: Record<string, unknown> = {
    __typename: 'ScheduleOpaquePayloadDefinition',
    kind: typeof payload?.kind === 'string' ? payload.kind : (typeof raw.payload_kind === 'string' ? raw.payload_kind : null),
  }
  if (payload?.kind === 'masc.keeper_wake' && body) {
    const runWatch = isRecord(body.until_github_run) ? body.until_github_run : null
    const checksWatch = isRecord(body.until_github_checks) ? body.until_github_checks : null
    const watch = runWatch
      ? {
          __typename: 'ScheduleGithubRunWatch',
          url: `https://github.com/${String(runWatch.repo)}/actions/runs/${String(runWatch.run_id)}${runWatch.run_attempt != null ? '/attempts/' + String(runWatch.run_attempt) : ''}`,
        }
      : checksWatch
        ? {
            __typename: 'ScheduleGithubChecksWatch',
            url: `https://github.com/${String(checksWatch.repo)}/commit/${String(checksWatch.sha)}`,
          }
        : null
    definition = {
      __typename: 'ScheduleKeeperWakeDefinition',
      keeperName: typeof body.keeper_name === 'string' ? body.keeper_name : '',
      message: typeof body.message === 'string' ? body.message : '',
      title: typeof body.title === 'string' ? body.title : null,
      urgency: typeof body.urgency === 'string' ? body.urgency.toUpperCase() : null,
      delivery: typeof body.delivery === 'string' ? body.delivery.toUpperCase() : null,
      watch,
    }
  } else if (payload?.kind === 'masc.lane_act' && body) {
    definition = {
      __typename: 'ScheduleLaneActDefinition',
      installationId: typeof body.installation_id === 'string' ? body.installation_id : '',
      actionJson: JSON.stringify(body.action ?? {}),
    }
  }

  const hold = isRecord(raw.runner_hold) ? raw.runner_hold : null
  const holdReasonRaw = isRecord(hold?.reason) ? hold.reason : null
  const runnerHold = hold && holdReasonRaw
    ? {
        observedAtIso: isoFromPair(hold.observed_at_iso, hold.observed_at) ?? '2026-12-08T00:00:00Z',
        reason: holdReasonRaw.kind === 'waiting_until'
          ? { __typename: 'ScheduleHoldWaitingUntil', untilIso: '2026-12-08T00:05:00Z' }
          : holdReasonRaw.kind === 'target_intake_fenced'
            ? { __typename: 'ScheduleHoldTargetIntakeFenced', target: 'keeper:sangsu' }
            : { __typename: 'ScheduleHoldPreviousOccurrenceUnconsumed', previousOccurrenceUnconsumed: true },
      }
    : null

  const queueEv = isRecord(raw.keeper_queue_evidence) ? raw.keeper_queue_evidence : null

  return {
    scheduleId,
    scheduleInstanceId,
    status: toUpperEnum(raw.status, 'SCHEDULED'),
    dueAtIso: isoFromPair(raw.due_at_iso, raw.due_at) ?? '',
    nextDueAt: typeof raw.next_due_at === 'number' ? raw.next_due_at : null,
    nextDueAtIso: isoFromPair(raw.next_due_at_iso, raw.next_due_at),
    requestedAtIso: isoFromPair(raw.requested_at_iso, raw.requested_at) ?? '',
    requestedBy: {
      actorId: typeof actor?.id === 'string' ? actor.id : '',
      kind: toUpperEnum(actor?.kind, 'HUMAN_OPERATOR'),
    },
    createdAtIso: isoFromPair(raw.created_at_iso, raw.created_at),
    editedAtIso: isoFromPair(raw.edited_at_iso, raw.edited_at),
    expiresAt: typeof raw.expires_at === 'number' ? raw.expires_at : null,
    expiresAtIso: isoFromPair(raw.expires_at_iso, raw.expires_at),
    cancelledAtIso: isoFromPair(raw.cancelled_at_iso, raw.cancelled_at),
    cancellation: cancellation
      ? {
          cancelledBy: { actorId: typeof canceller?.id === 'string' ? canceller.id : '' },
          reason: typeof cancellation.reason === 'string' ? cancellation.reason : '',
        }
      : null,
    recurrenceKind: typeof raw.recurrence_kind === 'string' ? raw.recurrence_kind : 'one_shot',
    recurrenceSummary: typeof raw.recurrence_summary === 'string'
      ? raw.recurrence_summary
      : (typeof raw.recurrence_kind === 'string' ? raw.recurrence_kind : ''),
    recurrence,
    payloadKind: typeof raw.payload_kind === 'string'
      ? raw.payload_kind
      : (typeof payload?.kind === 'string' ? payload.kind : null),
    payloadKeeperName: typeof raw.payload_keeper_name === 'string' ? raw.payload_keeper_name : null,
    payloadTarget: typeof raw.payload_target === 'string' ? raw.payload_target : null,
    payloadSummary: typeof raw.payload_summary === 'string' ? raw.payload_summary : null,
    definition,
    lastWake: isRecord(raw.last_wake)
      ? gqlScheduleWakeFromRest(raw.last_wake, raw.dispatch_receipt, raw.keeper_reaction_evidence, {
          scheduleId,
          scheduleInstanceId,
        })
      : null,
    keeperQueueEvidence: queueEv
      ? { status: toUpperEnum(queueEv.projection_status, 'NOT_FOUND') }
      : null,
    runnerHold,
  }
}

export function gqlScheduledAutomationPageData(
  requests: readonly Record<string, unknown>[] = [],
  overrides: Record<string, unknown> = {},
): { scheduledAutomation: Record<string, unknown> } {
  return {
    scheduledAutomation: {
      __typename: 'ScheduledAutomationPage',
      payloadTargetSelector: null,
      activeOnlySelector: true,
      pageCursor: null,
      requestCount: requests.length,
      truncated: false,
      nextCursor: null,
      keeperTargets: null,
      fsm: { activeCount: requests.length },
      counts: { due: 0 },
      wakeCounts: { succeeded: 0, failed: 0 },
      requests,
      ...overrides,
    },
  }
}

export function gqlScheduledAutomationDetailData(
  request: Record<string, unknown>,
  wakes: readonly Record<string, unknown>[] = [],
  priorWakes: readonly Record<string, unknown>[] = [],
  overrides: Record<string, unknown> = {},
): { scheduledAutomation: Record<string, unknown> } {
  return {
    scheduledAutomation: {
      __typename: 'ScheduledAutomationDetail',
      scheduleId: typeof request.scheduleId === 'string' ? request.scheduleId : 'sched-1',
      wakeRetentionPerSchedule: 10,
      request,
      wakes,
      priorWakes,
      ...overrides,
    },
  }
}

export function gqlScheduledAutomationUnavailableData(detail: string): { scheduledAutomation: Record<string, unknown> } {
  return {
    scheduledAutomation: {
      __typename: 'ScheduledAutomationUnavailable',
      detail,
    },
  }
}

export function gqlScheduledAutomationNotFoundData(scheduleId: string): { scheduledAutomation: Record<string, unknown> } {
  return {
    scheduledAutomation: {
      __typename: 'ScheduledAutomationNotFound',
      scheduleId,
    },
  }
}

export function gqlScheduledAutomationInvalidCursorData(detail: string): { scheduledAutomation: Record<string, unknown> } {
  return {
    scheduledAutomation: {
      __typename: 'ScheduledAutomationInvalidCursor',
      detail,
    },
  }
}

export function gqlDashboardGatePendingItem(
  overrides: Record<string, unknown> = {},
): Record<string, unknown> {
  return {
    approvalId: 'appr-1',
    keeperName: 'keeper-a',
    toolName: 'shell_exec',
    inputHash: 'a'.repeat(64),
    sequence: 1,
    requestedAt: 1_782_522_100,
    waitingSec: 30,
    turnId: null,
    taskId: null,
    goalId: null,
    origin: {
      turnRef: null,
      source: {
        __typename: 'DashboardGateOriginNoAdmittedSource',
        noAdmittedSource: true,
      },
    },
    continuationChannel: {
      __typename: 'DashboardGateChannelKeeper',
      keeperName: 'fixture-origin-recipient',
    },
    inputJson: '{}',
    inputPreview: '{}',
    summaryStatus: {
      __typename: 'DashboardGateSummaryNotRequested',
      notRequested: true,
    },
    exactAttempt: {
      __typename: 'DashboardGateExactAttemptUnbound',
      unbound: true,
    },
    summaryAttemptDisposition: {
      __typename: 'DashboardGateDispositionReady',
      ready: true,
    },
    phase: 'QUEUED',
    waitsForPerson: false,
    ...overrides,
  }
}

export function gqlDashboardGateResolvedItem(
  overrides: Record<string, unknown> = {},
): Record<string, unknown> {
  const decisionKind = overrides.decisionKind === 'REJECT' ? 'REJECT' : 'APPROVE'
  return {
    approvalId: 'appr-current',
    event: 'resolved',
    keeperName: 'keeper-a',
    toolName: 'fs_write',
    decision: decisionKind === 'APPROVE' ? 'approve' : 'reject:operator denied',
    decisionKind,
    decisionReason: decisionKind === 'APPROVE' ? null : 'operator denied',
    resolvedAt: 1_782_522_123,
    turnId: null,
    taskId: null,
    goalId: null,
    actor: 'operator',
    decisionSource: 'HUMAN_OPERATOR',
    summaryStatus: {
      __typename: 'DashboardGateSummaryNotRequested',
      notRequested: true,
    },
    exactAttempt: {
      __typename: 'DashboardGateExactAttemptUnbound',
      unbound: true,
    },
    ...overrides,
  }
}

export function gqlDashboardGateRule(
  overrides: Record<string, unknown> = {},
): Record<string, unknown> {
  return {
    ruleId: 'rule-1',
    keeperName: 'keeper-a',
    toolName: 'fs_write',
    requestFingerprint: 'a'.repeat(64),
    createdAt: 1_783_123_200,
    createdBy: 'operator',
    sourceApprovalId: 'appr-1',
    expiresAt: null,
    ...overrides,
  }
}

export function gqlDashboardGateHitl(
  overrides: Record<string, unknown> = {},
): Record<string, unknown> {
  return {
    gateMode: {
      __typename: 'DashboardGateModeReady',
      mode: 'MANUAL',
      configured: true,
    },
    externalGateMode: {
      __typename: 'DashboardGateModeReady',
      mode: 'MANUAL',
      configured: false,
    },
    judgeLane: {
      __typename: 'DashboardGateJudgeLaneAvailable',
      laneId: 'gate-judge',
      slots: ['judge'],
    },
    ...overrides,
  }
}

export function gqlDashboardGateData(
  overrides: {
    readonly generatedAt?: string
    readonly note?: string
    readonly approvalQueue?: Record<string, unknown>
    readonly recentResolved?: Record<string, unknown>
    readonly approvalRules?: Record<string, unknown>
    readonly hitl?: Record<string, unknown>
  } = {},
): { dashboardGate: Record<string, unknown> } {
  return {
    dashboardGate: {
      generatedAt: overrides.generatedAt ?? '2026-12-07T00:00:00Z',
      note: overrides.note ?? 'External effects use exact Always Allowed, Auto Judge, or nonblocking human HITL.',
      approvalQueue: overrides.approvalQueue ?? {
        __typename: 'DashboardGateApprovalQueueReady',
        items: [],
      },
      recentResolved: overrides.recentResolved ?? {
        __typename: 'DashboardGateRecentResolvedReady',
        items: [],
        page: {
          returned: 0,
          matched: 0,
          limit: 20,
          windowMinutes: 1440,
          truncated: false,
          scanExhausted: false,
        },
      },
      approvalRules: overrides.approvalRules ?? {
        __typename: 'DashboardGateApprovalRulesReady',
        rules: [],
      },
      hitl: overrides.hitl ?? gqlDashboardGateHitl(),
    },
  }
}

export function gqlDashboardGateQueueData(
  items: readonly Record<string, unknown>[] = [],
): { dashboardGate: Record<string, unknown> } {
  return {
    dashboardGate: {
      approvalQueue: {
        __typename: 'DashboardGateApprovalQueueReady',
        items,
      },
    },
  }
}

export function gqlDashboardGateQueueUnavailableData(
  operatorDetail: string,
  overrides: Record<string, unknown> = {},
): { dashboardGate: Record<string, unknown> } {
  return {
    dashboardGate: {
      approvalQueue: {
        __typename: 'DashboardGateApprovalQueueUnavailable',
        code: 'reset_required',
        title: 'Gate durable queue unavailable · runtime reset required',
        operatorDetail,
        severity: 'bad',
        icon: '!',
        ...overrides,
      },
    },
  }
}
