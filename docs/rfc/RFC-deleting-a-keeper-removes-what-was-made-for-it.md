---
rfc: "deleting-a-keeper-removes-what-was-made-for-it"
title: "Keeper 를 지우면 그 Keeper 를 위해 만든 것이 같이 지워진다"
status: Draft
created: 2026-12-09
updated: 2026-12-13
author: claude
related: ["a-keeper-keeps-its-sandbox-and-names-another-endpoint-per-call", "storage-cleanup-steps-come-from-one-list-and-leave-a-result", "librarian-call-only-proposes-and-one-writer-per-keeper-commits-in-one-line"]
---

# Keeper 를 지우면 그 Keeper 를 위해 만든 것이 같이 지워진다

## 0. 요약

- 대시보드의 Keeper 삭제는 "Keeper 및 모든 아티팩트 영구 삭제"라고 적혀 있다. 삭제가 끝난 뒤에도 그 Keeper 이름이 붙은 파일이 호스트에 남고, 원격 기기의 작업 폴더는 그대로다.
- 한 설치에서 Keeper 여섯을 지운 날 쟀다. 지금 코드가 쓰는 파일 가운데 13종류가 남았다. 하나는 삭제 기록이다. 원격 기기 한 대에는 지운 Keeper 의 작업 폴더가 6.0GB 남았고, 적어도 넷에는 GitHub 로그인 파일이 들어 있었다(§1.2).
- 남은 것 가운데 같은 이름으로 다시 만든 Keeper 가 자기 것으로 읽는 것이 있다. 잰 것에서 셋을 찾았다. 답 받은 질문 기록, 도구 사용 횟수, 외부 도구 목록이다. 코드에서 여섯을 더 찾았다. 압축 기준점, 도구 승인 방식, 바깥 채널 주의 기록, Memory 보관 파일, 공식 클라이언트 작업 폴더, 임시 첨부의 pin 이다.
- 이 RFC 는 다섯을 정한다.
  - 삭제가 지우는 것의 기준(§3.1, §3.2).
  - 삭제가 원격 기기의 작업 폴더를 비운다. 삭제의 첫 단계로 한다(§3.3).
  - 호스트의 토큰 사본은 이 삭제가 집 기기의 폴더를 비웠을 때만 지운다(§3.3).
  - 삭제 뒤 base path 를 훑는 시험을 둔다. 이 시험이 잡지 못하는 저장소는 따로 확인한다(§3.4).
  - masc 가 만들지 않은 것(기기의 계정, shim)은 지우지 않는다(§3.5).
- 삭제 목록은 샐 때마다 한 줄씩 늘어 왔다. 이번에도 줄만 더하면 다음 저장소가 다시 샌다. 그래서 시험을 같이 넣는다.

운영자가 정할 것은 §6 의 D1~D4 다.

## 1. 지금

### 1.1 코드

