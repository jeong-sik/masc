// The table's page (addons/trpg-table/screen/screen.mjs) in a fake browser:
// the test serves its reads, drives its stream, runs its animation frames and
// reads its canvas. Each test loads a copy of its own. The page draws the
// frame's text in #reader, so the frames here carry their edition and number
// as their only line. The words the canvas draws are kept for each draw.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { isDeepStrictEqual } from 'node:util'
import { SPEEDS, cssOf } from '../trpg-table/screen/play.mjs'

const PAGE = new URL('../trpg-table/screen/screen.mjs', import.meta.url)
/** The themes as the worker serves them. @type {import('../trpg-table/screen/play.mjs').Themes} */
const THEMES = JSON.parse(readFileSync(new URL('../trpg-table/screen/themes.json', import.meta.url), 'utf-8'))
/**
 * How the worker says the lines are laid out. The frames here write no wide letter.
 * @type {import('../trpg-table/screen/play.mjs').Layout}
 */
const LAYOUT = { columns: 78, wide: [], rule: '─', full: '█', empty: '░', picture: { width: 160, height: 90 }, limit: 100 }
/** The name the worker wrote into this page. */
const PAGE_NAME = 'this page'
/** How wide the fake canvas measures every letter. */
const LETTER_WIDTH = 7
const UNOPENED = 'UNOPENED'
/** What the worker tells of a die. The tray writes it once the die has landed; a tumbling die has none of it. */
const LANDED = 'd20 17 +2 = 19'
const CAME_OF = 'DC 12 success'
/** A log longer than two pages: the page reads its first and its last page when it opens. */
const LONG = 400
/** The campaign that opens next, as the server lists it when nothing opens from a design. */
const NO_DESIGN = /** @type {string[]} */ ([])
/**
 * What the server lists of the campaigns and of the one that opens next.
 * @typedef {{ total: number, current: number | null, designs: string[],
 *   campaigns: { number: number, label: string, opened: string | null }[] }} Listing
 */
/** A campaign as the server lists it, opened directly. */
function entry(/** @type {number} */ number, /** @type {string} */ label) {
  return { number, label, opened: /** @type {string | null} */ (null) }
}
/** What the page says when a draw fails because the browser gave it no canvas. */
const NO_CANVAS = 'the browser gives this page no canvas to draw on'

class Element {
  constructor(/** @type {string} */ id) {
    this.id = id
    this.textContent = ''
    this.title = ''
    this.value = ''
    this.max = ''
    this.disabled = false
    /** @type {Record<string, string>} */
    this.dataset = {}
    /** @type {Map<string, (event: object) => void>} */
    this.listeners = new Map()
    /** @type {object[]} */
    this.children = []
    this.hidden = false
  }

  setAttribute() {}

  append(/** @type {object[]} */ ...children) {
    this.children.push(...children)
  }

  replaceChildren(/** @type {object[]} */ ...children) {
    this.children = children
  }

  addEventListener(/** @type {string} */ name, /** @type {(event: object) => void} */ listener) {
    this.listeners.set(name, listener)
  }

  fire(/** @type {string} */ name) {
    this.listeners.get(name)?.({ target: this })
  }
}

/**
 * A frame of [edition], as the worker serves it. A frame from [diceFrom] on
 * carries a die its own line rolled. In a campaign that draws, every frame
 * shows the scene of round [round].
 */
function frame(/** @type {string} */ edition, /** @type {number} */ seq, theme = 'classic', diceFrom = Infinity,
  round = /** @type {number | null | undefined} */ (undefined)) {
  const dice = seq < diceFrom ? []
    : [{ sides: 20, value: 17, round: seq, seat: 'kiri', index: 0, told: [{ text: LANDED, ink: null }, { text: CAME_OF, ink: 'green' }] }]
  return { seq, at: seq, theme, language: 'en', lines: [{ text: `${edition}#${seq}`, ink: null }], dice,
    picture: round === undefined ? null : { round } }
}

/**
 * What the worker of a test serves.
 * What the server lists of the campaigns, whether that read fails or waits for the test to answer it,
 * and the query the page was opened with.
 * How many times the design slot changed, as the stream names it.
 * The round whose scene a campaign that draws shows in every frame, and what its picture came to.
 * @typedef {{ edition: string, total: number, theme?: string, diceFrom?: number,
 *   round?: number | null, pictured?: import('../trpg-table/screen/play.mjs').Pictured,
 *   layout?: import('../trpg-table/screen/play.mjs').Layout, search?: string, listFails?: boolean,
 *   holdLists?: boolean, listed?: number,
 *   campaigns?: Listing }} Served
 */
/**
 * A browser with one page in it, and the worker the page reads: the worker
 * serves [edition] with [total] lines until the test changes them. The page
 * is loaded, in a tab someone sees unless [seen] is false, and its reads are
 * left for the test to answer.
 */
