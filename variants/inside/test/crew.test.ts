// Works beside each other, so many at once.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { setImmediate as turn } from 'node:timers/promises'
import { crew } from '../src/crew.ts'

/** Works that go on until somebody ends them, by name, and those that have begun. */
function held() {
  const begun: string[] = [], ends = new Map<string, PromiseWithResolvers<string>>()
  const work = (name: string) => () => {
    begun.push(name)
    const end = Promise.withResolvers<string>()
    ends.set(name, end)
    return end.promise
  }
  return { begun, work, end: (name: string) => { ends.get(name)!.resolve(name) }, fail: (name: string) => { ends.get(name)!.reject(new Error(name)) } }
}

test('no more go on at once than there is room for, and whoever waits first begins first', async () => {
  const { begun, work, end } = held(), { put, done } = crew(2)
  const all = ['a', 'b', 'c', 'd'].map(name => put(work(name)))
  await turn()
  assert.deepEqual(begun, ['a', 'b'])
  end('b')
  await turn()
  assert.deepEqual(begun, ['a', 'b', 'c'])
  // One that is put in by another one is waited for, too.
  const late = put(work('e'))
  for (const name of ['a', 'c']) { end(name); await turn() }
  assert.deepEqual(begun, ['a', 'b', 'c', 'd', 'e'])
  for (const name of ['d', 'e']) end(name)
  await done()
  assert.deepEqual(await Promise.all([...all, late]), ['a', 'b', 'c', 'd', 'e'])
})

test('after one has failed none begins, and what went on is over before that is told', async () => {
  const { begun, work, end, fail } = held(), { put, done } = crew(2)
  for (const name of ['a', 'b', 'c']) void put(work(name))
  await turn()
  fail('b')
  let told: unknown
  const waited = done().catch((why: unknown) => { told = why })
  await turn()
  assert.deepEqual([begun, told], [['a', 'b'], undefined])
  end('a')
  await waited
  assert.deepEqual([begun, String(told)], [['a', 'b'], 'Error: b'])
})
