---
rfc: "deleting-a-keeper-removes-what-was-made-for-it"
title: "Keeper 를 지우면 그 Keeper 를 위해 만든 것이 같이 지워진다"
status: Draft
created: 2026-12-09
updated: 2026-12-09
author: claude
related: ["a-keeper-keeps-its-sandbox-and-names-another-endpoint-per-call", "storage-cleanup-steps-come-from-one-list-and-leave-a-result", "librarian-call-only-proposes-and-one-writer-per-keeper-commits-in-one-line"]
---

# Keeper 를 지우면 그 Keeper 를 위해 만든 것이 같이 지워진다

## 0. 요약

- 대시보드의 Keeper 삭제는 "Keeper 및 모든 아티팩트 영구 삭제"라고 적혀 있다. 삭제가 끝난 뒤에도 그 Keeper 이름이 붙은 파일이 호스트에 남고, 원격 기기의 작업 폴더는 그대로다.
- 한 설치에서 Keeper 여섯을 지운 날 쟀다. 지금 코드가 쓰는 파일 가운데 13종류가 남았다. 하나는 삭제 기록이다. 원격 기기 한 대에는 지운 Keeper 의 작업 폴더가 6.0GB 남았고, 적어도 넷에는 GitHub 로그인 파일이 들어 있었다(§1.2).
- 남은 것 가운데 같은 이름으로 다시 만든 Keeper 가 자기 것으로 읽는 것이 있다. 잰 것에서 셋을 찾았다. 답 받은 질문 기록, 도구 사용 횟수, 외부 도구 목록이다. 코드에서 셋을 더 찾았다. 압축 기준점, 도구 승인 방식, 바깥 채널 주의 기록이다.
- 이 RFC 는 다섯을 정한다.
  - 삭제가 지우는 것의 기준(§3.1, §3.2).
  - 삭제가 원격 기기의 작업 폴더를 비운다. 등록 항목과 키를 지우기 전에 한다(§3.3).
  - 호스트의 토큰 사본은 원격 로그인 파일이 없어진 것을 확인한 뒤에만 지운다(§3.3).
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
| 삭제 길은 둘이다. 서버에 떠 있던 Keeper 는 종료 작업의 끝에서 목록을 돈다. 선언만 있고 뜬 적이 없는 Keeper 는 HTTP 요청 안에서 같은 목록을 돈다. 두 길은 기록 저장소가 다르다 | `lib/keeper/keeper_shutdown_finalize.ml`, `lib/keeper/keeper_configuration_removal.ml` |
| 한 단계가 실패하면 삭제는 거기서 멈춘다. 다시 시작하면 목록을 처음부터 다시 돈다. 어느 단계까지 했는지는 적지 않는다 | `server_dashboard_http_delete_actions.ml` 의 `purge_keeper_artifacts` |
| 다시 시작하는 것은 운영자만이 아니다. 서버도 뜰 때와 예약 틱마다 멈춘 삭제를 다시 민다. 멈춘 동안에는 그 이름으로 새 Keeper 를 만들 수 없다 | `lib/keeper/keeper_shutdown_runtime.ml`, `lib/server/server_schedule_consumers.ml` |
| 삭제 뒤 base path 를 훑어 이름이 남았는지 보는 시험은 찾지 못했다. 시험은 목록에 항목이 있는지와 정한 경로가 사라졌는지를 본다 | `test/test_keeper_memory_os_current.ml`, `test/test_keeper_chat_store.ml`, `test/test_keeper_librarian_store_scope.ml` 등 |
| bootstrap 은 원격 기기에 `remote_root/<keeper>` 를 0700, endpoint 계정 소유로 만든다. `remote_root` 가 이미 있으면 그 주인을 바꾸지 않는다. GitHub 토큰을 받으면 그 안의 `.config/gh` 에 로그인을 만든다. 호스트에는 토큰 사본을 `.masc/ssh/redaction/<keeper>.token` 에 둔다. 되돌리는 명령은 없다 | `bin/masc_exec_ssh_bootstrap.ml` 의 `provision_keeper_workspace`, `docs/operations/ssh-endpoints-runbook.md` §3 |
| 서버도 Keeper 폴더를 만든다. GitHub 로그인 lane 이 endpoint 계정으로 `mkdir -p` 한다. 이렇게 만든 로그인은 호스트에 토큰 사본이 없다 | `lib/keeper/keeper_github_login_lane.ml`, `lib/keeper/keeper_sandbox_remote.ml` |
| 호스트의 토큰 사본은 Keeper 출력에서 그 토큰을 가리는 값의 출처다. 쓰는 곳은 bootstrap 하나다 | `lib/keeper/keeper_secret_redaction.ml` 의 `sources` |
| `secrets/base` 는 모든 Keeper 가 읽는 공용 범위다. Keeper 이름 규칙은 `base` 라는 이름을 막지 않는다. `MASC_SECRET_DIR` 이 있으면 secret 은 base path 밖에 있다 | `lib/keeper/keeper_secret_projection.ml` |
| 삭제는 원격 기기에 접속하지 않는다. Keeper 혼자 쓰는 endpoint(`private_home = true`)의 등록 항목과 키 파일만 지운다 | `server_dashboard_http_delete_actions.ml` 의 `release_endpoint_credentials` |
| 원격 작업 폴더를 시간마다 훑는 청소는 서버에 등록되고 meta 가 저장된 Keeper 만 돈다. 계정이 여럿인 서버에서는 돌지 않는다. 지운 Keeper 의 폴더는 아무도 훑지 않는다 | `lib/server/server_keeper_build_maintenance.ml` 의 `sweep`, `lib/keeper/keeper_cleanup_attempt.ml` |
| 턴 사건, 대화 사건, 궤적, 결정 감사는 `jsonl_retention_days`(기본 30일)가 지나면 서버가 지운다. 뜰 때 한 번, 그 뒤로 하루에 한 번 돈다. 파일만 지우고 `<keeper>/` 폴더는 남긴다 | `lib/server/server_runtime_startup_maintenance.ml`, `lib/server/server_bootstrap_maintenance.ml`, `config/runtime.toml` |
| 대시보드 삭제 기록은 서버가 지우지 않는다. 삭제 한 번에 파일 하나가 계속 남는다. 같은 이름의 새 Keeper 상태에 옛 삭제 단계가 보인다 | `lib/keeper/keeper_shutdown_store.ml` 의 `reclaimable_terminal_phase`, `lib/keeper/keeper_status_bridge.ml` |

