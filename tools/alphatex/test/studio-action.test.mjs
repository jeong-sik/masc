// The program that the Music Studio Lane worker asks, over the pipe it asks on.
import test from 'node:test'
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { mkdtemp, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { createInterface } from 'node:readline'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import * as alphaTab from '@coderline/alphatab'
import { readScore } from '../score-reader.mjs'
import { exportMidiSource, midiSourceFromTracks } from '../midi-source.mjs'
import { studioCommand } from '../studio-command.mjs'
import { cubaseProject, string, uint, wave } from './cubase-fixture.mjs'

const program = fileURLToPath(new URL('../studio-action.mjs', import.meta.url))
const sizes = { rows_per_page: 20, notes_per_page: 100, name_characters: 192, max_reply_bytes: 262144 }

// `intercept` runs in place of the editor's own command, which it gets as `run`.
async function studio(t, { intercept, sizes: given = {} } = {}) {
  const folder = await mkdtemp(join(tmpdir(), 'studio-action-')), root = join(folder, 'projects')
  let child, lines
  function start(intercept) {
    const options = []
    if (intercept) {
      const hooks = `import { registerHooks } from 'node:module'
        const editor = ${JSON.stringify(new URL('../studio-command.mjs', import.meta.url).href)}
        const played = ${JSON.stringify(`import { studioCommand as run } from 'editor:own'
          export { savedArrangementRevision } from 'editor:own'
          export const studioCommand = ${intercept}`)}
        registerHooks({
          resolve: (name, context, next) => name === 'editor:own' ? { url: editor + '?own', shortCircuit: true } : next(name, context),
          load: (url, context, next) => url === editor ? { format: 'module', source: played, shortCircuit: true } : next(url, context) })`
      options.push('--import', 'data:text/javascript,' + encodeURIComponent(hooks))
    }
    child = spawn(process.execPath, [...options, program, root, JSON.stringify({ ...sizes, ...given })], { stdio: ['pipe', 'pipe', 'inherit'] })
    lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]()
  }
  async function stop() {
    if (child.exitCode !== null || child.signalCode !== null) return
    child.stdin.end()
    await once(child, 'exit')
  }
  const next = async () => {
    const { done, value } = await lines.next()
    return done ? undefined : JSON.parse(value)
  }
  // The rows of a page follow the answer when it does not fit one line.
  async function rows(value) {
    if (value === null || typeof value !== 'object') return value
    for (const [key, own] of Object.entries(value)) {
      if (key === 'items' && Number.isInteger(own)) {
        value.items = []
        for (let left = own; left > 0; left--) value.items.push(await next())
      } else await rows(own)
    }
    return value
  }
  const ask = async (kind, question = {}) => {
    child.stdin.write(JSON.stringify({ kind, ...question }) + '\n')
    return rows(await next())
  }
  const did = async (kind, question) => {
    const answer = await ask(kind, question)
    assert.equal(answer.status, 'confirmed', JSON.stringify(answer).slice(0, 500))
    return answer.result
  }
  const refused = async (kind, question) => {
    const answer = await ask(kind, question)
    assert.equal(answer.status, 'failed_before_effect', JSON.stringify(answer).slice(0, 500))
    return answer.result
  }
  const editor = (op, request) => studioCommand(root, { op, ...request })
  t.after(async () => { await stop(); await rm(folder, { recursive: true, force: true }) })
  start(intercept)
  return { root, folder, ask, did, refused, editor, restart: async intercept => { await stop(); start(intercept) } }
}
const pick = (object, ...fields) => fields.map(field => object[field])
const note = (tick, pitch, duration = 240, velocity = 90) => ({ tick, duration, pitch, velocity })

