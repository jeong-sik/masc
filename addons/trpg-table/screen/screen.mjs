// @ts-check
// The table's screen in a tab of its own. The worker serves this page and its
// frames (watch.py): the page follows the table live, plays its history back
// frame by frame, and rolls each new die until it lands on the value the log
// holds. Every letter stands on the cell the package counted for it.
//
// The page keeps the frames of one edition (frames.py). The stream names the
// edition when it connects and whenever the frames change under it; the page
// drops what it holds when the name changes, and only the stream changes it.
//
// The shapes the page reads are those of its own package. The worker writes
// the page's name into the page, and the stream names the page that the worker
// serves now: a tab left open on another page loads itself again before it
// draws a frame of the new worker.
import {
  CELL_HEIGHT, CELL_WIDTH, DIE_GAP, DIE_SIZE, DIE_TOP, FRAME_MS, MARGIN_X, MARGIN_Y, ROLL_MS, SPEEDS, TOLD_HEIGHT,
  TOLD_TOP, arrived, campaignOf, campaignPage, cells, coloured, cssOf, deck, face, framesPath, live, pause, play,
  picturesPath, rebased, rolled, rolls, screenSize, seek, step, themeOf, tick, trayColumns, wideBy, withSpeed,
} from './play.mjs'

/** @typedef {import('./play.mjs').Frame} Frame */
/** @typedef {import('./play.mjs').Die} Die */
/** @typedef {import('./play.mjs').Line} Line */
/** @typedef {import('./play.mjs').Layout} Layout */
/** @typedef {import('./play.mjs').Coloured} Coloured */
/** @typedef {import('./play.mjs').Theme} Theme */
/** @typedef {import('./play.mjs').Themes} Themes */
/** @typedef {import('./play.mjs').Deck} Deck */
/** @typedef {import('./play.mjs').Shape} Shape */
/** @typedef {import('./play.mjs').Box} Box */
/** @typedef {import('./play.mjs').Grid} Grid */
/**
 * A die with the colours the lines under it have under a theme.
 * @typedef {{ die: Die, told: Coloured[] }} Cast
 */
/** @typedef {import('./play.mjs').Pictured} Pictured */
/**
 * The picture of a scene as the canvas shows it: its shapes, or words in its place: none before the
 * first scene, while it is drawn, and why it was refused.
 * @typedef {{ kind: 'drawn', shapes: Shape[] } | { kind: 'said', words: string, why: string | null }} Art
 */
/**
 * What the canvas shows: the picture of its scene, or null in a campaign that draws none; lines,
 * laid out as the package said; and dice; under one theme.
 * @typedef {{ layout: Layout, theme: Theme, art: Art | null, lines: Coloured[], dice: Cast[] }} Picture
 */
// What frames.py and watch.py write.
/** @typedef {{ edition: string, total: number, frames: Frame[], unopened: Line[] }} FramePage */
/** @typedef {{ edition: string, total: number, page: string, listed: number }} Named */
/** @typedef {{ listed: number }} Relisted */
/** @typedef {{ problem: string }} Problem */
/**
 * The campaigns the server lists, the last first, the number of the one opened last, and what the live page says
 * of the campaign that opens next (watch.py). A campaign opened from a proposal says it and why under the deck.
 * The package words each line, as it words each campaign's label.
 * @typedef {{ number: number, label: string, opened: string | null }} Listed
 * @typedef {{ total: number, current: number | null, campaigns: Listed[], designs: string[], listed: number }} Listing
 */

// A letter one column wide takes a monospace font, whose letters are each as
// wide as a column. A wide letter takes a Korean font two sizes up, in the
// middle of its two columns: at the same size a Hangul letter fills less than
// three quarters of them.
const NARROW_FONT = '16px Menlo, "DejaVu Sans Mono", Consolas, "Courier New", monospace'
const WIDE_FONT = '18px "Apple SD Gothic Neo", "Noto Sans KR", "Malgun Gothic", "Pretendard", sans-serif'
const LABEL_FONT = '12px "Apple SD Gothic Neo", "Noto Sans KR", "Malgun Gothic", sans-serif'
const NUMERAL_FONT = '26px Menlo, "DejaVu Sans Mono", Consolas, monospace'
const BAR_HEIGHT = 10
const EMPTY_ALPHA = 0.22
/** A read that came back without its frame was answered before the log had it, and is made once more. */
const READS_PER_FRAME = 2
/** What the worker answers a picture asked of an edition it no longer serves (watch.py). */
const EDITION_GONE = 409
/** From a cell's top left corner to its middle, where a line one cell wide runs. */
const HALF_CELL = 0.5
/** The most lines a reason takes under its words in a picture's box; a longer one is cut, ending in …. */
const WHY_LINES = 8
/** The name of this page, as the worker that served it wrote it in. What the page reads later may come from another. */
const PAGE = document.body.dataset.page
/**
 * The campaign this page shows when it was opened for one that ended, or
 * null: the page follows the campaign opened last. An ended campaign never
 * changes, so its page follows no stream.
 */
const CAMPAIGN = campaignOf(window.location.search)

