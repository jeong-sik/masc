import assert from 'node:assert/strict'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'
import { focusTransfers, observeGesture } from './studio-gesture.mjs'
import { takeOut } from './theme-music-buttons.mjs'

const tracks = 12, measures = 64
function project(title = 'Track scroll', parts = tracks, bars = measures) {
  const reader = new engine.importer.AlphaTexImporter()
  // Two pitches give the scale finder and next-bar choices actual work.
  const part = Array(bars).fill(':4 0.1 r 3.1 r').join(' | ')
  reader.initFromString(Array.from({ length: parts }, (_, i) =>
    '\\track "Part ' + (i + 1) + '" \\instrument 25 ' + part).join(' '), new engine.Settings())
  const score = reader.readScore()
  score.title = title
  return { name: title + '.gp', mimeType: 'application/octet-stream',
    buffer: Buffer.from(new engine.exporter.Gp7Exporter().export(score)) }
}

// Compare a real pointer's dispatch and two frame callbacks in the same
// browser. Durations are diagnostic. Count replaced staff pages and lane
// repaints separately so slow or busy CI hosts don't decide correctness.
async function sample(app, click) {
  const pending = await app.evaluateHandle(root => {
    const source = root.querySelector('[data-el=score]')
    const paper = root.querySelector('[data-el=paper]')
    const frames = { source: 0, paper: 0, lanes: 0, labels: 0 }
    const scope = root.querySelector('[data-el=scoreTools] [data-tool=scope]')
    const harmony = root.querySelector('[data-el=composition] [data-compose=scope]')
    const panel = harmony.closest('details')
    const changes = { elements: 0, labels: 0 }
    const details = new MutationObserver(events => {
      for (const event of events) for (const node of event.removedNodes) {
        if (node.nodeType === Node.TEXT_NODE) changes.labels++
        if (node.nodeType === Node.ELEMENT_NODE) changes.elements++
      }
    })
    if (panel.open) details.observe(panel, { subtree: true, childList: true })
    const labels = [scope, harmony, ...root.querySelectorAll('[data-el=coach] [data-coach=scope], [data-el=coach] [data-coach=status], [data-k=range]')]
    const observer = new MutationObserver(changes => {
      for (const event of changes) {
        if (labels.includes(event.target)) frames.labels += event.removedNodes.length
        else for (const node of event.removedNodes)
          if (node.nodeName.toLowerCase() === 'svg') frames[event.target === source ? 'source' : 'paper']++
      }
    })
    for (const el of [source, paper, ...labels]) observer.observe(el, { childList: true })
    const contexts = [...root.querySelectorAll('.ms-track-lane canvas')].map(c => c.getContext('2d'))
    for (const ctx of contexts) {
      const clear = ctx.clearRect
      ctx.clearRect = function (...args) { frames.lanes++; return clear.apply(this, args) }
    }
    let start
    const begin = () => { start = performance.now() }
    const end = () => {
      frames.event = performance.now() - start
    }
    root.addEventListener('pointerdown', begin, { capture: true, once: true })
    root.addEventListener('click', end, { once: true })
    return () => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => {
      observer.disconnect()
      details.disconnect()
      root.removeEventListener('pointerdown', begin, true)
      root.removeEventListener('click', end)
      for (const ctx of contexts) delete ctx.clearRect
      frames.scope = scope.textContent
      frames.harmony = harmony.textContent
      if (panel.open) frames.composer = changes
      resolve({ ...frames, frames: performance.now() - start })
    })))
  })
  const finish = await observeGesture(app)
  try {
    await click()
    const row = await pending.evaluate(end => end())
    assert(Number.isFinite(row.frames))
    return row
  } finally {
    await pending.dispose()
    console.info('MUSIC_GESTURE', JSON.stringify(await finish()))
  }
}