test('a Keeper reads only saved harmony and fingering overlapping the requested passage, including after timing pagination', async t => {
  const { did, editor, refused } = await studio(t, { sizes: { rows_per_page: 1 } })
  const first = await editor('new', { title: 'Context', instrument: 'guitar' })
  const lead = { ...first.parts[0], notes: [{ id: 'held', ...note(0, 64, 480) }, { id: 'auto', ...note(480, 65) }] }
  const opening = { tonic: 'E', scale: 'minor', chord: 'Em', label: 'Intro' }
  const chorus = { tonic: 'C', scale: 'major', chord: 'Cmaj7', label: '후렴' }
  const sheet = { clock: null, endTick: 3840,
    sections: [{ ...opening, startTick: 0, endTick: 480 }, { ...chorus, startTick: 720, endTick: 960 },
      { ...opening, label: 'Later', startTick: 960, endTick: 1920 }],
    staves: [{ id: lead.id, instrument: { tuning: [64, 59, 55, 50, 45, 40], capo: 2, frets: 24, clef: 'treble8' },
      positions: [{ id: 'held', string: 2 }] }],
  }
  const { id, revision } = await editor('save', { id: first.id, revision: first.revision, parts: [lead], sheet })
  const query = { project_id: id, part_id: lead.id, revision, start_tick: 240, end_tick: 960 }
  const { timing, notes } = await did('read_notes', query)
  assert.deepEqual(notes.items.map(n => n.fingering), [{ string: 2, capo: 2, fret: 3 }, undefined])
  const gap = (await did('read_notes', { ...query, timing_offset: timing.next_offset })).timing
  const last = (await did('read_notes', { ...query, timing_offset: gap.next_offset })).timing
  assert.deepEqual([timing, gap, last].flatMap(p => p.items.map(item => [item.tick, item.section])),
    [[240, opening], [480, null], [720, chorus]])
  assert.equal(last.next_offset, null)
  assert.equal((await refused('read_notes', { ...query, revision: first.revision })).code, 'conflict')
})

test('a song is made, found, given a note and refused a second one at the old revision', async t => {
  const { did, refused, ask, editor } = await studio(t)
  assert.deepEqual(await did('count'), { total: 0 })
  // A title as long as a name may be ends in a letter of two code units.
  const title = 'a'.repeat(191) + '🎸'
  const { id, revision } = await did('create', { title })
  assert.deepEqual((await did('list')).items, [{ id, kind: 'phrase', title }])
  assert.deepEqual((await did('list', { offset: 1 })).items, [])
  const seen = await did('inspect', { project_id: id })
  assert.equal(seen.revision, revision)
  const [track] = seen.tracks.items
  const asked = { project_id: id, revision, part_id: track.id, ...note(80, 38, 167, 110) }
  assert.equal((await did('add_note', asked)).note_count, 1)
  assert.equal((await refused('add_note', asked)).code, 'conflict')
  assert.deepEqual((await editor('open', { id })).parts[0].notes, [note(80, 38, 167, 110)])
  await refused('inspect', { project_id: '../outside' })
  assert.equal((await ask('nothing_like_it', { project_id: id })).status, 'failed_before_effect')
})

const inBase64 = bytes => Buffer.from(bytes).toString('base64')

test('a Cubase audio track is read as levels, with what could not be read', async t => {
  const { folder, did, refused, editor } = await studio(t)
  // Loud for 23 summary blocks of 1024 frames, just under half a second, then
  // silent. A second event names a file that is not here, and a part after
  // them has a layer that cannot be read. 480 ticks last half a second.
  const take = wave([...Array(23 * 1024).fill(0.5), ...Array(48000 - 23 * 1024).fill(0)].flatMap(v => [v, v]), { channels: 2, bits: 16 })
  await writeFile(join(folder, 'take.wav'), Buffer.from(await take.arrayBuffer()))
  const cpr = cubaseProject(4, {}, w => {
    w.a.put(uint(1))
    w.track('MAudioTrackEvent', 'Vox', [
      () => w.audio(0, 48000, 0, () => w.clip('Take', 'take.wav', { folder: folder + '/' })),
      () => w.audio(1440, 24000, 0, () => w.clip('Gone', 'gone.wav', { folder: folder + '/' })),
      () => w.a.object('MAudioPartEvent', () => {
        w.place(1920, 960)
        w.a.object('MAudioPart', () => { w.a.put(string('Takes'), uint(0)); w.a.ref(w.conductor.tempo); w.a.ref(w.conductor.signatures); w.a.put(uint(0)) })
        w.partTail({ layer: null })
      }),
    ])
  })
  const { id } = await editor('import', { name: 'session.cpr', data: cpr.toString('base64') })
  const { revision } = await did('inspect', { project_id: id })
  const asked = { project_id: id, revision, track_index: 0, start_tick: 0, end_tick: 1920, columns: 4 }
  const read = await did('read_waveform', asked)
  assert.deepEqual(read.columns.map(column => [column.tick, column.peak_db ?? null, column.unread ?? false]),
    [[0, -6, false], [480, null, false], [960, null, false], [1440, null, true]])
  assert.equal(read.track.name, 'Vox')
  assert.deepEqual(read.unread.items, [{ file: 'gone.wav', status: 'missing' }])
  assert.deepEqual(pick((await did('read_waveform', { ...asked, unread_offset: 1 })).unread, 'total', 'items'), [1, []])
  const part = await did('read_waveform', { ...asked, start_tick: 1920, end_tick: 2880, columns: 1 })
  assert.deepEqual([part.columns[0].unread, part.unread.items], [true, [{ part: 'Takes', status: 'details' }]])
  for (const wrong of [{ track_index: 5 }, { revision: 'stale' }]) await refused('read_waveform', { ...asked, ...wrong })
})

