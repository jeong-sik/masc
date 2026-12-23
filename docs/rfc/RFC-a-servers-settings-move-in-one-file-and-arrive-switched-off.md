---
rfc: "a-servers-settings-move-in-one-file-and-arrive-switched-off"
title: "서버 설정은 골라서 파일 하나로 옮기고, 꺼진 채로 도착한다"
status: Draft
created: 2026-12-23
updated: 2026-12-23
author: vincent + claude
related: ["models-are-accounts-and-orders", "a-secret-goes-only-where-its-reader-is", "keeper-group-is-a-config-file-that-names-its-goals"]
---

# 서버 설정은 골라서 파일 하나로 옮기고, 꺼진 채로 도착한다

## 0. 요약

- 운영자가 옮길 항목을 체크하고 파일 하나로 내보낸다. 다른 서버에서 그 파일을 올리면 무엇이 바뀌는지 먼저 보여 주고, 고른 것만 저장한다.
- 가져온 것은 꺼진 채로 도착한다. 옛 서버가 아직 돌고 있을 때 두 서버가 같은 일을 하지 않게 하려는 것이다.
- 비밀값은 설정 파일에 넣지 않는다. 어떤 이름이 필요한지만 적는다. 값은 원할 때만 암호를 건 두 번째 파일로 옮긴다.
- 켜진 Keeper 가 있어야 뜻이 있는 것(구독, 채널 연결, 예약)은 Keeper 를 켠 뒤 같은 파일을 한 번 더 올려 넣는다.
- 새 상태 저장소는 만들지 않는다. 저장은 지금 화면이 저장할 때 부르는 함수가 그대로 한다.

근거 기준은 main `7b60cd599a1` 이다. 운영 수치는 2026-12-23 에 `<base>/.masc` 의 이름과 개수만 셌다. 값은 읽지 않았다. 독립 리뷰 한 번(P0 1, P1 8, P2 7)을 거쳐 2절부터 고쳤다.

## 1. 문제

### 1.1 지금 내보낸 파일은 가져올 수 없다

`GET /api/v1/world/configuration/export` 는 `runtime.toml`, 프롬프트 override, Keeper 선언만 담는다(`world_configuration_bundle.mli`). 가져오는 경로는 없다.

Keeper 선언은 그룹 파일이 있어야 저장된다. `commit_declaration` 은 없는 그룹을 가리키는 선언을 `Group_refused` 로 거절한다. 운영 설치에서는 선언 59개 중 54개가 그룹을 가리킨다. 그런데 내보낸 파일에는 그룹이 없다.

### 1.2 그대로 복사하면 두 서버가 같은 일을 한다

설정 폴더를 통째로 복사하면 새 서버가 뜨자마자 다음 일이 생긴다.

| 설정 | 켜지는 조건 | 운영 설치 |
|---|---|---|
| Lane Add-on 선언 | `enabled` 가 없거나 `true` | 16개 모두 |
| 패치 | `enabled` 가 없거나 `true` | 16개 중 15개 |
| Keeper | 등록돼 있고 `activation_mode` 가 `manual` 이 아님 | `on_demand` 43, `autonomous` 13 |
| 예약 | 시각이 되면. 이미 지났으면 바로 | 대기 79개 |
| 저장소 | `auto_sync = true` | 129개 중 2개 |

같은 봇에 두 서버가 붙고, 같은 예약이 두 번 돌고, 같은 곳에 두 번 게시한다.

### 1.3 이 장비에서만 맞는 값이 섞여 있다

`runtime.toml` 의 `[transport]` 에는 바인드 주소, 포트, 인증서 경로, 공개 주소(`http_base_url`)가 있다. 다른 서버의 값으로 덮으면 로그인 주소와 초대 링크가 옛 서버를 가리킨다.

## 2. 항목

항목은 닫힌 타입 `Settings_item.t` 하나로 적는다. 항목마다 읽는 곳, 저장하는 길, 기본 체크가 정해져 있다. 새 항목을 더하면 컴파일러가 빠진 자리를 잡는다. 표의 순서가 저장 순서다. 가리켜지는 쪽이 먼저다.