// One wheel event. Wait until the list has moved and come to rest.
async function turnWheel(page, list, amount) {
  // A fractional distance to the edge can already round to zero while this
  // wheel is still moving the list.
  // Firefox can jump to the edge without any scrollend event, so there the
  // list is at rest once it has moved and then kept its place for ten frames.
  const frames = page.context().browser().browserType().name() === 'firefox' ? 10 : 0
  const view = await list.evaluateHandle((node, { delta, frames }) => {
    const controller = new AbortController()
    const { signal } = controller
    const motion = { node, from: node.scrollTop, settled: false, controller }
    node.addEventListener('wheel', event => {
      if (event.deltaY * delta <= 0) return
      const edge = delta < 0 ? 0 : node.scrollHeight - node.clientHeight
      // Scrolling outward at the edge produces no scrollend event.
      if (motion.from === edge) motion.settled = true
      else if (frames) {
        let top = motion.from, still = 0
        const watch = () => {
          if (signal.aborted) return
          still = node.scrollTop === top ? still + 1 : 0
          top = node.scrollTop
          motion.settled = still >= frames && (top - motion.from) * delta > 0
          if (!motion.settled) requestAnimationFrame(watch)
        }
        requestAnimationFrame(watch)
      } else node.addEventListener('scrollend', () => {
        motion.settled = (node.scrollTop - motion.from) * delta > 0
      }, { signal })
    }, { signal, capture: true, passive: true, once: true })
    return motion
  }, { delta: amount, frames })
  try {
    await page.mouse.wheel(0, amount)
    const moved = await page.waitForFunction(({ node, settled }) => {
      if (!node.isConnected) throw new Error('The scroller was replaced while scrolling')
      return settled
    }, view)
    await moved.dispose()
    return await view.evaluate(({ node }) => [node.scrollTop, node.clientHeight, node.scrollHeight])
  } finally {
    try {
      if (!page.isClosed()) await view.evaluate(({ controller }) => controller.abort())
    } finally {
      await view.dispose()
    }
  }
}

/** Scroll with the wheel. Firefox moves a list by less than its own height per
 * wheel event, however large the amount, so reaching an edge can take several.
 * Other browsers must get there in one. An amount that stops short of the edge
 * is sent once. */
export async function wheel(page, target, amount) {
  // Ignore scrolling caused by hover.
  await target.hover()
  const list = await target.elementHandle()
  try {
    const start = await list.evaluate(node => [node.scrollTop, node.clientHeight, node.scrollHeight])
    const edge = start[0] + amount <= 0 || start[0] + amount >= start[2] - start[1]
    const tops = [start[0]]
    while (true) {
      const position = await turnWheel(page, list, amount)
      const [top, height, length] = position
      tops.push(top)
      if (!edge || (amount < 0 ? top === 0 : Math.abs(length - height - top) < 1)) return position
      const path = JSON.stringify({ amount, height, length, tops })
      assert.equal(page.context().browser().browserType().name(), 'firefox', 'One wheel event must reach the edge ' + path)
      assert((top - tops.at(-2)) * amount > 0, 'The list went back between wheel events ' + path)
    }
  } finally { await list.dispose() }
}

// Start on the bar ruler. The wheel helper moves the pointer to the
// middle of the paper once, then leaves it there as new lines appear.
async function dragToEnd(page, paper) {
  const first = paper.locator('[data-bar="1"] .ms-sheet-range')
  await first.scrollIntoViewIfNeeded()
  const box = await first.boundingBox()
  await page.mouse.move(box.x + box.width / 2, box.y + 8)
  const finish = await observeGesture(paper)
  await page.mouse.down()
  try {
    await page.mouse.move(box.x + box.width / 2 + 40, box.y + 48, { steps: 10 })
    assert(await paper.locator('[data-bar="1"].is-selected').count() > 0)
    const position = await wheel(page, paper, 100000)
    await paper.locator('[data-bar="' + measures + '"]').waitFor()
    assert.equal(await first.count(), 0)
    const selected = paper.locator('[data-bar].is-selected')
    assert(await selected.count() > 0, 'The range must reach the newly visible music before release')
    await page.keyboard.press('Escape')
    assert.equal(await selected.count(), 0)
    return position
  } finally {
    await page.mouse.up()
    const { dispatch, gaps } = await finish()
    console.info('MUSIC_DRAG_SCROLL', JSON.stringify({ dispatch, frames: gaps.length, longest: gaps.length ? Math.max(...gaps) : null }))
  }
}

