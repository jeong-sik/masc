# 워크플로 TOML로 여러 설정을 함께 바꾸기

관리자는 **설정 → 워크플로 TOML**에서 서버에 저장된 패치, 반복 예약의 주기와 전달 방식,
Lane 구독, Lane Add-on 선언과 출력별 모델, 그룹, Keeper 선언을 함께 검토할 수 있습니다.
배선 랙의 **TOML**에서 링크를 열어도 됩니다. 랙에서 아직 저장하지 않은 편집은 그 탭에 남습니다.

## 아침 보고 예약을 패치에 연결하기

1. **패치**와 **반복 예약의 전달 방식과 실행 주기**를 선택하고 **현재 설정 불러오기**를 누릅니다.
   돌아갈 때 쓸 수 있도록 **TOML 내려받기**로 원본을 보관합니다.
2. **반복 예약으로 배선 만들기**를 엽니다. 보고 담당 Keeper나 예약 ID로 검색한 뒤
   함께 움직일 예약을 체크합니다. 검색어를 바꿔도 전에 고른 예약은 남습니다.
3. 새 패치 ID와 전달 시점을 정하고 **TOML 초안 만들기**를 누릅니다.
   같은 이름의 패치가 있으면 다른 ID를 쓰세요. 이때까지 서버에는 아무 변화가 없습니다.
4. **변경 비교**를 누릅니다. 패치의 수신자와 켜짐 상태, 각 예약의 전달 시점,
   긴급도와 답장 유지 여부를 확인합니다. 저장할 새 패치와 그 패치를 쓸 예약을 체크합니다.
5. 선택한 항목의 **저장 순서**를 확인하고 **선택 저장**을 누릅니다. 켜진 패치는 저장 즉시 신호를 받을 수 있습니다.
   다음 회차의 실제 결과는 배선 랙의 **통과 기록**과 예약의 실행 기록에서 확인합니다.