async function load(/** @type {string} */ name, /** @type {Served} */ worker, motion = false, seen = true) {
  /** @type {{ url: string, resolve: (answer: object) => void, reject: (error: Error) => void }[]} */
  const reads = []
  /** @type {string[]} */
  const made = []
  /** @type {{ url: string, closed: boolean, emit: (name: string, data: object) => void }[]} */
  const streams = []
  let reloads = 0
  /** Where the page sent the tab. @type {string[]} */
  const went = []
  /** @type {string[][]} */
  const draws = []
  /** @type {string[]} */
  let words = []
  /** Every colour the canvas was told to draw in. @type {unknown[]} */
  const colours = []
  /** The colours the page was given around the canvas, by the names screen.css reads. @type {Record<string, string>} */
  const around = {}
  /** @type {((now: number) => void)[]} */
  let painting = []
  /**
   * Whether the browser answers the page's ask for a canvas with none. A real
   * browser gives a 2D canvas the same context every time: the switch stands
   * for any draw that throws.
   */
  let refused = false
  /** Where the canvas drew each picture it scaled up: left, top, width, height. @type {number[][]} */
  const images = []
  /** What the page painted on a picture's grid, call by call, with the colour it painted in. @type {unknown[][]} */
  const painted = []
  /** What the page told the console of. @type {unknown[]} */
  const logged = []
  /** @type {Map<string, Element>} */
  const elements = new Map()
  const ids = ['reader', 'status', 'where', 'deck', 'first', 'back', 'play', 'forward', 'live', 'scrub', 'speed',
    'campaign', 'design']
  for (const id of ids) elements.set(id, new Element(id))
  // The picker and the designs start hidden, as index.html writes them.
  for (const id of ['campaign', 'design']) /** @type {Element} */ (elements.get(id)).hidden = true
  // Drawing does nothing but keep the words; the frame drawn last around the canvas ends a draw.
  const context = new Proxy(/** @type {Record<string | symbol, unknown>} */ ({}), {
    get: (kept, key) => key in kept ? kept[key]
      : key === 'createRadialGradient' ? () => ({ addColorStop() {} })
        : key === 'fillText' ? (/** @type {unknown} */ text) => words.push(String(text))
          // Every letter is as wide as LETTER_WIDTH, so a test can count the letters a line holds.
          : key === 'measureText' ? (/** @type {unknown} */ text) => ({ width: Array.from(String(text)).length * LETTER_WIDTH })
          : key === 'drawImage' ? (/** @type {unknown} */ _grid, /** @type {number[]} */ ...at) => images.push(at)
          : key === 'strokeRect' ? (/** @type {number} */ x) => {
            if (x !== 2.5) return
            draws.push(words)
            words = []
          } : () => {},
    set: (kept, key, value) => {
      if (key === 'fillStyle' || key === 'strokeStyle') colours.push(value)
      kept[key] = value
      return true
    },
  })
  const canvas = Object.assign(new Element('screen'), { width: 0, height: 0, getContext: () => refused ? null : context })
  // A picture's grid keeps each call with the colour it paints in.
  const cells = new Proxy(/** @type {Record<string | symbol, unknown>} */ ({}), {
    get: (kept, key) => key in kept ? kept[key] : (/** @type {unknown[]} */ ...args) => {
      const colour = key === 'fillRect' || key === 'fill' ? kept.fillStyle : key === 'stroke' ? kept.strokeStyle : null
      painted.push([key, ...args, ...(colour === null ? [] : [colour])])
    },
    set: (kept, key, value) => {
      kept[key] = value
      // How a line ends is kept with the calls: a picture's lines end square.
      if (key === 'lineCap') painted.push([key, value])
      return true
    },
  })
  elements.set('screen', canvas)
  const later = (/** @type {() => void} */ run, /** @type {number} */ ms) => setTimeout(run, ms).unref()
  /** @type {(() => void)[]} */
  const seeing = []
  Object.assign(globalThis, {
    OffscreenCanvas: class {
      constructor(/** @type {number} */ width, /** @type {number} */ height) {
        Object.assign(this, { width, height })
      }

      getContext() {
        return cells
      }
    },
    HTMLInputElement: class extends Element {},
    HTMLSelectElement: class extends Element {},
    HTMLButtonElement: class extends Element {},
    Option: class {
      constructor(/** @type {string} */ text, /** @type {string} */ value, defaultSelected = false, selected = false) {
        Object.assign(this, { text, value }, selected ? { selected } : {})
      }
    },
    document: { getElementById: (/** @type {string} */ id) => elements.get(id) ?? null, documentElement: { lang: '' },
      title: '', visibilityState: seen ? 'visible' : 'hidden',
      body: { dataset: { page: PAGE_NAME }, style: {
        setProperty: (/** @type {string} */ name, /** @type {string} */ colour) => { around[name] = colour },
      } },
      addEventListener: (/** @type {string} */ name, /** @type {() => void} */ listener) => {
        if (name === 'visibilitychange') seeing.push(listener)
      } },
    // Reduced motion lands a die at once, unless the test wants to see it tumble.
    window: { matchMedia: () => ({ matches: !motion }), devicePixelRatio: 1, setTimeout: later, clearTimeout,
      location: { search: worker.search ?? '', reload: () => { reloads += 1 },
        assign: (/** @type {string} */ to) => { went.push(to) }, replace: (/** @type {string} */ to) => { went.push(to) } } },
    console: { ...console, error: (/** @type {unknown} */ error) => logged.push(error) },
    // The browser draws a frame of an animation when the test says so.
    requestAnimationFrame: (/** @type {(now: number) => void} */ run) => painting.push(run),
    fetch: (/** @type {string} */ url) => new Promise((resolve, reject) => {
      made.push(String(url))
      // The campaign list is answered at once from what the worker serves, unless the test holds it: a
      // test of the frames answers only their reads.
      if (String(url).startsWith('/api/campaigns') && !worker.holdLists) {
        if (worker.listFails) reject(new TypeError('Failed to fetch'))
        else resolve({ ok: true, json: async () => served(String(url)) })
        return
      }
      reads.push({ url: String(url), resolve, reject })
    }),
    EventSource: class {
      constructor(/** @type {string} */ url) {
        this.url = url
        this.closed = false
        /** @type {Map<string, (event: { data: string }) => void>} */
        this.listeners = new Map()
        streams.push(this)
      }

      close() {
        this.closed = true
      }

      addEventListener(/** @type {string} */ event, /** @type {(event: { data: string }) => void} */ listener) {
        this.listeners.set(event, listener)
      }

      emit(/** @type {string} */ event, /** @type {object} */ data) {
        this.listeners.get(event)?.({ data: JSON.stringify(data) })
      }
    },
  })
  const settle = async () => {
    for (let turn = 0; turn < 10; turn += 1) await new Promise((resolve) => setImmediate(resolve))
  }
  /** What the worker answers to [url] now. */
  const served = (/** @type {string} */ url) => {
    if (url === '/api/layout') return worker.layout ?? LAYOUT
    if (url === '/themes.json') return THEMES
    if (url.startsWith('/api/pictures')) return worker.pictured ?? { kind: 'drawing' }
    const query = new URL(url, 'http://127.0.0.1').searchParams
    if (url.startsWith('/api/campaigns')) {
      const listing = worker.campaigns ?? { total: 0, current: null, campaigns: [], designs: NO_DESIGN }
      const before = query.get('before')
      const below = listing.campaigns.filter((campaign) => before === null || campaign.number < Number(before))
      return { ...listing, campaigns: below.slice(0, Number(query.get('limit'))), listed: worker.listed ?? 0 }
    }
    const after = Number(query.get('after'))
    const last = Math.min(worker.total, after + Number(query.get('limit')))
    const frames = []
    for (let seq = after + 1; seq <= last; seq += 1) {
      frames.push(frame(worker.edition, seq, worker.theme, worker.diceFrom, worker.round))
    }
    return { edition: worker.edition, total: worker.total, frames, unopened: [{ text: UNOPENED, ink: null }] }
  }
  const page = {
    reads,
    made,
    worker,
    canvas: () => elements.get('reader')?.textContent,
    /** The choices of the speed, as a person reads them and as the page does. */
    speeds: () => elements.get('speed')?.children.map((option) => ({ ...option })),
    /** The canvas in its own pixels. */
    width: () => canvas.width,
    deck: () => elements.get('where')?.textContent,
    status: () => elements.get('status')?.textContent,
    colours,
    images,
    painted,
    /** The theme the page around the canvas is dressed in. */
    theme: () => Object.keys(THEMES.themes).find((name) => isDeepStrictEqual(cssOf(THEMES.themes[name]), around)),
    /** The words of the last draw. */
    drawn: () => draws[draws.length - 1] ?? [],
    /** Frames read from the worker so far, counted by their requests. */
    framesRead: () => made.filter((url) => url.startsWith('/api/frames')).length,
    /** The browser draws one frame of each animation, [ms] from now. */
    animate: async (ms = 0) => {
      const due = painting
      painting = []
      for (const run of due) run(performance.now() + ms)
      await settle()
    },
    stream: () => streams[streams.length - 1],
    reloads: () => reloads,
    went,
    /** What the page says of the designs, line by line, or null while it is hidden. */
    designs: () => {
      const shown = /** @type {Element} */ (elements.get('design'))
      return shown.hidden ? null : shown.textContent.split('\n')
    },
    /** The campaigns the picker offers, and whether it shows. */
    picker: () => {
      const picker = /** @type {Element} */ (elements.get('campaign'))
      return { hidden: picker.hidden, options: picker.children.map((option) => ({ ...option })) }
    },
    pick: async (/** @type {string} */ value) => {
      const picker = /** @type {Element} */ (elements.get('campaign'))
      picker.value = value
      picker.fire('change')
      await settle()
    },
    /** Every draw of the canvas so far. */
    drawCount: () => draws.length,
    logged,
    /** The browser stops giving the page a canvas to draw on, or gives it one again. */
    refuseCanvas: (/** @type {boolean} */ refuses) => { refused = refuses },
    /** The browser gives back the canvas it lost, blank. */
    restoreCanvas: async () => {
      canvas.fire('contextrestored')
      await settle()
    },
    /** The tab goes into the background, or comes back to the front. */
    look: async (/** @type {'hidden' | 'visible'} */ state) => {
      globalThis.document.visibilityState = state
      for (const listener of seeing) listener()
      await settle()
    },
    settle,
    /** Answers the read at [index] with [body], or with what the worker serves now. */
    answer: async (/** @type {number} */ index = 0, /** @type {object | undefined} */ body = undefined) => {
      const [read] = reads.splice(index, 1)
      read.resolve({ ok: true, json: async () => body ?? served(read.url) })
      await settle()
    },
    /** The worker refuses the read at [index] with [status], saying why. */
    refuse: async (/** @type {number} */ index, /** @type {string} */ problem, status = 500) => {
      const [read] = reads.splice(index, 1)
      read.resolve({ ok: false, status, json: async () => ({ problem }) })
      await settle()
    },
    fail: async (/** @type {number} */ index = 0) => {
      const [read] = reads.splice(index, 1)
      read.reject(new TypeError('Failed to fetch'))
      await settle()
    },
    answerAll: async () => {
      while (reads.length > 0) await page.answer()
    },
    /** A message of the stream, then the page's answer to it. */
    hear: async (/** @type {string} */ event, /** @type {object} */ data) => {
      page.stream().emit(event, data)
      await settle()
    },
    /** The stream names [edition], its lines, and the page that its worker serves. */
    named: async (/** @type {string} */ edition, /** @type {number} */ total, served = PAGE_NAME) => {
      await page.hear('table', { edition, total, page: served, listed: page.worker.listed ?? 0 })
    },
    seek: async (/** @type {number} */ seq) => {
      const scrub = /** @type {Element} */ (elements.get('scrub'))
      scrub.value = String(seq)
      scrub.fire('input')
      await settle()
    },
    press: async (/** @type {string} */ button) => {
      elements.get(button)?.fire('click')
      await settle()
    },
  }
  await import(`${PAGE.href}?${name}`)
  await settle()
  return page
}

