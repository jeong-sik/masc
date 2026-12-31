import { html } from '../../lib/html'
import type { SaveLosses, WorkbookFeature } from '../../api/office-editor'

const FEATURE_NAME: Record<WorkbookFeature, string> = {
  'values': '칸의 값',
  'formulas': '수식',
  'cell formats': '칸 서식',
  'bold inside a cell': '칸 안 일부 글자의 서식',
  'layout': '병합, 틀 고정, 행·열 설정',
  'filters': '필터',
  'input rules': '입력 규칙',
  'conditional formats': '조건부 서식',
  'comments': '메모',
  'links': '링크',
  'charts': '차트',
  'pictures': '그림',
  'shapes': '도형',
  'sparklines': '스파크라인',
  'tables': '표',
  'pivot tables': '피벗 표',
  'inserted files': '삽입한 파일',
  'printing': '인쇄 설정',
  'protection': '시트 보호',
  'sheets': '시트',
  'macros': '매크로',
  'other files': '다른 파일로 가는 연결',
  'properties': '문서 정보',
  'names': '이름 정의(인쇄 영역과 반복 행 포함)',
}

/** What a save would take out of the file, or change in it. */
export function ExcelSaveLosses({ losses }: { readonly losses: SaveLosses }) {
  return html`
    <ul className="hem-losses" data-testid="excel-save-losses">
      ${losses.features.map(({ feature, had, lost, examples }) => html`
        <li key=${feature}>
          <span className="hem-banner-title">${FEATURE_NAME[feature]}</span> ${had}개 중 ${lost}개
          ${examples.map((place, at) => html`<div key=${at} className="hem-banner-detail">${place.join(' · ')}</div>`)}
          ${lost > examples.length && html`<div className="hem-banner-detail">그 밖에 ${lost - examples.length}개</div>`}
        </li>
      `)}
      ${losses.gone.length > 0 && html`
        <li>
          <span className="hem-banner-title">무엇을 하는지 masc가 모르는 기록</span> ${losses.gone.length}가지
          <div className="hem-banner-detail">${losses.gone.join(', ')}</div>
        </li>
      `}
    </ul>
  `
}
