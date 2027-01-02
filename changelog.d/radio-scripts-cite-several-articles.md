### Changed

- **진행자 대본 하나에 기사를 여러 개 붙일 수 있어요**: `radio_speak`와 `radio_script_revise`는 `script_source` 대신 목록 `script_sources`를 받습니다. 시사 대담을 여는 말에는 패널에게 보낼 `panel_report`와 함께 붙일 수 있습니다. 패치로 판정하면 방송국이 기사마다 원문을 가져와 대본과 같이 넘기고, 모두 확인해야 승인됩니다. 「라디오 대본 판정」 템플릿은 기사 없이 뉴스를 전하는 대본을 쓴 사람에게 돌려보냅니다.

### Upgrade notes

- **라디오 방송국 패키지 발행 전후에 미녹음 대본을 확인하세요.** 이전 `script_source`가 남은 검수 대기·수정 요청·승인 후 녹음 대기 대본은 취소됩니다. 다음 MASC 릴리스 전에 `main`의 방송국 패키지를 먼저 발행할 때도 같은 절차를 따르세요.
  - 발행 전 승인된 대본의 녹음을 마치세요. 운영자 CLI `scripts/radio-ctl.py`에서 `scripts --include-closed`로 목록을 열고, `next_before`가 있으면 `--include-closed --before <id>`를 써 끝까지 조회하세요. 각 페이지에서 `in_review`와 `changes_requested`를 골라 `scripts --script-id <id>`로 상세 조회하고, `history[0].copy.script_source`가 있는 대본의 ID를 기록하세요.
  - 발행 후 같은 전체 목록에서 `cancellation_reason`이 `draft_format_changed`인 대본을 찾으세요. 발행 전에 기록한 ID로 `programme_changed`로 닫힌 대상도 대조하세요. LIVE 밖에서 발행했다면 활성화된 채널이 LIVE로 재개된 뒤 다시 확인하세요.
  - 취소 알림은 따로 오지 않습니다. 운영자가 해당 Keeper에게 취소를 알리고, 현재 진행자나 배정된 대타가 원 작성자와 다르면 `scripts --script-id <id>`로 조회한 `history[0].copy`의 본문과 출처를 재제출 담당자에게 비공개로 전달합니다. 현재 진행자나 대타 Keeper가 `radio_speak`에 `script_sources`를 넣어 새 대본을 제출합니다. [발행 절차](https://github.com/jeong-sik/masc/blob/main/addons/radio/README.md#publishing-a-station-package-that-uses-script_sources)