async function checkSourceRest(page, app, directory) {
  const reader = new engine.importer.AlphaTexImporter()
  reader.initFromString(String.raw`\track "Guitar" \instrument 25 :1 0.1 | r | r | r | r | 1.1`, new engine.Settings())
  const score = reader.readScore()
  score.title = 'Four silent measures'
  score.stylesheet.perTrackMultiBarRest = new Set([0])
  const file = { name: 'Silence.gp', mimeType: 'application/octet-stream',
    buffer: Buffer.from(new engine.exporter.Gp7Exporter().export(score)) }
  const source = app.locator('[data-el=score]')
  const tool = name => app.locator('[data-el=scoreTools] [data-tool="' + name + '"]')
  await app.locator('[data-el=file]').setInputFiles(file)
  await app.locator('[data-el=name]').filter({ hasText: score.title }).waitFor()
  const glyph = String.fromCodePoint(engine.model.MusicFontSymbol.RestHBarLeft)
  await source.locator('svg text').filter({ hasText: glyph }).first().waitFor()
  await tool('next').click()
  assert.equal(await tool('scope').textContent(), '2마디')
  const cursor = source.locator('.ms-bar-highlight')
  const first = await cursor.boundingBox()
  assert(first && first.width > 0)
  const y = first.y + first.height / 2
  await page.mouse.click(first.x + 3.5 * first.width, y)
  assert.equal(await tool('scope').textContent(), '5마디')
  assert.equal(await app.locator('[data-el=time]').textContent(), '005.01')
  const last = await cursor.boundingBox()
  assert(last && Math.abs(last.x - first.x - first.width * 3) < 1)
  await page.keyboard.down('Shift')
  try {
    await page.mouse.click(first.x + 1.5 * first.width, y)
  } finally { await page.keyboard.up('Shift') }
  assert.equal(await tool('scope').textContent(), '3–5마디')
  assert.equal(await tool('loop').getAttribute('aria-pressed'), 'true')
  await app.screenshot({ path: join(directory, 'desktop-music-source-rest.png') })
  await page.keyboard.press('Escape')
  assert.equal(await cursor.isVisible(), false)
  assert.equal(await tool('clear').isEnabled(), false)
  console.info('MUSIC_REST', JSON.stringify({ first, last, selected: [3, 5] }))
}