test('a Cubase project reads as notes and events, and a part is added beside it', async t => {
  const { did, refused, editor } = await studio(t)
  const cpr = cubaseProject(4, {}, w => {
    w.a.put(uint(3))
    w.track('MInstrumentTrackEvent', 'Keys', [() => w.a.object('MMidiPartEvent', () => { w.place(1920, 1920); w.midiPart('Riff', [() => w.note(0, 60, 100, 480)]) })])
    w.track('MAudioTrackEvent', 'Vox', [
      () => w.audio(0, 48000, 0, () => w.clip('Take', 'take.wav'), { name: 'Lead', volume: 0.5, muted: true, fadeIn: [[0, 0], [12000, 1]] }),
      () => w.audio(3840, 48000, 0, () => w.clip('Take 2', 'take2.wav')),
    ])
    w.track('MDrumTrackEvent', 'Kit', [() => w.a.object('MMidiPartEvent', () => { w.place(0, 1920); w.midiPart('Beat', [() => w.note(0, 36, 100, 240)]) })])
  }).toString('base64')
  const { id } = await editor('import', { name: 'session.cpr', data: cpr })
  const seen = await did('inspect', { project_id: id }), here = { project_id: id, revision: seen.revision }
  assert.equal(seen.kind, 'cubase')
  assert.deepEqual(seen.cubase.tracks.items.map(track => pick(track, 'index', 'name', 'kind', 'event_count')),
    [[0, 'Keys', 'Instrument', 1], [1, 'Vox', 'Audio', 2], [2, 'Kit', 'Drums', 1]])
  const events = await did('read_events', { ...here, track_index: 1 })
  assert.deepEqual(pick(events.events.items[0], 'type', 'start_tick', 'end_tick', 'name', 'clip', 'muted', 'volume_db', 'fade_in_s'),
    ['audio', 0, 960, 'Lead', 'Take', true, -6.02, 0.25])
  const later = await did('read_events', { ...here, track_index: 1, start_tick: 1920, end_tick: 7680 })
  assert.deepEqual(later.events.items.map(event => event.start_tick), [3840])
  await refused('read_events', { ...here, track_index: 9 })
  const keys = seen.tracks.items.find(track => track.name === 'Keys')
  assert.deepEqual(pick(keys, 'editable', 'note_count'), [false, 1])
  const read = await did('read_notes', { ...here, part_id: keys.id })
  assert.deepEqual(read.notes.items.map(note => pick(note, 'pitch', 'tick')), [[60, 1920]])
  assert.ok(!JSON.stringify(read).includes(cpr))

  // A phrase against the vocal: its events and the timing come with the request.
  const range = { ...here, start_tick: 0, end_tick: 1920 }
  await refused('arrangement_source', { ...range, track_index: 0 })
  const source = await did('arrangement_source', { ...range, track_index: 1, check_windows: true })
  assert.deepEqual([source.track.name, source.events.items.map(event => pick(event, 'type', 'start_tick', 'end_tick'))], ['Vox', [['audio', 0, 960]]])
  assert.deepEqual(source.timing.items.map(at => pick(at, 'tick', 'tempo_bpm')), [[0, 120]])
  // The kick lands with the kit's own kick: the kit plays on MIDI port 1.
  const drums = { ...here, draft_part_id: randomUUID(), new_part: { name: 'Drums', percussion: true }, notes: [note(0, 36), note(960, 38)] }
  assert.equal((await did('validate_phrase', drums)).channel, 9)
  assert.equal((await editor('open', { id })).revision, seen.revision)
  const saved = await did('apply_phrase', drums), opened = await editor('open', { id })
  assert.equal(opened.revision, saved.revision)
  assert.deepEqual(opened.parts.map(part => [part.id, part.name, part.channel, part.notes.map(note => note.pitch)]), [[drums.draft_part_id, 'Drums', 9, [36, 38]]])
  assert.equal((await editor('export', { id, format: 'original' })).data, cpr)
  const again = await editor('reimport', { id, revision: opened.revision, name: 'session.cpr', data: cpr })
  assert.deepEqual(again.parts.map(part => part.name), ['Drums'])
})

