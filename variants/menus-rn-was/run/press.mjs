// Opens the menus of a page in an app on an emulator of Android, touches what is in them and beneath them, moves the page while one is open, and holds what is shown then against the page in a browser.
import { execFile } from 'node:child_process'
import { appendFileSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { setTimeout as sleep } from 'node:timers/promises'
import { promisify } from 'node:util'

const [out, kind] = process.argv.slice(2), run = promisify(execFile), told = JSON.parse(readFileSync(`${out}/turns.json`, 'utf8')), PAGE = 'menus', DP = 3
const APPS = {
  'compose': { app: 'design.check', open: `am start -n design.check/design.check.app.Main --es page ${PAGE}` },
  'react-native-app': { app: 'design.check.rn', open: 'am start -n design.check.rn/.MainActivity' },
  'flutter': { app: 'design.check.app', open: 'am start -n design.check.app/.MainActivity' },
}
mkdirSync(`${out}/${PAGE}`, { recursive: true })
const say = text => { appendFileSync(`${out}/typed.txt`, `${kind}: ${text}\n`); console.log(`${kind}: ${text}`) }
const adb = async (...args) => (await run('adb', args, { maxBuffer: 1 << 26 })).stdout
const shots = {}
const shoot = async (name, y) => { shots[name] = y ?? null; writeFileSync(`${out}/${PAGE}/${kind}.${name}.png`, (await run('adb', ['exec-out', 'screencap', '-p'], { encoding: 'buffer', maxBuffer: 1 << 26 })).stdout) }
let ready = () => {}
createServer(async (asked, answer) => {
  let body = ''; for await (const some of asked) body += some
  const path = asked.url.slice(1), its = JSON.parse(body || '{}')
  if (path === 'ready') { if (its.error) say(`the app says: ${its.error}`); ready(true) }
  answer.end(path === 'page' ? PAGE : 'ok')
}).listen(9099, '127.0.0.1')

const plain = text => text.replaceAll('&#10;', '\n').replaceAll('&quot;', '"').replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&amp;', '&')
let dumps = 0, latest = ''
/** All that a screen reader is told of what is on the screen, in px of the page. */
async function seen() {
  for (let turn = 0; turn < 5; turn++) {
    const said = await adb('shell', 'rm -f /sdcard/w.xml; uiautomator dump /sdcard/w.xml > /dev/null 2>&1; cat /sdcard/w.xml').catch(() => '')
    if (!said.includes('<hierarchy')) { await sleep(700); continue }
    const all = []
    for (const [tag] of said.matchAll(/<node [^>]*>/g)) {
      const of = name => plain(new RegExp(` ${name}="([^"]*)"`).exec(tag)?.[1] ?? ''), [left, top, right, bottom] = of('bounds').match(/-?\d+/g).map(one => Number(one) / DP)
      all.push({ words: [of('text'), of('content-desc')].flatMap(text => text.split(/,\s|\n/)).map(one => one.trim()).filter(Boolean), isOn: of('checked') === 'true', canTick: of('checkable') === 'true', canPress: of('clickable') === 'true', top, x: (left + right) / 2, y: (top + bottom) / 2, w: right - left, h: bottom - top })
    }
    if (dumps++ < 3) writeFileSync(`${out}/${PAGE}/${kind}.${dumps}.xml`, said)
    latest = said
    return all
  }
  return []
}
const of = (all, name) => all.filter(one => one.words.includes(name) && one.w > 0 && one.h > 0).sort((a, b) => a.w * a.h - b.w * b.h)[0], tickOf = (all, name) => all.find(one => one.canTick && one.words.includes(name)) ?? near(all, name)
/** A box that has no name of its own stands on the line of its words. */
const near = (all, name) => { const words = of(all, name); return words && all.filter(one => one.canTick && Math.abs(one.y - words.y) < 14).sort((a, b) => b.x - a.x)[0] }
/** Whether it is told of at all. What lies outside of what holds it can be told of without a place of its own. */
const isTold = (all, name) => all.some(one => one.words.includes(name))
const shownBy = all => ({
  open: Object.fromEntries(Object.entries(told.items).map(([name, items]) => [name, items.some(item => isTold(all, item))])),
  placeless: Object.values(told.items).flat().filter(item => isTold(all, item) && !of(all, item)),
  at: Object.fromEntries(Object.keys(told.open).flatMap(name => { const title = of(all, name); return title ? [[name, title.y]] : [] })),
  ticks: Object.fromEntries(Object.keys(told.ticks).map(name => [name, tickOf(all, name)?.isOn ?? null])),
  lies: Object.fromEntries(Object.entries(told.items).flatMap(([name, items]) => { const title = of(all, name); return title ? [[name, Object.fromEntries(items.flatMap(item => { const one = of(all, item); return one ? [[item, { x: one.x - title.x, y: one.y - title.y }]] : [] }))]] : [] })),
})
const touch = (x, y) => adb('shell', 'input', 'tap', `${Math.round(x * DP)}`, `${Math.round(y * DP)}`), pull = (by, from = 560) => adb('shell', 'input', 'swipe', `${195 * DP}`, `${from * DP}`, `${195 * DP}`, `${Math.round((from + by) * DP)}`, '1400')
/** How much lower what somebody can press in an open menu stands than the page has it. What lies outside of what holds it can be told of with the place of its top alone. */
function lower(all, page) {
  return Object.entries(page.lies).flatMap(([name, items]) => {
    const title = of(all, name)
    // One that the end of the screen cuts has no middle to measure from.
    if (!title || title.y < 75 || title.y > 790) return []
    return Object.entries(items).flatMap(([item, { y, h }]) => {
      const box = all.find(one => one.canPress && one.words.includes(item)), words = of(all, item), middle = box ? (box.h > h - 4 ? box.y : box.top + h / 2) : words?.h > 20 ? words.y : undefined
      if (middle === undefined || (box ?? words).top > 830) return []
      const by = middle - title.y - y
      return Math.abs(by) > 3 ? [`${item} stands ${by.toFixed(1)} lower`] : []
    })
  })
}
/** Only what somebody could see is told of, so a box in a closed menu, or one that left the screen, is not compared. */
function differs(is, page) {
  /** What is open there can lie below the end of the screen. */
  const isBelow = name => page.open[name] && !is.open[name] && !Object.values(page.lies[name] ?? {}).some(({ y }) => is.at[name] + y > 60 && is.at[name] + y < 800)
  const wrong = Object.keys(page.open).filter(name => is.open[name] !== page.open[name] && is.at[name] !== undefined && !isBelow(name)).map(name => `${name} is ${is.open[name] ? 'open' : 'closed'} and not ${page.open[name] ? 'open' : 'closed'}`)
  const ticks = Object.keys(page.ticks).filter(name => is.ticks[name] !== null && is.ticks[name] !== page.ticks[name]).map(name => `${name} is ${is.ticks[name] ? 'on' : 'off'}`)
  return [...wrong, ...ticks]
}
/** How far what is in the open menus lies from where the page has it, held against their titles. */
const away = (is, page) => Object.entries(page.lies).flatMap(([name, items]) => Object.entries(items).flatMap(([item, { x, y }]) => { const one = is.lies[name]?.[item]; return one ? [`${item} ${(one.x - x).toFixed(1)},${(one.y - y).toFixed(1)}`] : is.lies[name] && is.open[name] ? [`${item} is not seen`] : [] }))

const { app, open } = APPS[kind]
let isShown = false
for (let turn = 0; turn < 3 && !isShown; turn++) {
  const shown = new Promise(yes => { ready = yes })
  await adb('shell', 'am', 'force-stop', app); await sleep(2500); await adb('shell', open)
  isShown = await Promise.race([shown, sleep(45_000)])
}
await sleep(1500)
if (!isShown) say('the app did not show it')
await shoot('begins')
/** Moves the page until that can be touched: down to its end, and then up again. */
async function bring(name) {
  let by = -260, was = ''
  for (let turn = 0; turn < 24; turn++) {
    const all = await seen(), one = of(all, name), isStuck = latest === was
    if (one && one.y > 60 && one.y < (isStuck ? 800 : 560)) return { all, one }
    if (isStuck && !one) by = -by
    was = latest
    await pull(one ? Math.max(-380, Math.min(380, 300 - one.y)) : by, (one ? one.y < 90 : by > 0) ? 260 : 620)
    await sleep(700)
  }
  return { all: await seen(), one: undefined }
}
const first = differs(shownBy(await seen()), told)
say(`begins: ${first.length ? first.join('; ') : 'as on the page'}`)
let same = 0, before
const taken = new Set()
for (const turn of told.turns) {
  try {
    const menu = Object.keys(turn.lies).find(name => turn.lies[name][turn.at])
    // What something lies over can be gone for a screen reader, and stands where it stood before that.
    let { all, one } = turn.what === 'over' ? { all: [], one: before?.[turn.at] } : await bring((turn.what === 'tick' && menu) || turn.at)
    if (turn.what === 'tick' || turn.what === 'over') {
      const box = turn.what === 'over' ? one : tickOf(all, turn.at), title = menu && of(all, menu)
      // One that is told of without a place stands where the page has it.
      const aim = box && turn.what === 'tick' && !(box.w > 0 && box.h > 0) && title ? { x: title.x + turn.lies[menu][turn.at].x, y: title.y + turn.lies[menu][turn.at].y } : box
      if (!aim) { say(`${turn.at}: there is NO BOX`); continue }
      await touch(aim.x, aim.y)
    } else if (!one) { say(`${turn.at}: there is NO TITLE`); continue }
    else if (turn.what === 'press') { before = Object.fromEntries([...Object.keys(told.ticks).map(name => [name, tickOf(all, name)]), ...Object.keys(told.open).map(name => [name, of(all, name)])].filter(([, one]) => one)); await touch(one.x, one.y) }
    else await pull(-120, 640)
    await sleep(900)
    all = await seen()
    const is = shownBy(all), wrong = [...differs(is, turn), ...lower(all, turn)], far = away(is, turn)
    if (!wrong.length) same++
    if (turn.what === 'press' && turn.open[turn.at] && !taken.has(turn.at)) { taken.add(turn.at); const n = told.shown.indexOf(turn.at) + 1; await shoot(`open${n}`, of(all, turn.at)?.y); writeFileSync(`${out}/${PAGE}/${kind}.open${n}.xml`, latest) }
    if (turn.what === 'scroll') await shoot('moved', of(all, turn.at)?.y)
    say(`${turn.what} ${turn.at}: ${wrong.length ? `OTHER: ${wrong.join('; ')}` : 'as on the page'}${far.length ? ` [${far.join(' | ')}]` : ''}${is.placeless.length ? ` {told of without a place: ${is.placeless.join(', ')}}` : ''}`)
  } catch (error) { say(`${turn.at}: stopped: ${error.message.slice(0, 300)}`) }
}
await shoot('ends')
writeFileSync(`${out}/${PAGE}/${kind}.shots.json`, JSON.stringify(shots))
say(`${same} of ${told.turns.length} turns leave what the page has`)
process.exit(0)
