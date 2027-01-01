---
rfc: "a-restarted-server-keeps-the-resets-providers-stated"
title: "다시 시작한 서버는 provider 가 말한 풀리는 시각을 잊지 않는다"
status: Draft
created: 2026-11-12
updated: 2026-11-12
author: claude
supersedes: []
superseded_by: null
related: []
---

# 다시 시작한 서버는 provider 가 말한 풀리는 시각을 잊지 않는다

## 0. 요약

provider 가 호출을 거절하면서 「이 계정은 이 시각에 풀린다」고 말하면, masc 는 그 시각까지 그 계정을 뒤로 미룬다(`Runtime_quota_window.note_exhausted`).
이 기록은 프로세스 메모리에만 있다. 서버가 다시 시작하면 사라지고, 그 계정은 한 번 더 거절당한 뒤에야 다시 미뤄진다.

제안하는 규칙은 하나다. **provider 가 말한 풀리는 시각은 디스크에 적고, 서버는 시작할 때 아직 앞에 있는 시각을 읽어 한도 표에 올린다.**

- 적는 것은 provider 가 말한 시각(`Until`)뿐이다. 시각 없는 거절(`Observed`)은 적지 않는다.
- 되읽은 뒤의 표는 「재시작하지 않았다면 갖고 있었을 표」의 `Until` 부분과 같다.
- 새 저장소가 하나 생긴다.

**먼저 정할 것이 있다.** 이 기록이 없어도 사실은 손상되지 않는다. 다음 거절이 같은 사실을 다시 가르친다. 얻는 것은 재시작 한 번에 Keeper 턴 실패 3~4번을 줄이는 것이다(7일 실측, 5절). 한도 거절 실패 전체의 11% 이고, 나머지 89% 는 재시작과 무관하게 난다. 새 저장소를 그 값에 받을지는 저장소 주인이 정한다.

## 1. 지금 동작

### 1.1 계기 (2026-11-12)

- `code-reviewer-mother` 를 `claude_code_e664f266` 계정으로 옮겼다. 그 계정은 7일 한도가 찬 상태였고 11-13 23:00 KST 에 풀린다.
- 옮기기 49분 전에 서버가 다시 시작했다. 목록의 그 계정은 `quota_exhausted: false` 였다.
- Claude Code 는 턴 중에만 사용량을 보고한다. 턴이 없던 계정은 재시작 뒤 사용량도 비어 있었다.

RFC-a-restarted-server-reads-the-stored-usage-reports 는 사용량 창을 되읽는다. 그 계정의 7일 창 100% 가 목록에 다시 보인다. 그러나 Claude Code·Codex 의 사용량 보고는 계정을 쉬게 하지 않는다(`gate_coverage` 가 `None`). 그 계정들의 쉼은 거절에서만 오고, 거절은 저장되지 않는다.

### 1.2 코드

- `Runtime_quota_window` 는 scope 별로 `Until resets_at`(provider 가 말한 시각) 또는 `Observed`(시각 없는 거절·읽기, masc 가 정한 상한까지)를 메모리에 갖는다. 모듈 주석이 적는다: 「재시작은 표를 잊고, 다음 거절이 다시 가르친다.」
- `note_exhausted` 를 부르는 곳은 여섯이다: 거절(`Runtime_candidate_standing.observe` 의 `Hard_quota { resets_at = Some _ }`), 사용량 보고(`rest_scope`), 사용량 읽기(`runtime_provider_usage_read.ml`), Muse 사용량(`runtime_muse_usage.ml` 두 곳), lane Add-on sampling.
- `note_succeeded` 는 `Observed` 만 지운다. `Until` 은 그 시각이 지나거나, 들은 뒤에 보낸 호출이 답을 받거나(`note_answered_at`), 들은 뒤에 보낸 usage-read 가 여유를 찾으면(`note_read_room_left_at`) 사라진다. 여유는 결제 거절이 말한 시각을 지우지 않는다.
- scope 하나가 말한 시각을 여럿 가질 수 있다. 결제와 사용량은 따로 둔다. 같은 종류에서도 나중에 들은 더 이른 시각을 함께 둔다. 앞의 것만 일찍 끝날 수 있기 때문이다. 쉼은 그중 가장 늦은 시각까지다.
- Keeper walk 에서 시각 없는 쉼은 순서 선호다. 그렇게 미뤄진 후보는 남은 후보가 없으면 부른다. provider 가 말한 시각(`Until`)은 Keeper walk 도 지킨다(RFC-provider-path-rest 6.1 K1·K3·K5). 부를 수 있는 다른 후보가 있으면 그 후보를 부르지 않고, 남은 후보가 모두 기다리면 방금 실패한 후보에서 끝나며, 모든 후보가 처음부터 기다리면 호출 없이 가장 이른 시각까지 쉰다(K3). exact lane 은 `Until` 인 후보를 그 시각 전에 부르지 않는다(`Runtime_candidate_standing.order_exact`).

