# 못갖춘마디와 자유 박자를 포함하는 구간의 박자 정리

2026년 12월 28일에 Guitar Pro 8 안내와 Studio의 마디 계산을 확인했다.

- [박자표 설정의 Anacrusis](https://www.guitar-pro.com/docs/gp8/score/project/score-setup/keys)는
  곡의 첫 마디가 박자표보다 짧아도 오류로 표시하지 않게 한다.
- [마디 기호의 Free Time](https://www.guitar-pro.com/docs/gp8/score/note/symbols/bars)은
  연주자가 박에 얽매이지 않고 도입부나 카덴차를 연주할 때 쓰는 기호다.
- [마디 정리 도구](https://www.guitar-pro.com/docs/gp8/score/assistant/note-score-assistants)는
  기보한 음가와 박자표에 맞춰 마디를 나눈다.
  이 안내만으로 두 종류의 마디가 섞인 구간의 세부 동작은 확인할 수 없다.

Studio의 [못갖춘마디](2026-12-28-music-gp-pickup.md)는 모든 보표를 함께 읽어 길이를 정한다.
한 성부만 보고 박자표 길이로 채우면 다른 트랙의 첫 강박까지 밀린다.
[박자 검사](../../tools/alphatex/studio-web/gp-capacity.mjs)는 이미 두 마디를
일반 마디와 구별하고 쉼표를 채울 때 건드리지 않는다.
같은 구간에서 박을 옮기는 동안에도 그 경계를 지키면 잘못된 이동을 피할 수 있다.
