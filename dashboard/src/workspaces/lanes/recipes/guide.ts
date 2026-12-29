import { useState, type MouseEvent } from 'react'
import { copyToClipboard } from '../../../components/common/copyable-code'
import { html } from '../../../lib/html'
import { events, modules, referenceKinds, steps, type Recipe } from './catalog'
import type { Ports } from './ports'

export function CopyText({ label, text }: { readonly label: string; readonly text: string }) {
  const [result, setResult] = useState<{ text: string; copied: boolean } | null>(null)
  return html`
    <button type="button" className="pb-btn" onClick=${async (e: MouseEvent<HTMLButtonElement>) => {
      const container = e.currentTarget.closest('dialog') ?? undefined
      setResult({ text, copied: await copyToClipboard(text, container) })
    }}>${label}</button>
    ${result?.text === text && html`<span role="status">${result.copied ? '복사했습니다.' : '복사하지 못했습니다.'}</span>`}
  `
}

export function instructions(recipe: Recipe) {
  return [
    recipe.title, recipe.when,
    ...recipe.steps.map(([kind, text]) => `[${steps[kind]}] ${text}`),
    `[예외] ${recipe.stop}`, `[증거] ${recipe.proof}`,
    ...recipe.parts.map(key => `${key} · ${modules[key][1]}`),
    '가능한 알림 연결만 제안하고, 필요한 모듈이나 실제 수신자를 찾지 못하면 물어보세요.',
    ...recipe.wires.map(([key, role]) => `${events[key]} → ${role}`),
    ...(recipe.reference ? [`[${referenceKinds[recipe.reference.kind]}] ${recipe.reference.source} ${recipe.reference.url}`,
      `[원문 요지] ${recipe.reference.observed}`,
      `[확인할 조건] ${recipe.reference.experiment}`] : []),
  ].join('\n')
}

export function Guide({ recipe, ports }: { readonly recipe: Recipe; readonly ports?: Ports }) {
  const ref = recipe.reference
  return html`
    <div className="pb-recipe-guide">
      <div className="pb-recipe-start"><strong>시작</strong><span>${recipe.when}</span></div>
      <ol className="pb-recipe-flow" aria-label="업무 판단 순서">
        ${recipe.steps.map(([kind, text], index) => html`
          <li key=${index} data-kind=${kind}><span>${steps[kind]}</span>${text}</li>
        `)}
      </ol>
      <div className="pb-recipe-exception"><strong>예외</strong><span>${recipe.stop}</span></div>
      <div className="pb-recipe-proof"><strong>증거</strong><span>${recipe.proof}</span></div>
      ${ports && html`<div className="pb-recipe-section">
        <h4>추천 알림</h4>
        <ul className="pb-recipe-wires">
          ${recipe.wires.map(([signal, role], i) => html`
            <li key=${i}>
              <span>${events[signal]} → <b>${role}</b></span>
              ${ports.from.has(signal) ? html`<small>출력 후보 ${ports.from.get(signal)?.length}개</small>`
                : html`<small className="pb-recipe-warn">보이는 출력 없음</small>`}
            </li>
          `)}
        </ul>
        <p>출력 있음은 현재 목록에서 같은 종류의 신호를 찾았다는 뜻입니다. 업무에 맞는 출력과 수신자를 고르세요. 알림이 업무를 자동 승인하거나 집행하지 않습니다.</p>
      </div>`}
      ${ref && html`
        <div className="pb-recipe-section">
          <h4>${referenceKinds[ref.kind]}</h4>
          <a href=${ref.url} target="_blank" rel="noreferrer noopener">${ref.source} ↗</a>
          <p>${ref.observed}</p>
          <p><b>확인할 조건</b> · ${ref.experiment}</p>
          <small>이 조합은 업무 설계 예시입니다. 해당 조직의 MASC 도입 사례를 뜻하지 않습니다.</small>
        </div>
      `}
      <div className="pb-recipe-section">
        <h4>필요한 기능</h4>
        <p>기본 기능, 별도 설정과 추가 개발이 필요한 부분을 구분했습니다.</p>
        ${recipe.parts.map(key => {
          const [axis, status, info] = modules[key]
          return html`<details key=${key}>
            <summary>${key} <span>${axis} · ${status}</span></summary><p>${info}</p>
          </details>`
        })}
      </div>
    </div>
  `
}
