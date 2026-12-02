---
rfc: "macos-app-hosts-server"
title: "macOS 앱은 서버를 찾거나 띄우고, 그 판단은 masc CLI 가 한다"
status: Draft
created: 2026-12-03
updated: 2026-12-03
author: claude
related: ["native-keeper-chat-clients", "masc-restart-replaces-the-workspace-server", "server-exit-status-is-recorded-by-its-parent", "restart-resumes-running-chat-operations", "host-and-shim-share-one-build-identity"]
---

# macOS 앱은 서버를 찾거나 띄우고, 그 판단은 masc CLI 가 한다

- 상태: 초안.
- 계기: 2026-12-02 운영자가 "macOS 버전 안에서 서버도 같이 도는가", "사용자라면 무엇이 편할까"를 물었다. `.app` 하나를 열면 서버가 뒤에서 뜨고 메뉴 막대에 상태가 보이는 모양을 제안했다. 운영자는 이 일을 macOS 대화 앱 다음 차례로 정했다(RFC-native-keeper-chat-clients §3).
- 근거 기준: 코드는 `origin/main` `666a56dd` 에서 읽었다. Apple 문서는 2026-12-03 에 읽었다. release 크기는 v0.83.25 자산 목록(`gh release view`)이다.
- 표시: **[사실]** 코드·문서·데이터에서 확인한 것, **[제안]** 이 RFC 가 내놓는 것, **[확인 필요]** 모르는 것.

## 0. 요약

- 지금 macOS 사용자는 터미널에서 `install.sh` 를 돌린다. 마지막 단계의 `masc setup` 이 서버를 띄운다. 로그인할 때 서버를 다시 띄우는 장치는 어느 설치 경로도 놓지 않는다.
- 이 RFC 는 규칙 하나를 세운다. **앱은 서버에 관한 판단을 스스로 하지 않고 masc CLI 를 부른다.** 앱은 CLI 의 답을 보여 주고, 사용자가 고른 것을 CLI 에 넘긴다.
- 규칙에서 결정 일곱이 나온다.
  - D1. 앱은 서버 실행 파일을 싣지 않는다. 앱과 같은 tag 의 release 를 공식 설치 길로 놓는다.
  - D2. 앱은 `masc setup-server` 로 workspace 의 주인을 읽고, 그 답대로 붙거나 띄운다.
  - D3. 서버는 `masc setup` 이 띄운다. 서버는 앱의 자식이 아니다. 앱을 꺼도 서버는 돈다.
  - D4. 앱은 `masc login --role worker` 로 자기 Worker 토큰 파일을 만들고, 그 경로만 기억한다.
  - D5. 메뉴 막대는 `/health` 의 공개 필드로 상태를 그린다.
  - D6. 앱 업데이트는 새 tag 설치와 재시작 확인으로 나뉜다. 재시작은 사용자가 고른다.
  - D7. 로그인할 때 시작(`SMAppService`)은 첫 버전에 넣지 않는다. ad-hoc 서명에서 되는지 먼저 잰다.
- 하지 않는 것: 앱 안에서 서버 코드를 돌리기, 설치·진단 판단을 Swift 로 다시 쓰기, 다른 Mac 배포용 서명(§3).

## 1. 지금 동작

### 1.1 설치

- **[사실]** `install.sh` 는 플랫폼을 보고 `masc-macos-arm64` 를 고른다(`scripts/install.sh:1321`). `SHA256SUMS` 로 자산을 검증하고, 없으면 멈춘다(`:1304`, `:1369`).
- **[사실]** 자산은 `<prefix>/.masc-releases/<release.json 의 sha256>/` 에 놓이고, `<prefix>/masc` 는 그 안을 가리키는 symlink 다. 바꿀 때는 `os.replace` 로 한 번에 바꾼다(`scripts/release-dashboard-bundle.py:450`, `:538-556`).
- **[사실]** 서버는 자기 실행 파일이 `.masc-releases` 아래에 있으면 그 판의 `assets` 를 dashboard 로 쓴다(`lib/installed_dashboard.ml:206-211`). 아니면 `MASC_ASSETS_DIR`, 실행 파일 기준 경로 순으로 찾는다(`lib/web_dashboard.ml:22-31`).
- **[사실]** 실행 파일이 밖에서 요구하는 것은 runtime 묶음에 들어 있다. Homebrew dylib 은 `lib/` 로 옮겨 `@loader_path` 로 고쳐 걸고, Python 과 CA 묶음도 함께 싣는다(`scripts/package-macos-runtime.py:26-38`, `:271-330`). 모든 실행 파일은 ad-hoc 으로 서명한다(`:225-226`).
- **[사실]** `install.sh` 의 끝은 `masc init --config-only`(`:1747`), `masc init --skills-only`(`:1925`), `finish_setup_journey`(`:735`, `:1945`)다. 대화형 journey 는 `masc doctor --json`, `masc workspace-connection`, `masc setup-server` 를 부른 뒤 `masc setup --no-tui` 로 끝난다(`scripts/install-runtime-setup.py:2109`, `:2137`, `:2177`, `:3543`).
- **[사실]** `install.sh` 는 launchd 를 건드리지 않는다(`launchctl`·`LaunchAgents` 검색 0건). `infrastructure/launchd/com.example.masc.plist.template` 은 손으로 고쳐 쓰는 예시다. 소스 checkout 의 `start-masc.sh` 를 부르고, `KeepAlive` 는 `SuccessfulExit = false` 다(`:27`, `:38-44`).
- **[사실]** v0.83.25 의 macOS arm64 자산은 모두 합쳐 약 419 MiB 다. 서버 실행 파일 118 MiB, preflight helper 112 MiB, runtime 묶음 55 MiB, browser worker 53 MiB, TUI 38 MiB, ssh bootstrap 33 MiB, dashboard 6 MiB 다.

