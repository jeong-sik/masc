import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdir, mkdtemp, readdir, readFile, rm, symlink, truncate, utimes, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { studioCommand } from '../studio-command.mjs'
import { filePeaks } from '../studio-web/cubase-audio.mjs'
import { decodeSummary, encodeSummary, peaksSummary, summaryFrames } from '../studio-web/cubase-wave-summary.mjs'
import { chunk, cubaseProject, uint, wave } from './cubase-fixture.mjs'

const second = 48000

async function folder(t, prefix) {
  const path = await mkdtemp(join(tmpdir(), prefix))
  t.after(() => rm(path, { recursive: true, force: true }))
  return path
}

// A stereo take: one summary block per level, both channels at that level.
const take = (levels, rate = second) => wave(levels.flatMap(v => Array(summaryFrames * 2).fill(v)), { channels: 2, rate, bits: 24 })
const bytesOf = async file => Buffer.from(await file.arrayBuffer())

// A project with one audio track whose events play the given clip files.
const project = clips => cubaseProject(4, {}, w => {
  w.a.put(uint(1))
  w.track('MAudioTrackEvent', 'Vox', clips.map(([file, options], i) => () => w.audio(i * second, second, 0, () => w.clip('Take ' + i, file, options))))
}).toString('base64')

const imported = (root, clips, extra = {}) => studioCommand(root, { op: 'import', name: 'song.cpr', data: project(clips), ...extra })
const list = async (root, id) => (await studioCommand(root, { op: 'waves', id })).files
const waves = (root, id, at, file) => studioCommand(root, { op: 'waves', id, folder: at, file })
const levels = reply => [...decodeSummary(Buffer.from(reply.data, 'base64')).max].map(v => Math.round(v * 1000) / 1000)
const summaryOf = async (file, size = file.size) =>
  Buffer.from(encodeSummary(peaksSummary(await filePeaks(file)), { bytes: size, modified: file.lastModified })).toString('base64')

test('a summary keeps the lowest, highest and RMS level of every 1024 frames and where its largest sample lies, and a damaged one is refused', async () => {
  // A quiet block with one loud click at frame 700, then ten frames.
  const first = Array(summaryFrames).fill(0).flatMap((_, i) => i === 700 ? [0.5, -0.5] : [0.125, -0.125])
  const file = wave([...first, ...Array(10).fill(0).flatMap(() => [0.25, 0.25])], { channels: 2, bits: 16 })
  const bytes = encodeSummary(peaksSummary(await filePeaks(file)), { bytes: file.size, modified: 7 })
  const back = decodeSummary(bytes)
  assert.deepEqual([back.rate, back.frames, back.channels, back.file], [second, summaryFrames + 10, 2, { bytes: file.size, modified: 7 }])
  const near = values => [...values].map(v => Math.round(v * 1000) / 1000)
  assert.deepEqual([near(back.min), near(back.max), near(back.rms)], [[-0.5, 0.25], [0.5, 0.25], [0.126, 0.25]])
  // The click lies in the 128-frame piece from 640; the last block's middle
  // is past its ten frames, so it ends at the last one.
  assert.deepEqual([...back.peakAt], [704, 9])
  assert.equal(bytes.length, 48 + 2 * 8)
  const swapped = Buffer.from(bytes)
  swapped.writeInt16LE(32767, 48)
  const silent = Buffer.from(bytes)
  silent.writeUInt32LE(0, 24)
  const pastEnd = Buffer.from(bytes)
  pastEnd.writeUInt16LE(10, 48 + 8 + 6)
  for (const damaged of [bytes.subarray(0, 50), Buffer.concat([Buffer.from('XXXX'), bytes.subarray(4)]), Buffer.concat([bytes, Buffer.alloc(8)]), swapped, silent, pastEnd]) {
    assert.throws(() => decodeSummary(damaged))
  }
})

test('NaN and infinite samples are left out of a summary, and a block of nothing else is silence', async () => {
  const file = wave([...Array(summaryFrames).fill(0).flatMap((_, i) => [i ? 0.5 : NaN, Infinity]), ...Array(summaryFrames).fill(NaN)], { channels: 2, bits: 32, float: true })
  const summary = decodeSummary(encodeSummary(peaksSummary(await filePeaks(file)), { bytes: 1, modified: 1 }))
  const near = values => [...values].map(v => Math.round(v * 100) / 100)
  assert.deepEqual([near(summary.min), near(summary.max), near(summary.rms)], [[0.5, 0], [0.5, 0], [0.35, 0]])
})

