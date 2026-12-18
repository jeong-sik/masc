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
import { fetchRelayQuery, getRelayEnvironment } from '../../core/relay-environment'
import { err, ok, type Result } from '../../lib/result'
import { dashboardWorkerRegistration, heldPushSubscription, requestPushPermission, workspaceReceivesPush } from './push'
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

/** Why the list is not there: a server that has no such list, or a read that failed. */
export type PushDevicesMissing =
  | { readonly kind: 'absent' }
  | { readonly kind: 'failed'; readonly message: string }

export interface PushDevices {
  /** The server's public key: the browser's `applicationServerKey`. */
  readonly key: string
  readonly devices: readonly PushDevice[]
  /** The saved subscription of this browser, when the server has it. */
  readonly thisDevice: PushDevice | null
}

/** Why this browser cannot receive a push with the dashboard closed. */
export type PushUnavailable = 'insecure-origin' | 'no-service-worker' | 'no-push'

export function pushUnavailable(): PushUnavailable | null {
  if (!globalThis.isSecureContext) return 'insecure-origin'
  if (!('serviceWorker' in navigator)) return 'no-service-worker'
  if (!('PushManager' in globalThis)) return 'no-push'
  return null
}

async function currentSubscription(): Promise<PushSubscription | null> {
  const registration = await dashboardWorkerRegistration()
  return registration === null ? null : heldPushSubscription(registration)
}

const HEX_RADIX = 16
const BYTE_HEX_DIGITS = 2

/** SHA-256 of the endpoint in lowercase hex, as the server's `endpointDigest`. */
async function endpointDigest(endpoint: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(endpoint))
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(HEX_RADIX).padStart(BYTE_HEX_DIGITS, '0')).join('')
}

/**
 * Reads the server's list and lets go of this browser's subscription when the
 * server no longer has it. A list that cannot be read changes nothing.
 */
export async function loadPushDevices(signal?: AbortSignal): Promise<Result<PushDevices, PushDevicesMissing>> {
  // Read before the list: a subscription another tab makes while the list is
  // on its way cannot be in it, and must not be let go for that.
  const subscription = await currentSubscription()
  const result = await fetchRelayQuery<WebPushDeviceListQuery>(listQuery, {}, {
    signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS,
  })
  if (!result.ok) {
    // The multi-account account server serves the dashboard but no GraphQL.
    return err(result.error.kind === 'not_found' ? { kind: 'absent' } : { kind: 'failed', message: result.error.message })
  }
  const { webPushKey: key, webPushSubscriptions: devices } = result.value
  if (subscription === null) return ok({ key, devices, thisDevice: null })
  const digest = await endpointDigest(subscription.endpoint)
  const listed = devices.find((device) => device.endpointDigest === digest) ?? null
  // A subscription made for an older key is dropped by the server at its next
  // push, which then never arrives.
  const thisDevice = listed !== null && madeForKey(subscription, key) !== false ? listed : null
  if (thisDevice === null) {
    try {
      await subscription.unsubscribe()
    } catch {
      // The browser keeps it; the next read tries again.
    }
  }
  return ok({ key, devices, thisDevice })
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

function save(subscription: PushSubscription): Promise<Result<string, string>> {
  const { endpoint, keys } = subscription.toJSON()
  const p256dh = keys?.['p256dh']
  const auth = keys?.['auth']
  if (endpoint === undefined || p256dh === undefined || auth === undefined) {
    return Promise.resolve(err('브라우저가 구독 키를 주지 않았습니다.'))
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
  if (!workspaceReceivesPush() || (await currentSubscription()) === null) return
  await loadPushDevices()
}

/**
 * Subscribes this browser and saves it on the server. Runs from the button's
 * click: Safari counts only what follows a click as the person's request, so
 * the key is read before and nothing is fetched first.
 */
export async function receiveOnThisDevice(key: string): Promise<Result<string, string>> {
  const permission = await requestPushPermission()
  if (permission !== 'granted') return err('브라우저 알림 권한이 없습니다. 사이트 설정에서 허용하세요.')
  try {
    const applicationServerKey = keyBytes(key)
    const registration = await navigator.serviceWorker.register(DASHBOARD_WORKER_URL, { scope: DASHBOARD_WORKER_SCOPE })
    await whenActive(registration)
    // The button shows only while the server does not list this browser, so a
    // subscription still held is dead or was never saved: a new endpoint
    // replaces it. One made for another key would also make `subscribe` fail.
    const held = await heldPushSubscription(registration)
    if (held !== null) await held.unsubscribe()
    const subscription = await registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey })
    const saved = await save(subscription)
    // Unsaved, it brings no push, and the page would stay quiet for it.
    if (!saved.ok) await subscription.unsubscribe().catch(() => false)
    return saved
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
export async function stopReceiving(device: PushDevice, isThisDevice: boolean): Promise<Result<boolean, string>> {
  if (isThisDevice) {
    const subscription = await currentSubscription()
    try {
      await subscription?.unsubscribe()
    } catch (error) {
      return err(errorText(error))
    }
  }
  return forget(device.id)
}
