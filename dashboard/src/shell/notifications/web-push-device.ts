/**
 * This browser's Web Push subscription and the server's list of them
 * (docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md
 * section 3.7).
 *
 * The server drops a subscription without telling the browser: deleted from
 * another device, answered 404 or 410, made for an older key, or saved by an
 * account that lost its role. So the page compares the two when it opens and
 * when the panel reads the list, and lets go of a subscription the server no
 * longer has. It never saves one on its own: only the button does, so a
 * subscription deleted from another device does not come back.
 */

import { commitMutation, graphql } from 'relay-runtime'
import type { WebPushDeviceDeleteMutation } from '../../__generated__/WebPushDeviceDeleteMutation.graphql'
import type { WebPushDeviceListQuery, WebPushDeviceListQuery$data } from '../../__generated__/WebPushDeviceListQuery.graphql'
import type { WebPushDeviceSaveMutation } from '../../__generated__/WebPushDeviceSaveMutation.graphql'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { fetchRelaySnapshot, getRelayEnvironment } from '../../core/relay-environment'
import type { BilingualCopy } from '../../lib/copy'
import { err, ok, type Result } from '../../lib/result'
import { inBrowserOrder } from './browser-order'
import { dashboardWorkerRegistration, heldPushSubscription, recordPushCheck, requestPushPermission, workspaceReceivesPush } from './push'
import { DASHBOARD_WORKER_SCOPE, DASHBOARD_WORKER_URL } from './wait-notice'

const listQuery = graphql`
  query WebPushDeviceListQuery {
    webPushKey
    webPushSubscriptions {
      id
      origin
      account
      savedAt
      endpointDigest
    }
  }
`

const saveMutation = graphql`
  mutation WebPushDeviceSaveMutation($auth: String!, $endpoint: String!, $p256dh: String!) {
    saveWebPushSubscription(auth: $auth, endpoint: $endpoint, p256dh: $p256dh) {
      id
    }
  }
`

const deleteMutation = graphql`
  mutation WebPushDeviceDeleteMutation($id: String!) {
    deleteWebPushSubscription(id: $id)
  }
`

export type PushDevice = WebPushDeviceListQuery$data['webPushSubscriptions'][number]

// Keep dashboard copy until render. A server or browser error is already text.
export type PushDeviceError = BilingualCopy | string

/** Why the list is not there: a server that has no such list, or a read that failed. */
export type PushDevicesMissing =
  | { readonly kind: 'absent' }
  | { readonly kind: 'failed'; readonly message: string }

type BrowserDevice =
  | { readonly kind: 'on'; readonly device: PushDevice }
  | { readonly kind: 'off' }
  | { readonly kind: 'cannot_register'; readonly message: BilingualCopy }
  | { readonly kind: 'unknown'; readonly message: BilingualCopy }

export interface PushDevices {
  readonly epoch: number
  /** The server's public key: the browser's `applicationServerKey`. */
  readonly key: string
  readonly devices: readonly PushDevice[]
  readonly browser: BrowserDevice
}

/** Why this browser cannot receive a push with the dashboard closed. */
export type PushUnavailable = 'insecure-origin' | 'no-service-worker' | 'no-push'

export function pushUnavailable(): PushUnavailable | null {
  if (!globalThis.isSecureContext) return 'insecure-origin'
  if (!('serviceWorker' in navigator)) return 'no-service-worker'
  if (!('PushManager' in globalThis)) return 'no-push'
  return null
}

// The root worker has one subscription for the whole origin. Starting an
// automatic comparison in the middle of a save would remove that subscription.
const DEVICE_LOCK = 'masc.web-push.subscription'

const LOCK_UNAVAILABLE: BilingualCopy = {
  ko: '탭 사이에서 기기 등록 순서를 확인할 수 없습니다. 다른 탭의 구독을 보호하기 위해 새 등록과 자동 해제를 멈췄습니다.',
  en: 'This browser cannot coordinate tabs. New subscriptions and automatic removal are paused to protect changes in other tabs.',
}

