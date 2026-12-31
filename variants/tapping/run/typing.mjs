// Taps fields of the pages in an app on an emulator of Android, and says whether somebody sees them above the keyboard.
import { execFile } from 'node:child_process'
import { appendFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { setTimeout as sleep } from 'node:timers/promises'
import { promisify } from 'node:util'

const [out, kind] = process.argv.slice(2), run = promisify(execFile), LINK = 'exp://127.0.0.1:8081?__expo_disable_fab=1&__expo_disable_auto_launch=1&__expo_disable_onboarding=1'
/** The third is how far below its middle a finger touches it. */
const STEPS = [['typing-short', 0], ['typing-short', 1], ['typing-short', 2], ['typing-long', 0], ['typing-long', -1], ['typing-bar', 0], ['typing-bar', -1], ['typing-chat', 0], ['typing-short', 0, -20], ['typing-short', 2, 30], ['typing-chat', 0, -20]]
/** How an app is opened with a page, and which one it is. */
const APPS = {
  'compose': { app: 'design.check', open: page => `am start -n design.check/design.check.app.Main --es page ${page}` },
  'react-native': { app: 'host.exp.exponent', open: () => `am start -a android.intent.action.VIEW -d '${LINK}' host.exp.exponent` },
  'react-native-app': { app: 'design.check.rn', open: () => 'am start -n design.check.rn/.MainActivity' },
  'flutter': { app: 'design.check.app', open: () => 'am start -n design.check.app/.MainActivity' },
}
const say = text => { appendFileSync(`${out}/typed.txt`, `${text}\n`); console.log(text) }, dp = px => Math.round(px / 3)
const adb = async (...args) => (await run('adb', args, { maxBuffer: 1 << 26 })).stdout
const shoot = async file => writeFileSync(file, (await run('adb', ['exec-out', 'screencap', '-p'], { encoding: 'buffer', maxBuffer: 1 << 26 })).stdout)
let now = '', ready = () => {}, top = 0
createServer(async (asked, answer) => {
  let body = ''; for await (const some of asked) body += some
  const path = asked.url.slice(1), told = JSON.parse(body || '{}')
  if (path === 'keyboard') top = told.top * told.scale
  if (path === 'insets') appendFileSync(`${out}/insets.txt`, `${kind}, ${now}: ${body}\n`)
  if (path === 'ready') { if (told.error) say(`${now}: ${told.error}`); ready(true) }
  answer.end(path === 'page' ? now : 'ok')
}).listen(9099, '127.0.0.1')
/** The fields that are on the screen, as a screen reader is told of them. */
async function fields() {
  for (let turn = 0; turn < 4; turn++) {
    const said = await adb('shell', 'rm -f /sdcard/w.xml; uiautomator dump /sdcard/w.xml > /dev/null 2>&1; cat /sdcard/w.xml').catch(() => '')
    if (said.includes('<hierarchy')) return [...said.matchAll(/<node [^>]*class="android\.widget\.EditText"[^>]*>/g)].map(([node]) => { const [, left, from, right, to] = /bounds="\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]"/.exec(node).map(Number); return { left, from, right, to, focused: node.includes('focused="true"'), text: /text="([^"]*)"/.exec(node)[1] } })
    await sleep(700)
  }
  return []
}
for (const [page, nth, off = 0] of STEPS) {
  const called = `${kind}, ${page}, field ${nth < 0 ? 'at the end' : nth + 1}${off ? `, touched ${Math.abs(off)} ${off < 0 ? 'above' : 'below'} its middle` : ''}`, file = `${out}/${page}/${kind}.${nth < 0 ? 'end' : nth + 1}${off ? '.edge' : ''}`
  try {
    let isShown = false
    for (let turn = 0; turn < 3 && !isShown; turn++) {
      now = page; top = 0
      const shown = new Promise(yes => { ready = yes })
      await adb('shell', 'am', 'force-stop', APPS[kind].app); await sleep(500); await adb('shell', APPS[kind].open(page))
      isShown = await Promise.race([shown, sleep(45_000)])
    }
    if (!isShown) { await shoot(`${file}.stuck.png`); say(`${called}: the app did not show it`); continue }
    await sleep(1500)
    if (nth < 0) { for (let n = 0; n < 4; n++) { await adb('shell', 'input', 'swipe', '585', '1700', '585', '400', '250'); await sleep(400) } await sleep(800) }
    const field = (await fields()).at(nth)
    if (!field) { await shoot(`${file}.none.png`); say(`${called}: there is none on the screen`); continue }
    await adb('shell', 'input', 'tap', `${Math.round((field.left + field.right) / 2)}`, `${Math.round((field.from + field.to) / 2 + 3 * off)}`)
    await sleep(3000); const it = (await fields()).find(one => one.focused)
    if (off && !it) { await shoot(`${file}.png`); say(`${called}: NOTHING HAPPENED`); continue }
    const seenOf = one => { const seen = Math.max(0, Math.min(one.to, top) - one.from) / (one.to - one.from); return `${dp(one.from)} to ${dp(one.to)}, ${seen >= 0.99 ? 'seen' : seen > 0 ? `${Math.round(seen * 100)}% SEEN` : 'HIDDEN'}` }
    await shoot(`${file}.tapped.png`); say(`${called}: tapped, at ${it ? seenOf(it) : 'NOWHERE'}, keyboard from ${dp(top)}`)
    await adb('shell', 'input', 'text', 'bread'); await sleep(1500)
    await shoot(`${file}.png`)
    const now2 = (await fields()).find(one => one.focused)
    if (!top) say(`${called}: NO KEYBOARD`)
    else if (!now2) say(`${called}: was at ${dp(field.from)} to ${dp(field.to)}, keyboard from ${dp(top)}: the field is NOWHERE ON THE SCREEN`)
    else { const seen = Math.max(0, Math.min(now2.to, top) - now2.from) / (now2.to - now2.from); say(`${called}: was at ${dp(field.from)} to ${dp(field.to)}, is at ${dp(now2.from)} to ${dp(now2.to)}, keyboard from ${dp(top)}: ${seen >= 0.99 ? 'seen' : seen > 0 ? `${Math.round(seen * 100)}% SEEN` : 'HIDDEN'}, with «${now2.text}» in it`) }
  } catch (error) { say(`${called}: stopped: ${error.message.slice(0, 300)}`) }
}
process.exit(0)
