---
rfc: "setup-ends-at-the-patchbay-without-a-default-keeper"
title: "설치는 기본 Keeper 없이 패치베이에서 끝난다"
status: Draft
created: 2026-12-21
updated: 2026-12-21
author: claude
related: ["macos-app-hosts-server"]
---

# RFC: 설치는 기본 Keeper 없이 패치베이에서 끝난다

## 0. 요약

지금 설치는 기본 Keeper `imp`를 만든다.
모델, 샌드박스, 목소리, 도구를 모두 imp 기준으로 묻는다.
마지막에는 터미널 UI(TUI)에서 imp와의 첫 대화를 연다.

앞으로 설치는 네 가지만 한다.

1. 작업 공간을 만든다.
2. 작업 공간의 기본 모델 연결을 고르고, 실제 답과 도구 왕복으로 확인한다.
3. 고른 샌드박스를 이 컴퓨터에서 돌릴 수 있는지 보고 기본 이미지를 만든다.
4. 서버를 띄워 둔 채 대시보드를 패치베이로 연다.

Keeper는 만들지 않는다. 사용자가 대시보드에서 첫 Keeper를 만들고 케이블을 꽂는다.
목소리와 도구 단계는 설치에서 빠진다.
README가 워크플로를 패치베이로 설명하므로, 설치가 끝나는 화면도 패치베이여야 설명과 첫 경험이 맞는다.

## 1. 지금 모양

### 1.1 설치기와 마법사

- `scripts/install.sh`는 마법사를 바로 돌릴 수 있는 터미널이면 `:568`을, 아니면 `:571`의
  "Next: choose a model and sandbox, then meet imp"를 출력한다.
  터미널이면 `masc setup`을 이어 실행한다(`:578-604`).
- `scripts/install-runtime-setup.py`의 `journey()`(`:3144-3237`)와 `sandbox_journey()`(`:3248-3289`) 순서는 이렇다.
  1. `doctor --json`으로 상태를 읽는다(`:3145`, 호출은 `:1977`).
  2. "Welcome. Let's make a home for you and imp."(`:3181`).
  3. 「1 · Your workspace」(`:3194`).
  4. 「2 · Connect a model」: "Which connection should imp use first?"(`:1876`).
     저장은 `runtime-default-set … --setup-imp`로 간다(`lib/runtime/runtime_setup_batch.ml:247`).
  5. 「3 · Give imp a voice」와 whisper 질문(`:2405-2462`).
  6. 「4 · Prepare imp's workspace」: 고른 샌드박스를 imp.toml에 쓴다
     (`:2276`, `bin/masc_cli_setup.ml:434-438`, `lib/sandbox_readiness.mli:85-86`).
     같은 단계에서 기본 이미지 `base`를 만든다(`bin/masc_cli_setup.ml:427-428`).
  7. 「5 · Give imp tools」: 브라우저(ego lite), GitHub 로그인, 웹 검색, z.ai, SearXNG(`:2835-2841`, `:3026-3088`).
  8. 「6 · Open your first conversation」: `masc setup --no-tui`를 실행하고 TUI를 연다(`:3275-3289`, `:1994-1999`).

### 1.2 imp가 실제로 맡은 일

| 하는 일 | 위치 | imp가 필요한 이유 |
| --- | --- | --- |
| 모델 연결 확인 | `bin/main_eio.ml:3182-3241` | 확인할 런타임을 imp의 할당으로 고른다. 할당이 없으면 지금도 작업 공간 기본 런타임을 쓴다(`lib/runtime/runtime_verification.ml:504-517`). 확인은 임시 폴더에서 하는 실제 모델 호출과 도구 왕복이고(`bin/main_eio.ml:1779-1800`), Keeper 턴은 돌지 않는다. |
| 샌드박스 선택 저장 | `bin/masc_cli_setup.ml:434-438` | 선택을 imp.toml에만 쓴다. |
| 첫 시작 | `bin/main_eio.ml:3263-3266` | imp에게 Boot 요청을 보낸다. |
| 되살리기 확인 | `bin/masc_cli_model_resume.ml:28-30`, `lib/server/server_routes_http_routes_runtime_config.ml:448-497` | 서버가 setup이 쓴 설정 폴더를 읽는지 imp 파일 위치로 확인한다. 응답은 `imp_directory_confirmed` 하나다(`:474-477`). |
| 런타임 할당 | `lib/runtime/runtime.ml:4195-4198` | `[runtime.assignments] imp`를 쓴다. |
| doctor의 확인 | `lib/operator/onboarding_status.ml:97-118, 203-236` | 모델 확인 대상을 imp로 고르고, Keeper 선언과 샌드박스를 imp 파일로 본다. 행동 `Start_imp`가 `:118, :148, :186, :189, :235`에 있다. |

