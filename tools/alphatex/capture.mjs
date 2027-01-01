import { spawn } from 'node:child_process'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'
import { isDeepStrictEqual } from 'node:util'
import { recordingReceipt } from './capture-receipt.mjs'

export const nativePath = fileURLToPath(new URL('./music-native', import.meta.url))

export async function devices({ executable = nativePath, signal, audioOnly = false } = {}) {
  const aborted = () => new DOMException('Device discovery cancelled', 'AbortError')
  if (signal?.aborted) throw aborted()
  const child = spawn(executable, [audioOnly ? 'audio-devices' : 'devices'], { stdio: ['ignore', 'pipe', 'pipe'] })
  let output = '', detail = '', failure = null, cancelled = false
  child.stdout.setEncoding('utf8').on('data', text => { output += text })
  child.stderr.setEncoding('utf8').on('data', text => { detail += text })
  const cancel = () => { cancelled = true; child.kill('SIGTERM') }
  signal?.addEventListener('abort', cancel, { once: true })
  try {
    // close follows stdout/stderr closure, including spawn failures. Cancellation
    // owns the process until that boundary so the terminal can safely be restored.
    await new Promise((resolve, reject) => {
      child.once('error', error => { failure = error })
      child.once('close', (code, exitSignal) => {
        if (cancelled) reject(aborted())
        else if (failure) reject(failure)
        else if (code !== 0) reject(new Error(detail || `Device discovery ended: ${code ?? exitSignal}`))
        else resolve()
      })
    })
  } finally { signal?.removeEventListener('abort', cancel) }
  const result = JSON.parse(output)
  if (result.kind !== 'devices' || !Array.isArray(result.audio) || !Array.isArray(result.midi)) throw new Error('Invalid device discovery response')
  for (const device of result.audio) {
    if (typeof device.id !== 'string' || typeof device.name !== 'string'
      || !Number.isSafeInteger(device.inputs) || !Number.isSafeInteger(device.outputs)) throw new Error('Invalid audio device')
  }
  for (const source of result.midi) {
    if (typeof source.id !== 'string' || typeof source.name !== 'string') throw new Error('Invalid MIDI input')
  }
  return result
}

const positive = value => Number.isFinite(value) && value > 0
const positiveInteger = value => Number.isSafeInteger(value) && value > 0

// Use each stream's own rate. A PCM period and a buffer capacity have no
// measured end-to-end delay to add up. Older Linux helpers labelled both as
// device reports, so only an explicit CoreAudio source can claim that reading.
export function monitorTiming({ sampleRate, latency, buffers }) {
  if (buffers === undefined && latency?.kind === 'device-reported' && latency.source === 'coreaudio'
      && [latency.inputSeconds, latency.outputSeconds].every(value => Number.isFinite(value) && value >= 0)) {
    const presentationMs = 1000 * (latency.inputSeconds + latency.outputSeconds)
    if (Number.isFinite(presentationMs)) return { presentationMs }
  }
  if (latency === undefined && buffers?.kind === 'alsa' && positive(sampleRate) && positive(buffers.outputSampleRate)
      && positiveInteger(buffers.inputPeriodFrames) && positiveInteger(buffers.outputBufferFrames)) {
    const inputPeriodMs = 1000 * buffers.inputPeriodFrames / sampleRate
    const outputBufferMs = 1000 * buffers.outputBufferFrames / buffers.outputSampleRate
    if (positive(inputPeriodMs) && positive(outputBufferMs)) return { inputPeriodMs, outputBufferMs }
  }
  throw new Error('Invalid selected input monitoring timing')
}

// The returned completion owns the child through file finalization. Callers must
// await it even when closing the view; stop is idempotent and does not kill WAV writes.
export function record(options) { return inputSession({ ...options, command: 'record' }) }
export function monitorInput(options) { return inputSession({ ...options, command: 'monitor' }) }

