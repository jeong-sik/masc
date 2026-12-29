// Works that are shared out between hands, each with a tool of its own.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { setImmediate as turn } from 'node:timers/promises'
import { crew } from '../src/crew.ts'

/** Two hands, works that go on until somebody ends them, by name, and what became of the works and the tools. */
function held() {
  const begun: string[] = [], away: string[] = [], ends = new Map<string, PromiseWithResolvers<string>>()
  let taken = 0
  const work = (name: string) => (tool: string) => {
    begun.push(`${name} with ${tool}`)
    const end = Promise.withResolvers<string>()
    ends.set(name, end)
    return end.promise
  }
  return {
    begun, away, work, end: (name: string) => { ends.get(name)!.resolve(name) }, fail: (name: string) => { ends.get(name)!.reject(new Error(name)) },
    ...crew(2, async () => `tool ${++taken}`, async tool => { away.push(tool) }),
  }
}

test('the works go round the hands, and each does its own one after the other with the one tool that it took up', async () => {
  const { begun, away, work, end, put, done } = held(), all = ['a', 'b', 'c', 'd'].map(name => put(work(name)))
  await turn()
  assert.deepEqual(begun, ['a with tool 1', 'b with tool 2'])
  // The other hand is free, and still leaves c to the one that it was given to.
  end('b')
  await turn()
  assert.deepEqual(begun.slice(2), ['d with tool 2'])
  const over = done()
  end('a')
  await turn()
  // One that is given out while another goes on is waited for, too.
  const late = put(work('e'))
  for (const name of ['c', 'd']) { end(name); await turn() }
  assert.deepEqual([begun.slice(3), away], [['c with tool 1', 'e with tool 1'], []])
  end('e')
  assert.deepEqual([await over, away], [['tool 1', 'tool 2'], ['tool 1', 'tool 2']])
  assert.deepEqual(await Promise.all([...all, late]), ['a', 'b', 'c', 'd', 'e'])
})

test('a hand that is given nothing takes up no tool', async () => {
  const { work, end, put, done } = held()
  void put(work('a'))
  await turn()
  end('a')
  assert.deepEqual(await done(), ['tool 1'])
})

test('after one has failed none begins, and that is told when what went on is over and the tools are put away', async () => {
  const { begun, away, work, end, fail, put, done } = held()
  for (const name of ['a', 'b', 'c', 'd']) void put(work(name))
  await turn()
  fail('b')
  let told: unknown
  const waited = done().catch((why: unknown) => { told = why })
  await turn()
  assert.deepEqual([begun, away, told], [['a with tool 1', 'b with tool 2'], [], undefined])
  end('a')
  await waited
  assert.deepEqual([begun.length, away, String(told)], [2, ['tool 1', 'tool 2'], 'Error: b'])
})
