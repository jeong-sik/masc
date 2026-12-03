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
- 운영자 결정(2026-12-03): 앱의 최소판은 macOS 26 이다. HTTPS 는 켠다(D9).
- 측정: 2026-12-03 04:00 KST, 이 Mac 의 scratchpad 에서 masc 0.83.26 로컬 빌드(`b1c54de7`)로 쟀다. 운영 서버와 다른 base path·port 를 썼고, `env -i` 로 셸 환경 변수를 뺐다. 부하 평균은 약 200 이었다. 스크립트는 PR 본문에 적는다.
- 표시: **[사실]** 코드·문서·데이터에서 확인한 것, **[제안]** 이 RFC 가 내놓는 것, **[확인 필요]** 모르는 것.

## 0. 요약

- 지금 macOS 사용자는 터미널에서 `install.sh` 를 돌린다. 마지막 단계의 `masc setup` 이 모델·sandbox 를 확인하고 서버를 띄운다. 로그인할 때 서버를 다시 띄우는 장치는 어느 설치 경로도 놓지 않는다.
- 이 RFC 는 규칙 하나를 세운다. **앱은 서버에 관한 판단을 스스로 하지 않고 masc CLI 를 부른다.** 앱은 CLI 의 답을 보여 주고, 사용자가 고른 것을 CLI 에 넘긴다.
- 규칙에서 결정 아홉이 나온다.
  - D1. 앱은 서버 실행 파일을 싣지 않는다. 앱과 같은 tag 를 `install.sh` 로 설치하고, base path 와 prefix 를 언제나 넘긴다.
  - D2. 앱은 `masc setup-server` 로 workspace 의 주인을 읽고, 그 답대로 붙거나 띄운다.
  - D3. 서버는 `masc restart` 가 띄운다. 이 길은 모델·sandbox 를 묻지 않는다. 서버는 앱의 자식이 아니다.
  - D4. 앱은 운영자 로그인 뒤에 자기 Worker 토큰 파일을 만든다.
  - D5. 메뉴 막대는 `/health` 의 공개 필드로 상태를 그린다.
  - D6. 업데이트는 더 새로운 tag 만 설치하고, 다시 시작은 사용자가 고른다.
  - D7. 모델과 sandbox 는 서버가 뜬 뒤에 고른다. 앱이 띄운 서버에는 셸의 환경 변수가 없다.
  - D8. 로그인할 때 시작(`SMAppService`)은 첫 버전에 넣지 않는다.
  - D9. HTTPS 는 켠다. 같은 Mac 의 두 번째 서버는 다른 HTTPS port 를 쓴다.
- 하지 않는 것: 앱 안에서 서버 코드를 돌리기, 설치·진단 판단을 Swift 로 다시 쓰기, 다른 Mac 배포용 서명(§3).

## 1. 지금 동작

### 1.1 설치

