/** One Keeper of the list, in two lines: its name and what it is connected to, then what it is doing and how full its context is. */

import { KEEPER_RETRYING_LABEL, keeperOperatorAction } from '../../api/keeper-diagnostics'
import { KeeperBadge } from '../../components/keeper-badge'
import { COMMON_COPY } from '../../lib/copy'
import { html } from '../../lib/html'
import { keeperGroupLabel } from '../../lib/keeper-group'
import { callWords } from '../runtime/call-words'
import { callNames } from '../runtime/model-names'
import { ContextGauge } from './context-gauge'
import { KeeperAddonChips } from './keeper-addon-chips'
import type { KeeperAddonMark } from './keeper-addon-subscriptions'
import type { KeeperChannel } from './keeper-channel-bindings'
import { KeeperChannelChips } from './keeper-channel-chips'
import { keeperHealthLabel, NOT_STARTED_LABEL } from './keeper-health'
import { KeeperIdentityChips } from './keeper-identity-chips'
import type { IdentityConnection } from './keeper-identity-connections'
import { assignedWords } from './keeper-model-words'
import {
  contextPillTone,
  formatContextDetail,
  isKeeperPathResting,
  needsRosterAttention,
  observeRosterContextPct,
} from './keeper-roster-view'
import { isWaitingUnavailable, waitingCounts } from './turn-context'
import { TURN_RUNNING_PHRASE, turnDoing, turnDoingBrief } from './turn-doing'
import { KeeperTurnElapsed, type KeeperTurnsObservation } from './turn-elapsed'
import { otherCallsLabel } from './turn-open-work'
import type { KeeperDeclaration, KeeperRosterItem, RosterMode } from './types'

const WAITING_UNREAD_LABEL = '대기 목록 읽기 실패'
const WAITING_UNREAD_MARKER = '대기 ?'

/**
 * How many marks a row shares between the channels a Keeper is bound through and the services it is
 * attached to. Every channel is drawn, one mark per connector, and the services take what is left, one
 * slot at least. So a row draws one mark more than this only when a Keeper is bound through as many
 * connectors as there are slots and is attached to a service as well.
 */
const ROSTER_MARK_SLOTS = 4

/**
 * How many of the Add-ons a Keeper has saved subscriptions to a row draws, after the channels and the services and
 * beside their slots. The rest are counted; the header has room for more of them.
 */
const ROSTER_ADDON_SLOTS = 1

/** What stands before the first start of a Keeper that is only declared in config (#55725). The server lists the model
 *  and the sandbox for every such Keeper, so only a declaration that does not read is told. Whether a model can answer
 *  is not known here, so nothing is promised. */
function preparationWords(declaration: KeeperDeclaration): string {
  return declaration.requirements.includes('declaration_invalid') ? '설정 파일을 고쳐야 켤 수 있음' : ''
}

function waitingWords(k: KeeperRosterItem): string | null {
  if (isWaitingUnavailable(k.waiting_summary)) return WAITING_UNREAD_LABEL
  const summary = k.waiting_summary
  if (!summary) return null
  return waitingCounts(summary)
}

// A tool name gives way at its front and keeps this many characters of its
// end: of a qualified name such as `mcp__server__tool` the end tells one call
// from another.
const TOOL_NAME_KEPT_TAIL = 12
// The least room a tool name is given before what follows it on the line is
// left out: the kept end and an ellipsis in front of it.
const TOOL_NAME_LEAST_ROOM = `${TOOL_NAME_KEPT_TAIL + 2}ch`

function frontAndKeptEnd(name: string): readonly [front: string, keptEnd: string] {
  const chars = [...name]
  return chars.length > TOOL_NAME_KEPT_TAIL
    ? [chars.slice(0, -TOOL_NAME_KEPT_TAIL).join(''), chars.slice(-TOOL_NAME_KEPT_TAIL).join('')]
    : [name, '']
}

function healthDotTone(k: KeeperRosterItem): 'ok' | 'warn' | 'bad' | 'brass' | 'idle' {
  if (needsRosterAttention(k)) return 'bad'
  if (k.declaration) return k.declaration.requirements.includes('declaration_invalid') ? 'bad' : 'idle'
  if (isKeeperPathResting(k) || k.paused) return 'warn'
  if (k.active_turn) return 'brass'
  if (k.keepalive_running) return 'ok'
  return 'idle'
}

