### Fresh state required

- 옛 패치의 `fusion:<이름>` 주소는 `panel:<이름>`으로 바꿉니다. `fusion_input`과 `fusion_output`은 `panel_input`과 `panel_output`입니다. 내부는 [모델 흐름 배선](docs/guides/patchbay-walkthrough.md#모델-흐름-배선하기)을 보고 다시 잇습니다. 옛 종류가 남으면 해당 패치가 거절되고 거기에 적힌 케이블은 울리지 않습니다.
- 기록 위치가 `.masc/panel/evidence/`와 `.masc/patchbay/panel-receipts/`로 바뀝니다. 옛 `.masc/fusion/`과 `.masc/patchbay/fusion-receipts/`는 자동으로 이관하지 않습니다. 서버를 멈추기 전에 새 질문 유입을 멈추고, 기존 영수증의 `phase.state`가 모두 `emitted`인지 확인합니다. `dispatched`나 `terminal_pending_emit`가 남은 상태에서 교체하면 아직 전달하지 못한 결과를 잃을 수 있습니다.
- `.masc/fusion/`, `.masc/fusion-runs.jsonl`, `.masc/fusion_delivery_obligations/`는 지우거나 `.masc` 밖으로 옮기세요. 하나라도 남아 있으면 오래된 도구 결과와 첨부 파일 정리가 아무것도 지우지 않습니다.
- 권한 채널 `fusion`이 없어졌습니다. 이 채널을 적어 발급한 토큰의 기록이 `.masc/auth/authz.jsonl`에 있으면 새 서버는 권한 기록 전체를 열지 않습니다. 대시보드는 이 채널을 적지 않으므로, API로 직접 발급한 적이 있을 때만 생깁니다. 설치하기 전에 `grep -c '"fusion"' <base-path>/.masc/auth/authz.jsonl`이 0인지 확인하세요. 0이 아니면 토큰을 폐기해도 발급 기록은 남습니다. 모든 계정과 초대, 권한을 잃어도 될 때만 `docs/guides/upgrade-0.88-to-0.89.ko.md`의 「계정 기록」대로 새로 시작하고, 아니면 설치하지 마세요.

### Changed

- Patchbay의 패널 심의를 특정 프리셋 이름 대신 `panel` 부품으로 부릅니다. Fusion은 이 부품으로 만든 예제 패치(`fusion-trio`, `fusion-quorum`, `fusion-council`)의 이름으로만 남습니다.
- GraphQL의 패널 모듈은 `PANEL`, 흐름 이름은 `panelPreset`입니다. 서버와 대시보드를 같이 교체하고 열려 있던 화면을 새로 고칩니다. 웹훅 본문의 `fusion_result`는 `panel_result`, 지표 `masc_fusion_judge_executions_total`은 `masc_panel_judge_executions_total`입니다.
- 옛 `fusion:` 잭이나 종류를 담은 통과 기록은 읽지 못한 줄로 세고 경고를 남깁니다. 옛 심의 케이블의 통과 이력은 화면에서 빠지고, 나머지 기록은 그대로 보입니다.
- 로그와 감사 기록에서 패널 자리의 호출은 `fusion_panel` 대신 `panel_seat`, 심판은 `fusion_judge` 대신 `panel_judge`로 적힙니다. `scripts/keeper-council.py` 출력의 `fusion_usage`는 `panel_usage`, `fusion`은 `panel`, `fusion_and_delivery_seconds`는 `panel_and_delivery_seconds`입니다.
- 비교 입력은 `config/prompts/panel.judge.md`의 `collection`과 `output_contract`에 들어갑니다. 기존 `fusion.judge.md`나 `panel.judge.md`를 직접 편집한 곳은 새 서식에 필요한 지시문만 옮깁니다. 예전 질문·답변·비교 슬롯을 쓰면 새 입력을 전달할 수 없습니다.

### Removed

- 호출별 사용량이 없는 옛 심의 기록(1판)을 읽는 코드를 지웠습니다.
