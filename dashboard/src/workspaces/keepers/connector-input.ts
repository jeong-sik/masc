import { isSecretJsonKey, isSecretJsonValue } from '../../components/primitives/structured-payload'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { transientReadStatus } from '../../lib/http-read'
import { apiGet, apiMutate } from '../../core/transport'
import { formatDisplayJson, parseDisplayJson } from '../../lib/display-json'
import { isRecord } from '../../lib/type-guards'

const path = '/api/v1/connector-inputs'
export const inputTopic = 'connector_inputs'
type Choice = { readonly value: string; readonly title: string }
export type InputValue = string | boolean | number | readonly string[]
export interface InputField {
  readonly name: string
  readonly title?: string
  readonly description?: string
  readonly required: boolean
  readonly type: 'string' | 'integer' | 'number' | 'boolean' | 'array'
  readonly format?: 'email' | 'date' | 'date-time' | 'uri'
  readonly options?: readonly Choice[]
  readonly minLength?: number
  readonly maxLength?: number
  readonly minItems?: number
  readonly maxItems?: number
  readonly minimum?: number
  readonly maximum?: number
  readonly default?: InputValue
}
export interface InputForm { readonly message: string; readonly fields: readonly InputField[] }
export interface InputRequest {
  readonly id: string
  readonly keeper: string
  readonly provider: string
  readonly label: string
  readonly server: string
  readonly account: string
  readonly tool: string
  readonly ts: number
  readonly expires: number
  readonly arguments: Record<string, unknown>
  readonly prompt: { readonly kind: 'state' } | { readonly kind: 'forms'; readonly forms: readonly InputForm[] }
}
export type InputAnswer = { readonly action: 'accept'; readonly content: Record<string, InputValue> }
  | { readonly action: 'decline' | 'cancel' }
export type InputResponse = 'resume' | 'stop' | readonly InputAnswer[]

const plain = (x: unknown): x is string => typeof x === 'string' && !isSecretJsonValue(x)
const named = (x: unknown): x is string => plain(x) && x.trim() !== ''
function required(condition: unknown): asserts condition {
  if (!condition) throw new Error('연결 입력 요청이 올바르지 않습니다.')
}

function validChoice(value: unknown): value is Choice {
  return isRecord(value) && plain(value.value) && plain(value.title)
}

function isField(field: unknown): field is InputField {
  if (!isRecord(field) || !named(field.name) || isSecretJsonKey(field.name) || typeof field.required !== 'boolean'
    || (field.title !== undefined && (!plain(field.title) || isSecretJsonKey(field.title)))
    || (field.description !== undefined && !plain(field.description))) return false
  const options = field.options
  if (options !== undefined && field.type !== 'string' && field.type !== 'array') return false
  if (field.format !== undefined && (field.type !== 'string' || options !== undefined || typeof field.format !== 'string')) return false
  if (options !== undefined && (!Array.isArray(options) || !options.length || !options.every(validChoice)
    || new Set(options.map(option => option.value)).size !== options.length)) return false
  const counts = [field.minLength, field.maxLength, field.minItems, field.maxItems]
  if (counts.some(n => n !== undefined && !(typeof n === 'number' && Number.isSafeInteger(n) && n >= 0))) return false
  if ([field.minimum, field.maximum].some(n => n !== undefined && !Number.isFinite(n))) return false
  const value = field.default
  switch (field.type) {
    case 'integer': return value === undefined || Number.isSafeInteger(value)
    case 'number': return value === undefined || Number.isFinite(value)
    case 'boolean': return value === undefined || typeof value === 'boolean'
    case 'string':
      return (field.format === undefined || ['email', 'date', 'date-time', 'uri'].includes(String(field.format)))
        && (value === undefined || plain(value))
    case 'array': return Array.isArray(options)
      && (value === undefined || (Array.isArray(value) && value.every(plain)))
    default: return false
  }
}

function inputForm(raw: unknown): InputForm {
  required(isRecord(raw) && named(raw.message) && Array.isArray(raw.fields) && raw.fields.every(isField))
  required(new Set(raw.fields.map(field => field.name)).size === raw.fields.length)
  return { message: raw.message, fields: raw.fields }
}

