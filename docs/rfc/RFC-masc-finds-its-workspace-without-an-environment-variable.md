---
rfc: "masc-finds-its-workspace-without-an-environment-variable"
title: "masc finds its workspace without an environment variable"
status: Draft
created: 2026-12-15
updated: 2026-12-15
author: claude
related: []
---

# RFC: masc 는 작업 폴더를 환경 변수 없이 찾는다

## 문제

masc 는 작업 폴더(base path)를 네 군데에서 찾습니다.

1. `--base-path`
2. `MASC_BASE_PATH`
3. 현재 폴더의 `.masc/config`
4. 기록 파일
   - 위치: `$XDG_CONFIG_HOME/masc/default-base-path`, 없으면 `~/.config/masc/default-base-path`
   - `masc start --record-default` 와 `masc init --record-default` 가 씁니다.

이 가운데 `MASC_BASE_PATH` 는 입력으로 끝나지 않습니다.

- **프로세스 안 전역값**: 진입점 여섯 곳이 고른 작업 폴더를 이 변수에 다시 씁니다(`Unix.putenv`). 프로세스 안의 다른 코드가 그 값을 읽게 하려는 것입니다. 그 값을 읽는 층은 넷입니다.
  - `Env_config_core.base_path ()`
  - `Host_config.host ()`
  - `Config_dir_resolver` 캐시
  - `Workspace_utils_backend_setup` 캐시
- **자식에게 물려줌**: 자식 프로세스도 이 값을 물려받습니다. 넘기는 곳은 이렇습니다.
  - Keeper 하위 프로세스 허용 목록(`env_keeper_scrub`)
  - Keeper 컨테이너 환경과 microVM shim 허용 목록
  - setup 이 띄우는 자식 환경
  - restart·서버 lifecycle·setup 이 띄우는 masc 는 이미 `--base-path` 를 받습니다. 환경 변수는 겹쳐 넘어갈 뿐입니다.
- **지난 사고**:
  - #27347: 물려받은 값이 `--base-path` 를 덮어써, 스모크 서버가 운영 작업 폴더로 뜰 뻔했습니다.
  - #9921: 시험이 이 변수를 바꿨는데도 운영 `.masc` 에 썼습니다.
  - #4568: 재시작 뒤 작업 폴더가 물려받은 값으로 바뀌었습니다.
  - 같은 이유로 방어 코드가 생겼습니다. task-351 guard, 시험 실행 파일이 물려받은 값을 무시하는 갈래, `sync_test_base_path_env` 입니다.
- **헌법**: `env_var_sprawl` 은 「설정이 있는데 환경 변수를 따로 두는 이유가 있는가」를 묻습니다. `--base-path` 와 기록 파일이 같은 일을 합니다.

## 계약

1. **작업 폴더**는 `--base-path` → 현재 폴더의 `.masc/config` → 기록 파일 순서로만 고릅니다. 환경 변수는 읽지 않습니다. 3층부터 시험 실행 파일(`test_` 로 시작)은 작업 폴더를 고를 때 기록 파일을 후보에서 뺍니다.
2. **프로세스 안 값 하나**: 고른 작업 폴더는 이 값 하나에만 둡니다.
   - `Workspace_root.adopt`: 진입점이 부릅니다. 프로세스가 끝날 때까지 쓸 값을 정합니다. 지금의 `putenv`·resolver reset·캐시 세 호출이 이것 하나로 바뀝니다.
   - `Workspace_root.with_adopted`: 시험이 부릅니다. 함수 하나가 도는 동안만 값을 정하고, 끝나면 앞 값(없음 포함)으로 되돌립니다.
   - `Env_config_core.base_path ()`, `Host_config.host ()`, `Config_dir_resolver`, `Workspace_utils_backend_setup` 이 이 값을 읽습니다. 아무도 정하지 않았으면 1의 순서로 고릅니다.
   - `Config_dir_resolver` 캐시는 고른 값이 바뀌면 다시 계산합니다.
