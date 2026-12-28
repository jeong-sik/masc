// @vitest-environment jsdom
import { expect, it, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { batchNames, pickScores } from '../../../../tools/alphatex/studio-web/batch-files.mjs'
import { convertBatch } from '../../../../tools/alphatex/studio-web/batch-run.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { scoreExtensions } from '../../../../tools/alphatex/studio-web/score-formats.mjs'
import { gpBinaryFixture } from '../../../../tools/alphatex/test/gp-binary-fixture.mjs'
import { powerTabFixture } from '../../../../tools/alphatex/test/powertab-fixture.mjs'

const bridge = { notationEngine: engine, loadScoreArchive: async () => zip }
const testScore = new TextEncoder().encode('\\title "Test" \\track "Guitar" \\instrument 25 :1 0.1')
function source(path, bytes = testScore) {
  return { name: path.split('/').at(-1), webkitRelativePath: path.includes('/') ? path : '',
    size: bytes.length, arrayBuffer: vi.fn(async () => bytes.slice().buffer) }
}
function unpack(blob) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onerror = () => reject(reader.error)
    reader.onload = () => resolve(new Uint8Array(reader.result))
    reader.readAsArrayBuffer(blob)
  }).then(bytes => zip.unzipSync(bytes))
}
function run(files, options = {}, parts = {}) {
  return convertBatch({ files, target: 'gp', signal: new AbortController().signal,
    progress() {}, ...options }, { ...bridge, ...parts })
}

it('keeps GP3–5 text, a PowerTab pickup, GP7/8 originals and UTF-8 independent in a mixed batch', async () => {
  const versions = [3, 4, 5]
  const text = new TextEncoder().encode('\\title "原稿" \\track "音" \\instrument 25 :1 0.1')
  const original = openGpArchive(new TextDecoder().decode(text), { engine, zip }).current.bytes
  const members = zip.unzipSync(original)
  members.VERSION = zip.strToU8('8.0')
  const eight = zip.zipSync(members)
  const pickup = powerTabFixture({ guitar: { systems: [{ upper: [{ at: 0, duration: 4, notes: [{ packed: 2 }] }] }, {}] } })
  const files = [
    ...versions.map(v => source('part' + v + '.gp' + v, gpBinaryFixture(v))),
    source('seven.gp', original), source('eight.gp', eight), source('pickup.ptb', pickup), source('unicode.atex', text),
  ]
  const chooseFirstBar = vi.fn().mockResolvedValue('pickup')
  const output = await run(files, { gpEncoding: 'euc-kr', chooseFirstBar })
  expect(output.results.filter(row => row.error)).toEqual([])
  expect(chooseFirstBar.mock.calls.map(([request]) => request.path)).toEqual(['pickup.ptb'])
  const entries = await unpack(output.blob)
  expect(openGpArchive(entries['pickup.gp'], { engine, zip }).performance().bars[1].tick).toBe(960)
  for (const version of versions) {
    const copy = openGpArchive(entries['part' + version + '.gp'], { engine, zip })
    expect(copy.converted).toBe(false)
    const { score } = copy.current
    expect(score.title).toBe('한글')
    expect(score.artist).toBe('한글 A')
    expect(score.tracks[0].name).toBe('한글')
    expect(score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0]).toMatchObject({ fret: 3, string: 6, realValue: 67 })
  }
  expect(entries['seven.gp']).toEqual(original)
  expect(entries['eight.gp']).toEqual(eight)
  expect(openGpArchive(entries['unicode.gp'], { engine, zip }).current.score.title).toBe('原稿')
  const retry = await run([files[0], files.at(-2), files.at(-1)], { gpEncoding: 'not-a-code-page', chooseFirstBar })
  expect(retry.results[0].error).toBeTruthy()
  expect(retry.results[1].outputs).toEqual(['pickup.gp'])
  expect(retry.results[2].outputs).toEqual(['unicode.gp'])
})

it('separates extension and subdirectory choices from unsupported files without reading the contents', () => {
  const direct = source('작업/One.GP'), nested = source('작업/Old/Two.gp')
  const text = source('one.atex'), unknown = source('작업/Old/ignore.png')
  const files = [direct, nested, text, unknown]
  expect(pickScores(files, { recursive: false, extensions: ['.gp'] }))
    .toEqual({ selected: [direct], excluded: [nested, text], unsupported: [unknown] })
  expect(pickScores(files, { recursive: true, extensions: scoreExtensions }).selected).toEqual([direct, nested, text])
  expect(pickScores(files, { recursive: true, extensions: [] }).selected).toHaveLength(0)
  for (const file of files) expect(file.arrayBuffer).not.toHaveBeenCalled()
})

it('allocates paths across case and Unicode equivalents, existing numbered names, folders and the report', () => {
  const names = batchNames(['음/곡.atex', '음/곡 (2).gp', '음/곡.gp'.normalize('NFD'),
    'A/Lead.gp', 'a/lead.atex', 'A/lead.gp/test.gp', 'conversion-report.json/one.gp']
    .map(path => source(path)))
  const paths = names.entries.map(row => names.output(row, '.gp'))
  expect(paths).toEqual(['음/곡.gp', '음/곡 (2).gp', '음/' + '곡'.normalize('NFD') + ' (3).gp',
    'A/Lead (2).gp', 'A/lead (3).gp', 'A/lead.gp/test.gp', 'conversion-report.json/one.gp'])
  expect(names.report).toBe('conversion-report (2).json')
})

