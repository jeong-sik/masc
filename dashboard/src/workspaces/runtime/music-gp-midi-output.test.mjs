// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { showGpEditor } from '../../../../tools/alphatex/studio-web/gp-editor.mjs'
import { openMidiOutput } from '../../../../tools/alphatex/studio-web/gp-midi-output.mjs'
import { encodeMidiFile } from '../../../../tools/alphatex/midi-source.mjs'

function install(object, key, value) {
  const previous = Object.getOwnPropertyDescriptor(object, key)
  Object.defineProperty(object, key, { value, configurable: true })
  onTestFinished(() => previous ? Object.defineProperty(object, key, previous) : Reflect.deleteProperty(object, key))
}

function port(id = 'out') {
  return {
    id, name: 'Virtual', state: 'connected', connection: 'closed',
    send: vi.fn(), clear: vi.fn(),
    open: vi.fn(async function () { this.connection = 'open'; return this }),
    close: vi.fn(async function () { this.connection = 'closed'; return this }),
  }
}

function change(field, value) {
  field.value = value
  field.dispatchEvent(new Event('change', { bubbles: true }))
}

function harness() {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] })
  const tick = () => vi.advanceTimersByTimeAsync(0)
  const host = document.createElement('div')
  document.body.append(host)
  const controller = new AbortController()
  install(HTMLDialogElement.prototype, 'showModal', function () { this.setAttribute('open', '') })
  const output = port()
  const access = Object.assign(new EventTarget(), { outputs: new Map([[output.id, output]]) })
  const request = vi.fn(async () => access)
  install(window.navigator, 'requestMIDIAccess', request)
  install(document, 'hidden', false)
  const closed = vi.fn()
  const ui = key => host.querySelector('[data-output="' + key + '"]')
  const route = (key, i = 0) => ui('routes').children[i].querySelector('[data-midi-field="' + key + '"]')
  async function choose() {
    ui('find').click()
    await tick()
    change(ui('port'), output.id)
  }
  function open(perform) {
    return openMidiOutput(host, {
      tracks: [{ name: 'Track' }], perform,
      selection: { label: '선택', ticks: () => ({ startTick: 0, endTick: 480 }) },
      signal: controller.signal, current: () => true, closed,
    })
  }
  onTestFinished(() => {
    controller.abort()
    host.remove()
    vi.useRealTimers()
  })
  return { host, ui, route, tick, request, access, output, choose, closed, controller, open }
}

function phrase(key, channel = 0) {
  return [
    { tick: 0, kind: 'channel', bytes: [0x90 | channel, key, 90] },
    { tick: 480, kind: 'channel', bytes: [0x80 | channel, key, 0] },
    { tick: 480, kind: 'meta', type: 0x2f, data: [] },
  ]
}
const take = async (...tracks) => ({ bytes: await encodeMidiFile({ tracks, division: 480 }) })

it('plays the selected written bar through one mapped, explicitly chosen port and hands focus back', async () => {
  const { host, controller, tick, ui, route, output, request, choose } = harness()
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  const stop = vi.fn()
  const bridge = {
    notationEngine: engine, signal: controller.signal, drawScore: () => new Map(),
    createPlayer: () => ({ play() {}, stop, close() {} }),
  }
  const bytes = String.raw`\tempo 120 \track "Two" \instrument 25 :4 0.1 r r r | 0.2 r r r`
  const editor = showGpEditor(host, { bridge, zip, bytes, title: 'Two', position: {}, saved() {}, closed() {} })
  onTestFinished(() => { editor.destroy(); vi.unstubAllGlobals() })
  const gp = key => host.querySelector('[data-gp="' + key + '"]')
  gp('after').click()
  gp('play').click()
  gp('midiOut').click()
  expect(stop).toHaveBeenCalled()
  change(ui('scope'), 'selection')
  await tick()
  expect(request).not.toHaveBeenCalled()
  expect(ui('play').disabled).toBe(true)
  expect(ui('routes').children).toHaveLength(1)
  await choose()
  expect(request).toHaveBeenCalledWith({ sysex: false })
  expect(output.open).not.toHaveBeenCalled()
  change(route('channel'), '6')
  change(route('msb'), '1')
  change(route('lsb'), '2')
  change(route('program'), '17')
  change(ui('speed'), '50')
  ui('loop').checked = true
  ui('play').click()
  await tick()
  const messages = output.send.mock.calls.map(([bytes]) => bytes)
  expect(messages).toContainEqual([0xb6, 0, 1])
  expect(messages).toContainEqual([0xb6, 32, 2])
  expect(messages).toContainEqual([0xc6, 17])
  expect(messages.filter(m => m[0] === 0x96 && m[2] > 0).map(m => m[1])).toEqual([59])
  expect(ui('progress').max).toBeCloseTo(4000)
  expect(ui('controls').disabled).toBe(true)
  await vi.advanceTimersByTimeAsync(4050)
  expect(output.send.mock.calls.filter(([m]) => m[0] === 0x96 && m[2] > 0)).toHaveLength(2)
  ui('close').click()
  await tick()
  expect(output.clear).toHaveBeenCalledOnce()
  expect(output.send).toHaveBeenCalledWith([0xb6, 64, 0])
  expect(output.send).toHaveBeenCalledWith([0xb6, 120, 0])
  expect(output.close).toHaveBeenCalledOnce()
  expect(document.activeElement).toBe(gp('midiOut'))
  expect(editor.dirty()).toBe(false)
})