function forCurrentServer(epoch: number): boolean {
  return isEpochCurrent(epoch) && workspaceReceivesPush()
}

const DEVICE_CHANGED: BilingualCopy = {
  ko: '계정이나 기기 구독이 바뀌었습니다. 새 목록에서 다시 선택하세요.',
  en: 'The account or subscription changed. Choose the device again in the updated list.',
}

type SubscriptionRead = Result<PushSubscription | null, BilingualCopy>

async function currentSubscription(): Promise<SubscriptionRead> {
  try {
    const registration = await dashboardWorkerRegistration()
    return ok(registration === null ? null : await heldPushSubscription(registration))
  } catch {
    return err({ ko: '이 브라우저의 구독을 읽지 못했습니다.', en: 'Could not read this browser’s subscription.' })
  }
}

const HEX_RADIX = 16
const BYTE_HEX_DIGITS = 2

/** SHA-256 of the endpoint in lowercase hex, as the server's `endpointDigest`. */
async function endpointDigest(endpoint: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(endpoint))
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(HEX_RADIX).padStart(BYTE_HEX_DIGITS, '0')).join('')
}

// A decision to unsubscribe must see a new read, even if another view is
// still fetching an older list. Keep accounts and endpoint digests out of the cache.
async function freshDevices(epoch: number, signal?: AbortSignal) {
  const result = await fetchRelaySnapshot<WebPushDeviceListQuery>(listQuery, {}, {
    signal, noStore: true, timeoutMs: DEFAULT_GET_TIMEOUT_MS,
  })
  // A browser can still hold a subscription the server has dropped. Until
  // a matching row is confirmed, a failed list must not silence this page.
  if (!result.ok && !signal?.aborted && forCurrentServer(epoch)) recordPushCheck(epoch, false)
  return result
}

/**
 * Reads the server's list and lets go of this browser's subscription when the
 * server no longer has it. A list that cannot be read changes nothing.
 */
export async function loadPushDevices(signal?: AbortSignal): Promise<Result<PushDevices, PushDevicesMissing>> {
  const epoch = currentSessionEpoch()
  return inBrowserOrder(DEVICE_LOCK, async scope => {
    if (!forCurrentServer(epoch) || signal?.aborted) return err({ kind: 'absent' } as const)
    return readDevices(epoch, await currentSubscription(), scope, signal)
  })
}

async function readDevices(
  epoch: number, held: SubscriptionRead, scope: 'origin' | 'local', signal?: AbortSignal,
): Promise<Result<PushDevices, PushDevicesMissing>> {
  // The browser was read before the list. A later subscription could not
  // have appeared in that list, so only the original one can be removed.
  const active = () => forCurrentServer(epoch) && !signal?.aborted
  if (!active()) return err({ kind: 'absent' })
  const result = await freshDevices(epoch, signal)
  if (!active()) return err({ kind: 'absent' })
  if (!result.ok) {
    // The multi-account account server serves the dashboard but no GraphQL.
    return err(result.error.kind === 'not_found' ? { kind: 'absent' } : { kind: 'failed', message: result.error.message })
  }
  const { webPushKey: key, webPushSubscriptions: devices } = result.value
  const view = (browser: BrowserDevice) => {
    if (browser.kind === 'on') recordPushCheck(epoch, true)
    else if (browser.kind === 'unknown') recordPushCheck(epoch, false)
    return ok({ epoch, key, devices, browser })
  }
  if (!held.ok) return view({ kind: 'unknown', message: held.error })
  const subscription = held.value
  if (subscription === null) return view(scope === 'origin'
    ? { kind: 'off' }
    : { kind: 'cannot_register', message: LOCK_UNAVAILABLE })
  try {
    const digest = await endpointDigest(subscription.endpoint)
    if (!active()) return err({ kind: 'absent' })
    const device = devices.find(row => row.endpointDigest === digest)
    if (device && madeForKey(subscription, key) !== false) return view({ kind: 'on', device })
    if (scope === 'local') return view({ kind: 'unknown', message: LOCK_UNAVAILABLE })
    await subscription.unsubscribe()
    if (!active()) return err({ kind: 'absent' })
    return view({ kind: 'off' })
  } catch {
    return view({ kind: 'unknown', message: {
      ko: '이 기기의 구독을 확인하지 못했습니다. 목록을 다시 열어 주세요.',
      en: 'Could not check this subscription. Reopen the device list.',
    } })
  }
}