| 항목 | 읽는 곳 | 저장하는 길 | 기본 |
|---|---|---|---|
| `Identity_overrides` | `config/identity-overrides/*.toml` | 새로 만든다 | 켬 |
| `Groups` | `config/groups/*.toml` | GraphQL 그룹 저장이 하는 검사와 잠금 | 켬 |
| `Runtime` | `config/runtime.toml` | 원문 저장 화면과 같은 두 검사(§4.3) | 켬 |
| `Prompt_overrides` | `prompt_overrides.json` | `Prompt_registry.set_override_persisted` | 켬 |
| `Skills` | `skills/<id>/` 의 모든 파일 | `Builtin_skill_package.publish_operators`. 폴더째 바꾸고, 있던 폴더는 백업 자리로 옮긴다 | 켬 |
| `Keepers` | `config/keepers/<name>.toml` | `commit_declaration` | 켬 |
| `Patches` | `config/patches/*.toml` | `Patchbay_patch_store.save` | 켬 |
| `Lane_addons` | `config/lane-addons/*.toml` | `Lane_addon_runtime.save_declaration` | 켬 |
| `Candle_policy` | `config/candle.toml` | 새로 만든다 | 켬 |
| `Live_parameters` | `runtime_params.json` | `Runtime_params.set_by_key` | 켬 |
| `Repositories` | `config/repositories.toml` | `Repo_store` | 켬 |
| `Presets` | `presets/<name>/` | `Prompt_preset.create`, 있으면 `save` | 끔 |
| `Approval_modes` | `gate/mode.json`, `external-mode.json`, `tool-approval-modes.json` | `Keeper_gate_mode`, `Keeper_tool_approval_mode` | 끔 |
| `Lane_subscriptions` | `config/lane-subscriptions.toml` | `Lane_addon_subscription` | 끔, 두 번째 |
| `Channel_bindings` | `connectors/<c>/bindings.json` | `Channel_gate_binding_store` | 끔, 두 번째 |
| `Schedules` | `schedules.json` 의 `Scheduled` 줄 | `Schedule_store` | 끔, 두 번째 |

- 승인 모드는 기본으로 끈다. 옛 서버에서 느슨하게 둔 승인이 새 서버에서 모르는 사이에 열리면 안 된다.
- 저장소의 `local_path` 가 `<base>` 아래면 `<base>` 부터의 상대 경로로 적는다. `Repo_store.local_path` 가 원래 그렇게 읽으므로 뜻은 같고, `<base>` 가 다른 서버에서도 맞는다. 운영 설치에서 129개 중 127개가 절대 경로이고, 127개 모두 `<base>` 아래다.
- 「두 번째」는 §5.2 의 두 번째 올리기에서 들어가는 항목이다.
- 서버가 스스로 까는 Skill 이 고친 데 없이 그대로면 담지 않는다. 받는 서버에도 이미 있다.

옮기지 않는 것과 이유는 화면에 그대로 보인다.

- 이 서버의 것: `connection.toml`(포트), TLS, 로그인과 권한 기록, 이미지 빌드 기록, 늘 허용한 승인(`gate/always-allowed.json`), 운영자의 장소(`operator/places.toml`), 검사 도구 묶음(`check-harnesses/`)
- 프로그램이 스스로 까는 것: `prompts/`, `tools/`, `mcp/`, `identity/`, `identity-client-setup/`, `themes/` 와 새 설정 폴더에 처음 까는 파일
- 주인만 읽는 것: §7
- 기록: Memory, 대화, Task, Goal, Board, Candle 원장. 설정이 아니다.

설정 폴더에 위 어디에도 속하지 않는 파일이 있으면, 내보내기 결과에 「모르는 파일」로 이름을 적는다. 조용히 빠뜨리지 않는다.

## 3. 파일

JSON 하나다. `schema_version` 은 2 다. 버전 1 을 읽는 코드는 두지 않는다. 지금 버전 1 을 받는 곳이 없다.

```
{ "schema_version": 2,
  "origin": { "masc_version", "base_path", "config_root" },
  "items": [ { "item": "groups", "documents": [ { "name", "content", "sha256" } ] }, ... ],
  "left_out": [ { "path", "reason" } ] }
```

