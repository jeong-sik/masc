// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest'
import { backingWave } from '../../../../tools/alphatex/studio-web/backing-wave.mjs'
import { waveWidth, waveform } from '../../../../tools/alphatex/studio-web/backing-track-grid.mjs'

const close = []
afterEach(() => {
  for (const wave of close.splice(0)) wave.destroy()
  document.body.replaceChildren()
})

function recording() {
  const samples = new Float32Array(8000)
  samples[3500] = 0.5
  return {
    clip: { sampleRate: 1000, channels: [samples] }, duration: 8,
    markers: [{ bar: 1, seconds: 0 }, { bar: 4, seconds: 3 }, { bar: 6, seconds: 6 }],
    settings: { inSeconds: 1, outSeconds: 7 },
  }
}

function fixture(overrides = {}) {
  const host = document.createElement('details')
  host.open = true
  host.innerHTML = `<svg data-backing="wave" viewBox="0 0 ${waveWidth} 64" preserveAspectRatio="none" role="img">
    <path data-backing="peaks"/><path data-backing="marks"/>
    <line data-backing="cursor" y1="0" y2="64" visibility="hidden"/>
  </svg>`
  document.body.append(host)
  const wave = host.querySelector('svg'), cursor = host.querySelector('line')
  const source = recording()
  wave.querySelector('[data-backing=peaks]').setAttribute('d', waveform(source.clip))
  wave.getBoundingClientRect = () => ({ left: 40, width: 400 })
  let held
  wave.setPointerCapture = id => { held = id }
  wave.hasPointerCapture = id => held === id
  wave.releasePointerCapture = id => { if (held === id) held = null }
  const callbacks = { select: vi.fn(), move: vi.fn(), trim: vi.fn(), report: vi.fn(), ...overrides }
  const editor = backingWave(wave, callbacks)
  close.push(editor)
  editor.update(source)
  const get = key => host.querySelector('[data-backing-wave="' + key + '"]')
  const bar = key => host.querySelector('[data-backing-bar="' + key + '"]')
  const pointer = (node, type, clientX, pointerId = 1) => {
    const event = new MouseEvent(type, { clientX, bubbles: true, cancelable: true })
    Object.defineProperties(event, { pointerId: { value: pointerId }, isPrimary: { value: true } })
    node.dispatchEvent(event)
  }
  const press = (node, key, other = {}) => {
    const event = new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...other })
    node.dispatchEvent(event)
    return event.defaultPrevented
  }
  return { host, wave, cursor, editor, source, get, bar, pointer, press, ...callbacks }
}

const value = handle => Number(handle.getAttribute('aria-valuenow'))

it('selects file time in the current window, scrolls detailed peaks, and projects the playback cursor into the same coordinates', () => {
  const { editor, source, wave, cursor, get, select } = fixture()
  const channel = source.clip.channels[0]
  const samples = vi.fn(channel.subarray.bind(channel))
  channel.subarray = samples
  get('zoomIn').click()
  expect(samples).toHaveBeenCalledWith(0, 4000)
  expect(samples).toHaveBeenCalledWith(4000, 8000)
  wave.dispatchEvent(new MouseEvent('click', { clientX: 140 }))
  expect(select).toHaveBeenLastCalledWith(3)
  editor.position(3)
  expect(cursor.getAttribute('visibility')).toBe('visible')
  expect(Number(cursor.getAttribute('x1'))).toBe(waveWidth / 4)
  get('scroll').value = '4'
  get('scroll').dispatchEvent(new Event('input'))
  expect(cursor.getAttribute('visibility')).toBe('hidden')
  expect(samples).toHaveBeenCalledTimes(2)
  wave.dispatchEvent(new MouseEvent('click', { clientX: 140 }))
  expect(select).toHaveBeenLastCalledWith(5)
  get('fit').click()
  expect(Number(cursor.getAttribute('x1'))).toBe(3 * waveWidth / 8)
  editor.position(null)
  expect(cursor.getAttribute('visibility')).toBe('hidden')
})

it('previews a marker until release, ignores secondary pointers, and does not select again on the trailing mouse click', () => {
  const { editor, source, wave, bar, pointer, move, select } = fixture()
  pointer(bar(4), 'pointerdown', 190)
  expect(wave.hasPointerCapture(1)).toBe(true)
  pointer(wave, 'pointermove', 240)
  expect(value(bar(4))).toBe(4)
  expect(source.markers[1].seconds).toBe(3)
  expect(move).not.toHaveBeenCalled()
  pointer(wave, 'pointerup', 270, 2)
  expect(move).not.toHaveBeenCalled()
  editor.position(1.5)
  pointer(wave, 'pointerup', 265)
  wave.dispatchEvent(new MouseEvent('click', { clientX: 265, detail: 1 }))
  expect(wave.hasPointerCapture(1)).toBe(false)
  expect(move.mock.calls).toEqual([[{ bar: 4 }, 4.5]])
  expect(select).not.toHaveBeenCalled()
  expect(value(bar(4))).toBe(4.5)
  pointer(bar(4), 'pointerdown', 265)
  pointer(wave, 'pointerup', 265)
  expect(select).toHaveBeenCalledWith(4.5, { bar: 4 })
  expect(move).toHaveBeenCalledTimes(1)
})