- **[사실]** `install.sh` 는 플랫폼을 보고 `masc-macos-arm64` 를 고른다(`scripts/install.sh:1321`). 자산은 `SHA256SUMS` 로 검증한다. 검증 파일이 없으면 멈추지만, `--allow-unverified` 나 `MASC_ALLOW_UNVERIFIED=1` 이 있으면 건너뛴다(`:1295-1298`, `:1304`).
- **[사실]** 자산은 `<prefix>/.masc-releases/<release.json 의 sha256>/` 에 놓이고, `<prefix>/masc` 는 그 안을 가리키는 symlink 다. 바꿀 때는 `os.replace` 로 한 번에 바꾼다(`scripts/release-dashboard-bundle.py:450`, `:538-556`).
- **[사실]** 서버는 자기 실행 파일이 `.masc-releases` 아래에 있으면 그 판의 `assets` 를 dashboard 로 쓴다(`lib/installed_dashboard.ml:206-211`). 아니면 `MASC_ASSETS_DIR`, 실행 파일 기준 경로 순으로 찾는다(`lib/web_dashboard.ml:22-31`).
- **[사실]** 실행 파일이 밖에서 요구하는 것은 runtime 묶음에 들어 있다. Homebrew dylib 은 `lib/` 로 옮겨 `@loader_path` 로 고쳐 걸고, Python 과 CA 묶음도 함께 싣는다(`scripts/package-macos-runtime.py:26-38`, `:271-330`). 모든 실행 파일은 ad-hoc 으로 서명한다(`:225-226`).
- **[사실]** 터미널이 아니거나 `--no-wizard` 이면 base path 는 지금 폴더(`$PWD`)다(`scripts/install.sh:929-944`). 기본 workspace 기록(`--record-default`)은 터미널에서 돌릴 때만 남긴다(`:1740-1748`).
- **[사실]** `install.sh` 는 `install-runtime-setup.py` 를 스스로 받아 검증하고 돌린다(`:1707`). 터미널이 아닐 때 workspace 점검이 `needs_attention` 이면 설치가 멈춘다(`scripts/install-runtime-setup.py:2078`).
- **[사실]** `install.sh` 의 끝은 `masc init --config-only`(`:1747`), `masc init --skills-only`(`:1925`), `finish_setup_journey`(`:735`, `:1945`)다. 대화형 journey 는 `masc doctor --json`, `masc workspace-connection`, `masc setup-server` 를 부른 뒤 `masc setup --no-tui` 로 끝난다(`scripts/install-runtime-setup.py:2109`, `:2137`, `:2177`, `:3543`).
- **[사실]** v0.83.25 의 macOS arm64 자산은 모두 합쳐 약 419 MiB 다. 서버 실행 파일 118 MiB, preflight helper 112 MiB, runtime 묶음 55 MiB, browser worker 53 MiB, TUI 38 MiB, ssh bootstrap 33 MiB, dashboard 6 MiB 다.

### 1.2 workspace 하나에 서버 하나

- **[사실]** 서버는 시작하기 전에 base path 의 lease 파일을 kernel `lockf` 로 잡는다(`lib/server/server_startup_takeover.ml:377-387`, `:1049-1067`). 두 번째 `masc start` 는 "Base path … is locked" 를 남기고 끝난다(`:414`). 프로세스가 끝나면 lease 도 풀린다.
- **[사실]** `masc setup-server` 는 아무것도 바꾸지 않고 주인을 알린다. 답은 여섯이다. `free`, `same_workspace`, `same_workspace_on_another_port`, `account_server`, `owner_unannounced`, `unknown_server`(`bin/masc_cli_owner_upgrade.ml:105-113`). `unknown_server` 에는 비어 있는 port 를 `suggested_port` 로 붙인다(`:115-117`). 주인을 읽지 못하면 `masc.setup_server_unread.v1` 을 내고 exit 1 로 끝난다(`:74`, `:96`).
- **[사실]** `owner_unannounced` 는 원인이 다섯이다. 시작하는 중, 끝나는 중, 다른 port, 127.0.0.1 로 닿지 않는 주소, port 를 알리지 않는 옛 MASC 다(`lib/server/server_upgrade_preparation.ml:143-154`). 이 중 시작하는 중만 기다리면 풀린다.
- **[사실]** 서버는 평문 8935 와 TLS 8938 두 listener 로 같은 route 를 연다. 브라우저는 TLS 위에서만 HTTP/2 를 쓴다. 그래서 dashboard 는 8938 에서만 SSE 여러 개를 한 연결로 묶는다. 평문에서는 origin 마다 연결 6개라는 HTTP/1.1 한도를 받는다(`docs/guides/https-and-http2.md:3-13`). Cloudflare Tunnel 도 HTTPS 로만 HTTP/2 origin 에 붙는다(`:55-71`).
- **[사실]** 인증서 파일을 주지 않으면 서버는 `<base>/.masc/tls/` 에 자체 서명 쌍을 만든다(`docs/guides/https-and-http2.md:27-38`). 브라우저는 이 인증서에 경고를 띄운다(`:40`).
- **[사실]** 같은 Mac 에 서버가 둘 뜨면, 두 번째 서버는 HTTPS port 8938 을 잡지 못한다. `https_listener.status` 가 `bind_failed`(EADDRINUSE)였고 HTTP 는 그대로 답했다(측정). HTTPS port 는 `runtime.toml` 의 `transport.https_port` 나 `MASC_HTTPS_PORT` 로 정하고, 기동할 때 한 번 읽는다(`lib/config/env_config_runtime.ml:255-272`, `lib/config/keeper_runtime_setting_registry.ml:684-688`). `masc config set KEY=VALUE` 가 `runtime.toml` 의 key 를 쓴다(`bin/main_eio.ml:2532-2560`).
- **[사실]** 기본 주소는 `127.0.0.1:8935` 다(`lib/config/masc_network_defaults.ml:44`). base path 는 `--base-path`, `MASC_BASE_PATH`, 지금 폴더의 `.masc/config`, 기록해 둔 기본값 순으로 정한다(`lib/config/workspace_root.mli:3-11`).

