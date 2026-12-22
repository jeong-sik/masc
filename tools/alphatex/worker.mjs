import { scoreColors } from './terminal-style.mjs'
import { parentPort } from 'node:worker_threads'
import { exportMidiSource } from './midi-source.mjs'
import { renderScore } from './engine.mjs'
import { scoreMidi } from './score-midi.mjs'
import { writeFileSync } from 'node:fs'
import { exportWave } from './audio.mjs'
import { errorDetail } from './diagnostics.mjs'

parentPort.on('message', job => {
  try {
    let result
    switch (job.kind) {
      case 'render': result = renderScore(job.source, { ...job.options, displayColors: scoreColors }); break
      case 'audio': result = exportWave(job.source, job.path, {
        ...job.options, cancelled: () => Atomics.load(new Int32Array(job.cancel), 0) !== 0,
      }); break
      case 'source': {
        const tracks = job.options?.tracks
        result = scoreMidi(job.source, { tracks, notation: { kind: 'alphatex', source: job.source, ...(tracks === undefined ? {} : { tracks }) } })
        break
      }
      case 'midi': {
        writeFileSync(job.path, exportMidiSource(scoreMidi(job.source, { tracks: job.options?.tracks })), { flag: 'wx', mode: 0o600 })
        result = { kind: 'midi', path: job.path }
        break
      }
      default: throw new Error('unknown score worker request')
    }
    parentPort.postMessage({ id: job.id, ok: true, result })
  } catch (error) {
    parentPort.postMessage({ id: job.id, ok: false, error: errorDetail(error) })
  }
})
