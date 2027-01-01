/** The active workspace's latest observation of the server's boot. */
import { computed, signal } from '@preact/signals-react'
import { currentSessionEpoch, sessionEpoch } from './auth'
import type { ServerBoot } from './server-readiness'

export {
  SERVER_BOOT_STEPS,
  SERVER_BOOTING_CODE,
  SERVER_BOOTING_MESSAGE,
  decodeBootingRefusal,
  decodeReadiness,
  isServerAway,
  type ServerBoot,
  type ServerBootStep,
} from './server-readiness'

function sameBoot(a: ServerBoot, b: ServerBoot): boolean {
  if (a.kind !== b.kind) return false
  if (a.kind === 'booting' && b.kind === 'booting') return a.step === b.step
  if (a.kind === 'unreachable' && b.kind === 'unreachable') return a.reason === b.reason
  return true
}

const bootObservation = signal<{ readonly epoch: number; readonly boot: ServerBoot } | null>(null)

export const serverBoot = computed<ServerBoot | null>(() => {
  const epoch = sessionEpoch.value
  const observation = bootObservation.value
  return observation?.epoch === epoch ? observation.boot : null
})

/** Record what the server said. An answer equal to the last one changes nothing on screen. */
export function setServerBoot(next: ServerBoot): void {
  const current = serverBoot.peek()
  if (current === null || !sameBoot(current, next)) {
    bootObservation.value = { epoch: currentSessionEpoch(), boot: next }
  }
}