const WORDS = {
  ko: { live: '실시간', replay: '다시 보기', first: '처음', back: '한 칸 뒤로', play: '재생', pause: '멈춤',
    forward: '한 칸 앞으로', toLive: '실시간으로', speed: '빠르기', frame: '장면', waiting: '캠페인이 아직 열리지 않았습니다',
    reconnecting: '다시 잇는 중', deck: '다시 보기 조작', campaign: '캠페인', drawing: '장면을 그리는 중',
    unpictured: '이 장면의 그림은 없습니다', unread: '그림을 읽지 못했습니다' },
  en: { live: 'Live', replay: 'Replay', first: 'First', back: 'One back', play: 'Play', pause: 'Pause',
    forward: 'One forward', toLive: 'Go live', speed: 'Speed', frame: 'Frame', waiting: 'No campaign is open yet',
    reconnecting: 'Reconnecting', deck: 'Replay controls', campaign: 'Campaign', drawing: 'Drawing the scene',
    unpictured: 'This scene has no picture', unread: 'The picture could not be read' },
}

/**
 * @template {HTMLElement} T
 * @param {string} id
 * @returns {T}
 */
function element(id) {
  const found = document.getElementById(id)
  if (found === null) throw new Error(`the page has no #${id}`)
  return /** @type {T} */ (found)
}

const canvas = /** @type {HTMLCanvasElement} */ (element('screen'))
const reader = element('reader')
const status = element('status')
const where = element('where')
const scrub = /** @type {HTMLInputElement} */ (element('scrub'))
const speed = /** @type {HTMLSelectElement} */ (element('speed'))
const picker = /** @type {HTMLSelectElement} */ (element('campaign'))
const designed = element('design')
const buttons = {
  first: /** @type {HTMLButtonElement} */ (element('first')),
  back: /** @type {HTMLButtonElement} */ (element('back')),
  play: /** @type {HTMLButtonElement} */ (element('play')),
  forward: /** @type {HTMLButtonElement} */ (element('forward')),
  live: /** @type {HTMLButtonElement} */ (element('live')),
}
const still = window.matchMedia('(prefers-reduced-motion: reduce)')

/** @type {Map<number, Frame>} */
const frames = new Map()
/**
 * The edition the frames held are of: none until the first read.
 * @type {string | null}
 */
let edition = null
/** @type {Line[]} */
let unopened = []
let state = deck(0)
/**
 * The reads of frames that are out now, by the page each reads.
 * @type {Map<number, Promise<number | null>>}
 */
const reading = new Map()
/** How many times the canvas was drawn. A roll stopped by a newer show() lands only on its own draw. */
let paints = 0
/**
 * The frame on the canvas, or the one whose roll draws over it next. No frame
 * is -1: the frames were dropped, nothing is drawn yet, or the last draw
 * failed.
 */
let shown = -1
/**
 * Why the log cannot be read, as the stream says it.
 * @type {string | null}
 */
let problem = null
/**
 * Why the page cannot show the frame the deck is on: a read of its own failed,
 * or the frame names a theme or an ink the page does not know. The next frame
 * shown clears it, and so does the stream naming the edition.
 * @type {string | null}
 */
let misread = null
/**
 * Why the campaign list could not be read, said until a read of it works. A
 * value of its own: a list that works says nothing of the frames, and a frame
 * read nothing of the list.
 * @type {string | null}
 */
let unlisted = null
/**
 * Why the canvas does not hold what the page last drew on it: the draw failed.
 * The next draw that works clears it.
 * @type {string | null}
 */
let undrawn = null
let connected = true
/**
 * The stream the page follows. A tab no one sees follows none.
 * @type {EventSource | null}
 */
let source = null
let rolling = 0
/** @type {number | undefined} */
let beat
/**
 * How the package lays its lines out, once it is read.
 * @type {Layout | null}
 */
let layout = null
/**
 * The themes, once they are read.
 * @type {Themes | null}
 */
let themes = null

/** @returns {typeof WORDS.en} */
function words() {
  const frame = frames.get(state.at)
  return frame !== undefined && frame.language === 'ko' ? WORDS.ko : WORDS.en
}

/** What the worker answers to [path]. A refusal is an error that says why. */
async function answerTo(/** @type {string} */ path) {
  const response = await fetch(path)
  if (!response.ok) throw new Error(/** @type {Problem} */ (await response.json()).problem)
  return /** @type {unknown} */ (await response.json())
}

/**
 * A read that is made once. One that works is kept; one that fails is made
 * again at the next call.
 * @template T
 * @param {() => Promise<T>} read
 * @returns {() => Promise<T>}
 */
function once(read) {
  /** @type {Promise<T> | null} */
  let made = null
  return () => {
    made ??= read().catch((/** @type {unknown} */ error) => {
      made = null
      throw error
    })
    return made
  }
}

/**
 * Reads how the package lays its lines out. The page draws nothing and reads
 * no frame before: it would not know where a letter goes, nor how many frames
 * one read brings.
 */
const readLayout = once(async () => {
  layout = /** @type {Layout} */ (await answerTo('/api/layout'))
  return layout
})

/** Reads what each theme looks like. The page draws nothing before: it has no colour of its own. */
const readThemes = once(async () => {
  themes = /** @type {Themes} */ (await answerTo('/themes.json'))
  return themes
})

/**
 * Reads frames [after + 1] onwards, [limit] at most. Answers how many lines
 * the log holds, or null when the worker serves another edition than the page
 * holds: the stream names that one, and the page starts over then.
 * @param {number} after @param {number} limit
 * @returns {Promise<number | null>}
 */
