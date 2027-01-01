/**
 * The frame around a look: what is lit, the card beside the thing it is about, the keyboard's way in, and what the
 * screen says about a move. It is the same for every look and wears the colours of the one on the stage.
 */

import { batch, useComputed, useSignal, useSignalEffect, type ReadonlySignal } from '@preact/signals-react'
import { useCallback, useEffect, useId, useLayoutEffect, useMemo, useRef, useState, type PointerEvent as ReactPointerEvent, type ReactNode, type RefObject } from 'react'
import { deepestActiveElement } from '../../../lib/focus-scope'
import { useFocusScope } from '../../../lib/use-focus-scope'
import { sessionEpoch } from '../../../core/auth'
import { askTarget } from '../../../api/keeper-ask-target'
import { html } from '../../../lib/html'
import { reducedMotion } from '../../../lib/user-prefs'
import { useDisplayedPicture } from '../../../lib/workspace-picture'
import { asksOnStage, pendingAsks, type PendingAskItem } from '../../../shell/shell-state'
import type { Candle } from '../../../flow-views/candle'
import { createFaces } from './faces'
import type { LaneMoves } from './lane-moves'
import type { Box, LookEdits, LookHand, Thing } from '../../../flow-views/look'
import { FlowCard } from './look-card-flow'
import { ALL_VISIBLE, filterCount, type FlowChoice, type PictureFilters } from './look-filters'
import { KeeperCard } from './look-card-keeper'
import { useHang, type Corner, type Point } from './look-hang'
import { createPointerLight, sameThing } from './look-light'
import { HungWords, MoveQuestionCard } from './look-moves'
import { dressOf } from './look-picker'
import { usePress } from './look-press'
import { useWornLook, type LaneLook, type LookFailure } from './look-stage'
import type { ReadUntil } from './look-parts'
import { LookWalk, ReachedRing } from './look-walk'
import type { FlowScene } from '../../../flow-views/scene'
import './look-frame.css'
import './look-card.css'

export interface LookFrameProps {
  readonly look: LaneLook
  readonly filters?: PictureFilters
  readonly workingUnknown?: boolean
  readonly scene: ReadonlySignal<FlowScene>
  /** Unix seconds, each second. It stands still when the facts stop following the server. */
  readonly clock: ReadonlySignal<number>
  readonly candles: ReadonlySignal<ReadonlyMap<string, Candle>>
  readonly moves: LaneMoves
  readonly canWrite: boolean
  readonly until: ReadUntil
  readonly onFail: (why: LookFailure) => void
}

function useFaces() {
  const [made] = useState(() => {
    const ends = new AbortController()
    return { ends, faces: createFaces(ends.signal) }
  })
  useEffect(() => () => made.ends.abort(), [made])
  return made.faces
}

