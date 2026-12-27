/** One brief, sent to a Keeper the person picks. Goals only help find a recipient. */
import { signal, type Signal } from '@preact/signals-react'
import { useState, type ChangeEvent } from 'react'
import { readInlineData } from 'relay-runtime'
import goalRow, { type PulseGoalRow_goal$key } from '../../__generated__/PulseGoalRow_goal.graphql'
import goalList, { type PulseGoalsQuery } from '../../__generated__/PulseGoalsQuery.graphql'
import { INBOX_READ_TTL_MS } from '../../config/constants'
import { noticeNamesFor } from '../../core/observer-notice'
import { answerRoot, createStoreRead, useStoreRead } from '../../core/relay-store-read'
import { html } from '../../lib/html'
import { entityPath, ROUTE } from '../../routes/paths'
import { loadKeeperRosterSource } from '../keepers/keeper-roster-read'
import type { Board } from './design-board'
import { ReferenceEditor, ReferencePicture, type Reference } from './design-reference'
import { receipt, send, useRecipients, type RequestState, type Writing } from './design-request'
import './design-start.css'

// Reuse the persisted Goal summary. Opening the board alone reads neither this nor the roster.
const goalsRead = createStoreRead<PulseGoalsQuery>({
  node: goalList, variables: {}, key: 'design-board:goals', ttlMs: INBOX_READ_TTL_MS,
  topics: ['goals', ...noticeNamesFor(['goals', 'tasks'])],
})

function useGoalChoices() {
  const opening = useStoreRead(goalsRead)
  const answer = answerRoot(goalsRead, opening)?.goals
  const choices = answer?.__typename === 'GoalsSnapshot'
    ? answer.goals.map(row => readInlineData<PulseGoalRow_goal$key>(goalRow, row))
    : []
  const loading = opening.kind === 'reading'
  const unavailable = !loading && (answer?.__typename !== 'GoalsSnapshot'
    || (opening.kind === 'readable' && opening.refreshError !== null))
  return { choices, loading, unavailable }
}

interface Brief extends Writing {
  readonly text: string
  readonly goalId: string
  readonly keeper: string
  readonly reference: Reference | null
}

type State = RequestState<Brief>
const blank: Brief = { kind: 'writing', text: '', goalId: '', keeper: '', reference: null }
const briefs = new WeakMap<Board, Signal<State>>()

function briefOn(board: Board) {
  const request = briefs.get(board) ?? signal<State>(blank)
  briefs.set(board, request)
  return request
}

export function messageOf(
  text: string,
  goal: { readonly goalId: string; readonly title: string } | undefined,
  reference: Reference | null = null,
): string {
  return [
    'Design Studio에서 새 디자인을 시작해 주세요.',
    goal && `관련 Goal — ${goal.title} (${goal.goalId})`,
    text.trim(),
    reference?.link ? `참고할 원본 — ${reference.link.href}` : '',
    reference?.image ? '첨부한 화면도 참고해 주세요.' : '',
    '시안 수를 따로 정하지 않았다면 서로 다른 시안 두 개를 만들어 주세요.',
    '보드에 올려 제가 고르게 해 주세요. 기존 디자인과 제품 코드는 그대로 두고 내보내지 마세요.',
  ].filter(Boolean).join('\n')
}

