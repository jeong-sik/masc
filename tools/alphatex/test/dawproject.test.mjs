import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, readdir, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { crc32, deflateRawSync } from 'node:zlib'
import { importDawproject } from '../dawproject.mjs'
import { importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { studioCommand } from '../studio-command.mjs'

// Construct independent DEFLATE archives, including intentionally duplicate
// central directory entries and malformed metadata for boundary tests.
function zip(entries) {
  const contents = [], directory = []
  let offset = 0
  for (const { name, text, size, checksum, mode } of entries) {
    const file = Buffer.from(name), raw = Buffer.from(text), compressed = deflateRawSync(raw)
    const local = Buffer.alloc(30), record = Buffer.alloc(46)
    local.writeUInt32LE(0x04034b50); local.writeUInt16LE(20, 4); local.writeUInt16LE(8, 8)
    local.writeUInt32LE(checksum ?? crc32(raw), 14); local.writeUInt32LE(compressed.length, 18)
    local.writeUInt32LE(size ?? raw.length, 22); local.writeUInt16LE(file.length, 26)
    record.writeUInt32LE(0x02014b50); record.writeUInt16LE(0x314, 4)
    local.copy(record, 6, 4, 30); record.writeUInt32LE((mode ?? 0) * 65536, 38); record.writeUInt32LE(offset, 42)
    contents.push(local, file, compressed); directory.push(record, file)
    offset += local.length + file.length + compressed.length
  }
  const central = Buffer.concat(directory), footer = Buffer.alloc(22)
  footer.writeUInt32LE(0x06054b50); footer.writeUInt16LE(entries.length, 8); footer.writeUInt16LE(entries.length, 10)
  footer.writeUInt32LE(central.length, 12); footer.writeUInt32LE(offset, 16)
  return Buffer.concat([...contents, central, footer])
}

const note = '<Note time="0" duration="3" channel="0" key="65" vel="0.75" rel="0.25"/>'
const midiClip = '<Clip time="2" duration="2.5" playStart="1"><Notes>' + note + '<Note time="3" duration="2" channel="0" key="58" vel="1"/></Notes></Clip>'
const timeline = '<Lanes track="bass"><Clips>' + midiClip + '</Clips></Lanes>'
const arrangement = extra => '<Project version="1.0"><Application name="Test"/><Transport><Tempo value="100" unit="bpm"/><TimeSignature numerator="7" denominator="8"/></Transport><Structure><Track name="Group"><Track id="bass" name="베이스"/></Track><Track id="lead" name="Lead"><Channel><Devices><Vst3Plugin/></Devices></Channel></Track></Structure><Arrangement>' + extra + '</Arrangement></Project>'
const xml = arrangement('<Lanes timeUnit="beats">' + timeline + '<Lanes track="lead"><Clips><Clip time="2" playStop="1"><Clips><Clip time="0.5" duration="0.5"><Notes>' + note + '</Notes></Clip></Clips></Clip><Clip time="3" duration="2" enable="false"><Notes>' + note + '</Notes></Clip></Clips></Lanes><Audio><File path="../../outside.wav" external="true"/></Audio></Lanes><TempoAutomation unit="bpm"><RealPoint time="4" value="120"/></TempoAutomation><TimeSignatureAutomation><TimeSignaturePoint time="4" numerator="4" denominator="4"/></TimeSignatureAutomation>')
const archive = text => zip([{ name: 'project.xml', text }])
const compact = n => [n.tick, n.duration, n.pitch, n.velocity]

test('arranged DAWproject edits and MIDI export retain source archive, track routing and conductor', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-dawproject-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const run = request => studioCommand(root, request)
  const data = zip([{ name: 'project.xml', text: xml }, { name: 'plugins/unused.vstpreset', text: 'unopened' }]).toString('base64')
  const song = await run({ op: 'import', name: 'demo.dawproject', data })
  assert.equal(song.kind, 'dawproject')
  assert.equal(song.ppq, 960)
  assert.deepEqual(song.tracks.map(track => [track.name, track.channel]), [['베이스', 0], ['Lead', 1]])
  assert.deepEqual(song.tracks[0].notes.map(compact), [[1920, 1920, 65, 95], [3840, 480, 58, 127]])
  assert.deepEqual(song.tracks[1].notes.map(compact), [[2400, 480, 65, 95]])
  assert.deepEqual(song.tempos, [{ tick: 0, bpm: 100 }, { tick: 3840, bpm: 120 }])
  assert.deepEqual(song.meters, [{ tick: 0, numerator: 7, denominator: 8 }, { tick: 3840, numerator: 4, denominator: 4 }])
  assert.ok(song.warnings.some(warning => warning.includes('Audio')))
  assert.ok(song.warnings.some(warning => warning.includes('Plug-ins')))
  assert.ok(song.warnings.some(warning => warning.includes('separate playback channels')))
  assert.deepEqual(song.source, { name: 'demo.dawproject', data })
  const saved = await run({ op: 'save', id: song.id, revision: song.revision,
    edits: [{ kind: 'change', id: song.tracks[0].notes[0].id, pitch: 42 }] })
  const copy = await run({ op: 'save-as', id: song.id, revision: saved.revision, title: 'Alternative' })
  assert.deepEqual((await run({ op: 'open', id: copy.id })).warnings, song.warnings)
  assert.deepEqual((await run({ op: 'export', id: copy.id, format: 'original' })), song.source)
  const exported = await run({ op: 'export', id: copy.id, format: 'midi' })
  const perf = midiSourcePattern(importMidiSource(Buffer.from(exported.data, 'base64')))
  assert.deepEqual(perf.notes.toSorted((a, b) => a.start - b.start).map(n => [n.start, n.duration, n.pitch, n.channel]), [[1920, 1920, 42, 0], [2400, 480, 65, 1], [3840, 480, 58, 0]])
  assert.ok(perf.events.some(e => e.bytes?.[0] === 0x80 && e.bytes[1] === 42 && e.bytes[2] === 32))
})

