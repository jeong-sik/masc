/**
 * What 「지금 실행」 reads for the turns running now (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D2).
 *
 * The turns read is a snapshot the server answers when a turn begins or ends.
 * What a turn does in between arrives as preview frames on the Observer
 * stream, kept here for every Keeper the way the Keeper screens keep them.
 */

import { useCallback, useEffect, useState } from 'react'
import {
  authSession,
  canAccessMemberWorkspace,
  extractObserverTopics,
  isEpochCurrent,
  sessionEpoch,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  type Observed,
} from '../../core'
import { keeperRosterSources } from '../../core/observer'
import { NO_FLEET_TURN_PREVIEWS, retainFleetTurnPreview, type FleetTurnPreviews } from '../keepers/fleet-turn-previews'
import { parseKeeperTurnPreviewEvent } from '../keepers/keeper-observer-events'
import { loadKeeperRoster, loadKeeperRosterSource, readKeeperRosterSources } from '../keepers/keeper-roster-read'
import type { KeeperTurnRead } from './running-turns-view'

export interface RunningTurnsRead {
  readonly turns: Observed<ReadonlyMap<string, KeeperTurnRead>>
  readonly previews: FleetTurnPreviews
}

/** A turn that begins or ends reads the turns again after this pause, so a
 *  burst of frames reads once. */
const REREAD_PAUSE_MS = 250

type TurnPreviewEvent = NonNullable<ReturnType<typeof parseKeeperTurnPreviewEvent>>

const ignorePreview = (): void => {}

/** The turns read, kept current. `onPreview` gets what a turn does in between, and must stay the same function. */
function useTurnsRead(onPreview: (event: TurnPreviewEvent) => void): Observed<ReadonlyMap<string, KeeperTurnRead>> {
  const epoch = sessionEpoch.value
  // A session outside the member workspace reads nothing, like the tab's
  // other reads.
  const canRead = canAccessMemberWorkspace(authSession.value)

  useEffect(() => {
    if (!canRead) return undefined
    void loadKeeperRoster('mount')
    // A turns signal rereads the open-turn census alone; the tab shows no
    // part of the Keeper listing. The turns show only under a listing of the
    // same workspace, so while no listing is held the signal reads both, and
    // a listing read that failed is tried again by the next turn that moves.
    // A reconnect or resync reads both, as the workspace behind them may have
    // changed.
    let timer: ReturnType<typeof setTimeout> | null = null
    const rereadTurnsSoon = () => {
      if (timer !== null) return
      timer = setTimeout(() => {
        timer = null
        if (!isEpochCurrent(epoch)) return
        if (readKeeperRosterSources().roster.kind === 'value') void loadKeeperRosterSource('turns', 'sse')
        else void loadKeeperRoster('sse')
      }, REREAD_PAUSE_MS)
    }
    const rereadBoth = () => {
      if (isEpochCurrent(epoch)) void loadKeeperRoster('sse')
    }
    const unsubFrames = subscribeObserverFrames((frame) => {
      if (!isEpochCurrent(epoch)) return
      const event = parseKeeperTurnPreviewEvent(frame.data)
      if (event !== null) {
        onPreview(event)
        return
      }
      if (extractObserverTopics(frame).includes(keeperRosterSources.turns)) rereadTurnsSoon()
    })
    const unsubReconnect = subscribeObserverReconnect(rereadBoth)
    const unsubResync = subscribeObserverResync(rereadBoth)
    return () => {
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      unsubReconnect()
      unsubResync()
    }
  }, [epoch, canRead, onPreview])

  const sources = readKeeperRosterSources()
  return shownTurns(sources.roster, sources.turns)
}

/** The turns that run now, for a screen that says who runs and not what each
 *  turn does. A preview frame does not draw such a screen again. */
export function useOpenTurns(): Observed<ReadonlyMap<string, KeeperTurnRead>> {
  return useTurnsRead(ignorePreview)
}

export function useRunningTurns(): RunningTurnsRead {
  const epoch = sessionEpoch.value
  const canRead = canAccessMemberWorkspace(authSession.value)
  const [previews, setPreviews] = useState<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
  // A preview belongs to the session that received it.
  useEffect(() => { setPreviews(NO_FLEET_TURN_PREVIEWS) }, [epoch, canRead])
  const keepPreview = useCallback((event: TurnPreviewEvent) => {
    setPreviews((held) =>
      retainFleetTurnPreview(held, event.keeperName, {
        ownerKey: event.ownerKey,
        preview: event.preview,
        receivedAt: Date.now(),
        live: true,
      }),
    )
  }, [])
  return { turns: useTurnsRead(keepPreview), previews }
}

/** The turns read the tab shows. The roster holds turns back until a listing
 *  of the same workspace is read, so a listing read that failed would leave
 *  them loading; its failure is shown instead. */
export function shownTurns<T>(
  roster: Observed<unknown>,
  turns: Observed<T>,
): Observed<T> {
  return roster.kind === 'failed' && turns.kind !== 'value' ? roster : turns
}
