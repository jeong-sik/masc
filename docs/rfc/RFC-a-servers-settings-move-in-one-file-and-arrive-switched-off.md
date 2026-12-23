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
- 새 상태 저장소는 만들지 않는다. 저장은 지금 각 설정을 쓰는 모듈이 그대로 한다.

근거 기준은 main `7b60cd599a1` 이다. 운영 수치는 2026-12-23 에 `<base>/.masc` 의 이름과 개수만 셌다. 값은 읽지 않았다.

## 1. 문제

### 1.1 지금 내보낸 파일은 가져올 수 없다

`GET /api/v1/world/configuration/export` 는 `runtime.toml`, 프롬프트 override, Keeper 선언만 담는다(`world_configuration_bundle.mli`). 가져오는 경로는 없다.

Keeper 선언은 그룹 파일이 있어야 저장된다. `commit_declaration` 은 없는 그룹을 가리키는 선언을 `Group_refused` 로 거절한다. 운영 설치에서는 선언 59개 중 54개가 그룹을 가리킨다. 그런데 내보낸 파일에는 그룹이 없다.

### 1.2 그대로 복사하면 두 서버가 같은 일을 한다

설정 폴더를 통째로 복사하면 새 서버가 뜨자마자 다음 일이 생긴다.

| 설정 | 켜지는 조건 | 운영 설치 |
|---|---|---|
| Lane Add-on 선언 | `enabled` 가 없거나 `true` | 16개 모두 |
| 패치 | `enabled = true` | 16개 중 15개 |
| Keeper | 등록돼 있고 `activation_mode` 가 `manual` 이 아님 | `on_demand` 43, `autonomous` 13 |
| 예약 | 시각이 되면 | 대기 79개 |

같은 봇에 두 서버가 붙고, 같은 예약이 두 번 돌고, 같은 곳에 두 번 게시한다.

### 1.3 이 장비에서만 맞는 값이 섞여 있다

`runtime.toml` 의 `[transport]` 에는 바인드 주소, 포트, 인증서 경로, 공개 주소(`http_base_url`)가 있다. 다른 서버의 값으로 덮으면 로그인 주소와 초대 링크가 옛 서버를 가리킨다.

## 2. 항목

항목은 닫힌 타입 `Settings_item.t` 하나로 적는다. 항목마다 읽는 곳, 쓰는 모듈, 기본 체크가 정해져 있다. 새 항목을 더하면 컴파일러가 빠진 자리를 잡는다.

| 항목 | 읽는 곳 | 쓰는 모듈 | 기본 |
|---|---|---|---|
| `Groups` | `config/groups/*.toml` | `Keeper_group_config` | 켬 |
| `Runtime` | `config/runtime.toml` | `Runtime.save_config_text_if_current` | 켬 |
| `Prompt_overrides` | `prompt_overrides.json` | `Prompt_registry` | 켬 |
| `Identity_overrides` | `config/identity-overrides/*.toml` | 새 쓰기 함수 | 켬 |
| `Skills` | `skills/<id>/` 전체 파일 | `Server_skill_editor` 와 같은 검사 | 켬 |
| `Keepers` | `config/keepers/<name>.toml` | `commit_declaration` | 켬 |
| `Patches` | `config/patches/*.toml` | `Patchbay_patch_store.save` | 켬 |
| `Lane_addons` | `config/lane-addons/*.toml` | `Lane_addon_declaration.write` | 켬 |
| `Lane_subscriptions` | `config/lane-subscriptions.toml` | `Lane_addon_subscription` | 켬 |
| `Repositories` | `config/repositories.toml` | `Repo_store` | 켬 |
| `Candle_policy` | `config/candle.toml` | 새 쓰기 함수 | 켬 |
| `Live_parameters` | `runtime_params.json` | `Runtime_params.set_by_key` | 켬 |
| `Presets` | `presets/<name>/` | `Prompt_preset.create` | 끔 |
| `Approval_modes` | `gate/mode.json`, `external-mode.json`, `tool-approval-modes.json` | `Keeper_gate_mode`, `Keeper_tool_approval_mode` | 끔 |
| `Channel_bindings` | `connectors/<c>/bindings.json` | `Channel_gate_binding_store` | 끔 |
| `Schedules` | `schedules.json` 의 `Scheduled` 줄 | `Schedule_store` | 끔 |
| `Secrets` | §6 | §6 | 끔 |

승인 모드가 기본으로 꺼진 이유는, 옛 서버에서 느슨하게 둔 승인이 새 서버에서 모르는 사이에 열리면 안 되기 때문이다.

옮기지 않는 것과 이유는 화면에 그대로 보인다.

- 이 서버의 것: `connection.toml`(포트), `runtime.toml` 의 `[transport]`, TLS, 로그인과 권한 기록, 이미지 빌드 기록
- 프로그램이 스스로 까는 것: `prompts/`, `tools/`, `mcp/`, `identity/`, `identity-client-setup/`, `themes/`
- 주인만 읽는 것: 사람 소유 Keeper 와 사람 소유 패치. 이름만 적는다.
- 기록: Memory, 대화, Task, Goal, Board, Candle 원장. 설정이 아니다.

