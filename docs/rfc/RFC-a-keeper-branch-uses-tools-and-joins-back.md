---
rfc: "a-keeper-branch-uses-tools-and-joins-back"
title: "A Keeper branch uses tools and joins back"
status: Draft
created: 2026-12-18
updated: 2026-12-20
author: vincent + claude
supersedes: []
superseded_by: null
related: ["librarian-call-only-proposes-and-one-writer-per-keeper-commits-in-one-line", "a-keeper-uses-slack-to-the-full"]
---

# RFC a-keeper-branch-uses-tools-and-joins-back: Keeper 의 갈래가 도구를 쓰고 돌아와 합쳐져요

## 0. 요약

Keeper 가 긴 턴을 도는 동안 온 메시지는 그 턴이 끝날 때까지 기다려요.
지금 fork 는 도구 없이 한 번 답하는 갈래예요.
그래서 도구가 필요한 메시지와 DM 은 본래 턴으로 넘어가요.

이 RFC 는 갈래가 도구를 쓰게 해요. 설계는 상태 기계 셋이에요.

- **갈래 기계**: 갈래 하나의 상태예요. 효과를 여러 번 내고, 멈춤 요청을 잊지 않아요.
- **점유 중재 기계**: Keeper 하나의 자원 점유 표예요. 갈래는 거절받고, 본래 턴만 기다려요.
- **합류 기계**: 끝난 갈래의 결과를 한 곳에 써요. 턴 기록에 붙이거나, 원래 메시지를 본래 턴에 넘기거나, 부모 Keeper 의 사건 큐에 넣어요.

엉키지 않게 세 가지를 지켜요.

- 상태마다 쓰는 기계는 하나예요. 갈래 행은 갈래 기계만, 점유 표는 중재 기계만 써요. 갈래의 결과를 턴 기록에 남기는 것은 합류뿐이에요.
- 두 기계의 상태를 같이 바꾸는 사건은 §2.5 표에 적은 것뿐이에요. 그 사건은 한 트랜잭션이에요.
- 기계마다 `상태 × 사건` 칸을 모두 적어요. 와일드카드 칸은 없어요.

지금 성질은 그대로 지켜요.
Keeper 의 턴 기록은 본래 턴과 합류만 써요. 갈래는 직접 쓰지 않아요.
런타임은 같은 효과를 두 번 내지 않아요.
기억은 Keeper 마다 하나인 쓰는 쪽이 받은 순서대로 반영해요.

이 기계들을 Rocq 로 먼저 증명해요. 런타임은 추출한 OCaml 결정 함수를 불러요.
증명이 다루지 못하는 범위는 §4 에 적어요.

## 1. 일어난 일

| 확인한 것 | 값 | 근거 |
|---|---|---|
| 바쁜 Keeper 에게 보낸 한 줄 DM 이 처리되기까지 | 47분(12-18 16:44 접수, 17:31 처리). 그사이 Keeper 는 브라우저와 문서 작업 턴을 돌았어요 | 운영 Keeper 한 명의 `masc_keeper_delegate_status`(저장소 밖 운영 기록) |
| 지금 fork 가 받는 것 | 도구와 세션 기록 없이, 같은 방의 앞선 말과 지시만 받아요 | `docs/guides/KEEPER-FORKS.ko.md` 23행, 82~83행 |
| 도구가 필요한 메시지 | 본래 턴으로 넘겨요 | 같은 문서 84행 |
| DM | 일반 경로로 가요 | 같은 문서 91행 |
| 지금 증명의 전제 | "A Keeper has one author of its history. A fork can only return an immutable pocket. A scoped fork may also offer one decision to the authority that issued its event. That authority still owns the effect." | `proofs/keeper_fork/KeeperForkLaws.v` 1~3행 |
| 갈래 하나가 내는 효과 | Scoped 갈래만, 많아야 하나예요. Private 갈래는 효과를 내지 않아요 | 같은 파일 217행 `step`, 230행 |
| 효과 의도 전에 쓰는 쪽이 사라지면 | 모델을 다시 돌려요(`Running` 에서 `Recover` 면 `Waiting`). 의도 뒤면 `Uncertain` 으로 끝나요 | 같은 파일 295행 `exited_writer` |
| 방 순서 규칙(`RoomOrder`)이 지키는 것 | 같은 방의 턴이 *시작*할지예요. 대상 방이 없으면 늘 시작해요. 이미 도는 턴의 도구 효과는 다루지 않아요 | 같은 파일 1537~1542행 `may_claim_turn` |
| 방 키가 있는 대화 | Slack 스레드와 Discord 채널뿐이에요. Slack DM 과 스레드 없는 글은 방이 없어요 | `lib/keeper/keeper_fork_order.ml` 6~17행 `room` |
| 도구가 입력마다 밝히는 효과 | `Read_only` 또는 `Effect_possible`. 밝히지 않으면 `Effect_possible` 이에요 | `packages/agent_core/lib/base/tool.mli` 51~56행 |
| 자원 범위의 충돌 | 둘 다 `Read` 가 아니고, 식별자가 같거나 한쪽이 다른 쪽의 조상일 때만 충돌이에요 | `packages/agent_core/lib/base/tool_contract.ml` 21~27행 |
| 자원 범위를 실제로 밝히는 도구 | 파일 수정과 파일 쓰기뿐이에요. 대상 파일이 없거나 출처가 맞지 않으면 그 호출은 범위가 없어요 | `lib/keeper/keeper_tools_agent_core_bundle.ml` 609~671행. `scoped_call` 생산처는 이곳 하나예요 |
| 기억 쓰기 도구의 효과 | `Effect_possible`, 범위 없음 | `lib/keeper/keeper_tool_descriptor.ml` 2099행이 `write_in_process_policy` 를 써요. 그 정책은 1232~1233행에서 `readonly:false` 예요. bundle 510~513행이 이를 `Effect_possible` 로 바꿔요. 범위는 위 줄대로 파일 도구에만 있어요 |
| 기억을 반영하는 쪽 | Keeper 마다 fiber 하나가 `<keeper>.memory.lock` 을 쥐고 받은 순서대로 커밋해요 | `lib/librarian/librarian_writer.mli` 1~9행 |
| 합류의 쓰는 순서 | 바깥 쓰기를 먼저 하고 `Ready → Joined` 를 나중에 써요. 바깥 쓰기는 턴 기록 두 줄(사용자 메시지와 결과), 원래 메시지 넘김, 부모 Keeper 의 사건 큐 넣기 중 하나예요. 같은 쓰기를 다시 하면 도착지가 같은 키를 찾아요 | `lib/keeper_fork/keeper_fork_runner.ml` 386행 `deliver`, `lib/keeper/keeper_fork_service.ml` 44~94행, `lib/keeper/keeper_fork_transcript.ml` 84~97행 |
| 옛 lifetime 의 결과 | runner 는 옛 lifetime 의 `Ready` 행을 보내지 않아요. 그 행은 `Ready` 에 남아요. 보내던 중에 바뀌면 턴 기록과 부모 큐는 잠금 안에서 주인을 다시 보고 거절해요 | `keeper_fork_runner.ml` 311행 `current`, 387행, 628~630행. `keeper_fork_transcript.ml` 109~114행, `keeper_fork_service.ml` 50~61행 |
| 원래 메시지 넘김의 주인 | 넘김은 쓰는 때의 주인을 registry 가 골라요. 주인을 다시 확인하지 않아요 | `keeper_fork_service.ml` 76~86행, `keeper_owner_registry.ml` 1295~1297행이 1098~1109행의 `get` 을 불러요 |

