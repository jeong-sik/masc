---
rfc: "autonomous-tool-results-survive-restart"
title: "서버를 다시 켜면 자율 Keeper가 이미 끝낸 도구 결과를 읽는다"
status: Active
created: 2026-12-26
updated: 2026-12-26
author: codex
related: ["restart-resumes-running-chat-operations", "retained-tool-results-wait-and-resend"]
---

# 서버를 다시 켜면 자율 Keeper가 이미 끝낸 도구 결과를 읽는다

## 어떤 결과가 빠지는가

자율 Keeper가 한 턴에서 도구를 두 차례 불렀다고 하자.
첫 결과를 저장하고 곧바로 두 번째 결과도 모델에 보냈다.
모델이 답하기 전에 서버가 꺼지면 두 번째 결과가 대화에서 빠질 수 있다.
실행 기록에는 원문이 있는데 다음 모델 입력에는 결과를 모른다고 적힌다.
이때 모델이 같은 일을 다시 요청할지는 별개다.

아래는 `8bcae5403f48`에서 확인한 경로다.
[강제 종료 시험](../../test/test_keeper_autonomous_result_recovery.ml)은
다음 요청에 실린 결과와 실제 실행 횟수를 확인한다.

1. [자율 턴](../../lib/keeper/keeper_unified_turn_execution.ml)은
   `Admitted_input`으로 시작한다. [실행 시도](../../lib/keeper/keeper_attempt_run.ml)의
   `with_journal`은 직접 대화의 Owner가 없는 호출에 새 기록을 연다.
2. [저장 대상 선택](../../lib/agent_lifecycle_laws/agent_lifecycle_laws.ml)의
   `Authority.destination`은 저장 함수를 넘긴 쪽에 체크포인트를 맡긴다.
   Core가 같은 저장점을 실행 기록에도 남기는 경로는 타지 않는다.
3. [저장 간격](../../lib/keeper/keeper_checkpoint_cadence.ml)의 `decide`는
   도구 요청을 담은 답을 매번 저장한다. 직전 중간 저장과의 간격이
   [기본값 30초](../../config/runtime.toml)보다 짧으면 도구 결과 저장을 미룬다.
   다음 답이 오거나 정상 종료되면 저장할 수 있지만 강제 종료에는 그 기회가 없다.
4. [부팅 복구](../../lib/keeper/keeper_transcript_tail_recovery.ml)의
   `close_tail_of_whole_history`는 대화 끝에 응답이 없는 요청을 찾는다.
   [실행 기록](../../lib/keeper/keeper_request_execution.ml)의 호출 번호가
   저장점에 없어 같은 요청의 정산을 확인할 수 없다.
   지금은 미확인 오류로 빈자리를 채운다.

## 어떤 실행을 확인하는가

[직접 대화](RFC-restart-resumes-running-chat-operations.md)는 Owner가 이어 간다.
[공식 클라이언트의 도구 결과](RFC-retained-tool-results-wait-and-resend.md)는
클라이언트가 읽을 수 있게 따로 보관한다. 두 경로는 이 설계에서 바꾸지 않는다.
검증용 호출처럼 Keeper 대화를 쓰지 않는 실행도 제외한다.

대상을 `Keeper_history`에서 직접 대화의 연결 없이 새 실행 기록을 연
Native 호출로 한정한다. `After_assistant_collected`에 저장할 마지막 답이
도구를 요청할 때만 저장용 `checkpoint.context`를 복사한다.
그 복사본의 전용 키에 현재 trace와 `call_id`, Core의 해당 라운드 번호를 적는다.
기존 `locator.json`을 찾을 정보만 남긴다. 경로와 도구 결과를 복사하지 않는다.
모델에 보내는 메시지와 실행 중인 context는 바꾸지 않는다.
이 정보는 기록을 읽을 때만 쓴다. 호출을 재개하거나 도구를 다시 실행하지 않는다.

## 부팅 때 결과를 채우는 순서

[서버 초기화](../../lib/server/server_runtime_bootstrap.ml)에서 기존 도메인 예산을
정한 뒤 저장점 복구에 앞서 실행 기록을 읽는 코덱을 시작한다.
직접 대화가 쓰는 런타임과 종료 범위(`runtime_sw`)를 공유한다.
별도 실행기를 추가하지 않는다.

1. 기존과 같이 마지막 요청에 빠진 결과가 있을 때만 전체 대화를 검사한다.
   깨진 대화는 기존 구조 오류를 돌려준다. 닫힌 대화는 실행 기록을 읽지 않는다.
2. 저장된 trace와 현재 Keeper의 trace가 같아야 한다.
   현재 작업 공간과 Keeper 이름으로 `reopen_typed`를 호출한다.
   `projection_typed`로 해당 호출의 최상위 실행만 읽는다.
   다른 디렉터리, 도구 로그, 시간 순서로 대체 기록을 찾지 않는다.
3. [정산 조회](../../packages/agent_core/lib/agent/agent_execution_projection_intf.mli)의
   `settled_tool_invocations`에서 같은 라운드의 결과를 고른다.
   [Core의 검사](../../packages/agent_core/lib/pipeline/pipeline_execution_resume.ml)와
   같이 `turn + 1 = checkpoint.turn_count`가 성립해야 한다.
   호출 순번(`planned_index`), 요청 ID, 도구 이름, 입력 JSON이 모두 같아야 한다.
   다른 라운드에서 같은 ID를 썼거나 같은 인자를 새 ID로 보냈으면 다른 호출이다.
