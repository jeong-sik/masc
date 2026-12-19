/**
 * Read a surface's data again when the observer stream names one of its
 * topics, and after a reconnect or resync. Frames that arrive together
 * cause one read: each waits STREAM_REFRESH_DELAY_MS for the next.
 */

import { useEffect, useRef } from 'react'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import {
  extractObserverTopics,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import { followReads, type ServerRead } from '../../core/observer-notice'

const STREAM_REFRESH_DELAY_MS = 450

export function useStreamRefresh(topics: ReadonlySet<string>, reload: () => void): void {
  const epoch = sessionEpoch.value
  const reloadRef = useRef(reload)
  reloadRef.current = reload

  useEffect(() => {
    let live = true
    let timer: ReturnType<typeof setTimeout> | null = null
    const recover = () => {
      if (!live || !isEpochCurrent(epoch)) return
      reloadRef.current()
    }
    const unsubFrames = subscribeObserverFrames((frame) => {
      if (!extractObserverTopics(frame).some((topic) => topics.has(topic))) return
      if (timer !== null) clearTimeout(timer)
      timer = setTimeout(() => {
        timer = null
        recover()
      }, STREAM_REFRESH_DELAY_MS)
    })
    const unsubReconnect = subscribeObserverReconnect(recover)
    const unsubResync = subscribeObserverResync(recover)
    return () => {
      live = false
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      unsubReconnect()
      unsubResync()
    }
  }, [epoch, topics])
}

/**
 * Read a surface's data again when a notice names one of `reads`, and at once when the stream may have
 * missed one (RFC a-notice-names-the-read-that-changed §3.3). Notices that arrive together cause one
 * read, as in {@link useStreamRefresh}. `reads` is a module constant.
 */
export function useFollowReads(reads: readonly ServerRead[], reload: () => void): void {
  const epoch = sessionEpoch.value
  const reloadRef = useRef(reload)
  reloadRef.current = reload

  useEffect(() => {
    let live = true
    let timer: ReturnType<typeof setTimeout> | null = null
    const recover = () => {
      if (!live || !isEpochCurrent(epoch)) return
      reloadRef.current()
    }
    const stopFollowing = followReads(reads, (_due, cause) => {
      if (timer !== null) clearTimeout(timer)
      timer = null
      if (cause === 'maybe_behind') {
        recover()
        return
      }
      timer = setTimeout(() => {
        timer = null
        recover()
      }, STREAM_REFRESH_DELAY_MS)
    })
    return () => {
      live = false
      if (timer !== null) clearTimeout(timer)
      stopFollowing()
    }
  }, [epoch, reads])
}
