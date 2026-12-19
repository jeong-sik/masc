// The table's screen page, without a browser: how a die tumbles and lands,
// which dice a line rolled, where the deck stands, that the page counts
// columns the way the package does, and what it takes from themes.json.
// Run: node --test addons/tests/trpg_table_screen.test.mjs
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import test from 'node:test'
import {
  CELL_HEIGHT, MARGIN_Y, PICTURE_SCALE, arrived, campaignOf, campaignPage, cells, coloured, cssOf, deck, face, framesPath,
  inkOf, live, pause, picturesPath, play, rebased, rolled, rolls, screenSize, seek, step, themeOf, tick, wideBy, withSpeed,
} from '../trpg-table/screen/play.mjs'

const PACKAGE = fileURLToPath(new URL('../trpg-table/', import.meta.url))
// The package imports the add-ons' shared modules (records.py) from the folder above it.
const ADDONS = fileURLToPath(new URL('../', import.meta.url))
/** The themes as the worker serves them. @type {import('../trpg-table/screen/play.mjs').Themes} */
const THEMES = JSON.parse(readFileSync(new URL('../trpg-table/screen/themes.json', import.meta.url), 'utf-8'))

/** What the package's own Python answers to [code]. `-B` keeps it from writing into the package. */
function python(/** @type {string} */ code) {
  return JSON.parse(execFileSync('python3', ['-B', '-c', code],
    { cwd: PACKAGE, encoding: 'utf-8', env: { ...process.env, PYTHONPATH: ADDONS } }))
}

/** @returns {import('../trpg-table/screen/play.mjs').Die} */
function die(/** @type {Partial<import('../trpg-table/screen/play.mjs').Die>} */ fields = {}) {
  return { sides: 20, value: 15, round: 1, seat: 'trpg-brin', index: 0, told: [], ...fields }
}

/** @returns {import('../trpg-table/screen/play.mjs').Frame} */
function frame(/** @type {number} */ seq, /** @type {import('../trpg-table/screen/play.mjs').Die[]} */ dice) {
  return { seq, at: seq, theme: 'dungeon', language: 'ko', lines: [], dice }
}

test('a die lands on the value the log holds, and not before', () => {
  for (const value of [1, 7, 20]) {
    const rolledDie = die({ value })
    const landed = face(rolledDie, 1100, 1100)
    assert.deepEqual(landed, { value, turn: 0, lift: 0, landed: true })
    const faces = Array.from({ length: 110 }, (_, tenth) => face(rolledDie, tenth * 10, 1100))
    assert.ok(faces.every((shown) => !shown.landed && shown.value >= 1 && shown.value <= 20))
    // The face just before the landing is another one, so the landing shows.
    assert.notEqual(face(rolledDie, 1099, 1100).value, value)
  }
})

test('a die tumbles the same way at every replay, and two dice tumble differently', () => {
  const at = (/** @type {import('../trpg-table/screen/play.mjs').Die} */ shown) =>
    Array.from({ length: 22 }, (_, step) => face(shown, step * 50, 1100).value)
  assert.deepEqual(at(die()), at(die()))
  assert.notDeepEqual(at(die()), at(die({ seat: 'trpg-kiri' })))
  // The dice of one check are dice of their own too.
  assert.notDeepEqual(at(die()), at(die({ index: 1 })))
})

test('the dice a line rolled are the ones the frame before did not show', () => {
  const brin = die()
  const kiri = die({ seat: 'trpg-kiri', value: 4 })
  const later = die({ round: 2, value: 11 })
  assert.deepEqual(rolled(null, frame(1, [brin])), [brin])
  assert.deepEqual(rolled(frame(1, [brin]), frame(2, [brin, kiri])), [kiri])
  // The same seat in the next round rolled again.
  assert.deepEqual(rolled(frame(2, [brin, kiri]), frame(3, [brin, kiri, later])), [later])
  assert.deepEqual(rolled(frame(3, [brin, kiri, later]), frame(4, [later])), [])
  // Each die of a check is new on the line that rolled the check, and only there.
  const first = die({ round: 3 })
  const second = die({ round: 3, index: 1, value: 2 })
  assert.deepEqual(rolled(frame(4, [later]), frame(5, [later, first, second])), [first, second])
  assert.deepEqual(rolled(frame(5, [later, first, second]), frame(6, [later, first, second])), [])
})

