import { html } from '../../lib/html'
import { patchbayStudyPath } from '../../routes/paths'
import { chosenPassage, referenceKey, type PassageRef } from '../../patchbay/study-reference'

export function PickPassage({ item }: { item: PassageRef }) {
  const previous = chosenPassage.value
  const chosen = previous && referenceKey(previous) === referenceKey(item)
  return html`
    <div className="pb-study-reference">
      <button type="button" className="pb-btn pb-btn--sm" aria-pressed=${!!chosen}
        onClick=${() => { chosenPassage.value = chosen ? null : item }}>
        ${chosen ? '비교 근거 선택 해제' : previous ? '이 신호로 비교 근거 교체' : '성과 비교 근거로 선택'}
      </button>
      ${chosen && html`
        <span role="status">이 탭에서만 선택했습니다. 업무와 출처를 확인한 뒤 연결하세요.</span>
        <a href=${'#' + patchbayStudyPath()}>업무 성과 비교에서 연결하기</a>
      `}
    </div>
  `
}
