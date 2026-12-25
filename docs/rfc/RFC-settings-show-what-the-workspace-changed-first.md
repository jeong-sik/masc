---
rfc: "settings-show-what-the-workspace-changed-first"
title: "Settings Show What the Workspace Changed First"
status: Draft
created: 2026-12-19
updated: 2026-12-24
author: vincent
related: ["exact-lane-walks-one-slot-list"]
---

# RFC settings-show-what-the-workspace-changed-first: 설정 화면은 바꾼 값부터 보인다

## 0. 요약

대시보드 「워크스페이스 설정」의 사이드바는 칸 수를 보여 준다. 운영 워크스페이스(2026-12-19)에서 합이 3,708이고, 「프로바이더 · 모델」 하나가 3,267이다.
그런데 모델·프로바이더 밖에서 이 워크스페이스가 기본값과 다르게 쓴 값은 14개다. 그중 9개가 라우팅이다.

이 RFC 는 서버가 칸마다 「파일에 썼는가, 쓴 값이 이 빌드의 기본값과 같은가」를 타입으로 알려 주게 한다.
대시보드는 그 타입으로 첫 화면에 바꾼 값을 모아 보여 주고, 메뉴에 바꾼 값의 수를 적는다.
칸은 사람이 바꾸려는 주제로 묶고, 드물게 바꾸는 묶음은 접어 둔다. 저장하면 바뀌는 값은 전후와 적용 시점으로 보여 준다. 숫자는 단위에 맞는 그림으로 보여 준다.

시안: Design 캔버스 「MASC 워크스페이스 설정 재설계 시안」(홈 · 근거 · 모델 목록 세 장).

## 1. 지금 (`2c2f6ec1044`)

### 1.1 칸 3,708개의 출처 (2026-12-19 운영 워크스페이스 실측)

| 칸 | 수 | 근거 |
|---|---|---|
| 모델 능력 정보 (`models.*`) | 1,679 | 모델 241개 × 약 7칸. `api-name`, `streaming`, `tools-support`, `max-context`, `capabilities.*` |
| 빈 선택 칸 | 약 982 (계산) | `config_schema_projection.ml:1125-1210` 4단계가 프로바이더 39·모델 241·바인딩 211 마다 2칸씩 값 없는 칸을 넣는다 |
| 프로바이더 정의 (`providers.*`) | 268 | 프로바이더 39개 |
| 바인딩 · 기타 | 338 | 3,267 에서 위 셋을 뺀 값 |
| 나머지 6개 분류 | 441 | 라우팅 144, 샌드박스 163, 일반 40, 음성 40, Keeper 30, 보드 24 |

사이드바 숫자는 서버 JSON 의 `field_count`(`config_schema_projection.ml:1723`, 칸 수)를 그대로 쓴다(`dashboard/src/workspaces/settings/index.ts:597`).

### 1.2 사람이 실제로 바꾸는 것

- 모델·프로바이더를 뺀 runtime.toml 값 가운데 이 빌드의 `config/runtime.toml` 과 값이 다른 키는 14개다.
  `runtime.default`, exact lane `slots` 다섯, lane `candidates` 둘, `fusion.presets.trio.panel`, `discord.trigger_policy`,
  `wire_capture.max_bytes`, `sandbox.microvm_memory`, `skills.sources`, `typesafeai.excluded_keepers`.
- 레인이나 Keeper 배정에 이름이 나오는 모델은 241개 중 59개다.
- `runtime_config_write` audit 585건(2026-11-19 ~ 12-19 KST):
  TUI 선호 169, raw 저장 125, Keeper 런타임 배정 118, 설정 폼 저장 96, lane 라우팅 77.
  설정 폼 96건 중 78건이 Keeper 파일, 18건이 runtime.toml 이다. 74건(77%)이 값을 하나만 바꿨다.

### 1.3 화면이 기본값을 모른다

- `provenance` 는 키가 파일에 있으면 `project` 다. 이 빌드가 내놓는 값과 같은 값을 그대로 적은 키도 `project` 다.
  그래서 대시보드는 「바꾼 값」을 가려낼 수 없다.
- 레지스트리 행의 `default_value` 는 표시용 문자열(`Registry.default_display`)이고 `current_value` 는 타입 있는 값이다.
  둘을 비교하면 `300` 과 `"300"` 처럼 모양이 다르다.
