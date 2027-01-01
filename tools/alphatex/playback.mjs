import { isHostClock } from './host-clock.mjs'
import { spawn } from 'node:child_process'
import { existsSync } from 'node:fs'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'
import { randomUUID } from 'node:crypto'

export const transportPath = fileURLToPath(new URL('./music-transport', import.meta.url))
export const hasNativePlayback = () => existsSync(transportPath)
export const midiTransportPath = fileURLToPath(new URL('./music-midi', import.meta.url))
export const midiClipTransportPath = fileURLToPath(new URL('./music-midi-clip', import.meta.url))
export const arrangementTransportPath = fileURLToPath(new URL('./music-arrangement', import.meta.url))
export async function midiDestinations({ executable = midiTransportPath, signal, protocol = 1 } = {}) {
  if (![1, 2].includes(protocol)) throw new Error('Unknown MIDI destination protocol family')
  signal?.throwIfAborted()
  const child = spawn(executable, ['destinations'], { stdio: ['ignore', 'pipe', 'pipe'] })
  let output = '', detail = '', failure = null, cancelled = false
  child.stdout.setEncoding('utf8').on('data', text => { output += text })
  child.stderr.setEncoding('utf8').on('data', text => { detail += text })
  const abort = () => { cancelled = true; child.kill('SIGTERM') }
  signal?.addEventListener('abort', abort, { once: true })
  try {
    await new Promise((resolve, reject) => {
      child.once('error', error => { failure = error })
      child.once('close', (code, exitSignal) => {
        if (cancelled) reject(signal.reason)
        else if (failure) reject(failure)
        else if (code !== 0) reject(new Error(detail || `MIDI discovery ended: ${code ?? exitSignal}`))
        else resolve()
      })
    })
  } finally { signal?.removeEventListener('abort', abort) }
  const result = JSON.parse(output)
  if (result.kind !== 'destinations' || !Array.isArray(result.destinations)) throw new Error('Malformed MIDI destination list')
  const ids = new Set()
  for (const device of result.destinations) {
    if (device.kind !== 'midi' || device.protocol !== protocol || protocol === 2 && ![1, 2].includes(device.nativeProtocol) || typeof device.id !== 'string' || !device.id
        || typeof device.name !== 'string' || ids.has(device.id)) throw new Error('Malformed MIDI destination identity')
    ids.add(device.id)
  }
  return result.destinations
}

