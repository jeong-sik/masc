import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readSheetEdits } from '../src/edits.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { edit } from '../src/nodes.ts'
import { orderOf } from '../src/order.ts'
import { colourOf, strays } from '../src/stray.ts'
import { detectScripts, type Made, sealPage, STANDALONE_CSP } from '../src/studio.ts'
import { notesOn, tell } from '../src/tell.ts'
import { settle } from '../src/values.ts'

function settledValues(source: string) {
  const read = readFoundation(source)
  assert.ok(read.ok, JSON.stringify(read))
  const order = orderOf(needs(read.value))
  assert.equal(order.kind, 'ordered')
  const values = settle(read.value, order.kind === 'ordered' ? order.names : [])
  assert.ok(values.ok, JSON.stringify(values))
  return values.value
}

function minimalMade(overrides: Partial<Made> = {}): Made {
  return {
    page: '<!doctype html><html><head></head><body></body></html>',
    shown: [{
      seen: {
        frame: { width: 390, height: 844, fixed: false, dark: false },
        whole: { x: 0, y: 0, width: 390, height: 844 },
        facts: {
          width: 390, height: 844, spill: 0, page: '#ffffff', lines: [], meetings: [], meant: {}, blocks: [], families: [],
          boxes: [], rows: [], runs: [], gaps: [], controls: [], figures: [], pictures: [], sideways: [], floating: [], moves: [], spilling: [],
        },
        lines: [], nodes: [], tally: { total: 1, bins: [] }, palette: [],
        counts: {
          sizes: [], weights: [], faces: [], hues: [], radius: 0, shadows: 0, smallest: null,
          line: null, lead: null, edges: [], boxes: 0, nest: 0, motion: 0, screens: 1, body: 0, title: 0,
        },
        measured: [], unmeasured: [],
      },
      picture: Buffer.alloc(0), glance: Buffer.alloc(0),
    }],
    bounds: [], fonts: [], unfetched: [], lacking: [], stray: [],
    parts: { used: [], unknown: [], circular: [] },
    missing: [], unnamed: [], refused: [], scripts: false,
    ...overrides,
  }
}

test('readSheetEdits and nodes.place reject malformed edits instead of duplicating the page', () => {
  const fail = (why: string): never => { throw new Error(why) }
  assert.throws(() => readSheetEdits({}, 'edits', fail), /has to be a list/)
  assert.throws(() => readSheetEdits([{ put: '<p>x</p>', where: 'end', of: 'e1' }], 'edits', fail), /edits\[0\]\.where has to be/)
  assert.throws(() => readSheetEdits([{ put: '<p>x</p>', of: 'e1' }], 'edits', fail), /has no "where"/)
  assert.throws(() => readSheetEdits([{ put: '<p>x</p>', where: 'last', of: 'e1', extra: 1 }], 'edits', fail), /does not know/)
  assert.deepEqual(readSheetEdits([{ put: '<p>x</p>', where: 'last', of: 'e1' }], 'edits', fail), [{ put: '<p>x</p>', where: 'last', of: 'e1' }])

  // Even when called directly without readSheetEdits, unknown `where` is refused and never duplicates the sheet.
  const sheet = '<main><p>하루</p></main>'
  const bad = edit(sheet, [], [{ put: '<p>x</p>', where: 'end' as never, of: 'e1' }])
  assert.ok(!bad.ok)
  assert.match(bad.why, /is not a place/)
})

