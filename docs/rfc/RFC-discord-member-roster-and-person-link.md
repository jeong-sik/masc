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
| 사용자 ID → 이름 | `Keeper_connector_names` 의 `Person` 범위(파일, 재시작 뒤에도 남음) | 서버 구분이 없어요. 받은 메시지와 서버 구성원 목록 어느 쪽에서도 `global_name`(없으면 `username`)만 담고, 서버별 별명은 담지 않아요. 나간 사람도 그대로 남아요 |
| 서버·역할 이름 | 같은 저장소의 `Server`·`Role` 범위 | 역할 이름만 있고, 누가 그 역할인지는 없어요 |
| 지금 구성원·역할 | 저장하지 않아요. `keeper_surface_read` 의 `member`·`members` 가 그때 Discord 에 물어요 | `members` 목록은 `GUILD_MEMBERS` privileged intent 가 있어야 해요. 검색어를 준 `members` 와 `member` 하나 조회에는 그 조건이 없어요 |
| 발화자 계정 | 관측 기록의 `account_proof`, 개인 기억의 `Connector_memory_scope`(계정 + 서버 + 채널) | 개인 기억은 근거가 난 그 대화에서만 회상해요 |
| 인물·계정 연결 | 코드가 없어요 | — |

gateway 는 `Guilds`, `Guild_messages`, `Message_content`, 반응 두 가지, `Direct_messages` intent 를 요청해요. `GUILD_MEMBERS` 는 요청하지 않아서 들어오고 나가는 이벤트를 받지 않아요.

## 2. 명부: 저장하지 않는다

**제안:** 지금 구성원과 역할은 지금처럼 Discord 에 물어요. MASC 는 명부 저장소를 만들지 않고, gateway 에 `GUILD_MEMBERS` 를 더하지 않아요. MASC 가 저장하는 것은 직접 본 것(이름, 발언한 계정)이에요.

명부를 저장하면 다음 것을 새로 떠안아요.

- **두 번째 권위:** 구성원과 역할의 원본은 Discord 예요. 복사본은 이벤트를 하나만 놓쳐도 틀리고, 틀린 것을 알 방법이 없어요. Discord 문서는 resume 이 놓친 이벤트를 다시 보낸다고만 말하고, resume 이 실패했을 때 구성원 상태를 어떻게 맞추는지는 말하지 않아요.
- **privileged intent:** 들어옴·변경·나감 이벤트(`GUILD_MEMBER_ADD`·`UPDATE`·`REMOVE`)는 `GUILD_MEMBERS` 에서만 와요. 개발자 포털에서 켜야 해요. 앱을 볼 수 있는 사용자가 1만 명을 넘으면 심사가 필요하고, 100개 이상 서버용으로 검증한 앱은 승인도 필요해요. 켜지 않은 intent 를 요청하면 gateway 가 4014 로 연결을 닫아서, 지금 되는 메시지 수신까지 멈춰요.
- **나간 사람의 기록:** 서버를 떠난 사람의 역할·가입일을 계속 보관할지, 언제 지울지를 정해야 해요.

대신 못 하는 것이 있어요. "그 사람이 언제 나갔나", "지난주에 누가 그 역할이었나"는 답할 수 없어요.

**다시 여는 조건:** 아래 중 하나가 실제로 일어나면 명부를 다시 검토해요.

- 운영자나 Keeper 가 과거 시점의 가입·역할을 물었고, 지금 조회로는 답할 수 없었던 일이 기록에 남았을 때
- `member`·`members` 조회가 Discord 의 rate limit 때문에 실제 턴에서 실패한 것이 로그에 남았을 때