| 사실 | 근거 |
|---|---|
| 삭제 확인 창은 "Keeper 및 모든 아티팩트 영구 삭제"라고 하고 지워지는 것을 넷으로 적는다. 메트릭·결정·상태 전이 로그, Memory OS 스냅샷과 저널, TOML 설정 및 대화 기록, 격리 작업 디렉터리 및 토큰이다 | `dashboard/src/workspaces/keepers/keeper-header.ts` 의 `PURGE_ARTIFACTS` |
| 삭제가 지우는 것은 닫힌 목록 19개와 목록 밖의 넷이다. 목록 밖은 턴 저장소, Discord 받은 글, 예약, ACP 넘김 표시다 | `lib/keeper/keeper_shutdown_types.ml` 의 `dashboard_purge_artifact_plan`, `lib/server/server_dashboard_http_delete_actions.ml` |
| 그 목록의 주석이 규칙을 적는다. 같은 이름으로 다시 만든 Keeper 가 지운 Keeper 의 파일을 자기 것으로 읽으면 안 된다. Memory 곁 파일, commit log, 대화 저장소, Board attention 장부가 이 이유로 뒤에 더해졌다 | 같은 함수의 주석 |
| 삭제 길은 둘이다. meta 가 있거나 서버에 등록된 Keeper 는 종료 작업의 끝에서 목록을 돈다. meta 가 없고 등록되지도 않은 Keeper 는 HTTP 요청 안에서 같은 목록을 돈다. 뜬 적이 없는 Keeper 와, 돌다가 meta 까지 지우고 멈춘 Keeper 가 뒤쪽이다. 두 길은 기록 저장소가 다르다 | `lib/keeper/keeper_dashboard_purge.ml`, `lib/keeper/keeper_shutdown_finalize.ml`, `lib/keeper/keeper_configuration_removal.ml` |
| 한 단계가 실패하면 삭제는 거기서 멈춘다. 다시 시작하면 목록을 처음부터 다시 돈다. 어느 단계까지 했는지는 적지 않는다 | `server_dashboard_http_delete_actions.ml` 의 `purge_keeper_artifacts` |
| 종료 작업 길의 멈춘 삭제는 서버가 뜰 때 다시 민다. 예약 틱도 다시 밀지만, 그 Keeper 를 깨우려는 예약이 남아 있을 때만이다. 삭제는 그 Keeper 의 예약을 먼저 지우므로 보통은 서버가 뜰 때만 돈다. 멈춘 동안에는 그 이름으로 새 Keeper 를 만들 수 없다 | `lib/keeper/keeper_shutdown_runtime.ml`, `lib/server/server_bootstrap_loops.ml`, `lib/server/server_schedule_consumers.ml` |
| 선언만 지우는 길의 멈춘 삭제는 서버가 다시 밀지 않는다. 다시 시작은 운영자 요청뿐이다. 멈춘 동안 선언이 남아 있어 그 Keeper 를 띄울 수 있다. 선언 파일의 바이트가 바뀌면 다시 시작도 새 삭제 요청도 거절된다 | `keeper_configuration_removal.ml` 의 `finish`, `submit` |
| 삭제 뒤 base path 를 훑어 이름이 남았는지 보는 시험은 찾지 못했다. 시험은 목록에 항목이 있는지와 정한 경로가 사라졌는지를 본다 | `test/test_keeper_memory_os_current.ml`, `test/test_keeper_chat_store.ml`, `test/test_keeper_librarian_store_scope.ml` 등 |
| bootstrap 은 원격 기기에 `remote_root/<keeper>` 를 0700, endpoint 계정 소유로 만든다. `remote_root` 가 이미 있으면 그 주인을 바꾸지 않는다. GitHub 토큰을 받으면 그 안의 `.config/gh` 에 로그인을 만든다. 호스트에는 토큰 사본을 `.masc/ssh/redaction/<keeper>.token` 에 둔다. 되돌리는 명령은 없다 | `bin/masc_exec_ssh_bootstrap.ml` 의 `provision_keeper_workspace`, `docs/operations/ssh-endpoints-runbook.md` §3 |
| 서버도 Keeper 폴더를 만든다. GitHub 로그인 lane 이 endpoint 계정으로 `mkdir -p` 한다. 이렇게 만든 로그인은 호스트에 토큰 사본이 없다 | `lib/keeper/keeper_github_login_lane.ml`, `lib/keeper/keeper_sandbox_remote.ml` |
| 호스트의 토큰 사본은 Keeper 출력에서 그 토큰을 가리는 값의 출처다. 쓰는 곳은 bootstrap 하나다. Keeper 이름마다 파일 하나이고, 어느 기기의 로그인인지는 적지 않는다 | `lib/keeper/keeper_secret_redaction.ml` 의 `sources` |
| `secrets/base` 는 모든 Keeper 가 읽는 공용 범위다. Keeper 이름 규칙은 `base` 라는 이름을 막지 않는다. 삭제는 secret 폴더를 지우지 않는다 | `lib/keeper/keeper_secret_projection.ml`, `keeper_shutdown_types.ml` |
| `MASC_SECRET_DIR` 이 있으면 secret 은 `$MASC_SECRET_DIR/<keeper>` 에 있다. 경로에 base path 가 없다. 같은 변수로 뜬 다른 설치의 같은 이름 Keeper 가 같은 폴더를 읽는다 | `keeper_secret_projection.ml` 의 `secret_root_info_of_dir` |
| 도구 승인 방식은 프로세스 안의 표에서 이름으로 읽는다. 파일은 서버가 뜰 때 한 번 그 표로 읽힌다. 표와 파일을 같이 고치는 길은 `set` 하나다 | `lib/keeper/keeper_tool_approval_mode.ml` |
| 공식 클라이언트로 도는 Keeper 는 base path 밖에 폴더를 가진다. `<사용자 config 폴더>/official-clients/<base path 해시>/<종류>/<Keeper 이름 해시>` 이고 종류는 작업 폴더 둘(Codex, ACP)과 홈 폴더 둘(Codex, Muse)이다. 지우는 코드는 없다 | `lib/keeper/keeper_native_cwd.ml` |
| 삭제는 원격 기기에 접속하지 않는다. Keeper 혼자 쓰는 endpoint(`private_home = true`)의 등록 항목과 키 파일만 지운다 | `server_dashboard_http_delete_actions.ml` 의 `release_endpoint_credentials` |
| 원격 작업 폴더를 시간마다 훑는 청소는 서버에 등록되고 meta 가 저장된 Keeper 만 돈다. 계정이 여럿인 서버에서는 돌지 않는다. 지운 Keeper 의 폴더는 아무도 훑지 않는다 | `lib/server/server_keeper_build_maintenance.ml` 의 `sweep`, `lib/keeper/keeper_cleanup_attempt.ml` |
| 턴 사건, 대화 사건, 궤적, 결정 감사는 `jsonl_retention_days`(기본 30일)가 지나면 서버가 지운다. 뜰 때 한 번, 그 뒤로 하루에 한 번 돈다. 파일만 지우고 `<keeper>/` 폴더는 남긴다 | `lib/server/server_runtime_startup_maintenance.ml`, `lib/server/server_bootstrap_maintenance.ml`, `config/runtime.toml` |
| 대시보드 삭제 기록은 서버가 지우지 않는다. 삭제 한 번에 파일 하나가 계속 남는다. 코드 주석은 삭제 목록 화면이 서버를 다시 띄운 뒤에도 이 기록을 읽는다고 적는다. 같은 이름의 새 Keeper 상태에 종료 작업 길의 옛 삭제 단계가 보인다 | `lib/keeper/keeper_shutdown_store.ml` 의 `reclaimable_terminal_phase`, `lib/keeper/keeper_status_bridge.ml` |

### 1.2 잰 것

한 설치에서 대시보드로 Keeper 여섯을 지웠다. 삭제 기록은 여섯 모두 끝난 삭제였다(`finalized` 이고 완료가 `delivered`, `dashboard_keeper_purged`). 같은 날 base path 에서 그 이름이 붙은 경로를 세었다. 백업 폴더와 주고받은 메시지 기록은 뺐다.

| 종류 | 남은 Keeper 수 | 크기 |
|---|---|---|
| `keeper_turn_events/<keeper>/` | 6 | 2,666MB |
| `trajectories/<keeper>/` | 6 | 720MB |
| `keeper_chat_events/<keeper>/` | 6 | 255MB |
| `config/keepers/<keeper>.memory_fts.db` 와 `-shm`, `-wal` | 3 | 6MB |
| `decision_audit/<keeper>/` | 6 | 3MB |
| `keeper_ask/<keeper>.jsonl` | 6 | 0.2MB |
| `config/keepers/<keeper>.memory-current.json.rejected-<시각>` | 2 | 0.2MB |
| `keepers/tool_usage/<keeper>.json` | 6 | 1MB 미만 |
| `config/keepers/<keeper>.memory-digest.json` | 3 | 1MB 미만 |
| `identity/catalogs/<keeper>/` | 1 | 1MB 미만 |
| `ssh/redaction/<keeper>.token` | 3 | 1MB 미만 |
| `config/keepers/<keeper>.*.lock`, `locks/agents/<keeper>.json.fence` | 6 | 0(빈 파일) |
| `keepers/.shutdown-operations/_<keeper>/` | 6 | 1MB 미만 |

합치면 3.6GB 이고 기록 넷(위 세 줄과 결정 감사)이 그 99% 를 넘는다. 기록 넷의 가장 오래된 파일은 30일 전 것이었다.

