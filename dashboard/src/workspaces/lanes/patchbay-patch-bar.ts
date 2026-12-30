/** What the header says of the patch on the rack: its head, its place in the patch list and what it is doing. */

import { useState, type Ref, type SyntheticEvent } from 'react'
import type { PopoverMenuControls } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import type { AiCover } from './patchbay-ai-cover'
import { LaneHeadPopover, LaneHeadTile } from './lane-head-tile'
import { LANE_ARCHETYPE_META, type ResolvedPatchIdentity } from './lane-identity'
import { patchOwnerLabel, patchRequiresOperatorAuthority, type LaneArchetype, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type { PatchbayPreset } from './patchbay-presets'
import { RackMenu, type OpenMenu } from './patchbay-rack-menus'
import {
  PATCH_STATUS_SEPARATOR,
  patchStatusSentence,
  patchStatusTail,
  type PatchStatusParts,
} from './patchbay-rack-status'

export function LaneHeadMenu(props: {
  readonly menu: OpenMenu
  readonly patch: PatchbayPatch
  readonly identity: ResolvedPatchIdentity
  readonly status: PatchStatusParts | null
  readonly readOnly: boolean
  readonly isAdmin: boolean
  readonly cover: AiCover
  readonly onChange: (fields: Pick<Partial<PatchbayPatch>, 'archetype' | 'cover'>) => void
}) {
  const { patch, identity, status, cover, onChange } = props
  const archetype = identity.archetype !== null ? LANE_ARCHETYPE_META[identity.archetype] : null
  return html`
    <${RackMenu}
      name="head"
      menu=${props.menu}
      triggerClassName="pb-lane-head"
      triggerTestId="pb-lane-head-btn"
      popoverClassName="lh-popover"
      popoverTestId="pb-lane-head-popover"
      role="dialog"
      ariaLabel="패치 종류 · 대표 헤드 설정"
      triggerTitle=${archetype?.label ?? '패치 종류 선택'}
      triggerData=${{ 'data-archetype': identity.archetype ?? undefined }}
      triggerLabel=${html`
        <${LaneHeadTile}
          archetype=${identity.archetype}
          seed=${patch.id}
          cover=${identity.cover}
          size="pb-flagship"
          live=${status !== null && status.enabled && status.flowingCount > 0}
          tone=${status !== null && status.blockedCount > 0 ? 'warn' : 'idle'}
        />
        ${archetype !== null && html`
          <span className="pb-lane-head-arch" data-archetype=${identity.archetype}>
            ${archetype.label}
          </span>
        `}
      `}
    >
      ${({ close }: PopoverMenuControls) => html`
        <${LaneHeadPopover}
          testId="pb-lane-head-popover"
          currentArchetype=${identity.archetype}
          currentCover=${identity.cover}
          seed=${patch.id}
          disabled=${props.readOnly}
          isAdmin=${props.isAdmin}
          aiCoverAvailable=${cover.available}
          aiQuotaExhausted=${cover.quotaExhausted}
          aiGenerating=${cover.generating}
          aiStatusNote=${cover.note}
          onGenerateAiCover=${cover.onGenerate}
          onSelectArchetype=${(next: LaneArchetype | null) => onChange({ archetype: next })}
          onSelectCover=${(next: string | null) => onChange({ cover: next })}
          onReset=${() => onChange({ archetype: null, cover: null })}
          onClose=${close}
        />
      `}
    <//>
  `
}

export interface PatchPickerProps {
  readonly pickerRef: Ref<HTMLSelectElement>
  readonly patches: readonly PatchbayPatch[]
  readonly draft: PatchbayPatch | null
  readonly isNew: boolean
  readonly unlisted: boolean
  readonly selectedId: string | null
  readonly preset: PatchbayPreset | null
  /** What each saved patch is doing, in one line. */
  readonly statusById: ReadonlyMap<string, string>
  readonly saving: boolean
  readonly onSelect: (patchId: string) => void
}

export function PatchPicker(props: PatchPickerProps) {
  const { patches, draft, isNew, selectedId, preset } = props
  const showDraft = isNew || props.unlisted
  // A new draft can have the same id as a file created in another tab.
  // An empty option value cannot name a stored file.
  const draftChoice = isNew && patches.some((p) => p.id === selectedId) ? '' : (selectedId ?? '')
  const presetChoice = preset === null ? null : { value: `__preset__:${preset.id}`, label: `${preset.shortLabel} (미리보기)` }
  // The picker is narrow; its closed face cuts a long name, so the whole name is its tooltip.
  const pickedName = presetChoice?.label ?? (draft !== null ? draft.name || draft.id : undefined)
  // Chrome on macOS closes an open list and opens it again whenever an option's text changes. The lines
  // change with the clock and with every pass, so the list keeps the ones it was opened with.
  const [openedWith, setOpenedWith] = useState<ReadonlyMap<string, string> | null>(null)
  const statusById = openedWith ?? props.statusById
  const readLines = () => setOpenedWith(props.statusById)
  return html`
    <div className="pb-select-wrap">
      <select
        className="pb-select"
        ref=${props.pickerRef}
        data-testid="patchbay-patch-select"
        aria-label="패치 선택"
        title=${pickedName}
        value=${presetChoice?.value ?? draftChoice}
        disabled=${props.saving || (patches.length === 0 && !isNew && preset === null)}
        onPointerDown=${readLines}
        onFocus=${readLines}
        onKeyDown=${readLines}
        onChange=${(e: SyntheticEvent<HTMLSelectElement>) => props.onSelect(e.currentTarget.value)}
      >
        ${presetChoice !== null && html`
          <option value=${presetChoice.value}>${presetChoice.label}</option>
        `}
        ${showDraft && preset === null && draft !== null && html`
          <option value=${draftChoice}>${draft.name || draft.id} *</option>
        `}
        ${patches.length === 0 && !showDraft && preset === null && html`
          <option value="">패치 없음</option>
        `}
        ${patches.map((p) => {
          // The patch on the rack is listed under the name the reader gave it, saved or not.
          const onRack = draft !== null && preset === null && !isNew && p.id === draft.id
          const shown = onRack ? draft : p
          // The 상태 row beside the list already says how the open patch is doing.
          const status = onRack ? undefined : statusById.get(p.id)
          // The current owner is shown in full below the picker.
          const label = onRack && p.access?.owner ? null
            : patchOwnerLabel(p.access) ?? (patchRequiresOperatorAuthority(p) ? '운영자 전용' : null)
          return html`
            <option key=${p.id} value=${p.id}>
              ${shown.name || shown.id}${label === null ? '' : ` (${label})`}${status === undefined ? '' : `${PATCH_STATUS_SEPARATOR}${status}`}
            </option>
          `
        })}
      </select>
    </div>
  `
}

export function PatchStatusLine(props: {
  readonly status: PatchStatusParts
  readonly locked: boolean
  readonly onTogglePower: () => void
  /** The engine has just recorded a pass on a cable of the patch. */
  readonly observed: boolean
  /** The rack plays a preview of the wiring. */
  readonly previewing: boolean
}) {
  const { status } = props
  return html`
    <p
      className="pb-status-line"
      data-testid="pb-status-line"
      data-blocked=${status.blockedCount > 0 ? 'true' : 'false'}
      title=${patchStatusSentence(status)}
    >
      <button
        type="button"
        role="switch"
        aria-checked=${status.enabled}
        aria-label="패치 활성화"
        aria-description="저장하면 적용됩니다."
        className="pb-btn pb-power-switch"
        data-testid="patchbay-toggle-enabled"
        data-active=${status.enabled ? 'true' : 'false'}
        disabled=${props.locked}
        title="활성화 상태는 저장하면 적용됩니다."
        onClick=${props.onTogglePower}
      >
        <span className="pb-power-track" aria-hidden="true"></span>
        <span data-testid="patchbay-power-state">${status.power}</span>
      </button>
      <span className="pb-status-detail">
        <span className="pb-status-rest">${`${PATCH_STATUS_SEPARATOR}${patchStatusTail(status)}`}</span>
        <span className="pb-activity-label" role="status" data-testid="pb-activity">
          ${props.observed && html`<strong data-activity="observed" title="엔진이 케이블로 신호를 보낸 기록입니다. Keeper의 실행 여부는 별도로 확인하세요.">통과 기록 갱신</strong>`}
          ${props.previewing && html`<strong data-activity="preview">배선 미리보기</strong>`}
        </span>
      </span>
    </p>
  `
}
