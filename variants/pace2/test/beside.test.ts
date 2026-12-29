import assert from 'node:assert/strict'
import { test } from 'node:test'
import { apartIn } from '../src/eyes/beside.ts'

const number = (x: number, y: number, digits: 'even' | 'apart' | null = 'apart') => ({ x, y, w: 90, size: 40, digits })

test('a number that digits of one width pull apart is told where it stands alone, and not in a column', () => {
  const alone = number(20, 100), inAnotherPlace = number(20, 600), words = number(20, 154, null)
  assert.deepEqual(apartIn([alone, words, inAnotherPlace]), [alone, inAnotherPlace])
  const overBars = [number(20, 100), number(140, 120), number(260, 180)]
  assert.deepEqual(apartIn(overBars), overBars)
  // Below each other they are compared, at their left side or at their right one.
  assert.deepEqual(apartIn([alone, number(20, 154)]), [])
  assert.deepEqual(apartIn([alone, { ...number(50, 154, 'even'), w: 60 }]), [])
})
