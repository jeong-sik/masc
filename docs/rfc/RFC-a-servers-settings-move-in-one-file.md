---
rfc: "a-servers-settings-move-in-one-file"
title: "서버 설정은 파일 하나로 옮기고, 있던 그대로 들어간다"
status: Draft
created: 2026-12-23
updated: 2026-12-24
author: vincent + claude
related: ["models-are-accounts-and-orders", "a-secret-goes-only-where-its-reader-is", "keeper-group-is-a-config-file-that-names-its-goals"]
---

# 서버 설정은 파일 하나로 옮기고, 있던 그대로 들어간다

## 0. 요약

- 운영자가 옮길 항목을 체크하고 파일 하나로 내보낸다. 처음에는 모두 체크돼 있다.
- 비밀값도 같은 파일에 들어간다. 운영자가 정한 암호로 묶는다.
- 다른 서버에서 그 파일을 열면 무엇이 바뀌는지 보이고, 한 번 누르면 모두 저장된다.
- 문서는 파일에 적힌 그대로 들어간다. 켜져 있던 것은 켜진 채로 들어간다. 다른 장비에서 맞을 수 없는 값만 바꾼다(§4.3~4.5).
- 새 상태 저장소는 만들지 않는다. 저장은 지금 화면이 저장할 때 부르는 함수가 그대로 한다.

근거 기준은 main `19ce47b4339` 이다. 운영 수치는 2026-12-23 에 `<base>/.masc` 의 이름과 개수만 셌다. 값은 읽지 않았다.

## 1. 문제

### 1.1 지금 내보낸 파일은 가져올 수 없다

`GET /api/v1/world/configuration/export` 는 `runtime.toml`, 프롬프트 override, Keeper 선언만 담는다(`world_configuration_bundle.mli`). 가져오는 경로는 없다.

Keeper 선언은 그룹 파일이 있어야 저장된다. `commit_declaration` 은 없는 그룹을 가리키는 선언을 `Group_refused` 로 거절한다. 운영 설치에서는 선언 59개 중 54개가 그룹을 가리킨다. 그런데 내보낸 파일에는 그룹이 없다.

### 1.2 이 장비에서만 맞는 값이 섞여 있다

`runtime.toml` 의 `[transport]` 에는 바인드 주소, 포트, 인증서 경로, 공개 주소(`http_base_url`)가 있다. 다른 서버의 값으로 덮으면 로그인 주소와 초대 링크가 옛 서버를 가리킨다.

## 2. 항목

항목은 닫힌 타입 `Settings_item.t` 하나로 적는다. 항목마다 읽는 곳과 저장하는 길이 정해져 있다. 새 항목을 더하면 컴파일러가 빠진 자리를 잡는다. 표의 순서가 저장 순서다. 가리켜지는 쪽이 먼저다.

| 항목 | 읽는 곳 | 저장하는 길 |
|---|---|---|
| `Identity_overrides` | `config/identity-overrides/*.toml` | 새로 만든다 |
| `Groups` | `config/groups/*.toml` | GraphQL 그룹 저장이 하는 검사와 잠금 |
| `Runtime` | `config/runtime.toml` | 원문 저장 화면과 같은 두 검사(§4.3) |
| `Prompt_overrides` | `prompt_overrides.json` | `Prompt_registry.set_override_persisted` |
| `Skills` | `skills/<id>/` 의 모든 파일 | `Builtin_skill_package.publish_operators`. 폴더째 바꾸고, 있던 폴더는 백업 자리로 옮긴다 |
| `Keepers` | `config/keepers/<name>.toml` | `commit_declaration` |
| `Patches` | `config/patches/*.toml` | `Patchbay_patch_store.save` |
| `Lane_addons` | `config/lane-addons/*.toml` | `Lane_addon_declaration_files.save_declaration` |
| `Candle_policy` | `config/candle.toml` | 새로 만든다 |
| `Live_parameters` | `runtime_params.json` | `Runtime_params.set_by_key` |
| `Repositories` | `config/repositories.toml` | `Repo_store` |
| `Presets` | `presets/<name>/` | `Prompt_preset.create`, 있으면 `save` |
| `Approval_modes` | `gate/mode.json`, `external-mode.json`, `tool-approval-modes.json` | `Keeper_gate_mode`, `Keeper_tool_approval_mode` |
| `Lane_subscriptions` | `config/lane-subscriptions.toml` | `Lane_addon_subscription` |
| `Channel_bindings` | `connectors/<c>/bindings.json` | `Channel_gate_binding_store` |
| `Schedules` | `schedules.json` 의 `Scheduled` 줄 | `Schedule_store` |

