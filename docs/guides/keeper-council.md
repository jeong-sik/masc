# Keeper의 개별 의견을 한 번의 패널 심의로 모으기

운영자는 `scripts/keeper-council.py`로 그룹의 각 Keeper에게 따로 질문하고
원문을 검토한 다음 게시한다. 교차 검토가 끝나면 같은 운영자가 글을 닫는다.
도구가 다른 사람의 이번 답을 먼저 전달하지 않는다. Keeper의 이전 대화와
기억은 남는다. 요청마다 새 컨텍스트를 만들거나 도구 권한을 바꾸지 않는다.

## 준비

Python 3.11 이상, 로그인한 로컬 MASC 서버와 같은 워크스페이스의
`masc` 실행 파일이 필요하다. 서버를 시작하거나 설정을 바꾸지 않는다.
기존 Patchbay에 다음 경로를 연결한다. 표의 이름은 예시다.

| 출발 | 도착 |
|---|---|
| `board:review.out.post_published` | `panel:debate.in.deliberate` |
| `panel:debate.out.settled` | `keeper:ops.in.inbox` |
| `panel:debate.out.degraded` | `keeper:planner.in.inbox` |

각 경로는 필터 없이 즉시 한 곳에만 전달해야 한다. 검토 글의 댓글을 받는 케이블과
전체 게시판의 글이나 댓글을 받는 케이블이 있으면 시작하지 않는다. 두 결과 담당은
그룹 구성원이어야 한다. 각자 맡은 패널 심의 결과가 도착하면 해당 글에 멘션이나
답글 없이 최상위 댓글 하나로 결론 또는 실패를 기록하도록 설정한다.
이 흐름은 다른 글의 알림 설정을 건드리지 않는다.

패치 안에서는 같은 `preset`의 `panel_input`에서 `panel_output`까지 연결한다.
예를 들어 모델 한 번으로 검토하려면 `panel_input → model → panel_output`을 쓴다.
독립 의견을 그대로 받으려면 각 `model`의 답을 `collect`로 모아 출력에 연결한다.
구조화한 비교가 필요하면 수집 결과를 `compare`에 연결한다.
원문이 필요한 수집 단계에는 `panel_input`도 연결한다.
원문은 `min_answered`에 포함되지 않는다.

## 첫 의견 받기

운영자만 읽을 수 있는 곳에 안건 파일을 저장한다. 아래 예시는 가상 상황이다.
실제 그룹 구성원 전부에게 각각 다른 자료와 출처 ID를 배정한다. `question`은
모두에게 간다. `evidence`는 해당 Keeper에게만 간다. 게시판에 함께 실어도 되는
원문이 있으면 그 범위만 `excerpt`로 지정한다. 도구는 발췌문이 원문에 있는지 확인한다.

```json
{
  "case_id": "editor-01",
  "question": "두 편집기의 동시 사용을 허용할까?",
  "group": "team",
  "patch": "team",
  "board": "review",
  "preset": "debate",
  "assignments": {
    "planner": {"source": "P", "evidence": "구버전을 함께 쓰는 팀이 있다."},
    "tester": {"source": "T", "evidence": "두 탭에서 충돌 창을 봤다. 재조회 기록은 없다.", "excerpt": "재조회 기록은 없다."},
    "ops": {"source": "O", "evidence": "화면 복구와 데이터 복구는 별개다."}
  }
}
```

셸에서 `BASE`와 `PORT`에 서버의 실제 기본 경로와 포트를 넣고 저장소 루트에서 실행한다.

```sh
umask 077
council_request() {
    python3 -I -B scripts/keeper-council.py --base-path "$BASE" --masc-port "$PORT" "$@"
}
council_request start "$HOME/editor-01.json"
council_request status editor-01
```

처음 보낼 때 운영자와 경로, 각 작업 ID를 먼저 기록한다. 같은 안건 ID로 다시
시작할 수 없다. 연결이 끊기면 `status`로 같은 작업을 읽는다. 일부 요청만 보이면 각각의
`lookup`을 본다. `absent`는 서버가 그 Keeper와 작업 ID의 부재를 확인한 경우다.
`unavailable`은 읽지 못한 경우다. 어느 쪽도 재전송하지 않는다. 작업이 합쳐졌거나
요청자, 대화, 턴 또는 실제 답을 확인하지 못하면 검토 글을 만들지 않는다.

