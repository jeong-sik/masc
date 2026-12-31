/**
 * The jacks on a module card: the 받음 (in) and 내보냄 (out) sockets, their labels, and which of
 * them the card keeps folded.
 *
 * `RackJacks` is what the whole rack knows about its jacks at one moment: which one a cable is
 * held from, what that cable may go into, and what a press does. Every card reads the same one.
 */

import type { MouseEvent as ReactMouseEvent, PointerEvent as ReactPointerEvent } from 'react'
import { html } from '../../lib/html'
import { inJack, outJack, type InPortName } from '../../lib/patchbay-address'
import type { ReceivingJackInput } from './patchbay-cable-focus'
import type { JackShelf } from './patchbay-cables-svg'
import {
  rejectReasonCode,
  SILENT_JACK_WORD,
  silentJackReason,
  type JackCompatibility,
} from '../../patchbay/patchbay-model'
import { filterBayPorts, foldLabel, jackName, renderPortLabel, type BayPort, type PortTone } from './patchbay-rack-helpers'
import { inactiveOutput } from './patchbay-rack-status'

const JACK_TEST_ID_PREFIX = 'pb-jack-'

export interface RackJacks {
  /** The 내보냄 jack whose cable is in hand, or null. */
  readonly armed: string | null
  /** The jacks a cable of the patch is plugged into. */
  readonly wired: ReadonlySet<string>
  /** The jacks a signal has just reached. */
  readonly reached: ReadonlySet<string>
  /** The jacks of the cables in focus; null when no cable is. */
  readonly focused: ReadonlySet<string> | null
  /** Whether something rings each 내보냄 jack, as the server answers it. */
  readonly producedByJack: ReadonlyMap<string, boolean>
  /** The 내보냄 jacks the server says nothing rings. */
  readonly silent: ReadonlySet<string>
  readonly canBeginCable: boolean
  /** A practice rack in 보기: a press on a wired 내보냄 jack previews its signal. */
  readonly pressPreviews: boolean
  /** The test id of the control the walkthrough's current step points at. */
  readonly walkthroughTarget: string | null
  /** Whether the cable in hand may go into a 받음 jack; null with no cable in hand. */
  readonly checkTarget: (toJack: string) => JackCompatibility | null
  readonly onPressOut: (jack: string, event: ReactPointerEvent<HTMLElement>) => void
  /** `preview` asks for the signal's path instead of a cable. */
  readonly onClickOut: (jack: string, preview: boolean) => void
  readonly onPulse: (jack: string) => void
  readonly onEnterIn: (input: ReceivingJackInput, jack: string) => void
  readonly onLeaveIn: (input: ReceivingJackInput, jack: string) => void
  readonly onClickIn: (jack: string) => void
}

export function bayInPort(
  wired: ReadonlySet<string>,
  moduleKey: string,
  port: InPortName,
  label: string,
  tone: PortTone,
): BayPort {
  const jack = inJack(moduleKey, port)
  return { jack, label, tone, wired: wired.has(jack), dir: 'in' }
}

export function bayOutPort(
  wired: ReadonlySet<string>,
  moduleKey: string,
  port: string,
  label: string,
  tone: PortTone,
): BayPort {
  const jack = outJack(moduleKey, port)
  return { jack, label, tone, wired: wired.has(jack), dir: 'out' }
}

/** The jacks a card shows and how many it folds. A folded card keeps the jacks the cable in hand may use. */
export function foldPorts(
  ports: readonly BayPort[],
  jacks: RackJacks,
  opts: {
    readonly expanded: boolean
    /** Show the first jack when nothing else would be. */
    readonly keepOne: boolean
    /** Keep the jack the walkthrough points at. */
    readonly keepWalkthroughTarget: boolean
  },
): { readonly visible: readonly BayPort[]; readonly hiddenCount: number } {
  const target = jacks.walkthroughTarget
  return filterBayPorts(
    ports,
    opts.expanded,
    jacks.armed,
    (jack) => jacks.checkTarget(jack)?.ok === true,
    opts.keepOne,
    opts.keepWalkthroughTarget && target !== null && target.startsWith(JACK_TEST_ID_PREFIX)
      ? target.slice(JACK_TEST_ID_PREFIX.length)
      : null,
  )
}

