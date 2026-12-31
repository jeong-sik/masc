// Has the phone show one page after the other, and keeps its pictures and where every view came to lie.
import { execFile } from 'node:child_process'
import { appendFileSync, mkdirSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { setTimeout as sleep } from 'node:timers/promises'
import { promisify } from 'node:util'

const [out, ...pages] = process.argv.slice(2), run = promisify(execFile), LINK = 'exp://127.0.0.1:8081?__expo_disable_fab=1&__expo_disable_auto_launch=1&__expo_disable_onboarding=1'
const say = text => { const line = `${new Date().toISOString().slice(11, 19)} ${text}`; appendFileSync(`${out}/control.txt`, `${line}\n`); console.log(line) }
const phone = process.platform === 'darwin' ? {
  stop: () => run('xcrun', ['simctl', 'terminate', 'booted', 'host.exp.Exponent']).catch(() => {}),
  open: () => run('xcrun', ['simctl', 'openurl', 'booted', LINK]),
  shoot: file => run('xcrun', ['simctl', 'io', 'booted', 'screenshot', '--type=png', file]),
} : {
  // The home screen comes to the front a moment later, and would lie over what is opened before that.
  stop: async () => { await run('adb', ['shell', 'am', 'force-stop', 'host.exp.exponent']); await sleep(2500) },
  open: () => run('adb', ['shell', `am start -a android.intent.action.VIEW -d '${LINK}' host.exp.exponent`]),
  shoot: async file => writeFileSync(file, (await run('adb', ['exec-out', 'screencap', '-p'], { encoding: 'buffer', maxBuffer: 1 << 26 })).stdout),
}
let now = '', done = () => {}
createServer(async (asked, answer) => {
  let body = ''; for await (const some of asked) body += some
  const path = asked.url.slice(1)
  try {
    if (path === 'page') { say(`${now}: asked for`); answer.end(now); return }
    const told = JSON.parse(body || '{}')
    if (path === 'said') say(`${now}: ${told.text}`)
    if (path === 'shoot') await phone.shoot(`${out}/${now}/phone.${String(told.y).padStart(4, '0')}.png`)
    if (path === 'boxes') writeFileSync(`${out}/${now}/is.json`, JSON.stringify(told))
    answer.end('ok')
    if (path === 'done') done(told)
  } catch (error) { say(`${now}: ${path} failed: ${error.message}`); answer.statusCode = 500; answer.end() }
}).listen(9099, '127.0.0.1')
let most = 90
// What the app was doing when it did not answer: its threads, and what the phone wrote down.
const ask = async (file, ...words) => writeFileSync(file, (await run('adb', words, { maxBuffer: 1 << 28 }).catch(error => ({ stdout: String(error) }))).stdout)
const why = async at => {
  const id = (await run('adb', ['shell', 'pidof host.exp.exponent']).catch(() => ({ stdout: '' }))).stdout.trim(); say(`${now}: the app is ${id ? `there as ${id}` : 'gone'}`)
  if (id) { await run('adb', ['shell', `kill -3 ${id}`]).catch(() => {}); await sleep(4000); await ask(`${at}/threads.txt`, 'shell', 'cat $(ls -t /data/anr/* | head -1)'); await ask(`${at}/top.txt`, 'shell', `top -H -b -n 1 -p ${id} | head -20`) }
  await ask(`${at}/phone.log`, 'logcat', '-d', '-t', '4000')
}
for (now of pages) {
  mkdirSync(`${out}/${now}`, { recursive: true })
  for (let turn = 0; turn < 1; turn++) {
    const ended = new Promise(yes => { done = yes })
    await phone.stop(); await phone.open().catch(error => say(`${now}: did not open: ${error.message}`))
    const how = await Promise.race([ended, sleep(most * 1000)])
    if (how) { say(`${now}: shown, ${how.high} high`); most = 40; break }
    await phone.shoot(`${out}/${now}/stuck${turn}.png`).catch(() => {}); say(`${now}: nothing after ${most}s`); await why(`${out}/${now}`); most = 60
  }
}
process.exit(0)