async function readPage(after, limit) {
  const page = /** @type {FramePage} */ (await answerTo(framesPath(after, limit, CAMPAIGN)))
  unopened = page.unopened
  edition ??= page.edition
  if (page.edition !== edition) {
    // An ended campaign's page follows no stream to name the new edition: the worker started again,
    // maybe with another package, and the page loads anew.
    if (CAMPAIGN !== null) window.location.reload()
    return null
  }
  for (const frame of page.frames) frames.set(frame.seq, frame)
  return page.total
}

/** Reads the frames after [after], or waits for the read of them that is out. */
function readFrom(/** @type {number} */ after, /** @type {number} */ limit) {
  const out = reading.get(after)
  if (out !== undefined) return out
  const read = readPage(after, limit).finally(() => {
    if (reading.get(after) === read) reading.delete(after)
  })
  reading.set(after, read)
  return read
}

/**
 * The page frame [seq] is on, by the frame it starts after. The page reads the
 * log in pages of [limit] frames: the first [limit] are page 0, the ones after
 * them page [limit].
 */
function pageOf(/** @type {number} */ seq, /** @type {number} */ limit) {
  return Math.floor((seq - 1) / limit) * limit
}

/**
 * The frame [seq], read from the worker when the page does not hold it yet.
 * One read brings it: that of its page, which is waited for when it is out.
 * The page reads no more once [wanted] no longer holds.
 * @param {number} seq
 * @param {number} limit the most frames one read brings
 * @param {() => boolean} wanted
 */
async function frameAt(seq, limit, wanted = () => true) {
  for (let reads = 0; !frames.has(seq) && reads < READS_PER_FRAME && wanted(); reads += 1) {
    // No total is a read of another edition: the stream names that one, and the page starts over then.
    if ((await readFrom(pageOf(seq, limit), limit)) === null) break
  }
  return frames.get(seq) ?? null
}

/**
 * What each round's picture came to, of the edition held, by the round: drawn or refused. One still
 * drawn is not kept, and is asked for again each time its scene is shown.
 * @type {Map<number, Pictured>}
 */
const pictures = new Map()

/** What the picture of round [round] came to, as the page knows it or as the worker answers now. */
async function picturedOf(/** @type {number} */ round) {
  const held = edition
  if (held === null) throw new Error('the page holds no edition to ask a picture of')
  const kept = pictures.get(round)
  if (kept !== undefined) return kept
  const response = await fetch(picturesPath(held, round))
  if (!response.ok) {
    // The worker serves another edition: it started again. An ended campaign's page follows no stream to
    // name the new one, and loads anew, as a read of its frames does.
    if (response.status === EDITION_GONE && CAMPAIGN !== null) window.location.reload()
    throw new Error(/** @type {Problem} */ (await response.json()).problem)
  }
  const pictured = /** @type {Pictured} */ (await response.json())
  // The frames held were dropped for another edition while the picture was asked.
  if (edition === held && pictured.kind !== 'drawing') pictures.set(round, pictured)
  return pictured
}

/** The picture of the scene [frame] shows, as the canvas shows it, or null when its campaign draws none. */
async function artOf(/** @type {Frame} */ frame) {
  if (frame.picture === null) return null
  const named = frame.language === 'ko' ? WORDS.ko : WORDS.en
  const said = (/** @type {string} */ text, /** @type {string | null} */ why) =>
    /** @type {Art} */ ({ kind: 'said', words: text, why })
  // Before the first scene the place of the picture stands empty, so the lines do not move when it comes.
  if (frame.picture.round === null) return said('', null)
  /** @type {Pictured} */
  let pictured
  try {
    pictured = await picturedOf(frame.picture.round)
  } catch (error) {
    // The scene is shown all the same: its picture's place says why it holds none, and the next draw asks again.
    return said(named.unread, error instanceof Error ? error.message : String(error))
  }
  switch (pictured.kind) {
    case 'drawn':
      return /** @type {Art} */ ({ kind: 'drawn', shapes: pictured.shapes })
    case 'drawing':
      return said(named.drawing, null)
    case 'refused':
      return said(named.unpictured, pictured.reason)
    default:
      throw new Error(`the page draws no picture ${/** @type {{ kind: string }} */ (pictured).kind}`)
  }
}

/** The grid a scene's picture is painted on before it is scaled up, made once it is needed. */
let grid = /** @type {OffscreenCanvas | null} */ (null)