### 1.2 잰 것

한 설치에서 대시보드로 Keeper 여섯을 지웠다. 삭제 기록의 단계는 여섯 모두 `finalized` 였다. 같은 날 base path 에서 그 이름이 붙은 경로를 세었다. 백업 폴더와 주고받은 메시지 기록은 뺐다.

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
- `gate/tool-approval-modes.json` 안의 그 Keeper 행
- `external_attention/<이름>.jsonl`
- `memory-postcards/<keeper>/`, `memory-scenes/<keeper>/`
- `attachments/ephemeral/<keeper>/`
- 이름을 해시로 쓰는 저장소 셋: `keeper-volume-repairs/`, `paused-work-dispositions-*/`, `keeper_msg_requests/`
- `keepers/<keeper>.json.rejected-<시각>`
- `keepers/.configuration-removals/_<keeper>/`

이 밖에 지금 코드가 읽지 않는 옛 파일도 이름을 달고 남아 있었다. 이 RFC 의 대상이 아니다(§3.5).

## 2. 고칠 것

삭제가 끝났다고 나오면 다음이 참이다.

1. 같은 이름으로 다시 만든 Keeper 가 자기 것으로 읽을 파일이나 행이 없다.
2. 그 Keeper 를 위해 만든 자격 증명이 호스트에도 집 기기에도 없다. 운영자가 원격을 두고 끝내기로 했으면 그 사실과 남은 자리가 삭제 기록에 있다.
3. 그 Keeper 이름이 붙은 채 남은 것은 삭제 기록과, 운영자가 남기기로 한 것뿐이다.
4. 이름이 경로에 보이는 새 저장소가 목록에서 빠지면 시험이 실패한다.

