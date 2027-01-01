import { useState, type ChangeEvent, type FormEvent } from 'react'
import { html } from '../../../../lib/html'
import type { Result } from '../../../../lib/result'
import type { Recipe } from '../../recipes/catalog'
import {
  appendFact, assessedQuality, enroll, origins, qualities, stages, startStudy,
  type Arm, type Entry, type Fact, type Origin, type Plan, type Study,
} from './ledger'

type Write = (result: Result<Study, string>) => void
type Submit = FormEvent<HTMLFormElement>
type Pick = ChangeEvent<HTMLSelectElement>
function read(event: Submit) {
  event.preventDefault()
  const fields = new FormData(event.currentTarget)
  return (name: string) => String(fields.get(name) ?? '').trim()
}

function choices<T extends string>(options: Record<T, string>) {
  return (Object.keys(options) as T[]).map(key =>
    html`<option key=${key} value=${key}>${options[key]}</option>`)
}

export function PlanForm({ recipe, write, reading }: { recipe: Recipe; write: Write; reading: boolean }) {
  const example = recipe.measure
  const [design, select] = useState<Plan['design']>(example?.design ?? 'random')
  const submit = (e: Submit) => {
    const field = read(e)
    const prefer = field('prefer')
    if (prefer !== 'lower' && prefer !== 'higher') return
    write(startStudy(recipe.id, {
      population: field('population'), design, prefer, baseline: field('baseline'), candidate: field('candidate'),
      metric: field('metric'), unit: field('unit'), differenceUnit: field('differenceUnit') || field('unit'),
      horizon: field('horizon'),
      safeguard: field('safeguard'), costUnit: field('costUnit'),
    }))
  }
  return html`
    <form className="pc-box pc-stack" aria-label="비교 계획" onSubmit=${submit}>
      <h3>측정 기준 정하기</h3>
      <div className="pc-actions">
        <button className="pb-btn" type="button" aria-pressed=${design === 'random'}
          onClick=${() => select('random')}>사전 무작위 배정</button>
        <button className="pb-btn" type="button" aria-pressed=${design === 'observed'}
          onClick=${() => select('observed')}>과거 기록 비교</button>
      </div>
      <p>${design === 'random'
        ? '결과를 보기 전에 등록하세요. 업무마다 두 집단 중 하나를 같은 확률로 뽑습니다. 실제 배선과 필수 검토는 그대로입니다.'
        : '이미 관찰한 집단을 직접 고릅니다. 비교 대상에도 같은 지원이 있었을 수 있습니다.'}</p>
      <label>포함할 업무와 단위<input name="population" required defaultValue=${example?.population ?? recipe.when} /></label>
      <div className="pc-controls">
        <label>기준 집단<input name="baseline" required defaultValue=${example?.baseline ?? '기존 절차'} /></label>
        <label>비교 집단<input name="candidate" required defaultValue=${example?.candidate ?? '추가 지원'} /></label>
      </div>
      <div className="pc-controls">
        <label>측정 항목<input name="metric" required defaultValue=${example?.metric ?? '사람이 직접 처리한 시간'} /></label>
        <label>측정 단위<input name="unit" required defaultValue=${example?.unit ?? '분'} /></label>
        <label>차이 단위<input name="differenceUnit" defaultValue=${example?.differenceUnit ?? ''} placeholder="같으면 비우기" /></label>
        <label>개선 방향<select name="prefer" defaultValue=${example?.prefer ?? 'lower'}>
          <option value="lower">낮을수록 좋음</option><option value="higher">높을수록 좋음</option>
        </select></label>
      </div>
      <label>관찰 기간<input name="horizon" required defaultValue=${example?.horizon ?? ''} placeholder="언제부터 언제까지 같은 조건으로 관찰하나요?" /></label>
      <label>함께 확인할 품질 문제<input name="safeguard" required defaultValue=${example?.safeguard ?? ''} placeholder="시간을 줄여도 발생하면 안 되는 문제" /></label>
      <label>비용 단위<input name="costUnit" required defaultValue="원" /></label>
      <small>등록 후 비교 기준과 업무별 배정은 유지합니다. 비용을 모를 때는 금액을 비워 두세요.</small>
      <button className="pb-btn pb-btn--primary" disabled=${reading} type="submit">비교 시작</button>
    </form>
  `
}

