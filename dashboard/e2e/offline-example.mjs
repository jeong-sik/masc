import assert from 'node:assert/strict'
import { pathToFileURL } from 'node:url'

// The dashboard and each downloaded example have separate browser contexts.
// An example must work directly from disk with no requests to a service.
export async function openOfflineExample(page, file) {
  const url = pathToFileURL(file).href
  const unexpected = []
  const context = page.context()
  // WebKit's offline emulation also prevents file navigation and local Blob
  // reads. Only the exported document may be requested in this context.
  if (context.browser().browserType().name() !== 'webkit') await context.setOffline(true)
  await context.route('**/*', route => {
    const request = route.request()
    if (request.url() === url && request.isNavigationRequest()) return route.continue()
    unexpected.push(request.url())
    return route.abort()
  })
  await context.routeWebSocket('**/*', socket => {
    unexpected.push(socket.url())
    return socket.close()
  })
  await page.goto(url)
  assert.equal(page.url(), url)
  return unexpected
}
