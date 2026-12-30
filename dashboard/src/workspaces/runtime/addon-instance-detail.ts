/**
 * Package-declared surfaces of one selected Lane Add-on instance:
 * `[interface].presentation` readings and an input form built from the
 * advertised `action_schema`. Display metadata grants no action authority;
 * the server validates every action against the same schema.
 */

import { formatTimestampKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { Fragment, useRef, useState, type RefObject, type SyntheticEvent } from 'react'
import { isServingWorker, type LaneAddonInstanceRow, type LaneAddonReadingSpec } from './types'
import { AddonPage, pageAddress, type AddonPageReading } from './addon-page'
import { isRecord } from '../../lib/type-guards'

const ROWS_PER_LANE = 5

type Json = Record<string, unknown>

export type ReadingValue =
  | { readonly kind: 'value'; readonly text: string }
  | { readonly kind: 'unavailable'; readonly reason: string }

function unavailable(reason: string): ReadingValue {
  return { kind: 'unavailable', reason }
}

/** A JSON integer outside JavaScript's exact range would be shown rounded. */
export function hasUnsafeNumber(value: unknown): boolean {
  const pending: unknown[] = [value]
  while (pending.length > 0) {
    const current = pending.pop()
    if (typeof current === 'number') {
      if (!Number.isFinite(current) || (Number.isInteger(current) && !Number.isSafeInteger(current))) return true
    } else if (Array.isArray(current)) {
      for (const child of current) pending.push(child)
    } else if (isRecord(current)) {
      for (const child of Object.values(current)) pending.push(child)
    }
  }
  return false
}

export function readingValue(reading: LaneAddonReadingSpec, fields: unknown): ReadingValue {
  let value: unknown = fields
  for (const key of reading.path) {
    if (!isRecord(value)) return unavailable('경로가 객체를 가리키지 않음')
    if (!Object.prototype.hasOwnProperty.call(value, key)) return unavailable('필드 없음')
    value = value[key]
  }
  const mismatch = unavailable('선언한 형식과 다름')
  switch (reading.format) {
    case 'text':
      return typeof value === 'string' ? { kind: 'value', text: value } : mismatch
    case 'url':
      return typeof value === 'string' && pageAddress(value) ? { kind: 'value', text: value } : mismatch
    case 'boolean':
      return typeof value === 'boolean' ? { kind: 'value', text: value ? '예' : '아니오' } : mismatch
    case 'number':
      if (typeof value !== 'number') return mismatch
      return hasUnsafeNumber(value)
        ? unavailable('정확히 표시할 수 없는 정수')
        : { kind: 'value', text: String(value) }
    case 'json':
      return hasUnsafeNumber(value)
        ? unavailable('정확히 표시할 수 없는 정수')
        : { kind: 'value', text: JSON.stringify(value) }
    default:
      return mismatch
  }
}

/** A retained or stopping worker cannot offer a current page. A lane with conflicting latest rows is ambiguous. */
export function currentPages(instance: LaneAddonInstanceRow, rows: readonly Json[]): AddonPageReading[] {
  if (!isServingWorker(instance)) return []
  return (instance.package?.presentation?.readings ?? []).flatMap(reading => {
    if (reading.format !== 'url') return []
    const lane = `${instance.instance_id}/${reading.lane_id}`
    let at = -Infinity
    let latest: Json | null = null
    for (const row of rows) {
      if (row.kind !== 'value' || row.lane_id !== lane || typeof row.observed_at !== 'number'
        || !Number.isFinite(row.observed_at) || row.observed_at < at) continue
      latest = row.observed_at === at ? null : row
      at = row.observed_at
    }
    if (!latest) return []
    const value = readingValue(reading, latest.fields)
    return value.kind === 'value' ? [{ label: reading.label, address: value.text }] : []
  })
}

// Translate familiar presentation labels and units only. Keep the original
// worker values, paths and any custom labels untouched.
const readingLabels = new Map([
  ['Graded in the window', '기간 내 채점'], ['Correct', '정답'], ['Incorrect', '오답'], ['Skipped', '건너뜀'],
  ['Projects', '프로젝트'], ['Surface', '화면'], ['Action', '작업'], ['Outcome', '결과'],
  ['Mode', '모드'], ['Active channels', '활성 채널'], ['On air', '방송 중'], ['Queued', '대기 중'],
  ['Scene', '장면'], ['Situation', '상황'], ['Hit points', '체력'],
  ['Choices, each with the check it rolls and what it risks', '선택지별 판정과 위험'],
  ['Pending judgments', '판정 대기'], ['Retained results', '보관된 결과'],
  ['State', '상태'], ['Instrument', '악기'], ['Preset', '프리셋'],
])
const readingUnits = new Map([['requests', '건'], ['batches', '묶음'], ['rows', '행'], ['rounds', '라운드'], ['answers', '개']])

export function readingCaption(spec: LaneAddonReadingSpec) {
  return {
    label: spec.format === 'url' ? spec.label : readingLabels.get(spec.label) ?? spec.label,
    suffix: spec.format !== 'url' && spec.unit ? ' ' + (readingUnits.get(spec.unit) ?? spec.unit) : '',
  }
}

export function LaneAddonReadings({ instance, rows, pages = currentPages(instance, rows) }: {
  readonly instance: LaneAddonInstanceRow
  readonly rows: readonly Json[]
  readonly pages?: readonly AddonPageReading[]
}) {
  const presentation = instance.package?.presentation
  const readings = presentation?.readings ?? []
  const description = presentation?.description ?? null
  const exportedTools = instance.package?.exported_tools ?? []
  const ownedRows = rows.filter(
    (row) => typeof row.lane_id === 'string' && row.lane_id.startsWith(`${instance.instance_id}/`),
  )
  const ownedLaneIds = [...new Set(ownedRows.map((row) => String(row.lane_id)))]
  // Declared order of readings also orders the lanes (lane-addon-interface.md).
  const laneIds = [...new Set(readings.map((reading) => reading.lane_id))]

  return html`
    <section data-testid="addon-readings" aria-label="모듈 관측 지표" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', fontSize: 'var(--fs-12)' }}>
      ${description && html`<p style=${{ margin: 0, color: 'var(--fg-2)' }}>${description}</p>`}
      ${exportedTools.length > 0 && readings.length === 0 && html`
        <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)', alignItems: 'center' }}>
          <span style=${{ color: 'var(--fg-3)', fontSize: 'var(--fs-11)' }}>내보내는 도구 ${exportedTools.length}개</span>
          ${exportedTools.slice(0, 12).map((name) => html`
            <code key=${name} style=${{ fontSize: 'var(--fs-11)', padding: 'var(--sp-0) var(--sp-2)', borderRadius: 'var(--radius-sm)', background: 'var(--bg-2)' }}>${name}</code>
          `)}
          ${exportedTools.length > 12 && html`<span style=${{ color: 'var(--fg-3)', fontSize: 'var(--fs-11)' }}>외 ${exportedTools.length - 12}개</span>`}
        </div>
      `}
      ${instance.runtime_presence !== 'live'
        ? html`<div className="dtable-absent">지난 기록이라 현재 관측 행이 없습니다.</div>`
        : readings.length === 0
          ? ownedRows.length === 0
            ? html`<div className="dtable-absent">모듈 관측 지표 미선언 · 현재 수집된 실시간 행이 없습니다.</div>`
            : html`
                <div data-testid="addon-readings-fallback" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
                  <div style=${{ color: 'var(--fg-3)', fontSize: 'var(--fs-11)' }}>
                    실시간 관측 행 ${ownedRows.length}건 · 레인 ${ownedLaneIds.length}개
                  </div>
                  ${ownedRows.slice(0, ROWS_PER_LANE).map((row, rowIndex) => html`
                    <div key=${String(row.id ?? rowIndex)} style=${{ borderTop: '1px solid var(--line-quiet)', paddingTop: 'var(--sp-1)' }}>
                      ${typeof row.lane_id === 'string' && html`<div className="mono" style=${{ color: 'var(--fg-3)', fontSize: 'var(--fs-11)' }}>${row.lane_id}</div>`}
                      ${typeof row.title === 'string' && html`<div style=${{ fontWeight: 600 }}>${row.title}</div>`}
                      ${typeof row.observed_at === 'number' && html`<div style=${{ color: 'var(--fg-3)', fontSize: 'var(--fs-11)' }}>${formatTimestampKo(row.observed_at)} 기준</div>`}
                    </div>
                  `)}
                </div>
              `
          : laneIds.map((laneId) => {
              const laneRows = rows.filter((row) => row.lane_id === `${instance.instance_id}/${laneId}`)
              const shown = laneRows.slice(0, ROWS_PER_LANE)
              return html`
                <div key=${laneId}>
                  <div className="mono" style=${{ color: 'var(--fg-3)', fontSize: 'var(--fs-11)' }}>
                    ${laneId}${laneRows.length > shown.length ? ` · ${laneRows.length}행 중 ${shown.length}행` : ''}
                  </div>
                  ${laneRows.length === 0
                    ? html`<div className="dtable-absent">관측 행 없음</div>`
                    : shown.map((row, rowIndex) => html`
                        <div key=${String(row.id ?? rowIndex)} style=${{ borderTop: '1px solid var(--line-quiet)', paddingTop: 'var(--sp-1)' }}>
                          ${typeof row.title === 'string' && html`<div style=${{ fontWeight: 600 }}>${row.title}</div>`}
                          ${typeof row.observed_at === 'number' && html`<div style=${{ color: 'var(--fg-3)', fontSize: 'var(--fs-11)' }}>${formatTimestampKo(row.observed_at)} 기준</div>`}
                          <dl style=${{ margin: 0, display: 'grid', gridTemplateColumns: 'minmax(0, 1fr) minmax(0, 2fr)', gap: 'var(--sp-1)' }}>
                            ${readings.filter((reading) => reading.lane_id === laneId).map((reading) => {
                              const value = readingValue(reading, row.fields)
                              const { label, suffix } = readingCaption(reading)
                              return html`
                                <${Fragment} key=${reading.path.join('.')}>
                                  <dt style=${{ color: 'var(--fg-3)' }}>${label}</dt>
                                  <dd style=${{ margin: 0, whiteSpace: 'pre-wrap' }}>
                                    ${value.kind === 'unavailable' ? `표시 불가 · ${value.reason}`
                                      : reading.format === 'url'
                                        ? html`<${AddonPage} label=${label} address=${value.text}
                                            current=${pages.some(page => page.label === reading.label && page.address === value.text)} />`
                                        : value.text + suffix}
                                  </dd>
                                <//>
                              `
                            })}
                          </dl>
                        </div>
                      `)}
                </div>
              `
            })}
    </section>
  `
}

