---
rfc: "a-keeper-answers-its-slack-guests"
title: "Keeper 가 Slack 손님에게 답한다"
status: Draft
created: 2026-12-14
updated: 2026-12-14
author: claude
related: ["a-keeper-has-its-own-slack-app", "a-slack-app-is-one-keepers-agent", "a-persons-keeper-runs-on-the-engine"]
---

# RFC: Keeper 가 Slack 손님에게 답한다

Keeper 주인은 masc 계정이 없는 Slack 사람이나 채널을 손님으로 허락할 수 있다(#59472, #59480).
대시보드 Keeper 설정 탭에서 허락하고 취소한다(#59481).
그런데 허락만 기록될 뿐, 손님이 Keeper 에게 말을 걸면 지금은 「연결되지 않은 계정」 안내를 받고 끝난다.

이 RFC 는 Keeper 가 손님에게 답하는 길을 정한다.
손님은 주인의 대화를 보지 못하고, 주인이 고른 도구만 쓰고, 주인이 켜야만 기억에 남는다.

- 사용자 결정(12-14)
  - 허락 단위는 사람과 채널이다.
  - 손님은 주인이 고른 도구만 쓴다. 고른 것이 없으면 대화만 한다.
  - 위험한 도구(주인으로 행동하는 Slack MCP, 다른 Keeper 를 일하게 하는 도구)도 고를 수 있고, 고를 때 경고를 보여 준다.
  - 기억은 기본으로 꺼져 있고 주인이 켤 수 있다.
  - 손님 턴은 개인 Keeper 가 주인 자신의 런타임으로 돌 때만 답한다. 남이 빌려준 런타임이면 거절한다.
  - 손님 대화는 masc 가 저장해 이어 간다. 턴마다 Slack 을 다시 읽는 방식은 쓰지 않는다.
  - 도구·기억 설정은 권한 기록(authz)에 둔다.
  - 개인 Keeper 와 운영 Keeper 를 이 RFC 하나에서 다루고, 여러 PR 로 나눠 만든다.
- 근거 기준: 코드는 main `ce753115932` 에서 읽었다.

## 0. 요약

- Slack 게이트는 연결되지 않았거나 이 Keeper 와 대화할 수 없는 계정이면, 손님 허락(`Authz_slack_guest.admits`)을 본다. 허락이 있으면 받는다.
- 턴이 시작할 때 손님 허락을 다시 읽는다. 큐에서 기다리는 동안 취소된 허락이면 턴을 멈춘다. 1층(#59460)이 주인 연결을 다시 읽는 자리와 같다.
- 손님 턴은 새 walk owner `Guest_keeper_turn` 로 돈다. 권한은 Keeper 주인(운영 Keeper 는 fleet)의 것이고, 그 안에서 더 좁힌다.
- 개인 Keeper 손님 턴은 런타임 주인이 Keeper 주인일 때만 돈다. 매 시도마다 다시 본다.
- 손님 대화는 Slack 스레드마다(DM 은 DM 채널마다) 따로 저장한다. Keeper 의 대화 기록(trace_id 세션)은 읽지도 쓰지도 않는다.
- 운영 Keeper 손님 턴은 주인이 고른 도구만 받는다. 기억은 주인이 켰을 때만 불러오고 남긴다.
- 개인 Keeper 손님은 대화만 한다. 개인 Keeper 턴은 원래 도구와 기억을 쓰지 않는다(§2.3).
- 손님 설정(도구, 기억)은 `slack_guest` 권한 기록에 사건 하나로 더한다.

## 1. 용어

| 말 | 뜻 |
|---|---|
| 손님 | 주인이 허락한 Slack 사람, 또는 허락한 채널에 글을 쓰는 사람. masc 계정이 없어도 된다. |
| 손님 대화 | 손님 턴이 이어 가는 대화 기록 하나. Slack 스레드(DM 은 DM 채널) 하나에 하나다. |
| 손님 설정 | Keeper 마다 하나. 손님이 쓸 도구 이름 목록과 기억 켜기. |

## 2. 지금 모양

### 2.1 Slack 메시지가 턴이 되기까지

- 게이트웨이는 메시지마다 `Server_slack_sender_gate.gate` 를 부른다(`lib/server/server_slack_in_process_gateway.ml`, 턴 길 :1588).
- 게이트는 `Slack_sender_access.decide` 를 부르고 결과를 나눈다(`lib/server/server_slack_sender_gate.ml:46-65`).
  - `Linked_and_allowed`, `Links_not_in_force` → 받는다.
  - `Not_linked`, `Linked_not_allowed` → 돌려보내고, 턴 길이면 보낸 사람에게만 보이는 안내를 보낸다(:30-44).
  - `Zone_uncertain` → Slack 이 다시 보내게 한다.
- `Slack_sender_access.judge` 는 연결 주인을 찾고, 턴 권한과 `Keeper_access.check ~scope:Private_mutate` 를 본다(`lib/slack_sender_access.ml:63-92`).
  - 개인 Keeper 는 주인만, 운영 Keeper 는 연결된 Admin 만 통과한다(`lib/keeper_access.ml:133-149`).
- 턴이 시작할 때 `Keeper_agent_run.person_of_slack_route` 가 연결을 다시 읽는다(`lib/keeper/keeper_agent_run.ml:482-507`).

### 2.2 walk owner

`Keeper_turn_driver.walk_owner` 는 셋이다(`lib/keeper/keeper_turn_driver.ml:247-259`).

```ocaml
type walk_owner =
  | Fleet_keeper_turn of fleet_turn
  | Person_keeper_turn of person_turn   (* owner, keeper_id, engine_name, channel, stored_scope, pat *)
  | One_shot_walk
```

- 개인 Keeper 턴의 권한 요청은 시도마다 `Authz_keeper_turn.decide` 로 다시 판정된다(`lib/runtime/runtime_account_access.ml:474-493, 659-670`).
- 판정 결과 `turn.runtime_owner` 는 런타임 주인이다. 자기 런타임이면 `owner` 와 같고, 빌린 런타임이면 다르다(`lib/auth/authz_keeper_turn.mli:74-80`).
- 범위(`Authorization_scope`)는 런타임·채널·효과를 좁힌다. 도구 이름은 좁히지 못한다(`Use_tool` 은 효과 하나다).

### 2.3 개인 Keeper 턴은 도구와 기억을 쓰지 않는다

- `run_named` 은 `Person_keeper_turn` 이면 도구를 비운다(`keeper_turn_driver.ml:2400-2408`).
- 대화 이어 읽기도 `No_read_end` 다(:2486-2489).
- 기억 읽기는 fleet 턴에만 준비된다(`keeper_agent_run.ml:965-967`). 불러오기(`keeper_run_tools_hooks.ml:730-779`)도 도구가 켜졌을 때만 돈다.

### 2.4 대화 기록은 Keeper 마다 하나다

- 턴은 `session_id = trace_id`, `session_dir = <base>/<trace_id>` 를 읽고 쓴다(`lib/keeper/keeper_turn.ml:501-502`).
- Slack 의 `thread_ts` 는 답을 보낼 곳만 정한다. 대화 기록은 나누지 않는다.
- 다른 세션으로 턴을 돌리는 길은 엔진에 없다. 로컬 미리보기만 대화를 따로 둔다(`server_preview_keeper_conversation.mli`).

### 2.5 도구 목록

- 턴의 도구는 `Keeper_run_tools_setup.prepare_agent_setup` 이 만든다(`keeper_run_tools_setup.ml:216`).
  - 기본 도구와 Add-on 도구: `Keeper_capability_surface.create_with_descriptors_policy ~tool_deny`(TOML `tools.deny`).
  - 붙인 계정 도구(Slack MCP 등): `Keeper_identity_tool_allow.apply ~allow`(TOML `tools.attached_allow`).
- 손님 같은 호출자별 허용 목록은 없다.

### 2.6 손님 허락

- 허락은 `slack_guest` 권한 기록이다. 사건은 `granted`, `granted_channel`, `revoked` 셋이다.
- `Authz_slack_guest.admits` 가 판정한다(#59480). 주인 상태와 취소 보류를 본 뒤 사람 허락, 그다음 채널 허락을 찾는다.
- 지금 이 판정을 부르는 곳은 없다.

## 3. 설계

### 3.1 게이트가 손님을 받는다

`Slack_sender_access` 의 결정에 손님 둘을 더한다.

```ocaml
type decision =
  | Linked_and_allowed of User_id.t
  | Guest of Slack_guest_grant_id.t            (* 새로 *)
  | Not_linked
  | Linked_not_allowed of refusal
  | Guest_refused of Authz_slack_guest.refusal (* 새로: 손님 판정도 거절했다 *)
  | Links_not_in_force
  | Zone_uncertain of Authz_zone.uncertain
  | No_access_environment
```

- 연결이 없거나 연결된 사람이 이 Keeper 와 대화할 수 없으면, 같은 신뢰 스냅샷으로 `Authz_slack_guest.admits` 를 부른다.
  - 사람: 쓴 사람의 워크스페이스(`sender_team_id`)와 Slack 사용자 id.
  - 채널: 이벤트의 워크스페이스(`team_id`)와 채널 id. DM 이면 채널 허락은 보지 않는다. DM 채널 id 는 사람 짝마다 생기는 값이기 때문이다.
- 손님 판정이 거절하면 지금의 거절(`Not_linked` 또는 `Linked_not_allowed`)과 같은 안내를 보낸다. 손님 판정 이유는 로그에만 남긴다. 허락이 있는지 없는지를 밖에 알리지 않는다.
- 게이트: `Guest _` → 받는다. `Guest_refused _` → 돌려보낸다.
- 승인 버튼(`presser_of_decision`)은 `Guest _` 도 `Not_allowed` 로 본다. 손님은 승인을 누르지 못한다.
- 홈 탭과 주변 메시지(ambient) 길은 손님을 받지 않는다. 손님은 Keeper 를 부를 때만 들어온다.

### 3.2 턴이 시작할 때 다시 판정한다

`person_of_slack_route` 를 `slack_speaker_of_route` 로 넓힌다.

```ocaml
type slack_speaker =
  | Owner of User_id.t                  (* 1층과 같다 *)
  | Guest of Slack_guest_grant_id.t
```

- 개인 Keeper: 연결 주인이 Keeper 주인이면 `Owner`, 아니면 손님 판정을 본다.
- 운영 Keeper: 지금은 `Fleet_keeper_turn` 로 바로 간다. 손님 턴이 되려면 Slack 경로의 보낸 사람을 다시 판정해야 한다. 연결된 Admin 이면 지금처럼 fleet 턴, 아니면 손님 판정을 본다.
- 판정이 거절하면 턴을 `Invocation_not_allowed` 로 멈춘다. 1층과 같다.

### 3.3 손님 턴의 walk owner

```ocaml
type guest_turn =
  { host : guest_host
  ; grant_id : Slack_guest_grant_id.t
  ; conversation : Guest_conversation.key
  ; settings : Authz_slack_guest.settings
  }

and guest_host =
  | Person_host of person_turn   (* 주인 권한, 범위는 주인 것 *)
  | Fleet_host of fleet_turn

type walk_owner =
  | Fleet_keeper_turn of fleet_turn
  | Person_keeper_turn of person_turn
  | Guest_keeper_turn of guest_turn   (* 새로 *)
  | One_shot_walk
```

- `walk_owner` 를 가르는 `match` 는 `keeper_turn_driver.ml` 에 여섯 곳이 있고, 모두 `_` 없이 쓰여 있다. 새 생성자를 넣으면 컴파일러가 빠진 자리를 모두 알려 준다.
- 권한 요청(`account_request`)은 `Person_host` 면 개인 Keeper 턴 요청과 같다. `Fleet_host` 면 fleet 턴 요청과 같다.
- 설정은 턴이 시작할 때 읽은 값을 쓴다. 턴 도중 바뀐 설정은 다음 턴부터다.

### 3.4 개인 Keeper 손님 턴은 자기 런타임에서만 돈다

- `Runtime_account_access.decided_turn` 은 요청이 손님 턴이면 `turn.runtime_owner = turn.owner` 를 요구한다.
- 다르면 새 거절 `Runtime_lent` 로 멈춘다. 시도마다 다시 판정하므로, 턴 도중 런타임이 바뀌어도 막힌다.
- 손님에게는 「지금은 답할 수 없습니다」 한 줄을 Slack 으로 보낸다. 이유(빌린 런타임)는 주인이 보는 턴 기록에만 남긴다.
- 운영 Keeper 는 fleet 런타임이라 이 검사가 없다.

### 3.5 손님 대화는 스레드마다 따로 저장한다

```ocaml
module Guest_conversation : sig
  type key = private
    { engine_name : string
    ; team_id : string            (* 앱이 받은 워크스페이스 *)
    ; channel_id : string
    ; thread : thread }
  and thread =
    | Thread of string            (* 스레드 루트 ts *)
    | Direct_message              (* DM 채널은 스레드 없이 대화 하나 *)
end
```

- 채널에서 Keeper 를 처음 부른 메시지에는 Keeper 가 그 메시지에 스레드로 답한다(`reply_to_thread_ts = Option.value thread_ts ~default:ts`, 게이트웨이 :779). 그 메시지 ts 가 스레드 루트다.
- 저장 자리는 `<session base>/<trace_id>/guests/<key 의 sha256 앞 16자>/` 다. Keeper 의 세션 파일(`<session base>/<trace_id>/` 의 기존 파일)은 손님 턴이 읽지도 쓰지도 않는다.
- 손님 턴은 이 자리를 `session_dir` 로 받아 체크포인트를 읽고 쓴다. 이어 읽기는 개인 Keeper 턴처럼 `No_read_end` 다.
- 같은 스레드에 주인과 손님이 함께 쓰면, 주인 턴은 Keeper 의 대화에, 손님 턴은 손님 대화에 남는다. 두 대화는 서로를 보지 못한다. §8 의 Slack 스레드 읽기가 이 틈을 메울 수 있다.
- 오래된 손님 대화는 마지막 턴에서 N 일이 지나면 지운다. N 은 TOML `runtime.toml` 의 `[slack_guests] conversation_idle_days` 이고, 코드에 기본값을 두지 않는다. 값이 없으면 지우지 않는다.
- 허락을 취소해도 손님 대화는 지우지 않는다. 채널 허락 하나로 여러 손님이 한 스레드를 쓰기 때문이다.

### 3.6 운영 Keeper 손님 턴의 도구와 기억

- 도구: Keeper 의 도구 목록에서 손님 설정의 이름 목록과 겹치는 것만 남긴다.
  - 기본·Add-on 도구: `create_with_descriptors_policy` 에 `~tool_allow` 를 더한다. `tool_deny` 를 먼저 빼고 그다음 허용 목록으로 좁힌다.
  - 붙인 계정 도구: `Keeper_identity_tool_allow.apply` 를 TOML `attached_allow` 와 손님 설정으로 두 번 적용한다.
  - 목록이 비면 `masc_tools_enabled` 가 거짓이다. 손님은 대화만 한다.
- 기억: 손님 설정의 `memory` 가 참일 때만 불러오기(`recall_permitted`)와 턴 뒤 기억 쓰기(Librarian 깨우기)를 한다.
  - 기억을 켜면 손님 대화의 내용이 Keeper 기억에 들어가고, 주인의 턴도 그 기억을 불러온다. 대시보드는 켤 때 이것을 알려 준다.
- 승인이 필요한 도구를 손님 턴이 부르면, 승인은 지금처럼 Keeper 승인 대기열로 간다. 주인(운영 Keeper 는 Admin)이 대시보드에서 정한다. 손님에게는 「주인의 승인을 기다립니다」 한 줄을 보낸다.

### 3.7 손님 설정은 권한 기록이다

`slack_guest` 기록에 사건 하나를 더한다.

```json
{"event":"settings_set","engine_name":"sangsu","tools":["masc_board_list","slack_search"],"memory":false}
```

- 칸 순서는 고정이다. `tools` 는 문자열 배열, `memory` 는 bool 이다. 다른 모양은 거절한다.
- 쓰는 사람은 허락과 같다. 개인 Keeper 는 주인, 운영 Keeper 는 Admin 이다.
- Keeper 마다 마지막 사건이 설정이다. 사건이 없으면 도구 없음, 기억 꺼짐이다.
- 도구 이름은 권한 기록이 검사하지 않는다. 이름이 없는 도구는 턴에서 겹치는 것이 없어 그냥 빠진다.
- 취소 의도(revoke intent)는 쓰지 않는다. 설정을 좁히는 것은 새 사건 하나로 끝난다. 로그를 예전으로 되돌리면 예전 설정이 돌아온다. 이것은 §8 에서 다시 본다.
- 경로: `POST /api/v1/auth/keepers/slack-guests/settings` 에 `{"keeper":"...","tools":[...],"memory":false}`. 로그인 경로 모음은 GET·POST·prefix DELETE 만 쓰므로 POST 로 둔다. 목록(GET)의 답에 `settings` 를 더한다.

### 3.8 대시보드

- 손님 카드에 「손님 설정」 칸을 더한다.
  - 도구 고르기: Keeper 의 도구 목록을 보여 주고 체크한다.
  - 위험 표시: 붙인 계정 도구(주인 계정으로 행동한다)와 다른 Keeper 를 일하게 하는 도구에 경고를 붙인다. 가르는 기준은 도구 이름 문자열이 아니라 서버가 보내는 도구 출처 값이다. 도구 목록 경로가 출처를 보내지 않으면 그 값부터 더한다.
  - 기억 켜기: 켤 때 §3.6 의 효과를 한 줄로 알려 준다.
- 개인 Keeper 는 도구 고르기 대신 「개인 Keeper 손님은 대화만 합니다」를 보여 준다. 기억 켜기도 없다.
- 「지금은 허락만 기록합니다」 안내는 손님 턴이 들어간 릴리스에서 지운다.

## 4. 하지 않는 것

- 개인 Keeper 에 도구와 기억을 붙이는 일. 개인 Keeper 턴 전체의 일이라 따로 다룬다. 그때 개인 Keeper 손님도 같은 설정을 따른다.
- 턴마다 Slack 스레드 글을 읽어 넣는 일(사용자 결정). §8 에 덧붙일 선택지로만 남긴다.
- 손님마다 따로 두는 기억 공간.
- 손님이 Slack 승인 버튼을 누르는 일.
- 남이 빌려준 런타임에서 손님에게 답하는 일(사용자 결정).
- 홈 탭과 주변 메시지로 손님이 Keeper 를 깨우는 일.

## 5. 순서

각 PR 은 시험과 함께 들어간다. 앞 PR 이 main 에 들어가야 다음 PR 이 실제로 돈다.

1. **손님 판정과 손님 턴** — 게이트(§3.1), 턴 시작 판정(§3.2), `Guest_keeper_turn`(§3.3), 런타임 검사(§3.4).
   - 이 PR 까지 손님 턴은 손님 대화 저장이 없어 켜지지 않는다. 게이트는 손님을 받지 않는 상태로 들어간다.
2. **손님 대화 저장** — `Guest_conversation`(§3.5), 손님 턴이 그 자리를 세션으로 쓰기, 오래된 대화 지우기. 여기서 게이트가 손님을 받기 시작한다. 개인 Keeper 와 운영 Keeper 손님 모두 대화만 한다.
3. **손님 설정 기록** — `settings_set` 사건, facade, 경로(§3.7).
4. **운영 Keeper 손님 턴이 설정을 따른다** — 도구 허용 목록과 기억 켜기(§3.6).
5. **대시보드 설정 칸** — 도구 고르기, 위험 표시, 기억 켜기(§3.8). 필요하면 도구 목록 경로에 출처 값을 더한다.
6. **안내서** — `docs/guides/slack-keeper-app.ko.md` 에 손님 절을 더한다.

## 6. 잴 것

시험 워크스페이스에서 새 릴리스로 잰다.

- 손님 DM 한 번 → 답이 온다. Keeper 의 세션 파일은 그 전후로 바이트가 같다.
- 같은 스레드에서 손님이 세 번 → 셋째 답이 첫째 질문을 안다.
- 다른 스레드 → 첫 질문을 모른다.
- 허락 취소 뒤 큐에 있던 손님 메시지 → 턴이 멈춘다.
- 빌린 런타임으로 도는 개인 Keeper → 손님은 「지금은 답할 수 없습니다」를 받는다.
- 운영 Keeper 에 도구 하나만 고름 → 턴 기록의 도구 목록이 그 하나다. 기억 꺼짐 → 턴 기록에 기억 불러오기가 없다.

## 7. 운영자가 할 일

- 손님 대화를 지우려면 `runtime.toml` 에 `[slack_guests] conversation_idle_days` 를 적는다.
- 그 밖에는 없다. 새 기록 종류와 새 사건이라 fresh state 는 필요 없다.

## 8. 열린 질문

- **Slack 스레드 읽기**: 손님이 주인이 시작한 스레드에 끼어들면 손님 대화는 그 앞 내용을 모른다. 손님 대화의 첫 턴에만 스레드 글을 한 번 읽어 넣는 방식을 나중에 더할 수 있다. 앱에 `channels:history`·`im:history` 권한이 있어야 한다.
- **설정을 되돌린 로그**: 로그를 예전으로 되돌리면 예전 손님 설정(더 넓은 도구 목록)이 돌아온다. 설정을 좁힐 때도 revoke intent 를 써야 하는지 정해야 한다.
- **Keeper 기록 지우기**: 주인이 Keeper 대화 기록을 지울 때 손님 대화도 같이 지울지.