test('live follows the newest frame, and a replay keeps its place', () => {
  let state = deck(5)
  assert.deepEqual([state.mode, state.at], ['live', 5])
  state = arrived(state, 6)
  assert.deepEqual([state.mode, state.at, state.total], ['live', 6, 6])
  state = seek(state, 2)
  state = arrived(state, 7)
  assert.deepEqual([state.mode, state.at, state.total, state.playing], ['replay', 2, 7, false])
  assert.equal(live(state).at, 7)
  assert.equal(live(state).mode, 'live')
})

test('a replay plays a frame at a time and goes live past the newest', () => {
  let state = play(deck(3))
  // At the newest frame, play starts from the first.
  assert.deepEqual([state.mode, state.at, state.playing], ['replay', 1, true])
  state = tick(state)
  state = tick(state)
  assert.equal(state.at, 3)
  state = tick(state)
  assert.deepEqual([state.mode, state.at, state.playing], ['live', 3, false])
  // A paused replay holds; a live deck does not beat.
  assert.equal(tick(pause(play(deck(3)))).at, 1)
  assert.deepEqual(tick(deck(3)), deck(3))
})

test('a seek stays on the frames there are, and the newest is live', () => {
  assert.deepEqual([seek(deck(4), 0).mode, seek(deck(4), 0).at], ['replay', 1])
  assert.equal(step(seek(deck(4), 1), -1).at, 1)
  for (const newest of [seek(deck(4), 9), seek(deck(4), 4), step(seek(deck(4), 3), 1)]) {
    assert.deepEqual([newest.mode, newest.at, newest.playing], ['live', 4, false])
  }
  assert.equal(seek(deck(0), 3).at, 0)
  assert.deepEqual(play(deck(0)), deck(0))
  assert.equal(withSpeed(deck(1), 4).speed, 4)
  assert.equal(withSpeed(deck(1), 3).speed, 1)
})

test('over another edition a replay keeps its place while the frames reach it, and live follows the newest', () => {
  const replaying = play(seek(deck(10), 3))
  assert.deepEqual(rebased(replaying, 7), { ...replaying, total: 7 })
  assert.deepEqual(rebased(seek(deck(10), 3), 7), { ...seek(deck(10), 3), total: 7 })
  for (const [state, total] of [[seek(deck(10), 8), 5], [seek(deck(10), 5), 5], [deck(10), 4], [deck(2), 9]]) {
    assert.deepEqual(rebased(state, total), { ...state, mode: 'live', playing: false, at: total, total })
  }
  // A log deleted under the page leaves no frame to hold.
  assert.deepEqual(rebased(play(seek(deck(6), 2)), 0), { ...deck(0), speed: 1 })
})

test('only a move of one frame forward rolls the dice', () => {
  assert.equal(rolls(4, 5), true)
  assert.equal(rolls(4, 6), false)
  assert.equal(rolls(5, 4), false)
  assert.equal(rolls(4, 4), false)
})

test('the page counts columns the way the package does', () => {
  const samples = ['HP ██████░░░░ 12/20', '── 파티 ──', '  trpg-brin  문을 찬다', '≈ 항해 · 🐉 dragon',
    '全角ＡＢＣ and ｶﾀｶﾅ', '']
  const counted = python(`import json, sys
from screen import layout, width
print(json.dumps({"wide": layout()["wide"], "widths": [width(t) for t in json.loads(sys.argv[1])]}))`
    .replace('sys.argv[1]', JSON.stringify(JSON.stringify(samples))))
  const isWide = wideBy(counted.wide)
  const columns = samples.map((text) => {
    const placed = cells(text, isWide)
    const last = placed.at(-1)
    return last === undefined ? 0 : last.column + (isWide(last.code) ? 2 : 1)
  })
  assert.deepEqual(columns, counted.widths)
})

