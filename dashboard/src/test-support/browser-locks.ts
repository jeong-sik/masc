/** A shared browser lock manager for independent page and worker calls.
 * Grant the next callback only after the previous one has released its lock. */
export function browserLocks() {
  const releases = new Map<string, Promise<void>>()
  return {
    async request<T>(name: string, callback: () => Promise<T>): Promise<T> {
      const previous = releases.get(name)
      let release = () => {}
      releases.set(name, new Promise<void>(resolve => { release = resolve }))
      await previous
      try {
        return await callback()
      } finally {
        release()
      }
    },
  }
}
