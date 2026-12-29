/** The two shelves of the rack: signal sources and logic on the top one, the receivers on the bottom one. */

import type { Ref } from 'react'
import { html } from '../../lib/html'
import { AddonStrip, type AddonCard, type AddonWebhookControls } from './patchbay-addon-strip'
import type { JackShelf } from './patchbay-cables-svg'
import { FaultZone } from './patchbay-fault-zone'
import type { RackJacks, StripLook } from './patchbay-jack-bay'
import type { KeeperCards } from './patchbay-keeper-cards'
import { UtilityStrip, utilityBayPorts, WalkStrip, walkBayPorts } from './patchbay-logic-strips'
import {
  nextUniqueSlug,
  parseOutJack,
  type GateEvalContext,
  type PatchbayAddonPort,
  type PatchbayCable,
  type PatchbayGateState,
  type PatchbayGroup,
  type PatchbayOutJack,
  type PatchbaySnapshot,
  type PatchbayUtility,
  type PatchbayWalk,
  type PatchbayWalkVocabulary,
} from '../../patchbay/patchbay-model'
import type { SummaryTriggerProps } from './patchbay-module-summary'
import {
  CHECK_OUT_PORTS,
  CONNECTOR_OUT_PORTS,
  OPERATOR_OUT_PORTS,
  fusionKey,
  groupKey,
  keeperKey,
  scheduleKey,
  toolKey,
  utilityKey,
  walkKey,
  type GateBuilderContext,
} from './patchbay-rack-helpers'
import {
  GroupStrip,
  keeperBayPorts,
  KeepersStrip,
  type ChannelWiring,
  type GroupCard,
  type GroupSeats,
} from './patchbay-receiver-strips'
import type { MemberQualification } from './patchbay-group-qualification'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { ShelfMoreCue } from './patchbay-shelf-cue'
import type { ShelfModules } from './patchbay-shelf-modules'
import type { ShelfView } from './patchbay-shelf-view'
import {
  DomainStrip, domainBayPorts, FusionStrip, fusionBayPorts, ScheduleStrip, scheduleBayPorts, ToolsStrip, toolBayPorts,
} from './patchbay-source-strips'
import { WalkCreateForm, type WalkChange } from './patchbay-walk-form'
import type { WalkLaw } from '../../patchbay/patchbay-walk-law'

/** What the Add-on cards of either shelf need. */
export interface AddonShelf {
  readonly cardOf: (addon: PatchbayAddonPort, expanded?: boolean) => AddonCard
  /** The running installation behind a card, or null. */
  readonly installedOf: (addon: PatchbayAddonPort) => PatchbayAddonPort | null
  readonly isAdmin: boolean
  /** Null for a reader who may not change webhooks. */
  readonly webhookControls: AddonWebhookControls | null
}

/** What every card on the shelves is drawn with. */
interface ShelfProps {
  readonly modules: ShelfModules
  readonly jacks: RackJacks
  readonly view: ShelfView
  readonly viewing: boolean
  readonly cables: readonly PatchbayCable[]
  /** A focus on a goal, a flow or a cable leaves a card with these modules out. */
  readonly isDimmed: (moduleKeys: readonly string[]) => boolean
  /** The modules a signal has just reached. */
  readonly reached: ReadonlySet<string>
  readonly summaryTriggerFor: (moduleKey: string, shelf: JackShelf) => SummaryTriggerProps
  readonly addons: AddonShelf
}

/** `cardKey` names the card among the open ones; `moduleKeys` are the modules it stands for. */
function lookOf(props: ShelfProps, cardKey: string, moduleKeys: readonly string[] = [cardKey]): StripLook {
  return {
    dimmed: props.isDimmed(moduleKeys),
    unused: props.modules.isUnused(moduleKeys),
    expanded: props.view.expanded.has(cardKey),
    onToggle: () => props.view.toggleCard(cardKey),
  }
}

