import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer } from '@coderline/alphatab'
import { palettes } from './theme-music-canvases.mjs'
import { openTab } from './theme-music-tabs.mjs'

async function checkColors(app) {
  const samples = await app.evaluate(async ({ host, blackHead }, colors) => {
    const root = document.documentElement
    const before = root.dataset.localPalette
    const keys = Object.keys(colors[0]).filter(key => key !== 'id').map(key => '--palette-' + key)
    const saved = keys.map(key => [key, root.style.getPropertyValue(key), root.style.getPropertyPriority(key)])
    function sample() {
      const paper = host.querySelector('[data-gp=paper]')
      const head = [...paper.querySelectorAll('g.at > text')].find(el => el.textContent === blackHead)
      const button = host.querySelector('[data-gp=palette]')
      return {
        ink: getComputedStyle(head).fill,
        panel: getComputedStyle(button).backgroundColor,
        selected: [...host.querySelectorAll('[data-overview=cell][aria-selected=true]')]
          .map(el => [el.dataset.track, el.dataset.bar]),
        tick: host.querySelector('[data-gp=transport]').dataset.tick,
        visible: [button, paper, host.querySelector('[data-gp=overview]')].every(el => el.clientHeight > 0),
      }
    }
    const initial = sample(), changed = []
    try {
      for (const { id, ...values } of colors) {
        if (id !== root.dataset.localPalette) root.dataset.localPalette = id
        for (const [key, value] of Object.entries(values)) root.style.setProperty('--palette-' + key, value)
        await new Promise(requestAnimationFrame)
        changed.push(sample())
      }
    } finally {
      if (before === undefined) delete root.dataset.localPalette
      else root.dataset.localPalette = before
      for (const [key, value, priority] of saved) root.style.setProperty(key, value, priority)
    }
    await new Promise(requestAnimationFrame)
    return { initial, changed, restored: sample() }
  }, palettes)
  assert.deepEqual(samples.restored, samples.initial)
  assert.equal(samples.initial.visible, true)
  assert.equal(samples.initial.tick, '4050')
  assert.deepEqual(samples.initial.selected.filter(([track]) => track === '0'), [['0', '0'], ['0', '1']])
  assert.equal(new Set(samples.changed.map(s => s.ink)).size, palettes.length)
  assert.equal(new Set(samples.changed.map(s => s.panel)).size, palettes.length)
  for (const { ink, panel, ...other } of samples.changed)
    assert.deepEqual({ ...other, ink, panel }, { ...samples.initial, ink, panel })
}

