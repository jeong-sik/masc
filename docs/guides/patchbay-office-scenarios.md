# 패치베이 사무 시나리오: 민원 처리, 결재 문서, 월말 결산

사무실에서 실제로 하는 일을 패치로 옮겼을 때 흐름이 읽히는지, 어디서 막히는지 확인한 기록이다.
패치 세 개는 `test/fixtures/patchbay_scenarios/` 에 있고, 서버 시험 둘이 매번 읽는다. 하나는 서버 파서로 읽고, 하나는 엔진에 올려 걸어 본다.
사용법은 [patchbay-walkthrough.md](patchbay-walkthrough.md), 예제 여섯 개는 `docs/examples/patches/` 에 있다.

## 1. 이 서버에서 잭과 케이블이 뜻하는 것

시나리오를 처음 쓸 때 케이블 뜻을 잘못 읽은 곳이 여럿이었다. 코드에서 읽은 뜻은 아래와 같다.

| 잭·케이블 | 뜻 | 근거 |
|---|---|---|
| `group:G.out.task_submitted` | G 의 Keeper 가 일을 제출해 검증을 요청했다. task 를 만든 것이 아니다. | `patchbay_runtime.ml` `task_move_of_action` |
| `group:G.out.verdict_approved` `verdict_rejected` | G 의 Keeper 가 제출한 task 에 판정 권한이 판정을 냈다. 판정을 낸 쪽이 아니라 제출한 쪽의 그룹에서 울린다. | `workspace_task_lifecycle_laws.ml` `vd_producer = assignee` |
| `group:G.out.stalled` | G 로 들어오는 케이블이 같은 건을 같은 지문(revision digest)으로 다시 가져왔다. 그 전달은 막히고 G 의 `stalled` 만 오른다. 시간이 지나도 움직이지 않는 것은 잡지 않는다. | `patchbay_engine.ml` `deliver_guarded`, `emit_stalled` |
| `…in.dispatch_one` | 쉬는 구성원 한 명을 돌아가며 깨운다. 모두 바쁘면 그룹 inbox 에 쌓았다가 쉬는 구성원이 생기면 꺼낸다. | `dispatch_one_in_group` |
| `…in.route_owner` | 그 건의 담당자가 그룹에 있으면 담당자를 깨운다. 없으면 `dispatch_one` 처럼 한다. | `patchbay_engine.ml` |
| `wake = "now"` `"at_tick"` `"carry"` | 즉시 깨운다. 다음 틱에 모아서 깨운다. 깨우지 않고 그 Keeper 의 다음 턴 문맥에 넣는다. | `keeper_turn.ml` 의 `carry_context_text`, #58069 |
| `join` | 슬롯이 모두 차면 한 번 열린다. 같은 subject 의 도착끼리만 묶는다. subject 는 task 사건이면 task id, 도구 사건이면 도구 이름, `turn_closed` 면 Keeper 이름, addon 출력이면 출력 id, `all_idle` 이면 그룹 id 다. | `patchbay_engine.ml` `join_arrivals`, `patchbay_producer.ml` `subject_key` |
| `gate` | 지금 조건이 맞을 때만 통과시킨다. 닫혀 있으면 그 신호는 사라진다. | `patchbay_engine.ml` 게이트 분기 |

`stalled` 는 케이블이 꽂힌 Keeper 나 그룹에서 오른다. add-on 이나 Fusion 으로 가는 케이블은 케이블이 시작한 모듈에서 오른다(`deliver_cable` 이 `deliver_guarded` 에 넘기는 `stall_at`). 지문은 사건마다 다르게 만든다.

- 제출: task id, 동작, 그리고 이동이 말하는 것(가는 상태, 그 상태의 수행자, 메모, 사유, 핸드오프 digest)으로 만든다. 판정이 낸 완료는 판정한 주체도 넣는다. 출발 상태와 걸린 시간은 넣지 않는다. 변경 없이 다시 제출하면 지문이 같다(`patchbay_runtime.ml` `task_move_revision_digest`, 읽는 값은 `Workspace_hooks.Task_moved`).
- 판정: task id, 검증 id, 판정 값(승인·반려)으로 만든다(`patchbay_producer.ml`). 한 task 를 다시 검증하면 검증 id 가 새로 생겨 지문이 달라서, 같은 판정이 중복 전달될 때만 지문이 같다.

