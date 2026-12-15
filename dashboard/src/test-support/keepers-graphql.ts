/**
 * Test helper for mocking Relay `KeepersApiRosterQuery`, `PulseDataKeepersQuery`,
 * `KeeperRosterNamesQuery`, and `KeepersApiTurnsQuery` responses from REST-shaped
 * `/api/v1/gate/keepers` and `/api/v1/keepers/turns` test fixtures.
 */

export function isKeepersRosterGqlUrl(url: string, init?: RequestInit): boolean {
  if (!url.includes('/graphql')) return false
  const asked = typeof init?.body === 'string' ? init.body : url
  return asked.includes('KeepersApiRosterQuery')
    || asked.includes('PulseDataKeepersQuery')
    || asked.includes('KeeperRosterNamesQuery')
}

export function isKeepersTurnsGqlUrl(url: string, init?: RequestInit): boolean {
  if (!url.includes('/graphql')) return false
  const asked = typeof init?.body === 'string' ? init.body : url
  return asked.includes('KeepersApiTurnsQuery')
}

export function parseKeepersGqlVariables(url: string, init?: RequestInit): Record<string, unknown> {
  if (typeof init?.body === 'string') {
    try {
      const parsed = JSON.parse(init.body) as { variables?: unknown }
      if (isRecord(parsed.variables)) return parsed.variables
    } catch {
      // fall through to URL search params
    }
  }
  const qIdx = url.indexOf('?')
  if (qIdx < 0) return {}
  const raw = new URLSearchParams(url.slice(qIdx + 1)).get('variables')
  if (!raw) return {}
  try {
    const parsed: unknown = JSON.parse(raw)
    return isRecord(parsed) ? parsed : {}
  } catch {
    return {}
  }
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function toOwnership(raw: Record<string, unknown>): { readonly kind: string; readonly ownerAccountId: string | null } {
  const ownership = raw.ownership
  if (isRecord(ownership)) {
    const k = String(ownership.kind ?? 'unknown').toLowerCase()
    if (k === 'operator') return { kind: 'OPERATOR', ownerAccountId: null }
    if (k === 'person') {
      const id = ownership.owner_account_id ?? ownership.ownerAccountId ?? ownership.owner_id ?? raw.owner_account_id ?? raw.owner_id ?? null
      return { kind: 'PERSON', ownerAccountId: typeof id === 'string' ? id : null }
    }
    return { kind: 'UNKNOWN', ownerAccountId: null }
  }
  const kindStr = String(ownership ?? raw.owner_kind ?? 'unknown').toLowerCase()
  if (kindStr === 'operator') return { kind: 'OPERATOR', ownerAccountId: null }
  if (kindStr === 'person') {
    const id = raw.owner_account_id ?? raw.owner_id ?? null
    return { kind: 'PERSON', ownerAccountId: typeof id === 'string' ? id : null }
  }
  return { kind: 'UNKNOWN', ownerAccountId: null }
}

function toAttention(raw: unknown): { readonly state: string; readonly summary: string | null } {
  if (!isRecord(raw)) return { state: 'CLEAR', summary: null }
  const state = String(raw.state ?? 'clear').toUpperCase()
  const mapped = state === 'RETRYING' || state === 'BLOCKED' ? state : 'CLEAR'
  return { state: mapped, summary: typeof raw.summary === 'string' ? raw.summary : null }
}

function toPortrait(raw: unknown): Record<string, unknown> {
  if (isRecord(raw) && raw.state === 'ready' && isRecord(raw.equipment)) {
    return {
      __typename: 'KeeperPortraitReady',
      equipment: {
        face: String(raw.equipment.face ?? ''),
        neck: String(raw.equipment.neck ?? ''),
        head: String(raw.equipment.head ?? ''),
        hand: String(raw.equipment.hand ?? ''),
        base: String(raw.equipment.base ?? ''),
        back: String(raw.equipment.back ?? ''),
      },
    }
  }
  return {
    __typename: 'KeeperPortraitUnavailable',
    reason: isRecord(raw) && typeof raw.reason === 'string' ? raw.reason : 'portrait unavailable',
  }
}

function toPathRest(raw: unknown): Record<string, unknown> {
  if (!isRecord(raw)) {
    return { status: 'SERVING', runtimeId: '', releaseAt: null, releaseBasis: null }
  }
  return {
    status: String(raw.status ?? 'serving').toUpperCase() === 'RESTING' ? 'RESTING' : 'SERVING',
    runtimeId: typeof raw.runtime_id === 'string' ? raw.runtime_id : '',
    releaseAt: typeof raw.release_at === 'number' ? raw.release_at : null,
    releaseBasis: typeof raw.release_basis === 'string' ? raw.release_basis : null,
  }
}

function toRecentTurns(raw: unknown): Record<string, unknown> | null {
  if (!isRecord(raw) || !Array.isArray(raw.slots)) return null
  return {
    knownSince: typeof raw.known_since === 'number' ? raw.known_since : 0,
    slots: raw.slots.map((s) => {
      const rec = isRecord(s) ? s : {}
      return {
        startsAt: typeof rec.starts_at === 'number' ? rec.starts_at : 0,
        ok: typeof rec.ok === 'number' ? rec.ok : 0,
        rested: typeof rec.rested === 'number' ? rec.rested : 0,
        failed: typeof rec.failed === 'number' ? rec.failed : 0,
        scheduled: typeof rec.scheduled === 'number' ? rec.scheduled : 0,
        reacted: typeof rec.reacted === 'number' ? rec.reacted : 0,
        chat: typeof rec.chat === 'number' ? rec.chat : 0,
        own: typeof rec.own === 'number' ? rec.own : 0,
        unknown: typeof rec.unknown === 'number' ? rec.unknown : 0,
      }
    }),
  }
}

function toContextProvenance(raw: unknown): string {
  const s = String(raw ?? 'unavailable').toUpperCase()
  return s === 'MEASURED' || s === 'ESTIMATED' ? s : 'UNAVAILABLE'
}

function toPreparationReq(raw: unknown): string {
  const s = String(raw ?? '').toUpperCase()
  if (s === 'RUNTIME_CHECK_REQUIRED' || s === 'SANDBOX_CHECK_REQUIRED' || s === 'DECLARATION_INVALID') return s
  return s
}

export function toGqlKeeperRosterRow(raw: unknown): Record<string, unknown> {
  const r = isRecord(raw) ? raw : {}
  const name = String(r.name ?? '')
  const group = typeof r.group === 'string' ? r.group : null
  const ownership = toOwnership(r)
  const portrait = toPortrait(r.portrait)
  const candleBalanceMilli = typeof r.candle_balance_milli === 'string'
    ? r.candle_balance_milli
    : typeof r.candle_balance_milli === 'number'
      ? String(r.candle_balance_milli)
      : null
  const candleAccountRevision = typeof r.candle_account_revision === 'string'
    ? r.candle_account_revision
    : typeof r.candle_account_revision === 'number'
      ? String(r.candle_account_revision)
      : null

  if (r.declaration_only === true) {
    return {
      __typename: 'KeeperRosterDeclared',
      name,
      group,
      ownership,
      status: typeof r.status === 'string' ? r.status : 'unbooted',
      phase: typeof r.phase === 'string' ? r.phase : 'offline',
      keepaliveRunning: r.keepalive_running === true,
      attention: toAttention(r.attention),
      preparationRequirements: Array.isArray(r.preparation_requirements)
        ? r.preparation_requirements.map(toPreparationReq)
        : [],
      portrait,
      candleBalanceMilli,
      candleAccountRevision,
    }
  }

  if (isRecord(r.effective_meta_error)) {
    const meta = isRecord(r.meta) ? r.meta : null
    return {
      __typename: 'KeeperRosterUnreadable',
      name,
      group,
      ownership,
      keepaliveRunning: r.keepalive_running === true,
      effectiveMetaError: {
        message: String(r.effective_meta_error.message ?? ''),
      },
      persistedMeta: meta ? { sandboxProfile: String(meta.sandbox_profile ?? '') } : null,
      persistedActivationMode: typeof r.activation_mode === 'string' ? r.activation_mode : null,
      portrait,
      candleBalanceMilli,
      candleAccountRevision,
    }
  }

  const meta = isRecord(r.meta) ? r.meta : null
  const lf = isRecord(r.last_failure) && typeof r.last_failure.cause === 'string'
    ? {
        cause: r.last_failure.cause,
        atUnix: typeof r.last_failure.at_unix === 'number' ? r.last_failure.at_unix : null,
      }
    : null
  const streak = isRecord(r.turn_failure_streak) && typeof r.turn_failure_streak.count === 'number'
    ? {
        count: r.turn_failure_streak.count,
        since: typeof r.turn_failure_streak.since === 'number' ? r.turn_failure_streak.since : null,
      }
    : null
  const laneObsJson = r.runtime_lane_observation !== undefined && r.runtime_lane_observation !== null
    ? (typeof r.runtime_lane_observation === 'string'
        ? r.runtime_lane_observation
        : JSON.stringify(r.runtime_lane_observation))
    : null

  return {
    __typename: 'KeeperRosterReady',
    name,
    group,
    ownership,
    meta: {
      sandboxProfile: meta && typeof meta.sandbox_profile === 'string' ? meta.sandbox_profile : '',
    },
    status: typeof r.status === 'string' ? r.status : 'unknown',
    phase: typeof r.phase === 'string' ? r.phase : 'idle',
    health: typeof r.health === 'string' ? r.health : 'unknown',
    paused: r.paused === true,
    keepaliveRunning: r.keepalive_running === true,
    activationMode: typeof r.activation_mode === 'string' ? r.activation_mode : 'manual',
    runtimeId: typeof r.runtime_id === 'string' ? r.runtime_id : 'unassigned',
    context: {
      contextRatio: typeof r.context_ratio === 'number' ? r.context_ratio : null,
      contextTokens: typeof r.context_tokens === 'number' ? r.context_tokens : null,
      contextMax: typeof r.context_max === 'number' ? r.context_max : null,
      provenance: toContextProvenance(r.context_provenance),
      estimatedContextRatio: typeof r.estimated_context_ratio === 'number' ? r.estimated_context_ratio : null,
      metricsUnavailableReason: typeof r.context_metrics_unavailable_reason === 'string' ? r.context_metrics_unavailable_reason : null,
    },
    attention: toAttention(r.attention),
    runtimeBlockerSummary: typeof r.runtime_blocker_summary === 'string' ? r.runtime_blocker_summary : null,
    runtimeBlockerSignature: typeof r.runtime_blocker_signature === 'string' ? r.runtime_blocker_signature : null,
    runtimePathRest: toPathRest(r.runtime_path_rest),
    operatorDisposition: typeof r.operator_disposition === 'string' ? r.operator_disposition : null,
    operatorDispositionReason: typeof r.operator_disposition_reason === 'string' ? r.operator_disposition_reason : null,
    failingSince: typeof r.failing_since === 'number' ? r.failing_since : null,
    nextAction: typeof r.next_action === 'string' ? r.next_action : null,
    turnFailureStreak: streak,
    runtimeLaneObservationJson: laneObsJson,
    lastFailure: lf,
    recentTurns: toRecentTurns(r.recent_turns),
    portrait,
    candleBalanceMilli,
    candleAccountRevision,
  }
}

function toCandleProjection(raw: Record<string, unknown>): Record<string, unknown> | null {
  if (!Object.hasOwn(raw, 'candle') || raw.candle === null || raw.candle === undefined) return null
  const c = isRecord(raw.candle) ? raw.candle : {}
  const status = typeof c.status === 'string' ? c.status : 'off'
  if (status === 'ready') return { __typename: 'KeeperCandleReady', status }
  if (status === 'disabled') return { __typename: 'KeeperCandleDisabled', status }
  return { __typename: 'KeeperCandleOff', status }
}

export function makeKeepersRosterGqlEnvelope(restPayload: Record<string, unknown>) {
  const list = Array.isArray(restPayload.keepers) ? restPayload.keepers : []
  const keepers = list.map(toGqlKeeperRosterRow)
  return {
    data: {
      keepers: {
        observerInstanceId: typeof restPayload.observer_instance_id === 'string' ? restPayload.observer_instance_id : '',
        total: typeof restPayload.total === 'number' ? restPayload.total : keepers.length,
        limit: typeof restPayload.limit === 'number' ? restPayload.limit : 200,
        truncated: restPayload.truncated === true,
        offset: typeof restPayload.offset === 'number' ? restPayload.offset : null,
        nextOffset: typeof restPayload.next_offset === 'number' ? restPayload.next_offset : null,
        rosterRevision: typeof restPayload.roster_revision === 'string' ? restPayload.roster_revision : null,
        candle: toCandleProjection(restPayload),
        keepers,
      },
    },
  }
}

function toWaiting(raw: unknown): Record<string, unknown> | null {
  if (!isRecord(raw)) return null
  const state = String(raw.state ?? 'idle').toUpperCase()
  const sourcesObj = isRecord(raw.sources) ? raw.sources : {}
  const sources = Object.entries(sourcesObj).map(([source, count]) => ({
    source,
    count: typeof count === 'number' ? count : 0,
  }))
  const heads = Array.isArray(raw.waiting_heads)
    ? raw.waiting_heads.map((h) => {
        const rec = isRecord(h) ? h : {}
        return {
          source: String(rec.source ?? ''),
          what: String(rec.what ?? ''),
          dueAt: typeof rec.due_at === 'number' ? rec.due_at : null,
          nextAction: String(rec.next_action ?? ''),
        }
      })
    : []
  return {
    state,
    waitingCount: typeof raw.waiting_count === 'number' ? raw.waiting_count : 0,
    stateHoldingCount: typeof raw.state_holding_count === 'number'
      ? raw.state_holding_count
      : (typeof raw.waiting_count === 'number' ? raw.waiting_count : 0),
    sources,
    dueAt: typeof raw.due_at === 'number' ? raw.due_at : null,
    waitingHeads: heads,
  }
}

function toOpenActivity(raw: unknown): Record<string, unknown> | null {
  if (!isRecord(raw)) return null
  if (raw.kind === 'response') {
    let channel = 'NO_CONTENT'
    let prefill: { readonly processedTokens: number; readonly totalTokens: number } | null = null
    if (isRecord(raw.prefill)) {
      channel = 'PREFILL'
      prefill = {
        processedTokens: typeof raw.prefill.processed_tokens === 'number' ? raw.prefill.processed_tokens : 0,
        totalTokens: typeof raw.prefill.total_tokens === 'number' ? raw.prefill.total_tokens : 0,
      }
    } else if (raw.channel === 'thinking') {
      channel = 'THINKING'
    } else if (raw.channel === 'text') {
      channel = 'TEXT'
    }
    return {
      __typename: 'KeeperTurnOpenResponse',
      channel,
      prefill,
      startedAtUnix: typeof raw.started_at_unix === 'number' ? raw.started_at_unix : 0,
      sinceUnix: typeof raw.since_unix === 'number' ? raw.since_unix : 0,
    }
  }
  if (raw.kind === 'tool') {
    return {
      __typename: 'KeeperTurnOpenTool',
      toolUseId: typeof raw.tool_use_id === 'string' ? raw.tool_use_id : null,
      name: String(raw.name ?? ''),
      stage: String(raw.stage ?? 'executing').toUpperCase(),
      startedAtUnix: typeof raw.started_at_unix === 'number' ? raw.started_at_unix : 0,
      sinceUnix: typeof raw.since_unix === 'number' ? raw.since_unix : 0,
      cohort: isRecord(raw.cohort)
        ? {
            batchIndex: typeof raw.cohort.batch_index === 'number' ? raw.cohort.batch_index : 0,
            batchSize: typeof raw.cohort.batch_size === 'number' ? raw.cohort.batch_size : 1,
            concurrent: raw.cohort.concurrent === true,
          }
        : null,
      reach: typeof raw.reach === 'string' ? raw.reach : null,
    }
  }
  return null
}

function toTurnPreview(raw: unknown): Record<string, unknown> | null {
  if (!isRecord(raw)) return null
  const prep = isRecord(raw.preparation)
    ? {
        phase: String(raw.preparation.phase ?? 'context').toUpperCase(),
        startedAtUnix: typeof raw.preparation.started_at_unix === 'number' ? raw.preparation.started_at_unix : 0,
        state: String(raw.preparation.state ?? 'active').toUpperCase(),
      }
    : null
  const workContext = isRecord(raw.work_context)
    ? {
        taskId: typeof raw.work_context.task_id === 'string' ? raw.work_context.task_id : null,
        startReasons: Array.isArray(raw.work_context.start_reasons)
          ? raw.work_context.start_reasons.map(String)
          : [],
      }
    : null
  const activityRaw = String(raw.activity ?? 'preparing').toUpperCase()
  const activity = activityRaw === 'TOOL'
    ? 'TOOL_OBSERVED'
    : activityRaw === 'STREAMING'
      ? 'RECEIVING_RESPONSE'
      : activityRaw === 'AWAITING'
        ? 'AWAITING_RESPONSE'
        : activityRaw
  return {
    statusText: typeof raw.status_text === 'string' ? raw.status_text : '',
    runtimeId: typeof raw.runtime_id === 'string' ? raw.runtime_id : null,
    activity,
    openActivities: Array.isArray(raw.open_activities)
      ? raw.open_activities.map(toOpenActivity).filter((x): x is Record<string, unknown> => x !== null)
      : [],
    textTail: typeof raw.text_tail === 'string' ? raw.text_tail : '',
    lastTool: typeof raw.last_tool === 'string' ? raw.last_tool : null,
    lastFailure: typeof raw.last_failure === 'string' ? raw.last_failure : null,
    updatedAtUnix: typeof raw.updated_at_unix === 'number' ? raw.updated_at_unix : 0,
    revision: typeof raw.revision === 'number' ? raw.revision : 1,
    preparation: prep,
    workContext,
  }
}

export function makeKeepersTurnsGqlEnvelope(restPayload: Record<string, unknown>) {
  const list = Array.isArray(restPayload.keepers) ? restPayload.keepers : []
  const waitingErrors = Array.isArray(restPayload.waiting_errors)
    ? restPayload.waiting_errors.map((e) => {
        const rec = isRecord(e) ? e : {}
        return {
          source: String(rec.source ?? ''),
          waitingOn: String(rec.waiting_on ?? ''),
          what: String(rec.what ?? ''),
          wakeProducer: String(rec.wake_producer ?? ''),
          nextAction: String(rec.next_action ?? ''),
        }
      })
    : []
  const keepers = list.map((raw) => {
    const r = isRecord(raw) ? raw : {}
    const keeperName = String(r.keeper_name ?? r.name ?? '')
    const turn = 'active_turn' in r ? r.active_turn : r.turn
    const waiting = toWaiting(r.waiting)
    if (r.status === 'ok' && (turn === null || turn === undefined || isRecord(turn))) {
      let gqlTurn: Record<string, unknown> | null = null
      if (isRecord(turn)) {
        const laneRaw = String(turn.lane ?? 'chat_operation').toUpperCase()
        const lane = laneRaw === 'CHAT' || laneRaw === 'MAIN' ? 'CHAT_OPERATION' : laneRaw
        gqlTurn = {
          lane,
          turnRef: typeof turn.turn_ref === 'string' ? turn.turn_ref : null,
          startedAtUnix: typeof turn.started_at_unix === 'number'
            ? turn.started_at_unix
            : (typeof turn.started_at === 'number' ? turn.started_at : 0),
          interruptToken: typeof turn.interrupt_token === 'string' ? turn.interrupt_token : '',
          ownerKey: typeof turn.owner_key === 'string' ? turn.owner_key : '',
          previewObservedThrough: typeof turn.preview_observed_through === 'number' ? turn.preview_observed_through : 0,
          preview: toTurnPreview(turn.preview),
        }
      }
      return {
        __typename: 'KeeperTurnReady',
        keeperName,
        chatControlToken: typeof r.chat_control_token === 'string' ? r.chat_control_token : '',
        turn: gqlTurn,
        waiting,
      }
    }
    return {
      __typename: 'KeeperTurnUnavailable',
      keeperName,
      detail: typeof r.detail === 'string' ? r.detail : 'unavailable',
      waiting,
    }
  })
  return {
    data: {
      keeperTurns: {
        observerInstanceId: typeof restPayload.observer_instance_id === 'string' ? restPayload.observer_instance_id : '',
        waitingErrors,
        keepers,
      },
    },
  }
}