/** In a compact list the row carries its own group label in place of a heading. */
function sideWords(k: KeeperRosterItem, mode: RosterMode, inlineGroup: boolean): string | null {
  if (k.declaration) return NOT_STARTED_LABEL
  switch (mode) {
    case 'companies':
      return inlineGroup ? keeperGroupLabel(k.group) : null
    case 'attention':
      return needsRosterAttention(k) ? `⚠ ${keeperOperatorAction(k)?.label ?? keeperHealthLabel(k.health)}` : null
    case 'wall24h': {
      const turns = k.turns_24h_breakdown
      if (turns && turns.failed > 0) return `성공 ${turns.ok} · 실패 ${turns.failed}`
      return k.turns_24h !== null ? `${k.turns_24h}턴` : '없음'
    }
  }
}

/** How full the context is, as a ring. The number joins it once it is high enough to matter, and the hover and a screen
 *  reader always have it. A context that was not measured is not drawn: an empty ring would look like an empty context. */
function Context({ keeper }: { readonly keeper: KeeperRosterItem }) {
  const read = observeRosterContextPct(keeper)
  const { label, tooltip } = formatContextDetail(keeper)
  if (read.kind !== 'value') return html`<span className="sr-only">${tooltip}</span>`
  const tone = contextPillTone(read)
  return html`
    <span className="kp-roster-ctx" data-ctx="true" data-tone=${tone} title=${`컨텍스트 ${label} · ${tooltip}`}>
      <${ContextGauge} pct=${read.data} />
      <span className="sr-only">컨텍스트 </span>
      <span className=${tone === 'ok' ? 'sr-only' : undefined}>${label}</span>
    </span>
  `
}

/** How long the turn has run, then what the Keeper is doing and how much waits. */
function State({ keeper: k, turnsObservation }: {
  readonly keeper: KeeperRosterItem
  readonly turnsObservation: KeeperTurnsObservation | null
}) {
  const names = callNames.value
  const resting = isKeeperPathResting(k)
  const waitingUnread = isWaitingUnavailable(k.waiting_summary)
  const waitingUnreadTitle = waitingUnread && k.waiting_summary.reason
    ? `${WAITING_UNREAD_LABEL}: ${k.waiting_summary.reason}`
    : WAITING_UNREAD_LABEL
  const waiting = waitingWords(k)
  const waitingCount = waitingUnread ? null : waiting
  const inactive = k.paused ? COMMON_COPY.paused.ko : !k.keepalive_running ? '자동 실행 꺼짐' : null
  // A warning or a rest is said before a turn. A row in a turn says
  // what the turn is doing, how much waits, and the model it
  // calls now rather than the order it was given.
  const turn = !needsRosterAttention(k) && !resting ? k.active_turn : null
  const turnPreview = turn?.preview ?? null
  const doing = turn ? turnDoingBrief(turnPreview) : null
  const model = turnPreview?.runtime_id != null ? callWords(names, turnPreview.runtime_id) : assignedWords(names, k)
  const restingModel = k.runtime_path_rest?.runtime_id != null
    ? callWords(names, k.runtime_path_rest.runtime_id)
    : assignedWords(names, k)
  // A fault the next attempt clears is one word here; its cause is
  // the provider's, shown with the provider.
  const blockedSummary = k.boot_refusal
    ?? (k.attention.state === 'blocked' ? k.attention.summary : null)
  const retrying = k.attention.state === 'retrying'
  // A Keeper that has never started says what it still needs.
  const words = blockedSummary !== null
    ? `⚠ ${blockedSummary}`
    : k.declaration
      ? preparationWords(k.declaration)
      : resting
        ? ['⏸ 휴식', restingModel].filter((part) => part !== null).join(' · ')
        : turn
          ? [turnPreview ? turnDoing(turnPreview).phrase : TURN_RUNNING_PHRASE, waiting, model].filter((part) => part !== null).join(' · ')
          : [inactive, retrying ? KEEPER_RETRYING_LABEL : null, waiting, model].filter((part) => part !== null).join(' · ')
  return html`
    <span className="kp-roster-state" data-in-turn=${doing !== null ? 'true' : undefined}>
      <!-- How long the turn has run stands before the state, kept whole, and the state is laid out in the room that is
           left: inside the turn's line it would be a part that pushes words that do not fit beside it off the line (#55073). -->
      ${turnsObservation && k.active_turn && k.active_turn.started_at_unix > 0 && html`
        <span className="kp-roster-sub kp-roster-elapsed" data-roster-elapsed><${KeeperTurnElapsed}
          startedAt=${k.active_turn.started_at_unix * 1000}
          observedAt=${turnsObservation.observedAt}
          live=${!turnsObservation.stale}
          inMinutes=${true}
        />${' · '}</span>
      `}
      ${doing === null
        ? html`<span className="kp-roster-sub" data-roster-state title=${words}>${words}</span>`
        : html`
            <span
              className="kp-roster-sub kp-roster-turn"
              data-roster-state
              data-waiting-unread=${waitingUnread ? 'true' : undefined}
              title=${words}
            >
              ${waitingUnread && html`<span className="kp-roster-waiting-unread" title=${waitingUnreadTitle}>${`${WAITING_UNREAD_MARKER} · `}</span>`}
              ${doing.kind === 'words'
                ? html`<span className="kp-roster-words">${doing.words}</span>`
                : (([front, keptEnd]) => html`
                    <span
                      className="kp-roster-tool"
                      style=${{ flexBasis: waitingUnread ? (doing.otherCalls > 0 ? '6ch' : '0') : TOOL_NAME_LEAST_ROOM }}
                    >
                      <span className="kp-roster-tool-front">${front}</span>
                      ${keptEnd !== '' && html`<span>${keptEnd}</span>`}
                    </span>
                    ${doing.otherCalls > 0 && html`<span>${` ${otherCallsLabel(doing.otherCalls)}`}</span>`}
                  `)(frontAndKeptEnd(doing.name))}
              ${waitingCount !== null && html`<span className="kp-roster-waiting">${` · ${waitingCount}`}</span>`}
            </span>
          `}
    </span>
  `
}