/** The advertised schema is the tool input; the operator fills only `action`. */
export function actionSchemaOf(schema: Json | null | undefined): Json | null {
  if (!isRecord(schema)) return null
  const properties = schema.properties
  return isRecord(properties) && isRecord(properties.action) ? properties.action : schema
}

/** Form alternatives, or null when the schema needs the raw JSON editor. */
export function actionVariants(schema: Json): readonly Json[] | null {
  if (Array.isArray(schema.oneOf)) {
    if (isRecord(schema.properties)) return null
    const branches = schema.oneOf.filter(isRecord)
    return branches.length === schema.oneOf.length && branches.every((b) => isRecord(b.properties) && !b.oneOf)
      ? branches
      : null
  }
  return isRecord(schema.properties) ? [schema] : null
}

interface Choice {
  readonly value: unknown
  readonly label: string
}

/** Fixed choices of one member, or null when the operator types the value. A `oneOf` of constants names each one. */
function choicesOf(property: Json): readonly Choice[] | null {
  if ('const' in property) return [{ value: property.const, label: String(property.const) }]
  if (Array.isArray(property.enum)) return property.enum.map((value: unknown) => ({ value, label: String(value) }))
  if (Array.isArray(property.oneOf) && property.oneOf.every((choice) => isRecord(choice) && 'const' in choice)) {
    return property.oneOf.map((choice: Json) => ({ value: choice.const, label: words(choice.title) || String(choice.const) }))
  }
  return property.type === 'boolean' ? [{ value: true, label: '예' }, { value: false, label: '아니오' }] : null
}

