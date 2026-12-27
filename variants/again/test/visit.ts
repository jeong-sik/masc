// Opens a file as somebody does who got a release: from a disk, in a browser
// that runs its scripts.
import assert from 'node:assert/strict'
import { pathToFileURL } from 'node:url'
import type { Browser, Page } from '../src/eyes/browser.ts'
import { frameOf } from '../src/serve/draft.ts'

/** `frame` as a drawing is asked for, such as "390 dark". */
export async function visit(eyes: Browser, file: string, frame: string): Promise<Page> {
  const page = await eyes.open(), { width, height, dark } = frameOf(frame), loads: unknown[] = []
  await page.call('Emulation.setScriptExecutionDisabled', { value: false })
  await page.call('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
  await page.call('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: dark ? 'dark' : 'light' }] })
  // The empty page that stands there first is loaded too, so it has to be known which one was.
  page.on('Page.lifecycleEvent', ({ name, loaderId }) => { if (name === 'load') loads.push(loaderId) })
  await page.call('Page.enable')
  await page.call('Page.setLifecycleEventsEnabled', { enabled: true })
  const { loaderId, errorText } = await page.call('Page.navigate', { url: pathToFileURL(file).href })
  assert.equal(errorText, undefined)
  while (!loads.includes(loaderId)) await page.once('Page.lifecycleEvent')
  // A font is read when words ask for it, and a picture in a style when something wears that.
  await page.run(async () => {
    const worn = [...document.querySelectorAll('*')].flatMap(e => [...getComputedStyle(e).backgroundImage.matchAll(/url\("([^"]+)"\)/g)].map(([, address]) => address!))
    document.body.getBoundingClientRect()
    await Promise.all([document.fonts.ready, ...worn.map(src => Object.assign(new Image(), { src }).decode())])
  })
  return page
}