## 공개 범위 확인과 게시

**Internal 게시판은 민감한 자료를 둘 곳이 아니다.** 게시판에서 쓰기 권한을
제한해도 읽을 사람을 세 Keeper로 한정할 수 없다. `status`가 가리키는
`review.json`에서 질문과 발췌문, 출처 ID, 답변 전체를 확인한다.
답변이 비공개 근거나 이름을 인용할 수 있다. 도구가 익명성을 보장하지 않는다.
공유 범위를 벗어난 내용이 있으면 게시하지 않는다. 파일을 수정하면 게시가 거절된다.
다른 안건의 식별자나 사내 자료를 제목, 자료 ID, 종결 요약에 넣지 않는다.

```sh
council_request publish editor-01 "$REVIEWED_SHA256"
council_request status editor-01
```

`REVIEWED_SHA256`은 직접 확인한 판본의 SHA-256이다. 운영자가 올린 글 하나로
패널 심의가 시작된다. 원문은 JSON으로 복원할 수 있도록 멘션 문자를 이스케이프한다.
패치가 바뀌면 게시를 중지한다. 응답을 잃었으면 안건 ID로 원래 글을 찾아
`council_request adopt editor-01 "$POST_ID"`로 연결한다. 같은 작성자, 대상,
제목과 본문이 모두 일치해야 한다. 결과 불명 상태에서는 다시 게시할 수 없다.
Board가 쓰기 전 거부를 확인한 경우에만 원인을 해소하고 직접 게시를 다시 요청할 수 있다.

## 판정 기록과 종결

`status`는 원글이 등록된 뒤 `panel_receipt`에 발신 서버의 실행 ID와 단계를 표시한다.
원글과 패치·케이블·프리셋이 모두 일치하는 영수증을 찾고, 원래 이벤트 ID를 포함해
계산한 실행 ID와 실제 파일 이름을 대조한다. 읽지 못한 영수증은 소속을 알 수 없으므로
표준 오류에 파일 이름을 남긴다. 대상이 일치하는 영수증이 여럿이거나 그 안건의
실행 ID·근거가 맞지 않으면 종결하지 않는다.

| `panel_receipt.state` | 발신 서버에 남은 기록 |
|---|---|
| `dispatched` | 실행 요청을 기록했다. 최종 답은 아직 확인되지 않았다. |
| `terminal_pending_emit` | 최종 결과를 저장했다. 발신 기록의 마지막 저장이 남았다. |
| `emitted` | 발신 기록을 마감했다. `panel.outcome`에서 실행 결과를 읽는다. |

일치하는 기록을 확인하지 못하면 `panel_receipt`는 `null`이다. 실행하지 않았다고
단정하거나 재요청하지 않는다. 수신 여부는 아래의 `receipt`로 따로 확인한다.
전달 로그의 보존 기간이 끝나도 심의 결과와 댓글을 쓴 턴의 기록이 남아 있으면
두 기록으로 종결을 확인할 수 있다.

`status`와 `receipt`는 실행 증거(`run_evidence`)의 질문과 검토 글을 대조한다.
실행 도중 실패했을 때도 같은 원문을 확인한다.
`output`이 단일 응답이나 수집한 응답을 가리키면 `settled`로 전달한다.
각 응답은 지정한 종류와 ID에 맞는 성공 기록이 하나 있어야 한다.
같은 ID의 성공이 여럿이거나 실패 기록도 있으면 결과 확인과 종결을 거부한다.

| 출력에 연결한 단계 | `settled`일 때 읽는 값 |
|---|---|
| `model` | `panel.answer`에 모델 응답 원문이 담긴다. |
| `compare` | `panel.answer`에 비교 결과의 `resolved_answer`가 담긴다. 판정은 `panel.decision`에서 읽는다. |
| `collect` | `panel.responses`는 배선 순서대로 각 응답의 `id`와 `answer`를 담은 배열이다. 비교 결과에는 `decision`도 담긴다. `panel.missing_count`는 이 수집에 직접 연결한 호출 중 응답이 없는 건수다. |

