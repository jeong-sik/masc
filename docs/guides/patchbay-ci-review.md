# GitHub Actions 결과를 팀으로 보내기

한 저장소에서 선택한 PR 검사 결과를 담당자에게 알린다.
**GitHub Actions · 검사 결과별 인계** 프리셋을 쓴다.
저장소마다 팀 이름과 검사 파일을 바꿔 쓸 수 있다.

| [GitHub 실행 결론](https://docs.github.com/en/rest/actions/workflow-runs#get-a-workflow-run) | 수신 연결 ID | Webhook 출력 | 받을 자리 |
|---|---|---|---|
| `success` | `success` | `out.passed` | `reviewers` 그룹 한 명 |
| `failure` | `failure` | `out.failed` | `builders` 그룹 한 명 |
| `timed_out` | `timeout` | `out.undecided` | `coordinator` Keeper |
| `cancelled` | `cancelled` | `out.undecided` | `coordinator` Keeper |

원래 질문에 이어서 대답하려면 [예약](../../config/tools/masc_schedule_create.toml)에
`until_github_run`과 `delivery=receipt`를 지정하고
[keeper_receipt_wait](../../config/tools/keeper_receipt_wait.toml)에 예약 ID를 준다.
서버가 GitHub를 읽을 수 있어야 한다.
이 프리셋은 별도의 수신 경로다. 원래 대화를 재개하거나 실행을 기다리지 않는다.
같은 결과로 같은 사람을 두 번 깨우지 않게 받을 자리를 고른다.

## 설정

1. 운영자가 [설치 예시](../examples/lane-addons/ci-runs.toml)를 설정 폴더의
   `lane-addons/ci-runs.toml`에 복사한다. 처음에는 꺼져 있다.
   네 연결의 `example/project`와 `.github/workflows/verify.yml`을
   실제 `repository.full_name`과 `workflow.path`로 바꾼다.
   같은 저장소에서 검사를 더 연결할 때는 새 설치 ID를 쓴다.
2. [Webhook 설치 안내](lane-webhooks.md#install-the-webhook-lane)를 따라
   내장 Webhook 패키지를 준비한다. 각 연결에는 별도의 서명 키를 등록한다.
   설치 계정용 키 경로는 `.masc/secrets/lane-webhooks/ci-runs/<연결 ID>/signing`이다.
   [키 파일 요건](lane-webhooks.md#credentials-and-identities)을 확인한다.
   설치를 켜고 **Lanes → Add-ons**에서 적용 판본과 출력을 확인한다.
3. **Patchbay → 프리셋**에서 [검사 결과별 인계](../../config/patch-templates/ci-review.toml)를 연다.
   두 그룹과 담당 Keeper를 실제 수신자로 바꾼다. 이 예시는 운영 Keeper를 대상으로 한다.
   설치 이름을 바꿨다면 `addon:review-pipeline/ci-runs` 자리도 바꾼다.
   수신자는 해당 웹훅 원문을 읽을 수 있으므로 케이블의 도착점을 확인하고 켠다.
4. GitHub 저장소의 Webhook 설정에서 필요한 연결 ID마다 하나씩 등록한다.
   URL은 `https://<서버>/api/v1/lane-webhooks/ci-runs/<연결 ID>`다.
   본문은 `application/json`, 구독은 [Workflow runs](https://docs.github.com/en/webhooks/webhook-events-and-payloads#workflow_run)다.
   각 URL과 짝인 키를 GitHub에도 입력한다.
   한 URL로 보내면 그 연결의 조건만 검사한다.

## 실행 범위 선택

- PR을 열었을 때 실행하는 검사에는 기본값 `"/workflow_run/event" = "pull_request"`를 쓴다.
  푸시할 때만 실행하는 검사라면 네 연결의 이 값을 모두 `"push"`로 바꾼다.
  특정 브랜치만 받으려면 `"/workflow_run/head_branch" = "main"`처럼 조건을 추가한다.
- 한 커밋만 받으려면 네 연결의 `deliver_when`에
  `"/workflow_run/head_sha" = "<현재 전체 커밋 SHA>"`를 추가한다.
  새 커밋을 푸시해도 이 값은 자동으로 바뀌지 않는다.
  설치와 케이블을 다시 적용한 뒤 새 판본을 확인한다.
- 재실행 때는 `workflow_run.id`가 같아도 `run_attempt`가 달라진다.
  기본 조건은 두 값이 양수인지 확인한다. 특정 차수를 기다릴 때는
  [실행 URL 뒤에 `/attempts/<차수>`를 붙여 예약](../../config/tools/masc_schedule_create.toml)한다.
  이미 받은 다른 차수의 알림으로 이 대기를 끝내지 않는다.

## 확인

선택한 실행이 끝나면 서명과 본문 조건을 확인한다.
저장소와 검사 경로가 같아야 한다. `action`과 실행 `status`는 모두 `completed`여야 한다.
실행 번호 `workflow_run.id`와 시도 번호 `run_attempt`는 양의 정수여야 한다.
조건에 맞지 않는 유효한 요청도 접수 기록은 남지만 케이블은 울리지 않는다.
기본 설정에서는 `push` 실행과 `neutral` 결과가 어느 쪽에도 전달하지 않는다.
`gh run watch`를 호출한 쪽에서 시간 초과가 나도 검사 결론이 바뀌지는 않는다.

**Patchbay → 통과 기록**에서 전달된 사건 ID를 찾는다.
수신자는 `masc_lane_evidence`로 원본을 확인한다.
동일 연결에서 같은 배달 ID와 같은 본문을 재전송하면 영수증 보존 기간 동안
다시 깨우지 않는다. 다른 배달 ID는 같은 실행이어도 새 사건이다.
[중복 판정 범위](lane-webhooks.md#tell-repeats-apart-when-the-sender-gives-no-id)를 참고한다.

이 배선은 GitHub의 현재 PR을 조회하지 않는다. 이전 커밋의 결과도 도착할 수 있다.
수정이나 리뷰 전에 원문의 저장소, 검사 파일, `workflow_run.id`,
`run_attempt`, `head_sha`를 GitHub의 최신 시도와 PR의 현재 커밋에 대조한다.
커밋이 다르거나 PR을 식별할 수 없으면 현재 PR의 결론은 미확인으로 둔다.
검사 한 건이 통과해도 전체 CI와 리뷰 승인은 따로 확인한다.
시험 신호(`test_signal=true`)는 실제 실행 결과로 쓰지 않는다.
