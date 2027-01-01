import { useState, type SyntheticEvent } from 'react'
import type { OutputDraft, OutputOptions, WorkflowOutput } from '../../api/settings-transfer'
import { html } from '../../lib/html'
import { WorkflowDraftDock } from './workflow-draft-dock'
import { PATCH_SLUG_MAX_LEN, validatePatchSlug } from '../../lib/patchbay-slug'

interface Props {
  readonly options: OutputOptions
  readonly locked: boolean
  readonly error: string | null
  readonly create: (selection: OutputDraft) => void
  readonly close: () => void
}

export function WorkflowOutputDraft({ options: { outputs, keepers, unreadable }, locked, error, create, close }: Props) {
  const [target, setTarget] = useState<WorkflowOutput | null>(null)
  const [keeper, setKeeper] = useState('')
  const [patch, setPatch] = useState('')
  const [instructions, setInstructions] = useState('')
  const valid = validatePatchSlug(patch)
  const selection = target && keepers.includes(keeper) && valid && instructions.trim()
    ? { target, keeper, patch, instructions } : null

  return html`
    <div className="wf-compose" data-testid="workflow-output-form">
      <h4>Add-on 출력을 패치로 넘기기</h4>
      ${unreadable > 0 && html`<p className="wf-alert">소유자를 확인할 수 없는 출력 ${unreadable}개를 제외했습니다. 서버 로그에서 설치 소유권과 저장소 상태를 확인하세요.</p>`}
      ${!outputs.length ? html`<p>현재 전환할 수 있는 출력이 없습니다.</p>`
        : !keepers.length ? html`<p>실행을 맡길 수 있는 운영자 Keeper가 없습니다.</p>` : html`
        <p>실행 절차가 답할 출력을 하나 고르세요. 지금은 초안만 만듭니다.</p>
        <div className="wf-targets" role="radiogroup" aria-label="전환할 출력">
          ${outputs.map(row => html`
            <label key=${JSON.stringify([row.installation_id, row.output])}>
              <input type="radio" name="workflow-output" checked=${target === row} disabled=${locked}
                onChange=${() => setTarget(row)} />
              <span><strong>${row.installation_id} · ${row.output}</strong> · ${row.patch_only ? '패치 전용 · 모델 배정 충돌' : row.enabled ? '모델 사용 중' : '현재 꺼짐'}
                <span className="wf-schedule-id mono">run_id = ${row.run_id}</span>
              </span>
            </label>`)}
        </div>
        ${target?.patch_only && html`<p className="wf-alert">패치로만 답할 수 있어 모델 표가 요청을 막고 있습니다. 실행 절차를 연결하고 전환을 저장하면 이 표가 제거됩니다.</p>`}
        ${target && !target.patch_only && !target.enabled && html`<p className="wf-alert">지금은 꺼진 출력입니다. 배선과 전환을 저장하면 다음 요청부터 실행 절차가 답합니다.</p>`}
        <div className="wf-title wf-draft-fields">
          <label>실행 담당 Keeper
            <select value=${keeper} disabled=${locked}
              onChange=${(ev: SyntheticEvent<HTMLSelectElement>) => setKeeper(ev.currentTarget.value)}>
              <option value="">담당자 선택</option>
              ${keepers.map(name => html`<option key=${name} value=${name}>${name}</option>`)}
            </select>
          </label>
          <label>새 패치 ID
            <input type="text" value=${patch} maxLength=${PATCH_SLUG_MAX_LEN} disabled=${locked}
              aria-invalid=${!!patch && !valid} autoCapitalize="off" autoComplete="off" spellCheck=${false}
              onInput=${(ev: SyntheticEvent<HTMLInputElement>) => setPatch(ev.currentTarget.value)} />
          </label>
        </div>
        ${patch && !valid && html`<p className="wf-alert">영문 소문자나 숫자를 쓰고, 단어 사이는 하이픈 하나로 이으세요.</p>`}
        <label className="wf-instructions">실행 지시
          <textarea value=${instructions} disabled=${locked} rows=${3} autoComplete="off"
            placeholder="담당자가 요청을 처리할 기준과 답변 방법을 적으세요."
            onInput=${(ev: SyntheticEvent<HTMLTextAreaElement>) => setInstructions(ev.currentTarget.value)} />
        </label>
        <p>새 패치는 운영자 권한을 사용합니다. 담당자의 모델 설정을 따르며 도구와 기억은 사용하지 않습니다.</p>
      `}
      <${WorkflowDraftDock} action="generate-output" locked=${locked} close=${close} error=${error}
        status=${!outputs.length ? '전환할 출력 없음' : !keepers.length ? '실행 담당자 없음'
          : !target ? '출력을 고르세요' : !keeper ? '실행 담당자를 고르세요' : !valid ? '새 패치 ID를 입력하세요'
          : !instructions.trim() ? '실행 지시를 입력하세요' : `${target.installation_id} · ${target.output} → ${keeper}`}
        submit=${selection ? () => create(selection) : null} />
    </div>
  `
}
