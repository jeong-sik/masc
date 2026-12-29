/**
 * The rack as signal stages: the cards of one patch stand in stages from left
 * to right, and its cables run between them along the routes the server gave.
 *
 * A patch the reader has not edited carries the layout the server sent with
 * it. An edited one is sent to `Query.patchbayDraft` as it stands and drawn
 * from the answer, so this file holds no copy of the layout rules.
 */

import {
  useEffect,
  useId,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type MouseEvent as ReactMouseEvent,
} from 'react'
import { Sparkles, Webhook, Zap } from 'lucide-react'
import { html } from '../../lib/html'
import { isUnmodifiedKeyDown, preventRepeatedEnter } from '../../lib/keyboard'
import { moduleAddrKey, parseModuleAddr } from '../../lib/patchbay-address'
import { portLabelOn, shortJackLabel, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type { CableActivity } from './patchbay-cable-activity'
import { PatchbayPreviewStop, PatchbayWirePacket, previewStopLabel } from './patchbay-wire-packet'
import type { PreviewGateStop } from './patchbay-signal-flow'
import {
  isDynamicWebhookPackage,
  POKE_ARMED_LABEL,
  protocolShortLabel,
  type WebhookBindingInventory,
  type WebhookDeclarationInventory,
} from '../runtime/addon-webhooks'
import type { DockAnswer, DockTemplate } from '../../patchbay/patchbay-dock'
import { PatchbayDockQuestions } from './patchbay-dock-questions'
import { loopOf, LoopNotice } from './patchbay-loop-notice'
import {
  cablePlaces,
  dropPlace,
  modulePlaces,
  useStageDocking,
  type Carried,
  type DropPlace,
} from './patchbay-stage-docking'
import { useStageDrag } from './patchbay-stage-drag'
import {
  openMemberOn,
  openOnOwnCard,
  StageCardKeeper,
  StageCardMembers,
  StageKeeperTitle,
  type StageRoster,
} from './patchbay-stage-keepers'
import { STAGE_FLOOR_ROOM_PX, STAGE_ROW_GAP_PX, useStageGeometry } from './patchbay-stage-geometry'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { StageCardReseat, useStageReseat, type SeatOccupant } from './patchbay-stage-reseat'
import { useStageReading } from './patchbay-stage-reading'
import { onlyReviews, WalkCard } from './patchbay-walk-card'
import {
  buildStageModel,
  STAGE_GUTTER_ROOM_PX,
  STAGE_WIRE_LANES,
  stageCardName,
  stageKindLabel,
  stageWirePath,
  type StageCard,
  type StageSocket,
} from './patchbay-stage-model'
import './patchbay-stage.css'

export interface PatchbayStageViewProps {
  readonly fusionAvailable?: boolean
  /** The patch on the rack, as the reader has edited it. */
  readonly patch: PatchbayPatch | null
  /** True when `patch` is no longer the document the server laid out. */
  readonly edited: boolean
  readonly viewDraft: PatchbayTransport['viewDraft']
  readonly groupNameById: ReadonlyMap<string, string>
  readonly selectedCableId: string | null
  readonly hoveredCableId?: string | null
  readonly previewStops?: ReadonlyMap<string, PreviewGateStop>
  readonly onSelectCable: (cableId: string) => void
  readonly onHoverCable?: (cableId: string | null) => void
  readonly activity?: CableActivity
  /** What each cable at work says, by cable id. */
  readonly workByCable?: ReadonlyMap<string, string>
  /** Open the 3-step Trigger & Webhook Setup Wizard directly from the Stage toolbar. */
  readonly onOpenTriggerWizard?: () => void
  /** What the server is asked about a drop on the stages. With either absent,
   *  the stages show the patch and take nothing. */
  readonly dock?: PatchbayTransport['dock']
  readonly dockTargets?: PatchbayTransport['dockTargets']
  /** Why nothing can be changed here now, or null when it can. */
  readonly connectBlockedReason?: string | null
  /** The patch after a drop: it replaces the patch on the rack. `what` says
   *  what was done, for the notice the rack shows. */
  readonly onDocked?: (patch: PatchbayPatch, what: string) => void
  /** With it absent the cards name their modules and show no Keeper. */
  readonly roster?: StageRoster
  /** Asks the server to put another module in a card's seat. */
  readonly reseat?: PatchbayTransport['reseat']
  /** The Keepers and groups the rack knows: who can take a Keeper's or a
   *  group's seat. A Keeper or group card that is none of them is an empty
   *  seat. With it absent no seat is offered. */
  readonly seatOccupants?: readonly SeatOccupant[]
  /** Webhook declarations keyed by `addon:<runId>/<installationId>`. */
  readonly webhookByAddress?: ReadonlyMap<string, WebhookDeclarationInventory>
  /** Open the inline Patchbay Webhook drawer focused on an installation. */
  readonly onOpenWebhookDrawer?: (installationId: string) => void
  /** Press a ready inbound Webhook/Signal binding's poke button on a stage card.
   *  `clickCount` is the click's `detail`, 0 for a key press. */
  readonly onPokeWebhook?: (
    decl: WebhookDeclarationInventory,
    binding: WebhookBindingInventory,
    clickCount: number,
    button: HTMLButtonElement,
  ) => void | Promise<void>
  /** Active `installationId:bindingId` currently being poked from the canvas. */
  readonly pokingWebhookKey?: string | null
  /** The `installationId:bindingId` whose next press sends the test signal. */
  readonly armedPokeWebhookKey?: string | null
  /** Focus left the poke button with this `installationId:bindingId`. */
  readonly onPokeWebhookBlur?: (pokeKey: string) => void
}

/** The modules a reader can put on the rack, in the order the drawer lists
 *  them, with what each one is for. A goal module is left out until something
 *  rings its jacks: a reader could not tell that it does nothing. */
const MODULE_TEMPLATES: readonly { readonly template: DockTemplate; readonly note: string }[] = [
  { template: 'KEEPER', note: 'Keeper 한 명. 받은함으로 깨우고, 턴이 끝나면 알립니다.' },
  { template: 'GROUP', note: '여러 Keeper의 묶음. 구성원 한 명이나 전체에게 보냅니다.' },
  { template: 'TOOL', note: '도구 호출이 성공하거나 실패했을 때 알립니다.' },
  { template: 'FUSION', note: '이 패치에 있는 패널과 심판에게 묻고 답을 받습니다.' },
  { template: 'ADDON', note: '설치한 Add-on · Webhook의 수신 이벤트를 받고, 외부 발신·실행을 맡깁니다.' },
  { template: 'SCHEDULE', note: '회차가 도래하면 예약에 지정한 Keeper의 받은함으로 보냅니다.' },
  { template: 'UTILITY_GATE', note: '조건이 맞을 때만 통과시킵니다.' },
  { template: 'UTILITY_SWITCH', note: '조건에 따라 갈라 보냅니다.' },
]

/** What each kind of new module is called, the drawer's and the others'. */
const TEMPLATE_LABEL: Readonly<Record<DockTemplate, string>> = {
  KEEPER: 'Keeper',
  GROUP: '그룹',
  GOAL: '목표',
  FUSION: '패널 심의',
  TOOL: '도구',
  ADDON: 'Add-on',
  SCHEDULE: '예약',
  UTILITY_GATE: '조건',
  UTILITY_SWITCH: '분기',
}

export function PatchbayStageView(props: PatchbayStageViewProps) {
  const svgPrefix = useId().replace(/[^a-zA-Z0-9_-]/g, '')
  const reading = useStageReading(props.patch, props.edited, props.viewDraft)
  const [content, setContent] = useState<HTMLDivElement | null>(null)
  const drawn = reading.kind === 'drawn' ? reading : null
  // During a draft read the diagram can still show the previous endpoints.
  const activity = drawn?.behind ? undefined : props.activity
  const previewStops = drawn?.behind ? undefined : props.previewStops
  const workByCable = drawn?.behind ? undefined : props.workByCable
  // The patch drawn is the document the server answered for, an edited one included, so its loop is that
  // document's.
  const drawnLoop = loopOf(drawn?.patch ?? null)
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
              column.cards.map((card) => [
                card.address,
                card.inSockets.map((socket) => socket.jack),
                card.outSockets.map((socket) => socket.jack),
              ]),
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
            text:
              props.dock !== undefined && props.dockTargets !== undefined && (props.connectBlockedReason ?? null) === null
                ? '아직 꽂힌 모듈이 없습니다. 「+ 모듈 꽂기」로 첫 모듈을 꽂으세요.'
                : '아직 꽂힌 모듈이 없습니다. 선반 보기에서 잭을 이으면 여기에 단이 생깁니다.',
            alert: false,
            testId: 'pb-stage-empty',
          }
        }
        return reading.behind ? { text: '바뀐 초안의 단 배치를 읽는 중…', alert: false, testId: 'pb-stage-reading' } : null
    }
  })()

  const utilities = drawn?.patch.utilities ?? []
  const walks = drawn?.patch.walks ?? []
  const utilById = useMemo(() => new Map(utilities.map((u) => [u.id, u])), [utilities])

  // ── Carrying a cable, a card or a new module ────────────────────
  const { onDocked } = props
  const cardTitle = (address: string): string => {
    const card = model?.columns.flatMap((column) => column.cards).find((c) => c.address === address)
    return card === undefined ? address : stageCardName(card, props.groupNameById, utilities).title
  }
  /** A place in words, as the strips and the notice name it. */
  const placeText = (place: DropPlace): string => {
    const columns = model?.columns ?? []
    switch (place.target.kind) {
      case 'in_card':
        return cardTitle(place.target.address)
      case 'bay_gap': {
        const at = place.target.insertIndex
        if (columns.length === 0) return '첫 단'
        if (at <= 0) return '맨 앞 새 단'
        if (at >= columns.length) return '맨 뒤 새 단'
        return `${columns[at - 1]!.title} 뒤 새 단`
      }
      case 'bay_slot': {
        const bayIndex = place.target.bayIndex
        return `${columns.find((column) => column.index === bayIndex)?.title ?? `${bayIndex + 1}번째 단`} 맨 아래`
      }
      case 'cable_splice':
        return `연결 ${place.target.cableId}`
      case 'in_jack':
        return place.target.inJack
    }
  }
  const carriedText = (carried: Carried): string => {
    switch (carried.kind) {
      case 'cable':
        return `${cardTitle(carried.fromAddress)}에서 꺼낸 케이블`
      case 'module':
        return `${cardTitle(carried.address)} 카드`
      case 'template':
        return `새 ${TEMPLATE_LABEL[carried.template]} 모듈`
      case 'walk':
        return `walk ${carried.walkId}`
    }
  }
  const doneText = (carried: Carried, place: DropPlace): string => {
    switch (carried.kind) {
      case 'cable':
        return `연결을 더했습니다: ${cardTitle(carried.fromAddress)} → ${placeText(place)}`
      case 'module':
        return `${cardTitle(carried.address)} 카드를 옮겼습니다 (${placeText(place)})`
      case 'template':
        return `새 ${TEMPLATE_LABEL[carried.template]} 모듈을 꽂았습니다 (${placeText(place)})`
      case 'walk':
        return `walk ${carried.walkId} 카드를 꽂았습니다 (${placeText(place)})`
    }
  }
  // The card a drop put on the rack or moved, in the patch it was dropped on.
  const [arrivedCard, setArrived] = useState<{ readonly patchId: string; readonly address: string } | null>(null)
  const arrived = arrivedCard !== null && arrivedCard.patchId === props.patch?.id ? arrivedCard.address : null
  const docking = useStageDocking({
    patch: props.patch,
    dock: props.dock,
    dockTargets: props.dockTargets,
    onDocked:
      onDocked === undefined
        ? undefined
        : (patch, carried, place, focusModule) => {
            setArrived(focusModule === null ? null : { patchId: patch.id, address: focusModule })
            onDocked(patch, doneText(carried, place))
          },
  })
  const { held, asked } = docking
  const source = asked?.carried.kind === 'cable' ? parseModuleAddr(asked.carried.fromAddress) : null
  // Something is carried over the patch as the reader has it now. While an
  // older drawing is still shown, its cards may not be the patch's cards.
  const canConnect =
    docking.available
    && drawn !== null
    && !drawn.behind
    && (props.connectBlockedReason ?? null) === null
  const [drawerOpen, setDrawerOpen] = useState(false)
  // A walk gets a card with its first cable. Until then the drawer offers it,
  // so that a cable can be drawn to it here. A walk that only reviews takes
  // no cable, as on the shelf, so it is not offered.
  const walksOffStage = (() => {
    const onStage = new Set(model?.columns.flatMap((column) => column.cards.map((card) => card.address)) ?? [])
    return walks.filter(
      (walk) => !onlyReviews(walk, walks, drawn?.patch.cables ?? []) && !onStage.has(moduleAddrKey({ kind: 'walk', id: walk.id })),
    )
  })()
  const carriesModule = held !== null && held.carried.kind !== 'cable'
  // The card a drop put on the rack or moved is brought into view once it is drawn.
  useEffect(() => {
    if (arrived === null || content === null) return
    const card = [...content.querySelectorAll<HTMLElement>('[data-pb-stage-card]')].find(
      (el) => el.dataset.pbStageCard === arrived,
    )
    card?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }, [arrived, content, signature])
  // ── Another module in a card's seat ─────────────────────────────
  const reseating = useStageReseat({
    patch: props.patch,
    enabled: canConnect,
    reseat: props.reseat,
    onReseated:
      onDocked === undefined
        ? undefined
        : (patch, seat, occupant) => {
            setArrived({ patchId: patch.id, address: occupant.address })
            onDocked(patch, `자리를 바꿨습니다: ${cardTitle(seat)} → ${occupant.label}`)
          },
  })
  const seatOccupants = props.seatOccupants
  // Closing the form by hand puts the focus back on the button that opened it.
  const reseatButtons = useRef(new Map<string, HTMLButtonElement>())
  const closeReseat = () => {
    const seat = reseating.open?.seat
    reseating.cancel()
    if (seat !== undefined) reseatButtons.current.get(seat)?.focus()
  }
  const pickUp = (carried: Carried) => {
    if (!canConnect || model === null) return
    setDrawerOpen(false)
    setArrived(null)
    reseating.cancel()
    docking.pickUp(carried, carried.kind === 'cable' ? cablePlaces(model) : modulePlaces(model))
  }
  // A press that moves carries the thing to where the pointer is let go.
  const [scroller, setScroller] = useState<HTMLDivElement | null>(null)
  const { dragging, press } = useStageDrag({
    content,
    scroller,
    onStart: pickUp,
    takes: (placeKey) => canConnect && held?.checks?.get(placeKey)?.takes === true,
    onDrop: (placeKey) => {
      if (held === null || model === null) return
      const place = [...cablePlaces(model), ...modulePlaces(model)].find((p) => p.key === placeKey)
      if (place !== undefined) docking.drop(held.carried, place, [])
    },
  })
  const snapKey = dragging?.snapKey ?? null
  // A cable that is dragged runs from the side of its card the cables leave by.
  const ghostFrom = (() => {
    if (dragging === null || dragging.carried.kind !== 'cable') return null
    const box = geometry.cards.get(dragging.carried.fromAddress)
    return box === undefined ? null : { x: box.right, y: (box.top + box.bottom) / 2 }
  })()

  const renderSocket = (card: StageCard, socket: StageSocket, side: 'in' | 'out') => html`
    <li
      key=${socket.jack}
      className=${`pb-stage-socket pb-stage-socket--${side}`}
      data-testid=${`pb-stage-jack-${socket.jack}`}
      title=${socket.jack}
    >
      <span className="pb-stage-dot" data-pb-stage-jack=${socket.jack} aria-hidden="true"></span>
      <span className="pb-stage-port">${portLabelOn(parseModuleAddr(card.address)?.kind ?? null, socket.port)}</span>
    </li>
  `

  // The Keeper whose status card is open has a card of its own on the stages.
  const ownCardOpen =
    props.roster !== undefined
    && openOnOwnCard(props.roster, (model?.columns ?? []).flatMap((column) => column.cards.map((card) => card.address)))

  const renderCard = (card: StageCard) => {
    const name = stageCardName(card, props.groupNameById, utilities)
    const kind = stageKindLabel(card.kind)
    const cardPlace = dropPlace({ kind: 'in_card', address: card.address })
    // While a drop's questions are open, only the cards of that drop are marked.
    const takes = asked !== null ? null : (held?.checks?.get(cardPlace.key) ?? null)
    const carried = asked?.carried ?? held?.carried ?? null
    const carriedFrom =
      carried !== null
      && ((carried.kind === 'cable' && carried.fromAddress === card.address)
        || (carried.kind === 'module' && carried.address === card.address))
    const dropsHere = asked !== null && asked.place.key === cardPlace.key
    const roster = props.roster
    const group = roster?.groups.get(card.address) ?? null
    const seated = roster?.keepers.get(card.address) ?? null
    const openHere = roster === undefined ? null : openMemberOn(roster, group, seated, ownCardOpen)
    // A Keeper's or a group's seat takes one of the Keepers and groups the rack knows.
    const takesSeat = seatOccupants !== undefined && (card.kind === 'KEEPER' || card.kind === 'GROUP')
    const emptySeat = takesSeat && !seatOccupants.some((occupant) => occupant.address === card.address)
    const others = takesSeat ? seatOccupants.filter((occupant) => occupant.address !== card.address) : []
    const reseatHere = reseating.open !== null && reseating.open.seat === card.address ? reseating.open : null
    const webhookDecl = card.kind === 'ADDON' ? (props.webhookByAddress?.get(card.address) ?? null) : null
    const isWebhookCard = webhookDecl !== null && (isDynamicWebhookPackage(webhookDecl.packageId) || webhookDecl.bindings.length > 0)
    const webhookUnready = webhookDecl !== null
      ? webhookDecl.bindings.filter((b) => b.credentialStatus !== 'ready').length
      : 0
    const webhookProtocols = webhookDecl !== null
      ? [...new Set(webhookDecl.bindings.map((b) => protocolShortLabel(b.protocol)))]
      : []
    const displayKind = isWebhookCard ? 'Webhook' : kind
    const stageWalk = card.kind === 'WALK'
      ? walks.find((walk) => moduleAddrKey({ kind: 'walk', id: walk.id }) === card.address) ?? null
      : null
    return html`
      <article
        key=${card.address}
        className=${`pb-stage-card ${isWebhookCard ? 'pb-stage-card--webhook' : ''}`}
        data-kind=${card.kind}
        data-testid=${`pb-stage-card-${card.address}`}
        data-pb-stage-card=${card.address}
        data-pb-stage-place=${cardPlace.key}
        data-snap=${snapKey === cardPlace.key ? 'true' : 'false'}
        data-held=${carriedFrom ? 'true' : 'false'}
        data-takes=${dropsHere ? 'true' : takes === null ? undefined : takes.takes ? 'true' : 'false'}
        data-arrived=${arrived === card.address ? 'true' : 'false'}
        data-pulsed=${activity?.reachedModules.has(card.address) ? 'true' : 'false'}
        aria-label=${`${displayKind} ${name.title}`}
      >
        ${card.inSockets.length > 0 && html`
          <ul className="pb-stage-sockets pb-stage-sockets--in" aria-label="받음 잭">
            ${card.inSockets.map((socket) => renderSocket(card, socket, 'in'))}
          </ul>
        `}
        <div className="pb-stage-face">
          <span className="pb-kicker">
            ${isWebhookCard && html`<${Webhook} size=${12} aria-hidden="true" /> `}
            ${displayKind}
          </span>
          <h3 className="pb-stage-title">
            ${roster !== undefined && seated !== null
              ? html`<${StageKeeperTitle}
                  roster=${roster}
                  seated=${seated}
                  open=${openHere !== null}
                  address=${card.address}
                  title=${name.title}
                />`
              : name.title}
          </h3>
          ${name.sub !== null && html`<p className="pb-stage-sub mono">${name.sub}</p>`}
          ${stageWalk !== null && html`<${WalkCard} walk=${stageWalk} walks=${walks} />`}
          ${isWebhookCard && webhookDecl !== null && html`
            <div className="pb-stage-wh-meta">
              ${!webhookDecl.operatorAuthority
                ? html`<span className="pb-wh-badge" data-tone="warn">권한 필요</span>`
                : webhookUnready > 0
                  ? html`<span className="pb-wh-badge" data-tone="err">키 점검 ${webhookUnready}</span>`
                  : webhookDecl.bindings.length > 0
                    ? html`<span className="pb-wh-badge" data-tone="ok">준비됨 ${webhookDecl.bindings.length}</span>`
                    : html`<span className="pb-wh-badge" data-tone="idle">연결 없음</span>`}
              ${webhookProtocols.slice(0, 3).map((label) => html`
                <span key=${label} className="pb-wh-proto-tag">${label}</span>
              `)}
            </div>
          `}
          ${emptySeat && html`
            <span
              className="pb-stage-seat-note"
              data-testid=${`pb-stage-seat-${card.address}`}
              title=${reseating.available && others.length > 0
                ? '읽어 온 Keeper·그룹 가운데 이 이름이 없습니다. 「바꾸기」로 실제 Keeper·그룹을 배치하세요'
                : '읽어 온 Keeper·그룹 가운데 이 이름이 없습니다'}
            >
              빈 자리
            </span>
          `}
        </div>
        ${card.outSockets.length > 0 && html`
          <ul className="pb-stage-sockets pb-stage-sockets--out" aria-label="내보냄 잭">
            ${card.outSockets.map((socket) => renderSocket(card, socket, 'out'))}
          </ul>
        `}
        ${roster !== undefined && group !== null && html`
          <${StageCardMembers} roster=${roster} group=${group} title=${name.title} />
        `}
        ${roster !== undefined && openHere !== null && html`<${StageCardKeeper} roster=${roster} open=${openHere} />`}
        ${asked === null && (canConnect || (held === null && isWebhookCard && webhookDecl !== null && (props.onOpenWebhookDrawer !== undefined || props.onPokeWebhook !== undefined))) && html`
          <div className="pb-stage-card-actions">
            ${held === null && html`
              ${canConnect && html`
                <button
                  type="button"
                  className="pb-stage-link"
                  data-testid=${`pb-stage-link-${card.address}`}
                  title="이어질 카드를 누르거나 그 카드에 끌어다 놓으세요. 같은 카드에도 이을 수 있습니다"
                  onPointerDown=${press({ kind: 'cable', fromAddress: card.address })}
                  onClick=${() => pickUp({ kind: 'cable', fromAddress: card.address })}
                >
                  잇기
                </button>
              `}
              ${canConnect && html`
                <button
                  type="button"
                  className="pb-stage-link"
                  data-testid=${`pb-stage-move-${card.address}`}
                  title="이 카드를 다른 단으로 옮깁니다. 누른 채 끌어다 놓아도 됩니다"
                  onPointerDown=${press({ kind: 'module', address: card.address })}
                  onClick=${() => pickUp({ kind: 'module', address: card.address })}
                >
                  옮기기
                </button>
              `}
              ${canConnect && reseating.available && others.length > 0 && html`
                <button
                  type="button"
                  className="pb-stage-link"
                  data-testid=${`pb-stage-reseat-btn-${card.address}`}
                  ref=${(el: HTMLButtonElement | null) => {
                    if (el === null) reseatButtons.current.delete(card.address)
                    else reseatButtons.current.set(card.address, el)
                  }}
                  aria-expanded=${reseatHere !== null}
                  title="이 카드의 모듈을 다른 Keeper·그룹으로 바꿉니다. 케이블과 조건이 함께 따라갑니다"
                  onClick=${() => (reseatHere !== null ? reseating.cancel() : reseating.begin(card.address))}
                >
                  바꾸기
                </button>
              `}
              ${isWebhookCard && webhookDecl !== null && props.onOpenWebhookDrawer !== undefined && html`
                <button
                  type="button"
                  className="pb-stage-link"
                  data-testid=${`pb-stage-webhook-manage-${webhookDecl.installationId}`}
                  onClick=${() => props.onOpenWebhookDrawer?.(webhookDecl.installationId)}
                >
                  Webhook 설정
                </button>
              `}
              ${isWebhookCard && webhookDecl !== null && props.onPokeWebhook !== undefined && webhookDecl.enabled && webhookDecl.operatorAuthority && webhookDecl.bindings
                .filter((b) => b.direction === 'inbound' && b.credentialStatus === 'ready' && b.canProvision)
                .slice(0, 2)
                .map((readyBinding, _idx, arr) => {
                  const pokeKey = `${webhookDecl.installationId}:${readyBinding.id}`
                  const isPoking = props.pokingWebhookKey === pokeKey
                  const isArmed = props.armedPokeWebhookKey === pokeKey
                  return html`
                    <button
                      key=${readyBinding.id}
                      type="button"
                      className="pb-stage-link"
                      data-testid=${`pb-stage-poke-${webhookDecl.installationId}-${readyBinding.id}`}
                      disabled=${drawn?.behind || props.pokingWebhookKey != null}
                      title=${`${readyBinding.id} (out.${readyBinding.port}) 테스트 · 활성 패치에서 실제 작업이 시작될 수 있습니다`}
                      onMouseDown=${(e: ReactMouseEvent<HTMLButtonElement>) => {
                        // Safari clears focus when a button is pressed, which would
                        // disarm it before the click that should send. The press
                        // leaves focus alone, and the click focuses the button.
                        e.preventDefault()
                      }}
                      onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
                        e.currentTarget.focus({ preventScroll: true })
                        void props.onPokeWebhook?.(webhookDecl, readyBinding, e.detail, e.currentTarget)
                      }}
                      onKeyDown=${preventRepeatedEnter}
                      onBlur=${() => props.onPokeWebhookBlur?.(pokeKey)}
                    >
                      <${Zap} size=${11} aria-hidden="true" /> ${isPoking ? '전송 중…' : isArmed ? POKE_ARMED_LABEL : arr.length === 1 ? '테스트 신호 보내기' : `${readyBinding.id} 테스트`}
                    </button>
                  `
                })}
            `}
            ${canConnect && held !== null && held.checks === null && carriedFrom && html`
              <span className="pb-stage-held-note">놓을 수 있는 자리를 읽는 중…</span>
            `}
            ${canConnect && held !== null && takes !== null && html`
              <button
                type="button"
                className="pb-stage-link"
                data-testid=${`pb-stage-drop-${card.address}`}
                disabled=${!takes.takes || held.droppingAt !== null}
                aria-busy=${held.droppingAt === cardPlace.key}
                title=${takes.takes ? `여기에 잇습니다: ${carriedText(held.carried)}` : takes.detail}
                onClick=${() => docking.drop(held.carried, cardPlace, [])}
              >
                ${held.droppingAt === cardPlace.key ? '잇는 중…' : '여기에 잇기'}
              </button>
              ${!takes.takes && html`<span className="pb-stage-held-note" data-testid=${`pb-stage-refusal-${card.address}`}>${takes.detail}</span>`}
            `}
          </div>
        `}
        ${asked === null && held === null && reseatHere !== null && html`
          <${StageCardReseat}
            seat=${card.address}
            seatTitle=${name.title}
            occupants=${others}
            busy=${reseatHere.busy}
            refusal=${reseatHere.refusal}
            onSubmit=${reseating.submit}
            onCancel=${closeReseat}
          />
        `}
      </article>
    `
  }

  /** A place a carried module can be dropped, as a button. Nothing is drawn
   *  until the server has said whether the place takes it. */
  const renderModulePlace = (place: DropPlace, className: string, testId: string, label: string) => {
    if (!canConnect || held === null || !carriesModule || asked !== null) return null
    const takes = held.checks?.get(place.key) ?? null
    if (takes === null) return null
    return html`
      <button
        type="button"
        className=${className}
        data-testid=${testId}
        data-pb-stage-place=${place.key}
        data-snap=${snapKey === place.key ? 'true' : 'false'}
        data-takes=${takes.takes ? 'true' : 'false'}
        disabled=${!takes.takes || held.droppingAt !== null}
        aria-busy=${held.droppingAt === place.key}
        title=${takes.takes ? `${carriedText(held.carried)}: ${placeText(place)}` : takes.detail}
        aria-label=${takes.takes ? placeText(place) : `${placeText(place)}: ${takes.detail}`}
        onClick=${() => docking.drop(held.carried, place, [])}
      >
        ${label}
      </button>
    `
  }
  const gapPlace = (insertIndex: number) => dropPlace({ kind: 'bay_gap', insertIndex })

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
    return [{ wire, d, from, to }]
  })

  const hasWireFocus = wires.some(({ wire }) =>
    wire.cableId === props.selectedCableId || wire.cableId === props.hoveredCableId)
  return html`
    <div
      className="pb-stage"
      data-testid="pb-stage"
      data-behind=${drawn?.behind === true ? 'true' : 'false'}
      data-carrying=${held !== null || asked !== null ? 'true' : 'false'}
      data-dragging=${dragging !== null ? 'true' : 'false'}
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
      ${docking.notice !== null && html`
        <p className="pb-stage-note" role="alert" data-testid="pb-stage-drop-notice">${docking.notice}</p>
      `}
      ${drawn !== null && drawnLoop !== null && html`
        <${LoopNotice} patch=${drawn.patch} steps=${drawnLoop} groupNameById=${props.groupNameById} />
      `}
      ${(canConnect || props.onOpenTriggerWizard !== undefined) && held === null && asked === null && html`
        <div className="pb-stage-tools">
          ${canConnect && html`
            <button
              type="button"
              className="pb-btn pb-btn--sm"
              data-testid="pb-stage-add"
              aria-expanded=${drawerOpen}
              onClick=${() => setDrawerOpen((open) => !open)}
            >
              + 모듈 꽂기
            </button>
          `}
          ${props.onOpenTriggerWizard !== undefined && html`
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--primary"
              data-testid="pb-stage-trigger-wizard"
              onClick=${() => {
                setDrawerOpen(false)
                props.onOpenTriggerWizard?.()
              }}
            >
              <${Sparkles} size=${13} aria-hidden="true" /> + 트리거 마법사
            </button>
          `}
          ${canConnect && drawerOpen && html`
            <div className="pb-stage-drawer" data-testid="pb-stage-templates" role="group" aria-label="꽂을 모듈 고르기">
              ${MODULE_TEMPLATES.filter((entry) => entry.template !== 'FUSION' || props.fusionAvailable).map((entry) => html`
                <button
                  key=${entry.template}
                  type="button"
                  className="pb-stage-drawer-item"
                  data-testid=${`pb-stage-template-${entry.template}`}
                  onPointerDown=${press({ kind: 'template', template: entry.template })}
                  onClick=${() => pickUp({ kind: 'template', template: entry.template })}
                >
                  <span className="pb-stage-drawer-label">${TEMPLATE_LABEL[entry.template]}</span>
                  <span className="pb-stage-drawer-note">${entry.note}</span>
                </button>
              `)}
              ${walksOffStage.map((walk) => html`
                <button
                  key=${`walk:${walk.id}`}
                  type="button"
                  className="pb-stage-drawer-item"
                  data-testid=${`pb-stage-walk-${walk.id}`}
                  onPointerDown=${press({ kind: 'walk', walkId: walk.id })}
                  onClick=${() => pickUp({ kind: 'walk', walkId: walk.id })}
                >
                  <span className="pb-stage-drawer-label">walk ${walk.id}</span>
                  <span className="pb-stage-drawer-note">이 패치의 walk입니다. 맡은 Keeper: ${walk.keeper}</span>
                </button>
              `)}
            </div>
          `}
        </div>
      `}
      ${held !== null && asked === null && html`
        <div className="pb-stage-held" data-testid="pb-stage-held" role="status">
          <span>
            ${held.checks === null
              ? `${carriedText(held.carried)}: 놓을 수 있는 자리를 읽는 중…`
              : held.carried.kind === 'cable'
                ? `이을 카드를 고르세요: ${carriedText(held.carried)}`
                : `놓을 자리를 고르세요: ${carriedText(held.carried)}. 단 사이의 ＋ 는 새 단, 단 아래의 ＋ 는 그 단에 추가입니다.`}
          </span>
          <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" data-testid="pb-stage-held-cancel" onClick=${docking.putDown}>
            내려놓기
          </button>
        </div>
      `}
      ${asked !== null && html`
        <${PatchbayDockQuestions}
          sourceKeeper=${source?.kind === 'keeper' ? source.name : null}
          title=${`${carriedText(asked.carried)} → ${placeText(asked.place)}`}
          questions=${asked.questions}
          rejected=${asked.rejected}
          busy=${asked.busy}
          onSubmit=${(answers: readonly DockAnswer[]) => docking.drop(asked.carried, asked.place, answers)}
          onCancel=${docking.putDown}
        />
      `}
      ${model !== null && html`
        <div className="pb-stage-scroll" ref=${setScroller}>
          <div className="pb-stage-content" ref=${setContent}>
            ${model.columns.length === 0
              && renderModulePlace(gapPlace(0), 'pb-stage-first', 'pb-stage-gap-0', '＋ 여기에 첫 단')}
            ${model.columns.map((column, position) => html`
              <section
                key=${column.bayId}
                className="pb-stage-bay"
                data-testid=${`pb-stage-bay-${column.index}`}
                data-pinned=${column.pinned ? 'true' : 'false'}
                aria-label=${column.title}
              >
                ${renderModulePlace(gapPlace(column.index), 'pb-stage-gap', `pb-stage-gap-${column.index}`, '＋')}
                ${position === model.columns.length - 1
                  && renderModulePlace(
                    gapPlace(model.columns.length),
                    'pb-stage-gap pb-stage-gap--after',
                    `pb-stage-gap-${model.columns.length}`,
                    '＋',
                  )}
                <header className="pb-stage-bay-head">
                  <span className="pb-stage-bay-title">${column.title}</span>
                  ${column.pinned && html`<span className="pb-stage-bay-pin">고정</span>`}
                </header>
                <div className="pb-stage-bay-cards">
                  ${column.cards.map(renderCard)}
                  ${renderModulePlace(
                    dropPlace({ kind: 'bay_slot', bayIndex: column.index, slotIndex: column.cards.length }),
                    'pb-stage-slot',
                    `pb-stage-slot-${column.index}`,
                    '＋ 이 단에',
                  )}
                </div>
              </section>
            `)}
            <svg className="pb-stage-wires" width=${geometry.width} height=${geometry.height} data-testid="pb-stage-wires">
              <defs>
                <marker id=${`${svgPrefix}-arrow-default`} viewBox="0 0 10 10" refX="7.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">
                  <path className="pb-stage-arrow pb-stage-arrow--default" d="M 1 1.5 L 8.5 5 L 1 8.5 L 3 5 Z" />
                </marker>
                <marker id=${`${svgPrefix}-arrow-addon`} viewBox="0 0 10 10" refX="7.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">
                  <path className="pb-stage-arrow pb-stage-arrow--addon" d="M 1 1.5 L 8.5 5 L 1 8.5 L 3 5 Z" />
                </marker>
                <marker id=${`${svgPrefix}-arrow-feedback`} viewBox="0 0 10 10" refX="7.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">
                  <path className="pb-stage-arrow pb-stage-arrow--feedback" d="M 1 1.5 L 8.5 5 L 1 8.5 L 3 5 Z" />
                </marker>
                <marker id=${`${svgPrefix}-arrow-selected`} viewBox="0 0 10 10" refX="7.5" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
                  <path className="pb-stage-arrow pb-stage-arrow--selected" d="M 1 1.5 L 8.5 5 L 1 8.5 L 3 5 Z" />
                </marker>
              </defs>
              ${wires.map(({ wire, d, from, to }) => {
                const selected = props.selectedCableId === wire.cableId
                const hovered = props.hoveredCableId === wire.cableId
                const pulses = activity?.byCable.get(wire.cableId)
                const previewStop = previewStops?.get(wire.cableId)
                const isPulsing = pulses !== undefined
                const dimmed = hasWireFocus && !selected && !hovered && !isPulsing && previewStop === undefined
                const isAddonWire = wire.fromKind === 'ADDON' || wire.toKind === 'ADDON'
                const tone = selected || hovered
                  ? 'selected'
                  : wire.geometry === 'FEEDBACK'
                    ? 'feedback'
                    : isAddonWire
                      ? 'addon'
                      : 'default'
                const label = `${shortJackLabel(wire.fromJack, props.groupNameById, utilById)} → ${shortJackLabel(wire.toJack, props.groupNameById, utilById)}`
                const work = workByCable?.get(wire.cableId)
                const said = [label, previewStop === undefined ? undefined : previewStopLabel[previewStop], work]
                  .filter(part => part !== undefined).join(' · ')
                return html`
                  <g
                    key=${wire.cableId}
                    className="pb-stage-wire"
                    data-testid=${`pb-stage-wire-${wire.cableId}`}
                    data-pb-wire=${drawn?.behind ? undefined : wire.cableId}
                    data-geometry=${wire.geometry}
                    data-tone=${tone}
                    data-activity=${pulses?.[0]?.kind}
                    data-selected=${selected ? 'true' : 'false'}
                    data-hovered=${hovered ? 'true' : 'false'}
                    data-pulsing=${isPulsing ? 'true' : 'false'}
                    data-preview-stop=${previewStop}
                    data-at-work=${work === undefined ? 'false' : 'true'}
                    data-dimmed=${dimmed ? 'true' : 'false'}
                    role="button"
                    tabIndex=${0}
                    aria-pressed=${selected}
                    aria-label=${`연결 ${said}`}
                    onMouseEnter=${() => props.onHoverCable?.(wire.cableId)}
                    onMouseLeave=${() => props.onHoverCable?.(null)}
                    onClick=${() => props.onSelectCable(wire.cableId)}
                    onKeyDown=${(e: ReactKeyboardEvent<SVGGElement>) => {
                      if (!isUnmodifiedKeyDown(e) || (e.key !== 'Enter' && e.key !== ' ')) return
                      e.preventDefault()
                      if (!e.repeat) props.onSelectCable(wire.cableId)
                    }}
                  >
                    <title>${said}</title>
                    <path className="pb-stage-wire-hit" d=${d} />
                    ${work !== undefined && html`<path className="pb-wire-work" d=${d} />`}
                    <path className="pb-stage-wire-shadow" d=${d} />
                    <path className="pb-stage-wire-glow" d=${d} />
                    <path className="pb-stage-wire-line" d=${d} markerEnd=${`url(#${svgPrefix}-arrow-${tone})`} />
                    <path className="pb-stage-wire-sheen" d=${d} />
                    ${pulses?.map((pulse) => html`
                      <${PatchbayWirePacket}
                        key=${pulse.key}
                        testId=${`pb-stage-${pulse.kind}-${wire.cableId}`}
                        pulse=${pulse}
                        path=${d}
                      />
                    `)}
                    ${previewStop !== undefined && html`<${PatchbayPreviewStop} path=${d} stop=${previewStop} />`}
                    <circle className="pb-stage-plug-ring" cx=${from.x} cy=${from.y} r="5.2" />
                    <circle className="pb-stage-plug-dot" cx=${from.x} cy=${from.y} r="3" />
                    <circle className="pb-stage-plug-ring" cx=${to.x} cy=${to.y} r="5.2" />
                    <circle className="pb-stage-plug-dot" cx=${to.x} cy=${to.y} r="3" />
                    ${work !== undefined && html`<circle className="pb-wire-work-end" cx=${to.x} cy=${to.y} r="8.5" />`}
                  </g>
                `
              })}
              ${dragging !== null && ghostFrom !== null && html`
                <path
                  className="pb-stage-wire-ghost"
                  data-testid="pb-stage-ghost"
                  d=${`M ${ghostFrom.x} ${ghostFrom.y} L ${dragging.at.x} ${dragging.at.y}`}
                />
              `}
            </svg>
            ${dragging !== null && html`
              <span
                className="pb-stage-carry"
                data-testid="pb-stage-carry"
                data-snap=${snapKey !== null ? 'true' : 'false'}
                style=${{ left: `${dragging.at.x}px`, top: `${dragging.at.y}px` }}
              >
                ${carriedText(dragging.carried)}
              </span>
            `}
          </div>
        </div>
      `}
    </div>
  `
}
