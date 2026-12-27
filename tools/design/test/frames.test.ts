// The sizes that a sheet is drawn at, as a person writes them.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { apart, isPhone, MEDIA, nameOf, PHONE, readFrame, together } from '../src/frames.ts'

const named = (text: string) => { const frame = readFrame(text); return frame && nameOf(frame) }

test('a frame is read as somebody writes it', () => {
  for (const name of ['390', '1440 dark', '1080x1350', '794x1123 dark']) assert.equal(named(` ${name} `), name)
  for (const [preset, expected] of [
    ['slide', '1920x1080'],
    ['og', '1200x630'],
    ['poster', '1080x1350'],
    ['card', '1080x1080'],
    ['a4', '794x1123'],
    ['email', '600'],
  ] as const) {
    assert.equal(MEDIA.get(preset), expected)
    assert.deepEqual([named(preset), named(` ${preset} dark `)], [expected, `${expected} dark`])
  }
  assert.deepEqual(readFrame('a4'), { width: 794, height: 1123, fixed: true, dark: false })
  assert.deepEqual(readFrame('email'), { width: 600, height: 844, fixed: false, dark: false })
  for (const text of ['', '9', '00', '000', '0390', '390x00', '390x', 'x844', '390px', 'dark', '390 night', 'slides', 'slidex2', 'slide2', 'a4x2', 'a42', 'og2', 'emailx2', 'A4']) {
    assert.equal(named(text), undefined, text)
  }
})

test('one of several pages is called before its size', () => {
  for (const name of ['menu 390', 'order-done 1440 dark', 'share 1200x630', 'card 390']) assert.equal(named(` ${name} `), name)
  assert.equal(named('cover slide'), 'cover 1920x1080')
  // A size, an element, no name that a file can have, two pages, and no size.
  for (const text of ['slide 390', 'e12 390', 'Menu 390', 'home menu 390', 'menu', 'menu dark']) assert.equal(named(text), undefined, text)
})

test('some of many pictures are told in the fewest words', () => {
  const all = ['home 390', 'home 1440', 'menu 390', 'menu 1440', 'share 1200x630'].map(name => readFrame(name)!), told = (...names: readonly string[]) => apart(names.map(name => readFrame(name)!), all)
  assert.deepEqual([told(...all.map(nameOf)), told('menu 390', 'menu 1440'), told('home 390', 'menu 390'), told('home 390', 'menu 1440')], [[], ['menu'], ['390'], ['home 390 and menu 1440']])
  assert.equal(together(all), 'home and menu at 390, 1440; share at 1200x630')
})

test('phone frames are non-fixed viewports narrower than the phone threshold', () => {
  assert.equal(PHONE, 700)
  for (const text of ['390', '390 dark', '699', 'email']) assert.equal(isPhone(readFrame(text)!), true, text)
  for (const text of ['700', '1440', '1440 dark', '390x844', 'slide', 'og', 'poster', 'card', 'a4']) assert.equal(isPhone(readFrame(text)!), false, text)
})
