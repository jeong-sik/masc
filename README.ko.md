<p align="center">
  <img src="docs/assets/candle.svg" alt="" width="96" height="96">
</p>

<h1 align="center">MASC</h1>
<p align="center">
  <a href="README.md">English</a> ·
  <a href="#시작하기">설치</a> ·
  <a href="#대시보드">대시보드</a> ·
  <a href="#patchbay">Patchbay</a> ·
  <a href="#모델">모델</a> ·
  <a href="#add-on">Add-on</a> ·
  <a href="#터미널-ui">터미널</a> ·
  <a href="https://github.com/jeong-sik/masc/releases">릴리스</a>
</p>
<p align="center">
  <a href="https://ocaml.org/"><img src="https://img.shields.io/badge/OCaml-5.5-orange.svg" alt="OCaml 5.5"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green.svg" alt="MIT license"></a>
</p>

**내 컴퓨터에서 AI 에이전트와 일하고, 다음 날 돌아와 그 일을 이어 가세요.**

MASC(Multi-Agent Shared Context)에서는 이름과 지시문, 대화 기록, 샌드박스를 가진
에이전트를 **Keeper**라고 부릅니다. 로컬 모델이나 외부 모델 서비스를 연결한 뒤 한 Keeper에게
관측 일지를 맡기고 다른 Keeper에게 검토를 부탁해 보세요. 대시보드나 터미널, MCP 클라이언트에서
같은 Task를 열어 무엇을 고쳤고 어떤 근거를 남겼는지 확인할 수 있습니다.

<p align="center">
  <picture>
    <source media="(max-width: 500px)" srcset="docs/assets/keeper-chat-phone.ko.png">
    <img src="docs/assets/keeper-chat.ko.png" width="960" alt="Keeper 대화에서 운영자가 빠진 사진에 대해 묻습니다. dawn이 Task 이력을 확인하고 일지를 다시 제출해 검증을 기다린다고 답합니다.">
  </picture>
</p>

