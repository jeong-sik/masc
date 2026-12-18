// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import { activeWorkspaceId, authSession, resetAuthStateForTests, workspaceTargets } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { leadWaitNotices, leadsWaitNotices } from './notice-lead'

interface Request {
  readonly name: string
  readonly signal: AbortSignal
  readonly grant: () => Promise<void>
}

/** Web Locks where another tab holds every lock until `grant` is called. A
 *  grant may still come for a request let go meanwhile, as it can in a browser. */
function stubLocks() {
  const requests: Request[] = []
  const locks = {
    request(name: string, options: { signal: AbortSignal }, callback: () => Promise<void>): Promise<void> {
      return new Promise((resolve, reject) => {
        options.signal.addEventListener('abort', () => reject(new DOMException('aborted', 'AbortError')))
        requests.push({ name, signal: options.signal, grant: () => callback().then(resolve) })
      })
    },
  }
  Object.defineProperty(navigator, 'locks', { configurable: true, value: locks })
  return requests
}

beforeEach(() => {
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  Reflect.deleteProperty(navigator, 'locks')
  resetAuthStateForTests()
})

describe('the tab that tells the waits', () => {
  it('is every tab where the browser has no Web Locks', () => {
    const stop = leadWaitNotices()
    expect(leadsWaitNotices()).toBe(true)
    stop()
  })

  it('is the tab that holds the workspace\'s lock, until it lets go', async () => {
    const requests = stubLocks()
    const stop = leadWaitNotices()
    expect(requests.map((request) => request.name)).toEqual(['masc.wait-notices:/'])
    expect(leadsWaitNotices()).toBe(false)
    const held = requests[0]!.grant()
    expect(leadsWaitNotices()).toBe(true)
    stop()
    await held
    expect(requests[0]!.signal.aborted).toBe(true)
  })

  it('queues again for the lock of a workspace behind a path prefix', async () => {
    const requests = stubLocks()
    const stop = leadWaitNotices()
    const first = requests[0]!.grant()
    workspaceTargets.value = [{ id: 'default', label: 'Default' }, { id: 'b', label: 'B', baseUrl: '/ws/b' }]
    activeWorkspaceId.value = 'b'
    // Let go of the first lock: the next tab of the default workspace leads.
    await first
    expect(requests.map((request) => request.name)).toEqual(['masc.wait-notices:/', 'masc.wait-notices:/ws/b/'])
    expect(leadsWaitNotices()).toBe(false)
    void requests[1]!.grant()
    expect(leadsWaitNotices()).toBe(true)
    stop()
    expect(leadsWaitNotices()).toBe(true)
  })

  it('lets the lock go while its session reads no waits, and queues again after', async () => {
    const requests = stubLocks()
    const stop = leadWaitNotices()
    const held = requests[0]!.grant()
    authSession.value = { kind: 'probing' }
    await held
    expect(requests[0]!.signal.aborted).toBe(true)
    expect(leadsWaitNotices()).toBe(false)
    authSession.value = makeSignedInSession()
    expect(requests).toHaveLength(2)
    void requests[1]!.grant()
    expect(leadsWaitNotices()).toBe(true)
    stop()
  })

  it('does not lead on a late grant for a queueing it let go', async () => {
    const requests = stubLocks()
    const stop = leadWaitNotices()
    workspaceTargets.value = [{ id: 'default', label: 'Default' }, { id: 'b', label: 'B', baseUrl: '/ws/b' }]
    activeWorkspaceId.value = 'b'
    activeWorkspaceId.value = 'default'
    expect(requests.map((request) => request.name)).toEqual(['masc.wait-notices:/', 'masc.wait-notices:/ws/b/', 'masc.wait-notices:/'])
    // The first request's grant lands after the tab came back to its workspace.
    void requests[0]!.grant()
    expect(leadsWaitNotices()).toBe(false)
    void requests[2]!.grant()
    expect(leadsWaitNotices()).toBe(true)
    stop()
  })

  it('lets this tab tell when the lock cannot be asked for', async () => {
    Object.defineProperty(navigator, 'locks', {
      configurable: true,
      value: { request: () => Promise.reject(new DOMException('no locks here', 'SecurityError')) },
    })
    const stop = leadWaitNotices()
    expect(leadsWaitNotices()).toBe(false)
    await Promise.resolve()
    await Promise.resolve()
    expect(leadsWaitNotices()).toBe(true)
    stop()
  })
})
