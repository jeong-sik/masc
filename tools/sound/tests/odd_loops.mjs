// A font whose recordings name the part that goes round in odd ways. Every program
// has one recording, of the same noise.

const BEGINS = 500
const ENDS = 2000
const SAMPLES = 4000
// The format asks for this much silence behind the samples.
const SILENCE = 46
const RATE = 44100
const KEY = 60

// Where the header lets the part begin and end, and how far the zone moves the begin
// and the end of the recording and then those of the part.
const LOOPS = [
  // Behind the recording, and behind all samples.
  [1000, 2001], [1000, 3000], [1000, 5000], [1997, 3000], [1998, 3000], [1999, 3000], [2500, 3500],
  // Before it.
  [400, 1500], [100, 400], [0, 0], [400, 499], [400, 500],
  // Before it and behind all samples. The last place that there is is 4046.
  [100, 5000], [4046, 4047], [4047, 4048],
  // The wrong way round.
  [1500, 1000], [5000, 1000], [3000, 100],
  // Short.
  [1000, 1000], [1000, 1001], [1000, 1002], [1000, 1003],
  // Moved out of the recording, past each other, and into it.
  [1000, 1800, 0, 0, 0, 500], [1000, 1800, 0, 0, -700, 0], [1000, 1800, 0, 0, 1500, 0],
  [1000, 1800, 0, 0, 900, 0], [1000, 1800, 0, 0, 0, -3000], [500, 500, 0, 0, 0, 300],
  [3000, 3500, 0, 0, -2000, -2000], [100, 400, 0, 0, 900, 900], [4046, 1000, 0, 0, -2500, 0],
  // The recording begins inside the part and at its end, and ends inside it.
  [1000, 1800, 700], [1000, 1800, 1300], [1000, 1800, 0, -400],
]
// Always, and until the key is let go of.
const WAYS = [1, 3]

const u16 = (...values) => Buffer.from(values.flatMap((v) => [v & 255, (v >> 8) & 255]))
const u32 = (...values) => Buffer.concat(values.map((v) => u16(v, v >> 16)))
const chunk = (name, ...body) => {
  const whole = Buffer.concat(body)
  return Buffer.concat([Buffer.from(name, 'latin1'), u32(whole.length), whole])
}
const NAME = Buffer.alloc(20)

/** The same noise every time (mulberry32), smooth enough to be heard. */
function noise() {
  let state = 20261224
  const next = () => {
    state = (state + 0x6d2b79f5) | 0
    let t = Math.imul(state ^ (state >>> 15), 1 | state)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 2 ** 31 - 1
  }
  const raw = Array.from({ length: SAMPLES + 8 }, next)
  return raw.slice(8).map((_, i) => 3000 * raw.slice(i, i + 8).reduce((a, b) => a + b))
}

export function oddLoops() {
  const all = WAYS.flatMap((way) => LOOPS.map((loop) => ({ way, loop })))
  const zones = all.map(({ way, loop: [, , ...moves] }, i) => [
    ...moves.flatMap((by, setting) => (by === 0 ? [] : [[setting, by]])),
    [54, way],
    [53, i],
  ])
  const places = [0]
  for (const zone of zones) places.push(places.at(-1) + zone.length)
  const each = (f) => Buffer.concat([...all, null].map((one, i) => f(i, one)))
  const nothing = Buffer.alloc(10)
  const tables = [
    chunk('phdr', each((i, one) => Buffer.concat([NAME, u16(one ? i : 0, 0, i), Buffer.alloc(12)]))),
    chunk('pbag', each((i) => u16(i, 0))),
    chunk('pmod', nothing),
    chunk('pgen', each((i, one) => (one ? u16(41, i) : u16(0, 0)))),
    chunk('inst', each((i) => Buffer.concat([NAME, u16(i)]))),
    chunk('ibag', each((i) => u16(places[i], 0))),
    chunk('imod', nothing),
    chunk('igen', u16(...zones.flat(2)), u16(0, 0)),
    chunk('shdr', each((_, one) =>
      one
        ? Buffer.concat([
            ...[NAME, u32(BEGINS, ENDS, one.loop[0], one.loop[1], RATE)],
            ...[Buffer.from([KEY, 0]), u16(0, 1)],
          ])
        : Buffer.alloc(46),
    )),
  ]
  const text = (letters) => Buffer.from(letters, 'latin1')
  const list = (name, ...chunks) => chunk('LIST', text(name), ...chunks)
  const about = [
    ...[chunk('ifil', u16(2, 4)), chunk('isng', text('EMU8000\0'))],
    chunk('INAM', text('odd\0')),
  ]
  const samples = u16(...noise().map(Math.round), ...Array(SILENCE).fill(0))
  const parts = [list('INFO', ...about), list('sdta', chunk('smpl', samples)), list('pdta', ...tables)]
  return {
    font: chunk('RIFF', text('sfbk'), ...parts),
    // At this key a sample is a frame, so only the places are compared.
    notes: [[KEY, 100]],
  }
}
