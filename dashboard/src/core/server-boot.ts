/**
 * What the server says about its own start.
 *
 * Two answers carry it, and both decode here so a screen never reads a wire
 * word itself:
 *
 * - `GET /health/ready` (no credential): the account server returns `{ready}`;
 *   the engine adds `phase` and, while booting, `step`. `503` while
 *   the server is not ready, `200` once it serves. `phase` is `blocking`,
 *   `lazy`, `ready` or `degraded`.
 * - any other route while the server has not published its state: `503` with
 *   the `server_booting` refusal `{error, code, step}`.
 *
 * `step` is one word of the server's closed boot-step list. A word this
 * bundle does not know decodes to `null`: the screen says the server is
 * starting and names no step, rather than guessing one.
 */

import { computed, signal } from '@preact/signals-react'
import { currentSessionEpoch, sessionEpoch } from './auth'
import { isRecord } from '../lib/type-guards'

/** The server's boot steps in boot order (`Startup_progress.step_to_string`). */
export const SERVER_BOOT_STEPS = [
  'initializing',
  'restoring_records',
  'creating_server_state',
  'installing_keeper_owners',
  'restoring_shutdown_fences',
  'reconciling_keeper_stores',
  'recovering_transcript_tails',
  'closing_open_turns',
  'removing_unnamed_evidence',
  'starting_executors',
  'settling_restarts',
  'activating_owner_state',
  'starting_keeper_loops',
] as const

export type ServerBootStep = (typeof SERVER_BOOT_STEPS)[number]

/** The `code` of the server's refusal while it starts (`Server_refusal.Code` `server_booting`). */
export const SERVER_BOOTING_CODE = 'server_booting'

/** What an API error says while the server starts. */
export const SERVER_BOOTING_MESSAGE = '서버가 시작 중입니다'

export type ServerBoot =
  /** The readiness probe reported that the server is ready. */
  | { readonly kind: 'serving' }
  /** The account server cannot serve yet and gives no reason. */
  | { readonly kind: 'not_ready' }
  /** Not ready: the server is working through its boot steps. */
  | { readonly kind: 'booting'; readonly step: ServerBootStep | null }
  /** Serving, with background start work still pending (`phase: lazy`). */
  | { readonly kind: 'settling' }
  /** Serving, but a start task failed (`phase: degraded`). */
  | { readonly kind: 'degraded' }
  /** The readiness probe got no usable answer. */
  | { readonly kind: 'unreachable'; readonly reason: string }

function decodeStep(value: unknown): ServerBootStep | null {
  return SERVER_BOOT_STEPS.find((step) => step === value) ?? null
}

/** The boot state a `/health/ready` answer means. */
export function decodeReadiness(status: number, body: unknown): ServerBoot {
  if (!isRecord(body) || typeof body.ready !== 'boolean') {
    return { kind: 'unreachable', reason: `GET /health/ready answered ${status} without a readiness body` }
  }
  if (!body.ready) {
    if (status !== 503) {
      return { kind: 'unreachable', reason: `GET /health/ready answered ${status} for a server that is not ready` }
    }
    if (body.phase === undefined && body.step === undefined) return { kind: 'not_ready' }
    return { kind: 'booting', step: decodeStep(body.step) }
  }
  if (status !== 200) {
    return { kind: 'unreachable', reason: `GET /health/ready answered ${status} for a server that is ready` }
  }
  if (body.phase === undefined && body.step === undefined) return { kind: 'serving' }
  switch (body.phase) {
    case 'ready': return { kind: 'serving' }
    case 'lazy': return { kind: 'settling' }
    case 'degraded': return { kind: 'degraded' }
    default: return { kind: 'unreachable', reason: 'GET /health/ready named a phase this dashboard does not know' }
  }
}

/** The boot state of a `server_booting` refusal; `null` for any other answer. */
export function decodeBootingRefusal(status: number, body: unknown): ServerBoot | null {
  if (status !== 503 || !isRecord(body) || body.code !== SERVER_BOOTING_CODE) return null
  return { kind: 'booting', step: decodeStep(body.step) }
}

function sameBoot(a: ServerBoot, b: ServerBoot): boolean {
  if (a.kind !== b.kind) return false
  if (a.kind === 'booting' && b.kind === 'booting') return a.step === b.step
  if (a.kind === 'unreachable' && b.kind === 'unreachable') return a.reason === b.reason
  return true
}

/** Whether the server can bring nothing now. */
export function isServerAway(boot: ServerBoot | null): boolean {
  switch (boot?.kind) {
    case 'unreachable':
    case 'not_ready':
    case 'booting':
      return true
    case 'serving':
    case 'settling':
    case 'degraded':
    case undefined:
      return false
  }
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