- 파일을 옮기는 항목은 원래 바이트를 지킨다. 빈 목록, `false`, 빠진 칸을 서로 바꾸지 않는다.
- Skill 과 프리셋은 파일마다 문서 하나로 담고, 미리 보기와 적용은 폴더 하나를 한 줄로 본다. 반만 옮긴 폴더는 쓸 수 없기 때문이다.
- 한 파일에 여러 줄이 든 저장소는 줄 하나가 문서 하나다. 프롬프트 override, 실시간 파라미터, 저장소 목록, 승인 모드, 구독, 채널 연결, 예약이 그렇다. 그래야 줄마다 견주고 고를 수 있다. 여기에만 뜻이 있는 칸(저장소의 `status`, `created_at`, `updated_at`)은 담지 않는다.
- 못 읽거나 해석이 안 되는 문서가 있으면 내보내기 전체가 실패한다. 줄어든 파일을 완전한 것처럼 주지 않는다.
- 문서는 UTF-8 글이어야 한다. 그림 같은 파일이 든 Skill 이 있으면 그 이름을 대고 실패한다. 실행 권한이 있는 Skill 파일도 같다. JSON 에는 권한을 적을 자리가 없고, 권한이 빠진 스크립트는 새 서버에서 이유 없이 실패한다. 운영 설치의 Skill 파일 25개는 모두 글이고 실행 권한이 없다.
- `origin` 은 출처 표시다. 가져올 자리를 정하는 데 쓰지 않는다.

파일에는 비밀값이 들어갈 수 있다. `runtime.toml` 의 `inline` 자격 증명과 `[providers.<id>.headers]`, 저장소 `url` 안의 계정은 자리를 알므로, 내려받기 전에 그 이름을 보인다. 프롬프트, Skill, 지시문에 사람이 적은 글은 masc 가 알아볼 수 없다. 화면은 이 파일을 비밀 문서로 다루라고 적는다. 본문은 로그와 감사 기록에 남기지 않는다.

## 4. 가져오기

### 4.1 미리 보기

`preview` 는 파일과 받는 서버의 지금 설정을 받아 계획을 돌려준다. 아무것도 쓰지 않고, 계획을 저장하지도 않는다. 문서마다 답은 넷 중 하나다.

- `Add`: 여기에 없다.
- `Same`: 쓸 내용이 지금 내용과 같다. 저장하지 않는다.
- `Change { diff }`: 여기 것과 다르다.
- `Refused { reason }`: 받을 수 없다. 저장하는 길이 하는 검사를 먼저 돌려 본 결과다. 이유에는 오류의 종류와 문장만 담는다. 저장 모듈의 오류에 딸린 문서 본문은 뺀다.

견주는 쪽은 파일의 본문이 아니라 여기에 실제로 쓸 본문이다. 저장할 때 다시 그려지는 문서(그룹, 패치, 저장소)는 그려진 모양끼리 견준다. 그래서 주석만 다른 것은 `Same` 이다.

계획에는 목록 둘이 더 붙는다.

- **바꿔서 쓰는 것**: 끈 스위치, 뺀 Goal 연결, 남긴 `runtime.toml` 표, 이 서버의 것으로 바꾼 키 파일 경로. 문서마다 적는다.
- **살펴볼 것**: 문서를 읽어 알 수 있는 것만 적는다.
  - 승인을 넓히는 것: Keeper 의 `always_allow = true`, `[keeper_readers] operator_keepers = "everyone"`
  - 승인 규칙(`[[outside_text]]`)이 든 패치. 꺼져 있는 동안 규칙이 없으므로, 그 Keeper 보다 먼저 켜야 한다.
  - 이미 등록된 Keeper 의 선언이 바뀌는 것
  - 여기서 아직 쓸 수 없는 계정과 그 이유: 키 파일이 없다, 환경 변수가 없다, 로그인 폴더가 없다

Add-on 선언은 패키지가 여기 깔려 있어야 저장된다. 없으면 `Refused(패키지가 없다)` 다. 패키지를 깐 뒤 다시 올린다.

### 4.2 적용

`apply` 는 같은 파일, 고른 문서, 미리 보기에서 본 문서별 `seen` 을 받는다. `seen` 은 그때 여기 있던 본문의 SHA-256 이거나 「없음」이다. 서버는 문서를 쓰기 직전에 다시 읽어 `seen` 과 견주고, 다르면 그 문서만 `Conflict` 로 끝낸다.