// One owned child is one transport. Completion means its pipes and process have
// closed, rather than merely receiving a stopped acknowledgement.
export function openPlayback({ path, output, midiOutput, midiBindings, midiClipPlan, frameRange, loop = false, format = 'wave', onEvent = () => {}, signal,
  executable = format === 'midi-clip' ? midiClipTransportPath : ['wave-arrangement', 'mixed-arrangement', 'capture-session', 'capture-arrangement', 'hybrid-arrangement', 'capture-audio-arrangement'].includes(format) ? arrangementTransportPath : midiOutput === undefined ? transportPath : midiTransportPath, spawnProcess = spawn } = {}) {
  signal?.throwIfAborted()
  const hybrid = format === 'hybrid-arrangement'
  const clip = format === 'midi-clip'
  const midiClipSource = clip ? structuredClone(midiClipPlan?.source) : undefined
  if (clip && (midiOutput === undefined || output !== undefined || midiBindings !== undefined || loop
      || midiClipPlan?.kind !== 'midi-clip-playback' || midiClipPlan.schemaVersion !== 1 || midiClipPlan.destination !== midiOutput
      || !midiClipSource || !Number.isInteger(midiClipSource.ppq) || midiClipSource.ppq < 1 || midiClipSource.ppq > 65535
      || ![midiClipSource.originalSha256, midiClipSource.documentSha256].every(value => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value)))) {
    throw new Error('Native Clip playback requires its admitted source and explicit MIDI2 output')
  }
  const clipTime = value => {
    if (!value || typeof value.numerator !== 'string' || !/^(0|[1-9][0-9]*)$/.test(value.numerator)
        || value.denominator !== String(midiClipSource.ppq)) throw new Error('Native Clip admission requires an exact source-clock fraction')
    const numerator = BigInt(value.numerator), denominator = BigInt(value.denominator)
    const rounded = numerator / denominator + (numerator % denominator ? 1n : 0n)
    if (rounded >= 0xffffffffffffffffn) throw new Error('Native Clip admission exceeds its output clock')
    return String(rounded)
  }
  const clipDuration = clip ? clipTime(midiClipPlan.durationNanoseconds) : null
  const clipSetup = clip ? clipTime(midiClipPlan.setupNanoseconds) : null
  if (clip && BigInt(clipSetup) > BigInt(clipDuration)) throw new Error('Native Clip admission ends before its setup phase')
  const captured = ['capture-session', 'capture-arrangement'].includes(format), mixed = format === 'mixed-arrangement' || captured || hybrid
  if (!['wave', 'wave-arrangement', 'midi-arrangement', 'mixed-arrangement', 'capture-session', 'capture-arrangement', 'hybrid-arrangement', 'capture-audio-arrangement', 'midi-clip'].includes(format) || ['wave-arrangement', 'capture-audio-arrangement'].includes(format) && midiOutput !== undefined) throw new Error('Invalid arrangement playback route or loop')
  if ((format === 'midi-arrangement' || mixed) && (midiOutput === undefined || midiBindings === undefined)) throw new Error('MIDI arrangement requires explicit bindings')
  if (format === 'capture-session' && loop) throw new Error('Arrange the captured take before selecting a loop')
  if (mixed && !captured && output === undefined) throw new Error('Mixed arrangement requires an explicit audio output')
  if (typeof path !== 'string' || !path) throw new Error('A playback source path is required')
  if (output !== undefined && (typeof output !== 'string' || !output)) throw new Error('Invalid output UID')
  if (midiOutput !== undefined && (typeof midiOutput !== 'string' || !midiOutput)) throw new Error('Invalid MIDI destination ID')
  if (!mixed && output !== undefined && midiOutput !== undefined) throw new Error('Choose an audio output or a MIDI destination')
  if (midiBindings !== undefined) {
    if (midiOutput === undefined || !Array.isArray(midiBindings) || !midiBindings.length
        || midiBindings.some(binding => !Number.isSafeInteger(binding?.port) || binding.port < 0 || binding.port > ((format === 'midi-arrangement' || mixed) ? Number.MAX_SAFE_INTEGER : 127)
          || typeof binding.destination !== 'string' || !binding.destination)
        || new Set(midiBindings.map(binding => binding.port)).size !== midiBindings.length
        || (hybrid ? midiBindings.some(binding => ![1, 2].includes(binding.protocol)) : false)
        || new Set(midiBindings.map(binding => hybrid ? JSON.stringify([binding.destination, binding.protocol]) : binding.destination)).size !== midiBindings.length
        || midiBindings[0].destination !== midiOutput) throw new Error('Invalid MIDI source bindings')
    midiBindings = midiBindings.map(({ port, destination, protocol }) => ({ port, destination, ...(hybrid ? { protocol } : {}) }))
  }
  if (typeof loop !== 'boolean') throw new Error('Invalid loop selection')
  if (frameRange !== undefined && frameRange !== null) frameRange = { offsetFrames: frameRange.offsetFrames, frameCount: frameRange.frameCount }
  if (frameRange !== undefined && (format !== 'wave' || midiOutput !== undefined
      || !Number.isSafeInteger(frameRange?.offsetFrames) || frameRange.offsetFrames < 0
      || !Number.isSafeInteger(frameRange.frameCount) || frameRange.frameCount <= 0
      || !Number.isSafeInteger(frameRange.offsetFrames + frameRange.frameCount))) throw new Error('Invalid PCM playback window')
  const selectedID = mixed ? output : midiOutput ?? output
  const selection = mixed || midiOutput === undefined ? (output === undefined ? [] : ['--output', output]) : ['--destination', midiOutput]
  const args = ['play', '--file', path, ...selection, ...(loop ? ['--loop'] : []),
    ...(frameRange ? ['--offset-frames', String(frameRange.offsetFrames), '--frame-count', String(frameRange.frameCount)] : [])]
  const child = spawnProcess(executable, args, { stdio: ['pipe', 'pipe', 'pipe'] })
  let failure = null, final = null, current = null, firstDevice = null, loopBindings = null, nativeBindings = null, started = false, closed = false, stopping = false, detail = ''
  let clipPrepared = false
  let resolveReady, rejectReady, resolveDone, rejectDone
  const epochs = new Map(), replacements = new Map()
  function rejectPending(error) {
    for (const requests of [epochs, replacements]) {
      for (const pending of requests.values()) pending.reject(error)
      requests.clear()
    }
  }
  const ready = new Promise((resolve, reject) => { resolveReady = resolve; rejectReady = reject })
  const completion = new Promise((resolve, reject) => { resolveDone = resolve; rejectDone = reject })
  // Callers may await either phase; keep rejection observed until they attach.
  ready.catch(() => {}); completion.catch(() => {})
  function fail(error) {
    if (failure) return
    failure = error
    rejectPending(error)
    rejectReady(error)
    if (!closed) child.kill('SIGTERM')
  }
  const lines = createInterface({ input: child.stdout, crlfDelay: Infinity })
  lines.on('line', line => {
    if (failure || closed) return
    try {
      const event = JSON.parse(line)
      if (event.kind === 'error') {
        if (typeof event.message !== 'string' || !event.message) throw new Error('Malformed playback error')
        fail(new Error(event.message))
        onEvent(event); return
      }
      if (!(clip ? ['ready', 'playing', 'paused', 'stopped'] : ['playing', 'paused', 'stopped']).includes(event.kind) || final
          || !Number.isFinite(event.currentTime) || !Number.isFinite(event.duration)
          || (midiBindings === undefined && !clip ? event.duration <= 0 : event.duration < 0) || event.currentTime < 0 || event.currentTime > event.duration
          || event.refusal !== undefined && (event.kind === 'stopped' || typeof event.refusal !== 'string' || !event.refusal)
          || typeof event.device?.id !== 'string' || !event.device.id || typeof event.device.name !== 'string'
          || (mixed || midiOutput === undefined ? !Number.isInteger(event.device.outputs) || event.device.outputs <= 0
            : event.device.kind !== 'midi' || event.device.protocol !== (clip ? 2 : 1)) || event.loop !== loop) {
        throw new Error('Malformed playback state')
      }
      if (clip) {
        const integer = value => typeof value === 'string' && /^(0|[1-9][0-9]*)$/.test(value) && BigInt(value) < 0xffffffffffffffffn
        if (event.format !== format || event.clock?.kind !== 'monotonic-nanoseconds' || event.device.nativeProtocol !== 2
            || !integer(event.currentNanoseconds) || !integer(event.durationNanoseconds) || !integer(event.setupNanoseconds)
            || BigInt(event.currentNanoseconds) > BigInt(event.durationNanoseconds) || BigInt(event.setupNanoseconds) > BigInt(event.durationNanoseconds)
            || event.currentTime !== Number(event.currentNanoseconds) / 1e9 || event.duration !== Number(event.durationNanoseconds) / 1e9
            || event.source?.originalSha256 !== midiClipSource.originalSha256 || event.source?.documentSha256 !== midiClipSource.documentSha256
            || event.source?.ppq !== midiClipSource.ppq || clipDuration !== null && clipDuration !== event.durationNanoseconds
            || clipSetup !== null && clipSetup !== event.setupNanoseconds) throw new Error('Native Clip state differs from the admitted clock, source or protocol')
      }
      if (mixed && (event.format !== format || !isHostClock(event.clock))) throw new Error('Missing combined arrangement clock')
      if (frameRange && (event.frameRange?.offsetFrames !== frameRange.offsetFrames
          || event.frameRange?.frameCount !== frameRange.frameCount)) throw new Error('Playback PCM window differs from the selected source frames')
      if (format === 'capture-audio-arrangement' && (event.format !== format || !isHostClock(event.clock))) throw new Error('Missing captured audio arrangement clock')
      if (midiBindings !== undefined) {
        if (loop && ['capture-arrangement', 'hybrid-arrangement'].includes(format)) {
          // Only reached raw-UMP effects open destinations. The native owner
          // may omit silent/out-of-window outputs; every acquired protocol/UID
          // must still come from the selection and remain fixed for this child.
          const identity = binding => JSON.stringify([binding?.device?.id, binding?.device?.protocol])
          if (!Array.isArray(event.bindings) || event.bindings.some((binding, index) => binding.port !== index
              || binding.device?.kind !== 'midi' || typeof binding.device.name !== 'string'
              || !midiBindings.some(selected => selected.destination === binding.device.id
                && (hybrid ? selected.protocol : 2) === binding.device.protocol))
              || new Set(event.bindings.map(identity)).size !== event.bindings.length
              || hybrid && midiBindings.some(selected => selected.protocol === 1
                && !event.bindings.some(binding => binding.device.id === selected.destination && binding.device.protocol === 1))) {
            throw new Error('Playback loop acquired an unselected MIDI destination')
          }
          const identities = JSON.stringify(event.bindings.map(identity))
          if (loopBindings !== null && loopBindings !== identities) throw new Error('Playback loop changed its acquired MIDI destinations')
          loopBindings ??= identities
        } else if (!Array.isArray(event.bindings) || event.bindings.length !== midiBindings.length
            || event.bindings.some((binding, index) => binding.port !== midiBindings[index].port
              || binding.device?.id !== midiBindings[index].destination || binding.device.kind !== 'midi'
              || binding.device.protocol !== (hybrid ? midiBindings[index].protocol : captured ? 2 : 1) || typeof binding.device.name !== 'string')) {
          throw new Error('Playback source ports differ from the selected bindings')
        }
        if (captured || hybrid) {
          // protocol identifies the source owner family; nativeProtocol pins
          // the actual destination independently of that logical identity.
          const reached = event.bindings.filter(binding => binding.device.protocol === 2)
          if (reached.some(binding => ![1, 2].includes(binding.device.nativeProtocol))) throw new Error('Missing captured MIDI native protocol')
          const identity = JSON.stringify(reached.map(binding => [binding.device.id, binding.device.nativeProtocol]))
          if (nativeBindings !== null && nativeBindings !== identity) throw new Error('Playback changed its captured MIDI native protocol')
          nativeBindings ??= identity
        }
      }
      if (selectedID !== undefined && event.device.id !== selectedID || firstDevice !== null && event.device.id !== firstDevice) {
        throw new Error('Playback output differs from the selected device')
      }
      if (clip && event.kind === 'ready') {
        if (clipPrepared || current || event.currentNanoseconds !== '0' || event.refusal !== undefined) throw new Error('Invalid native Clip preparation acknowledgement')
        clipPrepared = true; firstDevice = event.device.id
        if (!stopping) child.stdin.write('{"kind":"start"}\n')
        onEvent(event); return
      }
      if (clip && event.kind !== 'stopped' && !clipPrepared) throw new Error('Native Clip playback did not prepare before starting')
      if (!current && event.kind !== 'playing' && event.kind !== 'stopped') throw new Error('Playback did not begin with a playing acknowledgement')
      firstDevice ??= event.device.id
      current = event
      if (event.loopRequest !== undefined) {
        const pending = replacements.get(event.loopRequest)
        if (!pending) throw new Error('Unexpected loop replacement acknowledgement')
        replacements.delete(event.loopRequest)
        if (event.loopError) pending.reject(new Error(event.loopError))
        else pending.resolve()
      }
      if (event.recordingRequest !== undefined) {
        const pending = epochs.get(event.recordingRequest)
        if (pending) {
          epochs.delete(event.recordingRequest)
          if (event.kind === 'playing') pending.resolve(event)
          else pending.reject(new Error('Arrangement is not playing at recording admission'))
        }
      }
      if (event.kind === 'stopped') rejectPending(new Error('Playback stopped before recording admission'))
      if (event.kind === 'stopped') final = event
      else if (event.kind === 'playing') { started = true; resolveReady(event) }
      onEvent(event)
    } catch (error) { fail(error) }
  })
  lines.once('error', fail)
  child.stdout.once('error', fail)
  child.stdin.once('error', fail)
  child.stderr.setEncoding('utf8').on('data', text => { detail += text })
  child.once('error', fail)
  const abort = () => { stopping = true; child.kill('SIGTERM') }
  signal?.addEventListener('abort', abort, { once: true })
  child.once('close', (code, exitSignal) => {
    closed = true; signal?.removeEventListener('abort', abort); lines.close()
    rejectPending(failure ?? new Error('Playback closed before recording admission'))
    if (failure || code !== 0 || !final) {
      const error = failure ?? new Error(detail.trim() || `Playback ended without finalization: ${code ?? exitSignal}`)
      rejectReady(error); rejectDone(error)
    } else {
      if (!started) rejectReady(new Error('Playback stopped before starting'))
      else resolveReady(current)
      resolveDone(final)
    }
  })
  function command(kind, extra = {}) {
    if (failure) throw failure
    if (closed || stopping) throw new Error('Playback is stopping or closed')
    if (!current || current.kind === 'stopped') throw new Error('Playback is not ready')
    child.stdin.write(JSON.stringify({ kind, ...extra }) + '\n')
  }
  function stop() {
    if (failure || closed || stopping) return
    stopping = true
    if (!child.stdin.destroyed) child.stdin.end('{"kind":"stop"}\n')
  }
  if (signal?.aborted) abort()
  return { ready, completion, stop,
    replaceLoop(path, nextRange) {
      if (format !== 'wave' || !loop || !frameRange || frameRange.frameCount !== nextRange.frameCount ||
          frameRange.offsetFrames !== nextRange.offsetFrames) return null
      const request = randomUUID()
      return new Promise((resolve, reject) => {
        replacements.set(request, { resolve, reject })
        try { command('replaceLoop', { request, file: path }) }
        catch (error) { replacements.delete(request); reject(error) }
      })
    },
    recordingEpoch({ signal } = {}) {
      if (format === 'wave' || clip) return Promise.reject(new Error('Recording epochs require an arrangement'))
      if (signal?.aborted) return Promise.reject(signal.reason)
      const request = randomUUID()
      return new Promise((resolve, reject) => {
        const clear = () => { epochs.delete(request); signal?.removeEventListener('abort', abort) }
        const abort = () => { clear(); reject(signal.reason) }
        epochs.set(request, { resolve: event => { clear(); resolve(event) }, reject: error => { clear(); reject(error) } })
        signal?.addEventListener('abort', abort, { once: true })
        try { command('recordingEpoch', { request }) }
        catch (error) { clear(); reject(error) }
      })
    },
    pause: () => command('pause'), resume: () => command('resume'), status: () => command('status'),
    seek(seconds) {
      if (clip) throw new Error('Native Clip seeking requires exact nanoseconds')
      if (!Number.isFinite(seconds) || seconds < 0 || !current || seconds > current.duration) throw new Error('Seek must be between zero and the playback duration, inclusive')
      command('seek', { seconds })
    },
    seekNanoseconds(value) {
      if (!clip || typeof value !== 'string' || !/^(0|[1-9][0-9]*)$/.test(value)
          || clipDuration === null || BigInt(value) > BigInt(clipDuration)) throw new Error('Seek must be exact nanoseconds within the admitted native Clip')
      command('seek', { nanoseconds: value })
    },
    // The native owner handles SIGTERM by releasing its held MIDI keys before
    // closing. Completion still owns that cleanup; SIGKILL would leave notes on.
    terminate() { stopping = true; if (!closed) child.kill('SIGTERM') },
  }
}
