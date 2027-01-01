import { useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { PATCH_SLUG_MAX_LEN, validatePatchSlug } from '../../lib/patchbay-slug'
import { WAKE_OPTIONS } from '../../patchbay/patchbay-model'
import type { DraftWake, WorkflowSchedule } from '../../api/settings-transfer'
import { repeatWords } from '../work/schedule-words'
import { toggled } from './toggled'

interface Props {
  readonly schedules: readonly WorkflowSchedule[]
  readonly locked: boolean
  readonly create: (patch: string, wake: DraftWake, rows: readonly WorkflowSchedule[]) => void
  readonly close: () => void
}

const modes = WAKE_OPTIONS.filter(option => option.mode !== 'STEER')

/** The server emits the cable addresses. No inference from a schedule title, id, or Keeper naming pattern. */
export function WorkflowScheduleDraft({ schedules, locked, create, close }: Props) {
  const [patch, setPatch] = useState('')
  const [query, setQuery] = useState('')
  const [wake, setWake] = useState<DraftWake>('now')
  const [selected, setSelected] = useState<ReadonlySet<string>>(new Set())
  const queue = schedules.filter(row => row.delivery === 'queue')
  const needle = query.toLowerCase().trim()
  const shown = queue.filter(row => [row.keeper, row.id, repeatWords(row.repeat) ?? ''].some(text => text.toLowerCase().includes(needle)))
  const picked = queue.filter(row => selected.has(row.id))
  const needsReply = picked.some(row => row.hasReply)
  const hidden = picked.filter(row => !shown.includes(row)).length
  const all = shown.length > 0 && shown.every(row => selected.has(row.id))
  const valid = validatePatchSlug(patch)
  const allowed = !needsReply || wake !== 'carry'

  function chooseShown() {
    const next = new Set(selected)
    for (const row of shown) {
      if (all) next.delete(row.id)
      else next.add(row.id)
    }
    setSelected(next)
  }

  return html`
    <div className="wf-compose" data-testid="workflow-composer">
      <div className="wf-title">
        <h4>반복 예약으로 배선 만들기</h4>
        <button type="button" className="btn-ghost" onClick=${close} disabled=${locked}>닫기</button>
      </div>
      <p>대기열로 직접 보내는 예약 ${queue.length}개 · 이미 연결된 예약 ${schedules.length - queue.length}개</p>
      ${queue.length === 0 ? html`<p>옮길 수 있는 반복 예약이 없습니다.</p>` : html`
        <input type="search" value=${query} placeholder="Keeper, 예약 ID, 반복 시각 검색" aria-label="예약 검색" disabled=${locked}
          onInput=${(event: SyntheticEvent<HTMLInputElement>) => setQuery(event.currentTarget.value)} />
        <div className="wf-title">
          <label><input type="checkbox" checked=${all} onChange=${chooseShown} disabled=${locked || !shown.length} />
            보이는 ${shown.length}개 선택</label>
          <span role="status">${picked.length}개 선택${hidden > 0 && ` · 검색 밖 ${hidden}개 포함`}</span>
        </div>
        <div className="wf-targets" role="group" aria-label="배선할 반복 예약">
          ${!shown.length && html`<p>일치하는 예약이 없습니다.</p>`}
          ${shown.map(row => html`
            <label key=${row.id}>
              <input type="checkbox" value=${row.id} checked=${selected.has(row.id)}
                onChange=${() => setSelected(before => toggled(before, row.id))} disabled=${locked} />
              <span><strong>${row.keeper}</strong> · ${repeatWords(row.repeat)}
                ${row.hasReply && ' · 원래 대화에 답장'}${row.urgency !== null && ` · 긴급도 ${row.urgency}`}
                <span className="wf-schedule-id mono">${row.id}</span>
              </span>
            </label>`)}
        </div>
        <div className="wf-title wf-draft-fields">
          <label>새 패치 ID
            <input type="text" placeholder="예) morning-report" maxLength=${PATCH_SLUG_MAX_LEN}
              autoCapitalize="off" autoComplete="off" spellCheck=${false} value=${patch} disabled=${locked}
              aria-invalid=${!!patch && !valid}
              onInput=${(event: SyntheticEvent<HTMLInputElement>) => setPatch(event.currentTarget.value)} />
          </label>
          <label>전달 시점
            <select value=${wake} disabled=${locked} onChange=${(event: SyntheticEvent<HTMLSelectElement>) => {
              const mode = modes.find(m => m.toml === event.currentTarget.value)
              if (mode) setWake(mode.toml)
            }}>
              ${modes.map(m => html`<option key=${m.toml} value=${m.toml}
                disabled=${needsReply && m.mode === 'CARRY'}>${m.label}</option>`)}
            </select>
          </label>
        </div>
        ${patch && !valid && html`<p className="wf-alert">영문 소문자나 숫자를 쓰고, 단어 사이는 하이픈 하나로 이으세요.</p>`}
        ${needsReply && html`<p className=${allowed ? 'wf-sub' : 'wf-alert'}>원래 대화에 답할 예약은 즉시 깨움 또는 주기마다 모아서를 선택하세요.</p>`}
        <p>선택한 예약과 새 패치만 편집기에 넣습니다. 비교한 뒤 저장할 때까지 서버는 바뀌지 않습니다.</p>
        <div className="wf-actions">
          <button type="button" className="btn-primary" data-testid="workflow-generate"
            disabled=${locked || !picked.length || !valid || !allowed}
            onClick=${() => create(patch, wake, picked)}>TOML 초안 만들기</button>
        </div>
      `}
    </div>
  `
}