설정 폴더에 위 어디에도 속하지 않는 파일이 있으면, 내보내기 결과에 「모르는 파일」로 이름을 적는다. 조용히 빠뜨리지 않는다.

## 3. 파일

JSON 하나다. `schema_version` 은 2 다. 버전 1 을 읽는 코드는 두지 않는다. 지금 버전 1 을 받는 곳이 없다.

```
{ "schema_version": 2,
  "masc_version": "...",
  "origin": { "base_path": "...", "config_root": "..." },
  "items": [ { "item": "groups", "documents": [ { "name", "content", "sha256" } ] }, ... ],
  "left_out": [ { "name", "reason" } ],
  "needs": { "secret_names": [...], "ssh_endpoints": [...], "host_paths": [...], "packages": [...] } }
```

- 본문은 원래 바이트를 지킨다. 빈 목록, `false`, 빠진 칸을 서로 바꾸지 않는다.
- 못 읽거나 해석이 안 되는 문서가 있으면 내보내기 전체가 실패한다. 줄어든 파일을 완전한 것처럼 주지 않는다.
- `origin` 은 출처 표시다. 가져올 자리를 정하는 데 쓰지 않는다.
- `runtime.toml` 에 `inline` 자격 증명이 있으면 그 provider 이름을 알려 준다. 이때 파일에는 비밀값이 들어 있다. 화면은 내려받기 전에 이 사실을 보인다.

## 4. 가져오기

### 4.1 미리 보기

`preview` 는 파일과 받는 서버의 지금 설정을 받아 계획을 돌려주는 순수 함수다. 아무것도 쓰지 않고, 계획을 저장하지도 않는다. 문서마다 답은 넷 중 하나다.

- `Add`: 여기에 없다.
- `Same`: 쓸 내용과 지금 내용의 바이트가 같다. 저장하지 않는다.
- `Change { diff }`: 여기 것과 다르다.
- `Refused { reason }`: 받을 수 없다. 이유는 저장하는 모듈의 타입 있는 오류를 그대로 쓴다.

견주는 쪽은 파일의 본문이 아니라 여기에 실제로 쓸 본문이다. §4.3 의 `[transport]` 와 §5 의 `enabled` 를 고친 뒤에 견준다. 그래야 같은 파일을 두 번 올렸을 때 `Same` 이 된다.

같이 보이는 「다시 연결할 것」은 받는 서버에 없는 이름만 모은 목록이다. 비밀값 이름, SSH 접속지의 키 파일, 이 장비에 없는 절대 경로, 깔려 있지 않은 Add-on 패키지가 들어간다.

### 4.2 적용

`apply` 는 같은 파일, 고른 문서, 미리 보기에서 본 문서별 revision 을 받는다. 그 사이 여기 설정이 바뀌었으면 그 문서만 `Conflict` 로 끝난다.

저장 순서는 가리켜지는 쪽이 먼저다.

그룹 → `runtime.toml` → 프롬프트·identity override → Skill → Keeper → 패치 → Add-on 선언 → 구독 → 나머지

결과는 문서마다 `Written`, `Unchanged`, `Refused`, `Conflict`, `Durability_unconfirmed` 중 하나다. 전체를 하나로 되돌리지는 않는다. 저장 모듈이 여럿이고 잠금도 따로라서, 되돌린다고 말하면 거짓이 된다. 대신 같은 파일을 다시 올리면 이미 들어간 것은 `Same` 이 되므로 남은 것만 이어서 하면 된다.

### 4.3 `runtime.toml`

통째로 바꾸되 `[transport]` 는 받는 서버의 것을 남긴다. 받는 서버에만 있던 배정이나 계정이 사라지면 미리 보기가 그 이름을 적는다. 칸별로 합치는 기능은 만들지 않는다.

받는 서버가 못 읽는 형식이면 거절한다. `models-are-accounts-and-orders` 가 이 파일의 모양을 바꾸는 중이라, 그 앞뒤 버전끼리는 옮길 수 없다. 변환기는 만들지 않는다. 두 서버를 같은 버전으로 맞춘 뒤 옮긴다.

## 5. 꺼진 채로 도착한다

새 상태를 더하지 않고, 지금 있는 규칙을 쓴다.