갈래에 도구를 주지 못한 이유는 셋이에요.

- 증명이 갈래마다 효과 하나만 다뤄요. 도구를 쓰면 효과가 여러 번 나요.
  효과를 낸 뒤 쓰는 쪽이 사라지면 모델을 다시 돌릴 수 없어요. 다시 돌린 모델은 다른 효과를 낼 수 있어요.
- 갈래와 본래 턴이 같은 자원을 동시에 만질 때의 규칙이 없어요.
  방 순서 규칙은 턴의 시작만 보고, 도는 중인 턴의 효과는 보지 않아요.
- DM 과 스레드 없는 글에는 방 키가 없어요. 그래서 같은 방의 순서를 지킬 근거가 없어요.

## 2. 제안

### 2.1 기계와 쓰는 곳

| 상태 | 쓰는 기계 | 저장 위치 |
|---|---|---|
| 갈래 행(단계, 효과 일지) | 갈래 기계 | fork 저장소(SQLite) |
| 점유 표(누가 무엇을 쥐었나, 본래 턴의 기다림, 지금 lifetime `cur`) | 점유 중재 기계 | 같은 SQLite |
| Keeper 의 턴 기록 | 본래 턴. 갈래의 결과는 합류만 써요 | 지금 위치 그대로 |
| 기억 | Librarian 의 쓰는 쪽(지금 그대로) | 지금 위치 그대로 |

- 갈래는 갈라지는 순간의 Keeper 머리 전체를 받아요. 지시, 기억 리비전, 최근 대화 기록과 체크포인트예요. 그 리비전을 `basis` 로 적어요.
- 도구는 본래 턴과 같은 목록을 받아요. 들어가는지는 호출마다 점유 중재 기계가 정해요.
- `Read_only` 호출은 효과가 아니에요. 어느 기계의 상태도 바꾸지 않고 갈래의 대화에만 남아요.
- 갈래가 갈래를 만들지는 않아요.
- 같은 방의 시작 순서는 지금 증명(`pick`, `RoomOrder`)을 그대로 써요. 동시 실행 수는 RFC a-fork-is-admitted-from-facts 를 따라 runtime 실행 한도가 정해요.

### 2.2 갈래 기계

상태는 여덟 개예요. `j` 는 영수증까지 받은 효과 목록이고, `e` 는 지금 나가 있는 효과예요.

| 상태 | 뜻 |
|---|---|
| `A` Awaiting_snapshot | 외부 초대의 원본을 기다려요(지금과 같아요) |
| `W` Waiting | 같은 키(방·대화·순서)의 앞선 갈래가 끝나길, 또는 Keeper 가 다시 활성이 되길 기다려요. 효과도 점유도 없어요 |
| `R j` Running | 모델이 생각하는 중이에요 |
| `X j e` Acting | 효과 `e` 의 의도를 저장했고, 도구가 실행 중이에요 |
| `D j e` Draining | `X` 에서 멈춤 요청을 받았어요. `e` 의 영수증을 기다린 뒤 끝나요 |
| `S j` Stopping | `R` 에서 멈춤 요청을 받았어요. 모델 fiber 가 끝나길 기다려요 |
| `Y o` Ready | 결과가 정해졌어요. 점유는 없어요 |
| `J o` Joined | 도착지가 받았어요(턴 기록, 넘김, 부모 큐 중 하나) |

결과 `o` 는 `Answered d j`, `Handed_back j`, `Failed p j`, `Cancelled j`, `Interrupted p j` 중 하나예요.
효과 영수증은 확인됨(`✓`), 반영 안 됨(`✗`), 모름(`?`) 중 하나예요.

칸 표기: 다음 상태를 적어요. `=` 는 받아들이되 상태가 그대로예요. `—` 는 거절이고 상태가 그대로예요.

| 사건 \ 상태 | `A` | `W` | `R j` | `X j e` | `D j e` | `S j` | `Y o` | `J o` |
|---|---|---|---|---|---|---|---|---|
| Seal 승인 | `W` | — | — | — | — | — | — | — |
| Seal 거절 `p` | `Y (Failed p [])` | — | — | — | — | — | — | — |
| Start(키가 빔) | — | `R []` | — | — | — | — | — | — |
| Intend `e` 승인 | — | — | `X j e` | — | — | — | — | — |
| Intend `e` 거절 | — | — | `=` | — | — | — | — | — |
| Confirm | — | — | — | `R (j+e✓)` | `Y (Cancelled (j+e✓))` | — | — | — |
| Not_applied | — | — | — | `R (j+e✗)` | `Y (Cancelled (j+e✗))` | — | — | — |
| Unknown | — | — | — | `R (j+e?)` | `Y (Cancelled (j+e?))` | — | — | — |
| Return `d` | — | — | `Y (Answered d j)` | — | — | — | — | — |
| Hand_back | — | — | `Y (Handed_back j)` | — | — | — | — | — |
| Fail `p` | — | — | `Y (Failed p j)` | — | — | — | — | — |
| Stop | `Y (Cancelled [])` | `Y (Cancelled [])` | `S j` | `D j e` | `=` | `=` | `=` | `=` |
| Stopped | — | — | — | — | — | `Y (Cancelled j)` | — | — |
| Recover `p` | `=` | `=` | `j=[]` 이면 `W`, 아니면 `Y (Interrupted p j)` | `Y (Interrupted p (j+e?))` | `Y (Cancelled (j+e?))` | `Y (Cancelled j)` | `=` | `=` |
| Join 수락 | — | — | — | — | — | — | `J o` | — |
| Join 실패 `p` | — | — | — | — | — | — | `=` | — |

- Intend 는 점유 중재 기계의 답을 싣고 와요. 거절이면 의도를 저장하지 않아요. 갈래 대화에 거절 이유만 남아요.
- 채널 갈래의 답 게시도 Intend 로 내는 효과 하나예요. 점유는 그 대화 키의 `Write` 예요.
- 멈춤 요청은 잊히지 않아요. `X` 에서 받으면 `D` 로 가고, 영수증이 와도 `R` 로 돌아가지 않아요.
- `Y` 앞의 모든 상태에 Recover 칸이 있어요. 모델을 다시 돌리는 칸은 `R []` 하나예요.
- `Join 수락` 은 도착지가 받았다는 확인이 있을 때만이에요. 저장소가 그 영수증을 Accepted 또는 Already_accepted 로 셈해요(`keeper_fork_store.ml` 194~201행). 지금 규칙과 같아요.
- `Join 실패` 는 도착지가 영수증을 확인하지 않았거나 전달이 오류로 끝난 때예요. 단계는 그대로 두고 실패 내용만 적어요.
  지금 `Delivery_failed` 예요(`lib/keeper_fork/keeper_fork_store.ml` 202~206행).
- `J` 는 끝이에요. Join 사건을 다시 받지 않아요. Stop 과 Recover 는 `=` 예요.
  L3 저장소는 `=` 칸에서 새 줄을 쓰지 않아요. 같은 영수증이 `J` 행에 다시 오면 지금도 사건 없이 그 행을 돌려줘요(`keeper_fork_store.ml` 772행).
  지금 `step` 은 `Joined` 에서 모든 사건을 거절해요.

