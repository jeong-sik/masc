// Each language and account gets its own context on one loopback-only browser.
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { chromium } from '../../dashboard/node_modules/playwright/index.mjs'

const [command, ...args] = process.argv.slice(2)
const browser = await chromium.launchServer({ host: '127.0.0.1', headless: true })
try {
  const measure = spawn(command, args, {
    stdio: 'inherit',
    env: { ...process.env, MODELS_BROWSER: browser.wsEndpoint() },
  })
  const [result] = await once(measure, 'exit')
  process.exitCode = result ?? 1
} finally {
  await browser.close()
}
