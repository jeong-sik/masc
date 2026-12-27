import { useLayoutEffect, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import { StudyGuide } from './study-guide'
import { html } from '../../lib/html'
import { entityPath, ROUTE } from '../../routes/paths'
import { worldMemoryHash } from '../knowledge/world-memory-location'
import type { Citation, Feedback, Fraction, StudyResults, Verdict } from './study-results'
import './study.css'

const verdicts: Record<Verdict, string> = {
  correct: '✓ 맞혔어요', incorrect: '✗ 오답', skipped: '건너뜀',
  awaiting_judgment: '채점 대기', void: '무효 · 점수 제외',
}

export const ratio = ({ n, d }: Fraction) => d === 0 ? '—' : `${n} / ${d}`

/** Only workspace routes have enough identity in a pin. A source_id is not
 *  a Git remote. Keep the pinned version and quote even for a live link. */
function sourceLink({ kind, pin }: Citation): string | null {
  const split = pin.lastIndexOf('@')
  const id = split > 0 ? pin.slice(0, split) : null
  if (id === '.' || id === '..') return null
  switch (kind) {
    case 'world_fact': return id && worldMemoryHash({ kind: 'claim', id })
    case 'wiki_page': return id && `#${entityPath(ROUTE.knowledgeWiki, id)}`
    case 'artifact': {
      const rev = pin.slice(split + 1)
      return id && `#${entityPath(ROUTE.knowledgeArtifacts, id)}?revision=${encodeURIComponent(rev)}`
    }
    case 'task': return id && `#${entityPath(ROUTE.workTasks, id)}`
    case 'goal': return id && `#${entityPath(ROUTE.workGoals, id)}`
    case 'board_comment':
    case 'board_post': {
      const [post] = pin.split('/')
      return post && post !== '.' && post !== '..' ? `#${entityPath(ROUTE.knowledgeBoard, post)}` : null
    }
    default: return null
  }
}

function AnswerNote({ entry, onLeave, practice }: { entry: Feedback; onLeave: () => void; practice?: string }) {
  return html`
    <div className="study-note">
      <dl>
        ${practice && html`<dt>연습 답</dt><dd>${practice}</dd>`}
        <dt>${practice === undefined ? '내 답' : '지난 답'}</dt><dd>${entry.response}</dd>
        ${entry.expected !== null && html`
          <dt>채점 기준</dt>
          <dd>${entry.expected.join(' · ')}</dd>
        `}
      </dl>
      ${entry.expected === null && html`<p>${entry.verdict === 'void'
        ? '무효 처리한 문제입니다. 출제 당시의 기준은 적용하지 않습니다.'
        : '출제 당시의 정답과 최종 판정이 달라 원래 답과 해설을 숨겼습니다.'}</p>`}
      ${entry.grading && html`<p role="status">${entry.grading}</p>`}
      ${entry.rationale && html`<p><b>판정 이유</b> ${entry.rationale}</p>`}
      ${entry.explanation && html`<p><b>해설</b> ${entry.explanation}</p>`}
      ${entry.sources.map((citation, i) => {
        const href = sourceLink(citation)
        return html`
          <figure key=${i}>
            <blockquote>${citation.quote}</blockquote>
            <figcaption>
              ${href
                ? html`<a href=${href} onClick=${onLeave}>${citation.source} 열기 ↗</a>`
                : citation.source}
              <code>${citation.pin}</code>
            </figcaption>
          </figure>
        `
      })}
    </div>
  `
}

// A later attempt or a new judgment should be studied again, even when
// it keeps the same item id. A practice pass lives only in this view.
function attemptKey(card: Feedback) {
  return JSON.stringify([card.item, card.at, card.judgmentId, card.verdict])
}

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
  const pending = entries.filter(entry => !learned.has(attemptKey(entry)))
  const index = Math.max(0, pending.findIndex(entry => entry.item === item))
  const card = pending[index]
  const key = card ? attemptKey(card) : null
  const revealed = shown !== null && shown.id === key
  const done = entries.length - pending.length
  useLayoutEffect(() => {
    const target = revealed ? verdict : heading
    target.current?.focus()
  }, [key, revealed])

  const move = (offset: number) => {
    const next = pending[(index + offset + pending.length) % pending.length]
    setShown(null)
    setItem(next?.item ?? null)
  }
  const remember = () => {
    if (!key || !revealed) return
    setLearned(new Set(learned).add(key))
    move(1)
  }
  const restart = () => { setLearned(new Set<string>()); setItem(entries[0]?.item ?? null); setShown(null) }

  const prompt = (answered: boolean) => html`
    <h3 tabIndex=${-1} ref=${heading} aria-live="polite">
      <${StudyGuide} pose=${!card ? 'done' : revealed ? 'review' : answered ? 'answer' : 'ask'} />
      <span className="study-card-text">${card?.prompt ?? '이번에 고른 카드를 모두 확인했어요.'}</span>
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
            <button type="button" className="btn-primary" onClick=${remember}>기억났어요</button>
          </div>
        ` : html`
          <${TryAgain} key=${key} card=${card} prompt=${prompt} canMove=${pending.length > 1} onMove=${move}
            reveal=${(answer: string) => setShown({ id: key, answer })} />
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

function Progress({ data, practice }: { data: StudyResults; practice: (topic: string) => void }) {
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
      ${data.topics.length > 0 && html`
        <h3>주제별 복습</h3>
        ${data.topics.map((topic) => html`
          <div key=${topic.name} className="study-line study-topic-row">
            <b>${topic.name}</b><span>${topic.attempts}번 풀고 ${topic.misses}번 놓침</span>
            ${topic.open > 0
              ? html`<button type="button" className="btn-ghost" aria-label=${`${topic.name} ${topic.open}개 복습`}
                  onClick=${() => practice(topic.name)}>${topic.open}개 복습</button>`
              : html`<span>남은 문제 없음</span>`}
          </div>
        `)}
      `}
    </section>
  `
}