4. 이미 답이 있는 요청은 그대로 둔다. 빠진 결과는 요청 순서대로 한 번씩 붙인다.
   정산된 성공과 실패 모두 원래 결과를 쓴다. 첨부물은 평소처럼
   [대화용 변환](../../packages/agent_core/lib/agent/agent_turn.ml)을 거친다.
   복구 시각을 도구가 끝난 시각으로 쓰지 않는다.
5. 대화를 모델에 보낼 수 있는지 검사한다. 저장용 키를 제거한 뒤
   `save_agent_core_if_source`로 읽었던 저장점이 그대로일 때만 한 번 교체한다.
   다른 저장점이 먼저 들어오면 덮어쓰지 않는다.
   복구 중 다시 꺼지면 다음 부팅에서 남은 빈자리만 본다.

| 확인할 수 있는 사실 | 다음 입력과 실패 보고 |
| --- | --- |
| 연결이 없거나 해당 순번이 미정산이다 | 기존 `Unknown` 오류를 붙인다. 실행 여부를 단정하지 않는다. |
| 연결은 있지만 실행 기록이 사라졌거나 읽히지 않는다 | 미확인을 유지하고 부팅 복구 보고에 원인을 남긴다. 다른 Keeper의 시작을 막지 않는다. |
| 같은 순번에 복수 결과가 있거나 요청 정보가 다르다 | 잘못 연결된 결과를 쓰지 않는다. 해당 요청을 미확인으로 남기고 불일치를 보고한다. |
| 저장 자체가 거절된다 | 기존 `Commit_rejected`로 보고한다. 권한을 얻으려고 다시 쓰지 않는다. |

## 보존 기간과 운영자 조치

기본 설정은 이전 저장점을 세 개까지 남긴다. 이 개수로 실행 기록의 수명을 정하지 않는다.
[저장소 운영 지침](../guides/DURABLE-STORE-HARD-CUT.md)은 해당 실행 이력이
더 필요하지 않을 때만 `request-executions/<call ID>`를 지우도록 한다.
복구할 열린 요청이 있으면 그 이력도 필요하다.
[저장점 백업](../CHECKPOINT-PURGE-RUNBOOK.md#backup-and-rollback)은 대화와
그 안의 객체를 보관한다. Keeper별 실행 기록은 별도다.

미확인 결과로 닫힌 대화는 다음 부팅에서 바꾸지 않는다.
나중에 실행 기록을 되찾아도 이미 읽은 대화를 자동으로 고칠 수 없다.
운영자는 원래 저장점과 해당 실행 기록을 함께 보관한다.
효과가 불분명하면 실제 대상에서 실행 여부를 확인한 뒤 다음 일을 정한다.
서버가 실행 중일 때 저장점을 교체하거나 요청을 다시 보내지 않는다.

명시적인 운영자 중단은 `close_after_operator_stop`의 중단 표시를 유지한다.
이때도 저장용 키를 걷어 낸다. 부팅 복구 전에 읽는 경로와
부팅 저장이 실패한 뒤 [다음 요청을 여는 경로](../../lib/keeper/keeper_transcript_admission.ml)에서
이 키가 실행 중인 context나 모델 입력으로 넘어가지 않는지 확인한다.

## 구현을 결정할 시험

- [계정 서버 기동 시험](../../test/test_server_accounts_engine.ml)은
  임시 작업 공간에서 도구 결과를 받은 자식 프로세스를 먼저 종료한다.
  자식은 두 번째 요청이 저장점에 열린 채 남았는지 확인한다.
  부모는 코덱을 따로 켜지 않고 실제 서버를 시작한다.
  서버가 준비됐을 때 원래 결과가 복구됐고 도구 실행 횟수가 같은지 확인한다.
- [기존 자식 프로세스 시험](../../test/test_keeper_ingress_native_restart.ml)처럼
  가짜 HTTP 제공자와 실제 도구를 쓴다. 첫 결과는 저장하고 두 번째는 같은 간격 안에 보낸다.
  세 번째 요청에 두 번째 결과가 도착하면 답을 보내기 전에 자식을 종료한다.
  저장점에는 요청만 있고 실행 기록에는 정산이 있는지 따로 확인한다.
  부팅 복구를 두 번 거쳐 다음 모델 요청에서 원래 ID와 결과 한 건을 확인한다.
  각 도구의 실제 효과는 한 번이어야 한다. 정상 종료 대조군도 둔다.
- 한 답에서 도구 여러 개를 요청하고 첫 결과 정산 직후 끊는다.
  정산한 결과만 복원한다. 시작했지만 끝나지 않은 호출은 미확인으로 남긴다.
  다른 라운드의 같은 ID, 같은 인자의 새 ID, 순번이 다른 호출을 섞어도 서로 바뀌지 않아야 한다.
  복구 후 모델이 새 ID로 요청하면 평소대로 새 호출을 실행한다.
- 첨부 이미지를 저장한 폴더를 옮겨 실행 기록에만 원문을 남긴다.
  복구한 대화가 가리키는 바이트와 다음 요청의 결과를 비교한다.
  이미지 저장 경로가 막혀 쓸 수 없는 경우도 확인한다.
- 실패 결과와 삭제된 기록, 손상된 기록, 읽기 오류, 저장 경쟁을 나눠 시험한다.
  읽기 실패는 미확인과 진단을 함께 남긴다. 뒤에 오는 다른 Keeper도 복구한다.
  운영자 중단과 직접 대화, 공식 클라이언트의 기존 시험도 통과해야 한다.
- 같은 입력의 정상 실행 전후에 저장 횟수와 쓰는 바이트 수를 비교한다.
  체크포인트 간격과 쓰기 횟수가 같아야 한다. 저장용 키 외에 결과 복사본을 추가하지 않는다.
  저장했던 키는 아카이브에는 남을 수 있다. 모델 요청, 도구 인자, 새 대화에는 없어야 한다.