test('a repeated bar of a score has its own ticks and the same number', async t => {
  const { did, refused, editor } = await studio(t)
  const { score } = readScore(String.raw`\tempo 80 \track "Rhythm guitar" \ro :4 0.6 r r r | \tempo 120 \ts 3 4 \rc 2 2.6 r r`)
  const gp = inBase64(new alphaTab.exporter.Gp7Exporter().export(score))
  const { id } = await editor('import', { name: 'rehearsal.gp', data: gp })
  const seen = await did('inspect', { project_id: id }), here = { project_id: id, revision: seen.revision }
  const [guitar] = seen.tracks.items
  assert.equal(guitar.editable, false)
  const read = await did('read_notes', { ...here, part_id: guitar.id }), { ppq } = read
  assert.deepEqual(read.notes.items.map(note => pick(note, 'bar', 'beat', 'tick')), [[1, 1, 0], [2, 1, 4 * ppq], [1, 1, 7 * ppq], [2, 1, 11 * ppq]])
  assert.deepEqual(read.timing.items.slice(0, 2).map(at => [at.tick, at.tempo_bpm, at.meter.numerator]), [[0, 80, 4], [4 * ppq, 120, 3]])

  const notes = [note(0, 40, 3 * ppq / 4), note(ppq, 43, ppq / 3)]
  await refused('add_phrase', { ...here, part_id: guitar.id, notes })
  await refused('edit_notes', { ...here, part_id: guitar.id, start_tick: 0, end_tick: ppq, notes: [], remove_count: 1 })
  const phrase = { ...here, new_part: { name: 'Bass', program: 33 }, notes }
  const saved = await did('add_phrase', phrase)
  assert.equal(saved.added_notes, 2)
  assert.equal((await refused('add_phrase', phrase)).code, 'conflict')
  // The first note fits. The second overlaps a note of the bass, so neither is kept.
  const bass = { project_id: id, revision: saved.revision, part_id: saved.part_id }
  await refused('add_phrase', { ...bass, notes: [note(4 * ppq, 40), notes[0]] })
  const roll = (await did('read_notes', { ...bass, offset: 1 })).notes
  assert.deepEqual([roll.total, roll.items.map(note => note.pitch)], [2, [43]])
  const [part] = (await editor('open', { id })).parts
  assert.deepEqual([part.notes, part.program], [notes, 33])

  const range = { project_id: id, revision: saved.revision, part_id: guitar.id, start_tick: 4 * ppq, end_tick: 14 * ppq }
  const source = await did('arrangement_source', range)
  assert.deepEqual(source.notes.items.map(note => pick(note, 'pitch', 'tick')), [[42, 4 * ppq], [40, 7 * ppq], [42, 11 * ppq]])
  assert.deepEqual(source.bars.items.map(bar => pick(bar, 'number', 'start_tick', 'end_tick')),
    [[2, 4 * ppq, 7 * ppq], [1, 7 * ppq, 11 * ppq], [2, 11 * ppq, 14 * ppq]])
  assert.deepEqual(source.timing.items.map(at => [at.tick, at.meter.numerator, at.tempo_bpm]), [[4 * ppq, 3, 120], [7 * ppq, 4, 80], [11 * ppq, 3, 120]])
  const page = await did('arrangement_source', { ...range, timing_offset: 1, bars_offset: 2 })
  assert.deepEqual([page.timing.items, page.bars.items, page.notes], [source.timing.items.slice(1), source.bars.items.slice(2), source.notes])
  assert.equal((await editor('export', { id, format: 'original' })).data, gp)
})