export function KeeperRosterRow({ keeper: k, mode, inlineGroup, selected, turnsObservation, channels, services, addons, onSelect, ...line }: {
  readonly keeper: KeeperRosterItem
  readonly mode: RosterMode
  readonly inlineGroup: boolean
  readonly selected: boolean
  readonly turnsObservation: KeeperTurnsObservation | null
  readonly channels: readonly KeeperChannel[]
  readonly services: readonly IdentityConnection[]
  readonly addons: readonly KeeperAddonMark[]
  readonly onSelect: (name: string) => void
  /** The class and the attributes a line has for the group it stands in. */
  readonly className?: string
}) {
  const side = sideWords(k, mode, inlineGroup)
  return html`
    <button
      ...${line}
      type="button"
      className=${`kp-roster-row ${line.className ?? ''}`.trim()}
      data-keeper=${k.name}
      data-selected=${selected ? 'true' : 'false'}
      aria-current=${selected ? 'true' : undefined}
      onClick=${() => onSelect(k.name)}
    >
      <span className="kp-roster-avatar">
        <${KeeperBadge}
          id=${k.name}
          size="md"
          variant="sigil"
          portrait=${true}
          beat=${k.active_turn !== null}
        />
        <span className="kp-status-dot" data-tone=${healthDotTone(k)} />
      </span>
      <span className="kp-roster-text">
        <span className="kp-roster-line">
          <span className="kp-roster-name" title=${k.name}>${k.name}</span>
          ${(channels.length > 0 || services.length > 0 || addons.length > 0) && html`
            <span className="kp-roster-marks">
              <${KeeperChannelChips} channels=${channels} />
              <${KeeperIdentityChips}
                connections=${services}
                slots=${Math.max(1, ROSTER_MARK_SLOTS - channels.length)}
              />
              <${KeeperAddonChips} addons=${addons} slots=${ROSTER_ADDON_SLOTS} />
            </span>
          `}
        </span>
        <span className="kp-roster-line">
          <${State} keeper=${k} turnsObservation=${turnsObservation} />
          ${side !== null && html`<span className="kp-roster-sub kp-roster-side" title=${side}>${side}</span>`}
          ${!k.declaration && html`<${Context} keeper=${k} />`}
        </span>
      </span>
    </button>
  `
}
