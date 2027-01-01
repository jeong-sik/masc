import test from 'node:test'
import assert from 'node:assert/strict'
import { validatePracticeMetadata } from '../capture-time.mjs'
import { nominalMidiFrame } from '../render-midi-clock.mjs'

const clock = { kind: 'clock', schemaVersion: 1, device: { id: 'output', name: 'Output' }, sampleRate: 48000,
  clock: { kind: 'mach-host-time', numer: 125, denom: 3 }, anchor: { frame: '1024', hostTime: '18446744073709000000' } }
test('equal nanosecond units cannot pair Linux MIDI with a Mach render clock', () => {
  const monotonic = { kind: 'linux-monotonic', numer: 1, denom: 1 }
  const mach = { ...monotonic, kind: 'mach-host-time' }
  const renderClock = { ...clock, clock: monotonic }
  const practice = {
    renderClock, packets: '0', renderedFrames: '4096', midiTime: { first: null, last: null },
    input: { kind: 'midi-input', schemaVersion: 1, protocol: 2, source: { id: '7', name: 'Keys' }, clock: monotonic },
  }
  const later = String(BigInt(clock.anchor.hostTime) + 62500n)
  assert.deepEqual(nominalMidiFrame(later, monotonic, renderClock), { numerator: '1027', denominator: '1' })
  assert.equal(validatePracticeMetadata(practice), practice)
  for (const other of [mach, { ...monotonic, numer: 2 }, { ...monotonic, kind: 'unknown' }]) {
    assert.throws(() => nominalMidiFrame(later, other, renderClock), /timebases/)
    assert.throws(() => validatePracticeMetadata({ ...practice, input: { ...practice.input, clock: other } }), /timebases/)
  }
})

test('MIDI host ticks map to signed nominal frame fractions without UInt64 or sub-frame precision loss', () => {
  assert.deepEqual(nominalMidiFrame(clock.anchor.hostTime, clock.clock, clock), {numerator:'1024',denominator:'1'})
  assert.deepEqual(nominalMidiFrame('18446744073709000001', clock.clock, clock), {numerator:'512001',denominator:'500'})
  assert.deepEqual(nominalMidiFrame('18446744073708500000', clock.clock, clock), {numerator:'24',denominator:'1'})
  assert.deepEqual(nominalMidiFrame('18446744073708000000', clock.clock, clock), {numerator:'-976',denominator:'1'})
  assert.deepEqual(nominalMidiFrame(clock.anchor.hostTime, {...clock.clock,numer:250,denom:6}, clock), {numerator:'1024',denominator:'1'})
})
test('clock identity/format and unequal timebases refuse nominal placement instead of guessing', () => {
  assert.throws(() => nominalMidiFrame('1', {...clock.clock,numer:1}, clock), /timebases disagree/)
  for (const value of ['-1','01','18446744073709551616',9007199254740992]) assert.throws(() => nominalMidiFrame(value, clock.clock, clock))
  assert.throws(() => nominalMidiFrame('1',clock.clock,{...clock,anchor:{frame:'0',hostTime:'0'}}), /Missing/)
})