/** A page that has read the worker and heard the stream name the edition. */
async function open(/** @type {string} */ name, /** @type {Served} */ worker, motion = false) {
  const page = await load(name, worker, motion)
  await page.answerAll()
  await page.named(worker.edition, worker.total)
  return page
}

test('a read of another edition is not kept, and the stream starts the page over on another', async () => {
  const page = await open('editions', { edition: 'A.0', total: LONG })
  assert.equal(page.canvas(), `A.0#${LONG}`)
  await page.seek(120)
  assert.deepEqual(page.reads.map((read) => read.url), ['/api/frames?after=100&limit=100'])
  // The worker answered that read from its old log, and the log was replaced before the answer came.
  const old = { edition: 'A.0', total: LONG, frames: [frame('A.0', 120)], unopened: [] }
  Object.assign(page.worker, { edition: 'B.0', total: 500 })
  await page.named('B.0', 500)
  // A replay keeps its place in the new frames, and reads it again.
  assert.equal(page.reads.length, 2)
  await page.answer(1)
  assert.equal(page.canvas(), 'B.0#120')
  assert.match(page.deck() ?? '', /^Frame 120 \/ 500 · /)
  await page.answer(0, old)
  assert.equal(page.canvas(), 'B.0#120')
  // The frames around it came with the new read; none of the old log's was kept.
  await page.seek(121)
  assert.deepEqual([page.canvas(), page.reads.length], ['B.0#121', 0])
  await page.seek(120)
  assert.deepEqual([page.canvas(), page.reads.length], ['B.0#120', 0])
  // The frames held of the old log were dropped: an early frame is read again.
  await page.seek(50)
  assert.deepEqual(page.reads.map((read) => read.url), ['/api/frames?after=0&limit=100'])
  await page.answer()
  assert.equal(page.canvas(), 'B.0#50')
})

test('a tab open while another package took the worker over loads itself again', async () => {
  const page = await open('another-page', { edition: 'A.0', total: 3 })
  Object.assign(page.worker, { edition: 'B.0', total: 4, theme: 'garden' })
  await page.named('B.0', 4, 'another page')
  // The shapes of the other package are not this page's to read: it reads nothing more before it is loaded.
  assert.deepEqual([page.reloads(), page.stream().closed, page.reads.length, page.canvas()], [1, true, 0, 'A.0#3'])
})

test('a read that fails leaves the frame on the canvas, and the next move reads again', async () => {
  const page = await open('failed-read', { edition: 'A.0', total: LONG })
  await page.seek(120)
  await page.fail()
  assert.deepEqual([page.canvas(), page.status()], [`A.0#${LONG}`, 'Failed to fetch'])
  assert.match(page.deck() ?? '', /^Frame 120 \/ 400/)
  await page.seek(121)
  await page.answer()
  // The read that worked clears the one that failed, and brought the frames around.
  assert.deepEqual([page.canvas(), page.status()], ['A.0#121', 'Replay'])
  await page.seek(120)
  assert.deepEqual([page.canvas(), page.reads.length], ['A.0#120', 0])
})

test('a failed read is said until a read works or the stream names the edition, and a problem of the log over it',
  async () => {
    const page = await open('said', { edition: 'A.0', total: LONG })
    await page.seek(120)
    await page.refuse(0, 'line 9 of log.jsonl is not JSON')
    assert.equal(page.status(), 'line 9 of log.jsonl is not JSON')
    await page.hear('error', {})
    assert.equal(page.status(), 'Reconnecting')
    await page.hear('open', {})
    assert.equal(page.status(), 'line 9 of log.jsonl is not JSON')
    await page.hear('problem', { problem: 'line 2 of log.jsonl is not JSON' })
    assert.equal(page.status(), 'line 2 of log.jsonl is not JSON')
    // The stream names the edition again: neither is said any more, and the frame is read again.
    await page.named('A.0', LONG)
    assert.deepEqual([page.status(), page.reads.map((read) => read.url)],
      ['Replay', ['/api/frames?after=100&limit=100']])
    await page.answer()
    assert.equal(page.canvas(), 'A.0#120')
  })

test('a failed read of another edition leaves nothing of the old log on the canvas', async () => {
  const page = await open('failed-rebase', { edition: 'A.0', total: 3, theme: 'space' })
  assert.deepEqual([page.canvas(), page.theme()], ['A.0#3', 'space'])
  Object.assign(page.worker, { edition: 'B.0', total: 2, theme: 'classic' })
  await page.named('B.0', 2)
  await page.fail()
  assert.deepEqual([page.canvas(), page.theme(), page.status()], ['', THEMES.default, 'Failed to fetch'])
  // The next frame of the stream is drawn, and the failure goes.
  await page.hear('frame', frame('B.0', 3))
  assert.deepEqual([page.canvas(), page.status()], ['B.0#3', ''])
})

test('a frame the stream brings is drawn while a read of it is out', async () => {
  const page = await open('held', { edition: 'A.0', total: 59 })
  // The worker started again on a log one line longer: the stream names it and sends its newest frame.
  Object.assign(page.worker, { edition: 'B.0', total: 60 })
  await page.named('B.0', 60)
  assert.deepEqual(page.reads.map((read) => read.url), ['/api/frames?after=0&limit=100'])
  await page.hear('frame', frame('B.0', 60))
  assert.equal(page.canvas(), 'B.0#60')
  await page.fail()
  assert.deepEqual([page.canvas(), page.status()], ['B.0#60', ''])
})

test('frames are read a page at a time, however the deck moves while the read of their page is out', async () => {
  const page = await open('one-read', { edition: 'A.0', total: LONG })
  await page.seek(120)
  await page.seek(121)
  await page.seek(120)
  // New lines come in during the replay, and the slider is dragged over frames the page does not hold.
  for (let seq = LONG + 1; seq <= LONG + 50; seq += 1) await page.hear('frame', frame('A.0', seq))
  for (let seq = 150; seq >= 101; seq -= 1) await page.seek(seq)
  assert.deepEqual(page.reads.map((read) => read.url), ['/api/frames?after=100&limit=100'])
  await page.answer()
  assert.deepEqual([page.canvas(), page.reads.length], ['A.0#101', 0])
  assert.match(page.deck() ?? '', /^Frame 101 \/ 450/)
})

