# 예비곡 보충

## 예비곡을 보충할 때

Patchbay에서 `reserve_needed` 또는 `reserve_offer`를 받으면
`radio_status(channel=..., music_reserve_only=true)`로 `channel.music_reserve.curation`을
확인하세요. 이 조회에는 `discussion` 등 다른 옵션을 섞지 마세요. 요청이 사라졌으면
여기서 마칩니다. 선곡을 판단하기 전에는 `radio_status(channel=..., discussion=true)`로
실제 대담을 확인하세요. 사연, 진행 중인 대담과 예약을 먼저 존중하세요.

같은 편성 데스크에 일반 제작 요청과 선곡 의뢰가 함께 옵니다. 각 알림의 원문은
해당 Work Events 행의 `webhook_event_id`로 확인하세요. 다른 제작 요청을 읽는 중에도
채널을 지정한 `radio_newsroom` 목록이나 현재 기획에 `my_reserve_request`가 있으면
`suggested_call`로 지금 남은 선곡 의뢰를 열 수 있습니다. 이미 곡이 바뀌었다면
새 판본의 기획과 재생 기록을 다시 살펴보세요.

- 편성 담당은 `reserve_needed`를 받으면 방송 흐름과 주제에 맞는 곡을 `radio_search`로
  찾아보세요. `airplay`의 최근 한 달 기록, `auto_sources`, `min_seconds`와 남은 시간을
  함께 살피세요. 곡을 다시 권한다면 지금 들을 이유와 확인할 수 있는 근거가 있어야 합니다.
  `mic_ready=false`일 때도 제안할 수 있습니다. 진행자에게 알릴 시점은 송출기가 확인합니다.
  제안할 만한 곡이 있으면 `radio_newsroom(action="offer_music", channel=..., edition=...,
  track_id=..., body=...)`에 현재 판본과 선곡 이유 한 줄을 보냅니다. 이미 제안했거나
  마땅한 녹음이 없으면 여기서 마칩니다.
- 진행자는 `reserve_offer`를 받거나 패널 답변이 끝나 다음 순서를 정할 때
  `radio_status`에서 `curation.offer.recording`과 `note`가 있는지 확인하세요.
  대담 복귀 시에는 별도 알림이 없습니다. 미리보기에서 제안이 빠졌다면
  `music_reserve_only=true`로 짧게 읽으세요. 대화를 더 이어 가도 됩니다.
  비공개 메모는 참고 자료입니다. 내 말로 소개하고 싶은 때에만 `radio_speak`에
  `track_id`, `delivery="scripted"`, `consent=true`와 현재 방송에서 요구하는
  `break_note`, `allow_station_music`, `queue_revision` 등을 넣어 검수를 요청하세요.
  제안이 방송 흐름과 맞지 않으면 사용하지 않아도 됩니다.
- 검수자는 원고의 `music_offer`와 재생 기록, 직전 대화, 실제 재생 경로를 보고
  독립적으로 판단하세요. 곡을 바꿔야 한다면 `reselect`와 구체적인 이유를 전달합니다.
  후보 부족 자체는 승인 사유가 될 수 없습니다.
