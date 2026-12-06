import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, readdir, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { studioCommand } from '../studio-command.mjs'
import { cubaseProject, string, uint, wave } from './cubase-fixture.mjs'

// At the fixture's 120 BPM a quarter of 480 ticks lasts half a second.
const second = 48000, half = second / 2

async function folder(t, prefix) {
  const path = await mkdtemp(join(tmpdir(), prefix))
  t.after(() => rm(path, { recursive: true, force: true }))
  return path
}
// A stereo file: each [seconds, level] holds both channels at that level.
const audio = async (dir, name, spans) => {
  const file = wave(spans.flatMap(([s, v]) => Array(Math.round(s * second) * 2).fill(v)), { channels: 2, bits: 16 })
  await writeFile(join(dir, name), Buffer.from(await file.arrayBuffer()))
}
const once = (root, id, track, start, end, columns, extra = {}) =>
  studioCommand(root, { op: 'levels', id, track, start_tick: start, end_tick: end, columns, ...extra })
// A read makes at most one missing summary; the next read goes on.
async function levels(...args) {
  for (let reads = 0; ; reads++) {
    const reply = await once(...args)
    if (!reply.unread.some(u => u.status === 'pending')) return reply
    assert.ok(reads < 10, 'summaries keep pending')
  }
}
const peaks = reply => reply.columns.map(c => c.unread ? 'unread' : c.peak_db)

async function project(t, tracks) {
  const root = await folder(t, 'studio-levels-'), dir = await folder(t, 'studio-levels-audio-')
  await audio(dir, 'loud.wav', [[1, 0.5]])
  await audio(dir, 'quiet.wav', [[1, 0.125]])
  await audio(dir, 'halves.wav', [[0.5, 0.5], [0.5, 0.125]])
  const clip = (w, file) => () => w.clip(file, file, { folder: dir + '/' })
  const data = cubaseProject(4, {}, w => { w.dir = dir + '/'; w.a.put(uint(tracks.length)); for (const make of tracks) make(w, clip) }).toString('base64')
  const made = await studioCommand(root, { op: 'import', name: 'song.cpr', data })
  return { root, id: made.id, dir }
}

test('only the top of overlapping events sounds, a muted one on top silences what lies under it, and volume and fades scale it', async t => {
  const { root, id } = await project(t, [
    (w, clip) => w.track('MAudioTrackEvent', 'Vox', [
      () => w.audio(0, second, 0, clip(w, 'loud.wav')),
      () => w.audio(480, half, 0, clip(w, 'quiet.wav')),
      () => w.audio(960, half, 0, clip(w, 'quiet.wav'), { muted: true }),
      // Later, so on top, and muted: the loud event under it is silenced, as
      // in a Cubase mixdown.
      () => w.audio(0, half, 0, clip(w, 'quiet.wav'), { muted: true }),
    ]),
    (w, clip) => w.track('MAudioTrackEvent', 'Gain', [
      () => w.audio(0, second, 0, clip(w, 'loud.wav'), { volume: 0.5, fadeIn: [[0, 0], [half, 1]] }),
    ]),
  ])
  const vox = await levels(root, id, 0, 0, 1440, 3)
  assert.deepEqual(vox.columns, [{ tick: 0, peak_db: null, rms_db: null }, { tick: 480, peak_db: -18.1, rms_db: -18.1 }, { tick: 960, peak_db: null, rms_db: null }])
  assert.deepEqual([vox.track, vox.unread], [{ index: 0, name: 'Vox', kind: 'Audio' }, []])
  // Half volume is -6 dB. Over a linear fade-in the peak is near its end,
  // at -12.04 dB; a steady tone's blocks keep their first frame, the last of
  // them 448 frames before the end, so -12.2. The RMS of a linear fade is
  // 1/sqrt(3) of full: -12.04 - 4.77 = -16.81 dB.
  const gain = await levels(root, id, 1, 0, 960, 2)
  assert.deepEqual(gain.columns.map(c => [c.peak_db, c.rms_db]), [[-12.2, -16.8], [-12, -12]])
})

