### Fresh state required

- 패널 심의 부품의 이름이 바뀌었습니다. 옛 이름으로 적은 패치 파일은 그 파일만 거절되고, 거기 적힌 케이블은 울리지 않습니다. 다른 패치는 그대로 돕니다. 서버를 멈춘 뒤 `<base-path>/.masc/config/patches/`의 파일에서 `kind`를 `fusion_input` → `panel_input`, `fusion_panel` → `panel_answer`, `fusion_judge` → `panel_judge`, `fusion_final` → `panel_final`, `fusion_output` → `panel_output`으로, 주소 `fusion:<이름>`을 `panel:<이름>`으로 고칩니다.
- 심의 결과는 `.masc/panel/evidence/`와 `.masc/patchbay/panel-receipts/`에 새로 쌓입니다. 옛 `.masc/fusion/`과 `.masc/patchbay/fusion-receipts/`는 읽지 않고, 전달하지 못한 심의가 남아 있어도 알리지 않습니다. 서버를 멈추기 전에 `grep -L '"emitted"' <base-path>/.masc/patchbay/fusion-receipts/*.json`이 아무 파일도 적지 않는지 확인하세요. 적힌 파일은 `phase.state`가 `dispatched`나 `terminal_pending_emit`이고, 아직 결과를 전달하지 못한 심의입니다.
- `.masc/fusion/`, `.masc/fusion-runs.jsonl`, `.masc/fusion_delivery_obligations/`는 지우거나 `.masc` 밖으로 옮기세요. 하나라도 남아 있으면 오래된 도구 결과와 첨부 파일 정리가 아무것도 지우지 않습니다.
- 권한 채널 `fusion`이 없어졌습니다. 이 채널을 적어 발급한 토큰의 기록이 `.masc/auth/authz.jsonl`에 있으면 새 서버는 권한 기록 전체를 열지 않습니다. 대시보드는 이 채널을 적지 않으므로, API로 직접 발급한 적이 있을 때만 생깁니다. 설치하기 전에 `grep -c '"fusion"' <base-path>/.masc/auth/authz.jsonl`이 0인지 확인하세요. 0이 아니면 토큰을 폐기해도 발급 기록은 남습니다. 모든 계정과 초대, 권한을 잃어도 될 때만 `docs/guides/upgrade-0.88-to-0.89.ko.md`의 「계정 기록」대로 새로 시작하고, 아니면 설치하지 마세요.

### Changed

- Patchbay의 패널 심의를 특정 프리셋 이름 대신 `panel` 부품으로 부릅니다. Fusion은 이 부품으로 만든 예제 패치(`fusion-trio`, `fusion-quorum`, `fusion-council`)의 이름으로만 남습니다.
- GraphQL에서 `FUSION`은 `PANEL`, `FUSION_PANEL`은 `PANEL_ANSWER`, 나머지 `FUSION_*`은 `PANEL_*`, `fusionPreset`과 `fusionMember`는 `panelPreset`과 `panelMember`입니다. 대시보드와 서버는 같은 판이어야 합니다. 판이 섞이면 Patchbay 조회가 실패하므로, 서버를 새로 켠 뒤 열려 있던 대시보드를 새로 고치세요. 웹훅 본문의 `fusion_result`는 `panel_result`, 지표 `masc_fusion_judge_executions_total`은 `masc_panel_judge_executions_total`입니다.
- 옛 `fusion:` 잭이나 종류를 담은 통과 기록은 읽지 못한 줄로 세고 경고를 남깁니다. 옛 심의 케이블의 통과 이력은 화면에서 빠지고, 나머지 기록은 그대로 보입니다.
- 로그와 감사 기록에서 패널 자리의 호출은 `fusion_panel` 대신 `panel_seat`, 심판은 `fusion_judge` 대신 `panel_judge`로 적힙니다. `scripts/keeper-council.py` 출력의 `fusion_usage`는 `panel_usage`, `fusion`은 `panel`, `fusion_and_delivery_seconds`는 `panel_and_delivery_seconds`입니다.
- 심판 프롬프트 파일은 `config/prompts/panel.judge.md`입니다. 고쳐 쓰던 `fusion.judge.md`가 있으면 이름을 바꾸세요. 고치지 않았다면 서버가 새 파일을 채웁니다.

### Removed

- 호출별 사용량이 없는 옛 심의 기록(1판)을 읽는 코드를 지웠습니다.
