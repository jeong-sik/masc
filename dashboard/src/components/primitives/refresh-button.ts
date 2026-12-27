/**
 * The refresh button of a workspace toolbar.
 *
 * A press starts a read. From the press until the read ends the button says
 * so, so a slow server never leaves a press unanswered. A read often ends
 * within a few frames: the in-flight label would flash unread and the press
 * would look unanswered, so the label stays until `REFRESH_MIN_BUSY_MS` after
 * the press at the least.
 *
 * Every press is taken. One that comes while a read is out starts the read
 * again, and the label then follows that later read: a request that never
 * answers must not leave the operator with a button that does nothing. A read
 * through `resourceCache.fetch` with `reason: 'manual'` ends the request it
 * replaces; a loader of its own that cannot is left to finish unseen.
 *
 * The button is always as wide as the wider of its two labels (see
 * `.refresh-btn` in primitives.css): the toolbar holds still when the label
 * changes. Given an icon it is a square icon button instead: the label is its
 * name, and a spinner takes the icon's place while a read is out.
 */
import { html } from '../../lib/html'
import { useEffect, useRef, useState, type MouseEvent, type ReactNode } from 'react'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { InlineSpinner } from '../common/inline-spinner'

export interface RefreshButtonProps {
  /** Starts the read. Its promise ends when the read does, whatever the
   *  outcome; showing a failure stays with the caller. */
  readonly onRefresh: () => Promise<unknown>
  /** Names what is read again when "새로고침" alone would be ambiguous. */
  readonly label?: string
  /** Add the nearby heading to the accessible name when adjacent sections
   *  use the same short button label. */
  readonly targetLabel?: string
  /** A read the screen started itself, on mount or after a change, is out.
   *  The button says so as it does for a press, and holds as still. */
  readonly reading?: boolean
  /** A read that would discard edits asks first. Opening the dialog does
   *  not start the busy timer. The caller owns the confirmed read. */
  readonly openConfirmation?: () => void
  /** Drawn in place of the label, for a row with no room for words (a
   *  phone's list head). The label stays the button's accessible name. */
  readonly icon?: ReactNode
}

const DEFAULT_LABEL = '새로고침'

/** Kept about as wide as "새로고침": a longer in-flight label would widen the
 *  resting button and give it more side padding than its neighbours. */
export const REFRESH_BUSY_LABEL = '읽는 중…'

/** What a press does while a read is out, for the pointer that waits on it. */
export const REFRESH_AGAIN_HINT = '다시 누르면 처음부터 다시 읽습니다'

/** How long after a press the in-flight label comes down at the earliest. */
export const REFRESH_MIN_BUSY_MS = 400

export function RefreshButton(props: RefreshButtonProps) {
  return useRefreshButton(props).button
}

/** A toolbar that hides a successful retry can keep the button mounted
 * until its own busy indication ends. Only this hook owns the timer. */
export function useRefreshButton(props: RefreshButtonProps) {
  // The label is up: a read is out, or the label's minimum time is not over.
  const [busy, setBusy] = useState(false)
  // The label comes down for the press that put it up last. An earlier press,
  // whose read or minimum time ends while a later read is out, leaves it up.
  const lastPress = useRef(0)
  // A read may end after the toolbar is gone, and the page with it. Nothing is
  // left to show the label on, so the press leaves the state alone then.
  const shown = useRef(true)
  useEffect(() => {
    shown.current = true
    return () => { shown.current = false }
  }, [])

  const label = props.label ?? DEFAULT_LABEL
  const iconOnly = props.icon !== undefined
  const name = props.targetLabel ? `${props.targetLabel} ${label}` : iconOnly ? label : props.label
  const shownBusy = busy || props.reading === true

  const press = async () => {
    lastPress.current += 1
    const thisPress = lastPress.current
    setBusy(true)
    const shownLongEnough = new Promise<void>((resolve) => {
      setTimeout(resolve, REFRESH_MIN_BUSY_MS)
    })
    try {
      await props.onRefresh()
    } finally {
      await shownLongEnough
      if (shown.current && lastPress.current === thisPress) setBusy(false)
    }
  }

  // Never disabled: the next press is the way out of a read that does not end.
  const button = html`
    <button
      type="button"
      className=${iconOnly ? 'btn-ghost refresh-btn refresh-btn--icon' : 'btn-ghost refresh-btn'}
      aria-busy=${shownBusy}
      aria-label=${shownBusy && name ? `${name} · ${REFRESH_BUSY_LABEL}` : name}
      aria-haspopup=${props.openConfirmation ? 'dialog' : undefined}
      title=${shownBusy ? REFRESH_AGAIN_HINT : undefined}
      data-label=${iconOnly ? undefined : label}
      data-busy-label=${iconOnly ? undefined : REFRESH_BUSY_LABEL}
      onKeyDown=${props.openConfirmation ? preventRepeatedEnter : undefined}
      onClick=${(event: MouseEvent<HTMLButtonElement>) => {
        if (!props.openConfirmation) return void press()
        event.currentTarget.focus({ preventScroll: true })
        props.openConfirmation()
      }}
    >
      ${iconOnly
        ? (shownBusy ? html`<${InlineSpinner} size="sm" tone="muted" />` : props.icon)
        : (shownBusy ? REFRESH_BUSY_LABEL : label)}
    </button>
  `
  return { button, busy: shownBusy }
}
