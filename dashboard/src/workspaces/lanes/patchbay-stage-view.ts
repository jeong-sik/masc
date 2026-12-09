/**
 * The rack as signal stages: the cards of one patch stand in stages from left
 * to right, and its cables run between them along the routes the server gave.
 *
 * A patch the reader has not edited carries the layout the server sent with
 * it. An edited one is sent to `Query.patchbayDraft` as it stands and drawn
 * from the answer, so this file holds no copy of the layout rules.
 */

import { useEffect, useMemo, useState, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { html } from '../../lib/html'
import {
  shortJackLabel,
  shortPortLabel,
  type PatchbayGroup,
  type PatchbayGroupMember,
  type PatchbayPatch,
} from './patchbay-model'
import {
  KeeperNowCard,
  keeperCardFacts,
  type InboundCables,
  type KeeperNowIndex,
} from './patchbay-keeper-card'
import type { DockAnswer, DockTemplate } from './patchbay-dock'
import { PatchbayDockQuestions } from './patchbay-dock-questions'
import {
  cablePlaces,
  dropPlace,
  modulePlaces,
  useStageDocking,
  type Carried,
  type DropPlace,
} from './patchbay-stage-docking'
import { useStageDrag } from './patchbay-stage-drag'
import { STAGE_FLOOR_ROOM_PX, STAGE_ROW_GAP_PX, useStageGeometry } from './patchbay-stage-geometry'
import type { PatchbayTransport } from './patchbay-relay'
import { useStageReading } from './patchbay-stage-reading'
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

/** Who the Keepers on the stages are, as the rack lists them. The maps are
 *  keyed by module address, the way the rack keys its own cards, so this view
 *  builds no address. The open card is the rack's: the shelf and the stages
 *  show the same Keeper's card. */
export interface StageRoster {
  /** The group behind each group card. */
  readonly groups: ReadonlyMap<string, PatchbayGroup>
  /** The group and member behind each Keeper card. A Keeper in no group is
   *  not here: the rack knows no turn status for it. */
  readonly keepers: ReadonlyMap<string, { readonly group: PatchbayGroup; readonly member: PatchbayGroupMember }>
  /** `<group id>:<name>` of members that are examples, not Keepers. */
  readonly templateKeeperKeys: ReadonlySet<string> | null
  readonly keeperNow: KeeperNowIndex | null | undefined
  /** `<group id>:<name>` of the member whose card is open. */
  readonly openKeeperKey: string | null
  readonly onToggleKeeper: (key: string) => void
  /** The cables of the patch on the rack that end at a group, by the group's address. */
  readonly inboundFor: (groupAddress: string) => InboundCables
  readonly groupAddressOf: (group: PatchbayGroup) => string
  /** The rack's key of a member's status card: what `openKeeperKey` and
   *  `templateKeeperKeys` hold. */
  readonly memberKeyOf: (group: PatchbayGroup, member: PatchbayGroupMember) => string
  readonly onOpenLane?: (laneId: string) => void
}

export interface PatchbayStageViewProps {
  /** The patch on the rack, as the reader has edited it. */
  readonly patch: PatchbayPatch | null
  /** True when `patch` is no longer the document the server laid out. */
  readonly edited: boolean
  readonly viewDraft: PatchbayTransport['viewDraft']
  readonly groupNameById: ReadonlyMap<string, string>
  readonly selectedCableId: string | null
  readonly onSelectCable: (cableId: string) => void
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
}

/** The modules a reader can put on the rack, in the order the drawer lists
 *  them, with what each one is for. A goal module is left out until something
 *  rings its jacks: a reader could not tell that it does nothing. */
const MODULE_TEMPLATES: readonly { readonly template: DockTemplate; readonly note: string }[] = [
  { template: 'KEEPER', note: 'Keeper 한 명. 받은함으로 깨우고, 턴이 끝나면 알려요.' },
  { template: 'GROUP', note: '여러 Keeper 의 묶음. 쉬는 한 명이나 전체에게 보내요.' },
  { template: 'TOOL', note: '도구 호출이 성공하거나 실패했을 때 알려요.' },
  { template: 'ADDON', note: '설치한 Add-on 의 산출물을 받고, 실행을 맡겨요.' },
  { template: 'UTILITY_JOIN', note: '여러 신호가 다 모이면 통과시켜요.' },
  { template: 'UTILITY_GATE', note: '조건이 맞을 때만 통과시켜요.' },
  { template: 'UTILITY_SWITCH', note: '조건에 따라 갈라 보내요.' },
]

/** What each kind of new module is called, the drawer's and the others'. */
const TEMPLATE_LABEL: Readonly<Record<DockTemplate, string>> = {
  KEEPER: 'Keeper',
  GROUP: '그룹',
  GOAL: '목표',
  TOOL: '도구',
  ADDON: 'Add-on',
  UTILITY_JOIN: '합류',
  UTILITY_GATE: '조건',
  UTILITY_SWITCH: '분기',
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
            text:
              props.dock !== undefined && props.dockTargets !== undefined && (props.connectBlockedReason ?? null) === null
                ? '아직 꽂힌 모듈이 없습니다. 「+ 모듈 꽂기」로 첫 모듈을 꽂으세요.'
                : '아직 꽂힌 모듈이 없습니다. 선반 보기에서 포트를 이으면 여기에 단이 생깁니다.',
            alert: false,
            testId: 'pb-stage-empty',
          }
        }
        return reading.behind ? { text: '바뀐 초안의 단 배치를 읽는 중…', alert: false, testId: 'pb-stage-reading' } : null
    }
  })()

  const utilities = drawn?.patch.utilities ?? []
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
        return `${cardTitle(carried.fromAddress)} 에서 꺼낸 케이블`
      case 'module':
        return `${cardTitle(carried.address)} 카드`
      case 'template':
        return `새 ${TEMPLATE_LABEL[carried.template]} 모듈`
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
  // Something is carried over the patch as the reader has it now. While an
  // older drawing is still shown, its cards may not be the patch's cards.
  const canConnect =
    docking.available
    && drawn !== null
    && !drawn.behind
    && (props.connectBlockedReason ?? null) === null
  const [drawerOpen, setDrawerOpen] = useState(false)
  const carriesModule = held !== null && held.carried.kind !== 'cable'
  // The card a drop put on the rack or moved is brought into view once it is drawn.
  useEffect(() => {
    if (arrived === null || content === null) return
    const card = [...content.querySelectorAll<HTMLElement>('[data-pb-stage-card]')].find(
      (el) => el.dataset.pbStageCard === arrived,
    )
    card?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }, [arrived, content, signature])
  const pickUp = (carried: Carried) => {
    if (!canConnect || model === null) return
    setDrawerOpen(false)
    setArrived(null)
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

  // The Keeper whose status card is open has a card of its own on the stages.
  const openOnOwnCard =
    props.roster !== undefined
    && (model?.columns ?? []).some((column) =>
      column.cards.some((card) => {
        const seated = props.roster?.keepers.get(card.address)
        return seated !== undefined && props.roster?.memberKeyOf(seated.group, seated.member) === props.roster?.openKeeperKey
      }),
    )
  /** The member whose status card is open under this card: the Keeper itself
   *  on its own card, or one of a group's who has no card of its own. The
   *  status card is shown in one place. */
  const openMemberOn = (
    roster: StageRoster,
    group: PatchbayGroup | null,
    seated: { readonly group: PatchbayGroup; readonly member: PatchbayGroupMember } | null,
  ) => {
    if (seated !== null) {
      return roster.memberKeyOf(seated.group, seated.member) === roster.openKeeperKey ? seated : null
    }
    if (group === null || openOnOwnCard) return null
    const member = group.members.find((m) => roster.memberKeyOf(group, m) === roster.openKeeperKey)
    return member === undefined ? null : { group, member }
  }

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
    const openHere = roster === undefined ? null : openMemberOn(roster, group, seated)
    return html`
      <article
        key=${card.address}
        className="pb-stage-card"
        data-kind=${card.kind}
        data-testid=${`pb-stage-card-${card.address}`}
        data-pb-stage-card=${card.address}
        data-pb-stage-place=${cardPlace.key}
        data-snap=${snapKey === cardPlace.key ? 'true' : 'false'}
        data-held=${carriedFrom ? 'true' : 'false'}
        data-takes=${dropsHere ? 'true' : takes === null ? undefined : takes.takes ? 'true' : 'false'}
        data-arrived=${arrived === card.address ? 'true' : 'false'}
        aria-label=${`${kind} ${name.title}`}
      >
        ${card.inSockets.length > 0 && html`
          <ul className="pb-stage-sockets pb-stage-sockets--in" aria-label="받는 포트">
            ${card.inSockets.map((socket) => renderSocket(socket, 'in'))}
          </ul>
        `}
        <div className="pb-stage-face">
          <span className="pb-kicker">${kind}</span>
          <h3 className="pb-stage-title">
            ${roster !== undefined && seated !== null
              ? html`
                  <button
                    type="button"
                    className="pb-stage-title-btn"
                    data-testid=${`pb-stage-keeper-${card.address}`}
                    data-status=${seated.member.status.toLowerCase()}
                    aria-expanded=${openHere !== null}
                    title=${`${seated.member.name} · ${seated.member.status === 'BUSY' ? '작업 중' : '대기 중'} · 눌러서 자세히 봐요`}
                    onClick=${() => roster.onToggleKeeper(roster.memberKeyOf(seated.group, seated.member))}
                  >
                    <span className="pb-dot" data-state=${seated.member.status === 'BUSY' ? 'busy' : 'idle'} aria-hidden="true"></span>
                    ${name.title}
                  </button>
                `
              : name.title}
          </h3>
          ${name.sub !== null && html`<p className="pb-stage-sub mono">${name.sub}</p>`}
        </div>
        ${card.outSockets.length > 0 && html`
          <ul className="pb-stage-sockets pb-stage-sockets--out" aria-label="내보내는 포트">
            ${card.outSockets.map((socket) => renderSocket(socket, 'out'))}
          </ul>
        `}
        ${roster !== undefined && group !== null && html`
          <div className="pb-stage-members" aria-label=${`${name.title} 구성원`}>
            ${group.members.length === 0
              ? html`<span className="pb-empty-note">배정된 담당자 없음</span>`
              : group.members.map((member) => {
                  const key = roster.memberKeyOf(group, member)
                  const isTemplate = roster.templateKeeperKeys?.has(key) ?? false
                  return html`
                    <button
                      type="button"
                      key=${member.name}
                      className="pb-member"
                      data-status=${member.status.toLowerCase()}
                      data-template=${isTemplate ? 'true' : 'false'}
                      data-testid=${`pb-stage-member-${key}`}
                      aria-expanded=${roster.openKeeperKey === key}
                      title=${isTemplate
                        ? `${member.name} · 예시 구성원`
                        : `${member.name} · ${member.status === 'BUSY' ? '작업 중' : '대기 중'} · 눌러서 자세히 봐요`}
                      onClick=${() => roster.onToggleKeeper(key)}
                    >
                      <span className="pb-dot" data-state=${member.status === 'BUSY' ? 'busy' : 'idle'} aria-hidden="true"></span>
                      <span className="pb-member-name">${member.name}</span>
                      ${isTemplate && html`<span className="pb-tpl-note">예시</span>`}
                    </button>
                  `
                })}
          </div>
        `}
        ${roster !== undefined && openHere !== null && html`
          <div className="pb-stage-keeper">
            <${KeeperNowCard}
              name=${openHere.member.name}
              facts=${keeperCardFacts(
                openHere.member.name,
                roster.templateKeeperKeys?.has(roster.memberKeyOf(openHere.group, openHere.member)) ?? false,
                roster.keeperNow,
              )}
              turn=${openHere.member.status}
              inbound=${roster.inboundFor(roster.groupAddressOf(openHere.group))}
              onOpenLane=${roster.onOpenLane}
              onClose=${() => roster.onToggleKeeper(roster.memberKeyOf(openHere.group, openHere.member))}
            />
          </div>
        `}
        ${canConnect && asked === null && html`
          <div className="pb-stage-card-actions">
            ${held === null && html`
              <button
                type="button"
                className="pb-stage-link"
                data-testid=${`pb-stage-link-${card.address}`}
                title="이 카드에서 케이블을 꺼내 다른 카드에 잇습니다. 누른 채 끌어다 놓아도 됩니다"
                onPointerDown=${press({ kind: 'cable', fromAddress: card.address })}
                onClick=${() => pickUp({ kind: 'cable', fromAddress: card.address })}
              >
                잇기
              </button>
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
            ${held !== null && held.checks === null && carriedFrom && html`
              <span className="pb-stage-held-note">놓을 수 있는 자리를 읽는 중…</span>
            `}
            ${held !== null && takes !== null && html`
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
    return [{ wire, d }]
  })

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
      ${canConnect && held === null && asked === null && html`
        <div className="pb-stage-tools">
          <button
            type="button"
            className="pb-btn pb-btn--sm"
            data-testid="pb-stage-add"
            aria-expanded=${drawerOpen}
            onClick=${() => setDrawerOpen((open) => !open)}
          >
            + 모듈 꽂기
          </button>
          ${drawerOpen && html`
            <div className="pb-stage-drawer" data-testid="pb-stage-templates" role="group" aria-label="꽂을 모듈 고르기">
              ${MODULE_TEMPLATES.map((entry) => html`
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
                : `놓을 자리를 고르세요: ${carriedText(held.carried)}. 단 사이의 ＋ 는 새 단, 단 아래의 ＋ 는 그 단에 추가예요.`}
          </span>
          <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" data-testid="pb-stage-held-cancel" onClick=${docking.putDown}>
            내려놓기
          </button>
        </div>
      `}
      ${asked !== null && html`
        <${PatchbayDockQuestions}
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
