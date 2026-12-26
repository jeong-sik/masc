import assert from 'node:assert/strict'
import { test } from 'node:test'
import { setTimeout as pause } from 'node:timers/promises'
import type { Browser } from '../src/eyes/browser.ts'
import { within } from '../src/serve/limits.ts'
import { Refused } from '../src/serve/refused.ts'

/** A browser that is this test's own process, and whose work ends when it is closed. */
function browser() {
  const { promise: gone, resolve: end } = Promise.withResolvers<void>()
  return { product: 'none', open: () => { throw new Error('nothing is drawn here') }, programs: async () => [process.pid], close: async () => { end() }, gone } satisfies Browser
}
const heavy = (problem: unknown) => problem instanceof Refused && problem.why === 'too_heavy'
const until = ({ gone }: Browser) => gone.then(() => { throw new Error('the browser ended') })

test('a drawing that takes too long, or too much memory, ends with its browser and says which', async () => {
  const slow = browser(), large = browser()
  await assert.rejects(within(slow, () => until(slow), { seconds: 0.2, megabytes: 1e6 }), problem => heavy(problem) && /within 0.2 s/.test(String(problem)))
  await assert.rejects(within(large, () => until(large), { seconds: 60, megabytes: 1 }), problem => heavy(problem) && /MB of memory/.test(String(problem)))
})

test('a drawing within its limits keeps its browser, and a fault of its own stays that', async () => {
  const one = browser()
  let ended = false
  void one.gone.then(() => { ended = true })
  assert.equal(await within(one, async () => 7, { seconds: 0.1, megabytes: 1e6 }), 7)
  await assert.rejects(within(one, async () => { throw new TypeError('ours') }, { seconds: 0.1, megabytes: 1e6 }), TypeError)
  await pause(200)
  assert.equal(ended, false)
})