- 빈 선택 칸은 현재값과 기본값이 모두 `null` 이다. `runtime.default` 처럼 비어 있어도 보여야 하는 칸도 같은 모양이라 둘을 가려낼 수 없다.

### 1.4 대시보드가 글자로 짐작한다

- `dashboard/src/workspaces/settings/types.ts:80` `matchCanonicalCategoryId` 는 서버 분류 id 와 제목에 `includes('provider')` 같은 부분 문자열 비교를 한다.
  서버 분류는 닫힌 합(`config_category`, 7개)인데, 대시보드에는 서버가 내지 않는 별칭 17개가 남아 있다.
- `index.ts:137` `imageCapability` 는 키가 `supports_image_input` 으로 끝나는지 본다.
- 모든 칸에 영어 배지 넷(`provenance`, `reload_scope`, `secret`, `read-only`)이 붙는다.

## 2. 결과

- 사이드바 숫자는 그 분류에서 기본값과 다르게 쓴 값의 수다. 0이면 숫자를 쓰지 않는다.
- 첫 화면은 「한눈에 보기」다. 메뉴의 화면마다 무엇을 바꾸는 곳인지 한 줄로 적고, 그 아래에 기본값과 다른 값을 전후로 보여 준다.
- 화면은 사람이 바꾸려는 주제(웹 검색, 샌드박스, 기록 보관 …)로 나눈다. 한 화면 안에서도 주제로 묶고, 드물게 바꾸는 묶음은 접는다. 바꾼 값이 든 묶음은 펼쳐 둔다.
- 한 값은 한 곳에서만 고친다. 모델과 순서는 모델 화면, 메신저를 켜는 스위치와 답하는 때는 연결 카드에서 고친다.
- 저장은 화면 아래 고정 바에서 한 번에 한다. 바는 서버를 다시 시작해야 적용되는지 말한다. 「바뀌는 것 보기」는 값 전후와 적용 시점(바로 / 다음 턴부터 / 재시작 뒤)을 바 바로 위에 편다. diff 는 접어 둔다.
- 프로바이더·모델은 입력칸 목록이 아니라 모델 한 줄의 목록과 옆 서랍이다.
- 숫자는 서버가 알려 준 단위로 보여 준다. 간격은 시간 눈금으로, 범위는 슬라이더로 그린다.
- 대시보드는 키 이름의 글자로 분류·단위·능력을 짐작하지 않는다.

## 3. 설계

### 3.1 칸의 값 상태 (서버, 층 1)

`Config_schema_projection.field_spec` 에 닫힌 합 하나를 더한다.

```ocaml
type value_state =
  | Optional_unset          (* 항목이 받을 수 있는 선택 키. 값도 기본값도 없다 *)
  | Inherited               (* 이 대상의 파일에 없다. 기본값, 환경변수, 상위 설정이 정한다 *)
  | Written_as_shipped      (* 파일에 썼고, 이 빌드의 config/runtime.toml 과 같은 값이다 *)
  | Written_unlike_shipped  (* 파일에 썼고, 이 빌드가 같은 키에 둔 값과 다르다 *)
  | Written_unshipped       (* 파일에 썼고, 이 빌드는 그 키에 값을 두지 않는다 *)
```

「바꾼 값」과 「더한 값」을 가른다. 운영 워크스페이스(2026-12-19)에서 기본 파일에 없는 키를 쓴 칸은
라우팅 135, 샌드박스 106, 프로바이더·모델 약 1,850개다. lane, SSH endpoint, 모델 정의처럼 워크스페이스가 선언한 것이다.
기본 파일에 있는 키를 다른 값으로 바꾼 칸은 그보다 훨씬 적다(§1.2 의 14개).
둘을 한 상태로 두면 사이드바 숫자가 다시 수백이 된다.
레지스트리 키 106개 중 기본값이 코드에만 있고 기본 파일에 없는 키는 4개다. 이 넷은 써도 `Written_unshipped` 다.

- runtime 대상은 워크스페이스 runtime.toml 과 이 빌드에 들어 있는 `config/runtime.toml`(`Embedded_config`)을 비교한다.
  두 파일 모두 `Keeper_toml_loader.parse_toml` 로 읽는다. 줄 끝과 문자열 이스케이프를 같게 다듬어야 같은 값이 같게 읽힌다.
  키마다 TOML 값을 비교하고, 값 비교는 `toml_value` 의 모든 생성자를 적은 동등 함수로 한다.
  표는 키 순서와 쓴 모양(`[표]`·`{ 인라인 }`·`[[배열]]`)이 달라도 같은 내용이면 같다.
  들어 있는 파일은 처음 읽을 때 한 번 풀어 둔다.
