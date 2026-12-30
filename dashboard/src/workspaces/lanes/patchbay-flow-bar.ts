/** The second bar of the rack: what the patch does, one chip a flow, or the cable the reader holds. */

import { Fragment, useLayoutEffect, useRef, type Ref } from 'react'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import type { CableFocus } from './patchbay-cable-focus'
import { slackChannelKeeper, type ChannelNamesForCable } from './patchbay-slack-channels'
import { effectFilterLabel } from '../../patchbay/patchbay-effect-filter'
import {
  cableFlowStateLabel,
  formatCableRecordKo,
  humanFilterLabel,
  judgesToolCalls,
  type CableFlowState,
  type FlowSummaryChip,
  type PatchbayCable,
} from '../../patchbay/patchbay-model'
import { circledIndex, VISIBLE_FLOW_CHIPS_DEFAULT } from './patchbay-rack-helpers'
import {
  chipBlockedReasons,
  chipFlowState,
  PATCH_STATUS_SEPARATOR,
  type PatchStatusInput,
} from './patchbay-rack-status'

export function ArmedBar(props: {
  readonly from: string
  /** The jack under the pointer; null while there is none. */
  readonly to: string | null
  readonly onPreview: () => void
  readonly onDrop: () => void
}) {
  return html`
    <div className="pb-bar2 pb-bar2--armed" data-testid="patchbay-armed-strip">
      <span className="pb-dot" data-state="busy" aria-hidden="true"></span>
      <span className="pb-bar-label">연결 대상 선택</span>
      <span className="pb-route-text">
        ${props.from}
        <span aria-hidden="true"> → </span>
        ${props.to ?? '받음(↓) 잭에 놓거나 클릭하세요'}
      </span>
      <div className="pb-bar2-right">
        <button
          type="button"
          className="pb-btn pb-btn--pulse"
          data-testid="pb-armed-pulse"
          onClick=${props.onPreview}
        >
          통과 미리보기
        </button>
        <button type="button" className="pb-btn" onClick=${props.onDrop}>
          취소
        </button>
      </div>
    </div>
  `
}

export interface FlowBarProps {
  readonly chips: readonly FlowSummaryChip[]
  readonly inspect?: () => void
  readonly cables: readonly PatchbayCable[]
  readonly states: ReadonlyMap<string, CableFlowState>
  readonly channelNamesFor: ChannelNamesForCable
  /** What the patch's status is read from; null with no patch on the rack. */
  readonly status: PatchStatusInput | null
  readonly nowSec: number
  readonly focus: CableFocus
  readonly showsAll: boolean
  readonly onShowAll: (all: boolean) => void
  /** The record of the cable the reader points at. */
  readonly record: string | null
  /** The way out of a preset preview, and the way to apply it; null when none is on the rack. */
  readonly preset: {
    readonly saving: boolean
    readonly applyRef: Ref<HTMLButtonElement>
    /** Null for a reader who cannot apply it now. */
    readonly onApply: (() => void) | null
    readonly onExit: () => void
  } | null
}