### 1.2 workspace 하나에 서버 하나

- **[사실]** 서버는 시작하기 전에 base path 의 kernel `lockf` lease 를 잡는다(`lib/server/server_startup_takeover.ml:377-387`). 두 번째 `masc start` 는 "Base path … is locked" 를 남기고 끝난다(`:414`).
- **[사실]** `masc setup-server` 는 아무것도 바꾸지 않고 주인을 알린다. 답은 `free`, `same_workspace`, `same_workspace_on_another_port`(pid·port 포함), `owner_unannounced`, `unknown_server` 다(`bin/masc_cli_owner_upgrade.ml:105-113`).
- **[사실]** 기본 주소는 `127.0.0.1:8935` 다(`lib/config/masc_network_defaults.ml:44`). base path 는 `--base-path`, `MASC_BASE_PATH`, 지금 폴더의 `.masc/config`, 기록해 둔 기본값 순으로 정한다(`lib/config/workspace_root.mli:3-11`).

### 1.3 띄우기, 준비, 상태

- **[사실]** `masc setup` 은 sandbox 를 확인하고, image 를 준비하고, 서버를 띄우거나 이미 있는 서버를 쓰고, 운영자 로그인을 만든다(`bin/masc_cli_setup.ml:385-470`). 서버를 띄우거나 다시 쓰는 판단은 `prepare_server`(`:233-375`), 운영자 로그인은 `bin/main_eio.ml:3592` 다. 띄운 서버는 detached 로 돌고, 로그는 `<base>/.masc/logs/masc-server-<port>.log` 다(`lib/server_lifecycle/masc_server_lifecycle.ml:85`).
- **[사실]** 준비 확인은 0.2초마다 `/health/ready` 를 묻고 60초에서 멈춘다(`bin/masc_cli_setup.ml:321-327`).
- **[사실]** `/health` 는 인증 없이 열린다(`lib/server/server_routes_http_routes_frontend.ml:38`). 익명 응답은 `version`, `live`, `ready`, `phase` 를 담는다(`lib/server/server_health_public.ml:3-7`). `/health/ready` 는 준비 전이면 503 이다(`lib/server/server_health_paths.ml:25`).
- **[사실]** `masc login` 은 서버 없이 로컬에서 bearer token 을 만들어 파일에 쓴다(`bin/main_eio.ml:1656-1662`). 파일은 `<base>/.masc/auth/<agent>.token` 이다.

### 1.4 멈추기와 업데이트

- **[사실]** 서버만 멈추는 단독 명령은 없다. `masc setup-stop-previous-owner` 가 주인을 멈추고(`bin/main_eio.ml:3671`), `masc restart` 는 앞 서버를 멈춘 뒤 같은 실행 파일로 다시 띄운다(`:3684`).
- **[사실]** SIGTERM 을 받으면 정리 hook 과 Board flush 를 하고, 10초 안에 끝나지 않으면 강제로 끝난다(`lib/shutdown.ml:15-16`). 돌던 Keeper 턴은 이어 받지 않고 "graceful drop" 으로 적는다(`:195`). RFC-restart-resumes-running-chat-operations 가 이것을 고치는 중이다.
- **[사실]** 문서의 업데이트 길은 `install.sh --version <tag> --force --no-wizard` 다. 설치만으로는 도는 서버가 바뀌지 않는다. 일을 정리하고 서버를 다시 띄운 뒤 `/health?full=1` 을 확인하라고 한다(`docs/INSTALL.md:733`, `:769-770`).

### 1.5 Apple

