/**
 * The Keeper runtime picker (Keeper config tab, `runtime.assignments.runtime`).
 *
 * The schema lists every declared lane and every enabled runtime, a few
 * hundred values in file order. The picker shows the picked value with every
 * candidate and its standing, one line per lane (a standing dot per
 * candidate), and the runtimes grouped by account behind one fold; deferred
 * and blocked runtimes fold again inside their account. Standing comes from
 * the server (runtime-resolved), read through the `runtime:resolved` cache
 * entry the Quotas and Lanes tabs also read. Until that document is read, the
 * plain list stands in and says why.
 */

import { html } from '../../lib/html'
import { useMemo, useState, type SyntheticEvent } from 'react'
import { runtimePickerRows } from './keeper-runtime-picker-model'
import {
  accountGroup,
  ChoiceButton,
  countsSummary,
  laneRow,
  pickedBlock,
  UNKNOWN_STANDING,
  type FoldContext,
} from './keeper-runtime-picker-rows'
import { useRuntimeResolved } from './keeper-runtime-resolved'
import './keeper-runtime-picker.css'

export interface KeeperRuntimePickerProps {
  /** The field's full key; names the control for assistive tech and tests. */
  readonly fullKey: string
  readonly choices: readonly string[]
  /** The picked value: the draft when there is one, else the saved value. */
  readonly value: string
  /** The value the Keeper's config holds now. */
  readonly saved: string
  readonly onPick: (value: string) => void
}

/** The schema's list as it was before: names only. Stands in while the
 *  runtime document is loading or could not be read. */
function PlainSelect(props: KeeperRuntimePickerProps & { readonly note: string }) {
  return html`
    <div className="kp-rtpick">
      <select
        className="kp-input"
        aria-label=${props.fullKey}
        value=${props.value}
        onChange=${(e: SyntheticEvent) => props.onPick((e.currentTarget as HTMLSelectElement).value)}
      >
        ${props.choices.map((v) => html`<option key=${v} value=${v}>${v}</option>`)}
      </select>
      <span className="kp-rtpick-note" role="status">${props.note}</span>
    </div>
  `
}

export function KeeperRuntimePicker(props: KeeperRuntimePickerProps) {
  const { observed: resolvedObs, nowUnix } = useRuntimeResolved()
  const [query, setQuery] = useState('')
  const [openedWith] = useState(props.value)

  const resolved = resolvedObs.kind === 'value' ? resolvedObs.data : null
  const rows = useMemo(
    () => (resolved === null ? null : runtimePickerRows(props.choices, resolved, props.value, query)),
    [props.choices, resolved, props.value, query],
  )

  if (rows === null) {
    const note = resolvedObs.kind === 'loading'
      ? '런타임 상태를 읽는 중이에요. 이름만 보여요.'
      : '런타임 상태를 읽지 못했어요. 이름만 보여요.'
    return html`<${PlainSelect} ...${props} note=${note} />`
  }

  const fold: FoldContext = { mode: query.trim() === '' ? 'browse' : 'search', openedWith }
  return html`
    <div className="kp-rtpick" role="group" aria-label=${props.fullKey}>
      <input
        type="search"
        className="kp-input"
        placeholder="레인·런타임·모델 이름으로 찾기"
        aria-label="런타임 찾기"
        value=${query}
        onInput=${(e: SyntheticEvent) => setQuery((e.currentTarget as HTMLInputElement).value)}
      />
      ${pickedBlock(rows, props.saved, props.value, nowUnix)}

      <section aria-label="레인">
        <h4 className="kp-rtpick-head">레인 ${rows.lanes.length}개</h4>
        ${rows.lanes.length === 0
          ? html`<p className="kp-rtpick-note">찾는 이름의 레인이 없어요.</p>`
          : html`<ul className="kp-rtpick-list">${rows.lanes.map((lane) => laneRow(lane, props.value, props.onPick))}</ul>`}
      </section>

      <details
        key=${`runtimes:${fold.mode}`}
        className="kp-rtpick-runtimes"
        open=${fold.mode === 'search' || rows.accounts.some((a) => [...a.open, ...a.heldBack].some((rt) => rt.id === openedWith))}
      >
        <summary>
          <span className="kp-rtpick-name">런타임 직접 고르기</span>
          <span className="kp-rtpick-note">${countsSummary(rows)}</span>
        </summary>
        ${rows.accounts.map((account) => accountGroup(account, props.value, props.onPick, nowUnix, fold))}
      </details>

      ${rows.unmatched.length > 0 && html`
        <section aria-label="상태 문서에 없는 값">
          <h4 className="kp-rtpick-head">상태 문서에 없는 값 ${rows.unmatched.length}개</h4>
          <ul className="kp-rtpick-list">
            ${rows.unmatched.map((id) => html`
              <li key=${id}>
                <${ChoiceButton} id=${id} selected=${id === props.value} onPick=${props.onPick}>
                  <span className="kp-rtpick-id mono">${id}</span> <span className="kp-pill">${UNKNOWN_STANDING}</span>
                </${ChoiceButton}>
              </li>
            `)}
          </ul>
        </section>
      `}
    </div>
  `
}
