import { useLayoutEffect, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import { StudyGuide } from './study-guide'
import { html } from '../../lib/html'
import { fileVersionLabel } from './study-file-versions'
import { AnswerList, AnswerNote, attemptKey, regrading, verdicts } from './study-answers'
import type { Feedback, Fraction, GradeWaits, StudyResults } from './study-results'
import './study.css'

export const ratio = ({ n, d }: Fraction) => d === 0 ? '—' : `${n} / ${d}`

// The rehearsal has no submission path. Moving on or revealing the card
// unmounts these inputs, even with just one card left in the deck.
function TryAgain({ card, prompt, canMove, onMove, reveal }: {
  card: Feedback
  prompt: (answered: boolean) => ReactElement
  canMove: boolean
  onMove: (offset: number) => void
  reveal: (answer: string) => void
}) {
  const [picked, setPicked] = useState<readonly number[]>([])
  const [words, setWords] = useState('')
  const choose = (index: number) => setPicked(current =>
    current.includes(index) ? current.filter(i => i !== index)
      : card.mode === 'single' ? [index] : [...current, index])
  const answer = card.mode === 'written' ? words.trim()
    : card.choices.filter((_, i) => picked.includes(i)).join(' · ')
  return html`
    ${prompt(answer !== '')}
    ${card.mode === 'written' ? html`
      <label>연습 답
        <textarea className="study-notes" rows=${3} value=${words}
          onInput=${(event: SyntheticEvent<HTMLTextAreaElement>) => setWords(event.currentTarget.value)} />
      </label>
    ` : html`
      <ol className="study-options" aria-label=${card.mode === 'multi' ? '여러 개 고르기' : '보기'}>
        ${card.choices.map((label, i) => html`
          <li key=${i}>${card.mode === 'unknown' ? label : html`
            <button type="button" aria-pressed=${picked.includes(i)} onClick=${() => choose(i)}>${label}</button>
          `}</li>
        `)}
      </ol>
    `}
    <p>${card.mode === 'multi' && '여러 개를 고를 수 있습니다. '}연습 답은 저장하거나 채점하지 않습니다.</p>
    <div className="study-line">
      <button type="button" className="btn-ghost" disabled=${!canMove} onClick=${() => onMove(-1)}>이전</button>
      <button type="button" className="btn-primary" onClick=${() => reveal(answer)}>답과 근거 보기</button>
      <button type="button" className="btn-ghost" disabled=${!canMove} onClick=${() => onMove(1)}>다음</button>
    </div>
  `
}

function Recall({ entries, startAt, onLeave }: {
  entries: readonly Feedback[]
  startAt: string | null
  onLeave: () => void
}) {
  const [learned, setLearned] = useState<ReadonlySet<string>>(() => new Set<string>())
  // Keep the same card under the operator's hands when a late grade changes the order.
  const [item, setItem] = useState(() => startAt ?? entries[0]?.item ?? null)
  const [shown, setShown] = useState<{ id: string; answer: string } | null>(null)
  const heading = useRef<HTMLHeadingElement>(null)
  const verdict = useRef<HTMLHeadingElement>(null)
  // Opening practice and moving through cards are user actions. A later
  // grade can replace the card while the operator is writing elsewhere.
  const focusRequested = useRef(true)
  const pending = entries.filter(entry => !learned.has(attemptKey(entry)))
  const index = Math.max(0, pending.findIndex(entry => entry.item === item))
  const card = pending[index]
  const key = card ? attemptKey(card) : null
  const revealed = shown !== null && shown.id === key
  const done = entries.length - pending.length
  useLayoutEffect(() => {
    if (!focusRequested.current) return
    focusRequested.current = false
    const target = revealed ? verdict : heading
    target.current?.focus()
  }, [key, revealed])

  const move = (offset: number) => {
    focusRequested.current = true
    const next = pending[(index + offset + pending.length) % pending.length]
    setShown(null)
    setItem(next?.item ?? null)
  }
  const remember = () => {
    if (!key || !revealed) return
    setLearned(new Set(learned).add(key))
    move(1)
  }
  const restart = () => {
    focusRequested.current = true
    setLearned(new Set<string>())
    setItem(entries[0]?.item ?? null)
    setShown(null)
  }
  const reveal = (answer: string) => {
    if (key === null) return
    focusRequested.current = true
    setShown({ id: key, answer })
  }

  const prompt = (answered: boolean) => html`
    <h3 tabIndex=${-1} ref=${heading} aria-live="polite">
      <${StudyGuide} pose=${!card ? 'done' : revealed ? 'review' : answered ? 'answer' : 'ask'} />
      <span className="study-card-text">${card?.prompt ?? '이번에 고른 카드를 모두 확인했습니다.'}</span>
    </h3>`

  if (entries.length === 0) return html`<h3 ref=${heading} tabIndex=${-1}>지금 다시 볼 오답이 없습니다.</h3>`
  return html`
    <section className="study-recall">
      <div className="study-line">
        <span className="study-topic">${card?.topic ?? '복습 끝'}</span>
        <span className="tnum" role="status">기억난 카드 ${done} / ${entries.length}</span>
      </div>
      <progress className="wk-gauge" aria-label="이번 복습" value=${done} max=${entries.length} />
      ${card && key ? html`
        ${revealed ? html`
          ${prompt(false)}
          <h4 ref=${verdict} tabIndex=${-1}>지난 판정 · ${verdicts[card.verdict]}</h4>
          <${AnswerNote} entry=${card} onLeave=${onLeave} practice=${shown.answer} />
          <div className="study-line">
            <button type="button" className="btn-ghost" onClick=${() => move(1)}>한 번 더</button>
            <button type="button" className="btn-primary" onClick=${remember}>기억했습니다</button>
          </div>
        ` : html`
          <${TryAgain} key=${key} card=${card} prompt=${prompt} canMove=${pending.length > 1} onMove=${move}
            reveal=${reveal} />
        `}
      ` : html`
        ${prompt(false)}
        <p>점수는 그대로입니다. 다음 퀴즈에서 다시 맞히면 복습 목록에서 빠집니다.</p>
        <button type="button" className="btn-ghost" onClick=${restart}>다시 연습하기</button>
      `}
    </section>
  `
}

export function StudyTotals({ data }: { data: StudyResults }) {
  const m = data.measures
  if (!m) return html`<p>누적 점수를 아직 받지 못했습니다.</p>`
  return html`
    <dl className="study-totals">
      <div><dt>누적 정답</dt><dd>${ratio(m.score)}</dd></div>
      <div><dt>채점 / 출제</dt><dd>${ratio(m.participation)}</dd></div>
      <div><dt>다른 날 다시 맞힘</dt><dd>${ratio(m.recovery)}</dd></div>
    </dl>
  `
}

function Progress({ data }: { data: StudyResults }) {
  const anchored = data.periods[0]
  return html`
    <section>
      ${anchored && html`
        <h3>마지막 풀이일 ${anchored.date} 기준</h3>
        <div className="study-periods">${data.periods.map((p) => html`
          <div key=${String(p.days)}>
            <span>${p.days === null ? '전체' : p.days === 1 ? '그날' : `${p.days}일`}</span>
            <strong>${ratio(p.score)}</strong>
            ${p.score.d > 0 && html`<progress className="wk-gauge" aria-label="정답 비율" value=${p.score.n} max=${p.score.d} />`}
            <small>건너뜀 ${p.skipped}</small>
          </div>
        `)}</div>
      `}
      <p>놓친 문제를 다음 날 이후에 처음 다시 풀었을 때 맞혔는지 셉니다. 아직 다시 푼 문제가 없으면 —로 표시합니다.</p>
    </section>
  `
}

type PracticeStart = { readonly item: string } | { readonly topic: string } | null
type View = { readonly kind: 'round' | 'history' } | { readonly kind: 'recall'; readonly from: PracticeStart }

export function StudyFeedback({ data, askId, onLeave, onHistory, history = 'ready', waits = null }: {
  data: StudyResults; askId: string | null; onLeave: () => void
  waits?: GradeWaits | null
  onHistory?: () => void; history?: 'ready' | 'loading' | 'failed'
}) {
  const [view, setView] = useState<View>({ kind: askId === null ? 'history' : 'round' })
  const practice = (from: PracticeStart) => setView({ kind: 'recall', from })
  const from = view.kind === 'recall' ? view.from : null
  const topic = from && 'topic' in from ? from.topic : null
  const startAt = from && 'item' in from ? from.item : null
  const deck = topic === null ? data.review : data.review.filter(entry => entry.topic === topic)
  const answers = view.kind === 'round' ? data.answers.filter((item) => item.askId === askId) : data.answers
  const first = answers[0]
  const round = view.kind === 'round' && first ? data.rounds.get(first.sessionId) : undefined
  const rechecks = round ? answers.filter(regrading).length : 0
  const shortfall = round?.shortfall
  const issued = shortfall && answers.length === shortfall.posed
    && answers.every(a => a.sessionId === first?.sessionId)
    && new Set(answers.map(a => a.id)).size === shortfall.posed ? shortfall : null
  // The published denominator includes skips. Pending and void questions
  // are outside it, so even a published 1/1 may cover only part of the round.
  const allCorrect = round && round.pending === 0 && round.voided === 0
    && round.score.d > 0 && round.score.n === round.score.d
  const choose = (id: View['kind'], label: string) => html`
    <button type="button" aria-pressed=${view.kind === id}
      onClick=${() => {
        if (view.kind === id) return
        if (id === 'history') onHistory?.()
        if (id === 'recall') practice(null)
        else setView({ kind: id })
      }}>${label}</button>`
  return html`
    ${round && html`<section className="study-round" aria-label="이번 회차" role="status">
      <${StudyGuide} pose=${round.pending > 0 || rechecks > 0 ? 'waiting' : allCorrect ? 'done' : 'review'} />
      <h3>이번 회차 정답 ${ratio(round.score)}</h3>
      <span>채점 대기 ${round.pending}${rechecks > 0 && ` · 재채점 대기 ${rechecks}`} · 건너뜀 ${round.skipped} · 무효 ${round.voided}</span>
      ${round.fileVersions && html`<p className="study-round-issued">이번 회차의 저장소 파일 · ${fileVersionLabel(round.fileVersions)}</p>`}
      ${issued && html`<p className="study-round-issued" role="note" aria-label="출제 내역">
        요청한 ${issued.requested}문항 중 ${issued.posed}문항을 출제했습니다.${issued.rejected ? ` 후보 ${issued.rejected}개를 제외했습니다.` : ''}
      </p>`}
    </section>`}
    <${StudyTotals} data=${data} />
    <div className="study-switch" role="group" aria-label="학습 기록">
      ${askId !== null && choose('round', '이번 풀이')}
      ${choose('recall', `오답 복습 ${deck.length}`)}
      ${choose('history', '전체 기록')}
      ${topic !== null && deck.length < data.review.length && html`
        <button type="button" onClick=${() => practice(null)}>모든 주제 복습</button>`}
    </div>
    ${view.kind === 'history' && history !== 'ready'
      ? html`<p role="status">${history === 'failed' ? '전체 기록을 받지 못했습니다. 다시 읽어 주세요.' : '전체 풀이와 주제별 점수를 불러오는 중…'}</p>`
      : view.kind === 'recall' ? html`<${Recall} key=${JSON.stringify(topic)} entries=${deck} startAt=${startAt} onLeave=${onLeave} />` : html`
      ${view.kind === 'history' && html`<${Progress} data=${data} />`}
      <${AnswerList} key=${view.kind} answers=${answers} review=${data.review} waits=${waits}
        history=${view.kind === 'history' ? { topics: data.topics, practice: (topic: string) => practice({ topic }) } : null}
        onLeave=${onLeave} practice=${(item: string) => practice({ item })} />
    `}
  `
}