function words(value: unknown): string {
  return typeof value === 'string' ? value.trim() : ''
}

/** The member that tells one alternative from the others, when the schema allows it a single value. */
function commandOf(variant: Json): { readonly name: string; readonly value: string } | null {
  for (const name of ['kind', 'action_id']) {
    const property = (variant.properties as Json)[name]
    const choices = isRecord(property) ? choicesOf(property) : null
    if (choices?.length === 1 && typeof choices[0]!.value === 'string') return { name, value: choices[0]!.value }
  }
  return null
}

/** What an alternative is called: the package's words, else its command. */
export function actionTitle(variant: Json): string | null {
  return words(variant.title) || (commandOf(variant)?.value ?? null)
}

export function memberTitle(name: string, property: Json): string {
  return words(property.title) || name
}

function formatOf(property: Json): string {
  const shape = property.type === 'array' ? 'JSON 배열' : property.type === 'object' ? 'JSON 객체'
    : property.type === 'integer' ? '정수' : property.type === 'number' ? '숫자' : ''
  return [shape, typeof property.minimum === 'number' && `${property.minimum} 이상`,
    typeof property.maximum === 'number' && `${property.maximum} 이하`,
    typeof property.maxLength === 'number' && `최대 ${property.maxLength}자`].filter(Boolean).join(' · ')
}

