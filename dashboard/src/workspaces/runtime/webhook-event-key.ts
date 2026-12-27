/**
 * `event_key` of an inbound Webhook connection (`Lane_webhook_event_key`): the payload fields whose values say
 * that two deliveries are one event, for a sender that gives no delivery ID.
 */

import { err, ok, type Result } from '../../lib/result'
import { expectRequiredArrayField, expectStringElements } from '../../lib/wire-decode'
import { pointerText, readPointer, type WebhookCondition } from './webhook-condition'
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
  return key.length === 0 ? null : key.map(pointerText).join(' · ')
}

/** The key as the form holds it: one JSON Pointer on each line. */
export function eventKeyText(key: readonly string[]): string {
  return key.map(pointerText).join('\n')
}

/** Read the complete key and the edited condition together. A quoted path
 *  keeps embedded line breaks and trailing spaces when another row changes. */
export function draftEventKey(
  draft: { readonly protocol: WebhookProtocol; readonly eventKey: string },
  condition: WebhookCondition,
): Result<readonly string[], string> {
  if (!takesEventKey(draft.protocol)) return ok([])
  const key: string[] = []
  for (const line of draft.eventKey.split('\n')) {
    const field = line.trim()
    if (field === '') continue
    const pointer = readPointer(field)
    if (pointer === null) return err(`경로를 /로 시작하세요. 이름 속 ~는 ~0, /는 ~1로 적으세요. 잘못된 입력은 ${field}입니다.`)
    if (key.includes(pointer)) return err(`같은 칸을 두 번 적었습니다. ${field}`)
    key.push(pointer)
  }
  if (key.length === 0) return ok(key)
  const leftOut = Object.keys(condition).find((pointer) => !key.includes(pointer))
  if (leftOut !== undefined) {
    return err(`전달 조건의 ${pointerText(leftOut)} 경로도 같은 알림으로 볼 칸에 추가하세요. 빠지면 다른 알림이 하나로 합쳐질 수 있습니다.`)
  }
  return ok(key)
}
