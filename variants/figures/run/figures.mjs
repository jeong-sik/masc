// What the engine reads of a line of figures with a bar over one word, with each of two fonts and two kinds of figures,
// and how wide a canvas and the page set the same words.
import { writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
const from = path => import(pathToFileURL(join(import.meta.dirname, '..', 'src', path)).href), out = process.argv[2]
const { compose } = await from('compose.ts'), { startBrowser } = await from('eyes/browser.ts'), { draw } = await from('eyes/look.ts'), { findBrowser } = await from('find-browser.ts')
const WORDS = '11:17 21:11 1,111 loaves of bread', browser = await startBrowser(await findBrowser(undefined))
try {
  for (const family of ['system-ui', 'sans-serif', '-apple-system', 'Helvetica']) for (const figures of ['tabular-nums', 'normal']) {
    const name = `${family}.${figures}`, line = `position:relative;white-space:nowrap;margin:0;font-family:${family};font-variant-numeric:${figures}`
    const html = `<body style="margin:20px;background:#fffaf0;color:#26150d;font:16px/1.5 sans-serif"><p style="${line}">${WORDS}<i style="position:absolute;left:9em;top:0;bottom:0;width:2em;background:#26150d"></i></p></body>`
    const drawing = await draw(browser, compose({ html, lang: 'en', css: '', parts: [], assets: new Map() }).drawn)
    const seen = await drawing.see({ width: 390, height: 100, fixed: false, dark: false }), { points, blanks, mixed, ...read } = seen.lines[0]
    console.log(name, JSON.stringify(read), `${points.length} points, ${mixed.length} mixed, ${blanks.length} blanks`)
    console.log('  told:', JSON.stringify(seen.measured.filter(m => m.say && m.check.startsWith('covered')).map(m => [m.check, m.value, m.say])), 'not looked at:', JSON.stringify(seen.unread))
    await writeFile(join(out, `${name}.json`), JSON.stringify({ facts: seen.facts, lines: seen.lines }))
    await writeFile(join(out, `${name}.webp`), await drawing.picture({ x: 0, y: 0, width: 390, height: 100 }, 2))
    await drawing.close()
  }
  const page = await browser.open()
  console.log(JSON.stringify(await page.run(words => {
    const found = []
    for (const family of ['system-ui', 'sans-serif', '-apple-system', 'Helvetica']) for (const figures of ['tabular-nums', 'normal']) {
      const p = document.body.appendChild(document.createElement('span')), canvas = document.head.appendChild(document.createElement('canvas'))
      p.textContent = words; p.style.cssText = `position:absolute;white-space:nowrap;font:16px ${family};font-variant-numeric:${figures}`
      canvas.style.cssText = `display:none;font-variant-numeric:${figures}`
      const sheet = canvas.getContext('2d', { willReadFrequently: true })
      const s = getComputedStyle(p)
      sheet.font = `${s.fontStyle} ${s.fontVariantCaps} ${s.fontWeight} ${s.fontSize} ${s.fontFamily}`
      const parts = words.split(' ').map(word => { p.textContent = word; return [word, Math.round(p.getBoundingClientRect().width * 100) / 100, Math.round(sheet.measureText(word).width * 100) / 100] })
      found.push({ family, figures, asked: sheet.font, parts })
    }
    return found
  }, WORDS), null, 1))
  await page.close()
} finally { await browser.close() }