test('the layer Cubase keeps for an event decides which overlapping one sounds, before its place in the list', async t => {
  // Moved to the back, the later event holds a lower layer than the first;
  // moved to the front, a higher one.
  const take = (layer) => (w, clip) => w.track('MAudioTrackEvent', 'Vox', [
    () => w.audio(0, second, 0, clip(w, 'loud.wav'), { layer: -1 }),
    () => w.audio(0, second, 0, clip(w, 'quiet.wav'), { layer }),
  ])
  // Inside an audio part its events are stacked the same way.
  const part = (w, clip) => w.track('MAudioTrackEvent', 'Part', [() => w.a.object('MAudioPartEvent', () => {
    w.place(0, 960)
    w.a.object('MAudioPart', () => {
      w.a.put(string('Takes'), uint(0))
      w.a.ref(w.conductor.tempo)
      w.a.ref(w.conductor.signatures)
      w.a.put(uint(2))
      w.audio(0, second, 0, clip(w, 'quiet.wav'), { layer: 3 })
      w.audio(0, second, 0, clip(w, 'loud.wav'), { layer: 1 })
    })
  })])
  const { root, id } = await project(t, [take(-2), take(0), take(-1), part])
  assert.deepEqual(await Promise.all([0, 1, 2, 3].map(async track => peaks(await levels(root, id, track, 0, 960, 1))[0])), [-6, -18.1, -18.1, -18.1])
})

test('a part lies where its own layer puts it, a muted event on top reads no file, and an unread layer gives no level', async t => {
  // A take on layer 2, under or over a part of another file for its first
  // half second, and alone for the next.
  const part = (layer, file = 'quiet.wav') => (w, clip) => w.track('MAudioTrackEvent', 'Part', [
    () => w.audio(0, second, 0, clip(w, 'loud.wav'), { layer: 2 }),
    () => w.a.object('MAudioPartEvent', () => {
      w.place(0, 480)
      w.a.object('MAudioPart', () => {
        w.a.put(string('Takes'), uint(0)); w.a.ref(w.conductor.tempo); w.a.ref(w.conductor.signatures); w.a.put(uint(1))
        w.audio(0, second, 0, clip(w, file))
      })
      w.partTail({ layer })
    }),
  ])
  // The event on the higher layer cannot be read past its fade.
  const unreadable = (w, clip) => w.track('MAudioTrackEvent', 'Odd', [
    () => w.audio(0, second, 0, clip(w, 'loud.wav'), { layer: 3 }),
    () => w.audio(0, second, 0, clip(w, 'quiet.wav'), { layer: 5, fadeIn: [[0, 0], [4800, 1]], odd: { fadeIn: 'MFadeX' } }),
  ])
  // A muted event over the loud one, of a file that is not there.
  const hidden = (w, clip) => w.track('MAudioTrackEvent', 'Hidden', [
    () => w.audio(0, second, 0, clip(w, 'loud.wav')),
    () => w.audio(0, second, 0, clip(w, 'gone.wav'), { muted: true }),
  ])
  // The part whose layer is unknown plays the take's file, which is read for
  // the half where the take is alone: the first half still gives no level,
  // and the part is named.
  const { root, id } = await project(t, [part(3), part(1), part(null, 'loud.wav'), unreadable, hidden])
  const reads = await Promise.all([0, 1, 2, 3, 4].map(track => levels(root, id, track, 0, 960, 2)))
  assert.deepEqual(reads.map(read => [peaks(read), read.unread]), [
    [[-18.1, -6], []], [[-6, -6], []],
    [['unread', -6], [{ part: 'Takes', status: 'details' }]], [['unread', 'unread'], [{ file: 'quiet.wav', status: 'details' }]],
    [[null, null], []],
  ])
})

