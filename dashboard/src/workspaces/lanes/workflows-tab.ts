/**
 * `Lanes`: the patchbay (`?view=patchbay`), where patches say what wakes whom, and the list, which shows who
 * works now (Keeper cards, `lanes-keeper-section.ts`) and how each saved patch is doing (흐름 rows,
 * `lanes-flows-view.ts`). A flow is a patch file: the list draws no grouping of its own.
 */

import { html } from '../../lib/html'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { isDismissEscape } from '../../lib/keyboard'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { updateUserPrefs, userPrefs } from '../../lib/user-prefs'
import { Component, Suspense, type ReactNode, type RefObject, type SyntheticEvent, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { computed, useSignal } from '@preact/signals-react'
import { RelayEnvironmentProvider, usePreloadedQuery, useRelayEnvironment } from 'react-relay'
import type { WorkflowsTabQuery } from '../../__generated__/WorkflowsTabQuery.graphql'
import { relayGoalStoreUnavailableError } from '../../api/dashboard-goals'
import { refreshIcon } from '../../components/common/list-head-buttons'
import { RefreshButton } from '../../components/primitives/refresh-button'
import type { LookId } from '../../lib/flow-view-ids'
import { CodeLoadError, createPreloadableLazy, loadFailureShown } from '../../lib/lazy-component'
import { PICTURE_NAMES } from '../../lib/picture-names'
import { isMobileViewport } from '../../shell/shell-state'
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
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import {
  keeperPath,
  LANES_CHAPTER_QUERY,
  LANES_PATCH_QUERY,
  LANES_VIEW_QUERY,
  patchbayPath,
  patchbayPracticeOf,
  patchbayPracticePath,
  patchbayRecipeOf,
  patchbayTriggersOf,
  type PatchbayPractice,
  type PatchbayTriggersRequest,
  ROUTE,
  WORLD_LIVE_PATH,
} from '../../routes/paths'
import { currentRoute, navigate } from '../../routes/router'
import { keeperTurnSeen } from '../../lib/keeper-activity'
import {
  NO_FLEET_TURN_PREVIEWS,
  retainFleetTurnPreview,
  withObservedTurn,
  type FleetTurnPreviews,
} from '../keepers/fleet-turn-previews'
import { parseKeeperTurnPreviewEvent } from '../keepers/keeper-observer-events'
import { loadKeeperRoster, readKeeperRosterSources } from '../keepers/keeper-roster-read'
import type { KeeperRosterItem } from '../keepers/types'
import { isWaitingUnavailable } from '../keepers/turn-context'
import { useKeeperTurnsObservation } from '../keepers/turn-elapsed'
import { readLaneAddons } from '../runtime/addon-address'
import { rackOf } from '../runtime/addon-rack'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from '../runtime/types'
import { mapRelayPhaseKind } from '../work/planning-relay'
import { executionKey, loadTaskSources, type ExecutionTasks } from '../work/task-sources'
import type { TaskItem } from '../work/types'
import type { WorkspaceViewProps } from '../types'
import { buildFlowList, type FlowList, type FlowRow } from './lanes-flows'
import { FlowSection, type FlowRead } from './lanes-flows-view'
import { listStepOrOpen, nextNavIndex } from '../../lib/list-keyboard-shortcuts'
import { matchesSearchQuery, useShortcutSearchTarget } from '../../lib/shortcut-search'
import { KEEPER_CARDS_COLLAPSED_LIMIT, KeeperSection, type CountRead } from './lanes-keeper-section'
import { buildLanesList, turnViewOf, type LanesGoal, type SpotlightActor } from './lanes-model'
import { LookPicker } from './looks/look-picker'
import { LookFilterChoices, LookFilterMenu } from './looks/look-filter-menu'
import { pictureFilters, type PictureFilters } from './looks/look-filters'
import type { LookRoomProps } from './looks/look-room'
import type { LookFailure } from './looks/look-stage'
import { useTooSmall } from './looks/look-size'
import { keeperNowIndex, turnReadNames } from './patchbay-keeper-card'
import { usePatchbayLiveReread } from './patchbay-live'
import type { PatchbaySnapshot } from '../../patchbay/patchbay-model'
import type { PatchbayRackProps } from './patchbay-rack'
import { defaultPatchbayTransport, type PatchbayTransport } from '../../patchbay/patchbay-relay'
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
import './lanes.css'

type PatchbayManualPageProps = Parameters<typeof import('./patchbay-manual').PatchbayManualPage>[0]

const lazyPatchbayRack = createPreloadableLazy<PatchbayRackProps>(
  async () => (await import('./patchbay-rack')).PatchbayRack,
)
const lazyPatchbayManualPage = createPreloadableLazy<PatchbayManualPageProps>(
  async () => (await import('./patchbay-manual')).PatchbayManualPage,
)
const lazyLookRoom = createPreloadableLazy<LookRoomProps>(
  async () => (await import('./looks/look-room')).LookRoom,
)

export function preloadPatchbayRack(): Promise<void> {
  return lazyPatchbayRack.preload()
}

export function preloadPatchbayManualPage(): Promise<void> {
  return lazyPatchbayManualPage.preload()
}

/**
 * Routes only lazy chunk-load failures (`CodeLoadError`) for `LookRoom` to the
 * inline picture-unavailable notice; any other render exception bubbles to the
 * workspace error boundary so it is logged as an incident.
 */
export class LookRoomLoadBoundary extends Component<
  { readonly look: LookId; readonly onCodeLoadError: () => void; readonly children?: ReactNode },
  { readonly error: Error | null }
> {
  override state: { readonly error: Error | null } = { error: null }

  static getDerivedStateFromError(error: Error): { readonly error: Error } {
    return { error }
  }

  override componentDidUpdate(prevProps: { readonly look: LookId }): void {
    if (this.state.error !== null && prevProps.look !== this.props.look) {
      this.setState({ error: null })
    }
  }

  override componentDidCatch(error: Error): void {
    if (!(error instanceof CodeLoadError)) return
    loadFailureShown(error)
    this.props.onCodeLoadError()
  }

  override render() {
    if (this.state.error !== null) {
      if (!(this.state.error instanceof CodeLoadError)) throw this.state.error
      return null
    }
    return this.props.children
  }
}

const RELEVANT_TOPICS = new Set([
  'lane_addons',
  'lane_addon',
  'keeper',
  'keepers',
  'keeper_turn',
  'task',
  'tasks',
  'task_updated',
  'goal',
  'goals',
  'goal_updated',
  'goal_projection_changed',
  'planning',
  'verification',
  'verification_requests',
  'dataset_invalidation',
])

const EMPTY_GOALS: readonly LanesGoal[] = []
const EMPTY_TASKS: readonly TaskItem[] = []
const EMPTY_WARNINGS: readonly string[] = []
const EMPTY_KEEPER_NAMES: readonly string[] = []

interface ResolvedWorkflowsGraphql {
  readonly goals: readonly LanesGoal[]
  readonly goalsKnown: boolean
  readonly goalsInitialLoading: boolean
  readonly warnings: readonly string[]
  readonly retainedWarnings: readonly string[]
}

const UNANSWERED_IDLE_GRAPHQL: ResolvedWorkflowsGraphql = {
  goals: EMPTY_GOALS,
  goalsKnown: false,
  goalsInitialLoading: false,
  warnings: EMPTY_WARNINGS,
  retainedWarnings: EMPTY_WARNINGS,
}

const UNANSWERED_LOADING_GRAPHQL: ResolvedWorkflowsGraphql = {
  goals: EMPTY_GOALS,
  goalsKnown: false,
  goalsInitialLoading: true,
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

function countReadOf(obs: Observed<unknown>): CountRead {
  switch (obs.kind) {
    case 'loading':
      return 'loading'
    case 'value':
      return 'value'
    case 'absent':
    case 'unreported':
    case 'failed':
      return 'failed'
  }
}

function extractGoalsFromPlanning(planning: WorkflowsTabQueryData['planning']): {
  readonly goals: readonly LanesGoal[]
  readonly goalsKnown: boolean
  readonly warning: string | null
} {
  try {
    if (planning.__typename === 'GoalStoreUnavailable') {
      return {
        goals: EMPTY_GOALS,
        goalsKnown: false,
        warning: `Goal 목록: ${relayGoalStoreUnavailableError(planning).message}`,
      }
    }
    if (planning.__typename === 'PlanningSnapshot') {
      const goals = planning.goals.map((goal) => ({
        id: goal.goalId,
        title: goal.title,
        phase: mapRelayPhaseKind(goal.phase.kind),
      }))
      return { goals, goalsKnown: true, warning: null }
    }
    return {
      goals: EMPTY_GOALS,
      goalsKnown: false,
      warning: 'Goal 목록: 응답에서 목표 목록을 확인할 수 없습니다.',
    }
  } catch (cause) {
    const message = cause instanceof Error ? cause.message : '응답에서 목표 목록을 확인할 수 없습니다.'
    return {
      goals: EMPTY_GOALS,
      goalsKnown: false,
      warning: `Goal 목록: ${message}`,
    }
  }
}

/**
 * Reads the list's Goals from Relay's normalized store answer. `planning` (`Goal 목록`) follows `keptObs`
 * (`observeKeepingLastValue`): the last valid `PlanningSnapshot` stays across retryable refresh failures (and
 * the retry read) with `refreshError` listed in `retainedWarnings`. A `GoalStoreUnavailable` reading has no
 * rows to keep and stays in `warnings`.
 */
function extractWorkflowsGraphqlFromStore(
  data: WorkflowsTabQueryData,
  keptObs: Observed<WorkflowsGraphqlReceipt>,
): ResolvedWorkflowsGraphql {
  const warnings: string[] = []
  const retainedWarnings: string[] = []

  let goals: readonly LanesGoal[] = EMPTY_GOALS
  let goalsKnown = false
  let goalsInitialLoading = false
  if (keptObs.kind === 'failed') {
    warnings.push(`Goal 목록: ${keptObs.error.message}`)
  } else if (keptObs.kind === 'loading') {
    goalsInitialLoading = true
  } else if (keptObs.kind === 'value') {
    const planningResult = extractGoalsFromPlanning(data.planning)
    if (planningResult.warning !== null) {
      warnings.push(planningResult.warning)
    } else {
      goals = planningResult.goals
      goalsKnown = planningResult.goalsKnown
      if (keptObs.refreshError) {
        retainedWarnings.push(`Goal 목록: ${keptObs.refreshError.message}`)
      }
    }
  }

  return { goals, goalsKnown, goalsInitialLoading, warnings, retainedWarnings }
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
        warnings: rereadOut ? EMPTY_WARNINGS : [`Goal 목록: ${reason}`],
        retainedWarnings: EMPTY_WARNINGS,
      }
    }
    return extractWorkflowsGraphqlFromStore(data, props.keptObs)
  }, [isMissing, props.missingRecovery, epoch, props.rawObs, props.keptObs, data])

  return props.render(resolved)
}

