# 패치베이 사무 시나리오: 민원 처리, 결재 문서, 월말 결산, 안내 페이지

사무실에서 실제로 하는 일을 패치로 옮겼을 때 흐름이 읽히는지, 어디서 막히는지 확인한 기록이다.
패치 네 개는 `test/fixtures/patchbay_scenarios/` 에 있고, 서버 시험 둘이 매번 읽는다. 하나는 서버 파서로 읽고, 하나는 엔진에 올려 걸어 본다.
사용법은 [patchbay-walkthrough.md](patchbay-walkthrough.md), 예제 일곱 개는 `docs/examples/patches/` 에 있다.

## 1. 이 서버에서 잭과 케이블이 뜻하는 것

시나리오를 처음 쓸 때 케이블 뜻을 잘못 읽은 곳이 여럿이었다. 코드에서 읽은 뜻은 아래와 같다.

| 잭·케이블 | 뜻 | 근거 |
|---|---|---|
| `group:G.out.task_submitted` | G 의 Keeper 가 일을 제출해 검증을 요청했다. task 를 만든 것이 아니다. | `patchbay_task_input.ml` `move` |
| `group:G.out.verdict_approved` `verdict_rejected` | G 의 Keeper 가 제출한 task 에 판정 권한이 판정을 냈다. 판정을 낸 쪽이 아니라 제출한 쪽의 그룹에서 울린다. | `workspace_task_lifecycle_laws.ml` `vd_producer = assignee` |
| `group:G.out.verdict_stopped` | 결함을 적은 반려가 기준 반려(줄지 않은 반려를 뺀 가장 최근 결함 반려)보다 결함을 줄이지 못했다. 같은 반려에 `verdict_rejected` 도 울린다. | `flaw_rejection_chain.ml` `append`, `patchbay_signal.ml` `out_ports_of_fact` |
| `group:G.out.check_passed` `check_failed` `check_stopped` `check_invalid` | G 의 검사 하나가 끝났다. 통과, 고치면 나아질 실패, 더 고쳐도 소용없는 멈춤, 판정이 아닌 끝(마지막 줄이 판정이 아니거나 한도를 넘김)이다. 검사를 시작한 Keeper 의 `keeper:K.out.check_*` 도 같이 울린다. 끊은 실행과 검사 상자가 실패한 실행은 울리지 않는다. | `keeper_check_run_record.ml` `ending`, `patchbay_producer.ml` `Check_finished` |
| `…in.dispatch_one` | 구성원 한 명에게 바로 전한다. 쉬는 구성원이 먼저고, 없으면 바쁜 구성원, 그것도 없으면 멈춘 구성원이다. 같은 무리 안에서는 사건 id 로 한 명을 정한다. 그 사건을 이미 받은 구성원이 있으면 그 구성원에게 간다. 그룹은 사건을 쌓아 두지 않는다. | `patchbay_engine.ml` `chosen_member` |
| `…in.route_owner` | 그 건의 담당자가 그룹에 있으면 담당자를 깨운다. 없으면 `dispatch_one` 처럼 한다. | `patchbay_engine.ml` |
| `wake = "now"` `"at_tick"` `"carry"` | 세 값 모두 그 Keeper 의 큐에 한 줄을 넣는다. 즉시 깨운다. 다음 틱 경계에 깨운다. 깨우지 않고 다음 자율 턴이 읽게 둔다. | `patchbay_runtime.ml` `deliver_to_keeper` |
| `wake = "steer"` | Add-on 의 이름 붙은 출력을 Keeper 한 명에게 바로 이을 때만 쓴다. `now` 처럼 넣고 깨우며, 돌고 있는 그 Keeper 의 턴은 다음 도구 경계에서 그 줄을 본다. | `patchbay_runtime.ml` `keeper_event_stimulus`, `keeper_arrived_stimuli.ml` |
| 케이블 `gate`, Gate 유틸리티 | 사건이 올 때 조건을 한 번 읽는다. 맞으면 전하거나 넘긴다. 맞지 않으면 전하지 않고 통과 기록에 「조건이 닫혀 있음」 줄을 남긴다. 나중에 조건이 맞아도 다시 보내지 않는다. | `patchbay_engine.ml` `pass_cable`, `deliver_cable` |

