<p align="center">
  <img src="docs/assets/candle.svg" alt="" width="96" height="96">
</p>

<h1 align="center">MASC</h1>
<p align="center">
  <a href="README.md">English</a> ·
  <a href="#시작하기">설치</a> ·
  <a href="#patchbay">Patchbay</a> ·
  <a href="#대시보드">대시보드</a> ·
  <a href="docs/TUI-GUIDE.md">터미널</a> ·
  <a href="https://github.com/jeong-sik/masc/releases">릴리스</a>
</p>
<p align="center">
  <a href="https://ocaml.org/"><img src="https://img.shields.io/badge/OCaml-5.5-orange.svg" alt="OCaml 5.5"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green.svg" alt="MIT license"></a>
</p>

**자율 워크플로: 이벤트를 케이블로 Keeper에 연결하면 작업 맥락을 기억하는 AI 에이전트가 이어서 처리합니다.**
MASC(Multi-Agent Shared Context)는 내 컴퓨터에서 실행하는 공동 작업 공간입니다.
**Keeper**는 대화 기록, 지시문, 모델 순서, 샌드박스를 갖춘 상주 에이전트입니다.
**Patchbay**에서 모듈 신시사이저처럼 워크플로를 연결합니다. 이벤트는 출력 단자이고,
Keeper나 Keeper 그룹은 입력 단자입니다. 둘을 잇는 케이블이 누구를 언제 깨울지 정합니다.
Keeper가 만든 결과도 다시 출력 단자가 되므로, 다음 단계를 이어 붙이려면 케이블 하나만 더 연결하면 됩니다.

<p align="center">
  <img src="docs/assets/patchbay-flow.ko.svg" width="960" alt="Patchbay 도식. 왼쪽 이벤트 출력 단자(Webhook, 예약, 도구 실패, Task 제출)가 케이블을 통해 Keeper 받은함(now, at_tick, carry)이나 대응·리뷰 그룹 구성원에게 전달됩니다. Keeper 턴의 결과(증거를 붙여 제출한 Task, Board 새 글, 턴 완료)는 다시 이벤트 출력으로 이어질 수 있습니다.">
</p>

밤사이 빌드가 실패했다고 가정해 봅니다. 서명된 Webhook이 원인 분석 담당 Keeper를 깨우고,
그 Keeper가 수정 결과를 제출하면 작성자가 아닌 리뷰어에게 Task가 넘어갑니다.
아침에 **Lanes**에서 신호 흐름을 따라 해당 Keeper의 대화를 확인하고, **Work** 화면에서
제출한 산출물과 검증 결과를 볼 수 있습니다. 급하지 않은 알림은 바로 깨우지 않고 다음 턴에
읽도록 남길 수 있습니다.

## MASC로 하는 일

- **워크플로를 한 번만 연결합니다.** Webhook, 도구 실패, Task 제출을 특정 Keeper나
  그룹 구성원 한 명에게 연결합니다. 예약은 담당 Keeper를 깨우고, 케이블마다 전달 시점을 고릅니다.
- **맥락을 이어서 작업합니다.** 사람, Keeper, 외부 MCP 클라이언트가 같은 Task, Board 토론,
  Wiki 문서, 게시한 산출물을 공유합니다. 지난 턴에 읽은 맥락과 호출한 도구를 언제든 다시 확인할 수 있습니다.
