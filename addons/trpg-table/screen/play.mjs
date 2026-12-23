// @ts-check
// The table's screen as numbers and choices: which colour every line has,
// which column every letter takes, how a die tumbles before it lands, and
// which frame the deck shows. Nothing here draws: screen.mjs draws what this
// decides, and node runs the tests on it (addons/tests/trpg_table_screen.test.mjs).

/** @typedef {'white' | 'grey' | 'cyan' | 'yellow' | 'green' | 'red'} Ink */
/** @typedef {{ text: string, ink: string | null }} Line */
/**
 * A die as the log holds it: how many sides it has, the value it landed on,
 * whose roll of which round it is and which die of that roll, and the lines
 * that tell what came of the roll, under its last die.
 * @typedef {{ sides: number, value: number, round: number, seat: string, index: number, told: Line[] }} Die
 */
/**
 * A shape of a scene's picture, on its grid, as the worker serves it
 * (lib/trpg_table/trpg_picture.mli). Colours are #rrggbb.
 * @typedef {{ kind: 'rect', x: number, y: number, w: number, h: number, fill: string }
 *   | { kind: 'ellipse', cx: number, cy: number, rx: number, ry: number, fill: string }
 *   | { kind: 'polygon', points: [number, number][], fill: string }
 *   | { kind: 'polyline', points: [number, number][], stroke: string }
 *   | { kind: 'line', x1: number, y1: number, x2: number, y2: number, stroke: string }} Shape
 */
/**
 * What the picture of a round came to, as the worker answers at /api/pictures by the lines it read
 * by then: still being drawn, its shapes, or why it was refused.
 * @typedef {{ kind: 'drawing' } | { kind: 'drawn', shapes: Shape[] } | { kind: 'refused', reason: string }} Pictured
 */
/**
 * The screen after one line of the log (lib/trpg_table_worker/trpg_table_worker_frames.mli).
 * `at` is when the line was written, in seconds.
 * `picture` names the round whose picture the scene has, null before the first scene; it is
 * null itself in a campaign that draws no pictures.
 * @typedef {{ seq: number, at: number, theme: string, language: string, lines: Line[], dice: Die[],
 *   picture: { round: number | null } | null }} Frame
 */
/**
 * What a theme looks like: its paper, its inks, the cells of a bar of hit
 * points, the mark its rules are written in, or null for one line across them,
 * and its dice.
 * @typedef {{ paper: string, inks: Readonly<Record<Ink, string>>, bar: string, frame: string | null,
 *   die: { face: string, facet: string, edge: string, numeral: string } }} Theme
 */
/**
 * themes.json: every theme by its name, and the one of a campaign that names none.
 * @typedef {{ default: string, themes: Readonly<Record<string, Theme>> }} Themes
 */
/**
 * How the package lays its lines out (lib/trpg_table/trpg_screen.mli), as the worker says it at
 * /api/layout: how many columns a line has, the runs of code points that take
 * two of them, and the letters of a rule and of a bar of hit points, which the
 * page draws its own way. `picture` is the grid a scene's picture is drawn on.
 * `limit` is the most frames one read brings.
 * @typedef {{ columns: number, wide: readonly (readonly [number, number])[], rule: string, full: string,
 *   empty: string, picture: Grid, limit: number }} Layout
 */
/** @typedef {{ width: number, height: number }} Grid */
/**
 * Where a scene's picture goes on the canvas, and how many pixels of the
 * canvas each cell of its grid takes.
 * @typedef {{ left: number, top: number, width: number, height: number, scale: number }} Box
 */
/**
 * A line with the colour its ink has under a theme.
 * @typedef {{ text: string, colour: string }} Coloured
 */

/** The screen is no shorter than the 25 lines of a text mode. */
export const ROWS = 25
/** A wide letter takes two cells. */
export const CELL_WIDTH = 10
export const CELL_HEIGHT = 20
/** A column is left on either side of the lines, and half a line above and under them. */
export const MARGIN_X = CELL_WIDTH
export const MARGIN_Y = CELL_HEIGHT / 2
/**
 * A scene's picture stands above the lines, each cell of its grid a square
 * of this many pixels: the grid's 160 columns take 640 of the 800 the lines do.
 */
