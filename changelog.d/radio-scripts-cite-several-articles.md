### Changed

- **진행자 대본 하나에 기사를 넷까지 붙일 수 있어요**: `radio_speak`와 `radio_script_revise`는 `script_source` 대신 목록 `script_sources`를 받습니다. 시사 대담을 여는 말에는 패널에게 보낼 `panel_report`와 함께 붙일 수 있습니다. 패치로 판정하면 방송국이 기사마다 원문을 가져와 대본과 같이 넘기고, 모두 확인해야 승인됩니다. 「라디오 대본 판정」 템플릿은 기사 없이 뉴스를 전하는 대본을 쓴 사람에게 돌려보냅니다. 새 판을 게시할 때 `script_source`를 붙인 채 검수를 기다리던 대본은 `draft_format_changed`로 닫히니, 쓴 사람이 `script_sources`로 다시 냅니다.
