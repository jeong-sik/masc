# 한 마디 안의 여러 박에 반주를 맞추는 기준

2026년 12월 28일에 확인했다.

[Guitar Pro 8 오디오 트랙 안내의 Managing Sync Points](https://www.guitar-pro.com/docs/gp8/audio/backing-track)는
마디 안에서 원하는 박에 동기화점을 놓고, 그 지점의 녹음 시각을 조절하는 방법을 설명한다.
반복되는 두 구간의 녹음 시각은 서로 다를 수 있다.

Studio에서 쓰는 alphaTab 1.9.0을 대조했다.

- [악보와 동기화점](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/Score.ts#L464-L486)은
  마디, 반복 차수와 마디 안의 위치를 따로 보관한다.
- [재생 시간 계산](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/midi/MidiFileGenerator.ts#L499-L542)은
  연주 중인 차수의 점만 골라 해당 위치까지 지난 시간을 계산한다.
- [위치와 틱 변환](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/ModelUtils.ts#L83-L97)은
  못갖춘마디에서도 박자표 전체를 기준으로 한다.
  4/4박자에서 두 박만 적은 첫 마디의 두 번째 박은 GP에 0.25로 저장한다.
- [Studio의 연주 순서](../../tools/alphatex/score-performance.mjs)는
  곡 시작 전의 꾸밈음도 첫 마디 안에서 듣도록 첫 마디를 늘린다.
  [반주 재생기](../../dashboard/src/lib/music-player/backing.ts)는 위치가 서로 다른
  정수 틱과 초 단위 녹음 시각을 받아 구간마다 속도를 조절한다.

마디 번호만으로 파형 손잡이와 목록을 구별하면 두 번째 점을 추가할 때 첫 번째 점이 지워진다.
같은 마디의 두 위치가 한 MIDI 틱이나 GP 오디오 프레임으로 반올림되는지도 확인해야 한다.