function addonStrip(props: ShelfProps, addon: PatchbayAddonPort, shelf: JackShelf) {
  const { addons } = props
  const card = addons.cardOf(addon)
  return html`
    <${AddonStrip}
      key=${card.key}
      addon=${addon}
      card=${card}
      shelf=${shelf}
      look=${lookOf(props, card.key)}
      jacks=${props.jacks}
      pulsed=${props.reached.has(card.key)}
      installed=${addons.installedOf(addon)}
      isAdmin=${addons.isAdmin}
      webhookControls=${addons.webhookControls}
      summaryTrigger=${props.summaryTriggerFor(card.key, shelf)}
    />
  `
}

/** The walks of the patch, and the form that starts one. */
export interface WalkShelf {
  readonly all: readonly PatchbayWalk[]
  /** What a walk may hold, for a reader who may write one. */
  readonly vocabulary: PatchbayWalkVocabulary | null
  /** The patch whose new-walk form is open. */
  readonly formFor: string | null
  /** The shelf offers a place to start a walk. */
  readonly offersNew: boolean
  /** The laws the last save of this very draft was refused for, about one walk. */
  readonly refusedFor: (walkId: string) => readonly WalkLaw[]
  readonly onOpenForm: () => void
  readonly onCloseForm: () => void
  readonly onCreate: (walk: PatchbayWalk) => void
  readonly onChange: (walkId: string, change: WalkChange) => void
  readonly onRemove: (walkId: string) => void
}

/** 통과 조건 and 판정 분기 modules, and what a gate is judged by. */
export interface ControlShelf {
  /** The zone stays when the patch has no control, to say where one goes. */
  readonly showsEmpty: boolean
  readonly gateContext: GateEvalContext
  readonly groupNameById: ReadonlyMap<string, string>
  readonly utilById: ReadonlyMap<string, PatchbayUtility>
  /** What the gate builder offers; null while the patch's shape cannot change. */
  readonly gateChoices: GateBuilderContext | null
  /** The controls the last preview's signal stopped at. */
  readonly stopped: ReadonlyMap<string, PatchbayGateState>
  readonly onGate: (utilityId: string, next: string | null) => void
  readonly onRemove: (utilityId: string) => void
}

export interface TopShelfProps extends ShelfProps {
  readonly goalTitleById: ReadonlyMap<string, string>
  readonly walks: WalkShelf
  readonly controls: ControlShelf
  /** Whose file problems the shelf lists; null on a practice rack. */
  readonly faultsOf: PatchbaySnapshot | null
}

const DOMAIN_CARD = 'domain'
const KEEPERS_CARD = 'keepers'
const TOOLS_CARD = 'tools'

function SourceZone(props: TopShelfProps) {
  const { modules, jacks, view, viewing, cables } = props
  const domainKeys = [...modules.sources, ...modules.goalSources].map((source) => source.address)
  const { tools } = modules
  const toolKeys = modules.allTools.map(toolKey)
  if (domainKeys.length + modules.schedules.length + modules.fusions.length + modules.topAddons.length === 0 && tools === null) {
    return null
  }
  return html`
    <div className="pb-zone pb-zone--top pb-zone--sources" data-testid="pb-zone-sources">
      <div className="pb-zone-head">
        <span>신호원 · Add-on</span>
      </div>
      <div className="pb-zone-cards">
        ${domainKeys.length > 0 && html`
          <${DomainStrip}
            look=${lookOf(props, DOMAIN_CARD, domainKeys)}
            jacks=${jacks}
            viewing=${viewing}
            cables=${cables}
            sources=${modules.sources}
            goalSources=${modules.goalSources}
            selectedGoalSource=${view.goalSource}
            onSelectGoalSource=${(address: string) => {
              view.selectGoalSource(address)
              view.openCard(DOMAIN_CARD)
            }}
            goalTitleById=${props.goalTitleById}
          />
        `}
        ${modules.schedules.map((id) => html`
          <${ScheduleStrip} key=${scheduleKey(id)} look=${lookOf(props, scheduleKey(id))} jacks=${jacks} id=${id} />
        `)}
        ${modules.fusions.map((id) => html`
          <${FusionStrip} key=${fusionKey(id)} look=${lookOf(props, fusionKey(id))} jacks=${jacks} id=${id} />
        `)}
        ${modules.topAddons.map((addon) => addonStrip(props, addon, 'top'))}
        ${tools !== null && html`
          <${ToolsStrip}
            look=${lookOf(props, TOOLS_CARD, toolKeys)}
            jacks=${jacks}
            viewing=${viewing}
            cables=${cables}
            tools=${tools}
            wiredToolCount=${toolKeys.filter((key) => modules.wired.has(key)).length}
            toolCount=${toolKeys.length}
            filter=${view.toolFilter}
            onFilter=${view.setToolFilter}
          />
        `}
      </div>
    </div>
  `
}

