/**
 * The Keeper runtime picker: the Keeper config tab's editor for a
 * `runtime_target` field.
 *
 * The schema lists every declared lane and every enabled runtime, a few
 * hundred values in file order. The picker shows the picked value with every
 * candidate and its standing, one line per lane (a standing dot per
 * candidate), and the runtimes grouped by account behind one fold; deferred
 * and blocked runtimes fold again inside their account. Standing comes from
 * the server (runtime-resolved), read through the shared `runtime:resolved`
 * cache entry. Until that document is read, the runtime select every other
 * `runtime_target` field uses stands in; it says when the read failed.
 */

import { html } from '../../lib/html'
import { useMemo, useState, type SyntheticEvent } from 'react'
import { NO_RUNTIME_ASSIGNMENT_LABEL, RuntimeTargetSelect } from '../runtime/runtime-target-select'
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

export function KeeperRuntimePicker(props: KeeperRuntimePickerProps) {
  const { observed: resolvedObs, nowUnix } = useRuntimeResolved()
  const [query, setQuery] = useState('')
  // The value the field held when it opened. A fold that holds it opens once,
  // then stays as the operator leaves it while they pick other values.
  const [openedWith] = useState(props.value)

  const resolved = resolvedObs.kind === 'value' ? resolvedObs.data : null
  const rows = useMemo(
    () => (resolved === null ? null : runtimePickerRows(props.choices, resolved, props.value, query)),
    [props.choices, resolved, props.value, query],
  )

  if (rows === null) {
    return html`
      <${RuntimeTargetSelect}
        className="kp-input"
        label=${props.fullKey}
        values=${props.choices}
        value=${props.value}
        emptyLabel=${NO_RUNTIME_ASSIGNMENT_LABEL}
        emptySelectable=${false}
        onChange=${props.onPick}
      />
    `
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
          ? html`<p className="kp-rtpick-note">${fold.mode === 'search' ? '찾는 이름의 레인이 없어요.' : '선언된 레인이 없어요.'}</p>`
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
