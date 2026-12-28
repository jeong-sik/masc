import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'
import { importMidiSource, midiSourcePattern } from '../../tools/alphatex/midi-source.mjs'
import { scorePerformance } from '../../tools/alphatex/score-performance.mjs'
import { gpBinaryFixture } from '../../tools/alphatex/test/gp-binary-fixture.mjs'

const played = midi => midiSourcePattern(midi).notes.map(({ start, pitch, duration }) => ({ start, pitch, duration }))

export function checkKoreanCopy(bytes) {
  // Reopen with fresh settings. The GP copy must no longer need the source code page.
  const settings = new engine.Settings()
  const score = engine.importer.ScoreLoader.loadScoreFromBytes(bytes, settings)
  assert.equal(score.title, '한글')
  assert.equal(score.artist, '한글 A')
  assert.equal(score.tracks[0].name, '한글')
  const notes = played(scorePerformance(engine, { score, settings }).midi)
  assert.deepEqual(notes.map(n => [n.start, n.pitch]), [[0, 67]])
  assert(notes[0].duration > 0)
  return notes
}

async function download(page, gp, extension) {
  await gp('format').selectOption(extension)
  const [file] = await Promise.all([page.waitForEvent('download'), gp('download').click()])
  assert.equal(await file.failure(), null)
  assert(file.suggestedFilename().endsWith('.' + extension))
  return new Uint8Array(await readFile(await file.path()))
}

// Use the page already mounted for the Studio audio and notation scenarios.
export async function checkGpText(page, app, directory, imports) {
  const el = key => app.locator('[data-el="' + key + '"]')
  const modal = app.locator('.ms-gp-text[open]')
  const text = key => modal.locator('[data-gp-text="' + key + '"]')
  const editor = app.locator('.ms-gp-editor[open]')
  const gp = key => editor.locator('[data-gp="' + key + '"]')
  const original = page.viewportSize()
  try {
    for (const [label, version, width, height] of [['desktop', 5, 1440, 900], ['phone', 3, 390, 844]]) {
      await page.setViewportSize({ width, height })
      const name = 'input.GP' + version
      const buffer = Buffer.from(gpBinaryFixture(version, undefined, [0xc7, 0xd1, 0xb1, 0xdb]))
      const pick = () => el('file').setInputFiles({ name, mimeType: 'application/octet-stream', buffer })
      const before = imports.length
      const project = await el('library').inputValue()
      await pick()
      assert.equal(await text('encoding').inputValue(), 'windows-1252')
      assert.notEqual(await text('title').innerText(), '한글')
      await text('cancel').click()
      await modal.waitFor({ state: 'detached' })
      assert.equal(imports.length, before)
      assert.equal(await el('library').inputValue(), project)

      await pick()
      await text('encoding').selectOption('euc-kr')
      assert.equal(await text('title').innerText(), '한글')
      assert.equal(await text('artist').innerText(), '한글 A')
      assert.equal(await text('tracks').locator('li').innerText(), '한글')
      assert.equal(await text('section').innerText(), 'A 한글')
      assert.equal(await text('instruction').innerText(), 'B 한글')
      if (version >= 4) assert.equal(await text('lyric').innerText(), '한글')
      else assert.equal(await text('lyric').count(), 0)
      assert(await modal.evaluate(node => node.scrollWidth <= node.clientWidth))
      await modal.screenshot({ path: join(directory, label + '-music-gp-text.png') })
      await text('accept').click()
      await modal.waitFor({ state: 'detached' })
      assert.equal(imports.length, before + 1)
      assert.equal(imports.at(-1).gpEncoding, 'euc-kr')
      assert.equal(imports.at(-1).data, buffer.toString('base64'))
      assert.equal(await el('name').innerText(), '한글')
      if (label === 'desktop') {
        await el('fileMenu').locator('summary').click()
        await el('gpTextCopy').click()
        assert.equal(await text('encoding').inputValue(), 'euc-kr')
        assert.equal(await text('lyric').innerText(), '한글')
        await page.keyboard.press('Escape')
        await modal.waitFor({ state: 'detached' })
        assert.equal(imports.length, before + 1)
      }
      await el('gpEditor').click()
      await gp('paper').locator('svg').first().waitFor()
      assert.match(await gp('track').locator('option:checked').textContent(), /한글/u)
      const decoded = checkKoreanCopy(await download(page, gp, 'gp'))
      assert.deepEqual(played(importMidiSource(await download(page, gp, 'mid'))), decoded)
      await gp('close').click()
      await editor.waitFor({ state: 'detached' })
      console.info('Music binary GP text, cancelled import, reopened copy and MIDI', { width, version, decoded })
    }
  } finally { await page.setViewportSize(original) }
}