test('the host keeps a summary of each audio file the clips name, and reads a file again only when its size or time changes', async t => {
  const root = await folder(t, 'studio-waves-'), audio = await folder(t, 'studio-audio-')
  // A time in whole milliseconds, which utimes can set again exactly.
  const time = new Date(Date.UTC(2026, 0, 1)), at = audio + '/'
  await writeFile(join(audio, 'a.wav'), await bytesOf(take([0.5, 0.25])))
  await utimes(join(audio, 'a.wav'), time, time)
  const made = await imported(root, [['a.wav', { folder: at }], ['a.wav', { folder: at }]])
  assert.deepEqual(await list(root, made.id), [{ folder: at, file: 'a.wav', kept: false }])
  const first = await waves(root, made.id, at, 'a.wav')
  assert.deepEqual([first.status, levels(first)], ['ready', [0.5, 0.25]])
  assert.equal((await list(root, made.id))[0].kept, true)
  // Same size and time: the kept summary answers without reading the file.
  await writeFile(join(audio, 'a.wav'), await bytesOf(take([0.125, 0.125])))
  await utimes(join(audio, 'a.wav'), time, time)
  assert.deepEqual(levels(await waves(root, made.id, at, 'a.wav')), [0.5, 0.25])
  const later = new Date(time.getTime() + 2000)
  await utimes(join(audio, 'a.wav'), later, later)
  assert.deepEqual(levels(await waves(root, made.id, at, 'a.wav')), [0.125, 0.125])
  // A changed file that no longer reads is not answered with the old summary.
  await writeFile(join(audio, 'a.wav'), 'RIFF broken')
  assert.equal((await waves(root, made.id, at, 'a.wav')).status, 'unreadable')
  // A summary is kept when the file is gone.
  await rm(join(audio, 'a.wav'))
  assert.deepEqual(levels(await waves(root, made.id, at, 'a.wav')), [0.125, 0.125])
})

test('a moved project is found in the Audio folder beside the CPR, when the TUI said where the CPR was', async t => {
  const root = await folder(t, 'studio-waves-'), moved = await folder(t, 'studio-moved-')
  await mkdir(join(moved, 'Audio'))
  await writeFile(join(moved, 'Audio', 'a.wav'), await bytesOf(take([0.5])))
  const gone = join(moved, 'Gone') + '/', clips = [['a.wav', { folder: gone }]]
  const told = await imported(root, clips, { folder: moved })
  assert.equal((await waves(root, told.id, gone, 'a.wav')).status, 'ready')
  const untold = await imported(root, clips)
  assert.equal((await waves(root, untold.id, gone, 'a.wav')).status, 'missing')
  await assert.rejects(imported(root, clips, { folder: 'relative/path' }), { studioCode: 'invalid', message: /absolute path/ })
})

test('a copy not downloaded in the stored folder does not hide a downloaded one beside the CPR', async t => {
  const root = await folder(t, 'studio-waves-'), moved = await folder(t, 'studio-moved-')
  const good = await bytesOf(take([0.5]))
  await mkdir(join(moved, 'Stored'))
  await mkdir(join(moved, 'Audio'))
  await writeFile(join(moved, 'Stored', 'a.wav'), '')
  await truncate(join(moved, 'Stored', 'a.wav'), good.length)
  await writeFile(join(moved, 'Audio', 'a.wav'), good)
  const stored = join(moved, 'Stored') + '/'
  const made = await imported(root, [['a.wav', { folder: stored }]], { folder: moved })
  assert.equal((await waves(root, made.id, stored, 'a.wav')).status, 'ready')
})