### 1.3 띄우기, 준비, 상태

- **[사실]** `masc setup` 은 이 순서로 간다. 모델 확인(`bin/masc_cli_setup.ml:417`), sandbox 확인(`:418-431`), 서버 띄우기나 다시 쓰기(`:432`, `prepare_server` 는 `:233-375`), sandbox 선택 저장(`:440`), imp 시작(`:444`). 새로 설치한 workspace 에는 모델도 sandbox 도 없다(`config/keepers-default/imp.toml:4-10`). 그래서 새 workspace 의 `masc setup --no-tui` 는 서버를 띄우기 전에 멈춘다.
- **[사실]** `masc setup` 은 자기가 띄운 서버를, 뒤 단계가 실패하면 멈춘다(`bin/masc_cli_setup.ml:386-392`). 끝까지 가면 서버를 남긴다(`:463-466`). 준비 확인은 0.2초마다 `/health/ready` 를 묻고 60초에서 멈춘다(`:321-327`).
- **[사실]** `masc restart` 는 lease 주인이 없고 port 가 비어 있으면 서버를 새로 띄운다(`bin/masc_cli_restart.ml:157-161`, `:384-388`). 모델이나 sandbox 는 묻지 않는다. 띄우는 실행 파일은 `restart` 를 부른 실행 파일 자신이다(`:410-412`). 준비 확인에 기한이 없다(RFC-server-exit-status-is-recorded-by-its-parent §1.1).
- **[사실]** 측정: `masc init --config-only` 만 한 workspace 에서, 모델과 셸 환경 변수 없이 `masc restart` 가 exit 0 으로 끝났다. 21.1초 뒤 ready 였고 `/health/ready` 는 200 이었다. `setup-server` 답은 `free` 에서 `same_workspace`(`server_version` 포함)로 바뀌었다.
- **[사실]** 두 명령 모두 서버에 자기 환경을 그대로 넘긴다(`bin/masc_cli_setup.ml:263-266`, `bin/masc_cli_restart.ml:424`). 모델 자격 증명이 환경 변수 방식이면, 없을 때 "Set this variable in the shell that starts MASC" 로 끝난다(`bin/main_eio.ml:3569-3571`). 자격 증명은 환경 변수(`Env`)나 파일(`File`)로 적는다(`lib/runtime/runtime_schema.mli:38-39`).
- **[사실]** 서버는 `runtime.toml` 을 고치는 관리자 route 를 연다(`lib/server/server_routes_http_routes_runtime_config.ml:487-640`). 모델 설정을 이어 가는 `POST /api/v1/runtime/setup/resume` 도 있다(`:630`). dashboard 가 이 route 를 부른다(`dashboard/src/api/dashboard-runtime.ts`).
- **[사실]** `/health` 는 인증 없이 열린다(`lib/server/server_routes_http_routes_frontend.ml:38`). 누가 전체 본문을 읽는지는 `board_access_for_request` 판정 하나로 정한다. 익명이면 `version`, `live`, `ready`, `phase` 만 담은 공개 본문이다(`lib/server/server_routes_http_runtime.ml:2147-2171`, `lib/server/server_health_public.ml:3-7`). 측정: 127.0.0.1 에서 토큰 없이 물었을 때는 전체 본문이 왔고, 위 네 key 는 맨 위에 없었다.
- **[사실]** `/health/live` 와 `/health/ready` 는 본문 대신 HTTP 코드로 답한다. `/health/ready` 는 준비 전이면 503 이다(`lib/server/server_routes_http_runtime.mli:378-380`).
- **[사실]** `masc login` 은 서버 없이 로컬에서 bearer token 을 만들어 `<base>/.masc/auth/<agent>.token` 에 쓴다(`bin/main_eio.ml:1656-1662`). `--client-env` 는 꼭 줘야 한다(`:285-296`). 인증이 꺼진 workspace 에서 관리자가 아닌 로그인을 먼저 하면, 인증이 켜지고 첫 관리자는 생기지 않는다(`lib/auth/auth_credential_token.ml:545-559`).

