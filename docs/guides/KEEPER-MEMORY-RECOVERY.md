# Keeper 메모리 처리와 복구

Keeper 턴 완료와 Memory 반영은 별도 단계다. 턴을 마치면 보존한 원문을 읽으라는
신호가 Librarian lane으로 간다. 다음 턴 전에 반영이 끝난다는 시간 약속은 없다.

## 상태부터 구분한다

| 관측 | 의미 | 다음 행동 |
|---|---|---|
| `processing` | 기존 worker 결과를 기다림 | 기존 원 요청의 결과를 관측한다. |
| `capacity` | worker 접수 전 용량 거절 | 해당 installation의 실제 용량 반환 신호로 다시 진행한다. |
| `missing_after_dispatch` | 전송 의도 뒤 worker에서 원 요청을 찾지 못함 | Memory lane이 원 요청·host Exact·실행 proof·범위 receipt를 확인해 적격한 원본의 복구를 자동으로 잇는다. 실행되지 않았다는 뜻은 아니다. |
| `outcome_unknown` | 원 실행 결과가 불명확함 | 원인과 권위 있는 결과 증거를 확인한다. |
| `local_failure` | 로컬 복구 작업이 결과를 반환하지 못했거나, 명시적 memory admission pass가 자기 오류로 끝남 | 표시된 원인과 복구 근거를 확인한다. |

뒤의 세 상태는 기존 typed `needs_attention` 규칙에 따라 조치 필요로 표시된다.
durable history와 명시적 memory admission 중 하나라도 해당하면 Keeper를 한 번 센다.
일반 processing과 섞거나 stopped 수로 바꾸지 않는다.

## 사용할 수 있는 명령

선택한 Keeper의 채팅에서 `/memory status`로 서버 관측 행을 조회한다.
대기 원인과 durable 측정 시각을 함께 본다. 원 요청 ID는 대시보드의 상세 pending/admission
관측 JSON에서 확인한다. 요청마다 원문 전체를 다시 계산하는 것은
아니다. admission wait와 durable 측정은 별도 관측이며 durable 시각으로 admission의
최근 상태까지 판단하지 않는다.

`/memory`만 입력하면 timeline 표시가 바뀐다.

## 원 결과로 자동 복원할 수 있는 경우

원 호출의 host execution proof는 저장됐지만 Exact terminal publication이 끊긴 경우,
다음 유효한 wake에서 submit-once 소비자가 결과를 복원할 수 있다. worker에 원 요청이
나열되지 않거나 worker가 Off여도 이 복원은 worker RPC·provider 호출을 하지 않는다.

복원은 같은 원 요청 claim 아래에서 전체 record·proof와 마지막 Started ordinal,
원본 schema를 검증한다. 일치하는 `Call_ended`만 저장한 뒤 다시 읽는다. 그 뒤에도
소비자의 원본 답변 검증, 실제 Memory 반영, 범위 receipt 확인, 해당 stream의 ACK가
남는다. 원 terminal 복원이 곧 Memory commit은 아니다.

활성 claim이나 proof가 없는 Started는 그대로 둔다. provider refusal proof도 이
경로에서 terminal이나 다음 실행으로 바꾸지 않는다. 이전 attempt, 다른 schema,
손상된 proof, 원 Exact record 없는 orphan proof로 원 요청을 진행시키지 않는다.

## 결과 증거가 없는 정확한 원 요청의 처리

worker와 host Exact record 및 결과 증거가 모두 없는 dispatched original은 위 복원으로
해결되지 않는다. Memory lane은 원본의 worker 부재를 새로 관측하면 그 원본의 차단과
같은 범위의 새 판정을 자동으로 준비한다. 운영자가 Keeper마다 복구를 요청할 필요는 없다.
기다린 사실은 재전송 근거가 되지 않는다.
원본·커서·Memory·worker volume을 지워 미실행 상태로 바꾸지 않는다.

자동 복구는 개별 history 원본의 향후 Memory 적용을 내구적으로 차단하고, 그 원본이
포착한 범위를 현재 Memory로 새로 판단하는 기존 경로를 쓴다. actor는 `librarian`이며,
이미 운영자가 접수한 복구가 있으면 그 actor와 intent를 유지한다. 같은 관측으로 거절된
복구를 계속 새로 만들지 않는다. 차단·새 요청의 보존과 연결 확인 뒤 다음 Memory lane
실행으로 넘긴다. 재시작은 같은 내구 intent와 child를 읽는다. 시간·lag 수치나 새 타이머로
원본을 포기하지 않는다. 실제 Memory receipt와 원문 ACK가 있어야 처리가 끝난다.

## 관측 범위와 배포

