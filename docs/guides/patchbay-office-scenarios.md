# 패치베이 사무 시나리오: 민원 처리, 결재 문서, 월말 결산

사무실에서 실제로 하는 일을 패치로 옮겼을 때 흐름이 읽히는지, 어디서 막히는지 확인한 기록이다.
패치 세 개는 `test/fixtures/patchbay_scenarios/` 에 있고, 서버 시험이 매번 읽는다.
사용법은 [patchbay-walkthrough.md](patchbay-walkthrough.md), 예제 여섯 개는 `docs/examples/patches/` 에 있다.

## 1. 흐름은 같고 내용물만 다르다

세 시나리오는 같은 다섯 동작으로 짜인다. 바뀌는 것은 그룹 이름과 그 그룹에 앉힐 Keeper 뿐이다.

| 동작 | 케이블 | 민원 처리 | 결재 문서 | 월말 결산 |
|---|---|---|---|---|
| 접수 | `group:<입구>.out.task_submitted` | `complaint-inbox` | `drafters` | `finance-office` |
| 배정 | `….in.dispatch_one` | 접수 창구 → 부서 담당 | 기안자 → 팀장 | 결산 담당 → 수집 셋 |
| 합류 | `join` 슬롯 | 없음 | 재무·법무 둘 다 승인 | 매출·원가·재고 셋 다 제출 |
| 반려 | `verdict_rejected` → `wake = "carry"` | 담당 부서로 | 기안자에게 | 대사 담당에게 |
| 정체 | `out.stalled` → 상급 그룹 | `duty-leads` | `executives` | `cfo-office` |

반려를 `carry` 로 보내는 이유: 반려는 지금 하던 일을 끊을 일이 아니라 받는 쪽이 다음 턴에 읽을 내용이다.
접수와 승인은 `now` 로 보낸다. 기다리면 그만큼 일이 늦어진다.

## 2. 시나리오

### 2.1 민원 처리 (`01-civil-complaint.toml`)

```mermaid
flowchart LR
  inbox["complaint-inbox"] --> intake["intake-desk"]
  intake --> dept["dept-handlers"]
  dept --> reviewers["reply-reviewers"]
  reviewers -->|승인| reply["reply-desk"]
  reviewers -.->|반려, carry| dept
  dept -.->|정체| leads["duty-leads"]
```

접수 창구가 분류하고, 부서 담당이 답변 초안을 쓰고, 검토자가 승인하면 회신 창구가 보낸다.
부서가 멈추면 당직 책임자 그룹이 받는다.

### 2.2 결재 문서 (`02-approval-document.toml`)

```mermaid
flowchart LR
  drafters --> leads["team-leads"]
  leads -->|승인| fin["finance-desk"]
  leads -->|승인| legal["legal-desk"]
  fin --> join{{"co-sign (join)"}}
  legal --> join
  join --> approvers
  approvers -->|승인| records["records-office"]
  approvers -.->|정체| exec["executives"]
```

재무와 법무는 같은 승인에서 동시에 갈라진다. 둘 다 승인해야 `join` 이 열리고, 그때 결재권자 그룹이 깨어난다.
반려는 네 곳(팀장, 재무, 법무, 결재권자) 모두 기안자에게 `carry` 로 돌아간다.

### 2.3 월말 결산 (`03-month-end-close.toml`)

```mermaid
flowchart LR
  office["finance-office"] --> leads["close-leads"]
  leads --> s["sales-collectors"]
  leads --> c["cost-collectors"]
  leads --> k["stock-collectors"]
  s --> join{{"close-join"}}
  c --> join
  k --> join
  join --> rec["reconcilers"]
  rec --> ctl["controllers"]
  ctl -->|승인| rep["reporters"]
  ctl -.->|반려, carry| rec
  rec -.->|정체| cfo["cfo-office"]
```

수집 세 곳이 모두 제출해야 대사가 시작한다. 대사를 마치면 통제 담당에게 간다.

## 3. 시험이 확인하는 것

`test/test_patchbay_example_patches.ml` 이 `docs/examples/patches/` 와 이 디렉터리에 같은 검사를 건다.

- 서버 파서(`Patchbay_toml.parse_toml`)가 읽는다. 그래프 검증(없는 슬롯, 없는 분기, 잘못된 잭)도 여기서 걸린다.
- 쓴 뒤 다시 읽으면 같은 패치다.
- 모든 케이블이 시작하는 잭을 울리는 사건이 서버에 있다(`Patchbay_producer.produces`, 또는 엔진이 직접 올리는 `stalled`·유틸리티).
- 시나리오마다 시작 그룹과 끝 그룹을 시험 안에 적어 두고, 시작에서 케이블을 따라가면 끝에 닿는지, 어느 케이블도 시작에서 끊겨 있지 않은지 본다.

검사가 실제로 실패하는지 확인하려고 픽스처를 다섯 가지로 일부러 깨 봤다. 다섯 모두 시험이 실패했다.

| 깬 방법 | 실패한 검사 |
|---|---|
| 케이블 시작을 아무도 먹이지 않는 그룹으로 바꿈 | 시작에서 끝에 닿는지 |
| 마지막 케이블의 도착을 없는 그룹으로 바꿈 | 시작에서 끝에 닿는지 |
| 케이블 시작을 `schedule:daily.out.tick` 으로 바꿈 | 잭을 울리는 사건이 있는지 |
| `join` 에 없는 슬롯으로 꽂음 | 서버 파서 |
| `wake` 에 없는 낱말을 씀 | 서버 파서 |

