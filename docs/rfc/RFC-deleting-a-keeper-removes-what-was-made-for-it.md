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
- 한 설치에서 Keeper 여섯을 지운 날 쟀다. 지금 코드가 쓰는 파일 가운데 13종류가 남았다. 하나는 삭제 기록이다. 원격 기기 한 대에는 지운 Keeper 의 작업 폴더 일곱 개가 6.0GB 로 남았고, 적어도 넷에는 GitHub 로그인 파일이 들어 있었다(§1.2).
- 남은 것 가운데 셋은 같은 이름으로 다시 만든 Keeper 가 자기 것으로 읽는다. 답 받은 질문 기록, 도구 사용 횟수, 외부 도구 목록이다.
- 이 RFC 는 넷을 정한다.
  - 삭제가 지우는 것의 기준. 물려받는 것과 자격 증명은 지운다. 기록은 운영자가 정한다(§3.1, §3.2).
  - 삭제가 원격 기기의 작업 폴더를 비운다. 등록 항목과 키를 지우기 전에 한다(§3.3).
  - 삭제 뒤 base path 를 훑는 시험을 둔다. 목록에 없는 저장소가 생기면 시험이 실패한다(§3.4).
  - masc 가 만들지 않은 것(기기의 계정, shim)은 지우지 않는다(§3.5).
- 삭제 목록은 샐 때마다 한 줄씩 늘어 왔다. 이번에도 줄만 더하면 다음 저장소가 다시 샌다. 그래서 시험을 같이 넣는다.

운영자가 정할 것은 §6 의 D1~D3 이다.

## 1. 지금

### 1.1 코드

| 사실 | 근거 |
|---|---|
| 삭제 확인 창은 "Keeper 및 모든 아티팩트 영구 삭제"라고 하고 지워지는 것을 넷으로 적는다. 메트릭·결정·상태 전이 로그, Memory OS 스냅샷과 저널, TOML 설정 및 대화 기록, 격리 작업 디렉터리 및 토큰이다 | `dashboard/src/workspaces/keepers/keeper-header.ts` 의 `PURGE_ARTIFACTS` |
| 삭제가 지우는 것은 닫힌 목록 19개다 | `lib/keeper/keeper_shutdown_types.ml` 의 `dashboard_purge_artifact_plan` |
| 그 목록의 주석이 규칙을 적는다. 같은 이름으로 다시 만든 Keeper 가 지운 Keeper 의 파일을 자기 것으로 읽으면 안 된다. Memory 곁 파일, commit log, 대화 저장소, Board attention 장부가 이 이유로 뒤에 더해졌다 | 같은 함수의 주석 |
| 한 단계가 실패하면 삭제는 거기서 멈춘다. 운영자는 대시보드의 삭제 기록 목록에서 나머지를 다시 시작한다 | `lib/server/server_dashboard_http_delete_actions.ml` 의 `purge_keeper_artifacts`, `dashboard/src/workspaces/keepers/keeper-deletion-records.ts` |
| 삭제 뒤 base path 를 훑어 이름이 남았는지 보는 시험은 찾지 못했다. 시험은 목록에 항목이 있는지와 정한 경로가 사라졌는지를 본다 | `test/test_keeper_memory_os_current.ml`, `test/test_keeper_chat_store.ml`, `test/test_keeper_librarian_store_scope.ml` |
| bootstrap 은 원격 기기에 `remote_root/<keeper>` 를 0700 으로 만든다. GitHub 토큰을 받으면 그 안의 `.config/gh` 에 로그인을 만든다. 호스트에는 토큰 사본을 `.masc/ssh/redaction/<keeper>.token` 에 둔다. 되돌리는 명령은 없다 | `bin/masc_exec_ssh_bootstrap.ml` 의 `provision_keeper_workspace`, `docs/operations/ssh-endpoints-runbook.md` §3 |
| 삭제는 원격 기기에 접속하지 않는다. Keeper 혼자 쓰는 endpoint(`private_home = true`)의 등록 항목과 키 파일만 지운다 | `server_dashboard_http_delete_actions.ml` 의 `release_endpoint_credentials` |
| 원격 작업 폴더를 시간마다 훑는 청소는 서버에 등록된 Keeper 만 돈다. 지운 Keeper 의 폴더는 아무도 훑지 않는다 | `lib/server/server_keeper_build_maintenance.ml` 의 `sweep` |
| 턴 사건, 대화 사건, 궤적, 결정 감사, 삭제 기록은 `jsonl_retention_days`(기본 30일)가 지나면 서버가 지운다. 뜰 때 한 번, 그 뒤로 하루에 한 번 돈다 | `lib/server/server_runtime_startup_maintenance.ml`, `lib/server/server_bootstrap_maintenance.ml`, `config/runtime.toml` |

