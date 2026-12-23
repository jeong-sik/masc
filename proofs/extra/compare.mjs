// node compare.mjs <music-rules.js> <answers.jsonl>: the file that the page
// loads must answer every question as the OCaml functions did.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createContext, runInContext } from 'node:vm'

const [rules, answers] = process.argv.slice(2)
// An empty world, as in the audio thread: no process, no require, no window.
const thread = createContext({})
runInContext(readFileSync(rules, 'utf8'), thread, { filename: rules })
const { musicRules } = thread
// Arrays of that world have another prototype, so compare what they hold.
const same = (got, want, line) => assert.equal(JSON.stringify(got), JSON.stringify(want), line)

let played = 0
let refused = 0
let named = 0
for (const line of readFileSync(answers, 'utf8').trimEnd().split('\n')) {
  const { asked, start, answers } = JSON.parse(line)
  const player = musicRules.start(asked, start)
  if (answers === null) {
    assert.equal(player.refused, 'the rules do not take this song', line)
    refused += 1
    continue
  }
  assert.equal(player.refused, undefined, line)
  for (const [frames, pieces, place] of answers) {
    same(player.play(frames), pieces, line)
    same(player.place(), place, line)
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
console.log(`${played} songs played, ${refused} refused, ${named} pieces: the same answers`)