test('stray preserves alpha, leaves em unknown, and requires both fluid ends to match', () => {
  assert.equal(colourOf('rgba(0, 0, 0, 0.08)')?.a, 0.08)
  assert.equal(colourOf('rgb(0 0 0 / 8%)')?.a, 0.08)
  assert.equal(colourOf('rgb(0, 0, 0)')?.a, 1)

  const values = settledValues(`foundation a
colour
  ink   = #000000
  veil  = alpha(ink, 0.08)
scale
  body  = 16px..28px
  fixed = 24px
  small = 16px`)

  const opaqueOnly = settledValues('foundation b\ncolour\n  ink = #000000\nscale\n  body = 16px..28px\n  fixed = 24px')
  const [shadowOpaque, shadowVeil, emVal, fluidVsFixed, exactFixed, subPx] = strays([
    { sort: 'colour', value: 'rgba(0, 0, 0, 0.08)', property: 'box-shadow', at: '.card', times: 1 },
    { sort: 'colour', value: 'rgba(0, 0, 0, 0.08)', property: 'box-shadow', at: '.card', times: 1 },
    { sort: 'size', value: '1.5em', property: 'font-size', at: 'h1', times: 1 },
    { sort: 'size', value: '16px', property: 'font-size', at: 'p', times: 1 },
    { sort: 'size', value: '24px', property: 'font-size', at: 'h2', times: 1 },
    { sort: 'size', value: '24.5px', property: 'font-size', at: 'h3', times: 1 },
  ], opaqueOnly)

  // Different alpha never matches opaque ink.
  assert.equal(shadowOpaque!.nearest, undefined)
  // With a matching translucent token in the foundation, alpha matches accurately.
  const [matchedVeil] = strays([shadowVeil!], values)
  assert.equal(matchedVeil!.nearest?.name, 'veil')
  assert.equal(matchedVeil!.nearest?.off, 0)
  // `em` is unknown rather than multiplied by 16px.
  assert.equal(emVal!.nearest, undefined)
  // `16px` against fluid `16px..28px` alone is off by 12px (not 0), because both ends must match.
  const fluidOnly = settledValues('foundation c\nscale\n  body = 16px..28px')
  const [fluidMatch] = strays([{ sort: 'size', value: '16px', property: 'font-size', at: 'p', times: 1 }], fluidOnly)
  assert.equal(fluidMatch!.nearest?.name, 'body')
  assert.equal(fluidMatch!.nearest?.off, 12)
  assert.equal(fluidVsFixed!.nearest?.name, 'fixed')
  assert.equal(fluidVsFixed!.nearest?.off, 8)
  // Exact fixed size matches with off === 0; sub-pixel difference (0.5px) is not "the same".
  assert.equal(exactFixed!.nearest?.name, 'fixed')
  assert.equal(exactFixed!.nearest?.off, 0)
  assert.equal(subPx!.nearest?.name, 'fixed')
  assert.equal(subPx!.nearest?.off, 0.5)

  const notes = notesOn(minimalMade({ stray: [exactFixed!, subPx!, fluidVsFixed!] })).join('\n')
  assert.match(notes, /24px.*; var\(--fixed\) is the same/)
  assert.match(notes, /24\.5px.*; nearest is var\(--fixed\)/)
  assert.doesNotMatch(notes, /24\.5px.*is the same/)
})

test('sealPage injects strict CSP first in head, strips refresh metas, and detectScripts/tell warn on scripts', () => {
  const dirty = '<!doctype html>\n<html lang="ko"><head><meta charset="utf-8"><meta http-equiv="Refresh" content="0;url=https://evil.test"></head><body><noscript><meta http-equiv="refresh" content="0;url=https://evil.test"></noscript><iframe srcdoc="<meta http-equiv=refresh content=\'0;url=https://evil.test\'><p>ok</p>"></iframe><script>window.ran=1</script><button onclick="x()">go</button></body></html>'
  const sealed = sealPage(dirty)
  assert.ok(sealed.includes(`<head><meta http-equiv="Content-Security-Policy" content="${STANDALONE_CSP}">`))
  assert.doesNotMatch(sealed, /http-equiv\s*=\s*["']?refresh/i)
  // Idempotent when called on an already-sealed page.
  assert.equal(sealPage(sealed), sealed)

  assert.equal(detectScripts('<p>plain</p>'), false)
  assert.equal(detectScripts('<p>a</p><script>x()</script>'), true)
  assert.equal(detectScripts('<button onclick="x()">go</button>'), true)

  const report = tell(minimalMade({
    scripts: true,
    shown: [{
      ...minimalMade().shown[0]!,
      seen: {
        ...minimalMade().shown[0]!.seen,
        unmeasured: [{ check: 'covered', lines: 2, why: '2 could not be re-set on canvas' }],
      },
    }],
  }))
  assert.match(report, /scripts and event handlers in the sheet do not run/)
  assert.match(report, /not measured[\s\S]*covered: 2 lines were not measured/)
})