판정 권한은 시스템 LLM 에이전트나 사람 운영자(`SYSTEM_LLM_AGENT`, `HUMAN_OPERATOR`)다. 패치 안의 그룹이 아니다.
검토자·결재권자·통제 담당의 승인은 그룹이 아니라 이 판정으로 들어온다. 그룹의 Keeper 는 제출만 한다.
판정이 승인이면 task 는 끝나고, 반려면 같은 담당자의 진행 중으로 돌아간다. 한 task 에 승인 판정은 한 번만 내릴 수 있다.

반려는 패치 없이도 masc 가 작업을 낸 Keeper 의 큐에 이유와 함께 넣고 깨운다. 사람 운영자의 반려는 바로, 시스템 LLM 판정 권한의 반려는 다음 틱에 깨운다(`completion_authority_wakeup.ml`, `keeper_heartbeat_laws.ml` 의 `stimulus_wake_policy_of`). 승인도 그 Keeper 의 큐에 들어가지만 `carry` 라서 깨우지 않고 다음 턴에 같이 읽힌다. 그래서 승인 뒤에 다음 그룹을 깨우려면 `verdict_approved` 케이블이 필요하고, 반려에는 케이블이 필요 없다. 반려 케이블로 같은 담당자를 `route_owner` 에 꽂으면 그 Keeper 가 한 번 더 깨어난다.

검사의 판정은 위의 판정과 다르다. 그룹 파일의 `[check.<이름>]` 이 정한 명령이 검사 상자에서 돌고, 그 명령의 마지막 줄이 판정이다. Task 는 그대로 진행 중이다. 검사가 끝나면 시작한 Keeper 는 케이블 없이도 masc 가 깨운다. 그래서 검사 케이블은 시작한 Keeper 말고 다른 Keeper 나 그룹에게 알릴 때만 쓴다.

## 2. 흐름은 같고 내용물만 다르다

앞의 세 시나리오는 같은 두 동작으로 짜인다. 바뀌는 것은 그룹 이름과 그 그룹에 앉힐 Keeper 뿐이다. 안내 페이지는 제출 대신 검사의 끝으로 다음 그룹에 넘긴다(3.4).

| 동작 | 케이블 | 민원 처리 | 결재 문서 | 월말 결산 |
|---|---|---|---|---|
| 인계 | `out.task_submitted` → `in.dispatch_one` | 접수 → 창구 → 부서 담당 | 기안 → 팀장 → 재무·법무 → 결재권자 | 결산 담당 → 수집 셋 → 대사 |
| 승인 | `out.verdict_approved` → `in.dispatch_one` | 회신 창구 | 기록물 담당(시행) | 보고 담당 |

반려 케이블은 두지 않는다. masc 가 반려를 작업을 낸 Keeper 의 큐에 이유와 함께 이미 넣고 깨운다.

## 3. 시나리오

### 3.1 민원 처리 (`01-civil-complaint.toml`)

```mermaid
flowchart LR
  inbox["complaint-inbox"] -->|제출| intake["intake-desk"]
  intake -->|제출| dept["dept-handlers"]
  dept -->|판정 승인| reply["reply-desk"]
```

접수 그룹이 제출하면 창구가 분류하고, 부서 담당이 답변을 쓴다. 답변 task 가 승인되면 회신 창구가 보낸다.

### 3.2 결재 문서 (`02-approval-document.toml`)

```mermaid
flowchart LR
  drafters -->|제출| leads["team-leads"]
  leads -->|제출| fin["finance-desk"]
  leads -->|제출| legal["legal-desk"]
  fin -->|제출| approvers
  legal -->|제출| approvers
  approvers -->|판정 승인| records["records-office"]
```

팀장이 제출하면 재무와 법무가 동시에 일한다. 두 곳이 각자 제출하면 결재권자 그룹이 깨어난다.
결재권자의 task 가 승인되면 기록물 담당이 시행한다.

### 3.3 월말 결산 (`03-month-end-close.toml`)