test('unsupported musical timing, loops and aliases fail without publishing a partial import', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-dawproject-admission-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  for (const [invalid, expected] of [
    [xml.replace('timeUnit="beats"', 'timeUnit="ticks"'), /unknown note\/transport time unit/],
    [xml.replace('playStart="1"', 'playStart="1" contentTimeUnit="seconds"'), /another time unit/],
    [xml.replace('<Clip time="2" duration="2.5" playStart="1"><Notes>', '<Clip time="2" duration="2.5" playStart="1"><Notes timeUnit="seconds">'), /changes time unit inside a clip/],
    [xml.replace('<TempoAutomation unit="bpm">', '<TempoAutomation unit="hertz">'), /tempo automation in BPM/],
    [xml.replace('<TempoAutomation unit="bpm">', '<TempoAutomation unit="beats">'), /tempo automation in BPM/],
    // Sixteen notes of one pitch at once need more layers than free channels.
    [xml.replace(midiClip, '<Clip time="0" duration="2"><Notes>' + Array(16).fill('<Note time="0" duration="1" channel="0" key="60" vel="1"/>').join('') + '</Notes></Clip>'),
      /one pitch on "베이스" need more MIDI channels than one port holds/],
    // A tempo lane naming no time unit on an arrangement in seconds.
    [xml.replace('timeUnit="beats"', 'timeUnit="seconds"').replace('<TempoAutomation unit="bpm">', '<TempoAutomation>'), /names no time unit/],
    // Tempo changes inside the lanes would move the notes after them.
    [xml.replace('<Tempo value="100" unit="bpm"/>', '<Tempo id="tempo" value="100" unit="bpm"/>')
      .replace('<Lanes track="bass">', '<Lanes track="bass"><Points><Target parameter="tempo"/><RealPoint time="2" value="60"/></Points>'), /automation inside arrangement lanes/],
    [xml.replace('<Lanes track="bass">', '<Lanes track="bass"><TempoAutomation unit="bpm"><RealPoint time="2" value="60"/></TempoAutomation>'), /automation inside arrangement lanes/],
    [xml.replace('playStart="1"', 'playStart="1" loopStart="2" loopEnd="1"'), /invalid clip loop/],
    [xml.replace('playStart="1"', 'playStart="1" reference="x"'), /linked clips/],
    [xml.replace('<RealPoint time="4" value="120"/>', '<RealPoint time="4" value="120" interpolation="linear"/><RealPoint time="6" value="150"/>'), /tempo ramps/],
    [xml.replace('value="100" unit="bpm"', 'value="0" unit="bpm"'), /tempo/],
    [xml.replace('channel="0" key="65"', 'channel="16" key="65"'), /note channel/],
    [arrangement('<Lanes><Audio><File path="elsewhere.wav"/></Audio></Lanes>'), /no audible MIDI/],
  ]) {
    await assert.rejects(studioCommand(root, { op: 'import', name: 'invalid.dawproject', data: archive(invalid).toString('base64') }), expected)
  }
  assert.deepEqual(await readdir(root), [])
})

