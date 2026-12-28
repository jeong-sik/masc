# GP의 건반 붙임줄과 소수 템포

[GP 내보내기 안내](https://alphatab.net/docs/features/export/export-to-guitar-pro-7)와
2026-12-28에 설치 대상으로 고정한 alphaTab 1.9.0의 두 경로를 대조했다.

- [GPIF의 건반 보표](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/exporter/GpifWriter.ts#L1246-L1261)에도 저장용 조율표가 있다.
  [기보 작성기](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/exporter/GpifWriter.ts#L123-L153)는
  성부마다 새 음의 줄을 정한다.
  [운지 배정](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/FingeringAssigner.ts#L74-L188)은
  붙임줄의 끝을 먼저 놓는다. 그 뒤 이미 쓴 줄 목록을 빈 값으로 시작한다.
  그래서 이어지는 음과 새 음이 겹칠 수 있다.
  [MIDI 이관 합본](https://github.com/jeong-sik/masc/actions/runs/52114908019/job/161147024042)에서
  겹치는 음을 한 성부로 저장할 때 이 증상이 나타났다.
- [빠르기 기록](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/exporter/GpifWriter.ts#L986-L1004)은
  BPM을 정수로 바꾼다. 같은 버전의
  [판독기](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/importer/GpifParser.ts#L505-L545)는
  소수를 읽는다. 93.75 BPM이면 4분음표 한 개가 640,000마이크로초다.
  93 BPM으로 저장하면 같은 박이 약 645,161마이크로초가 된다.

기존 합본은 작성한 뒤 GPIF를 다시 열어 누락된 값을 복원했다.
지금은 두 실행 환경이 조표 수정을 위해 동일한 ESM 파일을 쓴다.
처음부터 값을 잃지 않고 기록하는 방법을 두 환경에서 함께 검증할 수 있다.