function WalkZone(props: TopShelfProps) {
  const { modules, jacks, cables, walks } = props
  const { all, vocabulary } = walks
  if (modules.walks.length === 0 && walks.formFor === null && !walks.offersNew) return null
  return html`
    <div className="pb-zone pb-zone--top pb-zone--logic" data-testid="pb-zone-walks">
      <div className="pb-zone-head">
        <span>walk</span>
      </div>
      <div className="pb-zone-cards">
        ${modules.walks.map((walk) => html`
          <${WalkStrip}
            key=${walkKey(walk.id)}
            walk=${walk}
            walks=${all}
            cables=${cables}
            look=${lookOf(props, walkKey(walk.id))}
            jacks=${jacks}
            wired=${modules.wired.has(walkKey(walk.id))}
            vocabulary=${vocabulary}
            refusedFor=${walks.refusedFor(walk.id)}
            onChange=${(change: WalkChange) => walks.onChange(walk.id, change)}
            onRemove=${() => walks.onRemove(walk.id)}
          />
        `)}
        ${walks.formFor !== null && vocabulary !== null && html`
          <${WalkCreateForm}
            key=${walks.formFor}
            suggestedId=${nextUniqueSlug('walk', all.map((w) => w.id))}
            takenIds=${all.map((w) => w.id)}
            hostKeepers=${vocabulary.hostKeepers}
            onCreate=${walks.onCreate}
            onCancel=${walks.onCloseForm}
          />
        `}
        ${walks.offersNew && html`
          <div className="pb-strip-card pb-strip-card--top pb-strip-card--empty" data-testid="pb-walk-blank">
            <div className="pb-strip-body" data-pb-zone="top-control">
              <span className="pb-kicker">walk</span>
              ${all.length === 0
                ? html`
                    <h2 className="pb-strip-title">비어 있음</h2>
                    <p className="pb-strip-sub">운영 Keeper를 빌려 한 번 답합니다</p>
                    <p className="pb-strip-sub">채널 답변을 검토할 walk를 여기서 만듭니다</p>
                  `
                : html`<p className="pb-strip-sub">검토하는 walk도 여기서 만듭니다</p>`}
              <button
                type="button"
                className="pb-btn pb-btn--sm"
                data-testid="pb-walk-blank-create"
                onClick=${walks.onOpenForm}
              >
                walk 만들기
              </button>
            </div>
          </div>
        `}
      </div>
    </div>
  `
}

function ControlZone(props: TopShelfProps) {
  const { modules, jacks, cables, controls } = props
  if (modules.utilities.length === 0 && !controls.showsEmpty) return null
  return html`
    <div className="pb-zone pb-zone--top pb-zone--logic" data-testid="pb-zone-logic">
      <div className="pb-zone-head">
        <span>논리 제어</span>
      </div>
      <div className="pb-zone-cards">
        ${modules.utilities.length === 0
          ? html`
              <div className="pb-strip-card pb-strip-card--top pb-strip-card--empty" data-testid="pb-util-blank">
                <div className="pb-strip-body" data-pb-zone="top-control">
                  <span className="pb-kicker">제어 모듈</span>
                  <h2 className="pb-strip-title">비어 있음</h2>
                  <p className="pb-strip-sub">상단 + 추가에서 조건·분기 선택</p>
                </div>
              </div>
            `
          : modules.utilities.map((util) => html`
              <${UtilityStrip}
                key=${util.id}
                util=${util}
                look=${lookOf(props, utilityKey(util.id))}
                jacks=${jacks}
                pulsed=${props.reached.has(utilityKey(util.id))}
                stopped=${controls.stopped.get(util.id)}
                cables=${cables}
                gateContext=${controls.gateContext}
                groupNameById=${controls.groupNameById}
                utilById=${controls.utilById}
                gateChoices=${controls.gateChoices}
                onGate=${(next: string | null) => controls.onGate(util.id, next)}
                onRemove=${() => controls.onRemove(util.id)}
              />
            `)}
      </div>
    </div>
  `
}