그래서 같은 일이 변경 없이 되돌아오는 것은 제출 케이블이 꽂힌 그룹에서만 잡힌다. 판정 케이블이 꽂힌 그룹에서 `stalled` 를 꺼내면 중복 전달이 아닌 한 울리지 않는다. 서버 템플릿 `make-and-review` 가 막힘 케이블을 두지 않은 것도 같은 이유다.

판정 권한은 시스템 LLM 에이전트나 사람 운영자(`SYSTEM_LLM_AGENT`, `HUMAN_OPERATOR`)다. 패치 안의 그룹이 아니다.
검토자·결재권자·통제 담당의 승인은 그룹이 아니라 이 판정으로 들어온다. 그룹의 Keeper 는 제출만 한다.
판정이 승인이면 task 는 끝나고, 반려면 같은 담당자의 진행 중으로 돌아간다. 한 task 에 승인 판정은 한 번만 내릴 수 있다.

반려는 패치 없이도 masc 가 작업을 낸 Keeper 의 큐에 이유와 함께 넣고 깨운다. 사람 운영자의 반려는 바로, 시스템 LLM 판정 권한의 반려는 다음 틱에 깨운다(`completion_authority_wakeup.ml`, `keeper_heartbeat_laws.ml` 의 `stimulus_wake_policy_of`). 승인도 그 Keeper 의 큐에 들어가지만 `carry` 라서 깨우지 않고 다음 턴에 같이 읽힌다. 그래서 승인 뒤에 다음 그룹을 깨우려면 `verdict_approved` 케이블이 필요하고, 반려에는 케이블이 필요 없다. 반려 케이블로 같은 담당자를 `route_owner` 에 꽂으면 그 Keeper 가 한 번 더 깨어난다.

## 2. 흐름은 같고 내용물만 다르다

세 시나리오는 같은 세 동작으로 짜인다. 바뀌는 것은 그룹 이름과 그 그룹에 앉힐 Keeper 뿐이다.

| 동작 | 케이블 | 민원 처리 | 결재 문서 | 월말 결산 |
|---|---|---|---|---|
| 인계 | `out.task_submitted` → `in.dispatch_one` | 접수 → 창구 → 부서 담당 | 기안 → 팀장 → 재무·법무 → 결재권자 | 결산 담당 → 수집 셋 → 대사 |
| 승인 | `out.verdict_approved` → `in.dispatch_one` | 회신 창구 | 기록물 담당(시행) | 보고 담당 |
| 정체 | `out.stalled` → `in.dispatch_one` | `duty-leads` | `executives` | `cfo-office` |

반려 케이블은 두지 않는다. masc 가 반려를 작업을 낸 Keeper 의 큐에 이유와 함께 이미 넣고 깨운다.

정체 케이블은 인계를 받는 그룹에서 꺼낸다. 민원은 부서 담당, 결재는 팀장, 결산은 결산 리더다. 앞 그룹이 같은 일을 변경 없이 다시 넘기면 받는 그룹은 다시 깨어나지 않고 상급 그룹이 깨어난다.

## 3. 시나리오

### 3.1 민원 처리 (`01-civil-complaint.toml`)

```mermaid
flowchart LR
  inbox["complaint-inbox"] -->|제출| intake["intake-desk"]
  intake -->|제출| dept["dept-handlers"]
  dept -->|판정 승인| reply["reply-desk"]
  dept -.->|같은 민원 반복| leads["duty-leads"]
```

접수 그룹이 제출하면 창구가 분류하고, 부서 담당이 답변을 쓴다. 답변 task 가 승인되면 회신 창구가 보낸다.
창구가 같은 민원을 변경 없이 다시 넘기면 부서 담당은 다시 깨우지 않고 당직 책임자가 깨어난다.