### 1.2 잰 것

한 설치에서 대시보드로 Keeper 여섯을 지웠다. 삭제 기록은 여섯 모두 `finalized` 였다. 같은 날 base path 에서 그 이름이 붙은 경로를 세었다. 백업 폴더와 주고받은 메시지 기록은 뺐다.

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

원격 기기 한 대도 쟀다. 지운 Keeper 의 작업 폴더가 일곱 개, 6.0GB 남아 있었다. 적어도 넷에는 `.config/gh/hosts.yml` 이 있었다. 한 폴더에는 git 작업본이 다섯 있었고, 로컬 가지 끝 107개는 모두 GitHub 에 있었다.

이 밖에 지금 코드가 읽지 않는 옛 파일도 이름을 달고 남아 있었다. 이 RFC 의 대상이 아니다(§3.5).

## 2. 고칠 것

삭제가 끝났다고 나오면 다음이 참이다.

1. 같은 이름으로 다시 만든 Keeper 가 자기 것으로 읽을 파일이 없다.
2. 그 Keeper 를 위해 만든 자격 증명이 호스트에도 원격 기기에도 없다.
3. 그 Keeper 이름이 붙은 채 남은 것은 삭제 기록 하나다.
4. 새 저장소가 생겨 목록에서 빠지면 시험이 실패한다.

## 3. 설계

### 3.1 기준

지금 코드가 쓰는 파일만 다룬다. 한 파일을 놓고 순서대로 묻는다.

| 물음 | 그렇다면 |
|---|---|
| 같은 이름의 새 Keeper 가 자기 것으로 읽는가 | 지운다 |
| 자격 증명이거나 자격 증명의 사본인가 | 지운다 |
| 지운 저장소의 잠금 파일인가 | 그 저장소와 같이 지운다. Memory log 의 잠금 둘이 이미 이렇게 한다 |
| 그 Keeper 가 한 일의 기록인가 | D1 로 정한다 |
| 삭제가 있었다는 기록인가 | 남긴다. 보존 기간이 지나면 서버가 지운다 |

### 3.2 호스트