export function LookFrame({ look, scene, clock, candles, moves, canWrite, until, onFail, filters, workingUnknown }: LookFrameProps) {
  const frame = useRef<HTMLElement>(null)
  const stage = useRef<HTMLDivElement>(null)
  const card = useRef<HTMLElement>(null)
  /** The card and the words by it: what a press counts as inside, and where Tab goes round. */
  const over = useRef<HTMLDivElement>(null)
  const faces = useFaces()
  const [pointer] = useState(createPointerLight)
  useEffect(() => pointer.end, [pointer])
  const reached = useSignal<Thing | null>(null)
  const open = useSignal<Thing | null>(null)
  const lit = useComputed(() => moves.question.value?.at ?? open.value ?? reached.value ?? pointer.on.value)

  /** What had the focus before a card took it. */
  const opener = useRef<Element | null>(null)
  const rememberOpener = () => { opener.current ??= deepestActiveElement() }
  /** The corner the card hangs by. A question of a move takes over the one of the card it came from. */
  const corner = useRef<Corner | null>(null)
  /** Where the hand opened the card, and where on the picture it made the move that is asked or told about. */
  const openedAt = useRef<Point | null>(null)
  const movedAt = useRef<Point | null>(null)
  const press = usePress({
    frame, stage, over,
    isUp: () => open.peek() !== null || moves.question.peek() !== null,
    close: () => { if (moves.question.peek() !== null) moves.question.peek()?.cancel(); else open.value = null },
    onRelease: pointer.release,
  })

  const show = useCallback((thing: Thing) => batch(() => {
    press.take()
    // The hand has moved on from what it was asked.
    moves.question.peek()?.cancel()
    if (sameThing(open.peek(), thing)) { open.value = null; return }
    rememberOpener()
    corner.current = null
    openedAt.current = press.at.current
    open.value = thing
  }), [open, moves, press])
  /** The moves of a card. When it closes, what they say goes to the thing and not to where a button was. */
  const made = useMemo(() => {
    const inCard = <Of extends unknown[]>(act: (...of: Of) => void) => (...of: Of) => { movedAt.current = null; act(...of) }
    return { ...moves, connect: inCard(moves.connect), move: inCard(moves.move), unplug: inCard(moves.unplug), switchFlow: inCard(moves.switchFlow) }
  }, [moves])
  // The mounted drawing and an open card can outlive a change of access.
  // Expose the same workspace permission to the drawing without remounting it.
  const writable = useSignal(canWrite)
  useLayoutEffect(() => { writable.value = canWrite }, [writable, canWrite])
  const hand = useMemo<LookHand>(() => {
    // The release of a drag is a click for the page. It must not close the question it brought up. An open card goes, as
    // with every press beside it.
    const onStage = <Of extends unknown[]>(act: (...of: Of) => void) => (...of: Of) => batch(() => {
      press.take()
      corner.current = null
      open.value = null
      movedAt.current = press.at.current
      act(...of)
    })
    const edits: LookEdits = {
      refusal: moves.refusal,
      connect: onStage(moves.connect), move: onStage(moves.move),
      // The look still draws the flow as it was, so a second press asks for the same again and means the other way.
      switchFlow: onStage((flow, on) => moves.switchFlow(flow, moves.switching.peek().get(flow) === on ? !on : on)),
    }
    return {
      point: pointer.point, open: show, opensAnswerForm: true,
      get edits() { return writable.value ? edits : undefined },
    }
  }, [moves, open, pointer, press, show, writable])

  const frameId = useId()
  const { drawing, worn, kept, AskCard, cardStyle } = useWornLook(look, stage, { scene, clock, candles, lit, still: reducedMotion, faces, hand }, onFail)
  useDisplayedPicture(worn?.id ?? null)
  useLayoutEffect(() => {
    if (!cardStyle) return
    // Keep each look's bundled rules local to its frame without adding selector weight.
    const sheet = new CSSStyleSheet()
    sheet.replaceSync(`.lk-frame:where([id="${frameId}"]){${cardStyle}}`)
    document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]
    return () => {
      document.adoptedStyleSheets = document.adoptedStyleSheets.filter(other => other !== sheet)
    }
  }, [cardStyle, frameId])
  const boxOf = (thing: Thing | null) => (thing === null ? null : drawing.current?.box(thing) ?? null)

  const question = moves.question.value
  const [firstWords, ...moreWords] = moves.words.value
  const now = scene.value
  const filtered = filters !== undefined && filterCount(filters.state.value.filters) > 0
  // A question takes the place of the card it came from.
  useSignalEffect(() => {
    if (moves.question.value === null) return
    rememberOpener()
    open.value = null
  })
  const close = useCallback(() => { open.value = null }, [open])

  const opened = open.value
  const lastAsk = useRef<PendingAskItem | null>(null)
  const askOpen = opened?.kind === 'ask'
    ? pendingAsks.value.find(ask => askTarget(ask) === opened.id)
      ?? (lastAsk.current && askTarget(lastAsk.current) === opened.id ? lastAsk.current : null)
    : null
  // A question that was answered elsewhere stays readable until its card is closed.
  lastAsk.current = askOpen

  const display = worn ?? look
  let content: ReactNode = null
  let label = ''
  if (question !== null) {
    content = html`<${MoveQuestionCard} question=${question} />`
    label = question.text
  } else if (opened?.kind === 'keeper') {
    const keeper = now.keepers.find(({ name }) => name === opened.id)
    if (keeper !== undefined) content = html`<${KeeperCard} picture=${display.id} keeper=${keeper} scene=${now} clock=${clock} until=${until.keepers} faces=${faces} />`
    label = opened.id
  } else if (opened?.kind === 'flow') {
    const flow = now.flows?.find(({ id }) => id === opened.id)
    if (flow !== undefined) {
      const choose = filters && ((mode: FlowChoice) => {
        close()
        filters.chooseFlow(flow.id, mode)
      })
      content = html`<${FlowCard} key=${flow.id} order=${display.order} flow=${flow} scene=${now}
        clock=${clock} until=${until.flows} faces=${faces} moves=${made} canWrite=${canWrite}
        onFilter=${choose} filtered=${filtered} said=${moves.words.value.find((one) => one.flow?.id === flow.id)?.id ?? null} />`
      label = flow.name
    }
  } else if (askOpen !== null && AskCard !== null) {
    content = html`<${AskCard} ask=${askOpen} faces=${faces} onClose=${close} />`
    label = `${askOpen.keeper}의 질문`
  }
  const hangs = content !== null
  const about = question?.at ?? opened
  const tint = about?.kind === 'flow' ? now.flows?.find(({ id }) => id === about.id)?.tint : undefined

  // What the card is about left the scene, so there is nothing for it to hang on.
  useEffect(() => { if (opened !== null && question === null && !hangs) open.value = null }, [opened, question, hangs, open])

  useLayoutEffect(() => {
    if (hangs) { card.current?.focus({ preventScroll: true }); return }
    corner.current = null
    const back = opener.current
    opener.current = null
    const focus = document.activeElement
    if (back === null || (focus !== null && focus !== document.body && focus.isConnected)) return
    // The ring of the keyboard comes back with a key, and not under a hand. Outside the frame it never opened a card.
    const byKey = press.at.current === null && back instanceof HTMLElement && frame.current?.contains(back) === true
    const target = byKey ? back : frame.current
    target?.focus({ preventScroll: true })
  }, [hangs, question, opened?.kind, opened?.id, press])

  // Before the look draws: the bar of the shell takes some of its room.
  const asksShown = now.asks !== null
  useLayoutEffect(() => {
    if (!asksShown) return undefined
    const mine = { epoch: sessionEpoch.peek() }
    asksOnStage.value = mine
    return () => { if (asksOnStage.peek() === mine) asksOnStage.value = null }
  }, [asksShown])

  const reach = (thing: Thing | null) => {
    reached.value = thing
    if (thing !== null) drawing.current?.reveal?.(thing)
  }
  const builtAt = useMemo(() => clock.peek(), [now, clock])
  return html`
    <section ref=${frame} id=${frameId} className="lk-frame" style=${dressOf(display)} data-testid="lanes-look" tabIndex=${-1} aria-label=${display.name}>
      <div
        ref=${stage}
        className="lk-stage"
        aria-hidden="true"
        onPointerMove=${(event: ReactPointerEvent) => {
          // The button can be let go outside the window.
          if (event.buttons === 0) pointer.release()
          pointer.move(event.clientX, event.clientY)
        }}
        onPointerDown=${pointer.press}
      ></div>
      ${kept && html`
        <p className="lk-newer" role="status">
          대시보드가 새 버전으로 업데이트되었습니다.
          <button type="button" className="lk-press" onClick=${() => window.location.reload()}>새로고침</button>
        </p>
      `}
      <${LookWalk} scene=${now} now=${builtAt} until=${until} onReach=${reach} onOpen=${show} />
      ${filtered && (now.flows?.length === 0 || now.keepers.length === 0) && html`
        <p className="lk-newer lk-filter-empty" role="status">
          ${now.flows === null ? '흐름을 아직 확인할 수 없습니다.'
            : workingUnknown && now.keepers.length === 0 ? '작업 중인 Keeper를 확인할 수 없습니다.'
            : now.flows.length === 0 ? '필터에 맞는 흐름이 없습니다.' : '필터에 맞는 Keeper가 없습니다.'}
          <button type="button" className="lk-quiet" onClick=${() => {
            filters.change(ALL_VISIBLE)
            frame.current?.focus({ preventScroll: true })
          }}>전체 보기</button>
        </p>
      `}
      ${reached.value !== null && !hangs && html`<${ReachedRing} stage=${stage} boxOf=${() => boxOf(reached.peek())} />`}
      <div ref=${over} className="lk-over">
        ${hangs && html`
          <${HungCard}
            key=${`${question !== null} ${about?.kind} ${about?.id}`}
            card=${card}
            over=${over}
            stage=${stage}
            label=${label}
            kind=${question !== null ? 'question' : opened?.kind}
            tint=${tint}
            boxOf=${() => boxOf(about)}
            hand=${question !== null ? movedAt.current : openedAt.current}
            corner=${corner}
          >${content}<//>
        `}
        ${firstWords !== undefined && question === null && html`
          <${HungWords}
            words=${[firstWords, ...moreWords]}
            opened=${opened?.kind === 'flow' ? opened.id : null}
            stage=${stage}
            card=${card}
            cardCorner=${corner}
            boxOf=${boxOf}
            hand=${movedAt.current}
            onOver=${moves.dismissWords}
          />
        `}
      </div>
      <div className="sr-only" aria-live="polite">
        ${moves.words.value.map((one) => html`<p key=${one.id}>${one.flow === null ? '' : `${one.flow.name}. `}${one.text}</p>`)}
      </div>
    </section>
  `
}

function HungCard({ card, over, stage, label, kind, tint, boxOf, hand, corner, children }: {
  readonly card: RefObject<HTMLElement | null>
  readonly over: RefObject<HTMLElement | null>
  readonly stage: RefObject<HTMLElement | null>
  readonly label: string
  readonly kind: string | undefined
  readonly tint: number | undefined
  readonly boxOf: () => Box | null
  readonly hand: Point | null
  readonly corner: RefObject<Corner | null>
  readonly children?: ReactNode
}) {
  useHang(card, stage, boxOf, hand, corner)
  useFocusScope({ containerRef: over, restoreFocus: false, initialFocus: () => null })
  // A button that goes, or that waits for an answer, lets the focus fall out of the card.
  useLayoutEffect(() => {
    const { activeElement } = document
    if (activeElement === document.body || activeElement?.matches(':disabled') === true) card.current?.focus({ preventScroll: true })
  })
  return html`
    <section
      ref=${card}
      className="lk-card"
      role="dialog"
      aria-label=${label}
      data-kind=${kind}
      data-tint=${tint}
      data-answering=${kind === 'ask' || kind === 'question' || undefined}
      tabIndex=${-1}
    >${children}</section>
  `
}