/** The button that opens or folds a card's jacks; nothing when the card folds none. */
export function foldButton(props: {
  readonly testId: string
  readonly expanded: boolean
  readonly hiddenCount: number
  readonly onToggle: () => void
  readonly walkthroughTarget?: boolean
}) {
  const { expanded, hiddenCount } = props
  return (hiddenCount > 0 || expanded) && html`
    <button
      type="button"
      className="pb-more-btn"
      data-testid=${props.testId}
      data-walkthrough-target=${props.walkthroughTarget ? 'true' : undefined}
      onClick=${props.onToggle}
    >
      ${foldLabel(expanded, hiddenCount)}
    </button>
  `
}

export function outSocket(port: BayPort, shelf: JackShelf, module: string, jacks: RackJacks) {
  const name = jackName(port, module)
  const isFocused = jacks.focused !== null && jacks.focused.has(port.jack)
  const isArmed = jacks.armed === port.jack
  // The server says nothing rings this jack: a cable from it waits for a signal that does not come.
  const canWire = jacks.canBeginCable && !inactiveOutput(port.jack, jacks.producedByJack)
  const isSilent = jacks.silent.has(port.jack)
  const previewOnly = jacks.pressPreviews && !isSilent && port.wired
  const silentNote = isSilent ? ` · ${silentJackReason(port.jack)}` : ''
  const pulseHint = isSilent ? '' : ', Shift+클릭 또는 더블클릭으로 통과 미리보기'
  const tip = previewOnly
    ? `내보냄 · ${name} · 통과 미리보기`
    : canWire
      ? `내보냄 · ${name}${silentNote} · 받음 잭으로 끌거나 눌러 연결${pulseHint}`
      : `내보냄 · ${name}${silentNote}${isSilent ? '' : ' · Shift+클릭 또는 더블클릭으로 통과 미리보기'}`
  const testId = `${JACK_TEST_ID_PREFIX}${port.jack}`
  const buttonEl = html`
    <button
      type="button"
      className="pb-sock pb-sock--out"
      data-pb-jack=${port.jack}
      data-pb-dir="out"
      data-pb-shelf=${shelf}
      data-testid=${testId}
      data-tone=${port.tone}
      data-wired=${port.wired ? 'true' : 'false'}
      data-armed=${isArmed ? 'true' : 'false'}
      data-silent=${isSilent ? 'true' : 'false'}
      data-flashing=${jacks.reached.has(port.jack) ? 'true' : 'false'}
      data-focused=${isFocused ? 'true' : 'false'}
      data-readonly=${canWire || previewOnly ? 'false' : 'true'}
      data-walkthrough-target=${jacks.walkthroughTarget === testId ? 'true' : undefined}
      aria-disabled=${canWire || previewOnly ? undefined : 'true'}
      aria-pressed=${previewOnly ? undefined : isArmed}
      aria-label=${previewOnly ? tip : isSilent ? `내보냄 ${name}, ${SILENT_JACK_WORD}` : `내보냄 ${name}`}
      title=${tip}
      onPointerDown=${previewOnly ? undefined : (e: ReactPointerEvent<HTMLButtonElement>) => jacks.onPressOut(port.jack, e)}
      onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
        e.stopPropagation()
        jacks.onClickOut(port.jack, previewOnly || e.shiftKey)
      }}
      onDoubleClick=${previewOnly ? undefined : (e: ReactMouseEvent<HTMLButtonElement>) => {
        e.stopPropagation()
        jacks.onPulse(port.jack)
      }}
    >
      <span className="pb-sock-emitter" aria-hidden="true"></span>
    </button>
  `
  const labelEl = renderPortLabel(port, module)
  return html`
    <div
      key=${port.jack}
      className="pb-port pb-port--out"
      data-shelf=${shelf}
      data-wired=${port.wired ? 'true' : 'false'}
      data-dimmed=${jacks.focused !== null && !isFocused ? 'true' : 'false'}
    >
      ${shelf === 'top' ? html`${labelEl}${buttonEl}` : html`${buttonEl}${labelEl}`}
    </div>
  `
}

