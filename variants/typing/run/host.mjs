// Opens a page in Expo Go on the simulator whenever the test asks for one, and answers once it is shown.
import { execFile } from 'node:child_process'
import { appendFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { setTimeout as sleep } from 'node:timers/promises'
import { promisify } from 'node:util'

const [out] = process.argv.slice(2), run = promisify(execFile), LINK = 'exp://127.0.0.1:8081?__expo_disable_fab=1&__expo_disable_auto_launch=1&__expo_disable_onboarding=1'
let now = '', ready = () => {}
createServer(async (asked, answer) => {
  let body = ''; for await (const some of asked) body += some
  const path = asked.url.slice(1); appendFileSync(`${out}/control.txt`, `${new Date().toISOString().slice(11, 19)} ${path} ${body}\n`)
  if (path.startsWith('open/')) {
    now = path.slice(5); const shown = new Promise(yes => { ready = yes })
    await run('xcrun', ['simctl', 'terminate', 'booted', 'host.exp.Exponent']).catch(() => {})
    await run('xcrun', ['simctl', 'openurl', 'booted', LINK]).catch(error => appendFileSync(`${out}/control.txt`, `${error.message}\n`))
    answer.end(await Promise.race([shown, sleep(120_000, 'nothing')]))
    return
  }
  if (path === 'ready') ready('shown')
  if (path === 'keyboard') writeFileSync(`${out}/keys.txt`, String(JSON.parse(body).top))
  answer.end(path === 'page' ? now : 'ok')
}).listen(9099, '127.0.0.1')