- 견주는 것은 그 문서 하나다. Keeper 의 저장 함수는 `runtime.toml` 전체 revision 도 같이 견주는데, 같은 적용에서 앞서 `runtime.toml` 을 썼으면 반드시 어긋난다. 그래서 그 부분은 미리 보기의 값이 아니라 쓰기 직전에 읽은 값을 준다.
- 저장하는 길에 잠금과 revision 검사가 있으면 그것을 쓴다. 그룹은 그룹 잠금 안에서 읽고 견주고 쓴다.
- revision 검사가 없는 저장소(프롬프트 override, 실시간 파라미터, 저장소 목록, 프리셋, 승인 모드, 구독, 채널 연결)에는 「판정할 때 본 값이 그대로일 때만 쓴다」는 저장을 둔다. 화면의 저장이 쓰는 잠금 안에서 견주고, 다르면 쓰지 않고 `Conflict` 다. 한 항목의 문서는 함께 판정하고 차례로 쓰므로, 이 검사가 없으면 앞 문서를 쓰는 동안 고친 뒤 문서를 덮는다. 구독은 읽은 뒤 저장하기 전에 파일이 바뀌면 `Refused` 로 답한다. 이때도 쓰지 않는다.
- 서비스 연결 정의와 Candle 정책은 이 기능만 쓰는 파일이다. 적용끼리 겹치지 않게 잠그고, 쓰기 직전에 파일을 다시 읽어 견준다. 그 순간에 사람이 편집기로 저장한 것은 막지 못한다.

결과는 문서마다 `Written`, `Unchanged`, `Refused`, `Conflict`, `Unconfirmed` 중 하나다. `Runtime_params` 처럼 디스크에 못 써도 성공이라고 답하는 저장은 쓴 뒤 파일을 다시 읽어, 다르면 `Unconfirmed` 로 적는다. 화면은 `Add` 를 체크해 두고 `Change` 는 비워 둔다. 여기 것을 덮는 일은 차이를 본 사람이 고른다.

전체를 하나로 되돌리지는 않는다. 저장 모듈이 여럿이고 잠금도 따로라서, 되돌린다고 말하면 거짓이 된다. 같은 파일을 다시 올리면 이미 들어간 것은 `Same` 이 되므로 남은 것만 이어서 하면 된다.

### 4.3 `runtime.toml`

원문 저장 화면이 하는 두 검사를 같은 순서로 한다. `Keeper_runtime_config.validate_source_text` 다음에 `Runtime.save_config_text_if_current` 다. 뒤의 것만 부르면, 저장은 되는데 다음 재시작에서 서버가 뜨지 않는 파일이 들어갈 수 있다. 앞의 검사는 미리 보기가 한다. 적용은 쓰기 직전에 그 미리 보기를 다시 돌린다. 저장한 뒤에는 원문 저장 화면처럼 Skill 목록을 새 파일에 맞춘다.

통째로 바꾸되 다음 표는 받는 서버의 것을 남긴다. 목록은 코드 한 곳에 적는다.

- 주소와 인증서: `[transport]`
- 보고하는 곳: `[graphql_hive]`, `[otel]`
- 커넥터: `[discord]`, `[slack]`, `[telegram]`, `[imessage]`
- 이 장비의 도구: `[one_password]`

남긴 표는 들어온 파일에서 그 표가 있던 자리에 넣고, 들어온 파일에 없던 표는 끝에 붙인다. 모두 끝에 붙이면 똑같은 파일도 「바뀜」으로 나오고, 차이에 파일 전체가 보인다.

키 파일의 경로는 옛 서버 디스크의 자리라서 그대로 쓰지 않는다. 그 계정이 여기서 이미 쓰던 키 파일이 있으면 그것을, 없으면 비밀값 파일로 들어온 키의 자리를 적는다. 받는 서버에만 있던 배정이나 계정이 사라지는 것은 차이에 지운 줄로 보인다. 칸별로 합치는 기능은 만들지 않는다.

받는 서버가 못 읽는 형식이면 거절한다. `models-are-accounts-and-orders` 가 이 파일의 모양을 바꾸는 중이라, 그 앞뒤 버전끼리는 옮길 수 없다. 변환기는 만들지 않는다. 두 서버를 같은 버전으로 맞춘 뒤 옮긴다.

### 4.4 그룹의 Goal

그룹 저장은 이 서버에 없는 Goal 을 거절한다. Goal 은 옮기지 않으므로, 받는 서버에 없는 Goal 연결은 빼고 쓴다. 뺀 id 는 「바꿔서 쓰는 것」에 적는다. 운영 설치에서는 그룹 21개 중 2개가 해당한다.

## 5. 꺼진 채로 도착한다

### 5.1 스위치가 있는 것