/** Paints [shapes] on [context] in order, each later one over the ones before, on a grid of whole cells. */
function paint(/** @type {OffscreenCanvasRenderingContext2D} */ context, /** @type {Shape[]} */ shapes,
  /** @type {Grid} */ size) {
  // A point sits on the grid's lines (pictures.py), and a filled shape's corners are drawn there.
  const trace = (/** @type {[number, number][]} */ points) => {
    context.beginPath()
    points.forEach(([x, y], index) => {
      if (index === 0) context.moveTo(x, y)
      else context.lineTo(x, y)
    })
  }
  // A line one cell wide runs through the middle of the cell each point touches: the one right of and below it, or
  // the last one for a point on the right or bottom edge. Its square ends cover its first and last cells whole.
  const touched = (/** @type {[number, number]} */ [x, y]) => /** @type {[number, number]} */ (
    [Math.min(x, size.width - 1) + HALF_CELL, Math.min(y, size.height - 1) + HALF_CELL])
  const strokeThrough = (/** @type {[number, number][]} */ points, /** @type {string} */ colour) => {
    const middles = points.map(touched)
    const [x, y] = middles[0]
    if (middles.every(([across, down]) => across === x && down === y)) {
      // A canvas strokes nothing of no length, as a line from 159 to the edge at 160 is: its one cell is filled.
      context.fillStyle = colour
      context.fillRect(x - HALF_CELL, y - HALF_CELL, 1, 1)
      return
    }
    trace(middles)
    context.strokeStyle = colour
    context.stroke()
  }
  context.lineWidth = 1
  context.lineCap = 'square'
  for (const shape of shapes) {
    switch (shape.kind) {
      case 'rect':
        context.fillStyle = shape.fill
        context.fillRect(shape.x, shape.y, shape.w, shape.h)
        break
      case 'ellipse':
        context.fillStyle = shape.fill
        context.beginPath()
        context.ellipse(shape.cx, shape.cy, shape.rx, shape.ry, 0, 0, 2 * Math.PI)
        context.fill()
        break
      case 'polygon':
        trace(shape.points)
        context.closePath()
        context.fillStyle = shape.fill
        context.fill()
        break
      case 'polyline':
        strokeThrough(shape.points, shape.stroke)
        break
      case 'line':
        strokeThrough([[shape.x1, shape.y1], [shape.x2, shape.y2]], shape.stroke)
        break
      default:
        throw new Error(`the page draws no shape ${/** @type {{ kind: string }} */ (shape).kind}`)
    }
  }
}

/**
 * The picture of the scene in [box]: its shapes painted on the grid and
 * scaled up cell by cell, so every cell stays a square of one colour. In its
 * place, while it is drawn or when it was refused, the words that say so.
 */
function drawArt(/** @type {CanvasRenderingContext2D} */ context, /** @type {Theme} */ theme, /** @type {Box} */ box,
  /** @type {Grid} */ size, /** @type {Art} */ art) {
  if (art.kind === 'drawn') {
    if (grid === null || grid.width !== size.width || grid.height !== size.height) {
      grid = new OffscreenCanvas(size.width, size.height)
    }
    const cells = grid.getContext('2d')
    if (cells === null) throw new Error('the browser gives this page no canvas to paint a picture on')
    cells.clearRect(0, 0, size.width, size.height)
    paint(cells, art.shapes, size)
    context.imageSmoothingEnabled = false
    context.drawImage(grid, box.left, box.top, box.width, box.height)
    context.imageSmoothingEnabled = true
  } else {
    context.font = LABEL_FONT
    const why = art.why === null ? [] : wrapped(context, art.why, box.width - 2 * CELL_WIDTH, WHY_LINES)
    // The words and the lines of the reason under them sit in the middle of the box.
    const middle = box.left + box.width / 2
    const first = box.top + box.height / 2 - why.length * CELL_HEIGHT / 2
    context.textAlign = 'center'
    context.textBaseline = 'middle'
    context.fillStyle = theme.inks.grey
    context.font = WIDE_FONT
    context.fillText(art.words, middle, first)
    context.font = LABEL_FONT
    why.forEach((line, index) => context.fillText(line, middle, first + (index + 1) * CELL_HEIGHT))
    context.textAlign = 'left'
  }
  context.strokeStyle = theme.inks.grey
  context.lineWidth = 1
  context.strokeRect(box.left - 0.5, box.top - 0.5, box.width + 1, box.height + 1)
}

/** [text] in lines no wider than [width] in [context]'s font, at most [most] of them: a longer text ends in …. A
 * reason may hold a model's answer with no spaces, so a line breaks between any two letters. */
function wrapped(/** @type {CanvasRenderingContext2D} */ context, /** @type {string} */ text, /** @type {number} */ width,
  /** @type {number} */ most) {
  /** @type {string[]} */
  const lines = []
  let line = ''
  for (const letter of text) {
    if (line === '' || context.measureText(line + letter).width <= width) {
      line += letter
      continue
    }
    if (lines.length === most - 1) return [...lines, `${Array.from(line).slice(0, -1).join('')}…`]
    lines.push(line)
    line = letter
  }
  return line === '' ? lines : [...lines, line]
}

function drawLines(/** @type {CanvasRenderingContext2D} */ context,
  /** @type {Picture} */ { layout: { wide, rule, full, empty }, theme, lines }, /** @type {number} */ top) {
  const isWide = wideBy(wide)
  context.textBaseline = 'middle'
  context.textAlign = 'center'
  // A screen sets the font thousands of times; it is set again only when it changes.
  let font = ''
  lines.forEach((line, index) => {
    const middle = top + (index + 0.5) * CELL_HEIGHT
    for (const { char, code, column } of cells(line.text, isWide)) {
      if (char === ' ') continue
      const left = MARGIN_X + column * CELL_WIDTH
      if (char === full || char === empty) {
        // A bar of hit points: cells of the theme's own colour, the empty ones faint.
        context.globalAlpha = char === full ? 1 : EMPTY_ALPHA
        context.fillStyle = theme.bar
        context.fillRect(left + 1, middle - BAR_HEIGHT / 2, CELL_WIDTH - 1, BAR_HEIGHT)
        context.globalAlpha = 1
        continue
      }
      const mark = char === rule ? theme.frame : char
      if (mark === null) {
        // A theme with no mark for its rules gets one line, so that their cells meet.
        context.fillStyle = theme.inks.grey
        context.fillRect(left, Math.round(middle), CELL_WIDTH, 1)
        continue
      }
      const span = isWide(code) ? 2 : 1
      const wanted = span === 2 ? WIDE_FONT : NARROW_FONT
      if (wanted !== font) {
        context.font = wanted
        font = wanted
      }
      context.fillStyle = char === rule ? theme.inks.grey : line.colour
      context.fillText(mark, left + (span * CELL_WIDTH) / 2, middle + 1)
    }
  })
  context.textAlign = 'left'
}

