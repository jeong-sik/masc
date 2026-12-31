// @vitest-environment happy-dom
import { act, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../lib/html'
import { DASHBOARD_WORKER_SCOPE, DASHBOARD_WORKER_URL } from '../shell/notifications/wait-notice'
import { ServerBootPill } from '../shell/server-boot-view'
import { authSession, resetAuthStateForTests } from './auth'
import { serverBoot, setServerBoot } from './server-boot'
import {
  browserOnline,
  SERVER_BOOT_POLL_MS,
  startServerBootWatch,
  syncBrowserOnline,
} from './server-boot-watch'
import { startDashboardServiceWorker, type ServiceWorkerContainerLike } from './sw-registration'

function setNavigatorOnline(online: boolean): void {
  Object.defineProperty(window.navigator, 'onLine', {
    configurable: true,
    value: online,
  })
}

describe('core/sw-registration', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    setServerBoot({ kind: 'serving' })
  })

  afterEach(() => {
    resetAuthStateForTests()
    setServerBoot({ kind: 'serving' })
    vi.restoreAllMocks()
  })

  it('registers /dashboard/sw.js with /dashboard/ scope and updates on unreachable|booting -> serving', async () => {
    const update = vi.fn(async () => {})
    const register = vi.fn(async () => ({ update }))
    const container: ServiceWorkerContainerLike = { register }

    const stop = startDashboardServiceWorker({ container })
    await Promise.resolve()

    expect(register).toHaveBeenCalledOnce()
    expect(register).toHaveBeenCalledWith(DASHBOARD_WORKER_URL, { scope: DASHBOARD_WORKER_SCOPE })
    expect(update).not.toHaveBeenCalled()

    // Normal serving -> serving does not spuriously update.
    setServerBoot({ kind: 'serving' })
    expect(update).not.toHaveBeenCalled()

    // Outage followed by boot steps triggers update ONCE when serving returns.
    setServerBoot({ kind: 'unreachable', reason: 'Failed to fetch' })
    expect(update).not.toHaveBeenCalled()
    setServerBoot({ kind: 'booting', step: 'starting_executors' })
    expect(update).not.toHaveBeenCalled()
    setServerBoot({ kind: 'serving' })
    expect(update).toHaveBeenCalledTimes(1)

    // A second recovery (booting -> serving directly) triggers another update.
    setServerBoot({ kind: 'booting', step: 'activating_owner_state' })
    setServerBoot({ kind: 'serving' })
    expect(update).toHaveBeenCalledTimes(2)

    // Degraded -> serving is not an outage recovery.
    setServerBoot({ kind: 'degraded' })
    setServerBoot({ kind: 'serving' })
    expect(update).toHaveBeenCalledTimes(2)

    stop()
    setServerBoot({ kind: 'unreachable', reason: 'after dispose' })
    setServerBoot({ kind: 'serving' })
    expect(update).toHaveBeenCalledTimes(2)
  })

  it('retries registration after an initial offline failure when the server recovers', async () => {
    const update = vi.fn(async () => {})
    const register = vi.fn()
      .mockRejectedValueOnce(new TypeError('offline'))
      .mockResolvedValueOnce({ update })
    const container: ServiceWorkerContainerLike = { register }

    setServerBoot({ kind: 'unreachable', reason: 'offline' })
    const stop = startDashboardServiceWorker({ container })
    await Promise.resolve()
    await Promise.resolve()
    expect(register).toHaveBeenCalledTimes(1)

    // Recovery re-attempts registration because initial register failed.
    setServerBoot({ kind: 'serving' })
    await Promise.resolve()
    expect(register).toHaveBeenCalledTimes(2)
    expect(update).not.toHaveBeenCalled()

    // Subsequent outage recovery calls update() on the now-held registration.
    setServerBoot({ kind: 'booting', step: null })
    setServerBoot({ kind: 'serving' })
    expect(update).toHaveBeenCalledTimes(1)
    stop()
  })

  it('is a safe no-op when ServiceWorker is unsupported', () => {
    const stop = startDashboardServiceWorker({ container: null })
    setServerBoot({ kind: 'unreachable', reason: 'down' })
    setServerBoot({ kind: 'serving' })
    expect(() => stop()).not.toThrow()
  })
})

