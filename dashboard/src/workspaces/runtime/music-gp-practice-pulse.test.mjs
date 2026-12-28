// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { shell } from '../../../../tools/alphatex/studio-web/gp-editor-ui.mjs'
import { setAutomation } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { scorePlayback } from '../../../../tools/alphatex/studio-web/gp-playback.mjs'
import { readSmf } from '../../lib/music-player/smf'
import { playbackTiming, songOf } from '../../lib/music-player/song'

const rate = 48_000
const at = { track: 0, staff: 0, bar: 0, anchor: 0, voice: 0, beat: 0, note: 0 }

it('displays two silent count-in bars and changing meter only when the player reports each beat', () => {
  const archive = openGpArchive(String.raw`\track "Pulse" \instrument 25 \ts 3 4 :4 0.1 r r | \ts 2 8 :8 0.2 r`,
    { engine, zip })
  archive.edit(setAutomation(at, 'Tempo', 0, 120, false, '2'))
  const { ui, dialog } = shell(document.body)
  ui.practice.hidden = false
  const device = { play: vi.fn(), change: vi.fn(), stop() {}, close() {} }
  let listener
  const fail = vi.fn()
  const playback = scorePlayback(ui, {
    archive, bridge: { createPlayer(events) { listener = events; return device } },
    active: () => true, commit: () => true, stopPreview() {}, highlight() {}, mastering: () => ({ enabled: false }),
    rangeOf: vi.fn(), repeatLabel: () => '마디 반복', fail,
  })
  onTestFinished(() => {
    playback.destroy()
    dialog.remove()
  })
  playback.update(archive.current, at)
  const field = key => ui.practice.querySelector('[data-practice=' + key + ']')
  const indicator = field('pulse')
  field('settings').open = true
  field('countInBars').value = '2'
  field('countInBars').dispatchEvent(new Event('change'))
  field('clickVolume').value = '0'
  field('clickVolume').dispatchEvent(new Event('change'))
  field('countIn').click()
  field('visualMetronome').click()
  field('settings').open = false
  playback.toggle(false)
  const [make, wish, tick] = device.play.mock.calls[0]
  expect(wish).toMatchObject({ countInBars: 2, countIn: true, clickVolume: 0, metronome: false, visualMetronome: true })
  const input = readSmf(make())
  const { map } = playbackTiming(input, rate, wish)
  const { countIn, line } = songOf(1, input, map, wish, tick)
  expect(countIn.end).toBe(3 * rate)
  expect(countIn.messages).toHaveLength(0)
  expect(indicator.hidden).toBe(true)
  for (const [i, bar, beat] of [[0, 1, 1], [2, 1, 3], [3, 2, 1], [5, 2, 3]]) {
    listener.pulse(countIn.pulses[i].value)
    expect(indicator.hidden).toBe(false)
    expect(indicator.dataset.phase).toBe('counting')
    expect(field('phase').textContent).toContain(bar + '/2')
    expect(indicator.getAttribute('aria-valuenow')).toBe(String(beat))
    expect(indicator.getAttribute('aria-valuemax')).toBe('3')
  }
  listener.pulse(line.pulses[2].value)
  expect(indicator.dataset.phase).toBe('playing')
  expect(indicator.getAttribute('aria-valuenow')).toBe('3')
  playback.space()
  listener.pulse(line.pulses[3].value)
  expect(indicator.dataset.phase).toBe('paused')
  expect(indicator.getAttribute('aria-valuenow')).toBe('3')
  playback.space()
  expect(device.play.mock.calls.at(-1)[1]).toMatchObject({ countIn: false, visualMetronome: true })
  expect(indicator.hidden).toBe(true)
  listener.pulse(line.pulses[3].value)
  expect(indicator.getAttribute('aria-valuenow')).toBe('1')
  expect(indicator.getAttribute('aria-valuemax')).toBe('2')
  playback.moved()
  expect(indicator.hidden).toBe(true)
  listener.pulse(line.pulses[4].value)
  expect(indicator.hidden).toBe(false)
  expect(indicator.getAttribute('aria-valuenow')).toBe('2')
  field('settings').open = true
  field('visualMetronome').click()
  expect(device.change.mock.calls.at(-1)[1]).not.toHaveProperty('visualMetronome')
  listener.pulse(line.pulses[0].value)
  expect(indicator.hidden).toBe(true)
  field('visualMetronome').click()
  listener.pulse(line.pulses[0].value)
  expect(indicator.hidden).toBe(false)
  playback.stop()
  listener.pulse(line.pulses[1].value)
  expect(indicator.hidden).toBe(true)
  expect(fail).not.toHaveBeenCalled()
})