test('dragging the slider back over a page the page does not hold reads that page once', async () => {
  const page = await open('backward', { edition: 'A.0', total: LONG })
  // The page holds the first and the last page of the log.
  assert.equal(page.framesRead(), 2)
  for (let seq = LONG - 1; seq >= 250; seq -= 1) await page.seek(seq)
  assert.deepEqual(page.reads.map((read) => read.url), ['/api/frames?after=200&limit=100'])
  await page.answer()
  assert.deepEqual([page.canvas(), page.framesRead()], ['A.0#250', 3])
})

test('a read that comes back after the deck moved on draws nothing', async () => {
  const page = await open('moved-on', { edition: 'A.0', total: LONG })
  await page.seek(110)
  // Frame 20 came with the first read, so the canvas shows it while the read for 110 is out.
  await page.seek(20)
  assert.equal(page.canvas(), 'A.0#20')
  await page.answer()
  assert.equal(page.canvas(), 'A.0#20')
  assert.match(page.deck() ?? '', /^Frame 20 \/ 400/)
})

test('a read is made again only for the frame the deck is on, and not for a log the stream has not named', async () => {
  const page = await open('no-more', { edition: 'A.0', total: LONG })
  await page.seek(120)
  await page.seek(121)
  await page.seek(20)
  // The read for 120 and 121 comes back without them, as if answered before the log had them.
  // The deck has moved on, so neither is read again.
  await page.answer(0, { edition: 'A.0', total: 100, frames: [], unopened: [] })
  assert.deepEqual([page.canvas(), page.reads.length], ['A.0#20', 0])
  // The worker serves another log, which the stream has not named yet.
  Object.assign(page.worker, { edition: 'B.0', total: 500 })
  await page.seek(150)
  await page.seek(151)
  await page.seek(150)
  await page.answer()
  assert.deepEqual([page.canvas(), page.reads.length, page.framesRead()], ['A.0#20', 0, 4])
})

test('a read answered before the log had the frame is made once more', async () => {
  const page = await open('grown', { edition: 'A.0', total: 100 })
  // The stream came back after the log grew, and sent only the newest frame's count.
  Object.assign(page.worker, { total: 150 })
  await page.named('A.0', 150)
  assert.deepEqual(page.reads.map((read) => read.url), ['/api/frames?after=100&limit=100'])
  await page.answer(0, { edition: 'A.0', total: 100, frames: [], unopened: [] })
  assert.deepEqual(page.reads.map((read) => read.url), ['/api/frames?after=100&limit=100'])
  await page.answer()
  assert.equal(page.canvas(), 'A.0#150')
})

/** A page whose die of frame 100 is tumbling. Frame 101 is on a page it does not hold. */
async function rolling(/** @type {string} */ name) {
  const page = await open(name, { edition: 'A.0', total: LONG, diceFrom: 100 }, true)
  await page.seek(99)
  await page.press('forward')
  await page.animate()
  // The tumbling die is labelled with its seat and its sides, and tells nothing yet.
  assert.deepEqual([page.canvas(), page.drawn().includes('kiri d20'), page.drawn().includes(LANDED)],
    ['A.0#100', true, false])
  return page
}

test('a frame whose roll was cut off before it drew rolls when the deck comes back to it', async () => {
  const page = await open('cut-before-drawn', { edition: 'A.0', total: LONG, diceFrom: 99 }, true)
  await page.seek(98)
  await page.press('forward')
  await page.animate()
  // 100 is held, and its roll is cut off before it draws by a move to 101, which is on a page the page does not hold.
  await page.press('forward')
  await page.press('forward')
  await page.animate()
  await page.fail()
  // The die of 99 landed, and 100 was never on the canvas: going back to 100 is one frame forward from 99.
  assert.deepEqual([page.canvas(), page.drawn().includes(LANDED), page.status()], ['A.0#99', true, 'Failed to fetch'])
  await page.press('back')
  await page.animate()
  assert.deepEqual([page.canvas(), page.drawn().includes(LANDED)], ['A.0#100', false])
})

test('two frames forward before the browser draws: the second rolls, and the next frame rolls on from it', async () => {
  const page = await open('two-steps', { edition: 'A.0', total: LONG, diceFrom: 49 }, true)
  await page.seek(48)
  await page.press('forward')
  await page.press('forward')
  // The roll of 49 lands under the roll of 50, drawn in the same animation frame after it.
  await page.animate()
  assert.deepEqual([page.canvas(), page.drawn().includes(LANDED)], ['A.0#50', false])
  await page.press('forward')
  await page.animate()
  assert.deepEqual([page.canvas(), page.drawn().includes(LANDED)], ['A.0#51', false])
})

test('a draw the canvas does not take is said, and the next move draws the frame again', async () => {
  const page = await open('draw-refused', { edition: 'A.0', total: 3 })
  page.refuseCanvas(true)
  await page.hear('frame', frame('A.0', 4))
  assert.deepEqual([page.canvas(), page.status()], ['A.0#3', NO_CANVAS])
  assert.match(page.deck() ?? '', /^Frame 4 \/ 4/)
  // The console keeps the error itself.
  assert.deepEqual(page.logged.map((error) => error instanceof Error && error.message), [NO_CANVAS])
  page.refuseCanvas(false)
  // The stream names the edition again, which moves the deck to the frame it is on.
  await page.named('A.0', 4)
  assert.deepEqual([page.canvas(), page.status()], ['A.0#4', ''])
})

test('a roll the canvas stops taking ends, is said, and its die lands when the next move draws the frame', async () => {
  const page = await rolling('roll-refused')
  page.refuseCanvas(true)
  await page.animate(50)
  assert.deepEqual([page.canvas(), page.status()], ['A.0#100', NO_CANVAS])
  page.refuseCanvas(false)
  // The roll asked the browser for no more frames.
  await page.animate(2000)
  assert.equal(page.drawn().includes(LANDED), false)
  await page.named('A.0', LONG)
  assert.deepEqual([page.canvas(), page.status(), page.drawn().slice(-2)], ['A.0#100', 'Replay', [LANDED, CAME_OF]])
})

test('the landing of a roll a newer frame cut off is said when it fails, and the newer frame drawn clears it',
  async () => {
    const page = await rolling('landing-refused')
    // 101 is on a page the page does not hold: the roll of 100 lands while the read is out.
    await page.press('forward')
    page.refuseCanvas(true)
    await page.animate()
    assert.deepEqual([page.canvas(), page.status()], ['A.0#100', NO_CANVAS])
    page.refuseCanvas(false)
    // 101 rolls its own die from the next animation frame on.
    await page.answer()
    await page.animate(2000)
    assert.deepEqual([page.canvas(), page.status(), page.drawn().includes(LANDED)], ['A.0#101', 'Replay', true])
  })

test('a failed read is what is said when the blank canvas cannot be drawn either', async () => {
  const page = await open('blank-refused', { edition: 'A.0', total: 3 })
  Object.assign(page.worker, { edition: 'B.0', total: 2 })
  page.refuseCanvas(true)
  await page.named('B.0', 2)
  await page.fail()
  assert.equal(page.status(), 'Failed to fetch')
  page.refuseCanvas(false)
  await page.hear('frame', frame('B.0', 3))
  assert.deepEqual([page.canvas(), page.status()], ['B.0#3', ''])
})

