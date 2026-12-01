---
rfc: "discord-member-roster-and-person-link"
title: "구성원 명부는 Discord 에 묻고, 인물은 운영자가 확인한 계정 연결로만 만든다"
status: Draft
created: 2026-12-01
updated: 2026-12-01
author: claude
supersedes: []
superseded_by: null
related: []
---

# 구성원 명부는 Discord 에 묻고, 인물은 운영자가 확인한 계정 연결로만 만든다

- [커넥터 인물 기억과 관계 그래프](../design/connector-person-memory-and-graph.md) 가 "인물"을 "운영자가 검증한 계정 연결이 있을 때 부여하는 지속적인 내부 ID"라고 정했어요. 이 문서는 그 연결 기록의 계약과, 서버 구성원 명부를 어떻게 다룰지를 정해요.
- 코드 근거는 main 기준이에요. 서버는 띄우지 않았어요.

## 읽기 전에 — 말의 뜻

| 말 | 뜻 |
|---|---|
| 계정 | 커넥터가 확인해 준 사용자 하나. 지금 타입은 `Connector_account_ref` 이고 Discord 사용자만 만들 수 있어요 |
| 인물 | 운영자가 "같은 사람"이라고 확인한 계정들을 묶는 내부 ID |
| 명부 | 어느 Discord 서버에 누가 있고 어떤 역할을 가졌는지 적은 목록 |

## 1. 지금 MASC 가 사람에 대해 아는 것

| 무엇 | 어디에 남나 | 한계 |
|---|---|---|
| 사용자 ID → 이름 | `Keeper_connector_names` 의 `Person` 범위. 파일에 남고, 지우는 API 가 없어요 | 서버 구분과 서버별 별명이 없어요. 이름은 `global_name`, 없으면 `username` 이에요. 나간 사람도 그대로 남아요 |
| 서버·역할 이름 | 같은 저장소의 `Server`·`Role` 범위 | 역할 이름만 있고, 누가 그 역할인지는 없어요 |
| 지금의 가입 상태·역할 | 저장하지 않아요. `keeper_surface_read` 의 `member`·`members` 가 그때 Discord 에 물어요 | `members` 목록은 `GUILD_MEMBERS` privileged intent 가 있어야 해요. 검색어를 준 `members` 와 `member` 하나 조회에는 그 조건이 없어요 |
| 발화자 계정 | 관측 기록의 `account_proof`, 개인 기억의 `Connector_memory_scope`(계정 + 서버 + 채널) | 개인 기억은 근거가 난 그 대화에서만 회상해요 |
| 인물·계정 연결 | 코드가 없어요 | — |

`Person` 이름이 들어오는 길은 셋이에요(`lib/server/server_discord_in_process_gateway.ml`).

1. 받은 메시지의 발화자
2. bound channel 의 최근 메시지 100개를 쓴 계정. bot 과 webhook 작성자도 들어가요.
3. **서버 구성원 목록 전체.** gateway 가 READY 를 받았을 때와 bind 에 성공했을 때, 접속한 서버마다 구성원 목록을 끝 페이지까지 받아 전원의 이름을 써요. 목록 조회가 성공하는 설치에서는 한 번도 말하지 않은 구성원의 이름도 디스크에 남아요.

gateway 는 `Guilds`, `Guild_messages`, `Message_content`, 반응 두 가지, `Direct_messages` intent 를 요청해요. `GUILD_MEMBERS` 는 요청하지 않아서 들어오고 나가는 이벤트를 받지 않아요.

## 2. 명부: 가입 상태와 역할은 저장하지 않는다

**제안:** 지금 구성원과 역할은 지금처럼 Discord 에 물어요. 가입 상태와 역할을 담는 저장소를 만들지 않고, gateway 에 `GUILD_MEMBERS` 를 더하지 않아요. 1절의 이름 저장은 이 제안이 바꾸지 않아요. 그대로 둘지는 6절에서 정해요.

가입 상태와 역할을 저장하면 다음 것을 새로 떠안아요.

- **두 번째 권위:** 원본은 Discord 예요. 복사본을 맞추는 길은 둘이에요.
  - gateway 이벤트로 맞추면, 하나만 놓쳐도 틀리고 틀린 것을 알 방법이 없어요. Discord 문서는 resume 이 놓친 이벤트를 다시 보낸다고만 말하고, resume 이 실패했을 때 구성원 상태를 어떻게 맞추는지는 말하지 않아요.
  - 지금 있는 REST 전체 목록으로 맞추면 대조할 수는 있어요. 하지만 목록을 받는 때가 READY 와 bind 뿐이라, 저장한 역할은 그 사이에 낡아요. 더 자주 받으면 Discord 호출 한도를 더 써요.
