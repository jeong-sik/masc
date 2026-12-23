---
rfc: "operator-quota-under-accounts"
title: "운영자 계정 한도는 설치 모드가 아니라 계정 주인으로 가른다"
status: Draft
created: 2026-12-03
updated: 2026-12-03
author: vincent
related: ["a-restarted-server-reads-the-stored-usage-reports", "#53911", "#56432", "#56523", "#56530"]
---

# RFC operator-quota-under-accounts: 운영자 계정 한도는 설치 모드가 아니라 계정 주인으로 가른다

## 0. 요약

- 12-03 09:48 KST 에 운영 서버를 0.83.26(`58ee59ca`)으로 다시 켰다. 그 뒤 TUI 와 대시보드의 Quotas 가 비었다. 31개 계정이 모두 `not_reported_since_start` 이고 window 가 0개다.
- 원인은 `Runtime_account_access.is_multi_account ()` 조건이다. #53911 은 다계정 설치에서 한도 기록과 읽기를 통째로 껐다. 사람 계정의 사용량이 운영자 장부에 섞이지 않게 하려던 것이다.
- #56530 이 단일 사용자 서버를 지운 뒤로 모든 서버가 다계정이다. 그래서 운영자 계정 한도도 버린다.
- 전제: 모든 서버는 다계정이고, 그 안에서 operator fleet 과 사람 Keeper 가 같이 돈다(§2.5). §8 은 이 전제로 다시 볼 자리 28곳을 나눈다.
- 고침: 세 자리의 질문을 "다계정 설치인가"에서 "이 계정의 주인이 사람인가"로 바꾼다. 사람 계정을 가르는 함수는 이미 있다.
- 보이기: 운영자 계정 이름과 한도는 admin 에게만 준다. 공개 읽기 문서 `/api/v1/runtime/resolved` 에는 넣지 않는다.
- 계정 화면(`@`)은 지금 로그인한 사람의 provider 계정만 보여 준다. admin 에게는 운영자 계정도 보여 준다. 추가·변경·삭제는 이미 있는 admin Setup route 를 쓴다.
- §9 의 세 질문은 12-03 에 정했다. admin 만 보고, 새 admin route 를 두고, key 파일은 `.masc/accounts/` 밖에 둔다.

## 1. 관측

서버가 09:48 에 켜진 뒤, TUI 가 쓰는 로컬 operator 세션으로 세 API 를 읽었다. 진단 스크립트는 자격 증명을 출력하지 않는다.

| 읽은 것 | 결과 |
|---|---|
| `GET /api/v1/auth/whoami` | 200. principal `human`, role `admin`, binding `session`. TUI RBAC 의 `Manage_own_provider` 를 통과한다. |
| `GET /api/v1/runtime/resolved` | 200, 243,374 바이트. `provider_usage_windows` 31줄. 모두 `state=not_reported_since_start`, `credential_state=person_scoped`, window 0개다. |
| `GET /api/v1/auth/provider-accounts` | 200. `provider_accounts` 0개, `runtimes` 0개. |

디스크의 사용량 기록(`~/me/.masc/provider_usage_history/`)도 같은 때 멈췄다.

| 파일 | 관측 수 | 처음 | 마지막 |
|---|---|---|---|
| `2026-12/02.jsonl` | 7,487 | 12-02 09:00 | 12-03 08:58 |
| `2026-12/03.jsonl` | 73 | 12-03 09:00 | 12-03 09:48 |

- 지금 서버(PID 45637)는 12-03 09:48:25 에 켜졌다. 그 전 시작 기록은 `masc-start-20261202T184601Z.log`(12-03 03:46 KST)다.
- #56530 은 12-02 21:03Z(12-03 06:03 KST)에 병합됐다. 09:48 빌드가 #56530 을 담은 첫 운영 빌드다.
- 31줄은 TUI decoder(`wire_runtime.ml` `decode_account_usage`)가 아는 값만 쓴다. `person_scoped` 와 `not_reported_since_start` 도 아는 값이다.
- 대시보드도 같은 route 를 읽는다.
  - Quotas(`dashboard/src/workspaces/runtime/quotas-tab.ts`)는 두 route 를 다 읽는다.
  - 개인 Keeper 화면(`personal-keepers-workspace.ts`)은 `provider-accounts` 를 읽는다.