test('a canvas the browser gives back blank shows the frame the deck is on again', async () => {
  const page = await open('restored', { edition: 'A.0', total: 3 })
  const before = page.drawCount()
  await page.restoreCanvas()
  assert.deepEqual([page.drawCount(), page.canvas(), page.reads.length], [before + 1, 'A.0#3', 0])
})

test('a die cut off mid-roll lands on what the log says', async () => {
  const page = await rolling('roll')
  await page.press('forward')
  await page.fail()
  assert.deepEqual([page.canvas(), page.status(), page.drawn().includes(LANDED)], ['A.0#100', 'Failed to fetch', false])
  await page.animate()
  assert.deepEqual([page.canvas(), page.drawn().slice(-2)], ['A.0#100', [LANDED, CAME_OF]])
})

test('a roll of a log the stream dropped does not draw over the frame of the new one', async () => {
  const page = await rolling('stale-roll')
  Object.assign(page.worker, { edition: 'B.0', total: 500, theme: 'space' })
  await page.named('B.0', 500)
  await page.answer()
  assert.deepEqual([page.canvas(), page.theme()], ['B.0#100', 'space'])
  await page.animate()
  assert.deepEqual([page.canvas(), page.theme()], ['B.0#100', 'space'])
})

test('a die of a dropped log lands, and goes when the read answers with yet another log', async () => {
  const page = await rolling('dropped-roll')
  Object.assign(page.worker, { edition: 'B.0', total: 500 })
  await page.named('B.0', 500)
  await page.animate()
  assert.deepEqual([page.canvas(), page.drawn().includes(LANDED)], ['A.0#100', true])
  Object.assign(page.worker, { edition: 'C.0', total: 600, theme: 'space' })
  await page.answer()
  assert.deepEqual([page.canvas(), page.theme()], ['', THEMES.default])
})

test('every theme is drawn in its own colours, inside the canvas and around it, and the themes are read once', async () => {
  const page = await open('themes', { edition: 'A.0', total: 1 })
  let seq = 1
  for (const [name, theme] of Object.entries(THEMES.themes)) {
    seq += 1
    page.colours.length = 0
    const [won] = frame('A.0', seq, name, 0).dice
    // A rule, a bar of hit points, a line in each ink, and a die that won and one that lost.
    const lines = [{ text: '── party ──', ink: 'grey' }, { text: '██░░', ink: null },
      ...Object.keys(theme.inks).map((ink) => ({ text: ink, ink }))]
    const lost = { ...won, seat: 'brin', told: [{ text: 'd20 3 +0 = 3', ink: null }, { text: 'DC 12 failure', ink: 'red' }] }
    await page.hear('frame', { ...frame('A.0', seq, name), lines, dice: [won, lost] })
    assert.deepEqual([page.status(), page.theme(), page.canvas()], ['', name, lines.map((line) => line.text).join('\n')])
    // The glow of a torch is no colour of the file: it is the only thing drawn in a gradient.
    const used = new Set(page.colours.filter((colour) => typeof colour !== 'object'))
    const own = new Set([theme.paper, theme.bar, ...Object.values(theme.inks), ...Object.values(theme.die)])
    assert.deepEqual([...used].sort(), [...own].sort(), name)
  }
  assert.equal(page.made.filter((url) => url === '/themes.json').length, 1)
})

test('a frame under a theme or in an ink the page does not know is said, and the canvas keeps what it shows', async () => {
  const page = await open('unknown', { edition: 'A.0', total: 3 })
  await page.hear('frame', frame('A.0', 4, 'garden'))
  assert.deepEqual([page.canvas(), page.status()], ['A.0#3', 'this page knows no theme garden: reload the page'])
  assert.match(page.deck() ?? '', /^Frame 4 \/ 4/)
  await page.hear('frame', { ...frame('A.0', 5), lines: [{ text: 'odd', ink: 'teal' }] })
  assert.deepEqual([page.canvas(), page.status()], ['A.0#3', 'this page knows no ink teal: reload the page'])
  const [die] = frame('A.0', 6, 'classic', 0).dice
  await page.hear('frame', { ...frame('A.0', 6), dice: [{ ...die, told: [{ text: 'odd', ink: 'pink' }] }] })
  assert.deepEqual([page.canvas(), page.status()], ['A.0#3', 'this page knows no ink pink: reload the page'])
  // A frame the page knows is drawn, and nothing is said any more.
  await page.hear('frame', frame('A.0', 7, 'space'))
  assert.deepEqual([page.canvas(), page.status(), page.theme()], ['A.0#7', '', 'space'])
  // Nothing of a dropped log stays on the canvas, whatever the new one is played under.
  Object.assign(page.worker, { edition: 'B.0', total: 2, theme: 'garden' })
  await page.named('B.0', 2)
  await page.answerAll()
  assert.deepEqual([page.canvas(), page.theme(), page.status()],
    ['', THEMES.default, 'this page knows no theme garden: reload the page'])
})

test('the deck offers every speed it can play at', async () => {
  const page = await open('speeds', { edition: 'A.0', total: 1 })
  assert.deepEqual(page.speeds(), SPEEDS.map((times) => ({ text: `${times}×`, value: String(times) })))
})

test('the page lays the lines out and reads the log as the worker says', async () => {
  const layout = { ...LAYOUT, columns: 40, limit: 10 }
  const page = await open('layout', { edition: 'A.0', total: 25, layout })
  // Forty columns of ten pixels, and one more on either side.
  assert.equal(page.width(), 420)
  assert.deepEqual(page.made.filter((url) => url.startsWith('/api/frames')),
    ['/api/frames?after=0&limit=10', '/api/frames?after=20&limit=10'])
  await page.seek(11)
  assert.deepEqual(page.reads.map((read) => read.url), ['/api/frames?after=10&limit=10'])
  await page.answer()
  await page.seek(20)
  assert.deepEqual([page.canvas(), page.reads.length], ['A.0#20', 0])
  // The letters of a rule and of a bar are drawn, not written. This theme has a rule of its own to write.
  await page.hear('frame', { ...frame('A.0', 26, 'sea'), lines: [{ text: 'a─█░b', ink: null }] })
  await page.press('live')
  assert.deepEqual(page.drawn(), ['a', THEMES.themes.sea.frame, 'b'])
  // Which letters these are is the worker's to say.
  const other = await open('letters-of-its-own', { edition: 'A.0', total: 1, layout: { ...LAYOUT, rule: '=', full: '+', empty: '-' } })
  await other.hear('frame', { ...frame('A.0', 2, 'sea'), lines: [{ text: 'a=+-b─', ink: null }] })
  assert.deepEqual(other.drawn(), ['a', THEMES.themes.sea.frame, 'b', '─'])
})

test('the page draws nothing before it has the layout and the themes, and reads each until a read works', async () => {
  const page = await load('letters', { edition: 'A.0', total: 3 })
  assert.deepEqual(page.reads.map((read) => read.url), ['/api/layout'])
  await page.fail()
  assert.deepEqual([page.canvas(), page.status()], ['', 'Failed to fetch'])
  await page.named('A.0', 3)
  assert.equal(page.canvas(), '')
  await page.answer()
  // The campaign list is read once the layout is: it pages by the layout's limit.
  assert.deepEqual(page.reads.map((read) => read.url), ['/themes.json'])
  // The stream naming its first edition lists them again.
  assert.deepEqual(new Set(page.made.filter((url) => url.startsWith('/api/campaigns'))),
    new Set(['/api/campaigns?limit=100']))
  await page.refuse(0, 'not from this screen')
  assert.deepEqual([page.canvas(), page.status(), page.drawn()], ['', 'not from this screen', []])
  await page.named('A.0', 3)
  await page.answerAll()
  assert.deepEqual([page.canvas(), page.status()], ['A.0#3', ''])
  for (const path of ['/api/layout', '/themes.json']) assert.equal(page.made.filter((url) => url === path).length, 2, path)
})