// The Patchbay editor holds unsaved input in its own state, and the board is drawn again from nothing when
// the Relay store answers or suspends. The editor is drawn beside the board and reads these two itself.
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
  const keptObs = resourceCache.observeKeepingLastValue<WorkflowsGraphqlReceipt>(WORKFLOWS_GRAPHQL_KEY).value
  return useMemo(() => {
    void relayStoreRev
    if (!isAnswered || environment.check(workflowsTabOperation).status !== 'available') {
      return UNANSWERED_LOADING_GRAPHQL
    }
    const snapshot = environment.lookup(workflowsTabOperation.fragment)
    return extractWorkflowsGraphqlFromStore(snapshot.data as WorkflowsTabQueryData, keptObs)
  }, [isAnswered, relayStoreRev, environment, keptObs])
}

/** The Keepers, each joined with its running turn, and the Tasks. */
function useKeeperReads(turnPreviews: FleetTurnPreviews) {
  // A refresh that fails for a reason that may pass (the server restarting, a gateway in front of it) leaves
  // what the list drew: the Add-ons, the Tasks and the roster below (plus `Goal 목록`) are read with their
  // last value kept and that failure beside it. Who runs a turn now (`turnsObs`) is read as-is, so a kept
  // value never presents a Keeper as still working.
  const execTasksObs = resourceCache.observeKeepingLastValue<ExecutionTasks>(executionKey).value
  const { roster: listingObs, turns: turnsObs } = readKeeperRosterSources()

  const turnView = turnViewOf(turnsObs)

  const mergedKeepers = useMemo(() => {
    if (listingObs.kind !== 'value') return []
    const turnMap = turnsObs.kind === 'value' ? turnsObs.data : null
    return listingObs.data.rows.map((keeper) => {
      const turn = turnMap?.get(keeper.name)
      const withTurn = {
        ...keeper,
        ...(turn && { active_turn: turn.active, chat_control_token: turn.chat_control_token, waiting_summary: turn.waiting }),
        ...(turnMap !== null && keeperTurnSeen(turn, keeper.declaration != null) === 'unread' && { turn_unread: true as const }),
      }
      return withObservedTurn(withTurn, turnPreviews.get(keeper.name))
    })
  }, [listingObs, turnsObs, turnPreviews])
  const tasks: readonly TaskItem[] = execTasksObs.kind === 'value' ? execTasksObs.data.tasks : EMPTY_TASKS
  return { execTasksObs, listingObs, turnsObs, turnView, mergedKeepers, tasks }
}

/**
 * What the list draws and the sources it comes from. The board reads them with the GraphQL answer it is
 * handed, and the Patchbay host with the same answer read beside the board, so both build one list in render.
 */
