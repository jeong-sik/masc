import type { ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { DraftFrames, type ReadFrame } from './addon-workshop-frames'
import type { Change, Comparison, Evidence, Layout, Scan } from './addon-workshop-evidence'

const changes = {
  repeated: '남은 문제', new: '새 문제', found: '발견', missing: '재확인 안 됨', cleared: '같은 검사 통과',
}
const messages = {
  inspecting: '새 초안을 검사 중입니다. 아래는 마지막으로 끝난 검사입니다.',
  cancelling: '취소 결과를 확인할 때까지 작업을 멈췄습니다. 이전 결과는 참고용입니다.',
  recording: '통과한 초안의 제작 기록을 저장하고 있습니다.',
  record_unknown: '중복 기록을 막기 위해 정지했습니다. 관리자가 수정 이력을 확인해야 합니다.',
  changed: '검사 중 초안이 바뀌었습니다. 이전 결과는 새 초안에 적용되지 않습니다.',
  unavailable: '이번 검사를 마치지 못했습니다. 마지막으로 확인된 결과만 표시합니다.',
  ready: '사전 검사를 마쳤습니다. 제작 담당자가 기록하면 정식 검사가 시작됩니다.',
  edit: '표시된 화면과 조작을 확인한 뒤 같은 작업에서 다시 검사하세요.',
  history: '제작 중 확인한 결과입니다. 정식 검사와 최종 승인은 별도로 진행합니다.',
}
const priority = { repeated: 0, new: 1, found: 2, missing: 3, cleared: 4 }
const where = (c: Change) => (c.after ?? c.before)!.viewport?.replace('x', ' × ')

function Totals({ scan, label }: { scan: Scan; label: string }) {
  const { spread } = scan
  return html`
    <div className="wc-total" data-tone=${scan.ok ? 'ok' : 'warn'}>
      <div className="wc-line"><b>${label}</b><span className="ap-badge">${scan.ok ? '통과' : '수정 필요'}</span></div>
      <div className="wc-score">
        <strong>${spread ? spread.passed : scan.faults}</strong>
        ${spread ? html`<span>/ ${spread.total}</span>` : html`<span>건</span>`}
      </div>
      <small>${spread ? '배치 검사 통과' : '확인된 문제'} · 검사 ${scan.steps}종</small>
    </div>
  `
}

function Diagram({ layout, label }: { layout: Layout; label: string }) {
  const [l, t, r, b] = layout.main
  const overlap = layout.overlap
  return html`
    <figure className="wc-diagram">
      <figcaption>${label}</figcaption>
      <svg viewBox="0 0 100 100" preserveAspectRatio="none" role="img" aria-label=${label + ' 배치도'}
        style=${{ aspectRatio: layout.size.join(' / '), maxWidth: 'calc(15rem * ' + layout.size[0] + ' / ' + layout.size[1] + ')' }}>
        ${layout.furniture.map(([x, y, right, bottom], i) => html`
          <rect key=${i} className="wc-fixed" x=${x} y=${y} width=${right - x} height=${bottom - y} rx="1" />`)}
        <rect x=${l} y=${t} width=${r - l} height=${b - t} rx="1.5" className="wc-main" />
        ${layout.furniture.map(([x, y, right, bottom], i) => {
          const dx = Math.max(x, l), dy = Math.max(y, t)
          const w = Math.min(r, right) - dx, h = Math.min(b, bottom) - dy
          return w > 0 && h > 0 ? html`<rect key=${i} className="wc-overlap" x=${dx} y=${dy} width=${w} height=${h} />` : null
        })}
      </svg>
      <small>${overlap ? '최대 겹침 ' + overlap.join(' × ') + ' px' : '겹침 없음'}</small>
    </figure>
  `
}

function Actions({ finding, previous }: { finding: NonNullable<Change['before']>; previous: boolean }) {
  const { actions: items, labels } = finding
  if (!items.length) return null
  // Several faults can follow one click. Group by action identity rather than
  // button text, which can legitimately be the same on two controls.
  const grouped = new Map<string, { name: string | null; details: string[] }>()
  items.forEach((text, index) => {
    const [action = '', ...rest] = text.split(' · ')
    const name = labels?.[index] ?? null
    const row = grouped.get(action) ?? { name, details: [] as string[] }
    if (row.name !== name) row.name = null
    if (rest.length) row.details.push(rest.join(' · '))
    grouped.set(action, row)
  })
  const names = new Map<string, number>()
  for (const { name } of grouped.values()) if (name) names.set(name, (names.get(name) ?? 0) + 1)
  const controls = [...grouped].map(([action, { name, details }]) => {
    if (!name) return html`<li key=${action}><code>${action}</code><span>${details.join(' / ')}</span></li>`
    return html`<li key=${action}>
      <span className="wc-action-label">${name}</span>
      ${(names.get(name) ?? 0) > 1 && html`<code>${action}</code>`}
      ${details.length > 1 && html`<small>지적 ${details.length}건</small>`}
    </li>`
  })
  return html`<div>
    <b>${previous ? '이전 초안에서 문제가 난 조작' : '다시 확인할 조작'}</b>
    <ol className="wc-actions">${controls.slice(0, 3)}</ol>
    ${controls.length > 3 && html`<details>
      <summary>조작 ${controls.length - 3}개 더 보기</summary>
      <ol className="wc-actions">${controls.slice(3)}</ol>
    </details>`}
    ${names.size > 0 && html`<details className="wc-source">
      <summary>조작과 배치 세부 정보</summary>
      <ol className="wc-actions">${items.map((v, i) => html`<li key=${i}><code>${v}</code></li>`)}</ol>
    </details>`}
  </div>`
}

function Scene({ item, paired }: { item: Change; paired: boolean }) {
  const { change, before, after } = item
  const finding = (after ?? before)!
  const done = change === 'cleared', missing = change === 'missing'
  return html`
    <div className="wc-scene" data-tone=${done ? 'ok' : missing ? 'muted' : 'warn'}>
      <div className="wc-line">
        <strong>${where(item)} ${finding.title}</strong>
        <span className="ap-badge">${changes[change]}</span>
      </div>
      ${(before?.layout || after?.layout) && html`
        <div className="wc-pair">
          ${before?.layout && html`<${Diagram} layout=${before.layout} label="이전" />`}
          ${after?.layout && html`<${Diagram} layout=${after.layout} label=${paired ? '최근' : '첫 검사'} />`}
        </div>
        <div className="wc-legend"><span>본 그림</span><span>고정 요소</span><span>겹침</span></div>
      `}
      <p>${done ? '이전에 실패한 항목이 같은 조건에서 통과했습니다.'
        : missing ? '최근 검사에 같은 조건의 결과가 없어 해결 여부를 판단할 수 없습니다.' : finding.tip}</p>
      ${after && html`<${Actions} finding=${after} previous=${false} />`}
      ${before?.actions.length && (done || missing) ? html`<${Actions} finding=${before} previous=${true} />` : null}
      ${before?.actions.length && change === 'repeated' ? html`
        <details><summary>이전 조작과 비교</summary><${Actions} finding=${before} previous=${true} /></details>` : null}
    </div>
  `
}

function Placement({ rows }: { rows: NonNullable<Comparison['movements']> }) {
  return html`<aside className="wc-placement" aria-label="보조 그림 위치 변화">
    <strong>보조 그림 일부가 아래로 이동했습니다</strong>
    <p>본 그림 곁에 있는 보조 그림 수</p>
    <ul>
      ${rows.map(row => html`<li className="wc-line" key=${row.viewport}>
        <span>${row.viewport.replace('x', ' × ')}</span>
        <span>총 ${row.total}개 중 <b>${row.before}개 → ${row.after}개</b></span>
      </li>`)}
    </ul>
    <p>배치 검사와 별개로, 아래쪽 그림과 설명을 본 그림에 연결해 읽을 수 있는지 확인하세요.</p>
  </aside>`
}

interface Selection { selected: string | null; select: (id: string) => void; frames?: ReadFrame }
const sceneId = (c: Change) => (c.after ?? c.before)!.id

function Scenes({ report, selected, select, frames }: { report: Comparison } & Selection) {
  const items = [...report.changes].sort((a, b) => priority[a.change] - priority[b.change])
  if (!items.length) return null
  // Repeated findings can share a rule id. Preserve each occurrence as a separate selection.
  const seen = new Map<string, number>()
  const choices = items.map(c => {
    const id = sceneId(c), count = seen.get(id) ?? 0
    seen.set(id, count + 1)
    return id + '/' + count
  })
  const index = Math.max(0, selected ? choices.indexOf(selected) : -1)
  const item = items[index]!
  const viewport = (item.after ?? item.before)!.viewport
  const fixed = items.filter(c => c.change === 'cleared').length
  const unknown = items.filter(c => c.change === 'missing').length
  return html`
    <div className="wc-summary">
      <strong>수정 필요 ${report.current.faults}건</strong>
      ${report.previous && html`<span>해결 ${fixed}건</span>`}
      ${unknown > 0 && html`<span>재확인 안 됨 ${unknown}건</span>`}
    </div>
    ${items.length > 1 && html`
      <label className="wc-picker">확인할 항목
        <select value=${String(index)} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
          const next = choices[e.currentTarget.selectedIndex]
          if (next) select(next)
        }}>
          ${items.map((c, i) => html`
            <option key=${choices[i]} value=${String(i)}>${i + 1}. ${changes[c.change]} · ${where(c) ?? ''} ${(c.after ?? c.before)!.title}</option>`)}
        </select>
      </label>`}
    <${Scene} key=${choices[index]} item=${item} paired=${!!report.previous} />
    ${frames && viewport && html`<${DraftFrames} key=${"frames-" + choices[index]} report=${report} viewport=${viewport} read=${frames} />`}
  `
}

