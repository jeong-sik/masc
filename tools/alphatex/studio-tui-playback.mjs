import { Worker } from 'node:worker_threads'
import { mkdtemp, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { captureFluidSound, renderFluidSound } from './soundfont.mjs'
import { openPlayback } from './playback.mjs'

export async function studioWorker(job, signal) {
  signal.throwIfAborted()
  const worker = new Worker(new URL('./studio-tui-worker.mjs', import.meta.url), { workerData: job })
  let abort
  try {
    return await new Promise((resolve, reject) => {
      abort = () => reject(signal.reason)
      signal.addEventListener('abort', abort, { once: true })
      worker.once('error', reject)
      worker.once('exit', code => reject(new Error(`Music worker exited before replying (${code})`)))
      worker.once('message', message => message.error ? reject(new Error(message.error)) : resolve(message.result))
    })
  } finally {
    signal.removeEventListener('abort', abort)
    await worker.terminate()
  }
}

export function projectClock(project) {
  let previous = { tick: 0, seconds: 0, bpm: 120 }
  const segments = [previous]
  for (const tempo of project.tempos) {
    const seconds = previous.seconds + (tempo.tick - previous.tick) * 60 / (project.ppq * previous.bpm)
    previous = { ...tempo, seconds }
    segments.push(previous)
  }
  return {
    seconds(tick) {
      const at = segments.findLast(segment => segment.tick <= tick)
      return at.seconds + (tick - at.tick) * 60 / (project.ppq * at.bpm)
    },
    tick(seconds) {
      const at = segments.findLast(segment => segment.seconds <= seconds)
      return Math.round(at.tick + (seconds - at.seconds) * project.ppq * at.bpm / 60)
    },
  }
}

async function ownedOperation(operation, signal) {
  const abort = () => operation.cancel()
  signal.addEventListener('abort', abort, { once: true })
  try {
    if (signal.aborted) abort()
    return await operation.promise
  } finally { signal.removeEventListener('abort', abort) }
}

// The native player owns looping between the selected PCM frames. UI redraws
// only observe the playhead reports; they never schedule a note or a loop.
export async function playStudio(data, { from, to, loop, soundfontPath, output, signal, scheduleLoop, beforeStart, onHandle, onEvent }) {
  const dir = await mkdtemp(join(tmpdir(), 'masc-studio-play-'))
  try {
    signal.throwIfAborted()
    const prepared = await studioWorker({ kind: 'audio', data, from, to, path: join(dir, 'plan.json') }, signal)
    signal.throwIfAborted()
    const sound = await ownedOperation(captureFluidSound(soundfontPath), signal)
    signal.throwIfAborted()
    const cancel = new Int32Array(new SharedArrayBuffer(4))
    const wave = await ownedOperation(renderFluidSound(sound, { outputPath: join(dir, 'preview.wav'),
      preparation: { cancel, promise: Promise.resolve(prepared) } }), signal)
    signal.throwIfAborted()
    const { frameRange } = prepared
    if (frameRange.frameCount <= 0 || frameRange.offsetFrames + frameRange.frameCount > wave.soundfont.frames) {
      throw new Error('Select a region containing music')
    }
    const scheduled = scheduleLoop?.(wave.path, frameRange)
    if (scheduled) { await scheduled; return }
    await beforeStart()
    signal.throwIfAborted()
    const handle = openPlayback({ path: wave.path, frameRange,
      loop, signal, output, onEvent })
    onHandle(handle)
    try { await handle.ready } finally { await handle.completion }
  } finally { await rm(dir, { recursive: true, force: true }) }
}