test('an empty log whose first read failed shows the unopened table once a read works', async () => {
  const page = await load('unopened', { edition: 'A.0', total: 0 })
  await page.answer()
  await page.fail()
  assert.deepEqual([page.canvas(), page.status()], ['', 'Failed to fetch'])
  await page.named('A.0', 0)
  await page.answerAll()
  assert.deepEqual([page.canvas(), page.status()], [UNOPENED, 'No campaign is open yet'])
  // The read made again when the first failed served both the page and the stream's naming.
  assert.equal(page.made.filter((url) => url.startsWith('/api/frames')).length, 2)
})

test('a problem the stream named goes when the stream names the edition again', async () => {
  const page = await open('problem', { edition: 'A.0', total: 3 })
  await page.hear('problem', { problem: 'line 2 of log.jsonl is not JSON' })
  assert.equal(page.status(), 'line 2 of log.jsonl is not JSON')
  await page.named('A.0', 3)
  assert.deepEqual([page.status(), page.canvas(), page.reads.length], ['', 'A.0#3', 0])
})

test('a replay playing over a log that is deleted stops, and the page shows the unopened table', async () => {
  const page = await open('deleted', { edition: 'A.0', total: 150 })
  await page.seek(20)
  await page.press('play')
  assert.equal(page.canvas(), 'A.0#20')
  Object.assign(page.worker, { edition: 'B.0', total: 0 })
  await page.named('B.0', 0)
  assert.deepEqual([page.canvas(), page.status(), page.reads.length], [UNOPENED, 'No campaign is open yet', 0])
  assert.equal(globalThis.document.body.dataset.mode, 'live')
})

test('a tab no one sees holds no stream, and follows from the frames it holds when it is seen again', async () => {
  const page = await open('hidden', { edition: 'A.0', total: 3 })
  const before = page.stream()
  await page.look('hidden')
  assert.deepEqual([before.closed, page.status()], [true, 'Reconnecting'])
  // The worker wrote two lines while no one saw the tab.
  Object.assign(page.worker, { total: 5 })
  await page.look('visible')
  assert.notEqual(page.stream(), before)
  assert.deepEqual([page.stream().url, page.stream().closed], ['/api/live?after=3', false])
  await page.named('A.0', 5)
  await page.answerAll()
  assert.deepEqual([page.canvas(), page.status()], ['A.0#5', ''])
})

test('a page opened in a tab no one sees reads its frames, and follows once it is seen', async () => {
  const page = await load('opened-hidden', { edition: 'A.0', total: 3 }, false, false)
  await page.answerAll()
  assert.deepEqual([page.canvas(), page.stream()], ['A.0#3', undefined])
  await page.look('visible')
  assert.equal(page.stream().url, '/api/live?after=3')
})

/** Two campaigns, as the server lists them: the second is being played. */
const TWO = { total: 2, current: 2, campaigns: [entry(2, '2 · being played'),
  entry(1, '1 · Stopped by the operator · Score 20')], designs: NO_DESIGN }

test('the picker lists the campaigns, the one being played chosen, and opens the page of the one picked', async () => {
  const page = await open('picker', { edition: 'A.0', total: 3, campaigns: TWO })
  assert.deepEqual(page.picker(), { hidden: false, options: [
    { text: '2 · being played', value: '2', selected: true },
    { text: '1 · Stopped by the operator · Score 20', value: '1' }] })
  await page.pick('1')
  await page.pick('2')
  assert.deepEqual(page.went, ['/?campaign=1', '/'])
})

test('a table with no campaign shows no picker', async () => {
  const page = await open('no picker', { edition: 'A.0', total: 0 })
  assert.deepEqual(page.picker(), { hidden: true, options: [] })
  assert.equal(page.made.filter((url) => url.startsWith('/api/campaigns')).length, 1)
})

test('the page of an ended campaign reads its frames, follows no stream, and goes live at the last campaign', async () => {
  const page = await load('ended', { edition: 'A.0.c1', total: 3, search: '?campaign=1', campaigns: TWO })
  await page.answerAll()
  assert.deepEqual(page.made.filter((url) => url.startsWith('/api/frames')),
    ['/api/frames?after=0&limit=100&campaign=1'])
  assert.equal(page.stream(), undefined)
  assert.deepEqual([page.canvas(), page.status()], ['A.0.c1#3', 'Campaign 1'])
  assert.equal(page.picker().options.find((option) => option.value === '1')?.selected, true)
  await page.press('live')
  assert.deepEqual(page.went, ['/'])
})

test('the page of the campaign opened last moves to the page that follows it', async () => {
  const page = await load('last', { edition: 'A.0', total: 3, search: '?campaign=2', campaigns: TWO })
  await page.answerAll()
  assert.deepEqual(page.went, ['/'])
})

test('the page of an ended campaign loads anew when its worker serves another edition', async () => {
  const page = await load('restarted', { edition: 'A.0.c1', total: LONG, search: '?campaign=1', campaigns: TWO })
  await page.answerAll()
  assert.equal(page.canvas(), `A.0.c1#${LONG}`)
  // The worker started again: the frames it serves of campaign 1 are an edition of their own.
  page.worker.edition = 'B.0.c1'
  await page.seek(120)
  await page.answerAll()
  assert.deepEqual([page.reloads(), page.canvas()], [1, `A.0.c1#${LONG}`])
})

test('a tab opened before the first campaign shows the picker once the stream names a campaign', async () => {
  const page = await open('before', { edition: 'A.0', total: 0 })
  assert.deepEqual(page.picker(), { hidden: true, options: [] })
  page.worker.campaigns = { total: 1, current: 1, campaigns: [entry(1, '1 · being played')], designs: NO_DESIGN }
  Object.assign(page.worker, { edition: 'A.1', total: 1 })
  await page.named('A.1', 1)
  assert.deepEqual(page.picker(), { hidden: false, options: [{ text: '1 · being played', value: '1', selected: true }] })
})

test('a list that failed is read again once the stream names another edition', async () => {
  const page = await open('list fails', { edition: 'A.0', total: 3, campaigns: TWO, listFails: true })
  assert.equal(page.picker().hidden, true)
  page.worker.listFails = false
  // Campaign 3 opened: the picker lists it, chosen, and a pick of 2 goes to its page.
  page.worker.campaigns = { ...TWO, total: 3, current: 3, campaigns: [entry(3, '3 · being played'), ...TWO.campaigns] }
  Object.assign(page.worker, { edition: 'A.3', total: 1 })
  await page.named('A.3', 1)
  assert.deepEqual(page.picker().options.map((option) => [option.value, option.selected ?? false]),
    [['3', true], ['2', false], ['1', false]])
  await page.pick('2')
  assert.deepEqual(page.went, ['/?campaign=2'])
})

test('a list that comes after a later one was asked for is dropped', async () => {
  const page = await open('crossed', { edition: 'A.0', total: 3, campaigns: TWO })
  const three = { ...TWO, total: 3, current: 3, campaigns: [entry(3, '3 · being played'), ...TWO.campaigns] }
  // Two editions are named before either list comes back; the later list is answered first.
  page.worker.holdLists = true
  await page.named('A.1', 3)
  await page.named('A.2', 3)
  const lists = () => page.reads.flatMap((read, index) => read.url.startsWith('/api/campaigns') ? [index] : [])
  assert.equal(lists().length, 2)
  await page.answer(lists()[1], three)
  await page.answer(lists()[0], TWO)
  assert.deepEqual(page.picker().options.map((option) => option.value), ['3', '2', '1'])
})

