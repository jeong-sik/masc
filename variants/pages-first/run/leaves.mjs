// node run/leaves.mjs OUT: draws the shop, checks that each page lies on the picture of all where it is said to, gives the shop out,
// unpacks it, and goes from page to page on the disk by real presses. A picture of each step is kept.
import { execFile } from 'node:child_process'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { promisify } from 'node:util'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { visit } from '../test/visit.ts'
import { engine, read } from './engine.mjs'

const out = join(process.argv[2], 'leaves'), run = promisify(execFile), PARTS = [{ name: 'shop-nav', html: '<nav class="again"><a href="home.html">첫 화면</a> <a href="menu.html">빵</a></nav>' }]
await mkdir(out, { recursive: true })
const one = await engine(), eyes = await startBrowser(await findBrowser(undefined))
for (const [name, frames, parts] of [['shop', ['390', '1440', '390 dark'], PARTS], ['orders', ['1440'], []], ['sign-up', ['390'], []]]) {
  console.log(`\n== ${name}`)
  let html = await read(`${name}.html`)
  // One link that a part draws, beside those that stand in the sheet.
  if (parts.length) html = html.replace('</header>', '<shop-nav></shop-nav></header>')
  const draft = await one.draftOf({ html, foundation: await read(`${name}.txt`), parts }), drawn = await one.told({ ask: 'draw', draft, frames, brief: '' })
  for (const { frame, picture, facts, width, height, outline } of drawn.frames) {
    await writeFile(join(out, `${name}.${frame.replaceAll(' ', '-')}.webp`), await one.drawn.get(picture))
    const { lying } = JSON.parse(String(await one.drawn.get(facts)))
    if (!lying) continue
    console.log(String(await one.drawn.get(outline)))
    // The picture says itself where a page begins: beside it is the ground, and in it is not.
    const page = await eyes.open(), url = `data:image/webp;base64,${(await one.drawn.get(picture)).toString('base64')}`
    const odd = await page.run(async (src, all, w, h) => {
      const image = new Image(); image.src = src; await image.decode()
      const canvas = Object.assign(document.createElement('canvas'), { width: w, height: h }), to = canvas.getContext('2d'); to.drawImage(image, 0, 0)
      const at = (x, y) => [...to.getImageData(Math.round(x), Math.round(y), 1, 1).data].slice(0, 3), isGround = c => c.every(v => Math.abs(v - 200) < 6)
      return all.flatMap((b, i) => {
        const ys = [0.1, 0.35, 0.6, 0.9].map(p => b.y + b.height * p), xs = [0.1, 0.5, 0.9].map(p => b.x + b.width * p), wrong = []
        if (!ys.every(y => isGround(at(b.x - 3, y)) && isGround(at(b.x + b.width + 2, y)))) wrong.push('no ground beside it')
        if (ys.some(y => isGround(at(b.x + 2, y)) || isGround(at(b.x + b.width - 3, y)))) wrong.push('ground inside it, at a side')
        if (!xs.every(x => isGround(at(x, b.y + b.height + 3)))) wrong.push('no ground below it')
        if (xs.some(x => isGround(at(x, b.y + 2)) || isGround(at(x, b.y + b.height - 3)))) wrong.push('ground inside it, above or below')
        return wrong.length ? [`${i}: ${wrong.join('; ')}`] : []
      })
    }, url, lying, width, height)
    await page.close()
    console.log(odd.length ? `OTHERWISE: ${frame}: ${odd.join(' | ')}` : `${frame}: every page lies where it is said to`)
  }
  for (const line of [...drawn.lacking, ...drawn.notes]) console.log(`  ${line}`)
  const { tar, files, lost } = await one.told({ ask: 'carry', draft, pages: drawn.pages, pictures: drawn.frames.map(({ frame, picture }) => ({ frame, picture })), name, version: '1.0.0', story: [] })
  await writeFile(join(out, `${name}.tar`), await one.drawn.get(tar))
  await run('tar', ['-xf', join(out, `${name}.tar`), '-C', out])
  console.log(files.map(f => `${f.name} ${f.bytes}`).join('\n'))
  for (const l of lost) console.log(`  ${l.outcome} in ${l.in}: ${l.what}. ${l.say}`)
  console.log((await run(process.execPath, ['verify.mjs'], { cwd: join(out, name) })).stdout.trim())

  // A mouse on a desk, and a finger on a telephone.
  const first = drawn.pages[0].name, size = frames[0], opened = await visit(eyes, join(out, name, `${first}.html`), size)
  const here = () => opened.run(() => ({ file: location.pathname.split('/').at(-1), title: document.title, open: [...document.querySelectorAll('[aria-current]')].map(e => e.textContent.trim()) }))
  console.log(`opens ${JSON.stringify(await here())}`)
  for (let step = 0; step < 6; step++) {
    const spot = await opened.run(i => {
      const all = [...document.querySelectorAll('main a[href$=".html"]:not([aria-current]), nav a[href$=".html"]:not([aria-current])')].filter(a => a.getBoundingClientRect().width), a = all[i % Math.max(1, all.length)]
      if (!a) return undefined
      a.scrollIntoView({ block: 'center' })
      const { left, top, width, height } = a.getBoundingClientRect()
      return { x: left + width / 2, y: top + height / 2, to: a.getAttribute('href') }
    }, step)
    if (!spot) { console.log('no link leads on from here'); break }
    const loaded = opened.once('Page.loadEventFired')
    for (const [type, buttons] of [['mousePressed', 1], ['mouseReleased', 0]]) await opened.call('Input.dispatchMouseEvent', { type, x: spot.x, y: spot.y, button: 'left', buttons, clickCount: 1 })
    const came = await Promise.race([loaded.then(() => true), new Promise(end => { setTimeout(end, 5000, false) })])
    const now = await here(), { data } = await opened.call('Page.captureScreenshot', { format: 'png' })
    await writeFile(join(out, `${name}-step-${step}.png`), Buffer.from(data, 'base64'))
    console.log(`${came && now.file === spot.to ? '' : 'OTHERWISE: '}${spot.to} was pressed: ${JSON.stringify(now)}`)
  }
  // A form sends nothing from a file.
  const pressed = await opened.run(() => { const b = [...document.querySelectorAll('form button')].at(-1); if (!b) return undefined; const at = location.href; b.closest('form').noValidate = true; b.click(); return at })
  if (pressed) { await new Promise(end => { setTimeout(end, 500) }); console.log(`a form was sent from ${pressed.split('/').at(-1)}, and here is ${JSON.stringify(await here())}`) }
  await opened.close()
}
await eyes.close(); await one.close()
