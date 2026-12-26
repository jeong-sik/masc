import { expectWireRecord } from '../../lib/wire-decode'

const marks = { gt: '>', gte: '≥', lt: '<', lte: '≤' } as const
type Operator = keyof typeof marks
type Predicate = string | { readonly operator: Operator; readonly threshold: number }

/** Each JSON Pointer names one exact string or one comparison in Lane_webhook_condition. */
export type WebhookCondition = Readonly<Record<string, Predicate>>

function isOperator(name: string): name is Operator {
  return Object.hasOwn(marks, name)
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