- 저장소의 `local_path` 가 `<base>` 아래면 `<base>` 부터의 상대 경로로 적는다. `Repo_store.local_path` 가 원래 그렇게 읽으므로 뜻은 같고, `<base>` 가 다른 서버에서도 맞는다. 운영 설치에서 129개 중 127개가 절대 경로이고, 127개 모두 `<base>` 아래다.
- 서버가 스스로 까는 Skill 이 고친 데 없이 그대로면 담지 않는다. 받는 서버에도 이미 있다.

옮기지 않는 것은 이렇다. 화면은 한 문장으로 알린다.

- 이 서버의 것: `connection.toml`(포트), TLS, 로그인과 권한 기록, 이미지 빌드 기록, 늘 허용한 승인(`gate/always-allowed.json`), 운영자의 장소(`operator/places.toml`), 검사 도구 묶음(`check-harnesses/`)
- 프로그램이 스스로 까는 것: `prompts/`, `tools/`, `mcp/`, `identity/`, `identity-client-setup/`, `themes/` 와 새 설정 폴더에 처음 까는 파일
- 다시 만드는 것: 샌드박스 이미지, Lane Add-on 패키지
- 주인만 읽는 것: §7
- 기록: Memory, 대화, Task, Goal, Board, Candle 원장. 설정이 아니다.

설정 폴더에 위 어디에도 속하지 않는 파일이 있으면, 내보내기 결과에 「모르는 파일」로 이름을 적는다. 조용히 빠뜨리지 않는다.

## 3. 파일

JSON 하나다. 화면은 서버가 만든 두 부분을 그대로 한 파일에 담는다. 고르지 않은 부분은 넣지 않는다.

```
{ "settings": <설정 묶음>, "secrets": <암호로 묶은 비밀값, §6> }
```

설정 묶음의 모양은 이렇다. `schema_version` 은 2 다.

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

설정 묶음에도 비밀값이 들어갈 수 있다. `runtime.toml` 의 `inline` 자격 증명과 `[providers.<id>.headers]`, 저장소 `url` 안의 계정은 자리를 알므로, 내보낸 뒤에 「암호로 묶이지 않은 비밀값」으로 그 이름을 보인다. 프롬프트, Skill, 지시문에 사람이 적은 글은 masc 가 알아볼 수 없다. 본문은 로그와 감사 기록에 남기지 않는다.

## 4. 가져오기

### 4.1 미리 보기

`preview` 는 파일과 받는 서버의 지금 설정을 받아 계획을 돌려준다. 아무것도 쓰지 않고, 계획을 저장하지도 않는다. 문서마다 답은 넷 중 하나다.

- `Add`: 여기에 없다.
- `Same`: 쓸 내용이 지금 내용과 같다. 저장하지 않는다.
- `Change { diff }`: 여기 것과 다르다.
- `Refused { reason }`: 받을 수 없다. 저장하는 길이 하는 검사를 먼저 돌려 본 결과다. 이유에는 오류의 종류와 문장만 담는다. 저장 모듈의 오류에 딸린 문서 본문은 뺀다.

견주는 쪽은 파일의 본문이 아니라 여기에 실제로 쓸 본문이다. 저장할 때 다시 그려지는 문서(그룹, 패치, 저장소)는 그려진 모양끼리 견준다. 그래서 주석만 다른 것은 `Same` 이다.

계획에는 두 가지가 더 붙는다.

