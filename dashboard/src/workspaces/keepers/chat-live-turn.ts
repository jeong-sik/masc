/** The Keeper's running turn as the chat words it, from the turns read and the observer's previews. */

import { COMMON_COPY, TURN_ACTIVITY_COPY } from '../../lib/copy'
import { formatTurnActivityLabel, formatTurnLaneLabel } from './chat-blocks'
import { previewForObservedTurn, type ReceivedTurnPreview } from './chat-turn-progress'
import type { readKeeperRosterSources } from './keeper-roster-read'
import { turnDoing, turnDoingBesideRows, type TurnDoing } from './turn-doing'
import { hasOpenToolCall } from './turn-open-work'
import type { KeeperActiveTurn, KeeperActiveTurnPreview, TurnOpenActivity } from './types'

export type TurnSnapshot = ReturnType<typeof readKeeperRosterSources>['turns']
export type TurnRows = Extract<TurnSnapshot, { kind: 'value' }>['data']
export type TurnRow = ReturnType<TurnRows['get']>

/** The last answer of the turns read that named this Keeper's turn. */
export interface ConfirmedTurn {
  readonly keeper: string
  readonly epoch: number
  readonly active: KeeperActiveTurn | null
  readonly updatedAt: number
  /** Turns that ended. A late preview of one is not the turn that runs now. */
  readonly retiredOwners: Set<string>
  readonly rows?: TurnRows
}

interface LiveTurnReading {
  readonly read: TurnSnapshot | undefined
  readonly row: TurnRow
  readonly confirmed: ConfirmedTurn | null
  readonly activeTurn: KeeperActiveTurn | null
  readonly previews: readonly ReceivedTurnPreview[]
  /** Rows an event has since overtaken. They no longer show that the turn runs. */
  readonly invalidatedRows: TurnRows | undefined
  readonly isConnected: boolean
}

export interface LiveTurn {
  /** Tells one turn from the next. */
  readonly id: string | number | undefined
  readonly isObserved: boolean
  readonly preview: KeeperActiveTurnPreview | null
  /** `null` when the server did not send the list. */
  readonly openWork: readonly TurnOpenActivity[] | null
  /** The one line the open-work rows expand: a preparation step, the open work, or the activity's word. */
  readonly doing: TurnDoing | null
  readonly tone: TurnDoing['tone']
  readonly laneLabel: string
  readonly isLive: boolean
  /** Live, and not stopped short. */
  readonly isWorking: boolean
  readonly progressLabel: string
  readonly startedAt: number | null
  readonly observedAt: number | undefined
  readonly toolName: string | null
  /** The card has something to say beside the lane. */
  readonly hasCardContent: boolean
  readonly lastToolLabel: string | null
  readonly cardDoing: TurnDoing | null
  /** Why the attempt in view failed. */
  readonly failure: string | null
}

export function describeLiveTurn(
  { read, row, confirmed, activeTurn, previews, invalidatedRows, isConnected }: LiveTurnReading,
): LiveTurn {
  const matched = previewForObservedTurn(previews, activeTurn, confirmed?.updatedAt, confirmed?.retiredOwners)
  const preview = matched?.preview ?? activeTurn?.preview ?? null
  const openWork = preview?.open_activities ?? null
  const activity = formatTurnActivityLabel(preview?.activity)
  const doing = preview ? turnDoing(preview) : null
  const tone = doing?.tone ?? activity.tone

  const isRowLive = activeTurn !== null && row?.status === 'ok' && read?.kind === 'value'
    && !read.stale && read.data !== invalidatedRows
  // A superseded read can publish a new map marked stale. Its matching owner
  // can carry the display only while the last confirmed turn still stands.
  const confirmedRows = confirmed?.rows
  const isRetainedLive = activeTurn !== null && read?.kind === 'value' && read.stale
    && confirmedRows !== undefined && confirmedRows !== invalidatedRows
    && (read.data === confirmedRows
      || (activeTurn.owner_key != null && row?.active?.owner_key === activeTurn.owner_key))
  const isLive = isConnected && (isRowLive || isRetainedLive || matched?.live === true)
  const isWorking = isLive && tone !== 'bad'

  const confirmedAt = confirmed?.updatedAt
  const observedAt = confirmedAt === undefined
    ? undefined : Math.max(confirmedAt, matched?.receivedAt ?? confirmedAt)
  const startedAt = activeTurn && confirmedAt !== undefined && activeTurn.started_at_unix > 0
    ? activeTurn.started_at_unix * 1000
    : null

  const activeTool = preview?.activity === 'tool' ? preview.last_tool : null
  const toolName = activeTool ?? preview?.last_tool ?? null
  const isToolInFlight = isWorking && activeTool !== null
    && (isRowLive || matched?.preview.activity === 'tool')
  // The last tool the turn observed is a call the model started, a call that
  // runs, or one that returned. With the list of open work its rows say which
  // call runs and where each stands, so the pill names only a tool no row
  // names: the one that returned. A server from before the list has the pill alone.
  const lastToolLabel = toolName === null
    ? null
    : openWork === null
      ? `${isToolInFlight ? TURN_ACTIVITY_COPY.tool.ko : '최근 도구'} · ${toolName}`
      : hasOpenToolCall(openWork, toolName) ? null : `최근 도구 · ${toolName}`

  // Once the list of open work is read, the card says the turn in the
  // dashboard's words: a line for what no row names, the rows, and why an
  // attempt failed. The server's sentence says the same in English; it is
  // drawn only for a preview whose list was not sent or could not be read.
  //
  // The failure of the attempt in view is the line itself, in the tone of a
  // turn that stopped short. One a later attempt has left behind is not what
  // happens now: its cause is the provider's, shown with the provider, and
  // the card names the model the attempt in view calls instead.
  const lastFailure = preview?.activity === 'failed' ? preview.last_failure ?? null : null
  const failure = lastFailure !== null ? `${activity.label} · ${lastFailure}` : null
  const cardDoing = preview && openWork !== null && failure === null ? turnDoingBesideRows(preview) : null

  return {
    id: activeTurn?.owner_key ?? activeTurn?.turn_ref ?? activeTurn?.started_at_unix,
    isObserved: activeTurn !== null || preview !== null,
    preview,
    openWork,
    doing,
    tone,
    laneLabel: activeTurn ? formatTurnLaneLabel(activeTurn.lane) : 'Keeper 턴',
    isLive,
    isWorking,
    progressLabel: isLive
      ? (isWorking ? COMMON_COPY.working.ko : doing?.phrase ?? activity.label)
      : '마지막 확인',
    startedAt,
    observedAt,
    toolName,
    hasCardContent: Boolean(preview?.text_tail) || (openWork !== null && openWork.length > 0) || failure !== null,
    lastToolLabel,
    cardDoing,
    failure,
  }
}