- **[사실]** `SMAppService.agent(plistName:)` 는 앱 안 `Contents/Library/LaunchAgents` 의 plist 를 launchd 에 등록한다. macOS 13 이상이다([SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice), [agent(plistName:)](https://developer.apple.com/documentation/servicemanagement/smappservice/agent(plistname:))).
- **[사실]** 사용자가 허락하지 않으면 `register()` 가 `kSMErrorLaunchDeniedByUser` 로 실패한다. 등록은 됐지만 사용자의 허락이 남은 상태는 `.requiresApproval` 이다([register()](https://developer.apple.com/documentation/servicemanagement/smappservice/register()), [Status](https://developer.apple.com/documentation/servicemanagement/smappservice/status-swift.enum)).
- **[사실]** 다른 Mac 에서 Gatekeeper 에 막히지 않으려면 Developer ID 로 서명하고 notarize 해야 한다. ad-hoc 서명은 notarize 할 수 없다([Notarizing macOS software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)).
- **[확인 필요]** 문서는 ad-hoc 서명 앱이 `SMAppService` 로 agent 를 등록할 수 있는지, 앱을 바꾼 뒤 등록이 이어지는지 말하지 않는다.

## 2. 제안

### D1. 앱은 서버를 싣지 않고, 같은 tag 의 release 를 공식 길로 놓는다

- **[제안]** 앱은 자기 tag 의 `install.sh` 와 `install-runtime-setup.py` 만 싣는다. 처음 열었을 때 `masc` 가 없으면 그 tag 로 `install.sh --version <tag> --no-wizard` 를 돌린다.
- 이유:
  - 서버가 한 벌이다. CLI, TUI, 앱이 같은 `.masc-releases` 판을 쓴다. 서버의 dashboard 경로 규칙(§1.1)도 그대로 맞는다.
  - shim 과 Exact worker 는 서버와 같은 판이어야 한다(RFC-host-and-shim-share-one-build-identity, RFC-server-carries-its-exact-worker-packages). 공식 설치 길이 이미 그렇게 놓는다.
  - 앱이 작다. 서버를 싣으면 앱이 약 419 MiB 가 된다(§1.1).
- 단점:
  - 첫 실행에 약 419 MiB 를 받는다. 네트워크가 없으면 첫 실행이 끝나지 않는다.
  - 앱이 내려받은 스크립트를 돌린다. 앱에 실린 스크립트의 hash 와 tag 를 고정하고, 자산은 `SHA256SUMS` 로 검증한다(§1.1).
- 다른 안: 앱이 release 를 통째로 싣고 `Contents/Resources` 에서 서버를 돌리는 안. 앱 하나로 끝나지만, 서버가 두 벌이 되고(설치판과 앱판), 앱을 바꾸면 도는 서버의 파일이 바뀐다.

### D2. 앱은 `masc setup-server` 의 답대로 붙거나 띄운다

| `setup-server` 답 | 앱이 하는 일 |
|---|---|
| `free` | 사용자에게 "서버 시작"을 보인다. 누르면 D3. |
| `same_workspace` | 그 서버에 붙는다. |
| `same_workspace_on_another_port` | 답의 port 로 붙는다. |
| `owner_unannounced` | 주인 pid 를 보이고, 준비될 때까지 `/health/ready` 를 기다린다. |
| `unknown_server` | 그 port 를 다른 프로세스가 쓴다고 보이고, 아무것도 띄우지 않는다. |

- base path 는 CLI 와 같은 순서로 정한다(§1.2). 앱은 고른 base path 를 화면에 보인다.
- 앱은 port 나 lease 를 따로 보지 않는다. 판단은 `setup-server` 하나가 한다.

### D3. 서버는 `masc setup` 이 띄운다

- **[제안]** 앱은 `masc setup --no-tui --base-path <b> --port <p>` 를 부른다. sandbox, image, 서버 시작, 운영자 로그인을 CLI 가 그 순서대로 한다(§1.3).
- 서버는 detached 로 돈다. 앱을 꺼도 서버는 남는다. 터미널과 TUI 에서 쓰던 서버와 같은 모양이다.
- 멈춤과 다시 시작은 `masc setup-stop-previous-owner`, `masc restart` 를 부른다(§1.4).
- **[확인 필요]** `masc setup --no-tui` 는 진행 상황을 사람이 읽는 글로만 낸다. 앱이 단계별로 보이려면 기계가 읽는 진행 출력이 필요하다. 필요하면 CLI 에 더하고(층 3c-2), 앱은 그것만 읽는다.

### D4. 앱은 자기 Worker 토큰 파일을 만든다

- **[제안]** 앱은 `masc login --base-path <b> --agent masc-app --role worker` 를 부른다. 토큰은 `<base>/.masc/auth/masc-app.token` 에 생기고, 앱은 그 경로만 user defaults 에 남긴다. 단계 3a 의 연결 화면과 같은 방식이다.
- 운영자 토큰(`local-admin`)은 쓰지 않는다. 대화에는 Worker 권한으로 충분하다(RFC-native-keeper-chat-clients D3).
- **[확인 필요]** 만료 없는 토큰과 만료 있는 토큰 중 무엇을 쓸지. 만료를 두면 앱이 다시 만드는 때를 정해야 한다.

### D5. 메뉴 막대

- `MenuBarExtra` 하나에 다음을 둔다.
  - 상태: `/health` 의 `live`, `ready`, `phase`, `version`(§1.3). 인증이 필요 없다.
  - 동작: 대화 창 열기, dashboard 열기(`http://127.0.0.1:<port>/`), 서버 시작·다시 시작, 서버 로그 열기(§1.3 경로).
- `/health` 는 앱이 앞에 있을 때 몇 초마다 묻는다. 서버가 없으면 `setup-server` 로 다시 판단한다.

### D6. 업데이트

- **[제안]** 새 앱이 열리면 자기 tag 와 `masc --version` 을 비교한다. 다르면 그 tag 로 `install.sh --version <tag> --force --no-wizard` 를 돌린다. 설치만으로는 도는 서버가 바뀌지 않는다(§1.4).
- 그다음 앱은 "다시 시작하면 돌던 턴 N개가 끝난다"를 보이고, 사용자가 고를 때 `masc restart` 를 부른다. RFC-restart-resumes-running-chat-operations 가 들어오면 이 문구를 바꾼다.
- 서버 판이 앱보다 새로우면 앱은 대화만 막고, 앱 업데이트를 안내한다. 대화 wire 는 ATD 생성 타입이라 판이 다르면 읽지 못할 수 있다.

### D7. 로그인할 때 시작은 첫 버전에 넣지 않는다

- `SMAppService.agent` 가 맞는 길이다(§1.5). launchd 가 부모가 되면 종료 상태도 launchd 가 받는다. 이는 RFC-server-exit-status-is-recorded-by-its-parent 의 방향과 맞는다.
- 넣지 않는 이유:
  - ad-hoc 서명으로 등록되는지 문서에 없다(§1.5).
  - `KeepAlive` 와 lease 가 만나면, lease 를 못 잡고 끝난 서버를 launchd 가 계속 다시 띄울 수 있다. 이것은 코드에서 추정한 것이고, 아직 재지 않았다.
- 재는 법: 시험용 앱 하나를 ad-hoc 서명해서 agent 를 등록하고 상태를 본다. 이 Mac 의 로그인 항목을 바꾸므로 운영자 승인을 받고 한다.

## 3. 하지 않는 것

- 앱 안에서 서버 코드를 돌리기. 서버는 언제나 설치된 `masc` 실행 파일이다.
- 진단·설치 판단을 Swift 로 다시 쓰기. 앱은 CLI 의 답을 그린다.
- 다른 Mac 배포용 서명(Developer ID, notarization, hardened runtime). runtime 묶음의 dylib 과 Python 도 다시 서명해야 한다. 운영자가 정한다.
- 여러 workspace 를 한 앱에서 바꿔 가며 쓰기. 첫 버전은 base path 하나다.

## 4. 단계

단계 3a 앱(RFC-native-keeper-chat-clients 단계 3)이 main 에 들어간 뒤 새 스택으로 연다.

- 층 3c-0: 이 RFC.
- 층 3c-1: 메뉴 막대와 상태. `setup-server` 와 `/health` 만 읽는다. 서버를 띄우지 않는다.
- 층 3c-2: 띄우기와 붙기(D2, D3), Worker 토큰(D4). `masc setup` 에 기계가 읽는 진행 출력이 필요하면 이 층이 CLI 쪽을 먼저 더한다.
- 층 3c-3: 첫 실행 설치(D1).
- 층 3c-4: 업데이트(D6).
- 확인: 빈 base path 의 새 사용자 계정에서 앱을 처음 열어 설치, 서버 시작, 대화 한 턴까지 간다. 이미 `install.sh` 로 설치된 서버가 돌 때 붙는다. 앱을 끄고 다시 연 뒤 서버 상태를 본다. 화면은 스크린샷으로 남긴다.

## 5. 열린 질문

- **Q1. ad-hoc 서명과 `SMAppService`.** D7 의 측정 결과로 정한다.
- **Q2. `masc setup` 진행 출력.** 지금 출력으로 앱이 단계를 보일 수 있는지, JSON 줄 출력을 더해야 하는지.
- **Q3. 최소 macOS.** runtime 묶음은 14.0 이라 적고(`scripts/package-macos-runtime.py:350`), 설치 문서는 15 이상이라 한다(`docs/INSTALL.md:74`). Apple Container 는 26 이상이다(`:110`). 앱의 최소판은 둘 중 하나로 맞춘다.
- **Q4. 첫 실행 base path.** 새 사용자에게 `~/MASC` 를 권하는 터미널 설치(`docs/INSTALL.md:61`)를 따를지, 앱이 고르게 할지.
