// @vitest-environment happy-dom
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { h } from '../../lib/html'
import { initUserPrefs, updateUserPrefs, userPrefs } from '../../lib/user-prefs'
import { browserLocks } from '../../test-support/browser-locks'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { pushPermission } from './push'
import { PushDevicesSection } from './push-devices'

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

const devices = [
  { id: 'a', origin: 'https://fcm.googleapis.com', account: 'u-1', savedAt: 1_797_000_000, endpointDigest: 'd'.repeat(64) },
]

describe('the panel part about receiving with the dashboard closed', () => {
  let container: HTMLElement
  let restorePrefs: () => void

  beforeEach(() => {
    const previous = userPrefs.peek().language
    const permission = pushPermission.peek()
    const dispose = initUserPrefs()
    updateUserPrefs({ language: 'ko' })
    restorePrefs = () => {
      updateUserPrefs({ language: previous })
      pushPermission.value = permission
      dispose()
    }
    Object.defineProperty(navigator, 'locks', { configurable: true, value: browserLocks() })
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    restorePrefs()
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

  it('sends only the chosen registration when the service, account and saved time are identical', async () => {
    vi.stubGlobal('isSecureContext', true)
    vi.stubGlobal('PushManager', class {})
    const getRegistration = vi.fn(async () => undefined)
    Object.defineProperty(navigator, 'serviceWorker', { configurable: true, value: { getRegistration } })
    const first = { ...devices[0], id: 'reg-a' }
    const second = { ...first, id: 'reg-b', endpointDigest: 'e'.repeat(64) }
    const list = (rows: ReadonlyArray<typeof first>) => json(200, { data: { webPushKey: 'key', webPushSubscriptions: rows } })
    const mutations: unknown[] = []
    let finish = () => {}
    const newer = new Promise<Response>(resolve => { finish = () => resolve(list([first])) })
    const fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const request = parseGraphqlRequest(input, init)
      if (request?.op === 'WebPushDeviceListQuery') return mutations.length === 0 ? list([first, second]) : newer
      mutations.push(request)
      return json(200, { data: { deleteWebPushSubscription: true } })
    })
    vi.stubGlobal('fetch', fetch)
    const ui = render(h(PushDevicesSection, {}), { container })
    const rows = await ui.findByRole('list', { name: '받는 기기' })
    expect(within(rows).getByRole('button', { name: /지우기.*reg-a/ })).toBeTruthy()
    expect(rows.textContent).toContain('reg-b')
    expect(rows.textContent).not.toContain(second.endpointDigest)
    await act(async () => { updateUserPrefs({ language: 'en' }) })
    const recipients = within(ui.getByRole('list', { name: 'Receiving devices' }))
    expect(fetch).toHaveBeenCalledTimes(1)
    expect(getRegistration).toHaveBeenCalledTimes(1)
    const chosen = recipients.getByRole('button', { name: /Remove.*reg-b/ })
    fireEvent.click(chosen)
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(3))
    expect(mutations).toEqual([{ op: 'WebPushDeviceDeleteMutation', vars: { id: 'reg-b' } }])
    expect(chosen.hasAttribute('disabled')).toBe(true)
    fireEvent.click(chosen)
    finish()
    await waitFor(() => expect(recipients.queryByRole('button', { name: /Remove.*reg-b/ })).toBeNull())
    expect(recipients.getByRole('button', { name: /Remove.*reg-a/ }).hasAttribute('disabled')).toBe(false)
    expect(mutations).toHaveLength(1)
  })

  it.each([200, 404])('keeps the refusal through a failed refresh (HTTP %i) without asking again', async status => {
    vi.stubGlobal('isSecureContext', true)
    vi.stubGlobal('PushManager', class {})
    const ask = vi.fn(async () => 'denied')
    vi.stubGlobal('Notification', class { static requestPermission = ask })
    Object.defineProperty(navigator, 'serviceWorker', { configurable: true, value: { getRegistration: async () => undefined } })
    const fetch = vi.fn()
      .mockResolvedValueOnce(json(200, { data: { webPushKey: 'key', webPushSubscriptions: [] } }))
      .mockResolvedValueOnce(json(status, { errors: [{ message: 'devices offline' }] }))
      .mockResolvedValueOnce(json(200, { data: { webPushKey: 'key', webPushSubscriptions: devices } }))
    vi.stubGlobal('fetch', fetch)
    const ui = render(h(PushDevicesSection, {}), { container })
    fireEvent.click(await ui.findByRole('button', { name: '이 기기에서도 받기' }))
    await waitFor(() => expect(container.textContent).toContain('받는 기기를 읽지 못했습니다'))
    expect(ui.getByTestId('push-devices-refusal').textContent).toContain('사이트 설정')
    await act(async () => { updateUserPrefs({ language: 'en' }) })
    expect(container.textContent).toContain('Could not load receiving devices')
    expect(ui.getByTestId('push-devices-refusal').textContent).toContain('site settings')
    expect(ask).toHaveBeenCalledTimes(1)
    expect(fetch).toHaveBeenCalledTimes(2)
    fireEvent.click(ui.getByRole('button', { name: 'Reload' }))
    await ui.findByRole('list', { name: 'Receiving devices' })
    expect(container.textContent).not.toContain('Could not load receiving devices')
    expect(ui.getByTestId('push-devices-refusal').textContent).toContain('site settings')
    expect(ask).toHaveBeenCalledTimes(1)
    expect(fetch).toHaveBeenCalledTimes(3)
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
    const alert = within(container).getByRole('alert')
    expect(alert.textContent).toContain('구독을 읽지 못했습니다')
    await act(async () => { updateUserPrefs({ language: 'en' }) })
    expect(alert.textContent).toContain('Could not read')
    expect(within(container).getByRole('button', { name: /Remove/ }).hasAttribute('disabled')).toBe(true)
    expect(fetch).toHaveBeenCalledTimes(1)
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
    await act(async () => { updateUserPrefs({ language: 'en' }) })
    expect(container.querySelector('[data-testid="push-devices-unavailable"]')?.textContent).toContain('dashboard is closed')
    expect(container.querySelector('[data-testid="push-devices-receive"]')).toBeNull()
    expect(fetch).toHaveBeenCalledTimes(1)
  })

  it('blocks duplicate mutations on double-click while in flight and prevents repeated Enter on remove', async () => {
    vi.stubGlobal('isSecureContext', true)
    vi.stubGlobal('PushManager', class {})
    Object.defineProperty(navigator, 'serviceWorker', { configurable: true, value: { getRegistration: async () => undefined } })
    const first = { ...devices[0], id: 'reg-a' }
    const mutations: unknown[] = []
    let finishDelete: (() => void) | null = null
    const fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const request = parseGraphqlRequest(input, init)
      if (request?.op === 'WebPushDeviceListQuery') {
        return json(200, { data: { webPushKey: 'key', webPushSubscriptions: mutations.length === 0 ? [first] : [] } })
      }
      mutations.push(request)
      return await new Promise<Response>((resolve) => {
        finishDelete = () => resolve(json(200, { data: { deleteWebPushSubscription: true } }))
      })
    })
    vi.stubGlobal('fetch', fetch)

    const ui = render(h(PushDevicesSection, {}), { container })
    const list = await ui.findByRole('list', { name: '받는 기기' })
    const removeBtn = within(list).getByRole<HTMLButtonElement>('button', { name: /지우기.*reg-a/ })

    // Repeated Enter is prevented on the per-device remove button.
    const repeatedEnter = new KeyboardEvent('keydown', { key: 'Enter', repeat: true, bubbles: true, cancelable: true })
    removeBtn.dispatchEvent(repeatedEnter)
    expect(repeatedEnter.defaultPrevented).toBe(true)

    // Two synchronous clicks fire only a single delete mutation while in flight.
    fireEvent.click(removeBtn)
    fireEvent.click(removeBtn)
    await waitFor(() => expect(finishDelete).not.toBeNull())
    expect(mutations).toEqual([{ op: 'WebPushDeviceDeleteMutation', vars: { id: 'reg-a' } }])
    expect(removeBtn.disabled).toBe(true)
    expect(removeBtn.getAttribute('aria-busy')).toBe('true')

    await act(async () => { finishDelete!() })
    await waitFor(() => expect(ui.queryByRole('list', { name: '받는 기기' })).toBeNull())
    expect(mutations).toHaveLength(1)
  })
})
