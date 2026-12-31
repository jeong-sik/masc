const measurement = 'masc.attachment.playback'

export function formatPlaybackTime(ms: number): string {
  if (!Number.isFinite(ms) || ms <= 0) return '0:00'
  const totalSec = Math.floor(ms / 1000)
  const mins = Math.floor(totalSec / 60)
  const secs = totalSec % 60
  return `${mins}:${secs.toString().padStart(2, '0')}`
}
type Delay = { phase: 'start' | 'resume' | 'rebuffer'; at: number }
type Stop = 'pause' | 'ended' | 'error' | 'abort' | 'emptied'
type Frames = { total: number; dropped: number }
type Attempt = { at: number; delay: Delay | null; frames?: Frames }

function framesOf(total: number, dropped: number): Frames | undefined {
  return Number.isSafeInteger(total) && Number.isSafeInteger(dropped) && total >= dropped && dropped >= 0
    ? { total, dropped }
    : undefined
}

function readFrames(player: HTMLMediaElement): Frames | undefined {
  if (!(player instanceof HTMLVideoElement)) return undefined
  try {
    const sample = player.getVideoPlaybackQuality?.()
    return sample && framesOf(sample.totalVideoFrames, sample.droppedVideoFrames)
  } catch {
    // Some players do not expose decoder counters.
    return undefined
  }
}

function frameDelta(before?: Frames, after?: Frames): Frames | undefined {
  return before && after && framesOf(after.total - before.total, after.dropped - before.dropped)
}

/** One native element and one source. No media URL, persistent history,
 *  timers, network reads, or callbacks into the player controls. */
export function observeAttachmentPlayback(player: HTMLMediaElement, source: 'native' | 'blob') {
  if (typeof globalThis.performance?.measure !== 'function' || typeof performance.clearMeasures !== 'function') return
  const media = player instanceof HTMLVideoElement ? 'video' : 'audio'
  let attempt: Attempt | null = null
  let played = false
  let seek: number | null = null

  function record(phase: Delay['phase'] | 'seek' | 'attempt', start: number, end: number,
                  outcome: Stop | 'playing' | 'seeked' | 'seeking', frames?: Frames) {
    if (!Number.isFinite(start) || !Number.isFinite(end) || start < 0 || end < start) return
    try {
      const detail = { media, source, phase, outcome, ...(frames && { frames }) }
      performance.measure(measurement, { start, end, detail })
      // Live PerformanceObservers have their own queue. Do not keep the
      // entries in the page timeline after delivery to that queue.
      performance.clearMeasures(measurement)
    } catch { /* Timing support must never determine whether a file plays. */ }
  }

  function stop(reason: Stop, at: number) {
    if (seek !== null) record('seek', seek, at, reason)
    seek = null
    if (attempt) {
      const { delay, frames } = attempt
      if (delay) record(delay.phase, delay.at, at, reason)
      const last = reason === 'pause' || reason === 'ended' ? readFrames(player) : undefined
      record('attempt', attempt.at, at, reason, frameDelta(frames, last))
      attempt = null
    }
    if (reason !== 'pause' && reason !== 'ended') played = false
  }

  const handlers = {
    play(at) {
      if (attempt) return
      attempt = { at, delay: { phase: played ? 'resume' : 'start', at }, frames: readFrames(player) }
    },
    playing(at) {
      if (!attempt) return
      if (attempt.delay) record(attempt.delay.phase, attempt.delay.at, at, 'playing')
      attempt.delay = null
      played = true
    },
    waiting(at) {
      if (attempt && !attempt.delay && seek === null && !player.seeking) {
        attempt.delay = { phase: 'rebuffer', at }
      }
    },
    seeking(at) {
      if (attempt?.delay?.phase === 'rebuffer') {
        record('rebuffer', attempt.delay.at, at, 'seeking')
        attempt.delay = null
      }
      seek ??= at
    },
    seeked(at) {
      if (seek !== null) record('seek', seek, at, 'seeked')
      seek = null
    },
    // At the end of a non-looping file the browser fires pause first.
    pause: at => stop(player.ended ? 'ended' : 'pause', at),
    ended: at => stop('ended', at),
    abort: at => stop('abort', at),
    emptied: at => stop('emptied', at),
    error: at => stop('error', at),
  } satisfies Record<string, (at: number) => void>

  const listeners = Object.entries(handlers).map(([name, handle]) => {
    const listener = (event: Event) => handle(event.timeStamp)
    player.addEventListener(name, listener)
    return () => player.removeEventListener(name, listener)
  })
  return () => { for (const remove of listeners) remove() }
}
