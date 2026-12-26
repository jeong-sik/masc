---
rfc: "music-score-studio"
title: "한 구간을 악보에서 고르고 연주하며 Keeper에게 묻기"
status: Active
created: 2026-12-26
updated: 2026-12-26
author: jeong-sik
related: ["music-plays-through-a-player-of-our-own"]
---

# 한 구간을 악보에서 고르고 연주하며 Keeper에게 묻기

새 프로젝트에서 음을 넣어도 악보 탭이 열리지 않는다.
원본 Guitar Pro 악보를 그릴 때만 탭을 연다.
연습할 구간과 창작 질문에 쓸 구간도 따로 고를 필요가 없다.

## 편집

[Guitar Pro의 입력](https://www.guitar-pro.com/docs/gp8/basics/intro/quick-start)과
[구간 선택](https://www.guitar-pro.com/docs/gp8/basics/first-steps/click)을 참고했다.
[마디 관리](https://blog.guitar-pro.com/wp-content/uploads/2018/10/GuitarPro7-user-guide.pdf#page=24)처럼
곡의 마디를 넣을 때는 모든 트랙에서 같은 시간을 비운다.

- Studio의 음표 ID, 시작 tick, 길이, MIDI 높이, 세기를 그대로 쓴다.
  오선보와 TAB은 편집 중인 같은 트랙을 그린다.
  줄과 프렛은 튜닝과 카포를 반영한다.
  사용자가 고른 줄을 기억한다. 연주할 수 없는 음은 숨기지 않는다.
- 악보를 클릭하면 커서를 놓는다. 명시적인 입력으로 음표를 만든다.
  이동 중에는 미리 보여 주고 놓을 때 한 번 고친다.
  취소하면 바뀌지 않는다. 같은 건반이 겹치면 원래 편집 규칙을 쓴다.
- 구간은 시작 tick을 포함하고 끝 tick을 제외한다.
  박자표가 마디를 자르면 그 자리까지가 한 마디다.
  삽입과 복제는 다음 마디의 음과 구간을 함께 옮긴다.
  빈 마디도 저장과 MIDI 내보내기에서 길이를 지킨다.
  한 번의 편집을 한 번에 되돌린다.
- Guitar Pro 원본은 기존 alphaTab으로 읽는다.
  편집용 MIDI는 반복을 연주 순서대로 펼친 사본이다.
  각 음이 연주된 시점, 포트, 채널과 높이로 원본의 TAB을 찾는다.
  튜닝과 카포를 반영한 프렛이 같은 소리를 낼 때만 그 줄을 쓴다.
  원본 파일과 표기, 악기별 효과를 덮어쓰지 않는다.
- 저장본에 연주만으로 복원할 수 없는 표기 정보를 함께 둔다.
  다른 편집자가 쓸 때도 남겨야 한다. 같은 구간을 충돌 없이
  합칠 수 없으면 양쪽을 보존하고 사용자에게 알린다.

## 창작과 질문

[스케일 다이어그램](https://www.guitar-pro.com/docs/gp8/tools/scales-diagrams)과
[Cubase의 코드 트랙](https://www.steinberg.help/r/cubase-artist/15.0/en/cubase_nuendo/topics/midi_editors/midi_editors_musical_scales_chord_track_finding_t.html)을 참고했다.

- 현재 마디와 다음 마디의 화음을 구별한다. 코드 구성음과 음계를
  계산하고, 길게 머무르면 부딪힐 수 있는 음에는 근거를 붙인다.
  [어보이드 음](https://www.thejazzpianosite.com/jazz-piano-lessons/jazz-scales/selecting-scales/)도 입력하고 들어볼 수 있다.
- 사용자가 직접 고른 다른 곡과 비교한다. 음정과 리듬의 일치를
  나눠 보여 준다. 비교할 음이 모자라면 점수를 만들지 않는다.
  비교용 곡의 내용은 다른 Keeper에게 보내지 않는다.
- 질문은 프로젝트·저장 버전·트랙·구간과 함께 보낸다.
  해당 프로젝트에 초대한 Keeper를 고른다. 채팅을 시작하기 전에
  권한과 작업공간을 확인하고 대화의 답과 접수 상태를 구분한다.
  곡을 바꾸면 이전 답이 새 구간의 답으로 표시되지 않아야 한다.
  연주 제안은 기존 편곡 요청에서 듣고 사용자가 적용한다.

## 확인할 동작

1. 새 곡에서 같은 음을 다른 줄로 입력한다. 저장하고 다시 열어
   오선보, TAB, MIDI 내보내기와 실행 취소를 대조한다.
2. 박자 변화와 마디를 넘는 음이 있는 곡에서 구간을 고른다.
   마디 편집 뒤 원본과 편집본의 시간, 반복 범위와 실패를 확인한다.
3. 음이 없는 다음 마디, 연주 범위 밖의 음, 다른 조로 옮긴 곡,
   다른 해상도의 곡을 구분한다.
4. 허가한 Keeper의 답변, 권한 회수, 다른 요청의 응답과 연결
   중단을 시험한다. 운영 모델의 품질과 시험 응답은 따로 기록한다.

## 파일 교환

[alphaTab의 Gp7Exporter](https://alphatab.net/docs/reference/types/exporter/gp7exporter/)로
편집한 곡을 새 GP 파일로 만든다. 서버에서 다시 읽어 마디와 음높이,
시작, 길이를 대조한다. 음가로 표현할 수 없는 길이나 빈틈이 있으면
원인을 말하고 내보내지 않는다. 사용자는 MIDI로도 받을 수 있다.
이 결과는 악보 교환용이다. MIDI 자동화와 음색을 모두 담지는 않는다.

원본 GP 파일 덮어쓰기, Cubase 플러그인과 소리 복원, 전용 악보 조판 엔진 교체는 범위 밖이다.
