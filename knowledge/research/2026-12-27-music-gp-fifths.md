# B조 악기에서 기본 조표를 읽는 과정

[GP8의 악기 이조](https://www.guitar-pro.com/docs/gp8/score/track-settings/tonality-transposition)에서
악보에 적힌 음과 실제로 울리는 음을 구분한다.
현재 기보 C4의 실음을 B3으로 설정하면 기보음은 실음보다 반음 높다.
다장조에서 음표와 조표를 반음 높이면 내림표 다섯 개의 D♭장조가 된다.
같은 조표의 가단조는 B♭단조로 읽는다.

## 고정한 alphaTab 1.9.0의 조표

2026-12-28에 태그가 가리키는 커밋의 소스 파일을 줄 단위로 대조했다.
파서는 [옥타브와 반음](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/importer/GpifParser.ts#L1301-L1324)을 합쳐
[트랙별 조표](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/importer/GpifParser.ts#L2692-L2697)를 구한다.
[마디를 보표에 붙일 때](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/importer/GpifParser.ts#L2902-L2911)
원본 조표와 트랙별 이조 값으로 기보 조표를 계산한다.

[조표 변환표](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/model/ModelUtils.ts#L880-L894)의
B조 행은 893행이다. 다장조 열에만 올림표 여섯 개가 있다.
이는 F♯장조여서 실음과 맞지 않는다. 내림표 다섯 개는 이 행에 없다.
이 칸만 내림표 다섯 개로 고쳤다.
다른 열에 두 번씩 나오는 값은 올림표와 내림표가 없는 조표와 올림표 한 개, 두 개다.

[GP 출력기](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/exporter/GpifWriter.ts#L1599-L1613)는
첫 트랙의 첫 보표에서 실음 조표를 거꾸로 찾는다.
[역변환](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/model/ModelUtils.ts#L903-L919)은
가장 먼저 나오는 열을 고른다. 없으면 입력한 조표를 그대로 쓴다.
그래서 B조 악기에 기보한 다장조만으로는 실음이 B장조인지 C♭장조인지 구별할 수 없다.
이 문제는 한 칸을 바로잡은 뒤에도 남는다.

## Studio에서 실음 표기를 찾는 순서

[기존 MIDI 출력](https://github.com/jeong-sik/masc/blob/6d525efcdfe2a5174a0aa91b345180ff2d5d68d3/tools/alphatex/score-performance.mjs#L236-L262)은
이조 악기를 먼저 두면 실음이 같은 두 표기 중 먼저 계산한 값만 남겼다.
예를 들어 B조 악기에 기보한 다장조에서 내림표 일곱 개를 얻었다.
실음 악기에 올림표 다섯 개가 적혀 있어도 그 표기는 버려졌다.
이제 GP 편집기에서는 마디의 실음 조표를 먼저 읽는다.
그 표기가 없으면 실음으로 적은 보표의 값을 우선한다.

[공식 pnpm 문서](https://pnpm.io/settings#patcheddependencies)는
정확한 의존성 버전에만 패치 파일을 적용하는 방법을 설명한다.
대시보드와 단독 음악 도구가 같은 판독기와 내보내기를 쓰므로
한 곳에서 바꾸고 두 설치 경로에서 변환 동작을 비교한다.