규칙은 하나다. **여기에 없던 문서는 꺼서 쓰고, 있던 문서는 여기의 스위치를 남긴다.**

| 문서 | 스위치 | 새로 쓸 때 |
|---|---|---|
| 패치, Add-on 선언 | `enabled` | `false`. 칸이 없으면 켜짐이라서 칸을 넣는다 |
| 저장소 | `auto_sync` | `false`. `status` 와 `updated_at` 은 옮기지 않는다 |
| 등록 안 된 이름의 Keeper | 등록 | 등록하지 않는다. 선언은 그대로 둔다 |
| 이미 등록된 이름의 Keeper | `activation_mode` | `manual` |

Candle 정책은 파일이 곧 스위치다. `candle.toml` 이 없던 서버에 쓰면 바로 켜지고, 재시작 없이 평가와 지급을 시작한다. 그래서 미리 보기가 「저장하면 바로 켜집니다」라고 적고, 화면은 그 줄을 체크하지 않은 채로 둔다.

승인 모드도 스위치가 없다. 작업 공간과 바깥 서비스의 모드는 여기에 늘 값이 있으므로 `Change` 로 보인다. Keeper 의 모드는 줄이 없으면 `auto` 와 견주고, 여기서 켠 적이 있는 Keeper 의 것만 받는다. 셋 다 저장하면 바로 듣는다.

등록 안 된 Keeper 는 서버가 켜지 않고, 재시작해도 켜지지 않는다(`Keeper_runtime.autoboot_exclusion_reason`, `Server_accounts.validate_keepers_for_boot`). 운영자가 「켜기」를 누르면 지금의 `up` 이 등록하고 켠다.

마지막 줄은 이 서버에서 한 번 등록했다가 지운 이름 때문에 있다. 등록에는 끝내는 기록이 없어서, 그 이름의 선언이 다시 생기면 다음 재시작에 켜진다.

자동 등록은 새 작업 공간의 첫 부팅에서 한 번, 서버가 요청을 받기 전에 끝난다(`Server_runtime_bootstrap.judge`). 그래서 가져오기는 돌고 있는 서버에서만 한다. 서버가 꺼진 새 작업 공간에 파일을 손으로 넣으면 첫 부팅이 전부 등록하고 켠다.

### 5.2 스위치가 없는 것

구독, 채널 연결, 예약에는 끔이 없다. 새 상태를 만들지 않고, 가리키는 Keeper 가 여기 등록돼 있을 때만 받는다. 아니면 `Refused(Keeper 를 먼저 켜세요)` 다. 운영자는 Keeper 를 켠 뒤 같은 파일을 한 번 더 올린다.

- 구독은 줄을 더하기만 한다. 지금 저장 함수는 파일을 통째로 바꾸므로, 여기에만 있는 줄을 같이 넘겨 지워지지 않게 한다.
- Lane Add-on 을 부르는 예약은 그 Add-on 이 여기서 켜져 있을 때만 받는다.
- 예약은 이미 있는 id 를 건드리지 않는다. 같은 예약이면 `Same`, 다른 예약이면 `Refused` 다. 여기서 취소했거나 끝난 예약도 기록이 남아 있으므로 `Refused` 다. 시각이 지난 일회성 예약은 받지 않는다. 되풀이 예약은 다음 시각을 지금부터 다시 셈한다. 그러지 않으면 저장하자마자 한 번 돈다.

## 6. 비밀값

값은 운영자가 따로 켰을 때만 두 번째 파일로 나간다. 설정 파일을 읽는 쪽은 문서가 부르는 이름으로 무엇이 필요한지 안다.

