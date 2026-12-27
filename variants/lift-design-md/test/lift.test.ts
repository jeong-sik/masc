// A foundation read off something that was made elsewhere.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { decided } from './decided.ts'
import { drawing, start } from './program.ts'

const PATIENT = { ...drawing, timeout: 300_000 }

test('what cannot be read is refused, and the next one is read', PATIENT, async t => {
  const { hello, ask, told, kept } = await start(t)
  await hello()
  const all = [['tokens', Buffer.from([0xff, 0xfe, 0x41]), 'unreadable'], ['tokens', Buffer.from('{}'), 'unreadable'], ['page', Buffer.from('<p>Only words'), 'bad_question']] as const
  for (const [from, bytes, why] of all) {
    const answer = await ask({ ask: 'lift', from, bytes: await kept.put(bytes), name: 'bread', lang: 'en' })
    assert.ok('no' in answer && answer.no.why === why, JSON.stringify(answer))
  }
  const { foundation = '', sheet } = await told({ ask: 'lift', from: 'tokens', bytes: await kept.put(Buffer.from('{ "ink": { "$type": "color", "$value": "#222222" } }')), name: 'bread', lang: 'en' })
  assert.deepEqual([[...decided(foundation).values.keys()], sheet], [['ink'], undefined])
})