export const PICTURE_SCALE = 4
/** Under the lines, a tray where the dice are drawn: each with its seat above it and what came of it below. */
export const DIE_SIZE = 96
export const DIE_GAP = 18
export const DIE_TOP = 22
export const TOLD_TOP = DIE_TOP + DIE_SIZE + 2
export const TOLD_HEIGHT = 14
const TRAY_MARGIN = 8
/** How long a die tumbles before it lands, at normal speed. */
export const ROLL_MS = 1100
/** How long a frame stays while a replay plays, at normal speed. */
export const FRAME_MS = 1600
/** The speeds the deck offers, the normal one first. */
export const SPEEDS = /** @type {const} */ ([1, 2, 4])
/** How many times a tumbling die shows another face before it lands. */
const FACE_CHANGES = 14
/** How many whole turns a die makes while it tumbles. */
const TURNS = 3

/**
 * The theme a frame names. The worker that wrote the frame knows every theme
 * in its themes.json, so a name this page does not know came from another
 * package than the page: the worker changed while the page was loading.
 */
export function themeOf(/** @type {Themes} */ { themes }, /** @type {string} */ name) {
  if (!Object.hasOwn(themes, name)) throw new Error(`this page knows no theme ${name}: reload the page`)
  return themes[name]
}

/** The colour of [ink] under [theme]. A line that names no ink is plain text, which is white. */
export function inkOf(/** @type {Theme} */ theme, /** @type {string | null} */ ink) {
  if (ink === null) return theme.inks.white
  if (!Object.hasOwn(theme.inks, ink)) throw new Error(`this page knows no ink ${ink}: reload the page`)
  return theme.inks[/** @type {Ink} */ (ink)]
}

/** [lines], each with the colour its ink has under [theme]. */
export function coloured(/** @type {Theme} */ theme, /** @type {readonly Line[]} */ lines) {
  return lines.map(({ text, ink }) => ({ text, colour: inkOf(theme, ink) }))
}

/** The colours of the page around the canvas, by the names screen.css gives them. */
export function cssOf(/** @type {Theme} */ theme) {
  return { '--paper': theme.paper, '--ink': theme.inks.white, '--dim': theme.inks.grey, '--accent': theme.inks.cyan }
}

/**
 * A test for a wide letter, from the runs of code points the worker counts as
 * two columns. The page does not keep a letter table of its own: a table that
 * differs from the package's would put letters on columns the package did not
 * count.
 * @param {readonly (readonly [number, number])[]} runs first and last code point, in order
 * @returns {(code: number) => boolean}
 */
export function wideBy(runs) {
  return (code) => {
    let low = 0
    let high = runs.length - 1
    while (low <= high) {
      const middle = (low + high) >> 1
      const [first, last] = runs[middle]
      if (code < first) high = middle - 1
      else if (code > last) low = middle + 1
      else return true
    }
    return false
  }
}

/**
 * Where each letter of [text] goes. Every letter stands on the column the
 * package counted for it, so a line keeps its shape whatever the font's own
 * widths are.
 * @param {string} text
 * @param {(code: number) => boolean} isWide
 * @returns {{ char: string, code: number, column: number }[]}
 */
export function cells(text, isWide) {
  const out = []
  let column = 0
  for (const char of text) {
    const code = /** @type {number} */ (char.codePointAt(0))
    out.push({ char, code, column })
    column += isWide(code) ? 2 : 1
  }
  return out
}

/** How many dice fit side by side on a screen [width] pixels wide. At least one. */
export function trayColumns(/** @type {number} */ width) {
  return Math.max(1, Math.floor((width - DIE_GAP) / (DIE_SIZE + DIE_GAP)))
}

