import { html } from '../../lib/html'
import {
  Suspense,
  type Dispatch,
  type MouseEvent as ReactMouseEvent,
  type ReactNode,
  type SetStateAction,
  type SyntheticEvent,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react'
import { useSignal } from '@preact/signals-react'
import { RelayEnvironmentProvider, usePreloadedQuery, useRelayEnvironment } from 'react-relay'
import { KeeperBadge } from '../../components/keeper-badge'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { readInlineData } from 'relay-runtime'
import goalsTabCoreGoalFragment, {
  type GoalsTabCoreGoal_goal$key,
} from '../../__generated__/GoalsTabCoreGoal_goal.graphql'
import workflowsTabMcpClientFragment, {
  type WorkflowsTabMcpClient_client$key,
} from '../../__generated__/WorkflowsTabMcpClient_client.graphql'
import type { WorkflowsTabQuery } from '../../__generated__/WorkflowsTabQuery.graphql'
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
import { resourceCache, RETAINED_VALUE_NOTE, type FetchReason, type Observed } from '../../core/resource-cache'
import { getRelayEnvironment } from '../../core/relay-environment'
import { apiGet, apiMutate } from '../../core/transport'
import {
  expectOptionalArrayField,
  expectOptionalRecordArrayField,
  expectWireRecord,
} from '../../lib/wire-decode'
import { entityPath, keeperPath, ROUTE } from '../../routes/paths'
import { currentRoute, navigate, routeAddress } from '../../routes/router'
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
import { isWaitingUnavailable } from '../keepers/turn-context'
import { KeeperTurnElapsed } from '../keepers/turn-elapsed'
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
import { mapRelayAgentStatus } from '../runtime/runtime-relay'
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
import {
  AI_COVER_EXHAUSTED_NOTE,
  isAiCoverQuotaExhausted,
  LaneHeadPopover,
  LaneHeadTile,
  tripAiCoverQuotaCircuitBreaker,
  type LaneHeadSize,
} from './lane-head-tile'
import {
  assignAutoLaneHeads,
  LANE_ARCHETYPE_META,
  LANE_ARCHETYPES,
  LANE_TOPIC_LABELS,
  isQuietLane,
  loadLaneHeadOverrides,
  resolveWorkflowLaneIdentity,
  saveLaneHeadOverrides,
  withLaneHeadPick,
  type LaneArchetype,
  type LaneHeadPickChange,
  type LaneHeadOverrideMap,
  type ResolvedLaneIdentity,
} from './lane-identity'
import {
  keeperCableInputLabel,
  LaneCableBand,
  laneCableCounts,
  LaneCableSummary,
  type LaneCableRow,
} from './lane-cable-band'
import { goalTitlesById } from './lane-cable-goal'
import {
  cablesReachingLane,
  type CablePeer,
  laneReachOf,
  patchWiringOf,
  patchesTouchingLane,
} from './lane-patch-reach'
import { keeperNowIndex } from './patchbay-keeper-card'
import type { TurnsObservation } from './patchbay-keeper-progress'
import { LanesComposer } from './lanes-composer'
import { readLanePatchLinks, type LanePatchLink } from './lanes-patch-links'
import { isPatchbayChange } from './patchbay-live'
import type { PatchbaySnapshot } from './patchbay-model'
import { PatchbayRack } from './patchbay-rack'
import { defaultPatchbayTransport, type PatchbayTransport } from './patchbay-relay'
import {
  buildWorkflowLanes,
  classifyNonUrgentKeeperActivity,
  collapseSingleLine,
  countTaskDrives,
  foldSchedules,
  keeperActivity,
  keeperFaultText,
  keeperRuntimeText,
  laneActivity,
  laneAwaitsReview,
  laneTaskSummary,
  taskDrive,
  taskDriveSummary,
  turnViewOf,
  matchesLaneLens,
  matchesLaneQuery,
  scheduleDrive,
  type LaneAddonServiceItem,
  type LaneBlocker,
  type LaneFilterLens,
  type LaneFlowPulse,
  type LaneKeeperFaultState,
  type LaneKeeperNode,
  type LaneModuleEdge,
  type SpotlightActor,
  type TaskDrive,
  type PatchWiring,
  type WorkflowLaneCard,
} from './lanes-model'
import {
  WORKFLOWS_GRAPHQL_KEY,
  prepareWorkflowsQuery,
  refreshWorkflowsGraphql,
  trackOpenWorkflowsTab,
  workflowsQueryPreparation,
  workflowsTabOperation,
  workflowsTabQuery,
  type WorkflowsGraphqlReceipt,
  type WorkflowsTabQueryData,
  type WorkflowsTabQueryRef,
} from './workflows-tab-reads'
import { AddonLamps, GateLed, keeperFaultLight, ModuleLamps, ScheduleLed, ScheduleUntil, subscriptionLamp } from './module-lamps'
import './lanes.css'
import './lane-links.css'

const SCHEDULES_CACHE_KEY = 'lanes:schedules'
const SUBSCRIPTIONS_CACHE_KEY = 'runtime:lane-subscriptions'
const ASKS_CACHE_KEY = 'runtime:lane-addons-asks'

const SPOTLIGHT_COLLAPSED_LIMIT = 8
const KEEPERS_COLLAPSED_LIMIT = 5
const TASKS_COLLAPSED_LIMIT = 4
/** Schedule rows shown per Keeper before the rest fold: a long list would stretch the whole row of the flow. */
const SCHEDULES_COLLAPSED_LIMIT = 4
const UNASSIGNED_TASKS_LIMIT = 6
const DISCONNECTED_SESSIONS_COLLAPSED_LIMIT = 5

const RELEVANT_TOPICS = new Set([
  'agent',
  'agents',
  'clients',
  'ide_presence',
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
const EMPTY_WARNINGS: readonly string[] = []
const EMPTY_KEEPER_NAMES: readonly string[] = []

interface ResolvedWorkflowsGraphql {
  readonly goals: readonly GoalItem[]
  readonly goalsKnown: boolean
  readonly goalsInitialLoading: boolean
  readonly goalsFailed: boolean
  readonly activeAgentNames: ReadonlySet<string> | null
  readonly agentsInitialLoading: boolean
  readonly warnings: readonly string[]
  readonly retainedWarnings: readonly string[]
}

const UNANSWERED_IDLE_GRAPHQL: ResolvedWorkflowsGraphql = {
  goals: EMPTY_GOALS,
  goalsKnown: false,
  goalsInitialLoading: false,
  goalsFailed: false,
  activeAgentNames: null,
  agentsInitialLoading: false,
  warnings: EMPTY_WARNINGS,
  retainedWarnings: EMPTY_WARNINGS,
}

const UNANSWERED_LOADING_GRAPHQL: ResolvedWorkflowsGraphql = {
  goals: EMPTY_GOALS,
  goalsKnown: false,
  goalsInitialLoading: true,
  goalsFailed: false,
  activeAgentNames: null,
  agentsInitialLoading: true,
  warnings: EMPTY_WARNINGS,
  retainedWarnings: EMPTY_WARNINGS,
}

interface SettledLoadState {
  readonly epoch: number
  readonly count: number
}

interface MissingRecoveryState {
  readonly epoch: number
  readonly settled: boolean
}

interface SearchSelection {
  readonly start: number | null
  readonly end: number | null
}

interface MutableRefBox<T> {
  current: T
}

interface WorkflowsTabBoardState {
  readonly mountedRef: MutableRefBox<boolean>
  readonly savingWakeOwnerRef: MutableRefBox<symbol | null>
  readonly pendingScrollLaneRef: MutableRefBox<string | null>
  /** The `?lane=` request the list already brought into view; it outlives a board the Relay read remounts. */
  readonly appliedLaneRequestRef: MutableRefBox<string | null>
  readonly laneCardElsRef: MutableRefBox<Map<string, HTMLElement>>
  readonly searchInputRef: MutableRefBox<HTMLInputElement | null>
  readonly searchFocusedRef: MutableRefBox<boolean>
  readonly searchSelectionRef: MutableRefBox<SearchSelection | null>
  readonly turnPreviews: FleetTurnPreviews
  readonly savingWake: boolean
  readonly setSavingWake: Dispatch<SetStateAction<boolean>>
  readonly setComposerInit: Dispatch<SetStateAction<{ keeper?: string; goalId?: string } | null>>
  readonly lens: LaneFilterLens
  readonly setLens: Dispatch<SetStateAction<LaneFilterLens>>
  readonly searchQuery: string
  readonly setSearchQuery: Dispatch<SetStateAction<string>>
  readonly groupFilter: string | null
  readonly setGroupFilter: Dispatch<SetStateAction<string | null>>
  readonly showAllSpotlight: boolean
  readonly setShowAllSpotlight: Dispatch<SetStateAction<boolean>>
  readonly showAllDisconnected: boolean
  readonly setShowAllDisconnected: Dispatch<SetStateAction<boolean>>
  readonly expandedTaskBuckets: Readonly<Record<string, boolean>>
  readonly setExpandedTaskBuckets: Dispatch<SetStateAction<Readonly<Record<string, boolean>>>>
  readonly focusedLaneId: string | null
  readonly setFocusedLaneId: Dispatch<SetStateAction<string | null>>
  readonly settledLoad: SettledLoadState | null
  readonly loadAll: (reason: FetchReason, subscriptionsReason?: FetchReason | null) => Promise<void>
  readonly viewMode: LanesViewMode
  readonly patchbayTransport: PatchbayTransport
  readonly archetypeFilter: LaneArchetype | null
  readonly setArchetypeFilter: Dispatch<SetStateAction<LaneArchetype | null>>
  readonly expandedSlimLanes: Readonly<Record<string, boolean>>
  readonly setExpandedSlimLanes: Dispatch<SetStateAction<Readonly<Record<string, boolean>>>>
  readonly openHeadEditorId: string | null
  readonly setOpenHeadEditorId: Dispatch<SetStateAction<string | null>>
  readonly headOverrides: LaneHeadOverrideMap
  readonly updateLaneHeadPick: (card: WorkflowLaneCard, change: LaneHeadPickChange) => void
  readonly knownPatchbay: KnownPatchbay
  /** Who the patches in `knownPatchbay` wire. */
  readonly patchWiring: PatchWiringState
  /** The card the page address asks for (`#/lanes?lane=<id>`); null when it asks for none. */
  readonly requestedLaneId: string | null
  readonly aiQuotaExhausted: boolean
  readonly aiGeneratingLaneId: string | null
  readonly aiNoteByLaneId: Readonly<Record<string, string>>
  readonly handleGenerateLaneAiCover: (card: WorkflowLaneCard, identity: ResolvedLaneIdentity) => Promise<void>
}

const LAMP_TONE: Readonly<Record<RackLamp, 'ok' | 'info' | 'idle' | 'err'>> = {
  on: 'ok',
  busy: 'info',
  off: 'idle',
  trouble: 'err',
}

/** A blocker in the words its own row uses, and the page a reader opens to act on it. */
export function laneBlockerChip(blocker: LaneBlocker): {
  readonly key: string
  readonly label: string
  readonly hint: string
  readonly path: string
} {
  switch (blocker.kind) {
    case 'keeper_fault':
      return {
        key: `keeper-fault:${blocker.keeper}`,
        label: `오류 · ${blocker.keeper}`,
        hint: '이 Keeper 가 고장 상태예요',
        path: keeperPath(blocker.keeper, 'chat'),
      }
    case 'keeper_needs_start':
      return {
        key: `keeper-start:${blocker.keeper}`,
        label: `기동 필요 · ${blocker.keeper}`,
        hint: '운영자가 이 Keeper 를 띄워야 해요',
        path: keeperPath(blocker.keeper, 'chat'),
      }
    case 'goal_blocked':
      return {
        key: `goal:${blocker.goalId}`,
        label: `Goal ${goalPhaseLabel('Blocked')} · ${blocker.title}`,
        hint: '이 Goal 이 Blocked 단계예요',
        path: entityPath(ROUTE.workGoals, blocker.goalId),
      }
    case 'rejection_unanswered':
      return {
        key: `task:${blocker.taskId}`,
        label: `반려 미응답 · ${blocker.taskId}`,
        hint: '이 Task 의 반려에 아직 답이 없어요',
        path: entityPath(ROUTE.workTasks, blocker.taskId),
      }
  }
}

const PULSE_META: Readonly<Record<LaneFlowPulse, { readonly label: string; readonly tone: 'info' | 'bad' | 'warn' | 'idle' }>> = {
  running: { label: '실행 중', tone: 'info' },
  blocked: { label: '막힘 · 오류', tone: 'bad' },
  attention: { label: '진행 · 주의', tone: 'warn' },
  standby: { label: '대기', tone: 'idle' },
  dormant: { label: '유휴', tone: 'idle' },
}

const TASK_STATUS_META: Readonly<Record<TaskItem['status'], { readonly label: string; readonly tone: 'info' | 'warn' | 'ok' | 'idle' }>> = {
  InProgress: { label: '진행', tone: 'info' },
  AwaitingVerification: { label: '검증대기', tone: 'warn' },
  Claimed: { label: '선점', tone: 'info' },
  Todo: { label: '대기', tone: 'idle' },
  Done: { label: '완료', tone: 'ok' },
  Cancelled: { label: '취소', tone: 'idle' },
}

const TASK_DRIVE_LABEL: Readonly<Record<Exclude<TaskDrive, 'unknown'>, string>> = {
  this_turn: '이 턴이 잡은 Task',
  not_now: '지금 안 돎',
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

function formatSubscriptionNote(svc: LaneAddonServiceItem): string {
  const suffixes: string[] = []
  if (svc.subscriptionRunUnknown) suffixes.push('실행 전')
  if (svc.hasUnavailableSubscription) suffixes.push('끊김')
  return suffixes.length > 0 ? ` (${suffixes.join(', ')})` : ''
}

function describeAddonServiceRole(svc: LaneAddonServiceItem): string {
  const stoppedSuffix = svc.exportedToolCount > 0 && !svc.toolsActive ? ' (중지)' : ''
  switch (svc.role) {
    case 'every_keeper_tools':
      return `전체 Keeper 도구 ${svc.exportedToolCount}개${stoppedSuffix}`
    case 'one_keeper_tools':
      return `${svc.ownerKeeper ?? 'Keeper'} 전용 도구 ${svc.exportedToolCount}개${stoppedSuffix}`
    case 'browser_host_tools':
      return `Browser 호스트 도구 ${svc.exportedToolCount}개${stoppedSuffix}`
    case 'operator_tools':
      return `운영자 전용 도구 ${svc.exportedToolCount}개${stoppedSuffix}`
    case 'unknown_scope_tools':
      return `도구 ${svc.exportedToolCount}개 · 범위 미확인${stoppedSuffix}`
    case 'subscription_feed':
      return `구독 ${svc.subscribedKeepers.join(', ')}${formatSubscriptionNote(svc)}`
    case 'keeper_observation':
      return `${svc.ownerKeeper ?? 'Keeper'} 전용 관측${svc.observationSeq !== null ? ` · seq ${svc.observationSeq}` : ''}`
    case 'operator_observation':
      return svc.observationSeq !== null ? `운영자 전용 관측 · seq ${svc.observationSeq}` : '운영자 전용 관측'
    case 'shared_observation':
      return svc.observationSeq !== null ? `공유 관측 · seq ${svc.observationSeq}` : '공유 관측'
    case 'unknown_observation':
      return svc.observationSeq !== null ? `관측 · 범위 미확인 · seq ${svc.observationSeq}` : '관측 · 범위 미확인'
  }
}

function describeModuleOnlyCard(modules: readonly RackModule[]): string {
  let sharedToolCount = 0
  let browserToolCount = 0
  let operatorToolCount = 0
  let keeperToolCount = 0
  let unknownToolCount = 0
  let openAsks = 0
  const privateOwners = new Set<string>()
  const activePrivateToolOwners = new Set<string>()
  for (const mod of modules) {
    openAsks += mod.openAsks
    if (mod.wiring === null || !mod.wiring.ok) continue
    const vis = mod.wiring.value.visibility
    const privateOwner = vis?.kind === 'keeper' ? vis.keeper.trim() : ''
    if (privateOwner !== '') privateOwners.add(privateOwner)
    if (!mod.live || mod.lamp !== 'on') continue
    const count = mod.wiring.value.exportedTools.length
    if (count === 0) continue
    if (mod.wiring.value.browserService) browserToolCount += count
    else if (vis === null) unknownToolCount += count
    else if (vis.kind === 'shared') sharedToolCount += count
    else if (vis.kind === 'keeper') {
      keeperToolCount += count
      if (privateOwner !== '') activePrivateToolOwners.add(privateOwner)
    } else if (vis.kind === 'operator') operatorToolCount += count
  }
  const parts: string[] = []
  if (sharedToolCount > 0) parts.push(`전체 Keeper 도구 ${sharedToolCount}개 제공 중`)
  if (keeperToolCount > 0) {
    const ownerLabel = activePrivateToolOwners.size === 1 ? [...activePrivateToolOwners][0]! : 'Keeper'
    parts.push(`${ownerLabel} 전용 도구 ${keeperToolCount}개 제공 중`)
  }
  if (browserToolCount > 0) parts.push(`Browser 호스트 도구 ${browserToolCount}개 제공 중`)
  if (operatorToolCount > 0) parts.push(`운영자 전용 도구 ${operatorToolCount}개 제공 중`)
  if (unknownToolCount > 0) parts.push(`범위 미확인 도구 ${unknownToolCount}개 제공 중`)
  if (openAsks > 0) parts.push(`운영자 응답 대기 질문 ${openAsks}건`)
  if (parts.length > 0) return `${parts.join(' · ')} · 구독 연결된 Keeper 없음`
  if (modules.every((m) => !m.live && !m.workerHidden)) {
    return '중지된 Add-on · 구독 연결된 Keeper 없음'
  }
  if (privateOwners.size === 1) {
    return `${[...privateOwners][0]!} 전용 Add-on · 미등록 또는 비활성`
  }
  return '독립 관측 Add-on · 구독 연결된 Keeper 없음'
}

function extractGoalsFromPlanning(planning: WorkflowsTabQueryData['planning']): {
  readonly goals: readonly GoalItem[]
  readonly goalsKnown: boolean
  readonly goalsFailed: boolean
  readonly warning: string | null
} {
  try {
    if (planning.__typename === 'GoalStoreUnavailable') {
      return {
        goals: EMPTY_GOALS,
        goalsKnown: false,
        goalsFailed: true,
        warning: `Goal 목록: ${relayGoalStoreUnavailableError(planning).message}`,
      }
    }
    if (planning.__typename === 'PlanningSnapshot') {
      const goals = planning.goals.map((ref) =>
        mapRelayGoalToItem(readInlineData<GoalsTabCoreGoal_goal$key>(goalsTabCoreGoalFragment, ref)),
      )
      return { goals, goalsKnown: true, goalsFailed: false, warning: null }
    }
    return {
      goals: EMPTY_GOALS,
      goalsKnown: false,
      goalsFailed: true,
      warning: 'Goal 목록: 응답에서 목표 목록을 확인할 수 없습니다.',
    }
  } catch (cause) {
    const message = cause instanceof Error ? cause.message : '응답에서 목표 목록을 확인할 수 없습니다.'
    return {
      goals: EMPTY_GOALS,
      goalsKnown: false,
      goalsFailed: true,
      warning: `Goal 목록: ${message}`,
    }
  }
}

/**
 * Derives pure inputs for `buildWorkflowLanes` directly from Relay's normalized store answer.
 *
 * Mirrors `#57850` split retention semantics across the single `WorkflowsTabQuery`:
 * - `planning` (`Goal 목록`) follows `keptObs` (`observeKeepingLastValue`), keeping the last
 *   valid `PlanningSnapshot` across retryable refresh failures (and the retry read) while
 *   listing `refreshError` in `retainedWarnings`. A `GoalStoreUnavailable` reading has no rows
 *   to keep and remains in `warnings`.
 * - `mcpClients` (`접속 에이전트 목록`) follows `rawObs` (`observe` as-is) so a failed or
 *   retrying refresh never presents a stale session as still connected (`activeAgentNames = null`).
 */
function extractWorkflowsGraphqlFromStore(
  data: WorkflowsTabQueryData,
  rawObs: Observed<WorkflowsGraphqlReceipt>,
  keptObs: Observed<WorkflowsGraphqlReceipt>,
): ResolvedWorkflowsGraphql {
  const warnings: string[] = []
  const retainedWarnings: string[] = []

  let goals: readonly GoalItem[] = EMPTY_GOALS
  let goalsKnown = false
  let goalsInitialLoading = false
  let goalsFailed = false
  if (keptObs.kind === 'failed') {
    goalsFailed = true
    warnings.push(`Goal 목록: ${keptObs.error.message}`)
  } else if (keptObs.kind === 'loading') {
    goalsInitialLoading = true
  } else if (keptObs.kind === 'value') {
    const planningResult = extractGoalsFromPlanning(data.planning)
    if (planningResult.warning !== null) {
      goalsFailed = true
      warnings.push(planningResult.warning)
    } else {
      goals = planningResult.goals
      goalsKnown = planningResult.goalsKnown
      goalsFailed = planningResult.goalsFailed
      if (keptObs.refreshError) {
        retainedWarnings.push(`Goal 목록: ${keptObs.refreshError.message}`)
      }
    }
  }

  let activeAgentNames: ReadonlySet<string> | null = null
  let agentsInitialLoading = false
  if (rawObs.kind === 'failed') {
    warnings.push(`접속 에이전트 목록: ${rawObs.error.message}`)
  } else if (rawObs.kind === 'loading') {
    agentsInitialLoading = true
  } else if (rawObs.kind === 'value') {
    const mcpClients = data.mcpClients
    if (mcpClients.readFailures.length > 0) {
      warnings.push(`접속 에이전트 목록 일부 읽기 실패: ${mcpClients.readFailures.join(', ')}`)
    } else {
      try {
        const names = new Set<string>()
        for (let i = 0; i < mcpClients.clients.length; i += 1) {
          const client = readInlineData<WorkflowsTabMcpClient_client$key>(
            workflowsTabMcpClientFragment,
            mcpClients.clients[i]!,
          )
          const trimmed = typeof client.name === 'string' ? client.name.trim() : ''
          if (trimmed === '') {
            throw new Error(`clients[${i}]: 비어 있지 않은 name 문자열이 필요합니다.`)
          }
          const status = mapRelayAgentStatus(client.status)
          if (status !== 'inactive') {
            names.add(trimmed)
          }
        }
        activeAgentNames = names
      } catch (cause) {
        activeAgentNames = null
        const message = cause instanceof Error ? cause.message : String(cause)
        warnings.push(`접속 에이전트 목록: ${message}`)
      }
    }
  }

  return {
    goals,
    goalsKnown,
    goalsInitialLoading,
    goalsFailed,
    activeAgentNames,
    agentsInitialLoading,
    warnings,
    retainedWarnings,
  }
}

function WorkflowsRelayStoreReader(props: {
  readonly queryRef: WorkflowsTabQueryRef
  readonly rawObs: Observed<WorkflowsGraphqlReceipt>
  readonly keptObs: Observed<WorkflowsGraphqlReceipt>
  readonly epoch: number
  readonly missingRecovery: MissingRecoveryState | null
  readonly trackStoreRevision: boolean
  readonly onStoreRevision: () => void
  readonly onMissingDetected: (epoch: number) => void
  readonly onMissingCleared: () => void
  readonly render: (graphql: ResolvedWorkflowsGraphql) => ReactNode
}) {
  const relayEnvironment = useRelayEnvironment()
  const data = usePreloadedQuery<WorkflowsTabQuery>(workflowsTabQuery, props.queryRef)
  const isMissing = relayEnvironment.check(workflowsTabOperation).status === 'missing'
  const { epoch, trackStoreRevision, onStoreRevision, onMissingDetected, onMissingCleared } = props
  const prevDataRef = useRef(data)

  useEffect(() => {
    if (prevDataRef.current === data) return
    prevDataRef.current = data
    if (trackStoreRevision) onStoreRevision()
  }, [data, trackStoreRevision, onStoreRevision])

  useEffect(() => {
    if (!isMissing) {
      onMissingCleared()
      return
    }
    if (isEpochCurrent(epoch)) {
      onMissingDetected(epoch)
    }
  }, [isMissing, epoch, onMissingDetected, onMissingCleared])

  const resolved = useMemo<ResolvedWorkflowsGraphql>(() => {
    if (isMissing) {
      const settled =
        props.missingRecovery !== null
        && props.missingRecovery.epoch === epoch
        && props.missingRecovery.settled
      const rereadOut = props.rawObs.kind === 'loading' || !settled
      const reason =
        props.rawObs.kind === 'failed'
          ? props.rawObs.error.message
          : 'Relay 스토어 응답이 불완전합니다.'
      return {
        goals: EMPTY_GOALS,
        goalsKnown: false,
        goalsInitialLoading: rereadOut,
        goalsFailed: !rereadOut,
        activeAgentNames: null,
        agentsInitialLoading: rereadOut,
        warnings: rereadOut ? EMPTY_WARNINGS : [`Goal 목록: ${reason}`, `접속 에이전트 목록: ${reason}`],
        retainedWarnings: EMPTY_WARNINGS,
      }
    }
    return extractWorkflowsGraphqlFromStore(data, props.rawObs, props.keptObs)
  }, [isMissing, props.missingRecovery, epoch, props.rawObs, props.keptObs, data])

  return props.render(resolved)
}

function scheduleTitle(row: ScheduleRow): string {
  if (row.definition?.kind === 'keeper') {
    return row.definition.title?.trim() || `${row.definition.keeper} 깨우기`
  }
  if (row.definition?.kind === 'lane') {
    return `Add-on 실행 · ${row.definition.installation}`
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

function prefersReducedMotion(): boolean {
  return (
    typeof window !== 'undefined'
    && typeof window.matchMedia === 'function'
    && window.matchMedia('(prefers-reduced-motion: reduce)').matches
  )
}

function scrollLaneIntoView(el: HTMLElement): void {
  if (typeof el.scrollIntoView !== 'function') return
  el.scrollIntoView({ behavior: prefersReducedMotion() ? 'auto' : 'smooth', block: 'center' })
}

function keeperTone(node: LaneKeeperNode): 'info' | 'bad' | 'warn' | 'idle' {
  if (node.failing) return 'bad'
  if (node.running) return 'info'
  if (
    node.needsOperatorStart
    || node.resting
    || node.actorKind === 'unlisted_keeper'
    || node.waitingUnavailable !== null
  ) {
    return 'warn'
  }
  if (node.actorKind === 'external_agent') {
    return node.externalConnection === 'disconnected' ? 'idle' : node.activeTaskCount > 0 ? 'info' : 'idle'
  }
  if (node.queuedHoldingCount > 0) return 'warn'
  return 'idle'
}

/** What the ACT lamp leaves unsaid: why a stopped Keeper stays stopped, what kind of actor it is, or its queue. */
function keeperDetail(node: LaneKeeperNode): { readonly text: string; readonly tone: 'warn' | 'idle' } | null {
  if (node.needsOperatorStart) return { text: '기동 필요', tone: 'warn' }
  if (node.actorKind === 'external_agent') {
    return { text: node.externalConnection === 'disconnected' ? '미접속 · 미등록' : '외부 에이전트', tone: 'idle' }
  }
  if (node.actorKind === 'unlisted_keeper') return { text: '미등록 Keeper', tone: 'warn' }
  if (node.actorKind === 'unknown') return { text: '확인 중', tone: 'idle' }
  if (node.paused) return { text: '일시정지', tone: 'warn' }
  if (node.offline) return { text: '오프라인', tone: 'warn' }
  if (node.queuedHoldingCount > 0) return { text: `대기 ${node.queuedHoldingCount}`, tone: 'warn' }
  return null
}

/** Order Add-on modules with upstream producers placed left of their consumers. */
function orderModulesForChain(
  modules: readonly RackModule[],
  edges: readonly LaneModuleEdge[],
): readonly RackModule[] {
  if (modules.length <= 1 || edges.length === 0) return modules
  const byId = new Map(modules.map((m) => [m.id, m]))
  const inDegree = new Map(modules.map((m) => [m.id, 0]))
  const outgoing = new Map<string, string[]>()
  for (const edge of edges) {
    if (edge.fromModuleId === null || edge.fromModuleId === edge.toModuleId) continue
    if (!byId.has(edge.fromModuleId) || !byId.has(edge.toModuleId)) continue
    const list = outgoing.get(edge.fromModuleId) ?? []
    if (!list.includes(edge.toModuleId)) {
      list.push(edge.toModuleId)
      outgoing.set(edge.fromModuleId, list)
      inDegree.set(edge.toModuleId, (inDegree.get(edge.toModuleId) ?? 0) + 1)
    }
  }
  const ready = modules
    .filter((m) => (inDegree.get(m.id) ?? 0) === 0)
    .map((m) => m.id)
    .sort((a, b) => a.localeCompare(b))
  const ordered: RackModule[] = []
  const visited = new Set<string>()
  while (ready.length > 0) {
    const id = ready.shift()!
    if (visited.has(id)) continue
    visited.add(id)
    const mod = byId.get(id)
    if (mod) ordered.push(mod)
    for (const next of outgoing.get(id) ?? []) {
      const deg = (inDegree.get(next) ?? 1) - 1
      inDegree.set(next, deg)
      if (deg === 0 && !visited.has(next)) {
        ready.push(next)
        ready.sort((a, b) => a.localeCompare(b))
      }
    }
  }
  for (const mod of modules) {
    if (!visited.has(mod.id)) ordered.push(mod)
  }
  return ordered
}

// The composer and the Patchbay editor hold unsaved input in their own state, and the board is drawn again from
// nothing when the Relay store answers or suspends. Both are drawn beside the board and read these two themselves.
function useKeeperNamesBesideBoard(): readonly string[] {
  const { roster: listingObs } = readKeeperRosterSources()
  return useMemo(
    () => (listingObs.kind === 'value' ? listingObs.data.rows.map((k) => k.name) : EMPTY_KEEPER_NAMES),
    [listingObs],
  )
}

// The same reading of the Lanes query the board makes, for a screen drawn beside it.
function useWorkflowsGraphqlBesideBoard(isAnswered: boolean, relayStoreRev: number): ResolvedWorkflowsGraphql {
  const environment = useRelayEnvironment()
  const rawObs = resourceCache.observe<WorkflowsGraphqlReceipt>(WORKFLOWS_GRAPHQL_KEY).value
  const keptObs = resourceCache.observeKeepingLastValue<WorkflowsGraphqlReceipt>(WORKFLOWS_GRAPHQL_KEY).value
  return useMemo(() => {
    void relayStoreRev
    if (!isAnswered || environment.check(workflowsTabOperation).status !== 'available') {
      return UNANSWERED_LOADING_GRAPHQL
    }
    const snapshot = environment.lookup(workflowsTabOperation.fragment)
    return extractWorkflowsGraphqlFromStore(snapshot.data as WorkflowsTabQueryData, rawObs, keptObs)
  }, [isAnswered, relayStoreRev, environment, rawObs, keptObs])
}

function useGoalsBesideBoard(isAnswered: boolean, relayStoreRev: number): readonly GoalItem[] {
  const environment = useRelayEnvironment()
  const graphqlKeptObs = resourceCache.observeKeepingLastValue<WorkflowsGraphqlReceipt>(WORKFLOWS_GRAPHQL_KEY).value
  return useMemo(() => {
    void relayStoreRev
    if (
      !isAnswered
      || graphqlKeptObs.kind !== 'value'
      || environment.check(workflowsTabOperation).status !== 'available'
    ) {
      return EMPTY_GOALS
    }
    const snapshot = environment.lookup(workflowsTabOperation.fragment)
    return extractGoalsFromPlanning((snapshot.data as WorkflowsTabQueryData).planning).goals
  }, [isAnswered, relayStoreRev, graphqlKeptObs.kind, environment])
}

function WorkflowsTabComposerHost(props: {
  readonly epoch: number
  readonly isAdmin: boolean
  readonly isAnswered: boolean
  readonly relayStoreRev: number
  readonly composerInit: { keeper?: string; goalId?: string }
  readonly onClose: () => void
  readonly onRefreshAfterMutation: () => Promise<void>
}) {
  const addonsObs = resourceCache.observeKeepingLastValue<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const asksObs = resourceCache.observeKeepingLastValue<LaneAddonAsksResponse>(ASKS_CACHE_KEY).value
  // A save starts from what the last read of the configuration answered; a kept value is not offered for editing.
  const subsRead = resourceCache.observe<SubscriptionConfig>(SUBSCRIPTIONS_CACHE_KEY).value

  const keeperNames = useKeeperNamesBesideBoard()
  const rack = useMemo(
    () =>
      addonsObs.kind === 'value'
        ? rackOf(addonsObs.data, asksObs.kind === 'value' ? (asksObs.data.asks ?? EMPTY_ASKS) : EMPTY_ASKS)
        : null,
    [addonsObs, asksObs],
  )
  const editableSubConfig = props.isAdmin && subsRead.kind === 'value' ? subsRead.data : null
  const goals = useGoalsBesideBoard(props.isAnswered, props.relayStoreRev)

  return html`
    <${LanesComposer}
      key=${props.epoch}
      keepers=${keeperNames}
      goals=${goals}
      rack=${rack}
      subscriptionConfig=${editableSubConfig}
      canEditSubscriptions=${props.isAdmin}
      initialKeeper=${props.composerInit.keeper}
      initialGoalId=${props.composerInit.goalId}
      onClose=${props.onClose}
      onPartialRefresh=${() => { void props.onRefreshAfterMutation() }}
      onCreated=${(summary: string) => {
        props.onClose()
        pushShellToast(`배치 완료: ${summary}`, 'success')
        void props.onRefreshAfterMutation()
      }}
    />
  `
}

type LanesViewMode = 'patchbay' | 'flows'

/** When the Keepers' turns were last read and whether they are still followed, for a running turn's time. */
function turnsObservationOf(turnsObs: Observed<unknown>): TurnsObservation | null {
  return turnsObs.kind === 'value' ? { observedAt: turnsObs.updatedAt, live: !turnsObs.stale } : null
}

function WorkflowsTabPatchbayHost(props: {
  readonly isAdmin: boolean
  readonly canWrite: boolean
  readonly isAnswered: boolean
  readonly relayStoreRev: number
  readonly refreshToken: number
  readonly transport: PatchbayTransport
  readonly requestedPatchId: string | null
  readonly onShownPatchChange: (patchId: string | null) => void
  readonly turnPreviews: FleetTurnPreviews
  /** This mount's first load of the list's sources ran to its end. */
  readonly firstLoadSettled: boolean
  readonly onOpenLane: (laneId: string) => void
  readonly onSnapshotChange: (snapshot: PatchbaySnapshot) => void
  /** Who the patches the tab knows wire, from the list's read or the rack's. */
  readonly patchWiring: PatchWiringState
}) {
  const keeperNames = useKeeperNamesBesideBoard()
  const goals = useGoalsBesideBoard(props.isAnswered, props.relayStoreRev)
  const graphql = useWorkflowsGraphqlBesideBoard(props.isAnswered, props.relayStoreRev)
  // The rack names the lanes the list draws, so it builds them from the same wiring.
  const laneData = useWorkflowLaneData(props.isAdmin, props.turnPreviews, graphql, props.patchWiring)
  // The rack names the lanes a patch touches. Until the list's lanes are read whole it gets null, so it
  // says nothing rather than "no lane". Lanes built without the wiring are not whole: a patch that only
  // wires Keepers standing by would name none.
  const lanesReadWhole =
    props.firstLoadSettled
    && !laneData.anyInitialLoading
    && laneData.sourceWarnings.length === 0
    && props.patchWiring.kind === 'read'
  const lanes = useMemo(
    () => (lanesReadWhole ? laneData.snapshot.lanes.map(laneReachOf) : null),
    [lanesReadWhole, laneData.snapshot.lanes],
  )
  // The same rows `목록` draws for each Keeper, so a member's status card on the rack and its card in the list agree.
  // Built only with the turns read: the list puts a Keeper whose turn runs in a lane, so without them a
  // running Keeper could look idle.
  const keeperNow = useMemo(
    () =>
      lanesReadWhole && laneData.turnsObs.kind === 'value' && laneData.listingObs.kind === 'value'
        ? keeperNowIndex(laneData.snapshot.spotlight, laneData.listingObs.data.rows.map((row) => row.name))
        : null,
    [lanesReadWhole, laneData.turnsObs, laneData.listingObs, laneData.snapshot.spotlight],
  )
  const turnsObservation = useMemo(() => turnsObservationOf(laneData.turnsObs), [laneData.turnsObs])

  return html`
    <${PatchbayRack}
      isAdmin=${props.isAdmin}
      canWrite=${props.canWrite}
      goals=${goals}
      keeperNames=${keeperNames}
      refreshToken=${props.refreshToken}
      transport=${props.transport}
      requestedPatchId=${props.requestedPatchId}
      onShownPatchChange=${props.onShownPatchChange}
      lanes=${lanes}
      keeperNow=${keeperNow}
      turnsObservation=${turnsObservation}
      onOpenLane=${props.onOpenLane}
      onSnapshotChange=${props.onSnapshotChange}
    />
  `
}

// The view is part of the page's address, `#/lanes?view=patchbay`: a reload, a shared link and the browser's
// back button all land on the view that was open. Any other value of the query is the list.
// `patch=<id>` opens one patch on the rack, and `lane=<id>` brings one card of the list into view.
const LANES_VIEW_QUERY = 'view'
const LANES_PATCH_QUERY = 'patch'
const LANES_LANE_QUERY = 'lane'

function lanesViewOfQuery(query: Readonly<Record<string, string>>): LanesViewMode {
  return query[LANES_VIEW_QUERY] === 'patchbay' ? 'patchbay' : 'flows'
}

function lanesViewPath(view: LanesViewMode): string {
  return routeAddress({ path: ROUTE.lanes, query: view === 'patchbay' ? { [LANES_VIEW_QUERY]: 'patchbay' } : {} })
}

/**
 * What a read of the patch list missed, so a card without chips never reads as touched by no patch:
 * the whole list when no read of it has ended well (`unread`), a later read that failed while the
 * patches of the read before it stay drawn (`stale`), or patch files the server refused (the folder
 * itself when it could not list it).
 */
type PatchListGap =
  | { readonly kind: 'unread'; readonly message: string }
  | { readonly kind: 'stale'; readonly message: string }
  | { readonly kind: 'refused'; readonly files: readonly string[] }

function patchListGapNote(gap: PatchListGap): string {
  switch (gap.kind) {
    case 'unread':
      return `패치 목록을 읽지 못해 케이블로 이어진 흐름과 카드의 패치·케이블을 표시하지 않았어요: ${gap.message}`
    case 'stale':
      return `패치 목록을 다시 읽지 못했어요. 패치와 케이블은 마지막으로 읽은 내용이에요: ${gap.message}`
    case 'refused':
      return `읽지 못한 패치 파일이 있어 그 패치는 카드에 나오지 않아요: ${gap.files.join(', ')}`
  }
}

/** What the tab knows of the patch list. */
interface KnownPatchbay {
  readonly patches: readonly LanePatchLink[]
  readonly aiCoverAvailable: boolean
  /** What the last read of the patch list missed; null when it read every patch. */
  readonly gap: PatchListGap | null
  /**
   * Whether `patches` comes from a read that ran to its end; false until the first such read. A later
   * read that fails leaves them in place and says so in `gap`.
   */
  readonly read: boolean
  /** Why the server could not read what the cables last fired for; null when it could. */
  readonly firingsError: string | null
}

const NO_KNOWN_PATCHBAY: KnownPatchbay = { patches: [], aiCoverAvailable: false, gap: null, read: false, firingsError: null }

/**
 * What the tab knows after a read of the patch list failed. The patches of an earlier read stay, with the
 * failure beside them: they decide which Keepers are drawn as lanes, and a failure that may pass (the
 * server restarting) must not move every cable-wired lane to the idle Keepers. The other sources of the
 * list keep their last value the same way. Before any read there is nothing to keep.
 */
function afterFailedPatchRead(prev: KnownPatchbay, message: string): KnownPatchbay {
  return prev.read
    ? { ...prev, gap: { kind: 'stale', message } }
    : { ...prev, patches: [], gap: { kind: 'unread', message }, read: false }
}

/**
 * What the tab knows of who the patchbay wires. `pending` is the time before the first read of the patch
 * list ends: the lanes are not whole yet, as while any other source of the list loads. `unread` is a first
 * read that failed: the lanes are built without cables and the note above the list says so.
 */
type PatchWiringState =
  | { readonly kind: 'pending' }
  | { readonly kind: 'unread' }
  | { readonly kind: 'read'; readonly wiring: PatchWiring }

function patchListGapOf(refused: readonly { readonly idOrFile: string; readonly reason: string }[]): PatchListGap | null {
  return refused.length === 0 ? null : { kind: 'refused', files: refused.map((file) => `${file.idOrFile} (${file.reason})`) }
}

/** `?patch=` with nothing after it asks for no patch. */
function nonEmptyQueryValue(query: Readonly<Record<string, string>>, key: string): string | null {
  const value = query[key]
  return value === undefined || value === '' ? null : value
}

function patchbayPatchPath(patchId: string): string {
  return routeAddress({ path: ROUTE.lanes, query: { [LANES_VIEW_QUERY]: 'patchbay', [LANES_PATCH_QUERY]: patchId } })
}

function laneCardPath(laneId: string): string {
  return routeAddress({ path: ROUTE.lanes, query: { [LANES_LANE_QUERY]: laneId } })
}

export interface WorkflowsTabProps extends WorkspaceViewProps {
  readonly patchbayTransport?: PatchbayTransport
}

export function WorkflowsTab(props: WorkflowsTabProps) {
  const patchbayTransport = props.patchbayTransport ?? defaultPatchbayTransport
  const session = authSession.value
  const epoch = sessionEpoch.value
  const isMember = canAccessMemberWorkspace(session)
  const isAdmin = canAccessAdmin(session)
  const canWrite = canWriteWorkspaceContent(session)
  const environment = getRelayEnvironment()
  const preparation = workflowsQueryPreparation.value
  const graphqlRawObs = resourceCache.observe<WorkflowsGraphqlReceipt>(WORKFLOWS_GRAPHQL_KEY).value
  const graphqlKeptObs = resourceCache.observeKeepingLastValue<WorkflowsGraphqlReceipt>(WORKFLOWS_GRAPHQL_KEY).value

  const mountedRef = useRef(true)
  const savingWakeOwnerRef = useRef<symbol | null>(null)
  const pendingScrollLaneRef = useRef<string | null>(null)
  const appliedLaneRequestRef = useRef<string | null>(null)
  const laneCardElsRef = useRef<Map<string, HTMLElement>>(new Map())
  const searchInputRef = useRef<HTMLInputElement | null>(null)
  const searchFocusedRef = useRef(false)
  const searchSelectionRef = useRef<SearchSelection | null>(null)
  const missingRecoveryTokenRef = useRef<symbol | null>(null)
  const lastRecoveryEpochRef = useRef<number | null>(null)

  const [missingRecovery, setMissingRecovery] = useState<MissingRecoveryState | null>(null)
  const [relayStoreRev, setRelayStoreRev] = useState(0)
  const workspaceId = session.kind === 'signed_in' ? session.workspaceId : 'default'
  const routeQuery = currentRoute.value.query
  const viewMode = lanesViewOfQuery(routeQuery)
  const requestedPatchId = viewMode === 'patchbay' ? nonEmptyQueryValue(routeQuery, LANES_PATCH_QUERY) : null
  const requestedLaneId = viewMode === 'flows' ? nonEmptyQueryValue(routeQuery, LANES_LANE_QUERY) : null
  // The address names the saved patch the rack shows (`handleShownPatchChange`). A patch named from
  // outside while the patchbay is open, as a pasted link does, gets a new rack, so the rack only ever
  // takes a request as its first selection; an address the rack wrote itself mounts nothing.
  const [rackRequest, setRackRequest] = useState(requestedPatchId)
  const [rackMount, setRackMount] = useState(0)
  // A signal, not React state: the render that reads an address the rack wrote must already know the
  // rack wrote it. A state update set in the rack's effect reaches that render only if React renders it
  // together with the address signal's update; a signal holds the new value before the address changes.
  const rackShown = useSignal<string | null>(null)
  if (requestedPatchId !== rackRequest) {
    setRackRequest(requestedPatchId)
    if (requestedPatchId !== null && requestedPatchId !== rackShown.value) setRackMount((n) => n + 1)
  }
  const handleShownPatchChange = useCallback((patchId: string | null) => {
    rackShown.value = patchId
    const route = currentRoute.peek()
    if (route.path !== ROUTE.lanes || lanesViewOfQuery(route.query) !== 'patchbay') return
    if (nonEmptyQueryValue(route.query, LANES_PATCH_QUERY) === patchId) return
    navigate(patchId === null ? lanesViewPath('patchbay') : patchbayPatchPath(patchId), { replace: true })
  }, [rackShown])
  const [patchbayRefreshToken, setPatchbayRefreshToken] = useState(0)
  const sessionResetRanRef = useRef(false)
  const [turnPreviews, setTurnPreviews] = useState<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
  const [savingWake, setSavingWake] = useState(false)
  const [composerInit, setComposerInit] = useState<{ keeper?: string; goalId?: string } | null>(null)
  const [lens, setLens] = useState<LaneFilterLens>('active')
  const [archetypeFilter, setArchetypeFilter] = useState<LaneArchetype | null>(null)
  const [searchQuery, setSearchQuery] = useState('')
  const [groupFilter, setGroupFilter] = useState<string | null>(null)
  const [showAllSpotlight, setShowAllSpotlight] = useState(false)
  const [showAllDisconnected, setShowAllDisconnected] = useState(false)
  const [expandedTaskBuckets, setExpandedTaskBuckets] = useState<Readonly<Record<string, boolean>>>({})
  const [expandedSlimLanes, setExpandedSlimLanes] = useState<Readonly<Record<string, boolean>>>({})
  const [openHeadEditorId, setOpenHeadEditorId] = useState<string | null>(null)
  const [headOverrides, setHeadOverrides] = useState<LaneHeadOverrideMap>(() => loadLaneHeadOverrides(workspaceId))
  const [knownPatchbay, setKnownPatchbay] = useState<KnownPatchbay>(NO_KNOWN_PATCHBAY)
  // How many reads of the patch list were asked for, and the count the last read that ended had started
  // at. The list reads while the two differ. One read runs at a time: an ask that comes while it runs
  // does not end it and starts one more read when it ends. A burst of asks so costs two reads, the last
  // of which started after the last ask, and a steady run of asks cannot keep every read from ending.
  const [patchListAsked, setPatchListAsked] = useState(1)
  const [patchListAnswered, setPatchListAnswered] = useState(0)
  const patchListAskedRef = useRef(patchListAsked)
  patchListAskedRef.current = patchListAsked
  const patchListBehind = patchListAnswered !== patchListAsked
  const patchListBehindRef = useRef(patchListBehind)
  patchListBehindRef.current = patchListBehind
  // Whether the last read of the patch list that ended had failed. No word of a patchbay change need
  // come once the server answers again, so the list then asks with the next refresh of its other sources.
  const patchListReadFailedRef = useRef(false)
  const rereadPatchList = useCallback(() => {
    setPatchListAsked((asked) => asked + 1)
  }, [])
  const [aiQuotaExhausted, setAiQuotaExhausted] = useState(() => isAiCoverQuotaExhausted())
  const [aiGeneratingLaneId, setAiGeneratingLaneId] = useState<string | null>(null)
  const [aiNoteByLaneId, setAiNoteByLaneId] = useState<Readonly<Record<string, string>>>({})
  const [focusedLaneId, setFocusedLaneId] = useState<string | null>(null)
  // The last load of every source that ran to its end, and the session it ran in.
  const [settledLoad, setSettledLoad] = useState<SettledLoadState | null>(null)

  useEffect(() => {
    setHeadOverrides(loadLaneHeadOverrides(workspaceId))
  }, [workspaceId])

  useEffect(() => {
    if (openHeadEditorId === null) return undefined
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape') setOpenHeadEditorId(null)
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [openHeadEditorId])

  // The list reads the patches while an ask is unanswered, so each card can name the patches and cables
  // that reach it: on first showing, after a refresh, when the server says the patchbay changed, and
  // when it comes back from the rack.
  useEffect(() => {
    if (viewMode !== 'flows' || !isMember || !patchListBehind) return undefined
    const controller = new AbortController()
    const startEpoch = epoch
    const askedAtStart = patchListAskedRef.current
    void (async () => {
      try {
        const res = await readLanePatchLinks(controller.signal)
        if (controller.signal.aborted || !mountedRef.current || !isEpochCurrent(startEpoch)) return
        if (res.ok) {
          setKnownPatchbay({
            patches: res.value.patches,
            aiCoverAvailable: res.value.aiCoverAvailable,
            gap: patchListGapOf(res.value.refused),
            read: true,
            firingsError: res.value.firingsError,
          })
          setAiQuotaExhausted(isAiCoverQuotaExhausted())
        } else {
          setKnownPatchbay((prev) => afterFailedPatchRead(prev, res.error.message))
        }
        patchListReadFailedRef.current = !res.ok
        setPatchListAnswered(askedAtStart)
      } catch (cause) {
        if (controller.signal.aborted || !mountedRef.current || !isEpochCurrent(startEpoch)) return
        const message = cause instanceof Error ? cause.message : String(cause)
        setKnownPatchbay((prev) => afterFailedPatchRead(prev, message))
        patchListReadFailedRef.current = true
        setPatchListAnswered(askedAtStart)
      }
    })()
    return () => {
      controller.abort()
    }
    // The count of asks is read through a ref and is no dependency: an ask must not end the read under
    // way. `patchListAnswered` is one, so the end of a read starts the next while asks are unanswered.
  }, [viewMode, isMember, patchListBehind, patchListAnswered, epoch])

  const updateLaneHeadPick = useCallback(
    (card: WorkflowLaneCard, change: LaneHeadPickChange) => {
      setHeadOverrides((prev) => {
        const nextMap = withLaneHeadPick(prev, card, change)
        saveLaneHeadOverrides(workspaceId, nextMap)
        return nextMap
      })
    },
    [workspaceId],
  )

  // Until a read of the patch list ends well the tab does not know who stands by for a cable.
  const patchWiring = useMemo<PatchWiringState>(() => {
    if (knownPatchbay.read) return { kind: 'read', wiring: patchWiringOf(knownPatchbay.patches) }
    return knownPatchbay.gap === null ? { kind: 'pending' } : { kind: 'unread' }
  }, [knownPatchbay.read, knownPatchbay.patches, knownPatchbay.gap])
  const handlePatchbaySnapshotChange = useCallback((snap: PatchbaySnapshot) => {
    setKnownPatchbay({
      patches: snap.patches,
      aiCoverAvailable: Boolean(snap.aiCoverAvailable),
      gap: patchListGapOf(snap.refusedPatches),
      read: true,
      firingsError: snap.stateError,
    })
    // The rack's read is drawn at once when the list comes back. It does not ask whether a cable's jack
    // can ring, so the list still reads the patches itself when it is next shown.
    rereadPatchList()
    setAiQuotaExhausted(isAiCoverQuotaExhausted())
  }, [rereadPatchList])

  const handleGenerateLaneAiCover = useCallback(
    async (card: WorkflowLaneCard, identity: ResolvedLaneIdentity) => {
      if (
        !isAdmin
        || !knownPatchbay.aiCoverAvailable
        || aiQuotaExhausted
        || isAiCoverQuotaExhausted()
        || aiGeneratingLaneId !== null
        || patchbayTransport.generateLaneCover === undefined
      ) {
        return
      }
      const targetWorkspaceId = workspaceId
      const startEpoch = currentSessionEpoch()
      setAiGeneratingLaneId(card.id)
      setAiNoteByLaneId((prev) => {
        if (!(card.id in prev)) return prev
        const next = { ...prev }
        delete next[card.id]
        return next
      })
      const res = await patchbayTransport.generateLaneCover({
        title: card.title,
        archetype: identity.archetype,
        topic: LANE_TOPIC_LABELS[identity.topic],
      })
      if (res.ok && res.value.kind === 'generated') {
        const url = res.value.coverUrl
        // The cover goes to the members the card had when the person asked for it.
        const nextMap = withLaneHeadPick(loadLaneHeadOverrides(targetWorkspaceId), card, { cover: url })
        saveLaneHeadOverrides(targetWorkspaceId, nextMap)
        if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
        setAiGeneratingLaneId(null)
        setHeadOverrides(nextMap)
        pushShellToast(`AI 커버 생성됨: ${card.title}`, 'success')
        return
      }
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      setAiGeneratingLaneId(null)
      if (!res.ok) {
        const msg = res.error.message.trim() || '일시적 통신 오류로 생성하지 못했습니다. 다시 시도하세요.'
        setAiNoteByLaneId((prev) => ({ ...prev, [card.id]: msg }))
        return
      }
      switch (res.value.kind) {
        case 'unavailable':
          tripAiCoverQuotaCircuitBreaker()
          setAiQuotaExhausted(true)
          setAiNoteByLaneId((prev) => ({ ...prev, [card.id]: AI_COVER_EXHAUSTED_NOTE }))
          return
        case 'validation_failure': {
          const reason = res.value.reason
          setAiNoteByLaneId((prev) => ({ ...prev, [card.id]: reason }))
          return
        }
      }
    },
    [isAdmin, knownPatchbay.aiCoverAvailable, aiQuotaExhausted, aiGeneratingLaneId, patchbayTransport, workspaceId],
  )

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
      refreshWorkflowsGraphql(reason),
      loadTaskSources(reason),
      loadKeeperRoster(reason),
    ])
    if (mountedRef.current && isEpochCurrent(startEpoch)) {
      setSettledLoad((prev) => ({ epoch: startEpoch, count: (prev?.count ?? 0) + 1 }))
    }
  }, [])

  const handleMissingCleared = useCallback(() => {
    if (missingRecoveryTokenRef.current === null) return
    missingRecoveryTokenRef.current = null
    setMissingRecovery(null)
    setRelayStoreRev((prev) => prev + 1)
  }, [])

  const handleMissingDetected = useCallback((detectedEpoch: number) => {
    if (!isEpochCurrent(detectedEpoch) || missingRecoveryTokenRef.current !== null) return
    const token = Symbol('workflows-relay-missing-recovery')
    missingRecoveryTokenRef.current = token
    setMissingRecovery({ epoch: detectedEpoch, settled: false })
    resourceCache.invalidateKey(WORKFLOWS_GRAPHQL_KEY)
    void refreshWorkflowsGraphql('mount').finally(() => {
      if (mountedRef.current && missingRecoveryTokenRef.current === token && isEpochCurrent(detectedEpoch)) {
        setMissingRecovery({ epoch: detectedEpoch, settled: true })
      }
    })
  }, [])

  const handleStoreRevision = useCallback(() => {
    setRelayStoreRev((prev) => prev + 1)
  }, [])

  const handleCloseComposer = useCallback(() => {
    setComposerInit(null)
  }, [])

  const refreshAfterMutation = useCallback(() => {
    resourceCache.invalidateKey(SUBSCRIPTIONS_CACHE_KEY)
    resourceCache.invalidateTopic('schedules')
    resourceCache.invalidateTopic('tasks')
    resourceCache.invalidateTopic('goal')
    return loadAll('manual', 'manual')
  }, [loadAll])

  // Reset missing-recovery guard in `useLayoutEffect` (strictly before passive child `useEffect`s)
  // and only when `epoch` or membership actually changes so already-answered incomplete mounts
  // and StrictMode double-effects never wipe an active recovery token.
  useLayoutEffect(() => {
    if (lastRecoveryEpochRef.current !== epoch || !isMember) {
      lastRecoveryEpochRef.current = isMember ? epoch : null
      missingRecoveryTokenRef.current = null
      setMissingRecovery(null)
    }
    if (!isMember) return undefined
    prepareWorkflowsQuery()
    return trackOpenWorkflowsTab()
  }, [epoch, isMember])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    setTurnPreviews(NO_FLEET_TURN_PREVIEWS)
    setComposerInit(null)
    setLens('active')
    setArchetypeFilter(null)
    setSearchQuery('')
    setGroupFilter(null)
    setShowAllSpotlight(false)
    setShowAllDisconnected(false)
    setExpandedTaskBuckets({})
    setExpandedSlimLanes({})
    setOpenHeadEditorId(null)
    setKnownPatchbay(NO_KNOWN_PATCHBAY)
    patchListReadFailedRef.current = false
    // The reset empties what the list knew, so the list reads again. A read that is asked for and not
    // answered starts over by itself when the session or the membership changes, so only a list that is
    // up to date asks; on the first run the first read is already asked for.
    if (!patchListBehindRef.current) rereadPatchList()
    // An open rack still holds the patches it read before this reset. It reads again and hands them
    // over; until then the tab knows no wiring and the rack names no lane.
    if (sessionResetRanRef.current) setPatchbayRefreshToken((token) => token + 1)
    sessionResetRanRef.current = true
    setFocusedLaneId(null)
    setSettledLoad(null)
    pendingScrollLaneRef.current = null
    appliedLaneRequestRef.current = null
    savingWakeOwnerRef.current = null
    searchFocusedRef.current = false
    searchSelectionRef.current = null
    setSavingWake(false)
    if (!isMember) return
    void loadAll('mount')

    let timer: ReturnType<typeof setTimeout> | null = null
    let pendingFullResync = false
    let pendingSources = false
    let pendingPatches = false
    // What came since the last refresh is read once, a moment after the first of it: the list's other
    // sources for an event about them, the patch list for the server's word that the patchbay changed,
    // and both when the stream was cut, since either may have been missed. A patch list whose last read
    // failed is read with the other sources too.
    const scheduleRefresh = (ask: 'sources' | 'patches' | 'resync') => {
      if (ask === 'resync') pendingFullResync = true
      else if (ask === 'patches') pendingPatches = true
      else pendingSources = true
      if (timer !== null) return
      timer = setTimeout(() => {
        timer = null
        const resync = pendingFullResync
        const sources = pendingSources || resync
        const patches = pendingPatches || resync
        pendingFullResync = false
        pendingSources = false
        pendingPatches = false
        if (!isEpochCurrent(epoch)) return
        if (sources) void loadAll(resync ? 'manual' : 'sse', resync ? 'manual' : null)
        if (patches || (sources && patchListReadFailedRef.current)) rereadPatchList()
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
      if (isPatchbayChange(frame)) scheduleRefresh('patches')
      const topics = extractObserverTopics(frame)
      if (topics.some((t) => RELEVANT_TOPICS.has(t))) scheduleRefresh('sources')
    })
    const unsubReconnect = subscribeObserverReconnect(() => scheduleRefresh('resync'))
    const unsubResync = subscribeObserverResync(() => scheduleRefresh('resync'))
    return () => {
      unsubFrame()
      unsubReconnect()
      unsubResync()
      if (timer !== null) clearTimeout(timer)
    }
  }, [epoch, isMember, loadAll, rereadPatchList])

  const boardState = useMemo<WorkflowsTabBoardState>(
    () => ({
      mountedRef,
      savingWakeOwnerRef,
      pendingScrollLaneRef,
      appliedLaneRequestRef,
      laneCardElsRef,
      searchInputRef,
      searchFocusedRef,
      searchSelectionRef,
      turnPreviews,
      savingWake,
      setSavingWake,
      setComposerInit,
      lens,
      setLens,
      searchQuery,
      setSearchQuery,
      groupFilter,
      setGroupFilter,
      showAllSpotlight,
      setShowAllSpotlight,
      showAllDisconnected,
      setShowAllDisconnected,
      expandedTaskBuckets,
      setExpandedTaskBuckets,
      focusedLaneId,
      setFocusedLaneId,
      settledLoad,
      loadAll,
      viewMode,
      patchbayTransport,
      archetypeFilter,
      setArchetypeFilter,
      expandedSlimLanes,
      setExpandedSlimLanes,
      openHeadEditorId,
      setOpenHeadEditorId,
      headOverrides,
      updateLaneHeadPick,
      knownPatchbay,
      patchWiring,
      requestedLaneId,
      aiQuotaExhausted,
      aiGeneratingLaneId,
      aiNoteByLaneId,
      handleGenerateLaneAiCover,
    }),
    [
      turnPreviews,
      savingWake,
      lens,
      searchQuery,
      groupFilter,
      showAllSpotlight,
      showAllDisconnected,
      expandedTaskBuckets,
      focusedLaneId,
      settledLoad,
      loadAll,
      viewMode,
      patchbayTransport,
      archetypeFilter,
      expandedSlimLanes,
      openHeadEditorId,
      headOverrides,
      updateLaneHeadPick,
      knownPatchbay,
      patchWiring,
      requestedLaneId,
      aiQuotaExhausted,
      aiGeneratingLaneId,
      aiNoteByLaneId,
      handleGenerateLaneAiCover,
    ],
  )

  const unansweredGraphql = useMemo<ResolvedWorkflowsGraphql>(() => {
    if (!isMember) return UNANSWERED_IDLE_GRAPHQL
    if (graphqlRawObs.kind === 'failed') {
      return {
        goals: EMPTY_GOALS,
        goalsKnown: false,
        goalsInitialLoading: false,
        goalsFailed: true,
        activeAgentNames: null,
        agentsInitialLoading: false,
        warnings: [
          `Goal 목록: ${graphqlRawObs.error.message}`,
          `접속 에이전트 목록: ${graphqlRawObs.error.message}`,
        ],
        retainedWarnings: EMPTY_WARNINGS,
      }
    }
    return UNANSWERED_LOADING_GRAPHQL
  }, [isMember, graphqlRawObs])

  // Mount `WorkflowsRelayStoreReader` only after Relay's store has answered once for this
  // environment: `usePreloadedQuery` with `store-only` still throws the active network
  // Promise while `isMissingData === true` and `fetchRelayQuery` is in flight, which would
  // freeze sibling REST cards during initial load.
  const isAnswered =
    isMember && preparation.kind === 'answered' && preparation.environment === environment

  const renderBoard = useCallback(
    (graphql: ResolvedWorkflowsGraphql, suppressSyncMark = false) =>
      html`<${WorkflowsTabBoard} ...${props} graphql=${graphql} state=${boardState} suppressSyncMark=${suppressSyncMark} />`,
    [props, boardState],
  )

  const isComposerOpen = composerInit !== null && canWrite
  const isPatchbayView = viewMode === 'patchbay'

  return html`
    <${RelayEnvironmentProvider} environment=${environment}>
      <section
        className="ln-root"
        data-workspace="lanes"
        data-testid="lanes-workflows-root"
        aria-label="Lanes 흐름 보드"
        onClick=${() => {
          if (openHeadEditorId !== null) setOpenHeadEditorId(null)
        }}
      >
        <header className="ln-hero">
          <div className="ln-hero-left">
            <h1 className="ln-hero-title">Lanes</h1>
            <div className="ln-view-switch" role="group" aria-label="보기 전환">
              <button
                type="button"
                className="ln-view-btn"
                data-testid="lanes-view-patchbay"
                aria-pressed=${isPatchbayView}
                onClick=${() => props.onNavigate(lanesViewPath('patchbay'))}
              >
                <span className="ln-view-dot" aria-hidden="true"></span>
                패치베이
              </button>
              <button
                type="button"
                className="ln-view-btn"
                data-testid="lanes-view-flows"
                aria-pressed=${!isPatchbayView}
                onClick=${() => props.onNavigate(lanesViewPath('flows'))}
              >
                목록
              </button>
            </div>
            <p className="ln-view-role" data-testid="lanes-view-role">
              ${isPatchbayView ? '패치베이는 무엇이 일어나면 누구를 깨울지 정해요.' : '목록은 지금 도는 일을 보여 줘요.'}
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
                + FLOW
              </button>
            `}
            <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.lanesAddons)}>
              Add-ons
            </button>
            <${RefreshButton}
              onRefresh=${() => {
                // The rack reads again and hands the list that read; the list reads the patches itself
                // when it is shown, whether or not the rack's read answered.
                if (isPatchbayView) setPatchbayRefreshToken((n) => n + 1)
                rereadPatchList()
                return loadAll('manual')
              }}
            />
          </div>
        </header>

        ${isPatchbayView && html`
          <${WorkflowsTabPatchbayHost}
            key=${rackMount}
            isAdmin=${isAdmin}
            canWrite=${canWrite}
            isAnswered=${isAnswered}
            relayStoreRev=${relayStoreRev}
            refreshToken=${patchbayRefreshToken}
            transport=${patchbayTransport}
            requestedPatchId=${requestedPatchId}
            onShownPatchChange=${handleShownPatchChange}
            turnPreviews=${turnPreviews}
            firstLoadSettled=${settledLoad !== null && settledLoad.epoch === epoch}
            onOpenLane=${(laneId: string) => props.onNavigate(laneCardPath(laneId))}
            onSnapshotChange=${handlePatchbaySnapshotChange}
            patchWiring=${patchWiring}
          />
        `}
        ${isAnswered
          ? html`
              <${Suspense} fallback=${renderBoard(UNANSWERED_LOADING_GRAPHQL, true)}>
                <${WorkflowsRelayStoreReader}
                  key=${epoch}
                  queryRef=${preparation.queryRef}
                  rawObs=${graphqlRawObs}
                  keptObs=${graphqlKeptObs}
                  epoch=${epoch}
                  missingRecovery=${missingRecovery}
                  trackStoreRevision=${isComposerOpen || isPatchbayView}
                  onStoreRevision=${handleStoreRevision}
                  onMissingDetected=${handleMissingDetected}
                  onMissingCleared=${handleMissingCleared}
                  render=${renderBoard}
                />
              <//>
            `
          : renderBoard(unansweredGraphql)}
      </section>
      ${isComposerOpen && html`
        <${WorkflowsTabComposerHost}
          epoch=${epoch}
          isAdmin=${isAdmin}
          isAnswered=${isAnswered}
          relayStoreRev=${relayStoreRev}
          composerInit=${composerInit}
          onClose=${handleCloseComposer}
          onRefreshAfterMutation=${refreshAfterMutation}
        />
      `}
    <//>
  `
}

/**
 * The lanes the list draws and the sources they come from. The board reads them with the GraphQL answer it
 * is handed, and the Patchbay host with the same answer read beside the board, so both build one set of
 * lanes in render.
 */
function useWorkflowLaneData(
  isAdmin: boolean,
  turnPreviews: FleetTurnPreviews,
  graphql: ResolvedWorkflowsGraphql,
  patchWiring: PatchWiringState,
) {
  // A refresh that fails for a reason that may pass (the server restarting, a
  // gateway in front of it) leaves the lanes the tab drew: each of the five REST
  // sources below (plus `Goal 목록` via `graphqlKeptObs`) is read with its last
  // value kept and that failure beside it. Who is working or connected right now
  // (`turnsObs` and `mcpClients`) is read as-is so a kept value never presents a
  // Keeper as still working or a session as still connected.
  const addonsObs = resourceCache.observeKeepingLastValue<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const asksObs = resourceCache.observeKeepingLastValue<LaneAddonAsksResponse>(ASKS_CACHE_KEY).value
  const subsObs = resourceCache.observeKeepingLastValue<SubscriptionConfig>(SUBSCRIPTIONS_CACHE_KEY).value
  const schedObs = resourceCache.observeKeepingLastValue<ScheduleProjection>(SCHEDULES_CACHE_KEY).value
  const execTasksObs = resourceCache.observeKeepingLastValue<ExecutionTasks>(executionKey).value
  const { roster: listingObs, turns: turnsObs } = readKeeperRosterSources()

  const turnView = turnViewOf(turnsObs)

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
  const goals = graphql.goals
  const tasks: readonly TaskItem[] = execTasksObs.kind === 'value' ? execTasksObs.data.tasks : EMPTY_TASKS

  // The patch list is a source of the lanes too: until its first read ends, a Keeper only cables wire
  // would be missing from them.
  const anyInitialLoading =
    addonsObs.kind === 'loading'
    || schedObs.kind === 'loading'
    || graphql.goalsInitialLoading
    || execTasksObs.kind === 'loading'
    || listingObs.kind === 'loading'
    || patchWiring.kind === 'pending'
  const wiring = patchWiring.kind === 'read' ? patchWiring.wiring : null
  const goalsKnown = graphql.goalsKnown

  // A source the tab holds no value for is unread. A source whose last value
  // is still drawn after a refresh of it failed is kept.
  const sourceWarnings: string[] = []
  const retainedSources: string[] = []
  const reportSource = (label: string, obs: Observed<unknown>): void => {
    if (obs.kind === 'failed') sourceWarnings.push(`${label}: ${obs.error.message}`)
    else if (obs.kind === 'value' && obs.refreshError) retainedSources.push(`${label}: ${obs.refreshError.message}`)
  }
  reportSource('Add-on 목록', addonsObs)
  reportSource('Add-on 질문', asksObs)
  if (isAdmin) reportSource('구독 설정', subsObs)
  if (schedObs.kind === 'value' && schedObs.data.state === 'unavailable') {
    // The ledger's last answer was that it could not be read: it has no rows to keep.
    sourceWarnings.push(`예약 원장: ${schedObs.data.reason}`)
  } else {
    reportSource('예약 원장', schedObs)
  }
  for (const warning of graphql.warnings) sourceWarnings.push(warning)
  for (const retained of graphql.retainedWarnings) retainedSources.push(retained)
  reportSource('Task 목록', execTasksObs)
  reportSource('Keeper 목록', listingObs)
  if (turnsObs.kind === 'failed') {
    sourceWarnings.push(`Keeper 실행 상태: ${turnsObs.error.message}`)
  } else if (turnsObs.kind === 'value') {
    const firstUnavailable = mergedKeepers.find((k) => isWaitingUnavailable(k.waiting_summary))
    if (firstUnavailable && isWaitingUnavailable(firstUnavailable.waiting_summary)) {
      const reason = firstUnavailable.waiting_summary.reason
      sourceWarnings.push(`대기열 조회 실패${reason ? `: ${reason}` : ''}`)
    }
  }

  const rosterKnown = listingObs.kind === 'value'
  const activeAgentNames = graphql.activeAgentNames
  const snapshot = useMemo(
    () =>
      buildWorkflowLanes({
        schedules,
        rack,
        subscriptions: subConfig,
        keepers: mergedKeepers,
        rosterKnown,
        goalsKnown,
        activeAgentNames,
        goals,
        tasks,
        turns: turnView,
        patchWiring: wiring,
      }),
    [
      schedules,
      rack,
      subConfig,
      mergedKeepers,
      rosterKnown,
      goalsKnown,
      activeAgentNames,
      goals,
      tasks,
      turnView,
      wiring,
    ],
  )

  return {
    addonsObs,
    schedObs,
    execTasksObs,
    listingObs,
    turnsObs,
    turnView,
    anyInitialLoading,
    goalsKnown,
    sourceWarnings,
    retainedSources,
    rosterKnown,
    snapshot,
  }
}

function WorkflowsTabBoard(
  props: WorkspaceViewProps & {
    readonly graphql: ResolvedWorkflowsGraphql
    readonly state: WorkflowsTabBoardState
    readonly suppressSyncMark?: boolean
  },
) {
  const { graphql, state } = props
  const {
    mountedRef,
    savingWakeOwnerRef,
    pendingScrollLaneRef,
    appliedLaneRequestRef,
    laneCardElsRef,
    searchInputRef,
    searchFocusedRef,
    searchSelectionRef,
    turnPreviews,
    savingWake,
    setSavingWake,
    setComposerInit,
    lens,
    setLens,
    searchQuery,
    setSearchQuery,
    groupFilter,
    setGroupFilter,
    showAllSpotlight,
    setShowAllSpotlight,
    showAllDisconnected,
    setShowAllDisconnected,
    expandedTaskBuckets,
    setExpandedTaskBuckets,
    focusedLaneId,
    setFocusedLaneId,
    settledLoad,
    loadAll,
    viewMode,
    patchbayTransport,
    archetypeFilter,
    setArchetypeFilter,
    expandedSlimLanes,
    setExpandedSlimLanes,
    openHeadEditorId,
    setOpenHeadEditorId,
    headOverrides,
    updateLaneHeadPick,
    knownPatchbay,
    patchWiring,
    requestedLaneId,
    aiQuotaExhausted,
    aiGeneratingLaneId,
    aiNoteByLaneId,
    handleGenerateLaneAiCover,
  } = state
  const session = authSession.value
  const epoch = sessionEpoch.value
  const isAdmin = canAccessAdmin(session)
  const canWrite = canWriteWorkspaceContent(session)

  useLayoutEffect(() => {
    const input = searchInputRef.current
    if (searchFocusedRef.current && input && document.activeElement !== input) {
      input.focus()
      const sel = searchSelectionRef.current
      if (sel && sel.start !== null && sel.end !== null) {
        try {
          input.setSelectionRange(sel.start, sel.end)
        } catch {
          // Ignore input types that disallow programmatic selection range.
        }
      }
    }
  }, [searchFocusedRef, searchInputRef, searchSelectionRef])

  const {
    addonsObs,
    schedObs,
    execTasksObs,
    listingObs,
    turnsObs,
    turnView,
    anyInitialLoading,
    goalsKnown,
    sourceWarnings,
    retainedSources,
    rosterKnown,
    snapshot,
  } = useWorkflowLaneData(isAdmin, turnPreviews, graphql, patchWiring)
  const sourceWarningCount = sourceWarnings.length
  // A save starts from what the last read of the configuration answered; a kept value is drawn only.
  const subsRead = resourceCache.observe<SubscriptionConfig>(SUBSCRIPTIONS_CACHE_KEY).value
  const editableSubConfig = isAdmin && subsRead.kind === 'value' ? subsRead.data : null

  const turnsObservation = useMemo(() => turnsObservationOf(turnsObs), [turnsObs])

  // A load that ran to its end leaves the page caught up, unless the page
  // still draws a value it could not read again or is rendering a loading fallback.
  const drawsKeptReading = retainedSources.length > 0
  useEffect(() => {
    if (
      !props.suppressSyncMark
      && !graphql.goalsInitialLoading
      && settledLoad !== null
      && settledLoad.epoch === epoch
      && !drawsKeptReading
    ) {
      markViewSynced()
    }
  }, [props.suppressSyncMark, graphql.goalsInitialLoading, settledLoad, epoch, drawsKeptReading])

  // This mount's first load ran to its end: a value drawn before it may come from a cache the reset
  // that starts the load throws away with the focus.
  const firstLoadSettled = settledLoad !== null && settledLoad.epoch === epoch

  const patchesByLane = useMemo(() => {
    const map = new Map<string, readonly LanePatchLink[]>()
    if (knownPatchbay.patches.length === 0) return map
    for (const card of snapshot.lanes) {
      const touching = patchesTouchingLane(knownPatchbay.patches, laneReachOf(card))
      if (touching.length > 0) map.set(card.id, touching)
    }
    return map
  }, [snapshot.lanes, knownPatchbay.patches])

  // Invariant: `buildWorkflowLanes` partitions Keepers via a single DisjointSet key (`keeper:<name>`),
  // guaranteeing each participating Keeper belongs to at most one `WorkflowLaneCard` (single-valued many-to-one lookup).
  const laneIdByKeeper = useMemo(() => {
    const map = new Map<string, string>()
    for (const card of snapshot.lanes) {
      for (const k of card.keepers) {
        map.set(k.name, card.id)
      }
    }
    return map
  }, [snapshot.lanes])

  // A Goal belongs to one lane: the list joins a Goal and everything linked to it into one card.
  const laneIdByGoal = useMemo(() => {
    const map = new Map<string, string>()
    for (const card of snapshot.lanes) {
      for (const goal of card.goals) map.set(goal.id, card.id)
    }
    return map
  }, [snapshot.lanes])
  const goalTitleById = useMemo(
    () => goalTitlesById(snapshot.lanes, snapshot.unassignedGoals),
    [snapshot.lanes, snapshot.unassignedGoals],
  )

  const laneCountByGroup = useMemo(() => {
    const map = new Map<string, number>()
    for (const card of snapshot.lanes) {
      for (const g of card.groups) {
        map.set(g, (map.get(g) ?? 0) + 1)
      }
    }
    return map
  }, [snapshot.lanes])

  // The cables that reach each lane. A lane the map does not hold is reached by none of the patches read.
  const cablesByLane = useMemo(() => {
    const map = new Map<string, readonly LaneCableRow[]>()
    if (knownPatchbay.patches.length === 0) return map
    for (const card of snapshot.lanes) {
      const rows = cablesReachingLane(knownPatchbay.patches, laneReachOf(card))
      if (rows.length > 0) map.set(card.id, rows)
    }
    return map
  }, [snapshot.lanes, knownPatchbay.patches])

  // A group several lanes share names no single lane, so a cable to it offers no jump.
  const soleLaneIdByGroup = useMemo(() => {
    const map = new Map<string, string>()
    for (const card of snapshot.lanes) {
      for (const g of card.groups) {
        if (laneCountByGroup.get(g) === 1) map.set(g, card.id)
      }
    }
    return map
  }, [snapshot.lanes, laneCountByGroup])

  const laneTitleById = useMemo(
    () => new Map(snapshot.lanes.map((card) => [card.id, card.title])),
    [snapshot.lanes],
  )


  const activeGroupFilter =
    groupFilter !== null && (laneCountByGroup.get(groupFilter) ?? 0) > 0 ? groupFilter : null

  useEffect(() => {
    if (!anyInitialLoading && rosterKnown && groupFilter !== null && (laneCountByGroup.get(groupFilter) ?? 0) === 0) {
      setGroupFilter(null)
    }
  }, [anyInitialLoading, rosterKnown, groupFilter, laneCountByGroup, setGroupFilter])

  const autoShowingAll =
    lens === 'active'
    && snapshot.summary.activeFlowCount === 0
    && snapshot.lanes.length > 0

  const lensCounts = {
    active: snapshot.summary.activeFlowCount,
    blocked: snapshot.summary.attentionFlowCount,
    all: snapshot.lanes.length,
  }

  const resolvedAllLanes = useMemo(
    () =>
      snapshot.lanes.map((card) => ({
        card,
        identity: resolveWorkflowLaneIdentity(card, {
          overrides: headOverrides,
          focusedLaneId,
        }),
      })),
    [snapshot.lanes, headOverrides, focusedLaneId],
  )

  const visibleLaneEntries = useMemo(() => {
    const effectiveLens: LaneFilterLens = autoShowingAll ? 'all' : lens
    return resolvedAllLanes.filter(
      ({ card, identity }) =>
        matchesLaneLens(card, effectiveLens)
        && (activeGroupFilter === null || card.groups.includes(activeGroupFilter))
        && (archetypeFilter === null || identity.archetype === archetypeFilter)
        && matchesLaneQuery(card, searchQuery),
    )
  }, [resolvedAllLanes, autoShowingAll, lens, activeGroupFilter, archetypeFilter, searchQuery])

  // The zones split lanes by what they do. Focus or an unreadable waiting queue only keeps a quiet lane's card open.
  const primaryLaneEntries = useMemo(
    () => visibleLaneEntries.filter((entry) => !isQuietLane(entry.card)),
    [visibleLaneEntries],
  )

  const quietLaneEntries = useMemo(
    () => visibleLaneEntries.filter((entry) => isQuietLane(entry.card)),
    [visibleLaneEntries],
  )
  const quietOpenEntries = useMemo(
    () => quietLaneEntries.filter((entry) => entry.identity.tier !== 'slim'),
    [quietLaneEntries],
  )
  const quietFoldedEntries = useMemo(
    () => quietLaneEntries.filter((entry) => entry.identity.tier === 'slim'),
    [quietLaneEntries],
  )

  const autoHeadAssignments = useMemo(
    () => assignAutoLaneHeads(visibleLaneEntries),
    [visibleLaneEntries],
  )

  const visibleLanes = useMemo(
    () => visibleLaneEntries.map((entry) => entry.card),
    [visibleLaneEntries],
  )

  const visibleDisconnectedSessions = useMemo(() => {
    const q = searchQuery.trim().toLowerCase()
    if (q === '') return snapshot.disconnectedSessions
    const filtered: Array<{ readonly name: string; readonly tasks: readonly TaskItem[] }> = []
    for (const session of snapshot.disconnectedSessions) {
      if (session.name.toLowerCase().includes(q)) {
        filtered.push(session)
        continue
      }
      const matchedTasks = session.tasks.filter(
        (t) => t.id.toLowerCase().includes(q) || t.title.toLowerCase().includes(q),
      )
      if (matchedTasks.length > 0) {
        filtered.push({ name: session.name, tasks: matchedTasks })
      }
    }
    return filtered
  }, [snapshot.disconnectedSessions, searchQuery])
  const visibleDisconnectedTaskCount = useMemo(
    () => visibleDisconnectedSessions.reduce((acc, s) => acc + s.tasks.length, 0),
    [visibleDisconnectedSessions],
  )
  const shownDisconnectedSessions =
    showAllDisconnected || searchQuery.trim() !== ''
      ? visibleDisconnectedSessions
      : visibleDisconnectedSessions.slice(0, DISCONNECTED_SESSIONS_COLLAPSED_LIMIT)
  const hiddenDisconnectedCount = visibleDisconnectedSessions.length - shownDisconnectedSessions.length

  useEffect(() => {
    const targetId = pendingScrollLaneRef.current
    if (targetId === null) return
    if (!snapshot.lanes.some((c) => c.id === targetId)) {
      pendingScrollLaneRef.current = null
      return
    }
    const el = laneCardElsRef.current.get(targetId)
    if (el) {
      pendingScrollLaneRef.current = null
      scrollLaneIntoView(el)
      return
    }
    if (lens === 'all' && searchQuery === '' && activeGroupFilter === null && archetypeFilter === null) {
      pendingScrollLaneRef.current = null
    }
  }, [
    snapshot.lanes,
    visibleLanes,
    focusedLaneId,
    lens,
    searchQuery,
    activeGroupFilter,
    archetypeFilter,
    expandedTaskBuckets,
    pendingScrollLaneRef,
    laneCardElsRef,
  ])

  const jumpToLane = useCallback(
    (laneId: string, revealKeepers = false) => {
      const keepersKey = `keepers:${laneId}`
      const needsReveal = revealKeepers && !expandedTaskBuckets[keepersKey]
      if (needsReveal) {
        setExpandedTaskBuckets((prev) =>
          prev[keepersKey] ? prev : { ...prev, [keepersKey]: true },
        )
      }
      const isVisible = visibleLanes.some((c) => c.id === laneId)
      pendingScrollLaneRef.current = laneId
      setFocusedLaneId(laneId)
      if (!isVisible) {
        setLens('all')
        setArchetypeFilter(null)
        setSearchQuery('')
        setGroupFilter(null)
        return
      }
      if (needsReveal) return
      const el = laneCardElsRef.current.get(laneId)
      if (el) {
        pendingScrollLaneRef.current = null
        scrollLaneIntoView(el)
      }
    },
    [
      visibleLanes,
      expandedTaskBuckets,
      setExpandedTaskBuckets,
      pendingScrollLaneRef,
      setFocusedLaneId,
      setLens,
      setSearchQuery,
      setGroupFilter,
      laneCardElsRef,
    ],
  )

  // `#/lanes?lane=<id>` brings that card into view once per request, after this mount's first load:
  // the board stays mounted when the rack sends the request, so an address change has to reach it here.
  // The tab keeps which request was applied, so a board the Relay read remounts does not apply it again.
  useEffect(() => {
    if (requestedLaneId === null) {
      appliedLaneRequestRef.current = null
      return
    }
    if (appliedLaneRequestRef.current === requestedLaneId || !firstLoadSettled || anyInitialLoading) return
    if (snapshot.lanes.some((c) => c.id === requestedLaneId)) {
      appliedLaneRequestRef.current = requestedLaneId
      jumpToLane(requestedLaneId)
      return
    }
    // A source that did not answer may hold the lane (a Goal lane needs the Goals, a lane only cables
    // wire needs the patch list): the request waits for a later read, and the note above the list already
    // names the missing source.
    if (sourceWarningCount > 0 || patchWiring.kind === 'unread') return
    appliedLaneRequestRef.current = requestedLaneId
    pushShellToast('고른 흐름이 지금 목록에 없어요.', 'info')
  }, [
    requestedLaneId,
    firstLoadSettled,
    anyInitialLoading,
    snapshot.lanes,
    sourceWarningCount,
    patchWiring.kind,
    jumpToLane,
    appliedLaneRequestRef,
  ])

  const toggleTaskBucket = useCallback(
    (bucketKey: string) => {
      setExpandedTaskBuckets((prev) => ({ ...prev, [bucketKey]: !prev[bucketKey] }))
    },
    [setExpandedTaskBuckets],
  )

  const showFilterBar =
    snapshot.lanes.length > 0 || snapshot.disconnectedSessions.length > 0 || searchQuery.trim() !== ''

  useEffect(() => {
    if (!showFilterBar) {
      searchFocusedRef.current = false
      searchSelectionRef.current = null
    }
  }, [showFilterBar, searchFocusedRef, searchSelectionRef])

  const handleToggleWake = useCallback(
    async (sub: LaneSubscription, nextWake: boolean) => {
      if (!editableSubConfig || !canAccessAdmin(authSession.peek()) || savingWakeOwnerRef.current !== null) return
      const startEpoch = currentSessionEpoch()
      const owner = Symbol('lanes-wake-toggle')
      savingWakeOwnerRef.current = owner
      const stillActive = () =>
        mountedRef.current && savingWakeOwnerRef.current === owner && isEpochCurrent(startEpoch)
      setSavingWake(true)
      try {
        const next = withSubscriptionWake(editableSubConfig, sub, nextWake)
        const res = await apiMutate<SubscriptionConfig>(
          'POST',
          SUBSCRIPTIONS_PATH,
          saveRequest(editableSubConfig, next),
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
    [loadAll, editableSubConfig, mountedRef, savingWakeOwnerRef, setSavingWake],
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
      subtitle: mod.runId ? `Add-on · 묶음 ${mod.runId}` : 'Add-on',
      kind: 'lane-addon',
      data: { id: mod.id, installationId: mod.installationId, runId: mod.runId, lamp: mod.lamp, openAsks: mod.openAsks },
    })
  }

  const renderTaskChip = (task: TaskItem, drive: TaskDrive | null = null) => {
    const meta = TASK_STATUS_META[task.status]
    const rejected = task.unansweredRejection !== null
    return html`
      <button
        key=${task.id}
        type="button"
        className="ln-task-chip"
        data-testid=${`lane-task-${task.id}`}
        data-tone=${rejected ? 'bad' : meta.tone}
        data-drive=${drive ?? undefined}
        onClick=${() => props.onNavigate(entityPath(ROUTE.workTasks, task.id))}
      >
        <span className="ln-task-chip-top">
          <span className="ln-pill" data-tone=${meta.tone}>${meta.label}</span>
          <span className="ln-task-id mono">${task.id}</span>
          ${rejected && html`<span className="ln-pill" data-tone="bad">반려됨</span>`}
          ${drive !== null && drive !== 'unknown' && html`
            <span className="ln-task-drive" data-drive=${drive}>
              <span className="ln-task-drive-lamp" aria-hidden="true"></span>
              ${TASK_DRIVE_LABEL[drive]}
            </span>
          `}
        </span>
        <span className="ln-task-title">${task.title}</span>
      </button>
    `
  }

  /**
   * Observability reads a Keeper's runtime and failure better than this list does, so the list keeps both behind
   * one `세부` button. A native `<details>` holds the open state, so a re-render of the list keeps it open.
   */
  const renderFoldedDetail = (fold: {
    readonly label: string
    readonly testId: string
    readonly faultTestId: string
    readonly runtimeText: string | null
    readonly faultText: string | null
    readonly faultState: LaneKeeperFaultState
  }) =>
    fold.runtimeText === null && fold.faultText === null
      ? null
      : html`
          <details className="ln-fold" data-testid=${fold.testId}>
            <summary className="btn-ghost ln-wake-btn ln-fold-summary" aria-label=${`${fold.label} 세부`}>세부</summary>
            <dl className="ln-fold-body">
              ${fold.runtimeText !== null && html`
                <dt>실행 환경</dt>
                <dd className="mono">${fold.runtimeText}</dd>
              `}
              ${fold.faultText !== null && html`
                <dt>문제</dt>
                <dd data-fault=${keeperFaultLight(fold.faultState)} data-testid=${fold.faultTestId}>${fold.faultText}</dd>
              `}
            </dl>
            <button type="button" className="btn-ghost ln-wake-btn" onClick=${() => props.onNavigate(ROUTE.pulse)}>
              Observability에서 보기 →
            </button>
          </details>
        `

  const renderSpotlightCard = (item: SpotlightActor) => html`
    <div
      key=${item.key}
      className="ln-spot-card"
      data-testid=${`lanes-spotlight-card-${item.name}`}
      data-tone=${item.tone}
    >
      <button
        type="button"
        className="ln-spot-main"
        onClick=${() => jumpToLane(item.laneId, true)}
        title=${`${item.laneTitle} 카드로 이동`}
      >
        <span className="ln-spot-head">
          <span className="ln-spot-identity">
            <span className="ln-badge-deco" aria-hidden="true">
              <${KeeperBadge} id=${item.name} size="sm" variant="sigil" title="" beat=${item.statusKind === 'running'} />
            </span>
            <span className="ln-spot-name">${item.name}</span>
          </span>
          <span className="ln-spot-status">
            <${ModuleLamps} activity=${item.activity} />
            ${item.statusKind !== 'running' && html`
              <span className="ln-pill" data-tone=${item.tone}>${item.statusLabel}</span>
            `}
            ${item.startedAtMs !== null && turnsObservation !== null && html`
              <${KeeperTurnElapsed}
                startedAt=${item.startedAtMs}
                observedAt=${turnsObservation.observedAt}
                live=${turnsObservation.live}
              />
            `}
          </span>
        </span>
        <span
          className="ln-spot-where"
          title=${item.actorKind === 'keeper'
            ? (item.group === null ? item.laneTitle : `${item.laneTitle} · ${item.group}`)
            : `${item.whereText} · ${item.laneTitle}`}
        >
          ${item.actorKind === 'keeper'
            ? html`
                <span className="ln-truncate">${item.laneTitle}</span>
                ${item.group !== null && html`
                  <span aria-hidden="true">·</span>
                  <span className="ln-truncate">${item.group}</span>
                `}
              `
            : html`
                <span className="ln-truncate mono">${item.whereText}</span>
                <span aria-hidden="true">·</span>
                <span className="ln-truncate">${item.laneTitle}</span>
              `}
        </span>
        <span className="ln-spot-what" data-tone=${item.tone}>${item.whatText}</span>
        ${item.taskSummaryText !== null && html`
          <span className="ln-spot-task mono">${item.taskSummaryText}</span>
        `}
        ${item.whyText !== null && html`
          <span className="ln-spot-why">${item.whyText}</span>
        `}
      </button>

      ${(item.actorKind === 'keeper' || item.runtimeText !== null || item.faultText !== null) && html`
        <div className="ln-spot-foot">
          ${renderFoldedDetail({
            label: item.name,
            testId: `lanes-spotlight-fold-${item.name}`,
            faultTestId: `lanes-spotlight-fault-${item.name}`,
            runtimeText: item.runtimeText,
            faultText: item.faultText,
            faultState: item.faultState,
          })}
          ${item.actorKind === 'keeper' && html`
            <button
              type="button"
              className="btn-ghost ln-wake-btn"
              onClick=${() => props.onNavigate(keeperPath(item.name, 'chat'))}
            >
              채팅
            </button>
          `}
        </div>
      `}
    </div>
  `

  const renderModulePipeline = (card: WorkflowLaneCard) => {
    const ordered = orderModulesForChain(card.modules, card.moduleEdges)
    const edgeStateByPair = new Map<string, LaneModuleEdge['state']>()
    for (const e of card.moduleEdges) {
      if (e.fromModuleId !== null) {
        edgeStateByPair.set(`${e.fromModuleId}\0${e.toModuleId}`, e.state)
      }
    }

    return html`
      <div className="ln-module-bar" aria-label="Add-on 파이프라인">
        <span className="ln-module-bar-label">Add-on 체인</span>
        <div className="ln-module-chain">
          ${card.laneSchedules.map((row) => {
            const [stText, stTone] = scheduleStatus(row.status)
            return html`
              <span key=${scheduleKey(row)} className="ln-chain-group">
                <button
                  type="button"
                  className="ln-mod-chip ln-mod-chip--sched"
                  data-tone=${stTone}
                  onClick=${() => inspectSchedule(row)}
                >
                  <${ScheduleLed} drive=${scheduleDrive(row)} />
                  <span>${scheduleTitle(row)}</span>
                  ${scheduleDrive(row) === 'waiting' && row.nextDueUnix !== null && html`<${ScheduleUntil} dueUnix=${row.nextDueUnix} />`}
                  <span className="ln-pill" data-tone=${stTone}>${stText}</span>
                  <span className="ln-mod-chip-sub tnum">${scheduleRepeatText(row)}</span>
                </button>
                ${ordered.length > 0 && html`
                  <span className="ln-chain-arrow" data-live=${scheduleDrive(row) === 'live' ? 'true' : 'false'} aria-hidden="true">→</span>
                `}
              </span>
            `
          })}
          ${ordered.map((mod, idx) => {
            const prev = idx > 0 ? ordered[idx - 1]! : null
            const edgeState = prev !== null ? edgeStateByPair.get(`${prev.id}\0${mod.id}`) : undefined
            const hasDirectEdge = edgeState !== undefined
            const edgeLive = edgeState === 'connected'
            return html`
              <span key=${mod.id} className="ln-chain-group">
                ${idx > 0 && html`
                  <span
                    className="ln-chain-arrow"
                    data-live=${edgeLive ? 'true' : 'false'}
                    data-kind=${hasDirectEdge ? 'cable' : 'run'}
                    aria-hidden="true"
                  >
                    ${hasDirectEdge ? '──▶' : '·'}
                  </span>
                `}
                <button
                  type="button"
                  className="ln-mod-chip"
                  data-tone=${LAMP_TONE[mod.lamp]}
                  title=${mod.reasons.length > 0 ? mod.reasons.join(' · ') : undefined}
                  onClick=${() =>
                    mod.installationId
                      ? props.onNavigate(entityPath(ROUTE.lanesAddons, mod.installationId))
                      : inspectModule(mod)}
                >
                  <span className="ln-mod-chip-title">${mod.title}</span>
                  <${AddonLamps} module=${mod} />
                  <span className="ln-mod-chip-sub mono">
                    ${mod.live && mod.instance !== null
                      ? `seq ${mod.instance.observation_seq} · ${mod.instance.rows_count}건`
                      : mod.workerHidden && mod.lamp === 'on'
                        ? '실행 중'
                        : mod.reasons[0]
                          ? `미실행 · ${collapseSingleLine(mod.reasons[0], 56) ?? mod.reasons[0]}`
                          : '미실행'}
                    ${mod.live && mod.lamp === 'trouble' && mod.reasons[0]
                      ? ` · 오류: ${collapseSingleLine(mod.reasons[0], 48) ?? mod.reasons[0]}`
                      : ''}
                    ${mod.live && mod.lamp === 'on' && mod.wiring !== null && mod.wiring.ok && mod.wiring.value.exportedTools.length > 0
                      ? ` · 도구 ${mod.wiring.value.exportedTools.length}개`
                      : ''}
                    ${mod.openAsks > 0 ? ` · 질문 ${mod.openAsks}` : ''}
                  </span>
                </button>
              </span>
            `
          })}
        </div>
      </div>
    `
  }

  const renderSwimlaneRow = (card: WorkflowLaneCard, k: LaneKeeperNode) => {
    const tone = keeperTone(k)
    const detail = keeperDetail(k)
    const hasUnreadSub = k.subscriptions.some((p) => subscriptionState(p) === 'unread')
    const hasLiveInbound = k.inboundSchedules.some((item) => scheduleDrive(item.row) === 'live')
    const inLive = hasLiveInbound || hasUnreadSub || (k.running && k.turnStartReasons.length > 0)
    const outLive =
      (k.running && (k.assignedTasks.length > 0 || k.turnTaskId !== null))
      || (k.activeTaskCount > 0 && k.externalConnection !== 'disconnected')

    const taskBucketKey = `keeper:${card.id}::${k.name}`
    const tasksExpanded = Boolean(expandedTaskBuckets[taskBucketKey])
    // The Task the running turn works on leads, so a collapsed list never hides the work that moves now.
    const orderedTasks = [
      ...k.assignedTasks.filter((task) => taskDrive(task, k, turnView) === 'this_turn'),
      ...k.assignedTasks.filter((task) => taskDrive(task, k, turnView) !== 'this_turn'),
    ]
    const visibleTasks = tasksExpanded ? orderedTasks : orderedTasks.slice(0, TASKS_COLLAPSED_LIMIT)
    const hiddenTaskCount = k.assignedTasks.length - visibleTasks.length

    const scheduleBucketKey = `schedules:${card.id}::${k.name}`
    const schedulesExpanded = Boolean(expandedTaskBuckets[scheduleBucketKey])
    const foldedSchedules = foldSchedules(k.inboundSchedules, schedulesExpanded, SCHEDULES_COLLAPSED_LIMIT)
    const visibleSchedules = foldedSchedules.visible
    const hiddenScheduleCount = foldedSchedules.hidden
    const defaultGoalId = k.assignedTasks.find((t) => t.goalId !== null)?.goalId ?? card.goals[0]?.id

    const hasQueueDisplay =
      k.waitingUnavailable !== null || k.queuedHoldingCount > 0 || k.waitingHeads.length > 0
    const hasAnyInput =
      k.inboundSchedules.length > 0 || k.subscriptions.length > 0 || hasQueueDisplay
    // The cables that can wake this Keeper are its triggers too; the band at the top of the card lists them.
    const cableInputLabel = keeperCableInputLabel(cablesByLane.get(card.id) ?? [], k)
    const emptyInputLabel =
      k.actorKind === 'external_agent'
        ? k.externalConnection === 'disconnected'
          ? '외부 세션 또는 옛 Keeper'
          : '외부 도구 세션'
        : k.actorKind === 'unknown'
          ? 'Keeper 확인 중'
          : cableInputLabel ?? '직접 지시 · 자율'

    return html`
      <div
        key=${k.name}
        className="ln-flow-row"
        data-running=${k.running ? 'true' : 'false'}
        data-tone=${tone}
      >
        <div className="ln-cell ln-cell--in" aria-label=${`${k.name} 입력과 대기열`}>
          ${!hasAnyInput
            ? html`
                <div className="ln-empty-slot ln-empty-slot--compact">
                  <span>${emptyInputLabel}</span>
                  ${canWrite && k.actorKind === 'keeper' && html`
                    <button
                      type="button"
                      className="btn-ghost ln-wake-btn"
                      onClick=${() => setComposerInit({ keeper: k.name, goalId: defaultGoalId })}
                    >
                      + 예약
                    </button>
                  `}
                </div>
              `
            : html`
                ${visibleSchedules.map(({ row, directedByKeeper }) => {
                  const [stText, stTone] = scheduleStatus(row.status)
                  const [runText] = runStatus(row.lastWake, row.queueStatus)
                  const peerLaneId = directedByKeeper !== null ? laneIdByKeeper.get(directedByKeeper) : undefined
                  const isCrossCard = peerLaneId !== undefined && peerLaneId !== card.id
                  return html`
                    <div key=${scheduleKey(row)} className="ln-inbound-item">
                      ${directedByKeeper !== null && isCrossCard && html`
                        <button
                          type="button"
                          className="ln-peer-jump mono"
                          data-testid=${`lane-directive-from-${k.name}-${directedByKeeper}`}
                          aria-label=${`${directedByKeeper} 흐름으로 이동`}
                          onClick=${() => jumpToLane(peerLaneId, true)}
                          title=${`${directedByKeeper} 흐름으로 이동`}
                        >
                          지령 · ${directedByKeeper} ↗
                        </button>
                      `}
                      <button
                        type="button"
                        className="ln-node ln-node--clickable ln-node--compact"
                        data-tone=${stTone}
                        onClick=${() => inspectSchedule(row)}
                      >
                        ${directedByKeeper !== null && !isCrossCard && html`
                          <span className="ln-directive-tag mono">지령 · ${directedByKeeper} →</span>
                        `}
                        <span className="ln-node-top">
                          <span className="ln-node-title"><${ScheduleLed} drive=${scheduleDrive(row)} />${scheduleTitle(row)}</span>
                          <span className="ln-sched-tail">
                            ${scheduleDrive(row) === 'waiting' && row.nextDueUnix !== null && html`<${ScheduleUntil} dueUnix=${row.nextDueUnix} />`}
                            <span className="ln-pill" data-tone=${stTone}>${stText}</span>
                          </span>
                        </span>
                        <span className="ln-node-sub tnum">
                          ${scheduleRepeatText(row)}${row.nextDueAt ? ` · 다음 ${scheduleTime(row.nextDueAt)}` : ''} · ${runText}
                        </span>
                      </button>
                    </div>
                  `
                })}
                ${(hiddenScheduleCount > 0 || (schedulesExpanded && foldedSchedules.ordered.length > SCHEDULES_COLLAPSED_LIMIT)) && html`
                  <button
                    key="schedules-toggle"
                    type="button"
                    className=${`btn-ghost ln-wake-btn ln-more-btn${hiddenScheduleCount > 0 ? ' tnum' : ''}`}
                    data-testid=${hiddenScheduleCount > 0 ? `lane-schedules-more-${card.id}-${k.name}` : `lane-schedules-less-${card.id}-${k.name}`}
                    aria-expanded=${hiddenScheduleCount === 0}
                    aria-label=${hiddenScheduleCount > 0 ? `${k.name} 예약 +${hiddenScheduleCount}건 더 보기` : `${k.name} 예약 접기`}
                    onClick=${() => toggleTaskBucket(scheduleBucketKey)}
                  >
                    ${hiddenScheduleCount > 0 ? `예약 +${hiddenScheduleCount}건 더 보기` : '예약 접기'}
                  </button>
                `}

                ${k.subscriptions.map((patch) => {
                  const state = subscriptionState(patch)
                  const subscriptionLampOf = subscriptionLamp(state)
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
                    <div
                      key=${subKey}
                      className="ln-sub-chip"
                      data-tone=${unread > 0 ? 'warn' : brokenNote ? 'bad' : 'idle'}
                    >
                      <span className="mono ln-sub-label">
                        <${GateLed} light=${subscriptionLampOf.light} label=${subscriptionLampOf.label} />구독 ${sub.installationId}/${sub.outputId}${unread > 0 ? ` (+${unread})` : brokenNote}
                      </span>
                      ${isAdmin && editableSubConfig !== null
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

                ${hasQueueDisplay && html`
                  <div
                    className="ln-queue-box"
                    data-tone=${k.needsOperatorStart || k.waitingUnavailable !== null ? 'warn' : 'idle'}
                  >
                    ${k.waitingUnavailable !== null
                      ? html`
                          <span className="ln-queue-head">대기 목록 읽기 실패</span>
                          ${k.waitingUnavailable.reason && html`
                            <span className="ln-queue-item" title=${k.waitingUnavailable.reason}>
                              ${k.waitingUnavailable.reason}
                            </span>
                          `}
                        `
                      : html`
                          <span className="ln-queue-head tnum">
                            대기열 ${k.queuedHoldingCount}건
                            ${k.needsOperatorStart && html`<span className="ln-pill" data-tone="warn">기동 필요</span>`}
                          </span>
                          ${k.waitingHeads.map((head, idx) => html`
                            <span
                              key=${`${head.source}-${idx}`}
                              className="ln-queue-item"
                              title=${head.what}
                            >
                              ${head.what}
                            </span>
                          `)}
                        `}
                  </div>
                `}
              `}
        </div>

        <div className="ln-connector" data-live=${inLive ? 'true' : 'false'} aria-hidden="true">
          <span className="ln-connector-line"></span>
          <span className="ln-connector-head"></span>
        </div>

        <div
          className="ln-cell ln-cell--actor ln-node"
          data-testid=${`lane-keeper-${k.name}`}
          data-tone=${tone}
        >
          <div className="ln-actor-top">
            <div className="ln-actor-id">
              <span className="ln-badge-deco" aria-hidden="true">
                <${KeeperBadge} id=${k.name} size="sm" variant="sigil" title="" beat=${k.running} />
              </span>
              ${k.actorKind === 'keeper'
                ? html`
                    <button
                      type="button"
                      className="ln-actor-link"
                      onClick=${() => props.onNavigate(keeperPath(k.name, 'chat'))}
                    >
                      ${k.name}
                    </button>
                  `
                : html`<span className="ln-actor-name mono">${k.name}</span>`}
            </div>
            <div className="ln-actor-badges">
              <${ModuleLamps} activity=${keeperActivity(k, turnView)} />
              ${detail !== null && html`<span className="ln-pill" data-tone=${detail.tone}>${detail.text}</span>`}
              ${k.activeTurnStartedAtMs !== null && turnsObservation !== null && html`
                <${KeeperTurnElapsed}
                  startedAt=${k.activeTurnStartedAtMs}
                  observedAt=${turnsObservation.observedAt}
                  live=${turnsObservation.live}
                />
              `}
            </div>
          </div>

          ${((k.actorKind !== 'keeper' && k.whereSummary.length > 0) || (k.group !== null && card.groups.length > 1)) && html`
            <div className="ln-where-row">
              ${k.actorKind !== 'keeper' && k.whereSummary.map((part) => html`<span key=${part} className="ln-where-chip mono">${part}</span>`)}
              ${k.group !== null && card.groups.length > 1 && html`
                <span className="ln-where-chip">${k.group}</span>
              `}
            </div>
          `}

          ${k.running && k.activeTurnDoing !== null
            ? html`
                <div className="ln-actor-activity">
                  ${(k.turnStartReasons.length > 0 || k.turnTaskId !== null || k.addonToolLinks.length > 0) && html`
                    <div className="ln-reason-row">
                      ${k.turnStartReasons.map((reason) => html`
                        <span key=${reason} className="ln-reason-chip">${reason}</span>
                      `)}
                      ${k.turnTaskId !== null && html`
                        <button
                          type="button"
                          className="ln-reason-chip ln-reason-chip--link mono"
                          onClick=${() => props.onNavigate(entityPath(ROUTE.workTasks, k.turnTaskId!))}
                        >
                          ${k.turnTaskId}
                        </button>
                      `}
                      ${k.addonToolLinks.map((link) => html`
                        <button
                          key=${link.moduleId}
                          type="button"
                          className="ln-reason-chip ln-reason-chip--link mono"
                          data-testid=${`lane-keeper-addon-tool-${k.name}-${link.moduleId}`}
                          title=${`${link.moduleTitle} Add-on 도구: ${link.toolNames.join(', ')}`}
                          onClick=${() =>
                            props.onNavigate(
                              link.installationId ? entityPath(ROUTE.lanesAddons, link.installationId) : ROUTE.lanesAddons,
                            )}
                        >
                          Add-on · ${link.moduleTitle} (${link.toolNames[0]}${link.toolNames.length > 1 ? ` 외 ${link.toolNames.length - 1}` : ''})
                        </button>
                      `)}
                    </div>
                  `}
                  <span
                    className="ln-doing"
                    data-testid=${`lane-keeper-doing-${k.name}`}
                    data-tone=${k.activeTurnDoing.tone}
                  >
                    ${k.activeTurnDoing.phrase}
                  </span>
                  ${k.turnTextTail !== null && html`<span className="ln-tail">${k.turnTextTail}</span>`}
                </div>
              `
            : k.failing && k.blockerText !== null
              ? html`<span className="ln-doing" data-tone="bad">상태 점검 필요</span>`
              : k.needsOperatorStart
                ? html`
                    <span className="ln-doing" data-tone="warn">
                      오프라인 · 대기 ${k.queuedHoldingCount}건
                    </span>
                  `
                : html`
                    <span className="ln-node-sub tnum">
                      진행 Task ${k.activeTaskCount}건
                      ${k.awaitingVerificationCount > 0 ? ` · 검증대기 ${k.awaitingVerificationCount}건` : ''}
                      ${k.turns24h !== null && k.turns24h > 0 ? ` · 24h ${k.turns24h}턴` : ''}
                    </span>
                  `}

          ${renderFoldedDetail({
            label: k.name,
            testId: `lane-keeper-fold-${k.name}`,
            faultTestId:
              k.faultState === 'recovering_turn' ? `lane-keeper-prior-fault-${k.name}` : `lane-keeper-fault-${k.name}`,
            runtimeText: keeperRuntimeText(k),
            faultText: keeperFaultText(k),
            faultState: k.faultState,
          })}

          ${k.outboundDirectives.length > 0 && html`
            <div className="ln-outbound-row">
              ${k.outboundDirectives.map(({ toKeeper, row }) => {
                const peerLaneId = laneIdByKeeper.get(toKeeper)
                const isCrossCard = peerLaneId !== undefined && peerLaneId !== card.id
                return html`
                  <span key=${scheduleKey(row)} className="ln-outbound-item">
                    <button
                      type="button"
                      className="ln-outbound-chip"
                      onClick=${() => inspectSchedule(row)}
                    >
                      <${ScheduleLed} drive=${scheduleDrive(row)} />
                      <span className="ln-truncate mono">지령 → ${toKeeper}</span>
                      <span className="ln-truncate">${scheduleTitle(row)}</span>
                    </button>
                    ${isCrossCard && html`
                      <button
                        type="button"
                        className="ln-peer-jump mono"
                        data-testid=${`lane-directive-to-${k.name}-${toKeeper}`}
                        aria-label=${`${toKeeper} 흐름으로 이동`}
                        onClick=${() => jumpToLane(peerLaneId, true)}
                        title=${`${toKeeper} 흐름으로 이동`}
                      >
                        흐름 ↗
                      </button>
                    `}
                  </span>
                `
              })}
            </div>
          `}
        </div>

        <div className="ln-connector" data-live=${outLive ? 'true' : 'false'} aria-hidden="true">
          <span className="ln-connector-line"></span>
          <span className="ln-connector-head"></span>
        </div>

        <div className="ln-cell ln-cell--tasks" aria-label=${`${k.name} 담당 Task`}>
          ${k.assignedTasks.length === 0
            ? html`
                <div className="ln-empty-slot ln-empty-slot--compact">
                  <span>할당 Task 없음</span>
                  ${canWrite && k.actorKind === 'keeper' && html`
                    <button
                      type="button"
                      className="btn-ghost ln-wake-btn"
                      onClick=${() => setComposerInit({ keeper: k.name, goalId: defaultGoalId })}
                    >
                      + 배치
                    </button>
                  `}
                </div>
              `
            : html`
                <div className="ln-task-list">
                  ${visibleTasks.map((task) => renderTaskChip(task, taskDrive(task, k, turnView)))}
                  ${(hiddenTaskCount > 0 || (tasksExpanded && k.assignedTasks.length > TASKS_COLLAPSED_LIMIT)) && html`
                    <button
                      key="tasks-toggle"
                      type="button"
                      className=${`btn-ghost ln-wake-btn ln-more-btn${hiddenTaskCount > 0 ? ' tnum' : ''}`}
                      data-testid=${hiddenTaskCount > 0 ? `lane-tasks-more-${card.id}-${k.name}` : `lane-tasks-less-${card.id}-${k.name}`}
                      aria-expanded=${hiddenTaskCount === 0}
                      aria-label=${hiddenTaskCount > 0 ? `${k.name} 담당 Task +${hiddenTaskCount}건 더 보기` : `${k.name} 담당 Task 접기`}
                      onClick=${() => toggleTaskBucket(taskBucketKey)}
                    >
                      ${hiddenTaskCount > 0 ? `+${hiddenTaskCount}건 더 보기` : '접기'}
                    </button>
                  `}
                </div>
              `}
        </div>
      </div>
    `
  }

  const renderPatchChips = (card: WorkflowLaneCard) => {
    const touching = patchesByLane.get(card.id)
    if (touching === undefined) return null
    return html`
      <span className="ln-patch-links" role="group" aria-label="걸린 패치" data-testid=${`lane-patches-${card.id}`}>
        <span className="ln-patch-links-label" aria-hidden="true">걸린 패치</span>
        ${touching.map((patch) => {
          const kind = patch.archetype ?? null
          const name = patch.name || patch.id
          const state = patch.enabled ? '켜짐' : '꺼짐'
          return html`
            <button
              key=${patch.id}
              type="button"
              className="ln-patch-chip"
              data-testid=${`lane-patch-chip-${card.id}-${patch.id}`}
              data-enabled=${patch.enabled ? 'true' : 'false'}
              aria-label=${[name, state, ...(kind !== null ? [LANE_ARCHETYPE_META[kind].label] : []), '패치베이에서 열기'].join(' · ')}
              title="패치베이에서 이 패치 열기"
              onClick=${() => props.onNavigate(patchbayPatchPath(patch.id))}
            >
              <span className="ln-patch-chip-name">${name}</span>
              <span className="ln-patch-chip-state">${state}</span>
              ${kind !== null && html`
                <span className="ln-patch-chip-kind" data-archetype=${kind}>${LANE_ARCHETYPE_META[kind].label}</span>
              `}
            </button>
          `
        })}
      </span>
    `
  }

  const peerLaneIdOf = (peer: CablePeer): string | undefined => {
    switch (peer.kind) {
      case 'keeper':
        return laneIdByKeeper.get(peer.name)
      case 'group':
        return soleLaneIdByGroup.get(peer.id)
      case 'goal':
        return laneIdByGoal.get(peer.goalId)
    }
  }

  const renderCableBand = (card: WorkflowLaneCard) => {
    // The band draws only for a flow a cable reaches, and only on a read of the patch list that ran to its
    // end: before the list has read the patches, or after a read that failed, the card says nothing of cables.
    if (!knownPatchbay.read) return null
    return html`
      <${LaneCableBand}
        laneId=${card.id}
        laneTitle=${card.title}
        rows=${cablesByLane.get(card.id) ?? []}
        firingsUnread=${knownPatchbay.firingsError !== null}
        peerLaneOf=${(row: LaneCableRow) => {
          if (row.peer === null) return null
          const peerLaneId = peerLaneIdOf(row.peer)
          if (peerLaneId === undefined || peerLaneId === card.id) return null
          const title = laneTitleById.get(peerLaneId)
          return title === undefined ? null : { id: peerLaneId, title }
        }}
        goalTitleOf=${(goalId: string) => goalTitleById.get(goalId) ?? null}
        onOpenPatch=${(patchId: string) => props.onNavigate(patchbayPatchPath(patchId))}
        onJumpToLane=${(laneId: string) => jumpToLane(laneId)}
      />
    `
  }

  // The way to the rack for a flow no cable reaches, among the buttons that change the flow. It shows only
  // on a read of the patch list that ran to its end, like the band it stands in for.
  const renderCableOpenButton = (card: WorkflowLaneCard) =>
    canWrite && knownPatchbay.read && (cablesByLane.get(card.id) ?? []).length === 0 && html`
      <button
        type="button"
        className="btn-ghost ln-wake-btn"
        data-testid=${`lane-cables-open-${card.id}`}
        title="패치베이에서 무엇이 일어나면 이 흐름을 깨울지 정해요"
        onClick=${() => props.onNavigate(lanesViewPath('patchbay'))}
      >
        + 케이블 연결
      </button>
    `

  const renderGroupChips = (card: WorkflowLaneCard) =>
    card.groups.map((g) => {
      const groupCardCount = laneCountByGroup.get(g) ?? 1
      const isGroupFiltered = activeGroupFilter === g
      if (groupCardCount > 1 || isGroupFiltered) {
        const chipLabel = `그룹:${g} · ${groupCardCount}개 흐름`
        const lensSwitchHint = lens === 'all' || autoShowingAll ? '' : ' (전체 보기로 전환)'
        return html`
          <button
            key=${g}
            type="button"
            className="ln-pill ln-pill--interactive tnum"
            data-tone=${isGroupFiltered ? 'info' : undefined}
            data-testid=${`lane-group-chip-${card.id}-${g}`}
            aria-pressed=${isGroupFiltered}
            aria-label=${`${chipLabel} (${isGroupFiltered ? '전체 기준 · 필터 해제' : '전체 기준 · 같은 그룹 모아 보기'})`}
            title=${isGroupFiltered ? `${g} 그룹 필터 해제 (전체 기준 ${groupCardCount}개 흐름)` : `전체 기준 ${g} 그룹 흐름 ${groupCardCount}개 모아 보기${lensSwitchHint}`}
            onClick=${() => {
              pendingScrollLaneRef.current = null
              if (isGroupFiltered) {
                setGroupFilter(null)
              } else {
                setGroupFilter(g)
                setLens('all')
                setSearchQuery('')
              }
            }}
          >
            ${chipLabel}
          </button>
        `
      }
      if (card.titleSource === 'group_fallback') return null
      return html`<span key=${g} className="ln-pill">그룹:${g}</span>`
    })

  const renderBlockerChips = (card: WorkflowLaneCard) =>
    card.blockers.map((blocker) => {
      const chip = laneBlockerChip(blocker)
      return html`
        <button
          key=${chip.key}
          type="button"
          className="ln-pill ln-pill--interactive"
          data-tone="bad"
          data-testid=${`lane-blocker-${card.id}-${chip.key}`}
          title=${chip.hint}
          onClick=${() => props.onNavigate(chip.path)}
        >
          ${chip.label}
        </button>
      `
    })

  const renderHeadControl = (
    card: WorkflowLaneCard,
    identity: ResolvedLaneIdentity,
    size: LaneHeadSize,
    isLive: boolean,
    tone: 'info' | 'bad' | 'warn' | 'idle',
  ) => {
    const isOpen = openHeadEditorId === card.id
    const headAssignment = autoHeadAssignments.get(card.id)
    const displayCover = headAssignment ? headAssignment.displayCover : (identity.cover ?? identity.autoTheme)
    const displayTheme = headAssignment ? headAssignment.theme : identity.autoTheme
    const displaySeed = headAssignment ? headAssignment.posterSeed : `${card.id}::${card.title}`
    return html`
      <div
        className="ln-head-anchor"
        onClick=${(e: ReactMouseEvent<HTMLDivElement>) => e.stopPropagation()}
      >
        <button
          type="button"
          className=${`ln-head-trigger ln-head-trigger--${size}`}
          data-testid=${`lane-head-btn-${card.id}`}
          aria-haspopup="dialog"
          aria-expanded=${isOpen}
          aria-label=${`${card.title} 종류 · 대표 헤드 설정`}
          title="클릭하여 흐름 종류 · 대표 헤드 설정"
          onClick=${() => setOpenHeadEditorId((cur) => (cur === card.id ? null : card.id))}
        >
          <${LaneHeadTile}
            archetype=${identity.archetype}
            topic=${identity.topic}
            theme=${displayTheme}
            seed=${displaySeed}
            cover=${displayCover}
            autoMode=${headAssignment?.autoMode}
            size=${size}
            live=${isLive}
            tone=${tone}
            alt=""
          />
        </button>
        ${isOpen && html`
          <${LaneHeadPopover}
            testId=${`lane-head-popover-${card.id}`}
            currentArchetype=${identity.archetype}
            currentCover=${identity.cover}
            autoTheme=${identity.autoTheme}
            topic=${identity.topic}
            seed=${`${card.id}::${card.title}`}
            hasOverride=${identity.hasOverride}
            savedOnThisDeviceOnly=${true}
            isAdmin=${isAdmin}
            aiCoverAvailable=${knownPatchbay.aiCoverAvailable}
            aiQuotaExhausted=${aiQuotaExhausted || isAiCoverQuotaExhausted()}
            aiGenerating=${aiGeneratingLaneId === card.id}
            aiStatusNote=${aiNoteByLaneId[card.id] ?? null}
            onGenerateAiCover=${patchbayTransport.generateLaneCover !== undefined
              ? () => { void handleGenerateLaneAiCover(card, identity) }
              : undefined}
            onSelectArchetype=${(nextArch: LaneArchetype | null) => updateLaneHeadPick(card, { archetype: nextArch })}
            onSelectCover=${(nextCover: string | null) => updateLaneHeadPick(card, { cover: nextCover })}
            onResetAuto=${() => updateLaneHeadPick(card, { archetype: null, cover: null })}
            onClose=${() => setOpenHeadEditorId(null)}
          />
        `}
      </div>
    `
  }

  const renderSpecStrip = (card: WorkflowLaneCard, identity: ResolvedLaneIdentity) => {
    const isFlagship = identity.tier === 'flagship'
    // Cables are counted only on a read of the patch list that ran to its end. After a read the server
    // partly refused, a patch the list did not get may still reach the flow, so the count is a floor.
    const cableCount = knownPatchbay.read ? (cablesByLane.get(card.id) ?? []).length : null
    const patchesPartlyRead = knownPatchbay.gap?.kind === 'refused'
    return html`
      <dl
        className=${`ln-spec-grid ${isFlagship ? 'ln-spec-grid--flagship' : 'ln-spec-grid--standard'}`}
        data-testid=${`lane-spec-grid-${card.id}`}
        aria-label="흐름 요약 표"
      >
        <div className="ln-spec-cell">
          <dt>담당</dt>
          <dd className="tnum">${card.keepers.length}명</dd>
        </div>
        <div className="ln-spec-cell">
          <dt>Task</dt>
          <dd className="tnum">${laneTaskSummary(card)}</dd>
        </div>
        <div className="ln-spec-cell">
          <dt>예약</dt>
          <dd className="tnum">${card.schedules.length}</dd>
        </div>
        ${cableCount !== null && html`
          <div className="ln-spec-cell">
            <dt>케이블</dt>
            <dd className="tnum" title=${patchesPartlyRead ? '읽지 못한 패치가 있어 더 있을 수 있어요' : undefined}>
              ${patchesPartlyRead ? `${cableCount} 이상` : cableCount}
            </dd>
          </div>
        `}
        <div className="ln-spec-cell">
          <dt>Add-on</dt>
          <dd className="tnum">${card.modules.length}</dd>
        </div>
      </dl>
    `
  }

  const renderLaneCardBody = (card: WorkflowLaneCard, donePct: number) => {
    const drives = countTaskDrives(card.keepers, turnView)
    const driveSummary = taskDriveSummary(drives)
    const keepersKey = `keepers:${card.id}`
    const keepersUserExpanded = Boolean(expandedTaskBuckets[keepersKey])
    const hasSearch = searchQuery.trim() !== ''
    const urgentKeeperCount = card.keepers.filter(
      (k) => k.running || k.failing || k.needsOperatorStart,
    ).length
    const keepersVisibleLimit = Math.max(KEEPERS_COLLAPSED_LIMIT, urgentKeeperCount)
    const keepersExpanded = keepersUserExpanded || hasSearch
    const visibleKeepers = keepersExpanded ? card.keepers : card.keepers.slice(0, keepersVisibleLimit)
    const hiddenKeepers = keepersExpanded ? [] : card.keepers.slice(visibleKeepers.length)
    const hiddenKeeperCount = hiddenKeepers.length
    let hiddenVerifyCount = 0
    let hiddenQueuedCount = 0
    let hiddenActiveCount = 0
    let hiddenWaitErrCount = 0
    let hiddenRestingCount = 0
    for (const hk of hiddenKeepers) {
      switch (classifyNonUrgentKeeperActivity(hk)) {
        case 'awaiting_verification':
          hiddenVerifyCount += 1
          break
        case 'queued':
          hiddenQueuedCount += 1
          break
        case 'working':
          hiddenActiveCount += 1
          break
        case 'waiting_error':
          hiddenWaitErrCount += 1
          break
        case 'resting':
          hiddenRestingCount += 1
          break
        case null:
          break
      }
    }
    const hiddenKeeperHints: string[] = []
    if (hiddenVerifyCount > 0) hiddenKeeperHints.push(`검증 대기 ${hiddenVerifyCount}명`)
    if (hiddenQueuedCount > 0) hiddenKeeperHints.push(`대기열 ${hiddenQueuedCount}명`)
    if (hiddenActiveCount > 0) hiddenKeeperHints.push(`작업 진행 ${hiddenActiveCount}명`)
    if (hiddenWaitErrCount > 0) hiddenKeeperHints.push(`대기 조회 실패 ${hiddenWaitErrCount}명`)
    if (hiddenRestingCount > 0) hiddenKeeperHints.push(`휴식 ${hiddenRestingCount}명`)
    const hiddenKeeperSuffix = hiddenKeeperHints.length > 0 ? ` (${hiddenKeeperHints.join(' · ')})` : ''

    const unassignedKey = `unassigned:${card.id}`
    const unassignedExpanded = Boolean(expandedTaskBuckets[unassignedKey])
    const visibleUnassigned = unassignedExpanded
      ? card.unassignedTasks
      : card.unassignedTasks.slice(0, UNASSIGNED_TASKS_LIMIT)
    const hiddenUnassigned = card.unassignedTasks.length - visibleUnassigned.length

    return html`
      ${renderCableBand(card)}

      ${(card.modules.length > 0 || card.laneSchedules.length > 0) && renderModulePipeline(card)}

      ${card.keepers.length > 0
        ? html`
            <div className="ln-flow-table">
              <div className="ln-flow-columns" aria-hidden="true">
                <span>입력 · 대기열</span>
                <span></span>
                <span>담당 Keeper</span>
                <span></span>
                <span>담당 Task</span>
              </div>
              ${visibleKeepers.map((k) => renderSwimlaneRow(card, k))}
              ${(hiddenKeeperCount > 0 || (keepersUserExpanded && !hasSearch && card.keepers.length > keepersVisibleLimit)) && html`
                <button
                  key="keepers-toggle"
                  type="button"
                  className=${`btn-ghost ln-wake-btn ln-more-btn${hiddenKeeperCount > 0 ? ' tnum' : ''}`}
                  data-testid=${hiddenKeeperCount > 0 ? `lane-keepers-more-${card.id}` : `lane-keepers-less-${card.id}`}
                  aria-expanded=${hiddenKeeperCount === 0}
                  aria-label=${hiddenKeeperCount > 0 ? `${card.title} +${hiddenKeeperCount}명 작업자 더 보기${hiddenKeeperSuffix}` : `${card.title} 작업자 접기`}
                  onClick=${() => toggleTaskBucket(keepersKey)}
                >
                  ${hiddenKeeperCount > 0 ? `+${hiddenKeeperCount}명 작업자 더 보기${hiddenKeeperSuffix}` : '작업자 접기'}
                </button>
              `}
            </div>
          `
        : html`
            <div className="ln-empty-slot">
              <span>${card.modules.length > 0 ? describeModuleOnlyCard(card.modules) : '배치된 Keeper 없음'}</span>
              ${canWrite && html`
                <button
                  type="button"
                  className="btn-ghost ln-wake-btn"
                  onClick=${() => setComposerInit({ goalId: card.goals[0]?.id })}
                >
                  ${card.modules.length > 0 ? '+ 구독 · Keeper 연결' : '+ Keeper 배치'}
                </button>
              `}
            </div>
          `}

      ${card.unassignedTasks.length > 0 && html`
        <div className="ln-unassigned-strip" aria-label="미할당 대기 Task">
          <span className="ln-unassigned-label tnum">미할당 대기 Task (${card.unassignedTasks.length})</span>
          <div className="ln-unassigned-list">
            ${visibleUnassigned.map((task) => renderTaskChip(task))}
            ${(hiddenUnassigned > 0 || (unassignedExpanded && card.unassignedTasks.length > UNASSIGNED_TASKS_LIMIT)) && html`
              <button
                key="unassigned-toggle"
                type="button"
                className=${`btn-ghost ln-wake-btn${hiddenUnassigned > 0 ? ' tnum' : ''}`}
                data-testid=${hiddenUnassigned > 0 ? `lane-unassigned-more-${card.id}` : `lane-unassigned-less-${card.id}`}
                aria-expanded=${hiddenUnassigned === 0}
                aria-label=${hiddenUnassigned > 0 ? `${card.title} 미할당 Task +${hiddenUnassigned}건 더` : `${card.title} 미할당 Task 접기`}
                onClick=${() => toggleTaskBucket(unassignedKey)}
              >
                ${hiddenUnassigned > 0 ? `+${hiddenUnassigned}건 더` : '접기'}
              </button>
            `}
          </div>
        </div>
      `}

      <footer
        className="ln-goal-foot"
        data-active=${card.stageActivity.goalAttention ? 'true' : 'false'}
        aria-label="Goal 도달 및 검증"
      >
        <span className="ln-goal-foot-label">목표</span>
        <div className="ln-goal-foot-body">
          ${card.goals.length > 0
            ? html`
                <div className="ln-goal-list">
                  ${card.goals.map((goal) => {
                    const gTone = goalPhaseTone(goal.phase)
                    return html`
                      <button
                        key=${goal.id}
                        type="button"
                        className="ln-goal-chip"
                        data-tone=${gTone}
                        data-testid=${`lane-goal-${goal.id}`}
                        onClick=${() =>
                          props.onNavigate(
                            goal.phase === 'Awaiting_confirmation'
                              ? ROUTE.workInbox
                              : entityPath(ROUTE.workGoals, goal.id),
                          )}
                      >
                        <span className="ln-node-top">
                          <span className="ln-node-title">${goal.title}</span>
                          <span className="ln-pill" data-tone=${gTone}>${goalPhaseLabel(goal.phase)}</span>
                        </span>
                        ${goal.measureText && html`<span className="ln-node-sub">${goal.measureText}</span>`}
                        ${goal.phase === 'Awaiting_confirmation' && html`
                          <span className="ln-goal-cta">최종 확인 대기 · Inbox에서 확정 →</span>
                        `}
                      </button>
                    `
                  })}
                </div>
              `
            : card.taskCounts.total === 0
              ? html`<span className="ln-goal-solo">단독 실행</span>`
              : html`<span className="ln-goal-solo">Goal 미연결</span>`}

          ${card.taskCounts.total > 0 && html`
            <div className="ln-goal-progress">
              <div className="ln-node-top tnum">
                <span>Task</span>
                <span>${laneTaskSummary(card)}</span>
              </div>
              ${card.goals.length > 0 && html`
                <div className="ln-progress" aria-hidden="true">
                  <div className="ln-progress-bar" style=${{ width: `${donePct}%` }}></div>
                </div>
              `}
              ${(card.taskCounts.inProgress > 0 || drives.moving > 0 || drives.unknown > 0) && html`
                <span className="ln-goal-moving tnum" data-moving=${driveSummary.light === 'pulse' ? 'true' : 'false'}>
                  <${GateLed} light=${driveSummary.light} />
                  ${driveSummary.text}
                </span>
              `}
              <span className="ln-node-sub tnum">
                대기 ${card.taskCounts.todo} · 진행 ${card.taskCounts.inProgress} · 검증대기 ${card.taskCounts.awaitingVerification}${card.goals.length > 0 ? ` · 완료 ${card.taskCounts.done}` : ''}
              </span>
            </div>
          `}
        </div>
      </footer>
    `
  }

  const renderPrimaryLaneCard = ({ card, identity }: { readonly card: WorkflowLaneCard; readonly identity: ResolvedLaneIdentity }) => {
    const pulse = PULSE_META[card.flowPulse]
    // The ACT lamp carries `running` and the blocker chips name what blocks the flow; the pulse pill stays
    // for what they do not say (attention, standby, dormant).
    const flowActivity = laneActivity(card.keepers, turnView)
    const isLive = card.flowPulse === 'running' || card.stageActivity.triggerActive || card.stageActivity.addonActive
    const keepersSeen = card.keepers.filter((k) => keeperActivity(k, turnView) !== 'unobserved').length
    const donePct = card.taskCounts.total > 0
      ? Math.round((card.taskCounts.done / card.taskCounts.total) * 100)
      : 0
    const archMeta = identity.archetype !== null ? LANE_ARCHETYPE_META[identity.archetype] : null
    const isFlagship = identity.tier === 'flagship'

    return html`
      <article
        key=${card.id}
        ref=${(el: HTMLElement | null) => {
          if (el) laneCardElsRef.current.set(card.id, el)
          else laneCardElsRef.current.delete(card.id)
        }}
        className=${`ln-card ln-card--${identity.tier}`}
        data-testid="lane-workflow-card"
        data-tier=${identity.tier}
        data-archetype=${identity.archetype ?? undefined}
        data-pulse=${card.flowPulse}
        data-live=${isLive ? 'true' : 'false'}
        data-focused=${focusedLaneId === card.id ? 'true' : 'false'}
      >
        <header className=${`ln-card-head ln-card-head--${identity.tier}`}>
          <div className="ln-card-head-main">
            ${renderHeadControl(card, identity, isFlagship ? 'flagship' : 'standard', isLive, pulse.tone)}
            <div className="ln-card-head-copy">
              <div className="ln-card-title-row">
                ${archMeta !== null && html`
                  <span className="ln-pill ln-arch-pill" data-archetype=${archMeta.id}>${archMeta.label}</span>
                `}
                ${identity.hasOverride && html`
                  <span className="ln-pill ln-override-pill" title="사용자가 직접 지정한 흐름 종류/헤드">수동 지정</span>
                `}
                ${flowActivity !== null && html`
                  <${ModuleLamps}
                    activity=${flowActivity}
                    turning=${{ count: card.keepers.filter((k) => keeperActivity(k, turnView) === 'turning').length, of: keepersSeen }}
                  />
                `}
                ${card.flowPulse !== 'blocked' && card.flowPulse !== 'running' && html`
                  <span className="ln-pill" data-tone=${pulse.tone}>${pulse.label}</span>
                `}
                <h2 className=${`ln-card-title ${isFlagship ? 'ln-card-title--flagship' : ''}`}>${card.title}</h2>
              </div>
              <div className="ln-card-meta">
                ${renderBlockerChips(card)}
                ${renderGroupChips(card)}
                ${card.runIds.map((r) => html`<span key=${r} className="ln-pill mono">run:${r}</span>`)}
                ${renderPatchChips(card)}
                ${card.stageActivity.addonActive && html`<span className="ln-pill" data-tone="warn">새 관측 대기</span>`}
                ${laneAwaitsReview(card) && html`<span className="ln-pill" data-tone="warn">검증 · 확인 필요</span>`}
              </div>
              ${renderSpecStrip(card, identity)}
            </div>
          </div>
          <div className="ln-card-actions">
            ${isAdmin && card.modules.length === 0 && html`
              <button type="button" className="btn-ghost ln-wake-btn" onClick=${() => props.onNavigate(ROUTE.lanesAddons)}>
                + Add-on 연결
              </button>
            `}
            ${renderCableOpenButton(card)}
            ${canWrite && html`
              <button
                type="button"
                className="btn-ghost ln-wake-btn"
                onClick=${() => setComposerInit({ keeper: card.keepers.find((k) => k.actorKind === 'keeper')?.name, goalId: card.goals[0]?.id })}
              >
                + Task · 예약 추가
              </button>
            `}
          </div>
        </header>

        ${renderLaneCardBody(card, donePct)}
      </article>
    `
  }

  const renderSlimLaneRow = ({ card, identity }: { readonly card: WorkflowLaneCard; readonly identity: ResolvedLaneIdentity }) => {
    const pulse = PULSE_META[card.flowPulse]
    const isLive = card.flowPulse === 'running' || card.stageActivity.triggerActive || card.stageActivity.addonActive
    const donePct = card.taskCounts.total > 0
      ? Math.round((card.taskCounts.done / card.taskCounts.total) * 100)
      : 0
    const archMeta = identity.archetype !== null ? LANE_ARCHETYPE_META[identity.archetype] : null
    const hasSearch = searchQuery.trim() !== ''
    const isSlimExpanded = Boolean(expandedSlimLanes[card.id]) || hasSearch
    const primarySchedule = card.laneSchedules[0] ?? card.schedules[0] ?? null
    const cableRows = cablesByLane.get(card.id) ?? []
    const cableCounts = laneCableCounts(cableRows)
    // A lane a cable can come into is not left to itself: the cable line says what moves it. A lane whose
    // cables only leave it, or cannot fire now, still runs on its own.
    const movedByCable = cableCounts.waking + cableCounts.telling + cableCounts.entering > 0
    const cadenceLabel = primarySchedule !== null
      ? scheduleRepeatText(primarySchedule)
      : card.modules.length > 0
        ? `Add-on ${card.modules.length}`
        : movedByCable
          ? null
          : '자율'

    return html`
      <article
        key=${card.id}
        ref=${(el: HTMLElement | null) => {
          if (el) laneCardElsRef.current.set(card.id, el)
          else laneCardElsRef.current.delete(card.id)
        }}
        className="ln-card ln-card--slim"
        data-testid="lane-workflow-card"
        data-tier="slim"
        data-archetype=${identity.archetype ?? undefined}
        data-pulse=${card.flowPulse}
        data-live=${isLive ? 'true' : 'false'}
        data-focused="false"
        data-expanded=${isSlimExpanded ? 'true' : 'false'}
      >
        <div className="ln-slim-row">
          <div className="ln-slim-cell ln-slim-cell--head">
            ${renderHeadControl(card, identity, 'slim', isLive, pulse.tone)}
            <h2 className="ln-card-title ln-card-title--slim" title=${card.title}>${card.title}</h2>
          </div>
          <div className="ln-slim-cell ln-slim-cell--arch">
            ${archMeta !== null && html`
              <span className="ln-pill ln-arch-pill" data-archetype=${archMeta.id}>${archMeta.label}</span>
            `}
            ${identity.hasOverride && html`
              <span className="ln-pill ln-override-pill" title="수동 지정됨">수동</span>
            `}
          </div>
          <div className="ln-slim-cell ln-slim-cell--who">
            ${renderGroupChips(card)}
            ${renderPatchChips(card)}
            ${card.keepers.map((k) => html`
              <span
                key=${k.name}
                className="ln-slim-keeper"
                data-testid=${isSlimExpanded ? undefined : `lane-keeper-${k.name}`}
              >
                <span className="ln-badge-deco" aria-hidden="true">
                  <${KeeperBadge} id=${k.name} size="sm" variant="sigil" title="" beat=${k.running} />
                </span>
                ${k.actorKind === 'keeper'
                  ? html`
                      <button
                        type="button"
                        className="ln-actor-link ln-slim-keeper-link"
                        onClick=${() => props.onNavigate(keeperPath(k.name, 'chat'))}
                      >
                        ${k.name}
                      </button>
                    `
                  : html`<span className="ln-slim-keeper-name mono">${k.name}</span>`}
              </span>
            `)}
            ${card.keepers.length === 0 && card.modules.length > 0 && html`
              <span className="ln-slim-muted">독립 Add-on ${card.modules.length}개</span>
            `}
          </div>
          <div className="ln-slim-cell ln-slim-cell--status">
            <span className="ln-pill" data-tone=${pulse.tone}>${pulse.label}</span>
            ${cadenceLabel !== null && html`<span className="ln-slim-muted tnum">${cadenceLabel}</span>`}
            <${LaneCableSummary} laneId=${card.id} rows=${cableRows} />
          </div>
          <div className="ln-slim-cell ln-slim-cell--tasks">
            <span className="ln-slim-task-count tnum">
              ${card.taskCounts.total > 0 ? laneTaskSummary(card) : '—'}
            </span>
            ${isSlimExpanded && renderCableOpenButton(card)}
            ${canWrite && html`
              <button
                type="button"
                className="btn-ghost ln-wake-btn"
                onClick=${() => setComposerInit({ keeper: card.keepers.find((k) => k.actorKind === 'keeper')?.name, goalId: card.goals[0]?.id })}
              >
                + Task · 예약
              </button>
            `}
          </div>
          <div className="ln-slim-cell ln-slim-cell--toggle">
            <button
              type="button"
              className="btn-ghost ln-wake-btn ln-slim-toggle"
              data-testid=${`lane-slim-expand-${card.id}`}
              aria-expanded=${isSlimExpanded}
              onClick=${() =>
                setExpandedSlimLanes((prev) => ({ ...prev, [card.id]: !prev[card.id] }))}
            >
              ${isSlimExpanded ? '접기 ▴' : '펼치기 ▾'}
            </button>
          </div>
        </div>
        ${isSlimExpanded && html`
          <div className="ln-slim-detail">
            ${renderLaneCardBody(card, donePct)}
          </div>
        `}
      </article>
    `
  }

  const visibleSpotlight = showAllSpotlight
    ? snapshot.spotlight
    : snapshot.spotlight.slice(0, SPOTLIGHT_COLLAPSED_LIMIT)
  const hiddenSpotlightCount = snapshot.spotlight.length - visibleSpotlight.length
  const hasProvisionalExternalAssignees =
    graphql.agentsInitialLoading
    && listingObs.kind === 'value'
    && execTasksObs.kind === 'value'
    && visibleLanes.some((c) =>
      c.keepers.some((k) => k.actorKind === 'external_agent' && k.externalConnection === 'unknown'),
    )

  // In the Patchbay view the board draws nothing and stays mounted: its effects, the page's sync mark among them, keep running.
  if (viewMode === 'patchbay') return null

  return html`
      ${sourceWarnings.length > 0 && html`
        <div className="ap-error" role="alert" data-testid="lanes-source-warnings">
          ${sourceWarnings.join(' · ')}
        </div>
      `}

      ${retainedSources.length > 0 && html`
        <div className="ap-error sev-warn" role="status" data-testid="lanes-source-retained">
          ${RETAINED_VALUE_NOTE}: ${retainedSources.join(' · ')}
        </div>
      `}

      ${knownPatchbay.gap !== null && html`
        <div className="ap-error sev-warn" role="status" data-testid="lanes-patch-list-gap" data-gap=${knownPatchbay.gap.kind}>
          ${patchListGapNote(knownPatchbay.gap)}
        </div>
      `}

      ${hasProvisionalExternalAssignees && html`
        <div className="ln-provisional-note" role="status" aria-live="polite" data-testid="lanes-agents-provisional-hint">
          접속 에이전트 확인 중 — 미접속 세션 분리가 곧 반영됩니다.
        </div>
      `}

      <dl className="ln-kpi-strip" aria-label="흐름 요약">
        <div className="ln-kpi">
          <dt>활성 흐름 / 전체</dt>
          <dd className="tnum">
            ${anyInitialLoading && snapshot.summary.laneCount === 0
              ? '…'
              : `${snapshot.summary.activeFlowCount} / ${snapshot.summary.laneCount}`}
          </dd>
        </div>
        <div className="ln-kpi" data-tone=${snapshot.summary.runningKeeperCount > 0 ? 'info' : undefined}>
          <dt>실행 중 Keeper</dt>
          <dd className="tnum">
            ${listingObs.kind === 'loading' || turnsObs.kind === 'loading'
              ? '…'
              : listingObs.kind === 'failed' || turnsObs.kind === 'failed'
                ? '—'
                : snapshot.summary.runningKeeperCount}
          </dd>
        </div>
        <div
          className="ln-kpi"
          data-tone=${snapshot.summary.blockedCount > 0 ? 'bad' : snapshot.summary.attentionFlowCount > 0 ? 'warn' : undefined}
        >
          <dt>막힘 · 주의 흐름</dt>
          <dd className="tnum">
            ${anyInitialLoading && snapshot.summary.laneCount === 0 ? '…' : snapshot.summary.attentionFlowCount}
          </dd>
        </div>
        <div className="ln-kpi" data-tone=${snapshot.summary.pendingSignalCount > 0 ? 'warn' : undefined}>
          <dt>대기 관측 · 예약</dt>
          <dd className="tnum">
            ${schedObs.kind === 'loading' && addonsObs.kind === 'loading' ? '…' : snapshot.summary.pendingSignalCount}
          </dd>
        </div>
        <div className="ln-kpi" data-tone=${!goalsKnown ? undefined : snapshot.summary.attentionGoalCount > 0 ? 'warn' : 'ok'}>
          <dt>검증 · 확인 대기 Goal</dt>
          <dd className="tnum">
            ${graphql.goalsInitialLoading ? '…' : graphql.goalsFailed ? '—' : snapshot.summary.attentionGoalCount}
          </dd>
        </div>
      </dl>

      ${snapshot.spotlight.length > 0 && html`
        <section className="ln-spotlight" data-testid="lanes-live-spotlight" aria-label="지금 누가 어디서 무엇을">
          <header className="ln-spotlight-head">
            <div className="ln-spotlight-title-wrap">
              <h2 className="ln-spotlight-title">지금 누가 · 어디서 · 무엇을</h2>
              <span className="ln-pill tnum" data-tone=${snapshot.summary.runningKeeperCount > 0 ? 'info' : 'warn'}>
                ${snapshot.spotlight.length}명 가동 · 주목
              </span>
            </div>
            ${(hiddenSpotlightCount > 0 || (showAllSpotlight && snapshot.spotlight.length > SPOTLIGHT_COLLAPSED_LIMIT)) && html`
              <button
                key="spotlight-toggle"
                type="button"
                className=${`btn-ghost ln-wake-btn${showAllSpotlight ? '' : ' tnum'}`}
                data-testid="lanes-spotlight-toggle"
                aria-expanded=${showAllSpotlight}
                aria-label=${showAllSpotlight ? '가동 · 주목 목록 접기' : `가동 · 주목 +${hiddenSpotlightCount}명 더 보기`}
                onClick=${() => setShowAllSpotlight((v) => !v)}
              >
                ${showAllSpotlight ? '접기' : `+${hiddenSpotlightCount}명 더 보기`}
              </button>
            `}
          </header>
          <div className="ln-spotlight-grid">
            ${visibleSpotlight.map(renderSpotlightCard)}
          </div>
        </section>
      `}

      ${(snapshot.addonServices.length > 0 || snapshot.summary.refusedAddonCount > 0) && html`
        <section className="ln-addon-strip" data-testid="lanes-addon-services" aria-label="Add-on 연결 및 도구 현황">
          <header className="ln-addon-strip-head">
            <div className="ln-spotlight-title-wrap">
              <h2 className="ln-spotlight-title">Add-on 연결 · 도구 현황</h2>
              <span className="ln-pill tnum" data-tone=${snapshot.summary.liveAddonCount > 0 ? 'ok' : undefined}>
                ${snapshot.summary.liveAddonCount} / ${snapshot.addonServices.length} 켜짐
              </span>
              ${snapshot.summary.refusedAddonCount > 0 && html`
                <button
                  type="button"
                  className="ln-pill ln-pill--interactive tnum"
                  data-tone="bad"
                  data-testid="lanes-addon-refused-link"
                  onClick=${() => props.onNavigate(ROUTE.lanesAddons)}
                >
                  읽히지 않은 선언 ${snapshot.summary.refusedAddonCount}건
                </button>
              `}
            </div>
            <button
              type="button"
              className="btn-ghost ln-wake-btn"
              onClick=${() => props.onNavigate(ROUTE.lanesAddons)}
            >
              Add-on 랙 관리 →
            </button>
          </header>
          ${snapshot.addonServices.length > 0 && html`
            <div className="ln-addon-strip-list">
              ${snapshot.addonServices.map((svc) => {
                const tooltipParts = [svc.title, describeAddonServiceRole(svc)]
                if (svc.sampleTools.length > 0) {
                  const extra = svc.exportedToolCount > svc.sampleTools.length
                    ? ` 외 ${svc.exportedToolCount - svc.sampleTools.length}`
                    : ''
                  tooltipParts.push(`도구: ${svc.sampleTools.join(', ')}${extra}`)
                }
                if (svc.subscribedKeepers.length > 0) tooltipParts.push(`구독: ${svc.subscribedKeepers.join(', ')}`)
                if (svc.activeCallerKeepers.length > 0) tooltipParts.push(`호출 중: ${svc.activeCallerKeepers.join(', ')}`)
                if (svc.issueReason !== null) tooltipParts.push(`사유: ${svc.issueReason}`)
                return html`
                  <button
                    key=${svc.moduleId}
                    type="button"
                    className="ln-addon-svc-chip"
                    data-testid=${`lanes-addon-service-${svc.moduleId}`}
                    data-tone=${LAMP_TONE[svc.lamp]}
                    title=${tooltipParts.join(' · ')}
                    onClick=${() =>
                      props.onNavigate(
                        svc.installationId ? entityPath(ROUTE.lanesAddons, svc.installationId) : ROUTE.lanesAddons,
                      )}
                  >
                    <span className="ln-addon-svc-top">
                      <span className="ln-addon-svc-title">${svc.title}</span>
                      <${AddonLamps} module=${svc} />
                    </span>
                    <span className=${`ln-addon-svc-meta${svc.exportedToolCount > 0 || svc.observationSeq !== null || svc.openAsks > 0 || svc.unreadableSubscriberCount > 0 ? ' tnum' : ''}`}>
                      ${describeAddonServiceRole(svc)}
                      ${svc.role !== 'subscription_feed' && svc.subscribedKeepers.length > 0
                        ? ` · 구독 ${svc.subscribedKeepers.join(', ')}${formatSubscriptionNote(svc)}`
                        : ''}
                      ${svc.unreadableSubscriberCount > 0 ? ` · 권한 없음 ${svc.unreadableSubscriberCount}` : ''}
                      ${svc.activeCallerKeepers.length > 0 ? ` · 호출 중: ${svc.activeCallerKeepers.join(', ')}` : ''}
                      ${svc.openAsks > 0 ? ` · 질문 ${svc.openAsks}` : ''}
                      ${((!svc.live && !svc.workerHidden) || svc.lamp === 'trouble') && svc.issueReason !== null
                        ? ` · ${collapseSingleLine(svc.issueReason, 44) ?? svc.issueReason}`
                        : ''}
                    </span>
                  </button>
                `
              })}
            </div>
          `}
        </section>
      `}

      ${showFilterBar && html`
        <div className="ln-filter-bar" data-testid="lanes-filter-bar" role="region" aria-label="흐름 필터 및 검색">
          <div className="ln-filter-left">
            <div className="ln-lens-group" role="group" aria-label="흐름 보기 기준">
              <button
                type="button"
                className="ln-lens-btn"
                data-testid="lanes-lens-active"
                aria-pressed=${lens === 'active'}
                onClick=${() => {
                  pendingScrollLaneRef.current = null
                  setLens('active')
                }}
              >
                활성 흐름 <span className="tnum">${lensCounts.active}</span>
              </button>
              <button
                type="button"
                className="ln-lens-btn"
                data-testid="lanes-lens-blocked"
                data-tone=${lensCounts.blocked > 0 ? 'warn' : undefined}
                aria-pressed=${lens === 'blocked'}
                onClick=${() => {
                  pendingScrollLaneRef.current = null
                  setLens('blocked')
                }}
              >
                막힘 · 주의 <span className="tnum">${lensCounts.blocked}</span>
              </button>
              <button
                type="button"
                className="ln-lens-btn"
                data-testid="lanes-lens-all"
                aria-pressed=${lens === 'all'}
                onClick=${() => {
                  pendingScrollLaneRef.current = null
                  setLens('all')
                }}
              >
                전체 <span className="tnum">${lensCounts.all}</span>
              </button>
            </div>
            ${snapshot.lanes.length > 0 && html`
              <div className="ln-arch-filter" role="group" aria-label="흐름 종류 필터">
                <button
                  type="button"
                  className="ln-arch-filter-btn"
                  data-testid="lanes-arch-all"
                  aria-pressed=${archetypeFilter === null}
                  onClick=${() => {
                    pendingScrollLaneRef.current = null
                    setArchetypeFilter(null)
                  }}
                >
                  전체
                </button>
                ${LANE_ARCHETYPES.map((meta) => html`
                  <button
                    key=${meta.id}
                    type="button"
                    className="ln-arch-filter-btn"
                    data-testid=${`lanes-arch-${meta.id}`}
                    aria-pressed=${archetypeFilter === meta.id}
                    onClick=${() => {
                      pendingScrollLaneRef.current = null
                      setArchetypeFilter((cur) => (cur === meta.id ? null : meta.id))
                    }}
                  >
                    ${meta.label}
                  </button>
                `)}
              </div>
            `}
          </div>
          <div className="ln-filter-right">
            ${activeGroupFilter !== null && html`
              <button
                type="button"
                className="ln-pill ln-pill--interactive tnum"
                data-tone="info"
                data-testid="lanes-group-filter-clear"
                aria-label=${`그룹:${activeGroupFilter} 필터 해제`}
                title=${`${activeGroupFilter} 그룹 필터 해제`}
                onClick=${() => {
                  pendingScrollLaneRef.current = null
                  setGroupFilter(null)
                }}
              >
                그룹:${activeGroupFilter} 필터<span aria-hidden="true"> ×</span>
              </button>
            `}
            ${autoShowingAll && html`
              <span className="ln-pill">활성 흐름 없음 · 전체 표시 중</span>
            `}
            ${snapshot.summary.hiddenAddonCount > 0 && html`
              <span
                className="ln-pill"
                title="선언되지 않고 종료된 과거 Add-on 인스턴스는 흐름 보드에서 자동 숨김됩니다. Add-on 랙에서 확인할 수 있습니다."
              >
                종료 Add-on ${snapshot.summary.hiddenAddonCount}건 숨김
              </span>
            `}
            <input
              ref=${searchInputRef}
              type="search"
              className="ln-search-input"
              data-testid="lanes-search-input"
              aria-label="흐름, Keeper, Task, Goal, 예약, Add-on 검색"
              placeholder="Keeper · Task ID · Goal · 예약 검색…"
              value=${searchQuery}
              onFocus=${() => {
                searchFocusedRef.current = true
              }}
              onBlur=${(e: SyntheticEvent<HTMLInputElement>) => {
                if (e.currentTarget.isConnected) searchFocusedRef.current = false
              }}
              onSelect=${(e: SyntheticEvent<HTMLInputElement>) => {
                if (document.activeElement === e.currentTarget) {
                  searchSelectionRef.current = {
                    start: e.currentTarget.selectionStart,
                    end: e.currentTarget.selectionEnd,
                  }
                }
              }}
              onChange=${(e: SyntheticEvent<HTMLInputElement>) => {
                pendingScrollLaneRef.current = null
                if (document.activeElement === e.currentTarget) {
                  searchFocusedRef.current = true
                  searchSelectionRef.current = {
                    start: e.currentTarget.selectionStart,
                    end: e.currentTarget.selectionEnd,
                  }
                }
                setSearchQuery(e.currentTarget.value)
              }}
            />
          </div>
        </div>
      `}

      <div className="ln-board">
        ${snapshot.lanes.length === 0
          ? html`
              <div className="ap-card" data-testid="lanes-empty-state">
                <p className="ap-muted">
                  ${anyInitialLoading
                    ? '로딩 중…'
                    : sourceWarnings.length > 0
                      ? '일부 원본 데이터를 읽지 못해 작업 흐름을 완전히 표시할 수 없습니다. 새로고침으로 다시 시도하세요.'
                      : searchQuery.trim() !== ''
                        ? visibleDisconnectedSessions.length > 0
                          ? `연결된 활성 작업 흐름은 없으며, 검색 조건에 일치하는 미접속 세션 · 옛 Keeper 보유 Task ${visibleDisconnectedSessions.length}세션(${visibleDisconnectedTaskCount}건)이 아래에 표시됩니다.`
                          : '현재 검색 조건에 맞는 작업 흐름이나 미접속 세션 · 옛 Keeper 보유 Task가 없습니다.'
                        : snapshot.disconnectedSessions.length > 0
                          ? `연결된 활성 작업 흐름은 없으며, 아래 미접속 세션 · 옛 Keeper 보유 Task ${snapshot.disconnectedSessions.length}세션(${snapshot.summary.disconnectedSessionTaskCount}건)이 유지되고 있습니다.`
                          : '아직 연결된 작업 흐름이 없습니다. Keeper 를 배치하거나 예약·Add-on 을 연결해 시작하세요.'}
                </p>
                <div className="ap-placeholder-actions">
                  ${searchQuery.trim() !== '' && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      data-testid="lanes-empty-reset-search"
                      onClick=${() => setSearchQuery('')}
                    >
                      검색 초기화
                    </button>
                  `}
                  ${canWrite && html`
                    <button type="button" className="btn-primary" onClick=${() => setComposerInit({})}>
                      + 첫 작업 흐름 배치
                    </button>
                  `}
                  <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.workGoals)}>
                    Goals 보기
                  </button>
                  ${snapshot.summary.hiddenAddonCount > 0 && html`
                    <span
                      className="ln-pill"
                      title="선언되지 않고 종료된 과거 Add-on 인스턴스는 흐름 보드에서 자동 숨김됩니다. Add-on 랙에서 확인할 수 있습니다."
                    >
                      종료 Add-on ${snapshot.summary.hiddenAddonCount}건 숨김
                    </span>
                  `}
                </div>
              </div>
            `
          : visibleLanes.length === 0
            ? html`
                <div className="ap-card ln-filter-empty" data-testid="lanes-filter-empty">
                  <p className="ap-muted">
                    ${visibleDisconnectedSessions.length > 0 && searchQuery.trim() !== ''
                      ? `플로우 카드 0건 · 아래 미접속 세션 · 옛 Keeper 보유 Task ${visibleDisconnectedSessions.length}세션(${visibleDisconnectedTaskCount}건)이 일치합니다.`
                      : '현재 필터 조건에 맞는 작업 흐름이 없습니다.'}
                  </p>
                  <button
                    type="button"
                    className="btn-ghost"
                    onClick=${() => {
                      setLens('all')
                      setArchetypeFilter(null)
                      setSearchQuery('')
                      setGroupFilter(null)
                    }}
                  >
                    전체 ${snapshot.lanes.length}개 흐름 보기
                  </button>
                </div>
              `
            : html`
                ${primaryLaneEntries.length > 0 && html`
                  <section
                    className="ln-zone ln-zone--primary"
                    data-testid="lanes-zone-primary"
                    aria-label="움직이는 흐름"
                  >
                    <header className="ln-zone-head">
                      <span className="ln-zone-name">움직이는 흐름</span>
                      <span className="ln-zone-count tnum">${primaryLaneEntries.length}개 흐름</span>
                    </header>
                    <div className="ln-zone-list">
                      ${primaryLaneEntries.map(renderPrimaryLaneCard)}
                    </div>
                  </section>
                `}
                ${quietLaneEntries.length > 0 && html`
                  <section
                    className="ln-zone ln-zone--compact"
                    data-testid="lanes-zone-compact"
                    aria-label="조용한 흐름"
                  >
                    <header className="ln-zone-head">
                      <span className="ln-zone-name">조용한 흐름</span>
                      <span className="ln-zone-count tnum">${quietLaneEntries.length}개 흐름</span>
                    </header>
                    ${quietOpenEntries.length > 0 && html`
                      <div className="ln-zone-list">
                        ${quietOpenEntries.map(renderPrimaryLaneCard)}
                      </div>
                    `}
                    ${quietFoldedEntries.length > 0 && html`
                      <div className="ln-slim-table" role="region" aria-label="조용한 흐름 표">
                        <div className="ln-slim-table-head" aria-hidden="true">
                          <span>대표 헤드 · 흐름</span>
                          <span>종류</span>
                          <span>담당 · 대상</span>
                          <span>주기 · 상태</span>
                          <span>Task</span>
                          <span>상세</span>
                        </div>
                        ${quietFoldedEntries.map(renderSlimLaneRow)}
                      </div>
                    `}
                  </section>
                `}
              `}
      </div>

      ${(snapshot.unassignedGoals.length > 0 || snapshot.idleKeepers.length > 0 || visibleDisconnectedSessions.length > 0) && html`
        <div className="ln-dock">
          ${snapshot.unassignedGoals.length > 0 && html`
            <section className="ln-dock-panel" data-testid="lanes-unassigned-goals">
              <h3>미배치 활성 Goal (${snapshot.unassignedGoals.length})</h3>
              <div className="ln-dock-list">
                ${snapshot.unassignedGoals.map((g) => html`
                  <div key=${g.id} className="ln-dock-row">
                    <span className="ln-dock-label">
                      ${g.title} <span className="ln-pill" data-tone=${goalPhaseTone(g.phase)}>${goalPhaseLabel(g.phase)}</span>
                    </span>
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
                    <button
                      type="button"
                      className="ln-actor-link ln-dock-keeper"
                      onClick=${() => props.onNavigate(keeperPath(k.name, 'chat'))}
                    >
                      <span className="ln-badge-deco" aria-hidden="true">
                        <${KeeperBadge} id=${k.name} size="sm" variant="sigil" title="" />
                      </span>
                      <span className="ln-truncate mono">${k.name}</span>
                    </button>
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

          ${visibleDisconnectedSessions.length > 0 && html`
            <section className="ln-dock-panel" data-testid="lanes-disconnected-sessions">
              <div className="ln-dock-head">
                <h3 className="tnum">
                  미접속 세션 · 옛 Keeper 보유 Task (${visibleDisconnectedSessions.length}세션 · ${visibleDisconnectedTaskCount}건)
                </h3>
                ${(hiddenDisconnectedCount > 0 || (showAllDisconnected && searchQuery.trim() === '' && visibleDisconnectedSessions.length > DISCONNECTED_SESSIONS_COLLAPSED_LIMIT)) && html`
                  <button
                    key="disconnected-toggle"
                    type="button"
                    className=${`btn-ghost ln-wake-btn${hiddenDisconnectedCount > 0 ? ' tnum' : ''}`}
                    data-testid="lanes-disconnected-toggle"
                    aria-expanded=${hiddenDisconnectedCount === 0}
                    aria-label=${hiddenDisconnectedCount > 0
                      ? `미접속 세션 · 옛 Keeper +${hiddenDisconnectedCount}세션 더 보기`
                      : '미접속 세션 · 옛 Keeper 접기'}
                    onClick=${() => setShowAllDisconnected((v) => !v)}
                  >
                    ${hiddenDisconnectedCount > 0 ? `+${hiddenDisconnectedCount}세션 더 보기` : '접기'}
                  </button>
                `}
              </div>
              <p className="ln-dock-hint">
                현재 서버에 접속하지 않은 과거 외부 세션이나 목록에서 빠진 옛 Keeper에 할당된 독립·종료 Goal Task입니다. 만료되지 않고 유지되며 각 Task로 바로 이동할 수 있습니다.
              </p>
              <div className="ln-dock-list">
                ${shownDisconnectedSessions.map((session) => {
                  const discTaskBucketKey = `disconnected-tasks:${session.name}`
                  const sessionTasksExpanded = Boolean(expandedTaskBuckets[discTaskBucketKey])
                  const visibleSessionTasks = sessionTasksExpanded
                    ? session.tasks
                    : session.tasks.slice(0, TASKS_COLLAPSED_LIMIT)
                  const hiddenSessionTaskCount = session.tasks.length - visibleSessionTasks.length
                  return html`
                    <div key=${session.name} className="ln-dock-row" data-testid=${`lanes-disconnected-session-${session.name}`}>
                      <span className="ln-dock-label">
                        <span className="ln-truncate mono">${session.name}</span>
                        <span className="ln-pill tnum">${session.tasks.length}건</span>
                      </span>
                      <div className="ln-dock-tasks">
                        ${visibleSessionTasks.map((task) => html`
                          <button
                            key=${`task:${task.id}`}
                            type="button"
                            className="btn-ghost ln-wake-btn ln-dock-task-btn mono"
                            data-testid=${`lanes-disconnected-task-${task.id}`}
                            title=${`${task.id} · ${task.title}`}
                            onClick=${() => props.onNavigate(entityPath(ROUTE.workTasks, task.id))}
                          >
                            ${task.id}
                          </button>
                        `)}
                        ${(hiddenSessionTaskCount > 0 || (sessionTasksExpanded && session.tasks.length > TASKS_COLLAPSED_LIMIT)) && html`
                          <button
                            key="toggle"
                            type="button"
                            className=${`btn-ghost ln-wake-btn ln-dock-task-btn${hiddenSessionTaskCount > 0 ? ' tnum' : ''}`}
                            data-testid=${hiddenSessionTaskCount > 0
                              ? `lanes-disconnected-tasks-more-${session.name}`
                              : `lanes-disconnected-tasks-less-${session.name}`}
                            aria-expanded=${hiddenSessionTaskCount === 0}
                            aria-label=${hiddenSessionTaskCount > 0
                              ? `${session.name} 보유 Task +${hiddenSessionTaskCount}건 더 보기`
                              : `${session.name} 보유 Task 접기`}
                            onClick=${() => toggleTaskBucket(discTaskBucketKey)}
                          >
                            ${hiddenSessionTaskCount > 0 ? `+${hiddenSessionTaskCount}건 더 보기` : '접기'}
                          </button>
                        `}
                      </div>
                    </div>
                  `
                })}
              </div>
            </section>
          `}
        </div>
      `}
  `
}
