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
/** What comes of it, or false when that takes too long. */
const within = (ms, work) => Promise.race([work, new Promise(end => { setTimeout(end, ms, false) })])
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
      // The picture is packed, which leaves a little of each side on the other.
      const at = (x, y) => [...to.getImageData(Math.round(x), Math.round(y), 1, 1).data].slice(0, 3), isGround = c => c.every(v => Math.abs(v - 200) < 12)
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

  // A mouse on a desk, and a finger on a telephone: a frame that makes touches of the mouse answers no press of it.
  const first = drawn.pages[0].name, size = frames[0], opened = await visit(eyes, join(out, name, `${first}.html`), size)
  const here = () => opened.run(() => ({ file: location.pathname.split('/').at(-1), title: document.title, open: [...document.querySelectorAll('[aria-current]')].map(e => e.textContent.trim()) }))
  const finger = await opened.run(() => matchMedia('(pointer: coarse)').matches)
  const press = async ({ x, y }) => {
    if (finger) for (const [type, touchPoints] of [['touchStart', [{ x, y }]], ['touchEnd', []]]) await opened.call('Input.dispatchTouchEvent', { type, touchPoints })
    else for (const [type, buttons] of [['mousePressed', 1], ['mouseReleased', 0]]) await opened.call('Input.dispatchMouseEvent', { type, x, y, button: 'left', buttons, clickCount: 1 })
    return true
  }
  const titled = () => opened.run(() => { const all = [...document.querySelectorAll('title')].filter(e => e.namespaceURI.endsWith('xhtml')); return all.length === 1 && all[0].parentElement === document.head })
  console.log(`opens ${JSON.stringify(await here())}, and is pressed with ${finger ? 'a finger' : 'a mouse'}`)
  for (let step = 0; step < 6; step++) {
    if (!await titled()) console.log('OTHERWISE: what the page is called stands somewhere else than in its head')
    // Where there is a form, that is how one goes on.
    const spot = await opened.run(i => {
      const seen = e => e.getBoundingClientRect().width > 0, form = [...document.querySelectorAll('form[action$=".html"]')].find(seen)
      const links = [...document.querySelectorAll('main a[href$=".html"]:not([aria-current]), nav a[href$=".html"]:not([aria-current])')].filter(seen), on = form ? form.querySelector('button') : links[i % Math.max(1, links.length)]
      if (!on) return undefined
      for (const field of form?.elements ?? []) if (field.required) { if (field.type === 'radio') field.checked = true; else field.value = { email: 'book@example.com', code: '123456' }[field.name] ?? '하나' }
      on.scrollIntoView({ block: 'center', behavior: 'instant' })
      const { left, top, width, height } = on.getBoundingClientRect()
      return { x: left + width / 2, y: top + height / 2, to: form ? form.getAttribute('action') : on.getAttribute('href'), by: form ? 'a form' : 'a link' }
    }, step)
    if (!spot) { console.log('nothing leads on from here'); break }
    // A file sends nothing, as the release says, so a form in it stays where it is. Nothing is loaded then, and nobody waits long for it.
    const stays = spot.by === 'a form', before = await here()
    const loaded = opened.once('Page.loadEventFired').then(() => true), answered = await within(5000, press(spot)), came = answered && await within(stays ? 1000 : 5000, loaded), now = await within(5000, here())
    const isRight = answered && now && (stays ? !came && now.file === before.file : came && now.file === spot.to)
    console.log(`${isRight ? '' : 'OTHERWISE: '}${spot.by} to ${spot.to} was pressed${answered ? '' : ', and the press was not answered'}: ${JSON.stringify(now)}`)
    if (!now || stays) break
    const { data } = await opened.call('Page.captureScreenshot', { format: 'png' })
    await writeFile(join(out, `${name}-step-${step}.png`), Buffer.from(data, 'base64'))
  }
  // A form sends nothing from a file.
  const pressed = await opened.run(() => { const b = [...document.querySelectorAll('form button')].at(-1); if (!b) return undefined; const at = location.href; b.closest('form').noValidate = true; b.click(); return at })
  if (pressed) { await new Promise(end => { setTimeout(end, 500) }); console.log(`a form was sent from ${pressed.split('/').at(-1)}, and here is ${JSON.stringify(await here())}`) }
  await opened.close()
}
await eyes.close(); await one.close()
