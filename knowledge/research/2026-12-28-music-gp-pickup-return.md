# 못갖춘마디가 있을 때 다 카포의 도착 위치

2026년 12월 28일에 [Guitar Pro 8 반복과 이동 기호 안내](https://www.guitar-pro.com/docs/gp8/score/directions)의
Da Capo 절을 확인했다. 첫 마디가 못갖춘마디이면 곡을 처음 시작할 때만 연주한다.
다 카포로 돌아갈 때는 두 번째 마디에서 시작한다.
세뇨를 가리키는 지시는 그 표지가 있는 마디로 이동한다.

대시보드와 Music 애드온이 함께 쓰는 alphaTab 1.9.0의 경로를 확인했다.

1. [GPIF 판독기](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/importer/GpifParser.ts#L1367-L1369)는
   첫 마디의 `isAnacrusis`에 못갖춘마디 설정을 남긴다.
2. [이동 기호 정의](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/midi/MidiPlaybackController.ts#L177-L194)에서
   일반 다 카포와 Fine, 코다, 두 겹 코다로 가는 다 카포만 도착 표지가 없다.
3. [도착 마디 계산](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/midi/MidiPlaybackController.ts#L336-L358)은
   이 네 가지를 악보의 처음으로 돌린다. 이때 첫 마디의 종류를 읽지 않는다.
4. [MIDI 생성](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/midi/MidiFileGenerator.ts#L349-L381)은
   이 순서로 각 트랙의 음과 마디 시각을 함께 계산한다.
   Studio는 연주 마디와 MIDI를 [같은 호출](../../tools/alphatex/score-performance.mjs)에서 받는다.

다 카포가 가리키는 마디를 정할 때 첫 마디의 설정을 읽을 수 있다.
사용자가 직접 선택한 마디의 반복, 도돌이표의 시작점, 세뇨와 코다의 표지는 서로 다른 위치 정보다.
