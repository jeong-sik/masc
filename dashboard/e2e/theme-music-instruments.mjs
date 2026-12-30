import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer } from '@coderline/alphatab'
import { openTab } from './theme-music-tabs.mjs'

// Install a device only in this isolated test context. Never ask the runner
// for access to its MIDI hardware, even on an unexpected permission path.
function virtualInput() {
  const original = Object.getOwnPropertyDescriptor(navigator, 'requestMIDIAccess')
  const input = Object.assign(new EventTarget(), { id: 'virtual', name: 'Virtual', state: 'connected',
    connection: 'closed', async open() { this.connection = 'open' }, async close() { this.connection = 'closed' } })
  const access = Object.assign(new EventTarget(), { inputs: new Map([[input.id, input]]) })
  const requests = []
  Object.defineProperty(navigator, 'requestMIDIAccess', { configurable: true, value: async options => {
    requests.push(options)
    return access
  } })
  return {
    input, requests,
    send(bytes) {
      const message = Object.assign(new Event('midimessage'), { data: new Uint8Array(bytes) })
      input.dispatchEvent(message)
    },
    restore() {
      if (original) Object.defineProperty(navigator, 'requestMIDIAccess', original)
      else Reflect.deleteProperty(navigator, 'requestMIDIAccess')
    },
  }
}

export async function checkInstrumentEntry(page, dialog, pick, download, directory, size) {
  const panel = pick('instrument')
  const key = n => panel.locator('[data-key-pitch="' + n + '"]')
  const input = id => panel.locator('[data-input="' + id + '"]')
  const midi = id => panel.locator('[data-midi="' + id + '"]')
  const selected = () => pick('beat').inputValue()
  const heads = async () => {
    await pick('format').selectOption('gp')
    const bytes = await download(page, pick('download'), 'gp')
    const score = importer.ScoreLoader.loadScoreFromBytes(bytes)
    const beats = score.tracks[0].staves[0].bars[0].voices[0].beats
    assert.equal(beats.length, 4)
    assert(beats[3].isRest)
    return beats[2].notes
  }
  const device = await page.evaluateHandle(virtualInput)
  const send = (...data) => device.evaluate(({ send }, bytes) => send(bytes), data)
  try {
    await pick('beat').selectOption({ value: '2' })
    if (size === 'desktop') await pick('paper').press('Control+F6')
    else await openTab(dialog, 'instrument', 'tap')
    await key(60).click()
    assert(await pick('undo').isDisabled())
    await input('stack').click()
    await key(60).click()
    await key(64).click()
    await input('audition').click()
    assert(await pick('undo').isDisabled())
    const width = await panel.evaluate(el => [el.clientWidth, el.scrollWidth])
    assert(width[0] && width[1] <= width[0] + 1, JSON.stringify(width))
    await input('keys').scrollIntoViewIfNeeded()
    await dialog.screenshot({ path: join(directory, size + '-gp-instruments.png') })
    await input('commit').click()
    assert.equal(await selected(), '3')
    await pick('undo').click()
    assert(await pick('undo').isDisabled())
    assert.equal(await selected(), '2')
    await pick('redo').click()
    assert.deepEqual((await heads()).map(n => n.realValue), [60, 64])
    await pick('undo').click()
    assert.deepEqual(await device.evaluate(d => d.requests), [])
    await midi('find').click()
    await midi('port').selectOption('virtual')
    await midi('route').selectOption('high')
    assert.deepEqual(await device.evaluate(d => d.requests), [{ sysex: false }])
    await input('step').click()
    await send(0x90, 64, 72)
    await send(0x91, 59, 81)
    await send(0x80, 64, 0)
    assert.equal(await selected(), '2')
    assert(await pick('undo').isDisabled())
    await send(0x81, 59, 0)
    assert.equal(await selected(), '3')
    assert.deepEqual((await heads()).map(n => [7 - n.string, n.fret]), [[1, 0], [2, 0]])
    await pick('undo').click()
    await send(0x90, 64, 72)
    await openTab(dialog, 'chord')
    assert.equal(await device.evaluate(d => d.input.connection), 'closed')
    await send(0x80, 64, 0)
    assert(await pick('undo').isDisabled())
    await pick('beat').selectOption({ value: '0' })
    console.info(size, 'GP keyboard and virtual MIDI chord, release, next beat, undo and reopened TAB passed', width)
  } finally {
    await device.evaluate(d => d.restore())
    await device.dispose()
  }
}