// Cubase 14 writes its timeline in seconds, and the time unit of its tempo
// and meter lanes in `unit`, with tempo values in BPM.
test('a Cubase export in seconds places clips, notes, tempo and meter through its tempo map', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-dawproject-seconds-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  // 120 BPM for two seconds (four beats), then 60 BPM. The clip starts at one
  // second, beat 2. The second note crosses the tempo change: from 1.75 s
  // (beat 3.5) to 2.25 s (beat 4.25). The third starts at 2.5 s, beat 4.5.
  const notes = '<Note time="0" duration="0.5" channel="0" key="60" vel="1"/><Note time="0.75" duration="0.5" channel="0" key="62" vel="1"/>' +
    '<Note time="1.5" duration="1" channel="0" key="64" vel="1"/>'
  const cubase = '<Project version="1.0"><Application name="Cubase" version="14.0.32"/><Transport><Tempo unit="bpm" value="120"/><TimeSignature numerator="4" denominator="4"/></Transport>' +
    '<Structure><Track id="id1" name="Keys"/></Structure><Arrangement><Lanes timeUnit="seconds"><Lanes track="id1"><Clips>' +
    '<Clip time="1" duration="3" name="Riff" enable="true"><Notes>' + notes + '</Notes></Clip></Clips></Lanes></Lanes>' +
    '<TempoAutomation unit="seconds"><RealPoint time="0" value="120" interpolation="hold"/><RealPoint time="2" value="60" interpolation="hold"/></TempoAutomation>' +
    '<TimeSignatureAutomation unit="seconds"><TimeSignaturePoint time="0" numerator="4" denominator="4"/><TimeSignaturePoint time="2" numerator="3" denominator="4"/></TimeSignatureAutomation>' +
    '</Arrangement></Project>'
  const song = await studioCommand(root, { op: 'import', name: 'cubase.dawproject', data: archive(cubase).toString('base64') })
  assert.deepEqual(song.tracks[0].notes.map(n => [n.tick, n.duration, n.pitch]), [[1920, 960, 60], [3360, 720, 62], [4320, 960, 64]])
  assert.deepEqual(song.tempos, [{ tick: 0, bpm: 120 }, { tick: 3840, bpm: 60 }])
  assert.deepEqual(song.meters, [{ tick: 0, numerator: 4, denominator: 4 }, { tick: 3840, numerator: 3, denominator: 4 }])
  assert.ok(!song.warnings.some(warning => warning.includes('Initial tempo')))
  // The clip ends at 4 s: four beats, then two more at 60 BPM.
  assert.equal(midiSourcePattern(importMidiSource((await importDawproject('cubase.dawproject', archive(cubase))).bytes)).ticks, 6 * 960)
})

test('DAWproject reads only a single bounded regular root XML entry', async () => {
  const manifest = { name: 'project.xml', text: xml }
  for (const [bytes, expected] of [
    [zip([]), /missing root/],
    [zip([manifest, manifest]), /multiple project.xml/],
    [zip([{ ...manifest, mode: 0o120777 }]), /regular project.xml/],
    [zip([{ ...manifest, size: 17 * 1024 * 1024 }]), /exceeds/],
    [zip([{ ...manifest, checksum: 1 }]), /damaged/],
    [archive('<!DOCTYPE Project [<!ENTITY s SYSTEM "file:///unused">]>' + xml), /document types/],
    [archive(xml.replace('version="1.0"', 'version="2.0"')), /version 1.0/],
    [zip([{ name: 'nested/project.xml', text: xml }]), /missing root/],
  ]) await assert.rejects(importDawproject('bad.dawproject', bytes), expected)
})