### 1.3 실측

- 재시작: `~/me/.masc/logs/masc-start-*.log` 를 날짜별로 세면 11-06 부터 11-12 낮까지 59번이다(하루 3~15번).
- 한도 거절로 끝난 Keeper 턴(`agent-core-events` 의 `agent_failed`, `error_code = provider_error_hard_quota`): 11-05 부터 7.25일에 2,113번이다. 그중 2,089번이 풀리는 시각을 말했다.
- 앞뒤 재시작과 한 시간 넘게 떨어진 재시작 39번에서, 재시작 전 30분에는 180번, 뒤 30분에는 325번 실패했다. 재시작 한 번에 3.7번 는 셈이다.
- 재시작 71번에서, 재시작 전에 들은 풀리는 시각이 아직 앞에 있는데 재시작 뒤 30분 안에 같은 Keeper 가 다시 거절당한 첫 실패는 225번이다(재시작 한 번에 3.2번).
- 이 숫자가 말하지 않는 것: 기록은 Keeper 이름만 갖고 계정을 갖지 않는다. Keeper 가 다른 계정으로 거절당했어도 같은 Keeper 로 센다. 재시작 뒤에는 Keeper 가 한꺼번에 깨어 턴 수 자체가 는다. 전체 턴 수로 나눈 비율은 세지 않았다.
- 더 큰 쪽은 재시작과 무관하다. 2,113번 중 재시작 뒤 30분 밖이 1,600번을 넘는다. 표가 그 시각을 알고 있는 동안에도 같은 계정이 다시 불렸다는 뜻이고, 이 RFC 는 그것을 고치지 않는다(3절).

## 2. 규칙

- **R1** `note_exhausted` 가 scope 의 `Until` 에 시각을 더할 때, `(scope_id, 종류, resets_at, noted_at)` 한 행을 날짜별 저장소에 덧붙인다. 종류는 결제나 사용량이다. 메모리가 더하지 않은 것은 적지 않는다. 같은 종류에서 더 나중에 들었고 더 늦은 시각이 이미 있는 경우다. 적는 자리는 표 하나다: 부르는 곳 여섯에 각각 넣지 않는다.
- **R2** 시각 없는 거절과 읽기(`note_observed_exhausted`, `note_read_without_reset`)는 적지 않는다. 그 쉼의 끝은 masc 가 정한 상한이고, 성공 한 번이 지운다. 저장하면 성공도 저장해야 한다.
- **R3** 서버는 runtime 이 호출을 시작하기 전에 저장소를 읽는다. 지금 설정에 있는 scope 의 행 가운데 `resets_at` 이 아직 오지 않은 것마다 그 종류와 `noted_at` 으로 `note_exhausted_at` 을 부른다. 하나만 고르지 않는다. 남길 것은 메모리와 같은 규칙이 정한다. 이때 R1 의 덧붙이기는 하지 않는다.
- **R3-1** 쉼은 들은 시각보다 일찍 끝나기도 한다. 거절 뒤에 보낸 usage-read 가 여유를 찾았거나, 거절 뒤에 보낸 호출이 답을 받았을 때다. 그때 `(scope_id, sent_at, 근거)` 한 행을 덧붙인다. `sent_at` 은 그 읽기나 호출을 보낸 시각이다. R3 은 `noted_at` 이 `sent_at` 보다 앞선 행을 되살리지 않는다. 근거가 usage-read 이면 종류가 사용량인 행에만 그렇게 한다.
- **R4** 저장소를 못 읽으면 표는 빈 채로 시작한다. 시작을 막지 않고 로그에 남긴다. 읽지 못한 줄은 건너뛰고 센다.
- **R5** 저장 행은 scope 원본을 갖지 않는다. `Runtime_quota_window.scope_id` 의 digest 만 적는다(사용량 저장소와 같다).
- **R6** 읽는 범위는 최근 14일의 날짜 파일이다. 14일보다 전에 들은 시각이 아직 앞에 있으면 되읽지 않는다. 그 계정은 지금처럼 다음 거절로 배운다.

R1~R3-1 이 지키는 것: 재시작 직후의 표에서 `Until` 인 scope 의 집합과 시각은, 재시작 없이 같은 시각까지 돌았을 표와 같다(R6 의 14일 밖은 뺀다). `Until` 은 메모리에서 시각이 지나거나 일찍 끝났을 때만 사라진다. 일찍 끝난 것은 R3-1 이 적으므로, 되읽기가 메모리가 하지 않았을 일을 하지 않는다.

## 3. 이 규칙이 하지 않는 것

