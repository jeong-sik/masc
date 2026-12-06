---
rfc: "a-refused-request-commits-no-summary-until-its-resend-is-accepted"
title: "거절에 답해 만든 압축 요약은 다시 보낸 요청이 받아들여질 때 커밋한다"
status: Draft
created: 2026-12-06
updated: 2026-12-06
author: claude
supersedes: []
superseded_by: null
related: ["librarian-lifecycle", "compaction-anchor-names-a-turn-atom", "the-anchor-keeps-what-a-person-asked", "a-request-part-sits-where-its-change-rate-fits"]
---

# RFC: 거절에 답해 만든 압축 요약은 다시 보낸 요청이 받아들여질 때 커밋한다

## 0. 요약

- provider 가 요청을 거절하면 Keeper 는 요청의 앞을 턴 경계로 옮겨 같은 후보에 한 번 더 보낸다(RFC librarian-lifecycle §4.10 규칙 1·8).
- 지금은 다시 보내기 **전에** 밀려난 구간의 압축 요약을 저장소에 커밋한다.
- 다시 보낸 요청이 크기와 무관한 이유로 또 거절되면 앞은 되돌리지만 커밋은 남는다. 거절이 턴마다 되풀이되면 요약 회차가 턴마다 오르고, 기록이 턴마다 요약으로 접힌다(#57364).
- 이 RFC 는 요약을 만들어 다시 보내는 요청에 싣되, 저장소에는 그 요청이 받아들여지거나 크기로 거절될 때만 커밋하게 바꾼다. 앞을 그대로 두는 조건과 요약을 커밋하는 조건을 같게 맞춘다.

## 1. 일어난 일

- 2026-12-05 에 한 Anthropic API 계정이 월 사용 한도에 걸려 요청마다 400 을 돌려줬다. 본문은 `invalid_request_error` 이고, masc 는 `InvalidRequest { reason = Unknown_invalid_request }` 로 읽었다.
- 운영 서버 한 대의 05:28Z~12:31Z(7시간) 로그에서 압축 요약 커밋 280번 중 255번(91%)이 이 거절 경로에서 나왔다. Keeper 11개가 그렇게 커밋했다.
- 그 계정을 레인에서 뺀 12:30Z 뒤로 이 경로는 0번이다(같은 날 17시Z 까지). 증상은 멈췄지만 고친 것은 아니다.
- 요약이 바뀌면 System 바로 뒤가 바뀌어 그 턴 요청은 이력 전체의 캐시를 놓친다. 요약은 손실 압축이라, 크기와 무관한 거절 때문에 이력이 접힌다.

## 2. 지금 동작

1. 요청이 `boundary_resend_on` 이 고르는 거절로 끝난다: `ContextOverflow`, `Request_body_refused_by_provider`, `Unknown_invalid_request`, `Unclassified_status`. 뒤의 둘은 사유를 모르는 거절인데, 측정한 크기 거절이 모두 그 모양으로 와서 크기 거절과 같게 다룬다(librarian-lifecycle §4.10 규칙 1).
2. 걸음(`turn_boundary_step`, `this_turn_start_step`)이 앞을 옮기고(`hold_front`) `on_turn_start`·`on_this_turn_start` 를 부른다.
3. 그 콜백이 `commit_compaction_for_evicted ~trigger:Provider_context_overflow` 를 부른다. `Keeper_compaction.compact_evicted_messages` 가 한 트랜잭션 안에서 직전 요약을 읽고, 밀려난 구간을 접고, 다음 회차 번호로 커밋한다. 결과는 `state.compaction_anchor` 에도 올라가 다시 보내는 요청 맨 앞에 실린다. 크기는 거절된 요청의 바이트로 묶인다(`refusal_anchor_budget`).
4. 다시 보낸다. 크기와 무관한 거절이면 `resend_holding` 이 앞을 되돌린다. 커밋은 되돌리지 않는다.

같은 걸음을 두 길이 쓴다. 사다리(`turn_boundary_resend_sequence`, `this_turn_start_resend_sequence`)는 다시 보낸 결과를 손에 쥔다. 실행 중 길(`in_run_narrower`)은 Agent Core 가 같은 run 에서 다시 묻고, 그 결과를 이 모듈이 따로 받지 않는다.

## 3. 규칙

- **R1. 만들기와 커밋을 나눈다.** `Keeper_compaction` 에 요약을 만들기만 하는 함수와, 만든 요약을 커밋하는 함수를 둔다. 만든 요약은 그것이 접은 직전 회차(`base_epoch`)를 안다.
- **R2. 거절에 답하는 걸음은 만들기만 한다.** 만든 요약은 `state` 의 대기 자리(`pending_anchor`)에 두고, 다시 보내는 요청은 커밋된 요약 대신 대기 요약을 싣는다. 저장소에는 아무것도 쓰지 않는다.
- **R3. 앞을 남기는 조건에서 커밋한다.** 다시 보낸 요청이 받아들여지거나 typed 크기 거절(`is_size_refusal`)이면 앞은 남는다(규칙 1·8). 같은 때 대기 요약을 커밋한다.
- **R4. 앞을 되돌리는 조건에서 버린다.** 크기와 무관한 이유로 거절되면 `restore_front` 와 함께 대기 요약을 버린다. 저장소의 회차는 그대로다.
- **R5. 두 길이 같은 판정을 쓴다.** 사다리는 `resend_holding` 에서 판정한다. 실행 중 길은 다시 물은 요청의 결과를 받는 자리를 새로 둔다. 받아들여짐은 그 요청의 `AfterTurn`, 거절은 run 의 오류다. 한 길만 고치지 않는다.
- **R6. 커밋은 만들 때의 회차 위에서만 한다.** 커밋 트랜잭션이 저장소의 최신 회차가 `base_epoch` 인지 본다. 다르면 대기 요약을 버리고 지금 이력으로 다시 만든다. 다른 커밋 위에 낡은 요약을 덮지 않는다.

## 4. 왜 이 규칙인가

- 거절이 크기 때문이었다면 다시 보낸 요청이 받아들여지거나 크기로 다시 거절된다. 그때는 지금처럼 요약이 커밋되고 다음 요청에 실린다. 바뀌는 것은 커밋 시점뿐이다.
- 거절이 크기와 무관했다면 다시 보낸 요청도 같은 거절을 받는다. 앞이 되돌아가는 것과 같이 요약도 남지 않는다. 다음 턴은 원래 범위와 원래 요약으로 다음 후보에 간다.
- 사유를 모르는 거절을 문장으로 나누지 않는다(문자열 분류). 다시 보낸 결과가 판정한다.
- 횟수·시간 문턱을 두지 않는다. 걸음은 지금처럼 한 턴에 한 번씩이다.

## 5. 정할 것

- **D1. 대기 요약의 회차 번호.** 요약 메시지 첫 줄은 `[compaction anchor epoch=N …]` 다. 대기 요약은 아직 번호가 없다. (가) `base_epoch + 1` 을 적고 R6 이 다르면 다시 만든다. (나) 번호 없이 싣는다. (가)는 받아들여진 요청과 커밋 뒤 요청의 바이트가 같아 캐시가 이어진다. (나)는 커밋 뒤 첫 요청이 그 줄에서 캐시를 놓친다. (가)를 권한다.
- **D2. 실행 중 길의 결과 자리.** `in_run_narrower` 의 후보가 만든 요청이 받아들여졌는지 아는 자리가 지금 없다. `AfterTurn` 훅에서 대기 요약을 커밋하고, run 이 오류로 끝나면 버리는 방법이 있다. 이 길에서 같은 run 이 다른 걸음을 더 밟으면 대기 요약을 그 걸음이 다시 만든다.
- **D3. 커밋 실패.** 받아들여진 뒤 커밋이 실패하면(저장소 오류) 지금처럼 경고를 남기고 넘어간다. 그 턴 요청은 이미 대기 요약을 실어 보냈으므로, 다음 턴은 커밋된 요약으로 돌아가 앞부분 캐시를 한 번 놓친다.

## 6. 구현 순서

1. `Keeper_compaction`: 만들기(`prepare_evicted_anchor`)와 커밋(`commit_prepared_anchor`)을 나누고, 지금의 `compact_evicted_messages` 는 둘을 이어 부르게 한다. 창 이동 커밋 같은 다른 호출자는 바뀌지 않는다.
2. `Keeper_turn_driver_try_provider`: `pending_anchor` 를 두고, `on_turn_start`·`on_this_turn_start` 가 만들기만 하게 바꾼다. composition 은 대기 요약이 있으면 그것을 싣는다.
3. 사다리: `resend_holding` 이 결과에 따라 커밋하거나 버린다.
4. 실행 중 길: D2 의 자리에서 같은 판정을 한다.

## 7. 검증

- 사유를 모르는 400 이 다시 보낸 요청에서도 나면 저장소 회차가 그대로다(사다리, 실행 중 길 각각).
- 사유를 모르는 400 뒤 다시 보낸 요청이 받아들여지면 회차가 한 번 오른다. 그 요청과 다음 요청의 요약 줄 바이트가 같다(D1 의 (가)).
- typed 크기 거절 뒤 다시 보낸 요청도 크기로 거절되면 회차가 한 번 오른다(앞이 남는 경우).
- 만들기와 커밋 사이에 다른 커밋이 끼면 낡은 요약을 커밋하지 않는다(R6).
- 2026-12-05 05:28Z~12:31Z 의 거절 경로를 이 규칙으로 다시 세면, 다시 보낸 요청까지 거절된 경우의 커밋이 0 이다.

## 8. 하지 않는 것

- 거절 문장을 읽어 사용 한도와 크기를 나누지 않는다.
- 이미 커밋된 회차를 지우거나 되돌리지 않는다. 저장소는 덧붙이기만 한다.
- `boundary_resend_on` 의 목록은 바꾸지 않는다. 사유를 모르는 거절에 다시 보내는 것은 그대로다.

## 9. 확인 못 한 것

- 실행 중 길에서 이 경로가 얼마나 도는지. 12-05 로그는 두 길을 나누어 적지 않는다.
- RFC the-anchor-keeps-what-a-person-asked 가 요약 저장소 형식(`user_version` 2)을 바꾸는 중이다. 만들기·커밋 분리를 그 뒤에 얹을지 같이 정해야 한다.
- 언제 구현하나: 사용 한도에 걸릴 수 있는 Anthropic API 키를 레인에 다시 넣기 전이다. 그 전에는 증상이 나지 않는다.
