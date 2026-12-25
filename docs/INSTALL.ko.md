# Install, use and upgrade MASC

[English](INSTALL.md)

## 빠른 시작

최신 릴리스의 설치기를 내려받은 뒤, 다운로드가 성공했을 때만 실행합니다.

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o /tmp/masc-install.sh && bash /tmp/masc-install.sh
```

설치기는 workspace 위치를 묻습니다. 설치 후 설정 화면이 열리지 않으면 다음
명령으로 모델 연결과 sandbox를 설정하세요. 아래 경로는 기본 설치 위치입니다.
`--prefix`를 바꿨다면 그 경로의 `masc`를 실행하세요.

```bash
"$HOME/.local/bin/masc" setup
```

setup은 Claude Code와 Codex를 `PATH`와 공식 설치기가 두는 자리
(`~/.local/bin`, Codex는 `CODEX_INSTALL_DIR`)에서 찾습니다. 그래서
설치기가 바꾼 PATH를 아직 반영하지 않은 터미널에서도 찾습니다.
`masc runtime-client-path --client claude-code`가 setup과 런타임이 쓸 경로를
보여 줍니다. 로그인이 안 된 계정은 같은 화면에서 로그인할 수 있습니다. 샌드박스 준비가
필요하면 설치·시작 동작을 제안합니다. macOS에서는 Apple Container와 Docker
Desktop의 공식 설치 파일을 검증해 설치하는 동작도 제공합니다.

설치 중 셸 PATH 변경에 동의했다면 새 터미널에서 `masc`를 쓸 수 있습니다.
변경을 건너뛰었거나 비대화형으로 설치했다면 설치 경로를 PATH에 직접 추가하세요.
기본 경로는 `export PATH="$HOME/.local/bin:$PATH"`이며, `--prefix`를 바꿨다면
그 디렉터리를 사용합니다.

스크립트를 먼저 읽어보려면 이렇게 하세요.

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o /tmp/masc-install.sh &&
less /tmp/masc-install.sh && # q로 나갑니다
bash /tmp/masc-install.sh
```

먼저 다운로드하면 스크립트를 읽어볼 수 있고, 다운로드 실패 시 불완전한
설치기를 실행하지 않습니다.

