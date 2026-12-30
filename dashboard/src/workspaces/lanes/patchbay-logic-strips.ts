/** The cards between the sources and the receivers: walks, and the 통과 조건 and 판정 분기 modules. */

import { html } from '../../lib/html'
import {
  bayInPort,
  bayOutPort,
  foldButton,
  foldPorts,
  JackBay,
  type RackJacks,
  type StripLook,
} from './patchbay-jack-bay'
import {
  describeCableFlow,
  extractJackModuleKey,
  humanFilterLabel,
  humanGateLabel,
  isPanelSeat,
  parseSwitchBranches,
  portLabelOn,
  shortPortLabel,
  utilityKindLabel,
  utilityRemoval,
  type GateEvalContext,
  type PatchbayCable,
  type PatchbayGateState,
  type PatchbayUtility,
  type PatchbayWalk,
  type PatchbayWalkVocabulary,
} from '../../patchbay/patchbay-model'
import {
  renderPatchbayGateBuilder,
  utilityKey,
  WALK_OUT_PORTS,
  walkKey,
  type BayPort,
  type GateBuilderContext,
} from './patchbay-rack-helpers'
import { isReviewer, onlyReviews, WalkCard } from './patchbay-walk-card'
import { WalkForm, type WalkChange } from './patchbay-walk-form'
import { walkLawText, type WalkLaw } from '../../patchbay/patchbay-walk-law'
import { previewGateState } from './patchbay-signal-flow'

export interface WalkStripProps {
  readonly walk: PatchbayWalk
  readonly walks: readonly PatchbayWalk[]
  readonly cables: readonly PatchbayCable[]
  readonly look: StripLook
  readonly jacks: RackJacks
  /** A cable of the patch touches the walk. */
  readonly wired: boolean
  /** What a walk may hold, for a reader who may write one; null shows the walk as a card. */
  readonly vocabulary: PatchbayWalkVocabulary | null
  /** The laws the last save of this very draft was refused for, about this walk. */
  readonly refusedFor: readonly WalkLaw[]
  readonly onChange: (change: WalkChange) => void
  readonly onRemove: () => void
}

export function walkBayPorts({ walk, walks, cables, jacks, wired: hasCable }:
  Pick<WalkStripProps, 'walk' | 'walks' | 'cables' | 'jacks' | 'wired'>) {
  // A walk used only for review takes no cable. Keep a jack a cable already touches.
  if (!hasCable && onlyReviews(walk, walks, cables)) return null
  const address = walkKey(walk.id)
  const { wired } = jacks
  const input = bayInPort(wired, address, 'run', portLabelOn('walk', 'run'), 'blue')
  const out = WALK_OUT_PORTS.map((port) => bayOutPort(wired, address, port, portLabelOn('walk', port), 'blue'))
  return { inPorts: [input], outPorts: out }
}

export function WalkStrip(props: WalkStripProps) {
  const { walk, walks, cables, look, jacks, vocabulary, refusedFor } = props
  const address = walkKey(walk.id)
  const ports = walkBayPorts(props)
  // A walk another walk or an answer cable names as its reviewer is in use though no cable touches it.
  const reviews = isReviewer(walk, walks, cables)
  return html`
    <article className="pb-strip-card pb-strip-card--top" data-testid=${`pb-mod-${address}`}
      data-unused=${!reviews && look.unused ? 'true' : 'false'} data-dimmed=${look.dimmed ? 'true' : 'false'}>
      <div className="pb-strip-body">
        <div className="pb-strip-kicker-row">
          <h2 className="pb-strip-title" title=${walk.id}>${walk.id}</h2>
          ${vocabulary !== null && html`
            <button
              type="button"
              className="pb-icon-x"
              aria-label=${`walk ${walk.id} 제거`}
              title="walk 제거"
              data-testid=${`pb-walk-remove-${walk.id}`}
              onClick=${props.onRemove}
            >
              ×
            </button>
          `}
        </div>
        ${vocabulary === null
          ? html`<${WalkCard} walk=${walk} walks=${walks} />`
          : html`<${WalkForm} walk=${walk} walks=${walks} vocabulary=${vocabulary} onChange=${props.onChange} />`}
        ${refusedFor.length > 0 && html`
          <ul className="pb-walk-refusals" data-testid=${`pb-walk-refusals-${walk.id}`}>
            ${refusedFor.map((law) => html`<li key=${law}>${walkLawText(law)}</li>`)}
          </ul>
        `}
      </div>
      ${ports && html`
        <${JackBay} shelf="top" module=${`walk ${walk.id}`} ...${ports} jacks=${jacks} />
      `}
    </article>`
}

export interface UtilityStripProps {
  readonly util: PatchbayUtility
  readonly look: StripLook
  readonly jacks: RackJacks
  readonly pulsed: boolean
  /** The signal of the last preview stopped here. */
  readonly stopped: PatchbayGateState | undefined
  readonly cables: readonly PatchbayCable[]
  readonly gateContext: GateEvalContext
  readonly groupNameById: ReadonlyMap<string, string>
  readonly utilById: ReadonlyMap<string, PatchbayUtility>
  /** What the gate builder offers; null while the patch's shape cannot change. */
  readonly gateChoices: GateBuilderContext | null
  readonly onGate: (next: string | null) => void
  readonly onRemove: () => void
}

