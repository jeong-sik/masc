/** One brief, sent to a Keeper the person picks. Goals only help find a recipient. */
import { signal, type Signal } from '@preact/signals-react'
import { useEffect, useState, type ChangeEvent } from 'react'
import { readInlineData } from 'relay-runtime'
import goalRow, { type PulseGoalRow_goal$key } from '../../__generated__/PulseGoalRow_goal.graphql'
import goalList, { type PulseGoalsQuery } from '../../__generated__/PulseGoalsQuery.graphql'
import { linkedTasks } from '../../api/goal-linked-tasks'
import { INBOX_READ_TTL_MS } from '../../config/constants'
import { noticeNamesFor } from '../../core/observer-notice'
import { answerRoot, createStoreRead, useStoreRead } from '../../core/relay-store-read'
import { html } from '../../lib/html'
import { designDraftLink, entityPath, ROUTE } from '../../routes/paths'
import type { Card } from './design-answers'
import type { Board } from './design-board'
import { beginning } from './design-note'
import { admitToProject, cameIn, comesIn, guestsFor } from './design-readers'
import { ReferenceEditor, ReferencePicture, referenceOf, type Reference } from './design-reference'
import { nobodyToChoose, receipt, send, useRecipients, type RequestState, type Writing } from './design-request'
import { RevisionRequest } from './design-revision'
import { troubleIn } from './design-store'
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
const kinds = [
  { kind: 'screen', name: '새 화면' },
  { kind: 'change', name: '기존 시안 변경' },
  { kind: 'parts', name: '기본 컴포넌트' },
] as const
type Kind = typeof kinds[number]['kind']
type NewKind = Exclude<Kind, 'change'>
interface Original { readonly design: string; readonly draft: number | null }

// Switching kinds must keep each recipient, text, reference and outstanding operation together.
function opening() {
  return {
    kind: signal<Kind>('screen'),
    screen: signal<State>(blank),
    parts: signal<State>(blank),
    change: signal<Original>({ design: '', draft: null }),
  }
}
const briefs = new WeakMap<Board, Map<string | undefined, ReturnType<typeof opening>>>()

/** What somebody writes for one project stays there. */
function briefOn(board: Board, project: string | undefined) {
  const here = briefs.get(board) ?? new Map<string | undefined, ReturnType<typeof opening>>()
  briefs.set(board, here)
  const request = here.get(project) ?? opening()
  here.set(project, request)
  return request
}

export function messageOf(
  text: string,
  goal: { readonly goalId: string; readonly title: string } | undefined,
  reference: Reference | null = null,
  kind: NewKind = 'screen',
  project?: string,
): string {
  const parts = kind === 'parts'
  return [
    parts ? 'Design Studio에서 재사용할 기본 컴포넌트 견본을 새 디자인으로 만들어 주세요.'
      : 'Design Studio에서 새 디자인을 시작해 주세요.',
    project && `「${project}」 프로젝트의 디자인입니다. 먼저 design_read ${JSON.stringify({ project })}로 바탕과 부품을 읽고, 있는 것을 이어서 써 주세요.`,
    project && '새 디자인은 design_draw에 같은 project를 적어 이 프로젝트에 넣어 주세요.',
    goal && `관련 Goal — ${goal.title} (${goal.goalId})`,
    text.trim(),
    reference?.link ? `참고할 원본 — ${reference.link.href}` : '',
    reference?.image ? '첨부한 화면도 참고해 주세요.' : '',
    parts ? '색·글꼴·간격은 foundation으로 정리하고, 반복할 요소는 이름을 붙여 parts로 등록해 주세요.' : null,
    parts ? '누르거나 적는 부품은 input, select, button 같은 실제 요소로 만들어 주세요.' : null,
    parts ? '한 견본 화면에 사용 예와 요청한 상태를 보여 주세요. 다음 시안에서 재사용할 수 있게 해 주세요.'
      : '시안 수를 따로 정하지 않았다면 서로 다른 시안 두 개를 만들어 주세요.',
    '어디에 쓸지, 이번에 무엇을 고르려는지 이 글로 알 수 없으면 그리기 전에 먼저 물어 주세요.',
    '보드에 올려 제가 고르게 해 주세요. 기존 디자인과 제품 코드는 그대로 두고 내보내지 마세요.',
  ].filter(Boolean).join('\n')
}