- 담는 것: Keeper 비밀값 저장소의 env 와 파일, 1Password 참조(`refs.toml`), provider 의 `file` 자격 증명, 커넥터 토큰. 담지 않는 것: 로그인(Claude, Codex, GitHub), 환경 변수로 준 값, Hive 토큰(`install-secrets/`), 권한 기록, TLS 개인 키, 서버가 스스로 만드는 키, 사람 소유 Keeper 의 값.
- 암호: 운영자가 정한 암호에서 scrypt(RFC 7914)로 열쇠를 만들고 ChaCha20-Poly1305 로 묶는다. `kdf` 와 `mirage-crypto` 를 쓴다. 둘 다 이미 잠금 파일에 있다. 직접 만들지 않는다.
- scrypt 의 비용은 `N=2^17, r=8, p=1` 이다(OWASP Password Storage Cheat Sheet 의 첫 설정). 파일에 적지 않고 버전에 묶는다. 파일이 비용을 정하면 메모리를 얼마든지 쓰게 할 수 있다. MacBook M3 Max 에서 한 번에 5.9초 걸렸다. 암호는 12바이트보다 짧으면 받지 않는다.
- 묶인 안에는 이름도 들어 있다. 암호 없이는 무엇이 들었는지도 보이지 않는다.
- 암호와 값은 로그, 감사 기록, 모델 응답에 남기지 않는다. 암호가 틀리면 아무것도 쓰지 않는다.
- 덮어쓰지 않는다. 여기에 다른 값이 있으면 `Refused` 이고 여기 값이 남는다. 덮어쓴 비밀값은 되돌릴 수 없다. 저장소가 이름을 다듬어 다른 이름으로 두게 될 값과, 대소문자만 다른 이름이 이미 있는 값도 `Refused` 다.
- Keeper 의 env, 파일, 참조는 빈 이름에만 쓴다. 판정한 뒤에 다른 저장이 먼저 들어오면 그 값이 남고 `Refused` 다.
- 1Password 참조는 서버가 시작할 때 읽는다. 저장한 뒤 다시 시작할 때까지 그 범위의 Keeper 명령이 막힌다. 그래서 미리 체크하지 않고 줄에 그 말을 적는다. 받는 서버에 `[one_password]` 설정이 없으면 다시 시작해도 읽을 수 없으므로 `Refused` 다.
- provider 의 키는 이 서버의 자격 증명 폴더에, 작업 공간과 provider 로 정한 이름으로 둔다. 올린 파일이 적은 경로에는 쓰지 않는다. 그 경로를 따르면 파일 하나로 서버의 아무 곳에나 쓸 수 있다.
- 순서는 이렇다. 비밀값(Keeper 값, 키 파일) → 설정 → Keeper 시작 → 설정 한 번 더(구독, 연결, 예약) → 옛 서버의 커넥터를 끄고 비밀값 한 번 더(토큰).
- 커넥터 토큰은 끔이 없다. Discord 는 켜짐 표시와 토큰만 있으면 붙고, Slack 앱은 선언만 있는 Keeper 에도 붙는다. 그래서 커넥터 토큰은 값과 따로 체크하고, 화면은 「옛 서버의 커넥터를 끈 뒤」라고 적는다. 토큰을 쓰기만 하고 커넥터에는 알리지 않는다. 다음에 서버를 시작할 때 붙는다.

OAuth refresh token 은 쓸 때마다 새것으로 바뀌는 서비스가 있다. 두 서버가 같은 token 을 쓰면 한쪽 로그인이 풀린다. 그래서 화면은 「옛 서버를 끄는 이전일 때만」이라고 적고, 복제가 목적이면 새로 로그인하라고 안내한다.

## 7. 권한과 주인

일곱 경로 모두 `CanAdmin` 토큰이 필요하고 응답은 `no-store` 다. 미리 보기가 `runtime.toml` 의 차이를 보이지만, 같은 권한이 이미 원문을 읽는다(`GET /api/v1/runtime/config/raw`).

- `GET /api/v1/settings/transfer/items`: 항목마다 개수나 읽지 못한 이유, 기본 체크, 몇 번째 올리기인지
- `POST /api/v1/settings/transfer/export`: `{ items }`
- `POST /api/v1/settings/transfer/preview`: `{ bundle }`
- `POST /api/v1/settings/transfer/apply`: `{ bundle, selected: [{ item, name, seen }] }`
- `POST /api/v1/settings/transfer/secrets/export`: `{ groups, passphrase }`
- `POST /api/v1/settings/transfer/secrets/preview`: `{ file, passphrase }`
- `POST /api/v1/settings/transfer/secrets/apply`: `{ file, passphrase, selected: [name] }`

사람의 것은 이름만 적고 내용은 담지 않는다. 파일은 파일 이름을 적는다. 줄은 id 에 그 사람이 쓴 말이 들어갈 수 있어 항목 이름만 적는다.

