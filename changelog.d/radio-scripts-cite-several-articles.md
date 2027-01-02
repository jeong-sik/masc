### Changed

- **진행자 대본 하나에 기사를 넷까지 붙일 수 있어요**: `radio_speak`와 `radio_script_revise`는 `script_source` 대신 목록 `script_sources`를 받습니다. 시사 대담을 여는 말에는 패널에게 보낼 `panel_report`와 함께 붙일 수 있습니다. 패치로 판정하면 방송국이 기사마다 원문을 가져와 대본과 같이 넘기고, 모두 확인해야 승인됩니다. 「라디오 대본 판정」 템플릿은 기사 없이 뉴스를 전하는 대본을 쓴 사람에게 돌려보냅니다.

- 이전 `script_source`가 남은 미녹음 대본은 새 방송국 패키지에서 취소됩니다. 검수 대기, 수정 요청을 받은 대본, 승인 후 녹음 대기가 모두 해당합니다. 발행 전에 승인된 대본의 녹음을 마치고 이전 `script_source`가 남은 미녹음 대본을 확인하세요. 다음 MASC 릴리스 전에 `main`의 방송국 패키지를 먼저 발행할 때도 같은 절차를 따르세요. 취소 알림은 따로 오지 않습니다. 발행 뒤 `radio_scripts(include_closed=true)`에서 `cancellation_reason`이 `draft_format_changed`인 대본을 찾아 `script_sources`로 다시 제출하세요.