## 2. 원인

### 2.1 다계정이 모든 서버의 모양이 됐다

`server_accounts.ml:660` 이 서버 시작 때 `Runtime_account_access.Multi_account` 를 publish 한다. #56530 뒤로 서버에는 다른 모양이 없다. `Host_tool` 은 CLI 도구(`bin/masc_cli_antigravity.ml`, `bin/fusion_run.ml` 등)만 publish 한다. 그래서 서버 프로세스에서 `is_multi_account ()` 는 늘 참이다.

### 2.2 세 자리가 운영자 계정도 사람 계정처럼 다룬다

| 자리 | 하는 일 | `is_multi_account ()` 가 참이면 |
|---|---|---|
| `runtime_provider_usage_window.ml:1596` `is_person_or_multi_account_scope` | `record`(1605)와 `restore`(1645)의 조건 | 모든 scope 의 보고를 버린다. 시작할 때 디스크 기록도 읽지 않는다. |
| `runtime_provider_usage_read.ml:704` `http_read_of_runtime` | provider HTTP 사용량 읽기 | 모든 runtime 에서 `None` 이다. 읽기를 시작하지 않는다. |
| `server_dashboard_runtime_resolved_json.ml:45` `runtime_credential_state` | 응답의 `credential_state` | 모든 runtime 이 `person_scoped` 다. key 가 없거나 설정이 빠진 runtime 도 가려진다. |

Claude Code 의 `rate_limit_event` 도 `record` 를 지나므로 같이 버려진다.

### 2.3 왜 이 조건이 들어갔나

#53911(11-20 병합)의 목표는 이렇다. 사람의 turn 과 runtime 은 운영자의 사용량 파일과 한도 목록에 쓰지 않는다. 그때 다계정 설치는 사람 Keeper 가 도는 따로 된 모양이었다. 그래서 설치 모드 하나로 막았다.

그 뒤 두 변경이 전제를 바꿨다.

- #56523: 다계정 설치에서 운영자 Keeper 와 사람 Keeper 가 같이 돈다.
- #56530: 모든 서버가 다계정이다.

이제 다계정 설치에도 운영자 계정이 있다. 그런데 세 자리는 여전히 설치 모드로 가른다.

### 2.4 계정 화면이 빈 이유

`@` 계정 화면은 `/api/v1/auth/provider-accounts` 를 읽는다. 이 route 는 로그인한 사람이 `.masc/accounts/` 아래에 가진 provider 계정만 준다. 운영자 계정 31개는 runtime.toml 에 선언돼 있어서 목록이 0개다. 바꾸거나 지우거나 자세히 볼 줄이 없다.

`K`(키 추가)와 `l`(로그인)은 열린다. 하지만 거기서 만드는 것은 사람 계정이다. Keeper 가 쓰는 운영자 계정이 아니다.

Quotas 줄 이름은 `account:1`~`account:31` 이다(`server_dashboard_runtime_resolved_json.ml:526`). 공개 읽기 문서라서 계정 home 과 key 파일 경로를 숨긴 것이다. 그래서 admin 도 어느 줄이 어느 계정인지 모른다.

### 2.5 전제: 모든 서버는 다계정이고 operator fleet 이 같이 돈다

이 RFC 와 뒤따르는 설계는 이 전제에서 시작한다.

- 서버는 늘 다계정이다. 다계정은 특별한 설치가 아니다.
- 그 안에서 운영자 Keeper(operator fleet)와 사람 Keeper 가 같이 돈다. 둘 중 하나만 도는 서버를 따로 두지 않는다.
- 그래서 서버 코드가 "다계정인가"를 물으면 답은 늘 같다. 다른 답을 가정한 분기는 운영 서버에서 돌지 않는다.
- 남는 질문은 "이 계정·Keeper·home 의 주인이 운영자인가 사람인가"와 "이 호출자의 role 이 무엇인가"다.

## 3. 목표와 비목표