- 4단계 선택 칸은 만들 때 `Optional_unset` 을 받는다. `null` 인지 보고 짐작하지 않는다.
- Keeper·그룹 대상에는 비교할 기본 파일이 없다. 파일에 쓴 칸은 `Written_unshipped`, 아니면 `Inherited` 다.
- 이 빌드의 `config/runtime.toml` 을 읽지 못하면 스키마 읽기는 `Store_unavailable` 로 끝난다.
  레지스트리의 `default_display` 도 이때 이미 `Config_error` 를 낸다. 빌드가 깨진 것이다.
- REST JSON 은 `"value_state"`, GraphQL 은 `valueState: ConfigValueState!` 로 낸다.
- `provenance` 는 그대로 둔다. 값이 어디서 왔는지(파일·환경변수·Keeper)와 기본값과 같은지는 다른 질문이다.

알려진 한계:

- `sandbox.microvm_memory` 의 `2048m` 과 `2g` 는 같은 크기지만 TOML 문자열이 달라서 `Written_unlike_shipped` 다.
  메모리 크기를 타입으로 읽는 일은 이 RFC 밖이다.
- 비어 있을 때 정해진 값으로 읽히는데 그 값이 코드에만 있는 키는, 바꿔 써도 `Written_unshipped` 다.
  그래서 「기본값과 다름」에 세이지 않는다. 커넥터 키 6개가 그렇다.
  `slack.enabled`·`poll_enabled`·`poll_interval_sec`, `discord.enabled`, `telegram.enabled`, `imessage.enabled` 이다.
  예: Slack 을 끄면 `slack.enabled = false` 가 「이 워크스페이스가 더한 값」에 들어간다.
  층 1b 가 이 6개의 기본값을 `config/runtime.toml` 로 옮기고, 읽는 곳이 비어 있으면 그 파일을 읽는다.
  부팅과 대시보드 저장 뒤 실시간 반영이 같은 함수로 읽는다.
  `slack.trigger_policy`·`discord.trigger_policy` 는 이미 그 파일에 있었고, 코드에 있던 같은 값의 상수만 지운다.
  `imessage.poll_interval_sec` 는 옮기지 않는다. 워크스페이스 파일이 환경변수보다 먼저라서,
  새 워크스페이스가 이 값을 적고 시작하면 `MASC_IMESSAGE_POLL_INTERVAL_SEC` 가 듣지 않는다.
  그래서 이 칸은 바꿔 써도 「이 워크스페이스가 더한 값」에 들어가고 사이드바 숫자에 세이지 않는다.
  층 2 의 숫자가 이 칸을 세야 하므로 층 1b 는 층 2 보다 먼저 들어간다.
  값 상태가 칸의 `default_value` 와 따로 비교하면 기본값이 두 곳이 되므로 그렇게 하지 않는다.
- 비어 있는 것이 따로 뜻이 있는 키는 기본값이 없다. 쓰면 `Written_unshipped` 가 맞다.
  `(none)` 레지스트리 키, failsafe 로 도는 `turn.*_timeout_sec`, HOME 에서 길을 찾는 `imessage.*_path` 가 그렇다.

### 3.2 설정 셸 (대시보드, 층 2)

- 화면과 묶음은 `settings-catalog.ts` 의 표 하나가 정한다. 묶음은 runtime.toml 표 이름과, 표보다 먼저 오는 키 이름을 적는다.
  서버의 7개 분류로 화면을 나누지 않는 까닭은 크기다. 2026-12-24 에 모델을 뺀 칸은 224개인데 샌드박스 분류 하나에 76개가 몰려, 분류 이름만으로는 찾는 칸이 어디 있는지 알 수 없었다.
- 칸은 제 키를 적은 묶음, 제 표를 적은 묶음, 가장 가까운 윗표를 적은 묶음 차례로 간다(`settings-places.ts`).
  워크스페이스가 이름 붙인 표(`fusion.presets.trio`)는 제 묶음을 갖는다. 어느 묶음도 적지 않은 표는 서버 분류에 맞는 화면 맨 아래에 서버가 준 제목으로 접혀 나온다. 그래서 새 키가 화면에서 사라지지 않는다.