나머지는 참고 자료입니다. 무엇이 설치되는지, 모델을 어떻게 고르는지, sandbox가
어떻게 다른지, 업그레이드와 삭제는 어떻게 하는지를 다룹니다. 태그와 자산 제공
여부는 [GitHub Releases](https://github.com/jeong-sik/masc/releases)에서
확인하세요. 다중 선택은 0.35.2부터 지원합니다.

## 첫 설치를 틱으로 따라가면

Apple Silicon Mac에서 릴리스를 받아 첫 Keeper 대화를 확인하는 순서입니다.

| 틱 | 일어나는 일 | 멈추는 조건 |
|---|---|---|
| N | `curl`로 설치기를 받아 Bash로 실행합니다. 터미널에서는 새 작업 공간으로 `~/MASC`를 제안합니다. 실행 파일은 기본 `~/.local/bin`, 설정과 데이터는 선택한 경로의 `.masc`에 둡니다. Rosetta 셸에서도 Apple Silicon 자산을 선택합니다. | 네트워크, 쓰기 권한, Apple Silicon 및 macOS 26 이상 조건. |
| N+1 | 릴리스 태그와 `SHA256SUMS`를 읽고 번들 런타임 압축 파일의 해시를 검증합니다. 이후 설치에는 번들 Python을 씁니다. | 체크섬 누락·불일치, 압축 해제 실패, Python 기동 실패. Homebrew, Xcode 명령줄 도구, 시스템 Python, opam, OCaml, Node.js는 필요하지 않습니다. |
| N+2 | 서버·TUI·보조 실행 파일·대시보드를 검증해 배치합니다. 작업 공간을 사전점검하고 기본 설정을 준비합니다. `masc --version`을 확인한 뒤 설치를 확정합니다. | 필수 배포 파일 누락, 기존 상태를 읽을 수 없음, 설정 쓰기 또는 실행 파일 검사 실패. |
| N+3 | `masc setup`에서 Enter를 누르면 이 컴퓨터에서 찾은 로그인과 API 키가 연결됩니다. 없으면 서비스를 골라 로그인하거나 키를 붙여 넣습니다. setup은 계정마다 짧은 질문을 한 번씩 합니다. | 답하는 계정이 하나도 없을 때: 로그인, 거절된 키, 네트워크. **Later**를 골라도 설치한 파일은 남습니다. |
| N+4 | 샌드박스 서비스를 확인하고 이미지를 준비합니다. 작업 공간 서버를 시작하거나 연결한 뒤 로컬 운영자 인증을 준비하고, 모델 설정을 적용합니다. 서버를 띄워 둔 채 대시보드를 패치베이로 엽니다. | Docker 엔진 미기동, Apple Container 준비 조건 미충족, 이미지 빌드 실패, 포트 충돌. |
| N+5 | 패치베이에서 첫 Keeper를 만듭니다. 그 Keeper 채팅에서 첫 답변과 `pwd`·`ls` 결과를 보고, 생성한 Board 글과 Task를 작업 공간 화면에서 찾아봅니다. | 도구 호출이 거부되거나 승인을 기다리면 요청이 멈출 수 있습니다. 완료 검증, 대체 모델 전환, 재시작 뒤 대화 연속성은 각각 해당 동작으로 확인합니다. |

## 플랫폼과 준비물

| OS / CPU | 릴리스 자산 suffix | 검증 환경 |
|---|---|---|
| Linux x86-64 | `linux-x64` | Ubuntu 24.04 runner + 새 Ubuntu 24.04 container |
| Linux ARM64 | `linux-arm64` | Ubuntu 24.04 ARM runner + 새 Ubuntu 24.04 container |
| macOS 26 이상, Apple Silicon | `macos-arm64` | macOS 26 ARM runner |

인텔 Mac은 지원하지 않습니다. 설치할 버전의 릴리스 후보 검증 결과와 배포 자산을 확인하세요.

macOS 15에서 쓸 수 있는 마지막 버전은
[v0.90.0](https://github.com/jeong-sik/masc/releases/tag/v0.90.0)입니다. 그 릴리스에
붙은 `install.sh`를 `--version v0.90.0`으로 실행하세요. 이후 버전의 설치기는
macOS 15에서 멈춥니다.

Linux 바이너리는 Ubuntu 22.04 컨테이너에서 빌드하므로 **glibc 2.35 이상**이
필요합니다. Ubuntu 22.04, Debian 12, RHEL 10 그리고 그 이후 배포판이 해당합니다.
더 높은 버전을 요구하는 바이너리가 나오면 릴리스가 실패하므로, 이 기준은
의도가 아니라 검사 대상입니다(`scripts/check-glibc-floor.sh`). glibc 기준과
아래 공유 라이브러리 목록은 별개이며, 라이브러리는 배포판마다 따로 갖춰야
합니다. RHEL 9는 glibc 2.34라서 이 기준에 못 미칩니다. Alpine을 비롯한 musl
배포판에는 별도 빌드가 필요합니다.
Runner 이름은 [GitHub 공식 목록](https://github.com/actions/runner-images)을 따릅니다.

설치 스크립트는 Bash, curl, tar, `sha256sum` 또는 `shasum`을 사용합니다.
macOS는 Python과 실행 라이브러리를 함께 제공하므로 Homebrew나 별도 Python 설치가
필요하지 않습니다. Linux x64와 ARM64도 검증된 Python을 함께 제공합니다.
아래 시스템 라이브러리는 여전히 필요합니다.
OCaml/opam/Dune, Node.js/pnpm은 **바이너리 설치에 필요하지 않습니다**.

Ubuntu 24.04:

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl libffi8 libgmp10 libpq5 \
  libssl3t64 libzstd1 zlib1g libncurses6 libtinfo6
```

Ubuntu 22.04와 Debian 12는 OpenSSL 패키지 이름이 `libssl3t64`가 아니라 `libssl3`입니다.

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl libffi8 libgmp10 libpq5 \
  libssl3 libzstd1 zlib1g libncurses6 libtinfo6
```

Apple Container는 Apple Silicon과 macOS 26 이상이 필요합니다. 설정 화면은
선택한 샌드박스 서비스를 확인하고 필요한 동작을 제안합니다. macOS에서는 해당
동작을 선택하면 Apple Container 또는 Docker Desktop의 공식 설치 파일을 검증해
설치할 수 있습니다. 서비스를 시작하고 준비 상태를 다시 확인한 뒤 진행하세요.

시작에 실패하면 설치기가 표시하는 실행 파일 경로와 stderr 원문을 확인하세요. `SIGABRT` 같은 종료 신호만으로 누락 라이브러리라고 단정할 수는 없습니다. `--force`는 workspace 설정을 보존하면서 릴리스 파일을 다시 설치하며, 지원하지 않는 OS를 호환되게 만들지는 않습니다.

### PDF 증거 검사

MASC 호스트에 Poppler의 `pdftotext`와 `pdftoppm`이 있으면 Task·Goal 검증에서
PDF 텍스트와 렌더링된 페이지를 읽을 수 있습니다. Poppler는 호스트 의존성이며
portable 릴리스 파일에는 포함되지 않습니다.

`masc setup`의 **3 · Prepare a sandbox** 화면에서 **PDF document inspection**을
선택하세요. 두 명령의 실행 가능 여부를 표시하고, 사용자가 선택하면 설치합니다.
macOS에서는 기존 Homebrew의
[`brew install poppler`](https://formulae.brew.sh/formula/poppler)를 사용하고,
Debian·Ubuntu에서는 `sudo apt-get`으로
[`poppler-utils`](https://packages.debian.org/stable/poppler-utils)를 설치합니다.
다른 Linux 배포판은 해당 패키지 관리자로 직접 설치하세요. 기본 MASC 설치 과정은
Homebrew나 PDF 도구를 자동으로 설치하지 않습니다.

설정 화면 없이 같은 동작을 실행할 수도 있습니다.

```bash
masc prerequisite-actions pdf-tools                        # 도구와 설치 동작 확인
masc prerequisite-actions pdf-tools --execute poppler_install
```

설치 후에는 두 명령을 `-v`로 실제 실행합니다. 결과는 현재 프로세스 환경의 가용성을
나타내며, PDF 검사나 검증 통과를 뜻하지 않습니다. MASC를 서비스로 실행한다면 PDF
검증을 요청하기 전에 서비스의 PATH에서도 두 명령을 찾을 수 있게 설정하세요.

### 브라우저 도구 (ego lite)

ego lite 레인은 ego lite 를 씁니다. ego lite 는 portable 릴리스에 들어 있지 않습니다.

```bash
masc prerequisite-actions ego-browser                       # 상태와 동작 확인
masc prerequisite-actions ego-browser --execute ego_lite_download
```

macOS에서는 이 동작이 ego lite 다운로드 페이지를 엽니다. ego lite 는 앱으로 설치되고,
첫 실행 안내를 마치면 `ego-browser` 가 `~/.local/bin` 에 연결됩니다. ego lite 에는 Linux 빌드가 없습니다.

결과는 현재 프로세스 환경에서 `ego-browser` 가 `--version`에 답하는지와 그 절대 경로를
알려 줍니다. 프로그램은 PDF 검사와 같이 일부만 남긴 환경 변수로 실행합니다.
`runtime.toml`은 고치지 않습니다. `masc browser-lane-setup --mode ego` 로
`[browser.live.ego]` 를 쓰는 일과 서버 재시작은 별도 단계입니다.

## 설치

위의 빠른 시작이 보통의 설치입니다. 묻는 과정 없이 workspace를 정하려면 이렇게
하세요.

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o /tmp/masc-install.sh &&
bash /tmp/masc-install.sh --base-path "$HOME/masc-workspace"
```

최신 릴리스가 아니라 특정 릴리스를 설치하려면 그 태그의 설치기를 받아 고정합니다.
`TAG` 에는 [GitHub Releases](https://github.com/jeong-sik/masc/releases) 에 있는 태그를 넣으세요.

```bash
TAG=vX.Y.Z
curl -fsSL "https://github.com/jeong-sik/masc/releases/download/${TAG}/install.sh" \
  -o /tmp/masc-install.sh &&
bash /tmp/masc-install.sh --version "$TAG" --base-path "$HOME/masc-workspace"
```

태그의 설치기를 내려받기만 해서는 설치 버전이 고정되지 않습니다. 위처럼
`--version "$TAG"`도 지정해야 합니다. 생략하면 설치기가 최신 릴리스를 찾습니다.
`main` 문서에는 그 릴리스에 없는 변경이 있을 수 있습니다.

셸 PATH 변경에 동의한 경우 새 터미널에서 `masc`가 잡힙니다. 그 외에는 설치
디렉터리를 PATH에 직접 추가하세요. 기본 경로라면
`export PATH="$HOME/.local/bin:$PATH"`를 실행합니다. 이 명령에는 설치 옵션을 붙이지 않습니다.

재설치할 때 `--force`나 `--wizard`는 `bash /tmp/masc-install.sh` 명령 끝에 붙입니다.

`--prefix` 기본값은 `$HOME/.local/bin`입니다. 터미널의 첫 설치에서는
`.masc`를 담을 workspace 경로를 묻습니다. 새 workspace에는 설정 화면과 같은
`$HOME/MASC`를 제안합니다. 현재 디렉터리에 기존 `.masc/config`가 있으면 그
workspace를 제안합니다. 명시한 `--base-path`는 질문 없이 사용하며, 비대화형 또는
`--no-wizard`에서는 현재 디렉터리를 유지합니다. `.masc`는 지정한 base path 아래에 생깁니다.
터미널에서 설치하면서 workspace 설정을 새로 만들 때, 그 workspace를 이후 `masc`가 찾는
기본값으로 기록합니다. 기존 설정을 유지하는 재설치는 기록된 기본값을 건드리지 않습니다. 터미널
없이 스크립트로 설치하면 기록하지 않으므로, 검증이나 CI 설치가 이 컴퓨터의 기본값을 바꾸지 않습니다. 설치 위치와
작업 데이터 위치는 독립적입니다. `--version`을 지정하면 해당 버전의 자산을 설치하며, 설치기 수정은
릴리스 노트에 소스 커밋과 함께 기록합니다. 바이너리 태그는 바꾸지 않습니다.
체크섬이 없거나 불일치하면 설치를 중단합니다.

`--no-wizard`는 모델을 건드리지 않습니다. 자동화에서는 `--provider <서비스>`가 그
컴퓨터에 있는 로그인이나 키로 모델 서비스 하나를 연결합니다. 터미널에서는 `masc setup`이
이 컴퓨터의 로그인과 API 키를 연결합니다. 환경 변수에 있는 키는 값이 아니라 변수 이름만 저장합니다.

## 첫 설치 마법사

**↑/↓로 이동하고 Space로 여러 항목을 선택한 뒤 Enter로 진행**합니다.
하나를 고르는 화면에서는 Enter로 선택합니다. 글자를 치면 목록을 거르고, Esc로 거르기를
지우고, Ctrl-C로 취소합니다. 커서 조작을 지원하지 않는 터미널은 번호를 표시하며,
`1,3`처럼 여러 번호를 입력하거나 `q`로 취소합니다.

| 실행 상황 | 동작 |
|---|---|
| 터미널에서 첫 설치 | workspace 설치 후 설정이 열리지 않으면 `masc setup` 실행. 첫 대화 전에 모델과 샌드박스를 준비 |
| 터미널 없이 설치, 로그인이나 키가 하나 | 그것을 연결하고 짧은 질문을 한 번 합니다 |
| 터미널 없이 설치, 로그인이나 키가 여러 개이고 Keeper가 그중 하나를 이미 부름 | 연결하지 않고 Keeper가 누구를 부르는지 출력한 뒤, 하나가 답할 때까지 차례로 짧은 질문을 합니다. `--wizard`를 줬는데 아무도 답하지 않으면 오류로 끝납니다. 새 작업 공간은 Claude Code와 Codex를 이미 부릅니다 |
| 터미널 없이 설치, 로그인이나 키가 없거나, 여러 개인데 Keeper가 부르는 것이 없음 | 연결하지 않고 무엇을 찾았는지 출력합니다. `--wizard`를 줬으면 오류로 끝납니다 |
| `--provider <서비스>` | 화면 없이 그 서비스를 연결합니다. Keeper가 이미 부르는 모델이 있으면 그 뒤에 부릅니다 |
| `--no-wizard` | 모델을 건드리지 않습니다. `--provider`와 함께 쓸 수 없습니다 |
| 기존 설정이 있는 일반 업그레이드 | 기존 설정을 유지합니다. 옛 모델 표는 올리기 전에 새로 적습니다(아래) |

이전 버전에서 만든 작업 공간은 `runtime.toml`에 옛 모델 표가 있을 수 있습니다. `v0.90.0`은
그런 파일을 거절하니 설치하기 전에
[0.89.0에서 0.90.0으로 올리기](guides/upgrade-0.89-to-0.90.ko.md)대로 새로 적습니다. 옛
표가 남아 있거나 `[runtime].default`가 파일에 있는 순서의 이름이 아니면 `--provider`,
`--wizard`, `masc setup`은 모델 설정을 바꾸지 않고 까닭을 알려 줍니다.

```bash
bash /tmp/masc-install.sh --version "$TAG" \
  --base-path "$HOME/masc-workspace" --wizard
```

`<서비스>`는 `masc models found`가 출력하는 이름입니다(예: `claude-code`, `deepseek`).
키를 쓰는 서비스는 그 회사 도구가 읽는 변수에서 키를 읽습니다(예: `DEEPSEEK_API_KEY`).
변수가 없으면 파일을 모두 설치한 뒤 오류로 끝납니다. 변수를 넣고
`masc setup --connect <서비스>`를 실행하면 이 단계만 다시 합니다.
공식 클라이언트가 설치돼 있지 않거나, MASC가 읽을 수 있는 로그인이 없을 때도 같습니다.
이때 다른 계정은 순서에서 빠지지 않습니다.
`--dry-run`은 무엇을 연결할지 미리 보여 주고, `MASC_INSTALL_NO_PING=1`은 모델에 닿지 못하는
곳에 설치할 때 질문을 건너뜁니다. `--sandbox`는 `--team`과 함께 사용해 새 팀의 Keeper를 설정합니다.

## 기본 설치 내용

| 위치 | 내용 / 용도 |
|---|---|
| `<prefix>/masc` | HTTP/MCP 서버, 설정·로그인·Keeper 관리 CLI. 터미널에서 실행하면 TUI 진입 |
| `<prefix>/masc-tui` | Keeper, 채팅, 작업, 보드, 승인, 로그를 보는 터미널 UI |
| `<prefix>/masc-deployment-preflight-helper` | 실행 환경 사전점검 보조 바이너리 |
| `<prefix>/masc-check-runtime-deployment-preflight` | 사전점검 실행 스크립트 |
| `<prefix>/.masc-releases/<receipt-hash>/` | 서버와 같은 커밋의 대시보드, 서버 실행 파일, 검증 receipt |
| `<base-path>/.masc/config/` | runtime 설정 및 기본 설정 seed. 운영 중 모델 카탈로그·도구·프롬프트는 내장 자산을 사용함 |
| `<base-path>/.masc/microvm/shim/` | Linux guest용 exec shim과 SHA256 sidecar. `--no-guest-shim`으로 생략 가능 |

### 모델 카탈로그

모델 카탈로그는 바이너리에 들어 있습니다. 서비스마다 모델이 한 번에 받는 글의 양, 생각하는
정도(effort), 값을 알려 줍니다. **Models** 화면에서 순서에 모델을 넣을 때 그 서비스의 모델이
나옵니다. 목록에 있다고 그 계정으로 쓸 수 있다는 뜻은 아닙니다.

카탈로그에 없는 모델은 같은 화면에서 설명하거나, `runtime.toml`의
[`[runtime.services.<서비스>.models."<모델>"]`](RUNTIME-TOML-REFERENCE.md#runtimeservicesservicemodelsmodel)에
적습니다.

**설치된 바이너리**는 내장 스킬(`browser-lanes` 포함)을 준비하고 Keeper는 만들지 않습니다.
모델과 실행 환경을 준비한 뒤 패치베이에서 첫 Keeper를 만듭니다.
설치기는 설정을 바이너리에서 가져옵니다. 모델 가중치, 모델 CLI, API 키, Docker,
Apple Container, SSH 서버, 브라우저/확장, Slack/Discord 계정, 자동 시작 서비스는
설치하지 않습니다. 사용 가능한 실행 환경 탐지는 설치나 인증을 대신하지 않습니다.

## 모델 연결 선택

`masc setup`에서 모델을 고르는 화면은 하나입니다. 이 컴퓨터에 있는 것을 보여 줍니다.

- Claude Code와 Codex 로그인, 그리고 전에 MASC에서 로그인해 둔 계정. Claude Code는
  `ANTHROPIC_API_KEY` 같은 환경 변수가 있으면 로그인보다 그것을 먼저 씁니다. 그럴 때는
  화면에 그 변수 이름이 나옵니다
- MASC가 아는 서비스의 환경 변수에 있는 API 키. 예: `OPENROUTER_API_KEY`
- Ollama처럼 이 컴퓨터에서 답하는 서버의 모델

로그인과 키는 표시된 채로 나옵니다. 로컬 모델, 꺼 둔 계정, 이미 나온 로그인이나 키를
같이 쓰는 줄은 표시되지 않습니다. Enter를 누르면 표시한
것이 연결됩니다. **Connect something else…**는 모든 서비스를 보여 줍니다. 공식
클라이언트는 없으면 설치하고 그 자리에서 로그인합니다. 키는 화면에 보이지 않게 입력하고,
직접 띄운 서버는 주소를 적은 뒤 키가 필요하면 키를 입력합니다. **Later**를 고르면 설정이
그대로 남습니다. Keeper는 그래도 시작하지만, 순서에 든 계정 가운데 답하는 것이 하나도
없으면 답하지 못합니다.

새 작업 공간의 순서에는 Claude Code와 Codex가 처음부터 들어 있습니다. 둘 가운데 이
컴퓨터에 설치하지 않았거나 로그인하지 않은 것, 표시를 지운 것은 순서에서 빠집니다. 무엇이
빠지는지는 setup이 알려 줍니다.

고른 것은 한 번에 저장됩니다. Keeper는 목록에 나온 순서대로 계정을 부르고, 답하지 않으면
다음 계정을 부릅니다. Keeper가 이미 부르는 순서가 있으면 새 계정은 그 끝에 붙습니다.
`runtime.toml`의 `[runtime].default`에 순서가 아닌 이름이 적혀 있으면 setup은 모델 설정을
바꾸지 않고, 거기에 무엇을 적을지 알려 줍니다. 순서, 모델, 생각하는 정도(effort)는 언제든
**Models** 화면에서 바꿉니다.

그다음 setup은 계정마다 무해한 도구를 하나 주고 짧은 질문을 한 번 한 뒤 결과를 보여 줍니다.
계정 하나만 답해도 다음 단계로 갑니다. 지금 사용량을 다 쓴 계정도 답한 것으로 봅니다.
답하지 않은 계정은 까닭을 알려 주고 연결된 채로 둡니다. 답한 계정이 하나도 없으면 같은
화면이 다시 나오고, 고칠 방법(로그인, 다른 키, 다시 묻기)이 맨 위에 옵니다.

MASC는 끝낸 일이 정말 끝났는지 확인하는 것 같은 일을 같은 계정으로 직접 합니다. 연결한 계정이
아무도 못 하는 일이 있으면 setup이 알려 줍니다. 예를 들어 모델 카탈로그에 없는 서버를 직접
띄워 그것만 연결하면, Keeper의 답은 하지만 이런 일은 하지 못합니다.

직접 띄운 서버의 모델이 한 번에 받는 글의 양은 그 서버에서 읽습니다. Ollama는 고른 모델을
불러온 뒤 실행 중인 컨텍스트를 읽고, 모델 구조상 최대치는 쓰지 않습니다. 단일 모델
llama.cpp는 `/props`에서 읽습니다. 서버가 알려 주지 않거나 모델이 도구를 못 쓰면, setup이
그렇게 말하고 그 모델을 순서에 넣지 않습니다.

붙여 넣은 키는 이 컴퓨터의 비공개 파일에 둡니다. 환경 변수에 있는 키는 설정에 변수 이름만
적고, 서버가 자기 환경에서 읽습니다. 모델 가중치는 내려받지 않습니다.

같은 일을 명령으로도 합니다. `masc models found`는 이 컴퓨터에 있는 것을 찾고,
`masc models connect`는 저장하고, `masc models listed`는 계정이 부를 수 있는 모델을 보여
주고, `masc models check`는 짧은 질문을 합니다. JSON을 읽고 씁니다.
`masc models check-default`는 기본 순서에 묻고 말로 답합니다.

AWS Bedrock과 GCP/Vertex 연결은 추후 릴리스 대상(TODO)이며 현재 설치·검증 범위에
포함되지 않습니다.

## setup에서 패치베이까지

`masc`를 실행하세요. 저장된 작업 공간이 없으면 제안되는 `~/MASC` 디렉터리를
Enter로 선택하거나 다른 위치를 고르세요. 디렉터리는 선택한 뒤에 만들어집니다.
명시적인 `--base-path`와 `.masc/config`가 있는 지금 폴더는 저장된 기본값보다
우선합니다.

이어지는 setup 여정에서 [모델을 연결](#모델-연결-선택)하고 샌드박스를 준비합니다.
Apple Container를 쓸 수 있거나 Docker가 실행 중이면 **Quick setup**부터 나옵니다. 작업
공간과 샌드박스를 한 번에 정하고 모델로 넘어갑니다. **Choose each step**을 고르면
하나씩 따로 묻습니다.

샌드박스 화면은 서비스 상태, 누락된 준비물, 고급 선택지를 보여줍니다. 준비되지
않은 서비스를 고르면 이 컴퓨터에서 쓸 수 있는 설치·시작 동작을 띄웁니다. 같은
목록은 `masc prerequisite-actions <서비스>`로도 볼 수 있습니다. 서비스가
실행 중이어도 이미지는 따로 준비해야 합니다. setup은 네트워크 정책을 고르지
않습니다. 정책은 각 Keeper 파일에 있고, 적지 않으면 그 실행 환경의 기본값을
씁니다. 게스트 네트워킹을 끄면 샌드박스 명령에 영향이 있습니다. MASC 모델 연결과 WebFetch는
서버 쪽의 별도 네트워크 제어를 사용합니다.

Apple Container는 이미지를 따로 띄운 VM 안에서 빌드합니다. 이 VM은 설정에
`[build] rosetta = false`가 없으면 Rosetta를 씁니다. Rosetta가 없는 맥에서는
서비스가 응답해도 이미지 빌드가 매번 실패합니다. setup은 이 상태를 먼저 확인하고
두 가지 중 하나를 고르게 합니다.

- **Build images without Rosetta**: `~/.config/container/config.toml`(또는
  `$XDG_CONFIG_HOME/container/config.toml`)의 `[build]`에 `rosetta = false`를 쓰고
  Apple Container 서비스를 다시 시작합니다. 다시 시작하는 동안 Apple Container에서
  돌던 컨테이너는 멈춥니다. 이후 빌드는 arm64 이미지만 만들고, MASC 샌드박스
  이미지는 arm64입니다.
- **Install Rosetta**: `softwareupdate --install-rosetta`를 실행합니다. Apple
  라이선스가 나오고 비밀번호를 물을 수 있습니다.

```bash
masc setup                     # 모델을 더 연결하거나 다른 샌드박스 준비
masc doctor                    # 읽기 전용 준비 상태 보고
masc sandbox-catalog           # 호스트 샌드박스 선택지를 JSON으로 확인
masc sandbox-catalog --backend apple_container  # Apple Container만 확인
masc runtime-client-path --client claude-code   # 공식 클라이언트를 어디서 실행할지 JSON으로 확인
```

준비 단계는 작업 공간의 기본 모델을 확인하고, 고른 샌드박스를 이 컴퓨터에서 쓸 수
있는지 본 뒤 `base` 이미지를 만듭니다. 그다음 이 작업 공간의 서버를 시작하거나
연결합니다. 로컬 운영자 자격증명을 만들고, 서버를 띄워 둔 채 대시보드를 패치베이로
엽니다. 첫 Keeper는 패치베이에서 만듭니다. 이후 `masc`만 실행하면(Keeper에 저장된
대화 기록이 있을 때) 모델 선택을 반복하지 않고 바로 저장된 대화를 엽니다. UI는 현재 서버·실행 상태를
별도로 관찰합니다. 기록이 남아 있다고 해서 현재 계정이나 샌드박스를 쓸 수 있다는 뜻은 아닙니다.

자동화에서는 작업 공간과 선택을 명시적으로 지정합니다. 예를 들어:

```bash
masc setup --base-path "$HOME/masc-workspace" --no-browser \
  --sandbox-profile docker
```

`--no-browser`를 주면 패치베이를 열지 않고 여는 명령을 출력합니다.
모델 확인이 실패하면 3으로, 그 밖의 실패는 1로 끝납니다.

setup 여정을 나가도 준비된 서버는 계속 실행됩니다. 다른 작업 공간이 포트를 쓰고
있으면 `--port 8936`처럼 빈 포트를 지정하세요. **Later**나 **Finish later**를 골라도
이미 저장한 설정은 남습니다.

## 패치베이에서 첫 Keeper 만들기

새 작업 공간에는 Keeper가 없어서, 패치베이의 **그룹 · Keeper** 선반에 빈 칸이 보입니다.
빈 칸은 작업 공간을 관리할 수 있는 운영자에게만 보입니다.
빈 칸의 **+ Keeper 만들기**를 누르고 창을 채우세요.

- 이름
- **실행 환경**: 명령이 도는 곳입니다. Docker면 `docker`입니다.
  Apple Container, nerdctl/Kata, microsandbox면 `microvm`을 고르고 **microVM 런타임**에서 그 백엔드를 고릅니다.
  `remote_ssh`면 **원격 SSH 연결**에 연결할 곳을 적습니다.
- **샌드박스 이미지**: `docker`와 `microvm`일 때 묻습니다. setup이 고른 백엔드에 만든 이미지는 `base`입니다.
- **모델 순서**: 답할 모델입니다. 그대로 두면 기본 순서를 따릅니다. setup이 연결한 모델이 거기에 들어 있습니다.

나머지는 만든 뒤 그 Keeper의 **설정**에서 바꿉니다.

새 Keeper의 대화는 대시보드의 **Keepers**에서 엽니다.
TUI(`masc-tui --base-path "$HOME/masc-workspace"`)에서는 `4`로 **키퍼(Keepers)**를 열고 `↑`/`↓`(`j`/`k`)로 Keeper를 선택한 뒤
`c`를 눌러 바로 대화 입력으로 들어가세요(또는 `Enter`로 상세에 들어간 뒤 `i`로 입력창에
포커스합니다. `Esc`는 종료하지 않고 포커스를 해제하며 `Ctrl+Q`로 종료합니다).
다음 요청을 하나씩 보내 보세요.

- “안녕. 대화가 연결됐는지 확인할 수 있게 답해줘.”
- “Board에 첫 대화라는 글을 작성하고 글 id를 알려줘.”
- “내 샌드박스 살펴보기라는 Task를 설명과 함께 만들고 id를 알려줘.”
- “네 샌드박스 안에서 `pwd`와 `ls`를 실행하고 디렉터리 목록을 보여줘.”
- “WebFetch로 지금 https://example.com 을 가져와서 HTTP 상태와 페이지 제목을 알려줘.”

답변, 저장된 Board 글(**3 지식 → 보드**)과 Task(**2 작업 → 작업·일정**),
샌드박스·웹 도구의 성공 결과를 확인하세요. 여기서는 대화와 기본 기능을 확인하며
Task 완료는 별도 절차입니다. Web fetch는 검색 API 키가 필요 없고 web search는 별도
검색 프로바이더 설정이 필요합니다. 어느 프로바이더가 빠졌는지는
`masc web-search-setup`으로 확인합니다. 도구 승인을 기다리면 **2 작업 → 수신함**이나
하단 승인 스트립(`Y`/`N`, 입력 중에는 `Alt+Y`/`Alt+N`)에서 해당 요청을 확인하세요.
승인 대기나 HTTP 서버 응답만으로 모델 응답·도구 실행 성공을 판단하지 마세요.

대화 없이도 Keeper에게 일이 닿게 하려면, 패치베이에서 이벤트 출력을 Keeper의 입력에 케이블로 잇고 패치를 저장하세요.
제출된 Task가 그런 출력의 예입니다. [README의 패치베이 절](../README.ko.md#패치베이)에서 연습 예시를 볼 수 있습니다.

같은 컴퓨터의 브라우저로 대시보드를 열려면
`masc dashboard --base-path "$HOME/masc-workspace"`를 실행하세요. 로그인된
대시보드가 열립니다. 다른 로그인 방법과 자주 보는 오류는
[로그인하기](guides/sign-in.ko.md)에 있습니다.

### 목소리로 Keeper와 대화하기 (macOS)

setup은 목소리를 묻지 않습니다. 말하기는 모든 Mac에 있는 `say`를 사용합니다.
듣기는 별도 선택이며 `whisper-cli`, 1.6GB 모델 파일, 마이크 녹음용 `sox`가 필요합니다.

`say`가 보여 주는 목록에서 목소리를 고르세요. 목록에 없는 이름은
거부되고 아무것도 쓰지 않습니다.

```bash
masc voice-local-setup --base-path "$HOME/masc-workspace" --list-voices
masc voice-local-setup --base-path "$HOME/masc-workspace" --voice "Yuna" \
  --model ~/.cache/whisper/ggml-large-v3-turbo.bin
masc voice-verify --base-path "$HOME/masc-workspace" --agent <name> --audio utterance.wav
```

`voice-verify`는 문장 하나를 합성하고 오디오 파일을 받아써서, 엔드포인트마다
`answered`나 `refused`와 그 이유를 알려 줍니다.

TUI에서 Keeper 채팅을 여세요(`4 키퍼` → Keeper 선택 → `Enter`. `Ctrl+G`는 Keeper를 바꿉니다).
동적 단축키 도움말은 `?`로 확인할 수 있습니다.

| 키 | 하는 일 |
|---|---|
| `V`(비포커스) · `Ctrl+B` · `Alt+V` · `F8` · `/voice` | 음성 입력(PTT) 시작/중지. 받아쓴 텍스트가 컴포저 초안에 들어감 |
| `Enter` (컴포저 포커스) | 초안을 Keeper에게 전송 |
| `Esc` | 입력 포커스 해제/뒤로 가기(종료 안 함; 변환 취소는 `Ctrl+B` 또는 `V`) |

받아쓴 음성은 포커스된 컴포저 초안에 들어가므로 내용을 확인·수정한 뒤 `Enter`로
전송합니다. `[voice.stt] send_on_stop = true`이면 녹음이 끝날 때 바로 전송합니다.

Keeper는 글로 답합니다. 음성 도구를 부를 때만 말하고, 그 클립은 채팅 줄에 붙습니다.
대시보드는 직접 누르는 플레이어로 보여 주고, TUI는 재생하지 않습니다.
`[voice.local_playback]`이 없으면 이 컴퓨터에서 소리가 나지 않습니다.

단계마다 잰 결과는 [VOICE-RUNBOOK.md](VOICE-RUNBOOK.md)에 있습니다.

MCP 서버만 필요하면 `masc start --base-path "$HOME/masc-workspace"`를 사용하고 [클라이언트 설정](../README.md#mcp-client-setup)을 따르세요.

### Keeper에게 브라우저와 GitHub 로그인 주기

setup은 이 도구들을 묻지 않습니다. 도구마다 명령이 따로 있고, 아래에 적었습니다.
setup을 마친 뒤 Keeper에게 그 도구가 필요할 때 실행하세요.

- **GitHub.** `masc keeper-github login --keeper <이름>`은 승인할 일회용 코드를 보여 줍니다.
  `masc keeper-github set-token --keeper <이름>`은 표준 입력으로 토큰을 받습니다.
  `gh auth token`의 출력을 넘겨도 됩니다. Keeper는 그 계정으로 push하고 PR을 엽니다.
  이 컴퓨터에서 복사한 토큰을 폐기하거나 갱신하면 Keeper의 연결이 끊깁니다.
- **웹 검색.** `masc web-search-setup --base-path <워크스페이스>` 는 아무것도 쓰지
  않고 공급자별 상태, 지금 호출이 쓸 검색 순서, 키가 없는 공급자에 export 해야 하는 변수를 보여
  줍니다. 키를 만들거나 저장하지는 않습니다. 서버는 자기 환경에서 키를 읽습니다. `masc setup` 이
  시작하는 서버는 이 터미널의 환경을 받고, 이미 실행 중인 서버는 가진 환경을 그대로 씁니다. 서버를 시작하는 곳에 키를
  export 한 뒤에 다시 실행하세요. `masc web-search-setup --searxng-url <주소>` 는 다른 실행입니다.
  `runtime.toml` 의 `[web_search]` 에 씁니다. 바로 아래 두 항목이 이런 쓰기입니다.
- **z.ai 웹 검색.** 서버는 자기 환경에서 `ZAI_API_KEY` 를 읽고, GLM 모델도 같은 변수를 읽습니다.
  `masc web-search-setup --provider-order zai,searxng` 는 `web_search.provider_order` 를 쓰고,
  전에 적힌 순서를 바꿉니다. 그러면 z.ai 를 먼저, SearXNG 를 다음으로 쓰고 다른 공급자는 쓰지
  않습니다. 검색할 때마다 그 GLM Coding Plan 의 검색 한도가 줄어듭니다. 키는 저장하지 않고 서버가 자기 환경에서 읽습니다.
- **SearXNG.** `masc web-search-setup --searxng-url <주소>` 는 JSON 검색이 가능한
  SearXNG 기본 주소를 저장하고, `--check-searxng` 는 저장된 주소에 HTTP 검색을 보내 확인합니다.
  API 키는 필요 없습니다. 이 컴퓨터의 Docker에 새로 띄우려면 명령 목록 아래 문단과
  [로컬 Docker 작업](ENV-CONTRACT.md#4-websearch-provider-selection-boot_static-seed-request-time-read)을 보세요.

  주소를 저장하면 SearXNG 를 키가 필요한 공급자보다 먼저 씁니다. `web_search.provider_order` 가
  있으면 거기 적은 공급자만 차례대로 씁니다.

- **ego lite.** `masc browser-lane-setup --mode ego` 는 `[browser.live.ego]`에 저장된 브라우저를
  사용하고, 새로 연결할 때는 `ego-browser`를 찾습니다.
  브라우저 경로만 쓰고 Space 는 쓰지 않습니다. browser Add-on 이 붙을 Space 는
  `runtime.toml` 에 `[browser.live.ego.space]` 표로 직접 적습니다. 만들거나 이어 열 Space 는
  `name` 과 `profile`(그 Space 가 속한 Profile), 이미 있는 agent Space 는 `agent_space_id`,
  직접 만든 Space 를 Keeper 가 요청할 때 claim 하려면 `operator_space_id` 입니다.
  적지 않으면 Add-on 이 뜨지 않습니다. Keeper 는
  그 공간의 탭만 보고, 그 안에서 자기가 연 페이지에만 클릭하고 입력합니다. 그 페이지들은 ego lite
  프로필의 쿠키를 같이 써서, Keeper 가 로그인된 사이트에서 사용자 이름으로 읽고 움직입니다.
  서버는 시작할 때 이 표를 읽어서, 이미 떠 있는 서버는 다시 시작해야 하고 명령이
  그렇게 알려 줍니다.

```bash
# ego lite: ego lite 안의 작업 공간
masc browser-lane-setup --mode ego --base-path "$HOME/masc-workspace"
# 웹 검색: 어느 공급자에 키가 있는지(아무것도 쓰지 않음)
masc web-search-setup --base-path "$HOME/masc-workspace"
# z.ai: 웹 검색에 z.ai 만 쓰기(서버 환경의 ZAI_API_KEY 를 읽음)
masc web-search-setup --provider-order zai --base-path "$HOME/masc-workspace"
# 기존 SearXNG 주소를 저장하고 연결을 확인합니다.
masc web-search-setup --searxng-url https://search.example.com --base-path "$HOME/masc-workspace"
masc web-search-setup --check-searxng --base-path "$HOME/masc-workspace"
# GitHub: gh 로그인을 Keeper에 공유(토큰은 표준 입력)
gh auth token | masc keeper-github set-token --keeper <이름> --base-path "$HOME/masc-workspace"
# GitHub: 직접 승인하는 일회용 코드
masc keeper-github login --keeper <이름> --base-path "$HOME/masc-workspace"
```

MASC HTTP 포트를 따로 골랐다면 `web-search-setup`에 해당 포트를 `--port`로
넘깁니다. MASC가 SearXNG 추천 포트를 쓰는 경우 `web-search-setup --searxng-url`로
다른 포트의 주소를 저장합니다. Docker로 설치할 때는
`masc prerequisite-actions searxng --base-path <워크스페이스>`로 작업을 확인한 뒤
`--execute`와 목록에 나온 작업의 `id`를 붙여 실행합니다.

## 이미지와 Linux/microVM의 경계

런타임을 준비하기 전에 Keeper의 실행 환경을 고르세요. Linux, macOS, 운영자가
관리하는 원격 호스트별 기준은 [샌드박스 프로필 선택](KEEPER-USER-MANUAL.ko.md#샌드박스-프로필-선택)에 있습니다.

설치 스크립트는 sandbox 이미지를 다운로드하거나 빌드하지 않습니다.
`masc sandbox-image`는 일반 이미지의 **recipe**를 내장하고 있으며 첫 빌드에는
Debian base image와 패키지를 받는 네트워크가 필요합니다.

| 실행 환경 | 준비 | 검증 범위 |
|---|---|---|
| Linux + Docker Engine 또는 macOS + Docker Desktop | Linux Docker 데몬을 시작하고 `masc sandbox-image` 실행 | 서버 설치와 이미지 생성·도구 실행을 각각 확인 |
| Apple Silicon + Apple Container | macOS 26 이상에서 `container`를 설치하고 아래 런타임을 지정해 빌드. [Apple 설치 요구 사항](https://github.com/apple/container#requirements) 참고 | 이 백엔드에서 이미지 준비와 게스트 시작을 확인 |
| Linux + nerdctl/Kata | containerd/nerdctl/Kata와 가상화 지원, backend 명시, 해당 store에 이미지 생성 | 작업 볼륨을 멱등 생성·inspect 확인; 실제 Kata 검증 필요, policy networking 미지원 |
| 원격 SSH | Linux 서버, VM 또는 컨테이너에 SSH·shim·도구 준비. [SSH 엔드포인트 런북](operations/ssh-endpoints-runbook.md) 참고 | 해당 엔드포인트에서 SSH로 도구가 실행되는지 확인 |

```bash
# Docker Keeper의 이미지 저장소
masc sandbox-image

# Apple Container Keeper의 별도 이미지 저장소
masc sandbox-image --runtime apple_container

# nerdctl/Kata Keeper의 별도 이미지 저장소
masc sandbox-image --runtime nerdctl_kata
```

빌드마다 태그가 따로 붙습니다. 형식은 `masc-sandbox-base:<UTC 분>-<입력 해시>`이고
명령이 태그를 출력합니다. 이미 저장소에 있는 태그는 다시 빌드하지 않고 거절하므로,
한 태그 아래에서 빌드가 바뀌지 않습니다. Keeper 는 태그를 적지 않습니다.
`sandbox_image` 에는 바이너리에 든 이미지 이름(`config/sandbox-images.toml` 의
`base`, `ocaml`)을 적고, 이 호스트가 그 이름에 올린 빌드는
`<base-path>/.masc/config/sandbox-image-builds.toml` 에 있습니다. `masc sandbox-image promote <이름> <태그>` 를 같은 `--runtime` 으로
실행하면 다음 턴부터 그 이름이 이 빌드로 뜹니다. promote 는 그 저장소에 있는 태그만
받고, 목록에는 이름과 저장소마다 태그 하나만 남습니다. 되돌리려면 저장소에 남아 있는
예전 태그를 다시 promote 하면 됩니다. `masc setup` 은 설정하는 저장소에 `base` 빌드가
목록에 없으면 빌드해서 목록에 올립니다. `base` 가 아닌 레시피는
checkout 의 `sandbox-images/` 아래에 있고 `masc sandbox-image --recipe ocaml --source .`
처럼 빌드합니다.

Linux에서 `nerdctl_kata`를 쓰려면 containerd, nerdctl, `io.containerd.kata.v2`용
Kata shim을 준비합니다. 게스트를 띄울 머신에서 가상화를 쓸 수 있는지
확인하세요. [Kata 설치 가이드](https://github.com/kata-containers/kata-containers/blob/main/docs/installation.md)와
[containerd에서 Kata 실행하기](https://github.com/kata-containers/kata-containers/blob/main/docs/how-to/containerd-kata.md)를 참고하세요.

`KATA_IMAGE_TAG`에 빌드 명령이 출력한 이미지 참조를 넣고 서버 워크스페이스의
카탈로그에 `base`로 등록합니다. 서버에 모델을 설정하고 해당 워크스페이스의
로컬 서버를 실행하세요. `keeper-create`에서 `--base-path`는 워크스페이스의
local-operator 관리자 자격 증명(`<base_path>/.masc/auth/local-operator.{session,key}`)
경로를, `--host`와 `--port`는 요청을 보낼 루프백 서버(`127.0.0.1`, `localhost`,
`::1`)를 고릅니다. 서버는 선택한 백엔드를 Keeper TOML에 저장합니다.

```bash
masc sandbox-image promote --base-path "$HOME/masc-workspace" \
  --runtime nerdctl_kata base "$KATA_IMAGE_TAG"

masc keeper-create --base-path "$HOME/masc-workspace" \
  --host 127.0.0.1 --port 8935 \
  --name linux-worker \
  --sandbox-profile microvm --microvm-backend nerdctl_kata \
  --sandbox-image base \
  --network-mode none --activation-mode manual \
  --instructions "지정된 작업을 수행하고 실행 결과와 증거를 보고한다."
```

`--microvm-backend`는 `microvm`에만 유효합니다. 생략하면 기존 backend를
유지하며, 새 Linux Keeper에는 host 기본값이 없으므로 명시해야 합니다.
`--edit`와 함께 지정하면 다른 선언 flag와 동일하게 충돌로 거부합니다.

`--runtime`만 바꿔도 hypervisor나 daemon을 설치하지는 않습니다.
`--runtime nerdctl_kata`로 직접 빌드하려면
[nerdctl의 BuildKit 설정](https://github.com/containerd/nerdctl/blob/main/docs/build.md)도
필요합니다. containerd와 Kata만 실행 중인 상태로는 이미지 빌드 준비가 끝난 것이 아닙니다.
Docker store에 있는 이미지는 Apple Container/nerdctl store에 자동 복사되지 않습니다.
Linux nerdctl/Kata는 해당 runtime의 영속 named volume을 생성하고 inspect로
이름과 mountpoint를 확인합니다. guest를 다시 만들어도 같은 볼륨을 연결합니다.
이 저장소는 호스트의 관리 디렉터리이며 Apple의 guest ext4 디스크와 다릅니다.
runtime.toml의 `[sandbox] microvm_work_volume_size`는 nerdctl에서 강제되지 않고 실제 사용 가능한
공간은 호스트 filesystem을 따릅니다. 이 차이는 부팅 로그에 표시합니다.
Apple에서 측정한 host descriptor 특성이 Linux에서도 같다고 보장하지 않습니다.
`nerdctl_kata`에서는 `network_mode = "none"` 또는 `"inherit"`를 씁니다.
`"inherit"`를 쓸 때 호스트의 `/etc/resolv.conf`에 루프백, 링크 로컬, 미지정 주소만
있으면 `runtime.toml`의 `[sandbox]` 아래 `microvm_dns`에 게스트가 접근할 수
있는 업스트림 DNS 서버를 지정하세요.
Keeper별로 접속할 목적지를 지정하려면 Apple Container 백엔드를 씁니다.
지원 범위는 [egress 정책 런북](operations/egress-policy-runbook.md#availability)에
있습니다. Microsandbox의 부팅 상태와 백엔드별 볼륨 차이는
[microVM 런북](MICROVM-REMOTE-RUNBOOK.md#백엔드별-부팅과-작업-볼륨-계약)을 참고하세요.

`base`에는 bash, CA certificates, curl, findutils, gh, git,
less, procps, Python 3, ripgrep이 들어갑니다. **Node, pnpm, OCaml, 컴파일러,
SSH client, 모델 CLI는 포함하지 않습니다.** 프로젝트 빌드·테스트가 목적이면
필요한 toolchain이 있는 이미지를 빌드해 목록의 이름으로 promote 하고, 그 이름을
Keeper의 `sandbox_image`로 지정합니다.
저장소의 `sandbox-images/ocaml/Dockerfile`은 MASC 개발용 별도 이미지이며 일반 설치물이 아닙니다.

## 초기 프롬프트·skills·Keeper

기본 설치는 **Keeper 없이** 내장 스킬
`browser-lanes`,
`diagram-in-chat`, `evidence-review`, `frontend-change`, `html-artifact-design`,
`lane-addon-author`, `observe-act-verify`, `root-cause-first`, `skill-authoring`,
`slack-keeper`, `verify-before-claiming-done`을 준비합니다.
모델과 샌드박스를 설정한 뒤 패치베이에서 첫 Keeper를 만드세요.

Task와 Goal 검증 에이전트도 `keeper_skill`을 통해 작업 공간에 공개된 지침 Skill을
읽을 수 있습니다. 기본 제공되는 `evidence-review`는 계약, 실행 로그, 리비전을
대조하는 절차를 안내합니다. Skill은 확인 절차를 제공할 뿐 새로운 도구나 실행 권한을
부여하지 않으며, Skill이 없어도 기존 증거 조회로 검증을 진행합니다.

프롬프트는 다음 세 곳만 구분하면 됩니다.

| 바꾸려는 내용 | 편집 위치 |
|---|---|
| 이 세계가 돌아가는 방식 (모든 Keeper 공통) | 프롬프트 편집기의 `keeper` |
| 이 세계가 귀하게 여기는 것 | 프롬프트 편집기의 `keeper.worldview` |
| 특정 Keeper의 역할 | `.masc/config/keepers/<name>.toml`의 `instructions` |
| 도구별 상세 절차 | 해당 스킬 |

공통 본문은 [config/prompts/keeper.md](../config/prompts/keeper.md)입니다.
프롬프트 편집기에서 `keeper`를 열어 고친 뒤 **오버라이드 적용**을 누르세요.
오버라이드는 공통 행동 지침만 바꿉니다. 개별 Keeper의 역할 지침과 답변 언어는
바꾸지 않습니다.

`config/prompts/keeper.md`의 `###` 아래는 런타임이 필요한 때에 렌더링하는
슬롯입니다. 이 슬롯 전체를 매 턴 넣지 않습니다.
공통 행동 규칙은 본문에 한 번만 쓰고 역할 지침에는 담당 업무만 적으세요.

설치된 `.masc/config/prompts/`는 배포본입니다. 서버가 시작할 때 내장본으로
맞추므로 직접 편집하지 마세요. 편집기에서 저장한 내용은
`.masc/prompt_overrides.json`에 보관되며, 이후 구성하는 프롬프트에 적용됩니다.
업그레이드해도 유효한 override가 있으면 배포본보다 우선하므로, 새 기본 지침을
쓰려면 override를 해제하세요.
`keeper.identity` 같은 슬롯 override도 별도 항목입니다.

프리셋은 여러 Keeper의
역할·프롬프트·모델 배정을 함께 저장하고 되돌릴 때 사용하세요.
`constitution.xml`은 개발 계약이며 Keeper의 시스템 프롬프트가 아닙니다.

`browser-lanes`는 브라우저 연결·탐색·조작·검증 절차를 담습니다.
브라우저나 인증을 설치하지는 않습니다. 기존 스킬 패키지는 덮어쓰지 않으므로
업그레이드할 때 사용자 변경과 새 안내를 비교해 반영하세요.
첫 브라우저 작업 전에 browser-lanes 스킬을 읽고, 요청한 작업을 지원하는 연결을
확인하세요. 도구가 반환한 browserSelection의 lane과 live 연결의 clientId, tabId를
이후 호출에 유지하세요. browser_binding_required 등 거절이 발생하면 해당 응답과
원래 연결 영수증을 확인하고 스킬의 해당 복구 절차를 따르세요. 원인을 확인하지 않은
동일 호출을 반복하지 마세요.

`--team classic`을 선택하면 다음 네 Keeper TOML을 추가합니다.

| Keeper | 개별 지침의 역할 |
|---|---|
| `tech_lead` | 요구사항 분해, 역할 분배, diff/증거 검토 |
| `backend` | 백엔드 구현과 검증 |
| `frontend` | 프론트엔드 구현과 검증 |
| `qa` | 요구사항에 대한 테스트·검증 |

이 preset은 `activation_mode="autonomous"`, `sandbox_profile="docker"`,
`network_mode="inherit"`를 사용하고 fleet 기본 모델을 따릅니다. 역할 지침은
컴파일러나 인증을 설치하지 않으며 개별 `skills` 패키지도 추가하지 않습니다.

Skill 검색 경로는 `runtime.toml`의 `[[skills.sources]]`가 선언합니다.
기본 순서는 `<base-path>/.masc/skills`, `<base-path>/.agents/skills`,
`<user-home>/.masc/skills`, `<user-home>/.agents/skills`입니다.
설치가 비어 있어도 **이미 존재하는 사용자 skill은 검색될 수 있습니다**.
각 skill은 `<name>/SKILL.md`와 필요한 리소스로 구성하고, Keeper 생성 시
`--skill` 또는 `--no-skills`로 선택을 명시합니다. Codex/Claude에 설치한 모든 skill이
MASC에 자동 복사되는 것은 아닙니다.

`keeper_skill`의 Available 목록은 Skill 이름만 보여 줍니다. `이름: 설명` 행으로
보려면 `runtime.toml`의 `[skills]` 아래, 첫 `[[skills.sources]]` 앞에
`available-list = "names-and-descriptions"`를 추가합니다. 기본값은 `"names"`입니다.
어느 쪽이든 Keeper는 `keeper_capability_search`로 설명을 읽습니다.

## 업그레이드와 복구

릴리스에 첨부된 `install.sh`를 새로 받은 뒤, 기존과 같은 prefix/base path로 실행합니다.

```bash
bash /tmp/masc-install.sh --version "$TAG" \
  --base-path "$HOME/masc-workspace" --force --no-wizard
```

기존 바이너리를 다른 릴리스로 교체하려면 `--force`가 필요합니다. 이 옵션이
없으면 관리되는 릴리스 링크의 실행 파일이 요청한 릴리스의 체크섬과 일치할 때만
계속합니다. 버전 문자열만으로는 파일의 신원을 확인할 수 없습니다.
설치기와 번들 helper가 모두 덮어쓰기 방지 출판을 지원해야 합니다. 이 옵션이
없는 이전 릴리스 helper는 출판 전에 중단됩니다. 대상 파일을 확인한 뒤
`--force`로 교체를 명시할 수 있습니다.

0.34.0부터 `--force`는 바이너리를 갱신하며 기존 runtime 설정, 모델 선택,
Keeper 파일을 보존합니다. 필수 runtime 설정이 이미 있는 작업 공간에서는
새 내장 skill만 보충하고, 기존 설정과 사용자가 삭제한 선택 설정 파일을 보존합니다.
새 설치 또는 필수 설정이 없는 작업 공간에서는 기본 설정을 seed합니다. 설정 초기화가 목적일
때만 `--reset-config`를 추가합니다. 이 옵션은 seeded 설정과 선택한 팀 파일을
덮어쓰므로 사용자 설정을 별도 보관한 다음 사용하세요.

서버/대시보드와 prefix의 companion 실행 파일은 설치 실패 시 이전 상태로 복구합니다.
workspace의 guest shim은 새 서버 설치를 확정한 뒤에 바꾸므로, 설치가 실패하면
이전 것이 그대로 남습니다. 명시적으로 초기화한 설정은 이 prefix transaction에
포함되지 않습니다.

일부 릴리스는 이전 상태 파일을 변환하는 대신 파일 계약을 바로 변경합니다.
`CHANGELOG.md`의 `Fresh state required` 항목에 해당 파일이 나열됩니다. 새 서버를
시작하기 전에 해당 파일을 삭제하거나 새 형식으로 다시 작성하세요. 그렇지 않으면
부팅 로그에서 디코딩 불가 오류를 보고하고, 그 파일을 읽는 화면(Keeper 프로필,
Goal 등)은 정리할 때까지 비어 있거나 오류를 반환합니다.

`v0.81.0` 이상으로 올리기 전에 `runtime.toml`의 `[typesafeai]` 절에서
`absorb_gate = ...` 키를 제거하세요. `[typesafeai]`는 알 수 없는 키가 남아
있으면 부팅을 거부(fail-closed, `#54451`)하므로, 제거된 키가 남아 있으면 새
서버가 기동되지 않습니다.

`v0.88.0`에서 `v0.89.0`으로 올릴 때는
[순서대로 따라 하는 업그레이드 안내](guides/upgrade-0.88-to-0.89.ko.md)를 보세요.
옛 서버가 도는 동안에만 할 수 있는 단계가 있습니다.

`v0.88.0`보다 새 버전으로 올리기 전에 `runtime.toml`의 `[maintenance]` 절에서
`full_health_refresh_timeout_sec`와 `full_health_critical_failure_threshold`를
제거하세요. 배포본의 기본 설정 파일에 두 키가 들어 있었습니다. 새 서버는 이 키를
모르기 때문에, 남아 있으면 기동되지 않습니다.

`v0.89.0`에서 `v0.90.0`으로 올릴 때는
[순서대로 따라 하는 업그레이드 안내](guides/upgrade-0.89-to-0.90.ko.md)를 보세요.

`v0.89.0`보다 새 버전은 `runtime.toml`의 다음 키를 쓰지 않습니다. `v0.89.0`의 기본 설정
파일에 모두 들어 있었습니다. 남아 있어도 서버는 시작하고, 시작할 때 키마다 경고를
로그에 남깁니다. 줄을 지우면 경고가 없어집니다.

`v0.89.0`에서 내보낸 설정 파일은 새 버전의 대시보드에서 열리지 않습니다. 파일 형식이
바뀌었습니다. 내보낸 서버를 새 버전으로 올린 뒤 다시 내보내세요.

지울 수 있는 키:

- `[bootstrap]`: `listener_retry_interval_sec`
- `[operator]`: `refresh_interval_sec`, `cache_ttl_sec`,
  `cache_stale_grace_factor`, `cache_background_revalidate`
- `[dashboard]`: `execution_timeout_sec`, `execution_trust_timeout_sec`,
  `shell_timeout_sec`, `shell_light_timeout_sec`,
  `shell_prewarm_inner_timeout_sec`, `shell_prewarm_outer_timeout_sec`

`[web_search]`의 `cache_ttl_sec`는 그대로 둡니다.

`v0.90.0`은 `runtime.toml`에 `[models]`나 `[runtime.lanes]` 같은 옛 모델 표가 있으면 파일을
거절하고 Keeper 없이 뜹니다. **설치하기 전에**
[0.89.0에서 0.90.0으로 올리기](guides/upgrade-0.89-to-0.90.ko.md)대로 새로 적습니다. 새로 적을
것이 있는지 보는 명령과 프롬프트 프리셋에서 달라지는 것도 거기에 있습니다.

`v0.90.0`보다 새 버전은 `runtime.toml`의 `[web_search]`에 `provider`나 `fallbacks`가 있으면 켜지지
않습니다. **설치하기 전에** [0.90.0에서 0.91.0으로 올리기](guides/upgrade-0.90-to-0.91.ko.md)대로
고칩니다. 시작할 때마다 주인 없는 Add-on 증거 파일도 지웁니다. `masc_lane_evidence`로 보관했거나
`export`로 내보낸 것이 있으면 **처음 켜기 전에** 같은 안내의
[보관한 Add-on 증거](guides/upgrade-0.90-to-0.91.ko.md#보관한-add-on-증거)대로 지킵니다.

실행 중인 서버는 설치만으로 교체되지 않습니다. 진행 중인 작업을 정리한 뒤 서버를
재시작하고 `masc --version`, `/health?full=1`, 대시보드를 다시 확인합니다.
이전 버전으로 돌아갈 때도 그 태그의 설치 스크립트를 사용합니다. 이전 버전의
`--force`는 설정까지 초기화할 수 있으므로 설정 백업과 `--no-seed --no-wizard`가
필요합니다. 이전 release directory는 실행 중인 프로세스와 복구를 위해 보존됩니다.

## 릴리스 검증

릴리스 후보 검증은 지원 플랫폼별로 바이너리를 빌드하고, checksum을
사용하는 `file://` 설치 → config seed → 설치된 서버 health → 대시보드 검증을
수행합니다. Linux는 OCaml 개발 환경이 없는 새 Ubuntu container에서도 같은
설치를 실행합니다. TUI의 `--help`로 동적 로더가 동작하는지도 확인합니다.
Linux native runner에서는 설치된 실행 파일로 새 Keeper를 생성하고 로컬 모델
fixture가 요청한 도구를 실제 Docker에서 실행하는 첫 턴 검증도 수행합니다.
ToolResult가 다음 모델 요청으로 돌아오고 host 파일과 durable checkpoint가
일치해야 통과합니다. 모델 품질·실제 API 인증·장시간 연속성은 이 fixture가
증명하지 않습니다. `keeper-create` CLI의 성공·인증 거부 종료도 별도 검사합니다.

`Release` 워크플로는 게시를 요청하면 기존 버전 태그에 검증한 후보 자산과
`SHA256SUMS`를 게시합니다.

## 제거

실행 중인 MASC 서버와 TUI를 종료한 뒤, 릴리스에서 받은 최신 설치기를 사용합니다.
기본 제거는 프로그램과 대시보드만 삭제하며, 설정·Keeper·기록과 Homebrew 의존성은 보존합니다.
소스 checkout에서 같은 폴더에 설치한 프로그램(DOS·MSX 작업자, Pele, AlphaTex)도 함께 지웁니다.
Pele와 AlphaTex가 쓰는 폴더는 설치 폴더 밖, 그 옆의 `share/masc` 안에 있습니다(`pele`, `alphatex`, `vst-env`). 이것도 지웁니다.
셸 시작 파일에 넣은 PATH 줄은 남기고, 그 파일이 어디인지 알려 줍니다.

```bash
bash /tmp/masc-install.sh --uninstall --dry-run
bash /tmp/masc-install.sh --uninstall
```

설치할 때 `--prefix`를 지정했다면 제거할 때도 같은 값을 지정하세요.
제거는 네트워크, Python, Homebrew 없이 실행되며 prefix 디렉터리나 다른 파일은 지우지 않습니다.
중단된 설치 transaction이 남아 있으면 이를 먼저 복구하라는 오류를 냅니다.

데이터도 제거하려면 **실제 설치했던 workspace 경로**를 명시해야 합니다.
아래 예시는 그 workspace 아래 `.masc`를 삭제합니다. 제안된 workspace를 그대로
골랐다면 `--base-path "$HOME/MASC"`입니다. `.masc` 디렉터리 자체를 base path로 넣지 마세요.

```bash
bash /tmp/masc-install.sh --uninstall --purge-data \
  --base-path "$HOME/masc-workspace" --dry-run
# 삭제 대상 확인 후 --dry-run 없이 실행
```

다른 경로를 가리키는 `.masc` 또는 배포 디렉터리 symlink는 링크 자체만 삭제합니다.

### 기존 workspace의 파일을 읽을 수 없는 경우

`masc setup`은 workspace 초기화, Docker 준비, 로그인, 서버 실행 전에 기존
Keeper 설정과 Goal 상태를 현재 스키마로 읽을 수 있는지 확인합니다. 읽을 수
없는 파일은 실제 경로와 파서 오류를 표시하고 기존 파일을 수정하지 않은 채
중단합니다. 구버전 파일을 보존했다는 사실이 새 버전과의 호환성을 뜻하지는
않습니다.

다음 중 하나를 선택하세요.

- 별도로 시작하려면 사용하지 않는 디렉터리를 골라
  앞에서 받은 검증된 installer로
  `bash /tmp/masc-install.sh --version "$TAG" --base-path "$HOME/masc-new-workspace" --wizard`를
  실행해 모델을 연결합니다. 이어서
  `masc setup --base-path "$HOME/masc-new-workspace"`를 실행합니다. 원래 workspace는 그대로 남습니다.
- 원래 workspace를 검토하려면 setup을 중단하고 표시된 파일과
  `CHANGELOG.md`의 `Fresh state required` 항목을 확인합니다. 기존 로그는
  원래 workspace의 `.masc/logs`에 있습니다. 사용자가 의도적으로 파일을
  수정한 뒤에만 같은 workspace에서 setup을 다시 실행하세요.

Setup은 예전 Goal 파일을 삭제하거나 복구 사본을 덮어쓰지 않고, Keeper 설정을
자동 변환하지도 않습니다. 중단한 workspace가 준비됐다고 표시하지 않습니다.
