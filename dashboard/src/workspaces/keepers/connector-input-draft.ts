import { useEffect, useMemo, useState } from 'react'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import type { DecisionPage } from './connector-decision-model'
import { inputRevision, type InputAnswer, type InputField, type InputForm, type InputValue } from './connector-input'

export type FieldEdit = InputValue | undefined
export interface FormDraft {
  readonly declined: boolean
  readonly edits: ReadonlyMap<string, FieldEdit>
}
interface Draft {
  readonly revision: string
  readonly forms: ReadonlyMap<number, FormDraft>
}
export const emptyForm: FormDraft = { declined: false, edits: new Map() }

// A filter can unmount the card. Keep edits in memory with the exact owner
// and prompt. A fresh GET may shorten the deadline without changing a form.
export function useInputDrafts(page: DecisionPage | null, readers: ReadonlySet<string>, epoch: number) {
  const scope = useMemo(() => ({ readers, epoch }), [readers, epoch])
  const [state, set] = useState(() => ({ scope, drafts: new Map<string, Draft>() }))
  const live = useMemo(() => new Map(page?.rows.flatMap(row =>
    row.decision.kind === 'input' ? [[row.id, inputRevision(row.decision.item)] as const] : []) ?? []), [page])
  useEffect(() => {
    set(previous => {
      if (previous.scope !== scope) return { scope, drafts: new Map() }
      const drafts = new Map([...previous.drafts].filter(([id, entry]) => live.get(id) === entry.revision))
      return drafts.size === previous.drafts.size ? previous : { scope, drafts }
    })
  }, [live, scope])
  const get = (id: string) => {
    const entry = state.scope === scope ? state.drafts.get(id) : undefined
    return entry?.revision === live.get(id) ? entry?.forms : undefined
  }
  const update = (id: string, index: number, action: (prior: FormDraft) => FormDraft) => {
    const revision = live.get(id)
    if (!revision) return
    set(previous => {
      if (previous.scope !== scope) return previous
      const prior = previous.drafts.get(id)
      const forms = new Map(prior?.revision === revision ? prior.forms : undefined)
      forms.set(index, action(forms.get(index) ?? emptyForm))
      return { scope, drafts: new Map(previous.drafts).set(id, { revision, forms }) }
    })
  }
  const clear = (id: string) => set(previous => {
    if (previous.scope !== scope || !previous.drafts.has(id)) return previous
    const drafts = new Map(previous.drafts)
    drafts.delete(id)
    return { scope, drafts }
  })
  return { get, update, clear }
}

export function fieldValue(field: InputField, draft: FormDraft) {
  return draft.edits.has(field.name) ? draft.edits.get(field.name) : field.default
}

// Compare the entered decimal with the JSON number actually sent. Normalize
// exponents and trailing zeroes so 0.10 and 1e-1 match but rounding fails.
function decimal(text: string) {
  const [mantissa, exponent] = text.replace(/^-/, '').split(/[Ee]/) as [string, string?]
  const point = mantissa.indexOf('.')
  const digits = mantissa.replace('.', '').replace(/^0+/, '')
  if (!digits) return '0'
  let end = digits.length
  while (digits[end - 1] === '0') end--
  const scale = point === -1 ? 0 : mantissa.length - point - 1
  return digits.slice(0, end) + 'e' + (Number(exponent ?? 0) - scale + digits.length - end)
}

type Validation = { error: string } | { value: FieldEdit }

export function validateField(field: InputField, raw: FieldEdit): Validation {
  if (raw === undefined) return field.required ? { error: '입력이 필요합니다.' } : { value: undefined }
  if (field.type === 'number' || field.type === 'integer') {
    if (raw === '' && !field.required) return { value: undefined }
    if (typeof raw !== 'number' && typeof raw !== 'string') return { error: '숫자를 입력해 주세요.' }
    const text = String(raw)
    if (!/^-?\d+(?:\.\d+)?(?:[Ee][+-]?\d+)?$/.test(text)) return { error: '숫자를 입력해 주세요.' }
    const value = Number(text)
    if (!Number.isFinite(value) || Math.abs(value) > Number.MAX_SAFE_INTEGER
      || decimal(text) !== decimal(String(value))) return { error: '정확하게 전송할 수 있는 숫자 범위를 벗어났습니다.' }
    if (field.type === 'integer' && !Number.isInteger(value)) return { error: '정수만 입력할 수 있습니다.' }
    if (field.minimum !== undefined && value < field.minimum) return { error: `${field.minimum} 이상이어야 합니다.` }
    if (field.maximum !== undefined && value > field.maximum) return { error: `${field.maximum} 이하여야 합니다.` }
    return { value }
  }
  if (field.type === 'boolean') return typeof raw === 'boolean' ? { value: raw } : { error: '예 또는 아니요를 선택하세요.' }
  const allowed = (value: string) => field.options?.some(option => option.value === value)
  if (field.type === 'array') {
    if (!Array.isArray(raw) || !raw.every(item => typeof item === 'string' && allowed(item) && !isSecretJsonValue(item)) || new Set(raw).size !== raw.length) return { error: '선택지를 확인해 주세요.' }
    if (field.minItems !== undefined && raw.length < field.minItems) return { error: `${field.minItems}개 이상 선택하세요.` }
    if (field.maxItems !== undefined && raw.length > field.maxItems) return { error: `${field.maxItems}개까지 선택할 수 있습니다.` }
    return { value: raw }
  }
  if (typeof raw !== 'string' || (field.options && !allowed(raw))) return { error: '선택지를 확인해 주세요.' }
  if (isSecretJsonValue(raw)) return { error: '비밀값은 이 양식으로 보낼 수 없습니다.' }
  const length = Array.from(raw).length
  if (field.minLength !== undefined && length < field.minLength) return { error: `${field.minLength}자 이상 입력하세요.` }
  if (field.maxLength !== undefined && length > field.maxLength) return { error: `${field.maxLength}자까지 입력할 수 있습니다.` }
  if (field.format === 'date' || field.format === 'date-time') {
    const day = raw.slice(0, 10)
    const date = new Date(day + 'T00:00:00Z')
    if (!/^\d{4}-\d\d-\d\d$/.test(day) || !Number.isFinite(date.getTime()) || !date.toISOString().startsWith(day)
      || (field.format === 'date' && day !== raw)) return { error: '유효한 날짜를 입력하세요.' }
    if (field.format === 'date-time' && !/^[Tt ](?:[01]\d|2[0-3]):[0-5]\d:(?:[0-5]\d|60)(?:\.\d+)?(?:[Zz]|[+-](?:[01]\d|2[0-3]):[0-5]\d)$/.test(raw.slice(10))) {
      return { error: '시간대를 포함한 날짜와 시간을 입력하세요.' }
    }
  }
  if (field.format === 'email' && !/^[^\s@]+@[^\s@]+$/.test(raw)) return { error: '이메일 주소를 입력하세요.' }
  if (field.format === 'uri' && !/^[a-z][a-z0-9+.-]*:\S+$/i.test(raw)) return { error: '전체 URI를 입력하세요.' }
  return { value: raw }
}

export function formAnswer(form: InputForm, draft: FormDraft): InputAnswer | null {
  if (draft.declined) return { action: 'decline' }
  const entries: [string, InputValue][] = []
  for (const field of form.fields) {
    const checked = validateField(field, fieldValue(field, draft))
    if ('error' in checked) return null
    if (checked.value !== undefined) entries.push([field.name, checked.value])
  }
  return { action: 'accept', content: Object.fromEntries(entries) }
}
