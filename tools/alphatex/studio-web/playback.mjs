import { applySourceEdits, performanceMidi, trackId } from '../studio-performance.mjs'
import { independentMidiTracks } from '../midi-source.mjs'
import { joinedStaves } from '../studio-sheet.mjs'

// Only the sequence is prepared here. The audio context and playback clock
// stay with the player that received the user's play request.
export async function playbackBytes({ doc, source, edits, parts, tracks, sounds, lasts }) {
  const midi = applySourceEdits(doc.kind, source, edits)
  return performanceMidi(doc, midi, parts, tracks, sounds, lasts)
}

// Keep the original routing in the worker. A mute or solo changes the
// audible keys, but custom sounds and extra parts can reroute a channel.
export function playbackMix() {
  const encoded = independentMidiTracks()
  return async request => {
    const { doc, source, edits, parts, tracks, sounds, lasts } = request
    if (doc.kind === 'midi' && !doc.sheet?.clock && !joinedStaves(doc.sheet).length && Array.isArray(parts) && !parts.length &&
        Array.isArray(tracks) && tracks.every(id => typeof id === 'string') &&
        (sounds === undefined || sounds && !Object.keys(sounds).length) && Array.isArray(edits)) {
      const bytes = encoded(source, edits, Math.max(lasts ?? 0, doc.sheet?.endTick ?? 0),
        (track, channel) => tracks.includes(trackId(doc.kind, track, channel)))
      if (bytes) return bytes
    }
    return playbackBytes(request)
  }
}

// The player can request a mix while an export is preparing a single part.
// Keep the requests separate and transfer only the newly encoded result.
export function playbackPreparation(start = () =>
  new Worker(new URL('./playback-worker.mjs', import.meta.url), { type: 'module', name: 'Music Studio MIDI' })) {
  let worker, onPage, closed = false, serial = 0
  const pending = new Map()
  function terminate() {
    worker?.terminate()
    worker = undefined
  }
  function fallback(stage) {
    // Reuse the same track encoder for edits after a worker failure.
    onPage = playbackMix()
    terminate()
    for (const { request, resolve } of pending.values()) resolve(onPage(request))
    pending.clear()
    // Keep the draft, filename and any URLs out of the console.
    console.warn('[Music Studio] Preparing MIDI on the page. Worker unavailable during ' + stage + '.')
  }
  function open() {
    if (closed || onPage || worker) return
    try {
      const current = start()
      worker = current
      current.onerror = current.onmessageerror = event => {
        event.preventDefault()
        if (worker === current) fallback('delivery')
      }
      current.onmessage = ({ data }) => {
        if (worker !== current) return
        const job = pending.get(data.id)
        if (!job) return
        pending.delete(data.id)
        // Validation failed in the shared encoder. Retrying cannot repair the draft.
        if (data.bytes instanceof Uint8Array) job.resolve(data.bytes)
        else job.reject(new Error(data.error))
      }
    } catch {
      // A browser or its content policy can disable module workers.
      fallback('startup')
    }
  }
  const cancelled = () => new DOMException('MIDI 준비를 취소했습니다.', 'AbortError')
  function cancel() {
    if (pending.size) terminate()
    for (const job of pending.values()) job.reject(cancelled())
    pending.clear()
  }
  function reset() {
    cancel()
    terminate()
    // Stop and replay keep the current encoder. A new project releases
    // its predecessor's tracks and gets a fresh attempt on first play.
    onPage = undefined
  }
  return {
    async make(request) {
      if (closed) throw cancelled()
      open()
      if (onPage) return onPage(request)
      const id = ++serial
      return new Promise((resolve, reject) => {
        pending.set(id, { request, resolve, reject })
        try { worker.postMessage({ id, request }) }
        catch { fallback('dispatch') }
      })
    },
    cancel,
    reset,
    close() {
      closed = true
      reset()
    },
  }
}
