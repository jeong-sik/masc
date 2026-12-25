---
rfc: "a-fork-is-admitted-from-facts"
title: "Fork 는 허용 목록 없이 본선이 바쁠 때 갈라진다"
status: Draft
created: 2026-12-18
updated: 2026-12-18
author: vincent
related: ["a-keeper-branch-uses-tools-and-joins-back"]
---

# Fork 는 허용 목록 없이 본선이 바쁠 때 갈라진다

## 1. 무슨 일이 있었나

운영 Keeper 하나가 긴 턴을 도는 중에 Slack 채널 스레드에서 새 말을 들었다.
fork 로 따로 답하지 않고, 본래 턴이 끝나기를 기다렸다.
그 Keeper 가 `keeper-forks.toml` 에 없었기 때문이다.
운영자가 Keeper ID, Slack 팀 ID, 채널 ID 둘을 손으로 찾아 적은 뒤에야 fork 가 켜졌다.

## 2. Fork 는 갈래다

```
           /---- fork ----\
 본래 턴 ---------------------------->
           \------- fork -------/
```

본래 턴이 바쁠 때 온 일을 갈래로 떼어 돌리고, 끝나면 본래 턴으로 합친다.

- 가르고, 돌리고, 합치는 수명은 `proofs/keeper_fork/KeeperForkLaws.v` 의 정리로 있다.
  `eventually_joined`, `join_at_most_once`, `result_immutable` 이 그 예다.
- 언제 가르는지도 있다. `native_route` 는 본래 턴이 바쁠 때만 가르고, 한가하면 본래 턴이 직접 받는다(`native_start_iff`, `idle_keeper_answers`).

`keeper-forks.toml` 은 이 그림에 없는 조건을 더한다.

| 필드 | 더하는 조건 |
|---|---|
| `keeper_id` | 운영자가 적은 ID 와 지금 ID 가 같아야 한다 |
| `slots` | Keeper 마다 동시에 도는 갈래 수 |
| `[slack]`, `[discord]` | 운영자가 적은 채널에서만 가른다 |
| `[panels]` | 운영자가 적은 라디오 출력의 초대만 가른다 |

파일이 없으면 아무 Keeper 도 가르지 않는다.
Rocq 모델은 이 허락을 `eligible` 과 `dialogue_grant` 의 bool 입력으로 받는다.
파일에 무엇을 적어야 맞는지는 증명 밖에 있다.

## 3. 바꾸는 것

`keeper-forks.toml` 과 그것을 읽는 `Keeper_fork_policy` 를 지운다.
갈래를 열지는 지금 코드가 이미 보는 사실로 정한다.
본래 턴이 바쁜지, 방이 채널인지, 지금 owner 인지, fork 경로가 있는지, 반응 턴 kill switch 가 켜졌는지다.

### 3.1 바쁠 때만 갈라진다

Slack·Discord 대화는 이미 바쁠 때만 갈라진다(`native_route`).
라디오 패널 초대는 지금 바쁜지 보지 않는다. 파일에 적은 출력만 갈래가 되므로 드러나지 않았다.
파일을 지우면 한가한 Keeper 에게 온 초대도 모두 갈래가 된다.
패널 초대에도 같은 규칙을 둔다. 한가하면 지금처럼 본래 접수로 간다.

### 3.2 동시 실행 수

갈래의 모델 요청은 그 Keeper 의 lane 경로로 간다(`Keeper_turn_driver.run_fork` → `run_named ~runtime_id`).
동시 실행 수는 그 runtime 의 실행 한도가 정한다.

- Agent Core runtime 은 이미 공급자 대기열을 거친다. 대기열은 endpoint 와 자격 증명, 또는 admission 계정 단위로 프로세스 전체에 하나다.
- Claude Code·ACP 같은 공식 클라이언트 runtime 은 지금 갈래가 계정 자리를 잡지 않는다. exact lane 이 잡는 그 자리(`Exact_lane_slots`)를 갈래도 잡게 한다.
  본래 턴은 지금도 이 자리를 잡지 않는다. 이 RFC 는 본래 턴을 바꾸지 않는다.