| 경로 | 읽는 쪽 | 새 Keeper 가 물려받는가 | 정함 |
|---|---|---|---|
| `keeper_ask/<keeper>.jsonl` | 질문 상태 조회, 답이 왔을 때 Keeper 를 깨우는 길, 대시보드 | 그렇다. 옛 질문이 자기 것으로 보이고, 옛 질문에 답이 오면 깨어난다 | 지운다 |
| `keepers/tool_usage/<keeper>.json` | Keeper 를 띄울 때 도구 사용 횟수를 되살린다. 이름만 견준다 | 그렇다 | 지운다 |
| `identity/catalogs/<keeper>/`, `identity/clients/<keeper>/` | 턴마다 외부 도구를 내놓을 때 catalog 를 읽는다 | 그렇다. 옛 Keeper 가 붙인 도구가 다시 나온다 | 지운다 |
| `config/keepers/<keeper>.memory-digest.json` | recall, 대시보드 Memory 화면 | 프롬프트는 아니다. 다시 만들어 덮어쓴다. 대시보드는 첫 recall 전까지 옛 값을 보인다 | 지운다 |
| `config/keepers/<keeper>.memory_fts.db` 와 `-shm`, `-wal` | Memory 검색 | 아니다. 내용이 다르면 다시 만든다. 그 전까지 옛 claim 글이 디스크에 있다 | 지운다 |
| `config/keepers/<keeper>.memory-current.json.rejected-<시각>` | 운영자. 부팅 때 맞지 않는 스냅샷을 옮겨 둔 것이다 | 아니다. 옛 claim 이 들어 있다 | 지운다 |
| `ssh/redaction/<keeper>.token` | 출력에서 토큰을 가리는 모든 길 | 가릴 값으로만 쓰인다 | 지운다. 살아 있는 GitHub 토큰의 사본이다 |
| `secrets/<keeper>/` | Keeper 의 secret | 그렇다 | 지운다(§7 에 확인 못 한 것) |
| 위 저장소의 `.lock` 파일, `locks/agents/<keeper>.json.fence` | flock 만 잡는다. 빈 파일이다 | 내용이 없다 | 저장소와 같이 지운다 |
| `keeper_turn_events/<keeper>/` | 대시보드의 턴 상세. 턴 id 로 찾는다 | 아니다 | D1 |
| `keeper_chat_events/<keeper>/` | 대시보드의 대화 다시 보기. operation id 로 찾는다 | 아니다 | D1 |
| `trajectories/<keeper>/` | 대시보드의 도구 통계. 이름으로 기간 안의 파일을 모두 더한다 | 화면에서는 그렇다 | D1 |
| `decision_audit/<keeper>/` | 읽는 코드를 찾지 못했다. 새 Keeper 는 같은 날짜 파일에 이어 쓴다 | 아니다 | D1 |
| `keepers/.shutdown-operations/_<keeper>/` | 삭제 기록 목록, Keeper 상태 | 새 Keeper 의 상태에 옛 삭제 단계가 보인다 | 남긴다 |

### 3.3 원격 기기의 작업 폴더

삭제 목록에 단계 하나를 더한다. 자리는 endpoint 등록 항목과 키를 지우는 단계의 앞이다. 그 뒤에는 접속할 길이 없다.

1. 선언에서 sandbox 종류와 `remote_endpoint` 를 읽는다. `remote_ssh` 가 아니면 지나간다.
2. endpoint 계정으로 접속해 `remote_root/<keeper>` 안의 항목을 모두 지운다. 접속하는 길은 시간마다 도는 청소와 같다(`lib/keeper/keeper_remote_workspace_cleanup.ml`). 같은 스크립트에 "전부" 모드를 더하고 보고 형식은 그대로 쓴다.
3. 폴더가 없으면 지운 것으로 본다.
4. 접속하지 못하거나, 시간이 지나거나, 항목 하나라도 지우지 못하면 삭제가 멈춘다. 다른 단계가 실패했을 때와 같다. 삭제 기록에 이유가 남고 운영자가 다시 시작한다(D2).

정해 둘 것이 있다.

- 폴더 자체는 빈 채로 남는다. `remote_root` 는 root 것이라 endpoint 계정이 그 안의 폴더 이름을 지우지 못한다. bootstrap 은 이 폴더를 `sudo` 로 만들었고, 삭제 때 그 권한이 있다고 볼 수 없다.
- GitHub 로그인 파일은 그 폴더 안에 있다. 폴더를 비우면 같이 지워진다. 토큰을 GitHub 에서 취소하는 일은 운영자가 한다.
- 올리지 않은 커밋이 있어도 지운다(D3). 호스트의 sandbox 폴더도 검사 없이 지운다.
- 집 기기 하나만 비운다. Keeper 는 호출마다 다른 기기를 부를 수 있고(RFC a-keeper-keeps-its-sandbox-and-names-another-endpoint-per-call), 그 기기에도 폴더가 생긴다. 등록된 기기를 모두 돌면 꺼진 기기 하나가 모든 삭제를 멈춘다. 그래서 첫 층에서는 다루지 않는다(§9).

### 3.4 시험