it.each(['escape', 'pointercancel', 'lostpointercapture', 'blur', 'new file', 'close'])('rolls back a trim on %s', reason => {
  const { host, editor, wave, get, pointer, trim, press } = fixture()
  pointer(get('in'), 'pointerdown', 90)
  pointer(wave, 'pointermove', 140)
  expect(value(get('in'))).toBe(2)
  if (reason === 'escape') expect(press(get('in'), 'Escape')).toBe(true)
  else if (reason === 'blur') window.dispatchEvent(new Event('blur'))
  else if (reason === 'new file') editor.update(recording())
  else if (reason === 'close') {
    host.open = false
    host.dispatchEvent(new Event('toggle'))
  } else pointer(wave, reason, 140)
  pointer(wave, 'pointerup', 140)
  expect(trim).not.toHaveBeenCalled()
  expect(wave.hasPointerCapture(1)).toBe(false)
  expect(value(get('in'))).toBe(1)
})

it('uses the current trim edge when committing its opposite and restores the last accepted value on rejection', () => {
  const { wave, get, pointer, trim, press, report } = fixture()
  pointer(get('in'), 'pointerdown', 90)
  pointer(wave, 'pointerup', 140)
  expect(trim.mock.calls).toEqual([[2, 7]])
  press(get('out'), 'ArrowLeft', { shiftKey: true })
  expect(trim).toHaveBeenLastCalledWith(2, 6.9)
  trim.mockReturnValueOnce(false)
  pointer(get('out'), 'pointerdown', 385)
  pointer(wave, 'pointerup', 290)
  expect(trim).toHaveBeenLastCalledWith(2, 5)
  expect(value(get('out'))).toBe(6.9)
  expect(report).not.toHaveBeenCalled()
  trim.mockImplementationOnce(() => { throw new Error('rejected') })
  press(get('in'), 'ArrowRight')
  expect(report).toHaveBeenCalledTimes(1)
  expect(value(get('in'))).toBe(2)
})

it('moves one of three handles on the first visit without moving the origin or its neighbour', () => {
  const { source, editor, wave, pointer, press, move, select } = fixture()
  const markers = [{ bar: 1, seconds: -0.2 }, { bar: 1, position: 0.25, seconds: 2 },
    { bar: 1, position: 0.75, seconds: 4 }]
  editor.update({ ...source, markers })
  const [origin, middle, last] = wave.querySelectorAll('[data-backing-bar="1"]')
  expect(middle.getAttribute('aria-label')).toContain('25%')
  pointer(middle, 'pointerdown', 140)
  pointer(wave, 'pointermove', 190)
  pointer(wave, 'pointerup', 190)
  expect(move).toHaveBeenCalledWith({ bar: 1, position: 0.25 }, 3)
  expect([origin, middle, last].map(value)).toEqual([-0.2, 3, 4])
  press(middle, 'Home')
  expect(value(middle)).toBe(0)
  press(last, 'ArrowLeft')
  expect(move).toHaveBeenLastCalledWith({ bar: 1, position: 0.75 }, 3.999)
  press(last, 'Enter')
  expect(select).toHaveBeenLastCalledWith(3.999, { bar: 1, position: 0.75 })
  expect([origin, middle, last].map(value)).toEqual([-0.2, 0, 3.999])
  expect(markers.map(m => m.seconds)).toEqual([-0.2, 2, 4])
})

it('moves a first marker before the file, keeps strict marker order and selects without writing on Enter', () => {
  const { get, bar, press, move, select, trim } = fixture()
  bar(1).focus()
  expect(press(bar(1), 'ArrowLeft')).toBe(true)
  expect(move).toHaveBeenLastCalledWith({ bar: 1 }, -0.001)
  press(bar(1), 'PageDown')
  expect(value(bar(1))).toBe(-1.001)
  press(bar(1), 'Enter')
  expect(select).toHaveBeenCalledWith(-1.001, { bar: 1 })
  expect(move).toHaveBeenCalledTimes(2)
  expect(document.activeElement).toBe(bar(1))
  press(bar(1), 'Home')
  expect(value(bar(1))).toBe(0)
  press(bar(4), 'End')
  expect(move).toHaveBeenLastCalledWith({ bar: 4 }, 5.999)
  press(bar(4), 'ArrowRight')
  expect(move).toHaveBeenCalledTimes(4)
  press(get('in'), 'End')
  expect(trim).toHaveBeenLastCalledWith(6.999, 7)
  press(get('out'), 'Home')
  expect(trim).toHaveBeenCalledTimes(1)
})