export async function checkInteraction(page, app, directory, fonts) {
  const el = key => app.locator('[data-el="' + key + '"]')
  const meter = []
  const rows = el('tracks'), source = el('score')
  const lanes = rows.locator('.ms-track-lane canvas')
  // SoundFonts are prefetched. The first play message, not the download,
  // distinguishes moving around a silent score from auditioning a note.
  const preview = await page.evaluateHandle(() => {
    const sent = { played: false }
    const post = MessagePort.prototype.postMessage
    MessagePort.prototype.postMessage = function (data, ...rest) {
      const play = data?.kind === 'play' && data.song?.line?.time?.length > 0
      const result = post.call(this, data, ...rest)
      if (play) {
        sent.played = true
        MessagePort.prototype.postMessage = post
      }
      return result
    }
    return sent
  })
  await el('file').setInputFiles(project())
  await lanes.nth(tracks - 1).waitFor({ state: 'attached' })
  await source.locator('svg').first().waitFor()
  assert.equal(await lanes.count(), tracks)
  await takeOut(app, 'clear')
  const firstInk = await source.locator(':scope > svg path').first().evaluateHandle(path => path)
  try {
    for (const part of [2, 1]) {
      const finish = await observeGesture(app)
      try {
        await rows.locator('.ms-track-row').nth(part - 1).locator('button[aria-current]').click()
        assert.equal(await el('trackName').innerText(), 'Part ' + part)
        assert.equal(await source.evaluate(host => host.scrollTop), 0)
        assert.equal(await firstInk.evaluate(path => path.isConnected), part === 1)
      } finally {
        console.info('MUSIC_TRACK_SWITCH', JSON.stringify({ part, ...await finish() }))
      }
    }
  } finally { await firstInk.dispose() }
  await page.keyboard.press('Escape')
  const position = {
    source: await wheel(page, source, 610),
    down: await wheel(page, rows, 1200),
  }
  const last = rows.locator('.ms-track-row').last()
  assert(position.source[0] > 0 && position.down[0] > 0)
  await wheel(page, source, 100000)
  const showsMusic = () => source.evaluate(host => {
    // A hidden SVG has a zero-sized client rect. Find the expected
    // systems by their page coordinates before checking the real boxes.
    const y = host.scrollTop, end = y + host.clientHeight
    const visible = [...host.querySelectorAll(':scope > svg')].filter(node => {
      const top = parseFloat(node.style.top)
      return top + parseFloat(node.getAttribute('height')) > y + 1 && top < end - 1
    })
    return visible.some(svg => svg.querySelector('text, path'))
      && visible.every(svg => svg.getBoundingClientRect().height > 0 && svg.hasChildNodes())
  })
  assert(await showsMusic(), 'A wheel jump must reveal the last systems, including the notes, before a track change')
  const track = await last.locator('.ms-track-info button').first().evaluate(button => {
    const box = button.getBoundingClientRect()
    const x = box.left + box.width / 2, y = box.top + box.height / 2
    return { x, y, visible: button.contains(document.elementFromPoint(x, y)) }
  })
  assert(track.visible, 'The wheel must bring the last track under the pointer')
  await page.mouse.click(track.x, track.y)
  assert.equal(await el('trackName').innerText(), 'Part ' + tracks)
  assert.equal(await source.evaluate(host => host.scrollTop), 0)
  position.afterTrack = await rows.evaluate(element => element.scrollTop)
  assert.equal(position.afterTrack, position.down[0])
  const lane = lanes.last()
  const width = (await lane.boundingBox()).width
  for (const fraction of [0.08, 0.22, 0.42]) {
    meter.push(await sample(app, () => lane.click({ position: { x: width * fraction, y: 16 } })))
    const playing = await lane.evaluate(canvas => {
      const box = canvas.getBoundingClientRect()
      const y = box.top + box.height / 2
      const head = [...canvas.closest('[data-el=tracks]').querySelectorAll('.ms-lane-head')]
        .map(node => node.getBoundingClientRect()).find(rect => rect.top <= y && rect.bottom > y)
      return head && head.left - box.left
    })
    assert(Math.abs(playing - width * fraction) < 2, 'The playhead must cross the clicked point on the scrolled lane')
  }
  assert.equal(new Set(meter.map(row => row.scope)).size, meter.length)
  const marker = await app.locator('.ms-arr-head').evaluate(head => {
    const arrow = getComputedStyle(head, '::before')
    return { width: parseFloat(arrow.width), height: parseFloat(arrow.borderTopWidth) }
  })
  assert(marker.width < 12 && marker.height > 0, 'The ruler arrow must mark one position without covering later bars')
  assert.equal(await app.locator('[data-tool=clear]').isEnabled(), true)
  await app.screenshot({ path: join(directory, 'desktop-music-scroll.png') })
  const height = () => source.evaluate(element => element.clientHeight)
  const initial = await height()
  const toggle = el('toggleTracks'), grip = el('trackSize')
  const afterLayout = () => page.evaluate(() => new Promise(resolve =>
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
  async function showTracks(open) {
    const finish = await observeGesture(app)
    try {
      await toggle.click()
      await afterLayout()
      assert.equal(await toggle.getAttribute('aria-expanded'), String(open))
      assert.equal(await rows.isVisible(), open)
      assert.equal(await grip.isVisible(), open)
    } finally {
      console.info('MUSIC_TRACK_PANEL', JSON.stringify({ open, ...await finish() }))
    }
  }
  await showTracks(false)
  assert(await height() > initial)
  await showTracks(true)
  assert.equal(await height(), initial)
  assert.equal(await rows.evaluate(node => node.scrollTop), position.afterTrack)
  // A second close can arrive before a pending scroll restoration. End
  // at the same size and check that the original track remains in view.
  await toggle.evaluate(button => {
    for (let cycle = 0; cycle < 2; cycle++) {
      button.click()
      button.click()
    }
  })
  await afterLayout()
  assert.equal(await rows.evaluate(node => node.scrollTop), position.afterTrack)
  position.up = await wheel(page, rows, -1200)
  assert.equal(position.up[0], 0)
  await grip.press('Home')
  assert(await height() > initial)
  await grip.press('Enter')
  assert.equal(await height(), initial)
  const box = await grip.boundingBox()
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
  await page.mouse.down()
  await page.mouse.move(box.x + box.width / 2, box.y + 80)
  await page.mouse.up()
  assert(await height() > initial)
  await grip.dblclick()
  assert.equal(await height(), initial)
  await page.keyboard.press('Escape')
  assert.equal(await source.locator('.ms-bar-highlight').isVisible(), false)
  assert.equal(await rows.locator('.ms-lane-selection:visible').count(), 0)
  const desktopWidth = await source.evaluate(node => Math.max(
    ...[...node.querySelectorAll(':scope > svg')].map(svg => svg.getBoundingClientRect().width)))
  const paper = el('paper')
  const [scrolled, , extent] = await wheel(page, source, 100000)
  assert(scrolled > 0)
  for (const name of ['scoreView', 'sourceView', 'scoreView']) {
    const gesture = await sample(app, () => el(name).click())
    assert.equal(gesture.source, 0, 'Switching editors must keep the original pages')
    assert.equal(await el(name).getAttribute('aria-pressed'), 'true')
    if (name === 'scoreView') {
      assert.equal(await source.isVisible(), false)
      assert(await paper.evaluate(node => document.activeElement === node))
    } else {
      assert.equal(await paper.isVisible(), false)
      assert.equal(await source.evaluate(node => node.scrollTop), scrolled)
      assert(await showsMusic(), 'The original must reopen at the last system')
      const [middle, , total] = await wheel(page, source, -Math.round(scrolled / 2))
      assert.equal(total, extent)
      assert(middle > 0 && middle < scrolled)
      assert(await showsMusic(), 'The systems between the ends must be visible on the first jump back')
    }
  }
  await paper.press('Home')
  const notes = paper.locator('[data-part=staff][data-note-id]')
  assert.equal(await preview.evaluate(sent => sent.played), false, 'Track navigation must stay silent')
  const loaded = [...fonts]
  assert(loaded.length > 0)
  assert.equal(new Set(loaded).size, loaded.length, 'Tracks sharing instruments should share downloads')
  const clicks = []
  for (const index of [0, 1, 2, 3, 0]) {
    const note = notes.nth(index)
    const id = await note.getAttribute('data-note-id')
    clicks.push(await sample(app, () => note.click()))
    assert.equal(await el('paper').locator('[data-part=staff].is-picked').first().getAttribute('data-note-id'), id)
  }
  await page.waitForFunction(sent => sent.played, preview)
  await preview.dispose()
  // The original Guitar Pro track can be heard and copied, but not edited in place.
  assert(!await el('noteDetails').isVisible())
  assert.deepEqual(fonts, loaded, 'The preview must use the instruments loaded with the score')
  assert.equal(await el('copyNotes').isEnabled(), true)
  const panel = el('composition').locator('.ms-composition')
  const summary = panel.locator(':scope > summary')
  await summary.click()
  await panel.locator('[data-idea]').first().waitFor()
  const compose = []
  for (const index of [1, 2, 3, 0, 1, 2, 3, 0]) {
    const note = notes.nth(index)
    const id = await note.getAttribute('data-note-id')
    const result = await sample(app, () => note.click())
    assert(await paper.evaluate(node => document.activeElement === node),
      'After selecting a note from the open composition panel, the keyboard must edit the score')
    assert.equal(await paper.locator('[data-part=staff].is-picked').first().getAttribute('data-note-id'), id)
    assert.equal(result.harmony, result.scope)
    assert.equal(await panel.locator('[data-compose=next]').textContent(), (index < 2 ? '2' : '3') + '마디 첫 음')
    const pitch = index % 2 === 0 ? 64 : 67
    assert(await panel.locator('.ms-picked-pitch[data-pitch="' + pitch + '"]').count() > 0)
    compose.push(result)
  }
  console.info('MUSIC_COMPOSER', JSON.stringify({ tracks, measures, compose }))
  const focus = await paper.or(summary).evaluateAll(focusTransfers)
  console.info('MUSIC_FOCUS', JSON.stringify(focus))
  for (const row of compose) {
    assert.deepEqual(row.composer, { elements: 0, labels: 0 })
    assert.deepEqual([row.source, row.paper, row.lanes], [0, 0, 0])
  }
  const chart = panel.locator('[data-compose=measures]')
  const cells = chart.locator('[data-measure-tick]')
  assert.equal(await cells.count(), 0)
  await chart.locator('summary').click()
  await cells.nth(1).waitFor()
  assert.equal(await cells.count(), 2)
  assert.equal(await el('copyNotes').isEnabled(), true)
  await cells.nth(1).click()
  assert.equal(await chart.evaluate(node => node.open), false)
  assert.equal(await panel.locator('[data-compose=scope]').textContent(), '2마디')
  assert.equal(await panel.locator('[data-compose=next]').textContent(), '3마디 첫 음')
  assert.equal(await el('delete').isEnabled(), false)
  assert.equal(await app.locator('[data-tool=clear]').isEnabled(), true)
  console.info('MUSIC_BAR_MAP first visit selected the second measure without copying a note')
  await summary.click()
  await paper.focus()
  await page.keyboard.press('Escape')
  assert.equal(await el('copyNotes').isEnabled(), false)
  assert.equal(await app.locator('[data-tool=clear]').isEnabled(), false)
  position.afterEscape = {
    notes: await el('paper').locator('.is-picked').count(),
    range: await el('paper').locator('[data-bar].is-selected').count(),
    canPick: await app.locator('[data-tool=pick]').isEnabled(),
  }
  console.info('MUSIC_INTERACTION', JSON.stringify({ tracks, measures, position, meter, clicks }))
  assert.deepEqual(position.afterEscape, { notes: 0, range: 0, canPick: false })
  for (const sample of [...meter, ...clicks]) {
    assert.deepEqual([sample.source, sample.paper, sample.lanes, sample.labels], [0, 0, 0, 0])
    assert.equal(sample.harmony, sample.scope)
  }
  await paper.press('Home')
  const firstId = await notes.first().getAttribute('data-note-id')
  const [top, visible, length] = await dragToEnd(page, paper)
  assert(top > 0 && top + visible >= length - 1)
  const end = paper.locator('[data-bar="' + measures + '"]')
  await end.waitFor()
  assert.equal(await paper.locator('.is-selected,.is-picked').count(), 0)
  assert(await el('copyNotes').isDisabled())
  // A locator click would scroll the page on its own. Check the actual
  // position and the hit target before giving Playwright that chance.
  const lastHit = () => notes.last().evaluate(node => {
    const view = node.closest('[data-el=paper]')
    const bounds = node.getBoundingClientRect()
    const x = bounds.x + bounds.width / 2, y = bounds.y + bounds.height / 2
    const target = document.elementFromPoint(x, y)
    return { visible: node.contains(target), id: node.dataset.noteId, x, y,
      top: view.scrollTop, height: view.clientHeight, total: view.scrollHeight,
      document: node.closest('[data-el=document]').scrollTop }
  })
  const hit = await lastHit()
  assert(hit.visible)
  assert.notEqual(firstId, hit.id)
  await page.mouse.click(hit.x, hit.y)
  assert.equal(await end.evaluate(node => node.classList.contains('is-selected')), true)
  const picked = await lastHit()
  console.info('MUSIC_END', JSON.stringify({ hit, picked, top, length, visible }))
  assert.equal(picked.id, hit.id)
  assert.equal(hit.top, top)
  assert.equal(picked.top, top)
  assert.equal(picked.y, hit.y)
  await app.locator('[data-tool=clear]').click()
  assert.equal(await paper.locator('.is-picked, [data-bar].is-selected').count(), 0)
  assert.equal((await wheel(page, paper, -100000))[0], 0)
  await notes.first().click()
  assert.equal(await paper.locator('.is-picked[data-part=staff]').first().getAttribute('data-note-id'), firstId)
  await page.setViewportSize({ width: 390, height: 844 })
  await el('sourceView').click()
  // The original was hidden throughout the resize. Its staff must reflow
  // to the phone layout even though the part and profile stayed the same.
  await page.waitForFunction(wide => {
    const systems = document.querySelectorAll('.rt-music-studio [data-el=score] > svg')
    const width = Math.max(...[...systems].map(svg => svg.getBoundingClientRect().width))
    return width > 0 && width < wide
  }, desktopWidth)
  assert((await wheel(page, source, 670))[0] > 0)
  assert((await wheel(page, rows, 1200))[0] > 0)
  await showTracks(false)
  const compact = await app.locator('.ms-collaboration').evaluate(panel => {
    const items = Array.from(panel.querySelectorAll(':scope > details > summary, :scope > div > details > summary'))
      .filter(el => el.clientHeight)
    return { available: panel.clientWidth, items: items.map(el => ({
      width: el.clientWidth, content: el.scrollWidth, height: el.clientHeight,
    })) }
  })
  assert(compact.items.length >= 2)
  for (const item of compact.items) {
    assert(item.width >= compact.available * 0.9)
    assert(item.content <= item.width + 1)
    assert(item.height < 64)
  }
  const toggleInput = el('inputTools').locator(':scope > summary')
  await toggleInput.click()
  assert(await el('inputTools').evaluate(el => el.open))
  await toggleInput.click()
  await page.screenshot({ path: join(directory, 'phone-music-scroll.png') })
  const parts = 26
  await el('file').setInputFiles(project('Another score', parts, 16))
  await el('name').filter({ hasText: 'Another score' }).waitFor()
  await source.locator('svg').first().waitFor()
  assert.equal(await source.evaluate(node => node.scrollTop), 0)
  await showTracks(true)
  assert.equal(await rows.evaluate(node => node.scrollTop), 0)
  assert.equal(await el('trackName').innerText(), 'Part 1')
  // The score changed while the list had no drawable canvases.
  assert(await lanes.first().evaluate(canvas => {
    const { width, height } = canvas
    return width === Math.round(canvas.getBoundingClientRect().width * devicePixelRatio) &&
      canvas.getContext('2d').getImageData(0, 0, width, height).data.some(value => value !== 0)
  }), 'The new score must show a painted track at the current width')
  console.info('MUSIC_SCROLL', JSON.stringify({ top, visible, length, initial, measures, tracks, compact }))
  // A manually enlarged list must shrink when it reopens in a shorter
  // window. The new part must be reachable without Playwright scrolling.
  await page.setViewportSize({ width: 1440, height: 1800 })
  await afterLayout()
  await grip.press('End')
  const tall = await rows.evaluate(node => node.clientHeight)
  await showTracks(false)
  await page.setViewportSize({ width: 1440, height: 640 })
  await el('addMenu').locator('summary').click()
  // Chromium can report a resize loop on window without a Playwright pageerror.
  const faults = await page.evaluateHandle(() => {
    const errors = [], controller = new AbortController()
    window.addEventListener('error', event => errors.push(event.message), { signal: controller.signal })
    return { errors, controller }
  })
  try {
    await el('addTrack').click()
    await afterLayout()
    assert.deepEqual(await faults.evaluate(({ errors }) => errors), [])
  } finally {
    await faults.evaluate(({ controller }) => controller.abort())
    await faults.dispose()
  }
  assert.equal(await lanes.count(), parts + 1)
  const shorter = await rows.evaluate(node => node.clientHeight)
  const editorHeight = await el('document').evaluate(node => node.clientHeight)
  assert(shorter > 0 && shorter < tall && shorter <= Math.ceil(editorHeight / 2))
  assert.equal(Number(await grip.getAttribute('aria-valuenow')), shorter)
  assert(await rows.evaluate(node => node.scrollTop > 0 && Math.abs(node.scrollHeight - node.clientHeight - node.scrollTop) < 1),
    'A shorter viewport must still show the new part at the bottom of the reopened list')
  assert(await last.evaluate(node => {
    const box = node.getBoundingClientRect()
    return node.contains(document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2))
  }), 'The new track must be under the pointer')
  // Keep the outer list at one row while undo changes its content height.
  // In a tall enough window the last available grip stop is the last row.
  const content = await rows.evaluate(node => node.scrollHeight)
  await page.setViewportSize({ width: 1440, height: 2 * content + 600 })
  await afterLayout()
  await grip.press('Home')
  await afterLayout()
  const held = await rows.evaluate(node => node.clientHeight)
  const limit = () => grip.getAttribute('aria-valuemax').then(Number)
  assert.equal(await limit(), content)
  await el('undo').click()
  await afterLayout()
  assert.equal(await lanes.count(), parts)
  assert.equal(await rows.evaluate(node => node.clientHeight), held)
  assert.equal(await limit(), await rows.evaluate(node => node.scrollHeight))
  assert((await limit()) < content)
  await page.setViewportSize({ width: 1440, height: 900 })
  await grip.press('Enter')
  await checkSourceRest(page, app, directory)
}
