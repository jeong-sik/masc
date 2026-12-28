# 못갖춘마디는 첫 마디의 실제 길이를 쓴다

2026년 12월 28일에 확인했다.

[Guitar Pro 8 박자표 안내](https://www.guitar-pro.com/docs/gp8/score/project/score-setup/keys)는
첫 마디가 박자표보다 짧을 때 Anacrusis를 켜면
그 마디가 오류로 표시되지 않는다고 설명한다.

Studio에서 쓰는 alphaTab 1.9.0의 구현을 확인했다.

- [GPIF 출력](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/exporter/GpifWriter.ts#L957-L965)은
  첫 마디의 설정을 `MasterTrack`의 `Anacrusis` 요소 하나에 적는다.
  [GPIF 입력](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/importer/GpifParser.ts#L1367-L1369)은
  이 설정을 첫 마디에만 적용한다.
- [성부](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/Voice.ts#L290-L297)마다
  실제 연주 길이를 구한다. [보표](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/Bar.ts#L616-L626)를 거쳐
  [모든 트랙](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/MasterBar.ts#L448-L462) 중
  가장 긴 값을 쓴다. [다음 마디](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/MasterBar.ts#L528-L530)는
  이 길이만큼 지난 뒤 시작한다.
- Studio의 [빠르기와 페달 위치](../../tools/alphatex/score-mix.mjs)는
  박자표 한 마디를 기준으로 GPIF에 저장된다.
  첫 마디를 줄이면 기존 위치가 연주 구간 밖에 놓일 수 있다.

제조사 앱의 연주 결과나 다른 파일 형식으로 옮긴 결과는 별도로 검증해야 한다.