const BASE64_BLOCK = 4

/** The key as bytes: the server writes it in base64url without padding. */
function keyBytes(key: string): Uint8Array<ArrayBuffer> {
  const base64 = key.replaceAll('-', '+').replaceAll('_', '/')
  const padded = base64.padEnd(Math.ceil(base64.length / BASE64_BLOCK) * BASE64_BLOCK, '=')
  return Uint8Array.from(atob(padded), (char) => char.charCodeAt(0))
}

function sameBytes(left: ArrayBuffer | null, right: Uint8Array): boolean {
  if (left === null || left.byteLength !== right.byteLength) return false
  const bytes = new Uint8Array(left)
  return bytes.every((byte, index) => byte === right[index])
}

/** Whether the subscription was made for `key`, or null when either key
 *  cannot be read: an unknown key is no reason to let a subscription go. */
function madeForKey(subscription: PushSubscription, key: string): boolean | null {
  let held: ArrayBuffer | null
  let bytes: Uint8Array
  try {
    // Older browsers give no `options`.
    held = subscription.options.applicationServerKey
    bytes = keyBytes(key)
  } catch {
    return null
  }
  return held === null ? null : sameBytes(held, bytes)
}

/** Resolves when the registration's worker is active: a push subscription
 *  needs one, and `register` resolves before it is. */
function whenActive(registration: ServiceWorkerRegistration): Promise<void> {
  if (registration.active !== null) return Promise.resolve()
  const worker = registration.installing ?? registration.waiting
  if (worker === null) return Promise.reject(new Error('the service worker did not install'))
  return new Promise((resolve, reject) => {
    worker.addEventListener('statechange', () => {
      if (worker.state === 'activated') resolve()
      else if (worker.state === 'redundant') reject(new Error('the service worker did not install'))
    })
  })
}

function errorText(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}

function save(subscription: PushSubscription): Promise<Result<string, PushDeviceError>> {
  const { endpoint, keys } = subscription.toJSON()
  const p256dh = keys?.['p256dh']
  const auth = keys?.['auth']
  if (endpoint === undefined || p256dh === undefined || auth === undefined) {
    return Promise.resolve(err({
      ko: '브라우저가 구독 키를 주지 않았습니다.',
      en: 'The browser did not provide the subscription keys.',
    }))
  }
  return new Promise((resolve) => {
    commitMutation<WebPushDeviceSaveMutation>(getRelayEnvironment(), {
      mutation: saveMutation,
      variables: { auth, endpoint, p256dh },
      cacheConfig: { metadata: { timeoutMs: DEFAULT_POST_TIMEOUT_MS } },
      onCompleted(data, errors) {
        const refusal = errors?.[0]?.message
        resolve(refusal === undefined ? ok(data.saveWebPushSubscription.id) : err(refusal))
      },
      onError(error) { resolve(err(errorText(error))) },
    })
  })
}

/** Lets go of this browser's subscription when the server no longer has it,
 *  reading the list only when there is a subscription to compare. Only the
 *  server at this origin's root holds it: another workspace's list would
 *  not name it. */
export async function forgetDroppedSubscription(): Promise<void> {
  const epoch = currentSessionEpoch()
  if (!workspaceReceivesPush()) return
  await inBrowserOrder(DEVICE_LOCK, async scope => {
    if (!forCurrentServer(epoch)) return
    const held = await currentSubscription()
    if (!held.ok) recordPushCheck(epoch, false)
    else if (held.value !== null) await readDevices(epoch, held, scope)
  })
}