Memory health 응답(`keeper.memory_os.current_health.v19`)은 Keeper별 단일
Memory writer(`writer` 필드, `Librarian_writer`)의 상태와 `available_acts`를
노출한다. 서버·TUI·dashboard를 같은 계약으로 배포한다. 다른 schema의 응답을
decoder에 통과시키는 호환 경로는 없다.

`/health?full=1`은 `librarian` 섹션으로 v2 Memory writer 상태를 노출하며,
구형 `keeper_memory_attention` / `keeper_memory_execution` 필드는 단일 writer
컷오버로 제거되었다.

대시보드는 갱신 실패 시 이전 값을 보존하면서 실패와 마지막 관측임을 표시한다.
TUI는 보유 snapshot보다 앞선 행 응답으로 행을 교체하거나 없애지 않고 fleet을 다시 읽는다.
이는 관측 순서를 지키는 동작이며 Memory 실행·복구를 새로 허가하지 않는다.

## 턴을 일부만 반영한 뒤 읽기 위치가 사라진 경우

한 단위 안에서는 먼저 특정 Task에 귀속되지 않은 항목을 읽고, 이어서 해당 턴의
항목을 읽는다. 두 구간 안에서 채팅, 외부 행, 체크포인트, 이력, 내부 응답의 순서가
반복된다. 한 항목까지만 반영할 때 `covers_through.within.partition`에 구간과
슬라이스 경계의 SHA-256을 남긴다. 같은 위치에 같은 줄이 남아 있어도 열린 턴의
기준을 잃으면 아직 읽지 않은 메시지가 반영한 항목 앞으로 이동할 수 있다.

Librarian이 `position_lost`를 보고하면 턴 파일과 반영 기록을 함께 보존하고
파일 ID, 위치, 남은 줄을 확인한다. 일부만 읽은 줄은 그 자리에 끝까지 남아
있어야 한다. 파일의 끝과 저장한 위치가 같아도 이 줄이 사라진 경우가 있다.
위치가 유효해도 저장한 구간과 재구성한 구간이 다르면 자동으로 넘어가지 않는다.

- 원래 줄과 구간을 복원할 수 있으면 복원한 뒤 `resume`으로 다시 확인한다.
- 복원할 수 없고 현재 파일을 처음부터 다시 읽어도 된다면 관리자가
  `POST /api/v1/keepers/:name/memory/act`에
  `{"action":"restart_reading","observed":"<현재 턴 로그 ID>"}`를 보낸다.
  같은 파일에서 자리를 잃은 경우 `observed`는 읽기 위치의 `turn_log`다.
  성공하면 반영 기록에 `Skip (Position_lost)`가 남는다. 기존 Memory와 작업
  상태는 유지되며 이미 읽은 항목이 다시 질문에 들어갈 수 있다.

기존 `item` 기록도 읽는다. 구간 해시가 없는 부분 반영 턴은 저장 위치가 해당
범위 안에 있고, 턴 안의 초기화가 확인되거나 출처가 하나일 때만 자동 재개한다.
예전에는 읽지 못한 시작 줄이 지금은 정상일 수 있다. 여러 저장소의 항목을
섞은 턴은 파일이 정상이어도 업그레이드 후 한 번 재시작이 필요할 수 있다.

새 필드가 담긴 반영 기록을 구버전
바이너리에 넘기면 구버전의 엄격한 디코더가 거부한다. 되돌려야 하면 해당 필드를
읽는 버전을 유지하거나, 변경 전의 일관된 백업을 별도 경로에서 먼저 검증한다.
구버전으로 열기 위해 반영 줄이나 해시를 지우면 안 된다.

## 메모리 철회 도중 응답을 잃거나 503을 받은 경우

TUI에서 세션이 바뀌면 이전 세션의 늦은 철회 응답은 화면에 반영되지 않는다.
세션이나 작업 공간이 바뀌면 복구 안내도 사라진다. 응답을 받지 못했다면 안내가
사라진 것만으로 결과를 판단할 수 없다. 원래 작업 공간과 Keeper를 확인하고
다시 철회하기 전에 해당 기억의 저널과 현재 상태를 대조한다.

철회 요청이 HTTP 503으로 끝나면 상태 코드만으로 반영 여부를 판단할 수 없다.
응답의 `unwritable` 값과 `stopped_at_memory_id`를 확인한다.

| `unwritable` | 확인된 내용 | 다음 행동 |
|---|---|---|
| `snapshot_pending` | 저널의 `commit_seq`에 철회가 기록됐다. | 다시 철회하지 않는다. 저장소를 복구한 뒤 스냅샷이 응답의 `revision` 이상인지 확인하고 목록을 다시 읽는다. |
| `append_unconfirmed` | 기록기가 저널 반영 여부를 확인하지 못했다. | 저장소를 복구한 뒤 저널과 현재 기억을 대조한다. 철회가 반영되지 않았음을 확인한 경우에만 다시 요청한다. |