```mermaid
stateDiagram-v2
    [*] --> A
    [*] --> W
    A --> W: Seal 승인
    A --> Y: Seal 거절 / Stop
    W --> R: Start
    W --> Y: Stop
    R --> X: Intend 승인
    X --> R: Confirm / Not_applied / Unknown
    R --> Y: Return / Hand_back / Fail / Recover(효과 있음)
    R --> W: Recover(효과 없음)
    R --> S: Stop
    X --> D: Stop
    X --> Y: Recover
    D --> Y: 영수증 / Recover
    S --> Y: Stopped / Recover
    Y --> J: Join 수락
```

### 2.3 점유 중재 기계

점유는 세 종류예요. 도구가 호출마다 하나를 밝혀요. 밝히지 못하면 `Whole` 이에요.

| 점유 | 뜻 | 예 |
|---|---|---|
| `Whole` | 무엇을 만지는지 몰라요 | 범위를 밝히지 않은 `Effect_possible` 호출 |
| `Scoped ss` | 밝힌 자원 범위 목록이에요. 비어 있지 않아요 | 파일 쓰기(파일), 답 게시(대화 키) |
| `Ordered` | 받는 쪽이 한 줄로 반영하고 충돌을 스스로 판단해요 | 기억 쓰기(Librarian 우체통) |

충돌 표예요. 대칭이에요.

| | `Whole` | `Scoped b` | `Ordered` |
|---|---|---|---|
| `Whole` | 충돌 | 충돌 | 없음 |
| `Scoped a` | 충돌 | `a`, `b` 의 어떤 쌍이 `Resource_scope.conflicts` 면 충돌 | 없음 |
| `Ordered` | 없음 | 없음 | 없음 |

`Whole` 은 `Resource_scope` 로 흉내 내지 않아요. 따로 된 생성자라 조상 관계 없이 모든 범위와 충돌해요.

중재 기계의 상태는 점유 표, 지금 lifetime `cur`, 본래 턴 칸이에요. `cur` 는 처음에 비어 있어요.
점유를 쥔 쪽은 갈래이거나 본래 턴이고, 쥔 쪽마다 lifetime 이 있어요.
갈래는 fork 행과 lifetime 으로, 본래 턴은 lifetime 과 턴으로 알아봐요. 그래서 늦게 온 앞 턴의 끝이나 철회는 다음 턴의 점유와 기다림을 건드리지 않아요.
lifetime 이 바뀌는 동안에는 옛 본래 턴과 새 본래 턴이 함께 점유를 쥘 수 있어요.
본래 턴 칸은 `Free` 이거나 `Waiting mw cw` 예요. 기다리는 쪽은 늘 `cur` 의 본래 턴이에요.
점유는 쥔 쪽이 끝날 때까지 쥐어요. 갈래는 `Y` 로 갈 때, 본래 턴은 턴이 끝날 때 놓아요.
아래 표의 「다른 쪽」은 요청한 쪽이 아닌 모든 쥔 쪽이에요. 옛 lifetime 의 본래 턴도 다른 쪽이에요.

| 사건 \ 본래 턴 칸 | `Free` | `Waiting mw cw` |
|---|---|---|
| `cur` 갈래 `b` 요청 `Ordered` | `b` 에 줘요 | `b` 에 줘요 |
| `cur` 갈래 `b` 요청 `Scoped` | 다른 쪽 점유와 충돌하면 거절, 아니면 `b` 에 줘요 | 다른 쪽 점유나 `cw` 와 충돌하면 거절, 아니면 `b` 에 줘요 |
| `cur` 갈래 `b` 요청 `Whole` | 거절(`Unknown_scope`) | 거절(`Unknown_scope`) |
| `cur` 가 아닌 lifetime 의 요청(갈래, 본래 턴) | 거절 | 거절 |
| `cur` 본래 턴 `m` 요청 `c` | 다른 쪽 점유와 충돌하면 `Waiting m c`, 아니면 `m` 에 줘요 | 거절(`Already_waiting`. 본래 턴의 요청은 한 번에 하나예요) |
| 갈래 `b` 가 `Y` 로 감 | `b` 점유를 비워요 | `b` 점유를 비우고, `cw` 가 남은 다른 쪽 점유와 충돌하지 않으면 본래 턴에 주고 `Free` |
| 본래 턴 `m` 끝남(쥔 점유가 없어도) | `m` 점유를 비워요 | `m` 이 기다리는 본래 턴이면 `m` 점유를 비우고 `Free`. 기다리던 호출은 거절로 끝나요. 아니면 `m` 점유를 비우고, `cw` 가 남은 다른 쪽 점유와 충돌하지 않으면 본래 턴에 주고 `Free` |
| 본래 턴 `m` 철회 | `=` | `m` 이 기다리는 턴이면 `Free`. 기다리던 호출은 거절로 끝나요. 아니면 `=` |
| lifetime 바뀜(새 lifetime `l`) | `l` 이 `cur` 면 `=`. 아니면 `cur` 를 `l` 로 | `l` 이 `cur` 면 `=`. 아니면 `cur` 를 `l` 로 하고 `Free`. 기다리던 호출은 거절로 끝나요 |
| 초기화(서버 시작) | 표와 `cur` 를 비워요 | 표와 `cur` 를 비우고 `Free` |

- 갈래는 거절받을 뿐 기다리지 않아요. 거절 이유는 타입이 있는 값이에요: `Held_elsewhere`, `Unknown_scope`, `Not_authorized`.
  `cur` 가 아닌 lifetime 의 요청은 `Not_authorized` 예요. 본래 턴이 기다리는 중에 또 요청하면 `Already_waiting` 이에요.
- 본래 턴의 끝은 쥔 점유가 없어도 적어요. 기다리던 턴이 끝나면 기다림도 끝나야 해서예요.
  L4 는 턴을 정리하는 곳(`Switch.on_release`)에서 끝을 써요. 그래서 취소된 턴도 끝을 남겨요. 프로세스가 죽으면 다음 시작의 초기화가 표를 비워요.
- 본래 턴은 도구 묶음(`execution_batch`) 하나를 돌리기 전에 그 묶음 호출들의 점유를 합쳐 한 번에 요청해요. 그래서 본래 턴의 요청은 한 번에 하나예요.
- 본래 턴이 기다리는 동안, `cw` 와 충돌하는 새 점유는 갈래에 주지 않아요.
- 초기화는 서버가 시작할 때뿐이에요. 그때는 앞 프로세스의 쓰는 쪽이 모두 끝났어요.
  지금 증명도 Recover 를 끝난 쓰는 쪽에만 써요(`KeeperForkLaws.v` 214행).
- 서버는 그대로이고 Keeper lifetime 만 바뀌면 초기화하지 않아요. 「lifetime 바뀜」을 써요.
  그 순간부터 옛 lifetime 은 새 점유를 받지 않아요. 이미 쥔 점유는 쥔 쪽이 끝날 때 놓아요.