목표:

- G1. runtime.toml 이 선언한 운영자 계정의 한도를 다시 기록하고, 시작할 때 복원하고, HTTP 로 읽는다.
- G2. admin 은 Quotas 의 각 줄이 어느 계정인지 안다.
- G3. admin 은 계정 화면에서 운영자 계정을 보고, 추가·변경·삭제한다.

비목표:

- 사람 계정 한도를 운영자 장부에 기록하지 않는다. #53911 과 #56432 의 경계를 그대로 둔다.
- admin 이 아닌 멤버에게 운영자 계정 이름을 보여 주지 않는다.
- 새 상태나 Gate 를 더하지 않는다.
- Keeper build 정리와 Librarian Memory writer 는 다루지 않는다(§8).

## 4. 설계

### 4.1 주인은 계정이 말한다

사람 계정을 가르는 판정은 이미 있다.

| 입력 | 판정 |
|---|---|
| quota scope 의 credential 경로 | `Runtime_account_access.is_person_home path` (`Layout.under_persons`) |
| runtime execution | `Runtime_execution.is_person_execution` |
| Agent_core 의 sealed credential | `Runtime_account_access.is_person_api`, `api_credential_kind = Person_scoped` |

세 자리에서 `|| Runtime_account_access.is_multi_account ()` 를 지운다. `is_person_or_multi_account_scope` 는 `is_person_scope` 가 된다. 운영자 계정은 단일 사용자 서버 때와 같은 길로 간다. 사람 계정은 지금처럼 버린다.

이 설계는 한 가지를 전제한다. 사람이 쓰는 credential 은 늘 사람 scope 로 들어온다.

지금 코드는 이 전제를 한 곳에서 어긴다.

- Claude·Codex CLI 의 사람 runtime 은 `.masc/accounts/` 아래 home 을 scope 로 갖는다. `is_person_home` 이 가른다.
- 사람 API key runtime 은 `person_key_admission ~provider_id` 로 `Provider_row <provider id>` scope 를 받는다(`runtime_credential_selection.ml:74-78`, `runtime_adapter.ml:1279-1283`).
  - 사람 template 은 그 provider id 를 사람의 계정 id 로 바꾼다(`runtime_person_template.ml:119-131`). 그래서 scope 에 계정 id 는 담기지만, 사람 것이라는 표시는 없다.
  - scope 에 경로가 없어서 `is_person_home` 으로도 가를 수 없다.
  - 사람끼리는 계정 id 가 달라 scope 가 겹치지 않는다. 계정 id 와 같은 id 의 운영자 행이 있으면 그 행과 겹친다.
  - 이 scope 의 사용량이 지금 장부에 들어가지 않는 것은 두 가지 때문이다. HTTP 읽기 입구가 runtime 을 보고 막고(`http_read_of_runtime` 의 `is_person_execution`), `record` 가 다계정 서버의 모든 scope 를 버린다. `record` 자신은 이 scope 를 사람 것으로 알아보지 못한다. 그래서 `is_multi_account ()` 조건만 지우면 사람의 사용량이 운영자 장부에 들어갈 길이 생긴다.

결정(12-03): 2층은 scope 가 주인을 말하게 바꾼다.

- `Runtime_quota_window.scope` 에 `Person_api_key of provider_account_id` 를 더한다. `person_key_admission` 이 이 scope 를 만든다.
- `is_person_scope` 는 scope variant 를 모두 따지는 `match` 로 가른다.
  - `Person_api_key` 는 사람이다.
  - `Official_client_home`·`Credential_file` 은 경로가 `.masc/accounts/` 아래면 사람이다.
  - `Provider_row`·`Credential_env` 는 운영자다.
- scope 만 보고도 사람 것인지 안다. 계정 id 와 같은 id 의 운영자 행과도 겹치지 않는다.

2층 시험이 이 전제를 고정한다(§6).

`is_multi_account ()` 를 쓰는 다른 자리는 그대로 둔다. 인증, MCP transport, internal keeper token 같은 자리는 정말 다계정 RBAC 를 묻는다.

### 4.2 누가 보나 (결정: admin 만, 새 route)