describe('browser online/offline integration with server-boot-watch and ServerBootPill', () => {
  let stopWatch: (() => void) | undefined
  let stopSw: (() => void) | undefined

  beforeEach(() => {
    setNavigatorOnline(true)
    syncBrowserOnline()
    resetAuthStateForTests()
    authSession.value = { kind: 'unavailable', reason: 'fixture' }
    setServerBoot({ kind: 'serving' })
  })

  afterEach(() => {
    stopWatch?.()
    stopWatch = undefined
    stopSw?.()
    stopSw = undefined
    document.body.innerHTML = ''
    setNavigatorOnline(true)
    syncBrowserOnline()
    resetAuthStateForTests()
    setServerBoot({ kind: 'serving' })
    vi.unstubAllGlobals()
    vi.useRealTimers()
  })

  it('uses browser offline status only as copy hint when unreachable, keeps probing, and immediately probes + updates SW on online', async () => {
    vi.useFakeTimers()
    const update = vi.fn(async () => {})
    const register = vi.fn(async () => ({ update }))
    const fetchMock = vi.fn<typeof globalThis.fetch>()
      .mockRejectedValueOnce(new TypeError('network down'))
      .mockRejectedValueOnce(new TypeError('still down'))
      .mockResolvedValueOnce(Response.json({ ready: true, phase: 'ready' }))
    vi.stubGlobal('fetch', fetchMock)

    const host = document.createElement('div')
    document.body.appendChild(host)
    render(html`<${ServerBootPill} />`, { container: host })

    stopSw = startDashboardServiceWorker({ container: { register } })
    stopWatch = startServerBootWatch()
    await vi.advanceTimersByTimeAsync(0)

    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(serverBoot.peek()).toMatchObject({ kind: 'unreachable' })
    const initialPill = host.querySelector('[data-testid="server-boot-pill"]')
    expect(initialPill?.getAttribute('data-boot')).toBe('unreachable')
    expect(initialPill?.getAttribute('data-offline')).toBeNull()

    // Browser reports offline while server is unreachable: pill enriches copy with
    // offline hint while continuing readiness probes (never blocking loopback servers).
    setNavigatorOnline(false)
    await act(async () => {
      window.dispatchEvent(new Event('offline'))
      await vi.advanceTimersByTimeAsync(SERVER_BOOT_POLL_MS)
    })

    expect(browserOnline.peek()).toBe(false)
    expect(fetchMock).toHaveBeenCalledTimes(2)
    const offlinePill = host.querySelector('[data-testid="server-boot-pill"]')
    expect(offlinePill?.getAttribute('data-boot')).toBe('unreachable')
    expect(offlinePill?.getAttribute('data-offline')).toBe('true')
    expect(offlinePill?.textContent).toContain('오프라인')

    // Browser returns online mid-backoff: cancels remaining backoff delay and probes
    // `/health/ready` immediately, clearing the pill and triggering SW `update()`.
    setNavigatorOnline(true)
    await act(async () => {
      window.dispatchEvent(new Event('online'))
      await vi.advanceTimersByTimeAsync(0)
    })

    expect(browserOnline.peek()).toBe(true)
    expect(fetchMock).toHaveBeenCalledTimes(3)
    expect(serverBoot.peek()).toEqual({ kind: 'serving' })
    expect(host.querySelector('[data-testid="server-boot-pill"]')).toBeNull()
    expect(update).toHaveBeenCalledTimes(1)
  })

  it('never blocks /health/ready or shows an offline pill when navigator.onLine is false against a serving local server', async () => {
    vi.useFakeTimers()
    setNavigatorOnline(false)
    syncBrowserOnline()
    const fetchMock = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(Response.json({ ready: true, phase: 'ready' }))
    vi.stubGlobal('fetch', fetchMock)

    const host = document.createElement('div')
    document.body.appendChild(host)
    render(html`<${ServerBootPill} />`, { container: host })

    stopWatch = startServerBootWatch()
    await vi.advanceTimersByTimeAsync(0)

    // Probe still ran even with navigator.onLine === false and resolved to serving.
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(browserOnline.peek()).toBe(false)
    expect(serverBoot.peek()).toEqual({ kind: 'serving' })
    expect(host.querySelector('[data-testid="server-boot-pill"]')).toBeNull()

    // A later `offline` event while serving must not fabricate an offline pill.
    await act(async () => {
      window.dispatchEvent(new Event('offline'))
      await vi.advanceTimersByTimeAsync(0)
    })
    expect(serverBoot.peek()).toEqual({ kind: 'serving' })
    expect(host.querySelector('[data-testid="server-boot-pill"]')).toBeNull()
  })
})
