/**
 * The small card a rack module opens on hover or keyboard focus: what it sends out, where its
 * cables go in this patch, and what comes in.
 *
 * The card lists the jacks the module card builds, the ones folded behind 「+N 잭」 too, the jacks
 * with cables first. Past `SUMMARY_LINES_SHOWN` lines under a heading it counts the rest.
 * Whether a jack can ring comes from the out jacks the server offers for that module; the state
 * word of a cable comes from the drawn state the overlay and the flow chips read, through
 * `chipFlowState`.
 */

import { useCallback, useEffect, useLayoutEffect, useRef, useState, type FocusEvent, type MouseEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape, isEditableTarget } from '../../lib/keyboard'
import type { JackShelf } from './patchbay-cables-svg'
import {
  cableFlowStateLabel,
  shortJackLabel,
  SILENT_JACK_WORD,
  type CableFlowState,
  type PatchbayCable,
  type PatchbayOutJack,
  type PatchbayUtility,
} from './patchbay-model'
import { chipFlowState, PATCH_STATUS_SEPARATOR } from './patchbay-rack-status'
import './patchbay-module-summary.css'

export interface SummaryPort {
  readonly jack: string
  readonly label: string
}

/** What a module card says about itself. */
export interface ModuleSummaryInput {
  readonly kicker: string
  readonly title: string
  /** One line on what the module does. Null hides the line. */
  readonly description: string | null
  readonly outPorts: readonly SummaryPort[]
  readonly inPorts: readonly SummaryPort[]
  /** The module's out jacks the server offers, with whether something rings each. */
  readonly outJacks: readonly PatchbayOutJack[]
}

/** What the patch on the rack says about the module's jacks. */
export interface ModulePatchContext {
  readonly cables: readonly PatchbayCable[]
  readonly states: ReadonlyMap<string, CableFlowState>
  readonly groupNameById: ReadonlyMap<string, string>
  readonly utilById: ReadonlyMap<string, PatchbayUtility>
}

export interface EmittedJack {
  readonly jack: string
  readonly label: string
  /** Null when the server does not offer the jack, so whether it rings is not known. */
  readonly produced: boolean | null
  /** The state of the cables plugged into the jack; null when none is. */
  readonly state: CableFlowState | null
}

/** One cable, read from the sending end to the receiving end. */
export interface CableLine {
  readonly cableId: string
  readonly from: string
  readonly to: string
  readonly state: CableFlowState | null
}

/** A 받음 jack and the cables that arrive at it. */
export interface TakenJack {
  readonly jack: string
  readonly label: string
  readonly arrivals: readonly CableLine[]
}

export interface ModuleSummary {
  readonly kicker: string
  readonly title: string
  readonly description: string | null
  readonly emits: readonly EmittedJack[]
  readonly destinations: readonly CableLine[]
  readonly takes: readonly TakenJack[]
}

export function summarizeModule(module: ModuleSummaryInput, ctx: ModulePatchContext): ModuleSummary {
  const produced = new Map(module.outJacks.map((offered) => [offered.jack, offered.produced]))
  const nameOf = (jack: string) => shortJackLabel(jack, ctx.groupNameById, ctx.utilById)
  const emits: EmittedJack[] = []
  const destinations: CableLine[] = []
  for (const port of module.outPorts) {
    const leaving = ctx.cables.filter((cable) => cable.fromJack === port.jack)
    emits.push({
      jack: port.jack,
      label: port.label,
      produced: produced.get(port.jack) ?? null,
      state: leaving.length === 0 ? null : chipFlowState(leaving.map((cable) => cable.id), ctx.states),
    })
    for (const cable of leaving) {
      destinations.push({ cableId: cable.id, from: port.label, to: nameOf(cable.toJack), state: ctx.states.get(cable.id) ?? null })
    }
  }
  const takes = module.inPorts.map((port): TakenJack => ({
    jack: port.jack,
    label: port.label,
    arrivals: ctx.cables
      .filter((cable) => cable.toJack === port.jack)
      .map((cable) => ({ cableId: cable.id, from: nameOf(cable.fromJack), to: port.label, state: ctx.states.get(cable.id) ?? null })),
  }))
  return {
    kicker: module.kicker,
    title: module.title,
    description: module.description,
    emits: wiredFirst(emits, (jack) => jack.state !== null),
    destinations,
    takes: wiredFirst(takes, (port) => port.arrivals.length > 0),
  }
}

/** A busy card shows only its first lines, so the jacks with cables come before the idle ones. */
function wiredFirst<T>(items: readonly T[], wired: (item: T) => boolean): readonly T[] {
  return [...items.filter(wired), ...items.filter((item) => !wired(item))]
}

export function producedWord(produced: boolean): string {
  return produced ? '울릴 수 있음' : SILENT_JACK_WORD
}

/** The 가는 곳 list is about cables leaving the module; one that only receives is still in the patch. */
export const NOTHING_LEAVES = '여기서 나가는 케이블 없음'
const NONE = '없음'
/** A busy module lists this many lines under each heading; the card cannot scroll, so the rest are counted. */
export const SUMMARY_LINES_SHOWN = 8