삭제 목록은 사람이 한 줄씩 적는 목록이다. 주석에 적힌 것만 네 번 뒤늦게 더해졌고, 이번에 목록에 없는 종류를 더 찾았다(§1.2). 줄을 더하는 것만으로는 다음 저장소가 다시 샌다. 시험을 둘 둔다.

- OCaml 시험 하나. §3.2 의 종류마다 파일을 만든 뒤 삭제를 돌린다. 그다음 base path 를 훑는다. 경로 어디에든 그 Keeper 이름이 있으면 실패다. 허용 목록은 시험 안의 닫힌 타입이고, 처음에는 삭제 기록 하나만 든다.
- `scripts/keeper-first-turn-smoke.py` 의 끝. 실제 턴을 돌린 Keeper 를 지우고 같은 방식으로 훑는다. `remote_ssh` 에서는 원격 폴더가 비었는지도 본다. 실제 턴은 실제 저장소를 쓴다. 그래서 OCaml 시험이 모르는 새 저장소도 여기서 걸린다.

### 3.5 하지 않는 것

- 원격 기기의 Unix 계정, shim, `/etc/masc-exec-shim.conf` 를 지우지 않는다. 계정은 masc 가 만들지 않는다. shim 과 설정은 기기 하나의 것이고 Keeper 하나의 것이 아니다.
- bootstrap 이 계정의 `authorized_keys` 에 넣은 공개키 줄을 지우지 않는다. 짝인 개인키는 삭제 때 지워진다. runbook 은 원격 쪽을 그 계정의 접근으로 정리하라고 적는다.
- 지금 코드가 읽지 않는 옛 파일을 삭제 목록에 넣지 않는다. 옛 형식을 위한 코드를 만들지 않는다. 그런 파일은 운영자가 한 번 지운다. 잰 설치에는 `.masc/auth/<이름>.token`, `.masc/auth/agents/<이름>.json`, `<keeper>.memory-epoch.json`, `<keeper>.turn-boundaries.jsonl`, `<keeper>.librarian-range-commit.json` 과 옛 잠금 파일 셋이 있었다.
- 이미 지운 Keeper 의 남은 파일을 지우는 명령을 만들지 않는다. 운영자가 §3.2 의 표대로 한 번 지운다.

## 4. 층

| 층 | 바뀌는 것 | 병합 뒤 되는 것 |
|---|---|---|
| L1 | §3.2 에서 "지운다"로 정한 종류를 삭제 목록에 더한다. §3.4 의 OCaml 시험. 확인 창의 글 | 지운 뒤 호스트에 물려받을 파일과 토큰 사본이 없다 |
| L2 | §3.3 의 단계와 스크립트의 "전부" 모드. smoke 의 삭제와 훑기. runbook 의 삭제 절 | 지운 뒤 집 기기의 작업 폴더가 비어 있다 |

D1 이 "지운다"이면 기록 넷은 L1 에 든다.

## 5. 확인 방법

- L1: §3.4 의 OCaml 시험이 통과한다. 목록에서 한 줄을 빼면 그 경로를 이름으로 들며 실패한다.
- L1 물려받기: Keeper 를 지우고 같은 이름으로 다시 만든다. 질문 목록이 비어 있고, 도구 사용 횟수가 0 이고, 외부 도구가 나오지 않으면 통과다.
- L2: `--backend remote_ssh` smoke 가 끝에서 Keeper 를 지운다. 원격 폴더에 항목이 없고 `.config/gh/hosts.yml` 이 없으면 통과다.
- L2 멈춤: endpoint 를 내린 채 지운다. 삭제가 멈추고 삭제 기록에 원격 단계의 이유가 보인다. 등록 항목과 키 파일은 그대로다. endpoint 를 올리고 다시 시작하면 끝난다.
- L2 두고 끝내기(D2 가 권장대로일 때): 같은 상태에서 "원격은 두고 끝내기"로 다시 시작한다. 삭제가 끝나고, 남긴 기기 이름과 경로가 경고 로그에 한 줄 있다.