- 갈래는 독립 판정 lane 과 같은 `Standard` 등급으로 자리를 기다린다. 대화형 턴의 `Priority` 로 기다리면 같은 계정의 exact lane 이 갈래 줄 뒤로 밀린다.
  기다리는 시간은 Keeper 턴이 호출 자리를 기다리는 한도(`admission_wait_budget_sec`)와 같다. 넘으면 계정이 바쁘다는 거절로 끝난다.
- 두 대기열 모두 계정이 `max-concurrent` 를 적었을 때만 생긴다. 적지 않은 계정은 지금도 바로 실행한다. 그 계정의 갈래는 키가 빈 만큼 한꺼번에 돈다.

runner 는 자리 수를 세지 않는다. 같은 방, 같은 대화, 같은 순서 키의 갈래는 지금처럼 한 줄로 선다(`held_key_excluded`, `pass_unique`).
자리 수에 기대던 것도 함께 지운다.

- 자리를 잃은 패널 질문의 유예. `Keeper_fork_preference` 와 runner 의 `displaced`·`lose_capacity` 다. 자리를 잃는 일이 없어진다.
- 전달 일꾼 수 `handoff_capacity`. 전달은 지금처럼 받는 곳마다 하나다.
- Keeper 별 읽기 상한. 읽기는 지금처럼 방송국마다 하나다.

Keeper 가 없거나 바뀌는 동안 새 갈래를 시작하지 않는 규칙은 남는다. 지금은 자리 수 0 으로 표현하지만, owner 확인(`active_owner`)으로 바로 본다.

### 3.3 파일을 지운 자리

1. Keeper ID 가 없으면 채널 메시지를 거절하지 않고 본래 턴으로 보낸다.
   지금은 파일의 슬롯이 0 이 되어 본래 턴으로 갔다.
   파일만 지우면 `Keeper_fork_admission.offer` 의 오류가 메시지 거절이 된다.
   생각 갈래는 채널 밖으로 아무것도 보내지 않으므로 Keeper ID 를 요구하지 않는다.
2. fork supervisor 는 저널이 이미 있거나, fork 경로가 있는 운영 Keeper 가 있을 때 시작한다.
   운영 Keeper 가 없는 workspace 에는 저널을 만들지 않는다.
3. fork 도구는 운영 Keeper 에게만 보인다. 시작은 fork 경로가 있을 때 보인다. 조회와 취소는 늘 보인다. 무엇이 턴을 깨웠는지는 묻지 않는다. 깨운 입력에 따라 목록이 바뀌면 공식 클라이언트의 대화가 끊길 수 있다. 모델이 바뀐 뒤에도 전에 연 갈래를 볼 수 있어야 하고, 턴마다 저널을 읽지 않기 위해서다.
4. 반응 턴 kill switch 는 패널과 대화에 지금처럼 걸린다. 지금은 파일 판정(`eligible Scoped`) 안에서 보므로, 파일을 지우면서 밖으로 꺼낸다.
5. 갈래가 될 수 없는 Keeper(운영 Keeper 가 아니거나, fork 경로가 없거나, 도구가 꺼졌거나, 상태가 바뀌는 중)에게 온 패널 초대는 경고 없이 본래 접수로 간다. 지금은 슬롯 0 이 이 일을 했다.

### 3.4 겹치는 개념을 하나로

| 개념 | 지금 있는 곳 | 바꾼 뒤 |
|---|---|---|
| 동시 실행 수 | runner 의 Keeper 별 슬롯과 그에 딸린 유예·전달 일꾼 수, runtime 실행 한도 | runtime 실행 한도만 |
| 이 Keeper 가 갈래를 낼 수 있나 | 도구 보임(`Keeper_turn_tool_authority.live_descriptors`)과 접수(`Keeper_fork_access.capture`)가 따로 본다 | `Keeper_fork_access` 의 한 함수를 둘이 부른다 |
| 바쁠 때만 가른다 | 대화의 `native_route` | 대화와 패널이 같은 판정을 부른다 |
| 허락 상태 | `Keeper_fork_report` 의 `Unconfigured`·`Configured`·`Unbound`·`Unreadable` | 지운다 |

## 4. Rocq

