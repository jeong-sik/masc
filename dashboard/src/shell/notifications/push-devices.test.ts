// @vitest-environment happy-dom
import { act, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { h } from '../../lib/html'
import { browserLocks } from '../../test-support/browser-locks'
import { PushDevicesSection } from './push-devices'

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

const devices = [
  { id: 'a', origin: 'https://fcm.googleapis.com', account: 'u-1', savedAt: 1_797_000_000, endpointDigest: 'd'.repeat(64) },
]

describe('the panel part about receiving with the dashboard closed', () => {
  let container: HTMLElement

  beforeEach(() => {
    Object.defineProperty(navigator, 'locks', { configurable: true, value: browserLocks() })
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    Reflect.deleteProperty(navigator, 'serviceWorker')
    Reflect.deleteProperty(navigator, 'locks')
    vi.unstubAllGlobals()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
  })

  async function show(answer: Response): Promise<void> {
    vi.stubGlobal('fetch', vi.fn(async () => answer))
    await act(async () => {
      render(h(PushDevicesSection, {}), { container })
    })
  }

  it('shows nothing where the server has no such list', async () => {
    await show(json(404, {}))
    expect(container.querySelector('[data-testid="push-devices"]')).toBeNull()
  })

  it('offers the button to a browser that does not receive, and lists the others', async () => {
    vi.stubGlobal('isSecureContext', true)
    vi.stubGlobal('PushManager', class {})
    Object.defineProperty(navigator, 'serviceWorker', { configurable: true, value: { getRegistration: async () => undefined } })
    await show(json(200, { data: { webPushKey: 'key', webPushSubscriptions: devices } }))
    expect(container.querySelector('[data-testid="push-devices-receive"]')?.textContent).toContain('이 기기에서도 받기')
    expect(container.textContent).toContain('이 기기는 지금 받지 않습니다')
    const rows = container.querySelectorAll('[data-testid="push-device"]')
    expect(rows).toHaveLength(1)
    expect(rows[0]!.textContent).toContain('fcm.googleapis.com')
  })

  it('shows the server list without offering deletion if the local browser cannot identify itself', async () => {
    vi.stubGlobal('isSecureContext', true)
    vi.stubGlobal('PushManager', class {})
    Object.defineProperty(navigator, 'serviceWorker', {
      configurable: true, value: { getRegistration: async () => { throw new DOMException('locked', 'SecurityError') } },
    })
    await show(json(200, { data: { webPushKey: 'key', webPushSubscriptions: devices } }))
    expect(container.querySelector('[data-testid="push-devices-receive"]')).toBeNull()
    expect(container.querySelector<HTMLButtonElement>('[data-testid="push-device"] button')?.disabled).toBe(true)
    expect(container.querySelector('[role="alert"]')).not.toBeNull()
  })

  it('removes devices from the previous session before the next account finishes loading', async () => {
    await show(json(200, { data: { webPushKey: 'key', webPushSubscriptions: devices } }))
    await waitFor(() => expect(container.textContent).toContain('u-1'))
    let finish = () => {}
    const response = new Promise<Response>(resolve => {
      finish = () => resolve(json(200, { data: {
        webPushKey: 'key', webPushSubscriptions: [{ ...devices[0], id: 'b', account: 'u-2' }],
      } }))
    })
    vi.stubGlobal('fetch', vi.fn(() => response))
    await act(async () => { bumpSessionEpoch() })
    expect(container.querySelector('[data-testid="push-device"]')).toBeNull()
    finish()
    await waitFor(() => expect(container.textContent).toContain('u-2'))
    expect(container.textContent).not.toContain('u-1')
  })

  it('says why a browser cannot receive instead of offering the button', async () => {
    vi.stubGlobal('isSecureContext', false)
    await show(json(200, { data: { webPushKey: 'key', webPushSubscriptions: [] } }))
    expect(container.querySelector('[data-testid="push-devices-receive"]')).toBeNull()
    expect(container.querySelector('[data-testid="push-devices-unavailable"]')?.textContent).toContain('HTTPS')
  })
})