원격 기기 한 대도 쟀다. 지운 Keeper 의 작업 폴더가 일곱 개, 6.0GB 남아 있었다. 여섯은 그날 지운 Keeper 것이고 하나는 그 전에 지운 Keeper 것이다. 적어도 넷에는 `.config/gh/hosts.yml` 이 있었다. 한 폴더에는 git 작업본이 다섯 있었고, 로컬 가지 끝 107개는 모두 GitHub 에 있었다.

코드를 읽어 더 찾은 것이 있다. 삭제가 지우지 않는 Keeper 별 저장소다. 잰 설치의 여섯에는 없었다.

- `config/keepers/<keeper>.compaction.db` 와 곁 파일
- `config/keepers/<keeper>.memory-archive.jsonl`
- `gate/tool-approval-modes.json` 안의 그 Keeper 행
- `external_attention/<이름>.jsonl`
- `memory-postcards/<keeper>/`, `memory-scenes/<keeper>/`
- `attachments/ephemeral/<keeper>/`
- 이름을 해시로 쓰는 저장소 넷: `keeper-volume-repairs/`, `paused-work-dispositions-*/`, `keeper_msg_requests/`, `current_tasks/`
- base path 밖의 공식 클라이언트 폴더 넷(§1.1)
- `secrets/<keeper>/`
- `keepers/<keeper>.json.rejected-<시각>`
- `keepers/.configuration-removals/_<keeper>/`

이 밖에 지금 코드가 읽지 않는 옛 파일도 이름을 달고 남아 있었다. 이 RFC 의 대상이 아니다(§3.5).

## 2. 고칠 것

삭제가 끝났다고 나오면 다음이 참이다.

1. 같은 이름으로 다시 만든 Keeper 가 자기 것으로 읽을 파일이나 행이 이 설치에 없다. `MASC_SECRET_DIR` 아래의 secret 은 예외다. 그 폴더는 설치를 가르지 않는다(§3.2).
2. 그 Keeper 를 위해 만든 자격 증명이 호스트에도 집 기기에도 없다. 삭제가 집 기기를 비우지 못했으면 그 사실과 남은 자리가 삭제 기록에 있다. 운영자가 두고 끝내기로 한 때와, 삭제가 집 기기를 알 수 없던 때가 그렇다.
3. 그 Keeper 이름이 붙은 채 남은 것은 삭제 기록, 집 기기의 빈 폴더 하나, 삭제 기록에 남았다고 적힌 것뿐이다.
4. 이름이 경로에 보이는 새 저장소가 목록에서 빠지면 시험이 실패한다.

## 3. 설계

### 3.1 기준

지금 코드가 쓰는 파일만 다룬다. 한 파일을 놓고 순서대로 묻는다.

| 물음 | 그렇다면 |
|---|---|
| 여러 Keeper 나 여러 설치가 같이 읽는 것인가 | 지우지 않는다. 공용 secret 범위 `base` 와 `MASC_SECRET_DIR` 아래가 그렇다 |
| 여러 Keeper 의 행이 든 파일인가 | 그 Keeper 의 행만 지운다. 그 파일을 쓰는 저장소의 길로 지운다 |
| 다른 자격 증명을 가리는 값의 출처인가 | 이 삭제가 그 자격 증명을 지웠을 때만 지운다. 토큰 사본이 그렇다 |
| 같은 이름의 새 Keeper 가 자기 것으로 읽는가 | 지운다 |
| 자격 증명인가 | 지운다 |
| 지운 저장소의 잠금 파일인가 | 그 저장소와 같이 지운다. Memory log 의 잠금 둘이 이미 이렇게 한다 |
| 그 Keeper 가 한 일의 기록인가 | D1 로 정한다 |
| 삭제가 있었다는 기록인가 | 남긴다. 얼마나 남길지는 D4 로 정한다 |

### 3.2 호스트

