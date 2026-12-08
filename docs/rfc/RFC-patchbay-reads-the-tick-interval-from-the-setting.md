---
rfc: "patchbay-reads-the-tick-interval-from-the-setting"
title: "패치베이는 틱 간격을 설정에서 읽는다"
status: Draft
created: 2026-12-09
updated: 2026-12-09
author: claude
related: ["a-patch-cable-connects-named-jacks-across-modules", "keeper-reaction-and-queue", "patchbay-stages-first-class-modules-across-bays"]
---

# RFC: 패치베이는 틱 간격을 설정에서 읽는다

12-09 운영자가 패치베이를 두고 말했다. 강제 하드코딩이 아니어야 하고, 결정론과 비결정론 판단이 명확하게 드러나야 한다. 코드를 읽어 보니 그런 자리가 하나 있다. `wake = "at_tick"` 케이블이 기다리는 틱 간격이 코드에 300초로 적혀 있다. 이 RFC 는 그 값을 설정으로 옮긴다. 그리고 패치베이의 어느 판단이 결정론이고 어느 입력이 밖에서 오는지 표로 남긴다.

- 코드 기준: `origin/main` `60b583c2b7c1`. 실측 시각은 1.4 에 있다.
- 4 의 세 가지는 운영자가 정한다. 정해지면 구현을 시작한다.

## 0. 요약

- 틱 간격 300초가 `lib/patchbay_runtime.ml` 에 상수로 있다. 운영자는 TOML 에서 바꿀 수 없다.
- 케이블 RFC 는 `at_tick` 이 Keeper 의 틱을 그대로 쓴다고 적었다. Keeper 반응 RFC 는 그 틱을 typed 설정 `Off | Every of seconds` 으로 두자고 했다. 코드에는 그 설정이 없다.
- 제안: 그 설정을 Keeper 반응 RFC 대로 등록하고 기본값은 TOML 에서 읽는다. 패치베이와 heartbeat loop 가 같은 값을 읽는다. 상수 둘은 지운다.
- `dispatch_one` 이 누구를 깨울지 정하는 규칙은 바꾸지 않는다(3). 그 규칙과 나머지 판단을 결정론 지도(1.3)에 적는다.

## 1. 지금

### 1.1 틱 간격이 코드에 있다

- `lib/patchbay_runtime.ml:3` 에 `tick_grid_sec = 300.0` 이 있다. `tick_due_at`(`:19`)은 `now` 를 300초 그리드의 다음 경계로 올린다.
- 경계는 시각만으로 정한다. Keeper 이름은 들어가지 않는다. 그래서 모든 Keeper 가 같은 초에 깬다.
- `Wake_at_tick` 은 그 경계를 `due_at` 로 하는 일회 예약을 만든다(`:672`). 인터페이스 설명도 5분 그리드라고 적었다(`lib/patchbay_runtime.mli:14`).
- 설정에는 이 값의 자리가 없다. `keeper.turn_tick_sec` 는 Keeper 반응 RFC 의 두 줄(`:270`, `:442`)로만 있고 `lib/config` 의 `.ml`·`.mli` 에서 `tick` 은 0건이다.
- `test/test_patchbay_runtime.ml:79` 이 5분 그리드 값을 기대값으로 고정하고 있다.

### 1.2 같은 말 `at_tick` 이 두 갈래다

- 케이블 RFC(`RFC-a-patch-cable-connects-named-jacks-across-modules.md:340`)는 `wake = "now" | "at_tick" | "carry"` 를 Keeper 반응 RFC §4.2 의 깨우기로 그대로 쓴다고 적었다.
- Keeper 반응 RFC(`RFC-keeper-reaction-and-queue.md`, Draft)는 세 가지를 정했다.
  - §1.1-4(`:45`): 틱은 300초고 선언된 설정으로 둔다.
  - §4.2(`:230`): `At_tick` 은 그 Keeper 의 다음 틱 경계에 깨운다. 틱이 `Off` 면 깨우기를 올린 것으로 본다(`:240`).
  - §4.3(`:253`): Keeper k 의 경계는 `n × T + offset(k)` 다. `offset(k)` 는 Keeper 이름에서 정하는 고정값이다. 설정 `keeper.turn_tick_sec` 을 `Runtime_params` 에 `Off | Every of seconds` 로 등록한다(`:270`). 기본값은 `Off` 다(`:271`).
