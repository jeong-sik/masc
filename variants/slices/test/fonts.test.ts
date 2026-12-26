import assert from 'node:assert/strict'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { families } from '../src/faces.ts'
import { styleOf } from '../src/fetch.ts'
import { openFonts, styleFor, weightFor } from '../src/fonts.ts'
import { lettersOf } from '../src/letters.ts'
import { levelled } from '../src/level.ts'

test('a weight that a family lacks becomes the one that a browser takes', () => {
  // The order of CSS Fonts 4, 5.2: 400 and 500 first try each other.
  assert.deepEqual([300, 400, 500, 600, 900].map(w => weightFor([300, 400, 700], w)), [300, 400, 400, 700, 700])
  assert.deepEqual([400, 200].map(w => weightFor([500, 700], w)), [500, 500])
  assert.equal(weightFor([100, 900], 450), 100)
})

test('the files of a family are told apart by the names Google Fonts gives them', () => {
  const plain = families.get('dongle')!, varies = families.get('fraunces')!
  assert.deepEqual(styleOf('Dongle-Light.ttf', plain), { weight: '300', italic: false })
  assert.deepEqual(styleOf('Lato-Italic.ttf', plain), { weight: '400', italic: true })
  assert.deepEqual(styleOf('static/Fraunces_72pt-SemiBoldItalic.ttf', varies), { weight: '600', italic: true })
  assert.deepEqual(styleOf('Fraunces-Italic-VariableFont_SOFT,WONK,opsz,wght.ttf', varies), { weight: '100 900', italic: true })
  assert.equal(styleOf('README.txt', plain), undefined)
  // What is asked for is written the same way, so that the two can be held against each other.
  assert.deepEqual(styleFor(varies, { weight: 550, italic: true }), { weight: '100 900', italic: true })
  assert.deepEqual(styleFor(plain, { weight: 600, italic: true }), { weight: '700', italic: false })
})

test('concurrent weights of the same family are both stored with their licence', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'masc-design-fonts-'))
  try {
    const fonts = openFonts(folder), family = families.get('dongle')!
    const regular = { weight: '400', italic: false }, bold = { weight: '700', italic: false }
    const regularBytes = Buffer.from('regular fixture'), boldBytes = Buffer.from('bold fixture')
    const licence = 'fixture licence'
    const results = await Promise.allSettled([
      fonts.add(family, regular, regularBytes, licence),
      fonts.add(family, bold, boldBytes, licence),
    ])
    for (const result of results) {
      if (result.status === 'rejected') throw result.reason
    }
    assert.deepEqual(await fonts.find(family, regular), regularBytes)
    assert.deepEqual(await fonts.find(family, bold), boldBytes)
    assert.equal(await readFile(join(folder, 'Dongle.licence.txt'), 'utf8'), licence)
  } finally {
    await rm(folder, { recursive: true, force: true })
  }
})

test('the letters of a sheet are all it can show, not only what it shows at rest', () => {
  const found = lettersOf(['<style>b::after{content:"\\2192"}</style><p title="쪽지">빵&middot;<b hidden>숨</b></p>'])
  for (const letter of '빵·숨쪽지→ Zz~\u00a0…') assert.ok(found.has(letter), letter)
  assert.ok(!found.has('밥'))
})

test('a levelled face has the usual height, and its middle in the middle of the line', () => {
  const dongle = { hangul: 0.47, capital: 0.415, middle: 0.2 }, { scale, above, below } = levelled(dongle)
  assert.ok(Math.abs(dongle.hangul * scale - 0.86) < 1e-9)
  assert.ok(Math.abs((above - below) / 2 - dongle.middle) < 1e-9)
  // The line is as tall as that of every other face.
  assert.ok(Math.abs((above + below) * scale - 1.2) < 1e-9)
})