test('a part on top covers its whole window, also where no event of it plays, and a muted part covers nothing', async t => {
  // As Cubase mixed a copied project: a part moved to the front over a take,
  // its window reaching past its one event, and then the same part muted.
  // A part one of whose events the reader cannot read plays what is not
  // known: its window gives no level, where it would read as silence.
  const over = (muted, broken = false) => (w, clip) => w.track('MAudioTrackEvent', 'Over', [
    () => w.audio(0, second, 0, clip(w, 'loud.wav')),
    () => w.a.object('MAudioPartEvent', () => {
      w.place(0, 960, 0, muted ? 2 : 0)
      w.a.object('MAudioPart', () => {
        w.a.put(string('Takes'), uint(0)); w.a.ref(w.conductor.tempo); w.a.ref(w.conductor.signatures); w.a.put(uint(1))
        w.audio(0, half, 0, broken ? () => w.a.object('XAudioClip', () => {}) : clip(w, 'quiet.wav'))
      })
      w.partTail({ layer: 1 })
    }),
  ])
  const { root, id } = await project(t, [over(false), over(true), over(false, true)])
  const reads = await Promise.all([0, 1, 2].map(track => levels(root, id, track, 0, 960, 2)))
  assert.deepEqual(reads.map(read => [peaks(read), read.unread]),
    [[[-18.1, null], []], [[-6, -6], []], [['unread', 'unread'], [{ part: 'Takes', status: 'details' }]]])
})

test('two events joined by a crossfade both sound where they overlap, added as if in phase', async t => {
  // The loud take fades out over its second half while the quiet one, on
  // top, fades in over the same half second.
  // `layer` puts the earlier take on top instead.
  const joined = (crossfade, { layer = -1, later = 'quiet.wav' } = {}) => (w, clip) => {
    let first
    w.track('MAudioTrackEvent', 'Takes', [
      () => { first = w.audio(0, second, 0, clip(w, 'loud.wav'), { fadeOut: [[0, 1], [half, 0]], layer }) },
      () => w.audio(480, second, 0, clip(w, later), { fadeIn: [[0, 0], [half, 1]], ...(crossfade ? { previous: () => first } : {}) }),
    ])
  }
  // The same two takes inside a part, and a copy of that part.
  const inPart = (w, clip) => {
    let shared
    const fill = () => w.a.object('MAudioPartEvent', () => {
      w.place(0, 1440)
      shared = w.a.object('MAudioPart', () => {
        w.a.put(string('Takes'), uint(0)); w.a.ref(w.conductor.tempo); w.a.ref(w.conductor.signatures); w.a.put(uint(2))
        const first = w.audio(0, second, 0, clip(w, 'loud.wav'), { fadeOut: [[0, 1], [half, 0]] })
        w.audio(480, second, 0, clip(w, 'quiet.wav'), { fadeIn: [[0, 0], [half, 1]], previous: () => first })
      })
    })
    w.track('MAudioTrackEvent', 'Parts', [fill, () => w.a.object('MAudioPartEvent', () => { w.place(1920, 1440); w.a.ref(shared) })])
  }
  const { root, id } = await project(t, [joined(true), joined(false), joined(true, { layer: 3 }), inPart, joined(true, { later: 'gone.wav' })])
  const [both, top] = await Promise.all([0, 1].map(track => levels(root, id, track, 0, 1440, 3)))
  // In the middle column the peaks add at the gains their blocks' peak
  // frames get: 0.5 at 0.976 of the fade-out and 0.125 at 0.981 of the
  // fade-in make 0.611, -4.3 dB. Without the crossfade the quiet take, on
  // top, plays alone there: 0.125 at 0.981 is -18.2 dB.
  assert.deepEqual(both.columns.map(c => [c.peak_db, c.crossfade]), [[-6, undefined], [-4.3, true], [-18.1, undefined]])
  assert.deepEqual(peaks(top), [-6, -18.2, -18.1])
  // Their RMS adds as amplitudes: 0.289 and 0.072 over a linear fade make
  // -8.9 dB, where energies added would give -10.5.
  assert.equal(both.columns[1].rms_db, -8.9)
  // Read from where the loud take is never on top, it is still read for
  // the crossfade.
  const late = await levels(root, id, 0, 480, 1440, 2)
  assert.deepEqual([peaks(late), late.unread], [[-4.3, -18.1], []])
  // One column over all of it holds the energy of the three: the overlap is
  // cut where the loud take ends.
  const whole = (await levels(root, id, 0, 0, 1440, 1)).columns[0].rms_db
  const thirds = 10 * Math.log10(both.columns.reduce((sum, c) => sum + 10 ** (c.rms_db / 10), 0) / 3)
  assert.ok(Math.abs(whole - thirds) <= 0.1, JSON.stringify([whole, thirds]))
  // With the earlier take on top the two still add, and in each copy of a
  // part.
  const reads = await Promise.all([[2, 0], [3, 0], [3, 1920]].map(([track, at]) => levels(root, id, track, at, at + 1440, 3)))
  for (const read of reads) assert.deepEqual(read.columns.map(c => [c.peak_db, c.crossfade]), [[-6, undefined], [-4.3, true], [-18.1, undefined]])
  // A partner wholly after the range is not read.
  const before = await levels(root, id, 4, 0, 240, 1)
  assert.deepEqual([peaks(before), before.unread], [[-6], []])
})