모델 확인은 imp 없이도 된다. imp는 무엇을 확인할지 고르는 이름으로만 쓰인다.

### 1.3 다시 열 때의 판단

`Onboarding_status.opening`(`lib/operator/onboarding_status.ml:287-304`)은
`Workspace`, `Runtime_configuration`, `Keeper_persistence`가 모두 `Satisfied`일 때만 기존 기록을 연다.
필수 확인 하나라도 `Invalid`면 기록을 열지 않는다(`:296-303`).
저장된 Keeper 기록이 없으면 `Keeper_persistence`는 `Needs_setup`이다(`:148`).
그러면 맨 `masc`는 설치 마법사를 다시 돈다(`bin/main_eio.ml:1443-1445` → `scripts/install-runtime-setup.py:3163`).

`Runtime_configuration`은 setup이 모델을 확인했다는 뜻이 아니다.
`masc init`이 복사하는 `config/runtime.toml`에 이미 `default`가 있다(`config/runtime.toml:714`, `bin/masc_cli_init.ml:128-133`).
그래서 `init`만 한 작업 공간도 이 확인을 통과한다.
setup이 모델을 확인했다는 기록은 어디에도 남지 않는다.
doctor는 도구 호출을 켠 모델의 연결을 `Needs_verification`으로 본다(`:115-118`). 끈 모델은 `Needs_setup`이다(`:111-114`).
지금은 「imp가 대화 기록을 남겼다」가 그 대신 쓰인다.

마법사를 다시 돌면 처음부터 다시 묻는다.

- 빠른 설정은 Claude Code가 있을 때만 나온다(`scripts/install-runtime-setup.py:2490-2491`).
  모델은 늘 `QUICK_MODEL`이고 저장된 모델을 보지 않는다(`:2468`, `:2503`).
- 빠른 설정이 없으면 「1 · Your workspace」부터 묻는다(`:3194`).
  모델 단계도 연결, 모델, 대체 순서를 처음부터 고른다(`:1730-1731`, `:1873-1884`).
- 떠 있는 서버를 계속 쓸지 묻고(`:3209`), 샌드박스도 다시 묻는다(`:3248-3268`).

### 1.4 서버와 대시보드

- setup은 끝날 때 자기가 띄운 서버를 멈춘다(`bin/masc_cli_setup.ml:375-379`).
  `--no-tui`일 때만 서버를 남긴다(`:460-465`).
- `masc dashboard`는 이 컴퓨터에 서버가 떠 있어야 한다(`bin/main_eio.ml:3346-3352`).
  일회용 로그인 링크는 `/auth/local#<code>`이다(`bin/masc_cli_dashboard.ml:52`).
- 로그인 링크 페이지는 로그인한 뒤 고정 경로 `/dashboard`로 보낸다(`lib/auth_preview.ml:417`, `:441`).
  라우터는 빈 경로를 Lanes 목록으로 연다(`dashboard/src/routes/router.ts:400-402`).
  패치베이는 주소에 `view=patchbay`가 있어야 열린다(`dashboard/src/workspaces/lanes/workflows-tab.ts:519-524`).
- Safari는 http 주소에서 로그인 쿠키를 버린다. 링크 페이지는 그 경우 Chrome이나 Firefox로 열라고 안내한다
  (`bin/masc_cli_dashboard.ml:139-142`, `lib/auth_preview.ml:443`).
- 링크는 서버를 띄운 컴퓨터의 브라우저에서만 열린다(`lib/auth_preview.ml:449`).

### 1.5 Keeper 만들기와 샌드박스

- 대시보드 「새 Keeper 만들기」는 이름과 런타임만 묻는다(`dashboard/src/workspaces/keepers/create-keeper-modal.ts:29-37`).
- 서버는 `[keeper]`와 `name`만 쓴다(`lib/server/server_dashboard_http_candle_config.ml:1779-1783`).
  만들기 검사는 샌드박스를 요구하지 않는다.
