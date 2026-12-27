# GP의 악보 스타일과 출력 범위

2026-12-27에 공식 사용 안내와 현재 악보 엔진의 GP7 입출력 코드를 확인했다.

- [Guitar Pro 8 악보 스타일](https://www.guitar-pro.com/docs/gp8/display-options/stylesheet-options)은
  용지, 단과 보표, 머리말과 꼬리말, 글꼴, 기보를 구분한다.
  [단과 보표](https://www.guitar-pro.com/docs/gp8/preferences-stylesheet/stylesheet/systems-staves)에서
  트랙 이름과 마디 번호 등을 정한다.
  [기보와 스타일 저장](https://www.guitar-pro.com/docs/gp8/preferences-stylesheet/stylesheet/notation)에서는
  정한 스타일을 다른 악보에 다시 쓰는 방법을 설명한다.
- [alphaTab 1.9 변경 사항](https://alphatab.net/docs/releases/release1_9)에서
  마디 번호의 기본값이 각 단의 처음으로 바뀌었다. 개별 보표와 마디에 별도 지시가
  있으면 해당 지시가 악보 기본값보다 우선한다.
- [공개 판독기](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/importer/BinaryStylesheet.ts)와
  [표시 모델](https://alphatab.net/docs/reference/types/model/renderstylesheet/)을 대조했다.
  GP의 `Content/BinaryStylesheet`는 키마다 자료형을 기록한다.
  파일 안 숫자와 화면의 선택 번호가 항상 같지는 않다.
  이름 표시 여부와 위치는 두 키로, 조율 표시는 전역 허용과 위치로 나뉜다.
  마디 번호는 파일 안의 한 정수를 읽어 네 표기 방식의 기본값으로 쓴다.

이 조사는 공개 자료에 근거한다. 상용 앱의 비공개 스타일 전체나
제조사 앱의 파일 재개방을 확인한 것은 아니다.
