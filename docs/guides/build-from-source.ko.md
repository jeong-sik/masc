# 소스에서 빌드하기

[English](build-from-source.md)

Git, opam, C 컴파일러, Python 3, Node.js 22.18 이상(22.x 또는 24.x), Corepack 및 네이티브
라이브러리를 먼저 설치합니다.

- Debian/Ubuntu: `jq util-linux pkg-config m4 libgmp-dev libssl-dev libzstd-dev
  libsqlite3-dev libpq-dev libev-dev libffi-dev zlib1g-dev libncurses-dev`.
- macOS(Homebrew): Xcode 명령줄 도구가 없다면 `xcode-select --install`을 실행한 뒤, 빌드 셸에서
  아래를 실행합니다.

  ```bash
  brew install jq pkg-config gmp libpq openssl@3 zstd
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
코딩 에이전트는 [저장소 실행 프로토콜](../constitution.xml)을 따릅니다.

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

실행 중인 서버 옆에 시험 설치할 때는 `--no-document-image`로 공유 문서 변환 이미지를
보존합니다. 전용 작업 폴더 `.worktrees/deploy`에서는 호출한 설치기가 이미지 갱신을
명시한 경우에만 갱신합니다. `--from`으로 설치할 때도 `--no-document-image`를
선택한 커밋의 설치기에 전달합니다. 그 설치기가 옵션을 거부하면 해당 종료 코드를
돌려줍니다. 옵션을 빼고 자동으로 재시도하지 않습니다.

터미널은 선택한 버전의 설치기가 진행 단계를 보내기 전까지 출력을 그대로 보여 줍니다.
설치가 실패하면 진단 로그의 위치도 알려 줍니다.

```bash
git fetch origin main && scripts/install-local-build.sh --from origin/main
```

새로 만든 작업 공간에는 가상 머신 안에서 명령을 실행하는 프로그램(`masc-exec-shim`)이
없습니다. Keeper를 Apple Container에서 돌리려면 처음 한 번
[같은 체크아웃에서 빌드해 넣습니다](../MICROVM-REMOTE-RUNBOOK.md#shim-받기). 그다음부터는
설치기가 다시 만듭니다. 일반 로컬 설치는 `runtime.toml`만 검증하며 저장 기록 전체를 검사하거나 실행 중인 서버를
재시작하지 않습니다. 저장 형식이 바뀐 빌드를 올릴 때는 먼저 후보 빌드로
[저장 상태 배포 검사](DURABLE-STORE-HARD-CUT.md)를 실행하세요.

## 쓰던 masc를 새 판으로 올리기

Mac에서는 Apple Container만 켜져 있으면 됩니다. 문서 변환을 Docker에서 하고 있으면(기본값)
Docker도 켭니다. 문서 변환도 [Docker 없이](artifact-export.ko.md#docker-없이-변환하기) 할 수
있습니다.

1. Apple Container가 켜져 있는지 봅니다. 꺼져 있으면 `container system start`로 켭니다.

   ```bash
   container system status
   ```

2. 설치합니다.

   ```bash
   git fetch origin main && scripts/install-local-build.sh --from origin/main
   ```

3. 설치가 끝나면 바로 다시 시작합니다. 그 전까지는 옛 서버가 계속 돕니다.

   ```bash
   masc restart
   ```

Linux에서는 1번에서 Docker가 켜져 있는지 봅니다(`docker version`).

작업 공간에 `masc-exec-shim`이 있으면 설치기가 새 커밋마다 다시 만듭니다. Mac은 Apple
Container, Linux는 Docker에서 만듭니다. 켜져 있지 않으면 빌드하기 전에 알려 주고 멈춥니다.

설치가 중간에 멈추면 이렇게 합니다.

- `nothing installed`가 보이면 쓰던 masc는 그대로입니다. 다시 시작하지 않습니다.
- 그 위에 적힌 이유를 고치고 같은 명령을 다시 실행합니다. 커밋이 같으면 이미 빌드한 것을
  다시 씁니다.
- 문서 변환 이미지만 실패하면 masc는 설치된 것입니다. 경고에 적힌 명령으로 이미지만 다시
  만듭니다.

## 그 밖의 설치 옵션

브라우저 Lane Add-on(`masc-native-addon-launcher`, `masc-browser-addon-worker`,
`masc-addon-worker`)을 제외하고 설치하려면 `--no-browser-addon`을 넘기면 됩니다. 자세한 설정은
[브라우저 Add-on 안내](../../addons/browser/README.md)를 참고하세요.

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
[TUI 문제 해결](../TUI-GUIDE.md#troubleshooting)을 참고하세요.