- 「lifetime 바뀜」은 새 lifetime 이 어떤 턴도 열기 전에 직접 써요. 서버 시작 뒤 미완 턴을 다시 여는 것도 턴을 여는 일이에요.
  lifetime 은 Keeper meta 의 runtime trace id 예요(`lib/keeper/keeper_fork_service.ml` 의 `active_owner`). owner 가 runtime 을 바꿀 때 바뀌어요.
  쓰는 트랜잭션 안에서 registry 가 아직 그 lifetime 을 주인으로 가리키는지 다시 봐요. 아니면 쓰지 않아요.
  `deliver_parent` 가 잠금 안에서 주인을 다시 보는 것과 같은 방식이에요(`keeper_fork_service.ml` 50~61행).
  턴을 열 때마다 그 lifetime 의 바뀜이 적혔는지 먼저 봐요. 없으면 쓰고, 쓰지 못하면 그 턴을 열지 않아요. 다음 턴이 다시 써요.
  그 턴을 깨운 메시지는 큐에 남겨 두고 다음 깨움에서 다시 시도해요. 이 동작은 L4 가 새로 만들어요. 저장 오류가 이어질 때 메시지가 멈춰 있지 않은지는 L4 시험이 봐요.
  같은 lifetime 을 다시 써도 아무것도 바뀌지 않아요(`wait_kept_by_others`). 쓰지 못한 동안에도 안전은 그대로예요. `cur` 가 아닌 lifetime 의 요청은 모두 거절되기 때문이에요(`old_lifetime_gets_nothing`).
  그래서 어떤 lifetime 이 요청할 때는 그 lifetime 의 바뀜이 이미 적혀 있어요. `cur` 가 아닌 lifetime 은 늘 옛 lifetime 이에요.
- `cur` 는 주인을 정하지 않아요. 주인은 registry 가 정해요. `cur` 는 옛 lifetime 이 새 점유를 받지 못하게 막는 표시예요.
  registry 가 바뀐 뒤 「lifetime 바뀜」을 쓰기 전에는 옛 갈래가 점유를 받을 수 있어요.
  그 점유로는 효과가 나가지 않아요. runner 가 효과 직전에 주인을 다시 보기 때문이에요(`keeper_fork_runner.ml` 368행, 375행). 이 확인은 그대로 둬요.
  그 점유는 갈래가 `Y` 로 갈 때 놓아요. 그동안 새 본래 턴은 기다릴 수 있어요.
  같은 창에서 옛 본래 턴의 요청도 받아요. 본래 턴에는 효과 직전 확인을 더하지 않아요.
  그 점유는 바뀜 직전에 받은 점유와 같아서, 새 본래 턴은 그것이 끝날 때까지 기다려요(`claims_kept`, `claims_compatible`).
- 옛 lifetime 의 갈래에는 Stop 을 보내요. 도구가 아직 돌 수 있어서, 갈래는 `Draining` 에서 영수증을 받은 뒤 `Y` 로 가며 점유를 놓아요.
  옛 본래 턴은 끝날 때 놓아요. 새 본래 턴은 그 점유를 기다릴 수 있어요.
- 옛 lifetime 의 `Y` 는 runner 가 보내지 않아요(지금 규칙). 보내던 중에 바뀌면 턴 기록과 부모 큐는 거절하고, 원래 메시지 넘김만 새 주인에게 갈 수 있어요. 한계는 §4 에 적어요.
- 기억 쓰기가 `Ordered` 인 이유: 반영 순서와 충돌 판단은 이미 Librarian 의 쓰는 쪽 하나가 해요. 점유로 한 번 더 막으면 같은 판단을 두 곳에서 해요.

### 2.4 합류 기계

합류는 `Y o` 를 한 곳에 한 번 써요. 어디에 쓸지는 갈래의 출처와 `j` 안의 답 게시 영수증으로 정해요(`after_join`).
채널이 아닌 갈래(Thought, Panel, Panel_delivery)는 지금처럼 결과를 부모 Keeper 의 사건 큐에 넣어요(`keeper_fork_service.ml` 47~71행 `deliver_parent`).
아래 표는 채널 갈래(Dialogue)예요.

| `j` 안의 답 게시 | 합류가 쓰는 곳(같은 일을 알아보는 키) | 원래 메시지 |
|---|---|---|
| 확인됨이 하나라도 있어요 | 턴 기록 끝에 사용자 메시지와 결과 두 줄(행의 정산 영수증) | 끝나요. 답이 나갔어요 |
| 확인됨은 없고 모름이 있어요 | 턴 기록 끝에 사용자 메시지와 결과 두 줄(행의 정산 영수증). 확인 안 된 답으로 적어요 | 끝나요. 다시 올리지 않아요(지금 규칙) |
| 없어요, 또는 모두 반영 안 됨 | 원래 메시지를 본래 턴에 넘겨요(메시지의 원래 operation id). 입력에 효과 목록을 실어요 | 본래 턴이 답해요 |

- 갈래가 답을 여러 번 올렸으면 가장 강한 영수증으로 정해요. 확인됨이 모름보다, 모름이 없음보다 강해요.
  확인됨이 여럿이어도 쓰는 곳과 키는 같아요. 키는 답 게시마다가 아니라 행의 정산 영수증이에요(`keeper_fork_store.ml` 80~86행).
- 쓰는 순서는 지금과 같아요. 바깥 쓰기를 먼저 하고, 도착지가 받았다고 확인하면 `Y → J` 를 써요.
  두 쓰기는 저장소가 달라서 한 트랜잭션이 아니에요.
- 두 쓰기 사이에 끊기면 그 행은 `Y` 에 남아요. 다시 시도한 쓰기는 같은 키라서 도착지가 이미 있다고 보고 같은 영수증을 돌려줘요.
  그래서 `cur` 의 행은 메시지마다 셋 중 하나가 한 번만 일어나요. 옛 lifetime 의 행은 0번 또는 1번이에요(§4).
  정리는 `J` 에 닿은 행을 세요. `cur` 의 행을 `J` 까지 데려가는 일은 runner 가 맡고, 증명하지 않아요.
- 순서를 뒤집으면 안 돼요. `Y → J` 를 먼저 쓰고 끊기면 그 메시지는 답도 넘김도 없이 남아요.
  런타임은 `Y` 행만 다시 보내기 때문이에요.

결과 종류(`Answered`, `Cancelled` 등)는 이 판단에 쓰지 않아요. 영수증이 사실이고 결과 종류는 그 이름이에요.

### 2.5 두 기계를 같이 바꾸는 사건

아래 사건만 두 기계의 상태를 같이 써요. 각 줄은 한 트랜잭션이에요.

| 사건 | 갈래 행 | 점유 표 |
|---|---|---|
| Intend 승인 | `R → X`, 의도 저장 | `b` 에 줘요 |
| Intend 거절 | 거절 이유만 남겨요 | 바꾸지 않아요 |
| 갈래를 `Y` 로 보내는 모든 칸 | `→ Y` | `b` 놓음 |
| 초기화(서버 시작) | 살아 있는 갈래 모두 Recover | 표를 비워요 |

본래 턴의 요청, 철회, 끝과 lifetime 바뀜은 점유 표만 써요. 그 밖의 갈래 사건은 갈래 행만 써요.
`Join 수락` 도 갈래 행만 써요. 턴 기록이나 넘김과는 한 트랜잭션이 아니고, 순서로 지켜요(§2.4).

### 2.6 Rocq 로 증명할 것