- `Section Enrollment`(`eligible` 과 정리 셋)를 지운다.
- `dialogue_grant` 와 `eligible` 을 지운다. 둘을 부르던 곳은 `Keeper_fork_policy` 뿐이었고, 그 모듈도 함께 지운다. 남는 조건(Keeper ID, 반응 턴)은 `Keeper_fork_access` 가 직접 본다.
- `pick`, `schedule`, `reserve` 에서 자리 수 인자를 지운다. 자리 수에 대한 정리(`within_capacity`, `pass_capacity`, `handoff_capacity_positive`, `handoff_limit_live`)는 지우고, 자리 수를 전제로 둔 정리(`no_idle_slot`, `same_key_fifo`, `no_head_of_line_blocking`, `pass_progress`, `pass_complete`)에서 그 전제를 뺀다.
- 유예 정리(`next_grace`, `losses`, `allowance_bounds`, `bounded_expirations`, `final_opportunity`)를 지운다.
- 함께 고칠 곳: `Assumptions.v`, `Extract.v`, `proofs/README.md` 의 정리 수와 설명, `proofs/suites.tsv`.

가르고 합치는 수명 정리, 같은 키 한 줄 정리, `native_route` 는 그대로다.

## 5. PR

네 층의 스택이다. 위층은 아래층 위에서만 맞다.

1. 공식 클라이언트 runtime 의 갈래가 계정 자리를 잡는다. 2층에서 Keeper 별 슬롯이 사라지기 전에 한도를 먼저 둔다.
2. runner 가 자리 수를 세지 않는다. Rocq 의 `pick`·`schedule`·`reserve`·유예 정리, runner, 저장소, `Keeper_fork_preference` 를 함께 바꾼다. 파일의 `slots` 는 이 층에서 켜고 끄는 값으로만 남는다. 다만 이 층만 들어가면 `slots = 0` 이나 파일 읽기 실패에서 기다리던 갈래가 거절로 끝난다. 3층을 이어서 병합한다.
3. 허용 목록 파일을 지운다. `Keeper_fork_policy`, Rocq 의 `Section Enrollment` 와 `dialogue_grant`, §3.1 패널 규칙, §3.3 의 다섯 자리, 대시보드 Fork 카드, `masc inspect-forks` 를 함께 바꾼다. `Keeper_fork_policy.one_destination` 도 함께 지운다(§3.3 의 3).
4. 안내서를 고치고 `docs/examples/keeper-forks.toml` 을 지운다.

## 6. 운영 전환

hard cut 이다. 새 빌드는 `keeper-forks.toml` 을 읽지 않는다. 옛 파일을 읽는 코드는 만들지 않는다.

1. 새 빌드를 설치한다.
2. 갈래가 도는 것을 본 뒤 `keeper-forks.toml` 을 지운다. 되돌리면 옛 빌드는 이 파일을 다시 읽는다.

## 7. 잃는 것

- 한 연결 안에서 일부 채널만 가르게 좁히지 못한다. 좁히려면 연결 자체를 좁힌다.
- Keeper 하나에서는 생각 갈래만 끌 수 있다. Keeper TOML 의 `[tools] deny = ["keeper_fork"]` 로 시작 도구를 뺀다. 채널과 방송국 갈래는 그 Keeper 가 바쁘면 여전히 갈라진다.
- 반응 턴 kill switch(`runtime.toml` 의 `[reactive] enabled`)는 서버 전체 값이다. 끄면 모든 Keeper 의 반응 턴과 채널·방송국 갈래가 함께 멈춘다.
- Keeper 단위 상한이 없다. 한도는 runtime 의 계정·endpoint 단위다. `max-concurrent` 를 적지 않은 계정에는 한도가 없다.
- fork 경로가 있는 운영 Keeper 는 모두 fork 도구를 본다.
- 운영 Keeper 가 있는 workspace 는 모두 fork 저널을 갖고, 채널 메시지마다 접수 때 저널을 읽는다.
- 이 Keeper 에게 라디오 도구를 내보낸 설치라면 어느 출력이든 바쁠 때 초대를 갈래로 받는다.

## 8. 확인

- Rocq: `proofs/verify.sh` 와 CI 의 Rocq 검사.
- OCaml: test.yml 대상 실행. `test_keeper_fork_gateway`, fork 시험 도우미를 쓰는 묶음.
- 운영: `keeper-forks.toml` 없이, 긴 턴 중인 운영 Keeper 가 연결된 Slack 채널 스레드의 새 말에 갈래로 답한다.