export function inSocket(port: BayPort, shelf: JackShelf, module: string, jacks: RackJacks) {
  const name = jackName(port, module)
  const isFocused = jacks.focused !== null && jacks.focused.has(port.jack)
  const compat = jacks.checkTarget(port.jack)
  const compatAttr = compat === null ? 'idle' : compat.ok ? 'yes' : 'no'
  const reasonText = compat !== null && !compat.ok ? ` (${rejectReasonCode(compat.reason)})` : ''
  const testId = `${JACK_TEST_ID_PREFIX}${port.jack}`
  const buttonEl = html`
    <button
      type="button"
      className="pb-sock pb-sock--in"
      data-pb-jack=${port.jack}
      data-pb-dir="in"
      data-pb-shelf=${shelf}
      data-testid=${testId}
      data-tone=${port.tone}
      data-wired=${port.wired ? 'true' : 'false'}
      data-compat=${compatAttr}
      data-flashing=${jacks.reached.has(port.jack) ? 'true' : 'false'}
      data-focused=${isFocused ? 'true' : 'false'}
      data-walkthrough-target=${jacks.walkthroughTarget === testId ? 'true' : undefined}
      disabled=${!jacks.canBeginCable || jacks.armed === null}
      aria-label=${`받음 ${name}${reasonText}`}
      title=${`받음 · ${name}${reasonText}`}
      onPointerEnter=${() => jacks.onEnterIn('pointer', port.jack)}
      onPointerLeave=${() => jacks.onLeaveIn('pointer', port.jack)}
      onFocus=${() => jacks.onEnterIn('focus', port.jack)}
      onBlur=${() => jacks.onLeaveIn('focus', port.jack)}
      onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
        e.stopPropagation()
        if (compat?.ok === false) {
          const button = e.currentTarget
          button.focus({ preventScroll: true })
          if (button.ownerDocument.activeElement === button) jacks.onEnterIn('focus', port.jack)
        }
        jacks.onClickIn(port.jack)
      }}
    >
      <span className="pb-sock-cup" aria-hidden="true"></span>
    </button>
  `
  const labelEl = renderPortLabel(port, module)
  return html`
    <div
      key=${port.jack}
      className="pb-port pb-port--in"
      data-shelf=${shelf}
      data-wired=${port.wired ? 'true' : 'false'}
      data-compat=${compatAttr}
      data-dimmed=${(jacks.focused !== null && !isFocused) || compatAttr === 'no' ? 'true' : 'false'}
    >
      ${shelf === 'top' ? html`${labelEl}${buttonEl}` : html`${buttonEl}${labelEl}`}
    </div>
  `
}

export interface JackBayProps {
  readonly shelf: JackShelf
  /** The card's name, read before each jack's own label. */
  readonly module: string
  readonly inPorts: readonly BayPort[]
  readonly outPorts: readonly BayPort[]
  readonly jacks: RackJacks
}

export function JackBay({ shelf, module, inPorts, outPorts, jacks }: JackBayProps) {
  const hasIn = inPorts.length > 0
  const hasOut = outPorts.length > 0
  const inCaption = html`<span className="pb-bay-dir pb-bay-dir--in" aria-hidden="true">↓ 받음</span>`
  const outCaption = html`<span className="pb-bay-dir pb-bay-dir--out" aria-hidden="true">↑ 내보냄</span>`

  return html`
    <div className=${`pb-bay pb-bay--${shelf}`} data-split=${hasIn && hasOut ? 'true' : 'false'}>
      ${hasIn && html`
        <div className="pb-bay-group pb-bay-group--in" aria-label="받음 잭">
          ${shelf === 'top' && inCaption}
          <div className="pb-bay-row">${inPorts.map((p) => inSocket(p, shelf, module, jacks))}</div>
          ${shelf === 'bot' && inCaption}
        </div>
      `}
      ${hasOut && html`
        <div className="pb-bay-group pb-bay-group--out" aria-label="내보냄 잭">
          ${shelf === 'top' && outCaption}
          <div className="pb-bay-row">${outPorts.map((p) => outSocket(p, shelf, module, jacks))}</div>
          ${shelf === 'bot' && outCaption}
        </div>
      `}
    </div>
  `
}

/** How the rack shows one module card now. */
export interface StripLook {
  /** Outside the goal, or the cable, in focus. */
  readonly dimmed: boolean
  /** No cable of the patch names the card's modules. */
  readonly unused: boolean
  /** Its folded jacks are open. */
  readonly expanded: boolean
  readonly onToggle: () => void
}