test('the picker lists every campaign, a page of the list at a time', async () => {
  const campaigns = Array.from({ length: 150 }, (_, index) => entry(150 - index, `${150 - index}`))
  const page = await load('many', { edition: 'A.0.c20', total: 3, search: '?campaign=20',
    campaigns: { total: 150, current: 150, campaigns, designs: NO_DESIGN } })
  await page.answerAll()
  assert.deepEqual(page.made.filter((url) => url.startsWith('/api/campaigns')),
    ['/api/campaigns?limit=100', '/api/campaigns?before=51&limit=100'])
  const options = page.picker().options
  assert.deepEqual([options.length, options.find((option) => option.selected)?.value], [150, '20'])
})

/** What the server words of campaign 3, the next to open, as screen.next_designs says it. */
const WAITING = ['Next campaign 3 · waiting for a design']
const PROPOSED = ['Next campaign 3', 'proposal 3-2 · goal 6 danger 4 · DC 10~15 · danger 4 after a note',
  'note 3-1 · danger as long as the last campaign']

test('the page says the proposal its campaign opened from and the ones for the next, and reads them again as the stream says',
  async () => {
    const opened = { ...TWO, campaigns: [{ ...entry(2, '2 (proposal 2-1) · being played'), opened: 'proposal 2-1 · danger 5' },
      TWO.campaigns[1]] }
    const page = await open('designs', { edition: 'A.0', total: 3, campaigns: opened })
    assert.deepEqual(page.designs(), ['proposal 2-1 · danger 5'])
    // Campaign 2 ended asking for a design: the table waits for one until the designer proposes.
    page.worker.campaigns = { ...opened, designs: WAITING }
    page.worker.listed = 1
    await page.hear('list', { listed: 1 })
    assert.deepEqual(page.designs(), ['proposal 2-1 · danger 5', ...WAITING])
    const lists = () => page.made.filter((url) => url.startsWith('/api/campaigns')).length
    const read = lists()
    // A stream that starts again names the same edition and count: nothing changed, so nothing is read.
    await page.named('A.0', 3)
    assert.equal(lists(), read)
    // The designer proposed while the stream was away: the stream that starts again names another count.
    page.worker.campaigns = { ...opened, designs: PROPOSED }
    page.worker.listed = 2
    await page.named('A.0', 3)
    assert.deepEqual(page.designs(), ['proposal 2-1 · danger 5', ...PROPOSED])
    await page.hear('list', { listed: 2 })
    assert.equal(lists(), read + 1)
    // The worker started again: its count starts again too, and only the new edition's count is compared.
    page.worker.listed = 1
    Object.assign(page.worker, { edition: 'B.0', total: 3 })
    await page.named('B.0', 3)
    assert.equal(lists(), read + 2)
    page.worker.campaigns = { ...opened, designs: WAITING }
    await page.hear('list', { listed: 2 })
    assert.equal(lists(), read + 3)
    assert.deepEqual(page.designs(), ['proposal 2-1 · danger 5', ...WAITING])
  })

test('a list the page failed to read is read again when the stream next names the same count', async () => {
  const page = await open('relist', { edition: 'A.0', total: 3, campaigns: TWO })
  const lists = () => page.made.filter((url) => url.startsWith('/api/campaigns')).length
  page.worker.listed = 1
  page.worker.listFails = true
  await page.hear('list', { listed: 1 })
  const failed = lists()
  page.worker.listFails = false
  page.worker.campaigns = { ...TWO, designs: WAITING }
  await page.hear('list', { listed: 1 })
  assert.equal(lists(), failed + 1)
  assert.deepEqual(page.designs(), WAITING)
  // Read once at that count, the same count reads nothing more.
  await page.hear('list', { listed: 1 })
  assert.equal(lists(), failed + 1)
})

test('a list that failed is said until a read of it works, and a frame read that failed is said over it', async () => {
  const page = await open('list said', { edition: 'A.0', total: LONG, campaigns: TWO })
  page.worker.listed = 1
  page.worker.listFails = true
  await page.hear('list', { listed: 1 })
  assert.equal(page.status(), 'Failed to fetch')
  page.worker.listFails = false
  await page.hear('list', { listed: 1 })
  assert.equal(page.status(), '')
  // A frame read refused, then a list that works: the frame read is still what the page says.
  await page.seek(120)
  await page.refuse(0, 'not from this screen')
  page.worker.listed = 2
  await page.hear('list', { listed: 2 })
  assert.equal(page.status(), 'not from this screen')
})

test('a page whose first read failed reads the list once when the stream names the edition at its count', async () => {
  const page = await load('first read fails', { edition: 'A.0', total: 3, campaigns: TWO })
  await page.answer()
  await page.fail()
  // The page holds no edition: no read of the frames has worked when the stream names one.
  while (page.reads.some((read) => !read.url.startsWith('/api/frames'))) {
    await page.answer(page.reads.findIndex((read) => !read.url.startsWith('/api/frames')))
  }
  const lists = () => page.made.filter((url) => url.startsWith('/api/campaigns')).length
  assert.equal(lists(), 1)
  await page.named('A.0', 3)
  await page.answerAll()
  assert.deepEqual([lists(), page.canvas()], [1, 'A.0#3'])
})

test('a list of a full page that ends at campaign 1 reads no page after it', async () => {
  const campaigns = Array.from({ length: 100 }, (_, index) => entry(100 - index, `${100 - index}`))
  const page = await load('full', { edition: 'A.0.c20', total: 3, search: '?campaign=20',
    campaigns: { total: 100, current: 100, campaigns, designs: NO_DESIGN } })
  await page.answerAll()
  assert.deepEqual(page.made.filter((url) => url.startsWith('/api/campaigns')), ['/api/campaigns?limit=100'])
  assert.equal(page.picker().options.length, 100)
})

test('a table that opens nothing from a design says nothing of designs, and an ended campaign\'s page not the next one',
  async () => {
    const page = await open('no designs', { edition: 'A.0', total: 3, campaigns: TWO })
    assert.equal(page.designs(), null)
    const ended = await load('ended designs', { edition: 'A.0.c1', total: 3, search: '?campaign=1',
      campaigns: { ...TWO, designs: PROPOSED } })
    await ended.answerAll()
    assert.equal(ended.designs(), null)
  })

/** What the page asks of the picture of round [round] in [edition]. */
function pictureRead(/** @type {string} */ edition, /** @type {number} */ round) {
  return `/api/pictures?edition=${encodeURIComponent(edition)}&round=${round}`
}

/** The pictures the page asked for so far. */
function asked(/** @type {{ made: string[] }} */ page) {
  return page.made.filter((url) => url.startsWith('/api/pictures'))
}

test('a campaign that draws asks the picture of the round its scene shows, and paints it cell by cell above the lines',
  async () => {
    const shapes = [{ kind: 'rect', x: 0, y: 0, w: 160, h: 60, fill: '#0b1a2e' },
      { kind: 'line', x1: 0, y1: 89, x2: 159, y2: 89, stroke: '#aabbcc' }]
    const page = await open('drawn', { edition: 'A.0', total: 3, round: 2, pictured: { kind: 'drawn', shapes } })
    assert.deepEqual([page.canvas(), asked(page)], ['A.0#3', [pictureRead('A.0', 2)]])
    assert.deepEqual(page.painted.filter(([call]) => call === 'fillRect' || call === 'stroke').slice(-2),
      [['fillRect', 0, 0, 160, 60, '#0b1a2e'], ['stroke', '#aabbcc']])
    // The grid's 160 by 90 cells take 640 by 360 pixels, in the middle of the 800 the lines take, above them.
    assert.deepEqual(page.images.at(-1), [80, 10, 640, 360])
    // A picture answered is kept: the next frame of the same scene asks nothing, and draws it again.
    const images = page.images.length
    await page.hear('frame', frame('A.0', 4, 'classic', Infinity, 2))
    assert.deepEqual([page.canvas(), asked(page).length, page.images.length], ['A.0#4', 1, images + 1])
  })

