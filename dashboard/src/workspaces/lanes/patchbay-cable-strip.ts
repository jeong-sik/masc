/** The selected connection, in the rack inspector or in a lesson's inline bar. */

import { useId, useState, type ReactNode, type Ref, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { formatDateTimeKo } from '../../lib/format-time'
import type { ReadCablePassages } from '../../patchbay/cable-passages'
import type { PassageEvidence } from '../../patchbay/passage-evidence'
import { CablePassageLog } from '../../components/patchbay/patchbay-cable-passages'
import { SaveButton, type SaveButtonProps } from './patchbay-header-buttons'
import { OtherInputs, type OtherPatches } from './patchbay-other-inputs'
import type { SavedPassageRoute } from './patchbay-rack-cables'
import type { ChannelNames } from '../../patchbay/patchbay-channel-filter'
import { ConnectorFilter, type ReplySettings } from './patchbay-connector-filter'
import {
  bringsOwnerMentions,
  cableDelivery,
  cableSignature,
  carriesConnector,
  describeCableFlow,
  encodeFilterExpr,
  formatCableRecordKo,
  humanToolName,
  isFusionSeat,
  parseFilterExpr,
  parseGateExpr,
  parseInJack,
  parseOutJack,
  shortJackLabel,
  judgesToolCalls,
  wakeOptionsFor,
  type PatchbayCable,
  type PatchbayJudge,
  type PatchbayToolPort,
  type PatchbayUtility,
  type PatchbayWalk,
} from '../../patchbay/patchbay-model'
import { SlackChannelPicker } from './patchbay-channel-picker'
import {
  FILTER_KIND_OPTIONS,
  isParsedFilterKind,
  renderPatchbayGateBuilder,
  type GateBuilderContext,
} from './patchbay-rack-helpers'
import type { SlackAppChannels } from './patchbay-slack-channels'
import type { SignalWave } from './patchbay-signal-flow'
import { ToolEffects } from './patchbay-tool-effects'
import { WALK_CARD_TEXT } from './patchbay-walk-card'

type CableFields = Partial<PatchbayCable>

type CableInspector =
  | { readonly kind: 'locked'; readonly reason: string | null }
  | { readonly kind: 'view'; readonly edit: () => void }
  | { readonly kind: 'edit'; readonly save: SaveButtonProps; readonly enabled: boolean }

/** Where the server keeps the record of the picked cable, and what the last read said of the whole record. */
export interface PassageRecord extends SavedPassageRoute {
  readonly oldestAt: number | null
  readonly unreadableLines: number | null
  readonly read: ReadCablePassages
  readonly evidence?: PassageEvidence
}

export function SavedCableLog({ passages, startOpen, channelNames, nowSec, groupNameById, utilById }:
  Pick<CableStripProps, 'channelNames' | 'nowSec' | 'groupNameById' | 'utilById'> &
    { readonly passages: PassageRecord; readonly startOpen?: boolean }) {
  const { cable } = passages
  return html`
    <${CablePassageLog}
      key=${passages.logKey}
      patchId=${passages.patchId}
      cableId=${cable.id}
      fromJack=${cable.fromJack}
      toJack=${cable.toJack}
      fromLabel=${shortJackLabel(cable.fromJack, groupNameById, utilById)}
      toLabel=${shortJackLabel(cable.toJack, groupNameById, utilById)}
      startOpen=${startOpen}
      recordOldestAt=${passages.oldestAt}
      unreadableLines=${passages.unreadableLines}
      read=${passages.read}
      evidence=${passages.evidence}
      channelNames=${channelNames}
      nowSec=${nowSec}
    />
  `
}

export interface CableStripProps {
  readonly cable: PatchbayCable
  readonly settingsRef?: Ref<HTMLDivElement>
  readonly inspector?: CableInspector
  readonly otherPatches?: OtherPatches
  /** The patch's shape cannot change. */
  readonly locked: boolean
  readonly walks: readonly PatchbayWalk[]
  readonly judges: readonly PatchbayJudge[]
  readonly tools: readonly PatchbayToolPort[]
  /** Who the approval rules know as writers, for a connector filter. */
  readonly writers: readonly string[]
  /** The kinds of tool call the approval rules name, for a tool cable's filter. */
  readonly effects: readonly string[]
  readonly toolSplit?: ReactNode
  readonly canListSlackGuests: boolean
  readonly replySettings?: ReplySettings
  /** The Keeper's Slack channels, undefined while they are not read. */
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
  readonly onPreview: () => SignalWave | null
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
        ${parsed.value && !goalFilterIds.includes(parsed.value) && html`
          <option value=${parsed.value}>${goalTitleById.get(parsed.value) ?? parsed.value}</option>
        `}
        ${goalFilterIds.map((gid) => html`
          <option key=${gid} value=${gid}>${goalTitleById.get(gid) ?? gid}</option>
        `)}
      </select>
    `}
  </label>`
}

/** Native selects truncate long names. Show the full choices together before saving. */
function SelectedGoals({ cable, gateChoices }: Pick<CableStripProps, 'cable' | 'gateChoices'>) {
  const filter = parseFilterExpr(cable.whenFilter)
  const filterId = filter.kind === 'goal' ? filter.value : ''
  const gateId = parseGateExpr(cable.gate).goalId
  if (!filterId && !gateId) return null
  const goal = (label: string, id: string) => html`
    <dt>${label}</dt><dd title=${id}>${gateChoices.goalTitleById.get(id) || id}</dd>
  `
  return html`
    <dl className="pb-cable-goals" aria-label="선택한 목표">
      ${filterId && goal(filterId === gateId ? '필터와 통과 조건의 목표' : '필터 목표', filterId)}
      ${gateId && gateId !== filterId && goal('통과 조건 목표', gateId)}
    </dl>
  `
}

interface NamedFieldProps {
  readonly title: string
  readonly description?: string
  readonly label: string
  readonly testId: string
  /** What the choice of no name says. */
  readonly none: string
  /** The cable cannot be saved without a name. */
  readonly required?: boolean
  readonly value: string | null
  /** What the patch declares to choose from. */
  readonly ids: readonly string[]
  readonly locked: boolean
  readonly onPick: (id: string | null) => void
}

/** What answers for the cable, by its id in the patch. */
function NamedField({ title, description, label, testId, none, required, value, ids, locked, onPick }: NamedFieldProps) {
  const descriptionId = useId()
  // A name the patch does not declare stays visible until the operator chooses another.
  const missing = value !== null && !ids.includes(value)
  return html`<label className=${description ? 'pb-field pb-field--explained' : 'pb-field'}>
    <span>${title}</span>
    <select
      className="pb-dsl-select"
      data-testid=${testId}
      aria-label=${label}
      aria-describedby=${description ? descriptionId : undefined}
      aria-invalid=${required === true && (value === null || missing)}
      disabled=${locked}
      value=${value ?? ''}
      onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
        const v = e.currentTarget.value
        onPick(v === '' ? null : v)
      }}
    >
      <option value="">${none}</option>
      ${ids.map((id) => html`<option key=${id} value=${id}>${id}</option>`)}
      ${missing && html`<option value=${value}>${value} (패치에 없음)</option>`}
    </select>
    ${description && html`<span id=${descriptionId} role="note">${description}</span>`}
  </label>`
}

export function CableStrip(props: CableStripProps) {
  const { cable, inspector, locked, walks, judges, groupNameById, utilById, passages, walkthroughTarget, onChange } = props
  const target = parseInJack(cable.toJack)?.target
  const internalSeat = target?.kind === 'utility' && isFusionSeat(utilById.get(target.id))
  const connector = carriesConnector(cable)
  const ownerMentions = bringsOwnerMentions(cable)
  const wakesKeeper = cableDelivery(cable)?.kind === 'keeper'
  const answersChannel = parseOutJack(cable.fromJack)?.port.kind === 'connector_answer'
  const toolCalls = judgesToolCalls(cable)
  const signature = cableSignature(cable)
  const [preview, setPreview] = useState<{
    readonly route: string
    readonly result: 'blocked' | 'dynamic' | 'open' | 'quiet'
    readonly at: number
  } | null>(null)
  const lastPreview = preview?.route === signature ? preview : null
  const previewLabels = {
    blocked: '통과 조건에서 멈춤',
    dynamic: '이 통과 조건은 실제 사건에서 확인합니다',
    open: '받는 잭까지 연결됨',
    quiet: '이 연결에 미리보기 신호가 도착하지 않았습니다',
  } as const
  const previewCable = () => {
    const state = props.onPreview()?.hops.find((entry) => entry.cableId === cable.id)?.gateState
    setPreview({ route: signature, result: state === 'closed' ? 'blocked' : state ?? 'quiet', at: props.nowSec })
  }
  const activityMeta = formatCableRecordKo(cable, props.nowSec)
  const targetAttr = (testId: string) => (walkthroughTarget === testId ? 'true' : undefined)
  const close = html`<button type="button" className="pb-icon-x" aria-label="설정 닫기" onClick=${props.onClose}>×</button>`
  const unplug = !locked && html`
    <button type="button" className="pb-btn pb-btn--sm pb-btn--danger" data-testid="pb-cable-unplug"
      onClick=${props.onUnplug}>연결 해제</button>
  `
  return html`
    <div className="pb-bar2 pb-bar2--active pb-cable-strip" data-testid="patchbay-cable-strip" ref=${props.settingsRef}
      role="region" aria-label="선택한 연결 설정" data-editing=${inspector?.kind === 'edit' ? 'true' : undefined}>
      ${inspector ? html`
        <div className="pb-cable-heading">
          <h3>${locked ? '연결 정보' : '연결 설정'}</h3>
          ${inspector.kind === 'view' && html`
            <button type="button" className="pb-btn" onClick=${inspector.edit}>이 연결 편집</button>
          `}
          ${close}
        </div>
        <dl className="pb-cable-ends">
          <dt>보냄</dt><dd title=${cable.fromJack}>${shortJackLabel(cable.fromJack, groupNameById, utilById)}</dd>
          <dt>받음</dt>
          <dd className="pb-cable-receiving">
            <span title=${cable.toJack}>${shortJackLabel(cable.toJack, groupNameById, utilById)}</span>
            ${wakesKeeper && props.otherPatches && html`
              <${OtherInputs} key=${cable.toJack} read=${props.otherPatches} jack=${cable.toJack} groups=${groupNameById} />
            `}
          </dd>
        </dl>
        ${inspector.kind === 'locked' && inspector.reason && html`<p className="pb-cable-hint">${inspector.reason}</p>`}
      ` : html`<span className="pb-route-text pb-route-text--whole" title=${`${cable.fromJack} → ${cable.toJack}`}>
        ${describeCableFlow(cable, groupNameById, utilById)}
      </span>`}
      ${activityMeta && html`
        <span className="pb-activity-meta" data-testid="pb-cable-activity">${activityMeta}</span>
      `}
      ${inspector && wakesKeeper && html`<h4>전달 시점</h4>`}
      ${wakesKeeper && html`<div className="pb-seg-group pb-wake-options" role="group" aria-label="전달 시점">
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
      ${inspector && !internalSeat && html`<h4>신호 조건</h4>`}
      ${answersChannel && html`
        <${NamedField}
          title=${WALK_CARD_TEXT.reviewer}
          label="채널 답변 검토자"
          description=${cable.review
            ? '검토자에게 답장 초안과 첨부 정보를 보냅니다. 파일 본문은 보내지 않습니다.'
            : undefined}
          testId="pb-cable-review"
          none="검토 없음"
          value=${cable.review ?? null}
          ids=${walks.map(({ id }) => id)}
          locked=${locked}
          onPick=${(review: string | null) => onChange({ review })}
        />
      `}
      ${toolCalls && html`
        <${NamedField}
          title="심판"
          label="도구 호출 심판"
          testId="pb-cable-judge"
          none="고르지 않음"
          required=${true}
          value=${cable.judge ?? null}
          ids=${judges.map(({ id }) => id)}
          locked=${locked}
          onPick=${(judge: string | null) => onChange({ judge })}
        />
        ${judges.length === 0 && html`
          <span className="pb-empty-note" data-testid="pb-cable-judge-none">「도구 호출 심판」에 먼저 추가하세요</span>
        `}
        ${props.toolSplit}
        <${ToolEffects}
          value=${cable.whenFilter}
          effects=${props.effects}
          disabled=${locked}
          onChange=${(whenFilter: string) => onChange({ whenFilter })}
        />
      `}
      ${connector && html`
        <${ConnectorFilter}
          allowMentions=${props.canListSlackGuests && parseOutJack(cable.fromJack)?.port.kind === 'connector_message'}
          replySettings=${props.replySettings}
          channels=${props.slackChannels}
          value=${cable.whenFilter}
          writers=${props.writers}
          disabled=${locked}
          onChange=${(whenFilter: string) => onChange({ whenFilter })}
        />
      `}
      ${ownerMentions && html`
        <${SlackChannelPicker}
          value=${cable.whenFilter}
          disabled=${locked}
          channels=${props.slackChannels}
          onChange=${(whenFilter: string) => onChange({ whenFilter })}
        />
      `}
      ${!internalSeat && !connector && !ownerMentions && !toolCalls && html`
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
      ${inspector && html`
        <h4>${inspector.kind === 'edit' ? '확인 및 저장' : '경로 확인'}</h4>
        ${!internalSeat && html`<${SelectedGoals} cable=${cable} gateChoices=${props.gateChoices} />`}
        <p className="pb-cable-hint">미리보기는 실제 신호를 보내지 않습니다.</p>
      `}
      <div className="pb-bar2-right">
        <button
          type="button"
          className=${inspector ? 'pb-btn pb-try-route' : 'pb-btn pb-btn--sm pb-btn--pulse'}
          data-testid="pb-cable-pulse"
          data-walkthrough-target=${targetAttr('pb-cable-pulse')}
          onClick=${previewCable}
        >
          통과 미리보기
        </button>
        ${inspector?.kind === 'edit' && html`<${SaveButton} ...${inspector.save} inInspector=${true} />`}
        ${!inspector && unplug}
        ${!inspector && close}
      </div>
      ${inspector?.kind === 'edit' && html`
        <p className="pb-cable-hint" aria-live="polite">
          ${inspector.save.disabled && !inspector.save.saving ? '저장할 변경이 없습니다.' : '다른 연결을 포함해 패치 전체의 변경 사항을 저장합니다.'}
          ${!inspector.enabled && ' 패치를 켜고 저장해야 신호가 전달됩니다.'}
        </p>
      `}
      ${lastPreview !== null && html`
        <div className="pb-cable-trial" role="status" data-result=${lastPreview.result}>
          <span>최근 미리보기 · <time>${formatDateTimeKo(lastPreview.at)}</time></span>
          <strong>${previewLabels[lastPreview.result]}</strong>
          <span>사건별 필터와 실제 전달은 통과 기록에서 확인하세요.</span>
        </div>
      `}
      ${passages !== null && html`
        <${SavedCableLog} passages=${passages}
          groupNameById=${groupNameById} utilById=${utilById} channelNames=${props.channelNames} nowSec=${props.nowSec} />
      `}
      ${inspector && unplug}
    </div>
  `
}
