import test from 'node:test'
import assert from 'node:assert/strict'
import { CubaseProjectError, inspectCubaseProject } from '../studio-web/cubase-project.mjs'

const text = s => Buffer.from(s)
// These tests cover the track list; cubase-timeline.test.mjs covers events.
const inventory = result => result.tracks.map(({ name, kind, depth }) => ({ name, kind, depth }))
const concat = (...parts) => Buffer.concat(parts)
function uint(n, width = 4) {
  const b = Buffer.alloc(width)
  if (width === 8) b.writeBigUInt64BE(BigInt(n))
  else b.writeUIntBE(Number(n), 0, width)
  return b
}
function string(s) {
  const b = text(s)
  return concat(uint(b.length), b)
}
function project(width) {
  const word = n => uint(n, width)
  const chunk = (tag, data) => concat(text(tag), word(data.length), data)
  const descriptor = (name, type) => chunk('ROOT', concat(string(name), string(type)))
  const record = (type, data) => concat(Buffer.alloc(width, 255), string(type + '\0'), uint(0, 2), word(data.length), data)
  const node = record('MListNode', string('베이스\0\uFEFF'))
  const track = record('MMidiTrackEvent', concat(Buffer.alloc(26), node))
  const list = record('MTrackList', concat(string(''), Buffer.alloc(14), uint(1), track))
  const root = record('MRoot', concat(Buffer.alloc(26), list))
  const version = record('PAppVersion', concat(string('Cubase\0'), string('Version 14.0.32\0')))
  const content = concat(descriptor('Version', 'PAppVersion'), chunk('ARCH', version),
    descriptor('Arrangement1', 'PArrangement'), chunk('ARCH', record('PArrangement', root)),
    descriptor('Devices', 'FAttributes'), chunk('ARCH', track))
  return concat(text(width === 4 ? 'RIFF' : 'RIF2'), word(content.length), text('NUND'), content)
}

for (const width of [4, 8]) {
  test('inspects only objects inside the CPR arrangement (' + width * 8 + '-bit container)', () => {
    const bytes = project(width)
    const result = inspectCubaseProject(bytes, '곡.cpr')
    assert.deepEqual(inventory(result), [{ name: '베이스', kind: 'MIDI', depth: 0 }])
    assert.equal(result.application, 'Cubase')
    assert.equal(result.applicationVersion, 'Version 14.0.32')
    assert.equal(result.trackListComplete, true)
    assert.deepEqual(result.sections, ['Version', 'Arrangement1', 'Devices'])
    assert.throws(() => inspectCubaseProject(bytes.subarray(0, -1), 'cut.cpr'), { code: 'unreadable_layout' })
    assert.throws(() => inspectCubaseProject(concat(bytes, uint(0)), 'tail.cpr'), { code: 'unreadable_layout', message: /after Cubase project/ })
    const undercount = Buffer.from(bytes)
    const listStart = undercount.indexOf('MTrackList\0') + text('MTrackList\0').length + 2 + width
    undercount.writeUInt32BE(0, listStart + 4 + 14)
    assert.equal(inspectCubaseProject(undercount, 'list-tail.cpr').trackListComplete, false)
    const unknown = Buffer.from(bytes)
    unknown.write('ZTrackList', unknown.indexOf('MTrackList'))
    assert.equal(inspectCubaseProject(unknown, 'future.cpr').trackListComplete, false)
  })
}

// Cubase can archive a track inside another track's data and later list it by
// pointing back at that object's length field.
function sharedProject(width, tail = 'named') {
  const word = n => uint(n, width)
  const chunk = (tag, data) => concat(text(tag), word(data.length), data)
  const declare = type => concat(Buffer.alloc(width, 255), string(type + '\0'), uint(0, 2))
  const record = (type, data) => concat(declare(type), word(data.length), data)
  const hole = n => Buffer.alloc(width, 0x60 + n)
  const named = (type, name) => record(type, concat(Buffer.alloc(26), record('MListNode', string(name))))
  const listOf = (...items) => concat(string(''), Buffer.alloc(14), uint(items.length), ...items)
  const tempo = record('MTempoTrackEvent', Buffer.alloc(8))
  const guide = named('MMidiTrackEvent', 'Guide')
  const clickBody = concat(Buffer.alloc(26), record('MListNode', string('Click')))
  const click = concat(hole(1), word(clickBody.length), clickBody)
  const channel = record('MDeviceTrackEvent', concat(Buffer.alloc(26),
    record('MListNode', concat(string('Stereo Out'), tempo, guide, click))))
  const folder = record('MFolderTrack', concat(Buffer.alloc(26), record('MTrackList', concat(string('Input/Output'), Buffer.alloc(14), uint(1), channel))))
  // The last track either names itself or points its node at one already read.
  const last = tail === 'named' ? named('MMarkerTrackEvent', 'Markers')
    : record('MMidiTrackEvent', concat(Buffer.alloc(26), hole(5)))
  const list = record('MTrackList', listOf(folder, hole(2), hole(3), hole(4), last))
  const archive = record('PArrangement', record('MRoot', concat(Buffer.alloc(26), list)))
  const content = concat(chunk('ROOT', concat(string('Arrangement1'), string('PArrangement'))), chunk('ARCH', archive))
  const bytes = concat(text(width === 4 ? 'RIFF' : 'RIF2'), word(content.length), text('NUND'), content)
  const origin = bytes.indexOf('PArrangement\0', bytes.indexOf('ARCH')) - 4 - width
  const lengthAfter = type => bytes.indexOf(type + '\0', origin) + type.length + 3 - origin
  const midi = bytes.indexOf('MMidiTrackEvent\0', origin) - 4 - width - origin
  // Find every placeholder before writing one, so a written value cannot
  // be mistaken for a later placeholder.
  const holes = [1, 2, 3, 4, 5].map(n => bytes.indexOf(hole(n)))
  const fill = (n, value) => {
    const at = holes[n - 1]
    if (width === 8) bytes.writeBigUInt64BE(BigInt(value), at)
    else bytes.writeUInt32BE(Number(value), at)
  }
  const highBit = 1n << BigInt(width * 8 - 1)
  fill(1, highBit | BigInt(midi))
  const clickLength = bytes.indexOf(concat(word(clickBody.length), clickBody)) - origin
  return { bytes, fill, tempo: lengthAfter('MTempoTrackEvent'), guide: lengthAfter('MMidiTrackEvent'), click: clickLength,
    folder: lengthAfter('MFolderTrack'), stereoOutNode: lengthAfter('MListNode') }
}