test('beat loops expand intro, repeated sections and final partial pass on the performance timeline', async () => {
  const pattern = '<Notes><Note time="0.25" duration="0.25" key="40" vel="1"/><Note time="1" duration="0.5" key="44" vel="1"/><Note time="2.5" duration="1" key="48" vel="1"/></Notes>'
  const loop = attr => arrangement('<Lanes track="bass"><Clips><Clip time="2" duration="5.25" playStart="0.25" ' + attr + '>' + pattern + '</Clip></Clips></Lanes>')
  const file = await importDawproject('loop.dawproject', archive(loop('loopStart="1" loopEnd="3"')))
  const perf = midiSourcePattern(importMidiSource(file.bytes))
  assert.deepEqual(perf.notes.toSorted((a, b) => a.start - b.start).map(n => [n.pitch, n.start / 960, n.duration / 960]),
    [[40, 2, 0.25], [44, 2.75, 0.5], [48, 4.25, 0.5], [44, 4.75, 0.5], [48, 6.25, 0.5], [44, 6.75, 0.5]])
  assert.equal(perf.ticks, 7.25 * 960)
  await assert.rejects(importDawproject('large.dawproject', archive(loop('loopStart="1" loopEnd="1.002"').replace('duration="5.25"', 'duration="2400"'))), /expanded arrangement/)
  await assert.rejects(importDawproject('chase.dawproject', archive(loop('loopStart="1.25" loopEnd="3"'))), /sustained note crosses/)
})

test('nominally linear flat segments and same-time jumps convert to exact tempo steps', async () => {
  const linear = '<RealPoint time="4" value="100" interpolation="linear"/><RealPoint time="4" value="150" interpolation="linear"/><RealPoint time="5" value="150" interpolation="linear"/><RealPoint time="5" value="120" interpolation="linear"/>'
  const file = await importDawproject('steps.dawproject', archive(xml.replace('<RealPoint time="4" value="120"/>', linear)))
  const perf = midiSourcePattern(importMidiSource(file.bytes))
  assert.deepEqual(perf.events.filter(e => e.type === 0x51).map(e => [e.tick, e.data]),
    [[0, [9, 39, 192]], [3840, [6, 26, 128]], [4800, [7, 161, 32]]])
})

test('overlapping notes of one pitch on a track go to a further layer of it, on a free channel', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-dawproject-layers-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  // The bass's second note starts at beat 3, while its first, of the same
  // key, sounds until beat 4; the clip cuts it at beat 4.5.
  const overlapping = xml.replace('key="58"', 'key="65"').replace('time="3" duration="2"', 'time="2" duration="2"')
  const song = await studioCommand(root, { op: 'import', name: 'layers.dawproject', data: archive(overlapping).toString('base64') })
  const byName = Object.fromEntries(song.tracks.map(track => [track.name, [track.channel, track.notes.map(compact)]]))
  assert.deepEqual(byName, { '베이스': [0, [[1920, 1920, 65, 95]]], '베이스 (2)': [2, [[2880, 1440, 65, 127]]], Lead: [1, [[2400, 480, 65, 95]]] })
  assert.ok(song.warnings.some(warning => warning.includes('further layers')))
  // A layer is never named like another track.
  const named = overlapping.replace('<Track id="lead" name="Lead">', '<Track id="lead" name="베이스 (2)">')
  const renamed = await studioCommand(root, { op: 'import', name: 'named.dawproject', data: archive(named).toString('base64') })
  assert.deepEqual(renamed.tracks.map(track => track.name).sort(), ['베이스', '베이스 (2)', '베이스 (3)'])
  // A note that starts as the last of its pitch ends needs no layer.
  const touching = xml.replace('key="58"', 'key="65"')
  const next = await studioCommand(root, { op: 'import', name: 'touching.dawproject', data: archive(touching.replace('time="3" duration="2"', 'time="2" duration="2"').replace('duration="3" channel="0" key="65" vel="0.75" rel="0.25"/><Note time="2"', 'duration="2" channel="0" key="65" vel="0.75" rel="0.25"/><Note time="2"')).toString('base64') })
  assert.deepEqual(next.tracks.map(track => track.name).sort(), ['Lead', '베이스'])
})