여러 기억을 한 번에 철회했다면 응답의 `retractions`에 앞선 항목의 결과가
남을 수 있다. 이미 처리된 항목을 포함해 요청 전체를 다시 보내지 않는다.

## 반영 기록 쓰기 중 오류가 난 경우

쓰기 오류 뒤에도 마지막 한 줄이 보일 수 있다. 다시 보낸 요청이 중복 반영될 수
있으므로 반영 기록, 턴 파일, 스냅샷을 함께 보존하고 저장소의 쓰기와 동기화
실패 원인을 먼저 해결한다. 파일을 새로 만들거나 마지막 줄을 잘라내지 않는다.

Librarian은 마지막으로 완성된 줄과 파일 연결 상태를 확인하고 같은 파일과
상위 디렉터리를 동기화한다. 같은 줄이 원래 쓰려던 위치에 있으면 스냅샷을
마저 반영한다. 확인할 수 없으면 기록기가 멈추고, 객체 정리기는 해당 턴 로그의
처음부터 참조를 보존한다. 저장소가 정상화된 뒤 기록기를 다시 열고 기존 반영
결과와 읽기 위치를 확인한 다음 재요청 여부를 결정한다.

운영자가 스냅샷을 채택하던 중 저널을 확인할 수 없어 멈춘 경우에도 먼저
`resume`으로 다시 연다. 기존 채택이 확인되면 다시 채택할 필요가 없다. 계속
불일치가 보고될 때에만 현재 스냅샷을 확인한 뒤 채택 여부를 결정한다.

## Memory 검색과 공유 원장의 결과가 다른 경우

`keeper_memory_search`와 `keeper_memory_select`가 반환한
`memory_writer.state`를 먼저 확인한다. 조회 자체는 새 Writer를 시작하지 않는다.

| 관측값 | 확인할 내용 |
|---|---|
| `none_in_process`, `not_started` | 현재 프로세스에서 확인할 Writer가 없다. 파일에서 찾은 결과가 마지막 반영보다 한 건 뒤일 수 있다. |
| `booting`, `writer_changed`, `retired` | 열거나 갱신하거나 제거하는 중에 읽었다. 등록 상태를 확인하고 안정된 뒤 다시 읽는다. |
| `stopped`, `snapshot_mismatch` | 스냅샷과 저널을 함께 보존하고 마지막 줄이 가리키는 리비전과 바이트 해시를 확인한다. |
| `journal_mismatch` | 검색에 쓴 이력이 불완전하거나 Writer가 가리키는 마지막 행과 다르다. 검색 결과에 없다는 이유로 철회됐다고 판단하지 않는다. |

저널이 사라진 뒤 남은 스냅샷에서 다시 시작하면 이전 철회와 새 철회가 같은
순번을 쓸 수 있다. 이전 보관본의 검색 결과는 남는다. 공유 원장은
`history_complete=false`인 경우 새 저널에서 확인한 철회만 반영한다.
`Molted`로 공간을 비운 사실은 계속 지지 근거가 될 수 있다.

서로 다른 이력을 덮어쓸 위험이 있으면 Writer가 자동 압축을 건너뛴다.
현재 쓰기는 계속되고 저널이 커질 수 있다. 해당 Keeper의 쓰기를 중지하고
`<keeper>.memory-log.jsonl`, `<keeper>.memory-archive.jsonl`, 스냅샷과
관련 턴 파일을 함께 백업한다. 서로 다른 시점의 파일을 순번만 보고 합치지
않는다. 같은 복구 시점의 파일 묶음을 별도 경로에서 검증하고, 복구 후 검색과
새 철회가 원장에 반영되는지 확인한다. 불완전한 보관본의
`librarian.coverage.v2`에는 확인 가능한 철회 구간이 남는다. 구버전은 이
마지막 줄을 읽지 못하므로 되돌릴 때는 호환되는 백업을 사용한다.

## 요청의 시작 위치를 비교할 수 없는 경우

W2는 요청에서 생략한 메시지 중 Writer가 아직 읽지 않은 것이 있을 때의
경고다. 요청과 읽기 위치의 턴 로그 ID가 다르거나, 줄이 사라졌거나, 그 사이에
초기화가 있으면 비교를 보류한다. 로그 시작 줄과 끝 위치, 읽은 줄의 끝과
각 저장소의 기록 지점을 대조한다. 일부만 반영한 줄은 위의 구간 검사를 따른다.
전부 반영한 줄에는 원문 해시가 없다. 같은 ID와 위치, 기록 지점을 모두 유지한
수동 교체는 식별하지 못할 수 있다. 위치를 확인할 수 없는 턴도 요청은 진행하며
해당 Writer의 작업 요약을 싣지 않는다.