새 모음 `proofs/keeper_fork_effects/` 를 만들어요(#60652~#60656). 결정 함수(`branch_step`, `arbiter_step`, `after_join`, `conflict`)를 `lib/keeper_scheduling_laws/` 로 추출해요.
`branch_step` 과 `arbiter_step` 은 위 표의 칸을 모두 적고 와일드카드 갈래를 쓰지 않아요.
상태나 사건을 더하면 Rocq 가 빠진 칸을 잡아요.

**갈래 기계**

| 정리 | 뜻 |
|---|---|
| `no_rerun_after_effect` | 효과 의도가 하나라도 있으면 어떤 사건으로도 `W` 에 돌아가지 않아요 |
| `effect_at_most_once` | 재시작과 재생을 포함한 어떤 사건 순서에서도 효과 하나는 `X` 에 많아야 한 번 들어가요 |
| `acting_moves_out` | `X j e` 에서 받은 사건은 상태를 그대로 두거나 `X` 를 떠나요. 다른 효과로 바꾸지 않아요 |
| `refused_intent_stores_nothing` | 거절된 Intend 는 `j` 와 의도를 바꾸지 않아요 |
| `stop_latched` | `Y` 앞의 모든 상태가 Stop 을 받아들여요. 받은 뒤로는 Intend 승인이 없고, `Y` 에 닿으면 결과는 `Cancelled` 예요. 끝까지 간다는 보장은 아니에요 |
| `recover_total` | `R`, `X`, `D`, `S` 는 Recover 로 `Y` 에 가요. 예외는 `R []` 이 `W` 로 가는 칸이에요. `A`, `W` 는 돌던 것이 없어 그대로예요 |
| `recover_marks_unknown` | `X`, `D` 에서 Recover 하면 그 효과를 모름(`?`)으로 적어요. `after_join` 이 확인됨을 「답이 나갔다」로 읽기 때문에 확인됨으로 적지 않아요 |
| `settled_fixed` | `Y o` 의 `o` 는 바뀌지 않고, 갈 곳은 `J o` 뿐이에요 |
| `settle_records_its_receipt` | `X`, `D` 의 Settle 은 받은 영수증을 그대로 적어요. 받지 않은 확인됨을 적으면 합류가 답이 나갔다고 읽어요 |
| `in_flight_ends_by_settle_or_recover` | `X`, `D` 를 벗어나게 하는 사건은 Settle 과 Recover 뿐이에요. Stop 을 받으면 `X` 는 `D` 로 가고 `D` 는 그대로 있어요. 그래서 영수증이 올 때까지 행이 살아 있고 점유도 남아요 |
| `running_only_after_start` | `R` 에는 `W` 에서 Start 로만 처음 들어가요. 방 순서를 건너뛰지 않아요. 그 밖에는 `R` 에 머물거나 `X` 에서 Settle 로 돌아와요 |
| `stopping_ends_cancelled` | `S` 는 그대로 있거나 가진 `j` 로 `Y (Cancelled j)` 에 가요. Stopped 와 Recover 가 그렇게 끝내고, Stopped 는 늘 끝내요 |
| `ready_joins_on_accept` | `Y o` 는 합류 승인으로 `J o` 에 가요 |
| `unstarted_row_exits` | `A`, `W` 는 Seal, `W` 의 Start, Stop 으로만 움직이고 나머지 사건은 거절하거나 그대로 둬요. 그래서 갈래가 돌기 전에는 효과가 시작되지 않아요 |
| `outcome_names_its_end` | 살아 있던 갈래의 결과는 끝낸 사건의 이름이고, 그 사건이 가져온 답이나 이유를 지녀요. `Cancelled` 는 멈춤 요청 뒤에만, `Interrupted` 는 멈춤 요청 없는 Recover 에만 나와요 |

**점유 중재 기계**

| 정리 | 뜻 |
|---|---|
| `claims_compatible` | 서로 다른 쪽이 쥔 점유는 충돌하지 않아요 |
| `claims_kept` | 점유는 쥔 쪽이 끝날 때까지 남아요. lifetime 바뀜은 끝이 아니에요 |
| `done_releases` | 끝난 쪽은 점유가 없어요 |
| `branch_never_waits` | 갈래의 요청은 주거나 거절해요. 줄을 세우지 않아요 |
| `branch_granted_when_free` | `cur` 의 갈래는 다른 쪽 점유나 `cw` 와 충돌하지 않으면 `Whole` 아닌 점유를 받아요 |
| `whole_never_to_branch` | `Whole` 은 갈래에 주지 않아요 |
| `main_not_overtaken` | 본래 턴이 `cw` 를 기다리는 동안 `cw` 와 충돌하는 점유는 갈래에 가지 않아요 |
| `main_queues_only_when_blocked` | 본래 턴 칸이 `Free` 일 때 `cur` 본래 턴의 요청은 충돌이 있으면 기다리고, 없으면 받아요. 거절하지 않아요 |
| `wait_is_justified` | 본래 턴은 다른 쪽 점유가 `cw` 와 충돌하는 동안만 기다려요 |
| `main_granted_when_free` | 다른 쪽(갈래, 다른 본래 턴)이 놓으면, 충돌이 남지 않을 때 그 사건에서 본래 턴이 받고, 남으면 계속 기다려요 |
| `waiter_is_current` | 기다리는 쪽은 늘 `cur` 의 본래 턴이에요. lifetime 바뀜이 옛 본래 턴의 기다림을 끝내요 |
| `wait_ends_with_its_turn` | 끝나거나 철회한 본래 턴은 더 기다리지 않아요. 쥔 점유가 없어도 그래요 |
| `wait_kept_by_others` | 다른 본래 턴의 요청·철회와, 이미 `cur` 인 lifetime 의 다시 시작은 기다림을 바꾸지 않아요 |
| `lifetime_sets_cur` | lifetime 바뀜 뒤 `cur` 는 그 lifetime 이에요 |
| `old_lifetime_gets_nothing` | `cur` 가 아닌 lifetime 의 요청은 주지도 기다리게 하지도 않아요 |
| `reset_clears` | 초기화 뒤에는 쥔 점유도 기다림도 `cur` 도 없어요 |
| `cur_moves_only_by_lifetime_or_start` | `cur` 는 lifetime 바뀜과 초기화로만 바뀌어요. 옛 갈래가 끝나도 옛 lifetime 이 다시 `cur` 가 되지 않아요 |
| `second_main_ask_refused` | 본래 턴이 기다리는 동안 `cur` 본래 턴의 두 번째 요청은 무엇을 청하든 `Already_waiting` 이고, 아무것도 바꾸지 않아요 |
| `refusal_names_its_cause` | 거절은 아무것도 바꾸지 않고, 이유가 원인을 말해요. `Not_authorized` 는 `cur` 가 아닌 lifetime, `Unknown_scope` 는 갈래의 `Whole`, `Already_waiting` 은 기다림 중 본래 턴 요청, `Held_elsewhere` 는 갈래의 `Scoped` 요청이에요 |
| `wait_ended_exactly` | `Wait_ended` 는 본래 턴의 기다림이 점유 없이 끝날 때만 나와요. 기다리던 턴의 끝·철회, 새 lifetime, 초기화예요 |
| `released_only_on_done` | `Released` 는 갈래 끝과 본래 턴 끝에만 답해요 |

**묶음**

| 정리 | 뜻 |
|---|---|
| `holds_only_while_live` | `A`, `W`, `Y`, `J` 상태의 갈래는 점유가 없어요 |
| `effect_under_claim` | `X j e` 이면 `e` 의 점유를 그 갈래가 쥐고 있어요 |
| `isolation_per_resource` | 한 자원에서 충돌하는 두 쪽의 「받음부터 놓음까지」 구간은 겹치지 않아요 |
| `no_wait_cycle` | 방 순서 기다림과 점유 기다림을 합쳐도 고리가 없어요. 방 순서 기다림은 늘 먼저 온 메시지를 향하고, 점유 기다림은 기다리지 않는 쪽(갈래, 옛 lifetime 의 본래 턴)을 향하기 때문이에요. lifetime 바뀜이 옛 본래 턴의 기다림을 끝내요 |
| `log_only_by_join` | 갈래가 턴 기록에 남기는 것은 합류의 두 줄뿐이에요. 영수증마다 많아야 한 번, 끝에만 붙어요. 기존 `preserves_prefix` 를 다시 써요 |
| `parent_queue_only_off_channel` | 부모 큐에는 채널이 아닌 갈래의 결과만 가요. 채널 갈래는 늘 세 답 가운데 하나로 끝나요 |
| `message_settled_once` | `J` 에 닿은 채널 갈래 행마다 답 확인됨, 답 모름, 본래 턴에 넘김 중 정확히 하나가 일어나요. `after_join` 은 출처와 `o` 의 전체 함수이고, 바깥 쓰기가 `Y → J` 보다 먼저예요. 「한 번」은 도착지의 중복 거르기를 가정해요(§4) |

**버그 모델.** 칸 하나를 바꾸거나 규칙 하나를 더한 모델에서 반례를 정리로 보여요. 증명이 헛돌지 않는다는 근거예요.

| 버그 모델 | 반례 |
|---|---|
| `buggy_waiting_branch_deadlocks` | 갈래도 기다리게 하면 본래 턴과 갈래가 서로를 기다려요 |
| `buggy_rerun_reissues` | 효과 뒤에도 `R → W` 를 허락하면 같은 효과가 `X` 에 두 번 들어가요 |
| `buggy_lost_stop` | `X` 에서 Stop 을 거절하면 `stop_latched` 가 깨지고, 멈춤 요청 뒤에 새 효과가 나가요 |
| `buggy_per_call_claims_interleave` | 호출마다 잡고 놓으면 두 쪽의 브라우저 조작이 섞여요 |
| `buggy_unclaimed_reply_interleaves` | 답 게시에 대화 키를 잡지 않으면 본래 턴의 같은 스레드 글과 섞여요 |
| `buggy_no_priority_overtakes` | 본래 턴 우선이 없으면, 본래 턴이 `cw` 를 기다리는 동안 뒤에 온 갈래가 `cw` 와 충돌하는 점유를 받아요. 먼저 쥔 갈래가 놓아도 본래 턴은 계속 기다려요 |
| `buggy_old_lifetime_granted` | 옛 lifetime 의 요청을 받아 주면, 두 lifetime 이 차례로 시작한 뒤 옛 갈래가 새 점유를 받아요 |
| `buggy_join_before_destination` | `Y → J` 를 바깥 쓰기보다 먼저 쓰면, 그 사이에 끊긴 메시지는 답도 넘김도 없이 남아요 |

### 2.7 층

증명은 모든 사건을 한 번에 다뤄요. 런타임은 사건을 차례로 켜요.

| 층 | 내용 | 켜지는 사건 |
|---|---|---|
| L1 | Rocq 모음, 추출 OCaml, `proofs/suites.tsv` 한 줄 | 없음 |
| L1b | 방 키에 Slack DM 과 스레드 없는 글을 더해요. 기존 `conversation_key`, `room`, 방 순서 정리를 넓혀요 | 없음 |
| L2 | 도구에 점유를 줘요. 답 게시는 대화 키 `Scoped`, 기억 쓰기와 철회는 `Ordered` 예요. `Execute`, 브라우저, 붙인 서비스의 도구는 `Whole` 로 남아요(§4). 점유는 Keeper 도구 descriptor 의 새 필드가 타입으로 밝히고, 도구 이름 문자열로 고르지 않아요. 답 게시는 `Terminal` 도구라 지금의 `Resource_scoped` prepare 를 쓸 수 없어서 새 필드가 필요해요. 파일 쓰기·수정의 범위는 지금처럼 prepare 가 밝히고, L4 가 두 생산처를 하나의 점유로 합쳐요. 도구마다 입력과 점유를 맞춰 보는 시험을 둬요. L4 전까지는 시험만 이 점유를 읽어요 | 없음 |
| L3 | fork 저장소에 효과 일지와 점유 표를 더해요. §2.5 의 각 줄을 한 트랜잭션으로 써요 | 없음 |
| L4 | 본래 턴의 효과 호출이 점유를 받아요. 본래 턴의 채널 답(어댑터가 올리는 초안과 최종 답)도 그 대화 키의 `Write` 를 잡아요. 갈래가 없으면 본래 턴은 기다리지 않아요. 새 lifetime 은 메시지를 받기 전에 lifetime 바뀜을 써요 | 본래 턴 요청·철회·끝, lifetime 바뀜, 초기화 |
| L5a | 갈래에 `Read_only` 와 `Ordered` 효과, 답 게시를 열어요 | Intend(`Ordered`, 대화 키) |
| L5b | 갈래에 `Scoped` 효과를 열어요 | Intend(`Scoped`) |
| L6 | DM 과 도구가 필요한 메시지도 갈라요. 합류한 결과에 효과 목록을 보여요 | 라우팅 |

## 3. 하지 않는 것

- 갈래끼리 대화를 합치는 일.
- 갈래가 갈래를 만드는 일.
- 누적 시간이나 토큰으로 갈래를 끊는 일. 헌법의 `budget_gate` 금지를 따라요. 끊는 길은 명시적 Stop 이에요.
- 도구 이름으로 점유를 고르는 일. 점유는 도구가 호출 입력마다 타입으로 밝혀요.
- 결과를 모르는 효과를 런타임이 다시 내는 일.

## 4. 위험과 한계

증명은 기계와 추출한 결정 함수까지예요. 아래는 증명 밖이에요.

- **점유의 정확성.** 도구가 밝힌 점유가 실제로 만지는 것과 다르면 보장도 틀려요.
  분류와 식별은 도구를 만드는 쪽의 책임이에요(`tool_contract.mli` 의 `conflicts` 설명). L2 의 도구별 시험이 이걸 맡아요.
- **바깥 시스템.** Slack 같은 바깥 시스템이 같은 요청을 두 번 받았을 때 한 번만 반영하는지는 증명 밖이에요.
  증명은 masc 가 같은 효과를 두 번 내지 않는다는 데까지예요.
- **낡은 읽기.** `Read_only` 호출은 점유를 잡지 않아요. 다른 쪽이 막 바꾼 것을 옛 모습으로 읽을 수 있어요.
- **모델의 판단.** 두 갈래가 서로 다른 사람에게 엇갈린 말을 할 수 있어요. 합류 뒤 본래 턴이 읽어요.
  모델이 모름으로 끝난 효과를 새 Intend 로 다시 내면 두 번 나갈 수 있어요. 지금 본래 턴과 같아요.
- **기억의 충돌.** 두 쪽이 같은 사실을 엇갈리게 고치는 일은 Librarian 의 쓰는 쪽이 판단해요. 이 RFC 는 그 판단을 바꾸지 않아요.
- **본래 턴의 기다림.** 갈래나 옛 lifetime 의 본래 턴이 끝나지 않으면 본래 턴의 그 호출도 기다려요. 시간 상한은 두지 않아요.
  옛 본래 턴은 긴 턴 하나를 다 돌 수 있어요.
  증명은 「충돌하는 다른 쪽이 모두 놓으면 그 사건에서 받는다」까지예요.
- **지금 fork 보다 답을 못 하는 때가 있어요.** 본래 턴이 `Whole` 을 쥐면 갈래는 답 게시 점유도 받지 못해요.
  지금 fork 는 이때도 답하지만, 본래 턴이 같은 스레드에 글을 올리는 것을 막지 못해요.
  그래서 L2 가 답 게시에 점유를 준 뒤에 L5 를 켜요.
- **`Whole` 로 남는 도구.** 아래 도구는 입력만 보고 무엇을 만지는지 밝힐 수 없어서 L2 에서도 `Whole` 이에요.
  - `Execute`: 명령의 뜻을 해석하지 않아요(`config/tools/Execute.toml` 6~7행). `intent=request_effect` 는 네트워크 쓰기와 `gh` 로 PR 을 바꾸는 일처럼 작업 폴더 밖의 효과를 내요.
    Gate 는 실행 전에 일부 입력을 타입으로 관찰로 분류해요(`lib/keeper/keeper_gate_readonly.mli` 의 `Static_observation`). 이 분류를 「점유 없음」으로 쓰려면, 관찰로 분류된 호출이 실제로 쓰지 못한다는 것을 먼저 보여야 해요.
    `Execute.toml` 20~21행은 auto 가 효과를 허락하지 않는다고 적고, `keeper_tool_execute_runtime.ml` 386~389행은 Gate 가 승인하면 auto 도 효과로 다룬다고 적어요. 이 차이를 정할 때 같이 다뤄요.
  - 붙인 서비스의 도구: identity 로 붙인 MCP 서버(예: `config/identity/github.toml` 의 GitHub)의 도구는 descriptor 없이 들어와 `Effect_possible` 이에요(`keeper_tools_agent_core_bundle.ml` 738~740행). 남의 스키마의 필드 이름으로 점유를 만들면 추측이 돼서 하지 않아요.
  - 브라우저: 쿠키와 위치 권한은 프로필의 모든 탭을 바꾸고, 공간 이름은 Keeper 사이에 공유돼요(`config/tools/masc_browser_act.toml` 8~11행). 점유 중재는 Keeper 마다 따로라서 다른 Keeper 의 조작을 막지 못해요. 프로필·공간·탭의 관계와 Keeper 사이 중재를 정한 뒤에 다뤄요.
  - 방 키가 없는 표면(대시보드, Telegram, iMessage)에 올리는 답도 `Whole` 이에요.
- **`Whole` 의 값.** 본래 턴은 점유를 턴이 끝날 때 놓아요(§2.3). 그래서 본래 턴이 위 도구를 한 번이라도 부르면, 그 턴이 끝날 때까지 갈래는 답 게시 점유도 받지 못해요.
  §1 의 47분 사례는 브라우저와 문서 작업 턴이었어요. 그런 턴에서는 L2 만으로 나아지지 않아요.
  갈래가 `Whole` 을 요청하면 거절돼요(§2.3). 그래서 갈래도 위 도구를 쓰지 못해요. §2.1 의 「같은 도구 목록」은 L5 에서 점유를 밝히는 도구로 줄어요. L6 의 「도구가 필요한 메시지」도 그 도구로 할 수 있는 메시지예요.
  L5 를 켜기 전에, 본래 턴 가운데 이 도구를 부르는 턴의 비율을 턴 기록에서 재요(§5).
- **이름의 전제.** 증명은 한 lifetime 이 다른 lifetime 뒤에 다시 시작하지 않는다고 가정해요. 같은 lifetime 을 거듭 쓰는 것은 괜찮아요.
  갈래의 fork 행 id 와 본래 턴 번호도 다시 쓰이지 않는다고 가정해요.
  「lifetime 바뀜」은 registry 가 그 lifetime 을 가리킬 때만 적혀서, 옛 lifetime 은 다시 적히지 않아요. 다시 적히면 그 lifetime 이 다시 열려요. L4 시험이 이 전제를 맡아요.
  runtime trace id 는 체크포인트의 session id 에서 읽어요(`keeper_checkpoint_store_cas_save.ml` 317행).
  lifetime 마다 새 id 가 만들어지고 옛 id 로 돌아가지 않는다는 사실은 아직 확인하지 않았어요. L4 가 이것부터 확인해요.
- **죽은 프로세스가 보낸 요청.** 서버가 죽기 전에 바깥으로 나간 요청은 초기화 뒤에 늦게 반영될 수 있어요.
  그 효과는 일지에 모름으로 남고 점유는 풀려 있어요. 그래서 늦게 도착한 글이 다음 글보다 뒤에 보일 수 있어요.
  지금 fork 의 `unknown_reply_frees_room` 과 같은 결정이에요. 파일처럼 로컬에서만 바뀌는 자원은 프로세스와 함께 끝나요.
- **옛 lifetime 의 결과.** lifetime 이 바뀌면 runner 는 옛 갈래의 `Y` 를 보내지 않아요(지금 규칙). 그 메시지는 답 없이 남을 수 있어요.
  예외가 둘 있어요. 바깥 쓰기를 마친 뒤 `Y → J` 전에 바뀌면, 메시지는 이미 한 번 끝났고 행만 `Y` 에 남아요.
  원래 메시지 넘김은 registry 가 쓰는 때의 주인을 골라요. 바뀌는 사이에 넘기면 새 주인이 답해요. 답이 나간 적 없는 메시지라 두 번 답하지 않아요.
  그래서 옛 lifetime 의 행은 메시지를 0번 또는 1번 끝내요. 어느 쪽인지는 도착지에서 그 키를 찾아 알아요.
  옛 갈래가 낸 효과는 새 lifetime 이 모르고 시작해요.
  효과 목록은 fork 저장소에 남아요. L6 화면이 그 목록을 보여 줘요.
- **도착지의 중복 거르기.** 같은 키를 두 번 받아도 한 번만 반영한다는 것은 도착지의 약속이에요.
  턴 기록 두 줄은 정산 영수증에서 만든 키(`fork_delivery_key`)로, 넘김은 메시지의 원래 operation id 로 알아봐요.
  부모 큐는 같은 사건이 이미 있으면 넣지 않아요(`Stimulus_already_present`). 증명은 이 약속을 가정해요. L3 시험이 맡아요.
- **비용.** 갈래마다 머리 전체를 다시 읽어요. 같은 머리에서 갈라지면 대부분 캐시 읽기일 거예요. 재 보지 않았어요.
- **접착 코드.** 추출한 함수를 부르는 OCaml 코드는 증명이 아니라 시험으로 확인해요.

## 5. 확인 방법

- L1: `bash proofs/verify.sh --with-tests --json` 이 새 모음을 검사해요. 미완성 증명 0, 닫힌 가정, 추출 OCaml 일치예요. PR 에서는 `rocq-proofs` 검사가 같은 일을 해요.
- 버그 모델 여덟 개가 반례를 정리로 갖는지 봐요.
- L1b: Slack DM 의 두 메시지가 같은 방으로, 서로 다른 DM 은 다른 방으로 나뉘는지 시험해요.
- L2: 도구마다 입력과 점유를 맞춰 보는 시험을 둬요.
  - 같은 스레드나 같은 DM 에 올리는 두 답은 충돌하고, 다른 스레드는 충돌하지 않아요.
  - 기억 쓰기와 철회는 어떤 입력이든 `Ordered` 예요.
  - `Execute`, 브라우저, 붙인 서비스의 도구, 방 키가 없는 표면에 올리는 답은 어떤 입력이든 `Whole` 이에요.
  - 점유를 밝히지 않은 `Effect_possible` 도구는 `Whole`, `Read_only` 도구는 점유가 없어요.
- L5 앞: 최근 본래 턴 가운데 `Execute`, 브라우저, 붙인 서비스의 도구를 부른 턴의 비율과 그 턴의 길이를 턴 기록에서 재요. 이 비율이 높으면 L5 로 줄어드는 대기 시간이 작아요.
- L3·L4: 실제 SQLite 와 Eio 로 시험해요.
  - 두 갈래가 같은 파일을 쓰려 하면 하나만 받아요.
  - 효과 의도를 저장한 뒤 프로세스를 끊고 다시 켜도 그 효과를 다시 내지 않아요.
  - `X` 에서 Stop 을 보내면 영수증 뒤에 `Cancelled` 로 끝나요.
  - 본래 턴의 호출은 갈래가 놓은 사건에서 받아요.
  - 합류의 바깥 쓰기 뒤, `Y → J` 전에 끊고 다시 켜도 메시지를 한 번만 넘겨요.
  - lifetime 이 바뀐 뒤 옛 갈래의 Intend 는 `Not_authorized` 로 거절돼요. 새 본래 턴은 옛 본래 턴의 점유를 기다려 받아요.
  - 새 lifetime 이 「lifetime 바뀜」을 쓰기 전에 registry 가 다른 lifetime 으로 바뀌면 쓰지 않아요.
  - 기다리던 본래 턴을 취소하면 그 기다림이 끝나고, 뒤의 갈래 놓음이 죽은 턴에 점유를 주지 않아요.
- 운영: 본래 턴이 도는 동안 Keeper 에게 DM 을 보내요. 갈래가 도구를 써서 답하는지 봐요.
  그 답과 효과 목록이 다음 본래 턴의 기록에 들어오는지도 봐요. 처리 시간을 §1 의 47분과 견줘요.

## 6. 정할 것

1. 본래 턴만 기다리고 갈래는 거절받아요(추천). 반대로 하려면 갈래의 효과를 중간에 끊어야 해서 효과가 많아야 한 번이라는 보장이 깨져요.
2. Slack DM 의 방은 DM 채널 하나로 봐요(추천). DM 안의 스레드를 따로 보는 안은 L1b 에서 키를 하나 더 둬요.
3. 본래 턴이 `Whole` 을 쥔 동안 갈래는 답도 못 해요(추천: 정확성 먼저). L5 는 L2 뒤에 켜요.
4. 기억 쓰기는 `Ordered` 예요(추천).
5. 증명 위치는 새 모음 `proofs/keeper_fork_effects/` 예요(추천). 기존 `KeeperForkLaws.v` 는 1,721행이라 더 넣지 않아요. L1b 만 기존 모음을 고쳐요.
6. 옛 lifetime 의 결과는 지금처럼 새 턴 기록에 붙이지 않아요(추천). 붙이려면 주인이 바뀐 뒤 결과를 넘기는 규칙을 새로 증명해야 해요.
7. `Execute` 는 `Whole` 로 시작해요(추천). Gate 가 실행 전에 `Static_observation` 으로 분류한 입력을 점유 없이 두는 안은, 그 분류가 쓰기를 막는다는 것을 보인 뒤에 다뤄요. 브라우저와 붙인 서비스의 도구도 `Whole` 로 시작해요.
8. L2 는 L4 와 합치지 않고 따로 올려요(추천). 점유를 만드는 쪽과 쓰는 쪽을 나눠 리뷰해요.

## 7. 기록

- 2026-12-18: 초안.
- 2026-12-18: 적대적 리뷰 반영. 기계 셋으로 나누고 칸을 모두 적었어요. 답 게시를 대화 키 점유로 옮기고, 멈춤 요청을 잊지 않게 `Draining` 을 더했어요. 모든 상태에 Recover 칸을 두고, 초기화와 DM 방 키, `Whole`·`Ordered` 점유를 더했어요.
- 2026-12-18: self-review 반영. 초기화는 서버 시작에만 써요. Keeper lifetime 이 바뀌면 옛 갈래에 Stop 을 보내요. 죽은 프로세스가 보낸 요청의 한계를 §4 에 적었어요.
- 2026-12-18: 병합 뒤 리뷰 반영. 합류는 바깥 쓰기를 먼저, `Y → J` 를 나중에 써요(§2.5 의 Join 줄을 뺐어요).
  쥔 쪽에 lifetime 을 붙이고 「lifetime 바뀜」과 「쥔 쪽 놓음」을 더했어요. 답 게시가 여럿일 때의 규칙, `Join 실패`, 기억 쓰기의 근거 행을 더했어요.
  첫 PR 본문의 작은 모델 검사는 버그 모델 넷만 돌렸어요. 이번 PR 본문에서는 일곱 모두 돌렸어요.
- 2026-12-18: 두 번째 병합 뒤 리뷰 반영. `cur` 는 새 lifetime 이 메시지를 받기 전에 직접 쓰고, 초기화는 `cur` 를 비워요.
  갈래 놓음과 본래 턴 끝을 두 줄로 나눴어요. 채널이 아닌 갈래의 부모 큐 전달과, 넘김이 새 주인에게 갈 수 있는 경우를 적었어요.
  `stop_latched` 를 「Stop 을 늘 받는다」로 세우고, 정리 둘(`acting_moves_out`, `recover_marks_unknown`)과 버그 모델 하나를 더했어요.
- 2026-12-19: 세 번째 병합 뒤 리뷰 반영. 점유 중재 기계는 본래 턴을 턴 번호로 알아보고, 표의 칸마다 그 규칙을 말하는 정리를 뒀어요.
  칸 하나씩 바꾼 변이 27개가 모두 정리 하나 이상을 깨요(로컬 실험, #60653 본문). 「lifetime 바뀜」은 턴을 열기 전마다 확인하고, 쓰지 못하면 그 턴을 열지 않는다고 적었어요.
  옛 본래 턴이 바뀜 직전 창에서 받는 점유와 `message_settled_once` 가 세는 행을 적었어요.
- 2026-12-19: 병합 뒤 적대 리뷰 반영. 위 27개는 고른 변이였고, 칸을 모두 덮지 못했어요.
  리뷰어의 변이 7개 가운데 6개가 어떤 정리도 깨지 않았어요. 셋은 옛 lifetime 이 `cur` 로 돌아옴, 영수증 위조, 도구가 도는 중의 점유 놓음이에요.
  두 기계의 칸과 대답을 하나씩 바꾸는 sweep 을 돌려, 남은 빈칸까지 정리 13개로 막았어요(§2.6).
  두 번째 sweep 은 거절 칸의 수락, 결과 종류, 조건 뒤집기, 합류 결정을 바꿨어요. 시작 전 행(`A`, `W`)이 효과를 시작하는 칸이 비어 있었어요.
  두 sweep 의 변이 194개 가운데 191개가 정리를 깨고, 남은 3개는 같은 값을 쓰는 변이예요(#60703 본문).
  호출자 의무 다섯을 `proofs/README.md` 에 더했어요. 채널 메시지 하나에 행 하나, 본래 턴의 점유 묶기, 서버 시작에만 쓰는 Recover, 도구가 자기 Keeper 를 기다리지 않음, lifetime 재사용 금지예요.
- 2026-12-20: L2 를 코드에 맞췄어요. 답 게시와 기억 쓰기·철회에만 점유를 주고, `Execute`·브라우저·붙인 서비스의 도구는 `Whole` 로 둬요(§4).
  `Whole` 은 본래 턴이 끝날 때까지 가서, 그런 턴에서는 L2 만으로 대기가 줄지 않는다고 적었어요. L4 는 어댑터가 올리는 본래 턴의 채널 답도 대화 키로 잡아요.
  답 게시 점유는 DM 방 키가 필요해서 L1b 가 먼저예요. §1 의 어긋난 줄 번호를 고쳤어요.