3. **자식에게는 플래그만**: 자식 masc 에게는 작업 폴더를 `--base-path` 로만 줍니다. 아래 네 곳에서 이 변수를 뺍니다. `MASC_CONFIG_DIR` 는 그대로 넘깁니다.
   - setup 자식 환경(`environment_for_workspace`)
   - Keeper 하위 프로세스 허용 목록
   - Keeper 컨테이너 환경
   - microVM shim 허용 목록
4. **TUI**: `--base-path` 다음에 1과 같은 순서로 고릅니다. 지금은 `--base-path` → 이 변수 → 현재 폴더 순서입니다. 그래서 변수가 없는 셸에서는 아무 폴더나 작업 폴더로 잡습니다.
5. **진단용 변수 둘을 지웁니다**:
   - `MASC_BASE_PATH_RESOLUTION_SOURCE`: 나르던 출처는 2의 값에 들어 있습니다.
   - `MASC_BASE_PATH_STRICT`: 시험 말고 켜는 곳이 없습니다.

호출하는 쪽 환경에 이 변수가 남아 있어도 masc 는 읽지 않습니다. 거절하지도 않습니다.

- **거절하지 않는 까닭**: 거절하려면 이름을 코드에 남겨야 합니다(헌법 `legacy_residue`).
- **대신 하는 일**: 저장소 안의 호출자를 모두 플래그로 바꿉니다. scripts, 시험, `start-masc.sh`, `quickstart.sh`, `mk/build.mk`, launchd 템플릿, 문서가 대상입니다.
- 지금은 **시험 실행 파일**이 `HOME` 아래의 기록만 건너뜁니다. `HOME` 밖의 `XDG_CONFIG_HOME` 에 둔 기록은 읽습니다(`test/test_persisted_default_base_path.ml`). 기록 파일을 후보에서 빼도 현재 폴더에 `.masc/config` 가 있으면 그 폴더가 선택될 수 있습니다. 시험에서는 `with_adopted` 로 작업 폴더를 정합니다.

## 왜 프로세스 안 값인가

- **고른 길**: 모든 함수에 `~base_path` 를 넘기면 전역값이 사라집니다. 하지만 작업 폴더를 인자 없이 얻는 호출이 lib·bin 에 41곳 있습니다.
  - `Env_config_core.base_path ()` 16곳: board, 연결기 상태, 감사 기록처럼 모듈 안에서 저장소를 여는 자리입니다.
  - `Host_config.host ()` 25곳
  - 이 RFC 는 환경 변수를 없애는 데만 집중합니다. 인자로 넘기는 일은 다음 후보로 남깁니다.
- **사고를 막는 이유**: 프로세스 안 값은 자식이 물려받지 않습니다. 입력 순서에서 플래그와 겨루지도 않습니다. 위 세 사고는 이 값으로는 생기지 않습니다.
- **장점**:
  - 바뀌는 lib 파일이 적습니다.
  - 진입점의 세 호출이 하나로 줄어듭니다.
  - 시험이 resolver 를 손으로 reset 하지 않아도 됩니다. 지금 시험 코드에는 `Config_dir_resolver.reset ()` 이 193번 있습니다.
- **단점**:
  - 전역값이 남습니다.
  - 시험은 `with_adopted` 범위 안에서 작업 폴더를 써야 합니다. 범위가 끝나면 그 값은 남지 않습니다.

## 운영에 생기는 일

- **변수만 쓰던 사람**: 셸이나 서비스 설정에서 이 변수로만 작업 폴더를 정했다면, `--base-path` 를 주거나 `masc init --base-path <dir> --record-default` 로 기록 파일을 만들어야 합니다. 그러지 않으면 masc 는 현재 폴더나 기록 파일의 작업 폴더를 고릅니다.
- **저장 형식**: 바뀌지 않습니다. Fresh state 는 없습니다.
- **Keeper 컨테이너**: 컨테이너는 board·task·goal 저장소를 `/tmp/masc-runtime/.masc/` 아래에 읽기 전용으로 마운트하고, 이 변수로 그 위치를 알립니다.
  - 컨테이너 안에서 이 변수를 읽는 프로그램은 저장소에 없습니다. 샌드박스 이미지는 masc 실행 파일을 일부러 넣지 않습니다(`sandbox-images/ocaml/Dockerfile`). 지시문과 도구 설명문에도 이 변수를 쓰라는 안내가 없습니다.
  - 마운트 위치는 계속 `MASC_CONFIG_DIR`(`/tmp/masc-runtime/.masc/config`)로 알 수 있습니다.
  - 위험: Keeper 가 자기 셸 명령에서 이 변수로 저장소를 찾았다면, 그 명령은 바뀌어야 합니다.