/** What the new design belongs to. */
interface Into {
  readonly project: string
  /** Who came into all that was there, as last read. */
  readonly keepers: readonly string[]
  /** Who is sure to do so now: nobody while it could not be read again. Anybody else is let in first. */
  readonly inside: readonly string[]
}

interface StartProps {
  readonly board: Board
  /** Those that somebody can go on from, and whose Keepers stand first. */
  readonly designs: readonly Card[]
  readonly into?: Into
}

// An option is one line.
const NOTE_IN_A_LIST = 40

function ChangeDraft({ board, designs, choice }: StartProps & { choice: Signal<Original> }) {
  const { design, draft } = choice.value
  const card = designs.find(row => row.design === design)
  const name = card?.design
  useEffect(() => name === undefined ? undefined : board.store.watchDesign(name), [board.store, name])
  const reading = name === undefined ? undefined : board.store.design(name).value
  const error = reading && troubleIn(reading)
  const loaded = reading?.kind === 'known' && !error ? reading.value : undefined
  const selected = loaded?.drafts.find(row => row.n === draft)
  return html`
    <div className="db-start-choices">
      <label>디자인
        <select value=${name ?? ''} onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => {
          choice.value = { design: currentTarget.value, draft: null }
        }}>
          <option value="">디자인 선택</option>
          ${designs.map(row => html`<option key=${row.design} value=${row.design}>${row.design} · ${row.brief}</option>`)}
        </select>
      </label>
      <label>기준 시안
        <select value=${selected?.n ?? ''} disabled=${!loaded}
          onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => {
            const chosen = loaded?.drafts.find(row => String(row.n) === currentTarget.value)
            choice.value = { design, draft: chosen?.n ?? null }
          }}>
          <option value="">시안 선택</option>
          ${loaded?.drafts.map(row => html`<option key=${row.n} value=${row.n}>시안 ${row.n}${row.note && ' · ' + beginning(row.note, NOTE_IN_A_LIST)}</option>`)}
        </select>
      </label>
    </div>
    ${!designs.length && html`<p>먼저 새 화면이나 기본 컴포넌트를 요청해 주세요.</p>`}
    ${reading?.kind === 'unread' && html`<p role="status">시안을 읽고 있습니다.</p>`}
    ${error && html`<p><span role="alert">${error}</span> <button type="button" onClick=${board.refresh}>다시 읽기</button></p>`}
    ${loaded && selected && html`
      <a href=${'#' + designDraftLink(board.installationId, design, selected.n)}>시안 ${selected.n} 보기</a>
      <${RevisionRequest} board=${board} design=${loaded} draft=${selected.n} reference=${referenceOf(board, design).value} />`}
  `
}

export function DesignStart({ board, designs, into }: StartProps) {
  const opened = briefOn(board, into?.project)
  const kind = opened.kind.value
  return html`
    <section className="db-start" aria-label="새 디자인 요청">
      <div className="db-brief-kinds" role="group" aria-label="요청 종류">
        ${kinds.map(item => html`
          <button key=${item.kind} type="button" aria-pressed=${item.kind === kind}
            onClick=${() => { opened.kind.value = item.kind }}>${item.name}</button>`)}
      </div>
      ${kind === 'change'
        ? html`<${ChangeDraft} board=${board} designs=${designs} choice=${opened.change} />`
        : html`<${NewDesign} key=${kind} board=${board} kind=${kind} request=${opened[kind]} owners=${designs.map(row => row.owner)} into=${into} />`}
    </section>`
}