test('independent drum tracks keep MIDI channel ten, and a drum note ends where the next of its pitch starts', async () => {
  const drums = (bass, lead) => '<Lanes><Notes track="bass">' + bass + '</Notes><Notes track="lead">' + lead + '</Notes></Lanes>'
  const hit = (time, duration, key = 36, vel = 1) => `<Note time="${time}" duration="${duration}" channel="9" key="${key}" vel="${vel}"/>`
  const played = async lanes => {
    const file = await importDawproject('drums.dawproject', archive(arrangement(lanes)))
    return { file, notes: midiSourcePattern(importMidiSource(file.bytes)).notes.map(n => [n.channel, n.pitch, n.start, n.duration, n.velocity]).sort((a, b) => a[2] - b[2] || a[1] - b[1]) }
  }
  assert.deepEqual((await played(drums(hit(0, 1), hit(0, 0.5, 38)))).notes, [[9, 36, 0, 960, 127], [9, 38, 0, 480, 127]])
  const cut = await played(drums(hit(0, 1), hit(0.5, 1)))
  assert.deepEqual(cut.notes, [[9, 36, 0, 480, 127], [9, 36, 480, 960, 127]])
  assert.ok(cut.file.warnings.some(warning => warning.includes('end where the next one starts')))
  // Two hits of one pitch at one moment play once: on the earlier track, as
  // long as the longer and as loud as the louder.
  const once = await played(drums(hit(0, 0.5, 36, 0.5), hit(0, 1)))
  assert.deepEqual(once.notes, [[9, 36, 0, 960, 127]])
  // One tick apart, the later track's hit first, there is no tick to end it
  // before the next attack: the two are one hit too.
  const tick = 1 / 960
  const close = await played(drums(hit(tick, 1), hit(0, 1)))
  assert.deepEqual([close.notes, midiSourcePattern(importMidiSource(close.file.bytes)).diagnostics], [[[9, 36, 0, 961, 127]], []])
  // A track whose only hits double another's is named as left out.
  assert.ok(close.file.warnings.some(warning => warning.includes('"베이스" only doubles drum hits')))
  // On one track too, a drum note ends rather than moving to a layer.
  assert.deepEqual((await played(drums(hit(0, 1) + hit(0.5, 1), ''))).notes, [[9, 36, 0, 480, 127], [9, 36, 480, 960, 127]])
  assert.ok(once.file.warnings.some(warning => warning.includes('play once')))
})

test('adjacent drum keys keep their release before the next attack in SMF track order', async () => {
  const noteAt = beat => '<Note time="' + beat + '" duration="1" channel="9" key="36" vel="1"/>'
  const lanes = (bass, lead) => '<Lanes><Notes track="bass">' + bass + '</Notes><Notes track="lead">' + lead + '</Notes></Lanes>'
  for (const timeline of [lanes(noteAt(0), noteAt(1)), lanes(noteAt(0) + noteAt(1), '')]) {
    const file = await importDawproject('adjacent.dawproject', archive(arrangement(timeline)))
    const perf = midiSourcePattern(importMidiSource(file.bytes))
    assert.deepEqual(perf.diagnostics, [])
    assert.deepEqual(perf.events.filter(e => e.tick === 960 && e.kind === 'channel').map(e => e.bytes[0]), [0x89, 0x99])
  }
  // A later track's note ending as an earlier track's starts would be
  // released after that attack; it ends a tick before.
  const reverse = await importDawproject('reverse.dawproject', archive(arrangement(lanes(noteAt(1), noteAt(0)))))
  const perf = midiSourcePattern(importMidiSource(reverse.bytes))
  assert.deepEqual(perf.diagnostics, [])
  assert.deepEqual(perf.events.filter(e => e.kind === 'channel' && e.tick >= 959 && e.tick <= 960).map(e => [e.tick, e.bytes[0]]), [[959, 0x89], [960, 0x99]])
})