/** The id the open card carries, so the module it describes can name it in aria-describedby. */
const MODULE_SUMMARY_ID = 'pb-module-summary'
const SUMMARY_GAP_PX = 6
/** The least room the card leaves between itself and the window's edge. */
const SUMMARY_EDGE_PX = 8

/** The module card a summary describes, and the element it is measured from. */
export interface SummaryAnchor {
  readonly key: string
  readonly shelf: JackShelf
  readonly el: HTMLElement
}

export interface SummaryBox {
  readonly width: number
  readonly height: number
}

/** A number kept between two bounds. When the card is larger than the window, `max` is below `min`
 *  and the card starts at `min`, so its top-left corner stays in sight. */
function clamp(value: number, min: number, max: number): number {
  return Math.max(min, Math.min(value, max))
}

/** Where the card goes: under a top-shelf module, over a bottom-shelf one, moved back inside the window. */
export function summaryPosition(
  module: Pick<DOMRect, 'left' | 'top' | 'bottom'>,
  card: SummaryBox,
  shelf: JackShelf,
  viewport: SummaryBox,
): { readonly left: number; readonly top: number } {
  const wantedTop = shelf === 'top' ? module.bottom + SUMMARY_GAP_PX : module.top - SUMMARY_GAP_PX - card.height
  return {
    left: clamp(module.left, SUMMARY_EDGE_PX, viewport.width - SUMMARY_EDGE_PX - card.width),
    top: clamp(wantedTop, SUMMARY_EDGE_PX, viewport.height - SUMMARY_EDGE_PX - card.height),
  }
}

/** Places the card by its module. A module that left the page, as when a refresh drops it, takes its card along. */
function placeCard(card: HTMLElement, anchor: SummaryAnchor, onDismiss: () => void): void {
  if (!anchor.el.isConnected) {
    onDismiss()
    return
  }
  const box = card.getBoundingClientRect()
  const { left, top } = summaryPosition(
    anchor.el.getBoundingClientRect(),
    { width: box.width, height: box.height },
    anchor.shelf,
    { width: window.innerWidth, height: window.innerHeight },
  )
  card.style.left = `${left}px`
  card.style.top = `${top}px`
}

export interface SummaryTriggerProps {
  readonly tabIndex: number
  readonly 'aria-describedby': string | undefined
  readonly onMouseEnter: (e: MouseEvent<HTMLElement>) => void
  readonly onMouseLeave: () => void
  readonly onFocus: (e: FocusEvent<HTMLElement>) => void
  readonly onBlur: (e: FocusEvent<HTMLElement>) => void
}

/**
 * Which module card is open, and the props a module card spreads to open and close it. The
 * pointer and keyboard focus each hold their own module: leaving one with the pointer gives the
 * card back to the module that has focus. `hidden` keeps the card closed while it would sit over
 * what the reader is aiming at.
 */
export function useModuleSummary(hidden: boolean): {
  readonly shown: SummaryAnchor | null
  readonly triggerProps: (key: string, shelf: JackShelf) => SummaryTriggerProps
  readonly dismiss: () => void
} {
  const [hovered, setHovered] = useState<SummaryAnchor | null>(null)
  const [focused, setFocused] = useState<SummaryAnchor | null>(null)
  const shown = hidden ? null : hovered ?? focused
  const unless = (key: string) => (cur: SummaryAnchor | null) => (cur?.key === key ? null : cur)
  const dismiss = useCallback(() => {
    setHovered(null)
    setFocused(null)
  }, [])
  // Keeper buttons open their own details. A group tooltip over the
  // details would also intercept the first Escape meant for the Keeper.
  const inKeeper = (target: EventTarget) =>
    target instanceof Element && target.closest('.pb-member, .pb-keeper-card') !== null
  const triggerProps = (key: string, shelf: JackShelf): SummaryTriggerProps => ({
    tabIndex: 0,
    // Only a card that is drawn describes the module.
    'aria-describedby': shown?.key === key ? MODULE_SUMMARY_ID : undefined,
    onMouseEnter: (e) => {
      if (!inKeeper(e.target)) setHovered({ key, shelf, el: e.currentTarget })
    },
    onMouseLeave: () => setHovered(unless(key)),
    onFocus: (e) => {
      if (inKeeper(e.target)) return dismiss()
      setFocused({ key, shelf, el: e.currentTarget })
    },
    onBlur: (e) => {
      // Focus moving to a jack inside the same module keeps the card open.
      if (e.relatedTarget instanceof Node && e.currentTarget.contains(e.relatedTarget)) return
      setFocused(unless(key))
    },
  })
  return { shown, triggerProps, dismiss }
}

// Each word after the first carries its own separator, so the line reads the same aloud as on screen.
function stateWord(state: CableFlowState | null) {
  return state === null
    ? null
    : html`<span className="pb-module-summary-state" data-state=${state}>${PATCH_STATUS_SEPARATOR}${cableFlowStateLabel(state)}</span>`
}