## 3. 설계

### 3.1 기준

지금 코드가 쓰는 파일만 다룬다. 한 파일을 놓고 순서대로 묻는다.

| 물음 | 그렇다면 |
|---|---|
| 여러 Keeper 가 같이 읽는 것인가 | 지우지 않는다. 공용 secret 범위 `base` 가 그렇다 |
| 여러 Keeper 의 행이 든 파일인가 | 그 Keeper 의 행만 지운다 |
| 같은 이름의 새 Keeper 가 자기 것으로 읽는가 | 지운다 |
| 자격 증명인가 | 지운다 |
| 자격 증명을 가리는 값의 출처인가 | 가릴 자격 증명이 없어진 것을 확인한 뒤에 지운다 |
| 지운 저장소의 잠금 파일인가 | 그 저장소와 같이 지운다. Memory log 의 잠금 둘이 이미 이렇게 한다 |
| 그 Keeper 가 한 일의 기록인가 | D1 로 정한다 |
| 삭제가 있었다는 기록인가 | 남긴다. 얼마나 남길지는 D4 로 정한다 |

### 3.2 호스트

| 경로 | 읽는 쪽 | 새 Keeper 가 물려받는가 | 정함 |
|---|---|---|---|
| `keeper_ask/<keeper>.jsonl` | 질문 상태 조회, 답이 왔을 때 Keeper 를 깨우는 길, 대시보드 | 그렇다. 옛 질문이 자기 것으로 보이고, 옛 질문에 답이 오면 깨어난다 | 지운다 |
| `keepers/tool_usage/<keeper>.json` | Keeper 를 띄울 때 도구 사용 횟수를 되살린다. 이름만 견준다 | 그렇다 | 지운다 |
| `identity/catalogs/<keeper>/`, `identity/clients/<keeper>/` | 턴마다 외부 도구를 내놓을 때 catalog 를 읽는다 | 그렇다. 옛 Keeper 가 붙인 도구가 다시 나온다 | 지운다 |
| `config/keepers/<keeper>.compaction.db` 와 곁 파일 | 턴을 시작할 때 압축 기준점을 이름으로 읽는다 | 그렇다 | 지운다 |
| `gate/tool-approval-modes.json` 의 그 Keeper 행 | 서버가 뜰 때 이름으로 다시 묶는다 | 그렇다. 옛 Keeper 가 승인 없이 돌도록 정해져 있었으면 새 Keeper 도 그렇게 돈다 | 그 행을 지운다 |
| `external_attention/<이름>.jsonl` | 턴 기록의 끝, Librarian, recall, heartbeat | 그렇다 | 지운다 |
| `config/keepers/<keeper>.memory-digest.json` | recall, 대시보드 Memory 화면 | 프롬프트는 아니다. 다시 만들어 덮어쓴다. 대시보드는 첫 recall 전까지 옛 값을 보인다 | 지운다 |
| `config/keepers/<keeper>.memory_fts.db` 와 `-shm`, `-wal` | Memory 검색 | 아니다. 내용이 다르면 다시 만든다. 그 전까지 옛 claim 글이 디스크에 있다 | 지운다 |
| `config/keepers/<keeper>.memory-current.json.rejected-<시각>` | 운영자. 부팅 때 맞지 않는 스냅샷을 옮겨 둔 것이다 | 아니다. 옛 claim 이 들어 있다 | 지운다 |
| `keepers/<keeper>.json.rejected-<시각>` | 운영자. 읽지 못한 meta 를 옮겨 둔 것이다 | 아니다 | 지운다 |
| `memory-postcards/<keeper>/`, `memory-scenes/<keeper>/` | Keeper 이름과 Memory id 로 찾는다 | 확인하지 못했다(§7) | 지운다. Memory 곁 파일과 같은 이유다 |
| `attachments/ephemeral/<keeper>/` | 첨부 저장소 | 확인하지 못했다(§7) | 지운다 |
| 이름을 해시로 쓰는 저장소 셋(§1.2) | 확인하지 못했다(§7) | 확인하지 못했다 | L1 에서 읽는 쪽을 확인한 뒤 이 표의 기준으로 정한다 |
| `secrets/<keeper>/` | Keeper 의 secret | 그렇다 | Keeper 자기 범위만 지운다. 이름이 공용 범위 `base` 와 같으면 지우지 않는다. `MASC_SECRET_DIR` 이 있으면 그 아래를 지운다 |
| `ssh/redaction/<keeper>.token` | 출력에서 토큰을 가리는 모든 길 | 가릴 값으로만 쓰인다 | 집 기기의 로그인 파일이 없어진 것을 확인한 뒤에 지운다(§3.3). 그 전에는 남긴다 |
| 위 저장소의 `.lock` 파일 | flock 만 잡는다. 빈 파일이다 | 내용이 없다 | 저장소와 같이 지운다 |
| `locks/agents/<keeper>.json.fence` | 그 Keeper 키의 lease 울타리다 | 내용이 없다 | 쥔 프로세스가 없을 때 지운다. 낡은 잠금 청소가 쓰는 `unlink_if_unheld` 와 같은 방식이다 |
| `keeper_turn_events/<keeper>/` | 대시보드의 턴 상세. 턴 id 로 찾는다 | 아니다 | D1 |
| `keeper_chat_events/<keeper>/` | 대시보드의 대화 다시 보기. operation id 로 찾는다 | 아니다 | D1 |
| `trajectories/<keeper>/` | 대시보드의 도구 통계. 이름으로 기간 안의 파일을 모두 더한다 | 화면에서는 그렇다 | D1 |
| `decision_audit/<keeper>/` | 읽는 코드를 찾지 못했다. 새 Keeper 는 같은 날짜 파일에 이어 쓴다 | 아니다 | D1 |
| `keepers/.shutdown-operations/_<keeper>/`, `keepers/.configuration-removals/_<keeper>/` | 삭제 기록 목록, Keeper 상태 | 새 Keeper 의 상태에 옛 삭제 단계가 보인다 | 남긴다. 상태에 보이는 것은 D4 로 고친다 |