- **모델 설정을 한곳에서 관리합니다.** Claude, GPT, GLM을 하나의 순서에 적으면 연결한 구독과 API 키가
  차례로 응답합니다. [모델](#모델) 화면에서 현재 응답 중인 모델과 휴식 중인 계정의 복귀 시각을 확인합니다.
  Patchbay에서 여러 모델에 같은 질문을 보내고 심판 모델로 판정하는 패널 심의도 구성할 수 있습니다.
- **결과를 독립적으로 검증합니다.** Keeper는 Task를 증거와 함께 제출하고, 공유 Goal은 명시한
  성공 조건 검증과 사람의 최종 확인을 거칩니다.

키보드 중심의 터미널, 케이블로 잇는 Patchbay, 결론에서 근거 기록까지 추적할 수 있는 작업
이력에 초점을 맞춘 개인 도구입니다.

> **1.0 이전 버전입니다.** 신뢰하는 로컬 작업 공간을 전제로 합니다. 이 문서는 `main`
> 기준이므로, 무인 운영 전에는 설치한 릴리스 태그 문서와 [한계](#한계)를 확인하세요.

## Patchbay

유로랙(Eurorack) 신시사이저처럼 한 모듈의 출력 단자와 다른 모듈의 입력 단자를 케이블로 잇습니다.
**Lanes → Workflows**에서 **패치베이** 화면을 열고 두 단자를 고른 뒤, 경로를 미리 보고 저장하세요.
목록 화면에서 최근 신호를 확인하고, 각 케이블의 통과 기록에서 이벤트가 전달됐는지 또는 왜
보류됐는지 확인할 수 있습니다.

<p align="center">
  <img src="docs/assets/patchbay-practice-example.png" width="800" alt="Patchbay 실습 화면의 완성 예시. 기본 이벤트의 Task 생성 출력에서 구현 그룹 구성원 한 명으로 케이블이 이어지고, 구현 그룹의 Task 제출 출력에서 리뷰 그룹 구성원 한 명으로 두 번째 케이블이 이어집니다.">
</p>

실습 화면은 아무것도 저장하지 않으며 Keeper를 깨우지 않습니다. 위 예시에서는 새 Task가
구현자 한 명에게 전달되고, 구현자가 제출하면 작성자를 제외한 리뷰어 한 명에게 넘어갑니다.
**Lanes → Workflows → 패치베이 실습 ↗**을 누르거나 대시보드 주소 뒤에
`#/lanes?view=patchbay&practice=example`을 붙여 직접 시험해 볼 수 있습니다.

| 이벤트 출력 | 입력 대상 | 동작 |
| --- | --- | --- |
| [라디오 원고](addons/radio/README.md) 제출 | 전담 검수자 또는 교대 그룹 | 수정 의견은 작성자에게 돌려보내고, 승인된 멘트와 선곡을 함께 예약합니다. |
| 서명된 [Webhook Add-on](docs/guides/lane-webhooks.md) 이벤트 | Keeper 받은함 | 즉시 깨우거나 다음 턴에 읽을 맥락으로 남깁니다. |
| 구현 그룹의 Task 제출 | 리뷰 그룹 구성원 한 명(대기 중인 Keeper 우선) | 작성자를 제외하고 검토를 넘깁니다. |
| [도구 실행 실패](docs/examples/patches/02-tool-failure-tapout-and-carry.toml) | 대응 그룹 구성원 한 명 | 대기 중인 Keeper를 깨우고, 모두 작업 중이면 한 명의 대기열에 넣습니다. |
| `delivery = "patchbay"` 예약 실행 | 해당 예약의 담당 Keeper 받은함 | 반복 예약 신호를 케이블 경로로 시각화해 전달합니다. |
| Task 제출 또는 패널 심의 결과 | Webhook Add-on의 `send` 동작 | 운영자가 설정한 HTTPS 수신처로 결과를 전송합니다. |

Keeper 입력의 전달 방식은 세 가지입니다. `now`는 즉시 턴 실행을 요청하고, `at_tick`은
다음 주기까지 기다리며, `carry`는 새 턴을 깨우지 않고 다음 턴 맥락에만 붙입니다.
도구 이벤트 훅은 실행 결과를 관찰할 뿐, 특정 도구 실행을 강제하지 않습니다.
[연결 예제와 지원 이벤트 목록](docs/guides/patchbay-walkthrough.md)을 참고하세요.

**서버 템플릿** 탭(`practice=it-studio`)에서는 기본 제공 IT 템플릿 `preset-it-studio`를
미리 볼 수 있습니다. 제출된 Task가 코드 리뷰어에게 가고, 반려되면 원 작성자에게 돌아가며,
승인된 Task는 배포 그룹에 대기 중인 Keeper가 있을 때만 배포 그룹으로 전달됩니다.

<p align="center">
  <img src="docs/assets/patchbay-practice-it-studio.png" width="800" alt="Patchbay 실습 화면의 IT 템플릿. 앱 개발 그룹이 제출한 Task가 코드 리뷰 그룹으로 가고, 판정 분기에 따라 수정 요청은 원 작성자에게 돌아가며 승인 건은 배포 그룹에 대기 중인 Keeper가 있을 때 전달됩니다.">
</p>

**같은 알림이 중복 도착하면 어떻게 되나요?** 격리된 MASC 0.83.60 작업 공간에서 같은 서명
Webhook을 **10번** 보냈을 때 이벤트 ID는 **1개**만 생성됐습니다. 재전송 9건은
`already_retained`로 응답했고, 같은 ID로 본문을 바꾸자 HTTP 409로 거절했습니다.
수신 중복 제거만 검증한 결과이며 모델 호출은 수행하지 않았습니다.
[직접 재현하기](docs/guides/lane-webhooks.md#check-a-retry)

<a id="작업-공간의-구성"></a>

## 대시보드

[설치](#시작하기) 후 작업 공간이 있는 컴퓨터에서 대시보드를 여세요. 서버가 꺼져 있으면
별도 터미널에서 `masc start --base-path /path/to/your/workspace`를 먼저 실행합니다.

```sh
masc dashboard --base-path /path/to/your/workspace
```

로컬 운영자로 로그인된 브라우저가 열립니다. 자동으로 열리지 않으면 터미널에 출력된
일회용 링크를 2분 안에 여세요.

| 하고 싶은 일 | 여는 곳 |
| --- | --- |
| 작업 현황과 Patchbay 신호 흐름 확인하기 | **Lanes → Workflows** |
| 외부 워커 연결 및 Add-on 입출력 살펴보기 | **Lanes → Add-on** |
| 승인·질문 응답, Task 관리, Goal 추적하기 | **Work → 승인 · 질문 / Task / Goal** |
| Keeper와 대화, 기억 조회, 설정 변경하기 | **Keepers → 대화 / 기억 / 설정** |
| 토론, Wiki 문서, [게시한 산출물](docs/design/report-artifacts.md#user-flow) 보기 | **Knowledge → Board / Wiki / 산출물** |
| [공동 편집한 초안을 한글 문서로 내려받기](docs/guides/draft-hwpx-export.ko.md) | **Knowledge → 산출물 → 공동 편집 (Draft) → 내보내기 → HWPX** |
| 플릿 상태, 사용량·한도, 도구, 샌드박스·로그 확인하기 | **관측 → Pulse / 사용량 · 한도 / 도구 / 인프라** |
| 모델 계정 연결 및 호출 순서 정하기 | **모델** |
| 작업 공간 기본값과 추적 저장소 관리하기 | **설정 → Git 저장소** |
| 개인 모델 연결과 액세스 토큰 관리하기 | **계정** |
| [테마 바꾸고 팔레트 공유하기](#테마와-팔레트) | 상단의 **테마** |

**⌘K** 또는 **Ctrl+K**를 눌러 원하는 화면으로 바로 이동할 수 있습니다.

### 테마와 팔레트

상단에서 팔레트 모양의 **테마** 버튼을 누르세요. 브라우저가 선택을 기억합니다.
대시보드는 **여백**으로 두고, 실패한 턴을 살펴볼 때만 Keeper 대화에서
**대화 그림 → 심야극장**을 고를 수 있습니다. 대시보드와 같은 그림으로 돌아가려면
그 대화에서 **전체 테마**를 고르세요.

<p align="center">
  <img src="dashboard/src/styles/looks/quiet/panorama.svg" width="32%" alt="여백, 안개 낀 초록 산 너머로 떠오르는 해">
  <img src="dashboard/src/styles/looks/dusk/panorama.svg" width="32%" alt="잔광, 초승달 아래 호수에 비친 노을">
  <img src="dashboard/src/assets/illustrations/lodge.svg" width="32%" alt="심야극장, 붉은 막 사이로 보이는 숲속 산장">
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
- **제작 규격 받기**로 편집기에서 쓸 [파일 형식과 예제](dashboard/docs/themes.md#팔레트-제작-규격-v1)를 받습니다.

**플러그인을 만든다면** 공용 카드와 버튼을 쓰세요. 선택한 테마가 자동으로 적용됩니다.
사용자 정의 요소와 HTML 미리보기는 [플러그인 스타일 가이드(영문)](dashboard/CSS-ARCHITECTURE.md#styling-a-plug-in)를 참고하세요.

## 모델

모델 라우팅은 세 가지 개념으로 구성됩니다.

| 개념 | 설명 |
| --- | --- |
| **계정** | 모델 호출을 처리하는 자격 증명이나 로컬 엔드포인트입니다. CLI 로그인, API 키, 로컬 모델 서버가 해당합니다. |
| **모델** | 모델 이름과 추론 강도, 컨텍스트 크기 설정입니다. |
| **순서** | Keeper가 첫 단계부터 차례로 호출할 모델 목록입니다. 새 Keeper는 기본 순서를 따릅니다. |

<p align="center">
  <img src="docs/assets/models-screen.png" width="960" alt="지어낸 작업 공간의 대시보드 모델 화면. 왼쪽에 순서 넷(main, review, quick, last-resort)이 있습니다. main에서는 claude-opus-5-5와 glm-5.4가 쉬는 중이고 돌아오는 때가 적혀 있으며, gpt-6.2-sol에 지금 부른다는 표시가 있습니다. 맨 위에는 조치할 곳이 둘이라고 적혀 있습니다. 오른쪽에는 Claude Code, Codex, GLM Coding Plan, OpenRouter, Studio box 계정이 있습니다. Codex 계정 하나는 로그인이, OpenRouter 계정은 다른 키가 필요합니다. 화면 글자는 영어입니다.">
</p>

순서에 Claude Opus, GPT, GLM을 차례로 적으면 연결된 Claude 계정을 모두 시도한 뒤 Codex로
넘어가고, Codex 계정을 모두 시도한 뒤 GLM으로 넘어갑니다. 계정이 여러 개여도 모델은 한 번만
적으면 됩니다.

- **로컬 로그인과 키를 자동 감지합니다.** `masc setup`이 이 컴퓨터의 CLI 로그인과 API 키를
  찾아 한 번에 연결하고 짧은 응답 점검을 실행합니다. **모델** 화면에서는 7개 CLI 구독(Claude
  Code, Codex, Kimi Code, Muse Code, Antigravity, Grok Build, Mistral Vibe), API 키 제공자,
  Ollama, OpenAI 호환 서버를 추가로 연결할 수 있습니다.
- **실시간 응답 상태를 보여 줍니다.** 상단 요약에 현재 응답 가능한 Keeper 수와 사람이
  조치할 곳의 개수가 표시됩니다. 대시보드에서는 그 옆의 문장을, 터미널에서는 `f`를 누르면
  고치는 자리로 갑니다. 순서마다 지금 선택되는 모델이 표시되고, 휴식 중인 계정은 한도 복귀
  시각을, 로그인·키·결제 확인이 필요한 계정은 원인을 바로 알려 줍니다.
- **여러 곳을 한 번에 바꿉니다.** 모든 Keeper의 모델을 정하거나, 모델 하나를 쓰는 곳을 모두
  바꾸거나, 아무도 쓰지 않는 순서를 모두 지울 수 있습니다. 대시보드에는 각각 버튼이 있고,
  터미널에서는 `*`, `e`, 그리고 쓰지 않는 순서 줄의 `d`입니다. 저장 한 번으로 끝나고, 한 번
  되돌리면 원래대로 돌아옵니다.
- **저장 전에 오류를 검증합니다.** 연결된 계정이 없거나 컨텍스트 크기를 알 수 없거나
  지원하지 않는 추론 강도를 지정한 단계는 저장 전에 해당 항목에 바로 표시됩니다.
- **차례로 되돌릴 수 있습니다.** 저장하면 즉시 반영됩니다. **되돌리기**로 저장을 하나씩
  거슬러 되돌리고, **다시 적용**으로 되돌린 것을 다시 적용합니다. 계정 연결 해제는 되돌릴 수
  없으므로 실행 전에 확인 안내를 보여 줍니다.
- **하나의 설정 파일을 공유합니다.** 대시보드 **모델** 화면, TUI(`Ctrl+L`), `masc setup`은
  모두 같은 `runtime.toml`을 읽고 씁니다. 자동화용 저수준 명령 `masc models`는 표준 입력과
  출력으로 JSON을 주고받습니다(`masc models check-default`는 사람이 읽을 수 있는 텍스트를
  출력합니다).

2026년 12월 28일에 서버를 띄우고 스크립트로 두 화면을 조작해 쟀습니다. 작업 공간은 지어낸 것으로
Keeper 여덟, 순서 넷, 계정 여섯이 있고, 모델 서비스 자리에는 대역을 세웠습니다.
「번」은 클릭하거나 키를 누른 수이고 「칸」은 직접 적어 넣는 값입니다. 스크롤은 세지 않았습니다.
0.88.0 열은 잰 값이 아닙니다. 누름은 그 대시보드의 코드에서 가장 짧은 길로 셌고,
68줄은 새 모델 하나 때문에 더 큰 설정 파일에서 고친 줄 수입니다.

| 할 일 | 전(0.88.0) | 대시보드 | 터미널 화면 |
| --- | --- | --- | --- |
| Claude Code 구독을 하나 더 연결하기 | 12번, 2칸 | 4번 | 3번, 1칸 |
| GLM 키를 넣고 그 모델 쓰기 | 11번, 2칸 | 4번, 1칸 | 4번, 2칸 |
| context와 effort를 정해 모델 더하기 | 11번, 2칸 | 4번, 1칸 | 3번, 1칸 |
| 모든 Keeper가 A, B, C를 차례로 부르게 하기 | 11번, 5칸 | 6번 | 5번, 3칸 |
| Keeper 하나를 다른 순서로 옮기기 | 6번 | 3번 | 4번, 1칸 |
| Keeper가 왜 이 모델로 답하는지 보기 | 9번, 2칸 | 2번 | 2번, 1칸 |
| 쉬는 계정과 돌아오는 때 보기 | 7번 | 1번 | 2번 |
| 쓰던 모델을 모든 곳에서 바꾸기 | 파일 68줄을 손으로 | 5번 | 5번, 2칸 |

두 화면 모두 모델과 effort, context를 `sol high 200k`처럼 한 줄에 적습니다.
`/`를 누르고 이름을 적으면 그 순서, 모델, 계정, 내부 작업을 바로 찾습니다.

MASC는 가격이나 벤치마크로 모델을 임의 선택하지 않고 사용자가 지정한 순서를 그대로 따릅니다.
새 작업 공간의 기본 컨텍스트 상한은 400,000토큰이며 **모델** 화면에서 바꿀 수 있습니다.

## 시작하기

### 설치

Apple Silicon Mac(macOS 26 이상)과 Linux(`x86_64`, `ARM64`)를 지원합니다.
[바이너리 릴리스](https://github.com/jeong-sik/masc/releases/latest)에는 서버, TUI,
대시보드, Add-on 실행기, 브라우저 워커가 포함됩니다. Webhook 송수신이 필요하면
[Webhook Add-on](docs/guides/lane-webhooks.md#install-the-webhook-lane)을 별도로 설치하세요.
Keeper 실행에는 모델 연결과 지원 샌드박스가 필요합니다. 자세한 요구 사항은
[플랫폼 및 사전 준비(영문)](docs/INSTALL.md#platforms-and-prerequisites)를 확인하세요.

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o ~/masc-install.sh &&
bash ~/masc-install.sh
```

설치 스크립트는 `SHA256SUMS`를 검증한 뒤 설정 마법사를 실행합니다. 설치 디렉터리(기본
`~/.local/bin`)를 `PATH`에 추가하세요. 실행 전 내용을 확인하려면 다운로드만 먼저 수행해
`~/masc-install.sh`를 읽어 본 뒤 실행합니다.

### 첫 Keeper 만나기

1. 마법사가 자동으로 열리지 않으면 `masc setup`을 실행하세요. 감지된 CLI 로그인과 API 키가
   미리 선택되어 있으며, 로컬 모델 서버는 Space로 추가 선택하고 Enter로 연결할 수 있습니다.
   연결 후 계정별 짧은 응답 점검을 실행합니다.
   로그인도 키도 아직 없으면 **Later, on the Models screen**을 고르세요. 설치를 마저 끝내고
   **모델** 화면을 엽니다.
2. 샌드박스를 선택합니다. 이미지를 준비하고 작업 공간 서버를 시작한 뒤
   [대시보드](#대시보드)를 [Patchbay](#patchbay) 화면으로 엽니다.
3. Patchbay의 빈 칸에서 **+ Keeper 만들기**를 누르세요. 이름을 `scout`으로 정하고
   **개별 지시문**에 “요청한 작업을 마치면 결과와 근거를 함께 알려 주세요.”라고 적으세요.
   이 칸을 비우면 만들 수 없습니다.
4. 앞에서 준비한 실행 환경을 고르세요. Docker라면 **샌드박스 이미지**에서 `base`를 고르세요.
   첫 대화는 **언제 일하나 → 부르면 답하기**로 시작해 보세요. **만들기**를 누르세요.
5. **Keepers**에서 `scout`에게 샌드박스 파일 목록을 보여 달라고 하세요.
   작업 아이디어를 Board에 올려 달라고 요청한 뒤 **Knowledge → Board**에서 글을 확인하세요.
   Patchbay에서 이벤트 출력을 Keeper 입력에 연결하면 이벤트가 올 때도 일을 맡길 수 있습니다.

설치가 멈추면 `masc doctor --base-path /path/to/your/workspace`로 상태를 점검하세요.
[첫 Keeper 만들기(영문)](docs/INSTALL.md#your-first-keeper-on-the-patchbay) ·
[macOS 음성 대화(영문)](docs/INSTALL.md#talking-to-a-keeper-by-voice-macos) ·
[Keeper와 설정](#keeper와-설정)

<details>
<summary>소스에서 빌드하기</summary>

### 소스에서

Git, opam, C 컴파일러, Python 3, Node.js 22.18 이상(22.x 또는 24.x), Corepack 및 네이티브
라이브러리를 먼저 설치합니다.

- Debian/Ubuntu: `pkg-config m4 libgmp-dev libssl-dev libzstd-dev
  libsqlite3-dev libpq-dev libev-dev libffi-dev zlib1g-dev libncurses-dev`.
- macOS(Homebrew): Xcode 명령줄 도구가 없다면 `xcode-select --install`을 실행한 뒤, 빌드 셸에서
  아래를 실행합니다.

  ```bash
  brew install pkg-config gmp libpq openssl@3 zstd
  libpq_prefix="$(brew --prefix libpq)"
  openssl_prefix="$(brew --prefix openssl@3)"
  export PATH="$libpq_prefix/bin:$openssl_prefix/bin:$PATH"
  export PKG_CONFIG_PATH="$openssl_prefix/lib/pkgconfig:$libpq_prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
  export CPATH="$openssl_prefix/include${CPATH:+:$CPATH}"
  export LIBRARY_PATH="$openssl_prefix/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
  export CPPFLAGS="-I$openssl_prefix/include${CPPFLAGS:+ $CPPFLAGS}"
  export LDFLAGS="-L$openssl_prefix/lib${LDFLAGS:+ $LDFLAGS}"
  ```

소스 체크아웃에서 대시보드를 열려면 아래 프런트엔드 빌드도 함께 실행해야 합니다.
코딩 에이전트는 [저장소 실행 프로토콜](docs/constitution.xml)을 따릅니다.

```bash
git clone https://github.com/jeong-sik/masc.git
cd masc
opam init --bare
opam switch create . ocaml-base-compiler.5.5.2 --no-install
eval "$(opam env)"
scripts/opam-pin-external-deps.sh
opam install ./masc.opam --deps-only --locked
opam exec -- dune build bin/main_eio.exe bin/masc_tui.exe
corepack enable
corepack prepare pnpm@12.26.0 --activate
scripts/build-dashboard-if-needed.sh --force
```

`--no-install`은 pin 스크립트가 opam-repository 밖의 의존성을 등록하기 전에 opam이 먼저
해결을 시도하지 않도록 합니다. 컴파일러 버전은 `dune-project`에, 의존성 버전은
`masc.opam.locked`에 고정되어 있습니다. 빌드 산출물은 `_build/default/bin/main_eio.exe`(서버·CLI)와
`_build/default/bin/masc_tui.exe`(TUI)입니다. `masc`는 같은 디렉터리나 `PATH`의 `masc-tui`를
찾으므로 심볼릭 링크를 만들어 둡니다.

```bash
mkdir -p ~/.local/bin
ln -sf "$PWD/_build/default/bin/main_eio.exe" ~/.local/bin/masc
ln -sf "$PWD/_build/default/bin/masc_tui.exe" ~/.local/bin/masc-tui
```

또는 `scripts/install-local-build.sh`를 실행하면 `masc`, `masc-tui`, 배포 사전점검 도구,
동일 커밋 기준 대시보드 번들(`~/.local/bin/assets/dashboard`), Add-on 바이너리를 한 번에
빌드해 설치합니다. `eval "$(opam env)"`가 적용된 셸에서 실행하세요. `masc.opam.locked`가
바뀌면 먼저 `opam install ./masc.opam --deps-only --locked`를 다시 실행합니다.

```bash
scripts/install-local-build.sh --base-path "$HOME/MASC"
"$HOME/.local/bin/masc" setup --base-path "$HOME/MASC"
```

기본 작업 폴더의 `main`에 변경이 없으면 설치를 시작할 때의 커밋을
`.worktrees/deploy`에서 빌드합니다. 그 사이에 `main`을 갱신해도 빌드에는 반영되지 않습니다.
다른 브랜치나 수정 중인 폴더에서는 그 폴더의 파일을 그대로 빌드합니다.
설치할 커밋을 직접 고를 때는 `--from`을 씁니다.

```bash
git fetch origin main && scripts/install-local-build.sh --from origin/main
```

새 소스 설치에서는 Docker를 먼저 선택하세요. Apple Container를 쓰려면
[같은 체크아웃에서 Linux ARM64 게스트 shim을 빌드해 설치](docs/MICROVM-REMOTE-RUNBOOK.md#shim-받기)해야
합니다. 일반 로컬 설치는 `runtime.toml`만 검증하며 저장 기록 전체를 검사하거나 실행 중인 서버를
재시작하지 않습니다. 저장 형식이 바뀐 빌드를 올릴 때는 먼저 후보 빌드로
[저장 상태 배포 검사](docs/guides/DURABLE-STORE-HARD-CUT.md)를 실행하세요.

브라우저 Lane Add-on(`masc-native-addon-launcher`, `masc-browser-addon-worker`,
`masc-addon-worker`)을 제외하고 설치하려면 `--no-browser-addon`을 넘기면 됩니다. 자세한 설정은
[브라우저 Add-on 안내](addons/browser/README.md)를 참고하세요.

`./quickstart.sh`는 `~/masc-quickstart`에 작업 공간을 만들고 서버를 시작한 뒤
`.masc/config/mcp-client.env`에 MCP 토큰을 기록합니다(기본값은 Keeper 없음, `--team classic`으로
기본 팀 추가 가능).

실행 중인 소스 빌드 TUI를 안전하게 다시 빌드해 재시작하려면 아래 스크립트를 사용하세요.

```bash
bash scripts/tui-graceful-restart.sh --dry-run
DUNE_ROOT="$PWD" bash scripts/tui-graceful-restart.sh --build --base-path /path/to/your/workspace
```

먼저 새 바이너리를 빌드한 뒤 기존 TUI에 `SIGTERM`을 보내고 `exit: normal` 로그를 확인해
새 TUI를 띄웁니다. 추가 TUI 옵션은 `--` 뒤에 넘깁니다(예: `-- --port 8935`). 자세한 내용은
[TUI 문제 해결](docs/TUI-GUIDE.md#troubleshooting)을 참고하세요.

</details>

## 터미널 UI

터미널에서 `masc`를 실행하세요. `1`~`6`으로 화면을 전환하고 `Enter`로 상세 보기를 엽니다.
Keeper를 선택해 `c`를 누르면 대화로 이동하며, `Ctrl+L`로 모델 설정을 열고 `?`로 현재 화면의
단축키를 확인합니다. [TUI 가이드](docs/TUI-GUIDE.md) · [승인 대기열](docs/TUI-GUIDE.md#approvals)

## MCP 클라이언트 연결

외부 에이전트를 같은 작업 공간에 연결하려면 개인 액세스 토큰(PAT)을 발급하고 클라이언트
설정을 출력하세요.

```bash
masc mcp-config --client codex           # ~/.codex/config.toml 용 블록
masc mcp-config --client claude-desktop  # claude_desktop_config.json 용 항목
masc mcp-config --client env             # 그 외 클라이언트용 셸 export
```

발급한 PAT는 `.masc/auth/local-operator.pat`(권한 `0600`)에 저장되며, 클라이언트 설정 파일은
직접 수정하지 않습니다. PAT는 90일 뒤에 만료됩니다. `--expiring`(24시간), `--expiry-hours N`,
`--no-expiry`로 기간을 바꿀 수 있습니다. 실행할 때마다 새 PAT가 나오고 이전 PAT도 계속 쓸 수
있습니다. `--replace`를 붙이면 이름이 같은 이전 PAT를 폐기합니다. `masc auth pat list`와
`masc auth pat revoke PAT_ID`, 또는 대시보드 **계정 → 액세스 토큰**에서 언제든 확인하고 폐기할
수 있습니다.

<details>
<summary>Claude Code 설정과 연결 확인</summary>

`masc mcp-config --client env`를 실행해 Claude Code를 시작하는 셸에서 `MASC_TOKEN`을
export한 뒤, `.mcp.json`에 아래 항목을 추가하세요.

```json
{
  "mcpServers": {
    "masc": {
      "type": "http",
      "url": "http://127.0.0.1:8935/mcp",
      "headers": { "Authorization": "Bearer ${MASC_TOKEN}" }
    }
  }
}
```

다른 작업 공간이나 포트를 쓰면 `--base-path`와 `--port`를 지정합니다. 토큰 없이
`http://127.0.0.1:8935/mcp`에 요청하면 `401`이 반환됩니다. Claude Desktop 브리지는
`npx mcp-remote`를 쓰므로 Node.js/npm이 필요합니다.

다른 클라이언트 예시와 연결 점검은 [MCP 템플릿](docs/MCP-TEMPLATE.md), 전체 로그인 경로는
[로그인 가이드(영문)](docs/guides/sign-in.md)를 참고하세요.

</details>

## Keeper와 설정

네이티브 OCaml 서버가 로컬에서 실행되며 설정과 작업 기록을 `<base-path>/.masc/`에 저장합니다.

각 Keeper의 지시문과 실행 설정은 `.masc/config/keepers/<name>.toml`에, 모델 계정과 순서는
`.masc/config/runtime.toml`에 저장됩니다. 첫 Keeper는 Patchbay나 명령줄에서 만듭니다.
`masc keeper-create --help`로 사용법을 볼 수 있습니다.

`masc keeper-create`는 새 Keeper를 만들고 바로 시작합니다.
같은 이름을 다시 쓰면 기존 Keeper의 실행 환경과 네트워크 설정도 바뀝니다.
새 이름일 때만 만들려면 `--create-only`를 붙이세요.
편집기를 쓰는 경우에도 `masc keeper-create --create-only --edit`로 실행할 수 있습니다.

<details>
<summary>활성화 방식, 그룹, 샌드박스 및 설정 파일</summary>

`manual`은 명시적으로 켤 때까지 멈춰 있고, `on_demand`는 메시지·멘션·이벤트·예약이 도착할 때만
깨어나며, `autonomous`는 주기적인 자율 턴도 실행합니다. `[keeper]`의 선택 키 `group`은
그룹 파일(`config/groups/<id>.toml`)의 ID를 가리키며, **Keepers**, **관측 → Pulse**,
**관측 → 사용량 · 한도**(TUI의 `1 Pulse`, `4 Keepers`, `5 Runtime`)에서 그룹 기준으로 묶는 데
쓰입니다. Board 라우팅은 별도로 `mention_targets`(직접 멘션)와 `board_interests`(비지정 글의
관련성 판단)로 설정합니다.

| `<base-path>/.masc/` 하위 경로 | 용도 |
|---|---|
| `config/runtime.toml` | 모델 계정, 순서, 내부 작업, TUI 설정 |
| `config/keepers/<name>.toml` | Keeper 지시문, 선택 `group`, 활성화, 샌드박스, 도구 설정 |
| `config/sandbox-image-builds.toml` | `masc sandbox-image`로 관리하는 호스트 샌드박스 빌드 목록 |
| `config/repositories.toml` | **설정 → Git 저장소**에 등록한 저장소 목록 |
| `skills/<name>/SKILL.md` | 이름으로 불러 쓰는 지시 스킬 |
| `wiki/` | 공유 작업 공간 Wiki 문서(`index.md`, `log.md`, 주제 문서) |

Keeper는 Docker, 지원되는 microVM 백엔드 또는 설정한 원격 SSH 환경에서 실행되며, 네트워크
정책은 `none`, `inherit`, `policy` 중 하나로 명시합니다. 새 샌드박스 작업 디렉터리는 비어 있는
상태로 시작하며, 설정에 등록한 저장소가 자동으로 마운트되지는 않습니다. 자세한 내용은
[Keeper 작업 공간(영문)](docs/KEEPER-USER-MANUAL.md#the-work-surface-playground),
[Keeper 매뉴얼(영문)](docs/KEEPER-USER-MANUAL.md),
[파일 모델(영문)](docs/KEEPER-FILE-MODEL.md)을 참고하세요.

`--base-path`는 `.masc/`가 **들어 있는 디렉터리**를 가리킵니다. 실행 중인 서버가 실제로
어떤 작업 공간을 소유하는지 확인하려면 아래 명령을 실행하세요.

```bash
curl -fsS -H "Authorization: Bearer $MASC_TOKEN" http://127.0.0.1:8935/health \
  | jq '.paths | {effective_base_path, effective_masc_root, roots_diverge}'
```

직접 작성하는 설정과 스킬 외의 `.masc/` 파일은 런타임이 관리합니다. Task, 기록, 승인 상태는
MASC 도구와 API로 변경하세요.

</details>

## 실행

| 명령 | 용도 |
|---|---|
| `masc` | 터미널에서는 TUI 실행, 비대화형 환경에서는 서버 실행 |
| `masc setup --base-path <dir>` | 작업 공간을 설정하고 서버를 띄운 뒤 Patchbay 열기 |
| `masc start --base-path <dir>` | 서버를 명시적으로 실행 |
| `masc-tui --base-path <dir>` | TUI를 명시적으로 실행 |
| `masc dashboard --base-path <dir>` | 로컬 브라우저에서 로그인된 대시보드 열기 |
| `masc doctor --base-path <dir>` | 모델을 띄우거나 파일을 바꾸지 않고 작업 공간·모델·샌드박스 상태 점검 |
| `masc browser-lane-setup` | 브라우저 Lane 설정(`addon` 또는 `ego`) |
| `masc web-search-setup --base-path <dir>` | 작업 공간 웹 검색 점검·설정(`searxng`, `zai` 등) |
| `masc --help` | 명령 목록 출력(세부 옵션은 `<command> --help`) |

작업 공간 임대(lease)와 포트 점유 동작은
[서버 기동 소유권(영문)](docs/guides/server-startup-ownership.md)을 참고하세요.

포트에 응답하는 서버가 없으면 TUI가 로컬 서버를 자동 시작합니다(`--no-auto-start`로 끌 수
있습니다). `masc start`나 `masc setup`으로 따로 띄운 서버는 `Ctrl+Q`로 TUI를 닫아도 계속
실행되며, TUI가 자동 시작한 서버는 종료 시 `SIGTERM`으로 함께 멈춥니다(`/restart`는 유지).
상주 서버에서 특정 Keeper만 멈추려면 `masc_keeper_down`을 사용하세요.

## 한계

- **대시보드는 실험 단계입니다.** 일부 기능은 [터미널 UI](docs/TUI-GUIDE.md)에서만 지원합니다.
- **신뢰하는 로컬 환경이 전제입니다.** 실행 승인과 샌드박스가 특정 동작을 제한하지만, 모든
  상황에서 무인 실행의 안전을 보장하지는 않습니다. 루프백 기본 설정은 원격 배포 정책을 대체하지 않습니다.
- **동시 편집은 충돌할 수 있습니다.** 공유 기록이 Git 쓰기를 직렬화하지 않으므로 동시 작업은
  별도 worktree로 격리하세요.
- **모델 전환과 서버 장애 복구는 별개입니다.** 하나의 작업 공간은 단일 프로세스가 담당하며
  클러스터링이나 고가용성 장애 복구는 제공하지 않습니다.
- **백엔드별 지원 범위가 다릅니다.** microVM이나 SSH를 선택하기 전에
  [설치 가이드(영문)](docs/INSTALL.md)를 확인하세요. 도구와 자격 증명은 실제 실행 환경에 준비돼 있어야 합니다.
- **연속 운영에는 검증 증거가 필요합니다.** 설치나 단발 턴 성공만으로 장시간 무인 안정성을
  보장하지 않습니다. [릴리스 증거 기준](docs/RELEASE-EVIDENCE.md)을 참고하세요.

## 문서 안내

| 하고 싶은 일 | 읽을 문서 |
|---|---|
| 설치, 업그레이드, 작업 공간 복구 | [설치 가이드(영문)](docs/INSTALL.md) · [0.90→0.91 업그레이드](docs/guides/upgrade-0.90-to-0.91.ko.md) |
| 대시보드·TUI·MCP 클라이언트 로그인 | [로그인 가이드(영문)](docs/guides/sign-in.md) |
| 대시보드와 터미널 꾸미기 | [대시보드 테마](dashboard/docs/themes.md) · [새 그림 추가(영문)](dashboard/CSS-ARCHITECTURE.md#adding-a-picture) · [터미널 테마(영문)](docs/TUI-THEMES.md) |
| 다중 계정 서버와 개인 구독 연동 | [계정 서버 설정](docs/guides/account-server-setup.md) · [초대](docs/guides/account-server-invitations.md) · [개인 MCP](docs/guides/account-server-mcp.md) |
| 터미널 인터페이스 익히기 | [TUI 가이드](docs/TUI-GUIDE.md) |
| 외부 MCP 클라이언트 연결 | [MCP 템플릿](docs/MCP-TEMPLATE.md) |
| 라디오 청취와 방송 원고 검수 | [Radio 가이드(영문)](addons/radio/README.md#listen-without-opening-a-provider-for-each-song) |
| Keeper 설정과 운영 | [Keeper 매뉴얼(영문)](docs/KEEPER-USER-MANUAL.md) · [파일 모델(영문)](docs/KEEPER-FILE-MODEL.md) |
| Patchbay 이벤트와 Webhook 연결 | [Patchbay 워크스루](docs/guides/patchbay-walkthrough.md) · [Webhook 가이드](docs/guides/lane-webhooks.md) |
| 외부 서비스 연결(OAuth / MCP) | [Keeper 외부 계정(영문)](docs/KEEPER-IDENTITY-MANUAL.md) |
| 절차와 스킬 작성 | [스킬 가이드](docs/SKILLS.md) |
| 런타임 설정과 프롬프트 이해 | [설정 명세](docs/spec/14-configuration.md) · [환경변수 계약](docs/ENV-CONTRACT.md) · [프롬프트 맵](docs/PROMPT-MAP.md) |
| 아키텍처 명세 살펴보기 | [명세 목록](docs/spec/SPEC-INDEX.md) |
| 조사·증거·보고서 저장 위치 확인 | [저장 위치 안내(영문)](docs/guides/WORKSPACE-STORAGE.md) |
| 리뷰와 CI 규칙 확인 | [소스 리뷰 및 CI](docs/CI-REVIEW-WORKFLOW.md) · [에이전트 지침](AGENTS.md) |

## 라이선스

[MIT](LICENSE). 포함된 폰트와 차용 자료에는 별도의
[서드파티 고지](THIRD-PARTY-LICENSES.md)가 적용됩니다.