function requiredNames(variant: Json): readonly string[] {
  return Array.isArray(variant.required) ? variant.required.map(String) : []
}

/**
 * Draft strings → action object. A blank optional member is left out; a
 * required member with a single allowed value is filled without asking.
 */
export function buildAction(variant: Json, draft: Readonly<Record<string, string>>): Json {
  const required = requiredNames(variant)
  const action: [string, unknown][] = []
  for (const [name, raw] of Object.entries(variant.properties as Json)) {
    const property = isRecord(raw) ? raw : {}
    const choices = choicesOf(property)
    const text = draft[name] ?? ''
    if (choices) {
      if (text !== '') action.push([name, choices[Number(text)]!.value])
      else if (required.includes(name)) {
        if (choices.length !== 1) throw new Error(`${name}: 값을 골라야 합니다.`)
        action.push([name, choices[0]!.value])
      }
      continue
    }
    if (text === '') {
      // An empty string is a value only where the schema requires the member.
      if (!required.includes(name)) continue
      if (property.type !== 'string' || (typeof property.minLength === 'number' && property.minLength > 0)) throw new Error(`${name}: 값을 입력해야 합니다.`)
    }
    if (property.type === 'string') {
      action.push([name, text])
    } else if (property.type === 'integer' || property.type === 'number') {
      const value = text.trim() === '' ? Number.NaN : Number(text)
      const ok = property.type === 'integer' ? Number.isSafeInteger(value) : Number.isFinite(value)
      if (!ok) throw new Error(`${name}: ${property.type === 'integer' ? '정수' : '숫자'}가 아닙니다.`)
      action.push([name, value])
    } else {
      try {
        action.push([name, JSON.parse(text) as unknown])
      } catch {
        throw new Error(`${name}: JSON이 아닙니다.`)
      }
    }
  }
  return Object.fromEntries(action)
}

export const inputStyle = {
  padding: 'var(--sp-1) var(--sp-2)',
  background: 'var(--input-bg)',
  border: '1px solid var(--input-edge-border)',
  borderRadius: 'var(--radius-sm)',
}

/** One row action being filled: `schema` is its one alternative, and the `locked` members are not offered for editing. */
export interface RowForm {
  readonly locked: Json
  readonly title: string
  readonly firstField: RefObject<HTMLElement | null>
  readonly onCancel: () => void
}

/** The alternative with its locked members taken out, so the form asks only for the rest. */
function withoutLocked(variant: Json, locked: Json): Json {
  return {
    ...variant,
    properties: Object.fromEntries(Object.entries(variant.properties as Json).filter(([name]) => !Object.hasOwn(locked, name))),
    required: requiredNames(variant).filter((name) => !Object.hasOwn(locked, name)),
  }
}

