import { sourceSecondsAtTick } from '../midi-source-playback.mjs'
import { midiSourcePattern } from '../midi-source.mjs'
import { scorePerformance } from '../score-performance.mjs'
import { beatIn } from './gp-beat-selection.mjs'
import { address, editableBeats } from './gp-notation-beats.mjs'
import { attr, field, gpPlace } from './gp-tree.mjs'

// The GP renderer expects milliseconds. The MIDI generator overwrites
// timers while walking each staff, so use a separate score and the first
// actual visit to a beat on the shared playback timeline.
function times(score, engine, entries) {
  const c = engine.model.JsonConverter, settings = new engine.Settings()
  const copy = c.jsObjectToScore(c.scoreToJsObject(score), settings)
  const ticks = []
  const { midi } = scorePerformance(engine, { score: copy, settings }, {
    onTickLookup(lookup, shift) {
      for (const { pos } of entries) {
        const beat = beatIn(copy, pos)
        ticks.push(lookup.getRelativeBeatPlaybackRange(beat)
          ? Math.max(0, Math.round(lookup.getBeatStart(beat) + shift)) : null)
      }
    },
  })
  const played = midiSourcePattern(midi)
  return ticks.map(tick => tick === null ? null : Math.round(sourceSecondsAtTick(played, tick) * 1000))
}

export function firstTime(score, engine, pos) {
  const [value] = times(score, engine, [{ pos }])
  if (!Number.isSafeInteger(value)) throw new Error('연주 순서에서 시간을 표시할 박을 찾지 못했습니다.')
  return value
}

function timers(tree, score) {
  const list = []
  for (const track of score.tracks) for (const staff of track.staves) for (const bar of staff.bars)
    for (const voice of bar.voices) for (const beat of voice.beats) if (beat.showTimer) {
      const pos = address(beat)
      const id = attr(gpPlace(tree, score, pos).pulse, 'id')
      const key = [id, tree.order[pos.track], pos.staff, pos.bar, pos.voice, pos.beat].join('/')
      list.push({ pos, beat, id, key })
    }
  return list
}

const playback = ['timeSignatureNumerator', 'timeSignatureDenominator', 'isAnacrusis',
  'repeatCount', 'isRepeatStart', 'alternateEndings', 'tripletFeel']
function initialOffset(score) {
  let start = 0
  for (const track of score.tracks) for (const staff of track.staves)
    for (const voice of staff.bars[0].voices) if (!voice.isEmpty && voice.beats.length)
      start = Math.min(start, voice.beats[0].playbackStart)
  return start
}
function sameTiming(a, b) {
  if (a.tempo !== b.tempo || a.masterBars.length !== b.masterBars.length || initialOffset(a) !== initialOffset(b))
    return false
  return a.masterBars.every((bar, i) => {
    const other = b.masterBars[i], steps = other.tempoAutomations
    return playback.every(key => bar[key] === other[key]) && bar.calculateDuration() === other.calculateDuration()
      && bar.directions?.size === other.directions?.size && Array.from(bar.directions ?? []).every(v => other.directions.has(v))
      && bar.tempoAutomations.length === steps.length && bar.tempoAutomations.every((p, j) =>
        p.ratioPosition === steps[j].ratioPosition && p.value === steps[j].value && p.isLinear === steps[j].isLinear)
  })
}

// Keep an imported manual time if it differs from the old playback.
// Never generate a performance for a plain layout, text or mix edit.
export function refreshTimers(tree, score, engine, previous) {
  if (!tree.doc.getElementsByTagName('Timer').length || !previous.tree.doc.getElementsByTagName('Timer').length)
    return false
  const prior = timers(previous.tree, previous.score)
  const byId = new Map(prior.map(entry => [entry.id, entry]))
  const byPosition = new Map(prior.map(entry => [entry.key, entry]))
  const origin = entry => byPosition.get(entry.key) ?? byId.get(entry.id)
  const current = timers(tree, score).filter(entry => origin(entry)?.beat.timer === entry.beat.timer)
  if (!current.length) return false
  const before = current.map(origin)
  if (sameTiming(previous.score, score) && current.every(({ pos, beat }, i) => {
    const source = before[i]
    return source.pos.bar === pos.bar && source.beat.playbackStart === beat.playbackStart
      && source.beat.playbackDuration === beat.playbackDuration
  })) return false
  const original = times(previous.score, engine, before)
  const automatic = current.filter(({ beat }, i) => original[i] !== null && original[i] === beat.timer)
  if (!automatic.length) return false
  const recalculated = times(score, engine, automatic)
  const edits = automatic.flatMap(({ beat, pos }, i) => {
    const value = recalculated[i]
    return value === null || value === beat.timer ? [] : [{ pos, value }]
  })
  if (!edits.length) return false
  const rows = editableBeats(tree, score, edits.map(edit => edit.pos))
  rows.forEach((row, i) => field(row, 'Timer', edits[i].value))
  return true
}