| 경로 | 읽는 쪽 | 새 Keeper 가 물려받는가 | 정함 |
|---|---|---|---|
| `keeper_ask/<keeper>.jsonl` | 질문 상태 조회, 답이 왔을 때 Keeper 를 깨우는 길, 대시보드 | 그렇다. 옛 질문이 자기 것으로 보이고, 옛 질문에 답이 오면 깨어난다 | 지운다 |
| `keepers/tool_usage/<keeper>.json` | Keeper 를 띄울 때 도구 사용 횟수를 되살린다. 이름만 견준다 | 그렇다 | 지운다 |
| `identity/catalogs/<keeper>/`, `identity/clients/<keeper>/` | 턴마다 외부 도구를 내놓을 때 catalog 를 읽고, 토큰 갱신 때 client 기록을 읽는다 | 그렇다. 옛 Keeper 가 붙인 도구와 client 기록이 다시 나온다 | `secrets/<keeper>/` 와 한 묶음으로 지우고 프로세스 안의 진행 중 OAuth 스코프(`Keeper_oauth_pending`)도 함께 닫는다. 한쪽만 지우면 새 Keeper 에게 도구는 보이는데 호출이 실패한다. 삭제 길에는 clock 과 네트워크 호출이 없어 provider 쪽 RFC 7009 토큰 폐기(`Server_keeper_oauth.disconnect`)는 하지 않는다 |
| 외부 서비스 스위치(`identity/disabled.json` 안의 그 Keeper 행) | 턴마다 외부 도구 제공 여부(`Keeper_identity_tools.for_turn`)와 대시보드 연결 화면(`keeperIdentityConnections`)이 읽는다 | 그렇다. 새 Keeper 가 같은 이름으로 서비스를 다시 붙여도 옛 off 스위치가 남아 도구가 숨겨진다 | `secrets/<keeper>/`, `identity/{catalogs,clients}/<keeper>/` 가 지워진 뒤 `Keeper_identity_switch.delete_rows_for_keeper` 로 그 Keeper 행만 원자적으로 지운다. 파일을 읽지 못하면 삭제를 멈춘다 |
| `identity/disconnects/<keeper>/` | 읽는 코드가 없다. 운영자 연결 해제 영수증이다 | 아니다 | 남긴다(§3.1 삭제·해제 기록 기준) |
| `config/keepers/<keeper>.compaction.db` 와 곁 파일 | 턴을 시작할 때 압축 기준점을 이름으로 읽는다 | 기준점이 붙는 조건일 때 그렇다(§7) | 지운다 |
| `config/keepers/<keeper>.memory-archive.jsonl` | Memory 도구, Memory log 압축, 대시보드 Memory 화면. Keeper id 로 읽는다 | 그렇다 | 지운다. Memory log 와 같이 |
| 도구 승인 방식(`gate/tool-approval-modes.json` 의 행과 프로세스 안의 표) | 턴마다 프로세스 안의 표에서 이름으로 읽는다 | 그렇다. 옛 Keeper 가 승인 없이 돌도록 정해져 있었으면 새 Keeper 도 그렇게 돈다 | `set` 으로 기본값(`Auto`)으로 돌린다. 행과 표가 같이 지워진다. 파일의 행만 지우면 서버를 다시 띄울 때까지 표에 남는다 |
| 「항상 허용」 규칙(`gate/always-allowed.json` 안의 그 Keeper 규칙) | Gate(`find_matching_rule`)와 대시보드 Gate 화면. Keeper 이름·도구 이름·요청 지문으로 맞춘다 | 그렇다. 만료 시각이 없는 규칙은 계속 남아 새 Keeper 가 승인 없이 통과한다 | 그 Keeper 이름의 규칙만 한 번의 원자적 쓰기로 지우고 Gate 스냅샷 변경을 알린다. 적용 영수증(`applications`)은 유지해 지연 전달이 규칙을 되살리지 못하게 한다. 파일을 읽지 못하면 삭제를 멈춘다 |
| `external_attention/<이름>.jsonl` | 턴 기록의 끝, Librarian, recall, heartbeat | 그렇다 | 지운다 |
| `config/keepers/<keeper>.memory-digest.json` | recall, 대시보드 Memory 화면 | 프롬프트는 아니다. 다시 만들어 덮어쓴다. 대시보드는 첫 recall 전까지 옛 값을 보인다 | 지운다 |
| `config/keepers/<keeper>.memory_fts.db` 와 `-shm`, `-wal` | Memory 검색 | 아니다. 내용이 다르면 다시 만든다. 그 전까지 옛 claim 글이 디스크에 있다 | 지운다 |
| `config/keepers/<keeper>.memory-current.json.rejected-<시각>` | 운영자. 부팅 때 맞지 않는 스냅샷을 옮겨 둔 것이다 | 아니다. 옛 claim 이 들어 있다 | 지운다 |
| `keepers/<keeper>.json.rejected-<시각>` | 운영자. 읽지 못한 meta 를 옮겨 둔 것이다 | 아니다 | 지운다 |
| `memory-postcards/<keeper>/`, `memory-scenes/<keeper>/` | Keeper 이름과 Memory id 로 찾는다 | 확인하지 못했다(§7) | 지운다. Memory 곁 파일과 같은 이유다 |
| `attachments/ephemeral/<keeper>/` | 첨부 저장소. 이 폴더의 pin 이 임시 첨부를 읽을 자격이다. pin 은 blob 을 살려 두기도 한다 | 그렇다. 옛 pin 을 쥔다 | 첨부 저장소의 길로 pin 을 푼다. 폴더만 지우면 pin 없는 blob 이 남는다 |
| base path 밖의 공식 클라이언트 폴더 넷(§1.1) | Codex, ACP, Muse 클라이언트가 작업 폴더와 홈으로 쓴다. 이름 해시가 같으면 같은 폴더다 | 그렇다. 옛 작업 폴더의 파일과 옛 홈의 세션을 읽는다 | 지운다. 경로에 base path 해시가 있어 이 설치의 것만 지워진다 |
| 이름을 해시로 쓰는 저장소 넷(§1.2) | 확인하지 못했다(§7) | 확인하지 못했다 | L1 에서 읽는 쪽을 확인한 뒤 이 표의 기준으로 정한다 |
| `secrets/<keeper>/` | Keeper 의 secret(외부 서비스 refresh token·access token env 포함) | 그렇다 | `identity/catalogs/<keeper>/`, `identity/clients/<keeper>/` 와 한 묶음으로 Keeper 자기 범위만 지운다. 이름이 공용 범위 `base` 와 같으면 지우지 않는다 |
| `$MASC_SECRET_DIR/<keeper>/` | Keeper 의 secret. 같은 변수로 뜬 다른 설치의 같은 이름 Keeper 도 읽는다 | 그렇다 | 지우지 않는다. 지우면 다른 설치의 Keeper 것이 같이 지워진다. 확인 창과 runbook 이 이 폴더가 남는다고 적는다 |
| `ssh/redaction/<keeper>.token` | 그 이름의 Keeper 출력에서 토큰을 가린다 | 가릴 값으로만 쓰인다 | 이 삭제가 집 기기의 폴더를 비웠을 때만 지운다(§3.3). 아니면 남기고 삭제 기록에 적는다 |
| 위 저장소의 `.lock` 파일, 삭제가 쥐는 선언 잠금 `config/keepers/<keeper>.toml.lock` | flock 만 잡는다. 빈 파일이다 | 내용이 없다 | 저장소와 같이 지운다. 선언 잠금은 놓은 뒤 `unlink_if_unheld` 로 지운다 |
| `locks/agents/<keeper>.json.fence` | 그 Keeper 키의 lease 울타리다 | 내용이 없다 | 쥔 프로세스가 없을 때 지운다. 낡은 잠금 청소가 쓰는 `unlink_if_unheld` 와 같은 방식이다 |
| `keeper_turn_events/<keeper>/` | 대시보드의 턴 상세. 턴 id 로 찾는다 | 아니다 | D1 |
| `keeper_chat_events/<keeper>/` | 대시보드의 대화 다시 보기. operation id 로 찾는다 | 아니다 | D1 |
| `trajectories/<keeper>/` | 대시보드의 도구 통계. 이름으로 기간 안의 파일을 모두 더한다 | 화면에서는 그렇다 | D1 |
| `decision_audit/<keeper>/` | 파일을 읽는 코드가 없다. 새 Keeper 는 같은 날짜 파일에 이어 쓴다 | 아니다 | D1. 지울 때는 날짜별 저장소를 닫는 길(`Dated_jsonl.prepare_for_directory_removal`)을 거친다. 메트릭이 이미 그렇게 한다 |
| `keepers/.shutdown-operations/_<keeper>/` | 삭제 기록 목록, Keeper 상태 | 새 Keeper 의 상태에 옛 삭제 단계가 보인다 | 남긴다. 상태에 보이는 것은 D4 로 고친다 |
| `keepers/.configuration-removals/_<keeper>/` | 삭제 기록 목록, 겹친 두 번째 삭제 요청의 답. Keeper 상태는 읽지 않는다 | 아니다 | 남긴다 |