## 6. 운영자가 정할 것

| | 정할 것 | 권장 | 다른 길 |
|---|---|---|---|
| D1 | 기록 넷(턴 사건, 대화 사건, 궤적, 결정 감사)을 삭제 때 지울지 | 지운다. 확인 창이 결정 로그와 대화 기록을 영구 제거한다고 적는다. 같은 이름의 새 Keeper 화면에 옛 도구 통계가 섞이지 않는다 | 두고 30일 뒤 서버가 지우게 한다. 코드는 덜 바뀐다. 확인 창의 글을 "기록은 보존 기간 뒤에 지워진다"로 고쳐야 한다 |
| D2 | 원격 기기에 접속하지 못할 때 | 삭제가 멈춘다. 다시 시작할 때 "원격은 두고 끝내기"를 고를 수 있다. 이 선택은 그 요청에만 실리고 저장하지 않는다 | 접속하지 못해도 끝내고 로그만 남긴다. 없어진 기기 때문에 삭제가 멈추지 않는다. 토큰이 든 폴더가 아무 말 없이 남을 수 있다 |
| D3 | 원격 폴더에 어디에도 올리지 않은 커밋이 있을 때 | 그대로 지운다. 확인 창에 원격 작업 폴더가 지워진다고 적는다 | 지우기 전에 청소 스크립트의 보고 모드로 세어 확인 창에 보여 준다. 확인 창을 열 때마다 기기에 접속한다 |

## 7. 확인하지 못한 것

- `secrets/<keeper>/` 와 `identity/clients/<keeper>/` 를 삭제가 지우는지 모른다. 지우는 코드를 찾지 못했다. 잰 설치의 지운 Keeper 에는 두 폴더가 없었다.
- 원격 기기에서 `run_in_background` 로 띄운 프로세스가 삭제 때 끝나는지 읽지 않았다. 살아 있으면 지워진 폴더를 작업 폴더로 쥔 채 돈다.
- Keeper 가 sandbox 종류나 endpoint 를 옮긴 적이 있으면 옛 기기에 폴더가 남는다. 선언은 지금 기기만 안다.
- 첨부 저장소(`Attachment_store`)가 같은 이름을 다시 쓸 때 옛 파일을 주는지 읽지 않았다.
- 새 Keeper 의 상태에 옛 삭제 단계가 보이는 것이 화면에서 어떻게 보이는지 보지 않았다.
- microVM Keeper 의 볼륨을 재지 않았다. 잰 설치에는 지운 Keeper 이름이 든 볼륨이 넷 있었다. 크기는 읽지 못했다.
- §3.2 의 "읽는 쪽" 가운데 질문 기록, 도구 사용 횟수, 외부 도구 목록, digest, 도구 통계, 보존 기간은 코드를 직접 다시 읽었다. 나머지는 하위 에이전트가 읽은 것을 옮겼다.

## 9. 뒤따르는 것

- 집이 아닌 기기에 생긴 작업 폴더. 그 Keeper 가 부른 기기를 도구 장부에서 읽어 그 기기만 비우는 길이 있다.
- microVM 볼륨. 볼륨 이름은 workspace 를 가르지 않는다(`lib/server/server_keeper_volume_maintenance.mli`). 이름만 보고 지우면 다른 base path 의 같은 이름 Keeper 것을 지울 수 있다.
- `<keeper>.vision/` 을 읽는 옛 길(`lib/keeper/keeper_vision_tool.ml` 의 읽기 전용 fallback)을 지운다. 지금은 쓰는 코드가 없는데 읽는 길이 남아 새 Keeper 가 옛 이미지를 읽는다.
- 기기의 계정을 만들고 지우는 일. 운영자의 도구가 맡는다. RFC a-keeper-keeps-its-sandbox-and-names-another-endpoint-per-call 의 §9 가 bootstrap 이 계정을 만드는 길을 뒤따르는 일로 적었다. 그 길이 생기면 지우는 길도 거기서 다룬다.