it('anchors wheel zoom at the pointer, pans without selecting, and reveals points outside the window', () => {
  const { wave, cursor, editor, pointer, get, select, move } = fixture()
  const wheel = options => {
    const event = new WheelEvent('wheel', { clientX: 140, cancelable: true, ...options })
    wave.dispatchEvent(event)
    return event.defaultPrevented
  }
  expect(wheel({ deltaY: 100 })).toBe(false)
  expect(wheel({ deltaY: -1, altKey: true })).toBe(true)
  expect(get('scroll').valueAsNumber).toBe(1)
  expect(wheel({ deltaY: 100, shiftKey: true })).toBe(true)
  expect(get('scroll').valueAsNumber).toBe(2)
  pointer(wave, 'pointerdown', 240)
  pointer(wave, 'pointermove', 140)
  pointer(wave, 'pointerup', 140)
  expect(get('scroll').valueAsNumber).toBe(3)
  expect(select).not.toHaveBeenCalled()
  expect(move).not.toHaveBeenCalled()
  editor.position(0)
  expect(cursor.getAttribute('visibility')).toBe('hidden')
  editor.reveal(0)
  expect(cursor.getAttribute('visibility')).toBe('visible')
  expect(get('scroll').valueAsNumber).toBe(0)
  pointer(wave, 'pointerdown', 140)
  pointer(wave, 'pointerup', 140)
  expect(select.mock.calls).toEqual([[1]])
})

it('uses a callback update as the accepted state and drops any stale proposal after a file change', () => {
  const { wave, get, editor, bar, move, pointer, press } = fixture()
  get('zoomIn').click()
  move.mockImplementationOnce(() => {
    const replacement = recording()
    replacement.markers[1].seconds = 4.25
    editor.update(replacement)
  })
  pointer(bar(4), 'pointerdown', 140)
  pointer(wave, 'pointerup', 290)
  expect(move).toHaveBeenLastCalledWith({ bar: 4 }, 4.5)
  expect(value(bar(4))).toBe(4.25)
  expect(get('scroll').hidden).toBe(true)
  move.mockReturnValueOnce(false)
  press(bar(4), 'ArrowLeft')
  expect(value(bar(4))).toBe(4.25)
})

it('keeps exact file ends and rejects a late release after clearing or destroying the editor', () => {
  const { editor, wave, cursor, bar, source, trim, move, select, get, press, pointer } = fixture()
  const file = { ...source, clip: { sampleRate: 5000, channels: [new Float32Array(40002)] }, duration: 8.0004 }
  editor.update(file)
  press(get('out'), 'End')
  expect(trim).toHaveBeenLastCalledWith(1, file.duration)
  editor.position(3)
  pointer(bar(4), 'pointerdown', 190)
  editor.update(null)
  expect(cursor.getAttribute('visibility')).toBe('hidden')
  expect(bar(4)).toBeNull()
  pointer(wave, 'pointerup', 210)
  editor.update(source)
  pointer(bar(4), 'pointerdown', 190)
  editor.destroy()
  editor.position(3)
  pointer(wave, 'pointerup', 230)
  wave.dispatchEvent(new MouseEvent('click', { clientX: 140 }))
  expect(cursor.getAttribute('visibility')).toBe('hidden')
  expect(wave.hasPointerCapture(1)).toBe(false)
  expect(move).not.toHaveBeenCalled()
  expect(select).not.toHaveBeenCalled()
  expect(get('zoomIn')).toBeNull()
})

it('keeps sub-millisecond input when returning to the press location and when an update interrupts the drag', () => {
  const { source, editor, wave, bar, move, pointer, get } = fixture()
  source.markers[1].seconds = 3.0004
  editor.update(source)
  get('zoomIn').click()
  pointer(bar(4), 'pointerdown', 140)
  pointer(wave, 'pointermove', 240)
  pointer(wave, 'pointerup', 140)
  expect(value(bar(4))).toBe(3.0004)
  pointer(bar(4), 'pointerdown', 140)
  pointer(wave, 'pointermove', 240)
  editor.update({ ...source, markers: source.markers.filter(point => point.bar !== 4) })
  pointer(wave, 'pointerup', 240)
  expect(bar(4)).toBeNull()
  expect(move).not.toHaveBeenCalled()
  expect(get('scroll').valueAsNumber).toBe(2)
})