for (const width of [4, 8]) {
  test('lists tracks the arrangement names by pointing back at them (' + width * 8 + '-bit container)', () => {
    const shared = sharedProject(width)
    shared.fill(2, shared.tempo)
    shared.fill(3, shared.guide)
    shared.fill(4, shared.click)
    const result = inspectCubaseProject(shared.bytes, 'shared.cpr')
    assert.deepEqual(inventory(result), [
      { name: 'Input/Output', kind: 'Folder', depth: 0 },
      { name: 'Stereo Out', kind: 'Channel', depth: 1 },
      { name: '', kind: 'Tempo', depth: 0 },
      { name: 'Guide', kind: 'MIDI', depth: 0 },
      { name: 'Click', kind: 'MIDI', depth: 0 },
      { name: 'Markers', kind: 'Marker', depth: 0 },
    ])
    assert.equal(result.trackListComplete, true)

    const twice = sharedProject(width)
    twice.fill(2, twice.tempo)
    twice.fill(3, twice.guide)
    twice.fill(4, twice.guide)
    // A track named twice stops the list there.
    const repeated = inspectCubaseProject(twice.bytes, 'twice.cpr')
    assert.equal(repeated.trackListComplete, false)
    assert.deepEqual(repeated.tracks.map(t => t.name), ['Input/Output', 'Stereo Out', '', 'Guide'])

    // So does an object the list already read inline.
    const again = sharedProject(width)
    again.fill(2, again.tempo)
    again.fill(3, again.folder)
    again.fill(4, again.click)
    const relisted = inspectCubaseProject(again.bytes, 'again.cpr')
    assert.equal(relisted.trackListComplete, false)
    assert.deepEqual(relisted.tracks.map(t => t.name), ['Input/Output', 'Stereo Out', ''])

    // Nor can a track borrow the node of a track already read.
    const borrowed = sharedProject(width, 'borrowed')
    borrowed.fill(2, borrowed.tempo)
    borrowed.fill(3, borrowed.guide)
    borrowed.fill(4, borrowed.click)
    borrowed.fill(5, borrowed.stereoOutNode)
    const lent = inspectCubaseProject(borrowed.bytes, 'borrowed.cpr')
    assert.equal(lent.trackListComplete, false)
    assert.deepEqual(lent.tracks.map(t => t.name), ['Input/Output', 'Stereo Out', '', 'Guide', 'Click'])

    const astray = sharedProject(width)
    astray.fill(2, astray.tempo)
    astray.fill(3, astray.guide + width + 4)
    astray.fill(4, astray.click)
    const lost = inspectCubaseProject(astray.bytes, 'astray.cpr')
    assert.equal(lost.trackListComplete, false)
    assert.deepEqual(lost.tracks.map(t => t.name), ['Input/Output', 'Stereo Out', ''])
  })
}

test('refuses other RIFF forms and missing arrangement archives', () => {
  const bytes = project(4)
  assert.throws(() => inspectCubaseProject(text('no music'), 'bad.cpr'), error =>
    error instanceof CubaseProjectError && error.code === 'invalid_container')
  bytes.write('WAVE', 8)
  assert.throws(() => inspectCubaseProject(bytes, 'renamed.cpr'), { code: 'invalid_form', message: /project form/ })
  bytes.write('NUND', 8)
  bytes.write('QArrangement', bytes.indexOf('PArrangement'))
  assert.throws(() => inspectCubaseProject(bytes, 'unknown.cpr'), { code: 'missing_arrangement', message: /arrangement archive/ })
})