/**
 * A die as it lies with one face up, turned by [turn] and lifted by [lift]. Every die is drawn
 * in one outline; the label over it says how many sides it has.
 */
function drawDie(/** @type {CanvasRenderingContext2D} */ context, /** @type {number} */ left, /** @type {number} */ top,
  /** @type {number} */ value, /** @type {Theme} */ theme, /** @type {number} */ turn, /** @type {number} */ lift) {
  const centreX = left + DIE_SIZE / 2
  const centreY = top + DIE_SIZE / 2 + 2 - lift
  const radius = DIE_SIZE * 0.44
  const at = (/** @type {number} */ degrees) => {
    const angle = degrees * Math.PI / 180 + turn
    return [centreX + radius * Math.cos(angle), centreY - radius * Math.sin(angle)]
  }
  const polygon = (/** @type {number[]} */ angles) => {
    context.beginPath()
    angles.forEach((angle, index) => {
      const [x, y] = at(angle)
      if (index === 0) context.moveTo(x, y)
      else context.lineTo(x, y)
    })
    context.closePath()
  }
  const rim = [90, 150, 210, 270, 330, 30]
  const front = [90, 210, 330]
  context.lineJoin = 'round'
  polygon(rim)
  context.fillStyle = theme.die.face
  context.fill()
  polygon(front)
  context.fillStyle = theme.die.facet
  context.fill()
  context.strokeStyle = theme.die.edge
  context.lineWidth = 2
  polygon(rim)
  context.stroke()
  context.lineWidth = 1.5
  polygon(front)
  context.stroke()
  // The three back corners meet the middle; the face up is the triangle in front.
  for (const angle of [150, 270, 30]) {
    const [x, y] = at(angle)
    context.beginPath()
    context.moveTo(x, y)
    context.lineTo(centreX, centreY)
    context.stroke()
  }
  context.fillStyle = theme.die.numeral
  context.font = NUMERAL_FONT
  context.textAlign = 'center'
  context.textBaseline = 'middle'
  context.fillText(String(value), centreX, centreY + 9)
  context.textAlign = 'left'
}

/**
 * The dice under the lines. A die in [tumbling] shows the face it has at this
 * moment and says nothing of its total until it lands.
 * @param {CanvasRenderingContext2D} context @param {Cast[]} dice @param {Theme} theme
 * @param {ReturnType<typeof screenSize>} size @param {Map<Die, ReturnType<typeof face>>} tumbling
 */
function drawTray(context, dice, theme, { width, linesBottom, rowHeight }, tumbling) {
  const stride = DIE_SIZE + DIE_GAP
  const columns = trayColumns(width)
  dice.forEach(({ die, told }, index) => {
    const left = DIE_GAP + (index % columns) * stride
    const cellTop = linesBottom + Math.floor(index / columns) * rowHeight
    const now = tumbling.get(die)
    context.font = LABEL_FONT
    context.textBaseline = 'top'
    context.fillStyle = theme.inks.white
    context.fillText(`${die.seat} d${die.sides}`, left, cellTop + 6, DIE_SIZE)
    drawDie(context, left, cellTop + DIE_TOP, now === undefined ? die.value : now.value, theme,
      now === undefined ? 0 : now.turn, now === undefined ? 0 : now.lift)
    if (now !== undefined && !now.landed) return
    context.font = LABEL_FONT
    context.textBaseline = 'top'
    told.forEach(({ text, colour }, row) => {
      context.fillStyle = colour
      context.fillText(text, left, cellTop + TOLD_TOP + row * TOLD_HEIGHT, stride)
    })
  })
}

/**
 * Draws a picture; the dice in [tumbling] are mid-roll. Throws when the browser
 * gives the page no canvas, or the picture holds what the page cannot draw.
 */
function draw(/** @type {Picture} */ picture, /** @type {Map<Die, ReturnType<typeof face>>} */ tumbling) {
  const { theme, art, lines, dice } = picture
  paints += 1
  const size = screenSize(picture.layout.columns, lines.length, dice, art === null ? null : picture.layout.picture)
  const { width, height, box, linesTop, linesBottom } = size
  const ratio = Math.max(1, Math.min(2, window.devicePixelRatio || 1))
  const pixels = { width: Math.round(width * ratio), height: Math.round(height * ratio) }
  // A rolling die draws sixty times a second: the canvas is sized again only when the screen grows or shrinks.
  if (canvas.width !== pixels.width || canvas.height !== pixels.height) {
    canvas.width = pixels.width
    canvas.height = pixels.height
  }
  const context = canvas.getContext('2d')
  if (context === null) throw new Error('the browser gives this page no canvas to draw on')
  context.setTransform(ratio, 0, 0, ratio, 0, 0)
  context.globalAlpha = 1
  // The paper covers the whole canvas, so nothing of the draw before shows through.
  context.fillStyle = theme.paper
  context.fillRect(0, 0, width, height)
  if (art !== null && box !== null) drawArt(context, theme, box, picture.layout.picture, art)
  drawLines(context, picture, linesTop)
  if (dice.length > 0) {
    context.strokeStyle = theme.inks.grey
    context.lineWidth = 1
    context.beginPath()
    context.moveTo(0, linesBottom + 0.5)
    context.lineTo(width, linesBottom + 0.5)
    context.stroke()
    drawTray(context, dice, theme, size, tumbling)
  }
  context.strokeStyle = theme.inks.grey
  context.lineWidth = 1
  context.strokeRect(2.5, 2.5, width - 5, height - 5)
  for (const [name, colour] of Object.entries(cssOf(theme))) document.body.style.setProperty(name, colour)
  const text = lines.map((line) => line.text).join('\n')
  if (reader.textContent !== text) reader.textContent = text
}

