/**
 * What Quotas · 지금 reads for the turns running now (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D2).
 *
 * The turns read is a snapshot the server answers when a turn begins or ends.
 * What a turn does in between arrives as preview frames on the Observer
 * stream, kept here for every Keeper the way the Keeper screens keep them.
 */

import { useEffect, useState } from 'react'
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
import { loadKeeperRoster, parseKeeperTurnPreviewEvent, readKeeperRosterSources } from '../keepers/keepers-api'
import type { KeeperTurnRead } from './running-turns-view'

export interface RunningTurnsRead {
  readonly turns: Observed<ReadonlyMap<string, KeeperTurnRead>>
  readonly previews: FleetTurnPreviews
}

/** A turn that begins or ends, or a Keeper that comes or goes, reads the
 *  turns again after this pause, so a burst of frames reads once. */
const REREAD_PAUSE_MS = 250

export function useRunningTurns(): RunningTurnsRead {
  const epoch = sessionEpoch.value
  // A session outside the member workspace reads nothing, like the tab's
  // other reads.
  const canRead = canAccessMemberWorkspace(authSession.value)
  const [previews, setPreviews] = useState<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)

  useEffect(() => {
    // A preview belongs to the session that received it.
    setPreviews(NO_FLEET_TURN_PREVIEWS)
    if (!canRead) return undefined
    void loadKeeperRoster('mount')
    let timer: ReturnType<typeof setTimeout> | null = null
    const rereadSoon = () => {
      if (timer !== null) return
      timer = setTimeout(() => {
        timer = null
        if (isEpochCurrent(epoch)) void loadKeeperRoster('sse')
      }, REREAD_PAUSE_MS)
    }
    const unsubFrames = subscribeObserverFrames((frame) => {
      if (!isEpochCurrent(epoch)) return
      const event = parseKeeperTurnPreviewEvent(frame.event, frame.data)
      if (event !== null) {
        setPreviews((held) =>
          retainFleetTurnPreview(held, event.keeperName, {
            ownerKey: event.ownerKey,
            preview: event.preview,
            receivedAt: Date.now(),
            live: true,
          }),
        )
        return
      }
      const topics = extractObserverTopics(frame)
      if (topics.includes(keeperRosterSources.turns) || topics.includes(keeperRosterSources.listing)) rereadSoon()
    })
    const unsubReconnect = subscribeObserverReconnect(rereadSoon)
    const unsubResync = subscribeObserverResync(rereadSoon)
    return () => {
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      unsubReconnect()
      unsubResync()
    }
  }, [epoch, canRead])

  return { turns: readKeeperRosterSources().turns, previews }
}
