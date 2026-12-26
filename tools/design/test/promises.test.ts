import assert from 'node:assert/strict'
import { test } from 'node:test'
import { toNumber } from '../src/share.ts'
import { drawing, start } from './program.ts'

test('a colour that sRGB has no room for is drawn as the engine reads it', drawing, async t => {
  const { told, hello, draft } = await start(t)
  await hello()
  const foundation = await told({ ask: 'read', text: 'foundation a\ncolour\n  sea = oklch(0.6 0.2 200)\nkeep area(sea) >= 90%' })
  const { bounds } = await told({ ask: 'draw', draft: { ...await draft('<style>body{background:var(--sea)}</style><p>글</p>'), foundation, order: ['sea'] }, frames: ['390'], brief: '' })
  const [reading] = bounds.find(b => b.text === 'area(sea) >= 90%')!.readings
  assert.ok(reading && toNumber(reading.value) > 0.9, reading?.say)
})