```mermaid
flowchart LR
  office["finance-office"] -->|제출| leads["close-leads"]
  leads -->|제출| s["sales-collectors"]
  leads -->|제출| c["cost-collectors"]
  leads -->|제출| k["stock-collectors"]
  s -->|제출, at_tick| rec["reconcilers"]
  c -->|제출, at_tick| rec
  k -->|제출, at_tick| rec
  rec -->|판정 승인| rep["reporters"]
```

수집 세 곳의 제출은 각각 `at_tick` 으로 대사 그룹을 깨운다. 엔진은 제출마다 깨움 하나를 낸다. 한 틱에 한 번으로 합쳐 깨우는지는 서버의 깨움 처리 쪽이라 확인하지 못했다(6절). 셋이 모두 왔는지는 보지 않는다.

### 3.4 안내 페이지 (`04-notice-page-check.toml`)

```mermaid
flowchart LR
  writers["notice-writers"] -->|검사 통과| proof["proofreaders"]
  writers -->|검사 멈춤| leads["desk-leads"]
  writers -->|검사 판정 없음| leads
  proof -->|판정 승인| pub["publishers"]
```

작성자는 페이지를 만들고 자기 그룹의 검사를 돌린다. 통과하면 교정자가 읽고, 교정 task 가 승인되면 게시자가 올린다.
고치면 나아질 실패에는 케이블이 없다. masc 가 작성자를 깨우니 작성자가 고쳐서 다시 돌린다.
실패한 단계가 앞 실패보다 줄지 않으면 masc 가 그 실행을 멈춤으로 적고, 책상 책임자가 깨어난다. 검사가 판정을 내지 못한 때도 책임자에게 간다. 그래서 줄지 않는 실패는 날 때마다 책임자가 안다. masc 는 작성자가 다시 돌리는 것을 막지 않는다.

## 4. 시험이 확인하는 것

`test/test_patchbay_example_patches.ml` 이 `docs/examples/patches/` 와 이 디렉터리에 같은 네 검사를 건다.

- 디렉터리가 비어 있지 않다.
- 서버 파서(`Patchbay_toml.parse_toml`)가 읽는다. 없는 잭이나 없는 슬롯도 여기서 걸린다.
- 쓴 뒤 다시 읽으면 같은 패치다.
- 모든 케이블이 시작하는 잭이 울릴 수 있다(`Patchbay_jack_rings.can_ring`). 관측자가 사건을 내는 잭이다. Add-on 잭은 패치가 이름을 댄 Add-on 이 설치돼 있다고 치고 본다.

시나리오에는 검사가 하나 더 걸린다. 시험 안에 시나리오마다 시작 그룹과 끝 그룹을 적어 두고, 시작에서 앞으로 가는 케이블만 따라가면 끝에 닿는지 본다.
반려(`verdict_rejected`, `verdict_stopped`)와 `carry` 케이블은 앞으로 가는 길로 세지 않는다. 지금 시나리오에는 반려 케이블이 없지만, 누가 더하더라도 끝에 닿는 길로 세지 않게 막아 둔다. 이 케이블들도 시작에서 닿는 모듈에서 출발해야 한다.

검사가 실제로 실패하는지 확인하려고 픽스처를 일부러 깨 봤다. dune 없이 ocamlfind 로 컴파일한 시험에서 아래 경우 모두 실패했다. 2026-12-11 에 지금 픽스처로 다시 쟀다.

| 깬 방법 | 실패한 검사 |
|---|---|
| 민원의 `c-assign` 시작을 아무도 먹이지 않는 그룹으로 바꿈 | 시작에서 끝에 닿는지 |
| 민원의 마지막 케이블 도착을 없는 그룹으로 바꿈 | 시작에서 끝에 닿는지 |
| 민원의 `c-assign` 시작을 `schedule:daily.out.tick` 으로 바꿈 | 잭이 울릴 수 있는지, 시작에서 끝에 닿는지 |
| 민원의 `c-assign` `wake` 에 없는 낱말을 씀 | 서버 파서. 파일을 읽지 못해 그 디렉터리의 뒤 검사도 모두 실패한다 |
| 민원의 승인 케이블을 `carry` 로 바꿈 | 시작에서 끝에 닿는지 |