export function DraftComparison({ result, selected, select, frames }: { result: Evidence } & Selection) {
  const { scan, phase } = result
  return html`<section className="wc-section" aria-label="초안 사전 검사">
    <h4>${scan?.previous ? '수정 전후 비교' : '초안 사전 검사'}</h4>
    <p>${!scan && phase === 'inspecting' ? '첫 검사 결과가 준비되면 이곳에 표시합니다.' : messages[phase]}</p>
    ${result.owner && html`<details className="wc-owner">
      <summary>이어갈 담당자 · ${result.owner.keeper}</summary>
      <p>기존 담당자가 ${result.owner.model ? result.owner.model + ' 모델로' : '같은 모델로'} 이어갑니다.
        다른 담당자가 알림을 받았다면 관리자가 기존 담당자의 작업을 먼저 확인하세요.</p>
    </details>`}
    ${scan && html`
      <div className="wc-pair">
        ${scan.previous && html`<${Totals} label="이전 초안" scan=${scan.previous} />`}
        <${Totals} label=${scan.previous ? '최근 초안' : '첫 검사'} scan=${scan.current} />
      </div>
      ${scan.current.review_tip && html`
        <details className="wc-focus" open=${scan.current.ok}>
          <summary>이 주제에서 확인할 점</summary>
          <p>${scan.current.review_tip}</p>
        </details>`}
      ${scan.movements?.length ? html`<${Placement} rows=${scan.movements} />` : null}
      <${Scenes} key=${scan.current.source} report=${scan} frames=${frames} selected=${selected} select=${select} />
    `}
  </section>`
}