예를 들어 `daily-report` 예약이 이미 `reports`를 깨운다면 다음 파일로 그 한 건만 옮길 수 있습니다.
설치된 예약과 Keeper의 실제 ID를 써야 합니다. 점이나 공백이 든 ID의 출력 주소는
[예약 회차 안내](patchbay-walkthrough.md#예약-회차가-전해지는-방식)처럼 표기하므로 초안 생성을 권합니다.

```toml
version = 1

[patches]
morning = '''
[patch]
name = "아침 보고"
enabled = true

[[cables]]
id = "collect"
from = "schedule:daily-report.out.tick"
to = "keeper:reports.in.inbox"
when = "any"
wake = "at_tick"
'''

[[schedules]]
id = "daily-report"
keeper = "reports"
delivery = "patchbay"
```

- `now`는 즉시 깨우고 `at_tick`은 Keeper의 다음 주기에 전달합니다.
  `carry`는 깨우지 않고 다음 턴에 동봉합니다. 원래 대화에 답하는 예약에는 `carry`를 쓸 수 없습니다.
- 이미 활성 배선이 있다면 파일에서 `[patches]`를 빼고 `[[schedules]]`만 비교할 수 있습니다.
  처음 전환할 때는 담당 Keeper의 받은함까지 추가 조건 없이 전달되는 선 하나가 필요합니다.
- 대기열에서 직접 전달하려면 원본의 해당 예약을 다시 비교하고 그 예약만 저장합니다.
  `delivery = "queue"`에 `urgency`가 있으면 원래 값(`immediate`, `normal`, `low`)도 복원합니다.
  대기열에서 긴급도를 생략하면 기존 값을 유지합니다. `delivery = "patchbay"`는 선이 시점을
  정하므로 긴급도 필드를 지워야 합니다. 새 패치 자체는 남습니다. 더 쓰지 않는 패치는 랙에서 끌 수 있습니다.
- 배선 초안은 기존 예약의 시각, 작성자, 메시지, 답장 주소를 유지합니다.
  일회성 예약과 도구 호출 대기용 영수증은 편집 대상에서 제외합니다.

## 반복 시각을 바꾸기

배선은 그대로 두고 시각만 바꾸려면 **현재 설정 불러오기**에서 반복 예약을 고르고
해당 `recurrence`만 수정합니다. 이미 패치베이로 받는 예약의 선에 조건이 있거나 여러 선이
연결되어 있어도 시각만 바꿀 수 있습니다. 첫 실행 시각은 주기가 실제로 달라질 때 다시 계산합니다.
Keeper의 주기를 생략하거나 원래 주기를 다시 적용해도 다음 실행은 밀리지 않습니다.

```toml
version = 1

[[schedules]]
id = "daily-report"
keeper = "reports"
delivery = "queue"
recurrence = { kind = "cron", expression = "30 8 * * 1-5", timezone = "Asia/Seoul" }

[[addon_schedules]]
id = "morning-quiz"
installation_id = "quiz"
recurrence = { kind = "daily", hour = 8, minute = 30, timezone = "Asia/Seoul" }
```

위 규칙은 각각 평일 오전 8시 30분과 매일 오전 8시 30분을 가리킵니다.
한 시간 간격으로 돌리려면 `recurrence = { kind = "interval", interval_sec = 3600 }`을 씁니다.
간격을 변경하면 저장 시점부터 한 주기 뒤가 첫 실행입니다. 달력 규칙은 다음 시각을 미리
보여 주며, 그 시각이 지나면 다시 비교해야 합니다. 만료 시각과 기존 실행기 한도를 지킵니다.

이미 시각이 됐지만 아직 전달되지 않은 회차는 새 시간으로 덮어쓰지 않습니다.
그 회차가 처리된 뒤 **다시 비교**하세요. 비교하고 저장하는 사이에 다음 회차로 넘어가도
다시 확인해야 합니다. 주기를 그대로 두는 배선 편집에는 이 제한이 없습니다.

`[[addon_schedules]]`는 이미 등록된 Add-on 동작의 실행 주기만 바꿉니다.
설치 ID를 바꾸거나 동작 인수를 새로 지정할 수 없습니다. 직접 실행하는 예약에는 Keeper나 배선이
필요하지 않습니다. 같은 예약 ID를 두 번 쓸 수 없습니다.

## Add-on의 결과를 누가 만들지 정하기

**Add-on 출력별 모델 배정**을 불러오면 서버의 `runtime.toml`에서 Add-on이 결과를
요청하는 출력별 모델 표만 가져옵니다. 계정과 연결 키는 이 항목에 포함되지 않습니다.
먼저 이 파일을 내려받아 두세요. 기존 설정을 복원할 때도 비교 후 선택 저장합니다.

예를 들어 `quiz`가 `grade` 출력을 요청하면 기본 모델 순서를 쓰고 응답을 2,000토큰으로
한정하려면 다음 표를 씁니다. 별도 모델 순서를 유지하려면 불러온 `steps`도 그대로 둡니다.

```toml
version = 1

[runtime.addon_exact_lanes.quiz.grade]
enabled = true
max_output_tokens = 2000
```

- `enabled = false`는 출력을 끕니다. 빈 표는 기본 모델 순서를 사용합니다.
- 표 하나를 저장할 때 해당 출력의 `enabled`, `steps`, `max_output_tokens`를 함께 정합니다.
  워크플로 파일에서 표 전체를 생략하면 그 출력은 바뀌지 않습니다.
- 처음 모델을 배정할 출력은 설치한 Add-on에서 선택된 이름이어야 합니다.

### 모델이 맡은 출력을 패치에 넘기기

모델 표가 있는 출력은 랙의 연결 목록에 나타나지 않습니다. 이때는 한 파일에 새 패치와
전환 요청을 함께 적을 수 있습니다. 다음은 `desk`에서 실행 중인 `quiz`의 채점 요청을
운영자 Keeper `judge`가 담당하는 예시입니다. 실제 설치 ID와 `run_id`, 출력 이름,
등록된 담당자를 쓰세요. `quiz-review`에는 아직 사용하지 않는 패치 ID를 씁니다.

```toml
version = 1

[patches]
quiz-review = '''
[patch]
name = "퀴즈 채점"
enabled = true
operator_authority = true

[[walks]]
id = "grader"
keeper = "judge"
tools = []
instructions = "제출한 답과 채점 기준을 비교해 요청한 형식으로 결과를 반환하세요."

[[cables]]
id = "grade"
from = "addon:desk/quiz.out.exact:grade"
to = "walk:grader.in.run"
wake = "now"
when = "any"
'''

[[patchbay_outputs]]
installation_id = "quiz"
output = "grade"
run_id = "desk"
```

1. 불러온 `[runtime.addon_exact_lanes.quiz.grade]` 표를 `[[patchbay_outputs]]` 요청으로
   교체하세요. 같은 출력에 두 가지를 동시에 적으면 비교가 거부됩니다.
   이미 알맞은 배선이 있으면 `[patches]`를 생략할 수 있습니다.
2. **변경 비교**에서 패치의 운영자 권한, 실행 담당자와 도구, 모델 배정에 표시된
   수신 패치와 실행 절차를 확인하세요. 위 예시는 담당자에게 사용할 도구를 주지 않습니다.
   Keeper의 받은함만 연결해 두면 채점 결과를 돌려줄 수 없습니다.
3. **새 패치와 모델 배정**을 함께 선택하고 저장하세요. 먼저 패치를 저장한 뒤 실제 배선에
   조건 없는 선이 있는지, 실행 절차가 해당 출력을 받는지, 검토한 버전과 일치하는지 확인합니다.
   확인을 마쳐야 해당 출력의 모델 표가 제거됩니다. 두 항목의 저장 결과를 각각 확인하세요.
4. 비교 과정에서는 모델이나 실행 절차를 호출하지 않습니다. 다음 요청의 결과는 통과 기록에서
   확인하세요. 원래 방식으로 되돌리려면 보관한 모델 표를 다시 비교해 저장하세요.

한 파일에 적은 **출력별 모델 배정과 전환은 한 번에 저장**됩니다. 일부만 바꾸려면
그 표만 남겨 비교하세요. 마지막으로 받던 선을 없애려면 먼저 모델 배정이나 대체 경로를 저장하세요.

## 어떤 항목을 저장하는가

| TOML | 적용 단위 |
| --- | --- |
| `[patches]` | 패치 ID별 패치 문서 전체. 배선, 조건, 심의와 실행 순서도 함께 들어갑니다. |
| `[groups]`, `[keepers]`, `[lane_addons]` | 확장자를 뺀 파일 이름별 선언 전체 |
| `[[subscriptions]]` | `keeper_name`, `run_id`, `installation_id`, `output_id`로 식별하는 구독 하나와 `wake` 여부 |
| `[[schedules]]` | 기존 반복 Keeper 예약 하나의 전달 방식, 대기열 긴급도와 선택적 실행 주기 |
| `[[addon_schedules]]` | 기존 Add-on 직접 실행 예약의 주기 |
| `[runtime.addon_exact_lanes.…]`, `[[patchbay_outputs]]` | 파일에 적은 출력의 모델 배정 또는 실행 절차로 전환 |

각 선언은 원래 TOML을 문자열 값으로 담습니다. 원문에서 필드를 뺄 경우 해당 문서의 그 설정이
사라질 수 있습니다. 파일에 없는 **문서**와 선택하지 않은 항목은 그대로 둡니다.
구독의 `wake = false`는 그 구독을 계속 유지하면서 깨우지 않는다는 뜻입니다.

**항목마다 저장 결과가 다를 수 있습니다.** 대기열로 돌아가는 예약을 먼저 저장하고,
설정 문서를 적용한 다음, 실제 저장된 선으로 예약을 넘깁니다. 대기열로 복귀하지 못한
예약에 필요한 선을 끊는 변경은 거부합니다. 복귀할 예약을 선택하지 않았을 때도 같습니다.
예를 들어 패치 저장 후 예약이 충돌하면 패치는 저장되고 예약은 그대로입니다.
**다시 비교**를 눌러 아직 필요한 변경만 선택하세요. 꺼진 선이나 새로 바뀐 선을 근거로
기존 대기열 예약을 옮기지 않습니다. 기존 배선을 다른 패치로 옮길 때는 새 연결을 먼저 저장한 뒤
이전 선을 지우세요.

내려받은 파일에는 Keeper 지시문과 직접 입력한 설정이 들어갈 수 있습니다.
권한이 있는 곳에만 보관하세요. 개인 소유 선언은 제외합니다. 편집기는 브라우저 영구 저장소에
원문을 쓰지 않습니다. 이 파일을 서버 폴더에 놓아도 자동으로 읽지 않습니다.
공급자 계정과 연결 토큰, 다른 모델 배정은 각자 설정에서 관리합니다.

## API로 검토하기

관리자 권한으로 `/api/v1/settings/workflow/` 아래에 JSON을 POST합니다.
응답은 캐시하지 않습니다.

| 경로 | 요청 | 결과 |
| --- | --- | --- |
| `export` | `{"items":["patches","schedules"]}` | `toml`, 생략 수, 잠금 경고, 예약 선택 목록. 다른 항목은 `groups`, `keepers`, `lane_addons`, `lane_subscriptions`, `runtime`(Add-on 출력별 모델)입니다. |
| `draft` | `{"patch":"morning","wake":"at_tick","schedules":[{"id":"daily-report","keeper":"reports"}]}` | 쓰기 없이 만든 `toml` |
| `preview` | `{"toml":"…"}` | 저장 순서대로 `rows`에 항목별 판정, `save_group`, 차이 또는 거부 사유와 `seen`. `patches`에 저장 후 켜짐 여부, 운영자 권한과 연결 수 |
| `apply` | 같은 `toml`과 저장할 행의 `item`, `name`, `seen`을 담은 `selected` 배열 | 각 행의 `outcome`. 새 문서의 `seen`은 `null`입니다. |

`ok`만 보고 전체가 저장됐다고 판단하지 마세요. `written`과 `unchanged`가 반영된 항목입니다.
`conflict`, `refused`, `unconfirmed` 또는 통신 실패가 있으면 저장본부터 다시 확인합니다.
