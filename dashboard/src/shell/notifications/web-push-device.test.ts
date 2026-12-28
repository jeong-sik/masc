// @vitest-environment happy-dom
import { createHash } from 'node:crypto'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { activeWorkspaceId, authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests, workspaceTargets } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { browserLocks } from '../../test-support/browser-locks'
import { randomUuid } from '../../lib/uuid'
import { makeSignedInSession } from '../../test-support/auth-session'
import { closeEndedWaitNotifications, pushPermission, showWaitNotification } from './push'
import { forgetDroppedSubscription, loadPushDevices, receiveOnThisDevice, stopReceiving, type PushDevices } from './web-push-device'

const ENDPOINT = 'https://push.example/send/this-browser'
const KEY_BYTES = Uint8Array.from({ length: 65 }, (_, index) => (index === 0 ? 4 : index))
const KEY = Buffer.from(KEY_BYTES).toString('base64url')

const digest = (text: string) => createHash('sha256').update(text).digest('hex')

function device(id: string, endpoint: string) {
  return { id, origin: 'https://push.example', account: 'u-1', savedAt: 1_797_000_000, endpointDigest: digest(endpoint) }
}

function panel(browser: PushDevices['browser'] = { kind: 'off' }): PushDevices {
  return {
    key: KEY, epoch: currentSessionEpoch(), browser,
    devices: browser.kind === 'on' ? [browser.device] : [],
  }
}

async function readPanel(): Promise<PushDevices> {
  const result = await loadPushDevices()
  if (!result.ok) throw new Error('expected a device list')
  return result.value
}

function heldPanel() {
  return panel({ kind: 'on', device: device('b', ENDPOINT) })
}

function pageDelivery() {
  authSession.value = makeSignedInSession()
  const shown = vi.fn()
  vi.stubGlobal('Notification', class {
    static permission = 'granted'
    readonly close = vi.fn()
    constructor() { shown() }
  })
  const path = '/work/inbox/q'
  const tell = () => showWaitNotification({
    source: 'asks', pageNoticeId: randomUuid(), path, title: 'Question', body: 'Which?', pushed: true,
  }, () => true)
  return { shown, tell, close: () => closeEndedWaitNotifications('asks', candidate => candidate === path) }
}

interface Operation { readonly name: string; readonly variables: Record<string, unknown> }

/** A GraphQL server that answers each operation by its name. */
function stubServer(answer: (operation: Operation) => { status?: number; body: unknown }) {
  const operations: Operation[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), 'https://masc.example')
    const posted = typeof init?.body === 'string' ? (JSON.parse(init.body) as { operationName?: string; variables?: Record<string, unknown> }) : null
    const operation = posted === null
      ? { name: url.searchParams.get('operationName') ?? '', variables: JSON.parse(url.searchParams.get('variables') ?? '{}') as Record<string, unknown> }
      : { name: posted.operationName ?? '', variables: posted.variables ?? {} }
    operations.push(operation)
    const { status = 200, body } = answer(operation)
    return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
  }))
  return operations
}

function listAnswer(devices: readonly ReturnType<typeof device>[]) {
  return { body: { data: { webPushKey: KEY, webPushSubscriptions: devices } } }
}

/** A subscription the browser holds, made for `key`. */
function subscription(endpoint: string, key: Uint8Array) {
  return {
    endpoint,
    options: { applicationServerKey: key.slice().buffer },
    unsubscribe: vi.fn(async () => true),
    toJSON: () => ({ endpoint, keys: { p256dh: 'p256dh-key', auth: 'auth-key' } }),
  }
}

/** A worker still installing; `settle` moves it on. */
function installingWorker() {
  const worker = new EventTarget() as EventTarget & { state: string }
  worker.state = 'installing'
  return {
    worker,
    settle(state: 'activated' | 'redundant') {
      worker.state = state
      worker.dispatchEvent(new Event('statechange'))
    },
  }
}