- §8-6(`:442`)은 그 설정을 300초로 켜는 일을 켜는 순서 여섯째로 두었다.
- `keeper.turn_tick_sec` 는 코드에 없다. 등록 자리인 `Runtime_params` 는 있다(`lib/core/runtime_params.mli`). 실행 중에 값을 바꾸고, 바꾼 값을 파일에 남기고, 감사 기록에 적는 typed 저장소다.
- heartbeat loop 도 상수를 하나 쓴다. `Keeper_keepalive_signal.default_stagger_tick_sec`(`lib/keeper/keeper_keepalive_signal.ml:209`)이 300초다. 경계는 `next_staggered_tick`(`:220`)으로 Keeper 이름에서 정한 초를 쓴다.

| | 간격 | 경계 | 있는 곳 |
|---|---|---|---|
| 패치베이 `at_tick` | 300초 상수 | 모든 Keeper 가 같은 초 | `lib/patchbay_runtime.ml:3`, `:19` |
| Keeper `At_tick` | 300초 상수 | Keeper 이름에서 정한 초 | `lib/keeper/keeper_keepalive_signal.ml:209`, `:220` |

- 결과: `at_tick` 케이블의 깨우기는 다음 경계까지 최대 300초 기다린다. 운영자는 그 간격을 줄이거나 끌 수 없다.

### 1.3 결정론 지도

엔진은 순수 함수다. 상태·사건·명단·gate 평가를 받아 상태와 효과를 돌려준다(`lib/patchbay/patchbay_engine.mli:1`, `:125`). 난수와 시계를 쓰지 않는다. 결과가 달라지는 것은 입력이 달라서다. 아래 표는 지금 코드 기준이다.

| 지점 | 무엇을 보고 정하나 | 같은 입력이면 같은 결과 | 근거 |
|---|---|---|---|
| 사건 순서 | 상태 단계는 잠금을 얻은 순서로 하나씩 돈다. 명단·Goal·승인·과제 소유자는 잠금 밖에서 먼저 읽는다. 도구 사건은 256 칸 대기열을 거친다 | 순서와 읽은 값이 같으면 같다 | `lib/patchbay_runtime.ml:762`, `:781`, `:954` |
| 패치·케이블 순서 | 패치는 id 순, 케이블은 TOML 순 | 같다 | `lib/patchbay/patchbay_toml.ml:1524` |
| `when`, 케이블 `gate` | `when` 은 봉투만 본다. `gate` 는 그 순간의 Goal 단계·승인·명단을 본다 | 읽은 값이 같으면 같다 | 케이블 RFC §7 |
| Sample & Hold | 봉투의 revision digest 를 `(patch, cable, subject)` 별 마지막 전달 값과 견준다 | 같다 | `lib/patchbay/patchbay_engine.ml:318` |
| Join 슬롯 | 슬롯마다 마지막 도착. 다 차면 해제하고 비운다 | 같다 | 케이블 RFC §7 |
| Switch | 선언순 분기. 조건이 맞는 분기마다 내보낸다 | 같다 | 케이블 RFC §7 |
| `in.dispatch_one` | 비어 있는 적격 구성원(이름순)과 그룹 커서 | 같다 | 커서를 `quorum` 과 같이 쓴다 |
| 그룹 inbox | 아무도 비어 있지 않으면 쌓는다. 먼저 비는 사람이 자기가 받을 수 있는 가장 오래된 항목을 가져간다 | 누가 먼저 비느냐에 달렸다 | 경합 |
| `in.route_owner` | 과제 소유자. 적격 구성원이 아니면 `dispatch_one` 으로 간다 | 같다 | 케이블 RFC §5.2 |
| `in.broadcast`, `in.quorum:<k>` | 모든 적격 구성원. `quorum` 은 비어 있는 사람부터 커서로 돌려 k 명 | 같다 | 케이블 RFC §5.2 |
| `wake = "now"` | 도착 즉시 예약한다 | 같다 | 케이블 RFC §7 |
| `wake = "at_tick"` | 300초 상수. 모든 Keeper 가 같은 초 | 같다 | 간격을 정할 곳이 없다 |
| `wake = "carry"` | 예약 없이 영수증만 적는다 | 같다 | 케이블 RFC §7 |