test('a crossfade partner whose summary is not made yet leaves its columns unread on that read', async t => {
  const { root, id } = await project(t, [(w, clip) => {
    let first
    w.track('MAudioTrackEvent', 'Takes', [
      () => { first = w.audio(0, second, 0, clip(w, 'loud.wav'), { fadeOut: [[0, 1], [half, 0]] }) },
      () => w.audio(480, second, 0, clip(w, 'quiet.wav'), { fadeIn: [[0, 0], [half, 1]], previous: () => first }),
    ])
  }])
  // The quiet take, on top, is summarized first; the loud one waits.
  const first = await once(root, id, 0, 480, 1440, 2)
  assert.deepEqual([peaks(first), first.unread], [['unread', -18.1], [{ file: 'loud.wav', status: 'pending' }]])
})

test('a crossfade no mixdown has shown gives no level: a muted take, a take between, or three at once', async t => {
  const fadeOut = [[0, 1], [half, 0]], fadeIn = [[0, 0], [half, 1]]
  const muted = (w, clip) => {
    let first
    w.track('MAudioTrackEvent', 'Muted', [
      () => { first = w.audio(0, second, 0, clip(w, 'loud.wav'), { fadeOut }) },
      () => w.audio(480, second, 0, clip(w, 'quiet.wav'), { fadeIn, previous: () => first, muted: true }),
    ])
  }
  const between = (w, clip) => {
    let first
    w.track('MAudioTrackEvent', 'Between', [
      () => { first = w.audio(0, second, 0, clip(w, 'loud.wav'), { fadeOut }) },
      () => w.audio(480, half, 0, clip(w, 'halves.wav'), { layer: 0 }),
      () => w.audio(480, second, 0, clip(w, 'quiet.wav'), { fadeIn, previous: () => first, layer: 1 }),
    ])
  }
  const three = (w, clip) => {
    let first, middle
    w.track('MAudioTrackEvent', 'Three', [
      () => { first = w.audio(0, second, 0, clip(w, 'loud.wav'), { fadeOut }) },
      () => { middle = w.audio(480, second, 0, clip(w, 'quiet.wav'), { fadeIn, previous: () => first }) },
      () => w.audio(720, second, 0, clip(w, 'quiet.wav'), { fadeIn, previous: () => middle }),
    ])
  }
  const { root, id } = await project(t, [muted, between, three])
  const reads = await Promise.all([0, 1, 2].map(track => levels(root, id, track, 0, 1440, 3)))
  const doubt = [{ file: 'quiet.wav', status: 'crossfade' }]
  assert.deepEqual(reads.map(read => [peaks(read), read.unread]),
    [[[-6, 'unread', null], doubt], [[-6, 'unread', -18.1], doubt], [[-6, 'unread', 'unread'], doubt]])
})