이 시험은 패치의 모양과 잭의 이름만 본다. 엔진을 돌리지는 않는다.

### 4.1 엔진으로 걸어 보는 시험

`test/test_patchbay_scenarios_walk.ml` 은 시나리오를 엔진(`Patchbay_engine.step_trigger`)에 올린다. 그룹마다 쉬는 구성원과 바쁜 구성원 명단을 주고, 생산자가 올리는 봉투(`Task_moved`, `Verdict_given`, `Check_finished`)를 차례로 넣어서 어느 Keeper 가 어느 케이블로 어떤 깨움 방식으로 깨어나는지 읽는다.

- 시나리오마다 한 번 걸어서 모든 케이블이 어딘가에서 울리는지 본다. 한 번도 안 울리는 케이블이 있으면 실패한다. 네 시나리오 모두.
- 재무 한 곳의 제출만으로 결재권자 그룹이 깨어난다(결재). 수집 한 곳의 제출만으로 대사 그룹이 깨어난다(결산). 둘이나 셋이 모두 올 때까지 기다리지 않는다.
- 반려는 패치 안에서 아무도 깨우지 않는다(민원).
- 명단에 없는 Keeper 가 한 제출이나 판정은 아무도 깨우지 않는다(민원).
- 두 그룹에 모두 속한 Keeper 는 자기가 넘긴 일로 깨어난다. `exclude_actor` 가 꺼져 있을 때다(민원).
- 고치면 나아질 실패는 세 번을 이어서 나도 아무도 깨우지 않는다. 줄지 않은 실패, 검사가 스스로 멈춘 끝, 판정이 아닌 출력, 한도를 넘긴 실행은 책상 책임자를 깨운다(안내 페이지).
- 다른 그룹의 검사가 끝나면 같은 Keeper 가 돌렸어도 아무도 깨우지 않는다(안내 페이지).

괄호가 없는 항목은 네 시나리오에서 확인했다. 괄호에 시나리오를 적은 항목은 그 시나리오에서만 확인했다. 앞의 세 시나리오는 케이블 모양이 같아서 나머지 둘도 같을 것으로 읽히지만, 시험은 보지 않았다.

이 시험이 보지 못하는 것:

- 명단은 걷는 내내 그대로여서 깨어난 구성원이 바쁜 상태로 바뀌지 않는다.
- `owner_of_subject` 가 늘 `None` 을 돌려준다. `route_owner` 로 가는 케이블은 원 담당자를 찾지 않고 쉬는 구성원 하나를 고른다. 반려를 원 작성자에게 돌려주는 동작은 이 시험의 범위 밖이다.
- 깨움의 순서와 어느 사건으로 깨웠는지는 비교하지 않는다. Keeper, 케이블, 깨움 방식과 개수만 본다.
- 깨움을 틱마다 합치는 일과 깨어난 Keeper 가 하는 일은 엔진 밖이다(6절).
- 실패가 줄었는지는 봉투에 이미 적혀 있다. 기록에서 그것을 세는 일과, 줄지 않은 실패가 책임자의 큐에 닿는 것은 `test/test_keeper_check_run.ml` 이 본다.
- 같은 사건이 두 번 오는 경우는 걷지 않는다. 엔진은 두 번 다 전한다. Keeper 로 바로 가는 케이블은 받는 Keeper 의 큐가 사건 id 로 한 번만 받는다(`test/test_patchbay_runtime.ml`). `dispatch_one` 은 그 사건을 이미 받은 구성원(`took_event`)이 있으면 상태가 바뀌었어도 그 구성원을 먼저 고른다(`chosen_member`, `test/test_patchbay_runtime.ml` `test_an_event_routed_again_reaches_the_member_that_took_it`). 그 구성원의 큐가 두 번째를 받지 않는다. 다만 그 구성원의 큐나 턴 기록을 읽지 못해 받았는지 알 수 없을 때에만 다른 구성원이 한 번 더 받을 수 있다.