### 3.3 원격 기기의 작업 폴더

삭제 목록에 단계 하나를 더한다. 자리는 endpoint 등록 항목과 키를 지우는 단계의 앞이다. 그 뒤에는 접속할 길이 없다. 두 삭제 길 모두에서 돈다. bootstrap 은 Keeper 가 한 번도 뜨기 전에 폴더와 로그인을 만들 수 있기 때문이다.

1. 선언에서 sandbox 종류와 `remote_endpoint` 를 읽는다. `remote_ssh` 가 아니면 지나간다.
2. 선언이나 endpoint 등록 항목이 이미 없으면 지나간다. 삭제 기록에 "원격을 확인하지 못했다"를 적는다. 다시 시작한 삭제가 이렇게 된다. 앞선 시도가 이 단계를 지난 뒤 등록 항목과 선언을 지웠기 때문이다. endpoint 를 지우는 지금 단계도 같은 경우를 지나간다.
3. endpoint 계정으로 접속해 `remote_root/<keeper>` 안의 항목을 모두 지운다. 점으로 시작하는 항목도 지운다. symlink 는 따라가지 않고 링크만 지운다.
4. 폴더가 없으면 지운 것으로 본다.
5. 계정이 폴더 이름까지 지울 수 있으면 폴더도 지운다. `remote_root` 가 그 계정에게 쓰기 가능할 때다. 아니면 폴더는 빈 채로 남는다.
6. 지운 것이 확인되면 호스트의 토큰 사본 `ssh/redaction/<keeper>.token` 을 지운다.
7. 접속하지 못하거나, 시간이 지나거나, 항목 하나라도 지우지 못하면 삭제가 멈춘다. 등록 항목, 키 파일, 토큰 사본은 그대로 둔다.

