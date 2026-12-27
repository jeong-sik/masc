// data/eyes.json holds what the checks find of damage that was planted into
// right pages. A run of scripts/planted.ts writes it, which takes a browser and
// ten minutes, so this tells when a check or a kind of damage is newer than it.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import eyes from '../data/eyes.json' with { type: 'json' }
import { PLANTS } from '../scripts/plants.ts'
import { CHECKS } from '../src/eyes/checks.ts'

const { kinds } = eyes.counted

test('the damage that was counted is what is planted now, and every check had some to find', () => {
  assert.deepEqual(kinds.map(({ kind, by }) => ({ kind, by })), PLANTS.map(({ kind, checks }) => ({ kind, by: checks })))
  const tried = new Set<string>(PLANTS.flatMap(({ checks }) => checks))
  assert.deepEqual(CHECKS.map(({ check }) => check).filter(check => !tried.has(check)), [])
})

test('a drawing says that nothing looks for the damage that is missed too often, or told of where there is none, and for no other', () => {
  const OF = 11, FOUND = 9, WRONG = 1
  const missed = new Set(kinds.filter(k => !k.by.length || !k.planted || k.caught * OF < k.planted * FOUND || k.false > WRONG).map(k => k.kind))
  assert.deepEqual(kinds.flatMap(k => ('unseen' in k ? [k.unseen] : [])), PLANTS.filter(({ kind }) => missed.has(kind)).map(({ unseen }) => unseen))
})
