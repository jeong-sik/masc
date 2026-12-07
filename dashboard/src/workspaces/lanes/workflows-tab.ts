import { html } from '../../lib/html'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { graphql, readInlineData } from 'relay-runtime'
import { RefreshButton } from '../../components/primitives/refresh-button'
import type { WorkflowsTabGoal_goal$key } from '../../__generated__/WorkflowsTabGoal_goal.graphql'
import type { WorkflowsTabPlanningQuery } from '../../__generated__/WorkflowsTabPlanningQuery.graphql'
import {
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  canWriteWorkspaceContent,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import {
  extractObserverTopics,
  markViewSynced,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resourceCache, type FetchReason } from '../../core/resource-cache'
import { apiGet, apiMutate, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import {
  expectOptionalArrayField,
  expectOptionalRecordArrayField,
  expectWireRecord,
} from '../../lib/wire-decode'
import { entityPath, keeperPath, ROUTE } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import {
  NO_FLEET_TURN_PREVIEWS,
  retainFleetTurnPreview,
  withObservedTurn,
  type FleetTurnPreviews,
} from '../keepers/fleet-turn-previews'
import {
  loadKeeperRoster,
  parseKeeperTurnPreviewEvent,
  readKeeperRosterSources,
} from '../keepers/keepers-api'
import { readLaneAddons } from '../runtime/addon-address'
import { rackOf, type RackLamp, type RackModule } from '../runtime/addon-rack'
import {
  decodeSubscriptionConfig,
  saveRequest,
  subscriptionState,
  SUBSCRIPTIONS_PATH,
  withSubscriptionWake,
  type LaneSubscription,
  type SubscriptionConfig,
} from '../runtime/addon-subscriptions'
import {
  LANE_ADDONS_CACHE_KEY,
  type LaneAddonAskRow,
  type LaneAddonAsksResponse,
  type LaneAddonsPayload,
} from '../runtime/types'
import {
  decodeSchedulesResponse,
  runStatus,
  scheduleKey,
  schedulePagePath,
  scheduleStatus,
  scheduleTime,
  type ScheduleProjection,
  type ScheduleRow,
} from '../work/schedule-observation'
import { mapRelayGoalToItem, relayGoalStoreUnavailableError } from '../work/planning-relay'
import { executionKey, loadTaskSources, type ExecutionTasks } from '../work/task-sources'
import {
  goalPhaseLabel,
  goalPhaseTone,
  type GoalItem,
  type TaskItem,
} from '../work/types'
import type { WorkspaceViewProps } from '../types'
import { LanesComposer } from './lanes-composer'
import { buildWorkflowLanes, type LaneKeeperNode, type WorkflowLaneCard } from './lanes-model'
import './lanes.css'

const SCHEDULES_CACHE_KEY = 'lanes:schedules'
const SUBSCRIPTIONS_CACHE_KEY = 'runtime:lane-subscriptions'
const ASKS_CACHE_KEY = 'runtime:lane-addons-asks'
const GOALS_CACHE_KEY = 'lanes:goals'

const RELEVANT_TOPICS = new Set([
  'lane_addons',
  'lane_addon',
  'lane_addon_asks_changed',
  'lanes',
  'schedule',
  'schedules',
  'scheduled_automation',
  'keeper',
  'keepers',
  'keeper_turn',
  'task',
  'tasks',
  'task_updated',
  'execution_snapshot',
  'goal',
  'goals',
  'goal_updated',
  'goal_projection_changed',
  'planning',
  'verification',
  'verification_requests',
  'dataset_invalidation',
])

const EMPTY_ASKS: readonly LaneAddonAskRow[] = []
const EMPTY_SCHEDULES: readonly ScheduleRow[] = []
const EMPTY_GOALS: readonly GoalItem[] = []
const EMPTY_TASKS: readonly TaskItem[] = []

const LAMP_TEXT: Readonly<Record<RackLamp, string>> = {
  on: '켜짐',
  busy: '바뀌는 중',
  off: '꺼짐',
  trouble: '문제',
}

const LAMP_TONE: Readonly<Record<RackLamp, 'ok' | 'info' | 'idle' | 'err'>> = {
  on: 'ok',
  busy: 'info',
  off: 'idle',
  trouble: 'err',
}

function decodeLaneAddonAsksPayload(raw: unknown): LaneAddonAsksResponse {
  const ctx = 'GET /api/v1/lane-addons/asks'
  const rec = expectWireRecord(raw, ctx)
  const rawAsks = expectOptionalArrayField<unknown>(rec, 'asks', ctx)
  const asks = rawAsks.map((ask, idx) => {
    const askRec = expectWireRecord(ask, `${ctx} asks[${idx}]`)
    const questions = expectOptionalRecordArrayField<LaneAddonAskRow['questions'][number]>(
      askRec,
      'questions',
      `${ctx} asks[${idx}]`,
    )
    return { ...(askRec as unknown as LaneAddonAskRow), questions }
  })
  return { ...(rec as unknown as LaneAddonAsksResponse), asks }
}

interface DecodedGoalsPayload {
  readonly goals: readonly GoalItem[]
  readonly rejectedCount: number
}

const workflowsTabGoalFragment = graphql`
  fragment WorkflowsTabGoal_goal on Goal @inline {
    goalId
    criterionRevision
    title
    measure {
      __typename
      ... on GoalCountMeasure {
        noun
        total
      }
      ... on GoalQuantityMeasure {
        unit
        direction
        target
      }
      ... on GoalDoneWhenMeasure {
        condition
      }
    }
    procedure
    dueDate
    priority
    phase {
      kind
      resumePhase
    }
    lastReviewNote
    createdAt
    updatedAt
    criterionReview {
      state
      reason
      detail
    }
    verification {
      __typename
      ... on GoalVerificationLedgerError {
        detail
      }
      ... on GoalVerificationRecord {
        goalId
        completion {
          __typename
          ... on GoalCompletionIdle {
            idle
          }
          ... on GoalProofPending {
            requestId
            requestedAt
            criterion {
              revision
              title
              procedure
              measure {
                __typename
                ... on GoalCountMeasure { noun total }
                ... on GoalQuantityMeasure { unit direction target }
                ... on GoalDoneWhenMeasure { condition }
              }
            }
          }
          ... on GoalProofProven {
            verdict {
              requestId
              verificationRunId
              actor
              evidence
              recordedAt
              criterion {
                revision
                title
                procedure
                measure {
                  __typename
                  ... on GoalCountMeasure { noun total }
                  ... on GoalQuantityMeasure { unit direction target }
                  ... on GoalDoneWhenMeasure { condition }
                }
              }
            }
            timing {
              stage
              creationToProofSeconds
              proofToConfirmationSeconds
              provenAt
            }
          }
          ... on GoalProofRefuted {
            reason
            verdict {
              requestId
              verificationRunId
              actor
              evidence
              recordedAt
              criterion {
                revision
                title
                procedure
                measure {
                  __typename
                  ... on GoalCountMeasure { noun total }
                  ... on GoalQuantityMeasure { unit direction target }
                  ... on GoalDoneWhenMeasure { condition }
                }
              }
            }
          }
          ... on GoalHumanConfirmed {
            operatorId
            confirmedAt
            verdict {
              requestId
              verificationRunId
              actor
              evidence
              recordedAt
              criterion {
                revision
                title
                procedure
                measure {
                  __typename
                  ... on GoalCountMeasure { noun total }
                  ... on GoalQuantityMeasure { unit direction target }
                  ... on GoalDoneWhenMeasure { condition }
                }
              }
            }
            timing {
              stage
              creationToProofSeconds
              proofToConfirmationSeconds
              provenAt
            }
          }
          ... on GoalStaleCriterion {
            historicalCompletion {
              __typename
              ... on GoalProofPending {
                requestId
                requestedAt
                criterion {
                  revision
                  title
                  procedure
                  measure {
                    __typename
                    ... on GoalCountMeasure { noun total }
                    ... on GoalQuantityMeasure { unit direction target }
                    ... on GoalDoneWhenMeasure { condition }
                  }
                }
              }
              ... on GoalProofProven {
                verdict {
                  requestId
                  verificationRunId
                  actor
                  evidence
                  recordedAt
                  criterion {
                    revision
                    title
                    procedure
                    measure {
                      __typename
                      ... on GoalCountMeasure { noun total }
                      ... on GoalQuantityMeasure { unit direction target }
                      ... on GoalDoneWhenMeasure { condition }
                    }
                  }
                }
              }
              ... on GoalProofRefuted {
                reason
                verdict {
                  requestId
                  verificationRunId
                  actor
                  evidence
                  recordedAt
                  criterion {
                    revision
                    title
                    procedure
                    measure {
                      __typename
                      ... on GoalCountMeasure { noun total }
                      ... on GoalQuantityMeasure { unit direction target }
                      ... on GoalDoneWhenMeasure { condition }
                    }
                  }
                }
              }
              ... on GoalHumanConfirmed {
                operatorId
                confirmedAt
                verdict {
                  requestId
                  verificationRunId
                  actor
                  evidence
                  recordedAt
                  criterion {
                    revision
                    title
                    procedure
                    measure {
                      __typename
                      ... on GoalCountMeasure { noun total }
                      ... on GoalQuantityMeasure { unit direction target }
                      ... on GoalDoneWhenMeasure { condition }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
`

const workflowsTabPlanningQuery = graphql`
  query WorkflowsTabPlanningQuery {
    planning {
      __typename
      ... on PlanningSnapshot {
        goals {
          ...WorkflowsTabGoal_goal
        }
      }
      ... on GoalStoreUnavailable {
        reason
        field
        file
        mirror {
          status
          goalCount
        }
        resetStep
      }
    }
  }
`

async function fetchWorkflowsGoals(signal: AbortSignal): Promise<Result<DecodedGoalsPayload, ApiError>> {
  const res = await fetchRelayQuery<WorkflowsTabPlanningQuery>(workflowsTabPlanningQuery, {}, { signal })
  if (!res.ok) return res
  const planning = res.value.planning
  try {
    if (planning.__typename === 'GoalStoreUnavailable') {
      const cause = relayGoalStoreUnavailableError(planning)
      return err({
        kind: 'decode',
        status: 200,
        code: 'goal_store_unavailable',
        message: cause.message,
        retryable: false,
        cause,
      })
    }
    if (planning.__typename !== 'PlanningSnapshot') {
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_planning_union',
        message: '응답에서 목표 목록을 확인할 수 없습니다.',
        retryable: false,
      })
    }
    const goals: GoalItem[] = []
    let rejectedCount = 0
    for (const ref of planning.goals) {
      try {
        goals.push(mapRelayGoalToItem(readInlineData<WorkflowsTabGoal_goal$key>(workflowsTabGoalFragment, ref)))
      } catch {
        rejectedCount += 1
      }
    }
    return ok({ goals, rejectedCount })
  } catch (cause) {
    const message = cause instanceof Error ? cause.message : '응답에서 목표 목록을 확인할 수 없습니다.'
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message,
      retryable: false,
      cause,
    })
  }
}