/**
 * The canvas a frame is drawn on, in its own pixels: the picture of its
 * scene on [grid] when it shows one, in the middle; lines of [columns]
 * columns; then the tray. A row of the tray has room for as many lines under
 * a die as the package tells of one.
 * @param {number} columns @param {number} lineCount @param {readonly { told: readonly unknown[] }[]} dice
 * @param {Grid | null} grid
 * @returns {{ width: number, height: number, box: Box | null, linesTop: number, linesBottom: number,
 *   rowHeight: number }}
 */
export function screenSize(columns, lineCount, dice, grid) {
  const width = MARGIN_X + columns * CELL_WIDTH + MARGIN_X
  const box = grid === null ? null : {
    left: Math.floor((width - grid.width * PICTURE_SCALE) / 2), top: MARGIN_Y,
    width: grid.width * PICTURE_SCALE, height: grid.height * PICTURE_SCALE, scale: PICTURE_SCALE }
  const linesTop = box === null ? MARGIN_Y : box.top + box.height + MARGIN_Y
  const rowHeight = TOLD_TOP + Math.max(0, ...dice.map(({ told }) => told.length)) * TOLD_HEIGHT + TRAY_MARGIN
  const linesBottom = linesTop + Math.max(ROWS, lineCount) * CELL_HEIGHT + MARGIN_Y
  const height = linesBottom + Math.ceil(dice.length / trayColumns(width)) * rowHeight
  return { width, height, box, linesTop, linesBottom, rowHeight }
}

// Every die of a roll is a die of its own: each tumbles its own way and lands on its own.
const dieKey = (/** @type {Die} */ die) => `${die.round}\u0000${die.seat}\u0000${die.index}`

/** The dice [after] shows that [before] did not: the ones rolled by the line between them. */
export function rolled(/** @type {Frame | null} */ before, /** @type {Frame} */ after) {
  const seen = new Set((before === null ? [] : before.dice).map(dieKey))
  return after.dice.filter((die) => !seen.has(dieKey(die)))
}

/** A number of its own for every die, so a die tumbles the same way at every replay. */
export function seedOf(/** @type {Die} */ die) {
  let hash = 0x811c9dc5
  for (const char of dieKey(die)) {
    hash = Math.imul(hash ^ /** @type {number} */ (char.codePointAt(0)), 0x01000193) >>> 0
  }
  return hash
}

/** A fixed sequence from [seed], in [0, 1). */
function unit(/** @type {number} */ seed) {
  let state = (seed + 0x6d2b79f5) >>> 0
  state = Math.imul(state ^ (state >>> 15), state | 1)
  state ^= state + Math.imul(state ^ (state >>> 7), state | 61)
  return ((state ^ (state >>> 14)) >>> 0) / 4294967296
}

/**
 * The face a die shows [elapsed] milliseconds into a roll of [duration], how
 * far it has turned and how high it is. It changes face ever more slowly and
 * lands on the value the log holds: the page shows a roll, it never makes one.
 * @param {Die} die @param {number} elapsed @param {number} duration
 * @returns {{ value: number, turn: number, lift: number, landed: boolean }}
 */
export function face(die, elapsed, duration) {
  if (!(elapsed < duration)) return { value: die.value, turn: 0, lift: 0, landed: true }
  const progress = Math.max(0, elapsed) / duration
  const slowed = 1 - (1 - progress) ** 3
  const change = Math.min(FACE_CHANGES - 1, Math.floor(slowed * FACE_CHANGES))
  const seed = seedOf(die)
  // The last face before landing is never the landed one, so the landing shows.
  let value = 1 + Math.floor(unit(seed + change) * die.sides)
  if (change === FACE_CHANGES - 1 && value === die.value) value = (value % die.sides) + 1
  return {
    value,
    turn: (1 - slowed) * TURNS * 2 * Math.PI,
    lift: Math.abs(Math.sin(progress * Math.PI * TURNS)) * (1 - progress) * DIE_SIZE * 0.25,
    landed: false,
  }
}

/**
 * Which frame the deck shows. Live follows the newest frame; a replay holds
 * one and, while it plays, moves one frame at a time until it meets the
 * newest, where it goes live again.
 * @typedef {{ mode: 'live' | 'replay', at: number, total: number, playing: boolean, speed: number }} Deck
 */