/**
 * Subscribes this browser and saves it on the server. Runs from the button's
 * click: Safari counts only what follows a click as the person's request, so
 * the key is read before and nothing is fetched first.
 */
export async function receiveOnThisDevice({ epoch, key, browser }: PushDevices): Promise<Result<string, PushDeviceError>> {
  if (!forCurrentServer(epoch) || browser.kind !== 'off') return err(DEVICE_CHANGED)
  const permission = await requestPushPermission()
  if (!forCurrentServer(epoch)) return err(DEVICE_CHANGED)
  if (permission !== 'granted') return err({
    ko: '브라우저 알림 권한이 없습니다. 사이트 설정에서 허용하세요.',
    en: 'Allow notifications in your browser’s site settings.',
  })
  try {
    const applicationServerKey = keyBytes(key)
    const registration = await navigator.serviceWorker.register(DASHBOARD_WORKER_URL, { scope: DASHBOARD_WORKER_SCOPE })
    await whenActive(registration)
    return await inBrowserOrder(DEVICE_LOCK, async scope => {
      if (scope === 'local') return err(LOCK_UNAVAILABLE)
      if (!forCurrentServer(epoch)) return err(DEVICE_CHANGED)
      // readDevices already removed obsolete subscriptions. A new one
      // belongs to whoever registered after this panel was drawn.
      const held = await registration.pushManager.getSubscription()
      if (!forCurrentServer(epoch) || held !== null) return err(DEVICE_CHANGED)
      const subscription = await registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey })
      const saved = forCurrentServer(epoch) ? await save(subscription) : err(DEVICE_CHANGED)
      recordPushCheck(epoch, saved.ok)
      if (!saved.ok) await subscription.unsubscribe()
      return forCurrentServer(epoch) ? saved : err(DEVICE_CHANGED)
    })
  } catch (error) {
    return err(errorText(error))
  }
}

function forget(id: string): Promise<Result<boolean, string>> {
  return new Promise((resolve) => {
    commitMutation<WebPushDeviceDeleteMutation>(getRelayEnvironment(), {
      mutation: deleteMutation,
      variables: { id },
      cacheConfig: { metadata: { timeoutMs: DEFAULT_POST_TIMEOUT_MS } },
      onCompleted(data, errors) {
        const refusal = errors?.[0]?.message
        resolve(refusal === undefined ? ok(data.deleteWebPushSubscription) : err(refusal))
      },
      onError(error) { resolve(err(errorText(error))) },
    })
  })
}

/** Removes a saved subscription from the server; for this browser's own, the
 *  browser lets go of it too. */
export async function stopReceiving(device: PushDevice, { epoch, browser }: PushDevices): Promise<Result<boolean, PushDeviceError>> {
  return inBrowserOrder(DEVICE_LOCK, async () => {
    if (!forCurrentServer(epoch)) return err(DEVICE_CHANGED)
    if (browser.kind === 'unknown') return err(browser.message)
    if (browser.kind === 'on' && device.id === browser.device.id) {
      const held = await currentSubscription()
      if (!held.ok) return err(held.error)
      if (held.value === null) return err(DEVICE_CHANGED)
      try {
        const digest = await endpointDigest(held.value.endpoint)
        if (!forCurrentServer(epoch) || digest !== browser.device.endpointDigest) return err(DEVICE_CHANGED)
        // Re-saving even the same endpoint replaces the server row.
        const latest = await freshDevices(epoch)
        if (!latest.ok) return err(latest.error.message)
        const selected = latest.value.webPushSubscriptions.some(row => row.id === device.id && row.endpointDigest === digest)
        if (!forCurrentServer(epoch) || !selected) return err(DEVICE_CHANGED)
        await held.value.unsubscribe()
      } catch (error) {
        return err(errorText(error))
      }
    }
    if (!forCurrentServer(epoch)) return err(DEVICE_CHANGED)
    const result = await forget(device.id)
    return forCurrentServer(epoch) ? result : err(DEVICE_CHANGED)
  })
}
