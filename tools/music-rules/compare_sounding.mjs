// node compare_sounding.mjs <answers.jsonl>: fonts, notes and stages. The module
// that the page loads must give the orders that the OCaml functions gave.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { musicRules } from './music-rules.mjs'

const seen = { taken: 0, orders: 0, learned: 0, moved: 0, begun: 0, letGo: 0, cutOff: 0, ended: 0 }
const kinds = [null, 'learned', 'moved', 'begun', 'letGo', 'cutOff', 'ended']
const refusals = new Map()
let refusedWhole = 0

/** Counts the orders, each its kind, its length and so many numbers. */
function count(words) {
  for (let at = 0; at < words.length; at += 2 + words[at + 1]) {
    seen[kinds[words[at]]] += 1
    seen.orders += 1
  }
}

for (const line of readFileSync(process.argv[2], 'utf8').trimEnd().split('\n')) {
  const asked = JSON.parse(line)
  const font = musicRules.read(Uint8Array.from(Buffer.from(asked.font, 'hex')))
  assert.equal(font.refused, asked.refused, asked.font)
  if (asked.refused !== undefined) {
    refusals.set(asked.refused, (refusals.get(asked.refused) ?? 0) + 1)
    if (asked.whole) refusedWhole += 1
    continue
  }
  seen.taken += 1
  assert.deepEqual([font.soundAt, font.soundSize], [asked.soundAt, asked.soundSize])
  const player = font.player(asked.rate)
  for (const step of asked.steps) {
    const [what, ...rest] = step
    const orders = rest.pop()
    let given
    if (what === 'hear') given = player.hear(...rest[0])
    else if (what === 'takeUp') {
      const moment = player.moment()
      for (const message of rest[0]) moment.hear(...message)
      given = moment.takeUp(rest[1])
    } else given = player[what](...rest)
    assert.deepEqual(given, orders, `${JSON.stringify(step)} of ${asked.font}`)
    count(orders)
  }
}
// A comparison of nothing passes as well, so say what was compared.
for (const [what, times] of Object.entries(seen)) assert.ok(times > 100, `${what}: ${times}`)
assert.ok(refusals.get('cut short') > 50 && refusals.get('compressed') > 0, 'refused fonts')
assert.ok(refusedWhole < 20, `${refusedWhole} whole fonts refused`)

// A mistake of the page is a JavaScript error, and the notes go on after it.
const line = readFileSync(process.argv[2], 'utf8').split('\n').find((l) => l.includes('"soundAt"'))
const read = musicRules.read(Uint8Array.from(Buffer.from(JSON.parse(line).font, 'hex')))
const player = read.player(44100)
const notANumber = (name) => ({ name: 'RangeError', message: `${name} is not a whole number in range` })
assert.throws(() => player.pass(NaN), notANumber('frames'))
assert.throws(() => player.pass(2 ** 20 + 1), notANumber('frames'))
assert.throws(() => player.hear(0, 0x90, 128, 1), notANumber('first'))
assert.throws(() => player.hear(0, 0x90, 60, -1), notANumber('second'))
assert.throws(() => player.moment().hear(0, 256, 0, 0), notANumber('status'))
assert.throws(() => player.prepare(129, 0), notANumber('bank'))
assert.deepEqual(player.pass(64), [])
for (const rate of [0, 0.5, NaN, 2 ** 18]) {
  assert.equal(read.player(rate).refused, 'rate is not a whole number in range')
}

const empty = musicRules.read(new Uint8Array(0))
assert.equal(empty.refused, 'not a SoundFont file')
console.log(JSON.stringify(seen), JSON.stringify(Object.fromEntries(refusals)), 'the same answers')