공개 읽기 route 두 곳이 운영자 계정 사용량을 보낸다.

| route | 지금 보내는 것 |
|---|---|
| `GET /api/v1/runtime/resolved` | `provider_usage_windows_since`, `provider_usage_windows`(계정마다 `account:N`, `scope_id`, provider, state, window) |
| `GET /api/v1/dashboard/provider-usage-history` | 계정 `scope_id` 별 사용량 기록 |

결정(12-03): 운영자 계정 사용량은 admin 만 본다. 새 admin route 로 옮긴다.

- `GET /api/v1/runtime/accounts` 를 새로 둔다. 권한은 `Token_permission CanAdmin` 이다. `/api/v1/runtime/config/raw`, `/api/v1/setup/inventory` 와 같다.
- 지금 `provider_usage_windows` 줄에 있는 필드는 그대로 준다. 두 필드를 더한다.
  - `credential_source`: 계정이 어디서 왔는지. 종류(`env`·`file`·`official_client_home`·`provider_row`)와 env 이름이나 파일 경로를 준다. credential 값은 보내지 않는다.
  - `runtime_ids`: 이 계정을 쓰는 runtime id. 같은 snapshot 에서 계산한다. 그래서 TUI 와 대시보드는 응답마다 번호가 바뀌는 `account:N` 으로 잇지 않는다.
- `/api/v1/runtime/resolved` 에서 `provider_usage_windows_since` 와 `provider_usage_windows` 를 뺀다.
- `/api/v1/dashboard/provider-usage-history` 의 권한을 `CanAdmin` 으로 바꾼다.
- TUI 와 대시보드는 admin 일 때만 두 route 를 읽는다. 다른 멤버의 Quotas 에는 읽지 못하는 이유가 한 줄로 보인다. 대시보드는 "운영자 계정 한도는 admin 만 봅니다" 라고 쓰고, TUI 는 RBAC 거절 이유를 쓴다.
- 멤버가 읽는 route 는 credential 의 종류만 준다. `/api/v1/providers` 와 `/api/v1/dashboard/runtime-probe` 의 `auth_kind` 는 `env`·`file`·`inline`·`none` 이다. env 이름과 파일 경로는 이 admin route 에만 있다.
- runtime 이 쉬는 이유와 풀리는 시각은 공개 문서에 남긴다(12-03 결정). `/api/v1/runtime/resolved` 의 `quota_rest` 와 Keeper roster 의 `release_at` 이다.
  - 멤버도 자기 Keeper 가 그 runtime 을 언제 다시 쓰는지 알아야 한다.
  - 사용률과 credential 출처는 여기에 보이지 않는다.
- provider 로그인 email 과 plan 은 이미 `/api/v1/setup/inventory` 의 `account_emails` 에 있다. 새 route 에 다시 넣지 않는다. 화면이 `providers` 로 둘을 잇는다.

고르지 않은 안: 공개 문서 안에서 role 마다 다르게 투영한다. Public_read handler 는 호출자를 받지 않아서 route 배선부터 바꿔야 한다. 공개 문서는 누가 읽든 같고, 사적인 내용은 권한이 있는 route 에만 두는 쪽이 단순하다.

### 4.3 계정 화면

- admin 이 `@` 를 열면 두 묶음이 보인다. 「내 계정」은 지금의 provider-accounts 다. 「운영자 계정」은 §4.2 route 와 setup inventory 다.
- 운영자 계정 줄에서 Enter 를 누르면 자세히 보기가 열린다. 한도 window, `source`, 이 계정을 쓰는 runtime 과 Keeper, credential 상태, 로그인 email 과 plan 이 나온다.
- 추가·변경·삭제는 이미 있는 admin Setup route 를 쓴다. 새 쓰기 route 는 만들지 않는다.