/** The dashboard's worker registered in this browser, holding `held`. */
function stubWorker(held: ReturnType<typeof subscription> | null, installing: EventTarget | null = null) {
  const made = subscription(ENDPOINT, KEY_BYTES)
  const pushManager = {
    getSubscription: vi.fn(async () => held),
    subscribe: vi.fn(async (_options: PushSubscriptionOptionsInit) => made),
  }
  const registration = { active: installing === null ? {} : null, installing, waiting: null, pushManager }
  const container = {
    getRegistration: vi.fn(async () => registration),
    register: vi.fn(async () => registration),
  }
  Object.defineProperty(navigator, 'serviceWorker', { configurable: true, value: container })
  return { container, pushManager, made }
}

function stubPermission(answer: NotificationPermission) {
  vi.stubGlobal('Notification', class {
    static permission: NotificationPermission = 'default'
    static requestPermission = vi.fn(async () => answer)
  })
}

beforeEach(() => {
  Object.defineProperty(navigator, 'locks', { configurable: true, value: browserLocks() })
})

afterEach(() => {
  Reflect.deleteProperty(navigator, 'serviceWorker')
  Reflect.deleteProperty(navigator, 'locks')
  vi.unstubAllGlobals()
  pushPermission.value = 'unsupported'
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

describe('this browser and the server\'s list', () => {
  it('finds this browser in the list by its endpoint digest', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    stubWorker(held)
    stubServer(() => listAnswer([device('a', 'https://push.example/other'), device('b', ENDPOINT)]))
    const result = await loadPushDevices()
    expect(result.ok && result.value.browser).toMatchObject({ kind: 'on', device: { id: 'b' } })
    expect(held.unsubscribe).not.toHaveBeenCalled()
  })

  it('lets go of a subscription the server no longer has, and saves nothing', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    stubWorker(held)
    const operations = stubServer(() => listAnswer([device('a', 'https://push.example/other')]))
    const result = await loadPushDevices()
    expect(result.ok && result.value.browser).toEqual({ kind: 'off' })
    expect(held.unsubscribe).toHaveBeenCalledOnce()
    expect(operations.map((operation) => operation.name)).toEqual(['WebPushDeviceListQuery'])
  })

  it('compares nothing from a workspace behind a path prefix, whose server never saved it', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    stubWorker(held)
    const operations = stubServer(() => listAnswer([]))
    workspaceTargets.value = [{ id: 'default', label: 'Default' }, { id: 'b', label: 'B', baseUrl: '/ws/b' }]
    activeWorkspaceId.value = 'b'
    await forgetDroppedSubscription()
    expect(operations).toEqual([])
    expect(held.unsubscribe).not.toHaveBeenCalled()
  })

  it('lets go of a subscription made for the key before, though the server still lists it', async () => {
    const held = subscription(ENDPOINT, Uint8Array.from({ length: 65 }, () => 9))
    stubWorker(held)
    stubServer(() => listAnswer([device('b', ENDPOINT)]))
    const result = await loadPushDevices()
    expect(result.ok && result.value.browser).toEqual({ kind: 'off' })
    expect(held.unsubscribe).toHaveBeenCalledOnce()
  })

  it('lets nothing go when either key cannot be read', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    stubWorker(held)
    stubServer(() => ({ body: { data: { webPushKey: 'not base64url ***', webPushSubscriptions: [device('b', ENDPOINT)] } } }))
    const unreadableServerKey = await loadPushDevices()
    expect(unreadableServerKey.ok && unreadableServerKey.value.browser).toMatchObject({ kind: 'on', device: { id: 'b' } })
    resetRelayEnvironmentForTest()
    const keyless = Object.assign(subscription(ENDPOINT, KEY_BYTES), { options: { applicationServerKey: null } })
    stubWorker(keyless)
    stubServer(() => listAnswer([device('b', ENDPOINT)]))
    const noBrowserKey = await loadPushDevices()
    expect(noBrowserKey.ok && noBrowserKey.value.browser).toMatchObject({ kind: 'on', device: { id: 'b' } })
    expect(held.unsubscribe).not.toHaveBeenCalled()
    expect(keyless.unsubscribe).not.toHaveBeenCalled()
  })

  it('compares only a subscription held before the list was read', async () => {
    const made = subscription(ENDPOINT, KEY_BYTES)
    let listed = false
    const worker = stubWorker(null)
    // Another tab subscribes while this one's list is on its way.
    worker.pushManager.getSubscription.mockImplementation(async () => (listed ? made : null))
    stubServer(() => {
      listed = true
      return listAnswer([])
    })
    const result = await loadPushDevices()
    expect(result.ok && result.value.browser).toEqual({ kind: 'off' })
    expect(made.unsubscribe).not.toHaveBeenCalled()
  })

  it('reads the list on open only when this browser holds a subscription', async () => {
    stubWorker(null)
    const operations = stubServer(() => listAnswer([]))
    await forgetDroppedSubscription()
    expect(operations).toEqual([])
  })

  it('tells a server without the list from a read that failed, and lets go of nothing', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    stubWorker(held)
    stubServer(() => ({ status: 404, body: {} }))
    expect(await loadPushDevices()).toMatchObject({ ok: false, error: { kind: 'not_found', message: expect.any(String) } })
    resetRelayEnvironmentForTest()
    stubServer(() => ({ body: { errors: [{ message: 'forbidden: CanAdmin' }] } }))
    const failed = await loadPushDevices()
    expect(!failed.ok && failed.error.kind).toBe('failed')
    expect(held.unsubscribe).not.toHaveBeenCalled()
  })
})

