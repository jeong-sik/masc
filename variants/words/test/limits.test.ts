import assert from 'node:assert/strict'
import { test } from 'node:test'
import { setTimeout as pause } from 'node:timers/promises'
import type { Browser } from '../src/eyes/browser.ts'
import type { Why } from '../src/protocol.ts'
import { type Limits, secondsIn, within } from '../src/serve/limits.ts'
import { Refused } from '../src/serve/refused.ts'

const NONE: Limits = { work: 1e6, megabytes: 1e6, seconds: 1e6 }

/** A browser that is this test's own process, and whose work ends when it is closed. */
function browser() {
  const { promise: gone, resolve: end } = Promise.withResolvers<void>(), state = { ended: false }
  void gone.then(() => { state.ended = true })
  return { product: 'none', state, open: () => { throw new Error('nothing is drawn here') }, programs: async () => [process.pid], close: async () => { end() }, gone } satisfies Browser & { state: object }
}
type Fake = ReturnType<typeof browser>
const waiting = ({ gone }: Fake) => gone.then(() => { throw new Error('the browser ended') })
async function busy({ state }: Fake): Promise<never> {
  while (!state.ended) { for (const until = performance.now() + 50; performance.now() < until;); await pause(1) }
  throw new Error('the browser ended')
}
const refused = (why: Why, words: RegExp) => (problem: unknown) => problem instanceof Refused && problem.why === why && words.test(problem.message)

test('a drawing that takes too much of anything ends with its browser and says of what', async () => {
  const [late, large, hard] = [browser(), browser(), browser()]
  // The clock runs out for a good page, too, when the machine is busy. Whoever asked is not to take it for a heavy one.
  await assert.rejects(within(late, () => waiting(late), { ...NONE, seconds: 0.2 }), refused('browser_ended', /not drawn within 0.2 s/))
  await assert.rejects(within(large, () => waiting(large), { ...NONE, megabytes: 1 }), refused('too_heavy', /MB of memory/))
  await assert.rejects(within(hard, () => busy(hard), { ...NONE, work: 0.2 }), refused('too_heavy', /processor's time/))
  // A browser that could not say once what runs for it is asked again.
  const shy = browser()
  let asked = 0
  const programs = () => (asked++ ? shy.programs() : Promise.reject(new Error('not now')))
  await assert.rejects(within({ ...shy, programs }, () => waiting(shy), { ...NONE, megabytes: 1 }), refused('too_heavy', /MB of memory/))
  // Work that asks nothing of the browser, such as cutting fonts, is told in another way.
  const cutting = (over: AbortSignal) => new Promise((_, end) => { over.addEventListener('abort', end) })
  await assert.rejects(within(browser(), cutting, { ...NONE, seconds: 0.2 }), refused('browser_ended', /not drawn within 0.2 s/))
})

test('a timeout keeps its reason even if closing fails and the work returns on abort', async t => {
  const one = browser(), error = t.mock.method(console, 'error', () => undefined)
  const close = async () => {
    await one.close()
    throw new Error('close failed')
  }
  const finish = (over: AbortSignal) => new Promise<string>(resolve => {
    over.addEventListener('abort', () => resolve('too late'))
  })
  await assert.rejects(within({ ...one, close }, finish, { ...NONE, seconds: 0.1 }), refused('browser_ended', /not drawn within/))
  assert.equal(one.state.ended, true)
  assert.equal(error.mock.callCount(), 1)
  assert.match(String(error.mock.calls[0]?.arguments[0]), /close failed/)
})

test('a drawing within its limits keeps its browser, and a fault of its own stays that', async () => {
  const one = browser()
  assert.equal(await within(one, async () => 7, { ...NONE, seconds: 0.1 }), 7)
  await assert.rejects(within(one, async () => { throw new TypeError('ours') }, { ...NONE, seconds: 0.1 }), TypeError)
  await pause(200)
  assert.equal(one.state.ended, false)
})

test('the time of a program is read as macOS and as Linux write it', () => {
  assert.deepEqual(['0:01.23', '125:07.50', '00:01:02', '1-02:03:04'].map(secondsIn), [1.23, 7507.5, 62, 93784])
})