// A bass with a program of its own, drums, and a lead of nothing but notes.
async function riff(t, options) {
  const lane = await studio(t, options)
  const channel = (tick, ...bytes) => ({ tick, kind: 'channel', bytes }), end = { tick: 5760, kind: 'meta', type: 0x2f, data: [] }
  const played = (number, notes) => notes.flatMap(([tick, key, length]) => [channel(tick, 0x90 | number, key, 90), channel(tick + length, 0x80 | number, key, 40)])
    .sort((a, b) => a.tick - b.tick)
  const line = [[0, 40], [480, 40], [960, 43], [1440, 45], [1920, 40], [2880, 38], [3840, 40]].map(([tick, key]) => [tick, key, 240])
  const midi = midiSourceFromTracks([[channel(0, 0xc1, 33), ...played(1, line), end], [channel(0, 0xc9, 25), ...played(9, [[0, 38, 120]]), end],
    [...played(2, [[0, 64, 960], [1680, 67, 480], [1920, 72, 240]]), end]], { ppq: 480 })
  const song = await lane.editor('import', { name: 'riff.mid', data: inBase64(exportMidiSource(midi)) })
  const tracks = async () => (await lane.did('inspect', { project_id: song.id })).tracks.items
  const change = (kind, revision, question) => lane.did(kind, { project_id: song.id, revision, ...question })
  const refusal = (kind, revision, question) => lane.refused(kind, { project_id: song.id, revision, ...question })
  return { ...lane, song, tracks, change, refusal, open: () => lane.editor('open', { id: song.id }) }
}

test('a range is given back with its corrections, and the rest stays as it was', async t => {
  const { song, tracks, change, refusal, open } = await riff(t)
  const [bass] = await tracks()
  assert.deepEqual(pick(bass, 'editable', 'instrument', 'level', 'pan'), [true, 'Electric Bass (finger)', 100, 64])
  const barTwo = { part_id: bass.id, start_tick: 1920, end_tick: 3840 }
  const read = await change('read_notes', song.revision, barTwo)
  assert.deepEqual(read.notes.items.map(note => pick(note, 'bar', 'beat', 'pitch')), [[2, 1, 40], [2, 3, 38]])
  const [first, second] = read.notes.items.map(({ tick, duration, pitch, velocity }) => ({ tick, duration, pitch, velocity }))
  assert.match((await refusal('edit_notes', song.revision, { ...barTwo, notes: [{ ...first, tick: 0 }], remove_count: 2 })).message, /in the range/)
  const clash = (await refusal('edit_notes', song.revision, { ...barTwo, notes: [first, { ...first, tick: 2000 }], remove_count: 1 })).message
  for (const word of ['2000', '1920', bass.name]) assert.ok(clash.includes(word), clash)
  assert.equal((await open()).revision, song.revision)

  const fixed = { ...barTwo, notes: [{ ...first, velocity: 110 }, { ...second, duration: 480 }, { ...first, tick: 3360, pitch: 45 }], remove_count: 0 }
  const saved = await change('edit_notes', song.revision, fixed)
  assert.deepEqual(pick(saved, 'added', 'changed', 'removed'), [1, 2, 0])
  const before = new Map(song.tracks[0].notes.map(note => [note.id, note])), after = (await open()).tracks[0].notes
  const other = after.filter(note => before.has(note.id) && JSON.stringify(before.get(note.id)) !== JSON.stringify(note))
  assert.deepEqual(other.map(note => pick(note, 'tick', 'velocity', 'duration')), [[1920, 110, 240], [2880, 90, 480]])
  assert.deepEqual(after.filter(note => !before.has(note.id)).map(note => pick(note, 'tick', 'pitch')), [[3360, 45]])
  assert.equal((await refusal('edit_notes', song.revision, { ...barTwo, notes: [], remove_count: 3 })).code, 'conflict')
  // Giving a range back as it is saves nothing.
  assert.equal((await change('edit_notes', saved.revision, fixed)).revision, saved.revision)
  // A note can come where one sounded that is not given back.
  const later = await change('edit_notes', saved.revision, { ...barTwo, notes: [{ ...first, tick: first.tick + 60 }], remove_count: 3 })
  assert.deepEqual(pick(later, 'added', 'removed'), [1, 3])
})