test('an audio part plays its events only within its window, and a muted part or event in it plays none', async t => {
  const part = (w, clip, muted, innerMuted = false) => () => w.a.object('MAudioPartEvent', () => {
    w.place(960, 480, 0, muted ? 2 : 0)
    w.a.object('MAudioPart', () => {
      w.a.put(string('Fill'), uint(0))
      w.a.ref(w.conductor.tempo)
      w.a.ref(w.conductor.signatures)
      w.a.put(uint(1))
      w.audio(0, second, 0, clip(w, 'loud.wav'), { muted: innerMuted })
    })
  })
  const { root, id } = await project(t, [
    (w, clip) => w.track('MAudioTrackEvent', 'Fill', [part(w, clip, false)]),
    (w, clip) => w.track('MAudioTrackEvent', 'Muted', [part(w, clip, true)]),
    (w, clip) => w.track('MAudioTrackEvent', 'Muted inside', [part(w, clip, false, true)]),
  ])
  assert.deepEqual(peaks(await levels(root, id, 0, 960, 1920, 2)), [-6, null])
  assert.deepEqual(peaks(await levels(root, id, 1, 960, 1920, 2)), [null, null])
  assert.deepEqual(peaks(await levels(root, id, 2, 960, 1920, 2)), [null, null])
})

test('an event reads its file from its offset, a column it half fills has half the energy, and the file end is silence', async t => {
  // An offset on a summary block's edge, just past the loud half.
  const offset = 24 * 1024
  const { root, id } = await project(t, [
    (w, clip) => w.track('MAudioTrackEvent', 'Vox', [
      () => w.audio(0, half, offset, clip(w, 'halves.wav')),
      () => w.audio(1920, second, offset, clip(w, 'halves.wav')),
    ]),
  ])
  assert.deepEqual(peaks(await levels(root, id, 0, 0, 480, 1)), [-18.1])
  // The file ends 23,424 frames after the offset, so the event sounds for
  // 0.488 of the column's second: -18.06 + 10 log10(0.488) = -21.18 dB.
  const whole = await levels(root, id, 0, 0, 960, 1)
  assert.deepEqual([whole.columns[0].peak_db, whole.columns[0].rms_db], [-18.1, -21.2])
  // The second event starts about half way into a one second file: its
  // last half second is past the file's end.
  assert.deepEqual(peaks(await levels(root, id, 0, 1920, 2880, 2)), [-18.1, null])
})

test('a file the host cannot read marks its columns unread and says why, and a summary it can make is kept', async t => {
  const { root, id } = await project(t, [
    (w, clip) => w.track('MAudioTrackEvent', 'Vox', [
      () => w.audio(0, half, 0, clip(w, 'loud.wav')),
      () => w.audio(480, half, 0, clip(w, 'gone.wav')),
    ]),
  ])
  const read = await levels(root, id, 0, 0, 960, 2)
  assert.deepEqual([peaks(read), read.unread], [[-6, 'unread'], [{ file: 'gone.wav', status: 'missing' }]])
  assert.equal((await readdir(join(root, 'studio-' + id, 'waves'))).length, 1)
})