- **privileged intent:** 들어옴·변경·나감 이벤트(`GUILD_MEMBER_ADD`·`UPDATE`·`REMOVE`)는 `GUILD_MEMBERS` 에서만 와요. 개발자 포털에서 켜야 해요. 앱을 볼 수 있는 사용자가 1만 명을 넘으면 심사가 필요하고, 100개 이상 서버용으로 검증한 앱은 승인도 필요해요. 켜지 않은 intent 를 gateway 에 요청하면 4014 로 연결이 닫혀서, 지금 되는 메시지 수신까지 멈춰요.
- **나간 사람의 기록:** 서버를 떠난 사람의 역할·가입일까지 보관할지, 언제 지울지를 정해야 해요.

대신 못 하는 것이 있어요. "그 사람이 언제 나갔나", "지난주에 누가 그 역할이었나"는 답할 수 없어요.

**다시 여는 조건:** 아래 중 하나가 이슈로 올라오면 명부를 다시 검토해요.

- 운영자나 Keeper 가 과거 시점의 가입·역할을 물었고, 지금 조회로는 답할 수 없었던 일
- `member`·`members` 조회가 Discord 의 rate limit 때문에 실제 턴에서 실패한 일. 이 실패는 `discord_surface_read failed` 로그로 남아요.

출처(2026-12-01 확인): [Gateway intents](https://docs.discord.com/developers/events/gateway), [Guild Member](https://docs.discord.com/developers/resources/guild). 확신: intent·심사 조건·4014 는 High(원문 문장 확인). `GUILD_MEMBER_REMOVE` 의 필드가 `guild_id`·`user` 뿐이라는 것은 Medium(요약으로만 확인).

## 3. 인물: 운영자가 확인한 계정 연결로만 만든다

### 3.1 지금 만들 이유가 작다

`Connector_account_ref` 를 만들 수 있는 커넥터는 Discord 하나예요. 그래서 지금 연결할 수 있는 경우는 "한 사람이 Discord 계정을 두 개 쓸 때"뿐이에요. Slack 과 Discord 의 같은 사람을 잇는 일은 Slack 계정 근거가 먼저 있어야 해요. 연결 기록을 읽는 곳(Graph Add-on, 계정을 묶어 보는 화면)도 아직 없어요.

**제안:** 이 계약은 지금 정해 두고, 코드는 첫 소비자와 같은 stack 에서 만들어요. 읽는 곳이 없는 연결 기록은 만들지 않아요.

### 3.2 기록

인물은 계정 연결 사건의 append-only 기록에서 나와요. 워크스페이스마다 파일 하나를 그 워크스페이스의 `.masc/` 아래에 두고, MASC 워크스페이스 경계를 넘지 않아요.

```ocaml
(* [evidence] 는 이 워크스페이스에서 그 계정이 확인된 기록 하나를 가리켜요:
   [account_proof] 가 있는 관측 행이나 개인 fact *)
type evidenced_account =
  { account : Connector_account_ref.t
  ; evidence : Source_record.t
  }

type link_event =
  | Person_created of
      { person_id : Person_id.t
      ; first : evidenced_account
      ; second : evidenced_account
      ; approved_by : string
      ; reason : string  (* 두 계정이 같은 사람이라고 판단한 근거 *)
      ; at : float
      }
  | Account_linked of
      { person_id : Person_id.t
      ; added : evidenced_account
      ; compared_with : Connector_account_ref.t  (* 이미 그 인물에 속한 계정 *)
      ; approved_by : string
      ; reason : string
      ; at : float
      }
  | Account_unlinked of
      { person_id : Person_id.t
      ; account : Connector_account_ref.t
      ; revoked_by : string
      ; at : float
      }
  | Links_reset of
      { reset_by : string
      ; preserved_as : string  (* 옮겨 둔 이전 파일 *)
      ; at : float
      }
```

지금의 연결은 파일 순서대로 사건을 접은 결과예요. 파생한 목록은 따로 저장하지 않아요. 줄마다 지금 상태에서 아래 조건이 맞아야 해요.

| 줄 | 필요한 조건 |
|---|---|
| `Person_created` | `person_id` 가 기록에 나온 적이 없고, 두 계정이 서로 다르며 둘 다 어느 인물에도 속하지 않아요 |
| `Account_linked` | `compared_with` 가 지금 `person_id` 에 속해 있고, 더하는 계정은 어느 인물에도 속하지 않아요 |
| `Account_unlinked` | 그 계정이 지금 `person_id` 에 속해 있어요 |
| `Links_reset` | 파일의 첫 줄이에요 |

- **승인 하나가 줄 하나예요.** "이 두 계정은 같은 사람"이라는 승인이 중간에 실패해서 계정 하나짜리 인물을 남기는 일이 없어요.
- **계정마다 근거 기록이 있어야 해요.** 서버는 승인할 때 그 기록을 읽어 계정이 같은지 확인해요. 채널 ID, webhook ID, 오타는 근거 기록이 없어서 거절돼요. 근거 기록이 나중에 철회돼도 연결은 그대로이고, 풀지는 운영자가 정해요.
- **`Person_id` 는 서버가 만들어요.** 요청은 새 ID 를 정할 수 없고, 모르는 ID 를 보내면 거절해요. 연결을 풀어도 ID 는 기록에 남아요. 속한 계정이 하나도 없는 인물에는 다시 더할 수 없어요. 비교할 계정(`compared_with`)이 없어서예요.
- **이미 연결된 계정은 거절해요.** 거절 응답에 그 계정이 지금 속한 인물 ID 를 담아요. 응답을 못 받고 다시 보낸 요청도 이 거절로 결과를 알아요.
- **옮기기는 풀고 다시 연결하는 두 번이에요.** 원자적이지 않고, 그 사이에는 계정이 어느 인물에도 속하지 않아요. 두 인물을 합치는 기능은 없어요.
- **하나를 풀어도 남은 계정은 묶인 채예요.** `compared_with` 로 쓰였던 계정을 풀어도 같아요. 풀기 응답은 남은 계정을 보여 줘서 운영자가 더 풀지 정해요.

### 3.3 쓰기와 읽기

**누가 쓰나**

- 쓰는 곳은 서버 하나이고, 요청은 운영자 HTTP 로만 받아요. 권한은 개인 기억 조회·철회와 같은 `CanAdmin` 이에요.
- POST 는 `expected_workspace` 전제를 요구해요. 화면을 연 뒤 서버가 다른 워크스페이스로 다시 떠도, 그쪽에는 적히지 않아요.
- `approved_by`·`revoked_by`·`reset_by` 는 인증된 actor 에서 가져와요. 요청 본문의 값은 받지 않아요. 본문에서 받는 자유 글은 `reason` 뿐이에요.
- Keeper 도구와 Librarian 에는 쓰는 길이 없어요. "두 계정이 같은 사람 같다"는 판단은 운영자에게 말할 수는 있어도 기록이 되지 않아요.
- 이름·별명이 같거나, 두 계정이 같은 말을 했다는 이유로 자동 연결하지 않아요.

**동시에 온 요청**

- 서버가 하나여도 HTTP 요청 둘은 겹쳐요. 한 계정을 서로 다른 인물에 연결하는 두 요청이 둘 다 "아직 연결 안 됨"을 확인할 수 있어요.
- 그래서 지금 상태로 검증하는 일과 append 는 writer 하나의 구간에서 해요. 파일 끝이 검증할 때 읽은 위치와 같을 때만 써요(`Fs_compat.append_private_jsonl_durable_locked_at_end_offset_result`). 비슷한 선례는 `lib/auth/authz_jsonl_file.mli` 예요. 디스크에 확정한 뒤에만 성공을 답해요.

**읽기는 닫힌 채로 실패해요**

- 마지막 개행 뒤의 바이트는 줄이 아니에요. 쓰다가 죽은 append 이고, 성공을 답한 적이 없어요. 다음 append 가 잘라내요.
- 끝까지 쓴 줄 가운데 하나라도 아래에 해당하면 연결 전체가 "읽을 수 없음"이에요. 접기는 상태와 사건의 모든 조합을 적은 `Result` 예요.
  - 해석할 수 없는 줄이나 모르는 사건 종류
  - 모르는 계정 종류·버전. `Connector_account_ref.of_json` 이 `Ok None` 을 돌려주는 경우도 여기예요.
  - 위 표의 조건을 어긴 줄
- 관측 기록은 모르는 계정 버전을 건너뛰고 읽어요. 여기서는 그럴 수 없어요. `Account_unlinked` 한 줄을 건너뛰면 철회한 연결이 되살아나요.
- "읽을 수 없음"인 동안에는 연결을 하나도 보여 주지 않고, 연결과 풀기를 받지 않아요(헌법 `authoritative_read_only`). 새 버전이 새 계정 종류를 적은 파일을 옛 바이너리가 읽는 경우도 같아요.
- **나오는 길은 운영자의 초기화 하나예요.** 지금 파일을 통째로 옮겨 보존하고, `Links_reset` 한 줄로 새 파일을 시작해요. 읽지 못한 내용은 아무 근거로도 쓰지 않아요. 초기화는 모든 연결을 없애는 쪽이라 철회한 연결이 되살아나지 않아요.
- 파일에서 줄을 손으로 지우는 복구는 하지 않아요. 지운 줄이 `Account_unlinked` 였으면 연결이 되살아나요.

### 3.4 보여 주는 범위와 연결이 바꾸지 않는 것

**연결 자체가 새 정보예요.** 보이는 기록의 집합이 같아도 "A 와 B 는 같은 사람"은 새로 알게 되는 사실이에요.

- 연결을 관리하는 화면은 `CanAdmin` 만 봐요.
- 첫 소비자는 보는 쪽이 두 계정의 기록을 모두 읽을 수 있을 때만 둘을 묶어요. 한쪽만 읽을 수 있으면 계정 하나로 보여 주고, 다른 계정의 ID 와 인물 ID 를 내보내지 않아요.
- `reason`, `approved_by`, 근거 기록의 좌표는 Graph 입력에 넣지 않아요.
- 인물 묶음은 Keeper 입력에 넣지 않아요. 첫 소비자의 출력이 다른 Lane 의 입력이 될 수 있다면, 그 경로로도 묶음이 나가지 않아야 해요.

**바꾸지 않는 것**

- **읽기 권한:** 연결해도 누구의 읽기 범위도 넓어지지 않아요.
- **기억 범위:** 개인 기억은 지금처럼 근거가 난 대화에서만 회상해요. 연결했다고 다른 계정이나 다른 방의 기억이 개인화 입력에 들어가지 않아요.
- **동작:** 연결은 턴을 깨우거나, 막거나, 라우팅을 바꾸지 않아요.

**연결 revision**

- 연결 revision 은 접는 데 쓴 바이트(마지막 개행까지)의 SHA-256 이에요.
- 연결을 써서 만든 결과는 Memory 의 `snapshot_revision` 과 연결 revision 을 함께 key 로 써요. 어느 하나가 달라지면 그 결과를 재사용하지 않아요. 연결을 풀어도 `snapshot_revision` 은 그대로라서, 연결 revision 이 없으면 풀기 전 결과를 계속 쓰게 돼요.
- 연결이 "읽을 수 없음"이면, 연결을 써서 만든 이전 결과도 보여 주지 않아요.

## 4. 하지 않는 것

- 가입 상태·역할 저장소와 `GUILD_MEMBERS` gateway intent
- 이름·별명·말투로 하는 자동 연결
- 두 인물 합치기
- 역할이나 인물에 따라 Keeper 의 행동을 막거나 유도하는 규칙
- 연결을 근거로 한 기억 범위 확장(필요해지면 따로 제안해요)

## 5. 구현할 때의 순서와 확인

첫 소비자를 정한 뒤에 같은 stack 으로 만들어요.

| 층 | 내용 | 확인 |
|---|---|---|
| 1 | 사건 기록과 접기, writer | 3.2 표의 조건마다, 어긴 줄이 있으면 전체 읽기가 실패해요. 깨진 `Account_unlinked` 줄과 모르는 계정 버전도 전체 실패예요. 마지막 개행 뒤의 바이트는 읽지 않아요. 같은 계정을 동시에 연결하는 두 요청 중 하나만 성공해요 |
| 2 | 운영자 API(`CanAdmin`) | 권한 없는 요청을 거절해요. 근거 기록이 없는 ID(채널·webhook·오타)를 거절해요. 이미 연결된 계정은 거절하고 인물 ID 를 알려 줘요. 다른 워크스페이스를 전제한 POST 는 아무것도 쓰지 않아요. actor 는 인증된 값이에요. 초기화는 이전 파일을 남겨요 |
| 3 | 첫 소비자 | 연결 전후에 보이는 기록의 집합은 같고 묶음만 달라져요. 한 계정의 방만 읽을 수 있으면 다른 계정 ID 와 인물 ID 가 보이지 않아요. 연결을 풀면 revision 이 바뀌어 이전 결과를 재사용하지 않아요 |

## 6. 사람이 정할 것

1. 첫 소비자를 무엇으로 할까요? 읽기 전용 Graph Add-on(설계 문서 3단계)과, Dashboard·TUI 의 계정별 개인 기억을 인물로 묶어 보는 화면이 후보예요.
2. Discord 계정 두 개를 묶는 용도만으로도 만들까요, 아니면 Slack 계정 근거를 먼저 만들까요? 이 문서는 뒤쪽을 권해요.
3. 구성원 전원의 이름을 저장하는 지금 동작(1절 3번)을 그대로 둘까요? 지금은 서버를 떠난 사람의 이름도 계속 남고, 지우는 길이 없어요. 이 문서는 이 결정을 하지 않아요. 지우기로 하면 언제 지울지(구성원 목록에서 빠졌을 때, 운영자가 요청했을 때)를 따로 정해야 해요.
