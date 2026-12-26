import assert from 'node:assert/strict'
import { test } from 'node:test'
import { foundationCss } from '../src/carry/styles.ts'
import { decided } from './decided.ts'

/** Words that would end whatever they are written into, if they could. */
const HOSTILE = '*/ } body { display: none } </style><script>alert(1)</script> /* "\\'

test('no word of a foundation ends its comment or the page that its styles are written into', () => {
  const { css } = foundationCss(decided(`foundation trap "${HOSTILE.replace('"', '')}"
colour
  ink = #000 because ${HOSTILE}
type
  title.face = "Hahmlet", serif because ${HOSTILE}`), [])
  assert.doesNotMatch(css.replace(/\/\*[^]*?\*\//g, ''), /body|script|\*\//)
  assert.doesNotMatch(css, /<\/(style|script)/)
})
