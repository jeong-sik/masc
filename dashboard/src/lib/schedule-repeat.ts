import { isRecord } from './type-guards'
import { asNonEmptyString, asSafeInt } from './json-coerce'

export type ScheduleRepeat =
  | { readonly kind: 'one_shot' }
  | { readonly kind: 'interval'; readonly seconds: number }
  | { readonly kind: 'daily'; readonly hour: number; readonly minute: number; readonly second: number; readonly zone: string }
  | { readonly kind: 'cron'; readonly expression: string; readonly zone: string }

export function readRepeat(raw: unknown): ScheduleRepeat | null {
  if (!isRecord(raw)) return null
  const zone = asNonEmptyString(raw.timezone)
  switch (raw.kind) {
    case 'one_shot': return { kind: 'one_shot' }
    case 'interval': {
      const seconds = asSafeInt(raw.interval_sec)
      return seconds !== null ? { kind: 'interval', seconds } : null
    }
    case 'daily': {
      const hour = asSafeInt(raw.hour)
      const minute = asSafeInt(raw.minute)
      const second = asSafeInt(raw.second)
      return hour !== null && minute !== null && second !== null && zone
        ? { kind: 'daily', hour, minute, second, zone } : null
    }
    case 'cron': {
      const expression = asNonEmptyString(raw.expression)
      return expression && zone ? { kind: 'cron', expression, zone } : null
    }
    default: return null
  }
}
