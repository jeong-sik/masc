// The sizes that a sheet is drawn at, as a person writes them.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { nameOf, readFrame } from '../src/frames.ts'

const named = (text: string) => { const frame = readFrame(text); return frame && nameOf(frame) }

test('a frame is read as somebody writes it', () => {
  for (const name of ['390', '1440 dark', '1080x1350', '794x1123 dark']) assert.equal(named(` ${name} `), name)
  assert.deepEqual([named('slide'), named('slide dark')], ['1920x1080', '1920x1080 dark'])
  for (const text of ['', '9', '00', '000', '0390', '390x00', '390x', 'x844', '390px', 'dark', '390 night', 'slides', 'slidex2']) assert.equal(named(text), undefined, text)
})
