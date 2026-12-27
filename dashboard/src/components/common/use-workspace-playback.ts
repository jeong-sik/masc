import { useLayoutEffect, useRef } from 'react'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import { observeAttachmentPlayback } from './attachment-playback-timing'

/** An element can keep playing after removal. Native requests also outlive
 *  the short fetch that established range support. Stop both on a session
 *  change, including inside a portal that is still closing. */
export function useWorkspacePlayback<T extends HTMLMediaElement>(url: string | null, epoch?: number) {
  const ref = useRef<T>(null)
  useLayoutEffect(() => {
    const player = ref.current
    if (!player || !url || epoch === undefined) return
    const source = url.startsWith('blob:') ? 'blob' : 'native'
    let detach: (() => void) | undefined
    let stopped = false
    const stop = () => {
      if (stopped) return
      stopped = true
      detach?.()
      if (!player.paused) player.pause()
      player.removeAttribute('src')
      player.removeAttribute('poster')
      // Object URLs are released by their owner. A native load must be
      // reset explicitly to abort the media element's outstanding reads.
      if (source === 'native') player.load()
    }
    if (!isEpochCurrent(epoch)) {
      stop()
      return
    }
    // Assign only after checking the epoch. A stale lightbox can still
    // mount in a queued portal update after the session changed.
    detach = observeAttachmentPlayback(player, source)
    player.setAttribute('src', url)
    const release = sessionEpoch.subscribe(next => { if (next !== epoch) stop() })
    return () => { release(); stop() }
  }, [epoch, url])
  return ref
}