function useLanesListData(turnPreviews: FleetTurnPreviews, graphql: ResolvedWorkflowsGraphql) {
  const addonsObs = resourceCache.observeKeepingLastValue<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const { execTasksObs, listingObs, turnsObs, turnView, mergedKeepers, tasks } = useKeeperReads(turnPreviews)

  // The list reads an Add-on only by its lamp, and open questions do not light it.
  const rack = useMemo(() => (addonsObs.kind === 'value' ? rackOf(addonsObs.data, []) : null), [addonsObs])
  const goals = graphql.goals

  const anyInitialLoading =
    addonsObs.kind === 'loading'
    || graphql.goalsInitialLoading
    || execTasksObs.kind === 'loading'
    || listingObs.kind === 'loading'

  // A source the tab holds no value for is unread. A source whose last value
  // is still drawn after a refresh of it failed is kept.
  const sourceWarnings: string[] = []
  const retainedSources: string[] = []
  const reportSource = (label: string, obs: Observed<unknown>): void => {
    if (obs.kind === 'failed') sourceWarnings.push(`${label}: ${obs.error.message}`)
    else if (obs.kind === 'value' && obs.refreshError) retainedSources.push(`${label}: ${obs.refreshError.message}`)
  }
  reportSource('Add-on 목록', addonsObs)
  for (const warning of graphql.warnings) sourceWarnings.push(warning)
  for (const retained of graphql.retainedWarnings) retainedSources.push(retained)
  reportSource('Task 목록', execTasksObs)
  reportSource('Keeper 목록', listingObs)
  // A Keeper whose waiting queue could not be read may have input queued.
  const waitingUnread =
    turnsObs.kind === 'value' ? mergedKeepers.find((k) => isWaitingUnavailable(k.waiting_summary)) : undefined
  if (turnsObs.kind === 'failed') {
    sourceWarnings.push(`Keeper 실행 상태: ${turnsObs.error.message}`)
  } else if (waitingUnread !== undefined && isWaitingUnavailable(waitingUnread.waiting_summary)) {
    const reason = waitingUnread.waiting_summary.reason
    sourceWarnings.push(`대기열 조회 실패${reason ? `: ${reason}` : ''}`)
  }
  // Who works is known only when everything that gives a Keeper a card was read now: the roster, the turns
  // with each Keeper's waiting queue, and the Tasks.
  const cardsRead =
    listingObs.kind === 'value' && listingObs.refreshError === undefined
    && turnView === 'live'
    && waitingUnread === undefined
    && execTasksObs.kind === 'value' && execTasksObs.refreshError === undefined

  const snapshot = useMemo(
    () => buildLanesList({ keepers: mergedKeepers, tasks, goals, rack, turns: turnView }),
    [mergedKeepers, tasks, goals, rack, turnView],
  )

  return {
    listingObs, turnsObs, anyInitialLoading, sourceWarnings, retainedSources, snapshot, rack, cardsRead,
  }
}

/**
 * Whether the sources behind the Keeper cards (the roster, the turns, the Tasks) have each answered, or one of
 * them answered without a value: failed, absent or unreported. Such an answer ends the first read too, since
 * turns that answered stay `loading` while the roster has no value. The tab keeps the first time this holds in
 * a session.
 */
const keeperCardSourcesAnswered = computed(() => {
  const { roster, turns } = readKeeperRosterSources()
  const tasks = resourceCache.observeKeepingLastValue<ExecutionTasks>(executionKey).value
  const sources: readonly Observed<unknown>[] = [roster, turns, tasks]
  return sources.some((source) => source.kind !== 'loading' && source.kind !== 'value')
    || sources.every((source) => source.kind !== 'loading')
})

/** `look` shows what `flows` lists, drawn by the look the reader chose. */
type LanesViewMode = 'patchbay' | 'flows' | 'look'

/** Whose each personal Keeper is, as an account id. */
function useKeeperOwners(listing: Observed<{ readonly rows: readonly KeeperRosterItem[] }>): ReadonlyMap<string, string> {
  return useMemo(() => new Map(listing.kind === 'value'
    ? listing.data.rows.flatMap(({ name, ownership }) => (ownership?.kind === 'person' ? [[name, ownership.ownerAccountId]] : []))
    : []), [listing])
}

function WorkflowsTabPatchbayHost(props: {
  readonly practice: PatchbayPractice | null
  readonly isAdmin: boolean
  readonly canWrite: boolean
  readonly isAnswered: boolean
  readonly relayStoreRev: number
  readonly refreshToken: number
  readonly refreshPatchbay: () => Promise<void>
  readonly transport: PatchbayTransport
  readonly requestedPatchId: string | null
  readonly requestedRecipe: PatchbayRackProps['requestedRecipe']
  readonly requestedTriggers: PatchbayTriggersRequest | null
  readonly onConsumeRequestedTriggers: () => void
  readonly onShownPatchChange: (patchId: string | null) => void
  readonly turnPreviews: FleetTurnPreviews
  /** This mount's first load of the list's sources ran to its end. */
  readonly firstLoadSettled: boolean
  readonly onSnapshotChange: (snapshot: PatchbaySnapshot) => void
}) {
  const keeperNames = useKeeperNamesBesideBoard()
  const graphql = useWorkflowsGraphqlBesideBoard(props.isAnswered, props.relayStoreRev)
  const listData = useLanesListData(props.turnPreviews, graphql)
  // The same cards `목록` draws for each Keeper, so a member's status card on the rack and its card in the
  // list agree. Until the list's sources are read whole the rack gets null and says it cannot tell, rather
  // than calling a Keeper idle. The index holds only Keepers whose turn the turns read answered: the list draws
  // a card for a Keeper whose turn runs, so a Keeper whose turn it did not read could look idle while it runs.
  const readWhole =
    props.firstLoadSettled && listData.cardsRead && !listData.anyInitialLoading && listData.sourceWarnings.length === 0
  const keeperNow = useMemo(
    () =>
      readWhole && listData.turnsObs.kind === 'value' && listData.listingObs.kind === 'value'
        ? keeperNowIndex(
            listData.snapshot.keepers,
            turnReadNames(listData.listingObs.data.rows.map((row) => row.name), listData.turnsObs.data),
          )
        : null,
    [readWhole, listData.turnsObs, listData.listingObs, listData.snapshot.keepers],
  )
  const turnsObservation = useKeeperTurnsObservation(listData.turnsObs)
  const owners = useKeeperOwners(listData.listingObs)
  const personalKeepers = useMemo(() => new Set(owners.keys()), [owners])

  return html`
    <${Suspense} fallback=${html`<p className="ln-empty" role="status">패치베이를 여는 중입니다.</p>`}>
      <${lazyPatchbayRack.Component}
        practice=${props.practice}
        isAdmin=${props.isAdmin}
        canWrite=${props.canWrite}
        goals=${graphql.goals}
        keeperNames=${keeperNames}
        personalKeepers=${personalKeepers}
        refreshToken=${props.refreshToken}
        refreshPatchbay=${props.refreshPatchbay}
        transport=${props.transport}
        requestedPatchId=${props.requestedPatchId}
        requestedRecipe=${props.requestedRecipe}
        requestedTriggers=${props.requestedTriggers}
        onConsumeRequestedTriggers=${props.onConsumeRequestedTriggers}
        onShownPatchChange=${props.onShownPatchChange}
        keeperNow=${keeperNow}
        turnsObservation=${turnsObservation}
        onSnapshotChange=${props.onSnapshotChange}
      />
    <//>
  `
}

