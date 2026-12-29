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

type Interest = 'activity' | 'content'

function readNotice(data: unknown, interest: Interest): { postId: string | null; deleted: boolean } | null {
  if (!isRecord(data) || data.method !== 'notifications/board' || !isRecord(data.params)) return null
  const { event_type: event, post_id: postId, change } = data.params
  const deleted = event === 'post.changed' && change === 'deleted'
  // Board readers show author totals across posts. A citation shows only
  // the text, while an opaque board.changed must still reach both readers.
  if (interest === 'content' && (event === 'vote.changed' || event === 'reaction.changed')) return null
  if (interest === 'activity' && (event === 'vote.changed' || deleted)) return { postId: null, deleted }
  return { postId: typeof postId === 'string' ? postId : null, deleted }
}

/** A write receipt can arrive beside its notice, or without one. */
export function useBoardNotices(onChange: (posts: ChangedPosts, deleted: ChangedPosts) => void,
  interest: Interest = 'activity'): () => void {
  const tell = useEffectEvent(onChange)
  const localChange = useRef<(() => void) | null>(null)
  useEffect(() => {
    let posts: Set<string> | null = new Set()
    let deleted: Set<string> | null = new Set()
    let timer: ReturnType<typeof setTimeout> | null = null
    const tellNow = () => {
      if (timer !== null) clearTimeout(timer)
      timer = null
      const changed = posts
      const removals = deleted
      posts = new Set()
      deleted = new Set()
      tell(changed, removals)
    }
    const gather = (postId: string | null, removed = false) => {
      if (postId === null) posts = null
      else posts?.add(postId)
      if (removed) {
        if (postId === null) deleted = null
        else deleted?.add(postId)
      }
      timer ??= setTimeout(tellNow, GATHER_MS)
    }
    localChange.current = () => gather(null)
    const stopFrames = subscribeObserverFrames(({ data }) => {
      const notice = readNotice(data, interest)
      if (notice !== null) gather(notice.postId, notice.deleted)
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
  }, [interest])
  return useCallback(() => localChange.current?.(), [])
}
