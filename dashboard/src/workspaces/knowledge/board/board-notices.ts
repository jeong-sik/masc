/**
 * Follows what the server says changed on the Board. Notices that arrive together are told once.
 */

import { useEffect, useEffectEvent } from 'react'
import {
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../../core/observer'
import { isRecord } from '../../../lib/type-guards'

/** How long a notice waits for others. */
const GATHER_MS = 450

/** The posts that changed, by post id. `null` when it can be any of them. */
export type ChangedPosts = ReadonlySet<string> | null

function readNotice(data: unknown): { readonly postId: string | null } | null {
  if (!isRecord(data) || data.method !== 'notifications/board' || !isRecord(data.params)) return null
  const { post_id: postId } = data.params
  return { postId: typeof postId === 'string' ? postId : null }
}

export function useBoardNotices(onChange: (posts: ChangedPosts) => void): void {
  const tell = useEffectEvent(onChange)
  useEffect(() => {
    let posts: Set<string> | null = new Set()
    let timer: ReturnType<typeof setTimeout> | null = null
    const tellNow = () => {
      if (timer !== null) clearTimeout(timer)
      timer = null
      const changed = posts
      posts = new Set()
      tell(changed)
    }
    // The stream was away, so anything may have changed.
    const missedSome = () => {
      posts = null
      tellNow()
    }
    const stopFrames = subscribeObserverFrames(({ data }) => {
      const notice = readNotice(data)
      if (notice === null) return
      if (notice.postId === null) posts = null
      else posts?.add(notice.postId)
      timer ??= setTimeout(tellNow, GATHER_MS)
    })
    const stopReconnect = subscribeObserverReconnect(missedSome)
    const stopResync = subscribeObserverResync(missedSome)
    return () => {
      if (timer !== null) clearTimeout(timer)
      stopFrames()
      stopReconnect()
      stopResync()
    }
  }, [])
}