시간마다 도는 청소(`lib/keeper/keeper_remote_workspace_cleanup.ml`)의 접속 길을 그대로 쓰지 못한다. 이유는 넷이다.

- 그 길은 저장된 meta 를 받는다. 삭제 때는 meta 가 이미 없다. 이름과 선언만 받는 입구가 필요하다.
- 그 길은 Keeper 폴더를 요청의 뿌리로 쓴다. 폴더가 없으면 shim 이 거절하고, 다른 거절과 구분되지 않는다. 폴더가 없다는 답을 따로 받아야 한다.
- shim 은 요청마다 뿌리 아래 `.tmp` 를 다시 만든다. 비운 뒤에 "항목이 없다"를 그 길로 확인하면 `.tmp` 가 보인다.
- 보고를 읽는 함수는 실패나 건너뜀이 있어도 성공으로 돌려준다. 삭제 단계는 실패 수와 건너뜀 수를 직접 본다.

정해 둘 것이 있다.

- 멈춘 원격 단계는 운영자 결정을 기다린다. 삭제 기록에 "운영자 결정 대기"와 이유를 적는다. 서버는 이 상태의 삭제를 스스로 다시 밀지 않는다. 꺼진 기기에 틱마다 접속하지 않기 위해서다. 운영자가 다시 시작하거나 "원격은 두고 끝내기"를 고르면 풀린다(D2).
- "원격은 두고 끝내기"는 삭제 기록에 적는다. 누가, 언제, 어느 기기의 어느 경로를 남겼는지다. 다시 시작은 저장된 삭제 기록을 다시 읽는 작업으로 돈다. 요청에만 실은 선택은 그 작업에 닿지 않고, 서버가 다시 뜨면 사라진다.
- 원격을 두고 끝내면 호스트의 토큰 사본도 남긴다. 로그인 파일이 기기에 남아 있는 동안 그 토큰을 가릴 값이 있어야 한다. 같은 이름의 Keeper 가 같은 계정에서 다시 돌면 옛 로그인을 그대로 쓰기 때문이다.
- 선언만 있는 Keeper 의 삭제는 HTTP 요청 안에서 돈다. 원격 단계에 시간 한도를 두고, 넘으면 멈춘 것으로 답한다.
- 살아 있는 프로세스 검사는 그 계정의 프로세스만 본다. 지금 스크립트는 읽지 못하는 다른 계정의 프로세스가 있으면 건너뛴다. 삭제에서는 그것이 멈출 이유가 아니다.
- 이름이 점으로 시작하는 Keeper 는 원격 단계에서 지우지 않고 멈춘다. `remote_root` 가 계정의 홈 폴더이면 `.ssh` 같은 이름이 그 계정의 폴더를 가리킨다.
- GitHub 로그인 파일은 그 폴더 안에 있다. 폴더를 비우면 같이 지워진다. 토큰을 GitHub 에서 취소하는 일은 운영자가 한다.
- 올리지 않은 커밋이 있어도 지운다(D3).
- 집 기기 하나만 비운다. Keeper 는 호출마다 다른 기기를 부를 수 있고(RFC a-keeper-keeps-its-sandbox-and-names-another-endpoint-per-call), 그 기기에도 폴더가 생긴다. 등록된 기기를 모두 돌면 꺼진 기기 하나가 모든 삭제를 멈춘다. 그래서 첫 층에서는 다루지 않는다(§8).

### 3.4 시험

삭제 목록은 사람이 한 줄씩 적는 목록이다. 뒤늦게 더해진 줄이 여럿이고, 이번에 목록에 없는 종류를 더 찾았다(§1.2). 줄을 더하는 것만으로는 다음 저장소가 다시 샌다.

OCaml 시험 하나를 둔다. §3.2 의 종류마다 파일을 만든 뒤 삭제를 돌리고 base path 를 훑는다. 경로 조각이 그 Keeper 이름과 같거나 이름으로 시작하면 실패다. 허용 목록은 시험 안의 닫힌 타입이고, 처음에는 삭제 기록 둘만 든다.