function scheduleTitle(row: ScheduleRow): string {
  if (row.definition?.kind === 'keeper') {
    return row.definition.title?.trim() || `${row.definition.keeper} 깨우기`
  }
  if (row.definition?.kind === 'lane') {
    return `Lane 실행 · ${row.definition.installation}`
  }
  return row.summary ?? row.scheduleId
}

function scheduleRepeatText(row: ScheduleRow): string {
  const repeat = row.repeat
  if (!repeat) return row.recurrence ?? '예약'
  switch (repeat.kind) {
    case 'one_shot':
      return '1회'
    case 'interval':
      return repeat.seconds % 60 === 0
        ? `매 ${repeat.seconds / 60}분`
        : `매 ${repeat.seconds}초`
    case 'daily':
      return `매일 ${String(repeat.hour).padStart(2, '0')}:${String(repeat.minute).padStart(2, '0')}`
    case 'cron':
      return `cron ${repeat.expression}`
  }
}

function keeperTone(node: LaneKeeperNode): 'info' | 'bad' | 'warn' | 'idle' {
  if (node.failing) return 'bad'
  if (node.running) return 'info'
  if (node.resting) return 'warn'
  return 'idle'
}

function keeperStatusText(node: LaneKeeperNode): string {
  if (node.failing) return '오류'
  if (node.running) return '실행 중'
  if (node.resting) return '휴식'
  if (node.roster === null) return '미등록'
  return node.roster.paused ? '일시정지' : '대기'
}

