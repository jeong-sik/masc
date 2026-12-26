import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readChanges } from '../src/serve/lines.ts'

test('a name that is there already stays under its heading, whatever heading it is written under', () => {
  const changes = readChanges('colour\n  accent = #b3401a\n  text.size = 20px', [{ key: 'text.size', sort: 'scale' }])
  assert.deepEqual(changes.map(c => ('set' in c ? [c.set.key, c.set.sort] : c)), [['accent', 'colour'], ['text.size', 'scale']])
})

test('drop takes a line out, and can be a name of its own', () => {
  assert.deepEqual(readChanges('drop ink.soft\ndrop keep area( glaze ) <= 4%', []), [{ drop: 'ink.soft' }, { drop: 'keep area(glaze)' }])
  assert.deepEqual(readChanges('drop = 8px', [{ key: '= 8px', sort: 'top' }]), [{ drop: '= 8px' }])
  const [change] = readChanges('space\n  drop = 8px', [])
  assert.ok(change && 'set' in change && change.set.key === 'drop')
})
