import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer, model } from '@coderline/alphatab'

function controls(page, download) {
  const editor = page.locator('.gp-test-host .ms-gp-editor[open]')
  const pick = key => editor.locator('[data-gp=' + key + ']')
  const action = key => editor.locator('[data-gp-action=' + key + 'Voice]')
  const field = key => editor.locator('[data-gp-field=' + key + 'Voice]')
  // Both Firefox tabs can report visible and focused. Explicitly activate
  // the tab receiving the next gestures so it gets animation frames.
  const activate = () => page.bringToFront()
  const bytes = async () => {
    await pick('format').selectOption('gp')
    return download(page, pick('download'), 'gp')
  }
  return { editor, pick, action, field, bytes, activate }
}

function attacks(bytes, track = 0) {
  const score = importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(bytes))
  return score.tracks[track].staves[0].bars.map(bar =>
    bar.voices[0].beats.flatMap(beat => beat.notes.map(note => [beat.playbackStart, note.realValue])))
}

async function checkTwoParts(sender, target, directory, size) {
  async function duplicate(window, name) {
    await window.editor.locator('[data-panel=track]').click()
    await window.editor.locator('[data-gp-field=copyName]').fill(name)
    await window.editor.locator('[data-gp-action=duplicateTrack]').click()
    assert.equal(await window.pick('track').inputValue(), '1')
  }
  await duplicate(sender, 'Source name')
  await target.activate()
  await duplicate(target, 'Local name')
  await sender.activate()
  await sender.editor.locator('[data-panel=notes]').click()
  await sender.pick('bar').fill('1')
  await sender.pick('bar').press('Tab')
  // Values start at zero. A string can also match the preceding beat's
  // one-based label and put a technique on the wrong note before copying.
  const beat = sender.pick('beat')
  await beat.selectOption({ value: '0' })
  await sender.editor.locator('[data-gp-field=fret]').fill('3')
  await sender.editor.locator('[data-gp-action=move]').click()
  await sender.editor.locator('[data-panel=effects]').click()
  await sender.pick('tools').locator('[data-gp-field=Accent]').selectOption('4')
  await sender.pick('tools').locator('[data-gp-field=PickStroke]').selectOption('Down')
  await sender.pick('tools').locator('[data-gp-field=SlideOut]').selectOption('1')
  await sender.pick('tools').locator('[data-gp-field=bend-end]').fill('0')
  await sender.pick('tools').locator('[data-gp-action=bend]').click()
  await beat.selectOption({ value: '1' })
  assert.equal(await beat.inputValue(), '1')
  await sender.pick('tools').locator('[data-gp-field=HarmonicType]').selectOption('Artificial')
  await sender.pick('tools').locator('[data-gp-field=harmonicFret]').fill('7')
  await sender.pick('tools').locator('[data-gp-action=setHarmonicFret]').click()
  await sender.editor.locator('[data-panel=measures]').click()
  await sender.pick('tools').locator('[data-gp-field=label]').fill('A')
  await sender.pick('tools').locator('[data-gp-field=section]').fill('Refrain')
  await sender.pick('tools').locator('[data-gp-action=section]').click()
  await sender.editor.locator('[data-panel=text]').click()
  await sender.pick('tools').locator('[data-gp-field=tempo]').fill('84')
  await sender.pick('tools').locator('[data-gp-action=tempo]').click()
  const from = await sender.bytes()
  assert.deepEqual(attacks(from, 1)[0], [[0, 67], [960, 83]])
  await sender.editor.locator('[data-panel=passage]').click()
  const parts = sender.editor.locator('[data-send-parts]')
  await parts.locator('summary').click()
  await parts.locator('[data-copy-all]').check()
  await parts.locator('[data-copy-sections]').check()
  await parts.locator('[data-copy-tempo]').check()
  await sender.action('parts').click()
  await sender.field('outgoing').waitFor()
  const text = await sender.field('outgoing').inputValue()
  await target.activate()
  assert.deepEqual(JSON.parse(text).tracks.map(t => t.number), [1, 2])
  assert(!text.includes('Source name'))
  await target.pick('track').selectOption({ value: '0' })
  await target.pick('bar').fill('2')
  await target.pick('bar').press('Tab')
  await target.editor.locator('[data-panel=passage]').click()
  const before = await target.bytes()
  await target.field('incoming').fill(text)
  await target.action('review').click()
  const status = target.editor.locator('[data-passage=exchange] output')
  assert(await target.action('apply').isEnabled(), await status.textContent())
  const sections = target.editor.locator('[data-receive-sections]')
  const tempo = target.editor.locator('[data-receive-tempo]')
  const times = target.editor.locator('[data-receive-times]')
  assert.equal(await sections.isChecked(), false)
  assert.equal(await tempo.isChecked(), false)
  await sections.check()
  await tempo.check()
  await times.fill('2')
  assert(await target.action('apply').isDisabled())
  await target.action('review').click()
  assert.match(await status.textContent(), /받을 마디가 부족/)
  assert.deepEqual(await target.bytes(), before)
  await times.fill('1')
  await target.editor.locator('[data-receive-track="1"]').selectOption('1')
  assert(await target.action('apply').isDisabled())
  await target.action('review').click()
  assert(await target.action('apply').isDisabled())
  await target.editor.locator('[data-receive-track="2"]').selectOption('0')
  await target.action('review').click()
  assert(await target.action('apply').isEnabled(), await status.textContent())
  assert.match(await status.textContent(), /악센트/)
  assert.match(await status.textContent(), /피킹/)
  assert.match(await status.textContent(), /슬라이드/)
  assert.match(await status.textContent(), /벤드/)
  assert.match(await status.textContent(), /하모닉스/)
  assert.deepEqual(await target.bytes(), before)
  await target.action('apply').scrollIntoViewIfNeeded()
  await target.editor.screenshot({ path: join(directory, size + '-gp-part-transfer.png') })
  await target.action('apply').click()
  const saved = await target.bytes()
  for (const track of [0, 1]) {
    assert.deepEqual(attacks(saved, track)[0], attacks(before, track)[0])
    assert.deepEqual(attacks(saved, track)[1], attacks(from, 1 - track)[0])
  }
  const score = importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(saved))
  assert.equal(score.tracks[1].name, 'Local name')
  assert.equal(score.masterBars[1].section.marker, 'A')
  assert.equal(score.masterBars[1].section.text, 'Refrain')
  assert.equal(score.masterBars[1].tempoAutomations[0].value, 84)
  const [first, second] = score.tracks[0].staves[0].bars[1].voices[0].beats
  assert.equal(first.notes[0].accentuated, model.AccentuationType.Heavy)
  assert.equal(first.pickStroke, model.PickStroke.Down)
  const initial = importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(from))
  const start = initial.tracks[1].staves[0].bars[0].voices[0].beats[0].notes[0]
  const curve = head => head.bendPoints.map(({ offset, value }) => [offset, value])
  assert.equal(first.notes[0].slideTarget, second.notes[0])
  assert.equal(first.notes[0].hasBend, true)
  assert.deepEqual(curve(first.notes[0]), curve(start))
  assert.equal(second.notes[0].hasBend, false)
  assert.equal(first.notes[0].isHarmonic, false)
  assert.equal(second.notes[0].harmonicType, model.HarmonicType.Artificial)
  assert.equal(second.notes[0].harmonicValue, 7)
  assert.equal(second.notes[0].realValueWithoutHarmonic, 64)
  assert.notEqual(second.notes[0].accentuated, first.notes[0].accentuated)
  assert.notEqual(second.pickStroke, first.pickStroke)
  await sender.activate()
  assert.deepEqual(await sender.bytes(), from)
  await target.activate()
  await target.pick('undo').click()
  assert.deepEqual(await target.bytes(), before)
  await target.pick('track').selectOption({ value: '0' })
  await target.pick('bar').fill('1')
  await target.pick('bar').press('Tab')
  await target.editor.locator('[data-panel=passage]').click()
  await target.field('incoming').fill(text)
  await target.action('review').click()
  await times.fill('2')
  await sections.check()
  await tempo.check()
  await target.action('review').click()
  assert(await target.action('apply').isEnabled(), await status.textContent())
  assert.match(await status.textContent(), /1–2마디.*2회/)
  await target.action('apply').scrollIntoViewIfNeeded()
  await target.editor.screenshot({ path: join(directory, size + '-gp-master-paste.png') })
  await target.action('apply').click()
  const repeated = await target.bytes()
  const twice = importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(repeated))
  assert.deepEqual(twice.masterBars.map(m => m.section?.text), ['Refrain', 'Refrain'])
  assert.deepEqual(twice.masterBars.map(m => m.tempoAutomations[0].value), [84, 84])
  for (const track of [0, 1]) {
    const first = attacks(from, track)[0]
    assert.deepEqual(attacks(repeated, track), [first, first])
  }
  await target.pick('undo').click()
  assert.deepEqual(await target.bytes(), before)
  await target.pick('undo').click()
  await sender.activate()
  for (const edit of ['tempo', 'section', 'harmonic contact', 'harmonic type', 'bend', 'slide', 'pick stroke', 'accent', 'fret', 'track']) {
    assert(await sender.pick('undo').isEnabled(), edit)
    await sender.pick('undo').click()
  }
  console.info(size, 'GP mapped two tracks in reverse order, restored both received voices together and kept local names')
  console.info(size, 'GP repeated two tracks, section and 84 BPM, and undid both copies with one action')
}

