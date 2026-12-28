import test from 'node:test'
import assert from 'node:assert/strict'
import { checkedHarmony, composition, topLine } from '../studio-web/harmony.mjs'
import { continuation, questionFor, topics } from '../studio-web/composition-conversation.mjs'

const range = { firstBar: 1, lastBar: 1, startTick: 120, endTick: 960 }
const nextBar = { bar: 2, startTick: 1920, endTick: 3840 }
const attack = (pitch, tick, duration = 120) => ({ pitch, tick, duration, id: tick + '/' + pitch })
function passage() {
  const track = { id: 'chosen', channel: 0, notes: [attack(72, 0, 700), attack(55, 120), attack(60, 120), attack(64, 600)] }
  const tracks = [track]
  const harmony = checkedHarmony({ tonic: 'C', scale: 'major', chord: 'C' })
  return { song: { id: 'current', ppq: 480 }, draft: { parts: tracks, tracks: [] }, track, tracks, range,
    nextBar, tick: 120, step: 240, picked: new Set(), sections: [
      { ...range, ...harmony, label: '도입' },
      { ...nextBar, ...harmony, label: '후렴' },
    ], instrument: { tuning: [64, 59, 55, 50, 45, 40], capo: 0, frets: 24 } }
}

test('contrasts the next attack with directed intervals, including repeated pitches and empty evidence', () => {
  const evidence = { lastPitch: 64, intervals: [-2, 2, 2, 0] }
  assert.equal(continuation(62, evidence).same, 1)
  assert.equal(continuation(66, evidence).same, 2)
  assert.equal(continuation(64, evidence).same, 1)
  assert.equal(continuation(76, evidence).same, 0)
  assert.equal(continuation(63, evidence).total, 4)
  assert.equal(continuation(63, { ...evidence, intervals: [] }), null)
  assert.equal(continuation(63, null), null)
})

test('adds a playable contrasting scale tone only when every existing candidate repeats a known move', () => {
  const state = passage()
  const original = composition(state)
  assert.ok(original.ideas.length >= 2)
  const evidence = { lastPitch: 64, intervals: original.ideas.map(i => i.pitch - 64) }
  const result = composition(state, 'jazz', evidence)
  assert.deepEqual(result.ideas.slice(0, -1), original.ideas)
  const alternative = result.ideas.at(-1)
  assert.equal(alternative.kind, 'contrast')
  assert.equal(state.instrument.tuning[alternative.string - 1] + alternative.fret, alternative.pitch)
  assert.ok(['chord', 'scale'].includes(alternative.tone.kind))
  assert.equal(continuation(alternative.pitch, evidence).same, 0)
  assert.match(topics.get('contrast').suggest(result, state, evidence), /달라집니다/)
  const some = { lastPitch: 64, intervals: evidence.intervals.slice(1) }
  assert.deepEqual(composition(state, 'jazz', some).ideas, original.ideas)
  const blocked = { ...state, instrument: { tuning: [], capo: 0, frets: 0 } }
  assert.deepEqual(composition(blocked, 'jazz', evidence).styles, [])
  assert.deepEqual(composition(blocked, 'jazz', evidence).ideas, [])
})

test('suggested styles use playable familiar and unused classes without choosing the style for the musician', () => {
  const state = passage()
  const result = composition(state)
  const familiar = result.styles.find(s => !s.fresh)
  const fresh = result.styles.find(s => s.fresh)
  assert.equal(familiar.id, 'rock')
  assert.equal(familiar.tone.pc, 7)
  assert.equal(fresh.id, 'jazz')
  assert.equal(fresh.tone.pc, 2)
  for (const choice of result.styles) {
    assert.ok(composition(state, choice.id).ideas.some(i => i.tone.pc === choice.tone.pc))
  }
  const limited = composition({ ...state, instrument: { tuning: [62], frets: 0, capo: 0 } })
  assert.deepEqual(limited.styles.map(s => s.id), ['jazz'])
})

test('grounds local replies in the selected top line and keeps questions independent of references', () => {
  const state = passage()
  const result = composition(state)
  assert.deepEqual(topLine(state.track, range).map(n => n.pitch), [60, 64])
  const suggest = key => topics.get(key).suggest(result, state)
  assert.match(suggest('rhythm'), /1박.*0.5박/)
  assert.match(suggest('chord'), /C, E, G/)
  assert.match(suggest('section'), /후렴/)
  assert.match(suggest('connect'), /E4/)
  const drafts = new Set()
  for (const key of topics.keys()) {
    const draft = questionFor(key, 'blues', '1마디', 'C major', 'F/A')
    assert.match(draft, /1마디.*C major\nF\/A.*블루스/)
    drafts.add(draft)
  }
  assert.equal(drafts.size, topics.size)
})