### 1.4 멈추기와 업데이트

- **[사실]** 서버만 멈추는 단독 명령은 없다. `masc setup-stop-previous-owner` 가 주인을 멈춘다(`bin/main_eio.ml:3671`). 이 명령은 `--expected-version` 을 요구한다(`:3668`). 그 값은 `setup-server` 답의 서버 판이다.
- **[사실]** SIGTERM 을 받으면 정리 hook 과 Board flush 를 하고, 10초 안에 끝나지 않으면 강제로 끝난다(`lib/shutdown.ml:15-16`). 돌던 Keeper 턴은 이어 받지 않고 "graceful drop" 으로 적는다(`:195`). RFC-restart-resumes-running-chat-operations 가 이것을 고치는 중이다.
- **[사실]** 문서의 업데이트 길은 `install.sh --version <tag> --force --no-wizard` 다(`docs/INSTALL.md:733`). 설치만으로는 도는 서버가 바뀌지 않는다(`:769-770`). 이전 판으로 `--force` 하면 설정이 초기화될 수 있다(`:771-774`). 판 문자열만으로는 파일을 가를 수 없다(`:738-739`).
- **[사실]** `masc --version` 은 앞의 `v` 없이 판을 찍는다(`scripts/install.sh:1878-1880`). 판이 없는 빌드는 `dev` 다(`lib/build_version/build_version.ml:11`).

### 1.5 launchd 와 Apple