*예시 작업 공간에서 `dawn`은 일지 뒷장에서 사진을 찾았습니다.
수정본은 지금 [검토를 기다리고 있습니다](#masc로-하는-일).*

## 시작하기

> **1.0 출시 전입니다.** 이 문서는 `main`을 기준으로 작성했으며 화면은 예시 데이터로 촬영했습니다.
> 설치 스크립트는 [최신 릴리스](https://github.com/jeong-sik/masc/releases/latest)를 받습니다.
> 화면이 다르면 `masc --version`으로 설치 버전을 확인하세요. 자리를 비우고 실행하기 전에
> [한계](#한계)를 읽어 주세요.

### 설치

Apple Silicon Mac(macOS 26 이상)과 Linux(`x86_64`, `ARM64`)를 지원합니다.
릴리스에는 서버, 대시보드, 터미널 UI, Add-on 실행기, 브라우저 워커가 들어 있습니다.
Keeper를 실행하려면 모델 계정과 [지원하는 샌드박스](docs/INSTALL.md#platforms-and-prerequisites)가 필요합니다.

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o ~/masc-install.sh &&
bash ~/masc-install.sh
```

설치 스크립트는 받은 파일을 `SHA256SUMS`로 검증한 뒤 설정 마법사를 엽니다.
`PATH` 설정을 건너뛰었다면 설치 디렉터리(기본 `~/.local/bin`)를 `PATH`에 추가하세요.
실행 전에 스크립트를 읽거나 기존 작업 공간을 업데이트하려면 [설치 가이드](docs/INSTALL.md)를 참고하세요.

### 첫 Keeper 만나기

마법사가 열리지 않았다면 `masc setup`을 실행하세요. 새 작업 공간에서는 다음 순서로 진행합니다.

1. **작업 공간을 고릅니다.** `.masc/`를 둘 폴더를 고르세요. 빠른 설정이 보이면
   **Start quick setup**으로 제안된 폴더와 샌드박스를 한꺼번에 선택할 수 있습니다.
   각각 고르려면 **Choose each step**을 누르세요.
2. **모델을 연결합니다.** 미리 선택된 CLI 로그인과 API 키를 확인하세요. 로컬 모델은
   Space로 선택합니다. Enter를 누르면 선택한 계정을 연결합니다. 설치 버전에
   **Later, on the Models screen**이 보이면 연결을 미룰 수도 있습니다.
3. **샌드박스를 준비합니다.** 빠른 설정은 제안한 샌드박스를 준비합니다.
   선택 화면이 나오면 실행 환경을 고르고 안내에 따라 준비를 마치세요.
4. **Patchbay를 엽니다.** 설정 마법사가 작업 공간 서버를 시작하거나 이미 실행 중인 서버에
   연결합니다. 모델을 연결했다면 **Patchbay**가, 연결을 미뤘다면 **모델** 화면이 열립니다.
   연결을 미룬 경우에는 **모델**에서 첫 계정을 연결해 `main` 순서를 만든 뒤 **Lanes → 워크플로 → Patchbay**로 이동하세요.

**Keeper를 만듭니다.** 운영자 계정으로 **+ Keeper 만들기**를 누르고 이름을 `dawn`으로
정하세요. **개별 지시문**에 “관측 일지를 관리해 줘. 기록마다 출처를 남기고 빠진 정보는
표시해 줘.”라고 적으세요. 준비한 실행 환경을 고르고 Docker나 microVM이면 `base` 이미지를
선택합니다. 모델 순서는 기본값으로 두고 **언제 일하나 → 부르면 답하기**를 고른 뒤
**만들기**를 누르세요.

**결과를 확인합니다.** **Keepers → dawn → 대화**에서 “샌드박스에서 `pwd`와 `ls`를
실행하고 결과를 보여 줘.”라고 해 보세요. 이어서 Board에 *첫 관측*이라는 글을 부탁하세요.
승인이 필요한 요청은 **작업 → 승인 · 질문**에서, 올라온 글은 **지식 → Board**에서 확인합니다.

설정이 막히면 `masc doctor --base-path /path/to/your/workspace`를 실행하세요.
[첫 Keeper 만들기](docs/INSTALL.md#your-first-keeper-on-the-patchbay) ·
[macOS 음성 대화](docs/INSTALL.md#talking-to-a-keeper-by-voice-macos) ·
[Keeper와 설정](#keeper와-설정)

<details>
<summary>설정을 마치니 모델 화면이 열렸어요. 첫 계정은 어떻게 연결하나요?</summary>

**모델 계정 연결**에서 제공자를 검색하세요. 제공자에 따라 브라우저로 로그인하거나
키를 붙여 넣거나 서버 주소를 입력합니다. 컴퓨터와 작업 공간에 따라 선택지가 다릅니다.
새 `main` 순서가 보이면 **Lanes → 워크플로 → Patchbay**를 열고 **+ Keeper 만들기**를 누르세요.

<p align="center">
  <img src="docs/assets/models-first-connection.ko.png" width="760" alt="모델 계정 연결 화면에서 구독 로그인, API 키 입력, 로컬 서버 연결 방법을 고를 수 있습니다.">
</p>

[모델 연결 방법 고르기](docs/INSTALL.md#choosing-a-model-connection) · [모델 순서의 동작](#모델)

</details>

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

## MASC로 하는 일

매주 금요일에 `dawn`이 2월 관측 일지를 점검하고, 검토자가 원본 사진을 보고
기록을 확인하는 과정을 예로 들어 보겠습니다.

1. **예약을 만듭니다.** **작업 → 예약**에서 `dawn`이 일지를 확인할 시간을 매주 금요일로
   정하세요. 빠진 기록마다 Task를 하나씩 만듭니다.
2. **검토를 넘깁니다.** [Patchbay](#patchbay)에서 Task의 **작업 제출** 단자를 리뷰 그룹의
   **구성원 1명**에 연결합니다. **작성자 본인 제외**를 켜면 작성자는 리뷰 후보에서 빠집니다.
3. **기록을 확인합니다.** **작업 → Task**에서 해당 Task를 열고 제출 내용과 근거, 판정을 보세요.
   권한이 있으면 **검증기 실행 기록 조회**로 검증 과정을 볼 수 있습니다. 수정 요청을 받으면
   같은 Task에 수정본을 다시 제출할 수 있습니다.
4. **완료를 결정합니다.** “2월 일지의 모든 항목에 사진과 촬영 시각이 있다”처럼 함께 달성할
   기준은 **작업 → Goal**에 적습니다. 검증을 통과한 뒤 사람이 최종 확인합니다.

<a id="작업-공간의-구성"></a>

## 대시보드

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
| 토론, [게시한 산출물](docs/design/report-artifacts.md#user-flow)과 공유 자료 읽기 | **지식 → Board / Wiki / 산출물 / 공유 기억 / 스킬** |
| [공동 편집한 초안을 한글 문서로 내려받기](docs/guides/draft-hwpx-export.ko.md) | **지식 → 산출물 → 공동 편집 (Draft) → 내보내기 → HWPX** |
| [엑셀 첨부를 대시보드에서 고치기](docs/guides/excel-editing.ko.md) | 글의 `.xlsx` 첨부 → **엑셀 편집** (ONLYOFFICE Docs를 따로 켜야 함) |
| [산출물을 PDF, 한글, Word 파일로 저장하기](docs/guides/artifact-export.ko.md) | **지식 → 산출물 → 내보내기** |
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
  <img src="docs/assets/workflows-quiet.png" width="49%" alt="여백에서 album 흐름의 수신처를 설정한 순서대로 표시합니다. moon이 첫 번째입니다.">
  <img src="docs/assets/workflows-lodge.png" width="49%" alt="심야극장에서는 같은 기록 중 전달을 거절한 tide가 맨 위에 보입니다.">
</p>

*같은 `album` 흐름을 두 그림으로 열었습니다. 여백은 수신처를 설정한 순서대로 보여 주고,
심야극장은 전달을 거절한 `tide`를 먼저 보여 줍니다.
[Patchbay](#patchbay)에서 흐름을 열어 경로를 확인할 수 있습니다.*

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

## Patchbay

케이블은 이벤트를 내보내는 단자와 신호를 받는 단자를 잇습니다. 첫 번째 케이블로
새 Task를 구현자 한 명에게 보냅니다. 구현자가 결과를 제출하면 두 번째 케이블을 따라
작성자를 제외한 리뷰어 한 명에게 넘어갑니다.

**Lanes → 워크플로 → Patchbay 실습 ↗ → 완성 예시**를 열어 보세요. 대시보드 주소 뒤에
`#/lanes?view=patchbay&practice=example`을 붙여도 됩니다. **신호 다시 보기**로
전달 과정을 따라갈 수 있습니다. 실습에서는 저장하거나 Keeper를 깨우지 않습니다.

<p align="center">
  <img src="docs/assets/patchbay-practice-example.png" width="880" alt="Patchbay 실습의 주황색 케이블 두 개가 새 Task를 구현 그룹의 한 명에게, 구현자의 제출물을 리뷰 그룹의 한 명에게 보냅니다.">
</p>

실제로 연결하려면 **Patchbay**에서 두 단자를 고르고 경로를 미리 본 뒤 저장하세요.
케이블 통과 기록을 열면 어떤 이벤트가 전달됐고 왜 보류됐는지 알 수 있습니다.

**Keeper는 언제 깨어나나요?** 케이블의 [`wake` 설정](docs/guides/patchbay-walkthrough.md#keeper에게-전달하는-시점)으로
이벤트가 받은함에 들어온 뒤 언제 턴을 요청할지 정합니다.
`now`는 즉시, `at_tick`은 다음 틱에 요청합니다. 틱을 끄면 두 방식 모두 즉시 요청합니다.
`carry`는 다음 턴에서 읽도록 이벤트만 남깁니다.
Add-on의 특정 출력을 Keeper 한 명의 받은함에 직접 연결하면 `steer`로 즉시 턴을 요청하고
진행 중인 턴에도 다음 MASC 도구 응답에서 우선 알릴 수 있습니다.

GitHub 저장소의 `pull_request` Webhook을 `github_v1` 수신 연결에 바로 보낼 수 있습니다.
[`deliver_when`](docs/guides/lane-webhooks.md#deliver-only-some-events)으로 저장소·동작·초안 여부를 거른 뒤
Patchbay에서 받을 Keeper와 깨울 시점을 정합니다.
[`turn_context`](docs/guides/lane-webhooks.md#choose-what-a-keeper-receives)로 필요한 본문 값만 전달하거나,
공개 GitHub.com PR의 수신 당시 커밋과 턴 시작 시 조회한 상태를 함께 보낼 수 있습니다.
[PR 검토 요청 추적 안내](docs/guides/keeper-review-wake.md)에서 `X-GitHub-Delivery`로
요청을 받은 턴과 GitHub에 게시된 검토를 확인하세요.

<details>
<summary>IT 템플릿에서 승인과 수정 요청이 어디로 가는지 보기</summary>

실습의 **서버 템플릿** 탭(`practice=it-studio`)을 여세요. 기본 제공 `preset-it-studio`에서는
Task를 제출하면 코드 리뷰 그룹으로 갑니다. 수정 요청은 원래 작성자에게 돌아가고,
승인된 Task는 배포 그룹에 대기 중인 Keeper가 있을 때만 그 그룹으로 갑니다.
내보냄 단자를 누르면 가능한 경로가 함께 표시됩니다.

<p align="center">
  <img src="docs/assets/patchbay-practice-it-studio.png" width="960" alt="IT 실습 템플릿에서 리뷰 판정에 따라 수정 요청은 작성자에게 돌아가고, 승인 건은 대기 중인 Keeper가 있는지 확인한 뒤 배포 그룹에 전달됩니다.">
</p>

</details>

<details>
<summary>Webhook, 예약, 도구 실패, 검수 연결 예시 더 보기</summary>

<p align="center">
  <img src="docs/assets/patchbay-flow.ko.svg" width="960" alt="Patchbay 도식. 왼쪽 이벤트 출력 단자(Webhook, 예약, 도구 실패, Task 제출)가 케이블을 통해 Keeper 받은함(now, at_tick, carry)이나 대응·리뷰 그룹 구성원에게 전달됩니다. Keeper 턴의 결과(증거를 붙여 제출한 Task, Board 새 글, 턴 완료)는 다시 이벤트 출력으로 이어질 수 있습니다.">
</p>

| 이벤트 출력 | 입력 대상 | 동작 |
| --- | --- | --- |
| [라디오 원고](addons/radio/README.md) 제출 | 전담 검수자 또는 교대 그룹 | 수정 의견은 작성자에게 돌려보내고, 승인된 멘트와 선곡을 함께 예약합니다. |
| 서명된 [Webhook Add-on](docs/guides/lane-webhooks.md) 이벤트 | Keeper 받은함 | 즉시 깨우거나 다음 턴에 읽을 맥락으로 남깁니다. |
| 구현 그룹의 Task 제출 | 리뷰 그룹 구성원 한 명(대기 중인 Keeper 우선) | 작성자를 제외하고 검토를 넘깁니다. |
| [도구 실행 실패](docs/examples/patches/02-tool-failure-tapout-and-carry.toml) | 대응 그룹 구성원 한 명 | 대기 중인 Keeper를 깨우고, 모두 작업 중이면 한 명의 대기열에 넣습니다. |
| `delivery = "patchbay"` 예약 실행 | 해당 예약의 담당 Keeper 받은함 | 반복 예약 신호를 케이블 경로로 시각화해 전달합니다. |
| Task 제출 또는 패널 심의 결과 | Webhook Add-on의 `send` 동작 | 운영자가 설정한 HTTPS 수신처로 결과를 전송합니다. |

여러 모델에 같은 질문을 하는 패널에서는 답변을 판정자에게 보낼 수 있습니다.
도구 이벤트 훅은 실행 결과를 알려 줍니다. 신호를 받았다고 같은 도구가 자동 실행되지는 않습니다.
[연결 예제와 지원 이벤트](docs/guides/patchbay-walkthrough.md) ·
[Webhook Add-on 설치](docs/guides/lane-webhooks.md#install-the-webhook-lane) ·
[중복 Webhook 수신 확인](docs/guides/lane-webhooks.md#check-a-retry)

</details>

## 모델

**계정**은 로그인 하나, API 키 하나 또는 로컬 서버 한 곳입니다. Codex 같은 서비스
하나에 여러 계정을 연결할 수 있습니다. 운영 Keeper의 **모델 순서**에는 단계마다
서비스와 모델을 하나씩 지정합니다. 계정 두 개로 같은 모델을 쓸 때도 모델은 한 번만 적습니다.

<p align="center">
  <img src="docs/assets/models-screen.ko.png" width="960" alt="모델 순서 · 계정 화면. Keeper 여섯 명이 쓰는 main은 Claude Code가 쉬는 동안 Codex를 부릅니다. 두 명이 쓰는 review는 GLM부터 부릅니다. Codex에는 Studio와 Review 계정이 있습니다.">
</p>

- **`dawn`은 `main` 순서를 따릅니다.** Claude Code가 표시된 시각까지 쉬고 있어
  다음 차례는 Codex입니다. **1번 계정부터**를 골랐으므로 Studio, Review 순으로 시도하고 두 계정 모두
  답할 수 없으면 GLM으로 넘어갑니다.
- **`moon`은 `review` 순서를 따릅니다.** 첫 단계가 GLM입니다.
  검색창에 `moon`을 입력해 이 Keeper가 쓰는 순서를 찾아보세요.
- **도구 실행 뒤에 모델 호출이 실패하면** 그 턴을 멈춥니다. 같은 도구를 두 번 실행할 수 있어
  다른 계정으로 그 턴을 다시 시도하지 않습니다.
  [다음 계정으로 넘어가는 조건](docs/guides/models.md#who-is-called-and-when-the-next-one-is)을 확인하세요.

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
- 자동화할 때는 [`masc models` 명령](docs/guides/models.md#from-the-command-line)과
  [runtime.toml 설정](docs/RUNTIME-TOML-REFERENCE.md)을 참고하세요.

</details>

<details>
<summary>클릭과 키 입력 횟수 비교 (2026년 12월 28일, 별도 테스트 작업 공간)</summary>

Keeper 8명, 순서 4개, 계정 6개를 둔 별도 서버에서 스크립트로 두 화면을 조작했습니다.
모델 서비스에는 대역을 썼습니다. ‘번’은 클릭이나 키 입력 횟수이고 ‘칸’은 직접 입력한 값의
수입니다. 스크롤은 세지 않았습니다. 0.88.0의 횟수는 당시 코드에서 가장 짧은 경로로
추산했습니다. 68줄은 더 큰 설정 파일에 모델 하나를 추가할 때 고친 줄 수입니다.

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

</details>

## Add-on

**Lanes → Add-on**에서 패키지를 등록하고 읽을 수 있는 자료를 정합니다. 준비물은
패키지마다 다릅니다. 예를 들어 [디자인 스튜디오](docs/guides/design-studio.md)로
시안을 그리려면 서버에 Node.js와 Chrome 또는 Chromium이 있어야 합니다.

Keeper에게 경기 일정 카드 시안 두 개를 부탁해 보세요. 참고 화면과 시안을 나란히 놓고
경기 시각을 눌러 그 자리에 의견을 남길 수 있습니다. 시안을 고른 뒤 그 시안에서
**코드 받기**를 누르세요. 웹, React, iOS, Android, React Native 가운데 하나를 고르면
프로젝트에 옮겨 적을 줄이 나옵니다. React 컴포넌트와 CSS, 디자인 토큰 등을 하나씩
확인하고 받을 수도 있습니다.

<p align="center">
  <img src="docs/assets/design-studio.png" width="960" alt="디자인 스튜디오에서 동네 리그 일정의 참고 화면과 시안을 비교합니다. 오후 2시를 선택하니 글자 크기와 색, 대비, 요소 크기와 의견을 남길 버튼이 보입니다.">
</p>

| 패키지 | 해 볼 일 |
| --- | --- |
| [운영자 퀴즈](docs/guides/operator-quiz.md) | 자료를 고르고 작업 공간에서 달라진 내용을 문제로 풀어 보세요. 틀린 답은 근거가 된 원문과 함께 복습합니다. |
| [뮤직 스튜디오](addons/music-studio/README.md) | MIDI 프로젝트를 편집하고 [악보](docs/guides/MUSIC-STUDIO-SCORE.md)에서 파트를 비교하거나 [GP 기보와 TAB](docs/guides/MUSIC-STUDIO-GP.md)을 다룹니다. |
| [라디오](addons/radio/README.md) | 방송국을 직접 구성하고 원고를 검수에 넘긴 뒤 승인된 코너를 편성합니다. |
| [맥 앱 쓰기](docs/guides/mac-apps.md) | 방금 만든 앱을 열어 끝까지 눌러 보라고 Keeper에게 부탁하세요. 앱을 뒤에 둔 채 여러 단계를 하고, 도중과 끝의 화면을 보여 줍니다. 맥에 깔면 같이 들어 있고, 설정에서 켠 Keeper만 씁니다. |

<details>
<summary>틀린 퀴즈를 출처와 함께 다시 보기</summary>

자료와 출제·채점에 쓸 모델을 정하세요. 문제를 낸 뒤에 Wiki가 바뀌어도
그때 인용한 문장과 내가 적은 답을 나란히 확인할 수 있습니다.

<p align="center">
  <img src="docs/assets/operator-quiz.png" width="880" alt="운영자 퀴즈의 오답 복습에서 지난 답, 채점 기준, 해설과 출제 당시 Wiki에서 가져온 근거를 읽습니다.">
</p>

</details>

직접 만들려면 [작은 워커 두 개 연결하기](docs/guides/lane-addon-first.md)와
[Add-on 인터페이스](docs/guides/lane-addon-interface.md)를 참고하세요.

## 터미널 UI

터미널에서 `masc`를 실행하세요. `Ctrl+G`를 누르고 `dawn`을 고르면 대화를 이어갈 수 있습니다.
`Ctrl+K`로 Task, Keeper, 명령을 찾습니다. `1`~`6`은 작업 화면 전환, `Enter`는 상세 보기,
`Ctrl+L`은 모델 설정, `?`는 현재 화면의 단축키입니다.
[TUI 가이드](docs/TUI-GUIDE.md) · [승인 대기열](docs/TUI-GUIDE.md#approvals)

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
`masc auth pat revoke PAT_ID`, 또는 대시보드 **내 계정 · 구성원 → 내 계정 → 액세스 토큰**에서 언제든 확인하고 폐기할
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
| `masc setup --base-path <dir>` | 작업 공간을 설정하고 서버를 띄운 뒤 Patchbay 또는 모델 화면 열기 |
| `masc start --base-path <dir>` | 서버를 명시적으로 실행 |
| `masc-tui --base-path <dir>` | TUI를 명시적으로 실행 |
| `masc dashboard --base-path <dir>` | 로컬 브라우저에서 로그인된 대시보드 열기 |
| `masc doctor --base-path <dir>` | 모델을 띄우거나 파일을 바꾸지 않고 작업 공간·모델·샌드박스 상태 점검 |
| `masc browser-lane-setup` | 브라우저 Lane 설정(`addon`, `ego`, `masc`) |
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
| 설치, 업그레이드, 작업 공간 복구 | [설치 가이드(영문)](docs/INSTALL.md) · [버전별 업그레이드와 복구](docs/INSTALL.md#upgrade-and-recovery) |
| Keeper가 쓸 모델 정하기 | [계정과 모델 순서](docs/guides/models.md) · [런타임 설정](docs/RUNTIME-TOML-REFERENCE.md) |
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
| GitHub PR 검토 요청 연결과 추적 | [수신 조건부터 Keeper 턴과 검토 기록까지](docs/guides/keeper-review-wake.md) |

## 라이선스

[MIT](LICENSE). 포함된 폰트와 차용 자료에는 별도의
[서드파티 고지](THIRD-PARTY-LICENSES.md)가 적용됩니다.
