import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readSheetEdits } from '../src/edits.ts'
import { edit } from '../src/nodes.ts'
import { detectScripts, sealPage, STANDALONE_CSP } from '../src/studio.ts'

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

test('sealPage injects strict CSP first in head, strips refresh metas, and detectScripts finds what would run', () => {
  const dirty = '<!doctype html>\n<html lang="ko"><head><meta charset="utf-8"><meta http-equiv="Refresh" content="0;url=https://evil.test"></head><body><noscript><meta http-equiv="refresh" content="0;url=https://evil.test"></noscript><iframe srcdoc="<meta http-equiv=refresh content=\'0;url=https://evil.test\'><p>ok</p>"></iframe><script>window.ran=1</script><button onclick="x()">go</button></body></html>'
  const sealed = sealPage(dirty)
  assert.ok(sealed.includes(`<head><meta http-equiv="Content-Security-Policy" content="${STANDALONE_CSP}">`))
  assert.doesNotMatch(sealed, /http-equiv\s*=\s*["']?refresh/i)
  // Idempotent when called on an already-sealed page.
  assert.equal(sealPage(sealed), sealed)

  assert.equal(detectScripts('<p>plain</p>'), false)
  assert.equal(detectScripts('<p>a</p><script>x()</script>'), true)
  assert.equal(detectScripts('<button onclick="x()">go</button>'), true)
})
