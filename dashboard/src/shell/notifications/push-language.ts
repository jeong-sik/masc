/** The page and its worker share a cache, but only the page can read
 * localStorage. No fetch handler or subscription is needed to read the code. */
import { DEFAULT_UI_LANG, parseUiLang, type UiLang } from '../../lib/ui-language'
import { inBrowserOrder } from './browser-order'
import { DASHBOARD_WORKER_SCOPE } from './wait-notice'

const CACHE = 'masc.wait.language'
const KEY = `${DASHBOARD_WORKER_SCOPE}push-language`

export async function sharePushLanguage(read: () => UiLang | null): Promise<void> {
  if (!('caches' in globalThis)) return
  try {
    await inBrowserOrder(CACHE, async scope => {
      const cache = await globalThis.caches.open(CACHE)
      // Read after taking our turn. Another tab can save or remove a
      // preference while this page is waiting for its storage event.
      const previous = await cache.match(KEY)
      let value = previous ? await previous.text() : null
      let current = read()
      while (current !== value) {
        if (current === null) await cache.delete(KEY)
        else await cache.put(KEY, new Response(current))
        if (scope === 'origin') return
        // Without Web Locks a newer write may have finished before ours.
        value = current
        current = read()
      }
    })
  } catch {
    // The worker can still show the notice in the browser's language.
    console.warn('Could not share the saved dashboard language with push notifications.')
  }
}

export async function pushLanguage(): Promise<UiLang> {
  try {
    const response = await globalThis.caches?.match(KEY, { cacheName: CACHE })
    const language = response ? parseUiLang(await response.text()) : null
    if (language !== null) return language
  } catch {
    // Private browsing can deny cache access even when the API exists.
  }
  const primary = globalThis.navigator?.language?.split('-')[0]
  return (primary ? parseUiLang(primary) : null) ?? DEFAULT_UI_LANG
}
