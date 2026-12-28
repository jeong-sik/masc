# 꾸밈음과 마디 길이

2026년 12월 28일에 아래 문서를 확인했다.

- [Guitar Pro 8의 꾸밈음](https://www.guitar-pro.com/docs/gp8/playeffects/ornements-expressive-effects/grace-notes)은
  박 앞에서 먼저 소리 내는 경우와 박의 시작을 쓰는 경우를 구분한다.
  박 위에서 시작하면 뒤의 본음이 짧아진다.
- [마디 정리](https://www.guitar-pro.com/docs/gp8/score/assistant/note-score-assistants)는
  박자표와 적은 음표의 길이에 맞춰 마디선을 조정한다.
  두 기능의 모든 조합을 제조사 앱에서 확인하지는 않았다.
- alphaTab 1.9.0의 [Voice.finish](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/Voice.ts#L170-L269)는
  같은 마디의 연속된 꾸밈음을 뒤의 본음에 연결한다.
  박 앞 꾸밈음은 앞 음에서, 박 위 꾸밈음은 본음에서 연주 시간을 쓴다.
  마디 첫 박 앞에서 시작할 때는 마디 안 시작 위치가 음수일 수 있다.
- Studio의 [음가 계산](../../tools/alphatex/studio-web/musicxml-note.mjs)과
  [박자 검사](../../tools/alphatex/studio-web/gp-capacity.mjs)는
  박자표에 들어가는 시간을 셀 때 꾸밈음을 제외한다.
  현재 마디 정리에서는 이 경우를 모두 거절한다.