type PracticeStart = { readonly item: string } | { readonly topic: string } | null
type View = { readonly kind: 'round' | 'history' } | { readonly kind: 'recall'; readonly from: PracticeStart }

export function StudyFeedback({ data, askId, onLeave, onHistory, history = 'ready' }: {
  data: StudyResults; askId: string | null; onLeave: () => void
  onHistory?: () => void; history?: 'ready' | 'loading' | 'failed'
}) {
  const [view, setView] = useState<View>({ kind: askId === null ? 'history' : 'round' })
  const practice = (from: PracticeStart) => setView({ kind: 'recall', from })
  const from = view.kind === 'recall' ? view.from : null
  const topic = from && 'topic' in from ? from.topic : null
  const startAt = from && 'item' in from ? from.item : null
  const available = new Set(data.review.map(attemptKey))
  const deck = topic === null ? data.review : data.review.filter(entry => entry.topic === topic)
  const answers = view.kind === 'round' ? data.answers.filter((item) => item.askId === askId) : data.answers
  const first = answers[0]
  const round = view.kind === 'round' && first ? data.rounds.get(first.sessionId) : undefined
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
      <${StudyGuide} pose=${round.pending > 0 ? 'waiting' : allCorrect ? 'done' : 'review'} />
      <h3>이번 회차 정답 ${ratio(round.score)}</h3>
      <span>채점 대기 ${round.pending} · 건너뜀 ${round.skipped} · 무효 ${round.voided}</span>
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
      ${view.kind === 'history' && html`<${Progress} data=${data} practice=${(name: string) => practice({ topic: name })} />`}
      ${answers.length === 0 && html`<p role="status">${view.kind === 'round'
        ? '답을 기록했습니다. 이 회차의 풀이가 도착하면 여기에 표시합니다.'
        : '아직 제출한 풀이가 없습니다.'}</p>`}
      ${answers.map((entry) => html`
        <details className="study-review" key=${JSON.stringify([view.kind, entry.askId, entry.id])}
          open=${view.kind === 'round'} data-verdict=${entry.verdict}>
          <summary>
            <span className="study-verdict">${verdicts[entry.verdict]}</span> ${entry.topic}
            <strong>${entry.prompt}</strong>
          </summary>
          <${AnswerNote} entry=${entry} onLeave=${onLeave} />
          ${available.has(attemptKey(entry)) && html`
            <button type="button" className="btn-ghost" onClick=${() => practice({ item: entry.item })}>이 문제부터 복습</button>
          `}
        </details>
      `)}
    `}
  `
}