export function TopShelf(props: TopShelfProps) {
  return html`
    <div className="pb-shelf pb-shelf--top" data-pb-shelf-scroll="top" aria-label="신호원 · Add-on · 논리 제어">
      <${ShelfMoreCue} edge="start" />
      <${SourceZone} ...${props} />
      <${WalkZone} ...${props} />
      <${ControlZone} ...${props} />
      <${FaultZone} snapshot=${props.faultsOf} />
      <${ShelfMoreCue} edge="end" />
    </div>
  `
}

/** The groups of the rack, and what an operator may do with a stored one. */
export interface GroupShelf {
  readonly cardOf: (group: PatchbayGroup) => GroupCard
  readonly qualificationOf: (required: readonly string[], name: string) => MemberQualification
  readonly saving: boolean
  /** Who can be moved in and out of a group; null when the reader cannot move anyone. */
  readonly seatsOf: (group: PatchbayGroup) => GroupSeats | null
  readonly onMoveKeeper: (keeperName: string, groupId: string | null) => void
  /** Deletes a group with no member; null when no group can be deleted here. */
  readonly onDelete: ((groupId: string) => void) | null
  /** Stops a check run of a group; null when the reader cannot. */
  readonly cancelCheckRunOf: (group: PatchbayGroup) => NonNullable<PatchbayTransport['cancelCheckRun']> | null
  /** The 합동 jack's member count can be changed. */
  readonly stepsQuorum: boolean
}

export interface BottomShelfProps extends ShelfProps {
  readonly nowSec: number
  readonly goalTitleById: ReadonlyMap<string, string>
  readonly groups: GroupShelf
  /** Every group of the patch, the ones off the shelf too. */
  readonly allGroups: readonly PatchbayGroup[]
  readonly keeperCards: KeeperCards
  readonly channelWiring: ChannelWiring
  readonly keepersTitleRef: Ref<HTMLHeadingElement>
  readonly keeperApproval?: { readonly keepers: ReadonlySet<string>; readonly open: () => void }
  /** Makes the workspace's first Keeper; null when the shelf offers no place for it. */
  readonly onCreateFirstKeeper: (() => void) | null
}

/** Search the expanded shelves, including unfinished controls in the draft and saved ends
 *  whose installations are gone. Only the open picker needs to enumerate these ports. */
export function shelfJacks(direction: 'in' | 'out', top: TopShelfProps, bottom: BottomShelfProps,
  offered: readonly PatchbayOutJack[]) {
  const { modules, cables, jacks, addons } = top
  const { wired } = jacks
  const cards = [
    ...bottom.allGroups.map(bottom.groups.cardOf),
    ...modules.allAddons.map(addon => addons.cardOf(addon, true)),
    keeperBayPorts(modules.directKeepers, bottom.allGroups, cables, wired, bottom.channelWiring),
    ...modules.utilities.map(utility => utilityBayPorts(utility, wired)),
    ...modules.walks.flatMap(walk => walkBayPorts({
      walk, walks: top.walks.all, cables, jacks, wired: modules.wired.has(walkKey(walk.id)),
    }) ?? []),
    ...modules.fusions.map(id => fusionBayPorts(id, wired)),
  ]
  if (direction === 'in') return [
    ...cables.map(cable => cable.toJack),
    ...cards.flatMap(card => card.inPorts.map(port => port.jack)),
  ]
  return [
    ...cables.map(cable => cable.fromJack),
    // Only the cards know the reader's wiring rights and which groups run checks.
    // Wired ends stay above even when a group no longer has a check.
    ...offered.flatMap(({ jack }) => {
      const out = parseOutJack(jack)
      if ((out?.owner.kind === 'keeper' || out?.owner.kind === 'group') && CHECK_OUT_PORTS.includes(out.portName)) return []
      if (out?.owner.kind === 'keeper'
        && (CONNECTOR_OUT_PORTS.includes(out.portName) || OPERATOR_OUT_PORTS.includes(out.portName))) return []
      return [jack]
    }),
    ...cards.flatMap(card => card.outPorts.map(port => port.jack)),
    ...domainBayPorts({ sources: modules.sources, jacks, cables }).map(port => port.jack),
    ...modules.schedules.flatMap(id => scheduleBayPorts(id, wired).map(port => port.jack)),
    ...toolBayPorts({ tools: modules.allTools, jacks, cables }).map(port => port.jack),
  ]
}