test('a click counts in the column of the frame it sounds in, and a column narrower than a summary block counts every block it touches', async t => {
  // At 88 BPM the beat at tick 960 falls at frame 65454.55; Cubase renders
  // a click there from frame 65454.
  const root = await folder(t, 'studio-levels-'), dir = await folder(t, 'studio-levels-audio-')
  const frames = Array(2 * second).fill(0)
  frames[65454] = 0.5
  const file = wave(frames.flatMap(v => [v, v]), { channels: 2, bits: 16 })
  await writeFile(join(dir, 'click.wav'), Buffer.from(await file.arrayBuffer()))
  const data = cubaseProject(4, { tempo: [[88, 0, 0, 0]] }, w => {
    w.a.put(uint(1))
    w.track('MAudioTrackEvent', 'Click', [() => w.audio(0, 2 * second, 0, () => w.clip('Click', 'click.wav', { folder: dir + '/' }))])
  }).toString('base64')
  const { id } = await studioCommand(root, { op: 'import', name: 'song.cpr', data })
  assert.deepEqual(peaks(await levels(root, id, 0, 0, 1920, 16)), [null, null, null, null, null, null, null, null, -6, null, null, null, null, null, null, null])
  // Columns of one tick, about 68 frames: the click shows across its block,
  // frames 64,512 to 65,535, which are ticks 946 to 961.
  const fine = peaks(await levels(root, id, 0, 900, 1020, 120))
  assert.deepEqual(fine.flatMap((p, i) => p === null ? [] : [900 + i]), Array.from({ length: 16 }, (_, i) => 946 + i))
})

test('a level read names a track, a range and 1 to 256 columns of a Cubase project', async t => {
  const { root, id } = await project(t, [(w, clip) => w.track('MAudioTrackEvent', 'Vox', [() => w.audio(0, half, 0, clip(w, 'loud.wav'))])])
  for (const [track, start, end, columns] of [[0, 0, 480, 0], [0, 0, 480, 257], [0, 0, 480, 1.5], [0, 480, 480, 1], [0, -1, 480, 1], [1, 0, 480, 1], ['0', 0, 480, 1]]) {
    await assert.rejects(once(root, id, track, start, end, columns), { studioCode: "invalid" })
  }
  await assert.rejects(once(root, id, 0, 0, 480, 1, { path: '/' }), { studioCode: 'invalid', message: /Unexpected level fields/ })
  const phrase = await studioCommand(root, { op: 'new', title: 'Sketch' })
  await assert.rejects(levels(root, phrase.id, 0, 0, 480, 1), { studioCode: 'invalid', message: /kept for Cubase projects/ })
  await assert.rejects(levels(root, 'native-song', 0, 0, 480, 1), { studioCode: 'invalid', message: /kept for Cubase projects/ })
})

test('a column 1,500 frames wide, or an event shorter than a block, still shows its peak', async t => {
  // 4 bars at 120 BPM in 256 columns are 1,500 frames each.
  const { root, id } = await project(t, [
    (w, clip) => w.track('MAudioTrackEvent', 'Tone', [() => w.audio(0, 8 * second, 0, clip(w, 'loud.wav'))]),
    (w, clip) => w.track('MAudioTrackEvent', 'Short', [() => w.audio(480, 900, 0, clip(w, 'loud.wav'))]),
  ])
  // The tone file is one second long; past it is silence.
  const tone = await levels(root, id, 0, 0, 7680, 256)
  assert.ok(tone.columns.slice(0, 32).every(c => c.peak_db === -6), JSON.stringify(tone.columns.slice(0, 32)))
  assert.deepEqual(peaks(await levels(root, id, 1, 0, 960, 1)), [-6])
})

test('an event hidden under the top one changes nothing, and its file is not read', async t => {
  const { root, id } = await project(t, [
    (w, clip) => w.track('MAudioTrackEvent', 'Alone', [() => w.audio(0, second, 0, clip(w, 'loud.wav'), { fadeIn: [[0, 0], [second, 1]] })]),
    (w, clip) => w.track('MAudioTrackEvent', 'Covered', [
      () => w.audio(240, half / 2, 0, clip(w, 'gone.wav')),
      () => w.audio(300, half / 4, 0, clip(w, 'quiet.wav')),
      () => w.audio(0, second, 0, clip(w, 'loud.wav'), { fadeIn: [[0, 0], [second, 1]] }),
    ]),
  ])
  const alone = await levels(root, id, 0, 0, 960, 3), covered = await levels(root, id, 1, 0, 960, 3)
  assert.deepEqual([covered.columns, covered.unread], [alone.columns, []])
  // Only the loud take's summary was made.
  assert.equal((await readdir(join(root, 'studio-' + id, 'waves'))).length, 1)
})