- 메뉴 숫자: 그 화면에서 `value_state = written_unlike_shipped` 이거나 `provenance = env_override` 인 칸의 수. 0 이면 숫자를 그리지 않는다.
  저장하지 않은 변경이 있으면 그 수를 「고침 N」으로 대신 보인다.
- 칸 하나는 한 줄이다. 왼쪽에 이름과 설명, 오른쪽에 입력칸이 있다. 긴 글은 설명 아래에서 줄 전체를 쓴다. 숫자 그림은 그 칸을 고르면 줄 아래에 편다.
- 배지: 바뀐 칸에 「기본값과 다름」. 적용 시점 배지는 다시 시작하지 않아도 되는 칸에만 붙인다(저장하면 바로 적용 / 저장하면 다음 턴부터 적용). 재시작이 필요한 칸이 대부분이라, 그 말은 저장 바가 한 번 한다.
- 키 이름은 「설정 파일의 키 이름 보기」를 누르거나 키로 찾을 때만 보인다. 찾기는 모든 화면의 칸을 화면·묶음 이름과 함께 보여 준다.
- 여기서 못 고치는 칸은 어디서 정하는지 보여 준다. 환경변수로만 받는 칸은 변수 이름을, 묶음 값은 「설정 파일」 링크를 보인다.
- 저장: 고칠 칸이 있는 화면에는 아래 고정 바가 늘 있다. 고치기 전에는 저장한 값이 언제 적용되는지 말하고, 고치면 「저장하지 않은 변경 N개 · 모두 취소 · 바뀌는 것 보기 · 저장」이 된다. 외부 연결처럼 카드마다 저장하는 화면에서는 아래 칸을 고친 뒤에 나온다. 고치는 사이 파일의 값이 바뀌었으면 바가 그 값을 전후로 알린다. 저장은 읽어 둔 파일의 SHA-256 으로 CAS 를 거치고, 서버가 저장하기 전 파일을 남긴다. 저장 결과와 오류도 바 바로 위에 나온다.

### 3.3 프로바이더 · 모델 목록 (서버·대시보드, 층 3)

- 서버: `entity_group` 문자열(`"provider:pid"`)을 닫힌 합 `entity` 로 바꾼다.
  `Provider of id | Model of id | Binding of {provider; model} | Lane of id | Exact_lane of id | Addon_lane of id | Ssh_pool of id | Section of id`.
  제목은 지금처럼 `entity_title` 로 따로 보낸다. 칸의 이름·entity·제목·묶음은 `entity_meta option` 하나로 묶어, 있거나 다 없다.
  JSON 은 `"entity": {"kind": "binding", "provider": …, "model": …}` 꼴이다. GraphQL `entityGroup` 은 쓰는 곳이 없어 지운다.
  TUI 의 `Wire_config.entity_group_of_string`(앞머리 잘라 읽기, `Group_custom` 남은 자리)도 같이 바꾼다. 모르는 `kind` 는 디코드 오류다.
- 서버: runtime 하나가 어느 `[models.X]` 표에서 왔는지 `model_table_id` 로 보낸다. `efforts` 는 `glm-5` 를 `glm-5-low`·`glm-5-high` 로 펼치므로 runtime id 에서 모델을 거꾸로 읽을 수 없다.
- 서버: 바인딩 칸의 entity 도 그 모델이 나온 표를 `model_table` 로 보낸다. `[zai.glm-5-low]` 표는 `glm-5` 줄에 선다. runtime 설정을 못 읽으면 `null` 이고, 그 칸은 제 키 이름의 줄에 선다.
  모델은 펼친 뒤에도 자기 표의 키를 들고 있다. 바인딩이 펼친 id 에 어떻게 닿든(바인딩의 efforts, 모델 세트 항목, 펼친 id 를 적은 항목) 같은 표로 간다.