- **Keeper**: 선언만 쓰고 운영자 Keeper 로 등록하지 않는다. 등록 안 된 Keeper 는 서버가 켜지 않고, 재시작해도 켜지지 않는다(`Keeper_runtime.autoboot_exclusion_reason`, `Server_accounts.validate_keepers_for_boot`). 운영자가 「켜기」를 누르면 지금의 `up` 이 등록하고 켠다. 자동 등록은 새 작업 공간의 첫 부팅에서 한 번, 서버가 요청을 받기 전에 끝난다(`Server_runtime_bootstrap.judge`). 그래서 가져오기는 돌고 있는 서버에서만 한다. 서버가 꺼진 새 작업 공간에 파일을 손으로 넣으면 첫 부팅이 전부 등록하고 켠다. 받는 서버에 이미 등록된 이름이면 그 Keeper 의 선언이 바뀌는 것이므로, 미리 보기가 「돌고 있는 Keeper 가 바뀐다」고 적는다.
- **패치와 Add-on**: 새로 생기는 문서는 `enabled = false` 로 고쳐 쓴다. 고친 사실을 결과에 적는다. 받는 서버에 이미 있던 문서를 바꿀 때는 지금 켜짐 상태를 지킨다.
- **예약과 채널 연결**: 예약에는 멈춤 상태가 없다. 그래서 가리키는 Keeper 가 받는 서버에 등록돼 있을 때만 저장한다. 아니면 `Refused(Keeper 를 먼저 켜세요)` 다. 운영자는 Keeper 를 켠 뒤 같은 파일을 한 번 더 올린다. 이미 시각이 지난 일회성 예약은 옮기지 않는다.

## 6. 비밀값

설정 파일의 `needs.secret_names` 에는 이름만 있다. 값은 운영자가 `Secrets` 를 켰을 때만 두 번째 파일로 나간다.

- 담는 것: Keeper 비밀값 저장소의 env 와 파일, provider 의 `file` 자격 증명, 커넥터 토큰. 담지 않는 것: 로그인 토큰, 권한 기록, TLS 개인 키, 서버가 스스로 만드는 키.
- 암호: 운영자가 정한 암호에서 scrypt(RFC 7914)로 열쇠를 만들고 ChaCha20-Poly1305 로 묶는다. `kdf` 와 `mirage-crypto` 를 쓴다. 둘 다 이미 잠금 파일에 있다. 직접 만들지 않는다.
- 암호와 값은 로그, 감사 기록, 모델 응답에 남기지 않는다. 암호가 틀리면 아무것도 쓰지 않는다.
- 1Password 참조(`refs.toml`)는 값이 아니라 주소라서 설정 파일로 옮긴다.

OAuth refresh token 은 쓸 때마다 새것으로 바뀌는 서비스가 있다. 두 서버가 같은 token 을 쓰면 한쪽 로그인이 풀린다. 그래서 화면은 「옛 서버를 끄는 이전일 때만」이라고 적고, 복제가 목적이면 새로 로그인하라고 안내한다.

## 7. 권한

네 경로 모두 `CanAdmin` 토큰이 필요하고 응답은 `no-store` 다. 사람 소유 Keeper 는 `Keeper_access.operator_edits_definition` 으로 묻고, 파일을 열지 않는다.

- `GET /api/v1/settings/transfer/items`: 항목, 개수, 기본 체크, 옮기지 않는 이유
- `POST /api/v1/settings/transfer/export`: `{ items }`
- `POST /api/v1/settings/transfer/preview`: `{ bundle }`
- `POST /api/v1/settings/transfer/apply`: `{ bundle, selected: [{ item, name, seen_revision }] }`

`GET /api/v1/world/configuration/export` 와 대시보드의 「Export World Config」는 이것으로 바뀌고 지워진다.

## 8. 하지 않는 것

- 기록까지 옮기는 서버 전체 백업. 그때는 서버를 끄고 `<base>` 를 통째로 복사한다.
- 두 서버 설정을 계속 맞추는 동기화.
- `runtime.toml` 칸별 합치기, 버전이 다른 형식의 변환.
- `World_pack`(`/api/v2/world-pack/*`)을 넓히는 일. 그쪽 가져오기는 무결성만 보고 아무것도 쓰지 않는다. 지울지는 따로 정한다.

## 9. 단계

1. 이 RFC
2. 항목 타입, 버전 2 파일, 고르는 내보내기. 대시보드 체크 화면
3. 미리 보기. 대시보드 계획 화면
4. 적용. 그룹·`runtime.toml`·override·Skill·Keeper 먼저, 그다음 나머지
5. 비밀값 파일

2~4 는 한 스택이다. 5 는 4 가 병합된 뒤 따로 낸다.

## 10. 확인

- A 와 B 가 서로 다른 `<base>` 인 빈 서버 둘을 띄운다. A 를 채워 내보내고 B 에서 적용한 뒤, 고른 문서가 A 와 같은 바이트인지 본다. `enabled` 와 `[transport]` 만 다르다.
- B 를 재시작해도 Keeper, 패치, Add-on 이 켜지지 않는지 본다.
- 미리 보기와 적용 사이에 B 의 그룹 하나를 바꾸면 그 그룹만 `Conflict` 인지 본다.
- 그룹을 빼고 Keeper 만 고르면 `Refused` 와 그룹 이름이 보이는지 본다.
- 같은 파일을 두 번 적용하면 두 번째는 모두 `Same` 인지 본다. 꺼서 쓴 문서도 `Same` 이어야 한다.
