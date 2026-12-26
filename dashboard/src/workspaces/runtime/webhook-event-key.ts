/**
 * `event_key` of an inbound Webhook connection (`Lane_webhook_event_key`): the payload fields whose values say
 * that two deliveries are one event, for a sender that gives no delivery ID.
 */

import { err, ok, type Result } from '../../lib/result'
import { expectRequiredArrayField, expectStringElements } from '../../lib/wire-decode'
import type { WebhookCondition } from './addon-inputs'
import type { WebhookProtocol } from './webhook-protocols'

/** The other protocols say where a sender names its delivery, so the server refuses a key on them. */
export function takesEventKey(protocol: WebhookProtocol): boolean {
  switch (protocol) {
    case 'hmac_sha256_v1':
    case 'bearer_v1':
      return true
    case 'masc_v1':
    case 'standard_v1':
    case 'github_v1':
    case 'stripe_v1':
    case 'slack_v1':
    case 'discord_v1':
    case 'linear_v1':
    case 'vercel_v1':
    case 'cloudevents_v1':
    case 'cloudevents_hmac_v1':
      return false
  }
}

/** Empty when the connection declares no key. */
export function decodeEventKey(rec: Record<string, unknown>, context: string): readonly string[] {
  return expectStringElements(expectRequiredArrayField(rec, 'event_key', context), 'event_key', context)
}

/** The key as the card shows it, or null when the connection declares none. */
export function eventKeyLabel(key: readonly string[]): string | null {
  return key.length === 0 ? null : key.join(' · ')
}

/** The key as the form holds it: one JSON Pointer on each line. */
export function eventKeyText(key: readonly string[]): string {
  return key.join('\n')
}

/** A JSON Pointer as the server reads it: it starts with /, and a ~ in it is ~0 or ~1. */
const JSON_POINTER = /^\/(?:[^~]|~[01])*$/

function parseEventKey(text: string, condition: WebhookCondition): Result<readonly string[], string> {
  const key = text.split('\n').map((line) => line.trim()).filter((line) => line !== '')
  if (key.length === 0) return ok(key)
  const malformed = key.find((pointer) => !JSON_POINTER.test(pointer))
  if (malformed !== undefined) {
    return err(`칸의 위치는 / 로 시작하고, 칸 이름에 있는 ~ 는 ~0 으로, / 는 ~1 로 적어야 합니다: ${malformed}`)
  }
  const repeated = key.find((pointer, at) => key.indexOf(pointer) !== at)
  if (repeated !== undefined) return err(`같은 칸을 두 번 적었습니다: ${repeated}`)
  const leftOut = Object.keys(condition).find((pointer) => !key.includes(pointer))
  if (leftOut !== undefined) {
    return err(`전달 조건이 보는 칸도 적어야 합니다. 빠지면 조건에 맞는 알림을 이미 받은 알림으로 볼 수 있습니다: ${leftOut}`)
  }
  return ok(key)
}

/**
 * The key an inbound draft declares, empty for none. `held` is the entry the form edits. A key the form did not
 * change goes back as the file holds it, also one that lines of text cannot write.
 */
export function draftEventKey(
  draft: { readonly protocol: WebhookProtocol; readonly eventKey: string },
  held: { readonly eventKey: readonly string[]; readonly deliverWhen: WebhookCondition } | undefined,
): Result<readonly string[], string> {
  if (!takesEventKey(draft.protocol)) return ok([])
  if (held !== undefined && draft.eventKey === eventKeyText(held.eventKey)) return ok(held.eventKey)
  return parseEventKey(draft.eventKey, held?.deliverWhen ?? {})
}