function decode(raw: unknown, started: number): InputRequest {
  required(isRecord(raw) && named(raw.id) && named(raw.keeper) && named(raw.tool)
    && named(raw.provider) && named(raw.label) && named(raw.server) && named(raw.account)
    && named(raw.requested_at) && typeof raw.remaining_seconds === 'number' && raw.remaining_seconds > 0
    && isRecord(raw.arguments) && isRecord(raw.prompt))
  const origin = new URL(raw.server)
  required(['https:', 'http:'].includes(origin.protocol) && !origin.username && !origin.password
    && !origin.search && !origin.hash && origin.pathname === '/')
  const ts = Date.parse(raw.requested_at) / 1000
  const expires = started + raw.remaining_seconds * 1000
  required(Number.isFinite(ts) && ts > 0 && Number.isFinite(expires))
  let prompt: InputRequest['prompt']
  if (raw.prompt.kind === 'state') {
    required(raw.prompt.forms === undefined)
    prompt = { kind: 'state' }
  } else {
    required(raw.prompt.kind === 'forms' && Array.isArray(raw.prompt.forms) && raw.prompt.forms.length)
    prompt = { kind: 'forms', forms: raw.prompt.forms.map(inputForm) }
  }
  // The server has masked the secrets of the call, as in an approval. A second mask hides whole texts,
  // and the person who answers has to see what the call does.
  return { id: raw.id, keeper: raw.keeper, provider: raw.provider, label: raw.label,
    account: raw.account, tool: raw.tool, server: origin.origin, arguments: raw.arguments, ts, expires, prompt }
}

export function parseInputRequests(text: unknown, started: number): (InputRequest | null)[] {
  required(typeof text === 'string')
  const data = parseDisplayJson(text, { rejectDuplicates: true })
  required(isRecord(data) && Array.isArray(data.pending))
  // A POST addresses only the id. Ambiguity across different keepers or
  // a malformed sibling excludes both, without hiding unrelated prompts.
  const seen = new Map<string, InputRequest | null>()
  const rows = data.pending.map(row => {
    if (!isRecord(row) || !named(row.id)) return null
    let item = null
    if (!seen.has(row.id)) {
      try { item = decode(row, started) } catch { /* decisionPage reports exclusions */ }
    }
    seen.set(row.id, item)
    return row.id
  })
  return rows.map(id => id ? seen.get(id) ?? null : null)
}

// Keep an unfinished answer only while the identical prompt and binding
// are live. A refresh reports a different remaining duration.
export function inputRevision({ expires: _expires, ...request }: InputRequest) {
  return formatDisplayJson(request)
}

export async function loadInputRequests(signal: AbortSignal) {
  const started = performance.now()
  const response = await apiGet(path, {
    signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, cache: 'no-store', bodyFormat: 'text',
    decode(raw, status) {
      required(status === 200)
      return parseInputRequests(raw, started)
    },
  })
  if (response.ok) return response.value
  // Older hosts have no interactive client. They cannot be holding a form.
  if (response.error.status === 404) return []
  if (response.error.retryable || transientReadStatus(response.error.status)) return null
  throw new Error('연결 입력을 불러오지 못했습니다.')
}

function sameDecision(actual: unknown, expected: InputResponse): boolean {
  if (typeof expected === 'string') return actual === expected
  return Array.isArray(actual) && actual.length === expected.length
    && expected.every(({ action }, i) => action === actual[i])
}

export async function answerInput(item: InputRequest, response: InputResponse) {
  const remaining = Math.ceil(item.expires - performance.now())
  if (remaining <= 0) return { ok: false, discardDraft: true, message: '입력 시간이 지났습니다.' }
  const result = await apiMutate<boolean>('POST', path, { id: item.id, response }, {
    timeoutMs: Math.min(remaining, DEFAULT_POST_TIMEOUT_MS),
    decode: (raw, status) => status === 200 && isRecord(raw)
      && raw.id === item.id && raw.state === 'recorded' && sameDecision(raw.decision, response),
  })
  if (result.ok && result.value) {
    return { ok: true, message: response === 'stop' ? '중단 요청을 접수했습니다.'
      : '응답을 접수했습니다. 도구의 실행 결과는 별도로 표시됩니다.' }
  }
  if (!result.ok) {
    if (result.error.status === 400) return { ok: false, message: '입력값과 형식을 확인해 주세요.' }
    if (result.error.status === 401 || result.error.status === 403) return { ok: false, discardDraft: true, message: '이 요청에 답할 권한이 없습니다.' }
    if (result.error.status === 409) return { ok: false, discardDraft: true, message: '이미 처리됐거나 더 이상 유효하지 않은 요청입니다.' }
  }
  return { ok: false, message: '응답 접수를 확인할 수 없습니다. 최신 상태를 확인해 주세요.' }
}