type TakeLine =
  | { readonly kind: 'jack'; readonly port: TakenJack }
  | { readonly kind: 'cable'; readonly line: CableLine }

function restLine(total: number) {
  const rest = total - SUMMARY_LINES_SHOWN
  return rest > 0 && html`<li className="pb-module-summary-rest" data-testid="pb-module-summary-rest">외 ${rest}개</li>`
}

function cableLine(line: CableLine) {
  return html`
    <li key=${line.cableId}>
      <span>${line.from} → ${line.to}</span>
      ${stateWord(line.state)}
    </li>
  `
}

function ModuleSummaryCard(props: {
  readonly summary: ModuleSummary
  readonly anchor: SummaryAnchor
  readonly onDismiss: () => void
}) {
  const { summary, anchor, onDismiss } = props
  const cardRef = useRef<HTMLDivElement | null>(null)
  // A 받음 jack with no cable is still a line, so the cap counts what is on the card.
  const takeLines = summary.takes.flatMap((port): readonly TakeLine[] => (port.arrivals.length === 0
    ? [{ kind: 'jack', port }]
    : port.arrivals.map((line) => ({ kind: 'cable', line }))))

  // The card's size follows its lines, so it is placed again after every render.
  useLayoutEffect(() => {
    if (cardRef.current !== null) placeCard(cardRef.current, anchor, onDismiss)
  })

  // The module moves under a still card when the page or the shelf scrolls, or the window resizes.
  useEffect(() => {
    const card = cardRef.current
    if (card === null) return undefined
    const place = () => placeCard(card, anchor, onDismiss)
    window.addEventListener('scroll', place, true)
    window.addEventListener('resize', place)
    return () => {
      window.removeEventListener('scroll', place, true)
      window.removeEventListener('resize', place)
    }
  }, [anchor, onDismiss])

  // Esc closes the card and nothing else. The window hears it first, in the capture phase, so the
  // rack's own Esc handler, which runs later and returns on a handled key, never sees it. An Esc that
  // belongs to a text field, or that ends an IME composition, stays with its owner.
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (!isDismissEscape(event) || isEditableTarget(event.target)) return
      event.preventDefault()
      onDismiss()
    }
    window.addEventListener('keydown', onKey, true)
    return () => window.removeEventListener('keydown', onKey, true)
  }, [onDismiss])

  return html`
    <div ref=${cardRef} id=${MODULE_SUMMARY_ID} role="tooltip" className="pb-module-summary" data-testid="pb-module-summary">
      <p className="pb-module-summary-head">
        <span className="pb-kicker">${summary.kicker}</span>
        <strong>${summary.title}</strong>
      </p>
      ${summary.description !== null && html`
        <p className="pb-module-summary-desc" data-testid="pb-module-summary-description">${summary.description}</p>
      `}
      <h4>내보내는 것</h4>
      <ul data-testid="pb-module-summary-emits">
        ${summary.emits.length === 0
          ? html`<li>${NONE}</li>`
          : summary.emits.slice(0, SUMMARY_LINES_SHOWN).map((jack) => html`
              <li key=${jack.jack}>
                <span>${jack.label}</span>
                ${jack.produced !== null && html`
                  <span className="pb-module-summary-produced" data-produced=${jack.produced ? 'true' : 'false'}>${PATCH_STATUS_SEPARATOR}${producedWord(jack.produced)}</span>
                `}
                ${jack.produced === false && jack.state === 'silent' ? null : stateWord(jack.state)}
              </li>
            `)}
        ${restLine(summary.emits.length)}
      </ul>
      <h4>이 패치에서 가는 곳</h4>
      <ul data-testid="pb-module-summary-destinations">
        ${summary.destinations.length === 0
          ? html`<li>${NOTHING_LEAVES}</li>`
          : summary.destinations.slice(0, SUMMARY_LINES_SHOWN).map(cableLine)}
        ${restLine(summary.destinations.length)}
      </ul>
      <h4>받는 것</h4>
      <ul data-testid="pb-module-summary-takes">
        ${takeLines.length === 0
          ? html`<li>${NONE}</li>`
          : takeLines.slice(0, SUMMARY_LINES_SHOWN).map((entry) => (entry.kind === 'jack'
              ? html`<li key=${entry.port.jack}>${entry.port.label}</li>`
              : cableLine(entry.line)))}
        ${restLine(takeLines.length)}
      </ul>
    </div>
  `
}

/**
 * The open card. The rack fills `modules` while it draws its module cards; this component
 * renders after the rack has returned, so every card drawn this time is in it.
 */
export function ModuleSummaryLayer(props: {
  readonly shown: SummaryAnchor | null
  readonly modules: ReadonlyMap<string, ModuleSummaryInput>
  readonly ctx: ModulePatchContext
  readonly onDismiss: () => void
}) {
  const { shown } = props
  if (shown === null) return null
  const module = props.modules.get(shown.key)
  if (module === undefined) return null
  return html`<${ModuleSummaryCard} summary=${summarizeModule(module, props.ctx)} anchor=${shown} onDismiss=${props.onDismiss} />`
}
