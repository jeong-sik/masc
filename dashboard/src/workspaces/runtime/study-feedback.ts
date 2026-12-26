import { useState } from 'react'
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

function AnswerNote({ entry, onLeave }: { entry: Feedback; onLeave: () => void }) {
  return html`
    <div className="study-note">
      <dl>
        <dt>내 답</dt><dd>${entry.response}</dd>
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

function Recall({ entries, onLeave }: { entries: readonly Feedback[]; onLeave: () => void }) {
  const [item, setItem] = useState<string | null>(null)
  const [shown, setShown] = useState<string | null>(null)
  const index = Math.max(0, entries.findIndex((card) => card.item === item))
  const card = entries[index]
  if (!card) return html`<p>지금 다시 볼 오답이 없습니다.</p>`
  const move = (offset: number) => {
    const next = entries[index + offset]
    if (next) { setShown(null); setItem(next.item) }
  }
  return html`
    <section className="study-recall">
      <div className="study-line">
        <span className="study-topic">${card.topic}</span>
        <span className="tnum">${index + 1} / ${entries.length}</span>
      </div>
      <h3 aria-live="polite">${card.prompt}</h3>
      ${shown === card.item
        ? html`<strong>최종 판정 · ${verdicts[card.verdict]}</strong><${AnswerNote} entry=${card} onLeave=${onLeave} />`
        : html`<p>답을 먼저 떠올려 보세요. 여기서 확인해도 점수는 바뀌지 않습니다.</p>`}
      <div className="study-line">
        <button type="button" className="btn-ghost" disabled=${index === 0} onClick=${() => move(-1)}>이전</button>
        <button type="button" className="btn-primary" aria-expanded=${shown === card.item}
          onClick=${() => setShown(shown === card.item ? null : card.item)}>
          ${shown === card.item ? '답 가리기' : '답과 근거 보기'}
        </button>
        <button type="button" className="btn-ghost" disabled=${index + 1 === entries.length} onClick=${() => move(1)}>다음</button>
      </div>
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
            ${p.score.d > 0 && html`<progress aria-label="정답 비율" value=${p.score.n} max=${p.score.d} />`}
            <small>건너뜀 ${p.skipped}</small>
          </div>
        `)}</div>
      `}
      <p>다른 날 다시 맞힘은 놓친 뒤 다음 날 이후에 처음 다시 푼 항목 중 맞힌 수입니다. 분모가 없으면 —로 표시합니다.</p>
      ${data.topics.length > 0 && html`
        <h3>주제별 복습</h3>
        ${data.topics.map((topic) => html`
          <div key=${topic.name} className="study-line study-topic-row">
            <b>${topic.name}</b><span>${topic.attempts}번 풀고 ${topic.misses}번 놓침</span>
            <strong>남은 문제 ${topic.open}</strong>
          </div>
        `)}
      `}
    </section>
  `
}

type View = 'round' | 'recall' | 'history'

export function StudyFeedback({ data, askId, onLeave }: {
  data: StudyResults; askId: string | null; onLeave: () => void
}) {
  const [view, setView] = useState<View>(askId === null ? 'history' : 'round')
  const answers = view === 'round' ? data.answers.filter((item) => item.askId === askId) : data.answers
  const first = answers[0]
  const round = view === 'round' && first ? data.rounds.get(first.sessionId) : undefined
  const choose = (id: View, label: string) => html`
    <button type="button" aria-pressed=${view === id} onClick=${() => setView(id)}>${label}</button>`
  return html`
    ${round && html`<section className="study-round" aria-label="이번 회차" role="status">
      <h3>이번 회차 정답 ${ratio(round.score)}</h3>
      <span>채점 대기 ${round.pending} · 건너뜀 ${round.skipped} · 무효 ${round.voided}</span>
    </section>`}
    <${StudyTotals} data=${data} />
    <div className="study-switch" role="group" aria-label="학습 기록">
      ${askId !== null && choose('round', '이번 풀이')}
      ${choose('recall', `오답 복습 ${data.review.length}`)}
      ${choose('history', '전체 기록')}
    </div>
    ${view === 'recall' ? html`<${Recall} entries=${data.review} onLeave=${onLeave} />` : html`
      ${view === 'history' && html`<${Progress} data=${data} />`}
      ${answers.length === 0 && html`<p role="status">${view === 'round'
        ? '답을 기록했습니다. 이 회차의 풀이가 도착하면 여기에 표시합니다.'
        : '아직 제출한 풀이가 없습니다.'}</p>`}
      ${answers.map((entry) => html`
        <details className="study-review" key=${JSON.stringify([view, entry.askId, entry.id])}
          open=${view === 'round'} data-verdict=${entry.verdict}>
          <summary>
            <span className="study-verdict">${verdicts[entry.verdict]}</span> ${entry.topic}
            <strong>${entry.prompt}</strong>
          </summary>
          <${AnswerNote} entry=${entry} onLeave=${onLeave} />
        </details>
      `)}
    `}
  `
}
