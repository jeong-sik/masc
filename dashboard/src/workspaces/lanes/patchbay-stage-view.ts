/**
 * The rack as signal stages: the cards of one patch stand in stages from left
 * to right, and its cables run between them along the routes the server gave.
 *
 * A patch the reader has not edited carries the layout the server sent with
 * it. An edited one is sent to `Query.patchbayDraft` as it stands and drawn
 * from the answer, so this file holds no copy of the layout rules.
 */

import { useEffect, useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import type { ApiError } from '../../core/transport'
import { html } from '../../lib/html'
import type { Result } from '../../lib/result'
import {
  renderPatchToml,
  shortJackLabel,
  shortPortLabel,
  type PatchbayPatch,
  type PatchbayRackLayout,
} from './patchbay-model'
import type { DockAnswer, DockQuestion, DockRejected, DockTargetCheck } from './patchbay-dock'
import { PatchbayDockQuestions } from './patchbay-dock-questions'
import type { DraftViewOutcome, PatchbayTransport } from './patchbay-relay'
import {
  buildStageModel,
  STAGE_GUTTER_ROOM_PX,
  STAGE_WIRE_LANE_STEP_PX,
  STAGE_WIRE_LANES,
  stageCardName,
  stageKindLabel,
  stageWirePath,
  type StageCard,
  type StagePoint,
  type StageSocket,
} from './patchbay-stage-model'
import './patchbay-stage.css'

export interface PatchbayStageViewProps {
  /** The patch on the rack, as the reader has edited it. */
  readonly patch: PatchbayPatch | null
  /** True when `patch` is no longer the document the server laid out. */
  readonly edited: boolean
  readonly viewDraft: PatchbayTransport['viewDraft']
  readonly groupNameById: ReadonlyMap<string, string>
  readonly selectedCableId: string | null
  readonly onSelectCable: (cableId: string) => void
  /** What the server is asked about a cable drawn from one card to another.
   *  With either absent, the stages show the patch and take no cable. */
  readonly dock?: PatchbayTransport['dock']
  readonly dockTargets?: PatchbayTransport['dockTargets']
  /** Why no cable can be drawn here now, or null when one can. */
  readonly connectBlockedReason?: string | null
  /** The patch after a cable was dropped: it replaces the patch on the rack.
   *  `from` and `to` are the two cards, for the notice the rack shows. */
  readonly onDocked?: (patch: PatchbayPatch, from: string, to: string) => void
}

/** A cable drawn out of a card. `checks` says which cards take it, by address;
 *  null while the server is being asked. `forPatch` is the patch it was drawn
 *  over: what the server said holds for that document only. `droppingOn` is
 *  the card a drop is on its way to, until the server answers. */
interface HeldCable {
  readonly forPatch: PatchbayPatch
  readonly fromAddress: string
  readonly checks: ReadonlyMap<string, DockTargetCheck> | null
  readonly droppingOn: string | null
}

/** A drop the server has questions about. */
interface AskedDrop {
  readonly forPatch: PatchbayPatch
  readonly fromAddress: string
  readonly toAddress: string
  readonly questions: readonly DockQuestion[]
  readonly rejected: DockRejected | null
  readonly busy: boolean
}

type StageReading =
  | { readonly kind: 'none' }
  /** `behind` is true while a newer edit of the same patch is being read. */
  | { readonly kind: 'drawn'; readonly patch: PatchbayPatch; readonly layout: PatchbayRackLayout; readonly behind: boolean }
  | { readonly kind: 'reading' }
  | { readonly kind: 'refused'; readonly reason: string }
  | { readonly kind: 'failed'; readonly message: string }
  /** The patch is edited and this transport cannot ask the server about it. */
  | { readonly kind: 'unreadable' }

interface DraftAnswer {
  readonly patchId: string
  readonly toml: string
  readonly res: Result<DraftViewOutcome, ApiError>
}

function useStageReading(
  patch: PatchbayPatch | null,
  edited: boolean,
  viewDraft: PatchbayTransport['viewDraft'],
): StageReading {
  const toml = useMemo(() => (patch === null ? null : renderPatchToml(patch)), [patch])
  const patchId = patch?.id ?? null
  const carried = patch !== null && !edited && patch.layout !== undefined ? patch.layout : null
  const asks = patchId !== null && toml !== null && carried === null && viewDraft !== undefined
  const [answer, setAnswer] = useState<DraftAnswer | null>(null)

  useEffect(() => {
    if (!asks || viewDraft === undefined || patchId === null || toml === null) return undefined
    const controller = new AbortController()
    void viewDraft(patchId, toml, controller.signal).then((res) => {
      if (!controller.signal.aborted) setAnswer({ patchId, toml, res })
    })
    return () => controller.abort()
  }, [asks, viewDraft, patchId, toml])

  if (patch === null) return { kind: 'none' }
  if (carried !== null) return { kind: 'drawn', patch, layout: carried, behind: false }
  if (viewDraft === undefined) return { kind: 'unreadable' }
  if (answer === null || answer.patchId !== patch.id) return { kind: 'reading' }
  const current = answer.toml === toml
  if (!answer.res.ok) return current ? { kind: 'failed', message: answer.res.error.message } : { kind: 'reading' }
  const outcome = answer.res.value
  switch (outcome.kind) {
    case 'validation_failure':
      return current ? { kind: 'refused', reason: outcome.reason } : { kind: 'reading' }
    case 'viewed':
      if (outcome.patch.layout === undefined) {
        return current ? { kind: 'failed', message: '서버가 단 배치를 보내지 않았습니다' } : { kind: 'reading' }
      }
      return { kind: 'drawn', patch: outcome.patch, layout: outcome.patch.layout, behind: !current }
  }
}

interface StageGeometry {
  readonly width: number
  readonly height: number
  readonly sockets: ReadonlyMap<string, StagePoint>
  readonly cards: ReadonlyMap<string, { readonly top: number; readonly bottom: number }>
  readonly floorY: number
}

const NO_GEOMETRY: StageGeometry = { width: 0, height: 0, sockets: new Map(), cards: new Map(), floorY: 0 }

/** The free height between two cards of one stage; the stylesheet reads it
 *  as `--pb-stage-row-gap`. */
const STAGE_ROW_GAP_PX = 14
/** How far below the lowest card the first returning wire runs. */
const STAGE_FLOOR_CLEARANCE_PX = 14
/** Room below the cards for the returning wires; the stylesheet reads it as
 *  `--pb-stage-floor`. */
const STAGE_FLOOR_ROOM_PX = STAGE_FLOOR_CLEARANCE_PX + STAGE_WIRE_LANES * STAGE_WIRE_LANE_STEP_PX + 10

/** Where the sockets and cards are, measured against the scrolling content so
 *  that the wires stay on their sockets when the stages scroll. */
function useStageGeometry(content: HTMLDivElement | null, signature: string): StageGeometry {
  const [geometry, setGeometry] = useState<StageGeometry>(NO_GEOMETRY)

  useLayoutEffect(() => {
    if (content === null) return undefined
    let frame: number | null = null
    const measure = () => {
      frame = null
      const origin = content.getBoundingClientRect()
      const sockets = new Map<string, StagePoint>()
      for (const el of content.querySelectorAll<HTMLElement>('[data-pb-stage-jack]')) {
        const jack = el.dataset.pbStageJack
        if (!jack) continue
        const r = el.getBoundingClientRect()
        if (r.width === 0 && r.height === 0) continue
        sockets.set(jack, { x: r.left - origin.left + r.width / 2, y: r.top - origin.top + r.height / 2 })
      }
      const cards = new Map<string, { top: number; bottom: number }>()
      let lowest = 0
      for (const el of content.querySelectorAll<HTMLElement>('[data-pb-stage-card]')) {
        const address = el.dataset.pbStageCard
        if (!address) continue
        const r = el.getBoundingClientRect()
        const bottom = r.bottom - origin.top
        cards.set(address, { top: r.top - origin.top, bottom })
        lowest = Math.max(lowest, bottom)
      }
      setGeometry({
        width: Math.max(origin.width, content.scrollWidth),
        height: Math.max(origin.height, content.scrollHeight),
        sockets,
        cards,
        floorY: lowest + STAGE_FLOOR_CLEARANCE_PX,
      })
    }
    const schedule = () => {
      if (frame === null) frame = window.requestAnimationFrame(measure)
    }
    measure()
    window.addEventListener('resize', schedule)
    const observer = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(schedule)
    observer?.observe(content)
    return () => {
      if (frame !== null) window.cancelAnimationFrame(frame)
      observer?.disconnect()
      window.removeEventListener('resize', schedule)
    }
  }, [content, signature])

  return geometry
}

export function PatchbayStageView(props: PatchbayStageViewProps) {
  const reading = useStageReading(props.patch, props.edited, props.viewDraft)
  const [content, setContent] = useState<HTMLDivElement | null>(null)

  const drawn = reading.kind === 'drawn' ? reading : null
  const built = useMemo(
    () => (drawn === null ? null : buildStageModel(drawn.patch.cables, drawn.layout)),
    [drawn?.patch, drawn?.layout],
  )
  const model = built !== null && built.ok ? built.value : null
  const signature = useMemo(
    () =>
      model === null
        ? ''
        : JSON.stringify(
            model.columns.map((column) =>
              column.cards.map((card) => [card.address, card.inSockets.length, card.outSockets.length]),
            ),
          ),
    [model],
  )
  const geometry = useStageGeometry(model === null ? null : content, signature)

  const note = ((): { readonly text: string; readonly alert: boolean; readonly testId: string } | null => {
    switch (reading.kind) {
      case 'none':
        return { text: '패치를 고르면 신호 단이 보입니다.', alert: false, testId: 'pb-stage-empty' }
      case 'reading':
        return { text: '단 배치를 읽는 중…', alert: false, testId: 'pb-stage-reading' }
      case 'refused':
        return { text: `지금 초안은 패치로 읽히지 않아 단을 그릴 수 없습니다: ${reading.reason}`, alert: true, testId: 'pb-stage-refused' }
      case 'failed':
        return { text: `단 배치를 읽지 못했습니다: ${reading.message}`, alert: true, testId: 'pb-stage-failed' }
      case 'unreadable':
        return { text: '저장하지 않은 변경은 저장한 뒤에 신호 단으로 볼 수 있습니다.', alert: false, testId: 'pb-stage-unreadable' }
      case 'drawn':
        if (built !== null && !built.ok) {
          return { text: `단 배치를 그리지 못했습니다: ${built.error}`, alert: true, testId: 'pb-stage-failed' }
        }
        if (model !== null && model.columns.every((column) => column.cards.length === 0)) {
          return {
            text: '아직 꽂힌 모듈이 없습니다. 선반 보기에서 포트를 이으면 여기에 단이 생깁니다.',
            alert: false,
            testId: 'pb-stage-empty',
          }
        }
        return reading.behind ? { text: '바뀐 초안의 단 배치를 읽는 중…', alert: false, testId: 'pb-stage-reading' } : null
    }
  })()

  const utilities = drawn?.patch.utilities ?? []
  const utilById = useMemo(() => new Map(utilities.map((u) => [u.id, u])), [utilities])

  // ── A cable from one card to another ────────────────────────────
  const [heldCable, setHeld] = useState<HeldCable | null>(null)
  const [askedDrop, setAsked] = useState<AskedDrop | null>(null)
  const [dropNotice, setDropNotice] = useState<string | null>(null)
  const requestRef = useRef<AbortController | null>(null)
  useEffect(() => () => requestRef.current?.abort(), [])

  const { dock, dockTargets, onDocked } = props
  const rackPatch = props.patch
  const latestPatchRef = useRef(rackPatch)
  latestPatchRef.current = rackPatch
  // A cable held over a patch that has changed since is no longer held.
  const held = heldCable !== null && heldCable.forPatch === rackPatch ? heldCable : null
  const asked = askedDrop !== null && askedDrop.forPatch === rackPatch ? askedDrop : null
  // A cable is drawn over the patch as the reader has it now. While an older
  // drawing is still shown, its cards may not be the patch's cards.
  const canConnect =
    dock !== undefined
    && dockTargets !== undefined
    && onDocked !== undefined
    && rackPatch !== null
    && drawn !== null
    && !drawn.behind
    && (props.connectBlockedReason ?? null) === null
  const cardTitle = (address: string): string => {
    const card = model?.columns.flatMap((column) => column.cards).find((c) => c.address === address)
    return card === undefined ? address : stageCardName(card, props.groupNameById, utilities).title
  }
  const newRequest = (): AbortSignal => {
    requestRef.current?.abort()
    const controller = new AbortController()
    requestRef.current = controller
    return controller.signal
  }
  const putCableDown = () => {
    requestRef.current?.abort()
    setHeld(null)
    setAsked(null)
  }

  const pickUpCable = async (fromAddress: string) => {
    if (!canConnect || dockTargets === undefined || rackPatch === null || model === null) return
    const addresses = model.columns.flatMap((column) => column.cards.map((card) => card.address))
    const signal = newRequest()
    setHeld({ forPatch: rackPatch, fromAddress, checks: null, droppingOn: null })
    setAsked(null)
    setDropNotice(null)
    const res = await dockTargets(
      { id: rackPatch.id, toml: renderPatchToml(rackPatch) },
      { kind: 'cable_from_card', address: fromAddress },
      addresses.map((address) => ({ kind: 'in_card' as const, address })),
      signal,
    )
    if (signal.aborted || latestPatchRef.current !== rackPatch) return
    if (!res.ok) {
      setHeld(null)
      setDropNotice(`이을 수 있는 카드를 읽지 못했습니다: ${res.error.message}`)
      return
    }
    switch (res.value.kind) {
      case 'invalid_draft':
        setHeld(null)
        setDropNotice(`지금 초안은 패치로 읽히지 않아 이을 수 없습니다: ${res.value.reason}`)
        return
      case 'checked': {
        const checks = res.value.checks
        if (checks.length !== addresses.length) {
          setHeld(null)
          setDropNotice('서버가 카드 수와 다른 답을 보냈습니다. 다시 시도해 주세요.')
          return
        }
        setHeld({
          forPatch: rackPatch,
          fromAddress,
          checks: new Map(addresses.map((address, i) => [address, checks[i]!])),
          droppingOn: null,
        })
        return
      }
    }
  }

  const dropCable = async (fromAddress: string, toAddress: string, answers: readonly DockAnswer[]) => {
    if (dock === undefined || onDocked === undefined || rackPatch === null) return
    const signal = newRequest()
    // Until the server answers, no card takes another press.
    setHeld((prev) => (prev === null ? prev : { ...prev, droppingOn: toAddress }))
    setAsked((prev) => (prev === null ? prev : { ...prev, busy: true }))
    setDropNotice(null)
    const res = await dock(
      { id: rackPatch.id, toml: renderPatchToml(rackPatch) },
      { kind: 'cable_from_card', address: fromAddress },
      { kind: 'in_card', address: toAddress },
      answers,
      signal,
    )
    if (signal.aborted || latestPatchRef.current !== rackPatch) return
    if (!res.ok) {
      setHeld((prev) => (prev === null ? prev : { ...prev, droppingOn: null }))
      setAsked((prev) => (prev === null ? prev : { ...prev, busy: false }))
      setDropNotice(`케이블을 놓지 못했습니다: ${res.error.message}`)
      return
    }
    const outcome = res.value
    switch (outcome.kind) {
      case 'docked':
        setHeld(null)
        setAsked(null)
        onDocked(outcome.patch, cardTitle(fromAddress), cardTitle(toAddress))
        return
      case 'needs_answers':
        setAsked({
          forPatch: rackPatch,
          fromAddress,
          toAddress,
          questions: outcome.questions,
          rejected: outcome.rejected,
          busy: false,
        })
        return
      case 'refused':
        setHeld(null)
        setAsked(null)
        setDropNotice(`여기에는 이을 수 없습니다: ${outcome.detail}`)
        return
      case 'invalid_draft':
        setHeld(null)
        setAsked(null)
        setDropNotice(`이은 뒤의 초안이 패치로 읽히지 않습니다: ${outcome.reason}`)
        return
    }
  }


  const renderSocket = (socket: StageSocket, side: 'in' | 'out') => html`
    <li
      key=${socket.jack}
      className=${`pb-stage-socket pb-stage-socket--${side}`}
      data-testid=${`pb-stage-jack-${socket.jack}`}
      title=${socket.jack}
    >
      <span className="pb-stage-dot" data-pb-stage-jack=${socket.jack} aria-hidden="true"></span>
      <span className="pb-stage-port">${shortPortLabel(socket.port)}</span>
    </li>
  `

  const renderCard = (card: StageCard) => {
    const name = stageCardName(card, props.groupNameById, utilities)
    const kind = stageKindLabel(card.kind)
    // While a drop's questions are open, only its two cards are marked.
    const takes = asked !== null ? null : (held?.checks?.get(card.address) ?? null)
    const cableFrom = (asked?.fromAddress ?? held?.fromAddress) === card.address
    const cableTo = asked?.toAddress === card.address
    return html`
      <article
        key=${card.address}
        className="pb-stage-card"
        data-kind=${card.kind}
        data-testid=${`pb-stage-card-${card.address}`}
        data-pb-stage-card=${card.address}
        data-held=${cableFrom ? 'true' : 'false'}
        data-takes=${cableTo ? 'true' : takes === null ? undefined : takes.takes ? 'true' : 'false'}
        aria-label=${`${kind} ${name.title}`}
      >
        ${card.inSockets.length > 0 && html`
          <ul className="pb-stage-sockets pb-stage-sockets--in" aria-label="받는 포트">
            ${card.inSockets.map((socket) => renderSocket(socket, 'in'))}
          </ul>
        `}
        <div className="pb-stage-face">
          <span className="pb-kicker">${kind}</span>
          <h3 className="pb-stage-title">${name.title}</h3>
          ${name.sub !== null && html`<p className="pb-stage-sub mono">${name.sub}</p>`}
        </div>
        ${card.outSockets.length > 0 && html`
          <ul className="pb-stage-sockets pb-stage-sockets--out" aria-label="내보내는 포트">
            ${card.outSockets.map((socket) => renderSocket(socket, 'out'))}
          </ul>
        `}
        ${canConnect && asked === null && html`
          <div className="pb-stage-card-actions">
            ${held === null && html`
              <button
                type="button"
                className="pb-stage-link"
                data-testid=${`pb-stage-link-${card.address}`}
                title="이 카드에서 케이블을 꺼내 다른 카드에 잇습니다"
                onClick=${() => void pickUpCable(card.address)}
              >
                잇기
              </button>
            `}
            ${held !== null && held.checks === null && held.fromAddress === card.address && html`
              <span className="pb-stage-held-note">이을 수 있는 카드를 읽는 중…</span>
            `}
            ${held !== null && takes !== null && html`
              <button
                type="button"
                className="pb-stage-link"
                data-testid=${`pb-stage-drop-${card.address}`}
                disabled=${!takes.takes || held.droppingOn !== null}
                aria-busy=${held.droppingOn === card.address}
                title=${takes.takes ? `${cardTitle(held.fromAddress)} 에서 온 케이블을 여기에 잇습니다` : takes.detail}
                onClick=${() => void dropCable(held.fromAddress, card.address, [])}
              >
                ${held.droppingOn === card.address ? '잇는 중…' : '여기에 잇기'}
              </button>
              ${!takes.takes && html`<span className="pb-stage-held-note" data-testid=${`pb-stage-refusal-${card.address}`}>${takes.detail}</span>`}
            `}
          </div>
        `}
      </article>
    `
  }

  const laneCount = new Map<string, number>()
  const wires = (model?.wires ?? []).flatMap((wire) => {
    const lane = (laneCount.get(wire.geometry) ?? 0) % STAGE_WIRE_LANES
    laneCount.set(wire.geometry, (laneCount.get(wire.geometry) ?? 0) + 1)
    const from = geometry.sockets.get(wire.fromJack)
    const to = geometry.sockets.get(wire.toJack)
    const toCard = geometry.cards.get(wire.toAddress)
    if (from === undefined || to === undefined || toCard === undefined) return []
    const d = stageWirePath(wire.geometry, from, to, {
      toCardTop: toCard.top,
      toCardBottom: toCard.bottom,
      rowGap: STAGE_ROW_GAP_PX,
      floorY: geometry.floorY,
      lane,
    })
    return [{ wire, d }]
  })

  return html`
    <div
      className="pb-stage"
      data-testid="pb-stage"
      data-behind=${drawn?.behind === true ? 'true' : 'false'}
      aria-busy=${reading.kind === 'reading' || drawn?.behind === true}
      style=${{
        '--pb-stage-row-gap': `${STAGE_ROW_GAP_PX}px`,
        '--pb-stage-floor': `${STAGE_FLOOR_ROOM_PX}px`,
        '--pb-stage-gutter': `${STAGE_GUTTER_ROOM_PX}px`,
      }}
    >
      ${note !== null && html`
        <p className="pb-stage-note" role=${note.alert ? 'alert' : 'status'} data-testid=${note.testId}>${note.text}</p>
      `}
      ${dropNotice !== null && html`
        <p className="pb-stage-note" role="alert" data-testid="pb-stage-drop-notice">${dropNotice}</p>
      `}
      ${held !== null && asked === null && html`
        <div className="pb-stage-held" data-testid="pb-stage-held" role="status">
          <span>
            ${held.checks === null
              ? `${cardTitle(held.fromAddress)} 에서 케이블을 꺼냈습니다.`
              : `${cardTitle(held.fromAddress)} 에서 꺼낸 케이블을 이을 카드를 고르세요.`}
          </span>
          <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" data-testid="pb-stage-held-cancel" onClick=${putCableDown}>
            내려놓기
          </button>
        </div>
      `}
      ${asked !== null && html`
        <${PatchbayDockQuestions}
          title=${`${cardTitle(asked.fromAddress)} 에서 ${cardTitle(asked.toAddress)} 로 잇기`}
          questions=${asked.questions}
          rejected=${asked.rejected}
          busy=${asked.busy}
          onSubmit=${(answers: readonly DockAnswer[]) => void dropCable(asked.fromAddress, asked.toAddress, answers)}
          onCancel=${putCableDown}
        />
      `}
      ${model !== null && html`
        <div className="pb-stage-scroll">
          <div className="pb-stage-content" ref=${setContent}>
            ${model.columns.map((column) => html`
              <section
                key=${column.bayId}
                className="pb-stage-bay"
                data-testid=${`pb-stage-bay-${column.index}`}
                data-pinned=${column.pinned ? 'true' : 'false'}
                aria-label=${column.title}
              >
                <header className="pb-stage-bay-head">
                  <span className="pb-stage-bay-title">${column.title}</span>
                  ${column.pinned && html`<span className="pb-stage-bay-pin">고정</span>`}
                </header>
                <div className="pb-stage-bay-cards">${column.cards.map(renderCard)}</div>
              </section>
            `)}
            <svg className="pb-stage-wires" width=${geometry.width} height=${geometry.height} data-testid="pb-stage-wires">
              ${wires.map(({ wire, d }) => {
                const selected = props.selectedCableId === wire.cableId
                const label = `${shortJackLabel(wire.fromJack, props.groupNameById, utilById)} → ${shortJackLabel(wire.toJack, props.groupNameById, utilById)}`
                return html`
                  <g
                    key=${wire.cableId}
                    className="pb-stage-wire"
                    data-testid=${`pb-stage-wire-${wire.cableId}`}
                    data-geometry=${wire.geometry}
                    data-selected=${selected ? 'true' : 'false'}
                    role="button"
                    tabIndex=${0}
                    aria-pressed=${selected}
                    aria-label=${`연결 ${label}`}
                    onClick=${() => props.onSelectCable(wire.cableId)}
                    onKeyDown=${(e: ReactKeyboardEvent<SVGGElement>) => {
                      if (e.key !== 'Enter' && e.key !== ' ') return
                      e.preventDefault()
                      props.onSelectCable(wire.cableId)
                    }}
                  >
                    <title>${label}</title>
                    <path className="pb-stage-wire-hit" d=${d} />
                    <path className="pb-stage-wire-line" d=${d} />
                  </g>
                `
              })}
            </svg>
          </div>
        </div>
      `}
    </div>
  `
}
