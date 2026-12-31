/**
 * Master-detail: a list beside what is picked from it.
 *
 * - Wide container: both panes side by side, 42% / 58%.
 * - Container under 768px (`primitives.css`): one pane at a time at the full
 *   height, with a switch between the two that names them.
 *
 * Which pane a narrow container shows is the reader's call, with three things
 * decided for them when the screen says what is selected (`selectionKey`):
 * - a click on a control marked `data-opens-detail` shows the detail,
 *   and a click on a control of the detail marked
 *   `data-opens-master` shows the list;
 * - with nothing selected the list is shown;
 * - a link to one item (`linkedKey`) shows the detail of that item once there
 *   is one. Until then the pane that was shown stays: the list, or the detail
 *   for as long as the screen keeps the item it was showing. What a screen
 *   selects in place of the linked item is not opened for it. The reader's
 *   first click or key in a pane ends the wait, and so does an address that
 *   stops naming an item. The screen can opt to show the list at its base
 *   address. Otherwise the reader keeps the pane they were using.
 *
 * Activating a row with the keyboard moves focus to the detail. Escape in
 * the detail returns focus to the row that opened it, or to the list pane.
 * Focus also follows when a pane is hidden or a focused control is removed.
 */

import { html } from '../../lib/html'
import { isMobileViewport } from '../../shell/shell-state'
import {
  type ReactNode,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import { tCommon } from '../../lib/copy'
import { isEditableTarget, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import { EmptyState } from '../common/feedback-state'
import { SplitHandle, useSplitSize } from './split-handle'

export interface MasterDetailProps {
  readonly master: ReactNode
  readonly detail: ReactNode
  /** Shown in the detail pane while `hasSelection` is false. */
  readonly emptyDetail?: ReactNode
  /**
   * Whether `detail` has something to say of what is selected: the item, or
   * that it is loading, or why it cannot be read. A link waits for it.
   */
  readonly hasSelection?: boolean
  /**
   * What is selected, `null` for nothing. Given, the detail pane is of that
   * item. Left out, the panes are two views with no pick between them.
   */
  readonly selectionKey?: string | number | null
  /** Keep this identity while the same detail acquires a different selection key. */
  readonly scrollIdentity?: object
  /**
   * The detail has a view of its own while no row is picked, as the whole
   * Add-on rack has. No row leads to it, so a phone keeps the switch beside
   * the list.
   */
  readonly detailWithoutPick?: boolean
  /** The item a link to this screen names, `null` for a link to the screen. */
  readonly linkedKey?: string | number | null
  /** Pass the same object across data refreshes and a new one when the reader follows the link again. */
  readonly linkRequest?: object
  /** Show the list on narrow screens when the address stops naming an item. */
  readonly showMasterOnUnlink?: boolean
  readonly onReturnToList?: () => void
  readonly onDetailVisibilityChange?: (visible: boolean) => void
  readonly masterLabel?: string
  readonly detailLabel?: string
  readonly className?: string
  /** Stable persistence ID for the split handle (`masc:split:md-<id>:v1`). */
  readonly splitId?: string
  /** Initial master pane width in px when resizable (default 420). */
  readonly defaultMasterWidth?: number
  readonly minMasterWidth?: number
  readonly maxMasterWidth?: number
  /** Enable draggable & keyboard-accessible split handle between panes (default true). */
  readonly resizable?: boolean
}

type Pane = 'master' | 'detail'
type Key = string | number

/** Only the control that picks an item opens it. Other lists in the pane
 * (such as attachments in a draft) have their own actions. */
const OPENER_SELECTOR = '[data-opens-detail]'

/** In the detail pane: a control that says it goes back to the list. */
const CLOSER_SELECTOR = '[data-opens-master]'

/**
 * Whether an event passed through a matching element inside the pane that hears it.
 * The path is the DOM's: React's event carries the DOM event and has no path of its own.
 */
function eventIn(event: Event | SyntheticEvent, selector: string): boolean {
  const path = 'nativeEvent' in event ? event.nativeEvent.composedPath() : event.composedPath()
  for (const node of path) {
    if (node === event.currentTarget) return false
    if (node instanceof Element && node.matches(selector)) return true
  }
  return false
}

/**
 * What a detail pane says when a link names an item the list does not hold.
 * The screen keeps that item selected and selects no other in its place, so
 * the reader is told why the detail is empty.
 */
export function LinkedItemAbsent(props: { readonly kind: string; readonly id: string; readonly class: string }) {
  return html`
    <div className=${props.class} role="status" data-testid="linked-item-absent">
      이 링크가 가리키는 ${props.kind}(<span className="mono">${props.id}</span>)가 목록에 없습니다.
    </div>
  `
}

export function MasterDetail(props: MasterDetailProps) {
  const showDetail = props.hasSelection ?? true
  const masterLabel = props.masterLabel ?? tCommon('listPane')
  const detailLabel = props.detailLabel ?? tCommon('detailPane')
  const resizable = props.resizable !== false
  const defaultMasterWidth = props.defaultMasterWidth ?? 420
  const minMasterWidth = props.minMasterWidth ?? 240
  const maxMasterWidth = props.maxMasterWidth ?? 760
  const rawSplitKey = (props.splitId ?? `${masterLabel}-${detailLabel}`)
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9가-힣_-]+/g, '-')
    .replace(/^-+|-+$/g, '') || 'default'
  const resolvedSplitId = `md-${rawSplitKey}`
  const containerRef = useRef<HTMLDivElement>(null)
  const splitRef = useRef<HTMLDivElement>(null)
  const masterRef = useRef<HTMLElement>(null)
  const switchRef = useRef<HTMLDivElement>(null)
  const detailRef = useRef<HTMLElement>(null)
  const listOpener = useRef<HTMLElement | null>(null)
  const returningByEscape = useRef(false)
  const { size: masterWidth, setSize: setMasterWidth } = useSplitSize({
    id: resolvedSplitId,
    defaultSize: defaultMasterWidth,
    min: minMasterWidth,
    max: maxMasterWidth,
  })

  const followsSelection = props.selectionKey !== undefined
  const nothingSelected = props.selectionKey === null
  // A row is the way into the detail: a phone needs no switch beside the list.
  const rowsOpenDetail = followsSelection && props.detailWithoutPick !== true
  const selected = props.selectionKey ?? null
  const linked = props.linkedKey ?? null

  // The pane the reader asked a narrow container to show. A wide one shows
  // both and ignores it.
  const [asked, setAsked] = useState<Pane>('master')
  // The item a link named, until the reader takes a pane themselves or the
  // address stops naming an item. Its detail is shown once there is one,
  // whatever pane was asked for.
  const [awaited, setAwaited] = useState<Key | null>(linked)
  // The item whose detail was shown when that link was followed. Its detail
  // stays for as long as the screen keeps it selected.
  const [kept, setKept] = useState<Key | null>(null)
  const awaitedIsThere = selected === awaited && showDetail
  const linkShowsDetail = awaited !== null && selected !== null && (awaitedIsThere || selected === kept)
  const shownPane: Pane = linkShowsDetail || asked === 'detail' ? 'detail' : 'master'

  // A second visit to the same address also reopens a detail the reader left.
  const request = linked === null ? undefined : props.linkRequest
  const [previous, setPrevious] = useState({ linked, request })
  if (previous.linked !== linked || previous.request !== request) {
    setPrevious({ linked, request })
    setAwaited(linked)
    if (linked === null) {
      setAsked(props.showMasterOnUnlink ? 'master' : shownPane)
    } else {
      // It names another item: that one is waited for as the item of a link
      // the screen opened on is. The pane asked for before is not asked for
      // by this link; a detail that is shown stays for its own item only.
      setAsked('master')
      setKept(shownPane === 'detail' ? selected : null)
    }
  } else if (kept !== null && selected !== kept) {
    // The screen let go of the item whose detail was kept. Selected again
    // later, as a reload selects, it is an item nobody picked.
    setKept(null)
  }

  // With nothing selected the list is shown: the detail asked for is dropped
  // before this render is drawn, so a selection made later without a pick, as
  // a reload makes one, does not bring the detail back. The item a link named
  // is still waited for.
  if (nothingSelected && asked === 'detail') setAsked('master')

  /** The reader's own choice of a pane: no link is waited for after it. */
  const take = (pane: Pane) => {
    setAsked(pane)
    setAwaited(null)
    if (pane === 'master') props.onReturnToList?.()
  }

  const scrollKey = props.scrollIdentity ?? props.selectionKey
  useEffect(() => {
    if (scrollKey === undefined) return
    if (detailRef.current) {
      detailRef.current.scrollTop = 0
    }
  }, [scrollKey])

  // The path is the one the click took, whatever its handlers did to the tree
  // on the way: it is read up to the pane and no further. A click that picks
  // nothing ends the wait for a link and keeps the pane it showed: in a wide
  // container the list is used beside the detail of the linked item.
  const useMasterWhileLinked = () => {
    if (!followsSelection || awaited === null) return
    take(shownPane)
    // A previous detail can still be shown while the linked row is loading.
    if (shownPane === 'detail' && !awaitedIsThere) props.onReturnToList?.()
  }

  const onMasterClick = (event: ReactMouseEvent) => {
    if (!followsSelection) return
    if (!eventIn(event, OPENER_SELECTOR)) {
      useMasterWhileLinked()
      return
    }
    const active = document.activeElement
    listOpener.current = active instanceof HTMLElement && active !== masterRef.current
      && event.nativeEvent.composedPath().includes(active) ? active : null
    take('detail')
    // Native keyboard activation produces a trusted click without a click count.
    // On a narrow pane the existing visibility change also moves focus.
    const detail = detailRef.current
    if (event.isTrusted && event.detail === 0 && listOpener.current
      && detail && getComputedStyle(detail).visibility !== 'hidden'
      && document.activeElement !== detail) {
      detail.focus({ preventScroll: true })
    }
  }

  const onMasterKeyDown = (event: ReactKeyboardEvent) => {
    // Let the row's native activation pick its target before releasing a link.
    if ((event.key === 'Enter' || event.key === ' ') && eventIn(event, OPENER_SELECTOR)) return
    useMasterWhileLinked()
  }

  const focusMaster = () => {
    const master = masterRef.current
    const opener = listOpener.current
    if (master?.contains(opener)) opener?.focus()
    if (!master?.contains(document.activeElement)) master?.focus({ preventScroll: true })
  }

  const onDetailKeyDown = (event: ReactKeyboardEvent) => {
    if (event.key !== 'Escape' && followsSelection && awaited !== null) take('detail')
  }

  // Let controls and document-level popovers consume Escape first.
  useLayoutEffect(() => {
    if (!followsSelection || nothingSelected) return
    const returnToList = (event: KeyboardEvent) => {
      // Holding Escape after a dialog closes must not leave its underlying detail.
      if (event.key !== 'Escape' || event.repeat || !isUnmodifiedKeyDown(event)) return
      const master = masterRef.current
      const target = event.target
      if (!master || !(target instanceof Element) || target.closest('.md-detail') !== detailRef.current
        || isEditableTarget(target) || eventIn(event, '[role="menu"], [role="listbox"], [role="dialog"], dialog[open]')
        || hasOpenModalDialog() || document.querySelector('[aria-modal="true"]')) return
      event.preventDefault()
      const masterHidden = getComputedStyle(master).visibility === 'hidden'
      returningByEscape.current = masterHidden
      take('master')
      if (!masterHidden) focusMaster()
    }
    window.addEventListener('keydown', returnToList)
    return () => window.removeEventListener('keydown', returnToList)
  })

  // Heard on the way down, before the control's own handler: a control of the
  // detail that selects another item finds the detail already the reader's,
  // and the list is not shown for the render in between.
  const onDetailClick = (event: ReactMouseEvent) => {
    if (!followsSelection) return
    if (eventIn(event, CLOSER_SELECTOR)) take('master')
    else if (awaited !== null) take('detail')
  }

  // The control the focus was last put on and the pane it was in. `left` says
  // the reader took the focus off it: its pane was shown, and the control was
  // still there when the event was over. A browser takes the focus off a
  // control it finds hidden, and may raise the event for one it is removing.
  // A control that goes away may also raise no event: what is noted here
  // still names it.
  const lastFocus = useRef<{ readonly control: Node; readonly pane: Pane | null; readonly left: boolean } | null>(null)
  // Listening starts with the render that draws the panes. A passive effect
  // runs later, and a focus put in between would go unheard.
  useLayoutEffect(() => {
    const noteIn = (event: FocusEvent) => {
      const control = event.target
      if (!(control instanceof Node)) return
      let pane: Pane | null = null
      if (masterRef.current?.contains(control)) pane = 'master'
      else if (detailRef.current?.contains(control)) pane = 'detail'
      lastFocus.current = { control, pane, left: false }
    }
    const noteOut = () => {
      const last = lastFocus.current
      if (last === null || last.pane === null) return
      const pane = last.pane === 'master' ? masterRef.current : detailRef.current
      if (!pane || getComputedStyle(pane).visibility === 'hidden') return
      queueMicrotask(() => {
        if (lastFocus.current === last && last.control.isConnected) lastFocus.current = { ...last, left: true }
      })
    }
    document.addEventListener('focusin', noteIn)
    document.addEventListener('focusout', noteOut)
    return () => {
      document.removeEventListener('focusin', noteIn)
      document.removeEventListener('focusout', noteOut)
    }
  }, [])

  // The focus follows out of a pane that gets hidden: from a control in it, or
  // from nowhere when the pane had it until then. That is told by the control
  // the focus was last on: it was in that pane and the reader did not take
  // the focus off it. A focus the reader put elsewhere, on another control or
  // on nothing, is left alone. Whether a pane is hidden is the stylesheet's
  // call, so it is read from there. The focus moves for the keyboard; the
  // page stays where the reader has it.
  const followFocus = (shownNow: Pane) => {
    const hiddenPane: Pane = shownNow === 'detail' ? 'master' : 'detail'
    const hidden = hiddenPane === 'master' ? masterRef.current : detailRef.current
    const shown = hiddenPane === 'master' ? detailRef.current : masterRef.current
    if (!hidden || !shown) return
    const active = document.activeElement
    // The way back on a phone hides itself once the list is shown: the focus
    // goes where Escape would put it, not to the page.
    const switchBox = switchRef.current
    if (shownNow === 'master' && switchBox?.contains(active) && getComputedStyle(switchBox).display === 'none') {
      focusMaster()
      return
    }
    const nowhere = active === null || active === document.body || !active.isConnected
    const last = lastFocus.current
    const hadItUntilHidden = last !== null && last.pane === hiddenPane && !last.left
    const wasInHidden = nowhere ? hadItUntilHidden : hidden.contains(active)
    if (!wasInHidden) return
    if (getComputedStyle(hidden).visibility !== 'hidden') return
    if (shownNow === 'master' && returningByEscape.current) focusMaster()
    else shown.focus({ preventScroll: true })
  }

  const observePanes = () => {
    followFocus(shownPane)
    if (shownPane === 'master') returningByEscape.current = false
    if (props.onDetailVisibilityChange && detailRef.current) {
      props.onDetailVisibilityChange(getComputedStyle(detailRef.current).visibility !== 'hidden')
    }
  }

  // A pane gets hidden when the other one is shown in its place: in the render
  // that does it, before the browser takes the focus off a hidden element.
  useLayoutEffect(() => {
    observePanes()
  }, [shownPane, props.onDetailVisibilityChange])

  // A control that goes away while it has the focus, in a pane that stays
  // shown: a control of the detail that selects another item was drawn for the
  // item it leaves, and a row can leave its list. The focus stays in that
  // pane, on the pane itself, where the next Tab finds its first control and
  // the pane keeps the mark of the one in use. Left alone it falls to the
  // page, and the keyboard starts over from the top of it. Checked after each
  // render: the control may go in a later one than the click's, as when the
  // screen first clears what it showed.
  useLayoutEffect(() => {
    const last = lastFocus.current
    if (last === null || last.pane === null || last.left || last.control.isConnected) return
    const active = document.activeElement
    if (active !== null && active !== document.body && active.isConnected) return
    const pane = last.pane === 'master' ? masterRef.current : detailRef.current
    if (!pane || getComputedStyle(pane).visibility === 'hidden') return
    pane.focus({ preventScroll: true })
  })

  // And when its container is made narrow, with no render of this component.
  // A browser may have taken the focus off the hidden control by then.
  useEffect(() => {
    const container = containerRef.current
    if (!container || typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(observePanes)
    observer.observe(container)
    return () => observer.disconnect()
  }, [shownPane, props.onDetailVisibilityChange])

  return html`
    <div className="md-container" ref=${containerRef}>
      <div
        ref=${splitRef}
        className=${`md-split ${props.className ?? ''}`.trim()}
        data-pane=${shownPane}
        data-rows-open-detail=${rowsOpenDetail ? 'true' : undefined}
        data-resizable=${resizable ? 'true' : undefined}
        style=${resizable ? { '--md-master-w': `${masterWidth}px` } : undefined}
      >
        <div ref=${switchRef} className="md-switch" role="group" aria-label=${tCommon('viewRegion')}>
          <!-- A phone shows the list's button alone in the detail, as "‹ <list>": there it is a
            way back, not a toggle. -->
          <button
            type="button"
            className="md-switch-btn"
            aria-pressed=${isMobileViewport.value && shownPane === 'detail' ? undefined : shownPane === 'master'}
            onClick=${() => take('master')}
          >${masterLabel}</button>
          <button
            type="button"
            className="md-switch-btn"
            aria-pressed=${shownPane === 'detail'}
            disabled=${nothingSelected}
            onClick=${() => take('detail')}
          >${detailLabel}</button>
        </div>
        <section
          ref=${masterRef}
          className="md-master ap-scroll-shadow"
          tabIndex="-1"
          aria-label=${masterLabel}
          onClick=${onMasterClick}
          onKeyDown=${onMasterKeyDown}
        >
          ${props.master}
        </section>
        ${resizable && html`
          <${SplitHandle}
            id=${resolvedSplitId}
            orientation="vertical"
            value=${masterWidth}
            defaultSize=${defaultMasterWidth}
            min=${minMasterWidth}
            max=${maxMasterWidth}
            cssVar="--md-master-w"
            targetRef=${splitRef}
            onChange=${setMasterWidth}
            label=${`${masterLabel} / ${detailLabel} 분할 크기 조절`}
            className="md-split-handle"
            testId="master-detail-split-handle"
          />
        `}
        <section
          ref=${detailRef}
          className="md-detail ap-scroll-shadow"
          tabIndex="-1"
          aria-label=${detailLabel}
          aria-keyshortcuts=${followsSelection && !nothingSelected ? 'Escape' : undefined}
          onClickCapture=${onDetailClick}
          onKeyDown=${onDetailKeyDown}
        >
          ${showDetail
            ? props.detail
            : (props.emptyDetail ?? html`<${EmptyState} compact message=${tCommon('selectItem')} />`)}
        </section>
      </div>
    </div>
  `
}