- **시각 없는 거절을 남기기.** R2.
- **인증 거절·호출 제한(429)을 남기기.** 다른 표(`Runtime_credential_refusal`, `Runtime_candidate_backpressure`)이고 scope 의 한도 사실이 아니다.
- **재시작과 무관한 반복 거절.** 1.3 의 2,113번 중 대부분은 표가 살아 있는 동안 났다. 그때 Keeper walk 는 말한 시각이 남은 후보도 남은 후보가 없으면 불렀다. 후보가 하나뿐인 Keeper 는 풀리는 시각 전에도 매 턴 거절당했다. 2,113번의 원인이 그것인지는 확인하지 않았다. 같은 현상은 RFC-provider-path-rest 6.1 이 따로 쟀고 K1·K3·K5 로 고쳤다.
- **Keeper 를 막기.** 이 RFC 는 표의 뜻을 바꾸지 않는다. Keeper walk 가 말한 시각 전에 부르지 않는 규칙은 RFC-provider-path-rest 6.1 에 있다.
- **목록 화면 바꾸기.** 행은 지금도 `quota_exhausted` 와 `quota_resets_at` 을 싣는다. 값이 재시작 직후부터 채워질 뿐이다.

## 4. 대가

- 새 날짜별 저장소 하나(`Dated_jsonl.Store.Root` 의 새 갈래)와 그 읽기·쓰기 코드. masc 는 「없으면 사실이 손상될 때만 새 상태를 더한다」고 정했다. 이 기록은 그 기준에 닿지 않는다: 없어도 다음 거절이 같은 사실을 준다. 이 RFC 를 받는다면 그 기준의 예외로 받는 것이다.
- 재시작 전에 계정 주인이 한도를 올렸거나 credential 을 바꿨으면 저장된 시각이 틀리다. 재시작이 없었어도 표는 같은 시각까지 틀렸을 것이다. 다만 지금은 재시작이 그 틀린 값을 지워 주는 부수 효과가 있고, 이 RFC 는 그것을 없앤다. exact lane 은 그 시각까지 그 계정을 부르지 않는다.
- scope 는 credential 위치의 digest 다. 같은 위치에 다른 계정의 키를 넣으면 옛 계정의 시각이 새 계정에 올라간다.
- RFC-a-restarted-server-reads-the-stored-usage-reports 의 R3(사용량 보고로 쉬게 하기)과 같은 표를 두 길로 채우게 된다. `note_exhausted` 가 더 늦은 시각만 받으므로 결과는 하나지만, 이 RFC 를 받으면 그 R3 은 없어도 된다(사용량 보고가 부른 `note_exhausted` 도 R1 이 적는다). 그 RFC 의 화면 되읽기(R1·R2·R5)는 그대로 필요하다.

## 5. 잰 것과 읽는 법

1.3 의 측정이 이 RFC 가 줄일 수 있는 실패의 위쪽 한계다: 재시작 한 번에 Keeper 턴 실패 3~4번, 7일에 약 225번이다. 같은 기간 한도 거절 실패 전체(2,113번)의 11% 다.

- 거절 하나는 Keeper 턴 하나의 실패다(`agent_failed`). 다음 후보로 넘어가 같은 턴이 성공한 경우는 이 기록에 `agent_failed` 로 남지 않으므로, 센 것은 턴이 실패로 끝난 경우다.
- exact lane 요청의 실패는 세지 않았다.
- 재시작이 하루 10번 안팎인 것은 배포가 잦은 지금의 사정이다. 재시작이 줄면 이 RFC 의 값도 같이 준다.

## 6. 저장소 주인이 정할 것

1. 5절의 값(재시작 한 번에 턴 실패 3~4번)에 새 저장소를 받을지. 받지 않으면 이 RFC 는 닫는다. 재시작과 무관한 반복 거절(3절)을 먼저 조사하는 쪽이 줄일 수 있는 실패가 더 많다.
2. 받는다면 4절 넷째 항목: 사용량 RFC 의 R3 을 남길지 뺄지.
3. R6 의 범위 14일. 풀리는 시각이 14일보다 먼 provider 가 있는지는 세지 않았다.

## 7. 구현 순서 (받는 경우)

1. `Runtime_quota_window`: `Until` 이 늘 때 부르는 sink 진입점 하나(`set_stated_reset_observer`)와, sink 를 부르지 않고 올리는 진입점. 시험: 같은 시각을 두 번 말하면 한 행.
2. 서버: 저장소 갈래, 덧붙이기, 시작할 때 읽기. 시험: 행을 쓴 뒤 표를 비우고 읽어 `rest` 가 `Reset_stated` 인지, 지난 시각은 안 올라오는지, 설정에 없는 scope 는 안 올라오는지.
3. 설치 뒤 실측: 한도가 찬 계정이 있는 상태에서 서버를 다시 시작하고 1분 안에 `/api/v1/runtime/resolved` 를 읽는다. 그 계정이 `quota_exhausted: true` 이고 `quota_resets_at` 이 재시작 전과 같은지 본다.
