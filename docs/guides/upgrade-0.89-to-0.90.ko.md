# 0.89.0에서 0.90.0으로 올리기

지금은 모델 설정과 프롬프트 프리셋만 적혀 있습니다. 설치하기 전에 `runtime.toml`에서 지울
키는 [설치 안내](../INSTALL.ko.md#업그레이드와-복구)에 있습니다.

## 모델 설정

0.90.0을 설치하고 시작한 뒤에 봅니다. 0.90.0에는 [계정과 순서](models.md)를 고치는 **모델**
화면이 생기고, 레인을 고치던 화면은 없어집니다.

먼저 설정 파일의 모양을 봅니다. `BASE`는 `.masc` 폴더가 **들어 있는** 폴더입니다. 이 절의
명령은 같은 셸에서 이어서 실행합니다.

```sh
# [준비-1]
BASE=/path/to/workspace
M="$BASE/.masc"
TOOLS="$(mktemp -d)"
grep -cE '^[[:space:]]*(\[(models|model_sets|runtime\.lanes)\.|slots[[:space:]]*=)' "$M/config/runtime.toml"
```

- **`0`이 나오면** 이미 새 모양이고, 이 절에서 할 일이 없습니다. 0.89.0의 기본 파일이나
  `masc setup`으로 만든 설정이 그렇습니다.
- **`0`이 아니면** 모델이 옛 방식으로 적혀 있습니다. 0.88.0이나 그 전에 만든 작업 공간이
  그렇습니다. 0.89.0의 화면에서 레인이나 계정을 더했을 때도 옛 방식으로 적힙니다. 아래를
  읽습니다.

**옛 방식이어도 옮기지 않아도 됩니다.** 0.90.0은 `[models]`, `[model_sets]`,
`[<계정>.<모델>]`, `[runtime.lanes]` 표와 내부 작업의 `slots`를 0.89.0처럼 읽고, Keeper는
쓰던 모델로 계속 답합니다. 다만 모델 화면은 계정과 순서만 고칩니다. 옛 방식으로 적은 것은
이렇게 보입니다.

- 순서가 하나도 없으면 「설정 파일에 모델이 옛 방식으로 적혀 있어 여기에 순서로 나오지
  않습니다」라고 나옵니다. 쓰던 레인과 모델은 그 옆의 **runtime.toml 열기**에서 봅니다.
- Keeper가 「순서를 쓰지 않는 Keeper」에 모입니다. 다음에 누가 답하는지는 나오지 않습니다.
- `slots`를 적은 내부 작업과 런타임 이름을 적은 `[runtime.media]` 자리는 목록에 없습니다.
- 새 계정은 연결만 됩니다. 순서에 넣기 전에는 아무도 부르지 않습니다.
- `slots`를 적은 내부 작업이 하나라도 있으면 프롬프트 프리셋을 저장하거나 복원하지 못합니다.
- `[runtime].default`가 순서의 이름이 아니면 `masc setup`, `install.sh --provider`,
  `install.sh --wizard`는 0.89.0처럼 모델 설정에서 멈춥니다.

화면에서 모델을 고치는 길은 둘입니다.

- **새 순서를 만들고 Keeper를 그 순서로 옮깁니다.** 서버를 멈추지 않습니다. 옛 표와
  `slots`를 적은 내부 작업은 그대로 남습니다. 기본 순서를 바꾸면 「Candle 보상」과 「함께
  쓰는 기억 정리」도 켜집니다. 파일에 `enabled = false`로 적혀 있으면 꺼진 채로 있습니다.
  순서 이름은 옛 레인과 다르게 짓습니다. 같으면 `a lane of [runtime.lanes] has this name`으로
  거절됩니다. 0.88.0 기본 파일의 레인은 `coding`, `reviewer-failover`,
  `go-deepseek-then-glm`, `fusion-judge`입니다. 고른 모델과 이름이 같은 옛 표가 있으면
  `is also a table of this file`로 거절됩니다. 그때는 아래 길을 씁니다.
- **0.90.0의 기본 파일에서 다시 시작합니다.** 옛 표가 없어지고 모두 화면에서 고칩니다. 이
  컴퓨터에 있는 로그인은 그대로 씁니다. 차례는 아래와 같습니다.

### 기본 파일에서 다시 시작하기

**서버: 멈춤.** 팀이나 한 모델을 고정한 플러그인이 있으면 하던 의뢰를 먼저 끝냅니다. 바꾼
뒤에는 이어지지 않습니다. 새 셸이라면 [준비-1]부터 실행합니다. 이미 파일을 바꿨다면 `0`이
나와도 남은 번호를 이어서 합니다.

```sh
# [멈추기-1]
masc stop --base-path "$BASE"
```

1. 옛 파일을 `.before-orders`를 붙인 이름으로 옆에 두고 기본 파일을 놓습니다.
   `runtime.toml`이 링크이면 링크가 가리키는 파일을 바꿉니다. 중간에 멈추면 원인을 풀고
   그대로 다시 실행합니다. `.new`를 붙인 파일이 남았으면 지워도 됩니다. `ln`이
   `File exists`로 끝나면 옛 파일을 이미 옆에 둔 것이고, 아무것도 바뀌지 않습니다. 이
   명령은 `v0.90.0` 태그가 나온 뒤부터 됩니다.

   `FROM`에는 작업 공간을 처음 만든 버전의 태그를 적습니다. 업그레이드는 `runtime.toml`을
   새 기본 파일로 바꾸지 않습니다. 모르면 `v0.88.0`으로 둡니다. 파일을 바꾸고 나면 마지막
   줄이 옛 파일과 `FROM`의 기본 파일이 다른 곳을 표 이름과 함께 보여 줍니다. `FROM`이 실제와
   다르면 그 버전들 사이에 바뀐 기본값도 섞여 나옵니다.

   ```sh
   # [새로-1]
   FROM=v0.88.0
   RAW=https://raw.githubusercontent.com/jeong-sik/masc
   F="$(realpath "$M/config/runtime.toml")" &&
   curl -fsSL -o "$TOOLS/runtime-0.90.0.toml" "$RAW/v0.90.0/config/runtime.toml" &&
   curl -fsSL -o "$TOOLS/runtime-from.toml" "$RAW/$FROM/config/runtime.toml" &&
   { [ "$F" -ef "$F.before-orders" ] || ln "$F" "$F.before-orders"; } &&
   cp "$TOOLS/runtime-0.90.0.toml" "$F.new" &&
   mv -f "$F.new" "$F" &&
   diff -U0 -F '^\[' "$TOOLS/runtime-from.toml" "$F.before-orders"
   ```

2. `+`로 시작하는 줄이 쓰던 값입니다. 그 가운데 **모델과 상관없는 것**을 새 파일의 같은
   표에 옮겨 적습니다. 빠뜨리면 기본값으로 돌아갑니다. `[voice]`나 `[[media_readers]]`처럼
   기본 파일에 없던 표는 통째로 옮깁니다. 모델을 정하는 표(`[providers]`, `[models]`,
   `[model_sets]`, `[runtime]`과 그 아래 표, `[<계정>.<모델>]`)는 아래 넷을 빼고 옮기지
   않습니다.
   - 직접 고친 Fusion 프리셋은 옮기고, 모델 자리에 순서 이름 `main`을 적습니다.
   - Add-on 작업의 `[runtime.addon_exact_lanes]` 표는 `slots`와 `thinking`을 빼고 옮깁니다.
     그러면 기본 순서를 따릅니다. 남는 키가 없어도 표 이름은 적습니다. 표가 없으면 그
     작업은 돌지 않습니다.
   - 사람들이 자기 계정으로 쓰는 모델을 적은 `[runtime.services.<서비스>.models."<이름>"]`
     표는 그대로 옮깁니다.
   - 사람들이 자기 로그인이나 API 키를 연결해 쓰는 서버라면, 그 서비스의
     `[providers.<이름>]` 표와 딸린 표를 옛 파일에서 이름 그대로 옮기고 `model-set` 줄은
     뺍니다. `[providers.glm-coding]`에는 `max-concurrent = 4`를 더합니다. 그 계정을
     동시에 부르는 수입니다. 0.88.0 기본 파일이 모델마다 적던 값이니, 고쳐 썼다면 그 값을
     적습니다. 그 표의 `admission-priority-run-limit`는 이 값이 있어야 해서, 없으면 3번의
     검사가 파일을 거절합니다. Claude Code와 Codex는 새 파일에 이미 있으니
     `[providers.claude-code]`와 `[providers.codex]`의 이름만 옛 이름으로 바꿉니다. 0.88.0
     기본 파일에서는 `claude_code`와 `codex_subscription`이었습니다. 옛 이름이 없으면 그
     사람들의 계정으로 도는 Keeper가 답하지 못합니다.
3. 검사하고, `runtime.toml accepted`가 나오면 서버를 시작합니다. 검사 도구는 `masc`와 같은
   폴더에 설치되어 있습니다.

   ```sh
   # [새로-2]
   masc-deployment-preflight-helper validate-runtime-config --base-path "$BASE"
   ```

4. 이제 모든 Keeper가 순서 `main`을 따릅니다. Claude Code가 답하고, 막히면 Codex가
   답합니다. 이 컴퓨터에 둘 다 로그인하지 않았다면 다른 계정을 연결할 때까지 아무도 답하지
   못합니다. 모델 화면의 **모델 계정 연결**에서 나머지 계정을 연결합니다. 새 서비스는 `main`의
   끝에 들어갑니다. 전에 한 로그인과 환경 변수의 키는 「이 컴퓨터에서 찾았습니다」에
   나옵니다. 파일에 둔 키는 다시 붙여 넣습니다. 다른 모델을 쓰던 Keeper만 새 순서로
   옮깁니다.
5. 내부 작업도 `main`을 따릅니다. 「Candle 보상」과 「함께 쓰는 기억 정리」는 꺼진 채로
   옵니다. 쓰려면 모델 화면에서 켭니다.
6. 팀이나 한 모델을 고정한 플러그인은 다시 배정할 때까지 검수를 보류합니다. 모델 화면의
   「내부 작업」에서 그 플러그인의 역할마다 모델을 하나씩 고릅니다. 그다음 **Lanes →
   Add-ons**에서 플러그인의 「모델 배정」을 열어 역할마다 **현재 경로로 팀 다시 배정**이나
   **현재 연결로 다시 고정**을 누르고, **변경 내용 확인**과 **배정 저장**을 누릅니다.

되돌리려면 서버를 멈추고 옛 파일을 제자리에 놓은 뒤 시작합니다. 그동안 새 파일에 한
설정은 사라지고, 6번에서 다시 배정한 플러그인은 한 번 더 배정합니다.

```sh
# [새로-되돌리기]
F="$(realpath "$M/config/runtime.toml")" &&
mv -f "$F.before-orders" "$F"
```

## 프롬프트 프리셋

0.89.0이나 그 전에 저장한 [프롬프트 프리셋](PROMPT-PRESETS.md)은 읽지 못합니다
(`schema_version` 2). 목록에는 남고 지울 수만 있습니다. 설정을 다시 맞춘 뒤 새 이름으로
저장합니다.
