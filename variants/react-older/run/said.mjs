// Opens a page as somebody who develops it does, and prints what React and the browser say of it.
import { writeFile } from 'node:fs/promises'
import { setTimeout as sleep } from 'node:timers/promises'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
const [address, picture] = process.argv.slice(2), browser = await startBrowser((await findBrowser(undefined)))
const page = await browser.open()
await page.call('Emulation.setScriptExecutionDisabled', { value: false }); await page.call('Runtime.enable'); await page.call('Log.enable'); await page.call('Page.enable')
await page.call('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 2, mobile: true })
page.on('Runtime.consoleAPICalled', ({ type, args }) => { if (type !== 'debug' && type !== 'info') console.log(type, args.map(one => one.value ?? one.description ?? '').join(' ').replace(/\s+/g, ' ').slice(0, 380)) })
page.on('Runtime.exceptionThrown', ({ exceptionDetails }) => console.log('thrown', (exceptionDetails.exception?.description ?? exceptionDetails.text).slice(0, 380)))
page.on('Log.entryAdded', ({ entry }) => console.log('log', entry.level, entry.text.slice(0, 300)))
await page.call('Page.navigate', { url: address }); await sleep(6000)
const { data } = await page.call('Page.captureScreenshot', { captureBeyondViewport: true, format: 'png' })
await writeFile(picture, Buffer.from(data, 'base64')); console.log('ended'); await browser.close(); process.exit(0)