- 도구 사건 대기열이 가득 차면 그 사건을 버리고 경고 로그를 남긴다(`lib/patchbay_runtime.ml:1013`). 이 RFC 는 그 점을 다루지 않는다.
- ref 가 없는 봉투의 digest 는 사건 id 다(`lib/patchbay/patchbay_signal.ml:295`). 케이블 RFC §6.2 가 적은 진척 digest 비교는 지금 코드에 없다.
- `dispatch_one` 의 규칙: 비어 있는 적격 구성원을 이름순으로 늘어놓고 `커서 mod 인원` 번째를 고른다(`lib/patchbay/patchbay_engine.ml:264`). 커서는 그룹당 하나고 한 번 고를 때마다 1 늘어난다. 명단은 `lib/patchbay_runtime.ml:265` 에서 이름순으로 정렬한다.
- 비결정론은 인자로만 들어온다. 사건 도착 순서, 명단의 idle/busy, gate 가 읽은 값, 누가 먼저 비는지, 깨우기 시각이다.
- `exclude_actor` 를 적지 않은 케이블은 `false` 다(`lib/patchbay/patchbay_toml.ml` 의 `parse_cable`).

### 1.4 실측

- 실측 시각은 2026-12-09 07:47 KST 다. 운영 workspace(`~/me`)의 `.masc/config/patches/` 에 켜 둔 패치가 2개다. 케이블은 3개(`in.quorum:2`, Add-on `in.refresh`, `in.broadcast`)이고 모두 `wake = "now"` 다.
- `dispatch_one` 케이블과 `at_tick` 케이블은 0개다.
- `patchbay-state.json` 에 기록된 디스패치는 1건이다. 같은 날 07:39 에 Add-on `in.refresh` 케이블이 깨운 것이다.
- 그래서 이 고침은 겪고 있는 고장을 막는 일이 아니다. 에이전트에 순환 케이스를 주기 전에 계약과 코드를 맞추는 일이다.

## 2. 제안: 틱 간격을 설정으로

- 값의 타입은 `Off | Every of float` 다. Keeper 반응 RFC §4.3 대로 `Runtime_params` 에 `keeper.turn_tick_sec` 로 등록한다. 길은 `keeper.keepalive_interval_sec`(`lib/runtime_settings.ml:200`)과 같다.
- 기본값은 TOML 에서 읽는다. 출하 `config/runtime.toml` 의 `[heartbeat]`(`:38`)에 키를 두고 설정 등록부에 그 행을 둔다. 값은 출하 파일이 정하고 workspace 파일이 덮어쓴다.
- 판독은 엄격하다. `"off"` 와 양수 초 밖의 입력은 설정 오류로 거절한다. 0, 음수, `nan`, `inf` 도 거절한다(헌법 `strict_parse_no_default`). 근거: `next_staggered_tick` 은 0 이하거나 유한하지 않은 간격에 지금 시각을 돌려준다(`lib/keeper/keeper_keepalive_signal.ml:221`). 그런 값이 새면 `Off` 인 척한다.
- 바꾸는 길은 둘이다. TOML 은 서버를 다시 켜야 적용된다. 실행 중 설정 API 로 바꾸면 소비자가 다음에 읽을 때부터 적용된다. `Runtime_params.get` 은 잠금 없이 현재 값을 돌려준다.
- 경계를 계산하는 함수는 `next_staggered_tick` 하나다. `Off` 면 지금 시각을 돌려준다. `Every t` 면 그 Keeper 의 다음 경계 `n × t + offset(k)` 를 돌려준다.
- 패치베이 `Wake_at_tick` 이 그 함수를 쓴다. `tick_grid_sec` 과 `tick_due_at` 은 지운다.
- heartbeat loop 와 `notify_at_tick_pending` 도 같은 값을 읽는다(4.2).

