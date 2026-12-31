# 대시보드

[English](dashboard.md)

실행 중인 작업 공간을 다시 열 때는 `.masc/`가 들어 있는 폴더를 지정합니다.
서버가 꺼져 있다면 별도 터미널에서 먼저 `masc start --base-path /path/to/your/workspace`를 실행하세요.

```sh
masc dashboard --base-path /path/to/your/workspace
```

이 명령은 서버가 있는 컴퓨터에서 로컬 운영자로 로그인합니다. 브라우저가 열리지 않으면
2분 안에 터미널에 표시된 일회용 링크를 Chrome 또는 Firefox로 여세요.
**⌘K** 또는 **Ctrl+K**로 화면과 동작을 찾을 수 있습니다. 계정 권한에 따라 보이는 메뉴가 다릅니다.

| 하고 싶은 일 | 열 곳 |
| --- | --- |
| 누가 일하는지 확인하고 신호 따라가기 | **Lanes → 워크플로** |
| 워커를 연결하거나 스튜디오 열기 | **Lanes → [Add-on](#add-on)** |
| 일정을 정하고 제출물 검토 및 승인 요청에 답하기 | **작업 → Goal / Task / 예약 / 승인 · 질문** |
| Candle 보상 살펴보기 | **작업 → Candle** |
| 연결한 서비스의 이슈와 PR 살펴보기 | **Keepers → 커넥터 타임라인** |
| 대화를 이어 가거나 Keeper의 기억 살펴보기 | **Keepers → 대화 / 기억** |
| Keeper의 작업 상태, 파일과 받은 프롬프트 보기 | **Keepers → 작업 공간** |
| 초상화, 지시문이나 샌드박스 바꾸기 | **Keepers → 초상화 · Candle / 설정** |
| 토론, [게시한 산출물](../design/report-artifacts.md#user-flow)과 공유 자료 읽기 | **지식 → Board / Wiki / 산출물 / 공유 기억 / 스킬** |
| [공동 편집한 초안을 한글 문서로 내려받기](draft-hwpx-export.ko.md) | **지식 → 산출물 → 공동 편집 (Draft) → 내보내기 → HWPX** |
| [엑셀 첨부를 대시보드에서 고치기](excel-editing.ko.md) | 글의 `.xlsx` 첨부 → **엑셀 편집** (ONLYOFFICE Docs를 따로 켜야 함) |
| [산출물을 PDF, 한글, Word 파일로 저장하기](artifact-export.ko.md) | **지식 → 산출물 → 내보내기** |
| 사용량, 한도, 도구, 샌드박스와 로그 확인하기 | **관측 → Pulse / 사용량 · 한도 / 도구 / 인프라** |
| 다음에 답할 계정 확인하기 | **[모델](#모델) → 모델 순서 · 계정** |
| 저장소 등록하기 | **설정 → Git 저장소** |
| 개인 모델 계정과 액세스 토큰 관리하기 | **내 계정 · 구성원 → 내 계정** |
| [그림 고르기와 팔레트 공유하기](#테마와-팔레트) | 상단의 **테마** |

**Lanes → 워크플로**의 기본 화면은 목록입니다. 넓은 화면에서 **그림 선택**을 누르면
같은 활동을 그림으로 볼 수 있습니다. 창이 좁아지면 목록으로 표시하고, 다시 넓히면
저장한 그림을 보여 줍니다.

그림 옆의 **필터**에서 흐름이나 Goal을 선택해 숨기거나 선택한 항목만 보세요.
Keeper와 그룹을 고르고 작업 중인 Keeper만 남길 수도 있습니다. 흐름 카드를 열면
**이것만 보기**와 **숨기기**를 바로 쓸 수 있습니다. 브라우저는 계정과 워크스페이스별로
선택을 기억합니다. 필터는 흐름의 실행에 영향을 주지 않습니다.

Goal 필터는 통과 조건과 분기를 지나 신호를 받는 곳까지 따라갑니다. 여러 Goal이
공유하는 연결은 관련 Goal을 모두 숨길 때 사라집니다. Goal 없는 신호도 받는 연결은
남습니다. 전달 건수는 보이는 연결 기준입니다. 그림에서 배선을 편집하려면 **필터**
옆의 **×**로 초기화하세요. 필터를 켜기 직전에 저장한 변경은 그대로 되돌릴 수 있습니다.

<p align="center">
  <img src="../assets/workflows-quiet.png" width="49%" alt="여백에서 album 흐름의 수신처를 설정한 순서대로 표시합니다. moon이 첫 번째입니다.">
  <img src="../assets/workflows-lodge.png" width="49%" alt="심야극장에서는 같은 기록 중 전달을 거절한 tide가 맨 위에 보입니다.">
</p>

*같은 `album` 흐름을 두 그림으로 열었습니다. 여백은 수신처를 설정한 순서대로 보여 주고,
심야극장은 전달을 거절한 `tide`를 먼저 보여 줍니다.
[Patchbay](#patchbay)에서 흐름을 열어 경로를 확인할 수 있습니다.*

## 테마와 팔레트

상단에서 팔레트 모양의 **테마** 버튼을 누르세요. 브라우저가 선택을 기억합니다.
대시보드는 **여백**으로 두고, 실패한 턴을 살펴볼 때만 Keeper 대화에서
**대화 그림 → 심야극장**을 고를 수 있습니다. 대시보드와 같은 그림으로 돌아가려면
그 대화에서 **전체 테마**를 고르세요.

<p align="center">
  <img src="../../dashboard/src/styles/looks/quiet/panorama.svg" width="32%" alt="여백, 안개 낀 초록 산 너머로 떠오르는 해">
  <img src="../../dashboard/src/styles/looks/dusk/panorama.svg" width="32%" alt="잔광, 초승달 아래 호수에 비친 노을">
  <img src="../../dashboard/src/assets/illustrations/lodge.svg" width="32%" alt="심야극장, 붉은 막 사이로 보이는 숲속 산장">
</p>

작업 공간의 Keeper 대화에서는 그림마다 다른 기록을 책갈피로 표시합니다.
해당 기록이 있을 때만 버튼이 나타납니다. 책갈피를 눌러 이동해도 작성 중인 글은 그대로 남습니다.

- **여백**에서는 Keeper와 마지막으로 주고받은 메시지를 찾습니다.
- **잔광**에서는 응답을 기다리는 곳이나 답변이 이어지는 곳을 찾습니다.
- **심야극장**에서는 가장 최근의 오류, 재시도 또는 연결 끊김 기록을 찾습니다.

그림은 유지하고 색을 바꾸려면 **테마 → 내 팔레트 → 직접 만들기**를 여세요.
이름과 고유한 ID를 정하고 바탕 테마를 고른 뒤 배경, 패널, 본문, 강조, 버튼 색을 미리 보세요.

- **저장하고 적용**을 누르면 이 브라우저에 팔레트가 저장됩니다.
- **JSON 받기**로 지금 쓰는 테마를 바꾸지 않고 팔레트를 공유할 수 있습니다.
  받은 사람은 **내 팔레트 → 팔레트 가져오기**에서 파일을 엽니다.
- **제작 규격 받기**로 편집기에서 쓸 [파일 형식과 예제](../../dashboard/docs/themes.md#팔레트-제작-규격-v1)를 받습니다.

**플러그인을 만든다면** 공용 카드와 버튼을 쓰세요. 선택한 테마가 자동으로 적용됩니다.
사용자 정의 요소와 HTML 미리보기는 [플러그인 스타일 가이드(영문)](../../dashboard/CSS-ARCHITECTURE.md#styling-a-plug-in)를 참고하세요.

## Patchbay

케이블은 이벤트를 내보내는 단자와 신호를 받는 단자를 잇습니다. 첫 번째 케이블로
새 Task를 구현자 한 명에게 보냅니다. 구현자가 결과를 제출하면 두 번째 케이블을 따라
작성자를 제외한 리뷰어 한 명에게 넘어갑니다.

**Lanes → 워크플로 → Patchbay 실습 ↗ → 완성 예시**를 열어 보세요. 대시보드 주소 뒤에
`#/lanes?view=patchbay&practice=example`을 붙여도 됩니다. **신호 다시 보기**로
전달 과정을 따라갈 수 있습니다. 실습에서는 저장하거나 Keeper를 깨우지 않습니다.

<p align="center">
  <img src="../assets/readme/desktop-patchbay.png" width="880" alt="Patchbay 실습의 주황색 케이블 두 개가 새 Task를 구현 그룹의 한 명에게, 구현자의 제출물을 리뷰 그룹의 한 명에게 보냅니다.">
</p>

실제로 연결하려면 **Patchbay**에서 두 단자를 고르고 경로를 미리 본 뒤 저장하세요.
케이블 통과 기록을 열면 어떤 이벤트가 전달됐고 왜 보류됐는지 알 수 있습니다.

**Keeper는 언제 깨어나나요?** 케이블의 [`wake` 설정](patchbay-walkthrough.md#keeper에게-전달하는-시점)으로
이벤트가 받은함에 들어온 뒤 언제 턴을 요청할지 정합니다.
`now`는 즉시, `at_tick`은 다음 틱에 요청합니다. 틱을 끄면 두 방식 모두 즉시 요청합니다.
`carry`는 다음 턴에서 읽도록 이벤트만 남깁니다.
Add-on의 특정 출력을 Keeper 한 명의 받은함에 직접 연결하면 `steer`로 즉시 턴을 요청하고
진행 중인 턴에도 다음 MASC 도구 응답에서 우선 알릴 수 있습니다.

GitHub 저장소의 `pull_request` Webhook을 `github_v1` 수신 연결에 바로 보낼 수 있습니다.
[`deliver_when`](lane-webhooks.md#deliver-only-some-events)으로 저장소·동작·초안 여부를 거른 뒤
Patchbay에서 받을 Keeper와 깨울 시점을 정합니다.
[`turn_context`](lane-webhooks.md#choose-what-a-keeper-receives)로 필요한 본문 값만 전달하거나,
공개 GitHub.com PR의 수신 당시 커밋과 턴 시작 시 조회한 상태를 함께 보낼 수 있습니다.
[PR 검토 요청 추적 안내](keeper-review-wake.md)에서 `X-GitHub-Delivery`로
요청을 받은 턴과 GitHub에 게시된 검토를 확인하세요.

<details>
<summary>IT 템플릿에서 승인과 수정 요청이 어디로 가는지 보기</summary>

실습의 **서버 템플릿** 탭(`practice=it-studio`)을 여세요. 기본 제공 `preset-it-studio`에서는
Task를 제출하면 코드 리뷰 그룹으로 갑니다. 수정 요청은 원래 작성자에게 돌아가고,
승인된 Task는 배포 그룹에 대기 중인 Keeper가 있을 때만 그 그룹으로 갑니다.
내보냄 단자를 누르면 가능한 경로가 함께 표시됩니다.

<p align="center">
  <img src="../assets/patchbay-practice-it-studio.png" width="960" alt="IT 실습 템플릿에서 리뷰 판정에 따라 수정 요청은 작성자에게 돌아가고, 승인 건은 대기 중인 Keeper가 있는지 확인한 뒤 배포 그룹에 전달됩니다.">
</p>

</details>

<details>
<summary>Webhook, 예약, 도구 실패, 검수 연결 예시 더 보기</summary>

<p align="center">
  <img src="../assets/patchbay-flow.ko.svg" width="960" alt="Patchbay 도식. 왼쪽 이벤트 출력 단자(Webhook, 예약, 도구 실패, Task 제출)가 케이블을 통해 Keeper 받은함(now, at_tick, carry)이나 대응·리뷰 그룹 구성원에게 전달됩니다. Keeper 턴의 결과(증거를 붙여 제출한 Task, Board 새 글, 턴 완료)는 다시 이벤트 출력으로 이어질 수 있습니다.">
</p>

| 이벤트 출력 | 입력 대상 | 동작 |
| --- | --- | --- |
| [라디오 원고](../../addons/radio/README.md) 제출 | 전담 검수자 또는 교대 그룹 | 수정 의견은 작성자에게 돌려보내고, 승인된 멘트와 선곡을 함께 예약합니다. |
| 서명된 [Webhook Add-on](lane-webhooks.md) 이벤트 | Keeper 받은함 | 즉시 깨우거나 다음 턴에 읽을 맥락으로 남깁니다. |
| 구현 그룹의 Task 제출 | 리뷰 그룹 구성원 한 명(대기 중인 Keeper 우선) | 작성자를 제외하고 검토를 넘깁니다. |
| [도구 실행 실패](../examples/patches/02-tool-failure-tapout-and-carry.toml) | 대응 그룹 구성원 한 명 | 대기 중인 Keeper를 깨우고, 모두 작업 중이면 한 명의 대기열에 넣습니다. |
| `delivery = "patchbay"` 예약 실행 | 해당 예약의 담당 Keeper 받은함 | 반복 예약 신호를 케이블 경로로 시각화해 전달합니다. |
| Task 제출 또는 패널 심의 결과 | Webhook Add-on의 `send` 동작 | 운영자가 설정한 HTTPS 수신처로 결과를 전송합니다. |

여러 모델에 같은 질문을 하는 패널에서는 답변을 판정자에게 보낼 수 있습니다.
도구 이벤트 훅은 실행 결과를 알려 줍니다. 신호를 받았다고 같은 도구가 자동 실행되지는 않습니다.
[연결 예제와 지원 이벤트](patchbay-walkthrough.md) ·
[Webhook Add-on 설치](lane-webhooks.md#install-the-webhook-lane) ·
[중복 Webhook 수신 확인](lane-webhooks.md#check-a-retry)

</details>

## 모델

**계정**은 로그인 하나, API 키 하나 또는 로컬 서버 한 곳입니다. Codex 같은 서비스
하나에 여러 계정을 연결할 수 있습니다. 운영 Keeper의 **모델 순서**에는 단계마다
서비스와 모델을 하나씩 지정합니다. 계정 두 개로 같은 모델을 쓸 때도 모델은 한 번만 적습니다.

<p align="center">
  <img src="../assets/readme/desktop-models-ko.png" width="960" alt="모델 순서 · 계정 화면. Keeper 여섯 명이 쓰는 main은 Claude Code가 쉬는 동안 Codex를 부릅니다. 두 명이 쓰는 review는 GLM부터 부릅니다. Codex에는 Studio와 Second 계정이 있습니다.">
</p>

- **`dawn`은 `main` 순서를 따릅니다.** Claude Code가 표시된 시각까지 쉬고 있어
  다음 차례는 Codex입니다. **1번 계정부터**를 골랐으므로 Studio, Second 순으로 시도하고 두 계정 모두
  답할 수 없으면 GLM으로 넘어갑니다.
- **`moon`은 `review` 순서를 따릅니다.** 첫 단계가 GLM입니다.
  검색창에 `moon`을 입력해 이 Keeper가 쓰는 순서를 찾아보세요.
- **도구 실행 뒤에 모델 호출이 실패하면** 그 턴을 멈춥니다. 같은 도구를 두 번 실행할 수 있어
  다른 계정으로 그 턴을 다시 시도하지 않습니다.
  [다음 계정으로 넘어가는 조건](models.md#who-is-called-and-when-the-next-one-is)을 확인하세요.

작업 공간 관리자는 대시보드의 **모델**이나 터미널의 `Ctrl+L`에서 공유 순서를 바꿀 수 있습니다.
두 화면과 `masc setup`은 `.masc/config/runtime.toml`을 함께 씁니다. 저장한 변경은 다음 턴부터 적용됩니다.

<details>
<summary>계정 연결, 순서 편집과 실행 취소</summary>

- CLI 로그인이나 API 키, Ollama 서버, OpenAI 호환 서버를 추가할 수 있습니다.
  개인 계정은 **내 계정 · 구성원 → 내 계정 → 내 모델 계정**에서 연결합니다.
  개인 Keeper는 소유자가 그 계정에서 고른 모델을 씁니다.
- `/`로 검색하세요. 모델과 추론 강도, 컨텍스트 크기는 `sol high 200k`처럼 한 줄에 적습니다.
  한 순서에서 가장 작은 컨텍스트 창이 모든 단계에 보낼 대화의 길이를 제한합니다.
- Keeper 하나를 다른 순서로 옮기거나 전체에 같은 순서를 지정할 수 있습니다.
  모든 순서에서 모델을 교체하거나 쓰지 않는 순서를 지울 수도 있습니다.
  계정이 없거나 컨텍스트 크기를 모르거나 지원하지 않는 추론 강도를 정하면 저장 전에 알려 줍니다.
- 저장 단위로 실행을 취소하거나 다시 적용할 수 있습니다. 계정 연결 해제는 되돌릴 수 없어 먼저 확인을 받습니다.
- 자동화할 때는 [`masc models` 명령](models.md#from-the-command-line)과
  [runtime.toml 설정](../RUNTIME-TOML-REFERENCE.md)을 참고하세요.

</details>

### 첫 계정 연결하기

**모델 계정 연결**에서 제공자를 검색하세요. 제공자에 따라 브라우저로 로그인하거나
키를 붙여 넣거나 서버 주소를 입력합니다. 컴퓨터와 작업 공간에 따라 선택지가 다릅니다.
새 `main` 순서가 보이면 **Lanes → 워크플로 → Patchbay**를 열고 **+ Keeper 만들기**를 누르세요.

<p align="center">
  <img src="../assets/models-first-connection.ko.png" width="760" alt="모델 계정 연결 화면에서 구독 로그인, API 키 입력, 로컬 서버 연결 방법을 고를 수 있습니다.">
</p>

[모델 연결 방법 고르기](../INSTALL.md#choosing-a-model-connection)

## Add-on

**Lanes → Add-on**에서 패키지를 등록하고 읽을 수 있는 자료를 정합니다. 준비물은
패키지마다 다릅니다. 예를 들어 [디자인 스튜디오](design-studio.md)로
시안을 그리려면 서버에 Node.js와 Chrome 또는 Chromium이 있어야 합니다.

Keeper에게 경기 일정 카드 시안 두 개를 부탁해 보세요. 참고 화면과 시안을 나란히 놓고
경기 시각을 눌러 그 자리에 의견을 남길 수 있습니다. 시안을 고른 뒤 그 시안에서
**코드 받기**를 누르세요. 웹, React, iOS, Android, React Native, Flutter 가운데 하나를 고르면
프로젝트에 옮겨 적을 줄이 나옵니다. React 컴포넌트와 CSS, 디자인 토큰 등을 하나씩
확인하고 받을 수도 있습니다.

<p align="center">
  <img src="../assets/design-studio.png" width="960" alt="디자인 스튜디오에서 동네 리그 일정의 참고 화면과 시안을 비교합니다. 오후 2시를 선택하니 글자 크기와 색, 대비, 요소 크기와 의견을 남길 버튼이 보입니다.">
</p>

| 패키지 | 해 볼 일 |
| --- | --- |
| [운영자 퀴즈](operator-quiz.md) | 자료를 고르고 작업 공간에서 달라진 내용을 문제로 풀어 보세요. 틀린 답은 근거가 된 원문과 함께 복습합니다. |
| [뮤직 스튜디오](../../addons/music-studio/README.md) | MIDI 프로젝트를 편집하고 [악보](MUSIC-STUDIO-SCORE.md)에서 파트를 비교하거나 [GP 기보와 TAB](MUSIC-STUDIO-GP.md)을 다룹니다. |
| [라디오](../../addons/radio/README.md) | 방송국을 직접 구성하고 원고를 검수에 넘긴 뒤 승인된 코너를 편성합니다. |
| [맥 앱 쓰기](mac-apps.md) | 방금 만든 앱을 열어 끝까지 눌러 보라고 Keeper에게 부탁하세요. 앱을 뒤에 둔 채 여러 단계를 하고, 도중과 끝의 화면을 보여 줍니다. 맥에 깔면 같이 들어 있고, 설정에서 켠 Keeper만 씁니다. |

<details>
<summary>틀린 퀴즈를 출처와 함께 다시 보기</summary>

자료와 출제·채점에 쓸 모델을 정하세요. 문제를 낸 뒤에 Wiki가 바뀌어도
그때 인용한 문장과 내가 적은 답을 나란히 확인할 수 있습니다.

<p align="center">
  <img src="../assets/operator-quiz.png" width="880" alt="운영자 퀴즈의 오답 복습에서 지난 답, 채점 기준, 해설과 출제 당시 Wiki에서 가져온 근거를 읽습니다.">
</p>

</details>

직접 만들려면 [작은 워커 두 개 연결하기](lane-addon-first.md)와
[Add-on 인터페이스](lane-addon-interface.md)를 참고하세요.