function NewDesign({ board, kind, request, owners, into }: {
  board: Board; kind: NewKind; request: Signal<State>; owners: readonly string[]; into: Into | undefined
}) {
  const state = request.value
  const recipients = useRecipients()
  const { choices, loading, unavailable } = useGoalChoices()
  const [editingReference, setEditingReference] = useState(false)
  const came = into && cameIn(state, into.inside, 'project')
  if (state.kind !== 'writing') return html`${receipt(request, state, blank, recipients.people)}${came}`

  // A new design goes on from what the project has, so whoever draws it has to be able to read that.
  // A personal Keeper is never let in from here, so it can be asked only where it came in already.
  const people = into
    ? [...recipients.people.filter(({ name }) => into.keepers.includes(name)), ...guestsFor(recipients.people, into.keepers)]
    : recipients.people

  const goal = choices.find(row => row.goalId === state.goalId)
  const missing = state.goalId !== '' && !goal
  const tasks = goal && linkedTasks(goal.linkedTaskSummary)
  const names = !unavailable && tasks?.kind === 'counted' ? tasks.keeper_names : null
  const linked = new Set(names)
  const unknown = goal !== undefined && names === null
  const drawn = new Set(owners)
  const everyone = people.slice().sort((a, b) => Number(drawn.has(b.name)) - Number(drawn.has(a.name))
    || a.name.localeCompare(b.name, 'ko'))
  const options = (title: string, members: typeof everyone) => members.length > 0 && html`
    <optgroup label=${title}>${members.map(({ name, group }) => html`
      <option key=${name} value=${name}>${group ? `${name} · ${group}` : name}</option>`)}</optgroup>`
  const keeper = people.find(p => p.name === state.keeper)
  const guest = into && guestsFor(people, into.inside).find(({ name }) => name === keeper?.name)?.name
  const ready = keeper !== undefined && state.text.trim() !== '' && !missing
  const write = (change: Partial<Pick<Brief, 'keeper' | 'goalId' | 'text' | 'reference'>>) => {
    if (request.peek() === state) request.value = { ...state, error: undefined, ...change }
  }

  return html`
      <label>${kind === 'parts' ? '어떤 컴포넌트가 필요한가요?' : '어떤 화면이 필요한가요?'}
        <textarea className="db-words" rows="3" autoFocus value=${state.text}
          placeholder=${kind === 'parts' ? '예) 설정 화면에 쓸 입력 칸과 드롭다운의 기본·눌림·오류 상태'
            : '예) 오늘 경기의 장소와 중계 링크를 한눈에 볼 수 있는 모바일 화면'}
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
            ${options(`이 ${into ? '프로젝트' : '보드'}에서 시안을 만든 Keeper`, everyone.filter(k => !linked.has(k.name) && drawn.has(k.name)))}
            ${options(unknown ? '선택 가능한 Keeper' : '다른 Keeper', everyone.filter(k => !linked.has(k.name) && !drawn.has(k.name)))}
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
        <p><span role="alert">Goal을 확인하지 못했습니다. Goal 없이 요청할 수 있습니다.</span>
          <button type="button" onClick=${() => { void goalsRead.refresh('manual') }}>Goal 다시 읽기</button>
        </p>`}
      ${!loading && !unavailable && unknown && html`
        <p><span role="status">이 Goal의 작업에 참여한 Keeper를 확인하지 못했습니다. 받는 Keeper를 직접 고를 수 있습니다.</span>
          <button type="button" onClick=${() => { void goalsRead.refresh('manual') }}>Goal 다시 읽기</button>
        </p>`}
      ${goal && html`<a href=${`#${entityPath(ROUTE.workGoals, goal.goalId)}`}>Goal 보기 · ${goal.title}</a>`}
      ${nobodyToChoose({ ...recipients, people }) ?? (state.keeper && !keeper && html`<p role="alert">받는 Keeper를 다시 선택해 주세요.</p>`)}
      ${guest !== undefined && comesIn(guest, 'project')}
      ${came}
      ${state.error && html`<p role="alert">${state.error}</p>`}
      <div className="db-start-send">
        <p>${kind === 'parts' ? '색·글꼴·간격과 사용 예를 한 화면에 요청해요.' : '따로 정하지 않으면 시안 두 개를 요청해요.'}</p>
        <button type="button" className="db-key" disabled=${!ready} onClick=${() => {
          if (ready) {
            setEditingReference(false)
            const message = messageOf(state.text, goal, state.reference, kind, into?.project)
            void send(request, state, keeper.name, message, state.reference?.image?.file, {
              guest: into && guest !== undefined ? { name: guest, admit: () => admitToProject(board, into.project, guest) } : null,
            })
          }
        }}>요청 보내기</button>
      </div>
    `
}
