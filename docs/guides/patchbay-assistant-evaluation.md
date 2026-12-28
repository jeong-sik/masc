# Patchbay 계획서 도우미 평가

아래 도구는 계정과 네트워크를 사용하지 않습니다. 고정된 입력을 보여 주고,
따로 수집한 기록을 채점합니다. 패치를 저장하거나 켜지 않습니다.

| 평가 | 시작 상태 | 통과 기준 |
| --- | --- | --- |
| `single` | 빈 초안 | 한 요청의 연결과 조건이 맞거나 사람이 답변을 확인함 |
| `edits` | 기존 연결이 있는 초안 | 대화의 모든 요청에서 기대한 결과가 나오고 기존 설정이 유지됨 |

기본 평가 20건과 수정 대화는 분리해 보고합니다. [설계 초안](../rfc/RFC-a-person-asks-their-own-runtime-for-a-draft-patch.md#3-평가를-먼저-둔다)의
18/20은 같은 개인 런타임으로 기본 평가를 한 건당 한 번 실행했을 때의 기준입니다.
CI가 정답 경로를 도구로 재생한 결과를 모델 점수로 세지 않습니다.
연결이 정확해도 서버가 활성화를 차단하면 해당 요청을 통과로 세지 않습니다.
차단 사유와 경로 오류를 따로 보고하므로 두 문제가 함께 발생해도 각각 확인할 수 있습니다.

## 입력 꺼내기

저장소 루트에서 실행합니다. 공유 호스트에서는 저장소의 로컬 검증 지침을 따릅니다.

```sh
dune exec test/score_patch_assistant.exe -- single
dune exec test/score_patch_assistant.exe -- edits
dune exec test/score_patch_assistant.exe -- edits keep-review.toml
```

이름을 생략하면 사례 목록이 나옵니다. 이름을 주면 모듈과 예약 대상, 신호를 내지 않는
출력, 시작 TOML과 사용자 요청 목록을 출력합니다. 평가자는 이 조건을 갖춘 격리 환경에서
시작합니다. 설정이나 권한이 다른 운영 패치를 평가에 사용하지 마세요.

공유 예제에는 소유자가 없습니다. 개인 패치로 평가할 때는 시작 전에 확인한 사용자 ID를
입력 추출과 채점 양쪽에 똑같이 지정하세요. 예제의 소유자는 서버의 쓰기 정책으로 정하고,
기록 속 소유자는 그대로 비교합니다. 소유자가 빠지거나 바뀌면 실패합니다.

```sh
dune exec test/score_patch_assistant.exe -- --owner person-a edits keep-review.toml
dune exec test/score_patch_assistant.exe -- --owner person-a edits keep-review.toml artifacts/keep-review.json
```

시작 TOML이 `enabled = true`인 사례는 이미 켜진 패치를 수정합니다. HTTP로 기록을 수집한다면
격리 환경에 같은 설정으로 저장된 패치와 해당 `expected_revision`을 사용하세요. 새 패치로 제출하면
서버가 켜짐을 해제하므로 이 사례와 시작 상태가 달라집니다.

1. 사례마다 원본 초안으로 새 대화를 엽니다. 매번 현재 요청 한 건만 도우미에 입력하세요.
   다음 요청과 정답 파일을 모델에 넘기지 않습니다.
2. 같은 대화 안에서 이어서 요청합니다. 첫 답이 질문이면 원본에서, 제안 뒤에 질문이
   오면 직전 제안에서 계속합니다. 전체 취소 후에는 대화를 유지하고 원본에서 다시 시작합니다.
   중간에 적용하거나 이전 답을 정답으로 고치거나 마음에 들 때까지 재시도하지 않습니다.
3. 요청 원문과 각 응답을 순서대로 JSON 배열에 보관합니다. 로컬 기록은
   `artifacts/` 아래에 두고 계정 토큰이나 HTTP 헤더는 저장하지 않습니다.

## 기록 채점하기

배열의 각 항목에 `request`와 `response`를 넣습니다. `response`는 해당 요청의
`patch-plans` 응답입니다. 서버가 반환한 값을 그대로 기록하세요.

- `proposed`에는 전체 `toml`과 `activation_blocked`가 필요합니다. 활성화할 수 있으면
  `null`, 차단됐으면 사유 문자열입니다. 이 필드가 없는 옛 기록은 입력 오류입니다.
  누락된 값을 임의로 `null`로 채우면 차단 여부를 확인할 수 없습니다.
- `reply`와 `restored`에는 `message`가 필요합니다. `restored`는 취소할 제안이 있을
  때만 유효합니다. 답변에 ‘취소’라고 써 있어도 `reply`만으로는 복구가 성립하지 않습니다.
- 실패한 요청은 `{"kind":"failed"}`로 남깁니다.

다음은 실제 모델을 부르지 않고 검토 절차를 연습하는 예입니다. 원문은 사례에서 읽고
예시 답변만 붙입니다. 기존 기록과 섞이지 않도록 임시 폴더를 사용합니다.

```sh
mkdir -p artifacts
folder=$(mktemp -d artifacts/patch-evaluation.XXXXXX)
dune exec test/score_patch_assistant.exe -- single ambiguous.toml |
  jq '[{request: .requests[0], response: {kind: "reply", message: "ivy와 ben 중 누구에게 검토를 맡길까요?"}}]' > "$folder/answer.json"
dune exec test/score_patch_assistant.exe -- single ambiguous.toml "$folder/answer.json" --review
```

실제 기록은 해당 사례 이름과 함께 지정합니다.

```sh
dune exec test/score_patch_assistant.exe -- edits keep-review.toml artifacts/keep-review.json
```

- `--review`를 붙이면 사람이 질문과 실제 답변을 읽고 제시된 기준에 따라 판정합니다.
  `y`는 충족, `n`은 미충족, Enter는 보류입니다. 기록에 들어 있는 자체 판정은 무시합니다.
- 종료 코드 0은 전부 통과, 1은 미통과·활성화 차단·검토 대기, 2는 입력 오류입니다.
  요청 순서가 바뀌거나 응답이 누락된 기록으로는 통과할 수 없습니다.
- 경로 비교에는 Patchbay의 `Patchbay_cable_changes.between`을 사용합니다.
  임시 ID와 표시 순서는 달라도 됩니다. 수신자·전달 횟수·전송 시점·필터·게이트와
  행위자 제외 조건이 맞아야 합니다. 편집 대화에서는 켜짐 상태와 권한을 포함해 연결
  이외의 내용도 보존해야 합니다. 마지막에 복구하더라도 중간에 틀린 요청은 남습니다.

직접 배선과 비교할 때는 같은 초안과 목표로 시작해 올바른 결과를 확인할 때까지의
시간, 다시 요청한 횟수, 수동 수정 횟수를 각각 기록하세요. 이 수치는 별도 사용성 관찰이며
연결의 정답 판정에 가산하지 않습니다.
