# 운영자 퀴즈

World에서 무엇이 바뀌었는지 묻고 그 근거를 함께 읽는다.
한 설치가 낸 질문과 채점 기록을 Dashboard와 TUI가 함께 쓴다.

## 첫 문제 받기

1. Dashboard에서 운영자 계정으로 **Lanes → Add-on → + 등록**을 연다.
   내장 패키지에서 `operator-quiz`를 고른다.
   **패키지 탐색 → Operator quiz → 등록 설정**에서도 열 수 있다.
   자료와 문제 언어, 학습 날짜를 나눌 시간대를 확인하고 등록한다.
   처음에는 자료를 고르지 않은 상태다.
2. 설치의 **출제·채점 모델**을 열고 복사할 모델 순서를 고른다.
   사용할 서비스와 모델을 확인한 뒤 `author`와 `grade`에 각각 연결한다.
   선택한 자료의 본문과 풀이 기록이 모델 제공자에게 갈 수 있다.
   설치의 **기록 권한**에서 출처를 더하거나 뺄 수 있다.
3. 설치에서 **지금 출제**를 눌러 한 번 받아 본다.
   요청 접수 뒤에도 출제에 실패할 수 있다.
   회차 상태와 실제 도착한 질문을 확인한다.
4. **정기 출제 → 출제 예약하기**에서 반복 주기와 방식을 정해 저장한다.
   처음 제안하는 값은 평일 오전 9시, 3문제, 첫 24시간이다.
   시간대는 예약 편집기에 보이는 값을 확인한다.
   예약기가 지원하지 않는 지역은 브라우저의 시차를 제안한다.
   등록만 하거나 화면을 다시 열어도 예약은 생기지 않는다.
   운영자가 만든 예약은 목록에서 수정한다.
   Keeper가 만든 예약은 [설치본 갱신과 출제 복구](#설치본-갱신과-출제-복구)를 따른다.

| 고르는 방식 | 받는 문제 |
|---|---|
| 섞어 풀기 (`mixed`) | 새 자료와 아직 헷갈리는 내용을 선택형·서술형으로 푼다. |
| 한 가지 고르기 (`quick`) | 하나를 고른다. 선택지로 낸 답은 정답 키로 채점한다. |
| 직접 설명하기 (`explain`) | 이유를 쓴다. 채점 모델의 판정을 기다린다. |
| 오답 다시 풀기 (`review`) | 놓친 지 오래된 문제부터 원래 근거로 다시 낸다. 새 자료를 읽거나 출제 모델을 부르지 않는다. |

새 자료는 첫 조회에서만 지정한 시간만큼 거슬러 올라간다.
마지막으로 문제를 낸 위치가 있으면 그곳부터 읽는다.
처음 읽을 기간을 비우면 첫 회차를 연 시각부터 읽는다.
자료가 없었던 첫 시도 뒤에는 기간을 늘려 다시 요청할 수 있다.
예약을 둘로 나누면 평일에는 변경 내용을, 주말에는 오답만 받을 수 있다.

## TUI에서 설치하기

1. 운영자 계정으로 **런타임 → Add-on**에서 `p`를 누른다.
   **Operator quiz**를 고르고 미리보기가 열리면 `e`로 등록 양식을 연다.
2. `Tab`으로 문제 언어와 학습 시간대, 자료를 차례로 확인한다.
   언어는 TUI 설정을 따르고 시간대는 `UTC`로 시작한다.
   한국 날짜로 기록하려면 `Asia/Seoul`을 적는다.
   서버가 시간대를 읽지 못하면 저장하지 않는다. 양식에서 시간대만 고쳐 다시 보낸다.
3. `←`나 `→`로 필요한 자료만 `on`으로 바꾼다.
   Wiki, Board 공개 글, 게시된 공유 Artifact, Task, Goal, 공유 World Memory 중에서 고른다.
   자료와 답안은 모델로 전송될 수 있다. 처음에는 모두 `off`다.
4. 설치 정보에서 ID와 실행 그룹을 확인하고 `Enter`로 등록한다.
   선택한 자료와 언어, 시간대는 전송할 때 `binding`에 들어간다.
   설치 정보에 `binding`을 또 적거나 다른 패키지로 바꾸면 등록하지 않는다.
   계정이나 작업 공간이 바뀌어 다시 연결하면 저장하지 않은 등록 양식이 닫힌다.
   추가 권한과 모델, 정기 출제는 위의 Dashboard 설정을 따른다.

## 문제 알림 받기

Dashboard를 열면 기다리는 질문을 화면 위와 Inbox에서 확인할 수 있다.
이미 기다리던 질문에는 새 알림을 보내지 않는다.
이후 도착한 질문은 알림에서 눌러 해당 설치와 질문을 연다.
같은 질문 ID를 쓰는 설치가 여럿이어도 답한 질문의 알림만 닫힌다.
계정이나 작업 공간을 바꾸면 첫 목록부터 다시 비교한다.
운영자 권한을 잃으면 이 화면에서 띄운 설치 질문 알림이 닫힌다.

- 탭을 열어 둔 동안에는 **알림 → 브라우저 알림 켜기**를 누른다.
- 탭을 닫아도 받으려면 운영자 계정의 알림에서 **이 기기에서도 받기**를 누른다.
  서버가 해당 주소에서 Web Push를 제공하고 브라우저가 지원해야 한다.
  기기 밖으로 나가는 알림에는 설치 제목과 질문 수, 열 위치를 담는다.
  질문 본문과 답안, 출제 근거는 넣지 않는다.

## 하던 화면에서 풀기

- **Dashboard** 상단 예고에서 **바로 풀기**를 누른다.
  문제 번호를 누르거나 번호에 초점을 둔 채 방향키로 문항을 옮긴다.
  ✓는 답한 문제, ↷는 건너뛴 문제다. **다음 문제**는 빈 문항으로 이동한다.
  선택형은 보기 전체를 눌러 고른다. 직접 쓰려면 **보기 대신 직접 입력**을 누른다.
  쓰기 시작하면 선택이 풀린다. 다시 보기를 고르면 쓴 답이 지워진다.
  직접 쓴 답은 채점 모델의 판정을 기다린다.
  **나중에 계속**은 창만 닫는다. 같은 탭과 로그인에서 초안을 이어 쓸 수 있다.
  **나중에**로 예고를 접으면 Inbox의 **Add-on 질문**에서 연다.
  새로고침하거나 계정이나 작업 공간을 바꾸면 제출 전 초안은 사라진다.
  제출 직후 연결이 끊기면 해당 설치와 질문의 답변 기록을 확인한다.
  질문이 열려 있고 미제출로 확인되면 초안을 유지한다.
  **다시 읽기**로 목록을 불러온 뒤 답을 확인하고 직접 제출한다.
  답한 질문이면 풀이가 열린다. 기록을 다시 보려면 **저장된 풀이 확인**을 누른다.
  이때 답을 다시 보내지 않는다. 전체 목록을 읽지 못해도 해당 설치의 기록을 확인할 수 있다.
  답이 저장됐고 워커가 교체 중이면 저장 사실을 먼저 알리고 풀이를 기다린다.
- **TUI**에서 `F7`을 누르면 가장 오래 기다린 Add-on 질문이 열린다.
  답을 쓰기 전에 `F7`을 다시 누르면 다음 질문 묶음으로 넘어간다.
  마지막 묶음에서는 처음으로 돌아간다. 쓰던 답이 있으면 묶음을 바꾸지 않는다.
  특정 설치의 질문에 답하려면 **런타임 → Add-on**에서 설치를 고른 뒤 `c`를 누른다.
  꺼 둔 설치의 미답변 질문도 그 설치에서 연다.
  수동 실행이나 지난 실행에서 다른 설치의 질문을 열지 않는다.
  글을 쓰는 중에 `Esc`를 누르면 편집을 마친다.
  선택 화면에서 `Esc`로 창을 닫으면 쓰던 답이 사라진다.
  제출하면 해당 회차의 결과가 열린다. 연결이 끊기면 그 설치와 질문의 저장 여부를 한 번 확인한다.
  확인하지 못했다면 답변 창에서 `F9`로 다시 확인한다.
  창 밖에서 `F9`를 누르면 가장 최근에 답한 퀴즈를 본다.
  `Tab`으로 복습을 연다. 보고 있던 풀이가 오답 목록에 있으면 그 카드부터 시작한다.
  같은 문제의 판정이 바뀌었거나 다시 풀었다면 지난 풀이와 구분한다.
  방향키로 문항을 고르고 `Space`로 답과 근거를 확인한다.
  답을 본 뒤 `Enter`를 누르면 기억난 카드를 이번 연습에서 뺀다.
  `→`를 누르면 그 카드를 남기고 다음 문제를 본다.
  마지막 카드까지 기억나면 `Enter`로 연습을 다시 시작한다.
  `r`로 기록을 다시 읽고 `Esc`로 돌아간다.
- **제출하고 풀이 보기**에서 내 답, 채점 기준, 해설과 인용문을 본다.
  서술형은 결과가 올 때까지 채점 대기로 표시한다.
  **전체 기록**에서 기간별 점수와 주제별로 남은 문제를 본다.
  설치의 **학습 기록과 복습**에서도 같은 기록을 연다.
- **오답 복습**에서 문제와 보기를 보고 답을 먼저 떠올린다.
  Dashboard에서는 풀이 아래 **이 문제부터 복습**을 누르면 그 문제부터 연습한다.
  **전체 기록**에서 한 주제만 고를 수도 있다. 다른 주제도 보려면 **모든 주제 복습**을 누른다.
  보기를 고르거나 내 설명을 적으면 지난 답과 나란히 볼 수 있다.
  이때 쓴 답은 카드에서 벗어나면 지워진다. 서버나 채점 모델에는 보내지 않는다.
  **답과 근거 보기**를 누른 뒤 **기억났어요**나 **한 번 더**를 고른다.
  연습에서 넘긴 카드는 그 화면에서만 빠진다.
  누적 점수와 주제별 오답 수는 그대로다.
  점수를 다시 받으려면 설치에서 **놓친 문제 다시 받기**로 새 질문을 받아 푼다.
  문제 수만 정하면 된다. 새 자료의 첫 조회 기간은 복습에 쓰지 않는다.
  열린 문제, 채점 중인 답, 무효 문항, 검토 중인 이의는 다시 내지 않는다.
  이의로 뒤집힌 정답 키도 그대로 출제하지 않는다.
  다시 낼 수 있는 문제가 없으면 `{"review":"empty"}`로 끝난다.

## 한 번의 퀴즈가 지나가는 길

1. Schedule이 정한 시각에 `compose`를 보낸다. 다음은 새 자료를 읽는 방식의 흐름이다.
2. 패키지가 host 에게 기록을 한 번에 하나씩 요청한다. 지난번에 질문까지 간 세션이 멈춘 자리부터 읽는다. 질문까지 가지 못하고 실패했거나 다음 세션으로 대체된 세션이 읽은 기록은 다시 읽는다.
3. 다 읽으면 `author` 출력을 한 번 요청한다. 읽은 기록, 지난 문제들의 풀이 기록, 문제 수, 언어를 함께 보낸다. 새 기록이 없어도 지난 문제가 있으면 요청한다. 이때 `author` 는 지난 문제를 그 출처 그대로 다시 낼 수 있다. 아직 답하지 않은 문제는 보내지 않고, 답한 뒤에야 다시 낼 수 있다.
   - 요청 하나에 다 들어가지 않으면 가장 최근에 읽은 기록만 담는다. 그래서 worker 는 읽는 동안 결과의 요약(상태, cursor, 커밋과 경로)만 메모리에 두고, 본문은 이때 보관한 페이지에서 최근 것부터 요청에 들어가는 만큼만 다시 읽는다. 퀴즈를 오래 꺼 두었다가 다시 켜도 worker 메모리는 요청 하나 크기 근처에 머문다.
4. 돌아온 문제마다 확인한다. 선택형 문제는 선택지가 둘 이상인지, 정답 선택지가 선택지 안에 있는지, `single` 이 정답을 하나만 갖는지 본다. 서술형 문제(`text`)는 선택지와 정답 key 없이, 맞는 답이 말해야 할 점(rubric)을 갖는지 본다. 어느 쪽이든 인용문이 그 기록의 보관된 바이트에 글자 그대로 있는지 본다. 통과하지 못한 문제는 이유와 함께 버린다. 하나도 통과하지 못하면 세션은 `no_question_passed` 로 끝난다.
5. 통과한 문제와 정답을 로그에 먼저 쓴다. 정답과 출처, 해설을 뺀 질문을 운영자에게 보낸다.
6. 선택지로 낸 답은 즉시 채점한다. 글로 쓴 답은 `grade`가 판정한다. 두 경우 모두 제출한 뒤에만 풀이 행을 만든다.

## 켜기

서버가 이 패키지를 싣는다. 패키지는 호스트에서 `masc-addon-worker operator-quiz` 로 돈다. 이 실행 파일은 설치할 때마다 같은 빌드에서 masc 옆에 깔린다. Docker 이미지는 없다.

### 1. 설치 선언

[`docs/examples/lane-addons/operator-quiz.toml`](../examples/lane-addons/operator-quiz.toml)을 운영자 설정의 `lane-addons/` 아래로 복사한다. 선언 맨 위의 두 줄은 그대로 둔다.

```toml
package = "operator-quiz"
operator_authority = true
```

- `package` 는 서버가 실은 패키지를 고른다. `manifest_path` 는 쓰지 않는다.
- `operator_authority = true` 가 있어야 host process 가 붙는다. 이 표시는 운영자만 적을 수 있다. Keeper 가 저장한 선언은 `host_process execution requires operator configuration` 으로 거절된다.

`[binding]` 은 이렇게 쓴다.

```toml
[binding]
language = "ko"
timezone = "Asia/Seoul"
sources = []

[[binding.records]]
source_id = "board"
kind = "board"
visibilities = ["public", "unlisted"]

[[binding.records]]
source_id = "masc-repo"
kind = "repository"
repository_id = "masc"
paths = ["changelog.d/"]
```

- `language`: 문제를 쓰는 언어다.
- `timezone`: 운영자의 IANA 시간대다. R(아래)은 이 시간대의 날짜로 "다음 날 이후"를 센다.
- `sources`: 늘 빈 배열이다. 퀴즈는 다른 설치의 출력을 읽지 않는다. 이 줄을 지우면 선언이 저장되지 않는다.
- `records`: 읽을 기록이다. 운영자가 쓴 TOML 선언만 기록 권한을 가질 수 있다.
- `visibilities` 에 적은 공개 범위의 글은 `author` 출력의 칸이 부르는 서비스로 간다. `internal` 을 넣거나 `direct` 를 적기 전에, 그 서비스가 그런 글을 받아도 되는지 확인한다.
- Board 글은 공개 범위를 따로 정하지 않으면 `internal` 이다. `public`, `unlisted` 만 적으면 그렇게 정한 글만 읽으므로, 문제 재료가 거의 없을 수 있다.
- `repository` 권한은 등록된 저장소 clone 의 기본 브랜치를 읽고, fetch 하지 않는다. 새 changelog 조각을 문제로 내려면 그 저장소의 `auto_sync` 를 켜 둔다.
- `repository` 권한의 커밋 메시지도 문제 재료가 된다. `paths`에는 `changelog.d/` 말고도 `CHANGELOG.md`, `docs/rfc/`처럼 읽힐 파일이나 폴더를 더 적을 수 있다.

필요한 출처만 더한다.

```toml
[[binding.records]]
source_id = "wiki"
kind = "wiki"

[[binding.records]]
source_id = "artifacts"
kind = "artifacts"
visibilities = ["shared"]

[[binding.records]]
source_id = "tasks"
kind = "tasks"

[[binding.records]]
source_id = "goals"
kind = "goals"

[[binding.records]]
source_id = "world_memory"
kind = "world_memory"

[[binding.records]]
source_id = "masc-prs"
kind = "github_pulls"
repository_id = "masc"
```

공개 범위는 새로 자료를 읽을 때 확인한다. 이미 읽은 자료와 인용은 설치에 남는다.
나중에 원문을 비공개로 바꿔도 설치의 기록 권한이 같으면 이전 문제는 복습과 모델 입력에 쓰일 수 있다.
이전 문제를 더 이상 모델에 보내지 않으려면 해당 기록 권한을 뺀다.
이미 모델에 전달한 자료는 회수할 수 없다.

- `artifacts`는 게시된 텍스트의 버전을 읽는다. 초안과 미디어는 제외한다.
  공유 문서는 `shared`, 비공개 문서는 `private`를 직접 적는다.
  인용에는 문서 ID와 발행 버전이 남는다.
- `tasks`와 `goals`는 현재 상태와 직전에 읽은 값을 비교한다.
  두 조회 사이에 바뀌었다가 원래대로 돌아온 상태는 알 수 없다.
  인용문은 출제 당시 값이다. 연결된 화면은 현재 상태를 보여 준다.
- `world_memory`는 World Memory가 보관하는 최근 변경에서 **현재 활성 상태인 공유 항목**을 읽는다.
  변경 당시 기록과 지금 원문이 일치해야 한다. Keeper 개인 메모와 그 출처 ID는 제외한다.
  첫 조회 기간은 해당 변경의 기록 시각으로 계산한다.
  보관 범위를 벗어난 변경, 철회된 항목과 중간 버전은 읽지 않는다.
  출제 당시 인용문과 현재 항목은 다를 수 있다. 풀이의 링크는 현재 항목을 연다.
- `wiki` 는 page 마다 지금 본문을 읽는다. 인용 pin 은 `이름@revision` 이다.
- `github_pulls` 는 기본 브랜치 커밋을 merge 한 PR 과 그 리뷰, 리뷰 댓글을 GitHub 에서 읽는다. runtime.toml `[repositories] github_token_file` 의 토큰으로 GitHub 을 읽을 수 없으면 그 읽기는 `source_unavailable` 로 기다리고, 세션도 함께 기다린다.
- 인용 pin 은 기록 종류마다 모양이 정해져 있다: 커밋은 40자(또는 64자) SHA, PR 은 `번호@merge 커밋`, 리뷰는 `번호/r리뷰id`, 리뷰 댓글은 `번호/c댓글id`. 모양이 다른 pin 은 log 에 쓰지 않는다.

### 2. 패키지 폴더 쓰기

```sh
masc carried-addon-setup --declared
```

이 명령이 `<base-path>/.masc/packages/operator-quiz-<revision>-<digest>/` 폴더를 쓴다. `--declared` 는 선언이 `package` 로 부르는 패키지와 `masc-addon-worker` 가 도는 패키지를 쓴다. operator-quiz 는 뒤쪽이라 선언이 없어도 쓴다. 릴리스 설치는 설치할 때마다 이 명령을 부른다. 폴더가 없으면 선언은 `masc carried-addon-setup writes it` 이 든 문구로 거절된다.

### 3. `author` 와 `grade` 를 맡을 모델 정하기

설치를 켜면 Dashboard의 **모델 → 내부 작업**에도 출제와 채점이 보인다.
각 작업의 모델을 직접 고르거나 기본 순서를 따르게 할 수 있다.
저장하면 `runtime.toml`에 그 작업의 표가 생긴다.

Dashboard의 **출제·채점 모델**에서 `<설치 ID>/author`는 출제에 쓴다.
`<설치 ID>/grade`는 직접 쓴 답과 이의 신청을 채점할 때 쓴다.
미설정 작업을 골라 **이 순서로 연결**을 누르면 모델 설정에 저장한다.
모델 순서가 없으면 **Models 열기**에서 먼저 만든다.

연결할 때 선택한 순서의 모델 단계와 제공자 제한을 복사한다.
출제·채점 요청에는 API 서비스의 `provider-only`와 `provider-ignore`만 따라간다.
`temperature`나 클라이언트의 `speed` 같은 옵션은 빠진다.
저장 전에 빠지는 옵션과 유지할 제공자 제한을 확인한다.
원본 순서를 나중에 고쳐도 연결한 작업의 단계는 그대로다.
저장 전에 설정이 달라지면 다시 확인한다.
이미 설정한 작업이나 꺼 둔 작업은 해당 작업 이름을 눌러 Models에서 고친다.
연결하면 대기 중인 요청부터 자료가 전송되고 비용이 발생할 수 있다.

파일에서 설정할 때는 `runtime.toml`에 설치 선언 ID로 출력마다 표를 둔다.
표의 키와 규칙은 [Lane Add-on TOML](lane-addon-toml.md)의 "패키지가 선언하는 exact output"과 같다.

```toml
[runtime.addon_exact_lanes.operator-quiz.author]
steps = [{ service = "glm-coding", model = "glm-5.3" }]
max_output_tokens = 8192

[runtime.addon_exact_lanes.operator-quiz.grade]
steps = [{ service = "glm-coding", model = "glm-5.3" }]
max_output_tokens = 2048
```

- `author` 표가 없으면 `author` 요청은 `lane_unconfigured` 로 기다린다. 다음 `compose` 가 그 세션을 대체한다.
- `grade` 표가 없으면 직접 쓴 답의 채점 요청이 같은 이유로 기다린다. 답은 그동안 `awaiting_judgment` 로 보인다. 선택지로 고른 답은 `grade` 없이 채점된다.

### 4. 시간 정하기

운영자로 로그인해 설치 화면의 **정기 출제 → 출제 예약하기**에서 예약한다. API를 사용할 때도 운영자 자격으로 아래 JSON을 `POST /api/v1/tools/masc_schedule_lane_act_create`에 보낸다.

```json
{"installation_id": "operator-quiz",
 "action": {"kind": "compose", "questions": 5, "mode": "mixed", "initial_window_hours": 24},
 "recurrence_kind": "daily", "recurrence_hour": 8, "recurrence_minute": 30,
 "recurrence_timezone": "Asia/Seoul"}
```

- `questions` 는 꼭 적는다. 패키지에는 기본 문제 수가 없다.
- 평일만 내려면 `recurrence_kind = "cron"`, `recurrence_cron = "30 8 * * 1-5"` 를 쓴다.
- `mode`를 빼면 `mixed`다. `questions`와 `initial_window_hours`에는 양의 정수를 쓴다.
- 복습 예약에는 `{"kind":"compose","questions":3,"mode":"review"}`를 쓴다.
  `initial_window_hours`를 함께 보내면 거절한다.

### 선언이 거절될 때

host 는 선언을 저장하기 전에 `[binding]` 을 아래 순서로 본다. 걸리면 저장하지 않고, 처음 걸린 문구 하나만 낸다.

| 순서 | host 가 보는 것 | 걸리는 예 | 문구 |
| --- | --- | --- | --- |
| 1 | `sources` 의 모양 | `sources = []` 를 지웠다 | `binding.sources requires an array of observation sources` |
| 2 | `records` 항목의 모양 | Board 항목에 `visibilities` 가 없다 | `binding.records: record grant fields mismatch (missing=[visibilities])` |
| 2 | | `wiki` 항목에 `paths` 가 있다 | `binding.records: record grant fields mismatch (unknown=[paths])` |
| 2 | | 두 항목의 `source_id` 가 같다 | `binding.records: records names the same source_id twice` |
| 3 | `[binding]` 이 패키지의 스키마에 맞는가 | `timezone` 이 없다 | `"value/timezone": MISSING` |
| 3 | | 패키지가 읽지 않는 키가 있다. `since` 도 그렇다 | `"value/since": unsupported field` |
| 4 | 서버가 해당 시간대를 읽을 수 있는가 | `Seoul`을 적었다 | `binding.timezone must name an IANA time zone, such as Asia/Seoul` |

3 번 문구는 거절 메시지의 `Errors` 아래에 칸마다 한 줄씩 나온다. `sources` 에 항목이 있거나 `records` 가 없거나 비어 있어도 3 번에서 걸린다.

`records` 항목은 스키마보다 먼저 2 번에서 본다(#52373). 종류에 맞는 칸이 다 있는지, 그 종류에 없는 칸이 섞이지 않았는지, `source_id` 가 겹치지 않는지, `paths` 가 저장소 안을 가리키는지다. 돌던 퀴즈의 선언 파일을 직접 고쳐 2 번에 걸리면 고친 선언은 반영되지 않는다. 거절 이유는 `configuration.issues` 에 선언 파일 경로와 함께 나온다. 돌던 worker 는 내려가지 않는다. 그 대신 파일을 고칠 때까지 운영자 호출·예약 실행·Detach 가 거절된다.

각 출처는 같은 `source_id`와 같은 권한 범위로 문제를 낸 위치(cursor)부터 읽는다.
범위를 바꾸면 새 출처의 첫 조회 기간을 쓴다.
저장한 위치가 없으면 같은 범위로 시도한 첫 조회 중 가장 이른 시각부터 읽는다.
기간이 짧아 자료가 없었다면 더 긴 기간으로 다시 요청할 수 있다.

## 설치본 갱신과 출제 복구

`0.8.0`은 서버의 내장 패키지와 워커 실행 파일을 함께 갱신한다.
기존 답안과 운영자가 만든 예약은 같은 설치 ID로 이어진다.
출제할 때 기록 권한을 남기지 않은 이전 버전의 위치는 이어 쓰지 않는다.
갱신 후 첫 출제에는 지난 회차부터 지금까지를 포함할 조회 기간을 적는다.
비우면 첫 출제를 시작한 시각부터 읽어 그 사이의 변경이 빠진다.
갱신 전에 낸 서술형 문제도 해당 권한을 알 수 없으면 답만 기록한다.
이 경우 `grants_changed`가 남으므로 가능하면 갱신 전에 답과 채점을 마친다.
기록 권한(`records`)을 가진 설치는 운영자 자격으로 출제해야 한다.
Keeper가 만든 예약은 실행할 때 `scheduler_not_allowed`로 거절된다.
시각이나 출제 방식만 수정해도 만든 사람은 바뀌지 않는다.

1. 설치의 **정기 출제**에서 **실행 계정 확인**이 보이면 **기존 예약 확인**을 누른다.
   운영자 요청으로 확인할 수 없는 예약에는 이 안내가 나온다.
   가져온 예약은 요청자와 실행 계정이 다를 수 있다.
   운영자가 만든 예약은 유지한다. 직접 수정하려면 예약 상세에서 연다.
2. Keeper가 만든 예약에 **내 권한으로 새 예약**이 보이면 누른다.
   출제 방식과 시간 규칙을 가져온다. 규칙을 읽을 수 없으면 **출제 예약하기**로 직접 정한다.
3. 시각과 문제 수를 확인한 뒤 새 ID로 등록한다. ID를 비우면 서버가 만든다.
   다음 실행을 확인하고 이전 예약을 취소한다. 복사만 해서는 이전 예약이 취소되지 않는다.

Keeper 소유 출처와 `records`를 함께 쓰는 선언은 거절된다.
갱신 전에 출처를 확인하고 Keeper 소유 출처는 별도 설치로 분리한다.

출제 때의 권한이 기록되지 않은 답안도 통계와 풀이에는 남는다.
이 문항은 모델 입력이나 재출제, 이의 제기에 쓰지 않는다.
출제 때 읽었던 자료의 권한을 빼면 해당 채점 요청을 보류한다.
`grading.delivery.state`에 `grants_changed`가 나온다.
복습 때만 추가했던 무관한 권한을 빼도 원래 자료의 채점은 이어진다.

기록 권한을 가진 설치의 출력과 보관 기록은 운영자만 읽는다.
Keeper 관리용 개인 액세스 토큰(PAT)으로는 운영자 전용 설치도 볼 수 없다.
기록 권한이 없는 운영자 전용 설치에도 이 규칙이 적용된다.
운영자만 퀴즈 질문과 풀이를 보고 답을 제출한다.
일반 Add-on 질문은 지금 설치를 볼 수 있고 질문 당시의 공개 범위에도 속하는 사람에게 보인다.
처음 물었을 때 공개 범위를 기록하지 않은 질문은 운영자만 읽는다.
같은 ID의 새 설치가 더 넓은 범위에 답을 전달할 수 없다.
Keeper가 대신 질문했다면 답을 받을 Keeper를 제출 전에 보여 준다.

갱신 전에 일반 Add-on이 낸 질문에 공개 범위가 없을 수 있다.
공유 설치나 Keeper 전용 설치가 그 질문을 같은 ID로 다시 내면 `request_id_reused`를 받는다.
이때 운영자가 옛 질문에 답해도 그 설치에는 답이 전달되지 않는다.
아직 열린 옛 질문은 패키지가 `withdraw_ask`로 철회한다.
그런 다음 패키지가 새 `request_id`로 다시 물어야 한다.
이미 답한 질문은 철회할 수 없다. 답이 필요하면 새 질문으로 받는다.

패키지는 masc 와 같이 바뀐다. 새 masc 를 깔면 설치가 `masc carried-addon-setup --declared` 를 다시 불러 새 `operator-quiz-<revision>-<digest>/` 폴더를 쓴다. 선언은 바꾸지 않는다. 설치 ID 와 패키지 ID 가 그대로라 상태 폴더도 그대로다.

`0.7.0` 은 worker 를 Python 컨테이너에서 OCaml host process 로 옮겼다. 컨테이너로 돌던 설치를 옮기는 법은 아래 「컨테이너 설치에서 넘어오기」에 있다.

`0.7.1`부터 `lane_host_requests`의 요약은 `Pending (n)`이다. `n`은 이번 응답에 담긴 요청 수다. 전체 대기 건수는 이보다 클 수 있다. 호스트는 `structuredContent.requests`를 읽고, 처리가 끝나면 다시 조회한다. `0.7.0`에서 응답 크기 한도에 맞춰 저장한 요청과 채점 기록을 그대로 읽는다.

작성이나 채점 요청의 본문이 사라졌거나 기록된 다이제스트·요청 ID·출력 종류와 맞지 않으면 해당 요청은 대기 상태로 남는다. 정상 요청은 조회하고 결과를 받을 수 있다. 읽을 수 없는 요청만 남으면 목록 조회가 오류를 반환한다. 손상된 요청에 대한 결과도 오류로 남으므로, 보관한 원본을 복구한 뒤 같은 요청의 처리를 이어갈 수 있다. 다음 읽기 위치를 확인하는 데 필요한 페이지가 없어도, 그 페이지와 무관한 채점은 처리한다.

### 출제가 막혔을 때

1. 상태 폴더의 `operator-quiz/` 를 통째로 보관한다. 상태 폴더를 찾는 법은 「백업과 상태 폴더」에 있다.
2. 이력 조회와 호스트 요청 상태를 확인한다. `history_scope` 는 author 요청과 함께 기록한 domain event에서 읽는다. 그 event가 없는 세션은 `null`(미기록)이고, 과거 요청의 전송 형식을 다시 해석해 추정하지 않는다. 질문·답변·복습 이력은 그대로다.
3. 보관된 author 요청이 현재 호스트 형식에 맞지 않아 출제가 막혔다면, 새 request id로 `compose` 를 한 번 보낸다. 기존 `writing` 세션만 `superseded` 로 남고 새 세션이 시작된다. 열린 질문과 답한 세션은 이 동작으로 지워지지 않는다. 로그나 blob을 고쳐 쓰거나 잘못된 전송 형식을 호스트에서 허용하지 않는다.
4. action의 `confirmed` 는 시작 영수증이다. 새 세션의 실제 출제 수와 Inbox의 질문, 인용 근거까지 읽은 뒤에 출제 복구로 판단한다. 일일 Schedule은 별도로 유지한다.

새 domain event가 기록된 상태 폴더에는 그 event를 읽을 수 있는 패키지를 사용한다. 이전 reader를 다시 지정하는 것은 복구 절차가 아니다.

## 컨테이너 설치에서 넘어오기

`0.6.x` 까지 퀴즈는 Docker 컨테이너로 돌았다. 상태는 설치 volume 의 `/state/operator-quiz/` 에 있었다. 이 설치는 같은 설치 ID 로 host process 로 바꿀 수 없다. 상태가 있는 설치의 실행 방식을 바꾸면 서버가 `Persistent state belongs to a different runtime; use a new installation id` 로 거절한다.

옛 선언의 `manifest_path` 가 어디를 가리키는지 먼저 본다.

- 저장소 밖에 복사한 패키지 폴더를 가리키면, 새 masc 는 그 선언을 거절한다. 새 masc 를 깔기 전에 아래 1~3 을 한다.
- 저장소 소스(`addons/operator-quiz/lane.toml`)를 가리키면, 새 소스를 받은 뒤 그 선언은 더 붙지 않는다. 같은 설치 ID 로 새 manifest 를 읽기 때문이다. 새 소스를 받기 전에 아래 1~3 을 한다.

넘기는 순서:

새 masc 를 깔기 전에, 옛 masc 에서:

1. Inbox에 열린 퀴즈 질문이 있으면 먼저 답한다. 질문은 선언 ID 마다 따로 기록된다. 옛 설치가 낸 질문의 답은 새 설치로 가지 않는다.
2. 남겨 둘 기록이 있으면 옛 설치에서 `export` action 으로 log 를 host Lane store 에 보관한다.
3. 옛 선언을 지운다. 옛 volume 은 지우지 않는다.

새 masc 를 깐 뒤에 4~7 을 한다. 옛 masc 는 `package = "operator-quiz"` 를 몰라서 4 의 선언을 거절한다.

4. 새 ID 로 선언을 쓴다. 예: `id = "operator-quiz-host"`. `package = "operator-quiz"` 와 `operator_authority = true` 를 적는다. `run_id` 와 `[binding]` 은 옛 선언 그대로 옮긴다. 수업을 따라가던 binding 이면 `since` 를 지우고 `sources = []` 로 둔다. 0.7.0 스키마는 둘 다 거절한다.
5. `masc carried-addon-setup --declared` 를 돌린다.
6. `runtime.toml` 의 표 이름을 새 ID 로 바꾼다: `[runtime.addon_exact_lanes.operator-quiz-host.author]`, `[runtime.addon_exact_lanes.operator-quiz-host.grade]`. 표가 없으면 `author` 요청이 `lane_unconfigured` 로 기다린다.
7. Schedule 의 `installation_id` 를 새 ID 로 바꾼다(`masc_schedule_lane_act_update`). 옛 ID 를 부르는 Schedule 은 설치를 찾지 못한다.

새 설치는 빈 상태에서 시작한다. 옛 volume 의 상태는 새 설치로 옮기지 않는다. 첫 세션은 그 세션이 열린 시각부터 기록을 읽는다. 옛 설치의 R, P, G 와 복습 항목은 이어지지 않는다.

되돌리기: masc 를 멈추고 새 선언을 지운 뒤 옛 선언(옛 설치 ID, 옛 이미지, 옛 패키지 폴더)을 되살린다. 그리고 넘기기 전의 masc 를 다시 깔고 띄운다. 이 판의 masc 는 옛 선언을 거절한다. 옛 이미지 `masc-lane-operator-quiz:0.2.6` 은 지우지 않고 둔다. 이 판에는 옛 worker 가 부르는 `addons/records.py` 가 없어서, 이 판에서는 그 이미지를 다시 만들 수 없다. 다시 만들어야 하면 `0.6.6` 판의 `addons/` 에서 만든다. 저장소 소스를 가리키던 선언이면 `0.6.6` 의 `addons/operator-quiz/` 를 저장소 밖에 꺼내 두고 그곳을 가리킨다. 옛 volume 은 그대로 있다. 넘긴 뒤 새 설치에 쌓인 상태는 따라가지 않는다.

## 매일 쓰기

- 시간 바꾸기: `masc_schedule_lane_act_update`. `installation_id` 와 `action` 을 다시 적는다. 운영자 자격으로 만든 예약은 같은 JSON 을 `POST /api/v1/tools/masc_schedule_lane_act_update` 로 보낸다. Keeper 가 도구로 부르면 `not_schedule_owner` 로 거절된다.
- 멈추기: Schedule 을 취소하거나 선언을 `enabled = false` 로 둔다. 선언을 끄면 worker 는 내려가고 상태 폴더는 남는다. 열린 질문은 Inbox에 그대로 있고, 다음 worker 가 답을 받는다.
- 답하지 않은 질문: 기한도 개수 제한도 없다. `compose` 마다 질문이 하나씩 늘어난다. 아직 질문을 내지 않은 세션만 다음 `compose` 가 대체한다. 답을 기다리는 문제는 다음 퀴즈가 다시 묻지 않는다. 이미 보여 준 질문을 MASC 가 나중에 거절하면(예: 새 판의 manifest 에서 `[world.asks]` 를 뺐을 때) 그 퀴즈는 실패로 끝난다. 옛 질문은 목록에 남지만 답해도 채점하지 않고, 같은 문제가 새로 나올 수 있다.
- 두 개 돌리기: 다른 선언 id 로 두 번 설치한다. 상태 폴더, lane, Schedule 이 따로 생긴다.

## 결과 읽기

Results 에 일곱 lane 이 나온다.

| lane | 한 행 | 보는 것 |
|---|---|---|
| `quiz/scorecard` | 창 하나(마지막 응답 날·최근 7일·30일·전체) | 창 안의 채점된 답 수, 맞음·틀림·건너뜀, 점수, 창 기준일, 놓친 주제 상위 |
| `quiz/review` | 아직 못 맞힌 복습 항목 하나 | 마지막으로 낸 문제와 내 답, 정답, 판정 기록, 출처 |
| `quiz/measures` | 하나 | R, P, G, 점수, 버린 문제 수, 실패한 세션 수(이유별) |
| `quiz/sessions` | `compose` 하나 | 상태, 맞음·틀림·건너뜀·채점 대기·열림 수, 실패 이유 |
| `quiz/questions` | 답한 문제 하나 | 내 답, 정답(선택형은 `choices`, 서술형은 `rubric`), 판정과 판정한 쪽(`key` 또는 `judgment`), 판정 기록, 채점 상태, 출처의 인용문과 hash |
| `quiz/topics` | 주제 하나 | 문제 수, 풀이 수, 놓친 수, 아직 못 맞힌 문제와 그 출처 |
| `quiz/items` | 복습 항목 하나 | 풀이 기록, 마지막 판정, 연속으로 맞힌 횟수 |

- 답하기 전의 문제는 `quiz/questions` 에 행이 없다. 정답이 먼저 보이는 일은 없다.
- `quiz/scorecard` 의 창은 마지막으로 답한 날(운영자 시간대)에 붙어 있다. 같은 로그에서 관측을 다시 하면 같은 행이 나온다. 답이 하나도 없으면 이 lane 들은 행을 내지 않는다.
- `quiz/review` 는 마지막 풀이가 틀림이나 건너뜀인 항목만 낸다. 서술형 답이 채점을 기다리는 동안에는 이 행에 들어가지 않는다.
- 건너뛴 문제는 놓친 문제로 센다.
- 직접 쓴 답은 답이 들어올 때 `grade` 요청을 하나 만든다. 결과가 오기 전까지 `awaiting_judgment` 이고, `grading` 에 기다리는 요청이 보인다. 출제 당시 권한이 확인된 미채점 답은 다음 `compose` 때 요청한다.
- `lane_observe`의 `quiz/questions`에서 채점 대기의 `grading.delivery`를 확인할 수 있다. 상태가 `exceeds_frame`이면 `required_bytes`는 저장된 채점 요청 하나와 가장 긴 호스트 정수 ID, 줄바꿈까지 담는 데 필요한 크기다. `max_reply_bytes`는 현재 설정값이다. `body_unavailable`이면 본문이 있는지, 로그가 가리키는 원본과 일치하는지 확인한다. 진단까지 담을 수 없으면 원래 행만 반환하므로, 진단이 없다는 사실만으로 전달 성공을 판단할 수 없다.
- `grade` 가 판정할 수 없는 결과(형식이 틀린 출력, 입력이 크다는 거절, 호출 결과를 모름 등)로 끝나면 `grading` 에 그 실패가 남는다. 패키지는 그 실패에 바로 다시 요청하지 않고, 다음 `compose` 때 한 번 다시 요청한다.
- `void` 판정은 문제나 정답이 잘못됐다는 뜻이다. 그 문제는 풀이로 세지 않는다.
- 출처의 `sha256` 은 host 가 Lane store 에 보관한 바이트의 이름이다. 글이 나중에 고쳐지거나 changelog 조각이 릴리스에서 지워져도, 인용한 바이트를 그대로 확인할 수 있다.

### R, P, G

- **R(다시 물었을 때 맞힌 비율)**: 놓친 뒤 다른 날 다시 푼 적이 있는 복습 항목 수가 d 다. 그중 처음 다시 푼 날 맞힌 항목 수가 n 이다. 같은 날 다시 맞힌 것은 세지 않는다.
- **P(참여)**: 채점된 풀이 수를 낸 문제 수로 나눈 값이다.
- **G(판정이 바뀐 비율, `changed_grades`)**: 문제가 이미 가진 판정(정답 key 로 낸 것이나 앞선 판정)을 바꾼 판정 수를, 채점된 풀이 수로 나눈 값이다. 직접 쓴 답의 첫 판정은 바꾼 것이 아니어서 세지 않는다. RFC 의 목표는 1/20 이하이고, R 의 목표와 같은 지위다.
- 모두 n/d 로만 보인다. 통과·실패를 말하는 필드는 없고, 어떤 상태도 이 숫자로 바뀌지 않는다.
- RFC 의 목표는 30일 운영 뒤 d ≥ 20, n/d ≥ 2/3 이다. 비교할 기준 없이 정한 첫 제안이고, 첫 달을 본 뒤 다시 정한다. 판단은 운영자가 한다.

## 세션이 실패하는 이유

세션은 아래 이유 중 하나로만 실패한다. 이유는 `quiz/sessions` 행의 `failure` 에 있다.

| `kind` | 뜻 |
|---|---|
| `not_allowed` | host 가 규칙으로 요청을 거절했다(권한이 없는 기록, 선언하지 않은 출력, `[world.asks]` 없음). 질문을 낸 세션도 그 질문이 거절되면 여기서 끝난다. |
| `no_material` | 모든 권한을 읽었지만 새 기록이 없었고, 다시 낼 문제도 없었다. 전에 낸 문제가 없거나, 낸 문제가 모두 답을 기다린다. 처음 읽는 출처라면 `initial_window_hours`를 늘리거나 권한 범위를 확인한다. |
| `author_invalid_output` | `author` 답이 schema 에 맞지 않았다. |
| `author_input_refused` | provider 가 입력이 크다고 거절했고, 줄일 것이 더 없었다. |
| `author_outcome_unknown` | 호출이 갔는지 알 수 없다. |
| `author_request_exceeds_frame` | 기록 하나만으로도 요청이 패키지 frame 을 넘었다. |
| `result_exceeds_frame` | `author` 답이나 질문의 답이 frame 을 넘었다. |
| `no_question_passed` | 돌아온 문제가 모두 확인을 통과하지 못했다. |

`author_outcome_unknown` 은 최종 결과다. 패키지는 같은 요청을 다시 내지 않는다. 같은 `request_id` 로 다시 시도하면 host 가 이미 가진 결과를 다시 줄 뿐이다. 다음 `compose` 가 새 세션과 새 `request_id` 로 다시 시도한다.

입력이 크다고 거절되면 패키지는 먼저 아직 못 맞힌 문제만 풀이 기록으로 보낸다(`history_scope = open_debt_only`). 그래도 크면 자료를 새것 절반으로 줄이고, 거절될 때마다 다시 반으로 줄인다. 빠진 오래된 절반은 이 세션에서 묻지 않는다. 요청이 frame 보다 클 때도 같은 방식으로 줄인다.

## 판정에 이의 제기하기

판정이 틀렸다고 보면 `dispute` action 을 보낸다. 선택지로 채점된 답도, `grade` 가 판정한 답도 낼 수 있다.

```json
{"kind": "dispute", "ask_id": "s-…-ask", "question_id": "q1", "note": "그 글은 계획도 기록한다고 적혀 있다"}
```

- 이의를 걸 수 있는 `quiz/questions` 행에는 `dispute` 칸이 있고, 그 안에 `ask_id` 와 `question_id` 가 있다. 그 질문의 `grade` 요청이 아직 결과를 기다리면 이 칸이 없다.
- 운영자가 설치의 해당 문항에서 **채점 이의 제기**를 선택한다. Keeper는 운영자 퀴즈를 조회하거나 실행할 수 없다.
- 패키지는 `Disputed` 를 남기고 `grade` 요청을 하나 낸다. 이 요청에는 메모, 지금의 판정, 패키지가 읽어 둔 출처 원문이 들어간다.
- 결과는 새 `Judged` 다. 정답 key 로 낸 판정보다 앞서고, 판정 기록에 모두 남는다. 이미 있던 판정을 바꾸면 G 에 센다.
- 같은 action 을 다시 보내도 아무것도 쓰지 않고 같은 요청을 가리킨다. 워커가 요청을 쓰기 전에 멈췄으면 그때 빠진 요청을 쓴다. 그사이 다음 퀴즈가 요청했으면, 그 채점이 끝났어도 그 요청을 가리킨다.
- 판정이 나오지 않은 이의는 다음 `compose` 가 다시 채점을 요청하고, 메모도 다시 보낸다. 한 질문에 이의가 여럿이면 마지막 메모만 보낸다. 읽어 둔 페이지가 없어졌으면 읽을 수 있는 출처 원문만 보내고, 빠진 출처는 요청의 `missing_records` 에 적는다. 새 퀴즈는 그대로 시작한다.
- 그 질문에 아직 결과를 기다리는 `grade` 요청이 있거나, 답한 질문이 아니거나, 메모가 비어 있으면 `failed_before_effect` 로 거절한다.
- 판정이 최종 실패로 끝난 질문도 `dispute` 로 바로 다시 채점을 요청할 수 있다.

## 백업과 상태 폴더

정답, 풀이 기록, 판정은 설치 상태 폴더의 `operator-quiz/log.jsonl` 에만 있다. 상태 폴더를 잃으면 함께 사라진다. host 에 남는 기록(질문, 답, 보관한 페이지, exact 결과)으로는 정답을 다시 만들 수 없다.

상태 폴더는 `owner` 파일에 설치 ID 와 `operator-quiz` 가 적힌 폴더 옆의 `state/` 다. 설치 ID 가 `operator-quiz` 이면 이렇게 찾는다.

```sh
grep -lF '["operator-quiz","operator-quiz"]' <작업 공간>/.masc/lane-addons/native-state/*/owner
```

그 안에 `operator-quiz/log.jsonl` 과, log 가 이름으로 부르는 요청 본문(`requests/`)과 읽은 페이지(`pages/`)가 있다. 선언을 지워도 host 는 이 폴더를 지우지 않는다.

`export` action 은 로그 전체를 host Lane store 에 artifact 로 보관하고 그 SHA-256 을 돌려준다. 파일은 `<작업 공간>/.masc/lane-addons/evidence/<SHA-256 앞 두 글자>/<SHA-256>.json` 이다. 서버를 다시 켜거나 설치를 지워도 이 파일은 남는다. 필요 없어지면 `lane-addons/preserved/` 아래에서 이름이 같은 기록을 지운다. 이 파일을 가리키는 다른 기록이 없으면 다음에 서버를 켤 때 파일도 지워진다. 주기적으로 받으려면 `{"installation_id": "operator-quiz", "action": {"kind": "export"}}` Schedule 을 따로 만든다. 기본으로 만들어지는 Schedule 은 없다. 내보낸 로그로 패키지를 되살리는 기능은 아직 없다.

## 지금의 한계

- 관측 출력은 쌓인 모든 행을 담는다. 문제가 아주 많이 쌓여 `max_reply_bytes` 를 넘으면 관측이 실패로 보인다.
