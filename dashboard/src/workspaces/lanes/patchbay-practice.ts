import { html } from '../../lib/html'
import { patchbayPath, patchbayPracticePath, type PatchbayPractice } from '../../routes/paths'

/** The IT lesson shows this shipped template read-only, as the server gives it. */
export const IT_STUDIO_LESSON = { templateId: 'preset-it-studio', label: 'IT 개발·배포' } as const

const lessons: ReadonlyArray<{ id: PatchbayPractice; label: string }> = [
  { id: 'course-1', label: '코스 1' },
  { id: 'example', label: '완성 예시' },
  { id: 'it-studio', label: IT_STUDIO_LESSON.label },
]

/** A practice address is shareable. Only the choice of lesson travels with it. */
export function PatchbayPracticeBar(props: {
  readonly practice: PatchbayPractice
  readonly cableCount: number
  readonly ready: boolean
  /** The summary on the IT lesson template's card, once the rack has the template. */
  readonly lessonSummary: string | null
}) {
  return html`
    <nav className="pb-header pb-practice" aria-label="패치베이 실습">
      <div className="pb-header-line pb-practice-row">
        <strong>실습 · 저장 안 됨</strong>
        <div className="pb-header-line">
          ${lessons.map(({ id, label }) => html`
            <a
              className="pb-btn"
              key=${id}
              href=${`#${patchbayPracticePath(id)}`}
              aria-current=${id === props.practice ? 'page' : undefined}
              data-active=${id === props.practice ? 'true' : 'false'}
              data-testid=${`pb-practice-${id}`}
            >${label}</a>
          `)}
        </div>
        ${props.ready && html`<span className="tnum">케이블 ${props.cableCount}개</span>`}
        <a className="pb-btn pb-btn--quiet" href=${`#${patchbayPath()}`}>실습 종료</a>
      </div>
      ${props.ready && props.practice === 'it-studio' && props.lessonSummary !== null && html`
        <p>기본 배선에서는 ${props.lessonSummary}</p>
        <p>내보냄 잭을 누르면 가능한 경로를 함께 표시합니다. 실제로 Keeper를 깨우거나 배포하지 않습니다.</p>
      `}
    </nav>
  `
}