test('the host reads no link, no other kind of file, no name that leaves its folder, no relative folder, and says why', async t => {
  const root = await folder(t, 'studio-waves-'), audio = await folder(t, 'studio-audio-'), at = audio + '/'
  const good = await bytesOf(take([0.5]))
  await writeFile(join(audio, 'real.wav'), good)
  await symlink(join(audio, 'real.wav'), join(audio, 'link.wav'))
  await writeFile(join(audio, 'take.mp3'), good)
  await mkdir(join(audio, 'inner'))
  await mkdir(join(audio, 'folder.wav'))
  await writeFile(join(audio, 'broken.wav'), Buffer.from('RIFF\x10\0\0\0WAVEjunk'))
  await writeFile(join(audio, 'slow.wav'), await bytesOf(take([0.5], 44100)))
  // A file with no data on the disk, as iCloud Drive leaves one it has not
  // downloaded: it is not opened.
  await writeFile(join(audio, 'cloud.wav'), '')
  await truncate(join(audio, 'cloud.wav'), good.length)
  const named = [['../real.wav', join(audio, 'inner') + '/'], ['link.wav', at], ['take.mp3', at], ['folder.wav', at], ['broken.wav', at],
    ['slow.wav', at], ['cloud.wav', at], ['real.wav', '.'], ['real.wav', '']]
  const made = await imported(root, named.map(([file, from]) => [file, { folder: from }]))
  const cwd = process.cwd()
  process.chdir(audio)
  t.after(() => process.chdir(cwd))
  const statuses = []
  for (const [file, from] of named) statuses.push((await waves(root, made.id, from, file)).status)
  assert.deepEqual(statuses, ['missing', 'missing', 'missing', 'missing', 'unreadable', 'rate', 'remote', 'missing', 'missing'])
  assert.deepEqual(await readdir(join(root, 'studio-' + made.id, 'waves')), [])
  await assert.rejects(waves(root, made.id, at, 'other.wav'), { studioCode: 'invalid', message: /names no such audio file/ })
  await assert.rejects(studioCommand(root, { op: 'waves', id: made.id, folder: at, file: 'real.wav', path: join(audio, 'real.wav') }),
    { studioCode: 'invalid', message: /Unexpected waveform fields/ })
})

test('a file too long to summarize is refused before it is read', async t => {
  const root = await folder(t, 'studio-waves-'), audio = await folder(t, 'studio-audio-'), at = audio + '/'
  // An 8-bit mono WAV whose data claims 2^31 + 1024 frames, on a sparse file.
  const frames = 2 ** 31 + 1024, fmt = Buffer.alloc(16)
  fmt.writeUInt16LE(1, 0); fmt.writeUInt16LE(1, 2); fmt.writeUInt32LE(second, 4); fmt.writeUInt32LE(second, 8); fmt.writeUInt16LE(1, 12); fmt.writeUInt16LE(8, 14)
  const le = n => { const b = Buffer.alloc(4); b.writeUInt32LE(n); return b }
  const head = Buffer.concat([Buffer.from('RIFF'), le(4 + 24 + 8 + frames), Buffer.from('WAVE'), chunk('fmt ', fmt), Buffer.from('data'), le(frames)])
  await writeFile(join(audio, 'long.wav'), head)
  await truncate(join(audio, 'long.wav'), head.length + frames)
  const made = await imported(root, [['long.wav', { folder: at }]])
  const started = Date.now()
  assert.equal((await waves(root, made.id, at, 'long.wav')).status, 'unreadable')
  assert.ok(Date.now() - started < 2000, `took ${Date.now() - started} ms`)
})

test('a summary Studio made from a picked folder is kept only for the file the project names', async t => {
  const root = await folder(t, 'studio-waves-'), audio = await folder(t, 'studio-audio-'), at = audio + '/'
  const file = take([0.5, 0.25])
  const made = await imported(root, [['a.wav', { folder: at }], ['b.wav', { folder: at }]])
  const put = (name, data) => studioCommand(root, { op: 'put_waves', id: made.id, folder: at, file: name, data })
  // No copy on the host and none kept: any size goes.
  assert.deepEqual(await put('a.wav', await summaryOf(file)), { status: 'ready' })
  assert.deepEqual(levels(await waves(root, made.id, at, 'a.wav')), [0.5, 0.25])
  // A same-named file of another size is refused once a summary is kept.
  await assert.rejects(put('a.wav', await summaryOf(take([0.125]))), { studioCode: 'invalid', message: /not the file this project names/ })
  // With a copy here, even one not downloaded, its size decides.
  await writeFile(join(audio, 'b.wav'), '')
  await truncate(join(audio, 'b.wav'), file.size)
  await assert.rejects(put('b.wav', await summaryOf(take([0.125]))), { studioCode: 'invalid', message: /not the file this project names/ })
  assert.deepEqual(await put('b.wav', await summaryOf(file)), { status: 'ready' })
  assert.deepEqual(levels(await waves(root, made.id, at, 'b.wav')), [0.5, 0.25])
  await assert.rejects(put('a.wav', await summaryOf(take([0.5, 0.25], 44100), file.size)), { studioCode: 'invalid', message: /rate of its clip/ })
  await assert.rejects(put('a.wav', Buffer.from('not a summary').toString('base64')), { studioCode: 'invalid' })
  await assert.rejects(put('a.wav', '***'), { studioCode: 'invalid' })
  await assert.rejects(put('c.wav', await summaryOf(file)), { studioCode: 'invalid', message: /names no such audio file/ })
  await assert.rejects(studioCommand(root, { op: 'put_waves', id: made.id, data: await summaryOf(file) }), { studioCode: 'invalid' })
})