- **[사실]** `install.sh` 는 launchd 를 건드리지 않는다(`launchctl`·`LaunchAgents` 검색 0건). `infrastructure/launchd/com.example.masc.plist.template` 은 손으로 고쳐 쓰는 예시다. 소스 checkout 의 `start-masc.sh` 를 부르고, `KeepAlive` 는 `SuccessfulExit = false` 다(`:27`, `:38-44`).
- **[사실]** RFC-server-exit-status-is-recorded-by-its-parent 는 서버를 launchd 작업으로 띄우는 안을 버렸다(그 문서 §5 「고르지 않은 길」의 "launchd 작업으로 띄우기"). 이유는 에이전트 작업 규칙과 Linux 에 launchd 가 없다는 점이다.
- **[사실]** `SMAppService.agent(plistName:)` 는 앱 안 `Contents/Library/LaunchAgents` 의 plist 를 launchd 에 등록한다. macOS 13 이상이다([SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice), [agent(plistName:)](https://developer.apple.com/documentation/servicemanagement/smappservice/agent(plistname:))).
- **[사실]** 사용자가 허락하지 않으면 `register()` 가 `kSMErrorLaunchDeniedByUser` 로 실패한다. 등록은 됐지만 허락이 남은 상태는 `.requiresApproval` 이다([register()](https://developer.apple.com/documentation/servicemanagement/smappservice/register()), [Status](https://developer.apple.com/documentation/servicemanagement/smappservice/status-swift.enum)).
- **[사실]** 다른 Mac 에서 Gatekeeper 에 막히지 않으려면 Developer ID 로 서명하고 notarize 해야 한다. ad-hoc 서명은 notarize 할 수 없다([Notarizing macOS software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)).
- **[확인 필요]** 문서는 ad-hoc 서명 앱이 `SMAppService` 로 agent 를 등록할 수 있는지, 앱을 바꾼 뒤 등록이 이어지는지 말하지 않는다.

## 2. 제안

### D1. 앱은 서버를 싣지 않고, 같은 tag 를 설치한다

- **[제안]** 앱은 자기 tag 의 `install.sh` 하나만 싣고, hash 를 앱에 고정한다. 처음 열었을 때 `masc` 가 없으면 `install.sh --version <tag> --base-path <b> --prefix <p> --no-wizard` 를 돌린다. 자식 환경에서 `MASC_ALLOW_UNVERIFIED` 를 지우고 설치 인자에서 `--allow-unverified` 를 제외한다(§1.1).
- 앱은 고른 base path 와 prefix 를 user defaults 에 남기고, 이후 모든 CLI 호출에 `--base-path` 를 붙인다. Finder 로 연 앱의 지금 폴더는 workspace 가 아니기 때문이다(§1.1).
- 설치가 `needs_attention` 으로 멈추면, 앱은 그 점검 결과를 보이고 사용자가 다시 시도할 때만 돌린다. 열 때마다 다시 돌리지 않는다.
- 이유:
  - 서버가 한 벌이다. CLI, TUI, 앱이 같은 `.masc-releases` 판을 쓴다. dashboard 경로 규칙(§1.1)도 그대로 맞는다.
  - shim 과 Exact worker 는 서버와 같은 판이어야 한다(RFC-host-and-shim-share-one-build-identity, RFC-server-carries-its-exact-worker-packages). 공식 설치 길이 이미 그렇게 놓는다.
  - 앱이 작다. 서버를 실으면 앱이 약 419 MiB 가 된다(§1.1).
- 단점:
  - 첫 실행에 약 419 MiB 를 받는다. 네트워크가 없으면 첫 실행이 끝나지 않는다.
  - 앱이 내려받은 자산을 돌린다. 자산은 `SHA256SUMS` 로 검증하고, 스크립트는 앱에 고정한 hash 로 검증한다.
- 다른 안: 앱이 release 를 통째로 싣고 `Contents/Resources` 에서 서버를 돌리는 안. 앱 하나로 끝나지만, 서버가 두 벌이 되고(설치판과 앱판), 앱을 바꾸면 도는 서버의 파일이 바뀐다.

### D2. 앱은 `masc setup-server` 의 답대로 붙거나 띄운다

| `setup-server` 답 | 앱이 하는 일 |
|---|---|
| `free` | "서버 시작"을 보인다. 누르면 D3. |
| `same_workspace` | 그 서버에 붙는다. |
| `same_workspace_on_another_port` | 답의 `server_port` 로 붙는다. |
| `account_server` | 붙지 않고 "계정 서버가 이 workspace 를 쓴다"를 보인다. Worker 토큰 길(D4)이 계정 서버에 맞는지 모른다(Q5). |
| `owner_unannounced` | 주인 pid 를 보이고 60초까지 기다린 뒤 `setup-server` 를 다시 부른다. 그래도 같으면 다섯 원인 문장(§1.2)을 보인다. |
| `unknown_server` | 그 port 를 다른 프로세스가 쓴다고 보인다. 답의 `suggested_port` 로 시작할지 묻는다. |
| exit 1, `setup_server_unread` | 읽지 못한 이유를 보이고 아무것도 띄우지 않는다. |

- 앱은 port 나 lease 를 따로 보지 않는다. 판단은 `setup-server` 하나가 한다.
- 앱의 두 창, 또는 앱과 터미널이 동시에 띄워도 서버는 하나다. lease 를 못 잡은 쪽이 끝난다(§1.2). 앱은 D3 가 0 이 아닌 값으로 끝나면 `setup-server` 를 다시 부른다.

### D3. 서버는 `masc restart` 가 띄운다

- 사용자가 시작을 누르면 앱은 선택한 base path와 port로 `setup-server`를 다시 읽는다. 여전히 `free`일 때만 시작하고, 결과가 바뀌면 D2 표의 해당 동작을 따른다. 조회와 실행 사이에도 주인이 생길 수 있다. 시작 경로에는 그 경우 기존 서버를 교체하지 않는 CLI 동작이 필요하다. 현재 `restart`는 그 보장을 제공하지 않는다(§1.3).
- **[제안]** 이 조건을 충족한 뒤 앱은 `<prefix>/masc restart --base-path <b> --port <p>` 를 부른다. 주인이 없으면 새로 띄우고, 주인이 있으면 멈추게 한 뒤 바꾼다(§1.3). 이 길은 모델·sandbox 를 묻지 않으므로 새 workspace 에서도 서버가 뜬다.
- `masc setup --no-tui` 를 쓰지 않는 이유: 새 workspace 에서는 서버를 띄우기 전에 모델 확인에서 멈춘다(§1.3).
- 서버는 detached 로 돈다. 앱을 꺼도 서버는 남는다.
- `restart` 의 준비 확인에는 기한이 없다. 앱은 기다리는 동안 서버 로그 끝 줄을 보이고, 사용자가 기다림을 그만둘 수 있게 한다. 서버가 멈춰 있으면 시작 watchdog(기본 240초)이 서버를 끝낸다.
- 멈춤은 `masc setup-stop-previous-owner --expected-version <setup-server 의 판>` 이다(§1.4). 서버가 판을 답하지 않으면 멈춤 단추를 끄고 이유를 보인다.

### D4. 앱은 운영자 로그인 뒤에 자기 Worker 토큰을 만든다

- **[제안]** 순서는 둘이다.
  1. 운영자 로그인: `masc login --base-path <b> --agent local-admin --role admin --client-env MASC_TOKEN`. `masc setup` 이 쓰는 이름과 같다(`bin/main_eio.ml:3592`).
  2. 앱 로그인: `masc login --base-path <b> --agent masc-app --role worker --client-env MASC_APP_TOKEN`.
- 순서를 지키는 이유: 인증이 꺼진 workspace 에서 Worker 로그인을 먼저 하면 인증이 켜지고 첫 관리자가 생기지 않는다(§1.3).
- 앱은 토큰 파일 경로만 user defaults 에 남긴다. 단계 3a 의 연결 화면과 같은 방식이다. 대화에는 Worker 권한으로 충분하다(RFC-native-keeper-chat-clients D3).
- 같은 agent 이름으로 다시 로그인하면 앞 토큰이 바뀐다. 앱은 401 을 받으면 토큰 파일을 다시 읽는다.
- 측정: 새 workspace 에 서버를 띄운 뒤 1번, 2번 순서로 부르니 둘 다 exit 0 이었다. `masc-app` 토큰으로 Keeper 목록을 읽으면 200, 토큰 없이 읽으면 401 이었다.
- **[확인 필요]** 1번이 `Auth_login.ensure_local_operator` 와 같은 결과를 내는지. 만료 없는 토큰과 만료 있는 토큰 중 무엇을 쓸지.

### D5. 메뉴 막대

- `MenuBarExtra` 하나에 다음을 둔다.
  - 상태: `/health/live` 와 `/health/ready` 의 HTTP 코드, 서버 판은 `setup-server` 의 `server_version`(§1.2, §1.3). 인증이 필요 없다. `/health` 본문은 누가 묻는지에 따라 모양이 달라서(§1.3) 읽지 않는다.
  - 동작: 대화 창 열기, dashboard 열기, 서버 시작·다시 시작, 서버 로그 열기(`<base>/.masc/logs/`).
  - dashboard 는 HTTPS port 로 연다. HTTP/2 를 받기 위해서다(§1.2). 브라우저의 자체 서명 경고를 피하려면, 앱이 자기 창(`WKWebView`)에서 열고 그 workspace 의 `<base>/.masc/tls/server.crt` 만 믿는다. **[확인 필요]** `WKWebView` 가 이 방식으로 HTTP/2 와 SSE 를 문제 없이 쓰는지.
- `/health/ready` 는 앱이 앞에 있을 때 몇 초마다 묻는다. 닿지 않으면 `setup-server` 로 다시 판단한다.

### D6. 업데이트

- **[제안]** 새 앱이 열리면 자기 tag 와 `masc --version` 을 비교한다. 비교 전에 앞의 `v` 를 떼고, `dev` 는 "모름"으로 본다(§1.4).
  - 앱 tag 가 더 새로우면 `install.sh --version <tag> --base-path <b> --prefix <p> --force --no-wizard` 를 돌린다.
  - 같거나, 설치된 판이 더 새롭거나, 모르면 설치하지 않는다. 이전 판 `--force` 는 설정을 초기화할 수 있다(§1.4).
- 설치만으로는 도는 서버가 바뀌지 않는다(§1.4). 앱은 "다시 시작하면 돌던 턴이 끝난다"를 보이고, 사용자가 고를 때 `<prefix>/masc restart` 를 부른다. `restart` 는 부른 실행 파일을 띄우므로 새 판이 뜬다(§1.3). RFC-restart-resumes-running-chat-operations 가 들어오면 이 문구를 바꾼다.
- 설치된 판이 앱보다 새로우면 앱은 대화만 막고 앱 업데이트를 안내한다. 대화 wire 는 ATD 생성 타입이라 판이 다르면 읽지 못할 수 있다.

### D7. 모델과 sandbox 는 서버가 뜬 뒤에 고른다

- **[제안]** 서버가 뜨면 앱은 dashboard 의 모델 설정 화면을 연다. 모델 설정은 서버의 관리자 route 가 이미 한다(§1.3). 앱은 같은 판단을 두 벌로 만들지 않는다.
- 앱이 띄운 서버는 앱의 환경을 물려받는다(§1.3). Finder 로 연 앱에는 셸에서 export 한 API 키가 없다. 그래서 환경 변수 방식의 자격 증명은 앱이 띄운 서버에서 실패한다. 앱은 파일 방식(`File`) 자격 증명을 권한다.
- sandbox 와 imp 시작은 모델을 고른 뒤 `masc setup --no-tui --base-path <b> --port <p>` 로 한다. 그때는 서버가 이미 있으므로 `setup` 이 그 서버를 다시 쓴다(§1.3).
- **[확인 필요]** dashboard 의 모델 설정이 파일 방식 자격 증명을 쓸 수 있는지. 앱이 셸 설정 파일을 읽어 환경을 만드는 안은 넣지 않는다. 어느 셸 파일을 읽을지가 사용자마다 다르기 때문이다.

### D8. 로그인할 때 시작은 첫 버전에 넣지 않는다

- `SMAppService.agent` 가 macOS 의 공식 길이다(§1.5). 하지만 RFC-server-exit-status-is-recorded-by-its-parent 는 launchd 로 띄우는 안을 버렸다(§1.5). 넣으려면 그 RFC 와 함께 다시 정한다.
- 넣지 않는 다른 이유:
  - ad-hoc 서명으로 등록되는지 문서에 없다(§1.5).
  - `KeepAlive` 와 lease 가 만나면, lease 를 못 잡고 끝난 서버를 launchd 가 계속 다시 띄울 수 있다. 코드에서 추정한 것이고 재지 않았다.
- 재는 법: 시험용 앱 하나를 ad-hoc 서명해서 agent 를 등록하고 상태를 본다. 이 Mac 의 로그인 항목을 바꾸므로 운영자 승인을 받고 한다.

### D9. HTTPS 는 켠다

- 서버가 하나인 Mac 에서는 기본값(8938)을 그대로 쓴다. 앱은 HTTPS 를 끄지 않는다. 끄면 dashboard 가 HTTP/1.1 연결 한도를 받는다(§1.2).
- 같은 Mac 에 다른 workspace 의 서버가 8938 을 쥐고 있으면, 앱이 띄운 서버의 HTTPS 는 `bind_failed` 로 남는다(§1.2). 앱은 시작 뒤 `/health` 의 `https_listener.status` 를 읽는다. 앱의 Worker 토큰은 전체 본문을 읽는다(§1.3).
- `bind_failed` 이면 앱은 이를 알리고, 사용자가 고를 때 `masc config set --base-path <b> transport.https_port=<p>` 를 쓴 뒤 `masc restart` 한다. port 를 `runtime.toml` 에 적으므로 터미널에서 다시 띄워도 같은 port 를 쓴다.
- **[확인 필요]** 빈 HTTPS port 를 누가 고르는지. `setup-server` 는 HTTP port 에만 `suggested_port` 를 준다(§1.2). CLI 가 HTTPS port 도 골라 주게 할지, 앱이 정해진 범위에서 고를지.

## 3. 하지 않는 것

- 앱 안에서 서버 코드를 돌리기. 서버는 언제나 설치된 `masc` 실행 파일이다.
- 진단·설치·모델 설정 판단을 Swift 로 다시 쓰기. 앱은 CLI 와 dashboard 의 답을 그린다.
- 다른 Mac 배포용 서명(Developer ID, notarization, hardened runtime). runtime 묶음의 dylib 과 Python 도 다시 서명해야 한다. 운영자가 정한다.
- 여러 workspace 를 한 앱에서 바꿔 가며 쓰기. 첫 버전은 base path 하나다.

## 4. 단계

단계 3a 앱(RFC-native-keeper-chat-clients 단계 3)이 main 에 들어간 뒤 새 스택으로 연다.

- 층 3c-0: 이 RFC.
- 층 3c-1: 메뉴 막대와 상태. `setup-server` 와 `/health` 만 읽는다. 서버를 띄우지 않는다.
- 층 3c-2: 띄우기와 붙기(D2, D3), 로그인(D4).
- 층 3c-3: 첫 실행 설치(D1)와 모델 설정 안내(D7).
- 층 3c-4: 업데이트(D6).
- 확인:
  - 빈 base path 의 새 사용자 계정에서 앱을 처음 연다. 설치, 서버 시작, 모델 설정, 대화 한 턴까지 간다.
  - 이미 `install.sh` 로 설치된 서버가 돌 때 붙는다.
  - 앱을 끄고 다시 연 뒤 서버 상태를 본다.
  - 앱과 터미널에서 동시에 시작해도 서버가 하나인지 본다.
  - 화면은 스크린샷으로 남긴다.

## 5. 열린 질문

- **Q1. ad-hoc 서명과 `SMAppService`.** D8 의 측정 결과로 정한다.
- **Q2. 기다리는 동안 보일 것.** `restart` 와 `setup` 은 사람이 읽는 글만 낸다. 앱이 단계를 보이려면 기계가 읽는 진행 출력이 필요한지.
- **Q3. 최소 macOS — 정함(2026-12-03): macOS 26.** Apple Container 의 최소판(`docs/INSTALL.md:110`)과 같다. runtime 묶음이 적은 14.0(`scripts/package-macos-runtime.py:350`)과 설치 문서의 15(`docs/INSTALL.md:74`)는 CLI 설치에 그대로 둔다.
- **Q4. 첫 실행 base path 와 기본 기록.** 터미널 설치처럼 `~/MASC` 를 권할지(`docs/INSTALL.md:61`). 앱이 고른 workspace 를 기본으로 기록해 터미널 `masc` 도 찾게 할지(§1.1).
- **Q5. 계정 서버.** `account_server` 인 workspace 에 앱이 Worker 토큰으로 붙어도 되는지.
- **Q6. 한 Mac 에 서버 둘 — 정함(2026-12-03): HTTPS 는 켠다.** 두 번째 서버는 다른 HTTPS port 를 쓴다(D9). 남은 것은 빈 port 를 누가 고르는지다.
