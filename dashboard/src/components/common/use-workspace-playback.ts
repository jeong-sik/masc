import { useLayoutEffect, useRef, useState } from 'react'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import { usePinVirtualRow } from '../primitives/virtual-row-pin'
import { observeAttachmentPlayback } from './attachment-playback-timing'

/** An element can keep playing after removal. Native requests also outlive
 *  the short fetch that established range support. Stop both on a session
 *  change, including inside a portal that is still closing. */
export function useWorkspacePlayback<T extends HTMLMediaElement>(url: string | null, epoch?: number) {
  const ref = useRef<T>(null)
  const [playing, setPlaying] = useState(false)
  usePinVirtualRow(playing)
  useLayoutEffect(() => {
    const player = ref.current
    if (!player || !url || epoch === undefined) {
      setPlaying(false)
      return
    }
    const source = url.startsWith('blob:') ? 'blob' : 'native'
    let detach: (() => void) | undefined
    let stopped = false
    const onPlay = () => { if (!stopped) setPlaying(true) }
    const onStop = () => { setPlaying(false) }
    const stop = () => {
      if (stopped) return
      stopped = true
      setPlaying(false)
      player.removeEventListener('play', onPlay)
      player.removeEventListener('playing', onPlay)
      player.removeEventListener('pause', onStop)
      player.removeEventListener('ended', onStop)
      player.removeEventListener('emptied', onStop)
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
    player.addEventListener('play', onPlay)
    player.addEventListener('playing', onPlay)
    player.addEventListener('pause', onStop)
    player.addEventListener('ended', onStop)
    player.addEventListener('emptied', onStop)
    // Assign only after checking the epoch. A stale lightbox can still
    // mount in a queued portal update after the session changed.
    detach = observeAttachmentPlayback(player, source)
    player.setAttribute('src', url)
    const release = sessionEpoch.subscribe(next => { if (next !== epoch) stop() })
    return () => { release(); stop() }
  }, [epoch, url])
  return ref
}