export async function checkWorkspace(page, app, dialog, pick, action, control, download, directory, size) {
  const palette = key => pick('palette').locator('[data-palette="' + key + '"]')
  const transport = key => pick('transport').locator('[data-transport="' + key + '"]')
  const cell = (track, bar) => pick('overview').locator('[data-overview=cell][data-track="' + track + '"][data-bar="' + bar + '"]')
  const strip = key => pick('overview').locator('[data-overview=strip][data-track="1"] [data-overview="' + key + '"]')
  async function show(panel, on) {
    const toggle = pick('show' + panel)
    if (await toggle.getAttribute('aria-pressed') !== String(on)) await toggle.click()
    assert.equal(await toggle.getAttribute('aria-pressed'), String(on))
  }
  await show('Palette', true)
  await show('Overview', true)
  await show('Inspector', true)
  await pick('profile').selectOption('score-tab')
  await cell(0, 0).click()
  assert.equal(await cell(0, 0).getAttribute('data-filled'), 'true')
  const pageBefore = await pick('paper').locator('svg').first().elementHandle()
  await cell(0, 1).click()
  await pick('paper').press('Escape')
  assert.equal(await pick('paper').getAttribute('data-selected'), 'false')
  assert.equal(await pick('overview').locator('[aria-selected=true],[aria-current=true]').count(), 0)
  assert.equal(await pick('repeat').isDisabled(), true)
  await pick('paper').press('Delete')
  assert.equal(await pick('undo').isDisabled(), true)
  await pick('paper').press('Enter')
  assert.equal(await cell(0, 1).getAttribute('aria-current'), 'true')
  await pick('clearSelection').click()
  assert.equal(await pick('paper').getAttribute('data-selected'), 'false')
  await cell(0, 0).click()
  assert.equal(await pick('paper').getAttribute('data-selected'), 'true')
  assert(await pageBefore.evaluate(node => node.isConnected))
  await pageBefore.dispose()
  const bounds = await dialog.evaluate(el => {
    const box = selector => el.querySelector(selector).getBoundingClientRect()
    const top = box('[data-overview=corner]'), row = box('[data-overview=strip]')
    const scroll = el.querySelector('[data-overview=scroll]')
    const left = box('[data-overview=mute]'), right = box('[data-overview=solo]')
    const primary = box('[data-palette=durationQuarter]'), other = box('[data-palette=durationEighth]')
    return {
      topFits: top.bottom <= row.top + 1,
      levelsFit: left.right <= right.left + 1 && right.right <= row.right + 1,
      paletteFits: primary.right <= other.left + 1 || primary.bottom <= other.top + 1,
      screen: [innerWidth, innerHeight],
      workspace: box('.ms-gp-workspace').height,
      inspector: box('[data-gp=inspector]').height,
      palette: box('[data-gp=palette]').height,
      overview: box('[data-gp=overview]').height,
      trackRows: box('[data-overview=sheet]').height,
      trackViewport: scroll.clientHeight,
      trackOverflow: scroll.scrollHeight - scroll.clientHeight,
      paper: box('[data-gp=paper]').height,
    }
  })
  console.info(size, 'GP panel measurements', JSON.stringify(bounds))
  assert(bounds.topFits && bounds.levelsFit && bounds.paletteFits && bounds.paper >= 100, JSON.stringify(bounds))
  assert(Math.abs(bounds.trackViewport - bounds.trackRows) <= 1 && bounds.trackOverflow <= 1, JSON.stringify(bounds))
  const grip = pick('overviewDivider')
  const height = () => grip.evaluate(node => Number(node.getAttribute('aria-valuenow')))
  // The mixer test deliberately enlarged the inspector. On a phone this
  // can keep the staff at its minimum while the inspector absorbs a resize.
  await pick('divider').press('Enter')
  const paperHeight = () => pick('paper').evaluate(async node => {
    // The inner split gets its own resize after the outer panel changes.
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
    return node.clientHeight
  })
  const autoPaper = await paperHeight()
  const fitted = await height()
  await grip.press('Shift+ArrowUp')
  const enlarged = await height()
  assert(enlarged > fitted)
  const reduced = await paperHeight()
  assert(reduced < autoPaper, JSON.stringify({ autoPaper, reduced }))
  await palette('durationEighth').click()
  await palette('PalmMuted').click()
  await pick('format').selectOption('gp')
  const edited = importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(await download(page, pick('download'), 'gp')))
  const beats = edited.tracks[0].staves[0].bars[0].voices[0].beats
  assert.equal(beats[0].duration, 8)
  assert.equal(beats[0].notes[0].isPalmMute, true)
  assert.equal(beats[1].duration, 4)
  assert.equal(beats[1].notes[0].isPalmMute, false)
  await pick('undo').click()
  await pick('undo').click()
  assert.equal(await pick('undo').isDisabled(), true)

  await openTab(dialog, 'track')
  await control('copyName').fill('Second guitar')
  await action('duplicateTrack').click()
  assert.equal(await pick('track').locator('option').count(), 2)
  assert.equal(await height(), enlarged)
  await grip.press('Enter')
  const expanded = await height()
  assert(expanded > fitted && expanded < enlarged, JSON.stringify({ fitted, expanded, enlarged }))
  await strip('mute').click()
  assert.equal(await strip('mute').getAttribute('aria-pressed'), 'true')
  await strip('solo').click()
  assert.equal(await strip('solo').getAttribute('aria-pressed'), 'true')
  assert.equal(await strip('mute').getAttribute('aria-pressed'), 'false')
  if (size === 'desktop') {
    const pan = strip('balance'), previous = Number(await pan.inputValue())
    await pan.press(previous ? 'ArrowLeft' : 'ArrowRight')
    assert.equal(Number(await pan.inputValue()), previous ? previous - 1 : 1)
    await pick('undo').click()
    assert.equal(Number(await pan.inputValue()), previous)
  }
  await pick('undo').click()
  await pick('undo').click()
  await show('Inspector', false)
  await pick('focus').click()
  for (const name of ['palette', 'overview', 'inspector']) assert.equal(await pick(name).isVisible(), false)
  await pick('focus').click()
  assert.equal(await pick('inspector').isVisible(), false)
  await show('Inspector', true)

  // Reverse selection by dragging, then play that exact interval. Audio is
  // replaced by the cursor callback so the two positions are reproducible.
  await cell(0, 1).scrollIntoViewIfNeeded()
  const [first, last] = await Promise.all([cell(0, 0).boundingBox(), cell(0, 1).boundingBox()])
  await page.mouse.move(last.x + last.width / 2, last.y + last.height / 2)
  await page.mouse.down()
  await page.mouse.move(first.x + first.width / 2, first.y + first.height / 2, { steps: 6 })
  await page.mouse.up()
  assert.equal(await pick('bar').inputValue(), '1')
  assert.equal(await cell(0, 1).getAttribute('aria-selected'), 'true')
  await pick('repeat').click()
  assert.deepEqual(await app.evaluate(({ transport }) => transport.loop), { startTick: 0, endTick: 7680 })
  const head = dialog.locator('.ms-gp-playhead')
  const start = await head.boundingBox()
  await app.evaluate(({ transport }) => transport.place(480))
  assert((await head.boundingBox()).x > start.x)
  await app.evaluate(({ transport }) => transport.place(4050))
  assert.equal(await cell(0, 1).getAttribute('data-playing'), 'true')
  assert.equal(await pick('bar').inputValue(), '1')
  await transport('pause').click()
  assert.equal(await pick('transport').getAttribute('data-state'), 'paused')
  await transport('pause').click()
  assert.deepEqual(await app.evaluate(({ transport: { tick, countIn, loop } }) => ({ tick, countIn, loop })),
    { tick: 4050, countIn: false, loop: { startTick: 0, endTick: 7680 } })
  await checkColors(app)
  await pick('commands').scrollIntoViewIfNeeded()
  await palette('durationQuarter').scrollIntoViewIfNeeded()
  await dialog.screenshot({ path: join(directory, size + '-gp-workspace.png') })
  await transport('stop').click()
  assert.equal(await pick('transport').getAttribute('data-state'), 'stopped')
  assert.equal(await head.isVisible(), false)
  await transport('first').click()
  await transport('next').click()
  assert.equal(await app.evaluate(({ transport }) => transport.tick), 3840)
  await transport('previous').click()
  assert.equal(await app.evaluate(({ transport }) => transport.tick), 0)
  await transport('stop').click()

  // The reverse selection ends at the opening bar. Inserting before
  // that cursor and undoing should restore both selected bars.
  await openTab(dialog, 'measures')
  await control('blankBars').fill('2')
  await action('insertBeforeBar').click()
  assert.equal(await pick('bar').inputValue(), '1')
  const leadIn = importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(await download(page, pick('download'), 'gp')))
  assert.equal(leadIn.masterBars.length, 4)
  assert.equal(leadIn.tracks.length, 2)
  for (const track of leadIn.tracks) {
    const bars = track.staves[0].bars
    assert(bars[0].isEmpty && bars[1].isEmpty && !bars[2].isEmpty)
  }
  await pick('undo').click()
  assert.equal(await pick('bar').getAttribute('max'), '2')
  console.info(size, 'GP two-bar lead-in reopened on both tracks and undone in one edit')

  for (const bar of [0, 1]) assert.equal(await cell(0, bar).getAttribute('aria-selected'), 'true')
  await cell(0, 0).press('Control+d')
  assert.equal(await pick('bar').getAttribute('max'), '4')
  if (size === 'desktop') {
    for (const bars of [8, 16, 32, 64]) {
      await pick('paper').press('Control+a')
      await pick('paper').press('Control+d')
      assert.equal(await pick('bar').getAttribute('max'), String(bars))
    }
    await cell(0, 63).press('Shift+ArrowLeft')
    assert.equal(await pick('bar').inputValue(), '63')
    await cell(0, 62).press('Home')
    assert.equal(await pick('bar').inputValue(), '1')
    await cell(0, 0).press('End')
    assert.equal(await pick('bar').inputValue(), '64')
    assert.equal(await cell(0, 63).getAttribute('aria-current'), 'true')
    const scroll = pick('overview').locator('[data-overview=scroll]')
    assert(await scroll.evaluate(el => el.scrollLeft > 0))
    await dialog.screenshot({ path: join(directory, 'desktop-gp-navigation.png') })
    await transport('first').click()
    await app.evaluate(({ transport }) => transport.place(32 * 3840))
    assert(await scroll.evaluate(el => el.scrollLeft > 0))
    await scroll.hover()
    await page.mouse.wheel(-10000, 0)
    const viewport = await scroll.elementHandle()
    try { await page.waitForFunction(el => el.scrollLeft < 1, viewport) }
    finally { await viewport.dispose() }
    await app.evaluate(({ transport }) => transport.place(46 * 3840))
    assert.equal(await scroll.evaluate(el => el.scrollLeft), 0)
    await transport('stop').click()
    assert.equal(await scroll.evaluate(el => el.scrollLeft), 0)
    for (let i = 0; i < 4; i++) await pick('undo').click()
    assert.equal(await pick('bar').getAttribute('max'), '4')
  }
  await pick('undo').click()
  await pick('undo').click()
  assert.equal(await pick('undo').isDisabled(), true)
  assert.equal(await pick('track').locator('option').count(), 1)
  const divider = await grip.elementHandle()
  try {
    await page.waitForFunction(({ node, value }) => node.getAttribute('aria-valuenow') === value,
      { node: divider, value: String(fitted) })
  } finally {
    await divider.dispose()
  }
  console.info(size, 'GP track heights after manual resize, copy, reset and undo',
    JSON.stringify({ fitted, enlarged, expanded, autoPaper, reduced }))
  console.info(size, 'GP workspace, reloaded eighth and mute, mixer, reverse drag, cursor, resume and measure keys passed')
}