describe('device changes from a panel that was left open', () => {
  it('never turns a newer subscription off from a stale stop button', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    const worker = stubWorker(held)
    const row = device('b', ENDPOINT)
    const operations = stubServer(() => listAnswer([row]))
    const selected = await readPanel()
    const newer = subscription('https://push.example/new', KEY_BYTES)
    worker.pushManager.getSubscription.mockResolvedValue(newer)
    expect((await stopReceiving(row, selected)).ok).toBe(false)
    expect(newer.unsubscribe).not.toHaveBeenCalled()
    expect(held.unsubscribe).not.toHaveBeenCalled()
    expect(operations.map(op => op.name)).toEqual(['WebPushDeviceListQuery'])
  })

  it('keeps a subscription another tab saved after an empty list', async () => {
    stubPermission('granted')
    const worker = stubWorker(null)
    const operations = stubServer(() => listAnswer([]))
    const selected = await readPanel()
    worker.pushManager.getSubscription.mockResolvedValue(worker.made)
    expect((await receiveOnThisDevice(selected)).ok).toBe(false)
    expect(worker.made.unsubscribe).not.toHaveBeenCalled()
    expect(worker.pushManager.subscribe).not.toHaveBeenCalled()
    expect(operations.map(op => op.name)).toEqual(['WebPushDeviceListQuery'])
  })

  it('keeps other devices visible on a failed browser read and never treats a failure as permission to subscribe', async () => {
    stubPermission('granted')
    const worker = stubWorker(null)
    const other = device('other', 'https://push.example/other')
    const operations = stubServer(() => listAnswer([other]))
    worker.pushManager.getSubscription.mockRejectedValue(new Error('cannot read browser'))
    const unavailable = await readPanel()
    expect(unavailable.devices).toEqual([other])
    expect(unavailable.browser.kind).toBe('unknown')
    expect((await stopReceiving(other, unavailable)).ok).toBe(false)
    expect((await receiveOnThisDevice(unavailable)).ok).toBe(false)
    expect((await receiveOnThisDevice(panel())).ok).toBe(false)
    expect((await stopReceiving(device('b', ENDPOINT), heldPanel())).ok).toBe(false)
    expect(worker.pushManager.subscribe).not.toHaveBeenCalled()
    expect(operations.map(op => op.name)).toEqual(['WebPushDeviceListQuery'])
  })

  it('matches the saved row again even if a newer registration reuses the endpoint', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    stubWorker(held)
    const operations = stubServer(() => listAnswer([device('new-id', ENDPOINT)]))
    const result = await stopReceiving(device('b', ENDPOINT), heldPanel())
    expect(result.ok).toBe(false)
    expect(held.unsubscribe).not.toHaveBeenCalled()
    expect(operations.map(op => op.name)).toEqual(['WebPushDeviceListQuery'])
  })

  it.each(['startup', 'panel', 'stop'])('tells from the page after a failed server list on %s until the subscription is confirmed', async mode => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    stubWorker(held)
    const delivery = pageDelivery()
    let failing = false
    const operations = stubServer(() => failing
      ? { body: { errors: [{ message: 'cannot read subscriptions' }] } }
      : listAnswer([device('b', ENDPOINT)]))
    const selected = await readPanel()
    expect(selected.browser.kind).toBe('on')
    expect(await delivery.tell()).toBe(false)
    failing = true
    if (mode === 'startup') await forgetDroppedSubscription()
    else if (mode === 'panel') expect((await loadPushDevices()).ok).toBe(false)
    else expect((await stopReceiving(device('b', ENDPOINT), selected)).ok).toBe(false)
    expect(await delivery.tell()).toBe(true)
    await delivery.close()
    failing = false
    expect((await readPanel()).browser.kind).toBe('on')
    expect(await delivery.tell()).toBe(false)
    expect(delivery.shown).toHaveBeenCalledOnce()
    expect(held.unsubscribe).not.toHaveBeenCalled()
    expect(operations.map(op => op.name)).toEqual(Array(3).fill('WebPushDeviceListQuery'))
  })

  it.each(['refused', 'missing'])('leaves a subscription being saved by another tab alone with %s locks', async mode => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    const worker = stubWorker(held)
    let listed = false
    const operations = stubServer(() => listAnswer(listed ? [device('b', ENDPOINT)] : []))
    const unavailable = { request: async () => { throw new DOMException('No access', 'SecurityError') } }
    Object.defineProperty(navigator, 'locks', { configurable: true, value: mode === 'missing' ? undefined : unavailable })
    await forgetDroppedSubscription()
    const view = await readPanel()
    expect(view.browser.kind).toBe('unknown')
    expect(held.unsubscribe).not.toHaveBeenCalled()
    const { tell, shown, close } = pageDelivery()
    expect(await tell()).toBe(true)
    await close()
    listed = true
    expect((await readPanel()).browser.kind).toBe('on')
    expect(await tell()).toBe(false)
    expect(shown).toHaveBeenCalledOnce()
    worker.pushManager.getSubscription.mockResolvedValue(null)
    stubPermission('granted')
    expect((await receiveOnThisDevice(panel())).ok).toBe(false)
    expect(worker.pushManager.subscribe).not.toHaveBeenCalled()
    expect(operations.map(op => op.name)).toEqual(Array(3).fill('WebPushDeviceListQuery'))
  })

  it('keeps the registration and save together when another tab checks dropped subscriptions', async () => {
    stubPermission('granted')
    const locks = browserLocks()
    const request = vi.spyOn(locks, 'request')
    Object.defineProperty(navigator, 'locks', { configurable: true, value: locks })
    const worker = stubWorker(null)
    let finish = () => {}
    let serverHasIt = false
    const operations = stubServer(operation => {
      if (operation.name === 'WebPushDeviceSaveMutation') {
        serverHasIt = true
        return { body: { data: { saveWebPushSubscription: { id: 'b' } } } }
      }
      return listAnswer(serverHasIt ? [device('b', ENDPOINT)] : [])
    })
    worker.pushManager.subscribe.mockImplementationOnce(() => {
      worker.pushManager.getSubscription.mockResolvedValue(worker.made)
      return new Promise(resolve => { finish = () => resolve(worker.made) })
    })
    const saving = receiveOnThisDevice(panel())
    await vi.waitFor(() => expect(worker.pushManager.subscribe).toHaveBeenCalledOnce())
    const startup = forgetDroppedSubscription()
    const opened = loadPushDevices()
    await new Promise(resolve => setTimeout(resolve, 0))
    const during = operations.map(op => op.name)
    finish()
    const [result, , loaded] = await Promise.all([saving, startup, opened])
    expect(result).toEqual({ ok: true, value: 'b' })
    expect(loaded.ok && loaded.value.browser.kind).toBe('on')
    expect(during).toEqual([])
    expect(request).toHaveBeenCalledTimes(3)
    expect(new Set(request.mock.calls.map(([name]) => name)).size).toBe(1)
    expect(operations.map(op => op.name)).toEqual(['WebPushDeviceSaveMutation', 'WebPushDeviceListQuery', 'WebPushDeviceListQuery'])
    expect(worker.made.unsubscribe).not.toHaveBeenCalled()
  })

  it('does not send a new subscription to the next session', async () => {
    stubPermission('granted')
    const worker = stubWorker(null)
    const operations = stubServer(() => listAnswer([]))
    worker.pushManager.subscribe.mockImplementationOnce(async () => {
      bumpSessionEpoch()
      return worker.made
    })
    expect((await receiveOnThisDevice(panel())).ok).toBe(false)
    expect(worker.made.unsubscribe).toHaveBeenCalledOnce()
    expect(operations).toEqual([])
  })

  it('keeps a different workspace out of a pending stop', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    const worker = stubWorker(held)
    const operations = stubServer(() => listAnswer([]))
    worker.pushManager.getSubscription.mockImplementationOnce(async () => {
      workspaceTargets.value = [{ id: 'default', label: 'Default' }, { id: 'b', label: 'B', baseUrl: '/ws/b' }]
      activeWorkspaceId.value = 'b'
      return held
    })
    expect((await stopReceiving(device('b', ENDPOINT), heldPanel())).ok).toBe(false)
    expect(held.unsubscribe).not.toHaveBeenCalled()
    expect(operations).toEqual([])
  })

  it('stops before the server delete when the session changes while unsubscribing', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    stubWorker(held)
    const operations = stubServer(() => listAnswer([device('b', ENDPOINT)]))
    held.unsubscribe.mockImplementationOnce(async () => {
      bumpSessionEpoch()
      return true
    })
    expect((await stopReceiving(device('b', ENDPOINT), heldPanel())).ok).toBe(false)
    expect(held.unsubscribe).toHaveBeenCalledOnce()
    expect(operations.map(op => op.name)).toEqual(['WebPushDeviceListQuery'])
  })
})

