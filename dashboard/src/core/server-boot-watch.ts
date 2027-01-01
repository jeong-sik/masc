/** Track readiness probes for the selected workspace and the mounted shell. */
import { effect, signal, type ReadonlySignal } from '@preact/signals-react'
import { authSession, currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl, sessionEpoch } from './auth'
import { observerConnected, observerStreamLost } from './observer'
import { decodeReadiness, serverBoot, setServerBoot, type ServerBoot } from './server-boot'
import { READINESS_PATH, SERVER_BOOT_PROBE_TIMEOUT_MS } from './server-readiness'

export { SERVER_BOOT_PROBE_TIMEOUT_MS }

/** Minimum wait before an automatic readiness retry. */
export const SERVER_BOOT_POLL_MS = 1_000

const MAX_TIMEOUT_MS = 2 ** 31 - 1

function readNavigatorOnline(): boolean {
  return typeof navigator === 'undefined' || typeof navigator.onLine !== 'boolean'
    ? true
    : navigator.onLine
}

const browserOnlineSignal = signal<boolean>(readNavigatorOnline())

/**
 * Advisory browser network connectivity hint driven by `navigator.onLine` and
 * `online`/`offline` events. Never suppresses `/health/ready` probes (loopback
 * `localhost`/`127.0.0.1` servers remain reachable even when `navigator.onLine`
 * is false).
 */
export const browserOnline: ReadonlySignal<boolean> = browserOnlineSignal

export function syncBrowserOnline(): boolean {
  const online = readNavigatorOnline()
  browserOnlineSignal.value = online
  return online
}

type ServerBootProbe = { boot: ServerBoot; retryAfterMs?: number }

function retryAfterMs(header: string | null): number | undefined {
  const value = header?.trim()
  if (!value) return undefined
  if (/^\d+$/.test(value)) {
    const delay = Number(value) * 1_000
    return Number.isSafeInteger(delay) ? delay : undefined
  }
  const deadline = Date.parse(value)
  if (!Number.isFinite(deadline) || new Date(deadline).toUTCString() !== value) return undefined
  return Math.max(0, deadline - Date.now())
}

export async function probeServerBoot(
  fetchImpl: typeof fetch = globalThis.fetch,
  lifecycle?: AbortSignal,
): Promise<ServerBootProbe> {
  try {
    const timeout = AbortSignal.timeout(SERVER_BOOT_PROBE_TIMEOUT_MS)
    const response = await fetchImpl(resolveWorkspaceUrl(READINESS_PATH), {
      method: 'GET',
      cache: 'no-store',
      credentials: 'same-origin',
      headers: { Accept: 'application/json' },
      signal: lifecycle ? AbortSignal.any([lifecycle, timeout]) : timeout,
    })
    const body: unknown = await response.json().catch(() => null)
    const boot = decodeReadiness(response.status, body)
    if (response.status === 429 || boot.kind === 'booting' || boot.kind === 'not_ready') {
      const delay = retryAfterMs(response.headers.get('Retry-After'))
      if (delay !== undefined) return { boot, retryAfterMs: delay }
    }
    return { boot }
  } catch (cause) {
    return {
      boot: {
        kind: 'unreachable',
        reason: cause instanceof Error ? cause.message : String(cause),
      },
    }
  }
}

/** Asks the server now whether it is there, after something that should have come from it did not. */
export async function askServerBoot(): Promise<ServerBoot> {
  const epoch = currentSessionEpoch()
  const { boot } = await probeServerBoot()
  if (isEpochCurrent(epoch)) setServerBoot(boot)
  return boot
}

export function startServerBootWatch(): () => void {
  let wasConnected = false
  let epoch = currentSessionEpoch()
  let request: AbortController | undefined
  let timer: ReturnType<typeof setTimeout> | undefined

  syncBrowserOnline()

  const cancel = () => {
    request?.abort()
    request = undefined
    clearTimeout(timer)
    timer = undefined
  }

  const probe = () => {
    if (request || timer !== undefined) return
    const requestEpoch = currentSessionEpoch()
    const controller = new AbortController()
    request = controller
    void probeServerBoot(globalThis.fetch, controller.signal).then(({ boot, retryAfterMs }) => {
      if (controller.signal.aborted || !isEpochCurrent(requestEpoch)) return
      setServerBoot(boot)
      if (request !== controller) return
      request = undefined
      if (boot.kind === 'serving' || boot.kind === 'degraded') return
      scheduleProbe(Math.max(SERVER_BOOT_POLL_MS, retryAfterMs ?? SERVER_BOOT_POLL_MS))
    })
  }

  const scheduleProbe = (delayMs: number) => {
    const intervalMs = Math.min(delayMs, MAX_TIMEOUT_MS)
    timer = setTimeout(() => {
      timer = undefined
      if (intervalMs < delayMs) scheduleProbe(delayMs - intervalMs)
      else probe()
    }, intervalMs)
  }

  const onOffline = () => {
    // Advisory only: do not cancel readiness probes or override a serving local server.
    browserOnlineSignal.value = false
  }

  const onOnline = () => {
    browserOnlineSignal.value = true
    // Cancel any pending backoff delay so recovery probes `/health/ready` immediately.
    if (timer !== undefined) {
      clearTimeout(timer)
      timer = undefined
    }
    probe()
  }

  const hasWindowEvents =
    typeof window !== 'undefined'
    && typeof window.addEventListener === 'function'
    && typeof window.removeEventListener === 'function'
  if (hasWindowEvents) {
    window.addEventListener('offline', onOffline)
    window.addEventListener('online', onOnline)
  }

  const unsubscribe = effect(() => {
    const currentEpoch = sessionEpoch.value
    const boot = serverBoot.value
    const connected = observerConnected.value
    const session = authSession.value
    const changedEpoch = currentEpoch !== epoch
    const streamDropped = wasConnected && observerStreamLost.value
    epoch = currentEpoch
    wasConnected = connected
    if (changedEpoch) cancel()
    if (changedEpoch || streamDropped || (boot !== null && boot.kind !== 'serving') || session.kind === 'unavailable') {
      probe()
    }
  })
  return () => {
    if (hasWindowEvents) {
      window.removeEventListener('offline', onOffline)
      window.removeEventListener('online', onOnline)
    }
    unsubscribe()
    cancel()
  }
}
