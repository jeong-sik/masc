### Fresh state required

- 패널 심의 부품의 이름이 바뀌었습니다. 옛 이름으로 적은 패치 파일은 그 파일만 거절되고, 거기 적힌 케이블은 울리지 않습니다. 다른 패치는 그대로 돕니다. 서버를 멈춘 뒤 `<base-path>/.masc/config/patches/`의 파일에서 `kind`를 `fusion_input` → `panel_input`, `fusion_panel` → `panel_answer`, `fusion_judge` → `panel_judge`, `fusion_final` → `panel_final`, `fusion_output` → `panel_output`으로, 주소 `fusion:<이름>`을 `panel:<이름>`으로 고칩니다.
- 심의 결과는 `.masc/panel/evidence/`와 `.masc/patchbay/panel-receipts/`에 새로 쌓입니다. 옛 `.masc/fusion/`과 `.masc/patchbay/fusion-receipts/`는 읽지 않으므로, 진행 중인 심의가 끝나고 결과가 전달된 뒤 서버를 멈추세요. 업데이트 전에 옛 영수증 JSON의 `phase.state`가 `dispatched` 또는 `terminal_pending_emit`인 항목이 남아 있는지 확인하세요. 새 서버는 이 영수증을 복구하지 않습니다. 옛 기록은 필요하면 별도로 보관하세요.

### Changed

- Patchbay의 패널 심의를 특정 프리셋 이름 대신 `panel` 부품으로 부릅니다. Fusion은 이 부품으로 만든 예제 패치(`fusion-trio`, `fusion-quorum`, `fusion-council`)의 이름으로만 남습니다.
- GraphQL에서 `FUSION`은 `PANEL`, `FUSION_PANEL`은 `PANEL_ANSWER`, 나머지 `FUSION_*`은 `PANEL_*`, `fusionPreset`과 `fusionMember`는 `panelPreset`과 `panelMember`입니다. 웹훅 본문의 `fusion_result`는 `panel_result`, 지표 `masc_fusion_judge_executions_total`은 `masc_panel_judge_executions_total`입니다.
- 옛 `fusion:` 잭이나 종류를 담은 통과 기록은 화면에서 빠집니다. 로그와 감사 기록의 `fusion_panel`은 `panel_seat`로, 심의 스크립트 출력의 `fusion_usage`는 `panel_usage`로 바뀝니다.
- 심판 프롬프트 파일은 `config/prompts/panel.judge.md`입니다. 고쳐 쓰던 `fusion.judge.md`가 있으면 이름을 바꾸세요. 고치지 않았다면 서버가 새 파일을 채웁니다.

### Removed

- 호출별 사용량이 없는 옛 심의 기록(1판)을 읽는 코드를 지웠습니다. 기존 권한 기록의 `fusion` 채널은 계속 읽습니다.
