import { scoreColors } from './terminal-style.mjs'
import { parentPort, workerData } from 'node:worker_threads'
import { writeFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { pitchName } from './studio-tui-layout.mjs'
import { renderScore } from './engine.mjs'
import { readScore } from './score-reader.mjs'
import { scoreSource } from './studio-web/score-formats.mjs'
import { fluidRenderPlan } from './soundfont.mjs'
import { sourceAudioClock, sourceAudioFrames } from './source-audio-clock.mjs'
import { importMidiSource, midiSourcePattern } from './midi-source.mjs'

function scoreBar(job) {
  const source = scoreSource(job.sourceName, Buffer.from(job.source, 'base64'), { gpEncoding: job.gpEncoding })
  if (job.width) return renderScore(source, { width: job.width, tracks: [job.track], bar: job.bar, staff: job.staff, displayColors: scoreColors }).pages[0]
  const { score } = readScore(source)
  const track = score.tracks[job.track]
  const lines = []
  for (const stave of track.staves) {
    const bar = stave.bars[job.bar]
    if (!bar) continue
    for (const voice of bar.voices) {
      const beats = voice.beats
      if (job.staff === 'tab' && stave.tuning.length) {
        for (let string = stave.tuning.length; string > 0; string--) {
          const notes = beats.map(beat => beat.notes.find(note => note.string === string))
          lines.push(`${pitchName(stave.tuning[stave.tuning.length - string]).padStart(3)} │${notes.map(note => (note ? String(note.fret) : '─').padStart(3, '─')).join('─')}│`)
        }
      } else {
        lines.push(...beats.map(beat => `1/${beat.duration}  ${beat.isRest ? 'Rest' : beat.notes.map(note => pitchName(note.realValue)).join(' + ')}`))
      }
    }
  }
  return { lines }
}

try {
  let result
  if (workerData.kind === 'score') result = scoreBar(workerData)
  else {
    const source = importMidiSource(Buffer.from(workerData.data, 'base64'))
    const plan = fluidRenderPlan(source)
    const performance = midiSourcePattern(source)
    const frameRange = sourceAudioFrames(sourceAudioClock(performance, workerData.from, workerData.to - workerData.from), plan.sampleRate)
    const bytes = Buffer.from(JSON.stringify(plan))
    writeFileSync(workerData.path, bytes, { flag: 'wx', mode: 0o600 })
    result = { path: workerData.path, frameRange, sha256: createHash('sha256').update(bytes).digest('hex') }
  }
  parentPort.postMessage({ result })
} catch (error) {
  parentPort.postMessage({ error: error.message })
}