test('a phrase for the bars of a track is tried where their notes were, on the channel of the track', async t => {
  const { song, tracks, change, refusal, open } = await riff(t)
  const [bass, drums] = await tracks(), draft_part_id = randomUUID()
  const kit = { name: 'Beat', percussion: true }
  const over = (track, start_tick, end_tick) => ({ part_id: track.id, start_tick, end_tick })
  const beat = { draft_part_id, new_part: kit, notes: [note(0, 38, 240), note(480, 42)] }
  // Beside the drums that stay, the same key would sound twice at once.
  await refusal('validate_phrase', song.revision, beat)
  assert.equal((await change('validate_phrase', song.revision, { ...beat, replaces: over(drums, 0, 1920) })).channel, 9)
  assert.equal((await change('validate_phrase', song.revision,
    { draft_part_id, new_part: { name: 'Bass', program: 33 }, notes: [note(0, 40, 1920)], replaces: over(bass, 0, 1920) })).channel, 1)
  // What the bars do not hold stays, so a note cannot run into it.
  await refusal('validate_phrase', song.revision,
    { draft_part_id, new_part: { name: 'Bass', program: 33 }, notes: [note(0, 40, 2000)], replaces: over(bass, 0, 1920) })
  const piano = { ...beat, new_part: { name: 'Piano', program: 0 }, replaces: over(drums, 0, 1920) }
  assert.match((await refusal('validate_phrase', song.revision, piano)).message, /percussion:true/)
  await refusal('validate_phrase', song.revision, { ...beat, replaces: over(bass, 0, 1920) })
  // The musician can also add it as a part, which needs an instrument.
  const unnamed = { draft_part_id, new_part: { name: 'Bass' }, notes: [note(0, 40, 1920)], replaces: over(bass, 0, 1920) }
  assert.match((await refusal('validate_phrase', song.revision, unnamed)).message, /MIDI program/)
  assert.equal((await open()).revision, song.revision)
})

test('only what is said is taken away, and an emptied track stays', async t => {
  const { song, tracks, change, refusal, open } = await riff(t)
  const lead = (await tracks())[2], barTwo = { part_id: lead.id, start_tick: 1920, end_tick: 3840 }
  // As after reading one page of a range that has more, and with notes in mind that are not there.
  for (const remove_count of [0, 2]) {
    assert.match((await refusal('edit_notes', song.revision, { ...barTwo, notes: [], remove_count })).message, /remove_count to 1/)
  }
  // The note that sounds on into the range started before it.
  const cleared = await change('edit_notes', song.revision, { ...barTwo, notes: [], remove_count: 1 })
  assert.deepEqual((await change('read_notes', cleared.revision, barTwo)).notes.items.map(note => pick(note, 'tick', 'pitch')), [[1680, 67]])
  const louder = await change('edit_track', cleared.revision, { part_id: lead.id, program: 30, level: 80 })
  const emptied = await change('edit_notes', louder.revision, { part_id: lead.id, start_tick: 0, end_tick: 5760, notes: [], remove_count: 2 })
  assert.deepEqual(pick((await tracks())[2], 'id', 'note_count', 'program', 'level'), [lead.id, 0, 30, 80])

  // The notes of an added part change the same way, and the part beside it stays.
  const three = [0, 480, 960].map(tick => note(tick, 64, 240, 70))
  let { revision } = emptied
  for (const name of ['Pad', 'Bells']) ({ revision } = await change('add_phrase', revision, { new_part: { name, program: 89 }, notes: three }))
  const pad = (await tracks()).find(track => track.name === 'Pad')
  await change('edit_notes', revision, { part_id: pad.id, start_tick: 0, end_tick: 960, notes: [{ ...three[0], velocity: 99 }], remove_count: 1 })
  assert.deepEqual((await open()).parts.map(part => part.notes.map(note => pick(note, 'tick', 'velocity'))),
    [[[0, 99], [960, 70]], [[0, 70], [480, 70], [960, 70]]])
})

