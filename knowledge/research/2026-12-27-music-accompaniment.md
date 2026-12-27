# 반주와 악보의 시간을 따로 맞추기

2026-12-27 확인. 기준은 Guitar Pro 8 [오디오 트랙](https://www.guitar-pro.com/docs/gp8/audio/backing-track)이다.
파형의 시작과 끝, 마디 경계와 파일 시각을 잇는 점, 음량·좌우,
주파수 조절과 센트 단위 조율을 살폈다. 악보와 함께 여는 오디오와
사용자가 직접 불러온 오디오를 구별한다. 파일 포함과 추출도 따로 확인한다.

현재 Studio는 재생 순서에 따라 각 마디의 첫 tick을 파일 초로 바꾼다.
빨리 읽으면 음높이가 올라간다. 리듬을 천천히 연습하거나
녹음과 악기 사이의 조율 차이를 고치려면 두 동작을 나눠야 한다.

- [Driedger와 Müller의 시간 변형 연구](https://www.mdpi.com/2076-3417/6/2/57)는
  겹치는 구간에서 파형이 비슷한 부분을 선택하는 방법을 다룬다.
  그림 6과 7에서 주기의 유지와 짧은 타격이 두 번 들리는 한계를 확인했다.
  음높이 보존은 일정한 합성음으로 재고 타격음과 화음은 따로 듣는다.
- [AudioWorkletProcessor.process](https://developer.mozilla.org/en-US/docs/Web/API/AudioWorkletProcessor/process)는
  오디오를 그리는 스레드에서 블록마다 동기로 호출된다.
  한 번에 주어지는 프레임 수를 가정하지 않는다.
- [주파수 필터](https://developer.mozilla.org/en-US/docs/Web/API/BiquadFilterNode)와
  [브라우저 안에서의 렌더링](https://developer.mozilla.org/en-US/docs/Web/API/OfflineAudioContext/startRendering)을
  사용하면 로컬 파일에 대한 필터 결과를 재생 전에 계산할 수 있다.
  원본과 처리한 표본을 함께 보관하므로 추가 메모리가 든다.

[alphaTab의 오디오 동기화](https://alphatab.net/docs/guides/audio-video-sync/)와
저장소가 사용하는 1.8.4 판독기·기록기의 GpifParser, GpifWriter도 대조했다.
첨부 파일의 바이트와 각 마디를 몇 번째 방문했는지, 처음의 여백과
점을 찍은 시각을 구별한다. 새 기보 전체를 다시 내보내면 알지 못하는
항목이 빠지므로 반주를 넣은 사본에서도 기존 GPIF와 나머지 파일을 유지한다.

이 기록은 문서와 재생 경로를 대조한 결과다. 제조사 엔진, 장치 음질이나
사용자의 실제 파일은 측정하지 않았다.
