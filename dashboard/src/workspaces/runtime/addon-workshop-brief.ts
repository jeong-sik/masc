import { useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { matches, type Library } from './addon-library'
import { WorkshopReference, mayRead } from './addon-workshop-reference'
import type { QuestionTarget } from './addon-workshop-request'
import { briefSchema, type Brief, type Catalog } from './addon-workshop-contract'

type Reader = NonNullable<Brief['reader']>
type Select = SyntheticEvent<HTMLSelectElement>
type Text = SyntheticEvent<HTMLInputElement | HTMLTextAreaElement>
const groupName = (id: string) => {
  switch (id) {
    case 'audience': return '독자 수준'
    case 'scope': return '설명 깊이'
    case 'math': return '수식 수준'
    default: return id
  }
}
const allChoices = (catalog: Catalog) => [...catalog.ways, ...Object.values(catalog.levels).flat()]

export function freshBrief({ revision }: Catalog): Brief {
  return { schema: briefSchema, revision, mode: 'delegate' }
}

// Keep unfinished text while editing. A blank field means the lead can choose, never a hidden prompt.
export function preparedBrief(brief: Brief): Brief {
  const { who, goal, want, presentation } = brief.reader ?? {}
  const reader: Reader = {
    ...(who?.trim() && { who: who.trim() }), ...(goal && { goal }),
    ...(want?.trim() && { want: want.trim() }), ...(presentation?.length && { presentation }),
  }
  return { schema: briefSchema, revision: brief.revision, mode: brief.mode,
    ...(Object.keys(reader).length > 0 && { reader }), ...(brief.reference && { reference: brief.reference }),
    ...(brief.note?.trim() && { note: brief.note.trim() }) }
}

export function briefProblem(brief: Brief, catalog: Catalog | null): string | null {
  if (!catalog || brief.revision !== catalog.revision) return '제작 선택지가 달라졌습니다. 바뀐 목록을 확인한 뒤 다시 선택하세요.'
  const reader = brief.reader
  const selected = reader?.presentation ?? []
  const available = allChoices(catalog)
  if ((reader?.goal && !catalog.goals.some(item => item.id === reader.goal))
    || selected.some(id => !available.some(item => item.id === id)) || new Set(selected).size !== selected.length
    || Object.values(catalog.levels).some(group => group.filter(item => selected.includes(item.id)).length > 1)) {
    return '지금 선택할 수 있는 목표와 표현 방식을 확인해 주세요.'
  }
  if (reader?.want?.trim() && !reader.goal) return '설명 목표를 선택하면 독자가 익힐 내용을 함께 보낼 수 있습니다.'
  if ((reader?.who?.length ?? 0) > catalog.limits.who || (reader?.want?.length ?? 0) > catalog.limits.want
    || (brief.note?.length ?? 0) > catalog.limits.note) return '추가 입력의 글자 수를 확인해 주세요.'
  return null
}

export function PlanReader({ reader, catalog }: { reader: Reader; catalog?: Catalog | null }) {
  const goal = catalog?.goals.find(g => g.id === reader.goal)
  const media = catalog ? allChoices(catalog).filter(c => reader.presentation?.includes(c.id)).map(c => c.name) : []
  const conditions = [reader.who, goal?.name, ...media].filter(Boolean).join(' · ')
  const check = reader.want ?? goal?.check
  return html`
    ${conditions && html`<small>${conditions}</small>`}
    ${check && html`<small>이해 확인 · ${check}</small>`}
  `
}

export function BriefSummary({ brief, catalog, library }: { brief: Brief; catalog: Catalog | null; library: Library | null }) {
  const reader = brief.reader
  const available = catalog?.revision === brief.revision ? catalog : null
  const goal = available?.goals.find(g => g.id === reader?.goal)
  const choices = available ? allChoices(available) : []
  const lines = [
    ['진행 방식', brief.mode === 'delegate' ? 'Keeper가 기획 후 제작' : '기획안을 먼저 보고 선택'],
    ['궁금한 점', reader?.stuck], ['읽는 사람', reader?.who], ['설명 목표', goal?.name ?? reader?.goal], ['독자가 설명할 것', reader?.want],
    ['그림과 난이도', reader?.presentation?.map(id => choices.find(c => c.id === id)?.name ?? id).join(' · ')],
    ['기준 작품', library?.items.find(i => i.key === brief.reference)?.title ?? brief.reference], ['추가 요청', brief.note],
    ['이해 확인', goal?.check],
  ]
  return html`<dl className="lw-brief-summary">${lines.map(([label, value]) =>
    value && html`<div key=${label}><dt>${label}</dt><dd>${value}</dd></div>`)}</dl>`
}

export function BriefEditor({ value, catalog, library, disabled, change, target }: {
  target: QuestionTarget
  value: Brief; catalog: Catalog; library: Library | null; disabled: boolean; change: (brief: Brief) => void
}) {
  const [query, setQuery] = useState('')
  const [reading, read] = useState<string | null>(null)
  const reader = value.reader ?? {}
  const selected = reader.presentation ?? []
  const goal = catalog.goals.find(g => g.id === reader.goal)
  const template = catalog.templates.find(t => t.goal === reader.goal && t.presentation.length === selected.length
    && t.presentation.every(id => selected.includes(id)))
  const choices = allChoices(catalog)
  const setReader = (next: Partial<Reader>) => change({ ...value, reader: { ...reader, ...next } })
  const choosePreset = (e: Select) => {
    const preset = catalog.templates.find(t => t.id === e.currentTarget.value)
    setReader({ goal: preset?.goal, presentation: preset?.presentation })
  }
  const toggle = (id: string) => setReader({ presentation: selected.includes(id)
    ? selected.filter(v => v !== id) : [...selected, id] })
  const results = library && query.trim() ? matches(library, query).filter(x => x.href) : []
  const reference = library?.items.find(x => x.key === value.reference)
  return html`
    <fieldset className="lw-brief" disabled=${disabled}>
      <legend>기획은 어떻게 할까요?</legend>
      <div className="lw-switch" role="group" aria-label="기획 방식">
        <button type="button" aria-pressed=${value.mode === 'delegate'}
          onClick=${() => change({ ...value, mode: 'delegate' })}>Keeper에게 맡기기</button>
        <button type="button" aria-pressed=${value.mode === 'propose'}
          onClick=${() => change({ ...value, mode: 'propose' })}>기획안 먼저 보기</button>
      </div>
      <p>${value.mode === 'delegate'
        ? '접수 담당이 기존 작품을 살펴보고 기획과 제작을 이어갑니다. 공개는 완성본을 본 뒤 결정합니다.'
        : '접수 담당이 기획안을 보냅니다. 작업실에서 관리자가 원하는 안을 고르면 제작을 시작합니다.'}</p>
      ${value.reference && html`<div className="lw-row"><span>기준 작품 · ${reference?.title ?? value.reference}</span>
        ${reference?.href && library && mayRead(target, library) && reading !== reference.key && html`
          <button type="button" className="lw-link" onClick=${() => read(reference.key)}>본문 읽기</button>`}
        <button type="button" className="lw-link" onClick=${() => { read(null); change({ ...value, reference: undefined }) }}>선택 해제</button></div>`}
      ${reading && reference?.key === reading && library && html`<${WorkshopReference} target=${target} library=${library} entry=${reading} close=${() => read(null)} />`}
      <details>
        <summary>독자·설명 목표·그림 선택 ${goal ? ' · ' + goal.name : ' · 선택 사항'}</summary>
        <div className="lw-brief-grid">
          <label className="lw-wide">누가 읽을까요?
            <input value=${reader.who ?? ''} maxLength=${catalog.limits.who} placeholder="예를 들어 처음 배우는 중학생"
              onInput=${(e: Text) => setReader({ who: e.currentTarget.value })} />
          </label>
          <label>표현 예시로 시작
            <select value=${template?.id ?? ''} onChange=${choosePreset}>
              <option value="">목표와 표현을 직접 고르기</option>
              ${catalog.templates.map(t => html`<option key=${t.id} value=${t.id}>${t.name}</option>`)}
            </select>
          </label>
          <label>설명 목표
            <select value=${reader.goal ?? ''} onChange=${(e: Select) => setReader({ goal: e.currentTarget.value })}>
              <option value="">Keeper가 제안</option>
              ${catalog.goals.map(item => html`<option key=${item.id} value=${item.id}>${item.name}</option>`)}
            </select>
          </label>
          ${goal && html`<div className="lw-wide lw-brief-example">
            <b>${goal.question}</b><p>${goal.check}</p>
          </div>`}
          ${(goal || reader.want) && html`<label className="lw-wide">읽고 나서 설명할 수 있어야 하는 것
            <input value=${reader.want ?? ''} maxLength=${catalog.limits.want} placeholder=${goal?.example}
              onInput=${(e: Text) => setReader({ want: e.currentTarget.value })} />
          </label>`}
          ${Object.entries(catalog.levels).map(([group, items]) => html`
            <label key=${group}>${groupName(group)}
              <select value=${items.find(x => selected.includes(x.id))?.id ?? ''} onChange=${(e: Select) => {
                const id = e.currentTarget.value
                const keep = selected.filter(k => !items.some(x => x.id === k))
                setReader({ presentation: id ? [...keep, id] : keep })
              }}>
                <option value="">상황에 맞게</option>
                ${items.map(x => html`<option key=${x.id} value=${x.id}>${x.name}</option>`)}
              </select>
            </label>
          `)}
          <details className="lw-wide">
            <summary>그림으로 해 볼 일 · 여러 개 선택</summary>
            <div className="lw-ways">${catalog.ways.map(item => html`
              <label key=${item.id}><input type="checkbox" checked=${selected.includes(item.id)} onChange=${() => toggle(item.id)} />${item.name}</label>
            `)}</div>
          </details>
          ${selected.length > 0 && html`<p className="lw-wide">${choices.filter(item => selected.includes(item.id)).map(item => item.name).join(' · ')}</p>`}
          ${!value.reference && library && html`<div className="lw-wide"><label>비교할 공개 작품 찾기
              <input type="search" value=${query} placeholder="제목 또는 키워드"
                onInput=${(e: Text) => setQuery(e.currentTarget.value)} /></label>
              ${query.trim() && !results.length && html`<small>목록에 일치하는 작품이 없습니다.</small>`}
              <div className="lw-references">${results.map(item => html`
                <button key=${item.key} className="lw-link" type="button"
                  onClick=${() => { setQuery(''); change({ ...value, reference: item.key }) }}>${item.title} · ${item.key}</button>
              `)}</div></div>`}
          <label className="lw-wide">특별히 살릴 점이나 기존 작품과 달라야 할 점
            <textarea rows=${3} value=${value.note ?? ''} maxLength=${catalog.limits.note}
              placeholder="한 겹씩 열어 보고, 기록으로 확인한 유래와 후대 해석을 구분해 주세요."
              onInput=${(e: Text) => change({ ...value, note: e.currentTarget.value })} />
          </label>
        </div>
      </details>
    </fieldset>
  `
}
