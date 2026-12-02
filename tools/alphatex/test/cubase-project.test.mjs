import test from 'node:test'
import assert from 'node:assert/strict'
import { inspectCubaseProject } from '../studio-web/cubase-project.mjs'

const text = s => Buffer.from(s)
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
    assert.deepEqual(result.tracks, [{ name: '베이스', kind: 'MIDI' }])
    assert.equal(result.application, 'Cubase')
    assert.equal(result.applicationVersion, 'Version 14.0.32')
    assert.equal(result.trackListComplete, true)
    assert.deepEqual(result.sections, ['Version', 'Arrangement1', 'Devices'])
    assert.throws(() => inspectCubaseProject(bytes.subarray(0, -1), 'cut.cpr'))
    assert.throws(() => inspectCubaseProject(concat(bytes, uint(0)), 'tail.cpr'), /after Cubase project/)
    const undercount = Buffer.from(bytes)
    const listStart = undercount.indexOf('MTrackList\0') + text('MTrackList\0').length + 2 + width
    undercount.writeUInt32BE(0, listStart + 4 + 14)
    assert.equal(inspectCubaseProject(undercount, 'list-tail.cpr').trackListComplete, false)
    const unknown = Buffer.from(bytes)
    unknown.write('ZTrackList', unknown.indexOf('MTrackList'))
    assert.equal(inspectCubaseProject(unknown, 'future.cpr').trackListComplete, false)
  })
}

test('refuses other RIFF forms and missing arrangement archives', () => {
  const bytes = project(4)
  bytes.write('WAVE', 8)
  assert.throws(() => inspectCubaseProject(bytes, 'renamed.cpr'), /project form/)
  bytes.write('NUND', 8)
  bytes.write('QArrangement', bytes.indexOf('PArrangement'))
  assert.throws(() => inspectCubaseProject(bytes, 'unknown.cpr'), /arrangement archive/)
})
