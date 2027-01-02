// Touches the links of a page and what stands just beside them, in an app on an emulator of Android, and holds which of them heard it against the page in a browser.
import { execFile } from 'node:child_process'
import { appendFileSync, readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { setTimeout as sleep } from 'node:timers/promises'
import { promisify } from 'node:util'

const [out, kind] = process.argv.slice(2), run = promisify(execFile), told = JSON.parse(readFileSync(`${out}/turns.json`, 'utf8')), PAGE = 'links', DP = 3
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
/** What a screen reader is told of, for where the title stands. */
async function titleTop() {
  for (let turn = 0; turn < 6; turn++) {
    const said = await adb('shell', 'rm -f /sdcard/w.xml; uiautomator dump /sdcard/w.xml > /dev/null 2>&1; cat /sdcard/w.xml').catch(() => '')
    writeFileSync(`${out}/${PAGE}/${kind}.xml`, said)
    const tag = [...said.matchAll(/<node [^>]*>/g)].map(([one]) => one).find(one => one.includes(`"${told.title}"`))
    if (tag) return Number(/bounds="\[-?\d+,(-?\d+)\]/.exec(tag)[1])
    await sleep(900)
  }
}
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
const top = await titleTop()
if (top === undefined) { say('there is NO TITLE'); process.exit(1) }
say(`the title stands at ${top / DP}, and on the page at ${told.above}`)
const heard = async () => [...(await adb('logcat', '-d', '-b', 'main', '-v', 'raw')).matchAll(/HEARD «([^»]*)»/g)].map(([, words]) => words)
let same = 0
// A first one beside everything.
await adb('shell', 'input', 'tap', '12', `${Math.round(top + 30 * DP)}`); await sleep(800)
for (const turn of told.turns) {
  await adb('logcat', '-b', 'main', '-c'); await adb('shell', 'input', 'tap', `${Math.round(turn.x * DP)}`, `${Math.round(top + (turn.y - told.above) * DP)}`); await sleep(700)
  // In React Native a text that is one link is that link as far as it goes, so that a screen reader can press it. Compose lets somebody press what is less than 48 dp wide as if it were so wide.
  const hears = turn.words || (kind === 'react-native-app' ? turn.line : kind === 'compose' ? turn.small : ''), all = await heard(), isSame = hears === '' ? !all.length : all.length === 1 && (hears.includes(all[0]) || all[0] === turn.to) && all[0] !== ''
  if (isSame) same++
  say(`${turn.what}: ${isSame ? 'as on the page' : 'OTHER'}${isSame && !all.length ? ' (nothing)' : ` (heard ${all.map(one => `«${one}»`).join(' ') || 'nothing'}, and the page ${turn.words ? `«${turn.words}»` : 'nothing'})`}`)
}
await shoot(`${kind}.ends`)
say(`${same} of ${told.turns.length} touches do what they do on the page`)
process.exit(0)
