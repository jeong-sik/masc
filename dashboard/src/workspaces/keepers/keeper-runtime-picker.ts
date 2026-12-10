/**
 * The Keeper runtime picker: the Keeper config tab's editor for a
 * `runtime_target` field.
 *
 * The schema lists every declared lane and every enabled runtime, a few
 * hundred values. The field shows the value it holds and a button. The button
 * opens a search over the lanes and runtimes known to answer
 * (keeper-runtime-picker-model.ts); nothing else is listed. Standing comes from
 * the server (runtime-resolved), read through the shared `runtime:resolved`
 * cache entry. Until that document is read, the runtime select every other
 * `runtime_target` field uses stands in; it says when the read failed.
 */

import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import { useId, useMemo, useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import {
  NO_RUNTIME_ASSIGNMENT_LABEL,
  RUNTIME_REFRESH_FAILED_NOTICE,
  RuntimeTargetSelect,
} from '../runtime/runtime-target-select'
import { runtimePickerView } from './keeper-runtime-picker-model'
import { choiceRow, currentValue } from './keeper-runtime-picker-rows'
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
  const resolvedObs = useRuntimeResolved()
  const [open, setOpen] = useState(false)
  const [query, setQuery] = useState('')
  const toggleRef = useRef<HTMLButtonElement>(null)
  const panelId = useId()

  const resolved = resolvedObs.kind === 'value' ? resolvedObs.data : null
  const view = useMemo(
    () =>
      resolved === null
        ? null
        : runtimePickerView(props.choices, resolved, { current: props.value, saved: props.saved }, query),
    [props.choices, resolved, props.value, props.saved, query],
  )

  if (view === null) {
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

  // The panel unmounts with focus inside it; focus goes back to the button
  // that opened it so a keyboard user keeps their place.
  const close = () => {
    setOpen(false)
    setQuery('')
    toggleRef.current?.focus()
  }
  // Picking the value the field already holds changes nothing: a new draft
  // would drop the config tab's preview of the same change.
  const pick = (id: string) => {
    if (id !== props.value) props.onPick(id)
    close()
  }
  const onPanelKeyDown = (event: KeyboardEvent) => {
    if (!isDismissEscape(event)) return
    event.preventDefault()
    close()
  }
  const nothingVerified = view.lanes.length === 0 && view.runtimes.length === 0
  const refreshFailed = resolvedObs.kind === 'value' && resolvedObs.refreshError !== undefined

  return html`
    <div className="kp-rtpick" role="group" aria-label=${props.fullKey}>
      <div className="kp-rtpick-current">
        ${currentValue(view.current, view.saved, props.value !== props.saved)}
        <button
          ref=${toggleRef}
          type="button"
          className="btn-ghost"
          aria-expanded=${open}
          aria-controls=${panelId}
          onClick=${() => (open ? close() : setOpen(true))}
        >
          바꾸기
        </button>
      </div>
      ${refreshFailed && html`<p className="kp-rtpick-sub" role="status">${RUNTIME_REFRESH_FAILED_NOTICE}</p>`}

      ${open && html`
        <div id=${panelId} className="kp-rtpick-panel" onKeyDown=${onPanelKeyDown}>
          <input
            type="search"
            className="kp-input"
            placeholder="이름으로 찾기"
            aria-label="런타임 찾기"
            autoFocus
            value=${query}
            onInput=${(e: SyntheticEvent) => setQuery((e.currentTarget as HTMLInputElement).value)}
          />
          <div className="kp-rtpick-scroll">
            ${view.lanes.length > 0 && html`
              <section aria-label="레인">
                <h4 className="kp-rtpick-head">레인</h4>
                <ul className="kp-rtpick-list">${view.lanes.map((lane) => choiceRow({ kind: 'lane', lane }, props.value, pick))}</ul>
              </section>
            `}
            ${view.runtimes.length > 0 && html`
              <section aria-label="런타임">
                <h4 className="kp-rtpick-head">런타임</h4>
                <ul className="kp-rtpick-list">${view.runtimes.map((runtime) => choiceRow({ kind: 'runtime', runtime }, props.value, pick))}</ul>
              </section>
            `}
            ${nothingVerified && html`
              <p className="kp-rtpick-sub" role="status">
                ${query.trim() === '' ? '응답이 확인된 레인·런타임이 없어요.' : '찾는 이름 중 응답이 확인된 것이 없어요.'}
              </p>
            `}
          </div>
        </div>
      `}
    </div>
  `
}
