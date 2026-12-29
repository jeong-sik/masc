import { html } from '../../lib/html'
import { patchbayPath, patchbayPracticePath, type PatchbayPractice } from '../../routes/paths'

/** The server template lesson shows this shipped template read-only, under the card the server gives it. */
export const IT_STUDIO_TEMPLATE_ID = 'preset-it-studio'

const lessons: ReadonlyArray<{ id: PatchbayPractice; label: string }> = [
  { id: 'course-1', label: '코스 1' },
  { id: 'course-2', label: '코스 2' },
  { id: 'example', label: '완성 예시' },
  { id: 'it-studio', label: '서버 템플릿' },
]

/** A practice address is shareable. Only the choice of lesson travels with it. */
export function PatchbayPracticeBar(props: {
  readonly practice: PatchbayPractice
  readonly cableCount: number
  readonly ready: boolean
  /** The card of the server template lesson's template, once the rack has it. */
  readonly lessonCard: { readonly shortLabel: string; readonly summary: string } | null
}) {
  return html`
    <nav className="pb-header pb-practice" aria-label="Patchbay 실습">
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
      ${props.ready && props.practice === 'it-studio' && props.lessonCard !== null && html`
        <p>${props.lessonCard.shortLabel} 템플릿의 기본 배선에서는 ${props.lessonCard.summary}</p>
        <p>내보냄 잭을 누르면 가능한 경로를 함께 표시합니다. 실제로 Keeper를 깨우거나 배포하지 않습니다.</p>
      `}
    </nav>
  `
}
