// Ticks the boxes of a page in an app on an emulator of Android and opens what opens there, each with a finger where that lies, and holds what is shown then against the page in a browser.
import { execFile } from 'node:child_process'
import { appendFileSync, readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { setTimeout as sleep } from 'node:timers/promises'
import { promisify } from 'node:util'

const [out, kind] = process.argv.slice(2), run = promisify(execFile), told = JSON.parse(readFileSync(`${out}/turns.json`, 'utf8')), PAGE = 'touches', DP = 3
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
const within = node => [node, ...node.kids.flatMap(within)]
const tickIn = (all, name) => all.find(one => one.canTick && one.words.includes(name))
// One that lies behind the pill need not be told of, and then nobody has ticked it.
const shownBy = all => Object.fromEntries(Object.keys(told.ticks).map(name => { const one = tickIn(all, name); return [name, one ? `${one.isOn}` : name === '가운데 뒤' ? 'false' : 'NO BOX'] }))
const touch = (x, y) => adb('shell', 'input', 'tap', `${Math.round(x)}`, `${Math.round(y)}`), touched = one => touch((one.left + one.right) / 2, (one.top + one.bottom) / 2)
const differs = (is, page) => Object.keys(page).filter(name => is[name] !== page[name]).map(name => `${name} is ${is[name]} and not ${page[name]}`)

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
const first = differs(shownBy(await seen()), told.ticks)
say(`begins: ${first.length ? first.join('; ') : 'as on the page'}`)
let same = 0, n = 0
for (const turn of told.turns) {
  try {
    const all = await seen(), one = turn.what === 'open' ? all.filter(node => node.words.includes(turn.at)).sort((a, b) => (a.right - a.left) - (b.right - b.left))[0] : tickIn(all, turn.at)
    if (!one) { say(`${turn.what} ${turn.at}: there is NOTHING of that name`); continue }
    if (turn.what === 'middle') await touch(195 * DP, (one.top + one.bottom) / 2); else await touched(one)
    await sleep(900)
    if (turn.what === 'open') await shoot(`${kind}.open${++n}`)
    const wrong = differs(shownBy(await seen()), turn.ticks)
    if (!wrong.length) same++
    say(`${turn.what} ${turn.at}: ${wrong.length ? `OTHER: ${wrong.join('; ')}` : 'as on the page'}`)
  } catch (error) { say(`${turn.at}: stopped: ${error.message.slice(0, 300)}`) }
}
await shoot(`${kind}.ends`)
say(`${same} of ${told.turns.length} turns leave what the page has`)
process.exit(0)