## 층

층마다 main 에서 짧은 native stack 을 쌓고, 맨 위 PR 로 한 번에 병합합니다. 스크립트의 경로 선택은 1층에서, masc 실행 파일의 경로 선택은 3층에서 바뀝니다.

1. **호출자가 플래그로 넘깁니다.**
   - 대상: scripts, 파이썬 시험, 자식 환경 배열을 쓰는 OCaml 시험, `start-masc.sh`, `quickstart.sh`, `mk/build.mk`, launchd 템플릿
   - `scripts/lib/masc_base_path.py` 는 플래그만 읽습니다.
   - 경로 플래그를 준 호출은 지금도 그 값을 씁니다. 이 도우미를 쓰는 스크립트에 `MASC_BASE_PATH` 만 주던 호출자는 1층부터 해당 스크립트의 경로 플래그를 줘야 합니다. 예를 들어 `scripts/measure-keeper-denial-streaks.py` 는 `--base <dir>` 를 받습니다.
2. **시험이 도우미로 작업 폴더를 정합니다.**
   - `test/deps/masc_test_deps.ml` 에 `with_workspace` 를 더합니다.
   - 이 층에서는 도우미가 아직 변수를 씁니다.
3. **Core.**
   - 계약 1~5를 넣고, 도우미를 `Workspace_root.with_adopted` 로 바꿉니다.
   - 값을 비우기만 하던 시험은 그 감싸개를 지웁니다.
   - 변수 순서·STRICT·RESOLUTION_SOURCE 를 시험하던 시험은 지웁니다.
   - `test/dune` 의 빈 값 줄을 지웁니다.
   - 문서, 헌법 `hardcoded_path` 항목, `docs/ENV-CONTRACT.md` 를 고칩니다.
   - 이 RFC 를 지웁니다.
   - task-351 guard 는 남깁니다. 이름이 `test_` 로 시작하지 않는 실행 파일은 기록 파일을 읽습니다. 그래서 임시 폴더를 요청한 작업도 운영 작업 폴더로 갈 수 있습니다. guard 의 주석만 고칩니다.

## 하지 않는 것

- `MASC_BASE_PATH_LEASE_DIR`: lease 를 둘 폴더를 정하는 다른 손잡이입니다. 작업 폴더를 고르지 않습니다.
- `MASC_CONFIG_DIR`: 같은 질문을 던질 수 있지만 이 RFC 밖입니다.
- 남은 변수를 만나면 거절하는 검사.
- 모든 함수에 `~base_path` 를 넘기기.
- 지난 CHANGELOG 항목.

## 검증

- **남은 이름**: 아래 명령이 0건이어야 합니다.
  `git grep -n -E 'MASC_BASE_PATH($|[^_])|base_path_env_key|BASE_PATH_STRICT|RESOLUTION_SOURCE' -- . ':!CHANGELOG.md'`
- **새 시험**: 새로 생긴 동작만 봅니다.
  - 환경 변수가 작업 폴더 결정을 바꾸지 않습니다.
  - `with_adopted` 가 앞 값을 되돌립니다.
  - resolver 가 고른 값이 바뀌면 다시 계산합니다.
  - Keeper 하위 프로세스와 컨테이너 환경에 변수가 없습니다.
  - TUI 가 flag → 현재 폴더 → 기록 파일 순서로 고릅니다.
- **변이**: 위 다섯을 하나씩 되돌리면 시험이 실패해야 합니다.
- **끝에서 끝까지**: `env -i` 와 임시 HOME 으로 확인합니다.
  - 변수만 준 `masc workspace-connection` 은 「작업 폴더 없음」입니다.
  - `--base-path` 를 주면 그 폴더를 고릅니다.
  - 임시 HOME 에 기록 파일이 있으면 그 경로를 고릅니다.