it('sends only the labeled beat, then offers the whole score alone after clearing the selection', async () => {
  const { host, controller, tick, ui, output, request, choose } = harness()
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  onTestFinished(() => vi.unstubAllGlobals())
  const bridge = {
    notationEngine: engine, signal: controller.signal, drawScore: () => new Map(),
    createPlayer: () => ({ play() {}, stop() {}, close() {} }),
  }
  const bytes = String.raw`\tempo 120 \track "Test" \instrument 25 :4 0.1 2.1 0.2 r`
  const editor = showGpEditor(host, { bridge, zip, bytes, title: 'Test', position: {}, saved() {}, closed() {} })
  onTestFinished(() => editor.destroy())
  const gp = key => host.querySelector('[data-gp="' + key + '"]')
  change(gp('unit'), 'beats')
  change(gp('beat'), '1')
  gp('midiOut').click()
  expect(ui('scope').options[1].textContent).toContain('1마디 2번째 박')
  change(ui('scope'), 'selection')
  await tick()
  await choose()
  ui('play').click()
  await tick()
  const keys = output.send.mock.calls.filter(([data]) => (data[0] & 0xf0) === 0x90 && data[2] > 0)
  expect(keys.map(([data]) => data[1])).toEqual([66])
  expect(ui('progress').max).toBeCloseTo(500)
  ui('close').click()
  await tick()
  gp('clearSelection').click()
  gp('midiOut').click()
  await tick()
  expect([...ui('scope').options].map(item => item.value)).toEqual(['all'])
  expect(ui('routes').children).toHaveLength(1)
  expect(request).toHaveBeenCalledOnce()
  expect(output.open).toHaveBeenCalledOnce()
  ui('close').click()
})

it('keeps colliding routes and invalid settings off the port, and restores assignments only for the same take', async () => {
  const { open, ui, route, choose, output, tick } = harness()
  open(part => part === undefined ? take(phrase(50), phrase(51, 1)) : take(phrase(40)))
  await choose()
  change(route('channel', 1), '0')
  ui('play').click()
  expect(ui('status').textContent).toContain('두 번')
  change(route('channel', 1), '')
  expect(route('lsb', 1).disabled).toBe(true)
  change(route('program'), '128')
  ui('play').click()
  expect(ui('status').classList.contains('is-error')).toBe(true)
  change(route('program'), '0')
  change(ui('speed'), '201')
  ui('play').click()
  await tick()
  expect(output.open).not.toHaveBeenCalled()
  change(ui('speed'), '100')
  change(ui('part'), '0')
  await tick()
  expect(route('program').value).toBe('')
  change(ui('part'), '')
  await tick()
  expect(route('program').value).toBe('0')
  expect(route('channel', 1).value).toBe('')
  ui('play').click()
  await tick()
  expect(output.send.mock.calls.map(([message]) => message)).toEqual([[0xc0, 0], [0x90, 50, 90]])
  await vi.advanceTimersByTimeAsync(550)
  expect(output.close).toHaveBeenCalledOnce()
  expect(ui('play').hidden).toBe(false)
})

it('keeps identically named devices distinct when one disappears and sends only to the selected output', async () => {
  const { open, choose, tick, ui, output, access } = harness()
  const other = port('second')
  access.outputs.set(other.id, other)
  open(() => take(phrase(58)))
  await choose()
  const labels = [...ui('port').options].slice(1).map(item => item.textContent)
  expect(labels[0]).not.toBe(labels[1])
  change(ui('port'), other.id)
  access.outputs.delete(output.id)
  access.dispatchEvent(new Event('statechange'))
  expect(ui('port').selectedOptions[0].textContent).toBe(labels[1])
  ui('play').click()
  await tick()
  expect(output.open).not.toHaveBeenCalled()
  expect(other.send).toHaveBeenCalledWith([0x90, 58, 90], expect.any(Number))
  ui('stop').click()
  await tick()
  expect(other.close).toHaveBeenCalledOnce()
})

it('does not reuse a port ID after a disconnect and closes a new selection on pagehide', async () => {
  const { open, choose, tick, ui, output, access } = harness()
  open(() => take(phrase(65)))
  await choose()
  ui('play').click()
  await tick()
  const next = port()
  output.state = 'disconnected'
  access.outputs.set(output.id, next)
  access.dispatchEvent(new Event('statechange'))
  await tick()
  expect(output.clear).toHaveBeenCalledOnce()
  expect(output.close).toHaveBeenCalledOnce()
  expect(ui('port').value).toBe('')
  expect(ui('play').disabled).toBe(true)
  expect(next.open).not.toHaveBeenCalled()
  change(ui('port'), next.id)
  ui('play').click()
  await tick()
  window.dispatchEvent(new Event('pagehide'))
  await tick()
  expect(next.send).toHaveBeenCalledWith([0x80, 65, 0])
  expect(next.close).toHaveBeenCalledOnce()
  expect(ui('controls').disabled).toBe(false)
})

it('ignores obsolete preparation and permissions, and never opens a device after an abort', async () => {
  const { open, ui, tick, request, access, output, controller, closed } = harness()
  const permission = Promise.withResolvers()
  const old = Promise.withResolvers()
  request.mockRejectedValueOnce(new Error('denied')).mockReturnValueOnce(permission.promise)
  open(part => part === undefined ? old.promise : take(phrase(51, 2)))
  change(ui('part'), '0')
  await tick()
  old.resolve(take(phrase(45)))
  await tick()
  expect(ui('routes').firstElementChild.dataset.route).toBe('0:2')
  ui('find').click()
  await tick()
  expect(ui('connection').textContent).toContain('denied')
  const listen = vi.spyOn(access, 'addEventListener')
  ui('find').click()
  controller.abort()
  permission.resolve(access)
  await tick()
  expect(closed).toHaveBeenCalledOnce()
  expect(ui('find')).toBeNull()
  expect(listen).not.toHaveBeenCalled()
  expect(output.open).not.toHaveBeenCalled()
})
