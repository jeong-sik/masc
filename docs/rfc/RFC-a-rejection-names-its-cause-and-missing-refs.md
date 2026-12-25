---
rfc: "a-rejection-names-its-cause-and-missing-refs"
title: "REJECT 는 자기 원인과 기대·받은·빠진 항목을 가리킨다"
status: Draft
created: 2026-12-13
updated: 2026-12-14
author: masc-applier
related: ["evidence-resolves-at-one-boundary-and-the-judge-reads-the-record"]
---

# REJECT 는 자기 원인과 기대·받은·빠진 항목을 가리킨다

- 상태: 초안. 2026-12-13.
- 계기: 연구 노트 `task-4810`(arXiv 2612.16953v1, ACP 와 거짓 확약)가 독립 대조를 통과했다. 노트 정정본 sha256 `7c588999c40181935776997edef0037337726367e602b518e563aa853bff028a`, 대조는 Board 댓글 `c-f6691b1893855cac8dda39ecf7ac33d8`(맞음 8, 다름 0). 이 문서의 초안 Task 는 `task-4843` 이고 정정 내역은 Board 타래 `p-f7737f64f1907b145e3d44b33e09c787` 에 있다.
- 먼저 있는 결정: 증거 경계 RFC(`RFC-evidence-resolves-at-one-boundary-and-the-judge-reads-the-record.md`)가 판정자가 읽을 수 있는 입력을 정한다. 이 RFC 는 판정 행에 무엇을 더 적는지만 다룬다.
- 코드 좌표: `7fccf21f6451509dbcfd8c803d6ca5a9bb84a8dc` 에서 읽고 `20d74c39daa78279495473b6d90e26f0f1be4130` 에서 다시 셌다. 줄 번호는 뒤의 커밋 기준이고, 다른 커밋 기준이면 적혀 있다.

## 0. 요약

- 고칠 문제. 완료 판정의 REJECT 가 사유 문자열 하나만 남기므로, 생산자는 다음 제출에서 무엇을 바꿔야 하는지 기계로 받지 못하고, 하네스는 거절의 원인 조성과 같은 증거 재제출을 사람이 사유를 읽어야만 센다.
- REJECT 도구에 닫힌 원인 열거형 하나를 더한다(D1). 없어도 된다.
- 기대·받은·빠진 항목을 세 목록으로 싣는다. 판정자는 값을 쓰지 않고 하네스가 이미 가진 글자를 가리키고, 소속은 하네스가 검사한다(D2).
- 같은 입력의 재제출을 경계에서 거절하는 안(D3)은 제출을 거절하는 정책이라 운영자가 정한다.
- 판정과 제출을 연결해 네 지표를 센다(D4).
- 첫 PR 은 RFC 초안과 문서 변경 기록만 담는다. 런타임 호출처 변경은 0개다.

## 1. 지금 값으로는 안 되는 이유

### 1.1 논문이 측정한 것 (관찰이지 받아들임 기준이 아니다)

arXiv 2612.16953v1 는 커밋된 출력 가운데 실행 오라클에 실패한 비율을 FCR, 전체 세션 가운데 올바른 커밋의 비율을 TCR 로 재었다.

| 구성 | FCR | TCR | 출처 |
|---|---|---|---|
| ACP, InterCode-Spider, ε=0.4 | 모델 셋 모두 0.000 | 0.083 · 0.900 · 0.700 | 표 2 |
| MCP, 같은 조건 | 0.392 · 0.400 · 0.267 | 0.608 · 0.600 · 0.733 | 표 2 |
| MCP + oracle + retry, gpt-4o-mini, ε=0.2 | 0.000 | 0.855 | 표 3 |
| ACP − oracle (schema only) | 0.615 | — | 표 3 |
| ACP − typed errors | 0.000 | 0.655 | 표 3 |
| LLM 판정자를 오라클로 | 0.333 | — | Limitations. 토큰 23–32배 |