- 그 Keeper는 부팅할 때 거절된다. 샌드박스가 없기 때문이다(`lib/keeper/keeper_runtime.ml:378-384`).
  docker는 `sandbox_image`도 있어야 한다(`lib/keeper/keeper_meta_contract.ml:184-205`).
  설정 스키마의 기본값 `docker`는 화면 표시용이다(`lib/config_schema_projection.ml:1715-1718`).
- Keeper 설정 화면에는 `keeper.sandbox_image` 칸이 있다(`dashboard/src/workspaces/keepers/keeper-config-value.ts:42, 75`).

### 1.6 기본 파일과 시험

- `config/keepers-default/`에는 `imp.toml` 하나만 있다. 새 작업 공간의 `keepers/`에 심긴다
  (`lib/core/common.ml:67, 108-127`, `bin/masc_cli_init.ml:128-133`,
  `lib/server/server_runtime_config_root_bootstrap.ml:175-206, 261-266`).
- `scripts/install-smoke.sh:156-168`과 `scripts/keeper-first-turn-smoke.py:862-867`은 명단이 `["imp.toml"]`인지 본다.
  `scripts/quickstart-smoke.sh:135-140`은 반대로 아무것도 심기지 않았는지 본다.
- 릴리스 후보 검증 `.github/workflows/release-build.yml`의 "First conversation setup CLI"(`:246-249`)는
  `test/test_setup_cli.py`로 imp Boot 요청을 확인한다.

## 2. 설계

### 2.1 setup이 하는 일

| 단계 | 지금 | 앞으로 |
| --- | --- | --- |
| 작업 공간 | `init --record-default` | 그대로 |
| 모델 연결 | "imp가 먼저 쓸 연결", `--setup-imp` | "작업 공간의 기본 연결". `runtime-default-set --setup-lanes`만 쓴다. |
| 모델 확인 | imp의 할당으로 고른 런타임 | 작업 공간 기본 런타임 |
| 목소리 | 「Give imp a voice」, whisper | 뺀다. `masc voice-local-setup`은 그대로 둔다. |
| 샌드박스 | 고른 샌드박스를 imp.toml에 쓰고 `base` 이미지를 만든다 | 고른 샌드박스를 돌릴 수 있는지 보고 `base` 이미지를 만든다. 선택은 Keeper 파일에 쓰지 않는다. |
| 도구 | 브라우저, GitHub, 웹 검색, z.ai, SearXNG | 뺀다. 각 명령은 그대로 둔다. |
| 끝 | Boot imp, 서버를 멈추고 TUI | 서버를 띄워 둔 채 대시보드를 패치베이로 연다. |

이미지를 만들면 이미지 목록이 바뀐다. 이것은 지금과 같다.

### 2.2 모델 확인의 대상

`setup_validate_runtime`과 doctor는 `keeper_name` 없이 작업 공간 기본 런타임을 확인한다.
기본 런타임이 lane이면 지금처럼 lane의 첫 후보를 확인한다.
도구 호출을 끈 모델이면 지금처럼 거절하고, 문구에서 imp를 뺀다.
확인이 실패하면 3으로 끝난다. 그 밖의 실패는 1이다.
마법사는 3을 받으면 모델 단계로 돌아간다.

### 2.3 다시 열 때의 판단

`opening`에 값 하나를 더한다.

```ocaml
type opening =
  | Open_existing_history
  | Verify_then_patchbay
  | Needs_journey
  | Refused_by_boot
```

`Verify_then_patchbay`는 `Workspace`와 `Runtime_configuration`이 `Satisfied`이고 Keeper 기록이 없을 때다.
이 값은 확인한 사실이 아니라 할 일이다. doctor는 지금처럼 네트워크를 쓰지 않는다.

마법사는 이 값을 받으면 질문 없이 이렇게 한다.

1. 저장된 기본 모델을 지금 확인한다. setup의 모델 확인과 같은 실제 답과 도구 왕복이다.
2. 통과하면 서버를 쓰거나 새로 띄운다. 떠 있는 서버가 설치본과 버전이 같으면 묻지 않는다
   (`select_setup_server`의 `resume_existing`, `scripts/install-runtime-setup.py:2171-2172`).
   그다음 대시보드를 패치베이로 연다.
3. 실패하면 이유를 보여 주고 「2 · Connect a model」부터 시작한다. 작업 공간은 다시 묻지 않는다.