- **바꿔서 쓰는 것**: 뺀 Goal 연결, 남긴 `runtime.toml` 표, 뺀 `runtime.toml` 설정, 이 서버의 것으로 바꾼 키 파일 경로, 다시 셈한 예약 시각.
- **여기서 아직 쓸 수 없는 계정**: 키 파일, 환경 변수, 로그인 폴더 중 없는 것. 저장은 막지 않는다.

문서가 가리키는 것이 여기에 없으면 파일에서 찾는다. Keeper 의 그룹, 그룹의 서비스, 구독·채널 연결·예약·승인 모드의 Keeper 가 그렇다. 파일에 있으면 받는다. 저장 순서에서 가리켜지는 쪽이 먼저 들어가므로 한 번에 모두 들어간다. 둘 다 없으면 `Refused` 다. Keeper 없는 줄을 남겨 두면, 나중에 그 이름으로 Keeper 를 만든 사람이 승인 모드와 채널을 물려받는다.

Add-on 선언은 패키지가 여기 깔려 있어야 저장된다. 없으면 `Refused(패키지가 없다)` 다. 패키지를 깐 뒤 다시 올린다.

### 4.2 적용

`apply` 는 같은 파일, 고른 문서, 미리 보기에서 본 문서별 `seen` 을 받는다. `seen` 은 그때 여기 있던 본문의 SHA-256 이거나 「없음」이다. 서버는 문서를 쓰기 직전에 다시 읽어 `seen` 과 견주고, 다르면 그 문서만 `Conflict` 로 끝낸다.

- 견주는 것은 그 문서 하나다. Keeper 의 저장 함수는 `runtime.toml` 전체 revision 도 같이 견주는데, 같은 적용에서 앞서 `runtime.toml` 을 썼으면 반드시 어긋난다. 그래서 그 부분은 미리 보기의 값이 아니라 쓰기 직전에 읽은 값을 준다.
- 저장하는 길에 잠금과 revision 검사가 있으면 그것을 쓴다. 그룹은 그룹 잠금 안에서 읽고 견주고 쓴다.
- revision 검사가 없는 저장소(프롬프트 override, 실시간 파라미터, 저장소 목록, 프리셋, 승인 모드, 구독, 채널 연결)에는 「판정할 때 본 값이 그대로일 때만 쓴다」는 저장을 둔다. 화면의 저장이 쓰는 잠금 안에서 견주고, 다르면 쓰지 않고 `Conflict` 다. 한 항목의 문서는 함께 판정하고 차례로 쓰므로, 이 검사가 없으면 앞 문서를 쓰는 동안 고친 뒤 문서를 덮는다. 구독은 읽은 뒤 저장하기 전에 파일이 바뀌면 `Refused` 로 답한다. 이때도 쓰지 않는다.
- 서비스 연결 정의와 Candle 정책은 이 기능만 쓰는 파일이다. 적용끼리 겹치지 않게 잠그고, 쓰기 직전에 파일을 다시 읽어 견준다. 그 순간에 사람이 편집기로 저장한 것은 막지 못한다.

결과는 문서마다 `Written`, `Unchanged`, `Refused`, `Conflict`, `Unconfirmed` 중 하나다. `Runtime_params` 처럼 디스크에 못 써도 성공이라고 답하는 저장은 쓴 뒤 파일을 다시 읽어, 다르면 `Unconfirmed` 로 적는다. 화면은 `Add` 와 `Change` 를 모두 체크해 둔다. 덮고 싶지 않은 것은 차이를 보고 뺀다.

전체를 하나로 되돌리지는 않는다. 저장 모듈이 여럿이고 잠금도 따로라서, 되돌린다고 말하면 거짓이 된다. 같은 파일을 다시 올리면 이미 들어간 것은 `Same` 이 되므로 남은 것만 이어서 하면 된다.

### 4.3 `runtime.toml`