| 할 일 | route | 하는 일 |
|---|---|---|
| API key 추가·교체 | `POST /api/v1/setup/credential` | key 를 사용자 설정 디렉터리의 `credentials/` 에 0700 으로 쓰고, runtime.toml provider 가 그 파일을 가리키게 한다(`Runtime_setup_credentials`). |
| 로그인 계정 추가 | `POST /api/v1/setup/host-accounts/login` | provider 로그인 흐름을 시작한다. |
| 삭제 | `POST /api/v1/setup/accounts/removal` → `POST /api/v1/setup/accounts/remove` | 지울 내용을 먼저 보여 주고, 확인을 받은 뒤 runtime.toml 에서 지운다. |

- 쓰기는 모두 `runtime_config_write` audit 에 남는다. 운영 값은 TOML 에 둔다는 원칙을 따른다.
- key 파일은 `.masc/accounts/` 밖에 둔다(결정 12-03). `Runtime_setup_credentials` 가 쓰는 자리가 이미 밖이다.

## 5. 층

| 층 | 바꾸는 것 | 사용자에게 보이는 것 |
|---|---|---|
| 1 | §4.2 admin route 와 history route 권한. 공개 문서에서 `provider_usage_windows` 를 뺀다. TUI 와 대시보드가 admin route 를 읽는다. 바뀌는 파일은 서버·TUI·대시보드와 그 시험을 합쳐 25개쯤이다. | admin 의 Quotas 줄에 계정 출처가 붙는다. 다른 멤버의 Quotas 는 안내 한 줄이다. |
| 2 | §4.1 세 자리에서 `is_multi_account ()` 를 지운다. | 운영자 계정 한도가 다시 찬다. 재시작 뒤 디스크 기록도 읽는다. |
| 3 | §4.3 계정 화면의 운영자 계정 묶음과 자세히 보기 | `@` 에서 운영자 계정이 보인다. |
| 4 | §4.3 추가·변경·삭제를 Setup route 에 잇는다 | `@` 에서 운영자 계정을 더하고 바꾸고 지운다. |

1층을 2층보다 먼저 둔다. 2층만 먼저 병합하면 운영자 한도가 공개 문서로 나간다. 지금 `~/me` 에는 사람이 한 명이라 위험은 작지만, 순서를 바꿀 이유도 없다.

## 6. 검증

2층 시험은 `Multi_account` 를 publish 한 상태에서 본다.

- 운영자 TOML scope 의 보고는 기록되고, `restore` 로 돌아온다.
- `.masc/accounts/<id>/` home 을 가진 사람 scope 의 보고는 버려진다.
- 운영자 runtime 의 `http_read_of_runtime` 은 `Some` 이고, 사람 runtime 은 `None` 이다.
- 운영자 runtime 의 `credential_state` 는 `configured`·`missing` 같은 실제 상태다. 사람 runtime 은 `person_scoped` 다.
- 사람 API key runtime 의 scope 는 `Person_api_key` 다. 그 scope 로 `record` 를 불러도 버려진다.
- 사람 API key scope 는 template 에서 만든 운영 경로(`of_person_template`)에서도 그 사람의 계정을 말한다. 같은 template 의 다른 사람, 계정 id 와 같은 id 의 운영자 행과 scope 가 다르다.

1층 시험:

- admin 이 아닌 세션은 `/api/v1/runtime/accounts` 와 `/api/v1/dashboard/provider-usage-history` 에서 403 을 받는다.
- admin route 의 줄마다 `runtime_ids` 가 같은 snapshot 의 runtime 을 가리킨다.
- 공개 문서에 `provider_usage_windows` 키가 없다.

운영 확인(배포 뒤):

- `provider_usage_history/2026-12/<날짜>.jsonl` 에 새 관측이 쌓인다.
- admin route 에서 `state=reported` 인 계정 수가 0 보다 크다. §1 의 진단 스크립트로 센다.

## 7. 위험

- 사람 credential 이 운영자 scope 로 들어오면 사람 사용량이 운영자 장부에 섞인다. #53911 이 막으려던 것이다.
  - credential 경로가 없는 scope(`Provider_row`, `Credential_env`)는 운영자로 본다.
  - 사람 API key runtime 이 이 길로 들어온다(§4.1). 2층은 `Person_api_key` scope 로 이 길을 막는다.
  - 그 뒤에 `Provider_row`·`Credential_env` 를 만드는 곳이 운영자 provider 행뿐인지 2층 PR 에서 호출처를 세어 확인한다.
  - 리뷰에서 credential 선택 → 호출 → 보고 경로를 다시 본다.
