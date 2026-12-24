/** The second bar of the rack while a cable is picked: when it delivers, what it lets through, and its record. */

import type { SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { CablePassageLog, type ReadCablePassages } from './patchbay-cable-passages'
import type { ChannelNames } from './patchbay-channel-filter'
import { ConnectorFilter } from './patchbay-connector-filter'
import {
  bringsOwnerMentions,
  cableDelivery,
  carriesConnector,
  describeCableFlow,
  encodeFilterExpr,
  formatCableRecordKo,
  humanToolName,
  isFusionSeat,
  parseFilterExpr,
  parseInJack,
  parseOutJack,
  wakeOptionsFor,
  type PatchbayCable,
  type PatchbayToolPort,
  type PatchbayUtility,
  type PatchbayWalk,
} from './patchbay-model'
import { OwnerMentionChannels } from './patchbay-owner-mention'
import {
  FILTER_KIND_OPTIONS,
  isParsedFilterKind,
  renderPatchbayGateBuilder,
  type GateBuilderContext,
} from './patchbay-rack-helpers'
import type { SlackAppChannels } from './patchbay-slack-channels'
import { WALK_CARD_TEXT } from './patchbay-walk-card'

type CableFields = Partial<PatchbayCable>

/** Where the server keeps the record of the picked cable, and what the last read said of the whole record. */
export interface PassageRecord {
  readonly patchId: string
  /** The cable as the saved patch has it: its lines are read by the saved cable, not the draft's. */
  readonly cable: PatchbayCable
  readonly oldestAt: number | null
  readonly unreadableLines: number | null
  readonly read: ReadCablePassages
}

export interface CableStripProps {
  readonly cable: PatchbayCable
  /** The patch's shape cannot change. */
  readonly locked: boolean
  readonly walks: readonly PatchbayWalk[]
  readonly tools: readonly PatchbayToolPort[]
  /** Who the approval rules know as writers, for a connector filter. */
  readonly writers: readonly string[]
  /** The channels of the Slack app whose owner this cable's posts call; undefined while they are not read. */
  readonly slackChannels: SlackAppChannels | undefined
  readonly channelNames: ChannelNames
  readonly gateChoices: GateBuilderContext
  readonly groupNameById: ReadonlyMap<string, string>
  readonly utilById: ReadonlyMap<string, PatchbayUtility>
  readonly nowSec: number
  /** Null when the patch or the cable is not saved, or the server keeps no record. */
  readonly passages: PassageRecord | null
  /** The test id of the control the walkthrough's current step points at. */
  readonly walkthroughTarget: string | null
  readonly onChange: (fields: CableFields) => void
  readonly onPreview: () => void
  readonly onUnplug: () => void
  readonly onClose: () => void
}

function FilterField({ cable, locked, tools, gateChoices, onChange }:
  Pick<CableStripProps, 'cable' | 'locked' | 'tools' | 'gateChoices' | 'onChange'>) {
  const { goalFilterIds, goalTitleById } = gateChoices
  const parsed = parseFilterExpr(cable.whenFilter)
  const setValue = (e: SyntheticEvent<HTMLSelectElement>) =>
    onChange({ whenFilter: encodeFilterExpr({ ...parsed, value: e.currentTarget.value }) })
  return html`<label className="pb-field">
    <span>필터 조건</span>
    <select
      className="pb-dsl-select"
      data-testid="pb-cable-when-kind"
      aria-label="필터 조건"
      disabled=${locked}
      value=${parsed.kind}
      title=${cable.whenFilter}
      onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
        const v = e.currentTarget.value
        if (!isParsedFilterKind(v)) return
        const defaultVal = v === 'tool'
          ? (tools[0]?.toolName ?? '')
          : v === 'goal'
            ? (goalFilterIds[0] ?? '')
            : ''
        onChange({ whenFilter: encodeFilterExpr({ kind: v, value: defaultVal, raw: parsed.raw }) })
      }}
    >
      ${FILTER_KIND_OPTIONS.map((opt) => html`
        <option key=${opt.kind} value=${opt.kind}>${opt.label}</option>
      `)}
      ${parsed.kind === 'custom' && html`
        <option value="custom">사용자 지정 필터</option>
      `}
    </select>
    ${parsed.kind === 'tool' && html`
      <select
        className="pb-dsl-select"
        data-testid="pb-cable-when-value"
        aria-label="필터 도구"
        disabled=${locked}
        value=${parsed.value}
        onChange=${setValue}
      >
        ${tools.map((t) => html`
          <option key=${t.toolName} value=${t.toolName}>${humanToolName(t.toolName)}</option>
        `)}
      </select>
    `}
    ${parsed.kind === 'goal' && html`
      <select
        className="pb-dsl-select"
        data-testid="pb-cable-when-value"
        aria-label="필터 목표"
        disabled=${locked}
        value=${parsed.value}
        onChange=${setValue}
      >
        ${goalFilterIds.map((gid) => html`
          <option key=${gid} value=${gid}>${goalTitleById.get(gid) ?? gid}</option>
        `)}
      </select>
    `}
  </label>`
}

export function CableStrip(props: CableStripProps) {
  const { cable, locked, walks, groupNameById, utilById, passages, walkthroughTarget, onChange } = props
  const target = parseInJack(cable.toJack)?.target
  const internalSeat = target?.kind === 'utility' && isFusionSeat(utilById.get(target.id))
  const connector = carriesConnector(cable)
  const ownerMentions = bringsOwnerMentions(cable)
  const wakesKeeper = cableDelivery(cable)?.kind === 'keeper'
  // An undeclared reviewer stays visible until the operator chooses another or none.
  const answersChannel = parseOutJack(cable.fromJack)?.port.kind === 'connector_answer'
  const review = cable.review ?? null
  const reviewUndeclared = review !== null && !walks.some((w) => w.id === review)
  const activityMeta = formatCableRecordKo(cable, props.nowSec)
  const targetAttr = (testId: string) => (walkthroughTarget === testId ? 'true' : undefined)
  return html`
    <div className="pb-bar2 pb-bar2--active pb-cable-strip" data-testid="patchbay-cable-strip"
      role="region" aria-label="선택한 연결 설정">
      <span className="pb-route-text" title=${`${cable.fromJack} → ${cable.toJack}`}>
        ${describeCableFlow(cable, groupNameById, utilById)}
      </span>
      ${activityMeta && html`
        <span className="pb-activity-meta" data-testid="pb-cable-activity">${activityMeta}</span>
      `}
      ${wakesKeeper && html`<div className="pb-seg-group" role="group" aria-label="전달 시점">
        ${wakeOptionsFor(cable).map((opt) => html`
          <button
            key=${opt.mode}
            type="button"
            className="pb-seg-item"
            data-testid=${`pb-wake-${opt.mode}`}
            data-walkthrough-target=${targetAttr(`pb-wake-${opt.mode}`)}
            disabled=${locked}
            aria-pressed=${cable.wake === opt.mode}
            onClick=${() => onChange({ wake: opt.mode })}
          >
            ${opt.label}
          </button>
        `)}
      </div>`}
      ${answersChannel && html`<label className="pb-field">
        <span>${WALK_CARD_TEXT.reviewer}</span>
        <select
          className="pb-dsl-select"
          data-testid="pb-cable-review"
          aria-label="채널 답변 검토자"
          disabled=${locked}
          value=${review ?? ''}
          onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
            const v = e.currentTarget.value
            onChange({ review: v === '' ? null : v })
          }}
        >
          <option value="">검토 없음</option>
          ${walks.map((w) => html`<option key=${w.id} value=${w.id}>${w.id}</option>`)}
          ${reviewUndeclared && html`<option value=${review}>${review} (패치에 없음)</option>`}
        </select>
      </label>`}
      ${connector && html`
        <${ConnectorFilter}
          value=${cable.whenFilter}
          writers=${props.writers}
          disabled=${locked}
          onChange=${(whenFilter: string) => onChange({ whenFilter })}
        />
      `}
      ${ownerMentions && html`
        <${OwnerMentionChannels}
          value=${cable.whenFilter}
          disabled=${locked}
          channels=${props.slackChannels}
          onChange=${(whenFilter: string) => onChange({ whenFilter })}
        />
      `}
      ${!internalSeat && !connector && !ownerMentions && html`
        <${FilterField}
          cable=${cable}
          locked=${locked}
          tools=${props.tools}
          gateChoices=${props.gateChoices}
          onChange=${onChange}
        />
      `}
      ${!internalSeat && html`<div className="pb-field">
        <span>통과 조건</span>
        ${renderPatchbayGateBuilder(
          cable.gate,
          (gate) => onChange({ gate }),
          props.gateChoices,
          { idPrefix: 'pb-cable-gate', optional: true, disabled: locked, compact: true },
        )}
      </div>`}
      ${wakesKeeper && !ownerMentions && html`<button
        type="button"
        className="pb-btn pb-btn--sm"
        data-testid="pb-cable-excl"
        data-walkthrough-target=${targetAttr('pb-cable-excl')}
        disabled=${locked}
        aria-pressed=${cable.excludeActor}
        title="작업을 일으킨 Keeper 본인은 대상에서 제외합니다"
        onClick=${() => onChange({ excludeActor: !cable.excludeActor })}
      >
        작성자 본인 제외
      </button>`}
      ${passages !== null && html`
        <${CablePassageLog}
          key=${JSON.stringify([passages.patchId, passages.cable.id, passages.cable.fromJack, passages.cable.toJack])}
          patchId=${passages.patchId}
          cableId=${passages.cable.id}
          fromJack=${passages.cable.fromJack}
          toJack=${passages.cable.toJack}
          recordOldestAt=${passages.oldestAt}
          unreadableLines=${passages.unreadableLines}
          read=${passages.read}
          channelNames=${props.channelNames}
          nowSec=${props.nowSec}
        />
      `}
      <div className="pb-bar2-right">
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-btn--pulse"
          data-testid="pb-cable-pulse"
          data-walkthrough-target=${targetAttr('pb-cable-pulse')}
          onClick=${props.onPreview}
        >
          통과 미리보기
        </button>
        ${!locked && html`
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--danger"
            data-testid="pb-cable-unplug"
            onClick=${props.onUnplug}
          >
            연결 해제
          </button>
        `}
        <button
          type="button"
          className="pb-icon-x"
          aria-label="설정 닫기"
          onClick=${props.onClose}
        >×</button>
      </div>
    </div>
  `
}
