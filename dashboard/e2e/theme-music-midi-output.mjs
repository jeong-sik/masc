import assert from 'node:assert/strict'
import { join } from 'node:path'

// The synthetic port is confined to this page. Do not call the computer's
// own Web MIDI implementation, even on machines which have one installed.
export async function checkMidiOutput(page, app, gp, directory) {
  const out = key => app.locator('[data-output="' + key + '"]')
  const dialog = app.locator('.ms-midi-output')
  const originalSize = page.viewportSize()
  await page.evaluate(() => {
    const previous = Object.getOwnPropertyDescriptor(navigator, 'requestMIDIAccess')
    const log = { calls: [], opened: 0, closed: 0, cleared: 0, messages: [] }
    const output = {
      id: 'fixture-out', name: 'Stage · MIDI', state: 'connected', connection: 'closed',
      async open() { log.opened++; this.connection = 'open'; return this },
      async close() { log.closed++; this.connection = 'closed'; return this },
      send(bytes, at) { log.messages.push({ bytes: [...bytes], scheduled: Number.isFinite(at) }) },
      clear() { log.cleared++ },
    }
    const access = Object.assign(new EventTarget(), { outputs: new Map([[output.id, output]]) })
    Object.defineProperty(navigator, 'requestMIDIAccess', {
      configurable: true, value: async options => { log.calls.push(options); return access },
    })
    window.musicOutputFixture = { log, restore() {
      if (previous) Object.defineProperty(navigator, 'requestMIDIAccess', previous)
      else Reflect.deleteProperty(navigator, 'requestMIDIAccess')
      delete window.musicOutputFixture
    } }
  })
  const state = () => page.evaluate(() => window.musicOutputFixture.log)
  try {
    await gp('midiOut').click()
    await out('scope').selectOption('selection')
    const routes = out('routes').locator('[data-route]')
    await routes.first().waitFor()
    assert.equal(await routes.count(), 1)
    assert.deepEqual((await state()).calls, [])
    assert(await out('play').isDisabled())
    await out('find').click()
    await out('port').selectOption('fixture-out')
    const param = name => routes.locator('[data-midi-field="' + name + '"]')
    // The visible channel starts at one. A bare string can also match
    // the preceding option's label before reaching the zero-based value.
    await param('channel').selectOption({ label: '7' })
    assert.equal(await param('channel').inputValue(), '6')
    await param('program').fill('17')
    await out('speed').fill('50')
    await out('loop').check()
    assert.equal((await state()).opened, 0)
    await dialog.screenshot({ path: join(directory, 'desktop-midi-output.png') })
    await out('play').click()
    await page.waitForFunction(() => window.musicOutputFixture.log.messages.some(
      ({ bytes }) => (bytes[0] & 0xf0) === 0x90 && bytes[2] > 0))
    await out('stop').click()
    await page.waitForFunction(() => window.musicOutputFixture.log.closed === 1)
    const log = await state()
    assert.deepEqual(log.calls, [{ sysex: false }])
    assert.equal(log.opened, 1)
    assert.equal(log.cleared, 1)
    const status = log.messages.map(({ bytes }) => bytes[0])
    assert(status.every(value => value >= 0x80 && value < 0xf0 && (value & 15) === 6), JSON.stringify(status))
    assert(log.messages.some(({ bytes, scheduled }) => scheduled && bytes[0] === 0xc6 && bytes[1] === 17))
    const notes = log.messages.filter(({ bytes, scheduled }) => scheduled && bytes[0] === 0x96 && bytes[2] > 0)
    assert.equal(notes[0].bytes[1], 77)
    for (const controller of [64, 123, 120]) {
      assert(log.messages.some(({ bytes, scheduled }) =>
        !scheduled && bytes[0] === 0xb6 && bytes[1] === controller && bytes[2] === 0))
    }
    await page.setViewportSize({ width: 390, height: 844 })
    const sizes = await dialog.evaluate(node => [node, node.querySelector('section')].map(
      element => [element.clientWidth, element.scrollWidth]))
    assert(sizes.every(([view, content]) => view === content), JSON.stringify(sizes))
    const fits = await out('scope').evaluate(select => {
      const style = getComputedStyle(select)
      const pen = document.createElement('canvas').getContext('2d')
      pen.font = style.fontSize + ' ' + style.fontFamily
      // Leave an em for the disclosure arrow in addition to both insets.
      const available = select.clientWidth - parseFloat(style.paddingLeft) -
        parseFloat(style.paddingRight) - parseFloat(style.fontSize)
      return pen.measureText(select.selectedOptions[0].textContent).width <= available
    })
    assert(fits, 'selected measure number should be readable on the phone')
    await dialog.screenshot({ path: join(directory, 'phone-midi-output.png') })
    await out('close').click()
    await dialog.waitFor({ state: 'detached' })
    assert(await gp('midiOut').evaluate(el => el === document.activeElement))
    console.info('GP external MIDI selection', { channel: 7, note: notes[0].bytes[1], closed: log.closed, sizes })
  } finally {
    if (originalSize) await page.setViewportSize(originalSize)
    await page.evaluate(() => window.musicOutputFixture.restore())
  }
}
