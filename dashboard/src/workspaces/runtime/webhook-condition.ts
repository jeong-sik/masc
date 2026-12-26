import { expectWireRecord } from '../../lib/wire-decode'
import { err, ok, type Result } from '../../lib/result'

const marks = { gt: '>', gte: '≥', lt: '<', lte: '≤' } as const
type Operator = keyof typeof marks
type Predicate = string | { readonly operator: Operator; readonly threshold: number }

/** Each JSON Pointer names one exact string or one comparison in Lane_webhook_condition. */
export type WebhookCondition = Readonly<Record<string, Predicate>>

export interface ConditionDraft {
  readonly pointer: string
  readonly comparison: 'exact' | Operator
  readonly value: string
}

/** Non-root pointers accepted by Json_pointer.parse, including '/' for
 *  a property whose name is empty. Whitespace is part of a property name. */
export function isWebhookPointer(text: string): boolean {
  return /^\/(?:[^~]|~[01])*$/.test(text)
}

function isOperator(name: string): name is Operator {
  return Object.hasOwn(marks, name)
}

export function isComparison(name: string): name is ConditionDraft['comparison'] {
  return name === 'exact' || isOperator(name)
}

export function conditionRows(condition: WebhookCondition): readonly ConditionDraft[] {
  return Object.entries(condition).map(([pointer, test]) => typeof test === 'string'
    ? { pointer, comparison: 'exact', value: test }
    : { pointer, comparison: test.operator, value: String(test.threshold) })
}

export function readConditionRows(rows: readonly ConditionDraft[]): Result<WebhookCondition, string> {
  const parsed = new Map<string, Predicate>()
  for (const [index, { pointer, comparison, value }] of rows.entries()) {
    if (!isWebhookPointer(pointer)) {
      return err(`전달 조건 ${index + 1}의 경로는 /로 시작해야 합니다. 이름 안의 ~는 ~0, /는 ~1로 적으세요.`)
    }
    if (parsed.has(pointer)) return err(`전달 조건에 같은 경로를 두 번 적었습니다. ${pointer}`)
    if (comparison === 'exact') {
      parsed.set(pointer, value)
    } else {
      // Parsing a fractional token first can round it to an integer.
      const digits = value.trim()
      if (!/^-?[0-9]+$/.test(digits)) return err(`${pointer}의 비교 기준을 정수로 적으세요.`)
      const threshold = Number(digits)
      if (!Number.isSafeInteger(threshold)) {
        return err(`${pointer}의 기준은 ${Number.MIN_SAFE_INTEGER}부터 ${Number.MAX_SAFE_INTEGER}까지 입력할 수 있습니다.`)
      }
      parsed.set(pointer, { operator: comparison, threshold })
    }
  }
  return ok(Object.fromEntries(parsed))
}

function predicate(value: unknown, context: string): Predicate {
  if (typeof value === 'string') return value
  const entries = Object.entries(expectWireRecord(value, context))
  const [entry] = entries
  if (entries.length !== 1 || entry === undefined) throw new Error(`${context}에 비교 조건을 하나만 적어 주세요.`)
  const [operator, threshold] = entry
  if (typeof threshold !== 'number' || !Number.isSafeInteger(threshold)) {
    throw new Error(`${context}의 비교 기준은 정확하게 표현할 수 있는 정수여야 합니다.`)
  }
  if (!isOperator(operator)) throw new Error(`${context}에서 모르는 비교 연산자를 받았습니다.`)
  return { operator, threshold }
}

export function decodeCondition(raw: Record<string, unknown>, context: string): WebhookCondition {
  return Object.fromEntries(Object.entries(raw).map(([pointer, value]) =>
    [pointer, predicate(value, `${context}.deliver_when[${pointer}]`)] as const))
}

export function conditionFields(condition: WebhookCondition) {
  return Object.fromEntries(Object.entries(condition).map(([pointer, test]) =>
    [pointer, typeof test === 'string' ? test : { [test.operator]: test.threshold }] as const))
}

export function webhookConditionLabel(condition: WebhookCondition): string | null {
  const clauses = Object.entries(condition).map(([pointer, test]) => typeof test === 'string'
    ? `${pointer} = ${JSON.stringify(test)}`
    : `${pointer} ${marks[test.operator]} ${test.threshold}`)
  return clauses.length === 0 ? null : clauses.join(' · ')
}