/** Read the menu's titles from the same sources as the drawing, only while the menu is open. */
function WorkflowsTabLookChoices(props: {
  readonly control: PictureFilters
  readonly isAnswered: boolean
  readonly relayStoreRev: number
  readonly flowRead: FlowRead
}) {
  const { goals, goalsKnown, retainedWarnings } = useWorkflowsGraphqlBesideBoard(props.isAnswered, props.relayStoreRev)
  const { roster } = readKeeperRosterSources()
  const tasks = resourceCache.observeKeepingLastValue<ExecutionTasks>(executionKey).value
  return html`<${LookFilterChoices} control=${props.control} goals=${goals}
    flows=${props.flowRead} roster=${roster} tasks=${tasks}
    goalNotice=${!goalsKnown ? '이름을 확인할 수 없는 Goal은 ID로 표시합니다.'
      : retainedWarnings.length > 0 ? '마지막으로 읽은 Goal 이름입니다.' : null} />`
}

/** A look, beside the board for the same reason as the rack: what draws here would start again with each answer. */
function WorkflowsTabLookHost(props: {
  readonly look: LookId
  readonly filters: PictureFilters
  readonly isAdmin: boolean
  readonly canWrite: boolean
  readonly transport: PatchbayTransport
  readonly turnPreviews: FleetTurnPreviews
  readonly flowRead: FlowRead
  readonly flowsReadAt: number
  readonly flowsAsked: number
  readonly flowsAnswered: number
  readonly askFlows: () => void
  readonly onFail: (why: LookFailure) => void
}) {
  const { execTasksObs, listingObs, turnsObs, turnView, mergedKeepers, tasks } = useKeeperReads(props.turnPreviews)
  return html`
    <${LookRoomLoadBoundary}
      look=${props.look}
      onCodeLoadError=${() => props.onFail('files')}
    >
      <${Suspense} fallback=${null}>
        <${lazyLookRoom.Component}
          look=${props.look}
          filters=${props.filters}
          keepers=${listingObs.kind === 'value' ? mergedKeepers : null}
          turns=${turnView}
          tasks=${tasks}
          reads=${{ keepers: listingObs, turns: turnsObs, tasks: execTasksObs }}
          flowRead=${props.flowRead}
          flowsReadAt=${props.flowsReadAt}
          flowsAsked=${props.flowsAsked}
          flowsAnswered=${props.flowsAnswered}
          askFlows=${props.askFlows}
          transport=${props.transport}
          isAdmin=${props.isAdmin}
          canWrite=${props.canWrite}
          keeperOwners=${useKeeperOwners(listingObs)}
          onFail=${props.onFail}
        />
      <//>
    <//>
  `
}

/** What the list says when it stands in for the look the reader chose. */
const LOOK_AWAY_WORDS: Readonly<Record<LookFailure | 'small', string>> = {
  small: '창이 작아 목록으로 보입니다.',
  files: '파일을 읽지 못했습니다.',
  gpu: '이 브라우저에서 그릴 수 없습니다.',
  drawing: '그리다가 멈췄습니다.',
}

/**
 * The tab's asks to read the patch list again, numbered. `bar` is the newest ask the page must see answered
 * before it says it caught up: a Refresh, or the read after the event stream reconnects or reports a gap. An
 * ask that follows an ordinary change reads too but leaves the bar, since while changes come faster than one
 * read takes, no read answers the newest of them.
 */
interface FlowAsks {
  readonly last: number
  readonly bar: number
}

const NO_FLOW_ASKS: FlowAsks = { last: 0, bar: 0 }

/** One more ask. One the page must see answered raises the bar to itself. */
function nextFlowAsk(asks: FlowAsks, raisesBar: boolean): FlowAsks {
  const last = asks.last + 1
  return { last, bar: raisesBar ? last : asks.bar }
}

/**
 * Reads the patch list while the list is shown: once when it is shown, at each of the tab's asks, and when the
 * server says the patchbay changed. The tab asks on Refresh and in the refresh that reads the Keeper cards
 * again. A group's lamp counts the members the server's registry holds a turn for when the patches are read,
 * so it is never older than the cards beside it. Refresh raises `refreshes` too: it drops a read that has not
 * answered and starts another, where any other ask waits for the read in flight to end.
 * The board marks the page caught up, not these reads.
 */
function FlowReader(props: {
  readonly transport: PatchbayTransport
  readonly apply: (result: Result<PatchbaySnapshot, ApiError>, answered: number) => void
  readonly asks: number
  readonly refreshes: number
}) {
  const rereads = usePatchbayLiveReread(props.transport, props.apply, false)
  const refreshesSeen = useRef(props.refreshes)
  useEffect(() => {
    if (refreshesSeen.current === props.refreshes) {
      rereads.ask(props.asks)
      return
    }
    refreshesSeen.current = props.refreshes
    rereads.restart(props.asks)
  }, [props.asks, props.refreshes, rereads])
  return null
}

// The view is part of the page's address, `#/lanes?view=patchbay`: a reload, a shared link and the browser's
// back button all land on the view that was open. Any other value of the query is the list.
// `patch=<id>` opens one patch on the rack.
function lanesViewOfQuery(query: Readonly<Record<string, string>>): 'patchbay' | 'flows' {
  return query[LANES_VIEW_QUERY] === 'patchbay' ? 'patchbay' : 'flows'
}

/** `?patch=` with nothing after it asks for no patch. */
function nonEmptyQueryValue(query: Readonly<Record<string, string>>, key: string): string | null {
  const value = query[key]
  return value === undefined || value === '' ? null : value
}

export interface WorkflowsTabProps extends WorkspaceViewProps {
  readonly patchbayTransport?: PatchbayTransport
}

