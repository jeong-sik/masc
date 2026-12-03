/** Track readiness probes for the selected workspace and the mounted shell. */
import { effect } from '@preact/signals'
import { authSession, currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl, sessionEpoch } from './auth'
import { observerConnected } from './observer'
import { decodeReadiness, serverBoot, setServerBoot, type ServerBoot } from './server-boot'

/** The server's own Retry-After on a start refusal is one second. */
export const SERVER_BOOT_POLL_MS = 1_000
export const SERVER_BOOT_PROBE_TIMEOUT_MS = 3_000

const READINESS_PATH = '/health/ready'

export async function probeServerBoot(
  fetchImpl: typeof fetch = globalThis.fetch,
  lifecycle?: AbortSignal,
): Promise<ServerBoot> {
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
    return decodeReadiness(response.status, body)
  } catch (cause) {
    return {
      kind: 'unreachable',
      reason: cause instanceof Error ? cause.message : String(cause),
    }
  }
}

export function startServerBootWatch(): () => void {
  let wasConnected = false
  let epoch = currentSessionEpoch()
  let request: AbortController | undefined
  let timer: ReturnType<typeof setTimeout> | undefined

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
    void probeServerBoot(globalThis.fetch, controller.signal).then((next) => {
      if (controller.signal.aborted || !isEpochCurrent(requestEpoch)) return
      setServerBoot(next)
      if (request !== controller) return
      request = undefined
      if (next.kind === 'serving' || next.kind === 'degraded') return
      timer = setTimeout(() => {
        timer = undefined
        probe()
      }, SERVER_BOOT_POLL_MS)
    })
  }

  const unsubscribe = effect(() => {
    const currentEpoch = sessionEpoch.value
    const boot = serverBoot.value
    const connected = observerConnected.value
    const session = authSession.value
    const changedEpoch = currentEpoch !== epoch
    const streamDropped = wasConnected && !connected
    epoch = currentEpoch
    wasConnected = connected
    if (changedEpoch) cancel()
    if (changedEpoch || streamDropped || (boot !== null && boot.kind !== 'serving') || session.kind === 'unavailable') {
      probe()
    }
  })
  return () => {
    unsubscribe()
    cancel()
  }
}
