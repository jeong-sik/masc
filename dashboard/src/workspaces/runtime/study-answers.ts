import { useDeferredValue, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { authSession, canAccessAdmin } from '../../core/auth'
import { entityPath, modelJobPath, ROUTE } from '../../routes/paths'
import { worldMemoryHash } from '../knowledge/world-memory-location'
import { WaitTime } from './addon-wait-time'
import type { Citation, Feedback, GradeWaits, StudyResults, Verdict } from './study-results'

export const verdicts: Record<Verdict, string> = {
  correct: '✓ 정답', incorrect: '✗ 오답', skipped: '건너뜀',
  awaiting_judgment: '채점 대기', void: '무효 · 점수 제외',
}

// The source id is chosen by the operator. It can say "notes" for a Task
// and "recent" for a memory, so show the recorded kind alongside it.
function sourceKind({ kind }: Citation): string {
  switch (kind) {
    case 'world_fact': return '공유 기억'
    case 'task': return '작업 · Task'
    case 'goal': return '목표 · Goal'
    case 'wiki_page': return 'Wiki'
    case 'board_post': return 'Board 글'
    case 'board_comment': return 'Board 댓글'
    case 'artifact': return '게시된 Artifact'
    case 'commit': return '커밋'
    case 'repo_file': return '저장소 파일'
    case 'pr': return 'PR'
    case 'pr_comment': return 'PR 의견'
    default: return kind
  }
}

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

// A new request after a dispute leaves the last published verdict in force.
export function regrading({ verdict, grading }: Feedback) {
  return verdict !== 'awaiting_judgment' && grading !== null && grading.kind !== 'failed'
}

function GradeStatus({ entry, waits, onLeave }: { entry: Feedback; waits: GradeWaits | null; onLeave: () => void }) {
  const grade = entry.grading
  if (!grade) return null
  if (grade.kind !== 'waiting') return html`<p role="status">${grade.message}</p>`
  const wait = grade.requestId && waits?.get(grade.requestId)
  if (!wait) return html`<p role="status">${regrading(entry)
    ? '새 판정이 나올 때까지 이전 판정을 유지합니다.' : '답안을 저장했습니다. 채점 결과를 기다리고 있습니다.'}</p>`
  return html`
    <div className="study-grade-wait" role="status" aria-label="채점 대기 사유">
      <b>${wait.label}</b>
      ${wait.onNextEvent && html`<p>이 요청에는 예약된 재시도가 없습니다. 모델 연결이 바뀌거나 이 Add-on의 다른 작업이 끝나면 다시 확인합니다. ‘다시 읽기’는 상태만 확인합니다.</p>`}
      ${wait.until !== null && html`<p>재시도 가능 · <${WaitTime} seconds=${wait.until} /></p>`}
      ${wait.job && canAccessAdmin(authSession.value) && html`
        <a href=${'#' + modelJobPath(wait.job)} onClick=${onLeave}>채점 모델 연결 확인 →</a>
      `}
    </div>
  `
}

export function AnswerNote({ entry, onLeave, practice, showNote, waits = null }: {
  entry: Feedback; onLeave: () => void; practice?: string; showNote?: boolean; waits?: GradeWaits | null
}) {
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
      <${GradeStatus} entry=${entry} waits=${waits} onLeave=${onLeave} />
      ${entry.rationale && html`<p><b>판정 이유</b> ${entry.rationale}</p>`}
      ${entry.explanation && html`<p><b>해설</b> ${entry.explanation}</p>`}
      ${entry.studyNote && html`
        <details className="study-original" key=${attemptKey(entry)} open=${showNote}>
          <summary>출제 노트 · ${entry.studyNote.topic}</summary>
          <p>${entry.studyNote.summary}</p>
        </details>
      `}
      ${entry.sources.length > 0 && html`<strong>출제 당시 근거</strong>`}
      ${entry.sources.map((citation, i) => {
        const href = sourceLink(citation)
        const kind = sourceKind(citation)
        return html`
          <figure key=${JSON.stringify([citation.source, citation.pin, i])}>
            <b>${kind}</b>
            <blockquote>${citation.quote}</blockquote>
            <figcaption>
              ${href && html`<a href=${href} onClick=${onLeave} aria-label=${`${kind} 원문 열기`}>원문 열기 ↗</a>`}
              <details className="study-pin">
                <summary>출처와 버전</summary>
                <span>${citation.source}</span>
                <code>${citation.pin}</code>
              </details>
            </figcaption>
          </figure>
        `
      })}
    </div>
  `
}

// A later attempt or a new judgment should be studied again, even when
// it keeps the same item id. A practice pass lives only in this view.
export function attemptKey(card: Feedback) {
  return JSON.stringify([card.item, card.at, card.judgmentId, card.verdict])
}

type Answer = StudyResults['answers'][number]
type Filter = 'all' | 'review' | 'waiting'

function noteMatches({ studyNote }: Answer, needle: string) {
  return !!needle && studyNote !== null
    && (studyNote.topic.toLowerCase().includes(needle) || studyNote.summary.toLowerCase().includes(needle))
}

function foundIn(entry: Answer, needle: string) {
  if (!needle) return true
  const has = (value: string) => value.toLowerCase().includes(needle)
  return has(entry.topic) || has(entry.prompt) || has(entry.response) || noteMatches(entry, needle)
    || entry.expected?.some(has) || (entry.explanation !== null && has(entry.explanation))
    || (entry.rationale !== null && has(entry.rationale))
    || entry.sources.some(ref => has(sourceKind(ref)) || has(ref.source) || has(ref.pin) || has(ref.quote))
}

// The archive may contain years of citations. Only mount their contents
// when the person unfolds this answer. The current round starts open.
function AnswerRow({ entry, open, onLeave, practice, showNote, waits }: {
  entry: Answer; open: boolean; onLeave: () => void; practice: ((item: string) => void) | null; showNote: boolean
  waits: GradeWaits | null
}) {
  const [expanded, setExpanded] = useState(open)
  return html`
    <details className="study-review" open=${expanded} data-verdict=${entry.verdict}
      onToggle=${(e: SyntheticEvent<HTMLDetailsElement>) => {
        if (expanded !== e.currentTarget.open) setExpanded(e.currentTarget.open)
      }}>
      <summary>
        <span className="study-verdict">${verdicts[entry.verdict]}</span> ${entry.topic}
        ${regrading(entry) && html`<span> · 재채점 대기</span>`}
        <strong>${entry.prompt}</strong>
      </summary>
      ${expanded && html`
        <${AnswerNote} entry=${entry} onLeave=${onLeave} showNote=${showNote} waits=${waits} />
        ${practice && html`
          <button type="button" className="btn-ghost" onClick=${() => practice(entry.item)}>이 문제부터 복습</button>
        `}
      `}
    </details>
  `
}

export function AnswerList({ answers, review, history, onLeave, practice, waits }: {
  answers: readonly Answer[]; review: readonly Feedback[]
  waits: GradeWaits | null
  history: { topics: StudyResults['topics']; practice: (topic: string) => void } | null
  onLeave: () => void; practice: (item: string) => void
}) {
  const [query, setQuery] = useState('')
  const [filter, setFilter] = useState<Filter>('all')
  const search = useRef<HTMLInputElement>(null)
  const clearSearch = () => {
    // The reset button disappears with the empty result.
    search.current?.focus()
    setQuery('')
    setFilter('all')
  }
  const needle = useDeferredValue(query.trim().toLowerCase())
  const available = useMemo(() => new Set(review.map(attemptKey)), [review])
  const visible = useMemo(() => answers.filter(entry => {
    switch (filter) {
      case 'review': if (!available.has(attemptKey(entry))) return false; break
      case 'waiting': if (entry.verdict !== 'awaiting_judgment' && !regrading(entry)) return false; break
      case 'all': break
    }
    return foundIn(entry, needle)
  }), [answers, available, filter, needle])
  const choose = (id: Filter, label: string) => html`
    <button type="button" aria-pressed=${filter === id} onClick=${() => setFilter(id)}>${label}</button>`

  if (!answers.length) return html`<p role="status">${history
    ? '아직 제출한 풀이가 없습니다.'
    : '답을 기록했습니다. 이 회차의 풀이가 도착하면 여기에 표시합니다.'}</p>`
  return html`
    ${history && html`
      <section className="study-search" aria-label="풀이 찾기">
        <input ref=${search} type="search" className="ap-input" aria-label="풀이 검색" placeholder="주제, 노트, 문제, 답, 해설, 출처 검색"
          value=${query} onInput=${(e: SyntheticEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)} />
        <div className="study-line">
          <div className="study-switch" role="group" aria-label="풀이 필터">
            ${choose('all', '모두')}${choose('review', '복습할 문제')}${choose('waiting', '채점 대기')}
          </div>
          <small role="status" className="tnum">${visible.length} / ${answers.length}개</small>
        </div>
        ${!visible.length && html`<div className="study-line">
          <p>조건에 맞는 풀이가 없습니다.</p>
          <button type="button" className="btn-ghost" onClick=${clearSearch}>조건 지우기</button>
        </div>`}
      </section>
      ${filter === 'all' && !needle && history.topics.length > 0 && html`
        <h3>주제별 복습</h3>
        ${history.topics.map((topic) => html`
          <div key=${topic.name} className="study-line study-topic-row">
            <b>${topic.name}</b><span>${topic.attempts}번 풀고 ${topic.misses}번 놓침</span>
            ${topic.open > 0
              ? html`<button type="button" className="btn-ghost" aria-label=${`${topic.name} ${topic.open}개 복습`}
                  onClick=${() => history.practice(topic.name)}>${topic.open}개 복습</button>`
              : html`<span>남은 문제 없음</span>`}
          </div>
        `)}
      `}
    `}
    ${visible.map(entry => html`<${AnswerRow} key=${JSON.stringify([entry.askId, entry.id])}
      entry=${entry} open=${!history} onLeave=${onLeave} showNote=${noteMatches(entry, needle)} waits=${waits}
      practice=${available.has(attemptKey(entry)) ? practice : null} />`)}
  `
}