describe('the button', () => {
  it('subscribes with the server key and saves the keys the browser gives', async () => {
    stubPermission('granted')
    const worker = stubWorker(null)
    const operations = stubServer((operation) => operation.name === 'WebPushDeviceSaveMutation'
      ? { body: { data: { saveWebPushSubscription: { id: 'new-id' } } } }
      : listAnswer([]))
    expect(await receiveOnThisDevice(panel())).toEqual({ ok: true, value: 'new-id' })
    expect(worker.container.register).toHaveBeenCalledWith('/dashboard/sw.js', { scope: '/dashboard/' })
    expect(worker.pushManager.subscribe).toHaveBeenCalledOnce()
    const options = worker.pushManager.subscribe.mock.calls[0]![0]
    expect(options.userVisibleOnly).toBe(true)
    expect(Array.from(options.applicationServerKey as Uint8Array)).toEqual(Array.from(KEY_BYTES))
    expect(operations.at(-1)).toEqual({
      name: 'WebPushDeviceSaveMutation',
      variables: { auth: 'auth-key', endpoint: ENDPOINT, p256dh: 'p256dh-key' },
    })
  })

  it('lets go of a subscription made for another key before subscribing', async () => {
    stubPermission('granted')
    const old = subscription('https://push.example/old', Uint8Array.from({ length: 65 }, () => 9))
    const worker = stubWorker(old)
    worker.pushManager.getSubscription.mockResolvedValueOnce(old).mockResolvedValue(null)
    stubServer(operation => operation.name === 'WebPushDeviceListQuery'
      ? listAnswer([device('old', old.endpoint)])
      : { body: { data: { saveWebPushSubscription: { id: 'new-id' } } } })
    expect(await receiveOnThisDevice(await readPanel())).toEqual({ ok: true, value: 'new-id' })
    expect(old.unsubscribe).toHaveBeenCalledOnce()
    expect(worker.pushManager.subscribe).toHaveBeenCalledOnce()
  })

  it('replaces a subscription still held for this key with a new endpoint', async () => {
    stubPermission('granted')
    const held = subscription('https://push.example/dead', KEY_BYTES)
    const worker = stubWorker(held)
    worker.pushManager.getSubscription.mockResolvedValueOnce(held).mockResolvedValue(null)
    const operations = stubServer(operation => operation.name === 'WebPushDeviceListQuery'
      ? listAnswer([])
      : { body: { data: { saveWebPushSubscription: { id: 'new-id' } } } })
    expect(await receiveOnThisDevice(await readPanel())).toEqual({ ok: true, value: 'new-id' })
    expect(held.unsubscribe).toHaveBeenCalledOnce()
    expect(worker.pushManager.subscribe).toHaveBeenCalledOnce()
    expect(operations.at(-1)?.variables).toMatchObject({ endpoint: ENDPOINT })
  })

  it('shows why the server refused to save, and lets go of the subscription it made', async () => {
    stubPermission('granted')
    const worker = stubWorker(null)
    stubServer(() => ({ body: { data: null, errors: [{ message: 'a subscription is saved by a person' }] } }))
    expect(await receiveOnThisDevice(panel())).toEqual({ ok: false, error: 'a subscription is saved by a person' })
    expect(worker.made.unsubscribe).toHaveBeenCalledOnce()
  })

  it('waits for a worker still installing, and says when it never installs', async () => {
    stubPermission('granted')
    stubServer(() => ({ body: { data: { saveWebPushSubscription: { id: 'new-id' } } } }))
    const first = installingWorker()
    const worker = stubWorker(null, first.worker)
    const saved = receiveOnThisDevice(panel())
    await vi.waitFor(() => expect(worker.container.register).toHaveBeenCalled())
    expect(worker.pushManager.subscribe).not.toHaveBeenCalled()
    first.settle('activated')
    expect(await saved).toEqual({ ok: true, value: 'new-id' })

    const second = installingWorker()
    const failing = stubWorker(null, second.worker)
    const refused = receiveOnThisDevice(panel())
    await vi.waitFor(() => expect(failing.container.register).toHaveBeenCalled())
    second.settle('redundant')
    expect((await refused).ok).toBe(false)
    expect(failing.pushManager.subscribe).not.toHaveBeenCalled()
  })

  it('answers a key it cannot read instead of throwing', async () => {
    stubPermission('granted')
    const worker = stubWorker(null)
    const result = await receiveOnThisDevice({ ...panel(), key: 'not base64url ***' })
    expect(result.ok).toBe(false)
    expect(worker.pushManager.subscribe).not.toHaveBeenCalled()
  })

  it('subscribes nothing without permission', async () => {
    stubPermission('denied')
    const worker = stubWorker(null)
    const result = await receiveOnThisDevice(panel())
    expect(result.ok).toBe(false)
    expect(worker.container.register).not.toHaveBeenCalled()
  })

  it('stops this browser here and on the server', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    stubWorker(held)
    const operations = stubServer(op => op.name === 'WebPushDeviceListQuery' ? listAnswer([device('b', ENDPOINT)])
      : { body: { data: { deleteWebPushSubscription: true } } })
    expect(await stopReceiving(device('b', ENDPOINT), heldPanel())).toEqual({ ok: true, value: true })
    expect(held.unsubscribe).toHaveBeenCalledOnce()
    expect(operations).toEqual([
      { name: 'WebPushDeviceListQuery', variables: {} },
      { name: 'WebPushDeviceDeleteMutation', variables: { id: 'b' } },
    ])
  })

  it('keeps the server listing this browser while the browser keeps its subscription', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    held.unsubscribe.mockRejectedValueOnce(new Error('the push service is unreachable'))
    stubWorker(held)
    const operations = stubServer(() => listAnswer([device('b', ENDPOINT)]))
    expect(await stopReceiving(device('b', ENDPOINT), heldPanel())).toEqual({ ok: false, error: 'the push service is unreachable' })
    expect(operations.map(op => op.name)).toEqual(['WebPushDeviceListQuery'])
  })

  it('removes another browser on the server and keeps this one subscribed', async () => {
    const held = subscription(ENDPOINT, KEY_BYTES)
    stubWorker(held)
    const operations = stubServer(() => ({ body: { data: { deleteWebPushSubscription: true } } }))
    expect(await stopReceiving(device('a', 'https://push.example/other'), heldPanel())).toEqual({ ok: true, value: true })
    expect(held.unsubscribe).not.toHaveBeenCalled()
    expect(operations).toEqual([{ name: 'WebPushDeviceDeleteMutation', variables: { id: 'a' } }])
  })
})