이 훑기가 잡는 것은 이름이 경로에 그대로 보이는 저장소다. 잡지 못하는 것은 따로 확인한다.

| 훑기가 못 잡는 것 | 확인하는 방법 |
|---|---|
| 이름을 해시로 쓰는 저장소 | 그 저장소의 경로 함수로 경로를 만들어 없는지 본다 |
| 이름을 접어 쓰는 저장소. 점이 있거나 96바이트를 넘는 이름은 `<접은 이름>-<16자>` 가 된다 | 점이 든 이름으로 같은 시험을 한 번 더 돈다 |
| 여러 Keeper 의 행이 든 파일 | 행을 넣고 삭제 뒤 그 행이 없는지 본다 |
| base path 밖(`MASC_SECRET_DIR`, 원격 기기) | 시험이 그 자리를 따로 본다 |

시험을 짤 때 지킬 것이 둘 있다.

- 시험 Keeper 의 이름은 다른 경로의 일부가 아니어야 한다. 지금 삭제 시험들은 `keeper` 라는 이름을 쓰고, 이 이름은 `keepers/` 와 `keeper_chat/` 의 일부다.
- 시험은 실제 삭제 입구 둘로 돈다. 시험용 입구는 예약 취소 같은 목록 밖의 일을 건너뛴다.

`scripts/keeper-first-turn-smoke.py` 의 끝에 삭제와 훑기를 더한다. `remote_ssh` 에서는 원격 폴더가 비었는지도 본다. 이 smoke 는 사람이 돌려 L2 를 확인하는 수단이다. 정해진 모델로 한두 턴만 돌리므로 그 턴이 건드린 저장소만 잡고, `remote_ssh` 는 CI 에서 돌지 않는다.

### 3.5 하지 않는 것

- 원격 기기의 Unix 계정, shim, `/etc/masc-exec-shim.conf` 를 지우지 않는다. 계정은 masc 가 만들지 않는다. shim 과 설정은 기기 하나의 것이고 Keeper 하나의 것이 아니다.
- bootstrap 이 계정의 `authorized_keys` 에 넣은 공개키 줄을 지우지 않는다. 짝인 개인키는 Keeper 혼자 쓰는 endpoint 일 때만 삭제 때 지워진다. runbook 은 원격 쪽을 그 계정의 접근으로 정리하라고 적는다.
- 지금 코드가 읽지 않는 옛 파일을 삭제 목록에 넣지 않는다. 옛 형식을 위한 코드를 만들지 않는다. 그런 파일은 운영자가 한 번 지운다. 잰 설치에는 `.masc/auth/<이름>.token`, `.masc/auth/agents/<이름>.json`, `<keeper>.memory-epoch.json`, `<keeper>.turn-boundaries.jsonl`, `<keeper>.librarian-range-commit.json` 과 옛 잠금 파일 셋이 있었다.
- 이미 지운 Keeper 의 남은 파일을 지우는 명령을 만들지 않는다. 운영자가 §3.2 의 표대로 한 번 지운다.

## 4. 층

| 층 | 바뀌는 것 | 병합 뒤 되는 것 |
|---|---|---|
| L1 | §3.2 에서 "지운다"로 정한 종류를 삭제 목록에 더한다. 토큰 사본은 넣지 않는다. §3.4 의 OCaml 시험. 확인 창의 글 | 지운 뒤 호스트에 물려받을 파일과 행이 없다. 공용 secret 범위는 그대로다 |
| L2 | §3.3 의 단계를 두 삭제 길에 넣는다. 운영자 결정 대기와 "원격은 두고 끝내기"의 기록. 토큰 사본 지우기. 스크립트의 "전부" 모드. smoke 의 삭제와 훑기. runbook 의 삭제 절 | 지운 뒤 집 기기의 작업 폴더가 비어 있고, 그때 호스트의 토큰 사본도 없다 |

