/** The dialog that applies a preset: what it saves, whom it seats in which group, and what went wrong. */

import type { SyntheticEvent } from 'react'
import { useBackdropPress } from '../../lib/backdrop-press'
import { useDialogWhileMounted } from './patchbay-dialog'
import { useFocusScope } from '../../lib/use-focus-scope'
import { html } from '../../lib/html'
import { approvalSummary } from './patchbay-approval-rules'
import { FoldedDiagram, RackDiagram } from './patchbay-diagram-view'
import { effectFilterLabel } from '../../patchbay/patchbay-effect-filter'
import type { MemberQualification } from './patchbay-group-qualification'
import { humanGateLabel, judgesToolCalls, renderPatchToml, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type { PresetApplication, PresetPlan, PresetSheetState } from './patchbay-preset-apply'
import { PresetRoles } from './patchbay-preset-roles'
import type { PatchbayPreset } from './patchbay-presets'
import { archetypeBadge, KEEPER_WITHOUT_PROFILE_NOTE, templateTile } from './patchbay-rack-helpers'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'

export interface PresetSheetProps {
  readonly preset: PatchbayPreset
  readonly sheet: PresetSheetState
  readonly plan: PresetPlan
  readonly application: PresetApplication
  readonly saving: boolean
  readonly isAdmin: boolean
  /** The patch on the rack was edited after the server laid it out. */
  readonly draftEdited: boolean
  readonly viewDraft: PatchbayTransport['viewDraft']
  readonly groupNameById: ReadonlyMap<string, string>
  readonly qualificationOf: (required: readonly string[], keeperName: string) => MemberQualification
  /** Where the focus goes once the sheet is gone. Success replaces the preview, the button that opened it included. */
  readonly focusAfter: () => HTMLElement | null
}

/** Asks what to do with the saved patch that has the preset's id. */
function ConflictChoice({ plan, sheet, presetId, saving }:
  { plan: PresetPlan; sheet: PresetSheetState; presetId: string; saving: boolean }) {
  return html`
    <div
      className="pb-sheet-conflict"
      role="radiogroup"
      aria-label="기존 패치 ID 충돌 해결"
      data-testid="pb-preset-conflict-box"
    >
      <p className="pb-sheet-conflict-title">
        이미 저장된 '${presetId}' 패치가 있습니다.
      </p>
      <div className="pb-conflict-options">
        <label className="pb-conflict-opt" data-selected=${sheet.mode === 'new' ? 'true' : 'false'}>
          <input
            type="radio"
            name="pb-preset-conflict-mode"
            value="new"
            data-testid="pb-preset-mode-new"
            checked=${sheet.mode === 'new'}
            disabled=${saving}
            onChange=${() => sheet.setMode('new')}
          />
          <span className="pb-conflict-copy">
            <span className="pb-conflict-label">
              새 패치 ID로 꺼진 사본 저장 (<code className="mono">${plan.copyId}</code>)
            </span>
            <span className="pb-conflict-hint">
              사본은 꺼진 채로 저장됩니다. 기존 패치의 승인 규칙과 심판은 사본으로 옮기지 않습니다.
            </span>
          </span>
        </label>
        <label className="pb-conflict-opt" data-selected=${sheet.mode === 'overwrite' ? 'true' : 'false'}>
          <input
            type="radio"
            name="pb-preset-conflict-mode"
            value="overwrite"
            data-testid="pb-preset-mode-overwrite"
            checked=${sheet.mode === 'overwrite'}
            disabled=${saving}
            onChange=${() => sheet.setMode('overwrite')}
          />
          <span className="pb-conflict-copy">
            <span className="pb-conflict-label">
              기존 패치(<code className="mono">${presetId}</code>) 덮어쓰기
            </span>
            <span className="pb-conflict-hint">
              기존 승인 규칙에 프리셋의 규칙을 추가합니다. 심판은 ID가 같을 때만,
              도구 호출 케이블은 Keeper가 같을 때만 교체합니다. 나머지 설정은 프리셋으로 바꿉니다.
            </span>
          </span>
        </label>
      </div>
    </div>
  `
}

/** The approval rules the save writes: the replaced patch's own, then the preset's. */
function SavedRules({ patch, keptCount }: { patch: PatchbayPatch; keptCount: number }) {
  const rules = patch.outsideText ?? []
  return html`
    <section className="pb-sheet-conflict" aria-label="저장할 승인 규칙" data-testid="pb-preset-approval">
      <p className="pb-sheet-conflict-title">저장할 승인 규칙 ${rules.length}개</p>
      ${rules.map((rule, i) => html`
        <span key=${i} className="pb-conflict-label">
          ${i < keptCount ? '기존' : '프리셋'} · ${approvalSummary(rule)}
        </span>
      `)}
      ${!patch.enabled && html`
        <strong role="status">${keptCount > 0
          ? '꺼진 상태로 덮어씁니다. 이 패치를 다시 켤 때까지 기존 승인 규칙도 적용되지 않습니다.'
          : '꺼진 상태로 저장합니다. 이 패치를 켜야 승인 규칙이 적용됩니다.'}</strong>
      `}
    </section>
  `
}

export function PresetSheet(props: PresetSheetProps) {
  const { preset, sheet, plan, application, saving, isAdmin } = props
  const { outputs, outputBlocked, roster, groupReadBlocked, apply } = application
  const { panelRef, close } = sheet
  const { patch } = plan
  const bindsOutputs = preset.outputBinding !== null
  const bindsGoals = plan.goalSlots.size > 0
  const waitingForGoal = Array.from(plan.goalSlots.values()).some(id => !id)

  const dialogRef = useDialogWhileMounted(props.focusAfter)
  const backdrop = useBackdropPress(close)
  useFocusScope({ containerRef: panelRef, active: true, initialFocus: 'container', restoreFocus: false })

  return html`
    <dialog
      ref=${dialogRef}
      className="pb-sheet-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="프리셋 적용 및 Keeper 배정"
      onCancel=${(e: SyntheticEvent) => {
        e.preventDefault()
        close()
      }}
      ...${backdrop}
    >
      <div
        ref=${panelRef}
        className="pb-role-sheet"
        data-testid="pb-preset-sheet"
        tabIndex=${-1}
      >
        <header className="pb-sheet-head">
          <div className="pb-sheet-head-lead">
            ${templateTile(preset.patch, 'flagship')}
            <div>
              <div className="pb-sheet-title-row">
                <h2 className="pb-sheet-title">${preset.shortLabel} 적용</h2>
                ${groupReadBlocked || (roster && roster.groups.length)
                  ? html`
                      <span className="pb-pop-badge">
                        ${groupReadBlocked
                          ? '그룹 확인 필요'
                          : roster && roster.creating.length ? `그룹 ${roster.creating.length}개 생성` : '기존 그룹 사용'}
                      </span>
                    `
                  : archetypeBadge(preset.patch)}
              </div>
              ${!isAdmin && html`<p className="pb-sheet-sub">${bindsOutputs
                ? '설치의 출력을 연결하려면 관리자 권한이 필요합니다.'
                : '운영자만 그룹과 배정을 바꿀 수 있어 패치만 저장합니다.'}</p>`}
            </div>
          </div>
          <button
            type="button"
            className="pb-icon-x"
            disabled=${saving}
            aria-label="닫기"
            onClick=${close}
          >×</button>
        </header>

        <${FoldedDiagram}
          name=${preset.shortLabel}
          className="pb-sheet-diagram"
          testId="pb-preset-diagram"
          draw=${() => patch === null ? html`
            <p className="pb-diagram-note" role="status">${waitingForGoal
              ? '목표를 고르면 그 목표에 연결된 경로가 보입니다.'
              : outputs?.stale ? '설치 상태를 다시 읽으면 그림이 보입니다.'
              : '설치와 출력 연결을 고르면 그림이 보입니다.'}</p>
          ` : html`
            <${RackDiagram}
              key=${bindsOutputs || bindsGoals ? renderPatchToml(patch) : patch.id}
              patch=${patch}
              edited=${bindsOutputs || bindsGoals || plan.savesCopy || plan.keptToolCables.length > 0 || props.draftEdited}
              viewDraft=${props.viewDraft}
              groupNameById=${new Map([
                ...preset.groups.map((g): [string, string] => [g.id, g.name]),
                ...props.groupNameById,
              ])}
            />
          `}
        />

        ${plan.copyOnly !== null && html`
          <p className="pb-sheet-conflict">
            ${plan.copyOnly === 'held-draft'
              ? `편집 중인 패치를 유지하고 꺼진 사본(${plan.copyId})을 저장합니다.`
              : plan.copyOnly === 'unlisted'
              ? `목록에서 원본을 찾을 수 없어 꺼진 사본(${plan.copyId})을 저장합니다.`
              : `기존 패치를 덮어쓸 권한이 없어 꺼진 사본(${plan.copyId})을 저장합니다.`}
          </p>
        `}
        ${plan.target !== null && plan.copyOnly === null
          && html`<${ConflictChoice} plan=${plan} sheet=${sheet} presetId=${preset.patch.id} saving=${saving} />`}

        ${bindsGoals && html`
          <section className="pb-output-binding" aria-label="목표 연결">
            <h3>이 패치가 받을 목표</h3>
            ${Array.from(plan.goalSlots, ([slot, id]) => html`
              <label key=${slot}>
                <span>목표 · ${slot}</span>
                <select className="pb-select" value=${id} disabled=${saving || plan.goalTitles.size === 0}
                  onChange=${(event: SyntheticEvent<HTMLSelectElement>) =>
                    sheet.selectGoal(slot, event.currentTarget.value)}>
                  <option value="">목표 선택</option>
                  ${Array.from(plan.goalTitles, ([key, title]) =>
                    html`<option key=${key} value=${key}>${title} · ${key}</option>`)}
                </select>
              </label>
            `)}
            <p className="pb-sheet-sub">${plan.goalTitles.size === 0
              ? '선택 가능한 목표가 없습니다. 목표 목록과 접근 권한을 확인하세요.'
              : '같은 목표를 지정한 케이블에 함께 적용하고 꺼진 상태로 저장합니다.'}</p>
          </section>
        `}
        ${outputs?.controls}
        ${patch !== null && (patch.outsideText ?? []).length > 0
          && html`<${SavedRules} patch=${patch} keptCount=${plan.keptRules.length} />`}
        ${patch !== null && plan.replacedJudges.length > 0 && html`
          <p className="pb-sheet-conflict" role="status" data-testid="pb-preset-judges-replaced">
            ID가 같은 심판은 프리셋의 지시문과 모델 순서로 바뀝니다: ${plan.replacedJudges.map((judge) => judge.id).join(', ')}
          </p>
        `}
        ${patch !== null && plan.replacedToolCables.length > 0 && html`
          <div className="pb-sheet-conflict" role="status" data-testid="pb-preset-tool-cables-replaced">
            <p className="pb-sheet-conflict-title">바뀌는 도구 호출 케이블</p>
            ${plan.replacedToolCables.map(({ keeper, calls, gate, judge }) => html`
              <div key=${keeper} className="pb-conflict-label">
                <strong>${keeper}</strong>
                ${calls && html`<div>검토할 호출 · ${effectFilterLabel(calls.before)} → ${effectFilterLabel(calls.after)}</div>`}
                ${gate && html`<div>통과 조건 · ${humanGateLabel(gate.before, props.groupNameById)} → ${humanGateLabel(gate.after, props.groupNameById)}</div>`}
                ${judge && html`<div>심판 · ${judge.before ?? '미지정'} → ${judge.after ?? '미지정'}</div>`}
              </div>
            `)}
          </div>
        `}
        ${patch !== null && !patch.enabled && !plan.savesCopy && patch.cables.some(judgesToolCalls) && html`
          <p className="pb-sheet-conflict" role="status" data-testid="pb-preset-judges-off">
            ${plan.target === null
              ? '꺼진 상태로 저장합니다. 이 패치를 켜야 심판이 도구 호출을 판정합니다.'
              : '꺼진 상태로 덮어씁니다. 이 패치를 다시 켤 때까지 심판이 도구 호출을 판정하지 않습니다.'}
          </p>
        `}
        ${roster !== null && roster.groups.length > 0 && html`
          <${PresetRoles}
            roster=${roster}
            saving=${saving || outputBlocked}
            disabledNote=${(name: string) => application.isPersonal(name)
              ? '이 일반 패치의 신호는 개인 Keeper에게 가지 않습니다.' : KEEPER_WITHOUT_PROFILE_NOTE}
            qualificationOf=${props.qualificationOf}
            onChange=${(choices: ReadonlyMap<string, string>) => sheet.setChoices(() => choices)}
          />
        `}

        ${sheet.error !== null && html`
          <div className="pb-alert" role="alert" data-testid="pb-preset-sheet-error">
            <span>${sheet.error}</span>
          </div>
        `}

        <footer className="pb-sheet-foot">
          ${sheet.progress && html`<span className="pb-sheet-progress" role="status">${sheet.progress}</span>`}
          <div className="pb-sheet-actions">
            <button
              type="button"
              className="pb-btn"
              disabled=${saving}
              onClick=${close}
            >
              취소
            </button>
            ${roster !== null && roster.moves.length > 0 && html`
              <button
                type="button"
                className="pb-btn"
                data-testid="pb-preset-sheet-skip"
                disabled=${saving || groupReadBlocked || patch === null}
                onClick=${() => void apply(false)}
              >
                배정 없이 적용
              </button>
            `}
            <button
              type="button"
              className="pb-btn pb-btn--primary"
              data-testid="pb-preset-sheet-submit"
              disabled=${saving || groupReadBlocked || patch === null || (roster !== null && roster.invalid.length > 0)}
              onClick=${() => void apply(isAdmin)}
            >
              ${saving ? '적용 중…' : (roster !== null && roster.moves.length > 0 ? `${roster.moves.length}명 배정 후 적용` : '패치 적용')}
            </button>
          </div>
        </footer>
      </div>
    </dialog>
  `
}