원문 저장 화면이 하는 두 검사를 같은 순서로 한다. `Keeper_runtime_config.validate_source_text` 다음에 `Runtime_config_commit.save_config_text_if_current` 다. 뒤의 것만 부르면, 저장은 되는데 다음 재시작에서 서버가 뜨지 않는 파일이 들어갈 수 있다. 앞의 검사는 미리 보기가 한다. 적용은 쓰기 직전에 그 미리 보기를 다시 돌린다. 저장한 뒤에는 원문 저장 화면처럼 Skill 목록을 새 파일에 맞춘다.

통째로 바꾸되 `[transport]` 와 `[one_password]` 는 받는 서버의 것을 남긴다. 앞의 것은 이 서버가 듣는 주소와 인증서이고, 뒤의 것은 이 장비에 있는 `op` 와 토큰 파일의 자리다. 옛 서버의 자리로 바꾸면 여기서 읽히던 참조까지 다음 시작부터 읽지 못한다. 커넥터와 보고하는 곳은 파일의 것이 들어온다.

남긴 표는 들어온 파일에서 그 표가 있던 자리에 넣고, 들어온 파일에 없던 표는 끝에 붙인다. 모두 끝에 붙이면 똑같은 파일도 「바뀜」으로 나오고, 차이에 파일 전체가 보인다.

키 파일의 경로는 옛 서버 디스크의 자리라서 그대로 쓰지 않는다. 그 계정이 여기서 이미 쓰던 키 파일이 있으면 그것을, 없으면 비밀값으로 들어올 키의 자리를 적는다. 키가 아직 없어도 저장한다(`Runtime_config_check.May_follow`). 서버는 저장한 뒤 키 파일이 사라졌을 때처럼 그 계정만 건너뛴다. 설정 화면의 저장은 지금처럼 키가 없는 계정을 거절한다. 받는 서버에만 있던 배정이나 계정이 사라지는 것은 차이에 지운 줄로 보인다. 칸별로 합치는 기능은 만들지 않는다.

받는 서버에 없는 Keeper 설정은 빼고 쓴다. `Keeper_runtime_config` 가 `Unknown_key` 나 `Retired_key` 로 판정한 것이고, 뺀 이름은 「바꿔서 쓰는 것」에 적는다. `Unknown_key` 가 하나라도 남으면 앞의 검사가 파일을 통째로 거절해서, 계정과 모델까지 못 들어온다. 설정은 자주 없어진다. 2026-12-08 부터 12-23 까지 main 에 있던 기본 `runtime.toml` 67개 중 66개가 main `5ecbd17fb38` 빌드에서 이 이유로 거절됐다. 이름이 바뀐 설정도 빠진다. 새 이름으로 옮겨 적지는 않는다. 모델 표는 빼지 않는다. `[models]`나 `[runtime.lanes]` 같은 옛 모델 표가 있으면 미리 보기가 파일을 통째로 거절한다. 그 표를 빼면 쓰던 모델이 없어진다. 설정 위의 주석은 줄 편집기의 규칙대로 남는다. 이 서버에 있는 설정의 값이 틀리면 지금처럼 거절한다.

계정·모델·순서를 받는 서버가 못 읽는 형식이면 거절한다. `models-are-accounts-and-orders` 가 이 파일의 모양을 바꾸는 중이라, 그 앞뒤 버전끼리는 옮길 수 없다. 변환기는 만들지 않는다. 두 서버를 같은 버전으로 맞춘 뒤 옮긴다.

### 4.4 그룹의 Goal

그룹 저장은 이 서버에 없는 Goal 을 거절한다. Goal 은 옮기지 않으므로, 받는 서버에 없는 Goal 연결은 빼고 쓴다. 뺀 id 는 「바꿔서 쓰는 것」에 적는다. 운영 설치에서는 그룹 21개 중 2개가 해당한다.

### 4.5 예약

예약은 이미 있는 id 를 건드리지 않는다. 같은 예약이면 `Same`, 다른 예약이면 `Refused` 다. 여기서 취소했거나 끝난 예약도 기록이 남아 있으므로 `Refused` 다. 시각이 지난 일회성 예약은 받지 않는다. 되풀이 예약은 다음 시각을 지금부터 다시 셈한다. 그러지 않으면 저장하자마자 한 번 돈다.