오류의 형식 정보를 빼도 FCR 은 0.000 이고 TCR 은 0.655 다. [논문 표 3](https://arxiv.org/pdf/2612.16953v1#page=7)의 이 실험은 gpt-4o-mini, ε=0.2 조건이다. 표 2 의 완전한 ACP 결과는 ε=0.4 에서 측정했으므로 두 표의 차이를 형식 정보의 효과로 단정하지 않는다. 이 RFC 는 거절 뒤 생산자가 일을 바로잡을 수 있는지 측정한다.

논문 안의 수치 여덟 곳이 서로 맞지 않는다는 것은 노트 3.2 에서 짚었고 대조에서 전부 확인됐다. 쓸 때 주의할 것 둘.

- TCR 0.855 의 주인이 표 3·§4.2("MCP + oracle + retry")와 부록 B("full ACP")로 갈린다. 표 6 의 gpt-4o-mini ACP ε=0.2 TCR 은 0.067, 표 7 의 claude-haiku-4-5 ACP ε=0.2 는 0.850 이라 어느 표와도 맞지 않는 것은 부록 B 의 문장이다. 표 3 의 0.855 가 어느 구성의 값인지는 원문만으로 확정되지 않았다.
- "MCP's 0.000" 이 어느 조건의 값인지 Limitations 에 없다. 위 표의 LLM 판정자 행은 비교 대상을 밝히지 않는다.

### 1.2 MASC 의 판정 경계

- 판정 도구는 값 둘만 받는다. `config/tools/report_review_verdict.toml` (15줄)의 인자는 `verdict`(APPROVE·REJECT)와 `reason`(문자열)이다. 검토 판정의 타입도 글자 하나다. `type verdict = Approve of string | Reject of string`(`lib/task/anti_rationalization.ml:58-60`).
- REJECT 는 사유 문자열이다. `Masc_domain.Verdict_rejected { reason }`. 이 이름은 lib·bin·test 의 ml·mli 에서 109줄에 110회 나오고(lib 는 14파일), 알림은 `notify_reject_verification ~reason`(`lib/verification_protocol.mli:58-63`, `.ml:374`) 한 군데서 Board 글과 SSE 사건 `masc/verification/rejected` 를 낸다. 호출처는 `lib/workspace_metric_hooks.ml:540` 하나다.
- 판정자가 읽은 것은 이미 형식으로 남는다. `evidence_reads`(`lib/verification_evidence_reads.mli`)는 판정자가 부른 도구를 `Record | Live | Other` 로 분류해 판정 사건과 감사 행에 싣는다(`lib/workspace/workspace_task.mli:102-114`). 이것은 "어느 도구를 불렀나" 이지 "읽은 것이 기계 판정 결과인가 서술인가" 가 아니다. 빈 자리도 있다. 공식 클라이언트 세션(Claude Code, ACP 호스트)은 호출 일기를 남기지 않아, 그 판정에는 읽은 목록이 비고 `unjournaled` 실행 하나만 적힌다(같은 파일 6–8행).
- 서버는 이미 CI 결과를 구조화해 읽는다. `Server_github_run_reader.read_checks` 가 그 커밋의 실행을 모두 읽어 끝난 check run 가운데 고유한 것만 `Settled` 로 삼는다(`lib/server/server_github_run_reader.mli:55-67`).
- 같은 입력의 재검토는 판정 쪽에서 이미 막혀 있다. 제출 단위로 깨우는 이유가 task-443 이다(`lib/completion_authority_agent.mli:297-298`). 생산자가 같은 것을 다시 내는 길은 열려 있다. task-174 는 같은 `board:` 참조로 두 시간에 59번 거절됐다(`lib/task/tool_task_completion_review.ml:15-22`).
- 계약과 제출은 갈라져 있다. `required_artifacts` 와 `submitted_evidence`(같은 파일 54–65행, task-1664).
- 손으로 읽은 기준선(2026-11-20~11-26, 증거 경계 RFC §1.1·§8): 제출 272, 승인 175, 거절 89. 거절 89건의 원인은 일 미충족이거나 실행 증거 없음 56, 혼합 18, 읽기 실패만 7, 읽은 것과 상충 4, 계약 문구가 현실과 어긋남 4. 거절 뒤 15분 안 재제출은 58건 중 37건이다.
- 논문의 ABORTED 와 MASC 의 각 작업 전이를 일대일로 대응시키지는 않는다. Task 의 끝 상태는 `Done` 과 `Cancelled` 뿐이다(`lib/types/types_core.ml:190-207`). 취소 요청은 두 경로로 온다. 운영자는 `Operator_cancel` 으로, 담당 Keeper 는 `keeper_task_cancel` 도구(`config/tools/keeper_task_cancel.toml`)로 요청하고 도구 런타임은 이를 `Cancel` 행동으로 넘긴다(`lib/keeper/keeper_tool_task_runtime.ml:925`). 두 요청은 같은 match 가지에서 넘겨진다(`lib/workspace/workspace_task_transitions.ml:217`). 담당자의 취소는 작업을 끝낸다. `Cancel` 은 `Todo`·`Claimed`·`InProgress`·`AwaitingVerification` 를 입력된 사유를 보존한 `Cancelled` 로 바꾼다(`lib/workspace/workspace_task_lifecycle_laws.ml:264-283`). 이 제안은 끝 상태를 추가하지 않는다.
  - 담당자가 `keeper_task_release` 로 반환하면 `Claimed`·`InProgress` 인 Task 는 `Todo` 로 돌아간다. `AwaitingVerification` 에서는 반환할 수 없다(같은 파일 287–303행).
  - `Release_with_handoff` 는 `shutdown_task_release_plan` 의 생성자이고(`lib/workspace/workspace_task_transitions.ml:89`) `lib` 에서 만드는 곳은 서버가 Keeper 를 종료하며 Task 를 정리하는 `lib/keeper/keeper_shutdown_finalize.ml:275` 뿐이라, 생산자가 고르는 포기 경로가 아니다. handoff 에는 `reason`·`failure_mode`·`evidence_refs` 칸이 있다(`lib/types/types_core.ml:450`).

### 1.3 증거 경계 RFC 와의 관계

증거 경계 RFC(제안, 2026-11-26)의 D1–D5·D8 은 "판정자가 읽을 수 있는 입력" 을 다룬다. 6층 "거절 처분" 은 판정 행의 처분과 책임자를 정하기로 했고, 4절은 "거절 사건에는 `reason` 만 실리므로 자리를 새로 만들어야 한다" 고 적었다. 이 RFC 는 그 행에 원인과 가리킨 항목을 더하는 부분만 다룬다. 6층 설계가 먼저 오면 이 RFC 는 그 한 절로 접힌다.

`gh:` 참조 문법(같은 RFC 의 D2)은 main 에 없다. 제출 문법의 분류는 `Artifact_reference`·`Note_reference`·`Collaboration_reference`·`Unresolvable_reference` 넷이다(`lib/workspace/workspace_verification_store.mli` 의 `reference_form`). `lib`·`bin`·`test` 의 ml·mli 에서 `"gh:"`·`` `gh: ``·`gh:https` 꼴로 찾으면 0건이다. 제출 문법에는 CI 결론이 형식 있는 사실로 들어오지 않는다.

## 2. 설계

### D1. REJECT 도구에 닫힌 원인 열거형 하나를 더한다 (선택)

`report_review_verdict` 에 `cause` 를 더한다. 값은 다섯이고 1.2 의 손분류를 회수 방법 단위로 나눈 것이다.

| 값 | 뜻 | 생산자의 다음 걸음 |
|---|---|---|
| `unmet_requirement` | 일이 계약에 못 미친다 | 일을 한다 |
| `evidence_missing` | 일은 있어도 실행 증거를 내지 않았다 | 증거를 붙인다 |
| `evidence_unreadable` | 판정자가 증거를 읽지 못했다 | 참조를 고치거나 읽을 수 있는 형태로 다시 낸다 |
| `evidence_contradicts` | 읽은 것과 주장이 어긋난다 | 틀린 부분을 고친다 |
| `contract_mismatch` | 계약 문구가 현실과 어긋난다 | 계약 고침을 청한다 |

- `reason` 은 그대로 필수다. `cause` 는 없어도 된다. 없거나 사람 판정이면 `unspecified` 로 적는다. 혼합은 주된 하나를 고르고 나머지는 `reason` 에 남긴다.
- 레이블은 판정자의 자기 보고다. 옳음의 근거로 쓰지 않는다. 정확도는 표본 대조로 잰다(4절).
- `Verdict_rejected { reason }` 생성자는 바꾸지 않는다. 원인과 세 목록은 검토 결과에 함께 보존하고 `commit_verdict_r` 의 선택 인자로 보내 판정 사건과 감사 행에 기록한다. 첫 구현에서는 Board 글과 SSE 에 싣지 않는다.

### D2. 기대·받은·빠진 항목은 값을 쓰게 하지 않고 가리키게 하고, 소속은 하네스가 검사한다

REJECT 는 선택으로 세 목록을 싣는다. 논문의 ErrorObject 가 싣는 기대값·받은 값·어긋난 항목이 `expected`·`received`·`missing_ref` 다.

| 목록 | 무엇을 가리키나 | 소속 검사의 기준 |
|---|---|---|
| `expected` | 어긋난 계약 항목 | 해당 제출의 `request.output.required_artifacts` 문자열 목록 |
| `received` | 그 기대에 갖다 댄 제출 증거 | 해당 제출의 `request.output.evidence_refs` 문자열 목록 |
| `missing_ref` | 읽지 못했거나 없던 참조 | 둘의 합집합 |

`required_artifacts` 는 제출 시 계약의 `verify_gate_evidence` 와 `required_evidence` 를 합쳐 정리한 값이다(`lib/task/tool_task_completion_review.ml:47–73`). 제출을 저장할 때 `submitted_evidence` 는 객체 목록으로 바뀌며 판정 요청에서는 이 필드가 빠진다(`lib/verification_protocol.ml:157–176`, `lib/completion_authority_agent.ml:415–431`). 따라서 `note:` 를 포함한 원래 문자열의 소속은 그 제출에 저장된 `evidence_refs` 에서 확인한다.

각 항목은 기준 목록의 한 항목과 글자가 같아야 한다(앞뒤 공백은 벗긴다). 판정자가 새 글자를 쓰지 않으므로 하네스는 해당 항목의 소속만 확인할 수 있다. 그 항목에 대한 판정의 정확도는 별도로 확인한다. 맞는 것만 남기고 빠진 개수는 `unmatched` 로 적는다. 원인과 목록의 짝은 강제하지 않는다. `evidence_missing`·`evidence_unreadable` 은 주로 `missing_ref` 에, `unmet_requirement`·`contract_mismatch` 는 주로 `expected` 와 `received` 에 닿지만 짝을 강제하면 게이트가 된다.

### D3. 같은 입력의 재제출은 경계에서 형식으로 거절한다 (운영자 결정)

직전 거절의 제출과 풀린 증거 스냅샷(참조와 내용 해시)이 같은 재제출은 `prepare_submit_request` 에서 거절한다. 새 규칙 아이디 하나(`task_submit_repeats_rejected_evidence`, `error_class: "deterministic"`, `recoverable: true`)에 직전 `verification_id` 를 실는다. 선례는 같은 자리의 `unresolvable_evidence_ref` 다. 판정자가 못 읽을 참조를 제출 때 거절한 것과 같은 급이다. 제출을 거절하는 정책이라 증거 경계 RFC 의 D3 처럼 운영자가 정한다. 사람 판정이 같은 증거로 다시 내라고 한 경우의 출구도 그때 정한다.

### D4. 판정과 제출을 연결해 네 지표를 센다

1. 거절 판정의 `verification_id` 별로 한 번씩 원인별 거절 수를 센다. 취소·반환·종료 정리는 제외한다.
2. 같은 Task 에서 거절 직후 처음으로 성공한 재제출을 찾는다. 거절 후 15분을 모두 관측한 건을 분모로, 15분 안에 재제출한 건을 분자로 원인별 비율을 낸다. 후속 판정이 아직 없어도 제출은 센다.
3. 거절된 제출과 그 다음 제출의 `output.evidence_refs` 목록을 순서대로 비교한다. 두 목록을 모두 확인한 쌍 가운데 같은 쌍의 비율을 구한다. 식별자나 요청이 없으면 미상으로 따로 센다. 같은 참조가 같은 내용을 보장하지 않으므로 D3 의 스냅샷 비교와 구별한다.
4. D2 의 소속 검사를 통과한 항목 수를 통과한 수와 `unmatched` 의 합으로 나눈다. 비율의 분모가 0이면 값을 내지 않는다.

현재 제출 사건에는 `task_id` 와 선택 사항인 `handoff_context` 만 있다. 제출 당시 `notes` 도 `note:` 참조가 되므로 인수인계만으로 3번을 복원할 수 없다(`lib/workspace/workspace_task_transitions.ml:677–694, 946–983`, `lib/workspace/workspace_task_verification.ml:28–41`). 첫 구현에서 제출 사건에 해당 제출의 `verification_id` 를 기록한다. 판정과 제출 각각의 ID 로 `Verification.load_request` 를 호출해 저장된 목록을 읽고 Task 가 일치하는지 확인한다(`lib/verification_protocol.ml:68`, `lib/verification.ml:309–313`). 공개 알림에는 증거 본문을 더하지 않는다.

## 3. 범위 밖

- 기계 판정 스탬프(읽은 기록이 기계 판정 결과라는 형식). 서술은 제출 문법이 `Note_reference` 로 가르고 호출의 종류는 `evidence_reads.kind` 가 적는다. 비는 것은 하나다. 증거 경계 RFC 의 D2(`gh:` 참조) 뒤로 미룬다. 미룰 때 조건은 둘이다.
  - 증거 경계 RFC 의 D2 에서 서버의 `read_checks` 를 연결해 CI 결과를 읽는다.
  - 이 기록에 기대는 셈은 `unjournaled` 를 따로 센다. 공식 클라이언트 세션의 판정에는 읽은 목록이 비어 "읽지 않은 판정" 과 겉모양이 같다.
- CI 결론으로 APPROVE 를 막는 결정적 거부. `lib/task/anti_rationalization.ml:1-8` 은 "판정은 설정된 평가자 하나에서 나오고 지역 의미 분류기가 없다" 고 적었다. 거부를 더하면 누가 판정을 내는지가 바뀐다. 헌법의 어느 조항에 닿는지는 확인하지 않았다. 별도 결정이다.
- MASC 승인의 FCR. "승인 뒤 틀렸음이 확인된 건" 의 기준이 없다. 후보는 사후 감사 거절, 되돌린 병합, 같은 범위의 재발 Task 이다.
- 판정 값에 셋째를 더하는 일, 승인에 항목별 근거를 요구하는 일. 증거 경계 RFC §3.2·§3.3 가 고르지 않은 길이다.
- 거절의 처분과 책임자. 증거 경계 RFC 6층의 범위다.

## 4. 확인 방법

- 첫 조각의 시험. (1) `cause` 없는 REJECT 와 사람 판정은 `unspecified` 로 적힌다. (2) `cause` 있는 REJECT 는 판정 사건과 감사 행에 같은 값을 싣는다. (3) 현재 `verdict` 만 대조하는 시험(`test/test_anti_rationalization_empty_reject.ml:316–341`)에 `cause` 의 도구 스키마와 도메인 열거형을 대조하는 검사를 추가한다. (4) 세 목록은 각자의 기준에 소속한 것만 남고 빠진 개수가 `unmatched` 다. 계약에 없는 제출 증거를 `expected` 에 적으면 남지 않는다. (5) 판정 직후 프로세스를 재시작해도 원인과 세 목록이 보존되고, 기존 v2 기록은 추가 필드 없이 읽힌다.
- 연결 시험. 인수인계가 없는 두 제출에서 `notes` 가 A→A 이면 같은 목록, A→B 이면 다른 목록이다. 재제출 뒤 아직 판정이 없는 경우, 요청을 잃어버린 경우, 15분을 다 관측하지 못한 경우를 구별한다.
- 기록. 도입 뒤 2주간 D4 를 측정한다. §1.2 의 37/58 은 15분 안 재제출만 센 값이다. 도입 전 기록에서 같은 관측 기간과 분모를 확인할 수 있을 때만 전후를 비교한다. 과거 제출을 연결할 수 없으면 같은 목록의 재제출률은 도입 뒤부터 집계한다.
- 레이블 정확도. 거절 30건의 `reason` 과 `cause` 를 사람이 대조한다. 채택 기준은 리더가 정한다. 여기서 수치를 정하지 않는다.

## 5. 바꿀 파일과 호출처 수

첫 구현 조각(D1·D2 의 기록과 D4 의 제출 식별자). 수는 `7fccf21f` 기준 grep 으로 세고 `20d74c39` 에서 다시 셌다.

| 파일 | 무엇 | 근거 |
|---|---|---|
| `config/tools/report_review_verdict.toml` | `cause`, `expected`, `received`, `missing_ref` 인자 | 지금 2개 인자 15줄 |
| `config/prompts/verification.md` | 값마다 쓰는 때를 한 줄씩 | 열지 않았다. 증거 경계 RFC 가 인용하는 파일이다 |
| `lib/task/anti_rationalization.ml`, `.mli` | 도구 호출을 읽어 검토 결과에 원인과 세 목록을 보존한다 | `.ml` 486행 `verdict_call`, `.mli` 78행 이하 |
| `lib/keeper/verifier_review_owner.ml`, `lib/keeper/verifier_review_commit_intent.ml` | 검토 결과의 저장·복원과 커밋 직전 대조를 함께 확인한다 | 각각 210–242행, 34–52행 |
| `lib/completion_authority_agent.ml`, `.mli` | `commit_verdict_r` 에 값을 넘긴다 | `evidence_reads` 자리: `.ml` 834·847·919–925, `.mli` 66·71·97 |
| `lib/workspace/workspace_task.mli` | 선택 인자 | `evidence_reads` 자리: 102·114행 |
| `lib/workspace/workspace_task_transitions.ml` | 판정 사건·감사 행에 싣고 제출 사건에 `verification_id` 를 붙인다 | 제출 677–694행, 판정 919·978–979행 |

구현 후보 10개 파일이며 시험 파일은 별도로 센다. `Verdict_rejected` 생성자 변경은 없다. `verifier_review_result/v2` 의 판정은 `decision` 과 `reason` 두 필드만 허용한다. 기존 기록은 읽을 수 있도록 두고 새 형식에서 추가 필드를 보존한다. `evidence_reads` 는 커밋 시 실행 일기에서 읽지만(`lib/completion_authority_agent.ml:914–925`), 판정자가 입력한 원인과 목록은 이 방법으로 복원할 수 없다.

둘째 조각(생산자에게 전달): `lib/workspace/workspace_hooks.ml`·`.mli`(결정 타입, 431행·320행), `lib/workspace_metric_hooks.ml`(530·540행), `lib/patchbay_runtime.ml`(2626행), `lib/verification_protocol.ml`·`.mli`(374행·58–63행, 사건 JSON 292–317행), `lib/server/server_routes_http_routes_verification.ml`(받는 필드 검사, 58행). 7개 파일 더.

호출처 수. `notify_reject_verification` 언급은 정의·선언·주석·호출 4곳에 호출처는 1곳. 훅 `verification_notify_verdict_fn` 언급은 lib 에 6곳(`lib/workspace/workspace_hooks.mli:320`, `.ml:431`, `lib/workspace/workspace_task_transitions.ml:1292`, `lib/workspace_metric_hooks.ml:530`, `lib/patchbay_runtime.ml:2626`, `.mli:178`)이고 test 에 17줄 더 있다.

D3 은 `lib/verification_protocol.ml` 의 `prepare_submit_request`, `lib/task/tool_task_completion_review.ml`·`.mli`, `lib/task/tool_task_transition_rejection.ml`(규칙 아이디) 이다. 수는 설계를 확정한 뒤 다시 센다.

## 6. 착지 순서

1. RFC 초안과 문서 변경 기록. 런타임 호출처 변경 0개.
2. 첫 구현 조각. 5절의 구현 후보 10개 파일과 시험. 기록만 남기고 전달은 둘째 조각으로 미룬다. 생산자가 받는 것을 바꾸지 않으니 되돌리기 쉽고, 착지 즉시 D4 의 원인 조성을 셀 수 있다.
3. 둘째 조각. 5절의 7개 파일.
4. D3 은 운영자가 정한 뒤.

## 7. 확인하지 못한 것

- 이 문서의 코드 인용은 모두 읽은 것이지만 빌드와 시험은 하지 않았다.
- `lib/task/anti_rationalization.ml` 486행 `verdict_call` 의 모양, `config/prompts/verification.md` 의 내용, `docs/VERIFICATION-MATRIX.md` 의 전문은 읽지 않았다. 5절의 파일 수는 검토 결과의 보존 경로와 `evidence_reads` 를 참고한 추정이다. 실제 구현은 `lib/completion_authority_agent.mli` 가 두 커밋 사이에 31줄 늘었듯 더 움직일 수 있다.
- 같은 증거 재제출의 현재 비율. 기록이 있는 운영 workspace 에 접근하지 못했다.
- 판정자 레이블의 정확도. 재지 않았다.
- 외부 MCP 클라이언트가 거절을 받는 경로. 노트 4절과 같은 미확인이다.
- 논문의 TCR 0.855 귀속과 Retries 4.0 과 Max retries 3 의 관계. 원문만으로 확정되지 않았다.
- D1 이 15분 안 재제출률을 낮추는지. 가설이다. 논문의 − typed errors 결과가 근거이고 MASC 에서의 효과는 4절로 잰다.
- D2 는 저장된 제출을 기준으로 한다. 과거 요청에서 필수 목록을 읽지 못할 때의 처리 방식은 구현 전에 정해야 한다.