it('reads one file at a time and reopens the successful copies even with an invalid file in between', async () => {
  const archive = openGpArchive(':1 0.1', { engine, zip })
  const gp = archive.current.bytes.slice(), original = gp.slice()
  const good = source('folder/Copy.gp', gp)
  const broken = source('folder/Invalid.gpx', new Uint8Array([0]))
  const other = source('folder/Copy.atex')
  let release
  good.arrayBuffer.mockImplementationOnce(() => new Promise(resolve => { release = resolve }))
  const steps = []
  const pending = run([good, broken, other], { progress: step => steps.push(step) })
  await vi.waitFor(() => expect(release).toBeTypeOf('function'))
  expect(broken.arrayBuffer).not.toHaveBeenCalled()
  release(gp.buffer)
  const { blob, results } = await pending
  expect(steps.map(item => item.completed)).toEqual([0, 1, 1, 2, 2, 3])
  expect(steps.at(-1)).toEqual({ completed: 3, total: 3, path: 'folder/Copy.atex' })
  expect(results[1].error).toBeTruthy()
  expect(results[1].outputs).toHaveLength(0)
  expect(results[2].warnings.length).toBeGreaterThan(0)
  const files = await unpack(blob)
  expect(Object.keys(files).sort()).toEqual(['conversion-report.json', 'folder/Copy (2).gp', 'folder/Copy.gp'])
  expect(JSON.parse(zip.strFromU8(files['conversion-report.json']))).toEqual({ target: 'gp', results })
  expect(files['folder/Copy.gp']).toEqual(original)
  expect(gp).toEqual(original)
  expect(openGpArchive(files['folder/Copy (2).gp'], { engine, zip }).current.score.title).toBe('Test')
})

it('keeps rejected same-named inputs distinct in the report without writing their paths as ZIP entries', async () => {
  const blocked = ['Tabs/R.E.M./01.gp', 'Tabs/Why?/01.gp', 'Tabs/OK/What?.gp'].map(path => source(path))
  const { blob, results } = await run([...blocked, source('Tabs/OK/02.atex')])
  expect(results.slice(0, 3).map(row => row.path)).toEqual(blocked.map(file => file.webkitRelativePath))
  for (const [i, part] of ['R.E.M.', 'Why?', 'What?.gp'].entries()) {
    expect(results[i].error).toContain(part)
    expect(results[i].outputs).toEqual([])
    expect(blocked[i].arrayBuffer).not.toHaveBeenCalled()
  }
  const files = await unpack(blob)
  expect(Object.keys(files).sort()).toEqual(['Tabs/OK/02.gp', 'conversion-report.json'])
  expect(JSON.parse(zip.strFromU8(files['conversion-report.json'])).results).toEqual(results)
})

it('refuses unsafe relative names before reading and omits private failures from the report', async () => {
  const invalid = ['../../x.atex', 'a//x.atex', '/x.atex', 'a\\b.atex', 'C:/x.atex',
    '__proto__/x.atex', 'folder./test.atex', 'x/./y.atex', '.atex', 'nul.gp'].map(path => source(path))
  const missing = source('vanished.atex')
  missing.arrayBuffer.mockRejectedValue(new Error('private directory'))
  const large = source('too-large.gp')
  large.size = new engine.Settings().importer.maxDecodingBufferSize + 1
  const { blob, results } = await run([...invalid, large, missing])
  expect(blob).toBeNull()
  expect(results.every(row => row.outputs.length === 0 && row.error)).toBe(true)
  expect(JSON.stringify(results)).not.toContain('private directory')
  for (const item of [...invalid, large]) expect(item.arrayBuffer).not.toHaveBeenCalled()
})

it('stops after a cancellation during the read and permits retry with the original selection', async () => {
  const one = source('one.atex'), two = source('two.atex')
  const owner = new AbortController()
  one.arrayBuffer.mockImplementationOnce(async () => { owner.abort(); return testScore.slice().buffer })
  await expect(run([one, two], { signal: owner.signal })).rejects.toMatchObject({ name: 'AbortError' })
  expect(two.arrayBuffer).not.toHaveBeenCalled()
  const files = await unpack((await run([one, two])).blob)
  expect(files['one.gp']).toBeDefined()
  expect(files['two.gp']).toBeDefined()
})

it('discards the entire bundle on a failing ZIP stream and never reports a partial download', async () => {
  const stop = vi.fn()
  class BrokenZip {
    add() { throw new Error('ZIP write failed') }
    terminate() { stop() }
  }
  await expect(run([source('test.atex')], {},
    { loadScoreArchive: async () => ({ ...zip, Zip: BrokenZip }) })).rejects.toThrow('ZIP write failed')
  expect(stop).toHaveBeenCalledOnce()
})
