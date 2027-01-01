// Chooses from the lists of a page in an app on an emulator of Android, ticks its boxes and writes in its field, each with a finger where that lies, and holds what is shown then against the page in a browser.
import { execFile } from 'node:child_process'
import { appendFileSync, readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { setTimeout as sleep } from 'node:timers/promises'
import { promisify } from 'node:util'

const [out, kind] = process.argv.slice(2), run = promisify(execFile), told = JSON.parse(readFileSync(`${out}/turns.json`, 'utf8')), PAGE = 'lists', DP = 3
/** How an app is opened with a page, and which one it is. */
const APPS = {
  'compose': { app: 'design.check', open: `am start -n design.check/design.check.app.Main --es page ${PAGE}` },
  'react-native-app': { app: 'design.check.rn', open: 'am start -n design.check.rn/.MainActivity' },
  'flutter': { app: 'design.check.app', open: 'am start -n design.check.app/.MainActivity' },
}
const say = text => { appendFileSync(`${out}/typed.txt`, `${kind}: ${text}\n`); console.log(`${kind}: ${text}`) }
const adb = async (...args) => (await run('adb', args, { maxBuffer: 1 << 26 })).stdout
const shoot = async name => writeFileSync(`${out}/${PAGE}/${name}.png`, (await run('adb', ['exec-out', 'screencap', '-p'], { encoding: 'buffer', maxBuffer: 1 << 26 })).stdout)
let ready = () => {}
createServer(async (asked, answer) => {
  let body = ''; for await (const some of asked) body += some
  const path = asked.url.slice(1), its = JSON.parse(body || '{}')
  if (path === 'ready') { if (its.error) say(`the app says: ${its.error}`); ready(true) }
  answer.end(path === 'page' ? PAGE : 'ok')
}).listen(9099, '127.0.0.1')

const plain = text => text.replaceAll('&#10;', '\n').replaceAll('&quot;', '"').replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&amp;', '&')
/** All that a screen reader is told of what is on the screen, each with what it holds. */
async function seen() {
  for (let turn = 0; turn < 5; turn++) {
    const said = await adb('shell', 'rm -f /sdcard/w.xml; uiautomator dump /sdcard/w.xml > /dev/null 2>&1; cat /sdcard/w.xml').catch(() => '')
    if (!said.includes('<hierarchy')) { await sleep(700); continue }
    const all = [], open = []
    for (const [tag] of said.matchAll(/<node [^>]*>|<\/node>/g)) {
      if (tag === '</node>') { open.pop(); continue }
      const of = name => plain(new RegExp(` ${name}="([^"]*)"`).exec(tag)?.[1] ?? ''), [left, top, right, bottom] = of('bounds').match(/-?\d+/g).map(Number)
      const node = { words: [of('text'), of('content-desc'), of('hint')].flatMap(text => text.split(/,\s|\n/)).map(one => one.trim()).filter(Boolean), kind: of('class').split('.').at(-1), isOn: of('checked') === 'true', canTick: of('checkable') === 'true', isFocused: of('focused') === 'true', text: of('text'), left, top, right, bottom, kids: [] }
      open.at(-1)?.kids.push(node); all.push(node)
      if (!tag.endsWith('/>')) open.push(node)
    }
    writeFileSync(`${out}/${PAGE}/${kind}.xml`, said)
    return all
  }
  return []
}
const within = node => [node, ...node.kids.flatMap(within)], wordsIn = node => within(node).flatMap(one => one.words), size = ({ left, top, right, bottom }) => (right - left) * (bottom - top)
/** The least that is called so and shows one of what the list offers. */
const listIn = (all, name) => all.filter(one => wordsIn(one).includes(name) && wordsIn(one).some(word => told.offers[name].includes(word))).sort((a, b) => size(a) - size(b))[0]
const tickIn = (all, name) => all.find(one => one.canTick && one.words.includes(name))
const shownBy = all => ({
  lists: Object.fromEntries(Object.keys(told.lists).map(name => { const list = listIn(all, name); return [name, list ? wordsIn(list).find(word => told.offers[name].includes(word)) : 'NO LIST'] })),
  ticks: Object.fromEntries(Object.keys(told.ticks).map(name => [name, tickIn(all, name)?.isOn ?? 'NO BOX'])),
  writes: all.some(one => one.kind === 'EditText' && one.isFocused && one.words.includes('찾기')) ? '찾기' : '',
})
const touch = (x, y) => adb('shell', 'input', 'tap', `${Math.round(x)}`, `${Math.round(y)}`), touched = one => touch((one.left + one.right) / 2, (one.top + one.bottom) / 2)
/** One further down the page is not told of until it is on the screen. */
const isFar = name => name.endsWith('번 자리')
const swiped = async (from, to) => { for (let turn = 0; turn < 3; turn++) await adb('shell', 'input', 'swipe', '585', `${from}`, '585', `${to}`, '400'); await sleep(1200) }
const differs = (is, page) => [...['lists', 'ticks'].flatMap(what => Object.keys(page[what]).filter(name => is[what][name] !== page[what][name] && !(isFar(name) && is[what][name] === 'NO BOX')).map(name => `${name} has «${is[what][name]}» and not «${page[what][name]}»`)), ...(is.writes === page.writes ? [] : [`somebody writes in «${is.writes}» and not «${page.writes}»`])]

const { app, open } = APPS[kind]
let isShown = false
for (let turn = 0; turn < 3 && !isShown; turn++) {
  const shown = new Promise(yes => { ready = yes })
  await adb('shell', 'am', 'force-stop', app); await sleep(2500); await adb('shell', open)
  isShown = await Promise.race([shown, sleep(45_000)])
}
await sleep(1500)
if (!isShown) say('the app did not show it')
await shoot(`${kind}.begins`)
const first = differs(shownBy(await seen()), told)
say(`begins: ${first.length ? first.join('; ') : 'as on the page'}`)
let same = 0
const opened = new Set()
for (const turn of told.turns) {
  try {
    const all = await seen(); let note = '', heard = []
    if (turn.what === 'choose') {
      const list = listIn(all, turn.at)
      if (!list) { say(`${turn.at}: there is NO LIST`); continue }
      await touched(list); await sleep(900)
      const now = await seen(), offers = now.filter(one => one.words.includes(turn.offer) && (one.top !== list.top || one.left !== list.left)).sort((a, b) => size(b) - size(a))
      if (!opened.has(turn.at)) { opened.add(turn.at); await shoot(`${kind}.open${opened.size}`) }
      note = offers.length ? 'it opened' : 'nothing opened'
      if (offers.length) { await touched(offers[0]); await sleep(900) }
    } else if (turn.what === 'touch') {
      const tick = tickIn(all, turn.at)
      if (!tick) { say(`${turn.at}: there is NO BOX`); continue }
      await touched(tick); await sleep(500)
    } else if (turn.what === 'bar') {
      const button = all.find(one => one.words.includes(turn.at))
      if (!button) { say(`${turn.at}: there is NO BAR`); continue }
      await touch(195 * DP, (button.top + button.bottom) / 2); await sleep(500); await shoot(`${kind}.bar`)
      await swiped(1900, 500)
      const end = await seen(); await shoot(`${kind}.behind`)
      heard = Object.keys(told.ticks).filter(isFar).map(name => [name, tickIn(end, name)?.isOn]).filter(([, isOn]) => isOn !== false).map(([name, isOn]) => `behind the bar ${name} is ${isOn ? 'ON' : 'NOT TOLD OF'}`)
      await swiped(600, 2000)
    } else {
      const title = all.find(one => one.words.includes(told.title))
      if (!title) { say('there is NO TITLE'); continue }
      await touch(told.sign.x * DP, title.top + (told.sign.y - told.above) * DP); await sleep(1500)
    }
    const wrong = [...heard, ...differs(shownBy(await seen()), turn)]
    if (!wrong.length) same++
    say(`${turn.what} ${turn.at}${turn.offer ? ` → ${turn.offer}` : ''}: ${wrong.length ? `OTHER: ${wrong.join('; ')}` : 'as on the page'}${note ? ` (${note})` : ''}`)
  } catch (error) { say(`${turn.at}: stopped: ${error.message.slice(0, 300)}`) }
}
await shoot(`${kind}.ends`)
// A phone that is turned on its side and back shows what it showed, from the top of the page on. What had the keyboard is somebody else's business.
const turned = async on => { await adb('shell', 'settings', 'put', 'system', 'accelerometer_rotation', '0'); await adb('shell', 'settings', 'put', 'system', 'user_rotation', `${on}`); await sleep(5000) }
const last = told.turns.at(-1)
await turned(1); await shoot(`${kind}.turned`); await turned(0); await swiped(600, 1500)
const again = differs({ ...shownBy(await seen()), writes: last.writes }, last)
await shoot(`${kind}.again`)
say(`turned and back: ${again.length ? `OTHER: ${again.join('; ')}` : 'as on the page'}`)
say(`${same} of ${told.turns.length} turns leave what the page has`)
process.exit(0)