- 대시보드: 모델 한 줄(프로바이더, 컨텍스트, 능력 칩, 쓰는 곳). 「쓰거나 바꾼 모델 / 전체」로 거른다. 바꾼 모델은 쓰지 않아도 보인다. 줄을 누르면 서랍에서 고치고, 선택 키는 「옵션 추가」로 꺼낸다.
  runtime 문서를 못 읽으면 쓰는 곳을 모르는 것이지 안 쓰는 것이 아니다. 거르개를 숨기고 모든 모델을 이유와 함께 보인다.
  능력 칩은 서버가 준 값으로만 그린다. `imageCapability` 의 키 끝 비교를 지운다.

### 3.4 단위와 그림 (서버·대시보드, 층 4)

- 레지스트리 행(`Keeper_runtime_setting_registry.setting`)에 숫자 단위를 필수 인자로 더한다. 행을 만드는 함수가 모두 받으므로 빠진 행은 컴파일되지 않는다.
  단위는 `value_kind` 안에 든다: `Integer of Number_unit.t | Float of Number_unit.t`. `value_kind` 는 이미 필수 인자라 숫자 행 99개가 모두 단위를 적는다.
  `Number_unit` 은 `shared_types` 에 있고 `Config_field_kind` 의 숫자 칸도 같은 타입을 쓴다. 스키마 행이 없는 키의 숫자만 `None` 이다.
  초는 둘로 나눈다. `Seconds` 는 한 번 기다리거나 버티는 시간(시간 제한, 수명), `Seconds_between` 은 되풀이되는 일 사이 간격이다. 눈금 그림은 `Seconds_between` 에만 붙는다.
  REST 는 `"unit": "seconds_between"`, GraphQL 은 `numberUnit: ConfigNumberUnit` 이다.
- 대시보드는 단위로 그림을 고른다. 초 단위 간격은 「1시간 동안 깨어나는 때」 눈금, 바이트는 MiB·GiB, 범위가 있는 숫자는 기본값 표시가 있는 슬라이더다.

### 3.5 참고한 제품

| 제품 | 가져온 것 | 가져오지 않은 것 |
|---|---|---|
| VS Code 설정 | 바뀐 설정 걸러 보기(`@modified`), 칸 왼쪽의 바뀜 표시 | 「자주 쓰는 설정」 목록. 사람이 고르는 목록이라 실측과 어긋난다 |
| macOS 시스템 설정 | 분류 하나에 한 화면, 켜고 끄는 칸은 스위치 | 숨은 고급 설정을 따로 두는 방식. 여기서는 드물게 바꾸는 묶음도 제 주제의 화면에 접혀 있다 |
| GitHub·Vercel 설정 | 저장하지 않은 변경이 있으면 아래 고정 바 | 칸마다 즉시 저장. 여러 값을 같이 바꿀 때 서버를 한 번만 다시 시작하게 모은다 |
| Firefox `about:config` | 모든 키를 한 표로 보는 길 | 첫 화면으로 쓰기 |

### 3.6 하지 않는 것

- lane 후보 순서·분배·출력 한도 편집. [exact-lane-walks-one-slot-list](RFC-exact-lane-walks-one-slot-list.md) 와 lane 그림 편집기 작업(task-5369)이 맡는다. 설정 요약은 읽기만 하고 그 편집기로 보낸다.
- 칸 사용 횟수 측정. 패치 audit 이 바뀐 키를 남기지 않지만(`op_count` 만), 그것을 고치는 일은 기능과 붙지 않는 측정이라 하지 않는다.
- 옛 JSON 모양 호환. `entity_group` 은 층 3 에서 hard cut 한다.

## 4. 층

| 층 | 내용 | 확인 |
|---|---|---|
| 0 | 이 RFC | 문서 |
| 1 | §3.1 `value_state` (REST, GraphQL, `schema.graphql`) | `test_server_config_roundtrip` 에 값 상태 다섯 경우, `test_graphql_api` SDL 일치 |
| 1b | §3.1 한계: 코드에만 있는 커넥터 기본값 6개를 `config/runtime.toml` 로 옮기고, 읽는 곳이 그 파일을 읽음 | 커넥터 설정 시험, `test_server_config_roundtrip` 에 `slack.enabled = false` 가 `written_unlike_shipped` |
| 2 | §3.2 설정 셸 | dashboard 검사, vitest, 대시보드 화면 실측 |
| 3 | §3.3 `entity` 닫힌 합과 모델 목록 | TUI 왕복 시험, dashboard 검사, 화면 실측 |
| 4 | §3.4 단위와 그림 | 레지스트리 컴파일, dashboard 검사, 화면 실측 |
