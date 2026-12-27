/**
 * Follows what the server says changed on the Board. Notices that arrive together are told once.
 */

import { useCallback, useEffect, useEffectEvent, useRef } from 'react'
import { subscribeObserverFrames, subscribeObserverReconnect } from '../../../core/observer'
import { isRecord } from '../../../lib/type-guards'

/** How long a notice waits for others. */
const GATHER_MS = 450

/** The posts that changed, by post id. `null` when it can be any of them. */
export type ChangedPosts = ReadonlySet<string> | null

function readNotice(data: unknown): { readonly postId: string | null } | null {
  if (!isRecord(data) || data.method !== 'notifications/board' || !isRecord(data.params)) return null
  // A vote or a deleted entry changes its author's total on other posts too.
  if (data.params.event_type === 'vote.changed'
    || (data.params.event_type === 'post.changed' && data.params.change === 'deleted')) {
    return { postId: null }
  }
  const { post_id: postId } = data.params
  return { postId: typeof postId === 'string' ? postId : null }
}

/** A write receipt can arrive beside its notice, or without one. */
export function useBoardNotices(onChange: (posts: ChangedPosts) => void): () => void {
  const tell = useEffectEvent(onChange)
  const localChange = useRef<(() => void) | null>(null)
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
    const gather = (postId: string | null) => {
      if (postId === null) posts = null
      else posts?.add(postId)
      timer ??= setTimeout(tellNow, GATHER_MS)
    }
    localChange.current = () => gather(null)
    const stopFrames = subscribeObserverFrames(({ data }) => {
      const notice = readNotice(data)
      if (notice !== null) gather(notice.postId)
    })
    // The stream came back without every notice since the last one, so anything may have changed.
    const stopReconnect = subscribeObserverReconnect(() => {
      posts = null
      tellNow()
    })
    return () => {
      localChange.current = null
      if (timer !== null) clearTimeout(timer)
      stopFrames()
      stopReconnect()
    }
  }, [])
  return useCallback(() => localChange.current?.(), [])
}
