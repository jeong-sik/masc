# v0.95.1에서 v0.96.0으로 업그레이드

v0.95.1에서 v0.96.0으로 올리기 전에 해당하는 항목을 확인하고, 기존 심의 결과의 전달을 마친 뒤 새 서버를 시작합니다. 전체 업그레이드와 롤백은 실행 검증 전입니다.

## 서버를 교체하기 전에

- `runtime.toml`에서 `workspace_memory_selection_enabled`, `workspace_memory_selection`, `tenant_corporation`을 제거합니다. 이 키가 남으면 새 서버가 설정을 읽지 못합니다. `workspace_memory_selection_enabled = false`는 v0.95.1의 기본 설정 파일에 들어 있으므로, 직접 설정한 적이 없어도 지워야 합니다.
- 원격 SSH endpoint에 `tenant_corporation`을 적었다면 새 서버를 시작하거나 `masc-exec-ssh-bootstrap`을 다시 실행하기 전에 원격 기기의 Keeper 폴더를 `tenants/<tenant_id>/corps/<법인>/keepers/`에서 `tenants/<tenant_id>/keepers/`로 옮깁니다. 먼저 실행하면 같은 이름의 빈 폴더가 생겨, 옮긴 폴더가 그 안에 들어갈 수 있습니다. 두 법인에 이름이 같은 Keeper가 있으면 옮길 자리가 겹치니 따로 확인합니다.
- 기억 기록에 `too_many_promotions`가 적힌 줄이 있으면 새 버전이 읽지 못합니다. 서버를 멈추고 `rg -l --glob '*.memory-log.jsonl' '"kind":"too_many_promotions"' <base-path>/.masc/config/keepers`를 실행해, 나온 파일을 다른 곳으로 옮깁니다. 그 Keeper는 저장된 기억을 그대로 둔 채 새 기록을 시작하고 턴 기록을 처음부터 다시 읽습니다.
- API로 `fusion` 채널 권한을 가진 토큰을 발급한 적이 있다면 `<base-path>/.masc/auth/authz.jsonl`에서 해당 발급 기록을 확인합니다. 해당 기록이 있으면 새 서버가 권한 기록 전체를 열지 못하며, 토큰을 폐기해도 발급 기록은 남습니다. 계정과 초대, 권한을 보존해야 한다면 설치를 보류하세요. 이 상태를 초기화하는 절차는 [v0.88→v0.89 안내서의 계정 기록](https://github.com/jeong-sik/masc/blob/1d9f4537986a81433b7772427ab195e6250b59c3/docs/guides/upgrade-0.88-to-0.89.ko.md)을 참고하세요.
- 오래된 도구 결과를 30일 넘게 보관해야 한다면 새 서버를 시작하기 전에 보관 기간(`[maintenance].jsonl_retention_days`)을 늘립니다.
- 새 서버는 시작할 때 판정이 Task에 전달된 지 14일이 지난 완료 검토 기록을 지웁니다. 더 오래 보관해야 한다면 새 서버를 처음 시작하기 전에 `[maintenance].completion_review_retention_days`를 늘립니다. 판정과 그 이유는 `.masc/verdicts`에 남습니다.
- 가상 법인 주식 거래소를 쓴 적이 있다면 `.masc/corporation-exchange-events.jsonl`을 `.masc` 밖으로 옮기거나 지웁니다. 새 서버는 이 파일을 읽지 않으며, 남아 있으면 오래된 도구 결과를 자동으로 정리하지 않습니다.
- 새 서버가 도구 결과를 하루 한 번 정리하므로 `masc-deployment-preflight-helper tool-blob-maintenance --delete-previous-candidates`는 실행하지 않습니다. 이 명령은 보관 기간을 보지 않아, 기록이 가리키지 않는 결과라면 최근 것도 지울 수 있습니다. v0.95.1에도 있던 명령입니다. (#65291에서 제거, v0.96.0에는 남아 있음)
- Linux 호스트에 `masc-firecracker`를 직접 만들어 설치했다면 옛 서버를 멈춘 뒤, 새 서버를 시작하기 전에 v0.96.0 소스에서 [호스트 준비](FIRECRACKER.md#호스트-준비)의 명령으로 다시 만듭니다. 그 명령은 `~/.local/bin`에 설치합니다. 다른 곳에 두었다면 서버의 `PATH`가 찾는 파일을 바꿉니다. 설치 스크립트는 이 파일을 갱신하지 않습니다. v0.95.1에서 만든 파일이 남아 있으면 `network_mode = "policy"`인 Firecracker Keeper가 `invalid or unavailable Firecracker policy listener or proxy environment` 오류로 켜지지 않습니다. v0.95.1로 되돌릴 때도 서버를 멈춘 뒤 v0.95.1 소스로 다시 만듭니다. (#65159, #65463)

## 기존 심의 결과를 전달한 뒤 배선 교체

1. v0.95.1에서 기존 심의 패치와 수신 대상을 켜 둔 상태로 새 질문을 보내는 쪽을 멈춥니다. 결과 전송 시점에 패치를 끄거나 지우면 받을 곳이 빠진 채 영수증이 `emitted`로 바뀔 수 있습니다.
2. `.masc/patchbay/fusion-receipts/`에서 영수증의 `phase.state`를 확인합니다. `dispatched`나 `terminal_pending_emit`가 남아 있으면 기존 버전에서 처리를 마칩니다. 읽지 못한 파일은 별도로 확인합니다. `emitted`에 더해 중요한 결과는 케이블 통과 기록과 수신처에서 확인합니다.
3. 진행 중인 심의가 중단돼 `dispatched`가 남았다면 **v0.95.1**에서 복구를 시도합니다. 이 버전을 재시작하면 중단된 건은 결과 불명 실패로 닫혀 전송됩니다. 기존 답변을 복원할 수 없으므로 해당 건의 종결과 수신을 따로 확인합니다.
4. 전달 확인이 끝나면 서버를 멈추고 배선을 교체합니다. `fusion:<이름>` 잭은 `panel:<이름>`으로 바꿉니다. 패치 ID, 시작 케이블 ID와 `preset`을 유지하며, 아래 표에 따라 새 흐름을 구성합니다.
5. `.masc/fusion/`, `.masc/fusion-runs.jsonl`, `.masc/fusion_delivery_obligations/`를 `.masc` 밖으로 옮겨 보관합니다. 하나라도 남으면 오래된 도구 결과의 자동 정리가 진행되지 않습니다. 옛 `fusion-receipts/`는 보관할 수 있으며, 새 서버는 `panel-receipts/`를 따로 사용합니다.

| v0.95.1 부품 | v0.96.0에서 잇는 방법 |
| --- | --- |
| `fusion_input` | `panel_input` |
| `fusion_panel` | 자리마다 `model`을 두고, 여러 답이 필요하면 `collect`에 연결하고 `min_answered`를 지정 |
| `fusion_judge` | 수집 결과를 `compare`에 연결 |
| `fusion_final` | 후속 `model`에서 최종 글 작성 |
| `fusion_output` | 원하는 모델·수집·비교의 결과를 `panel_output`에 연결 |

새 배선에서는 기존 `seat` 필드를 제거합니다. 성공과 저하 결과를 받을 곳을 각각 확인하고 나서 패치를 켭니다. [모델 흐름 배선하기](https://github.com/jeong-sik/masc/blob/1d9f4537986a81433b7772427ab195e6250b59c3/docs/guides/patchbay-walkthrough.md#모델-흐름-배선하기)

## 설치와 되돌리기 확인 항목

- 서버를 먼저 갱신하고 TUI와 대시보드, `scripts/keeper-council.py`를 같은 버전에 맞춥니다. 범위를 생략한 예약 이력 전체 정리 요청은 거절됩니다. (#65162, #65169, #65200, #65204)
- Docker Keeper에서 `network_mode = "inherit"`을 쓰면 새 컨테이너는 Docker 브리지 네트워크에 연결됩니다. 호스트의 `127.0.0.1`에만 열린 서비스를 쓰는 Keeper는 교체 전에 접속 경로를 확인합니다. 서버 설정 폴더가 붙은 옛 Docker 컨테이너가 남는 설치는 `masc_keeper_sandbox_stop`의 `container_kind=all` 적용 범위를 확인합니다. (#65119, #65177)
- 디자인 엔진과 작업자를 함께 교체합니다. 퀴즈를 쓰는 설치는 서버·워커·패키지·클라이언트 버전을 함께 맞춥니다. 재시작 시 출제 단계가 없는 대기 요청은 보류됩니다. (#64944, #65181)
- IDE 연동에서 `/api/v1/ide/lsp`, `/api/v1/ide/events`, `/api/v1/ide/presence`, `/api/v1/ide/asks`를 직접 호출하는 스크립트를 확인합니다. 문서 렌더러는 `masc document-renderer-setup`으로 다시 설치합니다. (#65249)
- 업그레이드 전에 기존 검증 기록과 MSX 저장본을 백업합니다. v0.96.0이 쓰는 검증 기록 v3와 새 MSX 저장 형식은 v0.95.1에서 열 수 없습니다. 컨테이너에서 MSX 워커를 실행한다면 `msx-machine` 0.2.8 이미지로 교체합니다. (#65174, #65199)
- 되돌리기 전에 `command_result`를 포함한 새 이력 행과 `category`를 포함한 서비스 선언을 확인합니다. 구버전은 이 형식을 읽지 못합니다. (#65268, #64968)
- v0.94.0으로 되돌릴 계획이라면 Goal 심사 판정의 이벤트 전달을 먼저 마칩니다. 전달 대기 중인 판정에 저장되는 `audit_pending` 필드를 v0.94.0은 거절합니다. v0.95.1부터 이 필드를 읽고, 재시작 시 기존 판정으로 전달을 재개합니다. (#64704)
- 이전 이진 도구 사용량 기록은 자동 변환되지 않습니다. 업그레이드 직후 과거 구간의 사용량을 비교할 때는 판독하지 못한 행을 나타내는 `usageCoverage`와 `usageSkipped`를 함께 확인합니다. (#64651)
