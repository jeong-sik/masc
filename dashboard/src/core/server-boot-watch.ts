/**
 * Asks the server how its start is going, only while something says it is not
 * serving: a `server_booting` refusal, a dropped observer stream, or a session
 * that could not be read. A server that serves is not asked again.
 */

import { effect } from '@preact/signals'
import { authSession } from './auth'
import { observerConnected } from './observer'
import { decodeReadiness, serverBoot, setServerBoot, type ServerBoot } from './server-boot'

/** The server's own `Retry-After` on a start refusal is one second. */
export const SERVER_BOOT_POLL_MS = 1_000

/** One probe is given this long before the server counts as unreachable. */
export const SERVER_BOOT_PROBE_TIMEOUT_MS = 3_000

const READINESS_PATH = '/health/ready'

export async function probeServerBoot(fetchImpl: typeof fetch = globalThis.fetch): Promise<ServerBoot> {
  try {
    const response = await fetchImpl(READINESS_PATH, {
      method: 'GET',
      cache: 'no-store',
      credentials: 'same-origin',
      headers: { Accept: 'application/json' },
      signal: AbortSignal.timeout(SERVER_BOOT_PROBE_TIMEOUT_MS),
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

let looping = false

/** Probe until the server serves. `degraded` is an answer to stop on: the server will not change it by waiting. */
async function followServerBoot(): Promise<void> {
  if (looping) return
  looping = true
  try {
    for (;;) {
      const next = await probeServerBoot()
      setServerBoot(next)
      if (next.kind === 'serving' || next.kind === 'degraded') return
      await new Promise<void>((resolve) => setTimeout(resolve, SERVER_BOOT_POLL_MS))
    }
  } finally {
    looping = false
  }
}

/** Start watching. The returned function stops the signal subscriptions; a probe already out finishes. */
export function startServerBootWatch(): () => void {
  let wasConnected = false
  return effect(() => {
    const boot = serverBoot.value
    const connected = observerConnected.value
    const session = authSession.value
    const streamDropped = wasConnected && !connected
    wasConnected = connected
    if (boot.kind !== 'serving' || streamDropped || session.kind === 'unavailable') {
      void followServerBoot()
    }
  })
}
