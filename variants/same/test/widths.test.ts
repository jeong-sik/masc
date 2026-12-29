// A page at several widths.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { drawing, start } from './program.ts'

// A browser remembers how tall such a part was when it was last drawn, and takes that for its height where it leaves it out.
const REMEMBERED = `<!doctype html><style>
  body { margin: 0; font: 20px/30px sans-serif }
  header { height: 3000px }
  section { content-visibility: auto; contain-intrinsic-size: auto 300px }
  @media (min-width: 700px) { section { columns: 3 } }
</style><header>Bread</header><section>${'<p>Rye, wheat and barley, baked at night and sold in the morning.</p>'.repeat(20)}</section><footer>Open from seven</footer>`

test('what a page is like at one width does not hang on the widths that were drawn before', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  const page = await draft(REMEMBERED), at = async (...frames: string[]) => (await told({ ask: 'draw', draft: page, frames, brief: '' })).frames
  const [, after] = await at('390', '1440'), [alone] = await at('1440')
  assert.deepEqual(after, alone)
})