이 시험도 실패하는지 확인하려고 픽스처를 일부러 깨 봤다. dune 없이 ocamlfind 로 컴파일한 시험이고, 2026-12-11 에 지금 픽스처로 다시 쟀다.

| 깬 방법 | 실패한 시험 |
|---|---|
| 민원의 `c-assign` 을 `at_tick` 으로 바꿈 | 모든 케이블이 울리는지, 두 그룹에 속한 Keeper |
| 민원의 승인 케이블을 지움 | 모든 케이블이 울리는지 |
| 민원에 반려 → `route_owner` 케이블을 더함 | 모든 케이블이 울리는지, 반려는 아무도 깨우지 않는지 |
| 민원에 회신 창구의 제출에서 시작하는 케이블을 더함(걷는 동안 아무도 울리지 않는다) | 모든 케이블이 울리는지 |
| 결산의 `c-sales-in` 을 `now` 로 바꿈 | 모든 케이블이 울리는지, 수집 한 곳만으로 대사가 깨어나는지 |
| 결산의 `c-ask-cost` 를 지움 | 모든 케이블이 울리는지 |
| 결재의 `c-legal-done` 도착을 `records-office` 로 바꿈 | 모든 케이블이 울리는지 |
| 민원의 `c-assign` 에 `exclude_actor = true` | 두 그룹에 속한 Keeper |

## 5. 지금 패치가 할 수 없는 일

### 5.1 시작점

앞의 세 시나리오는 그룹의 `task_submitted` 에서, 안내 페이지는 작성자의 검사가 끝날 때 시작한다. 현실의 시작점은 다르다.
민원은 메신저로 들어오고, 결산은 달이 바뀔 때 시작하고, 결재 문서는 문서가 올라올 때 시작한다.
메신저와 문서 올림은 서버에서 잭을 울리는 사건이 없다. 정해 둔 때는 예약 회차로 울릴 수 있다.

읽은 방법: 잭 하나씩 `Patchbay_jack_rings.can_ring` 이 패치 밖의 잭에 내는 답을 코드에서 읽었다. 관측자가 낸 사건이 그 잭을 울리는지(`Patchbay_producer.produces`)로 정해진다. 시험으로 다시 재지는 않았다.

| 울린다 | 울리지 않는다 |
|---|---|
| `domain:tasks.out.task_submitted`, `task_done` | `tool:<이름>.out.called` |
| `domain:verifier.out.verdict_approved` | `connector:slack.out.message_received`, `connector:discord.out.mention_received` (문법에 없는 잭) |
| `keeper:<이름>.out.turn_closed`, `check_*` | `domain:artifacts.out.artifact_published`, `domain:candle.out.payout_recorded` (문법에 없는 잭) |
| `group:<id>.out.task_submitted`, `verdict_*`, `check_*`, `all_idle` | `schedule:<id>.out.completed` (문법에 없는 포트) |
| `tool:<이름>.out.succeeded`, `failed` | |
| `domain:goals.out.completed`, `goal:<id>.out.completed` | |
| `schedule:<id>.out.tick` | |
| `domain:board.out.post_published` | |
| `fusion:<id>.out.settled` | |

- 메신저로 받은 민원은 그룹의 Keeper 가 먼저 일을 제출해야 패치가 움직인다.
- 매달 시작하는 결산은 예약 회차로 깨울 수 있다. `delivery = "patchbay"` 인 키퍼 깨움 예약을 만들고, `schedule:<id>.out.tick` 을 그 예약이 깨우는 Keeper 의 `in.inbox` 에 꽂는다.
  - 회차는 그 Keeper 한 명의 받은함으로만 간다. 그룹 잭으로 가는 케이블은 회차를 받지 않는다.
  - 그래서 깨어난 Keeper 가 `finance-office` 에서 일을 제출해야 시나리오의 케이블이 이어진다.
- `docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md` §7.4 는 생산자 없는 `Connector`·`Artifact`·`Candle` 을 계약에서 지웠다. 그 잭은 파서가 거절한다. 예약·Board·Fusion·Goal 잭은 생산자가 있어 울린다.

### 5.2 표현하지 못하는 흐름