확인을 기록하지 않고 열 때마다 다시 한다.
그래서 확인하지 않은 모델로 패치베이에 들어가는 일이 없다(1.3의 `init`만 한 작업 공간 포함).
첫 Keeper가 기록을 남기기 전까지 맨 `masc`는 열 때마다 모델을 한 번 부른다.
Keeper를 만들었지만 아직 부팅하지 않았어도 같은 길로 패치베이가 열린다.

doctor는 Keeper가 없을 때 `Start_imp` 대신 새 행동 `Create_first_keeper`를 낸다.
그 안내는 `masc dashboard --page patchbay`를 가리킨다.

### 2.4 서버를 누가 띄워 두나

setup은 끝날 때 서버를 멈추지 않는다. 지금 `--no-tui`가 하는 것과 같다(`bin/masc_cli_setup.ml:460-465`).
서버가 떠 있으면 setup은 그 서버를 쓴다(`prepare_server`, `:220`, `:236-237`).
서버를 멈추는 길은 지금처럼 `masc stop`이다.

### 2.5 대시보드 목적지

`masc dashboard`에 목적지를 닫힌 합으로 더한다.

```ocaml
type page = Home | Patchbay
```

명령행은 `masc dashboard --page patchbay`다.
로그인 링크는 `/auth/local?page=patchbay#<code>`이다.
코드는 지금처럼 브라우저가 보내지 않는 `#` 뒤에 있다.
목적지는 비밀이 아니므로 쿼리에 싣는다.
서버는 쿼리를 `page`로 읽고, 링크 페이지가 갈 주소를 그 값으로 정한다.

- `Home`: `/dashboard`
- `Patchbay`: `/dashboard#/lanes?view=patchbay`

모르는 값이면 링크 페이지를 그리지 않고 400으로 답한다.
임의 경로를 받지 않으므로 로그인 뒤 바깥 주소로 보내는 길이 생기지 않는다.

패치베이는 Keeper가 하나도 없을 때 「그룹 · Keeper」 선반에 빈 칸을 그린다.
빈 칸의 「+ Keeper 만들기」는 Keepers 화면과 같은 만들기 창을 연다.
칸은 편집 모드에서, 분류가 전체나 그룹일 때 보인다.
Keeper가 없는 작업 공간에는 케이블도 없어서, 패치베이가 편집 모드로 열린다.
칸은 패치베이가 자기 데이터(Keeper 선언 포함)를 읽은 뒤에만 그린다.
읽기 전에 그리면 Keeper가 있는 작업 공간에서도 잠깐 비었다고 말하기 때문이다.
만들기는 작업 공간 설정을 쓰므로, 관리 권한이 있는 운영자에게만 칸이 보인다.
만들기 창은 자기 스타일을 직접 불러온다. Keepers 화면을 열기 전에는 그 스타일이 아직 없다.

브라우저를 열 수 없는 곳에서는 지금처럼 링크만 출력한다.
SSH로 들어간 Linux에서는 링크가 서버 컴퓨터의 브라우저에서만 열린다(1.4).
setup은 이때 포트 전달 명령 한 줄을 같이 출력한다.
Safari 안내는 지금 링크 페이지의 안내를 그대로 쓴다.

### 2.6 첫 Keeper의 샌드박스

샌드박스 선택은 Keeper 파일에만 산다.
「새 Keeper 만들기」 창에 샌드박스 칸과 이미지 칸을 더한다.

- 샌드박스 칸은 이 컴퓨터에서 쓸 수 있는 백엔드를 보여 준다. 서버가 `Sandbox_readiness`로 그때 읽어 준다.
- 이미지 칸은 이미지 목록에 있는 이름을 보여 준다. setup이 만든 `base`가 여기에 있다.
- 서버의 만들기 처리는 `sandbox_profile`과 `sandbox_image`를 같이 쓴다.
- 만들기 검사는 docker나 microvm인데 이미지가 없으면 거절한다. 부팅할 때 거절하는 조건과 같은 조건이다.

그래서 대시보드에서 만든 Keeper는 바로 부팅한다.
이미지 목록이 비었으면(설치를 샌드박스 단계 전에 멈췄으면) 창은 `base`를 만드는 명령을 보여 준다.

`masc setup`을 샌드박스 플래그 없이 부르면 지금은 imp.toml의 선택을 쓴다(`bin/masc_cli_setup.ml:407-412`).
앞으로는 샌드박스 준비를 건너뛰고 그렇다고 출력한다. 마법사는 늘 플래그를 넘긴다.
doctor의 샌드박스 확인은 imp 파일 대신 이 컴퓨터의 백엔드를 읽는다. 결과는 안내일 뿐이다.