test('a read makes at most one missing summary, and says pending for the rest', async t => {
  const { root, id } = await project(t, [
    (w, clip) => w.track('MAudioTrackEvent', 'Vox', [() => w.audio(0, half, 0, clip(w, 'loud.wav')), () => w.audio(480, half, 0, clip(w, 'quiet.wav'))]),
  ])
  const first = await once(root, id, 0, 0, 960, 2)
  assert.deepEqual([peaks(first), first.unread], [[-6, 'unread'], [{ file: 'quiet.wav', status: 'pending' }]])
  assert.deepEqual(peaks(await once(root, id, 0, 0, 960, 2)), [-6, -18.1])
})

test('a level read takes an audio track, and an event whose volume could not be read gives no level', async t => {
  const { root, id } = await project(t, [
    (w, clip) => w.track('MInstrumentTrackEvent', 'Keys', [() => w.a.object('MMidiPartEvent', () => { w.place(0, 1920); w.midiPart('Riff', [() => w.note(0, 60, 100, 480)]) })]),
    (w, clip) => w.track('MAudioTrackEvent', 'Vox', [() => w.audio(0, half, 0, clip(w, 'loud.wav'), { volume: 0.1, odd: { volumeCurve: 'MUnknownCurve' } })]),
  ])
  await assert.rejects(once(root, id, 0, 0, 480, 1), { studioCode: 'invalid', message: /audio track/ })
  const read = await levels(root, id, 1, 0, 480, 1)
  assert.deepEqual([peaks(read), read.unread], [['unread'], [{ file: 'loud.wav', status: 'details' }]])
})

test('an audio track whose events were not all read gives no levels', async t => {
  // An event named twice ends the list there, so the event after it is not
  // read: it could lie anywhere, on top of the first.
  const { root, id } = await project(t, [
    (w, clip) => {
      let once
      w.track('MAudioTrackEvent', 'Vox', [
        () => { once = w.audio(0, half, 0, clip(w, 'loud.wav')) },
        () => w.a.ref(once),
        () => w.audio(480, half, 0, clip(w, 'quiet.wav')),
      ])
    },
    // An audio track that holds no event list at all.
    w => w.track('MAudioTrackEvent', 'Odd', [], 'MChordTrackNode'),
  ])
  for (const track of [0, 1]) {
    await assert.rejects(once(root, id, track, 0, 960, 2), { studioCode: 'invalid', message: /could not be read/ })
  }
})

test('one file named by clips at two rates is judged for each clip, in either order', async t => {
  for (const rates of [[44100, 48000], [48000, 44100]]) {
    const { root, id } = await project(t, [(w, clip, dir) => w.track('MAudioTrackEvent', 'Vox', rates.map((rate, i) =>
      () => w.audio(i * 480, half, 0, () => w.clip('Take', 'loud.wav', { folder: w.dir, rate }))))])
    const read = await levels(root, id, 0, 0, 960, 2)
    assert.deepEqual([peaks(read), read.unread], [rates.map(r => r === 48000 ? -6 : 'unread'), [{ file: 'loud.wav', status: 'rate' }]])
  }
})

test('a column narrower than a block takes the highest gain its span plays at', async t => {
  // A fade-in over the first 100 frames; one tick is 50 frames, half way up.
  const { root, id } = await project(t, [
    (w, clip) => w.track('MAudioTrackEvent', 'Vox', [() => w.audio(0, second, 0, clip(w, 'loud.wav'), { fadeIn: [[0, 0], [100, 1]] })]),
  ])
  assert.deepEqual(peaks(await levels(root, id, 0, 0, 1, 1)), [-12])
})