test('how tracks and parts sound is set, and set back to what the file says', async t => {
  const { song, tracks, change, refusal, open, editor } = await riff(t)
  const [bass, , lead] = await tracks()
  const set = async (revision, part_id, sound) => (await change('edit_track', revision, { part_id, ...sound })).revision
  let revision = await set(await set(song.revision, lead.id, { pan: 90 }), bass.id, { program: 35, level: 80 })
  for (const [name, notes] of [['Pad', [note(0, 64)]], ['Bells', [note(960, 76)]]]) {
    ({ revision } = await change('add_phrase', revision, { new_part: { name, program: 89 }, notes }))
  }
  const named = async name => (await tracks()).find(track => track.name === name)
  revision = await set(revision, (await named('Pad')).id, { name: 'Strings', program: 48, pan: 20 })
  const [strings, bells, lower, , upper] = await tracks()
  assert.deepEqual([strings, bells, lower, upper].map(track => pick(track, 'name', 'instrument', 'level', 'pan')),
    [['Strings', 'String Ensemble 1', 100, 20], ['Bells', 'Pad 2 (warm)', 100, 64], [bass.name, 'Fretless Bass', 80, 64], [lead.name, 'Acoustic Grand Piano', 100, 90]])
  assert.equal(lower.file_program, 33)
  await refusal('edit_track', revision, { part_id: bass.id, name: 'Other' })
  await refusal('remove_part', revision, { part_id: bass.id })
  // What is set already is no new version for others to catch up with.
  assert.equal(await set(revision, strings.id, { program: 48, level: 100 }), revision)
  // As the file has it, a track has no setting of its own, and the file plays all of its instruments.
  revision = await set(revision, bass.id, { program: 33, level: 100 });
  ({ revision } = await change('remove_part', revision, { part_id: strings.id }))
  const opened = await open()
  assert.deepEqual(opened.parts.map(part => part.name), ['Bells'])
  assert.deepEqual(opened.tracks.filter(track => track.sound).map(track => [track.name, track.sound]), [[lead.name, { pan: 90 }]])
  // An instrument that the musician chose for all of a track stays, also where it is the file's.
  const chosen = await editor('save', { id: song.id, revision, sounds: { [bass.id]: { program: 33 } } })
  revision = await set(chosen.revision, bass.id, { program: 33, level: 70 })
  assert.deepEqual((await open()).tracks[0].sound, { program: 33, level: 70 })
  // Added drums play the kit of the file until they are given one.
  const fill = await change('add_phrase', revision, { new_part: { name: 'Fill', percussion: true }, notes: [note(480, 38, 120)] })
  assert.equal((await named('Fill')).instrument, undefined)
  await set(fill.revision, fill.part_id, { program: 0 })
  assert.deepEqual(pick(await named('Fill'), 'percussion', 'program'), [true, 0])
})

test('a WAV keeps its samples under an edit', async t => {
  const { did, refused, editor } = await studio(t)
  const data = inBase64(await wave(Array(32).fill(0.25), { channels: 1, bits: 16 }).arrayBuffer())
  const { id } = await editor('import', { name: 'take.wav', data })
  const seen = await did('inspect', { project_id: id })
  assert.deepEqual([seen.audio.frames, seen.audio.peaks], [32, undefined])
  const edit = { project_id: id, revision: seen.revision, start_frame: 4, end_frame: 20, gain_db: -2.5, fade_in_frames: 2, fade_out_frames: 3 }
  const { audio } = await did('edit_audio', edit)
  assert.deepEqual(pick(audio.edit, 'startFrame', 'endFrame', 'gainDb'), [4, 20, -2.5])
  assert.deepEqual((await editor('open', { id })).audio.edit, audio.edit)
  assert.equal((await refused('edit_audio', edit)).code, 'conflict')
  await refused('add_note', { ...note(0, 40), project_id: id, revision: seen.revision, part_id: 'none' })
  assert.equal((await editor('export', { id, format: 'original' })).data, data)
})

test('rows that do not fit one line follow the answer, and the page ends before a row that never fits', async t => {
  const limit = 20000
  const { did, editor, ask, restart } = await studio(t, { sizes: { max_reply_bytes: limit } })
  const song = await editor('new', { title: 'Long part IDs' })
  const ids = ['a'.repeat(limit / 2), 'b'.repeat(limit / 2), 'c'.repeat(limit)]
  await editor('save', { id: song.id, revision: song.revision, parts: ids.map((id, channel) => ({ ...song.parts[0], id, channel })) })
  const { tracks } = await did('inspect', { project_id: song.id })
  assert.deepEqual([tracks.items.map(track => track.id), tracks.total, tracks.next_offset], [ids.slice(0, 2), 3, 2])
  // The next row does not fit any line: the program ends, and the worker starts it again.
  assert.equal(await ask('inspect', { project_id: song.id, offset: 2 }), undefined)
  await restart()
  assert.deepEqual(await did('count'), { total: 1 })
})

