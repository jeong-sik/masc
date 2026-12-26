import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readSheetEdits } from '../src/edits.ts'
import { edit } from '../src/nodes.ts'
import { detectScripts, type Made, sealPage, STANDALONE_CSP } from '../src/studio.ts'
import { tell } from '../src/tell.ts'
import { readFoundation } from '../src/foundation.ts'
import { hold } from '../src/promises.ts'
import { verdictOf } from '../src/verdict.ts'

function minimalMade(overrides: Partial<Made> = {}): Made {
  return {
    page: '<!doctype html><html><head></head><body></body></html>',
    shown: [{
      seen: {
        frame: { width: 390, height: 844, fixed: false, dark: false },
        whole: { x: 0, y: 0, width: 390, height: 844 },
        facts: {
          width: 390, height: 844, spill: 0, heldOpen: [], page: '#ffffff', lines: [], meetings: [], meant: {}, blocks: [], families: [],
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

test('a radius beyond the bound is broken before display rounding', () => {
  const seen = minimalMade().shown[0]!.seen
  for (const comparison of ['<=', '=']) {
    const foundation = readFoundation(`foundation a\nkeep radius ${comparison} 12px`)
    assert.ok(foundation.ok)
    const [bound] = hold(foundation.value.promises, new Map(), [{ ...seen, counts: { ...seen.counts, radius: 12.009 } }])
    assert.ok(bound)
    assert.equal(verdictOf(bound, bound.readings).kind, 'broken')
  }
})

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