### 4.6 구독

구독은 줄을 더하기만 한다. 저장 함수는 파일을 통째로 바꾸므로, 여기에만 있는 줄을 같이 넘겨 지워지지 않게 한다. Admin 은 아직 등록되지 않은 이름의 줄도 저장한다.

## 5. 저장하면 도는 것

파일에 켜져 있던 것은 저장하면 바로 돈다.

| 문서 | 언제부터 |
|---|---|
| 패치, Lane Add-on, Candle 정책, 실시간 파라미터, 승인 모드 | 저장한 때 |
| 저장소의 `auto_sync` | 다음 동기화 |
| 예약 | 다음 시각 |
| Keeper | 여기서 켠 적이 없는 이름은 운영자가 켠 때(`Keeper_runtime.autoboot_exclusion_reason`). 켠 적이 있는 이름은 다음 재시작에 파일의 `activation_mode` 대로 |
| 커넥터 토큰, 1Password 참조 | 서버를 다시 켠 때 |

옛 서버를 끄지 않으면 두 서버가 같은 예약과 같은 Add-on 을 함께 돌린다. 같은 커넥터 토큰을 쓰면 둘 다 답한다. 두 서버를 함께 둘 때는 겹치면 안 되는 항목의 체크를 뺀다. 화면은 저장 단추 위에 이 말을 적는다. 다시 견주어도 뺀 체크는 그대로다.

켜기 전인 Keeper 의 구독은 깨우지 않는다. 예약은 시각이 되면 깨우지 못했다는 기록을 남긴다.

## 6. 비밀값

같은 체크 목록에 Keeper 비밀값, API 키, 커넥터 토큰이 있다. 하나라도 체크하면 암호를 묻는다. 암호를 모르면 비밀값 없이 설정만 열 수 있다.

- 담는 것: Keeper 비밀값 저장소의 env 와 파일, 1Password 참조(`refs.toml`), provider 의 `file` 자격 증명, 커넥터 토큰. 담지 않는 것: 로그인(Claude, Codex, GitHub), 환경 변수로 준 값, Hive 토큰(`install-secrets/`), 권한 기록, TLS 개인 키, 서버가 스스로 만드는 키, 사람 소유 Keeper 의 값.
- 암호: 운영자가 정한 암호에서 scrypt(RFC 7914)로 열쇠를 만들고 ChaCha20-Poly1305 로 묶는다. `kdf` 와 `mirage-crypto` 를 쓴다. 둘 다 이미 잠금 파일에 있다. 직접 만들지 않는다.
- scrypt 의 비용은 `N=2^17, r=8, p=1` 이다(OWASP Password Storage Cheat Sheet 의 첫 설정). 파일에 적지 않고 버전에 묶는다. 파일이 비용을 정하면 메모리를 얼마든지 쓰게 할 수 있다. MacBook M3 Max 에서 한 번에 5.9초 걸렸다. 암호는 12바이트보다 짧으면 받지 않는다.
- 묶인 안에는 이름도 들어 있다. 암호 없이는 무엇이 들었는지도 보이지 않는다.
- 암호와 값은 로그, 감사 기록, 모델 응답에 남기지 않는다. 암호가 틀리면 아무것도 쓰지 않는다.
- 덮어쓰지 않는다. 여기에 다른 값이 있으면 `Refused` 이고 여기 값이 남는다. 덮어쓴 비밀값은 되돌릴 수 없다. 저장소가 이름을 다듬어 다른 이름으로 두게 될 값과, 대소문자만 다른 이름이 이미 있는 값도 `Refused` 다.
- Keeper 의 env, 파일, 참조는 빈 이름에만 쓴다. 판정한 뒤에 다른 저장이 먼저 들어오면 그 값이 남고 `Refused` 다.
- 1Password 참조는 서버가 시작할 때 읽는다. 저장한 뒤 다시 시작할 때까지 그 범위의 Keeper 명령이 막힌다. 화면은 그 줄에 그 말을 적는다. 받는 서버에 `[one_password]` 설정이 없으면 다시 시작해도 읽을 수 없으므로 `Refused` 다. 나머지는 그대로 저장한다.
- provider 의 키는 이 서버의 자격 증명 폴더에, 작업 공간과 provider 로 정한 이름으로 둔다. 파일이 적은 경로에는 쓰지 않는다. 그 경로를 따르면 파일 하나로 서버의 아무 곳에나 쓸 수 있다.
- 화면은 비밀값을 먼저, 설정을 나중에 저장한다. 그러면 `runtime.toml` 을 읽을 때 키가 이미 있다. 비밀값의 답을 받지 못하면 설정은 저장하지 않는다.
- 커넥터 토큰은 쓰기만 하고 커넥터에는 알리지 않는다. 다음에 서버를 시작할 때 붙는다. Slack 앱은 Keeper 선언보다 먼저 저장된다.
- OAuth refresh token 은 쓸 때마다 새것으로 바뀌는 서비스가 있다. 두 서버가 같은 token 을 쓰면 한쪽 로그인이 풀린다.

