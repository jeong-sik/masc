import { applySourceEdits, performanceMidi } from '../studio-performance.mjs'

// Only the sequence is prepared here. The audio context and playback clock
// stay with the player that received the user's play request.
export async function playbackBytes({ doc, source, edits, parts, tracks, sounds, lasts }) {
  const midi = applySourceEdits(doc.kind, source, edits)
  return performanceMidi(doc, midi, parts, tracks, sounds, lasts)
}

// The player can request a mix while an export is preparing a single part.
// Keep the requests separate and transfer only the newly encoded result.
export function playbackPreparation(start = () =>
  new Worker(new URL('./playback-worker.mjs', import.meta.url), { type: 'module', name: 'Music Studio MIDI' })) {
  let worker, unavailable = false, closed = false, serial = 0
  const pending = new Map()
  function terminate() {
    worker?.terminate()
    worker = undefined
  }
  function fallback() {
    unavailable = true
    terminate()
    for (const { request, resolve } of pending.values()) resolve(playbackBytes(request))
    pending.clear()
  }
  function open() {
    if (closed || unavailable || worker) return
    try {
      const current = start()
      worker = current
      current.onerror = current.onmessageerror = event => {
        event.preventDefault()
        if (worker === current) fallback()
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
      fallback()
    }
  }
  const cancelled = () => new DOMException('MIDI 준비를 취소했습니다.', 'AbortError')
  function cancel() {
    if (pending.size) terminate()
    for (const job of pending.values()) job.reject(cancelled())
    pending.clear()
  }
  return {
    async make(request) {
      if (closed) throw cancelled()
      open()
      if (!worker) return playbackBytes(request)
      const id = ++serial
      return new Promise((resolve, reject) => {
        pending.set(id, { request, resolve, reject })
        try { worker.postMessage({ id, request }) }
        catch { fallback() }
      })
    },
    cancel,
    close() {
      closed = true
      cancel()
      terminate()
    },
  }
}
