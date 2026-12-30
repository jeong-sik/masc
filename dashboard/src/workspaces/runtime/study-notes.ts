import { useId, useState, type ReactNode } from 'react'
import { BookOpen } from 'lucide-react'
import { html } from '../../lib/html'
import type { LaneAddonAskRow, StudyNote } from './types'

export function studyScope(ask: LaneAddonAskRow) {
  return [...new Set(ask.studyNotes?.map(note => note.topic))].join(' · ')
}

type Section = { note: StudyNote; number: number }

/** The scope is the set of notes attached to posed questions. No solution
 *  lookup, live document fetch or Markdown interpretation happens here. */
export function StudyNotes({ ask, questionId, initial, children }: {
  ask: LaneAddonAskRow; questionId?: string; initial?: 'notes'; children?: ReactNode
}) {
  const id = useId()
  const [open, setOpen] = useState(initial === 'notes')
  if (!ask.studyNotes?.length) return children ?? null
  const topics = new Map<string, Section[]>()
  ask.studyNotes.forEach((note, index) => {
    const entries = topics.get(note.topic) ?? []
    entries.push({ note, number: index + 1 })
    topics.set(note.topic, entries)
  })
  const current = ask.studyNotes.find(note => note.questionId === questionId) ?? ask.studyNotes[0]!
  const chapters = [current.topic, ...[...topics.keys()].filter(topic => topic !== current.topic)]
  const scope = [...topics.keys()].join(' · ')
  return html`
    <section className="study-book" aria-label="시험 범위">
      <div className="study-book-heading">
        ${children}
        <span title=${scope}><strong>시험 범위</strong> ${scope}</span>
        <button type="button" className="btn-ghost" aria-expanded=${open} aria-controls=${id}
          onClick=${() => setOpen(!open)}>
          <${BookOpen} aria-hidden="true" size=${16} />${open ? '노트 닫기' : '노트 열기'}
        </button>
      </div>
      <div id=${id} hidden=${!open} role="region" aria-label="주제별 정리 노트" key=${current.questionId}>
        ${open && chapters.map(topic => {
          const sections = topics.get(topic)!
          const first = sections.find(section => section.note === current)
          const ordered = first ? [first, ...sections.filter(section => section !== first)] : sections
          return html`
            <details key=${topic} open=${Boolean(first)}>
              <summary>${topic} <small>${sections.map(section => section.number).join(', ')}번</small></summary>
              ${ordered.map(({ note, number }) => html`
                <div key=${note.questionId} className="study-book-section">
                  ${sections.length > 1 && html`<small>${number}번${note.questionId === questionId && ' · 현재 문제'}</small>`}
                  <p>${note.summary}</p>
                  ${note.quotes.map((quote, index) => html`<blockquote key=${index}>${quote}</blockquote>`)}
                </div>`)}
            </details>`
        })}
      </div>
    </section>`
}
