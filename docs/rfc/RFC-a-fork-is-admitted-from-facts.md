---
rfc: "a-fork-is-admitted-from-facts"
title: "Fork 는 허용 목록 없이 본선이 바쁠 때 갈라진다"
status: Draft
created: 2026-12-18
updated: 2026-12-18
author: vincent
related: []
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
본래 턴이 바쁜지, 방이 채널인지, 지금 owner 인지, fork 경로가 있는지다.

동시에 도는 갈래 수는 runtime 의 실행 한도가 정한다.
갈래의 모델 요청은 본래 턴과 같은 runtime 으로 간다(`Keeper_turn_driver.run_fork` → `run_named ~runtime_id`).
그 runtime 에 `max-concurrent` 가 있으면 본래 턴과 같은 대기열에 선다. 이것은 코드 경로를 읽은 것이고, 첫 PR 에서 시험으로 확인한다.
runner 는 기다리는 갈래를 모두 시작한다.

파일을 지운 자리에 세 가지를 채운다.

1. Keeper ID 가 없으면 메시지를 거절하지 않고 본래 턴으로 보낸다.
   지금은 파일의 슬롯이 0 이 되어 본래 턴으로 갔다.
   파일만 지우면 `Keeper_fork_admission.offer` 의 오류가 메시지 거절이 된다.
2. fork supervisor 는 저널이 이미 있거나, fork 경로가 있는 운영 Keeper 가 있을 때 시작한다.
   쓰지 않는 workspace 에 저널을 만들지 않는 지금 규칙을 지킨다.
3. fork 도구는 운영 Keeper 이고 fork 경로가 있을 때 보인다.
   조회와 취소는 끝나지 않은 갈래가 남아 있을 때도 보인다.

## 4. Rocq

- `Section Enrollment`(`eligible` 과 정리 셋)를 지운다.
- `dialogue_grant` 에서 파일이 주던 입력을 지운다.
- 함께 고칠 곳: `Assumptions.v`, `Extract.v`, `proofs/README.md` 의 정리 수와 설명, `proofs/suites.tsv`.

수명 정리와 `native_route` 는 그대로다.

## 5. PR

1. 파일을 지우는 PR.
   지운 모듈을 읽던 곳이 함께 바뀌어야 컴파일되므로 OCaml 과 Rocq 를 한 PR 에 담는다.
   `Keeper_fork_policy.one_destination` 은 허용 목록과 무관한 도우미라 `Keeper_fork_access` 로 옮긴다.
2. 안내서와 대시보드 Fork 카드를 고치고 `docs/examples/keeper-forks.toml` 을 지우는 PR.

## 6. 운영 전환

hard cut 이다. 새 빌드는 `keeper-forks.toml` 을 읽지 않는다. 옛 파일을 읽는 코드는 만들지 않는다.

1. 새 빌드를 설치한다.
2. 갈래가 도는 것을 본 뒤 `keeper-forks.toml` 을 지운다. 되돌리면 옛 빌드는 이 파일을 다시 읽는다.

## 7. 잃는 것

- 한 연결 안에서 일부 채널만 가르게 좁히지 못한다. 좁히려면 연결 자체를 좁힌다.
- Keeper 하나만 fork 를 끄지 못한다.
- Keeper 하나가 동시에 돌리는 갈래 수에 Keeper 단위 상한이 없다.
- fork 경로가 있는 운영 Keeper 는 모두 fork 도구를 본다.

## 8. 확인

- Rocq: `proofs/verify.sh` 와 CI 의 Rocq 검사.
- OCaml: test.yml 대상 실행. `test_keeper_fork_gateway`, `test_keeper_slack_guest_walk`, fork 시험 도우미를 쓰는 묶음.
- 운영: `keeper-forks.toml` 없이, 긴 턴 중인 운영 Keeper 가 연결된 Slack 채널 스레드의 새 말에 갈래로 답한다.