### 2.7 되살리기 확인

`expected_imp_directory`는 "setup이 쓴 설정 폴더를 서버가 읽는가"를 imp 파일 위치로 확인했다.
지금 응답은 `imp_directory_confirmed` 하나만 싣는다.
앞으로는 setup이 자기가 쓴 설정 폴더(`<base>/.masc/config`)를 보내고, 서버가 자기가 읽는 폴더와 비교한다.
응답은 `config_directory_confirmed`다. 지역 운영자만 물을 수 있는 제한은 그대로 둔다.
도커 그룹 세션의 되살리기(`bin/masc_cli_docker_session.ml:68`)도 같은 확인을 쓴다.

### 2.8 기본 Keeper 파일

`config/keepers-default/imp.toml`을 지운다.
폴더에 다른 파일이 없으므로 심는 길(1.6의 세 곳)도 지운다.
이미 imp가 있는 작업 공간은 건드리지 않는다.
그 imp.toml은 그 작업 공간의 보통 Keeper 파일이라 옮기거나 지울 코드가 필요 없다.

### 2.9 시험과 smoke

사용자 결정(시험은 고치지 말고 지운다)에 따라 imp 전용 시험은 지운다.

- `scripts/install-smoke.sh`: 명단이 비었는지 본다.
- `scripts/keeper-first-turn-smoke.py`: 명단 확인을 지운다. 자기 Keeper(`first-turn-*`)로 턴을 도는 확인은 그대로다.
- `test/test_setup_cli.py`: imp Boot 확인을 지운다. 모델 확인, 서버가 남는지, 패치베이 목적지를 확인한다.
  릴리스 단계 이름은 "Setup opens the Patchbay"로 바꾼다.
- `test/test_onboarding_journey.py`: `LocalVoice`, `ImpTools`, `ImpGithubLogin`, `ImpToolsInTheJourney`,
  `ImpToolsAgainstTheBinary`, `BrowserToolReadiness`, `SearchChoices`, `SearxngReadinessDecoding`, `EgoRoute`,
  `HostGithubLoginProbe`, `SearchChoicesAgainstTheBinary`를 지운다. `QuickSetup`에서 목소리 줄을 지운다.
  `Verify_then_patchbay`에서 질문이 없는지, 확인이 실패하면 모델 단계부터 묻는지 확인한다.
- `test/test_onboarding_status.ml`과 `test/stanzas/test_onboarding_status.inc`: imp.toml 의존을 지우고,
  Keeper가 없을 때 `Verify_then_patchbay`와 `Create_first_keeper`를 확인한다.
- `test/test_model_independent_owner.py`, `test/test_server_login_http.ml`: `expected_imp_directory`를 설정 폴더 비교로 바꾼다.
  로그인 링크의 `page` 쿼리와 모르는 값의 400을 확인한다.
- `test/test_runtime_setup_batch.ml`, `test/test_install_runtime_setup.py`, `test/test_runtime_per_keeper_routing.ml`:
  `--setup-imp`, `assignments['imp']`, `bind_imp`를 지운다.
- `test/test_keeper_toml.ml`, `test/test_config_root_embedded_seed.ml`, `test/test_common.ml`,
  `test/test_server_runtime_bootstrap.ml`: 심을 기본 Keeper가 없을 때를 확인한다.
- Keeper 만들기 시험: 샌드박스와 이미지를 같이 쓰는지, 이미지 없는 docker를 거절하는지 확인한다.

### 2.10 문서

- `docs/INSTALL.md`의 imp 절 셋(`:323-536`)을 「패치베이에서 첫 Keeper 만들기」 한 절로 줄인다.
  `docs/INSTALL.ko.md`(`:297-494`)도 같이 바꾼다.
- 빠진 도구 단계의 명령(`masc web-search-setup`, `masc browser-lane-setup`, `masc keeper-github`)을 그 절 끝에 적는다.
- 목소리 설명은 `docs/VOICE-RUNBOOK.md`(`:97-131`, `:376-385`)로 모은다.
- `docs/TUI-GUIDE.md`, `docs/spec/00-glossary.md`, `docs/spec/14-configuration.md`에서 기본 Keeper imp를 지운다.
- README의 「Start here」와 「시작하기」, `scripts/install.sh:568-571`의 안내도 같이 바꾼다.

## 3. 다른 길과 견준 것