## 7. 권한과 주인

일곱 경로 모두 `CanAdmin` 토큰이 필요하고 응답은 `no-store` 다. 미리 보기가 `runtime.toml` 의 차이를 보이지만, 같은 권한이 이미 원문을 읽는다(`GET /api/v1/runtime/config/raw`).

- `GET /api/v1/settings/transfer/items`: 항목마다 개수나 읽지 못한 이유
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
- 예약, 구독, 채널 연결, 승인 모드는 가리키는 Keeper 가 사람의 것이면 담지 않는다. 권한 기록에 없는 이름의 줄은 담는다.
- `apply` 는 쓰기 직전에 다시 묻는다. `commit_declaration` 에는 주인 검사가 없다.

`GET /api/v1/world/configuration/export` 와 대시보드의 「Export World Config」는 이것으로 바뀌고 지워진다.

## 8. 하지 않는 것

- 기록까지 옮기는 서버 전체 백업. 그때는 서버를 끄고 `<base>` 를 통째로 복사한다.
- 두 서버 설정을 계속 맞추는 동기화.
- `runtime.toml` 칸별 합치기, 버전이 다른 형식의 변환.
- 받는 서버에만 있는 문서를 지우는 일. 가져오기는 더하고 바꾸기만 한다.
- `World_pack`(`/api/v2/world-pack/*`)을 넓히는 일. 그쪽 가져오기는 무결성만 보고 아무것도 쓰지 않는다. 지울지는 따로 정한다.

## 9. 확인

- A 와 B 가 서로 다른 `<base>` 인 서버 둘을 띄운다. A 를 채워 모두 내보내고, 빈 B 에서 한 번에 저장한다. 항목이 모두 들어가는지, 문서가 「바꿔서 쓰는 것」에 적힌 곳만 다른지 본다.
- 켜져 있던 패치, Add-on, `auto_sync` 가 켜진 채로 들어가는지 본다.
- 같은 파일을 두 번 저장하면 두 번째는 모두 `Same` 인지 본다.
- 옛 버전의 `runtime.toml` 을 열면, 없어진 설정의 이름이 보이고 나머지가 저장되는지 본다. 옛 모델 표가 있는 파일은 통째로 거절되고 까닭이 보이는지 본다.
- 비밀값 없이 열어도 `runtime.toml` 이 저장되고, 키가 없는 계정의 이름이 보이는지 본다. 그 뒤에 비밀값을 넣으면 그 이름이 사라지는지 본다.
- 미리 보기와 저장 사이에 B 의 그룹 하나를 바꾸면 그 그룹만 `Conflict` 인지 본다.
- Keeper 를 빼고 승인 모드만 고르면 `Refused` 와 Keeper 이름이 보이는지 본다.
- B 를 다시 시작해도 서버가 뜨는지 본다.