export function Register({ study, write, selected }: { study: Study; write: Write; selected: (row: Entry) => void }) {
  const { plan } = study
  const submit = (e: Submit) => {
    const field = read(e)
    const arm = field('arm')
    const origin = field('origin')
    if (origin !== 'live' && origin !== 'practice' && origin !== 'unknown') return
    const picked: Arm | null = arm === 'baseline' || arm === 'candidate' ? arm : null
    const result = enroll(study, field('id'), origin, picked)
    write(result)
    if (!result.ok) return
    e.currentTarget.reset()
    selected(result.value.entries.at(-1)!)
  }
  return html`
    <form className="pc-stack" aria-label="업무 등록" onSubmit=${submit}>
      <div className="pc-controls">
        <label>업무 ID<input name="id" required autoComplete="off" placeholder="수정해도 같은 ID 사용" /></label>
        <label>입력 구분<select name="origin" defaultValue="" required>
          <option value="" disabled>구분 선택</option>${choices<Origin>(origins)}
        </select></label>
        ${plan.design === 'observed' && html`<label>관찰한 집단<select name="arm" required defaultValue="">
          <option value="" disabled>집단 선택</option><option value="baseline">${plan.baseline}</option>
          <option value="candidate">${plan.candidate}</option>
        </select></label>`}
      </div>
      <button type="submit" className="pb-btn">${plan.design === 'random' ? '등록하고 배정' : '업무 등록'}</button>
    </form>
  `
}

export function Evidence({ study, row, write }: { study: Study; row: Entry; write: Write }) {
  const [state, select] = useState<Fact['state'] | ''>('')
  const latest = row.history.at(-1)
  const done = state === 'accepted' || state === 'declined' || state === 'assessed'
  const submit = (e: Submit) => {
    const field = read(e)
    if (!state) return
    const numeric = (key: string) => field(key) ? Number(field(key)) : null
    const fact = { at: new Date().toISOString(), revision: field('revision'), evidence: field('evidence'), cost: numeric('cost') }
    const quality = field('quality')
    if (state === 'accepted' || state === 'declined' || state === 'assessed') {
      if (quality !== 'clear' && quality !== 'harm' && quality !== 'unknown') return
      write(appendFact(study, row, { ...fact, state, quality, value: numeric('value') }))
    } else {
      write(appendFact(study, row, { ...fact, state }))
    }
  }
  return html`
    <form className="pc-box pc-stack" aria-label="근거 기록" onSubmit=${submit}>
      <h3>${row.id} · ${study.plan[row.arm]}</h3>
      <small>${origins[row.origin]} · ${latest ? stages[latest.state] : '등록됨'} · 근거 ${row.history.length}건 · 품질 ${qualities[assessedQuality(row)]}</small>
      <div className="pc-controls">
        <label>새 상태<select name="state" required value=${state} onChange=${(e: Pick) =>
          select((Object.keys(stages) as Fact['state'][]).find(x => x === e.currentTarget.value) ?? '')}>
          <option value="" disabled>확인한 단계 선택</option>${choices(stages)}
        </select></label>
        <label>대상 판본<input name="revision" required autoComplete="off" placeholder="검토한 정확한 판본" /></label>
      </div>
      <label>근거 참조<input name="evidence" required autoComplete="off" placeholder="처리 번호 또는 원본 기록 위치" /></label>
      <div className="pc-controls">
        ${done && html`
          <label>${study.plan.metric} (${study.plan.unit})<input type="number" step="any" name="value" placeholder="미측정" /></label>
          <label>품질 확인<select name="quality" defaultValue="unknown">${choices(qualities)}</select></label>
        `}
        <label>누적 비용 (${study.plan.costUnit})<input type="number" step="any" min="0" name="cost" placeholder="미확인" /></label>
      </div>
      <small>채택 여부를 모른 채 측정을 마쳤다면 ‘기간 관찰 완료’를 고르세요. 측정값과 비용은 마지막 기록을 씁니다. 비우면 미확인으로 바뀝니다. 품질은 새로 평가할 때까지 직전 평가가 유지됩니다.</small>
      <button className="pb-btn pb-btn--primary" type="submit">근거 추가</button>
    </form>
  `
}