export function BottomShelf(props: BottomShelfProps) {
  const { modules, jacks, view, cables, groups, keeperCards, onCreateFirstKeeper } = props
  const receivers = modules.groups.length + modules.botAddons.length + modules.keepers.length
  return html`
    <div className="pb-shelf pb-shelf--bot" data-pb-shelf-scroll="bot" aria-label="그룹 · Keeper">
      <${ShelfMoreCue} edge="start" />
      ${(receivers > 0 || onCreateFirstKeeper !== null) && html`
        <div className="pb-zone pb-zone--bot pb-zone--voices" data-testid="pb-zone-voices">
          <div className="pb-zone-cards">
            ${modules.groups.map((group) => {
              const key = groupKey(group.id)
              const { onDelete } = groups
              return html`
                <${GroupStrip}
                  key=${group.id}
                  group=${group}
                  card=${groups.cardOf(group)}
                  look=${lookOf(props, key)}
                  jacks=${jacks}
                  pulsed=${props.reached.has(key)}
                  keeperCards=${keeperCards}
                  qualificationOf=${groups.qualificationOf}
                  nowSec=${props.nowSec}
                  saving=${groups.saving}
                  seats=${groups.seatsOf(group)}
                  onMoveKeeper=${groups.onMoveKeeper}
                  onDelete=${onDelete === null || group.members.length > 0 ? null : () => onDelete(group.id)}
                  cancelCheckRun=${groups.cancelCheckRunOf(group)}
                  goalTitleById=${props.goalTitleById}
                  focusedGoalId=${view.focusedGoalId}
                  onToggleGoal=${view.toggleGoal}
                  quorum=${groups.stepsQuorum
                    ? { size: view.quorumOf(group.id), onStep: (by: 1 | -1) => view.stepQuorum(group.id, by) }
                    : null}
                  summaryTrigger=${props.summaryTriggerFor(key, 'bot')}
                />
              `
            })}
            ${modules.botAddons.map((addon) => addonStrip(props, addon, 'bot'))}
            ${modules.keepers.length > 0 && html`
              <${KeepersStrip}
                look=${lookOf(props, KEEPERS_CARD, modules.keepers.map((k) => keeperKey(k.name)))}
                jacks=${jacks}
                viewing=${props.viewing}
                cables=${cables}
                groups=${props.allGroups}
                keepers=${modules.keepers}
                directKeepers=${modules.directKeepers}
                channelWiring=${props.channelWiring}
                keeperCards=${keeperCards}
                titleRef=${props.keepersTitleRef}
                approval=${props.keeperApproval}
              />
            `}
            ${onCreateFirstKeeper !== null && html`
              <div className="pb-strip-card pb-strip-card--bot pb-strip-card--empty" data-testid="pb-keeper-blank">
                <div className="pb-strip-body" data-pb-zone="bot-voice">
                  <span className="pb-kicker">개인 Keeper</span>
                  <h2 className="pb-strip-title">비어 있음</h2>
                  <p className="pb-strip-sub">만든 Keeper가 여기 놓이고, 케이블로 일을 받습니다</p>
                  <button
                    type="button"
                    className="pb-btn pb-btn--sm"
                    data-testid="pb-keeper-blank-create"
                    onClick=${onCreateFirstKeeper}
                  >
                    + Keeper 만들기
                  </button>
                </div>
              </div>
            `}
          </div>
          <div className="pb-zone-head pb-zone-head--bot">
            <span>그룹 · Keeper</span>
          </div>
        </div>
      `}
      <${ShelfMoreCue} edge="end" />
    </div>
  `
}