D1 이 "지운다"이면 기록 넷은 L1 에 든다. D4 는 L1 에 든다.

## 5. 확인 방법

- L1: §3.4 의 OCaml 시험이 통과한다. 이름이 경로에 보이는 줄을 목록에서 빼면 그 경로를 들며 실패한다. 세 줄은 훑기로 잡히지 않는다. 다른 줄이 지우는 폴더 아래에 있는 메트릭, `runtime.toml` 안의 행, 해시 이름의 메트릭 폴더다. 이 셋은 따로 단언한다.
- L1 물려받기: Keeper 를 지우고 같은 이름으로 다시 만든다. 질문 목록이 비어 있고, 도구 사용 횟수가 0 이고, 외부 도구가 나오지 않고, 도구 승인 방식이 기본값이고, 압축 기준점이 없으면 통과다.
- L1 공용 범위: 이름이 `base` 인 Keeper 를 지운 뒤 `secrets/base` 가 그대로다.
- L2: `--backend remote_ssh` smoke 가 끝에서 Keeper 를 지운다. 원격 폴더에 항목이 없고 `.config/gh/hosts.yml` 이 없고 호스트의 토큰 사본이 없으면 통과다.
- L2 멈춤: endpoint 를 내린 채 지운다. 삭제가 멈추고 삭제 기록에 "운영자 결정 대기"와 이유가 보인다. 등록 항목, 키 파일, 토큰 사본은 그대로다. 서버를 다시 띄워도 그 기기에 스스로 접속하지 않는다. endpoint 를 올리고 다시 시작하면 끝난다.
- L2 두고 끝내기: 같은 상태에서 "원격은 두고 끝내기"를 고른다. 삭제가 끝난다. 삭제 기록에 남긴 기기와 경로, 고른 사람이 있다. 토큰 사본은 남아 있다.
- L2 다시 시작: 원격 단계를 지난 뒤 뒤쪽 단계가 실패한 삭제를 다시 시작한다. 원격 단계를 지나가고 끝난다.

## 6. 운영자가 정할 것

| | 정할 것 | 권장 | 다른 길 |
|---|---|---|---|
| D1 | 기록 넷(턴 사건, 대화 사건, 궤적, 결정 감사)을 삭제 때 지울지 | 지운다. 확인 창이 결정 로그와 대화 기록을 영구 제거한다고 적는다. 같은 이름의 새 Keeper 화면에 옛 도구 통계가 섞이지 않는다 | 두고 30일 뒤 서버가 지우게 한다. 코드는 덜 바뀐다. 확인 창의 글을 "기록은 보존 기간 뒤에 지워진다"로 고쳐야 한다. 보존 기간 청소는 파일만 지우므로 이름이 붙은 폴더 넷은 계속 남는다 |
| D2 | 원격 단계가 멈췄을 때. 접속 실패, 시간 초과, 지우지 못한 항목이 모두 해당한다 | 삭제가 멈추고 운영자 결정을 기다린다. 운영자는 다시 시작하거나 "원격은 두고 끝내기"를 고른다. 고른 사실은 삭제 기록에 남고 토큰 사본도 남는다 | 멈추지 않고 끝내며 로그만 남긴다. 없어진 기기 때문에 삭제가 멈추지 않는다. 토큰이 든 폴더가 아무 말 없이 남는다 |
| D3 | 원격 폴더에 어디에도 올리지 않은 커밋이 있을 때 | 그대로 지운다. 확인 창에 원격 작업 폴더가 지워진다고 적는다 | 지우기 전에 올리지 않은 커밋을 세어 확인 창에 보여 준다. 세기만 하는 모드를 스크립트에 새로 만들어야 하고, 확인 창을 열 때마다 기기에 접속한다 |
| D4 | 끝난 삭제 기록 | Keeper 상태를 읽을 때 끝난 삭제 기록을 뺀다. 기록은 `jsonl_retention_days` 가 지나면 지운다. 두 기록 저장소 모두에 적용한다 | 지금처럼 계속 둔다. 삭제 목록 화면에 옛 기록이 쌓이고, 같은 이름의 새 Keeper 상태에 옛 삭제 단계가 계속 보인다 |