test('every theme has a colour for each ink the package writes and for the page around the canvas', () => {
  const inks = python('import json\nfrom themes import Ink\nprint(json.dumps([ink.value for ink in Ink]))')
  assert.ok(inks.length > 0)
  for (const name of Object.keys(THEMES.themes)) {
    const theme = themeOf(THEMES, name)
    for (const colour of [...inks.map((/** @type {string} */ ink) => inkOf(theme, ink)), ...Object.values(cssOf(theme))]) {
      assert.match(colour, /^#[0-9a-f]{6}$/, name)
    }
  }
})

test('a theme or an ink the file does not hold is an error, and a line that names no ink is plain text', () => {
  const theme = themeOf(THEMES, THEMES.default)
  // The second is a name every object answers to, and no theme.
  for (const unknown of ['garden', 'toString']) {
    assert.throws(() => themeOf(THEMES, unknown), new RegExp(`no theme ${unknown}`))
    assert.throws(() => inkOf(theme, unknown), new RegExp(`no ink ${unknown}`))
  }
  assert.deepEqual(coloured(theme, [{ text: 'down', ink: 'red' }, { text: 'plain', ink: null }]),
    [{ text: 'down', colour: theme.inks.red }, { text: 'plain', colour: theme.inks.white }])
  assert.throws(() => coloured(theme, [{ text: 'plain', ink: null }, { text: 'odd', ink: 'teal' }]), /no ink teal/)
})

test('the page names a campaign by one whole number, and reads and links its frames', () => {
  assert.equal(campaignOf('?campaign=3'), 3)
  for (const search of ['', '?campaign=0', '?campaign=03', '?campaign=-1', '?campaign=1.5', '?campaign=3&campaign=3',
    '?campaign=9007199254740993', '?campaign= 3']) assert.equal(campaignOf(search), null, search)
  assert.equal(framesPath(4, 100, null), '/api/frames?after=4&limit=100')
  assert.equal(framesPath(0, 100, 2), '/api/frames?after=0&limit=100&campaign=2')
  assert.deepEqual([campaignPage(5, 5), campaignPage(2, 5), campaignPage(2, null)], ['/', '/?campaign=2', '/?campaign=2'])
})

test('a scene\'s picture stands above the lines, in the middle, each cell of its grid a square', () => {
  // The grid is the one the package draws on (pictures.py), as /api/layout says it.
  const grid = /** @type {{ width: number, height: number }} */ (python(
    'import json, screen; print(json.dumps(screen.layout()["picture"]))'))
  const drawn = screenSize(78, 3, [], grid)
  const plain = screenSize(78, 3, [], null)
  assert.equal(drawn.width, plain.width)
  assert.deepEqual(drawn.box, { left: (plain.width - grid.width * PICTURE_SCALE) / 2, top: MARGIN_Y,
    width: grid.width * PICTURE_SCALE, height: grid.height * PICTURE_SCALE, scale: PICTURE_SCALE })
  assert.ok(drawn.box !== null && drawn.box.left >= 0 && drawn.box.width <= plain.width)
  // The lines start under the picture and keep their own height; a campaign that draws none starts them at the top.
  assert.equal(drawn.linesTop, grid.height * PICTURE_SCALE + 2 * MARGIN_Y)
  assert.deepEqual([plain.box, plain.linesTop], [null, MARGIN_Y])
  assert.equal(drawn.linesBottom - drawn.linesTop, plain.linesBottom - plain.linesTop)
  assert.equal(drawn.height - plain.height, drawn.linesTop - plain.linesTop)
  assert.ok(plain.linesBottom - plain.linesTop >= 3 * CELL_HEIGHT)
})

test('a picture is asked by the edition its frames came in, written so any edition reads back the same', () => {
  assert.equal(picturesPath('0f3a.c2', 7), '/api/pictures?edition=0f3a.c2&round=7')
  const odd = new URL(picturesPath('a&round=1 b', 3), 'http://127.0.0.1').searchParams
  assert.deepEqual([odd.getAll('edition'), odd.getAll('round')], [['a&round=1 b'], ['3']])
})
