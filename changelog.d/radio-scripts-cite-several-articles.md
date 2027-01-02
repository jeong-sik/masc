### Changed

- **진행자 대본 하나에 기사를 넷까지 붙일 수 있어요**: `radio_speak`와 `radio_script_revise`는 `script_source` 대신 목록 `script_sources`를 받습니다. 시사 대담을 여는 말에는 패널에게 보낼 `panel_report`와 함께 붙일 수 있습니다. 패치로 판정하면 방송국이 기사마다 원문을 가져와 대본과 같이 넘기고, 모두 확인해야 승인됩니다. 「라디오 대본 판정」 템플릿은 기사 없이 뉴스를 전하는 대본을 쓴 사람에게 돌려보냅니다.

### Upgrade notes

- **라디오 방송국 패키지 발행 전후에 미녹음 대본을 확인하세요.** 이전 `script_source`가 남은 검수 대기·수정 요청·승인 후 녹음 대기 대본은 취소됩니다. 다음 MASC 릴리스 전에 `main`의 방송국 패키지를 먼저 발행할 때도 같은 절차를 따르세요.
  - 발행 전 승인된 대본의 녹음을 마치고, 운영자 CLI의 `scripts --script-id <id>`로 열린 대본마다 `history[0].copy.script_source`를 확인하세요.
  - 발행 후 운영자는 `scripts/radio-ctl.py`의 `scripts --include-closed`로 전체 작성자의 대본에서 `cancellation_reason`이 `draft_format_changed`인 항목을 찾으세요. `next_before`가 있으면 `--before <id>`로 계속 조회하세요. 일시 정지 등 LIVE 밖에서 발행했다면 해당 채널이 활성화된 상태에서 LIVE 재개 뒤 다시 확인하세요. 그사이 프로그램이 바뀌면 `programme_changed`로 먼저 닫힐 수 있습니다.
  - 취소 알림은 따로 오지 않습니다. 운영자가 해당 Keeper에게 취소된 대본을 알리면, 현재 프로그램의 진행자나 배정된 대타 Keeper가 `radio_speak`에 `script_sources`를 넣어 새 대본을 제출합니다. 운영자는 조회와 통지를 맡습니다. [발행 절차](https://github.com/jeong-sik/masc/blob/main/addons/radio/README.md#publishing-a-station-package-that-uses-script_sources)