## 4. 지금 패치가 할 수 없는 일

세 시나리오는 모두 `group:<입구>.out.task_submitted` 에서 시작한다. 현실의 시작점은 다르다.
민원은 메신저로 들어오고, 결산은 달이 바뀔 때 시작하고, 결재 문서는 문서가 올라올 때 시작한다.
이 시작점들은 서버에서 잭을 울리는 사건이 없다.

잰 방법: 잭 하나씩 케이블 시작에 놓고 `Patchbay_producer.produces` 와 `rung_by_the_engine` 으로 물었다.
시험과 같은 함수다. 기준은 `origin/main` `407d92c4dc9` 에 이 브랜치를 얹은 상태다.

| 울린다 | 울리지 않는다 |
|---|---|
| `domain:tasks.out.task_submitted`, `task_done` | `connector:slack.out.message_received`, `connector:discord.out.mention_received` |
| `domain:verifier.out.verdict_approved` | `schedule:<id>.out.tick`, `completed` |
| `keeper:<이름>.out.turn_closed` | `domain:board.out.post_published` |
| `group:<id>.out.task_submitted`, `verdict_*`, `all_idle` | `domain:goals.out.completed` |
| `tool:<이름>.out.succeeded` | `fusion:<id>.out.settled` |
| `group:<id>.out.stalled`(엔진이 올림) | `domain:artifacts.out.artifact_published`, `domain:candle.out.payout_recorded` |

결과:

- 메신저로 받은 민원은 사람이나 Keeper 가 먼저 task 로 만들어야 패치가 움직인다.
- 매달 자동으로 시작하는 결산은 만들 수 없다. 누가 `finance-office` 에서 task 를 올려야 한다.
- `docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md` 의 2026-12-08 개정은 생산자 없는 `Schedule`·`Connector`·`Artifact`·`Candle` 을 계약에서 지웠다. 위 표는 같은 사실을 시험으로 다시 잰 것이고, `board`·`goals`·`fusion` 의 잭도 울리지 않는다고 나왔다.

### 시나리오가 게이트를 쓰지 않는 이유

`gate` 는 조건이 닫혀 있으면 그 신호를 다음 케이블로 보내지 않는다. 닫힌 경우 분기는 `(st, [])` 로 끝나고(`patchbay_engine.ml`), 보류하거나 다시 시도하는 곳은 `eval_gate` 호출처 세 곳에서 찾지 못했다(읽은 바, 시험으로 확인 전).
결재 문서와 결산은 신호가 사라지면 일이 아무에게도 가지 않고 멈춘다. 그래서 세 시나리오는 게이트를 쓰지 않는다.

- `group_has_idle:<그룹>` 은 구성원 중 하나라도 쉬는 중이면 열린다(`patchbay_runtime.ml` 의 `make_eval_gate`).
- `approval_clear` 는 이 서버에 운영자 승인을 기다리는 Keeper 도구 호출이 하나도 없을 때만 열린다. 승인 목록을 읽다 실패해도 닫힌 것으로 본다(`preload_approvals_clear`). 한 문서나 한 결산의 승인이 아니다.

게이트는 닫힌 때 신호가 사라져도 되는 곳에만 쓴다. 예제 `02`(`rescue-gate`)와 `05`(`release-gate`)가 게이트를 쓴다.

## 5. 읽은 바, 시험으로 확인 전

코드를 읽고 쓴 내용이다. 서버가 실제로 이렇게 도는지는 Keeper 를 흉내 내는 시험이 있어야 확인된다.

- 같은 그룹 Keeper 가 task 를 올리면 그 그룹의 `out.task_submitted` 가 울린다(`patchbay_signal.ml` 의 `heard_at`, `patchbay_heard_at_laws.ml`).
- 검토 결과가 검토자 그룹의 `out.verdict_*` 로 오는 것은 판정을 낸 Keeper 가 그 그룹 구성원일 때뿐이다.
- `join` 은 슬롯이 모두 채워진 뒤에 한 번 열린다. 서로 다른 민원이나 문서의 신호가 같은 슬롯에서 섞이는지는 읽지 못했다. 확인 필요: 문서 두 건을 동시에 올려 슬롯이 건별로 갈리는지.
- 서버는 레지스트리에 없는 Keeper(멈춘 Keeper)를 쉬는 중으로 읽는다(`patchbay_runtime.ml` `keeper_status`). 그룹 구성원이 모두 멈춰 있어도 `group_has_idle` 이 열리고, 배정 후보에도 들어갈 수 있다.
- `carry` 로 보낸 반려는 받는 Keeper 의 다음 턴에 붙는다. 다음 턴이 오지 않는 Keeper 에게는 쌓이기만 한다.

## 6. 다음 확인

엔진 v3 가 병합되면 Keeper 를 흉내 내는 하네스로 세 시나리오를 실제로 돌려 5절을 하나씩 닫는다.
그 전까지 이 문서의 5절 항목은 확인된 사실로 쓰지 않는다.