| | 바뀐다 | 안 바뀐다 |
|---|---|---|
| 출하값 300 | 경계가 Keeper 이름에서 정한 초가 된다. 간격을 TOML 과 실행 중 설정으로 바꿀 수 있다 | 깨우기 간격 300초. heartbeat loop 의 주기 |
| 출하값 `"off"` | `at_tick` 케이블은 `now` 처럼 도착 즉시 예약한다. Keeper `At_tick` 입력은 틱을 기다리지 않는다 | `At_tick` 입력이 실행 중이 아닌 Keeper 를 깨우지 않는다. 지금도 `Now` 만 깨운다(`lib/keeper/keeper_task_outcome_wake.ml:36`) |

- 엔진 상태 파일의 형식은 바뀌지 않는다. 이미 만들어진 일회 예약은 제 `due_at` 대로 실행된다. Fresh state 는 필요 없다.

## 3. 선택 규칙은 지금 두지 않는다

`dispatch_one` 의 규칙은 케이블 RFC §5.2(`:280`)가 잭의 규격으로 적은 값이다. 숨은 기본값이 아니다. 명단은 이름순이라 같은 상태에서는 같은 사람을 고른다.

선택 규칙을 케이블에 적는 키는 지금 더하지 않는다. 이유는 둘이다.

- 필요가 실측되지 않았다(1.4). 운영에 `dispatch_one` 케이블이 없다.
- 더할 수 있는 규칙에 정의된 것이 없다. `least_loaded` 는 부하 숫자를 입력으로 받는데 엔진은 idle/busy 만 안다. `random` 은 다시 돌려 볼 때 쓸 시드를 상태에 더해야 한다.

순환 케이스 하나가 라운드 로빈으로 풀리지 않으면 그때 더한다. 그때의 모양은 이렇다.

- 닫힌 합타입이다. TOML 문자열은 경계에서 한 번만 읽고 모르는 값은 거절한다.
- 적지 않으면 라운드 로빈이다. 오늘 행동이 그대로 남는다. 선언이 없다고 기동을 거부하지 않는다(헌법 `<gates>`).

## 4. 정하지 않은 것

### 4.1 출하값

- 300 (추천). 오늘과 같은 주기고 Keeper 반응 RFC §1.1-4 의 값이다. 케이블 RFC 는 `broadcast` 에 `at_tick` 을 권장한다(`:282`). 틱이 꺼지면 `at_tick` 이 `now` 와 같아서 그 권장이 뜻을 잃는다.
- `"off"`. §4.3 이 적은 기본값이다. 고르면 Keeper 반응 RFC §8-6 의 켜는 순서를 그대로 지킨다.

### 4.2 heartbeat loop 까지 이 스택에서 고칠까

- 같이 (추천). 상수가 하나 남으면 같은 말이 다시 두 갈래가 된다. 바꾸는 곳은 `lib/keeper/keeper_heartbeat_loop.ml:2276` 과 `notify_at_tick_pending` 의 기본 인자(`lib/keeper/keeper_keepalive_signal.ml:246`) 두 곳이다. 코드는 이미 300초 틱으로 돌고 있다. 출하값 300 은 §8-6 이 켜려는 값이 이미 상수로 켜져 있으니 그 상수를 설정으로 옮기는 일이다.
- 패치베이만. Keeper 반응 RFC §8-6 이 틱을 켜는 일을 맡는다. 그때까지 두 갈래의 간격은 출하값이 바뀌면 달라진다.

