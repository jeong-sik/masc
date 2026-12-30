import { useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import type { Recipe } from '../recipes/catalog'
import { CopyText } from '../recipes/guide'
import './judge-order.css'

type Answer = 'A' | 'B'
type Ballot = 'first' | 'second' | 'tie' | 'failed' | 'empty'
const orders = { ab: ['A', 'B'], ba: ['B', 'A'] } as const
type Round = keyof typeof orders
const basis = {
  same: '순서 외 조건 동일',
  different: '조건이 달라짐',
  unknown: '아직 확인하지 못함',
}
const actions = {
  none: '아직 정하지 않음',
  collect: '근거 다시 확인',
  repeat: '같은 조건으로 재평가',
  refer: '사람에게 검토 요청',
}

const basisKeys = Object.keys(basis) as (keyof typeof basis)[]
const actionKeys = Object.keys(actions) as (keyof typeof actions)[]

interface Trial {
  readonly source: 'paper' | 'input'
  readonly ab: Ballot
  readonly ba: Ballot
  readonly basis: keyof typeof basis
  readonly action: keyof typeof actions
}

// Zheng et al., Fig. 11. Record positions, not a preference for the same answer.
const paper: Trial = { source: 'paper', ab: 'first', ba: 'first', basis: 'same', action: 'none' }
const empty: Trial = { source: 'input', ab: 'empty', ba: 'empty', basis: 'unknown', action: 'none' }

function identity(round: Round, choice: Ballot): Answer | 'empty' | 'tie' | 'failed' {
  switch (choice) {
    case 'first': return orders[round][0]
    case 'second': return orders[round][1]
    default: return choice
  }
}

const resultName = { A: '답 A', B: '답 B', tie: '동점', failed: '판정 실패', empty: '미입력' }
const position = { first: '첫 번째', second: '두 번째', tie: '동점', failed: '판정 실패', empty: '미입력' }

function compare(trial: Trial) {
  const left = identity('ab', trial.ab)
  const right = identity('ba', trial.ba)
  if (trial.basis !== 'same') return { state: 'hold', title: '조건 대조 보류',
    reason: '질문, 두 답, 평가 기준과 심판이 같은지 확인하세요. 다른 차이가 있으면 순서의 영향을 분리하기 어렵습니다.' }
  if (left === 'failed' || right === 'failed') return { state: 'failed', title: '판정 실패로 비교 보류',
    reason: '실패한 쪽의 원인을 확인하세요. 동점으로 처리하면 실패가 가려집니다.' }
  if (left === 'empty' || right === 'empty') return { state: 'empty', title: '두 판정이 필요합니다',
    reason: '각 평가에서 선택된 위치를 고르세요. 한쪽 결과만으로는 비교할 수 없습니다.' }
  if (left === 'tie' && right === 'tie') return { state: 'tie', title: '두 번 모두 동점',
    reason: '두 판정 모두 특정 답을 우선하지 않았습니다. 두 답이 모두 옳다는 뜻은 아닙니다.' }
  if (left === 'tie' || right === 'tie') return { state: 'split', title: '한 번만 동점',
    reason: '두 평가가 같은 결론에 이르지 않았습니다. 어느 항목에서 차이가 났는지 확인하세요.' }
  if (left === right) return { state: 'consistent', title: `두 번 모두 답 ${left} 선택`,
    reason: '위치가 바뀌어도 고른 답은 같습니다. 답이 정확한지는 원문과 평가 기준으로 따로 확인하세요.' }
  return { state: 'changed', title: `답 ${left}에서 답 ${right}로 바뀜`,
    reason: `두 번 모두 ${position[trial.ab]} 답을 골랐습니다. 이 한 쌍만으로 심판의 일반적인 성향을 단정할 수 없습니다.` }
}

function RoundChoices({ round, choice, select }: {
  readonly round: Round
  readonly choice: Ballot
  readonly select: (pick: Ballot) => void
}) {
  const [first, second] = orders[round]
  const option = (value: Ballot, answer?: Answer) => html`
    <button type="button" className="pb-btn" aria-pressed=${choice === value}
      onClick=${() => select(value)}>
      ${answer && html`<small>${position[value]}</small>`}
      ${answer ? html`<strong>답 ${answer}</strong>` : position[value]}
    </button>`
  return html`
    <fieldset className="pc-judge-round">
      <legend>${round === 'ab' ? '1차' : '2차'} · ${first} 다음 ${second}</legend>
      <div className="pc-judge-picks">
        ${option('first', first)}${option('second', second)}${option('tie')}${option('failed')}
      </div>
    </fieldset>
  `
}

export function JudgeOrder({ reference }: { readonly reference: NonNullable<Recipe['reference']> }) {
  const [trial, set] = useState<Trial>(paper)
  const result = compare(trial)
  const revise = (patch: Partial<Pick<Trial, Round | 'basis'>>) =>
    set({ ...trial, ...patch, source: 'input', action: 'none' })
  const label = trial.source === 'paper' ? '논문 그림 11의 두 판정' : '내 실습 기록'
  const choice = (round: Round) => {
    const pick = trial[round]
    const name = resultName[identity(round, pick)]
    return pick === 'first' || pick === 'second' ? `${position[pick]} (${name})` : name
  }
  const record = [
    'MASC 강좌 65 · 모델 심판 순서 실습',
    trial.source === 'paper' ? `${label} · ${reference.url}` : '직접 입력 · 출처 미검증',
    `비교 조건 · ${basis[trial.basis]}`,
    `1차 A → B · ${choice('ab')}`,
    `2차 B → A · ${choice('ba')}`,
    `비교 결과 · ${result.title}`, result.reason,
    `내가 고른 다음 단계 · ${actions[trial.action]}`,
    '강좌 화면에서 대조했습니다. 모델 호출, 요청 발송, 업무 승인은 수행하지 않았습니다.',
  ].join('\n')
  return html`
    <section aria-label="모델 심판 순서 실습" className="pc-box pc-stack pc-judge">
      <div className="pc-actions">
        <h3>답의 순서만 바꾸면 어떻게 될까요?</h3>
        <a href=${reference.url} target="_blank" rel="noreferrer">논문 그림 11 ↗</a>
      </div>
      <p>논문 예시는 GPT-4가 일본 비즈니스 예절에 관한 두 답을 평가한 기록입니다. 두 번째 평가에서 선택을 바꿔 보세요. 모델을 호출하지 않습니다.</p>
      <div className="pc-actions">
        <button type="button" className="pb-btn" onClick=${() => set(paper)}>논문 예시 복원</button>
        <button type="button" className="pb-btn" onClick=${() => set(empty)}>비우고 직접 입력</button>
      </div>
      <label className="pc-judge-select">질문·답·기준·심판
        <select aria-label="두 평가의 비교 조건" value=${trial.basis} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
          const key = basisKeys.find(k => k === e.currentTarget.value)
          if (key && key !== trial.basis) revise({ basis: key })
        }}>
          ${basisKeys.map(key => html`<option key=${key} value=${key}>${basis[key]}</option>`)}
        </select>
      </label>
      <div className="pc-judge-grid">
        ${(['ab', 'ba'] as const).map(round => html`<${RoundChoices} key=${round} round=${round} choice=${trial[round]}
          select=${(choice: Ballot) => { if (choice !== trial[round]) revise({ [round]: choice }) }} />`)}
      </div>
      <div className="pc-judge-result" role="status" aria-label="판정 대조" aria-atomic="true"
        data-order=${result.state} data-origin=${trial.source}>
        <small>${label} · <span>1차 ${resultName[identity('ab', trial.ab)]}</span> / <span>2차 ${resultName[identity('ba', trial.ba)]}</span></small>
        <strong>${result.title}</strong>
        <p>${result.reason}</p>
      </div>
      <div className="pc-actions">
        <label className="pc-judge-select">다음 단계
          <select aria-label="다음 단계" value=${trial.action} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
            const key = actionKeys.find(k => k === e.currentTarget.value)
            if (key) set({ ...trial, action: key })
          }}>
            ${actionKeys.map(key => html`<option key=${key} value=${key}>${actions[key]}</option>`)}
          </select>
        </label>
        <${CopyText} key=${record} label="판정 기록 복사" text=${record} />
      </div>
      <small>다음 단계는 연습용입니다. 입력을 바꾸면 다시 고릅니다. 요청을 보내거나 아래 배선 문제의 진도를 바꾸지 않습니다.</small>
    </section>
  `
}
