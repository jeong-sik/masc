// node compare.mjs <answers.jsonl>: the module that the page loads must answer
// every question as the OCaml functions did.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { musicRules } from './music-rules.mjs'

let played = 0
let refused = 0
let named = 0
for (const line of readFileSync(process.argv[2], 'utf8').trimEnd().split('\n')) {
  const { asked, start, answers } = JSON.parse(line)
  const player = musicRules.start(asked, start)
  if (answers === null) {
    assert.equal(player.refused, 'the rules do not take this song', line)
    refused += 1
    continue
  }
  assert.equal(player.refused, undefined, line)
  for (const [frames, pieces, place] of answers) {
    assert.deepEqual(player.play(frames), pieces, line)
    assert.deepEqual(player.place(), place, line)
    named += pieces.length
  }
  played += 1
}
// A comparison of nothing passes as well, so say what was compared.
assert.ok(played > 1000 && refused > 100 && named > 1000, `${played} played, ${refused} refused, ${named} pieces`)

const quiet = { time: [], end: 0 }
for (const [asked, start, reason] of [
  [{ song: { time: [0.5], end: 9 }, countIn: quiet, repeats: false, speed: 100 }, 0, 'song.time'],
  [{ song: { time: [-1], end: 9 }, countIn: quiet, repeats: false, speed: 100 }, 0, 'song.time'],
  [{ song: { time: [0], end: 2 ** 30 + 1 }, countIn: quiet, repeats: false, speed: 100 }, 0, 'song.end'],
  [{ song: { time: [0], end: 9 }, countIn: quiet, repeats: false, speed: 100 }, NaN, 'start'],
]) {
  assert.equal(musicRules.start(asked, start).refused, `${reason} is not a whole number in range`)
}

// A mistake of the page is a JavaScript error, and the song goes on after it.
const song = musicRules.start(
  { song: { time: [0, 5], end: 9 }, countIn: quiet, repeats: false, speed: 100 },
  0,
)
const outOfRange = { name: 'RangeError', message: 'frames is not a whole number in range' }
for (const frames of [NaN, -1, 0.5, 2 ** 20 + 1, 2 ** 32]) {
  assert.throws(() => song.play(frames), outOfRange, `${frames} frames`)
}
assert.throws(() => musicRules.start({ repeats: false, speed: 100 }, 0), TypeError)
assert.equal(musicRules.start({}, 0).refused, 'speed is not a whole number in range')
assert.deepEqual(song.play(6), [[0, 1, 0, 1], [5, 1, 1, 2]])
console.log(`${played} songs played, ${refused} refused, ${named} pieces: the same answers`)