/** @returns {Deck} */
export function deck(/** @type {number} */ total) {
  return { mode: 'live', at: total, total, playing: false, speed: 1 }
}

/** A frame came in from the stream. Live shows it; a replay keeps its place. */
export function arrived(/** @type {Deck} */ state, /** @type {number} */ seq) {
  const total = Math.max(state.total, seq)
  return state.mode === 'live' ? { ...state, total, at: total } : { ...state, total }
}

/**
 * The deck over another edition of the frames, one that holds [total]. A
 * replay keeps its place when the new frames reach past it; any other deck
 * follows the newest frame.
 * @param {Deck} state @param {number} total
 * @returns {Deck}
 */
export function rebased(state, total) {
  return state.mode === 'replay' && state.at < total
    ? { ...state, total }
    : { ...state, mode: 'live', playing: false, at: total, total }
}

/** Holds frame [seq]. The newest frame is live again; a deck with no frame holds none. */
export function seek(/** @type {Deck} */ state, /** @type {number} */ seq) {
  if (state.total === 0 || Math.round(seq) >= state.total) return live(state)
  return { ...state, mode: /** @type {const} */ ('replay'), playing: false, at: Math.max(1, Math.round(seq)) }
}

export function step(/** @type {Deck} */ state, /** @type {number} */ delta) {
  return seek(state, state.at + delta)
}

/** Plays from the frame held, or from the first when the deck is at the newest. */
export function play(/** @type {Deck} */ state) {
  if (state.total === 0) return state
  const at = state.mode === 'live' || state.at >= state.total ? 1 : state.at
  return { ...state, mode: /** @type {const} */ ('replay'), playing: true, at }
}

export function pause(/** @type {Deck} */ state) {
  return { ...state, playing: false }
}

/** One beat of a playing replay. Past the newest frame the deck is live again. */
export function tick(/** @type {Deck} */ state) {
  if (state.mode !== 'replay' || !state.playing) return state
  return state.at >= state.total
    ? { ...state, mode: /** @type {const} */ ('live'), playing: false, at: state.total }
    : { ...state, at: state.at + 1 }
}

export function live(/** @type {Deck} */ state) {
  return { ...state, mode: /** @type {const} */ ('live'), playing: false, at: state.total }
}

export function withSpeed(/** @type {Deck} */ state, /** @type {number} */ speed) {
  return SPEEDS.some((known) => known === speed) ? { ...state, speed } : state
}

/** The dice roll only when the deck moves one frame forward. A jump shows them landed. */
export function rolls(/** @type {number} */ from, /** @type {number} */ to) {
  return to === from + 1
}

/**
 * The campaign a page was opened for, by the `campaign` in its address, or
 * null for the campaign opened last. Anything but one number from 1 is no
 * campaign: the page follows the last one.
 * @param {string} search the page address's query, `?` and all
 * @returns {number | null}
 */
export function campaignOf(search) {
  const named = new URLSearchParams(search).getAll('campaign')
  if (named.length !== 1 || !/^[1-9][0-9]*$/.test(named[0])) return null
  const number = Number(named[0])
  return Number.isSafeInteger(number) ? number : null
}

/** Where frames [after + 1] onwards are read: of [campaign], or of the campaign opened last. */
export function framesPath(/** @type {number} */ after, /** @type {number} */ limit, /** @type {number | null} */ campaign) {
  const named = campaign === null ? '' : `&campaign=${campaign}`
  return `/api/frames?after=${after}&limit=${limit}${named}`
}

/** Where the picture of round [round] in [edition] is asked for. */
export function picturesPath(/** @type {string} */ edition, /** @type {number} */ round) {
  return `/api/pictures?${new URLSearchParams({ edition, round: String(round) })}`
}

/**
 * The page of campaign [campaign]: the page that follows the last campaign
 * when it is that one, the page of an ended campaign otherwise.
 * @param {number} campaign @param {number | null} current the campaign opened last
 */
export function campaignPage(campaign, current) {
  return campaign === current ? '/' : `/?campaign=${campaign}`
}
