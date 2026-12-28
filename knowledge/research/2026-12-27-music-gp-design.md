# GP8의 조판 편집과 GPIF에 보존할 수 있는 정보

2026-12-27에 공식 설명과 저장소가 고정한 alphaTab 1.8.4를 대조했다.

- [Design Mode](https://www.guitar-pro.com/docs/gp8/display-options/design-mode)에서
  마디 경계를 끌어 폭을 바꾸고 박을 옮긴다. 다른 단과 정렬하고 한 단의 마디 수를
  늘리거나 줄인다. 조정한 간격을 초기화할 수 있다.
- [마디 관리](https://www.guitar-pro.com/docs/gp8/score/bars)는 기본 마디 수와
  줄바꿈 강제·금지를 구분한다.
  [단과 보표의 간격](https://www.guitar-pro.com/docs/gp8/preferences-stylesheet/stylesheet/systems-staves)과
  [인쇄 용지](https://www.guitar-pro.com/docs/gp8/preferences-stylesheet/stylesheet/page-format)는 별도 설정이다.
- GPIF에서 [총보](https://github.com/CoderLine/alphaTab/blob/v1.8.4/packages/alphatab/src/importer/GpifParser.ts#L305-L311)는
  `ScoreSystemsDefaultLayout`과 `ScoreSystemsLayout`,
  [한 트랙](https://github.com/CoderLine/alphaTab/blob/v1.8.4/packages/alphatab/src/importer/GpifParser.ts#L613-L617)은
  `SystemsDefautLayout`과 `SystemsLayout`으로 기본값과 단별 개수를 읽는다.
  트랙의 Defaut 철자도 그대로 써야 한다.
- [마디 폭](https://github.com/CoderLine/alphaTab/blob/v1.8.4/packages/alphatab/src/importer/GpifParser.ts#L1881-L1911)은
  트랙 하나일 때 각 Bar의 XProperty 1124139520에 Double 또는 Float로,
  합주에서는 MasterBar의 1124073984에 Double로 기록한다.
  [세로 조판](https://github.com/CoderLine/alphaTab/blob/v1.8.4/packages/alphatab/src/rendering/layout/VerticalLayoutBase.ts#L389-L416)은
  고정 폭을 제외한 공간을 비율에 따라 나눈다. 이 값은 화면의 픽셀 폭과 다르다.
- 고정한 판의 GP 읽기와 조판 경로에서 임의의 박 위치나 영구적인 줄바꿈 금지 기호를
  다시 표시하는 방법은 확인하지 못했다. 확대율과 용지 설정은 기존 편집 및 인쇄 화면에서 다룬다.
  [바이너리 조판 설정](https://github.com/CoderLine/alphaTab/blob/v1.8.4/packages/alphatab/src/importer/LayoutConfiguration.ts#L6-L40)은 그대로 남긴다.