export function FlowBar(props: FlowBarProps) {
  const { chips, cables, states, status, focus, showsAll, record, preset } = props
  // Picking either half of a gated route identifies the same summary.
  // Only a press on the summary itself pins the complete route.
  const { selectedCableId, hoveredCableId } = focus
  const current = selectedCableId === null ? undefined : chips.find(chip => chip.cableIds.includes(selectedCableId))
  const first = showsAll ? chips : chips.slice(0, VISIBLE_FLOW_CHIPS_DEFAULT)
  // A wire can be picked on the rack while its summary is collapsed.
  // Keep the actual selection beside the settings button in that case.
  const visible = current && !first.some(chip => chip.id === current.id) ? [...first, current] : first
  const hiddenCount = chips.length - visible.length
  const opener = useRef<HTMLButtonElement>(null)
  useLayoutEffect(() => {
    // A deliberate press on a route should expose the next action, even
    // near the bottom of the phone screen. Hovering never moves the list.
    if (focus.pinnedFlowId !== null) opener.current?.scrollIntoView?.({ block: 'nearest', inline: 'nearest', behavior: 'instant' })
  }, [focus.pinnedFlowId])
  const inspect = props.inspect && html`
    <button type="button" className="pb-btn pb-btn--quiet pb-deck-open-inspector"
      ref=${opener} data-pb-cable-settings-opener="true"
      onClick=${props.inspect}>선택한 연결 보기</button>
  `
  return html`
    <div
      className=${`pb-bar2 pb-bar2--flows ${showsAll ? 'pb-bar2--expanded' : ''}`}
      data-testid="pb-flow-summary"
      role="region"
      aria-label="이 패치가 하는 일"
    >
      <span className="pb-bar-label">이 패치가 하는 일</span>
      <div className="pb-flows">
        ${chips.length === 0
          ? html`<span className="pb-empty-note">아직 연결된 케이블이 없습니다</span>`
          : visible.map((chip) => {
              const isPinned = focus.pinnedFlowId === chip.id
              const isHovered = focus.hoveredFlowId === chip.id
                || (hoveredCableId !== null && chip.cableIds.includes(hoveredCableId))
              const primaryCable = cables.find((c) => c.id === chip.primaryCableId)
              const actTip = primaryCable ? formatCableRecordKo(primaryCable, props.nowSec) : null
              const chipState = chipFlowState(chip.cableIds, states)
              const takes = primaryCable === undefined ? null
                : slackChannelKeeper(primaryCable) !== null ? humanFilterLabel(primaryCable.whenFilter, props.channelNamesFor(primaryCable))
                : judgesToolCalls(primaryCable) ? effectFilterLabel(primaryCable.whenFilter)
                : null
              const chipTip = [
                chip.detail,
                ...(takes === null ? [] : [takes]),
                ...(status === null ? [] : chipBlockedReasons(chip.cableIds, status)),
                ...(actTip ? [actTip] : []),
              ].join(PATCH_STATUS_SEPARATOR)
              return html`
                <${Fragment} key=${chip.id}>
                  <button
                    type="button"
                    className="pb-flow-btn"
                    data-testid=${`pb-flow-chip-${chip.index}`}
                    data-signal=${chip.signal}
                    data-state=${chipState}
                    data-active=${isPinned || isHovered || current?.id === chip.id ? 'true' : 'false'}
                    aria-current=${current?.id === chip.id ? 'true' : undefined}
                    aria-pressed=${isPinned}
                    title=${chipTip}
                    onMouseEnter=${() => focus.hoverFlow(chip.id)}
                    onMouseLeave=${() => focus.leaveFlow(chip.id)}
                    onClick=${() => {
                      if (isPinned) focus.selectCable(null)
                      else focus.pinFlow(chip.id, chip.primaryCableId)
                    }}
                  >
                    <span className="pb-flow-num">${circledIndex(chip.index)}</span>
                    <span className="pb-flow-text">
                      <span className="pb-flow-end">${chip.from}</span>
                      <span className="pb-flow-arrow">${' → '}</span>
                      <span className="pb-flow-end">${chip.to}</span>
                    </span>
                    ${takes !== null && html`<span className="pb-flow-channels">${takes}</span>`}
                    <span className="pb-flow-state" data-testid=${`pb-flow-chip-state-${chip.index}`}>${cableFlowStateLabel(chipState)}</span>
                  </button>
                  ${current?.id === chip.id && inspect}
                <//>
              `
            })}
        ${!current && inspect}
        ${hiddenCount > 0 && !showsAll && html`
          <button
            type="button"
            className="pb-flows-toggle"
            data-testid="pb-flows-more"
            onClick=${() => props.onShowAll(true)}
          >
            +${hiddenCount} 더보기
          </button>
        `}
        ${showsAll && chips.length > VISIBLE_FLOW_CHIPS_DEFAULT && html`
          <button
            type="button"
            className="pb-flows-toggle"
            data-testid="pb-flows-less"
            onClick=${() => props.onShowAll(false)}
          >
            접기
          </button>
        `}
      </div>
      <span
        className="pb-activity-meta pb-flow-activity"
        data-testid="pb-flow-activity"
        title=${record ?? undefined}
      >${record}</span>
      <div className="pb-bar2-right">
        ${preset !== null && html`
          ${preset.onApply !== null && html`
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--primary"
              ref=${preset.applyRef}
              data-testid="pb-preset-apply"
              aria-haspopup="dialog"
              disabled=${preset.saving}
              onKeyDown=${preventRepeatedEnter}
              onClick=${preset.onApply}
            >
              이 프리셋 적용
            </button>
          `}
          <button
            type="button"
            className="pb-btn pb-btn--sm"
            data-testid="pb-preset-exit"
            disabled=${preset.saving}
            onClick=${preset.onExit}
          >
            닫기
          </button>
        `}
      </div>
    </div>
  `
}
