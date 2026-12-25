/**
 * Read a surface's data again when the observer stream names one of its
 * topics, and when the stream comes back maybe behind. Frames that arrive
 * together cause one read: each waits STREAM_REFRESH_DELAY_MS for the next.
 */

import { useEffect, useRef } from 'react'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import {
  extractObserverTopics,
  subscribeObserverFrames,
  subscribeObserverReconnect,
} from '../../core/observer'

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
    return () => {
      live = false
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      unsubReconnect()
    }
  }, [epoch, topics])
}
