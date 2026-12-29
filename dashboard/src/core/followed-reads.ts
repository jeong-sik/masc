import { useEffect, useEffectEvent } from 'react'
import { WORK_READ_COALESCE_MS } from '../config/constants'
import { isEpochCurrent, sessionEpoch } from './auth'
import { followReads, type RereadCause, type ServerRead } from './observer-notice'

/**
 * A screen reads again when a notice names one of `reads`: once for the notices that arrive together, and what is
 * selected by then. A stream that comes back maybe behind says so once, so that is read at once. `reads` is a module
 * constant.
 */
export function useFollowedReads(
  reads: readonly ServerRead[], reread: (cause: RereadCause) => void, keeper?: string | null,
) {
  const epoch = sessionEpoch.value
  const read = useEffectEvent((cause: RereadCause) => {
    if (isEpochCurrent(epoch)) reread(cause)
  })
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined
    const readNow = (cause: RereadCause) => {
      clearTimeout(timer)
      timer = undefined
      read(cause)
    }
    const stopFollowing = followReads(reads, (_due, cause) => {
      if (cause === 'maybe_behind') readNow(cause)
      else timer ??= setTimeout(readNow, WORK_READ_COALESCE_MS, cause)
    }, keeper)
    return () => {
      stopFollowing()
      clearTimeout(timer)
    }
  }, [epoch, reads, keeper])
}

const UNNAMED: readonly ServerRead[] = []

/** What no notice names is read again when the stream comes back maybe behind, or the person asks for the screen again. */
export function useUnnamedReads(reread: () => void) {
  useFollowedReads(UNNAMED, reread)
}