### 3.3 원격 기기의 작업 폴더

삭제 목록의 맨 앞에 단계 하나를 더한다. 두 삭제 길 모두에서 돈다. bootstrap 은 Keeper 가 한 번도 뜨기 전에 폴더와 로그인을 만들 수 있기 때문이다.

맨 앞에 두는 이유는 둘이다. endpoint 등록 항목과 키를 지운 뒤에는 접속할 길이 없다. 그리고 이 단계에서 멈추면 호스트의 것은 아직 하나도 지워지지 않았다. 선언만 지우는 길에서는 멈춘 동안 그 Keeper 를 띄울 수 있으므로(§1.1), 반쯤 지워진 Keeper 가 뜨지 않게 한다.

이 단계는 결과를 삭제 기록에 적는다. 두 기록 저장소 모두에 같은 칸을 둔다. 칸이 비어 있으면 아직 돌지 않은 것이다.

| 결과 | 뜻 | 토큰 사본 |
|---|---|---|
| 비웠다(기기, 경로, 시각) | 선언이 가리키는 집 기기에 접속해 폴더 안의 항목을 모두 지웠다 | 지운다 |
| 지나갔다(이유) | 접속하지 않았다. 이유는 넷이다. sandbox 가 `remote_ssh` 가 아니다. endpoint 등록 항목이 없다. 선언을 읽지 못했다. 폴더가 없다 | 남긴다 |
| 멈췄다(이유, 시각) | 접속하지 못했거나, 시간이 지났거나, 지우지 못한 항목이 있거나, `remote_root` 가 계정의 홈 폴더다 | 남긴다 |
| 두고 끝냈다(누가, 언제, 기기, 경로) | 운영자가 원격을 두고 끝내기로 했다 | 남긴다 |

단계는 이렇게 돈다.

1. 기록의 결과 칸을 읽는다. 「비웠다」, 「지나갔다」, 「두고 끝냈다」이면 지나간다. 다시 시작한 삭제가 이렇게 된다.
2. 「멈췄다」이면 접속하지 않고 같은 이유로 다시 멈춘다. 운영자의 다시 시작 요청만 이 칸을 비우고 다음으로 간다. 서버가 뜰 때나 예약 틱이 다시 미는 삭제는 꺼진 기기에 접속하지 않는다.
3. 선언에서 sandbox 종류와 `remote_endpoint` 를 읽는다. `remote_ssh` 가 아니거나, 등록 항목이 없거나, 선언을 읽지 못하면 「지나갔다」를 적는다.
4. endpoint 계정으로 접속한다. `remote_root` 가 그 계정의 홈 폴더이면 지우지 않고 「멈췄다」를 적는다. 그 아래 `<keeper>` 는 `go` 나 `.ssh` 처럼 계정 자신의 폴더일 수 있고, masc 가 만든 폴더라는 표시는 없다.
5. `remote_root/<keeper>` 를 symlink 를 따라가지 않고 연다. 없으면 「지나갔다(폴더 없음)」를 적는다.
6. 폴더 안의 항목을 모두 지운다. 점으로 시작하는 항목도 지운다. symlink 는 따라가지 않고 링크만 지운다. 폴더 자체는 지우지 않는다.
7. 지우지 못한 항목이나 건너뛴 항목이 하나도 없으면 「비웠다」를 적고 호스트의 토큰 사본을 지운다. 아니면 「멈췄다」를 적는다.

폴더 자체를 지우지 않는 이유가 있다. Keeper 폴더를 요청의 뿌리로 쓰면 그 폴더는 자기를 지우지 못한다. 한 단계 위를 뿌리로 쓰는 요청을 새로 만들면 그 계정의 다른 Keeper 폴더가 모두 스크립트의 손에 닿는다. 그리고 bootstrap 이 만든 `remote_root` 는 그 계정이 쓸 수 없는 폴더다. 그래서 Keeper 이름의 빈 폴더가 기기에 남는다. shim 이 요청마다 만드는 `.tmp` 도 그 안에 빈 채로 남을 수 있다.

시간마다 도는 청소(`lib/keeper/keeper_remote_workspace_cleanup.ml`)의 접속 길을 그대로 쓰지 못한다. 이유는 넷이다.

- 그 길은 저장된 meta 를 받는다. 삭제 때는 meta 가 이미 없다. 이름과 선언만 받는 입구가 필요하다.
- 그 길은 Keeper 폴더를 요청의 뿌리로 쓴다. 폴더가 없으면 shim 이 거절하고, 다른 거절과 구분되지 않는다. 폴더가 없다는 답을 따로 받아야 한다.
- shim 은 요청마다 뿌리 아래 `.tmp` 를 다시 만든다. 비운 뒤에 "항목이 없다"를 그 길로 확인하면 `.tmp` 가 보인다. 남은 항목을 셀 때 `.tmp` 는 뺀다.
- 보고를 읽는 함수는 실패나 건너뜀이 있어도 성공으로 돌려준다. 삭제 단계는 실패 수와 건너뜀 수를 직접 본다.

청소 스크립트(`config/scripts/keeper-remote-workspace-cleanup.py`)는 지금 세 경우에 건너뛴다. 삭제에서는 셋 모두 「멈췄다」다. 삭제는 프로세스를 끝내지 않는다.

| 스크립트가 건너뛰는 경우 | 삭제에서 |
|---|---|
| 살아 있는 프로세스가 쥔 항목. 그 항목만 건너뛴다 | 「멈췄다」. 운영자가 기기에서 그 프로세스를 끝내고 다시 시작한다 |
| 같은 계정의 프로세스인데 읽지 못한다. 그 회차 전체를 건너뛴다 | 「멈췄다」 |
| 뿌리 폴더가 그룹이나 다른 사용자에게 열려 있다. 그 회차 전체를 건너뛴다 | 「멈췄다」. bootstrap 이 만든 폴더는 0700 이라 해당하지 않는다 |

정해 둘 것이 있다.

