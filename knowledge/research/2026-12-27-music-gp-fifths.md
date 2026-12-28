# B조 악기에서 기본 조표를 읽는 과정

[GP8의 악기 이조](https://www.guitar-pro.com/docs/gp8/score/track-settings/tonality-transposition)에서
악보에 적힌 음과 실제로 울리는 음을 구분한다.
현재 기보 C4의 실음을 B3으로 설정하면 기보음은 실음보다 반음 높다.
다장조에서 음표와 조표를 반음 높이면 내림표 다섯 개의 D♭장조가 된다.
같은 조표의 가단조는 B♭단조로 읽는다.

2026-12-27에 고정한 alphaTab 1.9.0을 확인했다.
[GPIF 판독기](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/importer/GpifParser.ts#L2589-L2592)는
파트의 조표를 실음 조표와 이조 값으로 계산한다.
[조표 변환표](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/ModelUtils.ts#L819-L855)의
11번 행 가운데 값은 올림표 여섯 개다.
그 값은 F♯장조를 뜻해 실음과 맞지 않는다.
B조에서 그 값은 이미 다른 열이 쓰고 있다. 내림표 다섯 개는 이 행에 없다.
같은 행을 역으로 검색하는 재출력도 영향을 받는다.

[공식 pnpm 문서](https://pnpm.io/settings#patcheddependencies)는
정확한 의존성 버전에만 패치 파일을 적용하는 방법을 설명한다.
대시보드와 단독 음악 도구가 같은 판독기와 내보내기를 쓰므로
한 곳에서 바꾸고 두 설치 경로에서 변환 동작을 비교한다.
