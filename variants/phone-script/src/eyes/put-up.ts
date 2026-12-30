// A page that is put up by itself and taken down again, to take a picture of
// what this program made or was given. A drawing of an author goes through look.ts.
import type { Browser, Page } from './browser.ts'

export async function putUp<T>(browser: Browser, html: string, work: (page: Page) => Promise<T>): Promise<T> {
  const page = await browser.open()
  try {
    await page.call('Page.enable')
    const { frameTree } = await page.call('Page.getFrameTree') as { frameTree: { frame: { id: string } } }, loaded = page.once('Page.loadEventFired')
    await page.call('Page.setDocumentContent', { frameId: frameTree.frame.id, html })
    await loaded
    return await work(page)
  } finally { await page.close() }
}