export function DesignStart({ board, owners }: { board: Board; owners: readonly string[] }) {
  const request = briefOn(board)
  const state = request.value
  const { people, roster } = useRecipients()
  const { choices, loading, unavailable } = useGoalChoices()
  const [editingReference, setEditingReference] = useState(false)
  if (state.kind !== 'writing') return html`
    <section className="db-start" aria-label="새 디자인 요청">${receipt(request, state, blank, people)}</section>`

  const goal = choices.find(row => row.goalId === state.goalId)
  const missing = state.goalId !== '' && !goal
  const linked = new Set(goal?.linkedKeeperNames)
  const drawn = new Set(owners)
  const everyone = people.slice().sort((a, b) => Number(drawn.has(b.name)) - Number(drawn.has(a.name))
    || a.name.localeCompare(b.name, 'ko'))
  const options = (title: string, members: typeof everyone) => members.length > 0 && html`
    <optgroup label=${title}>${members.map(({ name, group }) => html`
      <option key=${name} value=${name}>${group ? `${name} · ${group}` : name}</option>`)}</optgroup>`
  const keeper = people.find(p => p.name === state.keeper)
  const ready = keeper !== undefined && state.text.trim() !== '' && !missing
  const write = (change: Partial<Pick<Brief, 'keeper' | 'goalId' | 'text' | 'reference'>>) => {
    if (request.peek() === state) {
      request.value = {
        ...blank,
        text: state.text,
        keeper: state.keeper,
        goalId: state.goalId,
        reference: state.reference,
        ...change,
      }
    }
  }

  return html`
    <section className="db-start" aria-label="새 디자인 요청">
      <label>어떤 화면이 필요한가요?
        <textarea className="db-words" rows="3" autoFocus value=${state.text}
          placeholder="예) 오늘 경기의 장소와 중계 링크를 한눈에 볼 수 있는 모바일 화면"
          onInput=${({ currentTarget }: ChangeEvent<HTMLTextAreaElement>) => write({ text: currentTarget.value })}></textarea>
      </label>
      <div className="db-start-choices">
        <label>관련 Goal · 선택
          <select value=${state.goalId} onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) =>
            write({ goalId: currentTarget.value, keeper: '' })}>
            <option value="">Goal 없이 시작</option>
            ${missing && html`<option value=${state.goalId} disabled>${state.goalId} · 확인 필요</option>`}
            ${choices.map(row => html`
              <option key=${row.goalId} value=${row.goalId}>${row.title} · ${row.goalId}</option>`)}
          </select>
        </label>
        <label>받는 Keeper
          <select value=${keeper?.name ?? ''} disabled=${people.length === 0}
            onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => write({ keeper: currentTarget.value })}>
            <option value="">Keeper 선택</option>
            ${options('Goal에 연결된 작업 담당', everyone.filter(k => linked.has(k.name)))}
            ${options('이 보드에서 시안을 만든 Keeper', everyone.filter(k => !linked.has(k.name) && drawn.has(k.name)))}
            ${options('다른 Keeper', everyone.filter(k => !linked.has(k.name) && !drawn.has(k.name)))}
          </select>
        </label>
      </div>
      <div className="db-start-reference">
        <div className="db-reference-row">
          <button type="button" className="db-key db-soft" aria-expanded=${editingReference}
            onClick=${() => setEditingReference(!editingReference)}>
            ${editingReference ? '참고 화면 닫기' : state.reference ? '참고 화면 변경' : '참고 화면 붙이기'}
          </button>
          ${state.reference && !editingReference && html`
            <div className="db-start-ref-summary">
              ${state.reference.image && html`
                <span className="db-start-ref-thumb"><${ReferencePicture} image=${state.reference.image} thumbnail /></span>`}
              <span>${[state.reference.image?.file.name, state.reference.link?.host].filter(Boolean).join(' · ')}</span>
              ${state.reference.link && html`
                <a href=${state.reference.link.href} target="_blank" rel="noopener noreferrer">원본 열기</a>`}
              <button type="button" className="db-key db-soft" onClick=${() => write({ reference: null })}>참고 빼기</button>
            </div>`}
        </div>
        ${editingReference && html`
          <${ReferenceEditor}
            reference=${state.reference}
            note="이미지와 링크는 이 탭에서만 유지됩니다. 요청을 보낼 때 Keeper에게 함께 전합니다."
            onUse=${(value: Reference | null) => { setEditingReference(false); write({ reference: value }) }}
          />`}
      </div>
      ${loading && html`<p role="status">Goal을 읽고 있습니다.</p>`}
      ${!loading && (unavailable || missing) && html`
        <p role="alert">Goal을 확인하지 못했습니다. Goal 없이 요청할 수 있습니다.
          <button type="button" onClick=${() => { void goalsRead.refresh('manual') }}>Goal 다시 읽기</button>
        </p>`}
      ${goal && html`<a href=${`#${entityPath(ROUTE.workGoals, goal.goalId)}`}>Goal 보기 · ${goal.title}</a>`}
      ${roster.kind === 'loading' ? html`<p role="status">Keeper를 읽고 있습니다.</p>`
        : roster.kind !== 'value' || people.length === 0
          ? html`<p role="alert">${roster.kind === 'value' ? '대화할 수 있는 Keeper가 없습니다.' : 'Keeper 목록을 읽지 못했습니다.'}
              <button type="button" onClick=${() => { void loadKeeperRosterSource('listing', 'manual') }}>Keeper 다시 읽기</button>
            </p>`
          : state.keeper && !keeper && html`<p role="alert">받는 Keeper를 다시 선택해 주세요.</p>`}
      ${state.error && html`<p role="alert">${state.error}</p>`}
      <div className="db-start-send">
        <p>따로 정하지 않으면 시안 두 개를 요청해요.</p>
        <button type="button" className="db-key" disabled=${!ready} onClick=${() => {
          if (ready) void send(request, state, keeper.name, messageOf(state.text, goal, state.reference), state.reference?.image?.file)
        }}>요청 보내기</button>
      </div>
    </section>`
}