test('a file named by folder and name stays that file after the CPR is put in again with its clips reordered', async t => {
  const root = await folder(t, 'studio-waves-'), at = '/Volumes/Song/Audio/'
  const made = await imported(root, [['a.wav', { folder: at }], ['b.wav', { folder: at }]])
  const again = await studioCommand(root, { op: 'reimport', id: made.id, revision: made.revision, name: 'song.cpr', data: project([['b.wav', { folder: at }], ['a.wav', { folder: at }]]) })
  await studioCommand(root, { op: 'put_waves', id: again.id, folder: at, file: 'a.wav', data: await summaryOf(take([0.5])) })
  assert.deepEqual((await list(root, made.id)).map(f => [f.file, f.kept]), [['b.wav', false], ['a.wav', true]])
  assert.equal((await waves(root, made.id, at, 'b.wav')).status, 'missing')
})

test('a kept summary at another rate than its clip is not drawn', async t => {
  const root = await folder(t, 'studio-waves-'), at = '/Volumes/Song/Audio/'
  const made = await imported(root, [['a.wav', { folder: at, rate: 44100 }]])
  const [entry] = await list(root, made.id)
  const { createHash } = await import('node:crypto')
  const key = createHash('sha256').update(entry.folder + '\0' + entry.file).digest('hex')
  await mkdir(join(root, 'studio-' + made.id, 'waves'), { recursive: true })
  await writeFile(join(root, 'studio-' + made.id, 'waves', key + '.bin'), Buffer.from(await summaryOf(take([0.5])), 'base64'))
  assert.equal((await waves(root, made.id, at, 'a.wav')).status, 'rate')
})

test('waveform summaries belong to Cubase projects, and the CPR folder belongs to the project, not to one CPR', async t => {
  const root = await folder(t, 'studio-waves-'), moved = await folder(t, 'studio-moved-')
  await mkdir(join(moved, 'Audio'))
  await writeFile(join(moved, 'Audio', 'a.wav'), await bytesOf(take([0.5])))
  const phrase = await studioCommand(root, { op: 'new', title: 'Sketch' })
  await assert.rejects(list(root, phrase.id), { studioCode: 'invalid', message: /kept for Cubase projects/ })
  await assert.rejects(waves(root, 'native-song', '/', 'a.wav'), { studioCode: 'invalid', message: /kept for Cubase projects/ })
  // Put in from Dashboard, which does not know the folder, then again from
  // the TUI with the same CPR.
  const gone = '/Volumes/Gone/Audio/', clips = [['a.wav', { folder: gone }]]
  const made = await imported(root, clips)
  assert.equal((await waves(root, made.id, gone, 'a.wav')).status, 'missing')
  const again = await studioCommand(root, { op: 'reimport', id: made.id, revision: made.revision, name: 'song.cpr', data: project(clips), folder: moved })
  assert.equal((await waves(root, again.id, gone, 'a.wav')).status, 'ready')
  const copy = await studioCommand(root, { op: 'save-as', id: made.id, revision: again.revision, title: 'Copy' })
  assert.deepEqual([(await list(root, copy.id)).length, (await waves(root, copy.id, gone, 'a.wav')).status], [1, 'ready'])
  assert.deepEqual(JSON.parse(await readFile(join(root, 'studio-' + copy.id, 'cpr-folder.json'))), { folder: moved })
})