/**
 * The picture of [lines] and [dice] under [theme]. An ink the theme does not
 * have is an error, in a line and under a die alike.
 */
function pictureOf(/** @type {Layout} */ laid, /** @type {Theme} */ theme, /** @type {Art | null} */ art,
  /** @type {Line[]} */ lines, /** @type {Die[]} */ dice) {
  return { layout: laid, theme, art, lines: coloured(theme, lines),
    dice: dice.map((die) => ({ die, told: coloured(theme, die.told) })) }
}

/**
 * Draws [picture] and answers whether the canvas took it. A draw that fails
 * leaves no frame on the canvas and says why under the deck, so the next move
 * draws the frame again. The console keeps the error whole.
 * @param {Picture} picture @param {Map<Die, ReturnType<typeof face>>} tumbling
 */
function drew(picture, tumbling) {
  try {
    draw(picture, tumbling)
  } catch (error) {
    console.error(error)
    shown = -1
    undrawn = error instanceof Error ? error.message : String(error)
    render()
    return false
  }
  if (undrawn !== null) {
    undrawn = null
    render()
  }
  return true
}

/**
 * Takes what is of a dropped log off the canvas. A page that has not read the
 * layout and the themes has drawn nothing yet.
 */
function blank() {
  if (layout !== null && themes !== null) {
    drew(pictureOf(layout, themeOf(themes, themes.default), null, [], []), new Map())
  }
}

/**
 * Shows frame [seq]. Moving one frame forward rolls the dice that frame's line
 * rolled. The frame counts as shown once the page holds it and knows its theme
 * and its inks, until a draw of it fails. A read that fails or answers for
 * another edition, and a theme or an ink the page does not know, leave the
 * canvas as it was, or blank when the frame on it is of a dropped edition; the
 * next move shows the frame again.
 */
async function show(/** @type {number} */ seq) {
  const previous = shown
  rolling += 1
  const mine = rolling
  const current = () => mine === rolling
  /** @type {Frame | null} */
  let frame = null
  /** @type {Picture | null} */
  let found = null
  try {
    const laid = await readLayout()
    const known = await readThemes()
    if (seq > 0) {
      frame = await frameAt(seq, laid.limit, current)
      if (frame !== null) {
        found = pictureOf(laid, themeOf(known, frame.theme), await artOf(frame), frame.lines, frame.dice)
      }
    } else {
      // The unopened table comes with a read of the frames. No campaign names its theme.
      if (unopened.length === 0) await readFrom(0, laid.limit)
      found = pictureOf(laid, themeOf(known, known.default), null, unopened, [])
    }
  } catch (error) {
    if (!current()) return
    misread = error instanceof Error ? error.message : String(error)
    if (shown === -1) blank()
    render()
    return
  }
  // A newer show() owns the canvas.
  if (!current()) return
  // No frame came: the worker serves another edition, which the stream names, or its log did not have
  // the frame yet.
  if (found === null) {
    if (shown === -1) blank()
    return
  }
  const picture = found
  shown = seq
  misread = null
  // The words and the time of day under the deck come from the frame, which the page may hold only now.
  render()
  // The frame before is the one on the canvas, which the page holds unless it dropped the frames.
  const before = previous > 0 && rolls(previous, seq) ? frames.get(previous) ?? null : null
  const fresh = before === null || frame === null || still.matches ? [] : rolled(before, frame)
  if (fresh.length === 0) {
    drew(picture, new Map())
    return
  }
  const duration = ROLL_MS / state.speed
  const started = performance.now()
  // The draw count after this roll's last draw; before its first, the count when it began.
  let painted = paints
  const roll = (/** @type {number} */ now) => {
    // A newer show() stops the roll. While nothing else is drawn, the dice show what the log says.
    if (!current()) {
      if (paints !== painted) return
      // The frame is on the canvas now, unless it is of a log the page dropped: that is no frame of the page's.
      if (drew(picture, new Map()) && shown !== -1) shown = seq
      return
    }
    const elapsed = now - started
    // A draw that fails ends the roll; the next move draws the frame with its dice landed.
    if (!drew(picture, new Map(fresh.map((die) => [die, face(die, elapsed, duration)])))) return
    shown = seq
    painted = paints
    if (elapsed < duration) requestAnimationFrame(roll)
  }
  requestAnimationFrame(roll)
}

/** When a line was written, as this machine's time of day. */
function clock(/** @type {number} */ seconds) {
  const at = new Date(seconds * 1000)
  return [at.getHours(), at.getMinutes(), at.getSeconds()].map((part) => String(part).padStart(2, '0')).join(':')
}