// Own a second page in this isolated gallery context. The browser under
// test never reads or replaces the operator's clipboard. The sender must
// still let a player copy the selected text if write permission is denied.
export async function checkVoiceWindows(page, { url, prefix, serveScore, openStudy, download, directory, size }) {
  const receiver = await page.context().newPage()
  const sender = controls(page, download), target = controls(receiver, download)
  let study, restore
  try {
    const shell = new URL('gp-receiver.html', prefix).href
    const viewport = page.viewportSize()
    await receiver.setViewportSize(viewport)
    await receiver.route(prefix + '**', serveScore)
    await receiver.route(shell, route => route.fulfill({
      contentType: 'text/html', body: '<!doctype html><html lang="ko"><meta charset="utf-8">' +
        '<meta name="viewport" content="width=device-width, initial-scale=1"><body></body></html>',
    }))
    await receiver.goto(shell)
    const colors = await page.evaluate(() => {
      const style = getComputedStyle(document.documentElement)
      return Array.from(style).filter(key => key.startsWith('--')).map(key => [key, style.getPropertyValue(key)])
    })
    await receiver.evaluate(async ({ pairs, url }) => {
      for (const [name, value] of pairs) document.documentElement.style.setProperty(name, value)
      const font = new FontFace('MASC Bravura', 'url(' + url + 'Bravura.woff2)')
      document.fonts.add(await font.load())
    }, { pairs: colors, url })
    await receiver.addStyleTag({ url: url + 'studio-web/studio.css' })
    await target.activate()
    study = await openStudy(receiver, url)
    await receiver.locator('.gp-test-host [data-el=gpEditor]').click()
    await target.editor.locator('[data-gp=paper] svg').first().waitFor()
    const shown = await study.app.evaluate(({ host, blackHead }) => {
      const heads = [...host.querySelectorAll('[data-gp=paper] g.at > text')].filter(el => el.textContent === blackHead)
      const [head] = heads
      const font = [...document.fonts].some(face => face.family.includes('MASC Bravura') && face.status === 'loaded')
      return { width: document.documentElement.clientWidth, heads: heads.length, font,
        drawn: !!head && getComputedStyle(head).fontFamily.includes('MASC Bravura') && head.getBBox().width > 0 }
    })
    assert.deepEqual(shown, { width: viewport.width, heads: 3, font: true, drawn: true })
    const original = await target.bytes()
    assert.deepEqual(attacks(original), [[[0, 64], [960, 64]], [[0, 64]]])
    await sender.activate()
    const from = await sender.bytes()
    restore = await page.evaluateHandle(() => {
      const prior = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
      Object.defineProperty(navigator, 'clipboard', { configurable: true,
        value: { writeText: () => Promise.reject(new DOMException('Denied', 'NotAllowedError')) } })
      return () => {
        if (prior) Object.defineProperty(navigator, 'clipboard', prior)
        else delete navigator.clipboard
      }
    })
    await sender.editor.locator('[data-panel=passage]').click()
    await sender.action('send').click()
    const outgoing = sender.field('outgoing')
    await outgoing.waitFor({ timeout: 6000 })
    const text = await outgoing.evaluate(node => node.value.slice(node.selectionStart, node.selectionEnd))
    assert(text.length > 0)
    assert.equal(await sender.pick('undo').isEnabled(), false)
    await target.activate()
    await target.editor.locator('[data-panel=passage]').click()
    await target.field('incoming').fill(text)
    await target.action('review').click()
    const status = target.editor.locator('[data-passage=exchange] output')
    assert(await target.action('apply').isEnabled(), await status.textContent())
    await target.pick('after').click()
    assert(await target.action('apply').isDisabled())
    assert.equal(await target.field('incoming').inputValue(), text)
    await target.action('review').click()
    assert(await target.action('apply').isEnabled(), await status.textContent())
    assert.match(await status.textContent(), /1성부.*2마디/)
    await target.action('apply').scrollIntoViewIfNeeded()
    await target.editor.screenshot({ path: join(directory, size + '-gp-window-copy.png') })
    assert.equal(await target.pick('undo').isEnabled(), false)
    await target.action('apply').click()
    assert(await target.pick('undo').isEnabled())
    assert.deepEqual(attacks(await target.bytes()), [[[0, 64], [960, 64]], [[0, 64], [960, 64]]])
    await target.pick('undo').click()
    assert.deepEqual(await target.bytes(), original)
    await sender.activate()
    assert.deepEqual(await sender.bytes(), from)
    console.info(size, 'GP two-window voice copy, changed selection, reopened attacks, original bytes and undo passed', shown)
    await checkTwoParts(sender, target, directory, size)
    assert.deepEqual(await sender.bytes(), from)
    await target.activate()
    assert.deepEqual(await target.bytes(), original)
  } finally {
    try {
      if (restore) {
        await restore.evaluate(fn => fn())
        await restore.dispose()
      }
    } finally {
      try { await study?.close() }
      finally { await receiver.close() }
    }
    await page.bringToFront()
    await sender.editor.locator('[data-panel=effects]').click()
  }
}
