/** The page and service worker use the same name to order browser changes.
 * A browser can deny Web Locks even when it exposes navigator.locks. */
type OrderScope = 'origin' | 'local'

const localWork = new Map<string, Promise<unknown>>()

export async function inBrowserOrder<T>(name: string, run: (scope: OrderScope) => Promise<T>): Promise<T> {
  let entered = false
  try {
    const locks = globalThis.navigator?.locks
    if (locks) {
      return await locks.request(name, () => {
        entered = true
        return run('origin')
      })
    }
  } catch (error) {
    // Once granted, an error belongs to the operation. Never run it twice.
    if (entered) throw error
  }

  // Without a shared lock we can order only this tab or worker. Callers
  // must account for other contexts acting at the same time.
  const previous = localWork.get(name) ?? Promise.resolve()
  const start = () => run('local')
  const next = previous.then(start, start)
  localWork.set(name, next)
  try {
    return await next
  } finally {
    if (localWork.get(name) === next) localWork.delete(name)
  }
}