export function WorkflowsTab(props: WorkflowsTabProps) {
  const patchbayTransport = props.patchbayTransport ?? defaultPatchbayTransport
  const { onNavigate } = props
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
  const rootRef = useRef<HTMLElement | null>(null)
  const missingRecoveryTokenRef = useRef<symbol | null>(null)
  const lastRecoveryEpochRef = useRef<number | null>(null)

  const [missingRecovery, setMissingRecovery] = useState<MissingRecoveryState | null>(null)
  const [relayStoreRev, setRelayStoreRev] = useState(0)
  const routeQuery = props.route.query
  // A phone is offered no look. A small window shows the list until it is larger, and a look that failed gives way to
  // the list until it is chosen again.
  const [lookFailure, setLookFailure] = useState<{ readonly look: LookId; readonly why: LookFailure } | null>(null)
  const chosenLook = userPrefs.value.lanesLook
  const wantedLook = chosenLook === 'list' || isMobileViewport.value || !isMember ? null : chosenLook
  const addressedView = lanesViewOfQuery(routeQuery)
  const tooSmall = useTooSmall(rootRef, wantedLook !== null && addressedView === 'flows')
  const lookAway = wantedLook === null ? null : tooSmall ? 'small' : lookFailure?.look === wantedLook ? lookFailure.why : null
  const look = lookAway === null ? wantedLook : null
  const viewMode: LanesViewMode = addressedView === 'flows' && look !== null ? 'look' : addressedView
  const user = session.kind === 'signed_in' && wantedLook !== null ? session : null
  const filters = useMemo(() => user === null ? null : pictureFilters(user.workspaceId, user.accountId),
    [user?.workspaceId, user?.accountId])
  const practice = viewMode === 'patchbay' ? patchbayPracticeOf(routeQuery) : null
  const requestedPatchId = viewMode === 'patchbay' && practice === null
    ? nonEmptyQueryValue(routeQuery, LANES_PATCH_QUERY) : null
  const requestedTriggers = viewMode === 'patchbay' && practice === null
    ? patchbayTriggersOf(routeQuery) : null
  // The address names the saved patch the rack shows (`handleShownPatchChange`). A patch named from
  // outside while the patchbay is open, as a pasted link or a flow row does, gets a new rack, so the rack
  // only ever takes a request as its first selection; an address the rack wrote itself mounts nothing.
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
  // These handlers rewrite the address in place, so they read the router's address and not the
  // one this tab is drawn for. After a move to another screen this tab stays drawn with the patchbay
  // address until that screen can be drawn; a rewrite from that address would put the patchbay back.
  const handleConsumeRequestedTriggers = useCallback(() => {
    const route = currentRoute.peek()
    if (route.path !== ROUTE.lanes || lanesViewOfQuery(route.query) !== 'patchbay' || patchbayPracticeOf(route.query) !== null) return
    if (patchbayTriggersOf(route.query) === null) return
    const activePatchId = nonEmptyQueryValue(route.query, LANES_PATCH_QUERY) ?? rackShown.peek() ?? undefined
    navigate(patchbayPath(activePatchId), { replace: true })
  }, [rackShown])
  const recipeId = patchbayRecipeOf(routeQuery)
  const requestedRecipe = recipeId ? {
    id: recipeId, close: () => {
      const route = currentRoute.peek()
      if (route.path !== ROUTE.lanes || patchbayRecipeOf(route.query) !== recipeId) return
      navigate(patchbayPath(rackShown.peek() ?? undefined), { replace: true })
    },
  } : null
  const handleShownPatchChange = useCallback((patchId: string | null) => {
    rackShown.value = patchId
    const route = currentRoute.peek()
    if (route.path !== ROUTE.lanes || lanesViewOfQuery(route.query) !== 'patchbay' || patchbayPracticeOf(route.query) !== null) return
    if (patchbayRecipeOf(route.query) || nonEmptyQueryValue(route.query, LANES_PATCH_QUERY) === patchId) return
    navigate(patchbayPath(patchId ?? undefined, patchbayTriggersOf(route.query)), { replace: true })
  }, [rackShown])
  const [patchbayRefreshToken, setPatchbayRefreshToken] = useState(0)
  const sessionResetRanRef = useRef(false)
  const [turnPreviews, setTurnPreviews] = useState<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
  // The last load of every source that ran to its end, and the session it ran in.
  const [settledLoad, setSettledLoad] = useState<SettledLoadState | null>(null)
  // What the list holds of the patch list. The tab numbers each ask to read it again (`FlowAsks`); `flowAnswered`
  // is the highest number a read that ran to its end answered. Refresh also counts in `flowRefreshes`.
  const [flowRead, setFlowRead] = useState<FlowRead>({ kind: 'loading' })
  const [flowsReadAt, setFlowsReadAt] = useState(0)
  const [flowAsks, setFlowAsks] = useState<FlowAsks>(NO_FLOW_ASKS)
  const [flowAnswered, setFlowAnswered] = useState(0)
  const [flowRefreshes, setFlowRefreshes] = useState(0)
  // What the reader opened, held here: the board is drawn again from nothing when the Relay store answers.
  const [showAllKeepers, setShowAllKeepers] = useState(false)
  const [offFlowsOpen, setOffFlowsOpen] = useState(false)
  const [filterQuery, setFilterQuery] = useState('')
  const [activeNavKey, setActiveNavKey] = useState<string | null>(null)
  const toggleShowAllKeepers = useCallback(() => setShowAllKeepers((shown) => !shown), [])
  useShortcutSearchTarget(rootRef, viewMode === 'flows')
  // The session in which the first read of the sources behind the Keeper cards ended, held here for the same
  // reason. Only that read says the Keepers are being read: a source that failed shows `loading` again while a
  // later read retries it, and a read that replaces another ends the one it replaced before either answered.
  // Once it is kept for this session, the tab no longer reads those sources.
  const [keeperCardsFirstReadEndedIn, setKeeperCardsFirstReadEndedIn] = useState<number | null>(null)
  if (keeperCardsFirstReadEndedIn !== epoch && keeperCardSourcesAnswered.value) setKeeperCardsFirstReadEndedIn(epoch)
  const keeperCardsFirstReadEnded = keeperCardsFirstReadEndedIn === epoch

  const applyFlowRead = useCallback((result: Result<PatchbaySnapshot, ApiError>, answered: number) => {
    setFlowAnswered((prev) => Math.max(prev, answered))
    if (result.ok) setFlowsReadAt(Date.now() / 1000)
    setFlowRead((prev) => {
      if (result.ok) return { kind: 'value', snapshot: result.value, refreshError: null }
      // A later read that fails leaves the rows of the last one drawn, with the failure beside them.
      return prev.kind === 'value'
        ? { ...prev, refreshError: result.error.message }
        : { kind: 'failed', message: result.error.message }
    })
  }, [])

  // The rack reads the same patch list. What it read is drawn at once when the list comes back.
  const handlePatchbaySnapshotChange = useCallback((snapshot: PatchbaySnapshot) => {
    setFlowRead({ kind: 'value', snapshot, refreshError: null })
    setFlowsReadAt(Date.now() / 1000)
  }, [])

  const askFlows = useCallback(() => setFlowAsks((asks) => nextFlowAsk(asks, false)), [])

  const loadAll = useCallback(async (reason: FetchReason) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    await Promise.allSettled([
      readLaneAddons(reason),
      refreshWorkflowsGraphql(reason),
      loadTaskSources(reason),
      loadKeeperRoster(reason),
    ])
    if (mountedRef.current && isEpochCurrent(startEpoch)) {
      setSettledLoad((prev) => ({ epoch: startEpoch, count: (prev?.count ?? 0) + 1 }))
    }
  }, [])

  // Both refresh buttons must read the jacks and the sources behind the Keeper cards.
  const refreshPatchbay = useCallback(() => {
    setPatchbayRefreshToken(n => n + 1)
    return loadAll('manual')
  }, [loadAll])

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
    setFlowRead({ kind: 'loading' })
    // What the last account opened is not this one's to keep.
    setShowAllKeepers(false)
    setOffFlowsOpen(false)
    setFilterQuery('')
    setActiveNavKey(null)
    // An open rack still holds the patches it read before this reset. It reads again and hands them over.
    if (sessionResetRanRef.current) setPatchbayRefreshToken((token) => token + 1)
    sessionResetRanRef.current = true
    setSettledLoad(null)
    if (!isMember) return
    void loadAll('mount')

    let timer: ReturnType<typeof setTimeout> | null = null
    let pendingFullResync = false
    // What came since the last refresh is read once, a moment after the first of it, and all of it when the
    // stream was cut, since any of it may have been missed.
    const scheduleRefresh = (resync: boolean) => {
      if (resync) pendingFullResync = true
      if (timer !== null) return
      timer = setTimeout(() => {
        timer = null
        const full = pendingFullResync
        pendingFullResync = false
        if (!isEpochCurrent(epoch)) return
        void loadAll(full ? 'manual' : 'sse')
        // After a reconnect or a gap the page waits for the patch list too. After an ordinary change it does not.
        setFlowAsks((asks) => nextFlowAsk(asks, full))
      }, 250)
    }

    const unsubFrame = subscribeObserverFrames((frame) => {
      if (!isEpochCurrent(epoch)) return
      const previewEvent = parseKeeperTurnPreviewEvent(frame.data)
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

  const unansweredGraphql = useMemo<ResolvedWorkflowsGraphql>(() => {
    if (!isMember) return UNANSWERED_IDLE_GRAPHQL
    if (graphqlRawObs.kind === 'failed') {
      return {
        goals: EMPTY_GOALS,
        goalsKnown: false,
        goalsInitialLoading: false,
        warnings: [`Goal 목록: ${graphqlRawObs.error.message}`],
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

  const openPatch = useCallback((patchId: string) => onNavigate(patchbayPath(patchId)), [onNavigate])
  const flowsAnswered = flowAnswered >= flowAsks.bar

  const renderBoard = useCallback(
    (graphql: ResolvedWorkflowsGraphql, suppressSyncMark = false) => html`
      <${WorkflowsTabBoard}
        graphql=${graphql}
        suppressSyncMark=${suppressSyncMark}
        turnPreviews=${turnPreviews}
        settledLoad=${settledLoad}
        viewMode=${viewMode}
        flowRead=${flowRead}
        flowsAnswered=${flowsAnswered}
        showAllKeepers=${showAllKeepers}
        onToggleShowAllKeepers=${toggleShowAllKeepers}
        keeperCardsFirstReadEnded=${keeperCardsFirstReadEnded}
        offFlowsOpen=${offFlowsOpen}
        onOffFlowsOpenChange=${setOffFlowsOpen}
        filterQuery=${filterQuery}
        onFilterQueryChange=${setFilterQuery}
        activeNavKey=${activeNavKey}
        onActiveNavKeyChange=${setActiveNavKey}
        rootRef=${rootRef}
        onNavigate=${onNavigate}
        onOpenPatch=${openPatch}
      />
    `,
    [
      turnPreviews,
      settledLoad,
      viewMode,
      flowRead,
      flowsAnswered,
      showAllKeepers,
      toggleShowAllKeepers,
      keeperCardsFirstReadEnded,
      offFlowsOpen,
      filterQuery,
      activeNavKey,
      onNavigate,
      openPatch,
    ],
  )

  const isPatchbayView = viewMode === 'patchbay'
  // A phone's tab bar already names Lanes: its head is one row of the view
  // switch, the practice link and a refresh icon.
  const mobile = isMobileViewport.value

  return html`
    <${RelayEnvironmentProvider} environment=${environment}>
      <section
        ref=${rootRef}
        className="ln-root"
        data-workspace="lanes"
        data-testid="lanes-workflows-root"
        data-look=${viewMode === 'look' ? look : undefined}
        aria-label="Lanes"
      >
        <header className="ln-hero">
          <div className="ln-hero-left">
            <h1 className=${mobile ? 'sr-only' : 'ln-hero-title'}>${resolveCopy(NAV_SUBTAB_COPY.workflows)}</h1>
            <div className="ln-view-switch" role="group" aria-label="보기 전환">
              <button
                type="button"
                className="ln-view-btn"
                data-testid="lanes-view-patchbay"
                aria-description="이벤트와 Keeper를 연결해 깨울 조건을 설정합니다."
                aria-pressed=${isPatchbayView}
                onPointerEnter=${() => { void lazyPatchbayRack.preload().catch(() => {}) }}
                onFocus=${() => { void lazyPatchbayRack.preload().catch(() => {}) }}
                onClick=${() => onNavigate(patchbayPath())}
              >
                <span className="ln-cable" aria-hidden="true"></span>
                Patchbay
              </button>
              <button
                type="button"
                className="ln-view-btn"
                data-testid="lanes-view-flows"
                aria-description="Keeper의 작업과 패치별 신호를 확인합니다."
                aria-pressed=${viewMode === 'flows'}
                onClick=${() => {
                  if (!mobile) updateUserPrefs({ lanesLook: 'list' })
                  onNavigate(ROUTE.lanes)
                }}
              >
                목록
              </button>
              ${!mobile && html`
                <${LookPicker}
                  chosen=${chosenLook === 'list' ? null : chosenLook}
                  worn=${viewMode === 'look'}
                  failed=${viewMode === 'flows' && lookAway !== null}
                  onChoose=${(id: LookId) => {
                    setLookFailure(null)
                    updateUserPrefs({ lanesLook: id })
                    if (isPatchbayView) onNavigate(ROUTE.lanes)
                  }}
                />
              `}
            </div>
            ${viewMode === 'look' && filters !== null && html`
              <${LookFilterMenu} key=${epoch} control=${filters}>
                <${WorkflowsTabLookChoices} control=${filters} flowRead=${flowRead}
                  isAnswered=${isAnswered} relayStoreRev=${relayStoreRev} />
              <//>
            `}
          </div>
          <div className="ln-hero-actions">
            ${isMember && viewMode === 'look' && html`<a className="ln-view-btn" href=${`#${WORLD_LIVE_PATH}`}>세계 보기</a>`}
            ${practice === null && html`
              <a
                className="ln-view-btn"
                data-testid="lanes-open-practice"
                href=${`#${patchbayPracticePath('course-1')}`}
                target="_blank"
                rel="noopener"
                aria-label="Patchbay 실습 (새 탭)"
              >Patchbay 실습 <span aria-hidden="true">↗</span></a>
            `}
            <${RefreshButton}
              icon=${refreshIcon(mobile)}
              onRefresh=${() => {
                if (isPatchbayView) return refreshPatchbay()
                setFlowAsks((asks) => nextFlowAsk(asks, true))
                setFlowRefreshes((n) => n + 1)
                return loadAll('manual')
              }}
            />
          </div>
        </header>

        ${practice === 'invalid' && html`
          <p><span role="alert">올바르지 않은 실습 주소입니다.</span> <a href=${`#${patchbayPracticePath('course-1')}`}>코스 1 열기</a></p>
        `}
        ${practice === 'manual' && html`
          <${Suspense} fallback=${html`<p className="ln-empty" role="status">매뉴얼을 여는 중입니다.</p>`}>
            <${lazyPatchbayManualPage.Component} chapter=${routeQuery[LANES_CHAPTER_QUERY]} onNavigate=${onNavigate} />
          <//>
        `}
        ${isPatchbayView && practice !== 'invalid' && practice !== 'manual' && html`
          <${WorkflowsTabPatchbayHost}
            key=${practice ?? rackMount}
            practice=${practice}
            isAdmin=${isAdmin}
            canWrite=${canWrite}
            isAnswered=${isAnswered}
            relayStoreRev=${relayStoreRev}
            refreshToken=${patchbayRefreshToken}
            refreshPatchbay=${refreshPatchbay}
            transport=${patchbayTransport}
            requestedPatchId=${requestedPatchId}
            requestedRecipe=${requestedRecipe}
            requestedTriggers=${requestedTriggers}
            onConsumeRequestedTriggers=${handleConsumeRequestedTriggers}
            onShownPatchChange=${handleShownPatchChange}
            turnPreviews=${turnPreviews}
            firstLoadSettled=${settledLoad !== null && settledLoad.epoch === epoch}
            onSnapshotChange=${handlePatchbaySnapshotChange}
          />
        `}
        ${!isPatchbayView && isMember && html`
          <${FlowReader}
            key=${epoch}
            transport=${patchbayTransport}
            apply=${applyFlowRead}
            asks=${flowAsks.last}
            refreshes=${flowRefreshes}
          />
        `}
        ${viewMode === 'look' && look !== null && filters !== null && html`
          <${WorkflowsTabLookHost}
            key=${`look ${epoch}`}
            look=${look}
            filters=${filters}
            isAdmin=${isAdmin}
            canWrite=${canWrite}
            transport=${patchbayTransport}
            turnPreviews=${turnPreviews}
            flowRead=${flowRead}
            flowsReadAt=${flowsReadAt}
            flowsAsked=${flowAsks.last}
            flowsAnswered=${flowAnswered}
            askFlows=${askFlows}
            onFail=${(why: LookFailure) => setLookFailure({ look, why })}
          />
        `}
        ${viewMode === 'flows' && wantedLook !== null && lookAway !== null && html`
          <p className="lk-line" role="status" data-testid="lanes-look-failed">
            ${PICTURE_NAMES[wantedLook].ko}: ${LOOK_AWAY_WORDS[lookAway]}
            ${lookAway === 'files' && html`<button type="button" className="btn-ghost btn-sm" onClick=${() => window.location.reload()}>새로고침</button>`}
          </p>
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
                  trackStoreRevision=${viewMode !== 'flows'}
                  onStoreRevision=${handleStoreRevision}
                  onMissingDetected=${handleMissingDetected}
                  onMissingCleared=${handleMissingCleared}
                  render=${renderBoard}
                />
              <//>
            `
          : renderBoard(unansweredGraphql)}
      </section>
    <//>
  `
}

function matchesKeeperCard(item: SpotlightActor, query: string): boolean {
  return matchesSearchQuery(query, [item.name, item.group, item.whatText, item.taskSummaryText])
}

function matchesFlowRow(row: FlowRow, query: string): boolean {
  const stationNames = [
    ...row.tracks.flatMap((track) => track.stages.flatMap((stage) => stage.stations.flatMap((s) => [s.title, s.address]))),
    ...row.loose.flatMap((s) => [s.title, s.address]),
  ]
  return matchesSearchQuery(query, [row.name, row.id, ...stationNames])
}

type LanesNavItem =
  | { readonly kind: 'keeper'; readonly key: string; readonly name: string }
  | { readonly kind: 'flow'; readonly key: string; readonly patchId: string }

function WorkflowsTabBoard(props: {
  readonly graphql: ResolvedWorkflowsGraphql
  readonly suppressSyncMark: boolean
  readonly turnPreviews: FleetTurnPreviews
  readonly settledLoad: SettledLoadState | null
  readonly viewMode: LanesViewMode
  readonly flowRead: FlowRead
  /** A read that ran to its end answered the tab's last ask of the patch list. */
  readonly flowsAnswered: boolean
  readonly showAllKeepers: boolean
  readonly onToggleShowAllKeepers: () => void
  /** The first read of the sources behind the Keeper cards ended in this session. */
  readonly keeperCardsFirstReadEnded: boolean
  readonly offFlowsOpen: boolean
  readonly onOffFlowsOpenChange: (open: boolean) => void
  readonly filterQuery: string
  readonly onFilterQueryChange: (query: string) => void
  readonly activeNavKey: string | null
  readonly onActiveNavKeyChange: (key: string | null) => void
  readonly rootRef: RefObject<HTMLElement | null>
  readonly onNavigate: (path: string) => void
  readonly onOpenPatch: (patchId: string) => void
}) {
  useNowSecondsTicker()
  const filterInputRef = useRef<HTMLInputElement>(null)
  const { graphql, settledLoad, onNavigate, onOpenPatch, filterQuery, activeNavKey, onActiveNavKeyChange, rootRef } = props
  const epoch = sessionEpoch.value
  const { listingObs, turnsObs, sourceWarnings, retainedSources, snapshot, rack, cardsRead } = useLanesListData(
    props.turnPreviews,
    graphql,
  )

  const turnsObservation = useKeeperTurnsObservation(turnsObs)
  const trimmedFilter = filterQuery.trim()
  const filterActive = trimmedFilter !== ''

  const filteredKeepers = useMemo(
    () => (filterActive ? snapshot.keepers.filter((item) => matchesKeeperCard(item, trimmedFilter)) : snapshot.keepers),
    [filterActive, snapshot.keepers, trimmedFilter],
  )
  const visibleKeepers = useMemo(
    () => (props.showAllKeepers || filterActive ? filteredKeepers : filteredKeepers.slice(0, KEEPER_CARDS_COLLAPSED_LIMIT)),
    [props.showAllKeepers, filterActive, filteredKeepers],
  )

  const nowSec = Math.max(nowSecondsSignal.value, Date.now() / 1000)
  const activityByKeeper = listingObs.kind === 'value' ? snapshot.activityByKeeper : null
  const fullFlowList = useMemo<FlowList | null>(
    () =>
      props.flowRead.kind === 'value'
        ? buildFlowList({
            snapshot: props.flowRead.snapshot,
            activityByKeeper,
            rack,
            goals: graphql.goals,
            nowSec,
          })
        : null,
    [props.flowRead, activityByKeeper, rack, graphql.goals, nowSec],
  )
  const filteredFlowList = useMemo<FlowList | null>(() => {
    if (fullFlowList === null || !filterActive) return fullFlowList
    return {
      ...fullFlowList,
      on: fullFlowList.on.filter((row) => matchesFlowRow(row, trimmedFilter)),
      off: fullFlowList.off.filter((row) => matchesFlowRow(row, trimmedFilter)),
      refused: fullFlowList.refused.filter((file) => matchesSearchQuery(trimmedFilter, [file.idOrFile])),
    }
  }, [fullFlowList, filterActive, trimmedFilter])

  const navItems = useMemo<readonly LanesNavItem[]>(() => {
    const items: LanesNavItem[] = visibleKeepers.map((item) => ({
      kind: 'keeper',
      key: `keeper:${item.name}`,
      name: item.name,
    }))
    if (filteredFlowList !== null) {
      for (const row of filteredFlowList.on) {
        items.push({ kind: 'flow', key: `flow:${row.id}`, patchId: row.id })
      }
    }
    return items
  }, [visibleKeepers, filteredFlowList])

  const effectiveNavKey = navItems.some((item) => item.key === activeNavKey) ? activeNavKey : null

  useEffect(() => {
    if (props.viewMode !== 'flows') return undefined
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listStepOrOpen(event)
      if (action === null || navItems.length === 0) return
      const currentIdx = effectiveNavKey === null ? -1 : navItems.findIndex((item) => item.key === effectiveNavKey)
      if (action === 'enter') {
        if (currentIdx < 0) return
        const active = navItems[currentIdx]
        if (active === undefined) return
        event.preventDefault()
        if (active.kind === 'keeper') onNavigate(keeperPath(active.name, 'chat'))
        else onOpenPatch(active.patchId)
        return
      }
      const nextIdx = nextNavIndex(currentIdx, navItems.length, action)
      const nextItem = navItems[nextIdx]
      if (nextItem === undefined) return
      event.preventDefault()
      onActiveNavKeyChange(nextItem.key)
      const scope = rootRef.current
      if (scope !== null) {
        const nodes = scope.querySelectorAll<HTMLElement>('[data-lanes-nav-key]')
        for (const node of nodes) {
          if (node.dataset.lanesNavKey === nextItem.key) {
            node.scrollIntoView?.({ block: 'nearest' })
            break
          }
        }
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [props.viewMode, navItems, effectiveNavKey, onActiveNavKeyChange, onNavigate, onOpenPatch, rootRef])

  // A load that ran to its end leaves the page caught up, unless the page
  // still draws a value it could not read again or is rendering a loading fallback.
  // On the list and in a look the flow rows count too: their first read has not landed, a later one failed, or the read that
  // answers the last Refresh or reconnect has not ended yet. A first read that failed draws no rows, only the
  // failure, so like a source the page never read it does not hold the mark back.
  const drawsKeptReading = retainedSources.length > 0
  const flowsBehind =
    props.viewMode !== 'patchbay'
    && (props.flowRead.kind === 'loading'
      || (props.flowRead.kind === 'value' && props.flowRead.refreshError !== null)
      || !props.flowsAnswered)
  useEffect(() => {
    if (
      !props.suppressSyncMark
      && !graphql.goalsInitialLoading
      && settledLoad !== null
      && settledLoad.epoch === epoch
      && !drawsKeptReading
      && !flowsBehind
    ) {
      markViewSynced()
    }
  }, [props.suppressSyncMark, graphql.goalsInitialLoading, settledLoad, epoch, drawsKeptReading, flowsBehind])

  // Beside the rack and beside a look the board draws nothing and stays mounted: its effects, the page's sync mark among them, keep running.
  if (props.viewMode !== 'flows') return null

  const totalFlowCount = fullFlowList === null ? 0 : fullFlowList.on.length + fullFlowList.off.length
  const matchedFlowCount = filteredFlowList === null ? 0 : filteredFlowList.on.length + filteredFlowList.off.length
  const counterText = filterActive
    ? fullFlowList === null
      ? `Keeper ${filteredKeepers.length} / ${snapshot.keepers.length}`
      : `Keeper ${filteredKeepers.length} / ${snapshot.keepers.length} · 흐름 ${matchedFlowCount} / ${totalFlowCount}`
    : fullFlowList === null
      ? `Keeper ${snapshot.keepers.length}`
      : `Keeper ${snapshot.keepers.length} · 흐름 ${totalFlowCount}`

  const clearFilterAndFocus = () => {
    props.onFilterQueryChange('')
    filterInputRef.current?.focus()
  }

  return html`
    <div className="ln-filter-bar" data-testid="lanes-filter-bar">
      <input
        ref=${filterInputRef}
        type="search"
        enterKeyHint="search"
        className="ap-input ln-filter-q"
        data-shortcut-search="true"
        data-testid="lanes-filter-input"
        aria-label="Keeper와 흐름 필터"
        placeholder="Keeper, 그룹, 작업, 흐름, 모듈 필터 (/)"
        value=${filterQuery}
        onInput=${(event: SyntheticEvent<HTMLInputElement>) => {
          props.onFilterQueryChange(event.currentTarget.value)
        }}
        onKeyDown=${(event: SyntheticEvent<HTMLInputElement> & { readonly nativeEvent: KeyboardEvent }) => {
          if (!isDismissEscape(event.nativeEvent)) return
          event.nativeEvent.preventDefault()
          event.stopPropagation()
          event.nativeEvent.stopPropagation()
          if (filterQuery !== '') props.onFilterQueryChange('')
          event.currentTarget.blur()
        }}
      />
      ${filterActive && html`
        <button
          type="button"
          className="btn-ghost ln-filter-clear"
          data-testid="lanes-filter-clear"
          onClick=${clearFilterAndFocus}
        >지우기</button>
      `}
      <span className="ln-pill tnum ln-filter-count" data-testid="lanes-filter-count" role="status" aria-live="polite">
        ${counterText}
      </span>
    </div>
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
    <${KeeperSection}
      snapshot=${snapshot}
      filteredKeepers=${filteredKeepers}
      filterActive=${filterActive}
      activeNavKey=${effectiveNavKey}
      rosterRead=${countReadOf(listingObs)}
      turnsRead=${countReadOf(turnsObs)}
      cardsRead=${cardsRead}
      cardsReading=${!props.keeperCardsFirstReadEnded}
      goalsRead=${graphql.goalsKnown}
      turnsObservation=${turnsObservation}
      showAll=${props.showAllKeepers}
      onToggleShowAll=${props.onToggleShowAllKeepers}
      onClearFilter=${clearFilterAndFocus}
      onNavigate=${onNavigate}
    />
    <${FlowSection}
      read=${props.flowRead}
      activityByKeeper=${activityByKeeper}
      rack=${rack}
      goals=${graphql.goals}
      flowList=${filteredFlowList}
      totalOnCount=${fullFlowList?.on.length ?? 0}
      totalOffCount=${fullFlowList?.off.length ?? 0}
      totalRefusedCount=${fullFlowList?.refused.length ?? 0}
      filterActive=${filterActive}
      activeNavKey=${effectiveNavKey}
      offOpen=${props.offFlowsOpen}
      onOffOpenChange=${props.onOffFlowsOpenChange}
      onClearFilter=${clearFilterAndFocus}
      onOpenPatch=${onOpenPatch}
      onOpenKeeper=${(name: string) => onNavigate(keeperPath(name, 'chat'))}
      onOpenPatchbay=${() => onNavigate(patchbayPath())}
    />
  `
}