- 멈춘 삭제는 지금의 실패한 단계와 같은 상태로 남는다. 새 단계 이름을 만들지 않는다. 종료 작업 길에서는 그 이름의 새 Keeper 를 만들 수 없다. 운영자가 다시 시작하거나 "원격은 두고 끝내기"를 고르면 풀린다(D2).
- "원격은 두고 끝내기"는 요청이 아니라 삭제 기록에 적는다. 다시 시작은 저장된 삭제 기록을 다시 읽는 작업으로 돈다. 요청에만 실은 선택은 그 작업에 닿지 않고, 서버가 다시 뜨면 사라진다.
- 선언만 지우는 길에서 멈춘 동안 선언 파일을 고치면 다시 시작이 거절된다(§1.1). 꺼진 기기 때문에 멈췄으면 선언을 고치지 말고 "원격은 두고 끝내기"를 고른다. 멈춤을 알리는 글이 이것을 적는다.
- 선언만 지우는 길의 삭제는 HTTP 요청 안에서 돈다. 원격 단계에 시간 한도를 두고, 넘으면 「멈췄다」로 답한다.
- 토큰 사본이 남은 삭제는 삭제 기록에 그 경로를 적는다. 운영자가 기기를 확인한 뒤 지운다.
- 「비웠다」는 선언이 지금 가리키는 자리만 본다. Keeper 의 `remote_endpoint` 나 `remote_root` 를 바꾼 적이 있으면 옛 자리에 로그인 파일이 남는다. 토큰 사본은 어느 자리의 것인지 적지 않으므로(§1.1) 삭제는 이것을 알 수 없다. 이때는 옛 자리의 로그인이 남은 채 사본이 지워진다. 같은 이름의 Keeper 를 옛 자리에 다시 두면 그 토큰이 가려지지 않는다(§8).
- GitHub 로그인 파일은 그 폴더 안에 있다. 폴더를 비우면 같이 지워진다. 토큰을 GitHub 에서 취소하는 일은 운영자가 한다.
- 올리지 않은 커밋이 있어도 지운다(D3).
- 집 기기 하나만 비운다. Keeper 는 호출마다 다른 기기를 부를 수 있고(RFC a-keeper-keeps-its-sandbox-and-names-another-endpoint-per-call), 그 기기에도 폴더가 생긴다. 등록된 기기를 모두 돌면 꺼진 기기 하나가 모든 삭제를 멈춘다. 그래서 첫 층에서는 다루지 않는다(§8).

### 3.4 시험

삭제 목록은 사람이 한 줄씩 적는 목록이다. 뒤늦게 더해진 줄이 여럿이고, 이번에 목록에 없는 종류를 더 찾았다(§1.2). 줄을 더하는 것만으로는 다음 저장소가 다시 샌다.

OCaml 시험 하나를 둔다. §3.2 의 종류마다 파일을 만든 뒤 삭제를 돌리고 base path 를 훑는다. 경로 조각에 그 Keeper 이름이 들어 있으면 실패다. "이름으로 시작하면"으로는 모자라다. 삭제 기록 폴더는 `_<keeper>` 다.

허용 목록은 시험 안의 닫힌 타입이고 항목마다 남는 이유를 적는다. 처음에는 셋이다.

- 삭제 기록 폴더 둘.
- 토큰 사본. L1 의 삭제는 원격 단계가 없어 사본을 남긴다. L2 가 이 항목을 「비웠다」가 아닌 경우로 좁힌다.
- D1 이 "둔다"이면 기록 폴더 넷.

이 훑기가 잡는 것은 이름이 경로에 그대로 보이는 저장소다. 잡지 못하는 것은 따로 확인한다.

| 훑기가 못 잡는 것 | 확인하는 방법 |
|---|---|
| 이름을 해시로 쓰는 저장소 | 그 저장소의 경로 함수로 경로를 만들어 없는지 본다 |
| 이름을 접어 쓰는 저장소. 점이 있거나 96바이트를 넘는 이름은 `<접은 이름>-<16자>` 가 되고, 이 조각에는 원래 이름이 들어 있지 않다 | 점이 든 이름으로 같은 시험을 한 번 더 돈다. 이때는 접는 함수(`sanitize_namespace_segment`)가 낸 조각도 같이 찾는다 |
| 여러 Keeper 의 행이 든 파일 | 행을 넣고 삭제 뒤 그 행이 없는지 본다 |
| 프로세스 안의 표(도구 승인 방식) | 삭제 뒤 서버를 다시 띄우지 않고 그 이름을 읽어 기본값인지 본다 |
| base path 밖(공식 클라이언트 폴더, 원격 기기) | 시험이 그 자리를 따로 본다. `MASC_SECRET_DIR` 아래는 그대로인지 본다 |

시험을 짤 때 지킬 것이 둘 있다.

- 시험 Keeper 의 이름은 다른 경로의 일부가 아니어야 한다. 지금 삭제 시험들은 `keeper` 라는 이름을 쓰고, 이 이름은 `keepers/` 와 `keeper_chat/` 의 일부다.
- 시험은 실제 삭제 입구 둘로 돈다. 시험용 입구는 예약 취소 같은 목록 밖의 일을 건너뛴다.

`scripts/keeper-first-turn-smoke.py` 의 끝에 삭제와 훑기를 더한다. `remote_ssh` 에서는 원격 폴더가 비었는지도 본다. 이 스크립트는 Kata 볼륨 workflow 의 한 단계이고 wrapper 스크립트 셋이 부른다. 끝에 더한 삭제는 거기서도 돈다. 정해진 모델로 한두 턴만 돌리므로 그 턴이 건드린 저장소만 잡는다. `remote_ssh` 는 CI 에서 돌지 않으므로 L2 는 사람이 이 스크립트를 돌려 확인한다.

### 3.5 하지 않는 것

