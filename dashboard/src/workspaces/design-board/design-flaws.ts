/** What the engine finds wrong on a page, as people call it. */

import type eyes from '../../../../tools/design/data/eyes.json'

/** A promise that every page is held to, by its name in the engine. */
export type Check = keyof typeof eyes.checks

export const FLAWS: Readonly<Record<Check, string>> = {
  blank: '빈 화면',
  spill: '화면보다 넓음',
  below: '아래로 넘침',
  clipped: '잘린 글',
  covered: '가려진 글',
  'covered.word': '가려진 낱말',
  struck: '선이 가로지른 글',
  outside: '상자를 벗어난 글',
  margin: '여백을 넘은 줄',
  columns: '너무 붙은 단',
  overlap: '겹친 글',
  tight: '서로 닿는 줄',
  contrast: '흐린 글자',
  'contrast.large': '흐린 큰 글자',
  cut: '끊긴 낱말',
  tiny: '너무 작은 글자',
  'tiny.hangul': '너무 작은 한글',
  edge: '화면 끝에 붙은 글',
  touch: '상자 옆에 닿은 글',
  'touch.line': '상자 위아래에 닿은 글',
  sideways: '옆으로 숨은 것',
  loose: '벌어진 낱말 사이',
  control: '누르기에 작은 곳',
  field: '흐린 입력칸',
  picture: '안 뜨는 그림',
  'picture.named': '설명 없는 그림',
  figure: '흐린 아이콘',
  lone: '혼자 남은 낱말',
  uneven: '고르지 않은 간격',
  seam: '실금',
}

export const CHECKS = Object.keys(FLAWS) as readonly Check[]
