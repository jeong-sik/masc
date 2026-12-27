import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readChanges, readLines } from '../src/serve/lines.ts'

test('a name that is there already stays under its heading, whatever heading it is written under', () => {
  const changes = readChanges('colour\n  accent = #b3401a\n  text.size = 20px', [{ key: 'text.size', sort: 'scale' }])
  assert.deepEqual(changes.map(c => ('set' in c ? [c.set.key, c.set.sort] : c)), [['accent', 'colour'], ['text.size', 'scale']])
})

test('a name moves under another heading when it is dropped and written there', () => {
  const changes = readChanges('drop text.size\ntype\n  text.size = 20px', [{ key: 'text.size', sort: 'scale' }])
  assert.deepEqual(changes.map(c => ('set' in c ? [c.set.key, c.set.sort] : c)), [{ drop: 'text.size' }, ['text.size', 'type']])
})

test('drop takes a line out, and can be a name of its own', () => {
  assert.deepEqual(readChanges('drop ink.soft\ndrop keep area( glaze ) <= 4%', []), [{ drop: 'ink.soft' }, { drop: 'keep area(glaze)' }])
  assert.deepEqual(readChanges('drop = 8px', [{ key: '= 8px', sort: 'top' }]), [{ drop: '= 8px' }])
  const [change] = readChanges('space\n  drop = 8px', [])
  assert.ok(change && 'set' in change && change.set.key === 'drop')
})

test('a promise that nothing can measure is dropped by all that it says, and no other line goes with it', () => {
  const { lines } = readLines('foundation a\nkeep sizes <= 5\nkeep sizes <= 4 because 넷이면 넉넉하다\nkeep smallest text >= 14px\nkeep contrast(ink, glaze) >= 7')
  assert.equal(new Set(lines.map(l => l.key)).size, lines.length)
  assert.deepEqual(lines.map(({ text }) => readChanges(`drop ${text}`, lines)), lines.map(({ key }) => [{ drop: key }]))
})

test('a line that goes deeper than this program can follow is one wrong line among the others', () => {
  const { lines } = readLines(`foundation a\nspace\n  gap = ${'('.repeat(6000)}1px${')'.repeat(6000)}\n  edge = 2px`)
  assert.deepEqual(lines.map(l => l.wrong === undefined), [false, true])
})