- Keeper 는 `Keeper_access.operator_edits_definition` 이 거절하거나 선언이 `Person_keeper_declaration.written_for_a_person` 이면 사람의 것이다. 앞의 것만 물으면, 기록에서 이름이 사라진 사람의 Keeper 가 운영자 것으로 나간다.
- 프리셋은 Keeper 의 지시문을 통째로 담는다. 예전에 저장한 프리셋에는 사람의 Keeper 것이 남아 있을 수 있다. 저장·복원과 같은 기준으로 묻고, 운영자 것이 아닌 지시문이 하나라도 있으면 폴더 전체를 빼고 이름만 적는다. 그 파일 하나만 빼면 프리셋이 읽히지 않는다. 받는 서버의 같은 이름 프리셋에 사람의 Keeper 지시문이 있으면 `Refused` 다.
- 주인이 있는 패치는 내보내지 않는다. 주인이 파일 안에 적혀 있어 서버가 읽어 보고 뺀다. 받는 서버의 같은 id 가 누군가의 패치면 `Refused` 다. 가져오는 Admin 자신의 것이어도 덮지 않는다.
- 예약, 구독, 채널 연결, 승인 모드는 가리키는 Keeper 가 사람의 것이면 담지 않는다. 권한 기록에 없는 이름의 줄은 담고, 받는 서버가 켠 적 없는 Keeper 의 줄을 거절한다.
- `apply` 는 쓰기 직전에 다시 묻는다. `commit_declaration` 에는 주인 검사가 없다.

`GET /api/v1/world/configuration/export` 와 대시보드의 「Export World Config」는 이것으로 바뀌고 지워진다.

## 8. 하지 않는 것

- 기록까지 옮기는 서버 전체 백업. 그때는 서버를 끄고 `<base>` 를 통째로 복사한다.
- 두 서버 설정을 계속 맞추는 동기화.
- `runtime.toml` 칸별 합치기, 버전이 다른 형식의 변환.
- 받는 서버에만 있는 문서를 지우는 일. 가져오기는 더하고 바꾸기만 한다.
- `World_pack`(`/api/v2/world-pack/*`)을 넓히는 일. 그쪽 가져오기는 무결성만 보고 아무것도 쓰지 않는다. 지울지는 따로 정한다.

## 9. 단계

1. 이 RFC
2. 항목 타입, 버전 2 파일, 고르는 내보내기, 대시보드 체크 화면
3. 미리 보기와 계획 화면
4. 적용 1: identity override, 그룹, `runtime.toml`, 프롬프트, Keeper, 패치, Candle 정책, 실시간 파라미터
5. 적용 2: Skill, Add-on 선언, 저장소 목록, 프리셋, 승인 모드
6. 적용 3: 구독, 채널 연결, 예약
7. 비밀값 파일

2~4 가 들어가면 새 서버에 팀을 세울 수 있다.

## 10. 확인

- A 와 B 가 서로 다른 `<base>` 인 빈 서버 둘을 띄운다. A 를 채워 내보내고 B 에서 기본 체크대로 적용한다. 고른 문서가 「바꿔서 쓰는 것」에 적힌 곳만 다른지 본다.
- `runtime.toml` 과 Keeper 를 한 번에 적용해도 Keeper 가 `Conflict` 가 아닌지 본다.
- B 를 재시작해도 서버가 뜨고, Keeper, 패치, Add-on 이 켜지지 않는지 본다. B 에서 등록했다가 지운 이름도 넣어 본다.
- 미리 보기와 적용 사이에 B 의 그룹 하나를 바꾸면 그 그룹만 `Conflict` 인지 본다.
- 그룹을 빼고 Keeper 만 고르면 `Refused` 와 그룹 이름이 보이는지 본다.
- 같은 파일을 두 번 적용하면 두 번째는 모두 `Same` 인지 본다. 꺼서 쓴 문서도 `Same` 이어야 한다. Keeper 를 켜야 들어가는 줄(§5.2)은 켠 뒤에 넣은 다음 번부터다.
- B 에 자격 증명이 없을 때 `runtime.toml` 저장이 어떻게 되는지 본다. 코드로 확인한 답은 이렇다. 순서나 배정이 부르는 계정의 키 **파일**이 없으면 저장이 통째로 거절되고, 거절 글이 그 계정을 짚는다(`Runtime.validate_account_change`). 키가 환경 변수에 있어야 하는데 없으면 저장은 되고 그 계정만 `KEY_MISSING` 으로 빠진다. 그래서 키 파일을 쓰는 계정이 있으면 비밀값 파일을 먼저 넣는다.