아래는 코드에서 읽은 것이다. 엔진을 돌려 확인한 것은 따로 적었다.

- **둘 다 끝나야 다음으로 가는 흐름.** 케이블은 사건 하나를 받는 쪽에 전할 뿐이다. 여러 사건이 다 올 때까지 모아 두는 곳이 엔진에 없다. 같은 task 에는 승인 판정이 한 번뿐이라 재무와 법무가 같은 문서에 따로 승인할 수도 없다. 그래서 결재 시나리오의 결재권자 그룹은 재무와 법무가 각각 제출할 때마다 한 번씩, 두 번 깨어난다(엔진 시험으로 확인). 결산 시나리오는 `at_tick` 으로 모은다.
- **단계마다 반려해 앞 단계로 되돌리는 흐름.** 반려는 판정 권한이 task 에 내리는 것뿐이고, masc 가 그 task 를 낸 Keeper 에게 전한다. 팀장이나 재무가 이 기안은 안 된다고 다른 그룹으로 보내는 신호는 없다.
- **기다렸다가 통과하는 흐름.** 케이블에는 조건이 맞을 때까지 사건을 붙잡아 두는 장치가 없다. `when` 필터는 맞지 않는 사건을 지나칠 뿐이다. 케이블의 `gate` 와 Gate 유틸리티도 사건이 올 때 조건을 한 번 읽는다. 닫혀 있으면 그 사건은 전하지 않고 통과 기록에 한 줄만 남긴다. 모두 바쁠 때 `dispatch_one` 은 바쁜 구성원 한 명의 큐에 넣는다. 그 구성원이 하던 턴을 끝낸 뒤 읽는다(엔진 시험으로 확인).
- **시간이 지나도 움직이지 않는 일을 잡는 흐름.** 시간만으로 울리는 잭은 예약 회차(`schedule:<id>.out.tick`) 하나다(`patchbay_signal.mli` `trigger_fact` 의 `Schedule_tick`). 회차는 예약이 정한 Keeper 의 받은함으로만 간다. 그 Keeper 가 깨어나 멈춘 일을 찾아야 한다. 일이 멈췄다는 것을 보고 울리는 잭은 없다.

## 6. 서버 쪽에서 아직 확인하지 못한 것

엔진 시험이 보지 못하는 것이다. 코드에서 읽은 것이고, 시험으로 확인하기 전까지 확인된 사실로 쓰지 않는다.

- 반려가 작업을 낸 Keeper 의 큐에 이유와 함께 들어가 그 Keeper 를 깨우는 것은 판정을 처리하는 쪽(`completion_authority_wakeup.ml`)이다. 1절의 설명은 그 코드에서 읽었다.
- 서버는 레지스트리에 없거나 돌지 않는 Keeper 를 멈춘 구성원으로 읽는다(`patchbay_runtime.ml` `keeper_status`). `dispatch_one` 은 쉬는 구성원도 바쁜 구성원도 없을 때만 멈춘 구성원을 고른다. 그 줄은 Keeper 를 다시 띄울 때까지 큐에서 기다린다.
- 엔진은 `at_tick` 케이블마다 깨움 하나를 낸다. 시험으로 확인한 것은 여기까지다. 한 틱에 한 번으로 합쳐 깨우는지는 확인하지 못했다. 틱 길이는 `runtime.toml` 의 `heartbeat.turn_tick_sec` 가 정한다.
- `carry` 줄이 받는 Keeper 의 큐에 들어가는 것은 `test/test_patchbay_runtime.ml` 이 본다. 다음 자율 턴이 그 줄을 읽는 것은 코드에서 읽었다(`keeper_world_observation.ml`, `keeper_unified_prompt.ml`). 실제 턴으로 보지는 않았다.
- 깨어난 Keeper 가 실제로 일을 제출하는지는 Keeper 가 정한다. 패치는 깨울 뿐이다.

## 7. 다음 확인

6절은 Keeper 를 흉내 내는 하네스로 서버 쪽까지 돌려야 닫힌다. 그 전까지 6절 항목은 확인된 사실로 쓰지 않는다.