## 7. 확인하지 못한 것

- 이 문서의 사실 가운데 직접 다시 읽은 것은 다음이다. 질문 기록, 도구 사용 횟수, 외부 도구 목록, digest, 도구 통계, 보존 기간, 토큰 사본을 읽는 쪽, 공용 secret 범위, 삭제 기록이 지워지지 않는 것, 서버가 멈춘 삭제를 다시 미는 것, 선언만 있는 삭제 길, 도구 승인 방식 파일, 압축 기준점과 바깥 채널 주의 기록의 경로. 나머지는 독립 리뷰가 코드에서 읽어 알려 준 것을 옮겼다.
- `memory-postcards`, `memory-scenes`, `attachments/ephemeral` 과 해시 이름 저장소 셋을 새 Keeper 가 읽는지 따라가지 않았다.
- 압축 기준점이 더 짧은 새 기록에 실제로 적용되는지 따라가지 않았다.
- `secrets/<keeper>/` 와 `identity/clients/<keeper>/` 를 지우는 코드는 찾지 못했다. 잰 설치의 지운 Keeper 에는 두 폴더가 없었다.
- 원격 기기에서 `run_in_background` 로 띄운 프로세스가 삭제 때 끝나는지 읽지 않았다. 살아 있으면 지워진 폴더를 작업 폴더로 쥔 채 돈다.
- shim 이 점으로 시작하는 항목을 지우게 허락하는지는 상자 규칙까지만 읽었다. C 로 쓴 Landlock 권한은 읽지 않았다.
- Keeper 가 sandbox 종류나 endpoint 를 옮긴 적이 있으면 옛 기기에 폴더가 남는다. 선언은 지금 기기만 안다. 저장된 meta 도 삭제 때는 이미 없다.
- 집이 아닌 기기에 같은 토큰의 로그인이 있는지 모른다. 있으면 토큰 사본을 지운 뒤 그 기기에서 가릴 값이 없다.
- 여러 Keeper 의 행이 든 다른 파일은 보지 않았다. `gate/always-allowed.json`, connector 묶음, Board, World Memory, roster 다.
- 사건 큐의 `.rejected-` 파일, `keeper-efficiency`, `execute_output`, `microvm-shim-recovery`, 대화 미디어는 보지 않았다.
- 결정 감사의 늦은 쓰기가 지운 폴더를 다시 만드는지 읽지 않았다.
- microVM Keeper 의 볼륨을 재지 않았다. 잰 설치에는 지운 Keeper 이름이 든 볼륨이 넷 있었다. 크기는 읽지 못했다.

## 8. 뒤따르는 것

- 집이 아닌 기기에 생긴 작업 폴더. 그 Keeper 가 부른 기기를 도구 장부에서 읽어 그 기기만 비우는 길이 있다.
- microVM 볼륨. 볼륨 이름은 workspace 를 가르지 않는다(`lib/server/server_keeper_volume_maintenance.mli`). 이름만 보고 지우면 다른 base path 의 같은 이름 Keeper 것을 지울 수 있다.
- `<keeper>.vision/` 을 읽는 옛 길(`lib/keeper/keeper_vision_tool.ml` 의 읽기 전용 fallback)을 지운다. 지금은 쓰는 코드가 없는데 읽는 길이 남아 새 Keeper 가 옛 이미지를 읽는다.
- Keeper 이름 `base` 를 만들 때 거절한다. 이 RFC 는 삭제가 공용 범위를 지우지 않게만 한다.
- 기기의 계정을 만들고 지우는 일. 운영자의 도구가 맡는다. RFC a-keeper-keeps-its-sandbox-and-names-another-endpoint-per-call 의 §9 가 bootstrap 이 계정을 만드는 길을 뒤따르는 일로 적었다. 그 길이 생기면 지우는 길도 거기서 다룬다.