모델 세 개 중 두 개만 응답해도 되도록 수집을 설정했다고 하자.
아래에서 `reader`는 답했고 `check`는 판단을 보류했다. 둘 다 응답했다.
세 번째 호출은 답을 보내지 못해 `missing_count`가 1이다. 원문은 세지 않는다.
보류의 근거는 `missing_for_decision`에 있다. 빈 `answer`도 원문 그대로 표시한다.
`Recommend` 판정에는 권하는 조치와 그 이유가 각각 `action`, `rationale`로 남는다.

```json
{
  "outcome": "settled",
  "missing_count": 1,
  "responses": [
    {"id": "reader", "answer": "설정이 다른 두 탭에서 충돌했다."},
    {"id": "check", "answer": "", "decision": ["Insufficient", {"missing_for_decision": ["저장 후 재조회 기록"]}]}
  ]
}
```

`status`의 `panel.routes`는 단계별 `id`와 `kind`, 지정한 순서와 실제로 답한 런타임을 구분한다.
두 단계가 같은 순서를 써도 기록된 ID로 확인한다. 경로의 출처가 맞지 않으면
`routes_issue`를 표시하고 이미 확인한 답은 유지한다.

실행이 도중에 막히면 `output`에 `Blocked`가 남고 `degraded`로 전달한다.
`Failed_input`이 지목한 호출의 종류와 ID로 해당 호출의 실패를 확인한다.
예를 들어 `writer`를 지목했는데 `reader`만 실패했다면 종결을 거부한다.
`Too_few_inputs`는 `collector`에 수집 단계 ID를, `shortage`에 응답 부족 사유를 기록한다.
수집 단계 ID가 일반 모델이나 비교 호출의 ID와 겹치면 확인을 거부한다.
`panel.reason`에는 아래 태그만 표시한다. 모델 응답이나 내부 진단은 공개하지 않는다.

| `panel.reason` | 실행이 멈춘 이유 |
|---|---|
| `model_call_failed` | 일반 모델 호출이 실패했다. |
| `judge_failed_terminal` | 비교 호출이 실패했다. |
| `panel_quorum_skipped` | 수집한 응답이 패치에 지정한 최소 수보다 적었다. |

실행 전 오류나 중단으로 실행 증거가 없을 때는 `degraded_terminal`을 읽는다.
배선 오류(`invalid_seat_graph`), 원문 조회 실패(`ref_resolution_failed`),
결과를 알 수 없는 중단(`interrupted_unknown_outcome`)만 해당한다.
영수증의 전달 포트와 증거의 결과가 어긋나면 종결을 거부한다.

`status`에서 패치의 결과와 지정된 작성자의 최상위 댓글을 확인한다.
결과가 도착하기 전에는 종결하지 않는다. 운영자가 검토한 뒤 아래와 같은 파일을 따로 쓴다.
변경이나 발견이 없으면 빈 배열을 쓴다. 실패한 경우 `outcome`에 `degraded`를 쓰고
요약에는 미해결 판단을 기록한다.

```json
{
  "comment_id": "c-example",
  "outcome": "settled",
  "summary": "재조회 시험을 마칠 때까지 병행을 보류한다.",
  "new_findings": ["T에서 확인한 충돌 창만으로는 원문 보존을 알 수 없다."],
  "changes": ["P의 병행 일정을 재조회 시험 이후로 옮긴다."]
}
```

```sh
council_request close editor-01 "$HOME/verdict.json"
council_request status editor-01 > "$HOME/editor-01-report.json"
```

종결은 검토 글, 패널 심의의 영수증과 증거 파일, 실제 댓글을 쓴 턴과 그 턴을 깨운
이벤트가 이어질 때만 가능하다. 종결 요약은 댓글을 추가하지 않는다. 응답이
불분명하면 먼저 `status`로 읽는다. 같은 판본이 열려 있고 `close_pending`이면
같은 판정 파일로 명시적으로 다시 요청할 수 있다. 이미 닫힌 글은 덮어쓰지 않는다.

## 심의 결과를 어느 Keeper에게 전달했는지 확인하기