### 3.2 결재 문서 (`02-approval-document.toml`)

```mermaid
flowchart LR
  drafters -->|제출| leads["team-leads"]
  leads -->|제출| fin["finance-desk"]
  leads -->|제출| legal["legal-desk"]
  fin -->|제출| approvers
  legal -->|제출| approvers
  approvers -->|판정 승인| records["records-office"]
  leads -.->|같은 기안 반복| exec["executives"]
```

팀장이 제출하면 재무와 법무가 동시에 일한다. 두 곳이 각자 제출하면 결재권자 그룹이 깨어난다.
결재권자의 task 가 승인되면 기록물 담당이 시행한다.
기안자가 같은 기안을 변경 없이 다시 올리면 팀장은 다시 깨우지 않고 임원이 깨어난다.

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
  leads -.->|같은 결산 반복| cfo["cfo-office"]
```

수집 세 곳의 제출은 각각 `at_tick` 으로 대사 그룹을 깨운다. 엔진은 제출마다 깨움 하나를 낸다. 한 틱에 한 번으로 합쳐 깨우는지는 서버의 깨움 처리 쪽이라 확인하지 못했다(6절). 셋이 모두 왔는지는 보지 않는다.
결산 담당이 같은 결산을 변경 없이 다시 열면 결산 리더는 다시 깨우지 않고 CFO 실이 깨어난다.

## 4. 시험이 확인하는 것

`test/test_patchbay_example_patches.ml` 이 `docs/examples/patches/` 와 이 디렉터리에 같은 다섯 검사를 건다.

- 디렉터리가 비어 있지 않다.
- 서버 파서(`Patchbay_toml.parse_toml`)가 읽는다. 없는 잭이나 없는 슬롯도 여기서 걸린다.
- 쓴 뒤 다시 읽으면 같은 패치다.
- 모든 케이블이 시작하는 잭을 울리는 사건이 서버에 있다(`Patchbay_producer.produces`, 또는 엔진이 올리는 `stalled` 와 유틸리티).
- 모든 `join` 슬롯에 케이블이 꽂혀 있다.

시나리오에는 검사가 하나 더 걸린다. 시험 안에 시나리오마다 시작 그룹과 끝 그룹을 적어 두고, 시작에서 앞으로 가는 케이블만 따라가면 끝에 닿는지 본다.
반려(`verdict_rejected`), `carry`, `stalled` 케이블은 앞으로 가는 길로 세지 않는다. 지금 시나리오에는 반려 케이블이 없지만, 누가 더하더라도 끝에 닿는 길로 세지 않게 막아 둔다. 이 케이블들도 시작에서 닿는 모듈에서 출발해야 한다.

검사가 실제로 실패하는지 확인하려고 픽스처를 일부러 깨 봤다. ocamlfind 로 컴파일한 바이트코드 시험에서 아래 경우 모두 실패했다. 이 표의 마지막 세 줄을 뺀 앞 네 줄은 시나리오를 현재 모양으로 고치기 전 픽스처에서 쟀다.

| 깬 방법 | 실패한 검사 |
|---|---|
| 케이블 시작을 아무도 먹이지 않는 그룹으로 바꿈 | 시작에서 끝에 닿는지 |
| 마지막 케이블의 도착을 없는 그룹으로 바꿈 | 시작에서 끝에 닿는지 |
| 케이블 시작을 `schedule:daily.out.tick` 으로 바꿈 | 잭을 울리는 사건이 있는지 |
| `wake` 에 없는 낱말을 씀 | 서버 파서 |
| 끝으로 가는 승인 케이블을 `stalled` 에서 시작하게 바꿈 | 시작에서 끝에 닿는지 |
| 끝으로 가는 승인 케이블을 `carry` 로 바꿈 | 시작에서 끝에 닿는지 |
| 예제 05 에서 `join` 슬롯 하나의 케이블을 지움 | `join` 슬롯에 케이블이 있는지 |

이 시험은 패치의 모양과 잭의 이름만 본다. 엔진을 돌리지는 않는다.

### 4.1 엔진으로 걸어 보는 시험

`test/test_patchbay_scenarios_walk.ml` 은 시나리오를 엔진(`Patchbay_engine.step_trigger`)에 올린다. 그룹마다 쉬는 구성원과 바쁜 구성원 명단을 주고, 생산자가 올리는 봉투(`Task_moved`, `Verdict_given`)를 차례로 넣어서 어느 Keeper 가 어느 케이블로 어떤 깨움 방식으로 깨어나는지 읽는다.

- 시나리오마다 한 번 걸어서 모든 케이블이 어딘가에서 울리는지 본다. 한 번도 안 울리는 케이블이 있으면 실패한다. 세 시나리오 모두.
- 같은 일을 변경 없이 다시 제출하면 받는 그룹 대신 상급 그룹이 깨어난다. 세 시나리오 모두.
- 같은 판정이 두 번 전달되면 다음 그룹은 한 번만 깨어난다. 세 시나리오 모두.
- 재무 한 곳의 제출만으로 결재권자 그룹이 깨어난다(결재). 수집 한 곳의 제출만으로 대사 그룹이 깨어난다(결산). 둘이나 셋이 모두 올 때까지 기다리지 않는다.
- 반려는 패치 안에서 아무도 깨우지 않는다(민원).
- 명단에 없는 Keeper 가 한 제출이나 판정은 아무도 깨우지 않는다(민원).
- 검증 id 가 다른 승인은 반복이 아니다(민원). 서버는 한 task 에 승인을 한 번만 받아서, 서버가 내는 순서가 아니라 지문 규칙을 확인한다.
- 쉬는 구성원이 둘이면 번갈아 깨운다(민원).
- 받는 그룹이 모두 바쁘면 inbox 에 쌓고, 구성원이 쉬게 되면 꺼내서 깨운다(민원).
- 두 그룹에 모두 속한 Keeper 는 자기가 넘긴 일로 깨어난다. `exclude_actor` 가 꺼져 있을 때다(민원).

괄호가 없는 항목은 세 시나리오에서 확인했다. 괄호에 시나리오를 적은 항목은 그 시나리오에서만 확인했다. 세 시나리오의 케이블 모양이 같아서 나머지 둘도 같을 것으로 읽히지만, 시험은 보지 않았다.

이 시험이 보지 못하는 것:

- 명단은 걷는 내내 그대로여서 깨어난 구성원이 바쁜 상태로 바뀌지 않는다.
- `owner_of_subject` 가 늘 `None` 을 돌려준다. `route_owner` 로 가는 케이블은 원 담당자를 찾지 않고 쉬는 구성원 하나를 고른다. 반려를 원 작성자에게 돌려주는 동작은 이 시험의 범위 밖이다.
- `eval_gate` 가 늘 `true` 다. 세 시나리오에는 게이트가 없다.
- 깨움의 순서와 어느 사건으로 깨웠는지는 비교하지 않는다. Keeper, 케이블, 깨움 방식과 개수만 본다.
- 깨움을 틱마다 합치는 일과 깨어난 Keeper 가 하는 일은 엔진 밖이다(6절).

이 시험도 실패하는지 확인하려고 픽스처를 일부러 깨 봤다. scratch 에서 컴파일한 바이트코드 시험이다.

| 깬 방법 | 실패한 시험 |
|---|---|
| 민원의 `c-assign` 을 `at_tick` 으로 바꿈 | 모든 케이블이 울리는지, 번갈아 깨우기, 두 그룹에 속한 Keeper, 바쁜 그룹의 inbox |
| 민원의 승인 케이블을 지움 | 모든 케이블이 울리는지, 다시 검증한 승인, 승인 두 번 |
| 민원에 반려 → `route_owner` 케이블을 더함 | 모든 케이블이 울리는지, 반려는 아무도 깨우지 않는지 |
| 민원의 막힘 케이블을 넘기는 쪽 `intake-desk` 에서 시작하게 바꿈 | 모든 케이블이 울리는지 |
| 민원의 막힘 케이블을 승인을 받는 `reply-desk` 에서 시작하게 바꿈 | 모든 케이블이 울리는지, 승인 두 번 |
| 아무것도 울리지 않는 케이블을 더함 | 모든 케이블이 울리는지 |
| 결산의 `c-sales-in` 을 `now` 로 바꿈 | 모든 케이블이 울리는지, 수집 한 곳만으로 대사가 깨어나는지 |
| 결산의 `c-ask-cost` 를 지움 | 모든 케이블이 울리는지 |
| 결재의 `c-legal-done` 도착을 `executives` 로 바꿈 | 모든 케이블이 울리는지 |
| 결재의 막힘 케이블을 지움 | 모든 케이블이 울리는지 |
| 결산의 막힘 케이블을 `reconcilers` 에서 시작하게 바꿈 | 모든 케이블이 울리는지 |
| 민원의 `c-assign` 에 `exclude_actor = true` | 두 그룹에 속한 Keeper |

## 5. 지금 패치가 할 수 없는 일

### 5.1 시작점

세 시나리오는 모두 그룹의 `task_submitted` 에서 시작한다. 현실의 시작점은 다르다.
민원은 메신저로 들어오고, 결산은 달이 바뀔 때 시작하고, 결재 문서는 문서가 올라올 때 시작한다.
이 시작점들은 서버에서 잭을 울리는 사건이 없다.

잰 방법: 잭 하나씩 케이블 시작에 놓고 `Patchbay_producer.produces` 와 시험의 `rung_by_the_engine` 으로 물었다. 시험과 같은 함수다.
기준은 `origin/main` `6d155234c3c` 에 이 브랜치를 얹은 상태다.

| 울린다 | 울리지 않는다 |
|---|---|
| `domain:tasks.out.task_submitted`, `task_done` | `connector:slack.out.message_received`, `connector:discord.out.mention_received` |
| `domain:verifier.out.verdict_approved` | `schedule:<id>.out.tick`, `completed` |
| `keeper:<이름>.out.turn_closed` | `domain:board.out.post_published` |
| `group:<id>.out.task_submitted`, `verdict_*`, `all_idle` | `domain:goals.out.completed` |
| `tool:<이름>.out.succeeded` | `fusion:<id>.out.settled` |
| `group:<id>.out.stalled`(엔진이 올림) | `domain:artifacts.out.artifact_published`, `domain:candle.out.payout_recorded` |

- 메신저로 받은 민원은 그룹의 Keeper 가 먼저 일을 제출해야 패치가 움직인다.
- 매달 자동으로 시작하는 결산은 만들 수 없다. 누가 `finance-office` 에서 제출해야 한다.
- `docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md` 의 2026-12-08 개정은 생산자 없는 `Schedule`·`Connector`·`Artifact`·`Candle` 을 계약에서 지웠다. 위 표는 같은 사실을 시험으로 다시 잰 것이고, `board`·`goals`·`fusion` 의 잭도 울리지 않는다고 나왔다.

### 5.2 표현하지 못하는 흐름

아래는 코드에서 읽은 것이다. 엔진을 돌려 확인한 것은 따로 적었다.

- **둘 다 끝나야 다음으로 가는 흐름.** `join` 은 subject 가 같은 도착끼리만 묶는다. task 사건의 subject 는 task id 라서, 서로 다른 Keeper 가 제출한 task 는 같은 슬롯 묶음에 들어가지 않는다. 같은 task 에는 승인 판정이 한 번뿐이라 재무와 법무가 같은 문서에 따로 승인할 수도 없다. 그래서 결재 시나리오의 결재권자 그룹은 재무와 법무가 각각 제출할 때마다 한 번씩, 두 번 깨어난다(엔진 시험으로 확인). 결산 시나리오는 `join` 대신 `at_tick` 으로 모은다.
- **단계마다 반려해 앞 단계로 되돌리는 흐름.** 반려는 판정 권한이 task 에 내리는 것뿐이고, masc 가 그 task 를 낸 Keeper 에게 전한다. 팀장이나 재무가 이 기안은 안 된다고 다른 그룹으로 보내는 신호는 없다.
- **기다렸다가 통과하는 흐름.** `gate` 는 조건이 닫혀 있으면 그 신호를 다음 케이블로 보내지 않는다. 닫힌 경우 분기는 `(st, [])` 로 끝나고(`patchbay_engine.ml`), 보류하거나 다시 시도하는 곳은 `eval_gate` 호출처 세 곳에 없다. 결재 문서와 결산은 신호가 사라지면 일이 아무에게도 가지 않아서 세 시나리오는 게이트를 쓰지 않는다. 모두 바쁠 때 기다려야 하면 게이트 대신 `dispatch_one` 을 쓴다. 바쁜 동안 그룹 inbox 가 항목을 들고 있다(엔진 시험으로 확인).
- **시간이 지나도 움직이지 않는 일을 잡는 흐름.** `stalled` 는 같은 지문이 되풀이될 때만 오른다. 반려와 재제출이 도는 고리는 재제출이 변경 없이 되풀이될 때만 제출을 받는 쪽에서 잡힌다. 판정은 검증마다 지문이 달라서 판정 쪽에서는 잡지 못한다.

`gate` 의 조건 둘은 이렇게 읽힌다.

- `group_has_idle:<그룹>` 은 구성원 중 하나라도 쉬는 중이면 열린다(`patchbay_runtime.ml` `make_eval_gate`).
- `approval_clear` 는 이 서버에 운영자 승인을 기다리는 Keeper 도구 호출이 하나도 없을 때만 열린다. 승인 목록을 읽다 실패해도 닫힌 것으로 본다(`preload_approvals_clear`). 한 문서나 한 결산의 승인이 아니다.

## 6. 서버 쪽에서 아직 확인하지 못한 것

엔진 시험이 보지 못하는 것이다. 코드에서 읽은 것이고, 시험으로 확인하기 전까지 확인된 사실로 쓰지 않는다.

- 반려가 작업을 낸 Keeper 의 큐에 이유와 함께 들어가 그 Keeper 를 깨우는 것은 판정을 처리하는 쪽(`completion_authority_wakeup.ml`)이다. 1절의 설명은 그 코드에서 읽었다.
- 서버는 레지스트리에 없는 Keeper(멈춘 Keeper)를 쉬는 중으로 읽는다(`patchbay_runtime.ml` `keeper_status`). 그룹 구성원이 모두 멈춰 있어도 `dispatch_one` 후보에 들고 `group_has_idle` 이 열린다.
- 엔진은 `at_tick` 케이블마다 깨움 하나를 낸다. 시험으로 확인한 것은 여기까지다. 한 틱에 한 번으로 합쳐 깨우는지는 확인하지 못했다. 틱 길이는 `runtime.toml` 의 `heartbeat.turn_tick_sec` 가 정한다.
- `carry` 글이 받는 Keeper 의 다음 턴 문맥에 들어가는 것은 코드로 확인했다(`keeper_turn.ml`, `keeper_unified_turn.ml`). `patchbay-walkthrough.md` 에 아직 그 동작이 없다고 적힌 줄은 낡았다. 자율 턴이 먼저 돌면 `carry` 가 사라질 수 있다는 지적은 확인하지 못했다.
- 깨어난 Keeper 가 실제로 일을 제출하는지는 Keeper 가 정한다. 패치는 깨울 뿐이다.

## 7. 다음 확인

엔진 v3 가 병합되면 `test_patchbay_scenarios_walk` 가 그대로 통과하는지가 첫 확인이다. 통과하지 않으면 시나리오가 아니라 엔진이 바뀐 것이다.
6절은 Keeper 를 흉내 내는 하네스로 서버 쪽까지 돌려야 닫힌다. 그 전까지 6절 항목은 확인된 사실로 쓰지 않는다.
