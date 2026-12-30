# PR 검토 요청이 Keeper에 도착했는지 확인하기

검토 요청을 보냈는데 응답이 보이지 않으면 먼저 **어느 단계까지 기록이 있는지** 확인합니다.
한 번의 요청이 재전송될 수 있고 한 턴이 여러 요청을 함께 받을 수도 있습니다.
GitHub에 검토가 올라왔는지는 별도로 확인합니다.

아래 번호는 PR 검토 요청을 추적하는 순서입니다.
대시보드의 [기록으로 따라가기](patchbay-walkthrough.md#하나의-사건에서-처리-결과까지-보기)에서
6단계는 턴 안의 도구 사용 승인입니다. 도구가 승인을 받아도 GitHub에 검토가
게시됐는지는 아래 8단계에서 검토 ID로 확인합니다.

## 다른 저장소 연결하기

어떤 Keeper를 언제 깨울지는 MASC의 Patchbay 케이블에서 정합니다.
GitHub에서 신호를 받는 방법은 두 가지입니다.

| 원하는 동작 | GitHub에서 할 일 | MASC에서 할 일 |
|---|---|---|
| PR 검토를 요청할 때마다 알림 | 저장소 Webhook에서 Pull requests 이벤트와 JSON 전송을 선택합니다. | `github_v1` 수신 연결에 `deliver_when`을 설정합니다. GitHub가 보낸 `X-GitHub-Delivery`로 수신을 확인합니다. |
| 연달아 온 PR 알림을 모아 한 번 발송하고 실행 ID로 추적 | 아래의 요청·발송 워크플로와 저장소별 TOML을 사용합니다. | `masc_v1` 수신 연결에 서명한 요청을 보냅니다. 아래의 1~8단계로 확인합니다. |

### GitHub에서 바로 받기

[Webhook 설치 선언](lane-webhooks.md#install-the-webhook-lane)에 다음 항목을 추가하면
`owner/project`에서 검토자를 지정한 사건만 케이블로 전달합니다.
저장소 Webhook의 주소는 해당 서버의 `/api/v1/lane-webhooks/<설치 ID>/reviews`입니다.
서명 키는 [설치의 비공개 키](lane-webhooks.md#credentials-and-identities)와 GitHub Webhook의 Secret에 넣습니다.

```toml
[[webhooks]]
id = "reviews"
direction = "inbound"
protocol = "github_v1"
identity = { kind = "installation" }
output_id = "review_requested"
secret_name = "signing"
deliver_when = { "/repository/full_name" = "owner/project", "/action" = "review_requested" }
```

Patchbay에서 `review_requested` 출력을 받을 Keeper의 받은함에 잇고
[`wake` 시점](patchbay-walkthrough.md#keeper에게-전달하는-시점)을 선택합니다.
바로 깨우려면 `now`, 다음 틱에 깨우려면 `at_tick`을 사용합니다.
이 경로는 Actions 실행 없이 [커넥터 타임라인](lane-webhooks.md#find-an-existing-installation)에서
수신 이벤트를 열고 같은 ID로 케이블 통과 기록과 수신 턴을 확인합니다.

### GitHub Actions로 묶어서 보내기

1. 저장소에 [요청 워크플로](../../.github/workflows/keeper-review-wake-request.yml),
   [발송 워크플로](../../.github/workflows/keeper-review-wake.yml),
   [발송 도구](../../scripts/review/review_wake.py)와 [설정 파일](../../scripts/review/review_wake.toml)을
   같은 상대 경로로 둡니다. 요청 파일 이름을 바꾸면 TOML의 `request_workflow`를 바꿉니다.
   요청의 **표시 이름**까지 바꾸면 GitHub의 [`on.workflow_run.workflows`](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#workflow_run)도 그 이름으로 맞춥니다.
2. [`masc_v1` 수신 연결](lane-webhooks.md#install-the-webhook-lane)을 만들고 해당 출력을 Keeper에게 잇습니다.
   GitHub의 `keeper-review-wake` 환경은 기본 브랜치에서만 사용하게 설정합니다.
   이 환경의 `MASC_REVIEW_WEBHOOK_URL`과 `MASC_REVIEW_WEBHOOK_KEY` 비밀 값에 수신 주소와 키를 넣습니다.
   알림을 모으는 대기 시간은 이 환경의 [대기 타이머](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments#wait-timer)로 정합니다.
   GitHub Free·Pro·Team에서는 공개 저장소만 대기 타이머를 쓸 수 있습니다.
   비공개 저장소에서 Pro·Team은 환경을 쓸 수 있지만 타이머 없이 발송하므로 연속 알림이 각각 도착할 수 있습니다.
   [환경을 쓸 수 없는 경우](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)에는
   위의 GitHub 직접 수신 방식을 사용하세요.
3. 발송 작업은 [자신이 실행된 커밋](https://docs.github.com/en/actions/reference/workflows-and-actions/contexts#github-context)의
   코드와 TOML을 읽습니다. 예를 들어 다음은 한 수신 연결을 여러 저장소가 공유할 때의 설정입니다.

```toml
[github]
request_workflow = ".github/workflows/triage.yaml"
delivery_id = "repo{repository_id}/pr{pr_number}:run{run_id}"

[http]
timeout_seconds = 30
retry_delays_seconds = [10, 20]
```

저장소 ID가 42이고 요청 실행 21이 PR 8을 가리키면 전달 ID는 `repo42/pr8:run21`입니다.
`{run_id}`와 `{pr_number}`를 한 번씩 넣고, `{repository_id}`는 선택해서 한 번 넣습니다.
필드 사이에는 숫자가 아닌 구분자가 필요합니다. 공백 없는 출력 가능한 ASCII로 작성합니다.
`timeout_seconds`는 각 HTTP 요청의 타임아웃입니다. 이 예시는 연결 오류, HTTP 429 또는 5xx가 나면
10초 뒤, 다시 실패하면 20초 뒤에 같은 요청을 재시도합니다. 빈 배열 `[]`을 쓰면 한 번만 보냅니다.
설정을 읽지 못하거나 요청 경로가 다르면 발송과 조회를 중단합니다.
전달 ID 형식을 바꾸면 같은 요청도 새 사건으로 처리될 수 있습니다.
이미 보낸 요청을 다시 실행하지 말고, 과거 기록은 당시 설정으로 조회하세요.

## 1번부터 8번까지 따라가기

```mermaid
flowchart TD
  A["1 · PR의 특정 커밋"] --> B["2 · Keeper review wake request 실행"]
  B --> C["3 · Keeper review wake 발송 작업"]
  C -->|"전달 ID"| D["4 · MASC Webhook 수신"]
  D -->|"이벤트 ID와 출력 판본"| E["5 · Patchbay 케이블 통과"]
  E -->|"Keeper와 큐 행"| F["6 · Keeper가 입력을 받은 턴"]
  F -->|"로그 안의 시작 위치"| G["7 · 같은 턴의 종료 결과"]
  A -->|"저장소, PR 번호, 전체 커밋 SHA"| H["8 · GitHub 검토 ID와 현재 판정"]
```

| 단계 | 확인할 기록 | 알 수 있는 것 |
|---|---|---|
| 1 | PR의 `head.sha`와 `current_head` | 지금 검토해야 할 커밋 |
| 2 | `requests[].run_id`, `head`, `attempt`, `conclusion` | 어느 커밋에서 요청 워크플로가 실행됐는지 |
| 3 | [발송 실행 이름과 요청 차수](lane-webhooks.md#find-the-sender-for-a-pr-review-wake), `requests[].delivery_id` | 발송 설정에 따라 계산한 전달 ID입니다. 취소된 작업은 GitHub에서 원래 요청 번호로 대조합니다. |
| 4 | `receipt.event_id`, `observed_at`, `redeliveries` | 해당 설치와 바인딩에서 보존한 최초 수신과 추가 수신 횟수 |
| 5 | `receipt.passages[]`의 `patch`, `cable`, `keeper`, `row_id`, `outcome` | 어느 케이블이 어느 Keeper에게 전달했는지 |
| 6 | `receiving_turns[]`의 `keeper`, `log_id`, `turn_ref`, `run_ids` | 해당 Keeper의 턴이 실제로 받은 이벤트들 중 이번 조회에 포함한 요청 |
| 7 | `closed_at`, `outcome` | 시작 행의 바이트 위치를 가리키는 종료 기록. `null`이면 이번 조회에서 종료를 확인하지 못했습니다. |
| 8 | `by_commit[].reviews[]`의 `id`, `account_id`, `submitted_at`, `state` | GitHub가 해당 커밋에 연결한 검토. 종료된 턴이 이 검토를 작성했는지는 두 기록만으로 알 수 없습니다. |

## 운영자가 조회하는 방법

Python 3.11 이상과 GitHub에서 해당 저장소의 Actions 읽기와 PR 읽기 권한이 있는 `gh` 계정을 사용합니다.
MASC 쪽은 해당 설치의 비공개 기록을 읽을 수 있는 운영자가 서버의 실제 기본 경로에서 조회합니다.
기본 경로는 `.masc` 디렉터리의 부모입니다. 설치와 바인딩 ID는
[Webhook 설정](lane-webhooks.md#find-an-existing-installation)에서 확인합니다.

1. PR의 **Checks**에서 요청 워크플로(이 저장소의 **Keeper review wake request**)를 열고 주소의
   `/actions/runs/<숫자>`에서 실행 ID를 복사합니다.
   [요청 워크플로](../../.github/workflows/keeper-review-wake-request.yml)와
   [발송 워크플로](../../.github/workflows/keeper-review-wake.yml)는 실행 ID가 다릅니다.
2. 신뢰하는 MASC 소스에서 아래 예시의 저장소, PR 번호, 실행 ID, 경로와 설치 설정을 바꿔 실행합니다.
   `--config`에는 발송 때 사용한 TOML을 지정합니다. 생략하면 발송 도구 옆의 `review_wake.toml`을 읽습니다.
   같은 PR의 여러 요청을 한 번에 넣으면 각 Keeper의 턴 로그를 한 번씩 읽습니다.
3. 출력에 포함된 내부 식별자는 비공개로 보관합니다. 공개 PR에는 필요한 집계만 남깁니다.

```sh
python3 -I scripts/review/wake-trace.py owner/project 8 \
  --run 21 22 23 \
  --config /path/to/project/scripts/review/review_wake.toml \
  --base-path /path/to/workspace \
  --installation sample --binding incoming
```

명령은 지정한 요청 실행과 해당 PR의 검토 페이지를 `gh api`로 먼저 읽습니다.
이후 로컬의 Webhook 수신 DB를 읽기 전용으로 열고 보존된 Patchbay 통과 기록과
수신한 Keeper의 턴 로그를 대조합니다. Webhook 본문, 키, PR 본문, 검토문, 모델 입력과 응답을 출력하지 않습니다.
요청을 재전송하거나 Keeper를 깨우거나 검토를 게시하지 않습니다.

## 여러 기록이 보일 때

- 같은 전달 ID의 추가 수신은 `redeliveries`에 들어갑니다. 같은 커밋에 대해 새로 요청하면 별도의 실행 ID가 생깁니다.
- 같은 이벤트가 여러 케이블을 지나도 `already_held`는 기존 행을 가리킵니다. `refused`와 `not_delivered`는 수신 턴의 근거로 쓰지 않습니다.
- `receiving_turns`는 **턴 시작 시** 받은 입력을 셉니다. `steer` 등으로
  [대화 도중 먼저 본 알림](patchbay-walkthrough.md#대화-도중-사건이-생기면)은 대기열에 남습니다.
  미리보기를 본 턴과 그 입력을 받아 시작한 턴은 다를 수 있습니다.
- 예를 들어 한 턴의 `run_ids`가 `[21, 22]`면 그 턴이 두 요청을 받았습니다. 반대로 같은 실행 ID가 여러 턴에 있으면 각 턴의 결과를 확인합니다. 어느 경우에도 검토 횟수는 GitHub 검토 ID로 따로 셉니다.
- 시각은 UTC 기준 Unix 초입니다. `request_to_receipt_s`에는 GitHub의 대기와 실행이 포함됩니다.
  `receipt_to_passage_ms`는 수신부터 통과 기록까지, `receipt_to_open_s`는 수신부터 턴 시작까지입니다.
  뒤의 두 값은 같은 수신 시각에서 시작하므로 합산하지 않습니다.
  음수는 시계나 기록 순서를 확인하라는 단서입니다. 시간 차로 두 기록을 연결하지 않습니다.
- `reviews_before_receipt`는 GitHub의 같은 커밋에서 수신보다 앞선 초에 제출된 검토 ID입니다.
  같은 초는 `reviews_in_receipt_second`에 별도로 둡니다. `DISMISSED`는 현재 승인으로 세지 않습니다.
  `COMMENTED`와 `PENDING`은 판정 목록에서 제외합니다. 강제 푸시가 있었다면
  [기존 검토와 변경 이력](../../scripts/review/README.md#reading-one-pull-request-at-once)을 다시 대조합니다.

## 기록이 끊긴 곳에서 확인할 사항

| 관측 결과 | 다음 확인 |
|---|---|
| `receipt: null` | 설치와 바인딩, 요청 실행 번호, [보존 기간](lane-webhooks.md#receive-and-read-an-event)을 점검합니다. 수신 기록이 사라졌거나 아직 도착하지 않았을 수 있습니다. `pr_listed_by_github`도 거짓이면 PR 귀속을 확인할 수 없어 `by_commit`에서 빠집니다. |
| 수신했으나 `passages`가 비어 있음 | `handoff_acknowledged`와 당시 배선, 커넥터 타임라인의 같은 이벤트를 확인합니다. 수신 확인만으로 큐 전달을 보장할 수 없습니다. |
| 큐 행만 있고 해당 턴이 없음 | 해당 Keeper와 이벤트 ID로 Patchbay 통과 이력과 현재 대기 상태를 확인합니다. 아직 기록에 없는 턴이 실패했다거나 실행 중이라고 단정하지 않습니다. |
| 턴 종료만 있고 검토가 없음 | 요청의 커밋과 현재 커밋, 재검토 요청, 기존 지적과 실제 게시 내역을 확인합니다. 같은 GitHub 계정만으로 작성 세션을 특정할 수 없습니다. |
| 명령이 실패함 | GitHub 접근 권한과 요청 종류, PR의 변경 여부, DB와 로그의 가독성, 이벤트와 판본 일치 여부를 확인합니다. 오류를 0건으로 집계하지 않습니다. |

종료 코드 0은 조회 성공을 뜻합니다. 읽지 못하거나 식별자가 충돌하면 결과를 내지 않고 오류로 끝납니다.
조회는 보존 중인 기록을 대상으로 하며 GitHub, DB, 파일 전체를 한 시점에 잠그지 않습니다.

## 리뷰어가 받은 요청을 확인하는 방법

Keeper는 각 입력의 이벤트 ID로 `masc_lane_evidence`의 `webhook_event_id`를 지정해 원래 요청을 읽습니다.
저장소, PR 번호, 요청의 `head_sha`를 현재 PR과 대조하고 이후 정정이나 재검토 요청을 확인합니다.
이미 검토가 있어도 새 요청이 같은 내용인지 직접 확인합니다.
판정을 게시했다면 GitHub에서 실제 검토 ID, 상태, 커밋을 다시 읽습니다.
[리뷰 절차](../../.agents/skills/masc-pr-patrol/SKILL.md)와
[작업 검증 ID로 반려와 수정 제출을 잇는 절차](KEEPER-TASK-QUERIES.md#follow-one-submission-across-turns)는 각각의 원장을 따릅니다.