test('a request is read whole with one opening, and each tempo by halving the map', async t => {
  const events = 512, last = 510
  // The last two events share a tick, where the later one is in force.
  const { ask, did, editor, folder } = await studio(t, { intercept: `async (root, request) => {
    const value = await run(root, request)
    if (request.op !== 'open') return value
    const { appendFileSync, writeFileSync } = await import('node:fs'), log = root + '/../'
    appendFileSync(log + 'opened', '.')
    let reads = 0
    value.tempos = Array.from({ length: ${events} }, (_, i) => ({ get tick() { reads++; return Math.min(i, ${last}) }, bpm: 60 + i }))
    process.nextTick(() => setTimeout(() => writeFileSync(log + 'reads', String(reads)), 100))
    return value
  }` })
  const song = await editor('new', { title: 'Window scan' }), notes = Array.from({ length: 201 }, (_, i) => note(i * 12, 40, 10))
  const part = { ...song.parts[0], notes }, { revision } = await editor('save', { id: song.id, revision: song.revision, parts: [part] })
  const asked = { project_id: song.id, revision, part_id: part.id, start_tick: 0, end_tick: 201 * 12 }
  const { result } = await ask('arrangement_source', { ...asked, check_windows: true })
  assert.deepEqual(result.notes.items.map(note => note.tick), notes.map(note => note.tick))
  assert.deepEqual(new Map(result.timing.items.map(at => [at.tick, at.tempo_bpm])),
    new Map([...Array.from({ length: last }, (_, tick) => [tick, 60 + tick]), [last, 60 + events - 1]]))
  assert.equal(await readFile(join(folder, 'opened'), 'utf8'), '.')
  await new Promise(resolve => setTimeout(resolve, 200))
  // One pass finds the changes. Each is then found by halving the map.
  assert.ok(Number(await readFile(join(folder, 'reads'), 'utf8')) <= events * 12)
  // A page at a time gives the same rows.
  assert.equal((await did('read_notes', { ...asked, offset: 200 })).notes.items[0].tick, 2400)
})

test('a save is refused only when the writer says that nothing was saved', async t => {
  const { song, tracks, ask, open, restart, root, editor } = await riff(t)
  const [bass] = await tracks()
  const after = how => `async (root, request) => { const value = await run(root, request); if (request.op === 'save') { ${how} } return value }`
  const lost = [
    'process.exit(1)',
    "throw Object.assign(new Error('Disk'), { code: 'EIO', studioSaveDisposition: 'unconfirmed' })",
    "Object.defineProperty(value, 'revision', { get() { throw new Error('Lost receipt') } })",
    'throw null',
    "throw { get studioSaveDisposition() { throw new Error('Lost disposition') } }",
  ]
  for (const [index, how] of lost.entries()) {
    await restart(after(how))
    const answer = await ask('edit_notes', { project_id: song.id, revision: (await open()).revision, part_id: bass.id,
      start_tick: index * 480, end_tick: index * 480 + 1, notes: [], remove_count: 1 })
    assert.equal(answer?.status, index === 0 ? undefined : 'outcome_unknown', how)
  }
  assert.deepEqual((await open()).tracks[0].notes.map(note => note.tick), [2880, 3840])
  await restart()
  // A MIDI file that the TUI keeps has no place for a setting: that save was surely not made.
  await writeFile(join(root, 'song.json'), JSON.stringify((await open()).midi))
  const native = (await editor('list')).projects.find(project => project.id.startsWith('native-')).id
  const answer = await ask('edit_track', { project_id: native, revision: (await editor('open', { id: native })).revision, part_id: bass.id, level: 80 })
  assert.equal(answer.status, 'failed_before_effect')
})

test('a phrase that was saved without an answer is found, whatever was saved after it', async t => {
  const { ask, did, refused, editor, root, restart } = await studio(t, { intercept:
    "async (root, request) => { const value = await run(root, request); if (request.op === 'save') process.exit(1); return value }" })
  const song = await editor('new', { title: 'Practice' })
  const phrase = { project_id: song.id, revision: song.revision, draft_part_id: randomUUID(), new_part: { name: 'Bass', program: 33 }, notes: [note(240, 40)] }
  assert.equal(await ask('apply_phrase', phrase), undefined)
  await restart()
  const saved = await editor('open', { id: song.id })
  assert.equal(saved.parts.at(-1).id, phrase.draft_part_id)
  // The song is at another revision now, and which editor saved that is not known without its record.
  const folder = join(root, 'studio-' + song.id), record = join(folder, 'next-' + song.revision)
  await rename(record, join(folder, 'lost'))
  assert.equal((await ask('apply_phrase', phrase)).status, 'outcome_unknown')
  await rename(join(folder, 'lost'), record)
  const changed = await editor('save', { id: song.id, revision: saved.revision, parts: saved.parts.slice(0, -1) })
  assert.deepEqual(await did('apply_phrase', phrase), { revision: saved.revision })
  assert.equal((await editor('open', { id: song.id })).revision, changed.revision)
  // Another phrase at that revision was surely not saved.
  assert.equal((await refused('apply_phrase', { ...phrase, draft_part_id: randomUUID() })).code, 'conflict')
})
