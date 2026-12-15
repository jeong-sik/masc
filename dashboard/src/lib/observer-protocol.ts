export const OBSERVER_INSTANCE_HEADER = 'x-masc-sse-instance-id'
export const OBSERVER_IDLE_TIMEOUT_HEADER = 'x-masc-sse-idle-timeout-ms'
export const OBSERVER_LAST_EVENT_ID_HEADER = 'last-event-id'

export function readObserverIdleTimeout(headers: Headers): number | undefined {
  const value = headers.get(OBSERVER_IDLE_TIMEOUT_HEADER)
  if (value === null || !/^[1-9][0-9]*$/.test(value)) return undefined
  const ms = Number(value)
  return Number.isSafeInteger(ms) && ms <= 2_147_483_647 ? ms : undefined
}

// The server accepts HTTP token characters for observer instance identities.
const HTTP_TOKEN = /^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/

export function isObserverInstance(value: string | null): value is string {
  return value !== null && HTTP_TOKEN.test(value)
}

export interface ObserverCursor { instance: string; id: string }

/**
 * The stream position the server sends beside a signed-in answer, as the
 * header pair a stream request sends back. `null` when either header is
 * missing, repeated or malformed.
 */
export function readObserverCursor(headers: Headers): ObserverCursor | null {
  const instance = headers.get(OBSERVER_INSTANCE_HEADER)
  const id = headers.get(OBSERVER_LAST_EVENT_ID_HEADER)
  if (!isObserverInstance(instance) || id === null || !/^\d+$/.test(id)) return null
  return { instance, id }
}

export function readObserverHandshake(headers: Headers, cursor: ObserverCursor | null) {
  const instance = headers.get(OBSERVER_INSTANCE_HEADER)
  const replay = headers.get('x-masc-sse-replay')
  const missedThrough = headers.get('x-masc-sse-replay-missed-through')
  if (!isObserverInstance(instance)) return null
  switch (replay) {
    case 'fresh':
      if (cursor !== null || missedThrough !== null) return null
      break
    case 'resumed':
      if (cursor?.instance !== instance || missedThrough !== null) return null
      break
    case 'resumed-after-gap':
      if (cursor?.instance !== instance || !missedThrough || !/^\d+$/.test(missedThrough)
        || BigInt(missedThrough) <= BigInt(cursor.id)) return null
      break
    case 'reset-cursor-ahead':
      if (cursor?.instance !== instance || missedThrough !== null) return null
      break
    case 'reset-instance-changed':
      if (!cursor || cursor.instance === instance || missedThrough !== null) return null
      break
    default: return null
  }
  return { instance, replay } as const
}