/**
 * How many times the list had changed when the list held was read, as the
 * list itself says, or as the stream said when it was asked for again. Null
 * before the first read and once a read failed: the next count the stream
 * says reads the list again.
 * @type {number | null}
 */
let listedFor = null

/** Reads the list again when the stream says it changed since it was asked for. */
function relistFor(/** @type {number} */ count) {
  if (count === listedFor) return
  listedFor = count
  void listCampaigns()
}

function render() {
  const said = words()
  const frame = frames.get(state.at)
  document.documentElement.lang = said === WORDS.ko ? 'ko' : 'en'
  // The package's own first line names the table and its round.
  document.title = frame?.lines[0]?.text.trim() || 'TRPG'
  const empty = state.total === 0
  for (const button of Object.values(buttons)) button.disabled = empty
  buttons.first.disabled = empty || state.at <= 1
  buttons.back.disabled = empty || state.at <= 1
  buttons.forward.disabled = empty || state.at >= state.total
  // The page of an ended campaign goes live by going to the campaign opened last.
  buttons.live.disabled = CAMPAIGN === null && (empty || state.mode === 'live')
  buttons.play.textContent = state.playing ? '⏸' : '▶'
  buttons.play.setAttribute('aria-label', state.playing ? said.pause : said.play)
  buttons.play.title = state.playing ? said.pause : said.play
  for (const [name, button] of Object.entries(buttons)) {
    if (name === 'play') continue
    const label = /** @type {Record<string, string>} */ ({ first: said.first, back: said.back, forward: said.forward,
      live: said.toLive })[name]
    button.setAttribute('aria-label', label)
    button.title = label
  }
  speed.setAttribute('aria-label', said.speed)
  picker.setAttribute('aria-label', said.campaign)
  element('deck').setAttribute('aria-label', said.deck)
  scrub.max = String(Math.max(1, state.total))
  scrub.value = String(Math.max(1, state.at))
  scrub.disabled = empty
  const written = frame === undefined ? '' : ` · ${clock(frame.at)}`
  where.textContent = empty ? '' : `${said.frame} ${state.at} / ${state.total}${written}`
  buttons.live.textContent = `● ${said.live}`
  // An ended campaign's page has no live frames to follow.
  document.body.dataset.mode = CAMPAIGN === null ? state.mode : 'replay'
  // Live is said by the button; the line under the deck says anything else.
  status.textContent = problem !== null ? problem
    : !connected ? said.reconnecting
      : misread !== null ? misread
        : unlisted !== null ? unlisted
        : undrawn !== null ? undrawn
          : CAMPAIGN !== null ? `${said.campaign} ${CAMPAIGN}`
          : empty ? said.waiting
            : state.mode === 'live' ? '' : said.replay
}

/** Moves the deck, shows the frame it holds and keeps a playing replay beating. */
function move(/** @type {Deck} */ next) {
  const from = state.at
  const wasPlaying = state.playing
  state = next
  // A frame that comes in during a replay leaves the replay's beat as it was.
  const beats = state.playing && (!wasPlaying || state.at !== from)
  if (beat !== undefined && (!state.playing || beats)) {
    window.clearTimeout(beat)
    beat = undefined
  }
  if (beats) beat = window.setTimeout(() => move(tick(state)), FRAME_MS / state.speed)
  render()
  if (state.at !== from || shown !== state.at) void show(state.at)
}

function follow() {
  const stream = new EventSource(`/api/live?after=${state.total}`)
  source = stream
  // The stream names the edition when it connects and whenever the frames change under it. The frames
  // that follow are of that edition; the ones the page holds of another are dropped.
  stream.addEventListener('table', (event) => {
    const named = /** @type {Named} */ (JSON.parse(/** @type {MessageEvent<string>} */ (event).data))
    // The worker of another package took over.
    if (named.page !== PAGE) {
      stream.close()
      window.location.reload()
      return
    }
    connected = true
    problem = null
    misread = null
    if (named.edition === edition) {
      // A stream started again names the same edition; the slot may have changed while it was away.
      relistFor(named.listed)
      move(arrived(state, named.total))
      return
    }
    // The frames held and the reads out are of the log before: the page reads the frames again.
    // Before the first edition the page holds none, and a read out is checked against the one named now.
    const held = edition
    if (held !== null) {
      frames.clear()
      reading.clear()
      pictures.clear()
    }
    edition = named.edition
    // A new edition after another is a campaign opened or a worker started again: the list may have
    // changed, and a worker started again counts its changes from the start. A page that held no
    // edition read the list as it started, and the count says whether it changed since.
    if (held === null) relistFor(named.listed)
    else {
      listedFor = named.listed
      void listCampaigns()
    }
    shown = -1
    move(rebased(state, named.total))
  })
  stream.addEventListener('frame', (event) => {
    const frame = /** @type {Frame} */ (JSON.parse(/** @type {MessageEvent<string>} */ (event).data))
    frames.set(frame.seq, frame)
    connected = true
    problem = null
    move(arrived(state, frame.seq))
  })
  // A campaign ended or opened, or a proposal or a note was written: the list says how, and what opens next.
  stream.addEventListener('list', (event) =>
    relistFor(/** @type {Relisted} */ (JSON.parse(/** @type {MessageEvent<string>} */ (event).data)).listed))
  stream.addEventListener('problem', (event) => {
    problem = /** @type {Problem} */ (JSON.parse(/** @type {MessageEvent<string>} */ (event).data)).problem
    render()
  })
  stream.addEventListener('open', () => {
    connected = true
    render()
  })
  // The browser connects again by itself and names the last frame it had.
  stream.addEventListener('error', () => {
    connected = false
    render()
  })
}