출처(2026-12-01 확인): [Gateway intents](https://docs.discord.com/developers/events/gateway), [Guild Member](https://docs.discord.com/developers/resources/guild). 확신: intent·심사 조건·4014 는 High(원문 문장 확인). `GUILD_MEMBER_REMOVE` 의 필드가 `guild_id`·`user` 뿐이라는 것은 Medium(요약으로만 확인).

## 3. 인물: 운영자가 확인한 계정 연결로만 만든다

### 3.1 지금 만들 이유가 작다

`Connector_account_ref` 를 만들 수 있는 커넥터는 Discord 하나예요. 그래서 지금 연결할 수 있는 경우는 "한 사람이 Discord 계정을 두 개 쓸 때"뿐이에요. Slack 과 Discord 의 같은 사람을 잇는 일은 Slack 계정 근거가 먼저 있어야 해요. 연결 기록을 읽는 곳(Graph Add-on, 계정을 묶어 보는 화면)도 아직 없어요.

**제안:** 이 계약은 지금 정해 두고, 코드는 첫 소비자와 같은 stack 에서 만들어요. 읽는 곳이 없는 연결 기록은 만들지 않아요.

### 3.2 기록

인물은 계정 연결 사건의 append-only 기록에서 나와요.

```ocaml
type link_event =
  | Account_linked of
      { person_id : Person_id.t
      ; account : Connector_account_ref.t
      ; approved_by : string  (* 승인한 운영자 *)
      ; reason : string       (* 같은 사람이라고 판단한 근거 *)
      ; at : float
      }
  | Account_unlinked of
      { person_id : Person_id.t
      ; account : Connector_account_ref.t
      ; revoked_by : string
      ; at : float
      }
```

- 지금의 연결은 파일 순서대로 사건을 접은 결과예요. 파생한 목록은 따로 저장하지 않아요.
- `Person_id` 는 첫 연결을 승인할 때 새로 만들고, 다시 쓰지 않아요. 연결이 모두 풀려도 ID 는 남아요.
- 계정 하나는 한 번에 인물 하나에만 속해요. 이미 연결된 계정을 다른 인물에 연결하면 거절해요. 옮기려면 먼저 풀어요.
- 그 인물에 연결돼 있지 않은 계정을 풀라는 요청은 거절해요.
- **읽기는 닫힌 채로 실패해요.** 모르는 사건 종류, 해석할 수 없는 계정 참조, 깨진 줄이 하나라도 있으면 연결 전체를 "읽을 수 없음"으로 돌려요. 관측 기록은 모르는 계정 버전을 건너뛰고 읽지만, 여기서 `Account_unlinked` 한 줄을 건너뛰면 철회한 연결이 되살아나요.
- 워크스페이스마다 따로 두고, MASC 워크스페이스 경계를 넘지 않아요.

### 3.3 누가 쓰나

- 쓰는 곳은 서버 하나이고, 요청은 운영자 HTTP 로만 받아요. 권한은 개인 기억 조회·철회와 같은 `CanAdmin` 이에요.
- Keeper 도구와 Librarian 에는 쓰는 길이 없어요. "두 계정이 같은 사람 같다"는 판단은 운영자에게 말할 수는 있어도 기록이 되지 않아요.
- 이름·별명이 같거나, 두 계정이 같은 말을 했다는 이유로 자동 연결하지 않아요.

### 3.4 연결이 바꾸지 않는 것

- **읽기 권한:** 연결해도 누구의 읽기 범위도 넓어지지 않아요. 볼 수 있는 기록을 인물로 묶어 보여 줄 뿐이에요.
- **기억 범위:** 개인 기억은 지금처럼 근거가 난 대화에서만 회상해요. 연결했다고 다른 계정이나 다른 방의 기억이 개인화 입력에 들어가지 않아요.
- **동작:** 연결은 턴을 깨우거나, 막거나, 라우팅을 바꾸지 않아요.

연결을 풀면 다음 읽기부터 반영돼요. 이미 만든 Graph 결과는 설계 문서대로 스냅샷 리비전에 묶여 있어서, 바뀐 리비전에 다시 쓰지 않아요.

## 4. 하지 않는 것

- 명부 저장소와 `GUILD_MEMBERS` gateway intent
- 이름·별명·말투로 하는 자동 연결
- 역할이나 인물에 따라 Keeper 의 행동을 막거나 유도하는 규칙
- 연결을 근거로 한 기억 범위 확장(필요해지면 따로 제안해요)

## 5. 구현할 때의 순서와 확인

첫 소비자를 정한 뒤에 같은 stack 으로 만들어요.

| 층 | 내용 | 확인 |
|---|---|---|
| 1 | 사건 기록과 접기 | 위 3.2 의 규칙마다 시험. 깨진 `Account_unlinked` 줄이 있으면 전체 읽기가 실패하는지 |
| 2 | 운영자 API(`CanAdmin`) | 권한 없는 요청 거절, 이미 연결된 계정 거절, 다른 워크스페이스의 기록이 보이지 않는지 |
| 3 | 첫 소비자 | 연결 전후에 보이는 기록의 집합이 같고 묶음만 달라지는지 |

## 6. 사람이 정할 것

1. 첫 소비자를 무엇으로 할까요? 읽기 전용 Graph Add-on(설계 문서 3단계)과, Dashboard·TUI 의 계정별 개인 기억을 인물로 묶어 보는 화면이 후보예요.
2. Discord 계정 두 개를 묶는 용도만으로도 만들까요, 아니면 Slack 계정 근거를 먼저 만들까요? 이 문서는 뒤쪽을 권해요.