function inputSession({ command, input, midi = 'all', directory, monitorOutput, onEvent = () => {}, executable = nativePath }) {
  if (typeof input !== 'string' || !input) throw new Error('Choose an audio input UID')
  if (command === 'record' && (typeof directory !== 'string' || !directory)) throw new Error('Choose a recording directory')
  if ((command === 'monitor' || monitorOutput != null) && (typeof monitorOutput !== 'string' || !monitorOutput)) throw new Error('Choose a monitoring output UID')
  const args = [command, '--input', input]
  if (command === 'record') args.push('--midi', midi, '--directory', directory)
  if (monitorOutput != null) args.push('--monitor-output', monitorOutput)
  const child = spawn(executable, args,
    { stdio: ['pipe', 'pipe', 'pipe'] })
  let failure = null, stopped = false, detail = '', final = null, active = null
  let recording = null
  function checkMonitor(session) {
    if (monitorOutput != null && !active) throw new Error('Missing selected input monitoring acknowledgement')
    if (command !== 'record') return
    if (!active) {
      if (session.monitoring?.state !== 'off') throw new Error('Unconfirmed monitor state on an unmonitored recording')
      return
    }
    if (!isDeepStrictEqual(session.monitoring, active) || session.input?.id !== input
      || session.sampleRate !== active.sampleRate || session.channels !== active.channels) {
      throw new Error('Recording disagrees with the selected monitor')
    }
  }
  const stop = () => {
    if (stopped) return
    stopped = true
    if (!child.stdin.destroyed) child.stdin.end('stop\n')
  }
  const fail = error => { failure ??= error; stop() }
  child.stdin.on('error', error => {
    // A child can finish and close stdin before its close event arrives.
    if (error.code !== 'EPIPE') fail(error)
  })
  child.stderr.setEncoding('utf8').on('data', text => { detail += text })
  const lines = createInterface({ input: child.stdout, crlfDelay: Infinity })
  lines.on('line', line => {
    try {
      const event = JSON.parse(line)
      if (!['recording', 'monitoring', 'audio', 'midi', 'stopped', 'error'].includes(event.kind)) throw new Error('Unknown capture event')
      if (event.kind === 'error') { failure ??= new Error(event.message); onEvent(event); return }
      if (failure) return
      if (final) throw new Error('Capture event after the session stopped')
      if (event.kind === 'recording') {
        if (command !== 'record' || recording) throw new Error('Unexpected recording acknowledgement')
        recording = recordingReceipt(event, { directory, input, midi })
      }
      if (event.kind === 'audio' || event.kind === 'midi') {
        if (!recording) throw new Error('Input arrived without a recording acknowledgement')
        recording.observe(event)
      }
      if (event.kind === 'monitoring') {
        if (command === 'record' && !recording) throw new Error('Monitoring started before the recording acknowledgement')
        const info = event.monitoring
        if (active || !monitorOutput || info?.state !== 'active' || info.input?.id !== input || info.output?.id !== monitorOutput
          || !positive(info.sampleRate) || !positiveInteger(info.channels)) throw new Error('Invalid selected input monitoring acknowledgement')
        monitorTiming(info)
        active = structuredClone(info)
      }
      if (event.kind === 'stopped') {
        if (!event.session) throw new Error('Missing input session result')
        if (event.session.state === (command === 'record' ? 'recorded' : 'monitored')) {
          checkMonitor(event.session)
          if (command === 'record') {
            if (!recording) throw new Error('Missing recording acknowledgement')
            recording.stopped(event)
          }
          if (event.session.failure != null) throw new Error('Input session reported both success and failure')
        }
        final = structuredClone(event.session)
      }
      onEvent(event)
    } catch (error) { fail(error) }
  })
  const completion = new Promise((resolve, reject) => {
    child.once('error', error => { failure ??= error })
    child.once('close', async (code, signal) => {
      lines.close()
      try {
        if (failure) throw failure
        if (code !== 0 || !final || final.state !== (command === 'record' ? 'recorded' : 'monitored')) throw new Error(final?.failure || detail || `Input session ended: ${code ?? signal}`)
        if (command === 'monitor') { resolve(final); return }
        resolve(await recording.saved(final))
      } catch (error) { reject(error) }
    })
  })
  return { stop, completion }
}
