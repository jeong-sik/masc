/**
 * Row actions a package declares (`[interface].presentation.actions`), offered on the rows they read.
 *
 * The server judges each declared action against the worker's schema and sends the verdicts as `row_actions`
 * (lib/lane_addon/lane_addon_row_action.mli). This module only reads them: the package's `fixed` values and the
 * row's own values are locked, and the operator fills the members left and sends. The filled action goes through the same
 * request as the action form, so a row action is a shorter way to write an action, not a new permission.
 */

import { useId, useRef, useState } from 'react'
import { DialogOverlay } from '../../components/common/dialog'
import { formatTimestampKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { actionGuide, fieldGuide } from './addon-action-guide'
import { actionVariants, hasUnsafeNumber, LaneAddonActionForm, readingCaption, readingValue } from './addon-instance-detail'
import type { LaneAddonInstanceRow } from './types'

const ROWS_SHOWN = 5

type Json = Record<string, unknown>

type Verdict =
  | { readonly kind: 'offered'; readonly branch: number | null }
  | { readonly kind: 'refused' }

export interface RowAction {
  readonly laneId: string
  readonly label: string
  readonly fixed: Json
  readonly fromRow: readonly (readonly [member: string, path: readonly string[]])[]
  readonly verdict: Verdict
}

export type RowActions =
  | { readonly kind: 'none' }
  /** The package declares row actions; no worker has advertised its action schema yet. */
  | { readonly kind: 'waiting' }
  | { readonly kind: 'unreadable' }
  | { readonly kind: 'judged'; readonly actions: readonly RowAction[] }

/** One action filled from one row. */
export type RowOffer =
  | { readonly kind: 'ready'; readonly variant: Json; readonly locked: Json }
  | { readonly kind: 'blocked'; readonly reason: string }

function readVerdict(value: unknown, index: number): Verdict | null {
  if (!isRecord(value) || value.index !== index) return null
  if (isRecord(value.refused)) return { kind: 'refused' }
  const offered = value.offered
  if (!isRecord(offered)) return null
  const branch = offered.branch
  if (branch !== null && !(typeof branch === 'number' && Number.isInteger(branch) && branch >= 0)) return null
  return { kind: 'offered', branch }
}

function readPaths(value: unknown): RowAction['fromRow'] | null {
  if (!isRecord(value)) return null
  const paths: [string, readonly string[]][] = []
  for (const [member, path] of Object.entries(value)) {
    if (!Array.isArray(path) || path.length === 0 || !path.every((key) => typeof key === 'string')) return null
    paths.push([member, path])
  }
  return paths
}

/** Reads the declared actions together with the server's verdict on each, by declaration position. */
export function rowActionsOf(instance: LaneAddonInstanceRow): RowActions {
  const declared = instance.package?.presentation?.actions
  if (declared === undefined) return { kind: 'none' }
  if (instance.row_actions === null) return { kind: 'waiting' }
  if (!Array.isArray(declared) || !Array.isArray(instance.row_actions) || declared.length !== instance.row_actions.length) {
    return { kind: 'unreadable' }
  }
  const actions: RowAction[] = []
  for (const [index, action] of declared.entries()) {
    const verdict = readVerdict(instance.row_actions[index], index)
    const fromRow = isRecord(action) ? readPaths(action.from_row) : null
    if (!isRecord(action) || typeof action.lane_id !== 'string' || typeof action.label !== 'string'
      || !isRecord(action.fixed) || fromRow === null || verdict === null) return { kind: 'unreadable' }
    actions.push({ laneId: action.lane_id, label: action.label, fixed: action.fixed, fromRow, verdict })
  }
  return { kind: 'judged', actions }
}

type RowValue =
  | { readonly kind: 'present'; readonly value: unknown }
  /** The row does not have the key: the package offers nothing on this row now. */
  | { readonly kind: 'absent' }
  /** A step on the path is not an object, the value is null, or a number arrived rounded. */
  | { readonly kind: 'wrong_shape' }

/** Reads one path as `Lane_addon_presentation.row_value` does. */
function rowValue(fields: unknown, path: readonly string[]): RowValue {
  let value = fields
  for (const key of path) {
    if (!isRecord(value)) return { kind: 'wrong_shape' }
    if (!Object.hasOwn(value, key)) return { kind: 'absent' }
    value = value[key]
  }
  return value === null || value === undefined || hasUnsafeNumber(value) ? { kind: 'wrong_shape' } : { kind: 'present', value }
}

/** The one alternative the server chose, or undefined when it refused or the schema has none there. */
function variantOf(schema: Json, action: RowAction): Json | undefined {
  return action.verdict.kind === 'offered' ? actionVariants(schema)?.[action.verdict.branch ?? 0] : undefined
}

export function fillFromRow(schema: Json, action: RowAction, fields: unknown): RowOffer {
  const variant = variantOf(schema, action)
  if (action.verdict.kind === 'refused' || variant === undefined) {
    return { kind: 'blocked', reason: '플러그인이 선언한 작업과 입력 형식이 맞지 않습니다.' }
  }
  const locked: [string, unknown][] = Object.entries(action.fixed)
  for (const [member, path] of action.fromRow) {
    const read = rowValue(fields, path)
    if (read.kind === 'absent') return { kind: 'blocked', reason: '지금은 이 항목에서 할 수 없습니다.' }
    if (read.kind === 'wrong_shape') return { kind: 'blocked', reason: `플러그인이 보낸 값의 형식이 맞지 않습니다: ${path.join('.')}` }
    locked.push([member, read.value])
  }
  return { kind: 'ready', variant, locked: Object.fromEntries(locked) }
}

/** The dashboard's own name when `kind` alone tells the action; the package's label for every other action. */
function titleOf(instance: LaneAddonInstanceRow, schema: Json, action: RowAction): string {
  const variant = Object.keys(action.fixed).join() === 'kind' ? variantOf(schema, action) : undefined
  const guide = variant && actionGuide(instance.addon_id, variant, 0, false)
  return guide?.translated ? guide.title : action.label
}

type Fact = { readonly label: string; readonly value: string }

interface OpenForm {
  readonly title: string
  readonly subject: string
  /** The members the row filled, then what the package shows of the row: rows with one title can be told apart. */
  readonly filled: readonly Fact[]
  readonly readings: readonly Fact[]
  readonly offer: Extract<RowOffer, { kind: 'ready' }>
}

function filledFacts(instance: LaneAddonInstanceRow, action: RowAction, { variant, locked }: OpenForm['offer']): Fact[] {
  const { translated } = actionGuide(instance.addon_id, variant, 0, false)
  return action.fromRow.map(([member]) => {
    const property = (variant.properties as Json)[member]
    const value = locked[member]
    return {
      label: fieldGuide(member, isRecord(property) ? property : {}, translated).label,
      value: typeof value === 'string' ? value : JSON.stringify(value),
    }
  })
}

function readingFacts(instance: LaneAddonInstanceRow, action: RowAction, fields: unknown): Fact[] {
  return (instance.package?.presentation?.readings ?? []).filter((reading) => reading.lane_id === action.laneId)
    .flatMap((reading) => {
      const read = readingValue(reading, fields)
      const { label, suffix } = readingCaption(reading)
      return read.kind === 'value' ? [{ label, value: read.text + suffix }] : []
    })
}

function Facts({ facts }: { readonly facts: readonly Fact[] }) {
  return html`<dl>${facts.map(({ label, value }, index) => html`<div key=${index}><dt>${label}</dt><dd>${value}</dd></div>`)}</dl>`
}

function sameOffer(left: RowOffer, right: RowOffer): boolean {
  return left.kind === 'ready' && right.kind === 'ready'
    && JSON.stringify([left.variant, left.locked]) === JSON.stringify([right.variant, right.locked])
}

/** Mount with a key per worker incarnation, so an open form never crosses workers. */
export function AddonRowActions({ instance, schema, rows, unavailable, send }: {
  readonly instance: LaneAddonInstanceRow
  readonly schema: Json
  readonly rows: readonly Json[]
  readonly unavailable: string | null
  /** Sends one action. Resolves to why it was not sent, or null once the server took it. */
  readonly send: (action: Json) => Promise<string | null>
}) {
  const titleId = useId()
  const firstField = useRef<HTMLElement | null>(null)
  const sending = useRef(false)
  const [showAll, setShowAll] = useState(false)
  const [form, setForm] = useState<OpenForm | null>(null)
  const [problem, setProblem] = useState<string | null>(null)

  const declared = rowActionsOf(instance)
  if (declared.kind === 'none' || declared.kind === 'waiting') return null
  if (declared.kind === 'unreadable') {
    return html`<p className="la-notice" role="alert">항목별 작업 정보를 읽을 수 없습니다. 플러그인 버전을 확인하세요.</p>`
  }

  const items = rows
    .map((row) => ({
      row,
      offers: declared.actions
        .filter((action) => row.lane_id === `${instance.instance_id}/${action.laneId}`)
        .map((action) => ({ action, offer: fillFromRow(schema, action, row.fields) })),
      at: typeof row.observed_at === 'number' ? row.observed_at : null,
    }))
    .filter((item) => item.offers.length > 0)
    .sort((left, right) => (right.at ?? -Infinity) - (left.at ?? -Infinity) || 0)
  // An open form outlives the rows, so a refresh cannot take what the operator typed.
  if (items.length === 0 && form === null) return null
  const shown = showAll ? items : items.slice(0, ROWS_SHOWN)

  const submit = async ({ offer }: OpenForm, action: Json) => {
    // A refresh may have replaced the rows while the form was open: the values it locked must still be on offer.
    if (!items.some((item) => item.offers.some((current) => sameOffer(current.offer, offer)))) {
      setProblem('그사이 항목이 바뀌었습니다. 닫고 다시 열어 주세요.')
      return
    }
    sending.current = true
    setProblem(null)
    try {
      const refusal = await send(action)
      setProblem(refusal)
      if (refusal === null) setForm(null)
    } finally {
      sending.current = false
    }
  }
  const close = () => {
    if (sending.current) return
    setForm(null)
    setProblem(null)
  }

  return html`
    <section className="la-row-actions" data-testid="addon-row-actions" aria-labelledby=${`${titleId}-list`}>
      <h3 id=${`${titleId}-list`}>항목별 작업</h3>
      ${unavailable && html`<p role="status">${unavailable}</p>`}
      <ul>
        ${shown.map(({ row, offers, at }, rowIndex) => {
          const subjectId = `${titleId}-${rowIndex}`
          const subject = typeof row.title === 'string' ? row.title : instance.title
          const reasons = [...new Set(offers.flatMap(({ offer }) => offer.kind === 'blocked' ? [offer.reason] : []))]
          return html`
            <li key=${rowIndex}>
              <div>
                <span id=${subjectId}>${subject}</span>
                ${at !== null && html`<small>${formatTimestampKo(at)}</small>`}
                ${reasons.map((reason) => html`<small key=${reason}>${reason}</small>`)}
              </div>
              <div className="la-toolbar">
                ${offers.map(({ action, offer }) => {
                  const title = titleOf(instance, schema, action)
                  return html`
                    <button key=${action.label} type="button" className="btn-ghost" aria-describedby=${subjectId}
                      disabled=${unavailable !== null || offer.kind === 'blocked'}
                      onClick=${() => {
                        if (offer.kind === 'blocked') return
                        setProblem(null)
                        setForm({
                          title, subject, offer,
                          filled: filledFacts(instance, action, offer), readings: readingFacts(instance, action, row.fields),
                        })
                      }}>${title}</button>
                  `
                })}
              </div>
            </li>
          `
        })}
      </ul>
      ${items.length > shown.length && html`
        <button type="button" className="btn-ghost" onClick=${() => setShowAll(true)}>${items.length - shown.length}개 더 보기</button>
      `}
      ${form !== null && html`
        <${DialogOverlay} labelledBy=${titleId} onClose=${close} initialFocusRef=${firstField}
          overlayClass="fixed inset-0 z-[var(--z-modal)] grid place-items-center bg-black/60 p-4"
          panelClass="la-row-form">
          <h2 id=${titleId}>${form.title}</h2>
          <p>${form.subject}</p>
          <${Facts} facts=${form.filled} />
          ${form.readings.length > 0 && html`<details><summary>이 항목 자세히 보기</summary><${Facts} facts=${form.readings} /></details>`}
          ${problem && html`<p className="la-notice" role="alert">${problem}</p>`}
          <${LaneAddonActionForm} schema=${form.offer.variant} addon=${instance.addon_id} unavailable=${unavailable}
            row=${{ locked: form.offer.locked, title: form.title, firstField, onCancel: close }}
            onSubmit=${(action: Json) => submit(form, action)} onInvalid=${setProblem} />
        <//>
      `}
    </section>
  `
}