/**
 * A tab no one sees holds no stream. A browser keeps six connections to one
 * worker at most, and a stream holds one for as long as it is open: hidden
 * tabs would leave none for the frames a seen tab reads. A tab seen again
 * follows from the frames it holds, and a stream that starts far behind
 * sends the newest frame only.
 */
function followWhileSeen() {
  if (document.visibilityState === 'hidden') {
    source?.close()
    source = null
    connected = false
    render()
  } else if (source === null) follow()
}

// A browser that restores a canvas it lost gives it back blank: the frame the deck is on is drawn again.
canvas.addEventListener('contextrestored', () => {
  shown = -1
  move(state)
})
speed.append(...SPEEDS.map((times) => new Option(`${times}×`, String(times))))
buttons.first.addEventListener('click', () => move(seek(state, 1)))
buttons.back.addEventListener('click', () => move(step(state, -1)))
buttons.forward.addEventListener('click', () => move(step(state, 1)))
buttons.live.addEventListener('click', goLive)
buttons.play.addEventListener('click', () => move(state.playing ? pause(state) : play(state)))
scrub.addEventListener('input', () => move(seek(state, Number(scrub.value))))
speed.addEventListener('change', () => move(withSpeed(state, Number(speed.value))))
document.addEventListener('keydown', (event) => {
  const target = event.target
  // The slider and the speed take their own keys, and a button its own press.
  if (target instanceof HTMLInputElement || target instanceof HTMLSelectElement) return
  if (target instanceof HTMLButtonElement && (event.key === ' ' || event.key === 'Enter')) return
  const key = event.key
  if (key === ' ') move(state.playing ? pause(state) : play(state))
  else if (key === 'ArrowLeft') move(step(state, -1))
  else if (key === 'ArrowRight') move(step(state, 1))
  else if (key === 'Home') move(seek(state, 1))
  else if (key === 'End') goLive()
  else return
  event.preventDefault()
})

/** The newest frame, or the page that follows the campaign opened last when this one ended before it. */
function goLive() {
  if (CAMPAIGN === null) move(live(state))
  else window.location.assign('/')
}

/**
 * The campaign opened last, as the list last said it.
 * @type {number | null}
 */
let current = null

/**
 * How many times the list was asked for. A list read while a later one is on
 * its way is older than it, whenever it comes, and is dropped.
 */
let listings = 0

/**
 * Reads the campaigns the picker lists, the last first, as the server names
 * them in each campaign's language. A page opened for the campaign opened
 * last moves to the page that follows it.
 */
async function listCampaigns() {
  const asked = ++listings
  try {
    const { limit } = await readLayout()
    const first = /** @type {Listing} */ (await answerTo(`/api/campaigns?limit=${limit}`))
    let listed = first
    const campaigns = [...listed.campaigns]
    // The list comes a page at a time, the last campaign first. The next page starts below the last
    // number listed, so a campaign that opens meanwhile moves none of them from one page to the next.
    // Campaigns count from 1: a page that ends at campaign 1 is the last, full or not.
    while (listed.campaigns.length === limit && campaigns[campaigns.length - 1].number > 1) {
      const below = campaigns[campaigns.length - 1].number
      listed = /** @type {Listing} */ (await answerTo(`/api/campaigns?before=${below}&limit=${limit}`))
      campaigns.push(...listed.campaigns)
    }
    if (asked !== listings) return
    // The first page says which count the list is of. A list changed between two pages says a
    // larger count on the stream, which reads it again.
    listedFor = first.listed
    if (unlisted !== null) {
      unlisted = null
      render()
    }
    current = listed.current
    if (CAMPAIGN !== null && CAMPAIGN === current) {
      window.location.replace('/')
      return
    }
    const showing = CAMPAIGN ?? current
    picker.replaceChildren(...campaigns.map((campaign) =>
      new Option(campaign.label, String(campaign.number), false, campaign.number === showing)))
    picker.hidden = campaigns.length === 0
    // The proposal the campaign shown opened from, and on the live page the campaign that opens next.
    const opened = campaigns.find((campaign) => campaign.number === showing)?.opened ?? null
    const told = [...(opened === null ? [] : [opened]), ...(CAMPAIGN === null ? listed.designs : [])]
    designed.textContent = told.join('\n')
    designed.hidden = told.length === 0
  } catch (error) {
    if (asked !== listings) return
    listedFor = null
    unlisted = error instanceof Error ? error.message : String(error)
    render()
  }
}

// The list is read again as it is opened: a campaign may have ended since.
picker.addEventListener('focus', () => void listCampaigns())
picker.addEventListener('change', () => window.location.assign(campaignPage(Number(picker.value), current)))

async function start() {
  try {
    const { limit } = await readLayout()
    // The page holds no edition yet, so the first read is of the one the worker serves.
    const total = (await readFrom(0, limit)) ?? 0
    state = deck(total)
    if (total > 0) await frameAt(total, limit)
  } catch (error) {
    misread = error instanceof Error ? error.message : String(error)
  }
  render()
  void show(state.at)
  void listCampaigns()
  if (CAMPAIGN !== null) return
  document.addEventListener('visibilitychange', followWhileSeen)
  followWhileSeen()
}

void start()