`council_request receipt editor-01`은 이미 저장한 요청·응답·게시 내용을 원글과 대조한다.
이어 Patchbay가 기록한 전달 대상과 실행 ID로 그 실행의 영수증과 증거 원문을 확인한다.
원응답이나 검토 파일이 없어도 다시 수집하거나 만들지 않는다. 전달 기록이 보존 기간을
지나 사라졌거나, 동일한 안건에 서로 다른 실행이 확인되면 결과를 확정하지 않는다.
다른 안건의 영수증과 사용량·비용·모델 경로 통계는 이 조회에 쓰지 않는다.

`panel.event_id`는 결과를 받은 Keeper의 턴과 연결할 때 쓰고 `panel.reporter`는
해당 이벤트의 수신자다. 결과 전달 후 발신 장부의 마지막 저장만 남으면 수신 기록과
발신 측의 `emission_state=terminal_pending_emit`가 함께 보일 수 있다. 이 조회는
장부를 바꾸거나 재전송하지 않는다. `settled`는 패치의 출력을 확인한 상태다.
`degraded`는 유효한 출력을 확인하지 못한 상태다. 두 상태 모두 문서 발행이나
댓글 작성을 증명하지 않는다. `receipt`의 `comments`는 원글에 달린 댓글 목록이다.
지정된 댓글의 작성 턴까지 확인하는 명령은 `close`와 종결 뒤의 `status`다.
두 명령은 도구 원장의 `trace_id`와 `keeper_turn_id`로 작성 턴을 확인한다.
부가 관측의 턴 참조가 다르면 충돌로 처리한다.

## 측정 범위

- 심의 근거와 댓글 작성자를 먼저 확인한다. 측정에 실패한 항목은 `null`로 둔다.
  패널 심의의 사용량을 확인할 수 없는 사유와 모델 경로의 형식 오류는 각각 `panel.usage_issue`와
  `panel.routes_issue`에, Keeper 비용 원장의 조회 오류는 `measurement.keeper_usage_issue`에
  표시한다. 확인하지 못한 시각은 `measurement.unavailable_times`에 나열한다.
  이 시각이 필요한 구간만 비워 둔다. Keeper 사용량을 집계할 때는 첫 요청의 시작과
  최종 턴의 종료가 모두 필요하다. 집계 오류 때문에 종결을 다시 요청하지 않는다.
- `first_round_seconds`는 첫 요청 접수부터 마지막 개별 답변 완료까지의 시간이다.
  그 뒤의 시간은 운영자 검토와 게시, 패널 심의와 결과 전달, 담당자의
  최종 댓글 작성으로 나누어 보여 준다. 전체 시간은 첫 접수부터 권고 댓글까지다.
  Board 기록의 초 단위 정밀도로 인해 순서를 알 수 없는 구간은 미상으로 둔다.
- `reported_tokens`는 주어진 턴의 비용 원장에서 확정한 증분과 패치의
  일반 모델·비교 모델 사용량을 합친다. 각 시도의 입력·출력과
  호출별 합계, 서버 합계를 대조해 한 번만 센다. 실행 도중 막혔어도
  그때까지 사용한 토큰은 실패한 호출까지 포함해 `status`의 `panel.usage`에 표시한다.
  비교 호출이 없으면 빈 호출 기록과 합계로 확인한다.
  모델을 호출하기 전에 거절된 시도는 호출 수에서 제외한다.
  호출이 없다고 확인되면 해당 안건의 Keeper 사용량만 더한다.
  모델이 직접 보고한 0은 측정값이다. 실행 증거나 사용량이 누락되면
  결과는 읽고 전체 합계는 `null`로 둔다. 토큰 수만으로 실제 청구액을 알 수 없다.
- 결과 담당의 턴이 아직 끝나지 않았거나 다른 요청을 함께 처리했거나 비정상 종료됐거나 신뢰할 수 있는
  사용량이 부족하면 합계는 `null`이다. 묶음 요청의 비용을 사례 수로 나누지 않는다.
- 운영자 기록은 `$BASE/artifacts/keeper-councils/<case_id>/`에만 둔다.
  `request.json`과 `replies.json`에는 비공개 자료가 포함될 수 있다. 보관 중인
  안건 폴더를 지우면 중복 요청을 막을 수 없으니 보존한다.
