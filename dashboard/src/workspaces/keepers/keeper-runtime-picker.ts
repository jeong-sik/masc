/**
 * The Keeper runtime picker: the Keeper config tab's editor for a
 * `runtime_target` field.
 *
 * The schema lists every declared lane and every enabled runtime, a few
 * hundred values. The field shows the value it holds and a button. The button
 * opens the lanes and runtimes known to answer (runtime-target-offer.ts), as
 * #58265 chose, and says how many others a search finds. A search lists them
 * too, under their readiness group: not answered yet, resting, blocked. After
 * a restart nothing reads verified, a runtime never called never would, and a
 * failed one stays blocked until called again, so without the search the
 * field could not reach them. Standing comes from
 * the server (runtime-resolved), read through the shared `runtime:resolved`
 * cache entry. Until that document is read, the runtime select every other
 * `runtime_target` field uses stands in; it says when the read failed.
 */

import { useRovingButtons } from '../../components/primitives/use-manual-tabs'
import { html } from '../../lib/html'
import { focusNavigationControl, isDismissEscape, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { useCallback, useId, useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import {
  NO_RUNTIME_ASSIGNMENT_LABEL,
  RUNTIME_REFRESH_FAILED_NOTICE,
  RuntimeTargetSelect,
  type RuntimeControlLabel,
} from '../runtime/runtime-target-select'
import {
  LATER_READINESS,
  readinessLabel,
  runtimeTargetOffer,
  targetChoiceId,
  targetGroupDetail,
  type LaterReadiness,
  type RuntimeTargetOffer,
  type TargetChoice,
} from '../runtime/runtime-target-offer'
import { choiceRow, currentValue } from './keeper-runtime-picker-rows'
import { useRuntimeResolved } from './keeper-runtime-resolved'
import './keeper-runtime-picker.css'

export interface KeeperRuntimePickerProps {
  readonly control?: RuntimeControlLabel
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
  const searchRef = useRef<HTMLInputElement>(null)
  // The fallback select can still own focus when the initial read resolves.
  // Sample it as React detaches the ref, before the browser clears focus.
  const restoreFocus = useRef(false)
  const fallbackRef = useCallback((node: HTMLSelectElement | null) => {
    if (!node) return
    return () => { restoreFocus.current = node.ownerDocument.activeElement === node }
  }, [])

  const resolved = resolvedObs.kind === 'value' ? resolvedObs.data : null
  const view = useMemo(
    () =>
      resolved === null
        ? null
        : runtimeTargetOffer(props.choices, resolved, { current: props.value, saved: props.saved }, query),
    [props.choices, resolved, props.value, props.saved, query],
  )

  // What is not known to answer is listed once a name is searched, so the
  // list a person opens still holds only what works.
  const searching = query.trim() !== ''
  const groups = useMemo(() => (view === null || !searching ? [] : laterGroups(view)), [view, searching])
  const others = view === null ? 0 : laterCount(view)

  const later = groups[0]?.choices[0]
  const first = view?.lanes[0]?.id ?? view?.runtimes[0]?.id ?? (later === undefined ? '' : targetChoiceId(later))
  const button = useRovingButtons(first, searchRef)

  useLayoutEffect(() => {
    if (!restoreFocus.current) return
    restoreFocus.current = false
    const toggle = toggleRef.current
    if (toggle && toggle.ownerDocument.activeElement === toggle.ownerDocument.body) toggle.focus()
  }, [view])

  if (view === null) {
    return html`
      <${RuntimeTargetSelect}
        className="kp-input"
        label=${props.fullKey}
        control=${props.control}
        selectRef=${fallbackRef}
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
  const onPanelKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (!isUnmodifiedKeyDown(event)) return
    if (isDismissEscape(event)) {
      event.preventDefault()
      close()
      return
    }
    const selector = 'button[data-choice]'
    if (event.target === searchRef.current) {
      // Keep Home, End and text selection in the search input.
      if (event.key !== 'ArrowDown' && event.key !== 'ArrowUp') return
      const choices = event.currentTarget.querySelectorAll<HTMLButtonElement>(selector)
      if (!choices.length) return
      event.preventDefault()
      choices[event.key === 'ArrowDown' ? 0 : choices.length - 1]?.focus()
    } else if (event.key === 'ArrowUp' && event.target === event.currentTarget.querySelector(selector)) {
      event.preventDefault()
      searchRef.current?.focus()
    } else {
      focusNavigationControl(event, selector, 'vertical')
    }
  }
  const nothingListed = view.lanes.length === 0 && view.runtimes.length === 0 && groups.length === 0
  const refreshFailed = resolvedObs.kind === 'value' && resolvedObs.refreshError !== undefined

  return html`
    <div
      className="kp-rtpick"
      role="group"
      aria-label=${props.control ? undefined : props.fullKey}
      aria-labelledby=${props.control?.['aria-labelledby']}
    >
      <div className="kp-rtpick-current">
        ${currentValue(view.current, view.saved, props.value !== props.saved, `${panelId}-current`)}
        <button
          ref=${toggleRef}
          id=${props.control?.id}
          aria-labelledby=${props.control ? `${props.control['aria-labelledby']} ${panelId}-action` : undefined}
          aria-describedby=${[`${panelId}-current`, props.control?.['aria-describedby']].filter(Boolean).join(' ')}
          type="button"
          className="btn-ghost"
          aria-expanded=${open}
          aria-controls=${open ? panelId : undefined}
          onClick=${() => (open ? close() : setOpen(true))}
        >
          <span id=${`${panelId}-action`}>바꾸기</span>
        </button>
      </div>
      ${refreshFailed && html`<p className="kp-rtpick-sub" role="status">${RUNTIME_REFRESH_FAILED_NOTICE}</p>`}

      ${open && html`
        <div id=${panelId} className="kp-rtpick-panel" onKeyDown=${onPanelKeyDown}>
          <input
            ref=${searchRef}
            type="search"
            aria-describedby=${`${panelId}-hint`}
            className="kp-input"
            placeholder="이름으로 찾기"
            aria-label="런타임 찾기"
            autoFocus
            value=${query}
            onInput=${(e: SyntheticEvent) => setQuery((e.currentTarget as HTMLInputElement).value)}
          />
          <div className="kp-rtpick-sub" id=${`${panelId}-hint`}>
            ${!searching && others > 0 && `응답이 확인되지 않은 레인·런타임 ${others}개는 이름으로 찾으면 나와요 · `}↑↓ 이동 · Enter 선택 · Esc 닫기
          </div>
          <div role="status" className=${nothingListed ? 'kp-rtpick-sub' : 'sr-only'}>
            ${nothingListed
              ? searching ? '찾는 이름이 없어요.' : '응답이 확인된 레인·런타임이 없어요.'
              : [`레인 ${view.lanes.length}개`, `런타임 ${view.runtimes.length}개`, ...groups.map((group) => `${readinessLabel(group.readiness)} ${group.choices.length}개`)].join(' · ')}
          </div>
          <div className="kp-rtpick-scroll" role="toolbar" aria-orientation="vertical" aria-label="런타임 검색 결과">
            ${view.lanes.length > 0 && html`
              <section aria-label="레인">
                <h4 className="kp-rtpick-head">레인</h4>
                <ul className="kp-rtpick-list">${view.lanes.map((lane) => choiceRow({ kind: 'lane', lane }, props.value, pick, button))}</ul>
              </section>
            `}
            ${view.runtimes.length > 0 && html`
              <section aria-label="런타임">
                <h4 className="kp-rtpick-head">런타임</h4>
                <ul className="kp-rtpick-list">${view.runtimes.map((runtime) => choiceRow({ kind: 'runtime', runtime }, props.value, pick, button))}</ul>
              </section>
            `}
            ${groups.map((group) => html`
              <section key=${group.readiness} aria-label=${readinessLabel(group.readiness)}>
                <h4 className="kp-rtpick-head">${readinessLabel(group.readiness)}</h4>
                <ul className="kp-rtpick-list">
                  ${group.choices.map((choice) => choiceRow(choice, props.value, pick, button, { detail: targetGroupDetail(choice) }))}
                </ul>
              </section>
            `)}
          </div>
        </div>
      `}
    </div>
  `
}

interface LaterGroup {
  readonly readiness: LaterReadiness
  readonly choices: readonly TargetChoice[]
}

/** The readiness groups after what answers that hold anything, lanes first. */
function laterGroups(view: RuntimeTargetOffer): readonly LaterGroup[] {
  return LATER_READINESS.flatMap((readiness) => {
    const group = view[readiness]
    const choices: TargetChoice[] = [
      ...group.lanes.map((lane) => ({ kind: 'lane', lane }) as const),
      ...group.runtimes.map((runtime) => ({ kind: 'runtime', runtime }) as const),
    ]
    return choices.length === 0 ? [] : [{ readiness, choices }]
  })
}

function laterCount(view: RuntimeTargetOffer): number {
  return LATER_READINESS.reduce((sum, readiness) => sum + view[readiness].lanes.length + view[readiness].runtimes.length, 0)
}