| 길 | 장점 | 단점 |
| --- | --- | --- |
| imp를 남기고 끝 화면만 패치베이 | 바꿀 곳이 적다 | 설치가 여전히 imp 기준으로 묻는다. 목소리와 도구 단계가 남는다. |
| imp 대신 이름 없는 기본 Keeper | 첫 대화를 바로 할 수 있다 | 기본 Keeper라는 개념이 그대로 남는다. 샌드박스와 할당이 또 그 Keeper에 묶인다. |
| 확인 없이 패치베이를 바로 여는 값 | 모델 호출이 없다 | 확인하지 않은 모델로 들어간다(1.3). 막으려면 「확인했다」 기록이 새로 필요한데, 그 기록은 모델이 지금 되는지 말해 주지 못한다. |
| Keeper가 없으면 마법사를 처음부터 | 바꿀 곳이 적다 | 열 때마다 작업 공간, 모델, 서버, 샌드박스를 다시 묻는다. 빠른 설정은 저장된 모델을 `QUICK_MODEL`로 바꾼다(1.3). |
| 이 RFC | 설치가 작업 공간, 모델, 샌드박스 준비만 다룬다. 첫 화면이 README 설명과 같다 | 설치 직후에는 대화할 Keeper가 없다. 첫 Keeper가 기록을 남기기 전까지 맨 `masc`가 열 때마다 모델을 한 번 부른다. |

## 4. 하지 않는 것

- imp를 대신할 새 기본 Keeper를 만들지 않는다.
- 있는 작업 공간의 imp를 옮기거나 지우지 않는다.
- 목소리 기능과 도구 명령은 그대로 둔다. 설치 단계에서만 뺀다.
- TUI는 그대로 둔다. Keeper 기록이 있는 작업 공간에서 맨 `masc`는 지금처럼 TUI를 연다.
- Safari가 http에서 쿠키를 버리는 문제는 이 RFC에서 고치지 않는다.

## 5. 순서

단계마다 따로 병합해도 설치가 깨지지 않아야 한다.

1. Keeper 만들기에 샌드박스와 이미지. 서버가 두 값을 쓰고, 만들기 창이 묻는다.
   → 확인: Keeper 만들기 시험, 만든 Keeper가 부팅 검사를 통과하는지.
2. 대시보드 목적지(`--page`, 링크 쿼리).
   → 확인: `test_server_login_http`.
3. setup, doctor, 마법사를 한 PR로 바꾼다. 셋은 한 흐름이라 따로 병합하면 Keeper 없는 TUI가 열린다.
   - setup: 기본 런타임 확인, Boot 삭제, 서버를 남기고 패치베이 열기, `--setup-imp` 삭제,
     샌드박스 선택을 Keeper 파일에 쓰지 않기, 플래그 없는 샌드박스 건너뛰기, 되살리기 확인을 설정 폴더로.
   - doctor: `Verify_then_patchbay`, `Create_first_keeper`, imp 파일 대신 이 컴퓨터의 백엔드.
   - 마법사: `ONBOARDING_OPENINGS`에 새 값, 질문 없는 확인 길, 목소리와 도구 단계 삭제, 질문 문구.
   → 확인: `test_setup_cli.py`, `test_runtime_setup_batch`, `test_onboarding_status`,
     `test_onboarding_journey.py`, `test_install_runtime_setup.py`.
4. 패치베이의 빈 Keeper 칸(2.5).
   imp가 없으면 첫 Keeper를 패치베이에서 만들어야 하므로 5단계보다 먼저 병합한다.
   → 확인: `patchbay.test.ts`의 빈 작업 공간 시험.
5. `config/keepers-default/imp.toml`과 심는 길 삭제, smoke와 릴리스 단계.
   3단계가 setup의 imp.toml 읽기(`bin/masc_cli_setup.ml:400`)를 먼저 지운다.
   → 확인: 바뀐 릴리스 단계와 `install-smoke.sh`는 `release-candidate.yml`에서만 돈다.
   그 workflow는 `release/v*` 가지와 버전 태그에서만 돌므로, 다음 릴리스 후보에서 처음 확인한다.
6. 문서와 README.

## 6. 열린 질문

1. Keeper 만들기 창이 샌드박스 백엔드 목록을 그때마다 읽으면 Docker 확인에 몇 초가 걸릴 수 있다.
   창을 열 때 읽을지, 칸을 펼칠 때 읽을지는 1단계에서 재고 정한다.
