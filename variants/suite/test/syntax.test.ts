import assert from 'node:assert/strict'
import { test } from 'node:test'
import { declarations, ended } from '../src/syntax.ts'

test('a style is read to its end, however large the picture is that is written into it', () => {
  // As many letters as a photograph of 15 MB has in base64.
  const address = `url("data:image/jpeg;base64,${'A'.repeat(20_000_000)}")`, css = `a { background: ${address}; color: red }`
  assert.deepEqual(declarations(css, 'sheet').map(({ property, value: { from, to } }) => [property, to - from]), [['background', address.length], ['color', 3]])
  assert.equal(ended(css), css)
})