export function utilityBayPorts(util: PatchbayUtility, wired: RackJacks['wired'], branches = parseSwitchBranches(util)) {
  const key = utilityKey(util.id)
  const inPorts: BayPort[] = util.kind === 'PANEL_INPUT' ? []
    : [bayInPort(wired, key, 'trigger', '입력', util.kind === 'GATE' ? 'green' : 'blue')]
  const outPorts: BayPort[] = util.kind === 'PANEL_OUTPUT' ? [] : util.kind === 'SWITCH'
    ? branches.map(({ name }) => bayOutPort(wired, key, `branch:${name}`, shortPortLabel(`branch:${name}`), 'blue'))
    : [bayOutPort(wired, key, 'fire', isPanelSeat(util) ? '출력' : '통과', 'green')]
  return { inPorts, outPorts }
}

export function UtilityStrip(props: UtilityStripProps) {
  const { util, look, jacks, gateChoices } = props
  const key = utilityKey(util.id)
  const gateState = util.kind === 'GATE' ? props.stopped ?? previewGateState(util.gate, props.gateContext) : 'open'
  const branches = util.kind === 'SWITCH' ? parseSwitchBranches(util) : []
  const { inPorts, outPorts } = utilityBayPorts(util, jacks.wired, branches)
  const fold = { expanded: look.expanded, keepOne: true, keepWalkthroughTarget: true }
  const shownIn = foldPorts(inPorts, jacks, fold)
  const shownOut = foldPorts(outPorts, jacks, fold)
  const title = util.id
  const removal = gateChoices === null ? null : utilityRemoval(util, props.utilById.values())
  const flows = props.cables
    .filter((c) => extractJackModuleKey(c.fromJack) === key || extractJackModuleKey(c.toJack) === key)
    .map((c) => describeCableFlow(c, props.groupNameById, props.utilById))

  return html`
    <article
      className=${`pb-strip-card pb-strip-card--top pb-strip-card--${util.kind.toLowerCase()}`}
      data-testid=${`pb-mod-util-${util.id}`}
      data-unused=${look.unused ? 'true' : 'false'}
      data-dimmed=${look.dimmed ? 'true' : 'false'}
      data-pulsed=${props.pulsed ? 'true' : 'false'}
      data-blocked=${props.stopped ? 'true' : 'false'}
      title=${[`${utilityKindLabel(util.kind)} ${title}`, ...flows].join('\n')}
    >
      <div className="pb-strip-body" data-pb-zone="top-control">
        <div className="pb-strip-kicker-row">
          <span className="pb-kicker">${utilityKindLabel(util.kind)}${'panelPreset' in util && ` · ${util.panelPreset}`}</span>
          <div className="pb-strip-head-actions">
            ${foldButton({
              testId: `pb-expand-util-${util.id}`,
              expanded: look.expanded,
              hiddenCount: shownIn.hiddenCount + shownOut.hiddenCount,
              onToggle: look.onToggle,
            })}
            ${removal === 'module' && html`
              <button
                type="button"
                className="pb-icon-x"
                aria-label=${`${title} 제거`}
                title="모듈 제거"
                onClick=${props.onRemove}
              >
                ×
              </button>
            `}
          </div>
        </div>

        <h2 className="pb-strip-title" title=${title}>${title}</h2>
        ${removal === 'last-step' && html`
          <p className="pb-strip-sub">마지막 모듈은 모델 흐름에서 ‘흐름 전체 삭제’로 지울 수 있습니다.</p>
        `}

        ${util.kind === 'GATE' && html`
          <div className="pb-gate-status" data-state=${gateState}>
            <span className="pb-dot" data-state=${gateState === 'open' ? 'idle' : gateState === 'closed' ? 'off' : 'warn'} aria-hidden="true"></span>
            <span>${gateState === 'open' ? '통과 가능' : gateState === 'closed' ? '차단됨' : '실제 사건에서 확인'}</span>
          </div>
          ${gateChoices === null
            ? html`<p className="pb-strip-sub" title=${util.gate ?? ''}>${humanGateLabel(util.gate, props.groupNameById)}</p>`
            : renderPatchbayGateBuilder(
                util.gate,
                props.onGate,
                gateChoices,
                { idPrefix: `pb-gate-${util.id}`, optional: false, disabled: false, compact: false },
              )}
        `}

        ${util.kind === 'SWITCH' && html`
          <div className="pb-branch-list">
            ${branches.map((br) => html`
              <span key=${br.name} className="pb-branch-item" title=${`${br.name}=${br.filter}`}>
                <span className="pb-branch-name">${shortPortLabel(`branch:${br.name}`)}</span>
                <span className="pb-branch-cond">${humanFilterLabel(br.filter)}</span>
              </span>
            `)}
          </div>
        `}
      </div>

      <${JackBay} shelf="top" module=${title} inPorts=${shownIn.visible} outPorts=${shownOut.visible} jacks=${jacks} />
    </article>
  `
}