### 4.3 키 이름과 값 꼴

- `Runtime_params` 키는 `keeper.turn_tick_sec` 다(Keeper 반응 RFC 그대로). TOML 키는 `heartbeat.turn_tick_sec` (추천). `[heartbeat]` 에 깨우기 주기 값(`interval_sec`, `snapshot_sec`)이 모여 있다.
- 값 꼴은 후보 둘이다.
  - (가, 추천) 문자열 `"off"` 또는 초를 뜻하는 숫자 글자(예: `"300"`). 등록부의 String 행이고 `sandbox.microvm_memory = "2048m"` 과 같은 꼴이다.
  - (나) 숫자 `300` 또는 문자열 `"off"`. 형제 키(`interval_sec = 300`)와 같아 보인다. 등록부에는 「정수 또는 `off`」에 해당하는 값 종류가 없어서 등록부부터 고쳐야 한다.

## 5. 받지 않은 것

- 선택 규칙을 필수 키로 두고 선언이 없으면 기동을 거부한다. 헌법 `<gates>` 는 하드 게이팅을 기본으로 두지 않는다. 기본값을 라운드 로빈으로 두면 행동이 안 바뀐다.
- 사건에 총순서를 두고 틱마다 정렬해 처리한다. 엔진은 사건 하나가 올 때마다 한 번 밟는다. 틱에 모아 두는 묶음이 없다(1.3). 깨우기 시각만 틱이 미룬다. 그런 묶음을 만들면 원장이 행동을 통제하는 workflow engine 이 된다.

## 6. 구현 순서

Native stack 하나다. 다른 세션의 패치베이 스택이 `lib/patchbay/patchbay_engine.ml` 과 `lib/patchbay_runtime.ml` 을 고치고 있어서 그 뒤에 쌓는다.

1. TOML 판독(`lib/config`), 등록부 행, 출하 `config/runtime.toml`, `Runtime_params` 등록(`lib/runtime_settings.ml`). 확인: `test_setting_registry_default_parity`, `test_runtime_setting_set`, `test_file_owned_settings_ignore_env`, `test_runtime_toml_overrides`, `test_runtime_params` 를 hosted 로 돌린다.
2. 경계 함수가 `Runtime_params.get` 으로 간격을 얻는다. 패치베이가 그 함수를 쓴다. `tick_grid_sec` 과 `tick_due_at` 을 지운다. 확인: `test/test_patchbay_runtime.ml:79` 의 그리드 시험을 경계 함수 시험으로 바꾼다. `Off` 는 지금 시각, `Every t` 는 그 Keeper 의 다음 경계를 돌려주는지 본다.
3. heartbeat loop 와 `notify_at_tick_pending` 이 같은 값을 읽는다. `default_stagger_tick_sec` 을 지운다(4.2 가 같이이면). 확인: `test_keeper_keepalive_helpers`.
4. 문서: 케이블 RFC 의 깨우기 행과 Keeper 반응 RFC §4.3(`:270`), §8-6(`:442`)의 문장을 4.1 의 결정에 맞춘다. 1.3 의 표를 케이블 RFC 로 옮기고 이 RFC 는 지운다.

## 7. 확인하지 않은 것

- stages RFC(`RFC-patchbay-stages-first-class-modules-across-bays.md:351`)는 랙이 `dispatch_one` 케이블에 `exclude_actor = true` 를, `broadcast` 케이블에 `at_tick` 을 기본으로 적는다고 한다. 대시보드 코드는 읽지 않았다. 사실이라면 랙에서 만든 `broadcast` 케이블이 모두 이 틱 간격을 쓴다.
- `at_tick` 깨우기 여러 개가 같은 경계에 모이면 한 턴으로 합쳐지는지는 확인하지 않았다. 패치베이는 `(keeper, cable, event_id, due_at)` 마다 예약을 하나씩 만든다(`lib/patchbay_runtime.ml:448`).
- 1.4 의 실측은 base path `~/me` 하나만 본 것이다.