- 2층은 시작할 때 디스크 기록을 복원한다. 12-03 09:48 까지의 관측이 돌아온다. 오래된 window 는 `observed_at` 으로 나이를 보인다.
- 1층은 공개 문서의 모양을 바꾼다. 공개 문서의 `provider_usage_windows` 를 읽는 곳이 TUI 와 대시보드뿐인지 다시 셌다. `lib/`·`bin/`·`scripts/`·`config/` 에 다른 독자는 없다(#56666 병합 뒤 독립 리뷰).

## 8. §2.5 전제로 다시 볼 자리

TUI 밖에서 `is_multi_account ()`·`current_multi_account_zone ()` 를 부르는 곳은 16개 파일, 28곳이다(`origin/main` `0a1195800b4c6`, 정의 3줄 제외). `origin/main` `6fa9a8638afd8` 에서 다시 세도 같다. 전제에 따라 셋으로 나눈다.

| 무리 | 곳 | 지금 | 할 일 |
|---|---|---|---|
| 계정 주인을 설치 모드로 물음 | `runtime_provider_usage_window.ml` 1, `runtime_provider_usage_read.ml` 1, `server_dashboard_runtime_resolved_json.ml` 4 | 운영자 계정도 사람 계정처럼 다룬다 | 이 RFC 2층 |
| operator fleet 유지보수를 끔 | `server_bootstrap_maintenance.ml` 2, `server_keeper_build_maintenance.ml` 1 | Keeper build 정리는 09:48 부터 운영자 Keeper 에서도 돌지 않는다. Memory pulse 는 운영자 Keeper 에게 돈다 | build 정리는 따로 잰 뒤 이슈 |
| RBAC·신원 | 나머지 11개 파일, 19곳 | 다계정 쪽 분기가 맞게 돈다. 반대쪽 분기는 운영 서버에서 돌지 않는다 | 반대쪽 분기는 `Test_operator` 시험만 지난다. 지울지 따로 본다 |

operator fleet 유지보수 두 가지:

- Keeper build 정리: `server_bootstrap_maintenance.ml:466-470`, `server_keeper_build_maintenance.ml:167`.
  - `docs/design/multi-account-host-maintenance.md` 는 다른 사람 home 을 돌지 않으려고 껐다고 적는다.
  - 운영자 Keeper 의 build 결과도 같이 정리되지 않는다. 운영자 Keeper 만 도는 정리로 나눌 수 있다.
  - 실제로 무엇이 깨졌는지는 아직 재지 않았다(확인 필요). 재 보고 깨졌으면 따로 이슈로 연다.
- Librarian Memory writer pulse: 모든 서버가 운영자 Keeper 에게 보낸다(`Keeper_memory_writers.pulse`). 사람 Keeper 에게는 보내지 않는다(RFC librarian-call-only-proposes §8.6). 사람 Keeper 의 turn 이 끝날 때는 아직 writer 가 생긴다.
  - 답을 받지 못한 writer 는 쉬고, 다시 묻게 하는 정기 사건은 pulse 뿐이다. pulse 가 없는 동안 그런 Keeper 의 turn 은 대개 서버를 다시 켤 때까지 읽히지 않았다.
  - 12-14 부터 12-23 까지, 다른 Keeper 는 읽히는데 한 Keeper 만 한 시간 넘게 멈춘 일이 23번이었다(중앙값 3.4시간). 셋은 다른 원인이다. 나머지 20번이 모두 이 원인인지는 기록으로 가를 수 없다.

## 9. 정한 것 (12-03)

1. 운영자 계정 한도는 admin 만 본다.
2. admin 읽기는 새 route `GET /api/v1/runtime/accounts` 로 둔다. 공개 문서를 role 별로 다르게 투영하지 않는다.
3. 운영자 key 파일은 `.masc/accounts/` 밖에 둔다. 기존 `Runtime_setup_credentials` 의 자리를 쓴다.
