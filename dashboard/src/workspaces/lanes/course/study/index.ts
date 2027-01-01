import { useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../../../lib/html'
import type { Result } from '../../../../lib/result'
import { patchbayCoursePath, patchbayRecipePath, patchbayStudyPath } from '../../../../routes/paths'
import { navigate } from '../../../../routes/router'
import { recipes, type Recipe } from '../../recipes/catalog'
import { Evidence, PlanForm, Register } from './forms'
import { fileVersion, origins, stages, qualities, type Entry, type Origin, type Study } from './ledger'
import { number, Report } from './report'
import { PassageLinks, PendingPassage } from './passages'
import { current, downloadStudy, keep, readFile } from './workspace'
import './study.css'

function History({ study, row }: { study: Study; row: Entry }) {
  return html`
    <details className="pc-box ps-history">
      <summary>상태 이력 · ${row.history.length}건</summary>
      <p>등록 · ${row.registeredAt}</p>
      <ol>
        ${row.history.map((fact, i) => html`
          <li key=${i}>
            <b>${stages[fact.state]}</b> · <time dateTime=${fact.at}>${fact.at}</time>
            <p>판본 ${fact.revision} · 근거 ${fact.evidence}</p>
            ${'value' in fact && html`<p>
              ${fact.value === null ? '미측정' : number(fact.value) + ' ' + study.plan.unit}
              · ${qualities[fact.quality]}</p>`}
            <small>누적 비용 ${fact.cost === null ? '미확인' : number(fact.cost) + ' ' + study.plan.costUnit}</small>
          </li>
        `)}
      </ol>
    </details>
  `
}

function Records({ study, write, close }: {
  study: Study; write: (result: Result<Study, string>) => void; close: () => void
}) {
  const { plan, entries } = study
  const version = fileVersion(study)
  const [origin, focus] = useState<Origin>(entries[0]?.origin ?? 'live')
  const [id, pick] = useState<string>('')
  const [closing, confirm] = useState(false)
  const rows = entries.filter(item => item.origin === origin)
  const row = rows.find(item => item.id === id) ?? rows[0]
  const choose = (item: Entry) => { focus(item.origin); pick(item.id) }
  const [notice, note] = useState<{ study: Study; message: string } | null>(null)
  const panel = useRef<HTMLDivElement>(null)
  const nextField = useRef<'id' | 'state' | null>('id')
  useLayoutEffect(() => {
    if (!nextField.current) return
    panel.current?.querySelector<HTMLElement>(`[name="${nextField.current}"]`)?.focus()
    nextField.current = null
  }, [study])
  const record = (result: Result<Study, string>) => {
    if (result.ok) {
      const added = result.value.entries.length > entries.length
      const saved = added ? result.value.entries.at(-1) : result.value.entries.find(entry =>
        entry.id === row?.id && entry.origin === origin)
      if (saved) {
        nextField.current = 'state'
        const last = saved.history.at(-1)
        const action = last ? `${stages[last.state]} 근거를 추가했습니다. 총 ${saved.history.length}건` : '등록했습니다.'
        note({ study: result.value, message: `${origins[saved.origin]} · ${saved.id} · ${plan[saved.arm]} · ${action}` })
      }
    }
    write(result)
  }
  const download = () => {
    try {
      downloadStudy(study)
      note({ study, message: '내보내기를 요청했습니다. 파일이 저장됐는지 확인하세요.' })
    } catch {
      note({ study, message: '내보내지 못했습니다. 이 탭을 유지하고 다시 시도하세요.' })
    }
  }
  return html`
    <div className="pc-stack" ref=${panel}>
      <section className="pc-box pc-stack">
        <h3>${plan.design === 'random' ? '사전 무작위 배정' : '과거 기록 비교'} · ${entries.length}건 등록</h3>
        <p>${plan.population}</p>
        <small>기간 · ${plan.horizon} &nbsp; / &nbsp; 품질 · ${plan.safeguard}</small>
        <small>내보내기 형식 · ${version}${version === 'v2'
          ? ' · 신호 연결을 포함합니다. 마지막 연결을 해제하면 v1로 내보냅니다.' : ''}</small>
        <div className="pc-actions">
          <button type="button" className="pb-btn" onClick=${download}>기록 내보내기</button>
          <button type="button" className="pb-btn" aria-expanded=${closing}
            onClick=${() => confirm(open => !open)}>${closing ? '계속 작성' : '비교 닫기'}</button>
        </div>
        ${closing && html`
          <p>파일에 저장하지 않은 배정과 근거를 잃게 됩니다. 내보낸 파일은 남습니다.</p>
          <button type="button" className="pb-btn" onClick=${close}>이 탭의 비교 기록 지우기</button>
        `}
        <small role="status">${notice?.study === study ? notice.message : '비교 기록이 열렸습니다. 이 탭에서 작성할 수 있습니다.'}</small>
      </section>
      <section className="pc-box pc-stack">
        <h3>측정할 업무 추가</h3>
        <p>${plan.design === 'random'
          ? '결과를 보기 전에 등록하고 배정된 절차를 따르세요. 배정은 배선을 바꾸거나 실행하지 않습니다.'
          : '관찰한 사실에 맞게 두 집단 중 하나를 선택합니다.'}</p>
        <${Register} study=${study} write=${record} selected=${choose} />
      </section>
      <div className="pc-actions" role="group" aria-label="입력별 집계">
        ${(Object.keys(origins) as Origin[]).map(key => html`
          <button type="button" className="pb-btn" key=${key} aria-pressed=${origin === key}
            onClick=${() => { focus(key); pick('') }}>
            ${origins[key]} · ${entries.filter(item => item.origin === key).length}
          </button>`)}
      </div>
      <div className="ps-columns">
        <div className="pc-stack">
          ${row ? html`
            <label>등록한 업무<select value=${row.id} onChange=${(e: ChangeEvent<HTMLSelectElement>) => pick(e.currentTarget.value)}>
              ${rows.map(item => {
                const last = item.history.at(-1)
                return html`<option key=${item.id} value=${item.id}>${item.id} · ${plan[item.arm]} · ${last ? stages[last.state] : '등록됨'}</option>`
              })}
            </select></label>
            <${PassageLinks} key=${JSON.stringify([origin, row.id])} study=${study} row=${row} write=${write} />
            <${Evidence} key=${JSON.stringify([origin, row.id, row.history.length])} study=${study} row=${row} write=${record} />
            <${History} study=${study} row=${row} />
          ` : html`<p className="pc-box">${origins[origin]} 업무가 없습니다. 입력 구분별로 따로 집계합니다.</p>`}
        </div>
        <${Report} plan=${plan} rows=${rows} origin=${origin} />
      </div>
    </div>
  `
}

function Notebook({ recipe }: { recipe: Recipe }) {
  const item = current(recipe.id)
  const [error, warn] = useState('')
  const problem = useRef<HTMLParagraphElement>(null)
  const [reading, load] = useState(false)
  const pending = useRef<File | null>(null)
  useLayoutEffect(() => () => { pending.current = null }, [])
  useLayoutEffect(() => { if (error) problem.current?.focus() }, [error])
  function write(result: Result<Study, string> | null) {
    if (pending.current) return
    if (result && !result.ok) { warn(result.error); problem.current?.focus(); return }
    const next = result ? { study: result.value, dirty: true } : undefined
    keep(recipe.id, next)
    warn('')
  }
  const open = async (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.currentTarget.files?.[0]
    if (!file || reading) return
    e.currentTarget.value = ''
    pending.current = file
    load(true)
    const result = await readFile(file, recipe.id)
    if (pending.current !== file) return
    pending.current = null
    load(false)
    if (!result.ok) { warn(result.error); return }
    const next = { study: result.value, dirty: false }
    keep(recipe.id, next)
    warn('')
  }
  return html`
    <section className="pc-stack" aria-label="업무별 성과 비교">
      <div className="pc-overview pc-stack">
        <h2>${recipe.title}</h2>
        <p>확인할 근거 · ${recipe.proof}</p>
        <div className="pc-actions">
          <a className="pb-btn" href=${'#' + patchbayCoursePath(recipe.id)}>실습 열기</a>
          <a className="pb-btn" href=${'#' + patchbayRecipePath(recipe.id)} target="_blank" rel="noopener">실제 조합 보기 ↗</a>
        </div>
        <small>직접 기록한 값입니다. 서버 검증이나 외부 실행은 하지 않습니다. 개인 정보와 비밀 값은 입력하지 마세요.
          이 탭의 로그인 세션에서만 유지합니다. 나중에 이어가려면 JSON 파일로 내보내세요.</small>
      </div>
      ${error && html`<p role="alert" className="pc-changes" tabIndex=${-1} ref=${problem}>${error}</p>`}
      ${item ? html`<${Records} study=${item.study} write=${write} close=${() => write(null)} />` : html`
        <label className="pc-box">비교 기록 불러오기
          <input type="file" accept=".json,application/json" disabled=${reading} onChange=${open} />
          <small>${reading ? '파일을 읽고 있습니다.' : '같은 조합에서 내보낸 파일을 선택하거나 아래에서 새 비교를 시작하세요.'}</small>
        </label>
        <${PlanForm} recipe=${recipe} write=${write} reading=${reading} />
      `}
    </section>
  `
}

export function StudyPage({ id }: { id?: string }) {
  const chosen = recipes.find(r => r.id === id)
  const heading = useRef<HTMLHeadingElement>(null)
  useLayoutEffect(() => { heading.current?.focus() }, [id])
  return html`
    <section className="pb-root pb-recipes pc-course ps-study" data-testid="patchbay-course">
      <div className="pc-main pc-stack">
        <header className="pc-head">
          <h1 ref=${heading} tabIndex=${-1}>업무 성과 비교</h1>
          <a className="pb-btn" href=${'#' + patchbayCoursePath()}>‹ 강좌 목록</a>
        </header>
        <${PendingPassage} />
        <label>비교할 업무 조합
          <select value=${chosen?.id ?? ''} onChange=${(e: ChangeEvent<HTMLSelectElement>) =>
            navigate(patchbayStudyPath(e.currentTarget.value))}>
            <option disabled value="">업무를 선택하세요</option>
            ${recipes.map(r => html`<option key=${r.id} value=${r.id}>${r.id} · ${r.title}${current(r.id) ? ' · 작성 중' : ''}</option>`)}
          </select>
        </label>
        ${chosen ? html`<${Notebook} key=${chosen.id} recipe=${chosen} />`
          : id !== undefined ? html`<p role="alert">해당 조합이 없습니다. 목록에서 선택하세요.</p>`
          : html`<p>같은 업무를 두 방식으로 처리해 시간, 품질과 비용을 비교합니다. 실제 업무와 실습은 따로 집계합니다.</p>`}
      </div>
    </section>
  `
}