/** Mount with a key per worker incarnation so a draft never crosses instances. */
export function LaneAddonActionForm({ schema, unavailable, row, onSubmit, onInvalid }: {
  readonly schema: Json
  readonly unavailable?: string | null
  readonly row?: RowForm
  readonly onSubmit: (action: Json) => void | Promise<void>
  readonly onInvalid: (message: string) => void
}) {
  const variants = actionVariants(schema)
  const [variantIndex, setVariantIndex] = useState(0)
  const [draft, setDraft] = useState<Readonly<Record<string, string>>>({})
  const [rawMode, setRawMode] = useState(false)
  const [rawJson, setRawJson] = useState('{}')
  const sending = useRef(false)
  const [busy, setBusy] = useState(false)
  const variant = variants?.[variantIndex] ?? variants?.[0] ?? null
  const showRaw = rawMode || variant === null
  const command = variant && commandOf(variant)
  const title = variant && actionTitle(variant)
  const about = variant && words(variant.description)
  /** The alternative the operator fills. */
  const open = variant && row ? withoutLocked(variant, row.locked) : variant

  const submit = async () => {
    if (unavailable || sending.current) return
    try {
      const value: unknown = showRaw ? JSON.parse(rawJson) : buildAction(open!, draft)
      if (!isRecord(value)) throw new Error('JSON 객체가 필요합니다.')
      const action = row ? { ...value, ...row.locked } : value
      if (hasUnsafeNumber(action)) throw new Error('정확하게 전달할 수 없는 숫자가 있습니다. 입력 범위를 확인하세요.')
      sending.current = true
      setBusy(true)
      await onSubmit(action)
    } catch (err) {
      onInvalid(err instanceof Error ? err.message : String(err))
    } finally {
      sending.current = false
      setBusy(false)
    }
  }

  const field = (name: string, raw: unknown, index: number) => {
    const property = isRecord(raw) ? raw : {}
    const choices = choicesOf(property)
    const value = draft[name] ?? ''
    const onInput = (e: SyntheticEvent) => {
      const next = (e.target as HTMLInputElement).value
      setDraft((prev) => ({ ...prev, [name]: next }))
    }
    const required = requiredNames(open!).includes(name)
    const ref = index === 0 ? row?.firstField : undefined
    const hint = words(property.description)
    const format = formatOf(property)
    // The title says the command, and buildAction inserts it. An optional singleton must remain a choice.
    if (required && command?.name === name) return null
    const control = choices
      ? required && choices.length === 1
        ? html`<input ref=${ref} name=${name} className="mono" readOnly value=${choices[0]!.label} style=${inputStyle} />`
        : html`
            <select ref=${ref} className="ap-select" name=${name} value=${value} onChange=${onInput}>
              <option value="">${required ? '선택…' : '(보내지 않음)'}</option>
              ${choices.map((choice, i) => html`<option key=${i} value=${String(i)}>${choice.label}</option>`)}
            </select>
          `
      : property.type === 'string' || property.type === 'integer' || property.type === 'number'
        ? html`<input ref=${ref} name=${name} type="text" inputMode=${property.type === 'string' ? 'text' : 'decimal'} value=${value} onInput=${onInput} style=${inputStyle} />`
        : html`<textarea ref=${ref} name=${name} rows=${2} className="mono" placeholder="JSON" value=${value} onInput=${onInput} style=${inputStyle} />`
    return html`
      <label key=${`${variantIndex}-${name}`}>
        <span>${memberTitle(name, property)} <small>${required ? choices?.length === 1 ? '자동' : '필수' : '선택'}${format && ` · ${format}`}</small></span>
        ${control}
        ${hint && html`<small>${hint}</small>`}
      </label>
    `
  }

  return html`
    <div className="la-command" data-testid="addon-action-form" aria-busy=${busy}>
      ${!showRaw && !row && variants!.length > 1 && html`
        <label>
          <span>할 일</span>
          <select className="ap-select" data-testid="addon-action-variant" value=${String(variantIndex)}
            onChange=${(e: SyntheticEvent) => { setVariantIndex(Number((e.target as HTMLSelectElement).value)); setDraft({}) }}>
            ${variants!.map((item, i) => html`<option key=${i} value=${String(i)}>
              ${actionTitle(item) ?? `작업 ${i + 1}`}
            </option>`)}
          </select>
        </label>
      `}
      ${!showRaw && html`
        ${!row && variants!.length === 1 && title && html`<strong>${title}</strong>`}
        ${about && html`<p>${about}</p>`}
      `}
      ${showRaw
        ? html`
            <label>
              <span>요청 내용 직접 입력</span>
              <small>아래 입력 형식에 맞춰 JSON 객체 한 개를 작성하세요. 이 내용으로 실행됩니다.</small>
              <textarea rows=${3} className="mono" value=${rawJson} style=${inputStyle}
                onInput=${(e: SyntheticEvent) => setRawJson((e.target as HTMLTextAreaElement).value)} />
            </label>
          `
        : Object.entries(open!.properties as Json).map(([name, property], index) => field(name, property, index))}
      ${unavailable && html`<p role="status">${unavailable}</p>`}
      <div className="la-toolbar">
        <button type="button" className="btn-primary" disabled=${!!unavailable || busy} onClick=${submit}>
          ${busy ? '요청 중…' : row ? row.title : showRaw || !title ? '액션 실행' : title}
        </button>
        ${row && html`<button type="button" className="btn-ghost" disabled=${busy} onClick=${row.onCancel}>취소</button>`}
        ${rawMode && variant !== null && html`
          <button type="button" className="btn-ghost" onClick=${() => setRawMode(false)}>입력 폼으로 돌아가기</button>
        `}
      </div>
      ${!row && html`<details>
        <summary>고급 입력 · 명령과 입력 형식 보기</summary>
        ${variant && !showRaw && html`
          <p>직접 작성하면 위에서 입력한 값은 전송되지 않습니다.</p>
          <button type="button" className="btn-ghost" onClick=${() => setRawMode(true)}>JSON 직접 입력</button>
        `}
        <pre className="mono" style=${{ whiteSpace: 'pre-wrap', fontSize: 'var(--fs-11)' }}>${JSON.stringify(schema, null, 2)}</pre>
      </details>`}
    </div>
  `
}