export function WorkflowsTab(props: WorkspaceViewProps) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const isMember = canAccessMemberWorkspace(session)
  const isAdmin = canAccessAdmin(session)
  const canWrite = canWriteWorkspaceContent(session)
  const mountedRef = useRef(true)
  const savingWakeOwnerRef = useRef<symbol | null>(null)

  const [turnPreviews, setTurnPreviews] = useState<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
  const [savingWake, setSavingWake] = useState(false)
  const [composerInit, setComposerInit] = useState<{ keeper?: string; goalId?: string } | null>(null)

  const loadAll = useCallback(async (
    reason: FetchReason,
    subscriptionsReason: FetchReason | null = reason === 'sse' ? null : reason,
  ) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    await Promise.allSettled([
      readLaneAddons(reason),
      resourceCache.fetch<LaneAddonAsksResponse>(
        ASKS_CACHE_KEY,
        (signal) =>
          apiGet<LaneAddonAsksResponse>('/api/v1/lane-addons/asks', {
            signal,
            decode: decodeLaneAddonAsksPayload,
          }),
        { ttlMs: 15_000, topics: ['lane_addon', 'lane_addon_asks_changed'], reason },
      ),
      // Match AddonsTab: reading the whole subscription configuration is admin-only and
      // syncs reader cursors under the subscription lock, so skip it on SSE ticks.
      subscriptionsReason !== null && canAccessAdmin(authSession.peek())
        ? resourceCache.fetch<SubscriptionConfig>(
            SUBSCRIPTIONS_CACHE_KEY,
            (signal) =>
              apiMutate<SubscriptionConfig>(
                'POST',
                SUBSCRIPTIONS_PATH,
                { operation: 'inspect' },
                { signal, decode: decodeSubscriptionConfig },
              ),
            { ttlMs: 15_000, topics: [], reason: subscriptionsReason },
          )
        : Promise.resolve(),
      resourceCache.fetch<ScheduleProjection>(
        SCHEDULES_CACHE_KEY,
        (signal) =>
          apiGet<ScheduleProjection>(schedulePagePath(true, ''), {
            signal,
            decode: decodeSchedulesResponse,
          }),
        { ttlMs: 10_000, topics: ['schedules', 'scheduled_automation'], reason },
      ),
      resourceCache.fetch<DecodedGoalsPayload>(
        GOALS_CACHE_KEY,
        (signal) => fetchWorkflowsGoals(signal),
        { ttlMs: 10_000, topics: ['goal', 'goals', 'goal_updated', 'goal_projection_changed', 'planning'], reason },
      ),
      loadTaskSources(reason),
      loadKeeperRoster(reason),
    ])
    if (mountedRef.current && isEpochCurrent(startEpoch)) markViewSynced()
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    setTurnPreviews(NO_FLEET_TURN_PREVIEWS)
    setComposerInit(null)
    savingWakeOwnerRef.current = null
    setSavingWake(false)
    if (!isMember) return
    void loadAll('mount')

    let timer: ReturnType<typeof setTimeout> | null = null
    let pendingFullResync = false
    const scheduleRefresh = (fullResync = false) => {
      if (fullResync) pendingFullResync = true
      if (timer !== null) return
      timer = setTimeout(() => {
        timer = null
        const resync = pendingFullResync
        pendingFullResync = false
        if (isEpochCurrent(epoch)) {
          void loadAll(resync ? 'manual' : 'sse', resync ? 'manual' : null)
        }
      }, 250)
    }

    const unsubFrame = subscribeObserverFrames((frame) => {
      if (!isEpochCurrent(epoch)) return
      const previewEvent = parseKeeperTurnPreviewEvent(frame.event, frame.data)
      if (previewEvent !== null) {
        setTurnPreviews((prev) =>
          retainFleetTurnPreview(prev, previewEvent.keeperName, {
            ownerKey: previewEvent.ownerKey,
            preview: previewEvent.preview,
            live: true,
            receivedAt: Date.now(),
          }),
        )
        return
      }
      const topics = extractObserverTopics(frame)
      if (topics.some((t) => RELEVANT_TOPICS.has(t))) scheduleRefresh(false)
    })
    const unsubReconnect = subscribeObserverReconnect(() => scheduleRefresh(true))
    const unsubResync = subscribeObserverResync(() => scheduleRefresh(true))
    return () => {
      unsubFrame()
      unsubReconnect()
      unsubResync()
      if (timer !== null) clearTimeout(timer)
    }
  }, [epoch, isMember, loadAll])

  const addonsObs = resourceCache.observe<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const asksObs = resourceCache.observe<LaneAddonAsksResponse>(ASKS_CACHE_KEY).value
  const subsObs = resourceCache.observe<SubscriptionConfig>(SUBSCRIPTIONS_CACHE_KEY).value
  const schedObs = resourceCache.observe<ScheduleProjection>(SCHEDULES_CACHE_KEY).value
  const goalsObs = resourceCache.observe<DecodedGoalsPayload>(GOALS_CACHE_KEY).value
  const execTasksObs = resourceCache.observe<ExecutionTasks>(executionKey).value
  const { roster: listingObs, turns: turnsObs } = readKeeperRosterSources()

  const mergedKeepers = useMemo(() => {
    if (listingObs.kind !== 'value') return []
    const turnMap = turnsObs.kind === 'value' ? turnsObs.data : null
    return listingObs.data.rows.map((keeper) => {
      const turn = turnMap?.get(keeper.name)
      const withTurn = turn
        ? {
            ...keeper,
            active_turn: turn.active,
            chat_control_token: turn.chat_control_token,
            waiting_summary: turn.waiting,
          }
        : keeper
      return withObservedTurn(withTurn, turnPreviews.get(keeper.name))
    })
  }, [listingObs, turnsObs, turnPreviews])

  const rack = useMemo(
    () => (addonsObs.kind === 'value' ? rackOf(addonsObs.data, asksObs.kind === 'value' ? (asksObs.data.asks ?? EMPTY_ASKS) : EMPTY_ASKS) : null),
    [addonsObs, asksObs],
  )
  const subConfig = isAdmin && subsObs.kind === 'value' ? subsObs.data : null
  const schedules = schedObs.kind === 'value' && schedObs.data.state === 'available' ? schedObs.data.rows : EMPTY_SCHEDULES
  const goals = goalsObs.kind === 'value' ? goalsObs.data.goals : EMPTY_GOALS
  const rejectedGoalCount = goalsObs.kind === 'value' ? goalsObs.data.rejectedCount : 0
  const tasks: readonly TaskItem[] = execTasksObs.kind === 'value' ? execTasksObs.data.tasks : EMPTY_TASKS

  const anyInitialLoading =
    addonsObs.kind === 'loading'
    || schedObs.kind === 'loading'
    || goalsObs.kind === 'loading'
    || execTasksObs.kind === 'loading'
    || listingObs.kind === 'loading'
  const goalsKnown = goalsObs.kind === 'value' && rejectedGoalCount === 0

  const sourceWarnings: string[] = []
  if (addonsObs.kind === 'failed') sourceWarnings.push(`Add-on 목록: ${addonsObs.error.message}`)
  if (asksObs.kind === 'failed') sourceWarnings.push(`Add-on 질문: ${asksObs.error.message}`)
  if (isAdmin && subsObs.kind === 'failed') sourceWarnings.push(`구독 설정: ${subsObs.error.message}`)
  if (schedObs.kind === 'failed') sourceWarnings.push(`예약 원장: ${schedObs.error.message}`)
  else if (schedObs.kind === 'value' && schedObs.data.state === 'unavailable') {
    sourceWarnings.push(`예약 원장: ${schedObs.data.reason}`)
  }
  if (goalsObs.kind === 'failed') sourceWarnings.push(`Goal 목록: ${goalsObs.error.message}`)
  else if (rejectedGoalCount > 0) sourceWarnings.push(`Goal ${rejectedGoalCount}건을 형식 불일치로 제외했습니다.`)
  if (execTasksObs.kind === 'failed') sourceWarnings.push(`Task 목록: ${execTasksObs.error.message}`)
  if (listingObs.kind === 'failed') sourceWarnings.push(`Keeper 목록: ${listingObs.error.message}`)

  const snapshot = useMemo(
    () =>
      buildWorkflowLanes({
        schedules,
        rack,
        subscriptions: subConfig,
        keepers: mergedKeepers,
        goals,
        tasks,
      }),
    [schedules, rack, subConfig, mergedKeepers, goals, tasks],
  )

  const refreshAfterMutation = useCallback(() => {
    resourceCache.invalidateKey(SUBSCRIPTIONS_CACHE_KEY)
    resourceCache.invalidateTopic('schedules')
    resourceCache.invalidateTopic('tasks')
    resourceCache.invalidateTopic('goal')
    return loadAll('manual', 'manual')
  }, [loadAll])

  const handleToggleWake = useCallback(
    async (sub: LaneSubscription, nextWake: boolean) => {
      if (!subConfig || !canAccessAdmin(authSession.peek()) || savingWakeOwnerRef.current !== null) return
      const startEpoch = currentSessionEpoch()
      const owner = Symbol('lanes-wake-toggle')
      savingWakeOwnerRef.current = owner
      const stillActive = () =>
        mountedRef.current && savingWakeOwnerRef.current === owner && isEpochCurrent(startEpoch)
      setSavingWake(true)
      try {
        const next = withSubscriptionWake(subConfig, sub, nextWake)
        const res = await apiMutate<SubscriptionConfig>(
          'POST',
          SUBSCRIPTIONS_PATH,
          saveRequest(subConfig, next),
          { decode: decodeSubscriptionConfig },
        )
        if (!isEpochCurrent(startEpoch) || !mountedRef.current) return
        // Re-read subscription configuration on both success and failure so a CAS revision
        // conflict never locks subsequent wake toggles onto a stale expected_source_revision.
        resourceCache.invalidateKey(SUBSCRIPTIONS_CACHE_KEY)
        await loadAll('manual', 'manual')
        if (!stillActive()) return
        if (!res.ok) {
          pushShellToast(`깨우기 설정 저장 실패: ${res.error.message}`, 'error')
          return
        }
        pushShellToast(
          `${sub.keeperName} · ${sub.installationId}/${sub.outputId} 깨우기 ${nextWake ? '켜짐' : '꺼짐'}`,
          'success',
        )
      } finally {
        if (savingWakeOwnerRef.current === owner) {
          savingWakeOwnerRef.current = null
          if (mountedRef.current) setSavingWake(false)
        }
      }
    },
    [loadAll, subConfig],
  )

  const inspectSchedule = (row: ScheduleRow) => {
    props.onInspect({
      title: scheduleTitle(row),
      subtitle: `Schedule · ${row.scheduleId}`,
      kind: 'schedule',
      data: row,
    })
  }

  const inspectModule = (mod: RackModule) => {
    props.onInspect({
      title: mod.title,
      subtitle: mod.runId ? `Add-on · 묶음 ${mod.runId}` : 'Add-on 모듈',
      kind: 'lane-addon',
      data: { id: mod.id, installationId: mod.installationId, runId: mod.runId, lamp: mod.lamp, openAsks: mod.openAsks },
    })
  }

  const renderLaneCard = (card: WorkflowLaneCard) => {
    const isLive = card.stageActivity.keeperActive || card.stageActivity.triggerActive || card.stageActivity.addonActive
    const donePct = card.taskCounts.total > 0
      ? Math.round((card.taskCounts.done / card.taskCounts.total) * 100)
      : 0
    return html`
      <article key=${card.id} className="ln-card" data-testid="lane-workflow-card" data-live=${isLive ? 'true' : 'false'}>
        <header className="ln-card-head">
          <h2 className="ln-card-title">${card.title}</h2>
          <div className="ln-card-meta">
            ${card.runIds.map((r) => html`<span key=${r} className="ln-pill mono">run:${r}</span>`)}
            ${card.stageActivity.keeperActive && html`<span className="ln-pill" data-tone="info">Keeper 실행 중</span>`}
            ${card.stageActivity.addonActive && html`<span className="ln-pill" data-tone="warn">새 관측 대기</span>`}
            ${card.stageActivity.goalAttention && html`<span className="ln-pill" data-tone="warn">검증 · 확인 필요</span>`}
          </div>
        </header>

        <div className="ln-stages">
          <section className="ln-stage" data-stage="trigger" data-active=${card.stageActivity.triggerActive ? 'true' : 'false'} aria-label="트리거 및 예약">
            <div className="ln-stage-head">
              <span>1. Trigger · Schedule</span>
              <span className="ln-stage-dot" aria-hidden="true"></span>
            </div>
            ${card.schedules.length === 0
              ? html`
                  <div className="ln-empty-slot">
                    ${canWrite
                      ? html`
                          <button type="button" className="btn-ghost ln-wake-btn"
                            onClick=${() => setComposerInit({ keeper: card.keepers[0]?.name, goalId: card.goals[0]?.id })}>
                            + 스케줄 달기
                          </button>
                        `
                      : '예약 없음'}
                  </div>
                `
              : card.schedules.map((row) => {
                  const [stText, stTone] = scheduleStatus(row.status)
                  const [runText] = runStatus(row.lastWake, row.queueStatus)
                  return html`
                    <button key=${scheduleKey(row)} type="button" className="ln-node ln-node--clickable" data-tone=${stTone}
                      onClick=${() => inspectSchedule(row)}>
                      <span className="ln-node-top">
                        <span>${scheduleTitle(row)}</span>
                        <span className="ln-pill" data-tone=${stTone}>${stText}</span>
                      </span>
                      <span className="ln-node-sub tnum">${scheduleRepeatText(row)}${row.nextDueAt ? ` · 다음 ${scheduleTime(row.nextDueAt)}` : ''}</span>
                      <span className="ln-node-sub">${runText}</span>
                    </button>
                  `
                })}
          </section>

          <section className="ln-stage" data-stage="addon" data-active=${card.stageActivity.addonActive ? 'true' : 'false'} aria-label="Add-on 모듈">
            <div className="ln-stage-head">
              <span>2. Add-on Modules</span>
              <span className="ln-stage-dot" aria-hidden="true"></span>
            </div>
            ${card.modules.length === 0
              ? html`
                  <div className="ln-empty-slot">
                    <button type="button" className="btn-ghost ln-wake-btn" onClick=${() => props.onNavigate(ROUTE.lanesAddons)}>
                      + 모듈 끼워넣기
                    </button>
                  </div>
                `
              : card.modules.map((mod) => html`
                  <div key=${mod.id} className="ln-node" data-tone=${LAMP_TONE[mod.lamp]}>
                    <div className="ln-node-top">
                      <button type="button" className="btn-ghost ln-wake-btn" style=${{ padding: 0, fontWeight: 600 }}
                        onClick=${() => mod.installationId ? props.onNavigate(entityPath(ROUTE.lanesAddons, mod.installationId)) : inspectModule(mod)}>
                        ${mod.title}
                      </button>
                      <span className="ln-pill" data-tone=${LAMP_TONE[mod.lamp]}>${LAMP_TEXT[mod.lamp]}</span>
                    </div>
                    <span className="ln-node-sub mono">
                      ${mod.instance ? `seq ${mod.instance.observation_seq} · ${mod.instance.rows_count}건` : '미실행'}
                      ${mod.openAsks > 0 ? ` · 질문 ${mod.openAsks}` : ''}
                    </span>
                  </div>
                `)}
          </section>

          <section className="ln-stage" data-stage="keeper" data-active=${card.stageActivity.keeperActive ? 'true' : 'false'} aria-label="Keeper 실행 상태">
            <div className="ln-stage-head">
              <span>3. Keepers · 실시간</span>
              <span className="ln-stage-dot" aria-hidden="true"></span>
            </div>
            ${card.keepers.length === 0
              ? html`
                  <div className="ln-empty-slot">
                    ${canWrite
                      ? html`
                          <button type="button" className="btn-ghost ln-wake-btn" onClick=${() => setComposerInit({ goalId: card.goals[0]?.id })}>
                            + Keeper 배치
                          </button>
                        `
                      : '배치된 Keeper 없음'}
                  </div>
                `
              : card.keepers.map((k) => {
                  const tone = keeperTone(k)
                  return html`
                    <div key=${k.name} className="ln-node" data-testid=${`lane-keeper-${k.name}`} data-tone=${tone}>
                      <div className="ln-node-top">
                        <button type="button" className="btn-ghost ln-wake-btn" style=${{ padding: 0, fontWeight: 600 }}
                          onClick=${() => props.onNavigate(keeperPath(k.name, 'chat'))}>
                          ${k.name}
                        </button>
                        <span className="ln-pill" data-tone=${tone}>${keeperStatusText(k)}</span>
                      </div>
                      ${k.activeTurnDoing !== null
                        ? html`<span className="ln-doing" data-testid=${`lane-keeper-doing-${k.name}`} data-tone=${k.activeTurnDoing.tone}>${k.activeTurnDoing.phrase}</span>`
                        : html`<span className="ln-node-sub">진행 Task ${k.activeTaskCount}건${k.awaitingVerificationCount > 0 ? ` · 검증대기 ${k.awaitingVerificationCount}건` : ''}</span>`}
                      ${k.subscriptions.map((patch) => {
                        const state = subscriptionState(patch)
                        const sub = patch.subscription
                        const unread = state === 'unread' && patch.reading?.kind === 'reading'
                          ? patch.reading.latestSequence - patch.reading.afterSequence
                          : 0
                        const subKey = JSON.stringify([sub.runId, sub.installationId, sub.outputId])
                        const brokenNote = state === 'keeper_cannot_read'
                          ? ' (권한 없음)'
                          : state === 'unavailable'
                            ? ' (끊김)'
                            : ''
                        return html`
                          <div key=${subKey} className="ln-sub-row">
                            <span className="mono">
                              ${sub.installationId}/${sub.outputId}
                              ${unread > 0 ? ` (+${unread})` : brokenNote}
                            </span>
                            ${isAdmin && subConfig !== null
                              ? html`
                                  <button
                                    type="button"
                                    className="btn-ghost ln-wake-btn"
                                    disabled=${savingWake}
                                    aria-pressed=${sub.wake}
                                    aria-label=${`Keeper ${sub.keeperName} 의 ${sub.installationId}/${sub.outputId} (${sub.runId}) 구독 자동 깨우기`}
                                    data-testid=${`lane-wake-toggle-${sub.keeperName}-${sub.installationId}-${sub.outputId}`}
                                    onClick=${() => void handleToggleWake(sub, !sub.wake)}
                                  >
                                    ${sub.wake ? '깨우기 ON' : '참조만'}
                                  </button>
                                `
                              : html`<span className="ln-pill">${sub.wake ? '깨우기 ON' : '참조만'}</span>`}
                          </div>
                        `
                      })}
                    </div>
                  `
                })}
          </section>

          <section className="ln-stage" data-stage="goal" data-active=${card.stageActivity.goalAttention ? 'true' : 'false'} aria-label="Task 및 Goal 도달">
            <div className="ln-stage-head">
              <span>4. Tasks · Goal 도달</span>
              <span className="ln-stage-dot" aria-hidden="true"></span>
            </div>
            ${card.goals.map((goal) => {
              const gTone = goalPhaseTone(goal.phase)
              return html`
                <button key=${goal.id} type="button" className="ln-node ln-node--clickable" data-tone=${gTone}
                  data-testid=${`lane-goal-${goal.id}`}
                  onClick=${() => props.onNavigate(goal.phase === 'Awaiting_confirmation' ? ROUTE.workInbox : entityPath(ROUTE.workGoals, goal.id))}>
                  <span className="ln-node-top">
                    <span>${goal.title}</span>
                    <span className="ln-pill" data-tone=${gTone}>${goalPhaseLabel(goal.phase)}</span>
                  </span>
                  ${goal.measureText && html`<span className="ln-node-sub">${goal.measureText}</span>`}
                  ${goal.phase === 'Awaiting_confirmation' && html`<span className="ln-node-sub">최종 확인 대기 · Inbox에서 확정</span>`}
                </button>
              `
            })}
            ${card.taskCounts.total > 0 && html`
              <div className="ln-node">
                <div className="ln-node-top tnum">
                  <span>Task 진행</span>
                  <span>${card.taskCounts.done}/${card.taskCounts.total} (${donePct}%)</span>
                </div>
                <div className="ln-progress" aria-hidden="true">
                  <div className="ln-progress-bar" style=${{ width: `${donePct}%` }}></div>
                </div>
                <span className="ln-node-sub tnum">
                  대기 ${card.taskCounts.todo} · 진행 ${card.taskCounts.inProgress} · 검증대기 ${card.taskCounts.awaitingVerification} · 완료 ${card.taskCounts.done}
                </span>
              </div>
            `}
            ${card.goals.length === 0 && card.taskCounts.total === 0 && html`
              <div className="ln-empty-slot">Goal·Task 없이 단독 동작 중</div>
            `}
          </section>
        </div>
      </article>
    `
  }

  return html`
    <section className="ln-root" data-workspace="lanes" data-testid="lanes-workflows-root" aria-label="Lanes 워크플로우 보드">
      <header className="ln-hero">
        <div>
          <h1 className="ln-hero-title">Lanes · 작업 흐름과 도달</h1>
          <p className="ln-hero-sub">
            Schedule · Add-on 모듈 · Keeper · Goal/Task가 강결합 없이 이어집니다. 어느 조각이 빠져도 단독으로 동작합니다.
          </p>
        </div>
        <div className="ln-hero-actions">
          ${canWrite && html`
            <button
              type="button"
              className="btn-primary"
              data-testid="lanes-create-workflow-btn"
              onClick=${() => setComposerInit({})}
            >
              + 새 작업 흐름 만들기
            </button>
          `}
          <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.lanesAddons)}>
            Add-on 모듈 랙
          </button>
          <${RefreshButton} onRefresh=${() => loadAll('manual')} />
        </div>
      </header>

      ${sourceWarnings.length > 0 && html`
        <div className="ap-error" role="alert" data-testid="lanes-source-warnings">
          일부 상태를 읽지 못했습니다: ${sourceWarnings.join(' · ')}
        </div>
      `}

      <dl className="ln-kpi-strip" aria-label="흐름 요약">
        <div className="ln-kpi">
          <dt>활성 흐름</dt>
          <dd className="tnum">${anyInitialLoading && snapshot.summary.laneCount === 0 ? '…' : snapshot.summary.laneCount}</dd>
        </div>
        <div className="ln-kpi" data-tone=${snapshot.summary.runningKeeperCount > 0 ? 'info' : undefined}>
          <dt>실행 중 Keeper</dt>
          <dd className="tnum">${listingObs.kind === 'loading' ? '…' : listingObs.kind === 'failed' ? '—' : snapshot.summary.runningKeeperCount}</dd>
        </div>
        <div className="ln-kpi" data-tone=${snapshot.summary.pendingSignalCount > 0 ? 'warn' : undefined}>
          <dt>대기 관측 · 예약</dt>
          <dd className="tnum">${schedObs.kind === 'loading' && addonsObs.kind === 'loading' ? '…' : snapshot.summary.pendingSignalCount}</dd>
        </div>
        <div className="ln-kpi" data-tone=${!goalsKnown ? undefined : snapshot.summary.attentionGoalCount > 0 ? 'warn' : 'ok'}>
          <dt>검증 · 확인 대기 Goal</dt>
          <dd className="tnum">${goalsObs.kind === 'loading' ? '…' : goalsObs.kind === 'failed' ? '—' : snapshot.summary.attentionGoalCount}</dd>
        </div>
      </dl>

      <div className="ln-board">
        ${snapshot.lanes.length === 0
          ? html`
              <div className="ap-card" data-testid="lanes-empty-state">
                <p className="ap-muted">
                  ${anyInitialLoading
                    ? '작업 흐름 상태를 불러오는 중입니다…'
                    : sourceWarnings.length > 0
                      ? '일부 원본 데이터를 읽지 못해 작업 흐름을 완전히 표시할 수 없습니다. 새로고침으로 다시 시도하세요.'
                      : '아직 연결된 작업 흐름이 없습니다. Keeper를 배치하거나 Schedule·Add-on 모듈을 연결해 시작하세요.'}
                </p>
                <div className="ap-placeholder-actions">
                  ${canWrite && html`
                    <button type="button" className="btn-primary" onClick=${() => setComposerInit({})}>
                      + 첫 작업 흐름 배치
                    </button>
                  `}
                  <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.workGoals)}>
                    Goals 보기
                  </button>
                </div>
              </div>
            `
          : snapshot.lanes.map(renderLaneCard)}
      </div>

      ${(snapshot.unassignedGoals.length > 0 || snapshot.idleKeepers.length > 0) && html`
        <div className="ln-dock">
          ${snapshot.unassignedGoals.length > 0 && html`
            <section className="ln-dock-panel" data-testid="lanes-unassigned-goals">
              <h3>미배치 활성 Goal (${snapshot.unassignedGoals.length})</h3>
              <div className="ln-dock-list">
                ${snapshot.unassignedGoals.map((g) => html`
                  <div key=${g.id} className="ln-dock-row">
                    <span>${g.title} <span className="ln-pill" data-tone=${goalPhaseTone(g.phase)}>${goalPhaseLabel(g.phase)}</span></span>
                    ${canWrite && html`
                      <button type="button" className="btn-ghost ln-wake-btn" onClick=${() => setComposerInit({ goalId: g.id })}>
                        Keeper 배치
                      </button>
                    `}
                  </div>
                `)}
              </div>
            </section>
          `}

          ${snapshot.idleKeepers.length > 0 && html`
            <section className="ln-dock-panel" data-testid="lanes-idle-keepers">
              <h3>대기 중 Keeper (${snapshot.idleKeepers.length})</h3>
              <div className="ln-dock-list">
                ${snapshot.idleKeepers.map((k) => html`
                  <div key=${k.name} className="ln-dock-row">
                    <span className="mono">${k.name}</span>
                    ${canWrite && html`
                      <button type="button" className="btn-ghost ln-wake-btn" onClick=${() => setComposerInit({ keeper: k.name })}>
                        흐름 시작
                      </button>
                    `}
                  </div>
                `)}
              </div>
            </section>
          `}
        </div>
      `}

      ${composerInit !== null && canWrite && html`
        <${LanesComposer}
          key=${epoch}
          keepers=${mergedKeepers.map((k) => k.name)}
          goals=${goals}
          rack=${rack}
          subscriptionConfig=${subConfig}
          canEditSubscriptions=${isAdmin}
          initialKeeper=${composerInit.keeper}
          initialGoalId=${composerInit.goalId}
          onClose=${() => setComposerInit(null)}
          onPartialRefresh=${() => { void refreshAfterMutation() }}
          onCreated=${(summary: string) => {
            setComposerInit(null)
            pushShellToast(`배치 완료: ${summary}`, 'success')
            void refreshAfterMutation()
          }}
        />
      `}
    </section>
  `
}
