import { chromium } from 'playwright'
import { preview } from 'vite'
import { themeFixtures } from './theme-fixtures.mjs'
import { checkClosedWaitPush } from './wait-push-language.mjs'

const fixtures = await themeFixtures()
process.env.MASC_DASHBOARD_PROXY_TARGET = fixtures.origin
const vite = await preview({ preview: { host: '127.0.0.1', port: 0 }, logLevel: 'error' })
const origin = 'http://127.0.0.1:' + vite.httpServer.address().port
const settings = { locale: 'en-GB' }
async function check(name, context) {
  console.info('WPX start', name)
  try {
    await checkClosedWaitPush(context, origin)
    console.info('WPX pass', name)
    return true
  } catch (error) {
    console.error('WPX failed', name, String(error).slice(0, 350))
    return false
  }
}
try {
  const shell = await chromium.launch()
  try {
    await check('shell', await shell.newContext(settings))
  } finally {
    await shell.close()
  }
  // Start with a fresh browser profile. Also exercise a private context
  // in that process to distinguish the browser from the storage mode.
  const regular = await chromium.launchPersistentContext('', { ...settings, channel: 'chromium' })
  const browser = regular.browser()
  const privateWorked = browser && await check('chromium-private', await browser.newContext(settings))
  const normalWorked = await check('chromium-regular', regular)
  if (!privateWorked && !normalWorked) throw new Error('No working Chromium profile')
} finally {
  fixtures.close()
  await vite.close()
}
