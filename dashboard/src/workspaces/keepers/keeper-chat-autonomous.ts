import { useCallback, useEffect, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { fetchKeeperAutonomousTurnsApi } from './chat-autonomous-turns'
import type { ChatTranscriptEntry } from './types'

interface AutonomousTurns {
  readonly entries: readonly ChatTranscriptEntry[]
  readonly error: string | null
}

/** The Keeper's autonomous turns, read only while the chat shows them.
 *  `reread` is for when a turn finished or events may have been missed. */
export function useAutonomousTurns(
  keeperName: string,
  epoch: number,
  isShown: boolean,
): { readonly turns: AutonomousTurns | null; readonly reread: () => void } {
  const [generation, setGeneration] = useState(0)
  const [read, setRead] = useState<AutonomousTurns & {
    readonly keeperName: string
    readonly epoch: number
  } | null>(null)
  useEffect(() => {
    if (!isShown) return
    const controller = new AbortController()
    const startEpoch = currentSessionEpoch()
    void fetchKeeperAutonomousTurnsApi(keeperName, controller.signal).then((result) => {
      if (controller.signal.aborted || !isEpochCurrent(startEpoch)) return
      setRead((previous) => {
        // A failed reread keeps the turns already shown and reports the failure.
        const shown = previous?.keeperName === keeperName && previous.epoch === startEpoch ? previous.entries : []
        return result.ok
          ? { keeperName, epoch: startEpoch, entries: result.value, error: null }
          : { keeperName, epoch: startEpoch, entries: shown, error: result.error.message }
      })
    })
    return () => controller.abort()
  }, [isShown, keeperName, epoch, generation])
  return {
    turns: isShown && read?.keeperName === keeperName && read.epoch === epoch ? read : null,
    reread: useCallback(() => setGeneration((n) => n + 1), []),
  }
}
