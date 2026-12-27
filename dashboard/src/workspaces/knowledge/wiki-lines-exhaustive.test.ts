import { deepStrictEqual, strictEqual } from 'node:assert'
import { diffLines } from 'diff'
import { it } from 'vitest'
import { computeMarkdownLineDiff } from './wiki-diff'

it('compares every pair of short Wiki texts against the prior jsdiff alignment', () => {
  const alphabet = ['가\n', '나\r\n', '\n']
  let layer = ['']
  const texts = new Set(layer)
  for (let width = 1; width <= 4; width++) {
    layer = layer.flatMap(prefix => alphabet.map(s => prefix + s))
    for (const text of layer) {
      texts.add(text)
      texts.add(text.replace(/\r?\n$/, ''))
    }
  }
  for (const item of ['\r', '\r\n', '가\r\n', '가\r\r\n', ' ', ' \n', '👩‍💻', '👩‍💻\n', '\u0000\n']) texts.add(item)
  let count = 0
  for (const oldText of texts) {
    for (const newText of texts) {
      const got = computeMarkdownLineDiff(oldText, newText)
      const target = diffLines(oldText, newText).map(part => ({
        kind: part.added ? 'added' : part.removed ? 'removed' : 'equal', text: part.value,
      }))
      deepStrictEqual(got, target)
      strictEqual(got.filter(c => c.kind !== 'removed').map(c => c.text).join(''), newText)
      strictEqual(got.filter(c => c.kind !== 'added').map(c => c.text).join(''), oldText)
      count++
    }
  }
  console.log('WIKI_EQUIVALENCE ' + JSON.stringify({ texts: texts.size, pairs: count }))
}, 60_000)