test('a filled shape is painted with its corners on the grid\'s lines, and a line through the cells its points touch',
  async () => {
    // The ground of a scene, to the right and bottom edges: x 160 is the grid's right edge (pictures.py).
    const shapes = [{ kind: 'polygon', points: [[0, 82], [160, 82], [160, 90], [0, 90]], fill: '#1a3436' },
      { kind: 'ellipse', cx: 160, cy: 0, rx: 9, ry: 9, fill: '#f4c542' },
      { kind: 'line', x1: 0, y1: 81, x2: 160, y2: 81, stroke: '#aabbcc' },
      // A line on the bottom edge runs through the last row, not under the grid.
      { kind: 'polyline', points: [[0, 90], [80, 90], [160, 90]], stroke: '#ddeeff' },
      // A line from the last cell to the edge touches one cell, and a canvas strokes nothing of no length.
      { kind: 'line', x1: 159, y1: 10, x2: 160, y2: 10, stroke: '#123456' }]
    const page = await open('edges', { edition: 'A.0', total: 3, round: 2, pictured: { kind: 'drawn', shapes } })
    const traced = page.painted.filter(([call]) => ['moveTo', 'lineTo', 'ellipse'].includes(/** @type {string} */ (call)))
    assert.deepEqual(traced.slice(-10), [['moveTo', 0, 82], ['lineTo', 160, 82], ['lineTo', 160, 90], ['lineTo', 0, 90],
      ['ellipse', 160, 0, 9, 9, 0, 0, 2 * Math.PI], ['moveTo', 0.5, 81.5], ['lineTo', 159.5, 81.5],
      ['moveTo', 0.5, 89.5], ['lineTo', 80.5, 89.5], ['lineTo', 159.5, 89.5]])
    // Square ends cover a line's first and last cells whole.
    assert.deepEqual([page.painted.findLast(([call]) => call === 'lineCap'), page.painted.at(-1)],
      [['lineCap', 'square'], ['fillRect', 159, 10, 1, 1, '#123456']])
  })

test('a picture still drawn is said, asked again each time its scene is shown, and kept once it is answered',
  async () => {
    const page = await open('drawing', { edition: 'A.0', total: 3, round: 2 })
    assert.ok(page.drawn().includes('Drawing the scene'))
    await page.hear('frame', frame('A.0', 4, 'classic', Infinity, 2))
    assert.deepEqual(page.reads.map((read) => read.url), [pictureRead('A.0', 2)])
    await page.answer(0, { kind: 'refused', reason: 'a colour is not #rrggbb' })
    assert.ok(page.drawn().includes('This scene has no picture') && page.drawn().includes('a colour is not #rrggbb'))
    await page.hear('frame', frame('A.0', 5, 'classic', Infinity, 2))
    await page.seek(3)
    assert.deepEqual([page.canvas(), page.reads.length], ['A.0#3', 0])
  })

test('a replay of an ended campaign asks again for a picture still drawn each time it shows the scene', async () => {
  const page = await load('replay-drawing', { edition: 'A.0.c1', total: 3, round: 2, search: '?campaign=1',
    campaigns: TWO })
  await page.answerAll()
  assert.ok(page.drawn().includes('Drawing the scene'))
  // The epilogue's picture lands in the ended campaign's log after the page read its frames.
  page.worker.pictured = { kind: 'drawn', shapes: [{ kind: 'rect', x: 0, y: 0, w: 4, h: 4, fill: '#112233' }] }
  await page.press('back')
  await page.answerAll()
  assert.deepEqual([page.canvas(), page.images.at(-1)], ['A.0.c1#2', [80, 10, 640, 360]])
})

test('an ended campaign\'s page asked a picture of an edition gone loads anew, as for its frames', async () => {
  const page = await load('replay-gone', { edition: 'A.0.c1', total: 3, round: 2, search: '?campaign=1',
    campaigns: TWO, holdLists: true })
  while (page.reads.some((read) => !read.url.startsWith('/api/pictures'))) {
    await page.answer(page.reads.findIndex((read) => !read.url.startsWith('/api/pictures')))
  }
  await page.refuse(page.reads.findIndex((read) => read.url.startsWith('/api/pictures')),
    'the screen serves no edition A.0.c1', 409)
  assert.equal(page.reloads(), 1)
})

test('the live page asked a picture of an edition gone says so in its place, and does not load anew', async () => {
  const page = await open('live-gone', { edition: 'A.0', total: 3, round: 2 })
  await page.hear('frame', frame('A.0', 4, 'classic', Infinity, 2))
  await page.refuse(0, 'the screen serves no edition A.0', 409)
  assert.deepEqual([page.reloads(), page.drawn().includes('The picture could not be read')], [0, true])
})

test('a picture that cannot be read leaves its scene on the canvas and says why in its place', async () => {
  const page = await open('unread', { edition: 'A.0', total: 3, round: 2 })
  await page.hear('frame', frame('A.0', 4, 'classic', Infinity, 2))
  await page.refuse(0, 'the screen serves no edition A.0')
  assert.equal(page.canvas(), 'A.0#4')
  assert.ok(page.drawn().includes('The picture could not be read') && page.drawn().includes('the screen serves no edition A.0'))
})

test('a long reason a picture was refused for is wrapped inside its box, and cut after the lines that fit', async () => {
  const reason = `the host answered output_limit_reached: raw_response=${'{"shapes":['.repeat(200)}`
  const page = await open('long-why', { edition: 'A.0', total: 3, round: 2, pictured: { kind: 'refused', reason } })
  const start = page.drawn().indexOf('This scene has no picture')
  const lines = page.drawn().slice(start + 1, start + 1 + 9)
  // The box is 640 wide less a cell each side: 620 holds 88 letters 7 wide.
  assert.deepEqual([lines.slice(0, 8).every((line) => Array.from(line).length <= 88), lines[0].startsWith('the host'),
    lines[7].endsWith('…'), lines.slice(0, 8).join('').length < reason.length, lines[8]?.startsWith('{"shapes"')],
  [true, true, true, true, false])
  assert.equal(lines.slice(0, 7).join(''), reason.slice(0, 7 * 88))
})

test('a campaign that draws none asks for no picture and draws none', async () => {
  const page = await open('undrawn', { edition: 'A.0', total: 3 })
  await page.hear('frame', frame('A.0', 4))
  assert.equal(page.canvas(), 'A.0#4')
  assert.deepEqual([asked(page), page.images], [[], []])
})

test('before the first scene a campaign that draws keeps the place of its picture and asks for none', async () => {
  const page = await open('unscened', { edition: 'A.0', total: 3, round: null })
  assert.equal(page.canvas(), 'A.0#3')
  assert.deepEqual([asked(page), page.images], [[], []])
})

test('the pictures kept are of the edition held: another edition asks again', async () => {
  const page = await open('repictured', { edition: 'A.0', total: 3, round: 2, pictured: { kind: 'drawn', shapes: [] } })
  Object.assign(page.worker, { edition: 'B.0', total: 3 })
  await page.named('B.0', 3)
  await page.answerAll()
  assert.deepEqual(asked(page), [pictureRead('A.0', 2), pictureRead('B.0', 2)])
})
