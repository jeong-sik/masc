import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer } from '@coderline/alphatab'

function controls(page, download) {
  const editor = page.locator('.gp-test-host .ms-gp-editor[open]')
  const pick = key => editor.locator('[data-gp=' + key + ']')
  const action = key => editor.locator('[data-gp-action=' + key + 'Voice]')
  const field = key => editor.locator('[data-gp-field=' + key + 'Voice]')
  const bytes = async () => {
    await pick('format').selectOption('gp')
    return download(page, pick('download'), 'gp')
  }
  return { editor, pick, action, field, bytes }
}

function attacks(bytes) {
  const score = importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(bytes))
  return score.tracks[0].staves[0].bars.map(bar =>
    bar.voices[0].beats.flatMap(beat => beat.notes.map(note => [beat.playbackStart, note.realValue])))
}

// Own a second page in this isolated gallery context. The browser under
// test never reads or replaces the operator's clipboard. The sender must
// still let a player copy the selected text if write permission is denied.
export async function checkVoiceWindows(page, { url, prefix, serveScore, gpModules, openGp, download, directory, size }) {
  const receiver = await page.context().newPage()
  const sender = controls(page, download), target = controls(receiver, download)
  let app, restore, modules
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
    modules = await receiver.evaluateHandle(gpModules, url)
    app = await modules.evaluateHandle(openGp)
    await receiver.locator(".gp-test-host [data-el=score] svg").first().waitFor()
    await receiver.locator('.gp-test-host [data-el=gpEditor]').click()
    await target.editor.locator('[data-gp=paper] svg').first().waitFor()
    const shown = await app.evaluate(({ host, blackHead }) => {
      const heads = [...host.querySelectorAll('[data-gp=paper] g.at > text')].filter(el => el.textContent === blackHead)
      const [head] = heads
      const font = [...document.fonts].some(face => face.family.includes('MASC Bravura') && face.status === 'loaded')
      return { width: document.documentElement.clientWidth, heads: heads.length, font,
        drawn: !!head && getComputedStyle(head).fontFamily.includes('MASC Bravura') && head.getBBox().width > 0 }
    })
    assert.deepEqual(shown, { width: viewport.width, heads: 3, font: true, drawn: true })
    const original = await target.bytes(), from = await sender.bytes()
    assert.deepEqual(attacks(original), [[[0, 64], [960, 64]], [[0, 64]]])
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
    assert.deepEqual(await sender.bytes(), from)
    console.info(size, 'GP two-window voice copy, changed selection, reopened attacks, original bytes and undo passed', shown)
  } finally {
    if (restore) {
      await restore.evaluate(fn => fn())
      await restore.dispose()
    }
    try {
      if (app) {
        await app.evaluate(({ close, host }) => { close(); host.remove() })
        await app.dispose()
      }
      await modules?.dispose()
    } finally { await receiver.close() }
    await page.bringToFront()
    await sender.editor.locator('[data-panel=effects]').click()
  }
}
