import assert from 'node:assert/strict'
import { mkdtemp, mkdir, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { basename, join } from 'node:path'
import { expect } from 'playwright/test'
import * as engine from '@coderline/alphatab'
import { unzipSync } from 'fflate'
import { gpBinaryFixture } from '../../tools/alphatex/test/gp-binary-fixture.mjs'
import { checkKoreanCopy } from './theme-music-gp-text.mjs'

async function download(page, button) {
  const [file] = await Promise.all([page.waitForEvent('download'), button.click()])
  assert.equal(await file.failure(), null)
  const bytes = await readFile(await file.path())
  const files = unzipSync(new Uint8Array(bytes))
  const report = JSON.parse(new TextDecoder().decode(files['conversion-report.json']))
  return { report, files }
}

// Exercise the actual Music bridge and ZIP reader. All inputs are local
// fixtures. The open Studio project and its revision must stay unchanged.
export async function checkBatch(page, app, directory, { id, source }) {
  const el = name => app.locator('[data-el="' + name + '"]')
  const ui = name => app.locator('[data-batch="' + name + '"]')
  // The import dialog can close before the refreshed project list arrives.
  const library = el('library')
  await expect(library).toHaveValue(id)
  const original = Buffer.from(source.data, 'base64')
  const one = '\\title "Batch" \\track "Guitar" \\instrument 25 :1 0.1'
  const folder = await mkdtemp(join(tmpdir(), 'studio-scores-'))
  const nested = join(folder, 'parts')
  const viewport = page.viewportSize()
  try {
    await mkdir(nested)
    await writeFile(join(folder, 'Original.gp'), original)
    await writeFile(join(nested, 'Local.atex'), one)
    await writeFile(join(nested, 'Korean.gp4'), gpBinaryFixture(4))
    await writeFile(join(nested, 'missing.gp3'), Buffer.from([0]))
    await writeFile(join(nested, 'ignore.txt'), 'not a score')
    await el('libraryMenu').locator('summary').click()
    await el('batch').click()
    await ui('folder').evaluate(node=>{
      const start=performance.now()
      window.__upload={start,events:[]}
      for(const kind of ['input','change'])node.addEventListener(kind,event=>{
        window.__upload.events.push({kind:event.type,dt:performance.now()-start,files:node.files.length,trusted:event.isTrusted})
      },true)
    })
    try {
      await ui('folder').setInputFiles(folder)
    }finally{
      console.info('FOLDER_STATE '+JSON.stringify(await ui('folder').evaluate(node=>({
        ...window.__upload,elapsed:performance.now()-window.__upload.start,
        connected:node.isConnected,files:node.files.length,
        selected:document.querySelector('[data-batch=selected]').textContent,
        skipped:document.querySelector('[data-batch=unsupported]').textContent,
      }))))
    }
    await ui('selected').filter({ hasText: '4' }).waitFor()
    assert.equal(await ui('unsupported').textContent(), '1')
    await ui('recursive').uncheck()
    assert.equal(await ui('selected').textContent(), '1')
    assert(await ui('gpEncoding').isHidden())
    await ui('recursive').check()
    await ui('gpEncoding').selectOption('euc-kr')
    await ui('run').click()
    await ui('download').waitFor()
    assert.equal(await ui('succeeded').textContent(), '3')
    assert.equal(await ui('failed').textContent(), '1')
    const { report, files } = await download(page, ui('download'))
    const root = basename(folder)
    assert.equal(report.target, 'gp')
    assert.equal(report.results.length, 4)
    assert.deepEqual(report.results.filter(row => row.error).map(row => row.path), [root + '/parts/missing.gp3'])
    assert(original.equals(files[root + '/Original.gp']))
    checkKoreanCopy(files[root + '/parts/Korean.gp'])
    const reopened = engine.importer.ScoreLoader.loadScoreFromBytes(files[root + '/parts/Local.gp'], new engine.Settings())
    assert.equal(reopened.title, 'Batch')
    assert.equal(reopened.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0].fret, 0)
    assert(original.equals(await readFile(join(folder, 'Original.gp'))))
    assert.equal(await readFile(join(nested, 'Local.atex'), 'utf8'), one)
    const panel = app.locator('.ms-batch-dialog')
    await panel.screenshot({ path: join(directory, 'desktop-music-batch.png') })
    await page.setViewportSize({ width: 390, height: 844 })
    await ui('files').setInputFiles(['First', 'Second'].map(title => ({
      name: 'same.atex', mimeType: 'text/plain', buffer: Buffer.from(one.replace('Batch', title)),
    })))
    assert(await ui('download').isHidden())
    await ui('target').selectOption('mxl')
    await ui('run').click()
    const mxl = await download(page, ui('download'))
    assert.deepEqual(mxl.report.results.map(row => row.outputs[0]), ['same.mxl', 'same (2).mxl'])
    const titles = mxl.report.results.map(row =>
      engine.importer.ScoreLoader.loadScoreFromBytes(mxl.files[row.outputs[0]], new engine.Settings()).title)
    assert.deepEqual(titles, ['First', 'Second'])
    assert(await panel.evaluate(node => node.scrollWidth <= node.clientWidth))
    await panel.screenshot({ path: join(directory, 'phone-music-batch.png') })
    await ui('close').click()
    assert.equal(await library.inputValue(), id)
    assert(await el('save').isDisabled())
    console.info('Music batch reopens GP and MXL, keeps attachments and isolates failures', { titles, rows: report.results.length })
  } finally {
    await page.setViewportSize(viewport)
    await rm(folder, { recursive: true, force: true })
  }
}
