// node compare.mjs <music-rules.js> <answers.jsonl>: the file that the page
// loads must answer every question as the OCaml functions did.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInThisContext } from 'node:vm'

const [rules, answers] = process.argv.slice(2)
runInThisContext(readFileSync(rules, 'utf8'), { filename: rules })

let played = 0
let refused = 0
let named = 0
for (const line of readFileSync(answers, 'utf8').trimEnd().split('\n')) {
  const { asked, start, answers } = JSON.parse(line)
  const player = globalThis.musicRules.start(asked, start)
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

for (const [asked, start, reason] of [
  [{}, 0, null],
  [{ song: { time: [0.5], end: 9 }, countIn: { time: [], end: 0 }, repeats: false, speed: 100 }, 0, 'song.time is not a whole number in range'],
  [{ song: { time: [0], end: 2 ** 30 + 1 }, countIn: { time: [], end: 0 }, repeats: false, speed: 100 }, 0, 'song.end is not a whole number in range'],
  [{ song: { time: [0], end: 9 }, countIn: { time: [], end: 0 }, repeats: false, speed: 100 }, NaN, 'start is not a whole number in range'],
]) {
  if (reason === null) assert.throws(() => globalThis.musicRules.start(asked, start))
  else assert.equal(globalThis.musicRules.start(asked, start).refused, reason)
}
console.log(`${played} songs played, ${refused} refused, ${named} pieces: the same answers`)