- 원격 기기의 Unix 계정, shim, `/etc/masc-exec-shim.conf` 를 지우지 않는다. 계정은 masc 가 만들지 않는다. shim 과 설정은 기기 하나의 것이고 Keeper 하나의 것이 아니다.
- bootstrap 이 계정의 `authorized_keys` 에 넣은 공개키 줄을 지우지 않는다. 짝인 개인키는 Keeper 혼자 쓰는 endpoint 일 때만 삭제 때 지워진다. runbook 은 원격 쪽을 그 계정의 접근으로 정리하라고 적는다.
- 원격 기기에서 도는 프로세스를 끝내지 않는다.
- 지금 코드가 읽지 않는 옛 파일을 삭제 목록에 넣지 않는다. 옛 형식을 위한 코드를 만들지 않는다. 그런 파일은 운영자가 한 번 지운다. 잰 설치에는 `.masc/auth/<이름>.token`, `.masc/auth/agents/<이름>.json`, `<keeper>.memory-epoch.json`, `<keeper>.turn-boundaries.jsonl`, `<keeper>.librarian-range-commit.json` 과 옛 잠금 파일 셋이 있었다.
- 이미 지운 Keeper 의 남은 파일을 지우는 명령을 만들지 않는다. 운영자가 §3.2 의 표대로 한 번 지운다.

## 4. 층

| 층 | 바뀌는 것 | 병합 뒤 되는 것 |
|---|---|---|
| L1 | §3.2 에서 "지운다"로 정한 종류를 삭제 목록에 더한다. 토큰 사본은 넣지 않는다. §3.4 의 OCaml 시험. 확인 창의 글 | 지운 뒤 이 설치에 물려받을 파일과 행이 없다. 공용 secret 범위와 `MASC_SECRET_DIR` 아래는 그대로다 |
| L2 | §3.3 의 단계를 두 삭제 길의 맨 앞에 넣는다. 두 삭제 기록의 결과 칸. "원격은 두고 끝내기". 토큰 사본 지우기. 스크립트의 "전부" 모드와 홈 폴더 검사. smoke 의 삭제와 훑기. runbook 의 삭제 절 | 지운 뒤 집 기기의 작업 폴더가 비어 있다. 삭제가 그 폴더를 비웠으면 호스트의 토큰 사본도 없다. 비우지 못했으면 삭제 기록이 남은 자리를 적는다 |

D1 이 "지운다"이면 기록 넷은 L1 에 든다. D4 는 L1 에 든다.

결과 칸은 비어 있을 수 있는 칸이다. 지금 있는 끝난 삭제 기록은 칸 없이 그대로 읽힌다.

## 5. 확인 방법

- L1: §3.4 의 OCaml 시험이 통과한다. 이름이 경로에 보이는 줄을 목록에서 빼면 그 경로를 들며 실패한다. 훑기로 잡히지 않는 줄은 따로 단언한다. 다른 줄이 지우는 폴더 아래의 메트릭, `runtime.toml` 안의 행, 도구 승인 방식, 해시 이름 저장소, 공식 클라이언트 폴더다.
- L1 물려받기: Keeper 를 지우고 서버를 다시 띄우지 않은 채 같은 이름으로 다시 만든다. 다음이 모두 참이면 통과다.
  - 질문 목록이 비어 있다.
  - 도구 사용 횟수가 0 이다.
  - 외부 도구가 나오지 않고, 외부 서비스 토큰과 client 기록·외부 서비스 off 스위치가 없다.
  - 도구 승인 방식이 기본값이고, 「항상 허용」 규칙으로 승인 없이 지나가지 않는다.
  - 압축 기준점, 바깥 채널 주의 기록, Memory 보관 파일이 없다.
  - 임시 첨부의 pin 이 없다.
  - 공식 클라이언트 작업 폴더와 홈이 비어 있다.
- L1 공용 범위: 이름이 `base` 인 Keeper 를 지운 뒤 `secrets/base` 가 그대로다. `MASC_SECRET_DIR` 을 준 채 지운 뒤 그 아래가 그대로다.
- L2: `--backend remote_ssh` smoke 가 끝에서 Keeper 를 지운다. 원격 폴더에 `.tmp` 말고 항목이 없고, 호스트의 토큰 사본이 없고, 삭제 기록의 결과가 「비웠다」이면 통과다.
- L2 멈춤: endpoint 를 내린 채 지운다. 삭제가 멈추고 삭제 기록의 결과가 「멈췄다」와 이유다. 등록 항목, 키 파일, 토큰 사본과 호스트의 Keeper 파일이 모두 그대로다. 서버를 다시 띄워도 그 기기에 접속하지 않는다. endpoint 를 올리고 다시 시작하면 끝난다.
- L2 두고 끝내기: 같은 상태에서 "원격은 두고 끝내기"를 고른다. 삭제가 끝난다. 삭제 기록에 남긴 기기와 경로, 고른 사람, 남은 토큰 사본의 경로가 있다.
- L2 다시 시작: 원격 단계를 지난 뒤 뒤쪽 단계가 실패한 삭제를 다시 시작한다. 결과 칸을 읽고 원격 단계를 지나가며, 기기에 다시 접속하지 않는다.
- L2 홈 폴더: `remote_root` 를 계정의 홈으로 둔 endpoint 의 Keeper 를 지운다. 삭제가 「멈췄다」이고 홈의 폴더는 그대로다.
- L2 프로세스: 폴더 안의 파일을 쥔 프로세스를 띄운 채 지운다. 삭제가 「멈췄다」이고 이유에 건너뛴 항목 수가 있다.

## 6. 운영자가 정할 것

| | 정할 것 | 권장 | 다른 길 |
|---|---|---|---|
| D1 | 기록 넷(턴 사건, 대화 사건, 궤적, 결정 감사)을 삭제 때 지울지 | 지운다. 확인 창이 결정 로그와 대화 기록을 영구 제거한다고 적는다. 같은 이름의 새 Keeper 화면에 옛 도구 통계가 섞이지 않는다 | 두고 30일 뒤 서버가 지우게 한다. 코드는 덜 바뀐다. 확인 창의 글을 "기록은 보존 기간 뒤에 지워진다"로 고쳐야 한다. 보존 기간 청소는 파일만 지우므로 이름이 붙은 폴더 넷은 계속 남는다 |
| D2 | 원격 단계가 「멈췄다」일 때. 접속 실패, 시간 초과, 지우지 못한 항목, 홈 폴더인 `remote_root` 가 모두 해당한다 | 삭제가 멈춘다. 서버는 그 기기에 스스로 다시 접속하지 않는다. 운영자는 다시 시작하거나 "원격은 두고 끝내기"를 고른다. 고른 사실은 삭제 기록에 남고 토큰 사본도 남는다 | 멈추지 않고 끝내며 삭제 기록에만 적는다. 없어진 기기 때문에 삭제가 멈추지 않는다. 토큰이 든 폴더가 운영자의 선택 없이 남는다 |
| D3 | 원격 폴더에 어디에도 올리지 않은 커밋이 있을 때 | 그대로 지운다. 확인 창에 원격 작업 폴더가 지워진다고 적는다 | 지우기 전에 올리지 않은 커밋을 세어 확인 창에 보여 준다. 세기만 하는 모드를 스크립트에 새로 만들어야 하고, 확인 창을 열 때마다 기기에 접속한다 |
| D4 | 끝난 삭제 기록 | 기록은 그대로 둔다. Keeper 상태를 읽을 때 끝난 삭제 기록을 뺀다. 상태는 종료 작업 길의 기록만 읽으므로 고칠 곳은 하나다 | 나이가 찬 기록을 지우는 것까지 한다. 지금의 회수 판정은 끝난 기록을 나이와 상관없이 바로 지우므로 그 판정을 뒤집을 수 없고, 나이 규칙을 따로 만들어야 한다. 그 청소는 서버가 뜰 때만 돈다. 선언만 지우는 길의 기록은 지우는 길이 없고, 겹친 두 번째 요청의 답으로 쓰인다 |

## 7. 확인하지 못한 것

- 이 문서의 사실 가운데 직접 다시 읽은 것은 다음이다.
  - 읽는 쪽: 질문 기록, 도구 사용 횟수, 외부 도구 목록, digest, 도구 통계, 토큰 사본.
  - 경로: secret 폴더, 압축 기준점, 바깥 채널 주의 기록, Memory 보관 파일, 공식 클라이언트 폴더, 접은 이름, `current_tasks`.
  - 동작: 보존 기간, 삭제 기록이 지워지지 않는 것, 도구 승인 방식을 표에서 읽는 것, 실패한 삭제가 남는 상태와 서버가 뜰 때 다시 미는 것, 예약 틱이 다시 미는 조건, 선언만 지우는 길의 거절 조건.
  - 나머지는 독립 리뷰 두 번이 코드에서 읽어 알려 준 것을 옮겼다.
- `memory-postcards`, `memory-scenes` 와 해시 이름 저장소 넷을 새 Keeper 가 읽는지 따라가지 않았다. `current_tasks` 는 Keeper 의 도구가 Keeper 이름을 agent 이름으로 쓸 때 읽힌다. 그렇게 쓰는지 따라가지 않았다.
- 압축 기준점은 창이 메시지를 떨어뜨렸거나 최소 seed 일 때만 붙는다. 더 짧은 새 기록에 실제로 적용되는지 따라가지 않았다.
- 공식 클라이언트의 홈 폴더에 자격 증명이 들어 있는지 읽지 않았다.
- `identity/clients/<keeper>/` 를 지우는 코드는 찾지 못했다. 잰 설치의 지운 Keeper 에는 이 폴더가 없었다.
- 원격 기기에서 `run_in_background` 로 띄운 프로세스가 Keeper 종료 때 끝나는지 읽지 않았다. 살아 있으면 삭제가 「멈췄다」가 된다.
- shim 이 점으로 시작하는 항목을 지우게 허락하는지는 상자 규칙까지만 읽었다. C 로 쓴 Landlock 권한은 읽지 않았다.
- 집이 아닌 기기에 같은 토큰의 로그인이 있는지 모른다. 있으면 토큰 사본을 지운 뒤 그 기기에서 가릴 값이 없다.
- 선언만 지우는 길에서 멈춘 삭제가 있는 동안 그 Keeper 를 띄우면 삭제 기록은 끝나지 못한다. 그 뒤의 삭제 요청이 어떻게 되는지 따라가지 않았다.
- 도구 승인 방식 말고 프로세스 안에 Keeper 별로 든 다른 표가 있는지 찾지 않았다.
- 여러 Keeper 의 행이 든 다른 파일은 보지 않았다. connector 묶음, Board, World Memory, roster 다.
- 사건 큐의 `.rejected-` 파일, `keeper-efficiency`, `execute_output`, `microvm-shim-recovery`, 대화 미디어, mention outbox 는 보지 않았다.
- 결정 감사의 늦은 쓰기가 지운 폴더를 다시 만드는지 읽지 않았다.
- docker Keeper 의 컨테이너와 이름 붙은 볼륨, microVM Keeper 의 볼륨을 재지 않았다. 잰 설치에는 지운 Keeper 이름이 든 microVM 볼륨이 넷 있었다. 크기는 읽지 못했다.

## 8. 뒤따르는 것

- 옮긴 Keeper 의 옛 자리. bootstrap 이 토큰 사본 곁에 그 로그인을 만든 기기와 경로를 적으면, 삭제가 사본을 지워도 되는지 그 자리로 판정할 수 있다. 지금은 사본이 자리를 적지 않아 §3.3 의 한계가 남는다.
- 집이 아닌 기기에 생긴 작업 폴더. 그 Keeper 가 부른 기기를 도구 장부에서 읽어 그 기기만 비우는 길이 있다.
- `MASC_SECRET_DIR` 아래의 secret. 경로에 설치를 가르는 조각이 생기면 삭제가 지울 수 있다.
- microVM 볼륨. 볼륨 이름은 workspace 를 가르지 않는다(`lib/server/server_keeper_volume_maintenance.mli`). 이름만 보고 지우면 다른 base path 의 같은 이름 Keeper 것을 지울 수 있다.
- `<keeper>.vision/` 을 읽는 옛 길(`lib/keeper/keeper_vision_tool.ml` 의 읽기 전용 fallback)을 지운다. 지금은 쓰는 코드가 없는데 읽는 길이 남아 새 Keeper 가 옛 이미지를 읽는다.
- Keeper 이름 `base` 를 만들 때 거절한다. 이 RFC 는 삭제가 공용 범위를 지우지 않게만 한다.
- 기기의 계정을 만들고 지우는 일. 운영자의 도구가 맡는다. RFC a-keeper-keeps-its-sandbox-and-names-another-endpoint-per-call 의 §9 가 bootstrap 이 계정을 만드는 길을 뒤따르는 일로 적었다. 그 길이 생기면 지우는 길도 거기서 다룬다.
