# 0.88.0에서 0.89.0으로 올리기

위에서 아래로 한 번만 따라 하면 됩니다. 0.89.0은 0.88.0이 남긴 기록 일부를 읽지
않고, 변환해 주지도 않습니다. 옛 서버가 도는 동안에만 할 수 있는 일이 있으므로
**1단계를 끝내기 전에 서버를 멈추지 마세요.**

| 단계 | 서버 | 하는 일 |
|---|---|---|
| [1](#1-옛-서버가-도는-동안) | 0.88.0이 도는 중 | [masc 밖의 앱과 감시 도구](#설치-전에-운영자가-확인할-것)를 확인하고, 새 검사 도구로 미리 보고, 진행 중인 일을 끝냅니다 |
| [2](#2-멈추고-백업한-뒤-기록-고치기) | 멈춤 | 전체를 백업하고, 새 빌드가 읽지 못하는 기록을 고칩니다 |
| [3](#3-설정-고치기) | 멈춤 | 설정 파일을 고칩니다 |
| [4](#4-모두-통과할-때까지-검사하기) | 멈춤 | 모두 통과할 때까지 검사하고, 그다음 설치합니다 |
| [5](#5-시작한-뒤) | 0.89.0이 도는 중 | 시작을 확인하고 남은 설정을 마칩니다 |

괄호 안 번호는 근거가 되는 변경의 PR 번호입니다. 자세한 설명은 `CHANGELOG.md`의
0.89.0 절에 같은 번호로 있습니다.

## 준비

이 문서의 명령은 아래 변수를 씁니다. 같은 셸에서 이어서 실행하세요. `BASE`는
`.masc` 폴더가 **들어 있는** 폴더입니다. `jq`와 `python3`가 필요합니다.

```sh
# [준비-1]
BASE=/path/to/workspace
M="$BASE/.masc"
SERVER=http://127.0.0.1:8935
ls -ld "$M"
find "$M/" -name playground -prune -o -type l -exec ls -ld {} +
```

`SERVER`는 서버 주소입니다. 포트를 바꿨다면 고칩니다. 마지막 두 줄은 `.masc`와 그 안의
링크를 보여 줍니다. Keeper의 작업 폴더인 `playground` 안은 보지 않습니다. 링크가 하나도
없으면 `.masc` 한 줄만 나옵니다. 링크가 있으면 적어 두세요. `keepers` 폴더나 그 바로
아래의 링크는 2-1에서 실제 폴더로 바꾸므로 **복사할 디스크 여유**가 필요합니다. 다른
디스크에 둔 이유가 있다면 지금 확인합니다.

**`.masc` 자체가 링크이면 그대로는 올릴 수 없습니다.** 4단계의 `validate-stores`가
`owned directory component … has kind symbolic_link`로 거절합니다. 0.88.0과 0.89.0이
같습니다. 서버를 멈춘 뒤 `.masc`를 실제 폴더로 바꾸거나, 링크 대신 그 자리에 볼륨을
마운트할 수 있을 때만 진행합니다. 그럴 수 없으면 0.88.0에 머뭅니다. `.masc`가 아니라
작업 공간 폴더(`BASE`)가 링크인 것은 괜찮습니다.

**작업 공간의 실제 경로와 서버를 켜는 사용자는 바꾸지 않습니다.** 서버를 처음 켤 때 계정
기록이 `~/.config/masc/`(`XDG_CONFIG_HOME`을 쓰면 그 아래 `masc/`)에 생기고, 서버는
작업 공간의 실제 경로로 그 기록을 찾습니다. 작업 공간을 다른 폴더나 다른 컴퓨터로 옮기면
`AuthorizationUncertain`으로 시작하지 않습니다. 옛 자리에 링크를 남겨도 같습니다.
0.88.0과 0.89.0이 같고, 4단계의 검사는 이것을 알려 주지 않습니다. 원래 경로로 되돌리면
다시 시작합니다. 디스크만 바꾸려면 [같은 경로에서 디스크 바꾸기](#같은-경로에서-디스크-바꾸기)를
따릅니다.

**`.masc`의 실제 경로가 바뀌면 Candle 감정, DOS, MSX Add-on은 빈 상태로 시작합니다.**
이 Add-on들은 상태를 컨테이너 볼륨에 두고, 서버는 `.masc/lane-addons`의 실제 경로로 그
볼륨을 찾습니다. 링크인 `.masc`를 실제 폴더나 마운트로 바꾸면 이 경로가 달라집니다. 옛
볼륨은 지워지지 않지만 서버가 찾지 못합니다. 바꿔야 한다면 Docker에서는 먼저 볼륨의
주인을 봅니다.

```sh
# [준비-볼륨]
(cd "$M/lane-addons" && echo "이 작업 공간: $(pwd -P)")
if names="$(docker volume ls -q --filter name=masc-lane-state-)"; then
  printf '%s\n' "$names" | while IFS= read -r v; do
    [ -z "$v" ] || docker volume inspect --format '{{index .Labels "masc.lane.state.owner"}}' "$v" ||
      echo "읽지 못했습니다: $v"
  done
  echo '== 끝'
else
  echo '읽지 못했습니다'
fi
```

첫 줄은 이 작업 공간의 경로입니다. 그 아래에는 볼륨마다 실제 경로, 설치 `id`, 패키지
이름이 나옵니다. `== 끝`만 나오면 볼륨이 없는 것이고, 「읽지 못했습니다」가 나오면
확인하지 못한 것입니다. `lane-addons` 폴더가 없다는 오류는 Lane Add-on을 쓴 적이 없다는
뜻입니다. 첫 줄과 경로가 같은 볼륨이 있고 그 상태가 필요하면 경로를 바꾸지
말고 0.88.0에 머뭅니다. Apple container에서는 볼륨 이름이 달라 이 방법으로 볼 수
없습니다.

새 검사 도구는 설치하지 않고 따로 받습니다. 지금 설치된 0.88.0 도구는 옛 기록을
정상으로 읽으므로 이 검사에 쓸 수 없습니다. `PLATFORM`은 `linux-x64`,
`linux-arm64`, `macos-arm64` 가운데 하나입니다.

```sh
# [준비-2]
TAG=v0.89.0
PLATFORM=linux-x64
URL="https://github.com/jeong-sik/masc/releases/download/$TAG"
TOOLS="$(mktemp -d)"
for f in SHA256SUMS "masc-deployment-preflight-helper-$PLATFORM" \
         "masc-check-runtime-deployment-preflight-$PLATFORM"; do
  curl -fsSL -o "$TOOLS/$f" "$URL/$f"
done
(cd "$TOOLS" && grep -E "preflight(-helper)?-$PLATFORM\$" SHA256SUMS > wanted &&
  if command -v sha256sum >/dev/null; then sha256sum -c wanted
  else shasum -a 256 -c wanted; fi)
chmod u+x "$TOOLS"/masc-*
NEW="$TOOLS/masc-deployment-preflight-helper-$PLATFORM"
GATE="$TOOLS/masc-check-runtime-deployment-preflight-$PLATFORM"
```

두 파일 모두 `OK`가 나와야 합니다.

## 1. 옛 서버가 도는 동안

**서버: 0.88.0이 도는 중.** 이 단계의 명령은 읽기만 합니다. [찾기-4]만 임시 폴더를
만들었다가 지웁니다.

### 설치 전에 운영자가 확인할 것

지금 올릴지를 정하는 네 가지입니다. 첫 번째는 모든 계정을 다시 만들어야 할 수 있고,
다음 둘은 masc 밖에서 쓰던 앱이나 감시가 멈출 수 있습니다. 마지막은 `.masc`를 네트워크
드라이브나 공유 폴더에 둔 곳만 봅니다. 고칠 사람과 시간이 필요할 수 있으니 가장 먼저
봅니다. 넷 다 해당하지 않으면 1-1로 갑니다.

#### 0.88.0에서 계정에 연결한 모델

`$M/auth/authz.jsonl`이 있으면 확인합니다. 없으면 건너뜁니다.

```sh
# [찾기-2]
if n="$(jq -n '[inputs | select(.kind == "runtime" and (.body | has("model") | not))] | length' \
  "$M/auth/authz.jsonl")"; then echo "옛 모델 기록: $n"; else echo '읽지 못했습니다'; fi
```

- **`옛 모델 기록: 0`이면** 해당하지 않습니다. `jq` 오류나 「읽지 못했습니다」가 나오면
  0이 아니라 **확인하지 못한 것**입니다. `BASE`와 파일 권한을 고치고 다시 실행합니다.
- **0이 아니면** 0.89.0 계정 서버가 시작하지 않습니다. 드문 경우가 아닙니다. 0.88.0은
  사람이 자기 계정에서 새 모델을 확인할 때 이 기록을 `model` 없이 남깁니다. 그 사람이나
  계정을 지워도 기록은 남습니다 (#62065).

고치는 방법이 없으므로 여기서 정합니다.

- **0.88.0에 머뭅니다.** 이 문서를 여기서 멈춥니다.
- **올립니다.** 2-13에서 모든 계정, 초대, 권한을 지우고 사람들을 다시 초대합니다.

#### GraphQL을 직접 읽는 앱

**Hive 화면을 볼 수 있는 운영자가 할 일입니다.** 아래의 없어지거나 바뀌는 이름을
쓰는 배포된 앱이 있는지 Hive에서 확인합니다. 있으면 그 앱을 고친 판을 준비해 서버와
함께 올립니다.

- **Hive에 기록이 없다고 쓰는 앱이 없는 것은 아닙니다.** 0.88.0 서버는 Hive에
  스키마만 올립니다. 누가 어떤 필드를 읽는지 보내는 기능(#61628)과 대시보드 문서를
  앱 배포로 올리는 기능(#61828)은 0.89.0에 처음 들어갑니다. Hive를 쓰지 않거나
  기록이 없으면 앱을 만든 사람에게 묻거나 앱의 소스에서 아래 이름을 찾습니다.
- **Hive를 확인할 수 없거나 앱을 제때 고칠 수 없으면 1단계에서 멈추고 0.88.0에
  머뭅니다.**
- 이름이 `masc-dashboard`인 앱 배포는 서버에 들어 있는 대시보드입니다. 서버와 함께
  바뀌므로 고칠 것이 없습니다. 열려 있던 탭과 TUI는 5-1에서 다룹니다.

| 없어지거나 바뀌는 것 | 대신 읽을 것 |
|---|---|
| `EvidenceFusionRun` (#61851) | 없습니다. 쿼리에서 뺍니다 |
| `KeeperRosterPage.keepers` (#61951) | `members`에 있는 Keeper마다 `observation` |
| `ProviderRuntimeModel`, `ProviderRuntimeModelKnown`, `ProviderRuntimeModelUnread` (#62115) | `ProviderRuntime.model`이 이제 문자열이고, 쓸 수 없는 이유는 `ProviderRuntime.unread`에 있습니다 |
| `PersonIntegration.models`가 문자열 목록이던 것 (#62115) | `PersonModel`의 목록입니다. 이름은 `model`입니다 |
| `PersonIntegration.withheld`, `PersonWithheldModel`, `PersonWithheldReason` (#62065) | 없습니다 |
| `ProviderRuntimeUnread`의 `MODEL_NOT_BOUND`, `RUNTIME_NOT_BOUND`, `KEY_MISSING`, `KEY_UNREADABLE` (#62065) | 없습니다 |
| `TaskClaimed`, `TaskInProgress`, `TaskAwaitingVerification`, `TaskDone`의 `assignee`가 이름이던 것 (#62020) | 이름은 `assigneeName`입니다. `assignee`는 `Keeper`이고 비어 있을 수 있습니다 |
| `KeeperAsk.keeper`, `KeeperToolApproval.keeper`가 이름이던 것 (#62049) | 이름은 `keeperName`입니다. `keeper`는 `Keeper`이고 비어 있을 수 있습니다 |
| `Repository.id`가 `repositories.toml`의 이름이던 것 (#61709) | `repositoryId`입니다. `id`는 오류 없이 다른 값을 돌려줍니다 |
| `PublishedArtifactSummary`, `PublishedArtifactsListing.artifacts`, `PublishedArtifactDocument.artifact` (#61664) | `publishedArtifacts`, `publishedArtifact`와 `selectedRevision` |
| `BoardAttachment`, `BoardAttachmentMediaKind`, `BoardAttachmentOrigin` (#61686) | `Attachment`, `AttachmentMediaKind`, `AttachmentOrigin` |
| `BoardPostOrigin.fusionRunId`, `BoardPostOrigin.fusionProducer` (#61860) | 없습니다 |
| `BoardCommentIntakeCapReached` (#61847) | 없습니다. 댓글 수 제한이 없어졌습니다 |
| `PatchbayInPort.GUEST_REPLY`, `PatchbayOutPort.GUEST_MESSAGE`, `PatchbayWalkLaw`에서 이름에 `GUEST_`가 든 값 여덟 개 (#61507, #61816) | 3-5의 `connector_*` 잭 |
| `PatchbayToolCategory.RUNTIME` (#61804) | 없습니다 |

`GET /api/v1/auth/integrations`를 읽는 앱도 `models`가 이름 목록에서 객체 목록으로
바뀌고 `withheld`가 없어집니다 (#62065, #62115).

`GET /api/v1/auth/provider-accounts`를 읽는 앱은 `runtimes`의 `model`이 `null`인지로
쓸 수 있는지를 판단하면 안 됩니다. 이제 `model`은 `null`이 되지 않고, `effort`,
`thinking`, `unread`도 늘 있습니다. 쓸 수 있으면 `unread`가 `null`이고, 쓸 수 없으면 그
이유입니다 (#62115). 이유 가운데 `model_not_bound`, `runtime_not_bound`, `key_missing`,
`key_unreadable`은 없어집니다 (#62065).

#### masc 밖의 감시 도구

상태 점검, 알림, 모니터링 도구가 없어지는 주소를 부르는지 확인합니다. 아래 여덟
주소는 0.89.0에서 404를 돌려줍니다 (#62051).

- `/api/v1/gate/health`
- `/api/v1/gate/status`
- `/api/v1/gate/connectors`
- `/api/v1/gate/connector/names`
- `/api/v1/gate/events`
- `/api/v1/gate/keeper-status`
- `/api/v1/gate/keeper-sandbox-status`
- `/api/v1/gate/keeper-kata-name`

도구의 설정이나 스크립트가 있는 폴더를 `WATCHERS`에 넣고 찾습니다. 웹 화면에서만
설정하는 도구는 그 화면에서 직접 봅니다.

```sh
# [찾기-0]
WATCHERS=/path/to/monitoring-config
grep -rnE '/api/v1/gate/(health|status|connectors|connector/names|events|keeper-status|keeper-sandbox-status|keeper-kata-name)([^a-zA-Z/-]|$)' \
  "$WATCHERS"
```

- 서버가 살아 있는지만 보던 것이면 `/health/live`나 `/health/ready`로 바꿉니다. 두
  주소는 0.88.0에도 있으므로 지금 바꿔도 됩니다.
- 채널별 요청 수(`status`와 `events`에 있던 숫자)는 대신할 것이 없습니다.
- 다음을 읽는 도구도 고칩니다 (#62094).
  - `/health` 본문에서 `overall_status`, `operator_action_required`,
    `operator_action_reasons`, `operator_actions`가 없어집니다. `/health?full=1`에서
    읽습니다.
  - `/health?full=1`에서 `full_health_snapshot`이 없어집니다. 물을 때마다 새로 잽니다.
  - 지표 `masc_full_health_refresh_critical_total`이 없어집니다. 이 지표로 만든 알림은
    더는 울리지 않습니다.
  - `/api/v1/stream/fleet`은 Keeper 이름을 보내지 않습니다. 수, 상태, 운영자가 할 일이
    있는지만 보내고 `schema`는 3입니다.
- `/api/v1/gate/connector/status`는 남지만 응답에서 `capabilities`가 빠집니다
  (#62051).
- `/api/v1/runtime/alerts`를 읽어 알리는 도구에는 새 알림 종류
  `outside_mac_login`을 더합니다. [알림 안내](runtime-alerts.md)에 고친 예가
  있습니다 (#62107).
- OpenTelemetry로 모델과 토큰을 보는 화면은 `invoke_agent` span 대신
  `gen_ai.client.inference.operation.details` 이벤트를 읽습니다 (#61647).
  `agent_core_telemetry_sample`의 시간과 재시도 횟수는 비어 있을 수 있습니다
  (#61652).
- 직접 만든 스크립트에서 다음 호출을 뺍니다. 모두 없어집니다.
  `POST /api/v1/keepers/<이름>/fusion`(#61853),
  `GET /api/v1/runtime/sessions/official-client`와
  `POST /api/v1/runtime/sessions/official-client/resolve`(#61981).

#### 네트워크 드라이브나 공유 폴더에 둔 `.masc`

`.masc`나 그 안의 링크가 가리키는 폴더가 네트워크 드라이브(NFS, SMB)나 가상 머신의
공유 폴더에 있으면 확인합니다. 이 컴퓨터의 디스크에 있으면 건너뜁니다. 0.89.0은 메시지를
저장할 때 「같은 이름이 있으면 덮어쓰지 않는 이름 바꾸기」를 쓰고, 이것이 안 되는 곳에서는
저장이 오류로 끝납니다. 파일 잠금도 되어야 합니다 (#61616, #61618, #61801).

이 블록은 폴더 안에 `masc-fs-check-`로 시작하는 임시 폴더를 만들었다가 지웁니다. 다른
파일은 건드리지 않습니다. 링크가 가리키는 폴더는 `CHECK`를 그 경로로 바꿔 한 번 더
실행합니다.

```sh
# [찾기-4]
CHECK="$M"
python3 - "$CHECK" <<'PY'
import ctypes, errno, fcntl, os, shutil, struct, sys, tempfile

libc = ctypes.CDLL(None, use_errno=True)


def rename_new(old, new):
    old, new = os.fsencode(old), os.fsencode(new)
    if sys.platform == "darwin":
        failed = libc.renamex_np(old, new, 4)
    else:
        failed = libc.renameat2(-100, old, -100, new, 1)
    return ctypes.get_errno() if failed else 0


def lock_record(f):
    if sys.platform != "darwin":
        fcntl.fcntl(f, 37, struct.pack("hhqqi4x", fcntl.F_WRLCK, 0, 0, 0, 0))


if not sys.argv[1]:
    sys.exit("확인하지 못했습니다: CHECK가 비어 있습니다. [준비-1]부터 실행하세요")
top = tempfile.mkdtemp(prefix="masc-fs-check-", dir=sys.argv[1])
try:
    one, two, new = (os.path.join(top, name) for name in ("one", "two", "new"))
    for path in (one, two):
        with open(path, "w") as f:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with open(path, "w") as f:
            lock_record(f)
    inode = os.stat(one).st_ino
    taken = rename_new(one, two)
    if taken == 0:
        sys.exit("쓸 수 없습니다: 덮어쓰지 않는 이름 바꾸기 (덮어썼습니다)")
    free = rename_new(one, new)
    if taken != errno.EEXIST or free:
        sys.exit("쓸 수 없습니다: 덮어쓰지 않는 이름 바꾸기 (%s)" % os.strerror(free or taken))
    if os.stat(new).st_ino != inode:
        sys.exit("쓸 수 없습니다: 이름을 바꾸면 파일 번호가 달라집니다")
    print("쓸 수 있습니다:", sys.argv[1])
    if sys.platform == "darwin":
        print("저장 잠금은 확인하지 못했습니다 (macOS)")
except OSError as error:
    sys.exit("쓸 수 없습니다: %s" % error)
finally:
    shutil.rmtree(top)
PY
```

`쓸 수 있습니다`가 나오면 넘어갑니다. macOS에서는 이 블록이 서버가 저장할 때 쓰는 잠금을
확인하지 못합니다. 그 잠금이 안 되는 곳이면 0.89.0의 저장이 오류로 끝나니, 되도록 이
컴퓨터의 디스크로 옮긴 뒤 올립니다. `쓸 수 없습니다`가 나오면 `.masc`나 그 폴더를 이
컴퓨터의 디스크로 옮길 수 있을 때만 올립니다. 그럴 수 없으면 0.88.0에 머뭅니다. 다른
오류가 나오면 확인하지 못한 것이니, 되는 것으로 보지 않습니다.

#### 같은 경로에서 디스크 바꾸기

[찾기-4]를 통과했으면 1-1로 갑니다. 옮겨야 하면 0.88.0을 쓰는 동안 이 절을 먼저 끝냅니다.
작업 공간은 그 자리에 두고 `.masc`의 내용만 이 컴퓨터의 디스크로 옮깁니다.

1. `.masc`가 링크이면 [준비-볼륨]을 확인합니다. 그다음 [멈추기-1]로 서버를 멈춥니다.
2. 내용을 새 폴더로 복사합니다. `NEW`는 이 컴퓨터의 디스크에 있고 아직 없는 경로입니다.

   ```sh
   # [옮기기-1]
   NEW=/path/on/this/computer/masc-data
   if [ -e "$M.before-move" ] || [ -L "$M.before-move" ]; then
     echo "이미 있습니다: $M.before-move"
   else
     (umask 077 && mkdir "$NEW") && cp -Rp "$M/." "$NEW/" &&
     mv "$M" "$M.before-move" && mkdir -m 700 "$M" && echo '복사했습니다'
   fi
   ```

   `복사했습니다`가 나와야 합니다. 원래 것은 `.masc.before-move`로 남습니다. 복사하다
   멈췄으면 `.masc`는 그대로이니 `NEW`를 새 경로로 바꿔 다시 실행합니다. 「이미
   있습니다」가 나오는데 `.masc`가 없으면 복사를 마친 뒤에 멈춘 것입니다. `NEW`는 그대로
   두고 `mkdir -m 700 "$M"`을 실행한 뒤 3번으로 갑니다.

   `.masc` 자체가 마운트 지점이면 이름을 바꿀 수 없어 `mv`에서 멈춥니다. `mv`의 오류만
   나왔다면 복사는 끝난 것입니다. `NEW`는 그대로 두고 원래 마운트를 푼 뒤 3번으로 갑니다.
   원래 마운트가 `/etc/fstab` 같은 곳에 적혀 있으면, 컴퓨터를 다시 켤 때 돌아오지 않게 그
   설정도 끕니다.
3. 빈 `.masc`에 새 폴더를 마운트합니다. Linux에서는 `sudo mount --bind "$NEW" "$M"`입니다.
   컴퓨터를 다시 켜도 서버보다 먼저 마운트되게 해 둡니다. 작업 공간이 이미 이 컴퓨터의
   디스크에 있고 `.masc`만 링크였다면 마운트하지 않고 `rmdir "$M" && mv "$NEW" "$M"`으로
   제자리에 둡니다. 링크로 잇지는 않습니다. 0.89.0으로 올릴 수 없습니다.
4. [찾기-4]를 다시 실행하고, **0.88.0을 켜서 시작하는지 봅니다.** 시작하면 1-1로 갑니다.
   그때부터 `.masc.before-move`는 옛 기록이므로 다시 쓰지 않습니다. 시작하지 않으면
   서버를 멈추고 아래처럼 되돌린 뒤 0.88.0에 머뭅니다. 3번에서 새 폴더를 자동으로
   마운트하게 했다면 그 설정부터 지웁니다. 남겨 두면 컴퓨터를 다시 켤 때 옛 복사본이
   `.masc`를 가립니다.
   - `.masc`가 원래 마운트 지점이었다면 새 마운트를 풀고 원래 것을 다시 마운트합니다.
     꺼 둔 마운트 설정도 되돌립니다. `.masc.before-move`가 없으니 아래 두 명령은 실행하지
     않습니다.
   - 원래 링크나 폴더였고 새로 마운트했다면 마운트를 풀고
     `rmdir "$M" && mv "$M.before-move" "$M"`을 실행합니다.
   - 마운트하지 않고 제자리에 뒀다면 `mv "$M" "$NEW" && mv "$M.before-move" "$M"`을
     실행합니다. 복사본은 `NEW`로 돌아갑니다.

같은 경로에 복사본을 놓으면 0.88.0이 시작하는 것은 확인했습니다. 마운트한 상태로는
시험하지 못했으니 4번을 건너뛰지 마세요.

### 1-1. 새로 시작하지 않을 일

지금부터 멈출 때까지 다음을 새로 시작하지 않습니다. 이미 도는 것은 끝나기를
기다립니다.

| 일 | 기다리지 않고 멈추면 잃는 것 |
|---|---|
| Keeper가 직접 시작한 Fusion(`masc_fusion`) | 전달되지 않은 답은 그 Keeper에게 영영 가지 않습니다 (#61855) |
| 격리 Docker 작업(`keeper_job_start`) | 결과를 읽을 도구와 기록이 없어집니다 (#61953) |
| 백그라운드 `Execute` | 결과가 전달되지 않을 수 있습니다. 명령이 무엇을 했는지 직접 확인해야 합니다 (#62079) |
| Slack 요청과 승인 대기 | 등록 정보가 없는 옛 요청은 답을 보내지 못합니다. 새로 요청해야 합니다 (#61720) |
| 옛 Slack 손님 메시지 | 받은 상자에 남은 메시지는 답을 받지 못합니다 (#61491) |

Slack을 쓴다면 계정 서버의 첫 설정도 지금 끝냅니다. 계정을 확인할 수 없으면
Slack 요청이 턴을 열지 못합니다
([계정 서버 설정](account-server-setup.md), #61424). `slack_apps`는 옛 서버가
시작하지 못하는 설정이므로 **아직 넣지 않습니다.** 5단계에서 넣습니다.

### 1-2. 새 도구로 미리 보기

```sh
# [미리보기-1]
"$NEW" validate-stores --base-path "$BASE"
```

- 저장소마다 **첫 번째** 거절 하나만 보여 줍니다. 전체 목록은 1-3에서 찾습니다.
- `refused`가 0이 아닌 저장소는 이 문서의 2단계에서 고칩니다. 2단계에 없는
  저장소가 나오면 멈추지 말고
  [저장 상태 거절 해결](DURABLE-STORE-HARD-CUT.md)을 먼저 봅니다.
- `lane-addon` 저장소의 `fresh state:` 줄은 2-9에서 지울 폴더입니다. 적어 두세요.
  Fusion을 근거로 든 Task 검토나 Goal 검토가 남아 있으면 나옵니다 (#61851).
- `unclassified`는 거절이 아닙니다. 특히 `fusion` 폴더는 지우지 않습니다 (#61856).

### 1-3. 고칠 파일 찾기

출력이 있는 항목만 해당합니다. 2-7은 글 수라서 `0`이면 해당하지 않습니다. 이 명령은
링크로 연결된 폴더의 안까지 찾습니다. 권한 오류나 읽기 오류가 나오면 먼저 해결하고
다시 실행하세요. 오류가 난 목록은 빠진 것이 있을 수 있습니다.

```sh
# [찾기-1]
echo '== 2-2 이벤트 큐'
find -L "$M/keepers" -maxdepth 2 -type f \( -name event-queue-v19.json \
  -o -name event-queue-transitions-v13.jsonl \) \
  -exec grep -lE '"(fusion_completed|owned_job_completed)"' {} +
echo '== 2-3 reaction ledger'
find -L "$M/keepers" -maxdepth 5 -type f -path '*/reaction-ledger/v10/*' \
  -exec grep -lE '"(fusion_completed|owned_job_completed)"' {} +
echo '== 2-5 턴 로그'
find -L "$M/keepers" -maxdepth 2 -type f -name turns.jsonl \
  -exec grep -lE '"kind":"(fusion|owned_job)"' {} +
echo '== 2-6 Keeper 대화'
find -L "$M/keeper_chat" -type f -name '*.jsonl' \
  -exec grep -lF '"kind":"fusion_run"' {} +
echo '== 2-7 Board 글'
grep -cF '"fusion_run_id"' "$M/board_posts.jsonl"
echo '== 2-8 Goal'
grep -lF '"fusion:' "$M"/goal*.json*
echo '== 1-4 Task 검토'
find -L "$M/verifications" -type f -exec grep -lF '"fusion:' {} +
echo '== 2-10 공식 클라이언트 세션'
find -L "$M/keepers" -type f \( -path '*/official-client-runtime/session.json' \
  -o -path '*/official-client-runtime/runtimes/*.json' \) \
  -exec grep -lE '"(retry_previous|retryable_turn_failed)"' {} +
echo '== 2-11 Patchbay Fusion 결과'
find -L "$M/fusion/evidence" -type f -exec grep -lF '"Judge_failed"' {} +
echo '== 2-12 Lane 선언 소유 기록'
find -L "$M/lane-addons/declaration-owners" -type f -size +0
echo '== 1-1 옛 Slack 손님 받은 상자'
find -L "$M/keepers" -maxdepth 4 -type f -path '*/slack-guests/*'
```

없는 폴더나 파일에 대한 `No such file or directory`는 그 기능을 쓴 적이 없다는
뜻이라 괜찮습니다.

### 1-4. 옛 서버가 끝내야 하는 일

옛 서버만 할 수 있는 일입니다. 멈춘 뒤에는 되돌릴 수 없습니다.

1. **이벤트 큐 비우기.** 「2-2」에 나온 Keeper가 큐에 있는 턴을 모두 가져가게
   합니다. 쉬게 해 둔 Keeper는 다시 켭니다. 운영자가 취소하거나 넘긴 행은 큐
   파일에서 없어지지 않으므로, 비우고 싶다고 취소하지 마세요 (#61858).
2. **Memory가 턴 로그를 끝까지 읽기.** 「2-5」에 나온 Keeper의 **이름이 모두**
   `unread=false`로 나올 때까지 기다립니다 (#61859, #61953). 로그인이 필요한 서버라면
   인증 헤더를 더합니다.

   ```sh
   # [기다리기-1]
   curl -fsS "$SERVER/health?full=1" |
     jq -r '"상태=\(.full_health_snapshot.status) 도는 Keeper=\(.keeper_fibers)",
       (.librarian.keepers[]? |
         "\(.keeper) unread=\(.row.unread) state=\(.row.state) stop=\(.row.stop)")'
   ```

   - 첫 줄이 `상태=ready`여야 지금 값입니다. 다른 값이면 잠시 뒤 다시 실행합니다.
     `도는 Keeper`의 수는 적어 둡니다. 5-1에서 비교합니다.
   - **출력이 비었거나 「2-5」의 이름이 빠졌으면 통과가 아닙니다.** 주소와 인증을 보고, 그
     Keeper가 켜져 있는지 봅니다.
   - `unread=null`도 통과가 아닙니다. `state=booting`이면 기다리고, `retired`면 그
     Keeper를 다시 켭니다. `stopped`면 멈춘 것이고 이유는 `stop`에 있습니다.
     대시보드에서 그 Keeper의 「메모리 복구」로 풉니다.
   - **통과하지 못하면 서버를 멈추지 않습니다.** 풀 수 없으면 0.88.0에 머물거나, 그
     Keeper의 읽지 않은 턴이 Memory에 남지 않는 것을 알고 진행합니다.
3. **Task와 Goal 검토 끝내기.** 「Task 검토」에 나온 요청 가운데 판정을 기다리는
   것은 검토가 끝나기를 기다리거나, 운영자가 승인하거나 반려합니다. 이미 끝난
   요청도 목록에 나오며 그것은 그대로 둡니다. 이 폴더의 파일은 고치지 않습니다
   (#61851).
4. **Goal 측정값 내려쓰기.** 「2-8」에 `goals.json`이 있으면 옛 서버가 아직 다른
   파일로 옮기지 않은 측정값입니다. 옛 서버가 스스로 옮기므로 `goals.json`이
   목록에서 빠질 때까지 기다립니다 (#61851).
5. **Patchbay Fusion 결과 보내기.** 「2-11」에 나온 파일마다 같은 64자리 16진수
   이름의 영수증이 `emitted`여야 합니다. `terminal_pending_emit`이면 옛 서버가
   1분마다 다시 보내며 막힌 이유를 로그에 남깁니다. 그 뒤에 연결된 Fusion과 외부
   웹훅도 끝나야 합니다 (#61856).

   ```sh
   # [기다리기-2]
   find -L "$M/fusion/evidence" -type f -exec grep -lF '"Judge_failed"' {} + |
   while IFS= read -r f; do
     r="$M/patchbay/fusion-receipts/$(basename "$f")"
     printf '%s %s\n' "$(jq -r '.phase.state' "$r")" "$r"
   done
   ```

### 1-5. 멈추기 직전

[찾기-1], [찾기-2], [기다리기-1], [기다리기-2]를 **한 번 더** 실행합니다. 앞서 본
뒤에 새로 생긴 것이 있을 수 있습니다. Fusion 결과로 시작한 턴이 도는 동안에는 멈추지 않습니다
(#61859). 목록을 저장해 두면 2단계에서 그대로 씁니다.

## 2. 멈추고 백업한 뒤 기록 고치기

**서버: 멈춤.** 1-3에서 출력이 있던 항목만 합니다. 순서는 지켜 주세요. 큐가
거절되는 동안에는 검사가 그 Keeper의 reaction ledger를 읽지 못합니다 (#61858).

백업한 뒤에 그만두고 싶으면 어느 단계에 있든
[되돌아가야 한다면](#되돌아가야-한다면)을 따릅니다. 기록을 이미 고쳤으므로 0.88.0을
그냥 다시 켜지 않습니다.

### 2-1. 멈추고 백업하기

```sh
# [멈추기-1]
masc stop --base-path "$BASE"
```

0으로 끝나야 이 작업 공간을 잡고 있는 서버가 없다는 뜻입니다. 1이면 마지막 줄에
나온 프로세스를 먼저 확인합니다. 같은 작업 공간을 쓰는 다른 MASC 프로세스도 모두
멈춥니다 (#61788).

**백업하기 전에, `keepers`나 그 바로 아래에 링크가 있으면 실제 폴더로 바꿉니다.** 서버는
이 링크를 따라가지만 `validate-stores`는 거절합니다. 그대로 두면 4단계를 통과할 수 없고,
그 안의 다른 거절도 보이지 않습니다. 링크가 가리키던 원래 폴더는 지우지 않습니다.
되돌아가도 링크가 아니라 보통 폴더로 남습니다. 복사할 여유가 없으면 링크 대신 그 자리에
볼륨을 마운트합니다. `.masc` 자체가 링크이면 아래 명령을 실행하기 전에 지금 실제 폴더로
바꾸거나 마운트합니다.

```sh
# [고치기-링크]
real_copy() {
  new="$1.masc-copy"
  old="$1.masc-link"
  if [ -L "$old" ]; then
    if [ -e "$1" ]; then rm "$old" && echo "$1"; else mv "$old" "$1"; fi
  fi
  [ -L "$1" ] || return 0
  rm -rf "$new"
  if [ -d "$1" ]; then mkdir "$new" && cp -Rp "$1/." "$new/"; else cp -p "$1" "$new"; fi &&
  mv "$1" "$old" && mv "$new" "$1" && rm "$old" && echo "$1"
}
real_copy "$M/keepers"
find "$M/keepers" -mindepth 1 -maxdepth 1 -type l |
  while IFS= read -r p; do real_copy "${p%.masc-link}"; done
echo '== 남은 링크'
find "$M/keepers" -maxdepth 1 -type l
```

「남은 링크」 아래에 아무것도 나오지 않아야 합니다. 링크나 오류가 나오거나 중간에
끊겼으면, 오류를 풀고 이 블록을 **다시 실행합니다.** 복사에 실패한 링크는 그대로 남아
있고, 바꾸다가 끊긴 링크는 이름 끝에 `.masc-link`가 붙어 있습니다. 다시 실행하면 이어서
끝냅니다.

백업은 두 부분입니다. 먼저 `.masc`의 안을 담습니다. `.masc`가 다른 디스크로 가는
링크여도 그 안을 담습니다.

```sh
# [백업-1]
BACKUP="$BASE/masc-0.88.0-backup.tar"
R="$(cd "$M" && pwd -P)" &&
(umask 077 && tar -C "$R" -cf "$BACKUP" . && tar -tf "$BACKUP" > "$BACKUP.list") &&
ls -l "$BACKUP" &&
find "$R/keepers" -mindepth 1 -maxdepth 1 -type d | while IFS= read -r d; do
  k="$(basename "$d")"
  echo "$k 파일=$(find "$d" ! -type d | wc -l) 백업=$(grep -c "^\./keepers/$k/.*[^/]\$" "$BACKUP.list")"
done
```

Keeper마다 두 숫자가 같아야 합니다. 디스크 여유가 모자라면 `BACKUP`을 다른 디스크로
바꿉니다.

`tar`는 링크만 담고 링크가 가리키는 내용은 담지 않습니다. `.masc` 밖을 가리키는 링크와
끊어진 링크가 있는지 찾습니다.

```sh
# [백업-2]
LINKED="${BACKUP%.tar}-linked.txt"
python3 - "$R" > "$LINKED" <<'PY'
import os, sys

root = os.path.realpath(sys.argv[1])
todo, kept = [root], []


def inside(path, top):
    return path == top or path.startswith(top.rstrip("/") + "/")


while todo:
    for here, dirs, files in os.walk(todo.pop()):
        if here == root:
            dirs[:] = [name for name in dirs if name != "playground"]
        for name in dirs + files:
            link = os.path.join(here, name)
            target = os.path.realpath(link)
            if not os.path.islink(link) or (inside(target, root) and os.path.exists(target)):
                continue
            said = f"{link} -> {target}"
            if inside(root, target) or not (os.path.isdir(target) or os.path.isfile(target)):
                print("담지 않음:", said, file=sys.stderr)
                continue
            print(said, file=sys.stderr)
            if not any(inside(target, top) for top in kept):
                kept = [top for top in kept if not inside(top, target)] + [target]
                todo.append(target)
for target in kept:
    print(target)
PY
cat "$LINKED"
```

아무것도 나오지 않으면 그런 링크가 없는 것이니 [백업-3]은 건너뜁니다. 나왔으면 다음을
봅니다.

- `->`가 있는 줄은 찾은 링크와 그것이 가리키는 곳입니다.
- `담지 않음`은 끊어진 링크이거나 이 작업 공간을 담은 폴더를 가리키는 링크입니다. 그 안에
  기록이 있어야 한다면 먼저 고치고 [백업-1]부터 다시 합니다.
- [고치기-링크]로 옮긴 폴더 안의 **상대 링크**는 옮기면서 끊어질 수 있습니다. 원래
  폴더에서 그 링크가 가리키던 곳을 찾아 `ln -sfn <절대 경로> <링크>`로 다시 만듭니다.
- 마지막에 나온 경로가 백업할 목록입니다. masc의 기록이나 설정이 아닌 것은 `$LINKED`
  파일에서 줄을 지웁니다. 되돌릴 때 그 내용이 통째로 옛것으로 바뀝니다.
- Keeper의 작업 폴더인 `playground` 안의 링크는 보지 않습니다.

```sh
# [백업-3]
if [ -s "$LINKED" ]; then
  (umask 077 && sed 's#^/##' "$LINKED" | tar -C / -cf "${BACKUP%.tar}-linked.tar" -T -) &&
  tar -tf "${BACKUP%.tar}-linked.tar" | grep -c '[^/]$'
fi
```

나온 숫자는 백업된 파일 수입니다. 0이거나 오류가 있으면 진행하지 않습니다.

`.masc` 밖에 있는 계정 저장소도 **지금 함께** 복사합니다. 계정 서버를 따로 설정하지
않았어도 서버를 처음 켤 때 생깁니다. 서버를 켜는 사용자로 실행합니다.

```sh
# [백업-4]
python3 - "$BASE" "${BACKUP%.tar}-accounts.jsonl" <<'PY'
import hashlib, json, os, sys

base, copy = os.path.realpath(sys.argv[1]), sys.argv[2]
if not os.path.exists(os.path.join(base, ".masc/auth/authz.jsonl")):
    sys.exit("계정 기록이 없습니다: 복사할 것이 없습니다")
home = os.environ.get("XDG_CONFIG_HOME", "")
home = home if os.path.isabs(home) else os.path.expanduser("~/.config")
name = "authz-install-%s.json" % hashlib.sha256(os.fsencode(base)).hexdigest()[:16]
record = os.path.join(home, "masc", name)


def save(path, data):
    with open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:
        f.write(data)


try:
    with open(record, "rb") as f:
        found = f.read()
    store = json.loads(found)["external_store"]
    with open(store, "rb") as f:
        save(copy, f.read())
    save(copy + ".record", found)
    save(copy + ".paths", os.fsencode("%s\n%s\n" % (store, record)))
except (OSError, ValueError, KeyError) as error:
    sys.exit("복사하지 못했습니다: %s" % error)
print("복사했습니다: %s" % store)
PY
```

`복사했습니다`가 나와야 합니다. 「계정 기록이 없습니다」가 나오면 넘어갑니다. 「복사하지
못했습니다」가 나오면 서버를 켜는 사용자와 `XDG_CONFIG_HOME`이 맞는지 보고 다시
실행합니다.

[백업-1]과 [백업-4]는 전에 만든 백업을 덮어씁니다. 아래에서 기록을 고쳤거나 0.89.0을 켰다면,
되돌리기를 끝내기 전에는 다시 실행하지 않습니다. 0.88.0의 백업이 없어집니다.

백업에는 자격 증명이 들어 있습니다. 공유 폴더에 두지 마세요. 되돌아가려면 이 백업들이
모두 있어야 하고, 백업한 때와 같은 경로와 같은 사용자여야 합니다.

아래 고치기 명령은 이 함수를 씁니다. 새 내용이 다 써진 뒤에만 원본을 바꾸고, 원본이
링크면 링크는 두고 가리키는 파일을 바꿉니다.

```sh
# [준비-3]
masc_replace() {
  python3 -c 'import os, shutil, sys
new, old = sys.argv[1], os.path.realpath(sys.argv[2])
shutil.copyfile(new, old + ".masc-new")
shutil.copymode(old, old + ".masc-new")
os.replace(old + ".masc-new", old)' "$1" "$2"
}
```

### 2-2. 이벤트 큐

**잃는 것:** 그 Keeper의 큐에서 기다리던 모든 이벤트입니다.

새 서버는 이런 큐가 하나라도 있으면 시작하지 않습니다. 두 파일을 **함께** 옮깁니다.
한쪽만 옮기면 다시 재생되는 내용이 달라집니다. `KEEPER`를 1-3에 나온 이름으로 바꿔
Keeper마다 한 번씩 실행합니다. 옮긴 파일 이름이 출력되지 않으면 이름을 다시
확인하세요 (#61858, #61953).

```sh
# [고치기-큐]
KEEPER=keeper-name
ASIDE="$BASE/masc-0.88.0-aside/$KEEPER"
[ -d "$M/keepers/$KEEPER" ] && (umask 077 && mkdir -p "$ASIDE") &&
for f in event-queue-v19.json event-queue-transitions-v13.jsonl; do
  if [ -e "$M/keepers/$KEEPER/$f" ]; then mv -v "$M/keepers/$KEEPER/$f" "$ASIDE/"; fi
done
```

### 2-3. Reaction ledger

**잃는 것:** Fusion 결과와 격리 작업 결과를 이미 받았다는 기록입니다. 두 기능 모두
없어졌으므로 다시 전달될 일은 없습니다. 큐 처리 영수증 한 줄에는 함께 처리한 다른
이벤트도 들어 있을 수 있고, 그 이벤트의 처리 기록도 같이 없어집니다.

고치지 않아도 서버는 시작하지만, 그 Keeper에게 새 Discord·Slack 메시지, 작업 결과,
위임 답이 들어가지 않습니다. 해당하는 줄만 지웁니다 (#61858, #61953).

```sh
# [고치기-ledger]
find -L "$M/keepers" -maxdepth 5 -type f -path '*/reaction-ledger/v10/*' \
  -exec grep -lE '"(fusion_completed|owned_job_completed)"' {} + |
while IFS= read -r f; do
  grep -vE '"(fusion_completed|owned_job_completed)"' "$f" > "$f.new"
  if [ $? -le 1 ] && masc_replace "$f.new" "$f"; then echo "$f"
  else echo "실패, 원본 그대로: $f" >&2; fi
  rm -f "$f.new"
done
```

### 2-4. 쉬던 일의 처리 영수증

**잃는 것:** 그 작업 ID의 처리 결과입니다. 같은 요청을 다시 보내도 예전 결과가
나오지 않습니다.

검사가 `paused-work disposition receipts`를 거절하면 이름이 나온 파일을 지웁니다.
`$M/paused-work-dispositions-v9/` 아래에 있습니다. 한 번에 하나만 보여 주므로
[미리보기-1]을 다시 실행해 0이 될 때까지 되풀이합니다 (#61858, #61953).

### 2-5. 턴 로그

**잃는 것:** 그 Keeper의 지난 턴 기록 전부와 활동 요약에 쓰던 행입니다. Memory가
읽지 않은 턴은 Memory에도 남지 않습니다. Memory가 다 읽었더라도, Agent Core가 아직
넘겨받지 않은 공식 클라이언트 턴은 이어지지 않습니다.

**줄 하나만 지우거나 고치면 안 됩니다.** 이 파일의 위치는 바이트로 기록됩니다. 해당
Keeper의 파일을 **통째로** 옮깁니다. Fusion 턴(#61859)과 격리 작업 턴(#61953)을
한 번에 처리합니다.

```sh
# [고치기-턴로그]
(umask 077 && mkdir -p "$BASE/masc-0.88.0-aside")
find -L "$M/keepers" -maxdepth 2 -type f -name turns.jsonl \
  -exec grep -lE '"kind":"(fusion|owned_job)"' {} + |
while IFS= read -r f; do
  [ -e "$f" ] || continue
  k="$(basename "$(dirname "$f")")"
  (umask 077 && mkdir -p "$BASE/masc-0.88.0-aside/$k")
  mv "$f" "$BASE/masc-0.88.0-aside/$k/turns.jsonl" && echo "$k"
done | tee -a "$BASE/masc-0.88.0-aside/turn-log-keepers.txt"
```

옮긴 Keeper의 이름이 나옵니다. 5-2에서 `turn-log-keepers.txt`에 모인 목록을 씁니다.

### 2-6. Keeper 대화

**잃는 것:** 「Fusion이 쓴 글」이라는 표시입니다. 글은 남고 Keeper가 쓴 말로
읽힙니다.

고치지 않으면 그 Keeper의 새 질문과 답이 저장되지 않습니다. 행에서 `delivery_key`와
`transcript_slot`을 함께 빼고, 줄 길이를 공백으로 **원래 바이트 수에 맞춥니다.** 턴
로그가 이 파일을 바이트 위치로 가리키기 때문입니다 (#61859). 손으로 고치지 말고
아래 스크립트를 쓰세요. 지우는 필드 말고는 원래 바이트를 그대로 둡니다. 이 스크립트는
2-7에서도 씁니다.

```sh
# [스크립트-1]
cat > "$TOOLS/drop_fields.py" <<'PY'
"""usage: drop_fields.py chat|board FILE  (server stopped, backup taken)"""
import json, os, re, sys

decoder = json.JSONDecoder()
WS = re.compile(r"[ \t\r]*")


def members(text):
    """Top-level members of one JSON object as (name, raw value, raw text)."""
    at, out = WS.match(text, 0).end(), []
    assert text[at] == "{", "not an object"
    at = WS.match(text, at + 1).end()
    while text[at] != "}":
        start = at
        name, at = decoder.raw_decode(text, at)
        at = WS.match(text, at).end()
        assert text[at] == ":", "no colon"
        at = WS.match(text, at + 1).end()
        value_at = at
        _, at = decoder.raw_decode(text, at)
        out.append((name, text[value_at:at], text[start:at]))
        at = WS.match(text, at).end()
        if text[at] == ",":
            at = WS.match(text, at + 1).end()
    return out


def without(rows, names):
    return "{" + ",".join(raw for name, _, raw in rows if name not in names) + "}"


def chat(line):
    if '"kind":"fusion_run"' not in line:
        return line
    rows = members(line)
    key = [value for name, value, _ in rows if name == "delivery_key"]
    if not key or json.loads(key[0]).get("kind") != "fusion_run":
        return line
    new = without(rows, {"delivery_key", "transcript_slot"})
    return new + " " * (len(line.encode()) - len(new.encode()))


def board(line):
    if '"fusion_run_id"' not in line:
        return line
    out = []
    for name, value, raw in members(line):
        if name == "origin":
            inner = without(members(value), {"fusion_run_id", "fusion_producer"})
            if inner == "{}":
                continue
            raw = '"origin":' + inner
        out.append(raw)
    return "{" + ",".join(out) + "}"


edit, path = {"chat": chat, "board": board}[sys.argv[1]], os.path.realpath(sys.argv[2])
with open(path, encoding="utf-8", newline="") as f:
    old = f.read().split("\n")
new = [edit(line) for line in old]
with open(path + ".new", "w", encoding="utf-8", newline="") as f:
    f.write("\n".join(new))
    f.flush()
    os.fsync(f.fileno())
os.chmod(path + ".new", os.stat(path).st_mode & 0o7777)
os.replace(path + ".new", path)
print(f"{path}: {sum(a != b for a, b in zip(old, new))} row(s) changed")
PY
```

```sh
# [고치기-대화]
find -L "$M/keeper_chat" -type f -name '*.jsonl' \
  -exec grep -lF '"kind":"fusion_run"' {} + |
while IFS= read -r f; do python3 "$TOOLS/drop_fields.py" chat "$f"; done
```

Keeper가 다음 턴에 그 글을 보지 않게 하려면 `content`도 비워야 합니다. 이때도 줄의
바이트 수는 그대로여야 합니다. 빈 행은 화면에서 빠지고, 읽을 때마다 로그에 남습니다.

### 2-7. Board 글

**잃는 것:** 글이 어느 Fusion 실행에서 나왔는지에 대한 연결입니다. 글의 ID, 본문,
댓글은 남습니다.

고치지 않으면 Board에 글을 쓸 수 없고, 댓글과 함께 열리지 않으며, Keeper가 새 Board
소식을 받지 못합니다 (#61860). 1단계에서 본 줄 번호는 쓰지 마세요. 도는 서버가 다른
순서로 다시 씁니다.

```sh
# [고치기-board]
python3 "$TOOLS/drop_fields.py" board "$M/board_posts.jsonl"
```

### 2-8. Goal

**잃는 것:** Fusion 실행을 근거로 든 제출 증거와 측정값입니다. 다른 증거와 Goal은
남습니다.

**`validate-stores`는 이 파일들을 읽지 않습니다.** 통과해도 고쳐졌다는 뜻이 아닙니다.
한 곳이라도 남으면 어떤 Goal도 완료 요청, 판정, 측정을 받지 못합니다. 원본과
`.last-good`을 **함께** 고칩니다. 파일을 지우면 모든 Goal의 증거를 잃습니다 (#61851).

```sh
# [고치기-goal]
edit_json() {
  for f in "$1" "$1.last-good"; do
    [ -e "$f" ] || continue
    if jq "$2" "$f" > "$f.new" && masc_replace "$f.new" "$f"; then echo "$f"
    else echo "실패, 원본 그대로: $f" >&2; fi
    rm -f "$f.new"
  done
}
edit_json "$M/goal_verifications.json" \
  '.records[].submitted_evidence |= map(select((.reference // "") | startswith("fusion:") | not))'
edit_json "$M/goal_measurements.json" \
  '.measurements |= map(select((.evidence // "") | startswith("fusion:") | not))'
echo '== 남은 Fusion 근거'
find -L "$M" -maxdepth 1 -type f \
  \( -name 'goal_verifications.json*' -o -name 'goal_measurements.json*' \) \
  -exec jq -r '(.records[]?.submitted_evidence[]?.reference, .measurements[]?.evidence)
    | strings | select(startswith("fusion:")) | "\(input_filename): \(.)"' {} +
```

「남은 Fusion 근거」 아래에 아무것도 나오지 않아야 합니다. [찾기-1]의 2-8은 고친 뒤에도
파일 이름을 낼 수 있습니다. 증거에 담긴 옛 Task 내용에 같은 글자가 있을 때이며, 그것은
그대로 둡니다. `goal_events.jsonl`에만 남은 것은 지금
건드리지 않습니다. 5-3에서 다룹니다.

### 2-9. 열려 있던 검토

**잃는 것:** 열려 있던 Task 검토 전부 또는 Goal 검토 전부입니다. 지운 쪽의 검토는
처음부터 다시 시작합니다.

[미리보기-1]의 `lane-addon tool request owners`에 `fresh state:` 줄이 있을 때만, 그
줄에 나온 폴더를 지웁니다 (#61851).

### 2-10. 공식 클라이언트 세션

**잃는 것:** 그 런타임에서 이어 가던 세션입니다. Keeper는 다음 턴에 새 세션을 엽니다.

새 서버는 이런 파일이 하나라도 있으면 시작하지 않습니다 (#61981, #61983).

```sh
# [고치기-세션]
find -L "$M/keepers" -type f \( -path '*/official-client-runtime/session.json' \
  -o -path '*/official-client-runtime/runtimes/*.json' \) \
  -exec grep -lE '"(retry_previous|retryable_turn_failed)"' {} + |
while IFS= read -r f; do if [ -e "$f" ]; then rm "$f" && echo "$f"; fi; done
```

### 2-11. 보내지 못한 Patchbay Fusion 결과

**잃는 것:** 보내지 못한 결론입니다. 새 서버도 보내지 않습니다.

[기다리기-2]에서 `emitted`였던 파일은 그대로 둡니다. `emitted`가 아닌 것만 결과
파일과 영수증을 함께 지웁니다. 두 폴더의 다른 파일은 남깁니다 (#61856).
**`validate-stores`는 이 거절을 알려 주지 않습니다.**

### 2-12. Lane 선언 소유 기록

**잃는 것:** 없습니다. 서버가 필요한 것을 다시 씁니다.

「2-12」에 출력이 있었다면 그 파일을 모두 지웁니다. 남기면 그 선언이 붙지 않습니다 (#61852).
**`validate-stores`는 이 폴더를 읽지 않습니다.**

```sh
# [고치기-선언소유]
find -L "$M/lane-addons/declaration-owners" -type f -exec rm {} +
```

### 2-13. 계정 기록

[찾기-2]가 0이면 건너뜁니다.

**잃는 것:** 모든 계정, 초대, 권한입니다. 되살릴 방법은 2-1의 백업으로 0.88.0에
돌아가는 것뿐입니다.

`$M/auth/authz.jsonl`과 외부 저장소([백업-4]에 나온 경로)를 지우고, 0.89.0을 설치한 뒤 `masc auth
bootstrap`으로 계정을 다시 만들고 사람들을 다시 초대합니다. 일부 행만 지우면 기록이
이어지지 않아 읽히지 않습니다 (#62065).
**`validate-stores`는 이 파일을 읽지 않습니다.**

## 3. 설정 고치기

**서버: 멈춤.** 설정 폴더는 `$M/config`입니다. 여기서는 기록을 잃지 않습니다.

```sh
# [찾기-3]
C="$M/config"
echo '== 3-1 runtime.toml'
grep -nE '^[[:space:]]*(ping_interval_sec|full_health_refresh_timeout_sec|full_health_critical_failure_threshold)[[:space:]]*=|^\[(slack|slack_socket|slack_guests|maintenance)\]' \
  "$C/runtime.toml"
echo '== 3-2 tools.deny'
find -L "$C/keepers" -type f -name '*.toml' -exec grep -nE \
  '"(masc_file_upload|masc_file_delete|masc_agent_fitness|masc_board_profile|masc_board_curation_read|masc_board_curation_submit|masc_fusion|masc_fusion_status|masc_fusion_decision|keeper_job_start|keeper_job_status|keeper_job_result|keeper_job_cancel)"' \
  /dev/null {} +
echo '== 3-3 설치 비밀'
grep -n 'hive_cdn' "$M/install-secrets/refs.toml"; ls "$M/install-secrets/hive_cdn"
echo '== 3-4 Lane 선언'
find -L "$C/lane-addons" -type f -exec grep -n 'fusion_run' /dev/null {} +
echo '== 3-5 손님 패치'
find -L "$C/patches" -type f \
  -exec grep -nE 'guest_message|guest_turn|guest_answer|guest_reply' /dev/null {} +
echo '== 3-6 모델 카탈로그'
printenv AGENT_CORE_MODEL_CATALOG
```

### 먼저 고쳐야 하는 것

| | 어디 | 바꿀 것 | 그대로 두면 |
|---|---|---|---|
| 3-1 | `runtime.toml` | `ping_interval_sec`를 `[slack_socket]`에서 `[slack]`으로 옮깁니다 (#61929) | 서버가 시작하지 않습니다 |
| 3-1 | `runtime.toml` `[maintenance]` | `full_health_refresh_timeout_sec`와 `full_health_critical_failure_threshold`를 지웁니다. 0.88.0 기본 파일에 들어 있던 키입니다 (#62094) | 서버가 시작하지 않습니다 |
| 3-2 | `keepers/<이름>.toml` `[keeper.tools].deny` | 출력에 나온 도구 이름을 뺍니다. 모두 없어진 도구입니다 (#61804, #61853, #61953) | 그 Keeper가 올라오지 않습니다. `remote_ssh` 실행기의 그룹 검사와 운영 Keeper 등록도 거절됩니다 |
| 3-3 | `.masc/install-secrets/` | `refs.toml`의 `hive_cdn` 줄과 `hive_cdn` 파일을 지웁니다. Hive에서 그 CDN 키를 폐기하는 것은 [문제가 없으면](#문제가-없으면)에서 합니다 (#61828) | 설치 비밀 전체를 읽지 못합니다 |
| 3-4 | `lane-addons/` | 켜진 선언의 소스에서 `fusion_run`을 뺍니다. 한 Keeper만 쓰는 켜진 선언에는 `operator_authority = true`가 필요합니다 (#61852) | 그 선언이 붙지 않습니다 |
| 3-5 | `patches/<id>.toml` | 옛 손님 케이블을 `connector_*` 잭으로 바꾸고 두 케이블에 `when = "writer:guest"`를 적습니다. [바꾸는 표](slack-keeper-app.ko.md#연결됐는데-주인이나-손님에게-답하지-않을-때)를 따르세요 (#61507, #61816) | 패치가 거절되고, 새 손님 길도 만들어지지 않습니다 |
| 3-6 | 환경 변수 | `AGENT_CORE_MODEL_CATALOG`는 읽지 않습니다. 내장 카탈로그에 없는 모델은 `runtime.toml`에 선언합니다. 런타임 이름이 아닌 exact-output `slots`도 고칩니다 (#61738) | 그 모델을 쓰지 못합니다 |
| 3-7 | `runtime.toml`, 사람들이 자기 계정으로 모델을 쓸 때 | 내장 카탈로그에 없고 `[models.<id>]`와 `[<provider>.<id>]` 바인딩으로만 적은 모델을 [`[runtime.services.<service>.models."<이름>"]`](../RUNTIME-TOML-REFERENCE.md)으로 옮깁니다 (#62065) | 서버는 시작하지만 그 모델이 사람들의 목록에서 빠지고, 이름으로 요청해도 거절됩니다 |

### 지금 하지 않아도 되는 것

- `[runtime].default`가 모델을 바로 가리켜도 서버는 시작합니다. 다만 `masc setup`,
  `install.sh --provider`, `install.sh --wizard`는
  [`[runtime.orders.<이름>]`](../RUNTIME-TOML-REFERENCE.md)으로 옮길 때까지 모델
  설정에서 멈춥니다 (#61973, #61974). 옮기려면
  [5-6](#5-6-모델-설정-새로-만들기)을 따릅니다.
- 남아 있어도 읽지 않는 것: `[slack_guests]` 표(#61491), `[fusion]`의
  `default_preset`(#61857)과 `staged_judge_group_size`(#61856), `[graphql_hive]`의
  `cdn_*` 키(#61828).

## 4. 모두 통과할 때까지 검사하기

**서버: 멈춤.** 잃는 것이 없습니다.

```sh
# [검사-1]
"$NEW" validate-runtime-config --base-path "$BASE" &&
"$NEW" validate-stores --base-path "$BASE"
```

- 저장소마다 첫 번째 거절만 나오고, 설정 검사도 첫 번째 거절에서 멈춥니다. 고친 뒤
  **0으로 끝날 때까지** 다시 실행합니다. 저장소를 고칠 때는 2단계 순서대로 큐부터
  고칩니다.
- `cannot be inspected safely`나 `has kind symbolic_link`가 나오면 그 경로가 링크인지
  봅니다. `keepers`나 그 바로 아래라면 [고치기-링크]를 다시 실행합니다. `.masc` 안의
  다른 링크라면 [고치기-링크]의 `real_copy`에 그 경로를 넣어 실제 폴더로 바꿉니다.
  `.masc` 자체라면 [준비](#준비)를 봅니다.
- `--accept-store-quarantine`으로 넘어가지 마세요. 시작을 막는 저장소만 옮기고, 대화,
  턴 로그, Board, reaction ledger는 그대로 남습니다.

통과하면 전체 배포 검사도 실행합니다. 작업 공간을 잠그므로 서버가 돌고 있으면
거절합니다.

```sh
# [검사-2]
MASC_DEPLOYMENT_PREFLIGHT_HELPER="$NEW" "$GATE" --base-path "$BASE"
```

두 검사가 통과해도 다음은 **확인되지 않았습니다.** 직접 다시 봅니다.

| 검사가 읽지 않는 것 | 확인할 곳 |
|---|---|
| Goal 증거와 측정값 | [고치기-goal]의 「남은 Fusion 근거」 |
| 판정을 기다리는 Task의 근거 | 1-4의 3번 |
| Patchbay Fusion 결과 | 2-11 |
| Lane 선언 소유 기록 | 2-12 |
| 계정 기록 | [찾기-2] |
| Keeper `tools.deny`, 설치 비밀, Lane 선언, 패치 | [찾기-3]의 3-2부터 3-5까지 |
| 사람들이 쓰는 모델 | 3-7 |
| masc 밖의 앱과 감시 도구 | [설치 전에 운영자가 확인할 것](#설치-전에-운영자가-확인할-것) |

모두 확인했으면 설치합니다. 처음 설치할 때와 같은 `--prefix`와 `--base-path`를
씁니다.

```sh
# [설치-1]
curl -fsSL -o "$TOOLS/install.sh" "$URL/install.sh"
bash "$TOOLS/install.sh" --version "$TAG" --base-path "$BASE" --force --no-wizard
```

Candle 감정 애드온을 쓴다면 서버를 시작하기 전에 `masc-lane-candle-appraiser:0.1.9`
이미지가 있어야 합니다 (#62147).

- 선언에 `package = "candle-appraiser"`라고 적었으면 위 설치가 이미지를 만듭니다. 설치
  끝에 `a carried Add-on package`로 시작하는 경고가 나왔으면 원인을 풀고 방금 설치한
  `masc`로 `masc carried-addon-setup --declared --base-path "$BASE"`를 실행합니다.
  `--prefix`를 줬다면 `PATH`의 `masc`가 옛 버전일 수 있습니다.
- `manifest_path`로 패키지를 지정했으면 그 `lane.toml`의 `image`를 봅니다. `0.1.9`이면
  서버를 시작하기 전에 아래처럼 직접 만듭니다. 다른 버전이면 서버가 그 이미지를 쓰므로
  `0.1.9`를 만들어도 쓰이지 않습니다. 옛 버전이 0.89.0에서 도는지는 확인하지 못했습니다.
  `0.1.9`로 바꾸려면 `manifest_path` 줄을 `package = "candle-appraiser"`로 바꾸고 바로 위의
  `carried-addon-setup`을 실행합니다. 설치 `id`는 바꾸지 않습니다. 바꾸면 빈 상태로
  시작합니다. `0.1.8`보다 옛 버전이면 바꾸기 전에
  [옛 기록을 다루는 방법](EXACT-WORKER-STATE-HARD-CUT.md)을 먼저 봅니다.

  ```sh
  # [설치-2]
  git clone --depth 1 --branch "$TAG" https://github.com/jeong-sik/masc "$TOOLS/masc-src" &&
  docker build -f "$TOOLS/masc-src/addons/candle-appraiser/Dockerfile" \
    -t masc-lane-candle-appraiser:0.1.9 "$TOOLS/masc-src/addons"
  ```

## 5. 시작한 뒤

**서버: 0.89.0이 도는 중.**

### 5-1. 시작 확인

평소 쓰던 방법으로 서버를 시작하고 확인합니다.

```sh
# [확인-1]
masc --version
curl -fsS "$SERVER/health?full=1" |
  jq '{overall_status, overall_status_reasons, operator_action_required,
       operator_action_reasons, keeper_config_schema_status, keeper_config_errors,
       keeper_config_probe_error, keeper_config_unknown_keys, keeper_fibers,
       runtime_startup_degradation}'
```

- `keeper_config_schema_status`가 `ok`여야 합니다. `keeper_config_errors`에 Keeper가
  나오면 3-2를 다시 봅니다. **이 값이 `[]`여도 `keeper_config_probe_error`가 `null`이
  아니면** 설정을 읽지 못한 것이고, `keeper_config_unknown_keys`에 나온 키는 이 버전이
  모르는 키입니다.
- `keeper_fibers`는 도는 Keeper 수입니다. [기다리기-1]에서 적어 둔 수보다 적으면 빠진
  Keeper를 찾습니다. 막 시작했다면 조금 뒤 다시 봅니다.
- `operator_action_required`가 `true`이거나 `overall_status`가 `ok`가 아니면 이유를
  읽습니다. 이번 업그레이드로 생긴 것이면 풉니다.
- 3-4와 3-5에서 고친 Lane 선언과 패치가 붙었는지는 이 요약에 나온다고 확인하지
  못했습니다. 대시보드에서 직접 봅니다.

TUI도 0.89.0으로 올리고,
열려 있던 대시보드 탭은 모두 새로 고칩니다. 옛 화면은 Keeper 목록, 승인 요청, 게시한
아티팩트, 새 Mac 로그인 알림이 섞인 런타임 알림을 읽지 못하고 손님 패치를 저장하지
못합니다 (#61590, #61664, #61951, #61979, #62020, #62028, #62049, #62107).

### 5-2. Memory 읽기 다시 시작

2-5에서 턴 로그를 옮긴 Keeper만 해당합니다. 첫 턴을 마친 뒤 상태를 봅니다.

```sh
# [확인-2]
curl -fsS "$SERVER/health?full=1" |
  jq '.librarian.keepers[]? | {keeper, unread: .row.unread, acts: .row.available_acts, last_read: .row.last_read}'
```

`turn_log_replaced`가 보이면, 그 안의 `observed` 값을 넣어 보냅니다. 관리자 권한이
필요합니다 (#61953).

```sh
# [확인-3]
curl -fsS -X POST "$SERVER/api/v1/keepers/$KEEPER/memory/act" \
  -H 'Content-Type: application/json' \
  -d '{"action":"restart_reading","observed":"<새 턴 로그 ID>"}'
```

### 5-3. Goal 잭이 멈췄을 때

로그가 `goal_events.jsonl`의 바이트 위치를 알려 주면, 서버를 멈추고 **그 행 하나만**
지운 뒤 다시 시작합니다. 옛 서버의 Patchbay가 이미 읽은 행이면 나오지 않습니다. 이
행의 측정 사건을 잃습니다 (#61851).

### 5-4. Slack

1. 계정 서버에 Keeper마다 `slack_apps` 항목을 넣고, 각 Keeper의 Connections 화면에서
   첫 관리 계정을 등록합니다. 앱마다 OAuth Client ID가 따로 있어야 합니다. 이전의 개인
   연결과 채널 허락으로는 접근할 수 없습니다 (#61424).
2. 이미 Slack 손님이 있던 Keeper는 손님 길이 켜질 때까지 손님에게 답하지 않습니다.
   Keeper마다 새 손님 코드를 만들면 길이 생기고 켜집니다. 코드는 아무에게도 보내지
   않아도 됩니다. 거절된 패치가 남아 있으면 만들어지지 않습니다 (#61691, #61693).
3. 손님 대화는 새로 시작합니다. 옛 스레드에서는 앱을 다시 멘션합니다. 주인 등록이
   바뀐 Slack 예약은 다시 만듭니다 (#61720).
4. 옛 받은 상자 `$M/keepers/<이름>/slack-guests/`는 지워도 됩니다 (#61491).

### 5-5. 알아둘 것

- 누가 썼는지에 대한 대화 기록은 새로 시작하고, 그전 글은 `unknown`이 됩니다.
  `guest`만 고른 승인 규칙은 옛 손님 글 때문에는 더 묻지 않습니다. 묻게 하려면
  `guest`와 `unknown`을 함께 고릅니다. 옛 기록이 있던 `.masc/traces/`에는 다른 기록도
  있으니 지우지 마세요 (#62052).
- 격리 작업이 남긴 컨테이너와 `.masc/owned_job_data`는 정리되지 않습니다. 필요 없는지
  확인하고 직접 지웁니다 (#61953).
- 더 읽지 않는 파일은 디스크에 남습니다: `fusion-runs.jsonl`(#61855),
  `operator/judgments.jsonl`(#61944).
- 악보를 쓰면 `scripts/install-alphatex.sh`를 다시 실행합니다 (#61712, #61865).
- Radio를 쓰면 `masc-radio-decide`와 `masc-radio-recording`을 같은 버전으로 다시
  설치합니다 (#61797, #61896, #61954).
- Radio 파일을 직접 복사해 쓴다면 `store_session.py`와 `clock-material.toml`도 함께
  옮깁니다. 예비 곡을 꺼서 예약된 캠페인을 막아 두었다면, 편성표에서 그 캠페인을 직접
  지웁니다 (#61725, #61729, #61732).
- TRPG 워커는 서버를 올린 **뒤에** 올리고 `protocol.py`를 함께 설치합니다
  (#61913, #61917).
- 스크립트에서 `masc runtime-*` 설정 명령을 썼다면 `masc models found`, `connect`,
  `listed`, `check`로 바꿉니다 (#61974, #61975).
- 0.88.0에서 저장한 [프롬프트 프리셋](PROMPT-PRESETS.md)(`schema_version` 2)은 읽지
  못합니다. 목록에는 남고 지울 수만 있습니다. 설정을 다시 맞춘 뒤 새 이름으로 저장합니다.
- 지표 알림을 만들어 두었다면 이름을 확인합니다. LLM 요청 지표에 `provider`가 붙었고,
  지연 시간의 제외 이유 `non_positive`는 `negative`로 바뀌었습니다
  (#61561, #61565, #61566).

### 5-6. 모델 설정 새로 만들기

**Keeper가 답하는 모델은 옮기지 않아도 됩니다.** 0.89.0은 0.88.0이 쓰던 `[models]`,
`[model_sets]`, `[<계정>.<모델>]`, `[runtime.lanes]` 표와 내부 작업의 `slots`를 읽고,
Keeper는 쓰던 모델로 계속 답합니다. 사람들이 자기 계정으로 쓰는 모델은 다릅니다. 내장
카탈로그에 없는 것은 [3-7](#먼저-고쳐야-하는-것)대로 옮겨야 합니다.

다만 레인을 고치던 화면은 없어졌습니다. 새 **모델** 화면은
[계정과 순서](models.md)만 고칩니다. 옛 파일로는 이렇게 보입니다.

- 순서가 하나도 없으면 「설정 파일에 모델이 옛 방식으로 적혀 있어 여기에 순서로 나오지
  않습니다」라고 나옵니다. 쓰던 레인과 모델은 그 옆의 **runtime.toml 열기**에서 봅니다.
- Keeper가 「순서를 쓰지 않는 Keeper」에 모입니다. 다음에 누가 답하는지는 나오지 않습니다.
- `slots`를 적은 내부 작업과 런타임 이름을 적은 `[runtime.media]` 자리는 목록에 없습니다.
- 새 계정은 연결만 됩니다. 순서에 넣기 전에는 아무도 부르지 않습니다.
- `slots`를 적은 내부 작업이 하나라도 있으면 프롬프트 프리셋을 저장하거나 복원하지 못합니다.

화면에서 모델을 고치는 길은 둘입니다.

- **새 순서를 만들고 Keeper를 그 순서로 옮깁니다.** 서버를 멈추지 않습니다. 옛 표와
  `slots`를 적은 내부 작업은 그대로 남습니다. 기본 순서를 바꾸면 「Candle 보상」과 「함께
  쓰는 기억 정리」도 켜집니다. 순서 이름은 옛 레인과 다르게 짓습니다. 같으면
  `a lane of [runtime.lanes] has this name`으로 거절됩니다. 0.88.0 기본 파일의 레인은
  `coding`, `reviewer-failover`, `go-deepseek-then-glm`, `fusion-judge`입니다. 고른 모델과
  이름이 같은 옛 표가 있으면 `is also a table of this file`로 거절됩니다. 그때는 아래 길을
  씁니다.
- **0.89.0의 기본 파일에서 다시 시작합니다.** 옛 표가 없어지고 모두 화면에서 고칩니다. 이
  컴퓨터에 있는 로그인은 그대로 씁니다. 차례는 아래와 같습니다.

**서버: 멈춤.** 팀이나 한 모델을 고정한 플러그인이 있으면 하던 의뢰를 먼저 끝냅니다. 바꾼
뒤에는 이어지지 않습니다. [멈추기-1]로 멈추고, 새 셸이라면 [준비-1]과 [준비-2]부터
실행합니다.

1. 옛 파일을 `.before-orders`를 붙인 이름으로 옆에 두고 기본 파일을 놓습니다.
   `runtime.toml`이 링크이면 링크가 가리키는 파일을 바꿉니다. 중간에 멈추면 원인을 풀고
   그대로 다시 실행합니다. `.new`를 붙인 파일이 남았으면 지워도 됩니다. `ln`이
   `File exists`로 끝나면 옛 파일을 이미 옆에 둔 것이고, 아무것도 바뀌지 않습니다.
   파일을 바꾸고 나면 마지막 줄이 옛 파일과 0.88.0의 기본 파일이 다른 곳을 표 이름과 함께
   보여 줍니다. 0.88.0보다 먼저 만든 파일이면 그때의 기본값도 섞여 나옵니다. 이 명령은
   `v0.89.0` 태그가 나온 뒤부터 됩니다.

   ```sh
   # [새로-1]
   RAW=https://raw.githubusercontent.com/jeong-sik/masc
   F="$(realpath "$M/config/runtime.toml")" &&
   curl -fsSL -o "$TOOLS/runtime-0.89.0.toml" "$RAW/v0.89.0/config/runtime.toml" &&
   curl -fsSL -o "$TOOLS/runtime-0.88.0.toml" "$RAW/v0.88.0/config/runtime.toml" &&
   { [ "$F" -ef "$F.before-orders" ] || ln "$F" "$F.before-orders"; } &&
   cp "$TOOLS/runtime-0.89.0.toml" "$F.new" &&
   mv -f "$F.new" "$F" &&
   diff -U0 -F '^\[' "$TOOLS/runtime-0.88.0.toml" "$F.before-orders"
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
   - 3-7에서 적은 `[runtime.services]` 표는 그대로 옮깁니다.
   - 사람들이 자기 로그인이나 API 키를 연결해 쓰는 서버라면, 그 서비스의
     `[providers.<이름>]` 표와 딸린 표를 옛 파일에서 이름 그대로 옮기고 `model-set` 줄은
     뺍니다. `[providers.glm-coding]`에는 `max-concurrent = 4`를 더합니다. 그 계정을
     동시에 부르는 수입니다. 0.88.0 기본 파일이 모델마다 적던 값이니, 고쳐 썼다면 그 값을
     적습니다. 그 표의 `admission-priority-run-limit`는 이 값이 있어야 해서, 없으면 3번의
     검사가 파일을 거절합니다. Claude Code와 Codex는 새 파일에 이미 있으니
     `[providers.claude-code]`와 `[providers.codex]`의 이름만 옛 이름으로 바꿉니다. 0.88.0
     기본 파일에서는 `claude_code`와 `codex_subscription`이었습니다. 옛 이름이 없으면 그
     사람들의 계정으로 도는 Keeper가 답하지 못합니다.
3. 검사하고, `runtime.toml accepted`가 나오면 서버를 시작합니다.

   ```sh
   # [새로-2]
   "$NEW" validate-runtime-config --base-path "$BASE"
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

## 되돌아가야 한다면

**서버: 멈춤.** 2-1에서 백업한 뒤에 그만둘 때는 어디서든 이 절차를 씁니다. 0.89.0을
설치하기 전이어도 같습니다. 0.89.0이 쓴 기록은 0.88.0이 읽지 못할 수 있으므로
바이너리만 바꾸지 않습니다.

**잃는 것:** 백업한 뒤에 한 일 전부입니다. 지금 기록은 이름 끝에 `.masc-0.89.0`을 붙여
옆에 남깁니다. 백업을 푸는 동안 두 벌이 있을 디스크 여유가 필요합니다.

1. [멈추기-1]로 서버를 멈춥니다. 새 셸이라면 [준비-1]부터 실행합니다. 2-1에서
   `BACKUP`을 바꿨다면 아래에서도 바꿉니다.

   ```sh
   # [되돌리기-1]
   BACKUP="$BASE/masc-0.88.0-backup.tar"
   (
     set -e
     LINKED="${BACKUP%.tar}-linked.txt"
     DOING="${BACKUP%.tar}-restoring.txt"
     tar -tf "$BACKUP" > /dev/null
     test -e "$LINKED"
     if [ -s "$LINKED" ]; then tar -tf "${BACKUP%.tar}-linked.tar" > /dev/null; fi
     if [ ! -e "$DOING" ]; then
       R="$(cd "$M" && pwd -P)"
       { echo "$R"; awk 1 "$LINKED"; echo "$BASE/masc-0.88.0-aside"; } |
         while IFS= read -r p; do
           if [ -e "$p.masc-0.89.0" ]; then echo "이미 있습니다: $p.masc-0.89.0" >&2; exit 1; fi
         done
       echo "$R" > "$DOING.new"
       mv "$DOING.new" "$DOING"
     fi
     if grep -Fxq canceling "$DOING"; then echo "그만두던 중입니다. [되돌리기-취소]를 다시 실행하세요" >&2; exit 1; fi
     IFS= read -r R < "$DOING"
     aside() {
       if grep -Fxq "moved $1" "$DOING"; then
         if [ -e "$1" ]; then mv "$1" "$1.masc-half-$(date +%s)-$$"; fi
       elif [ -e "$1" ] && [ -e "$1.masc-0.89.0" ]; then
         echo "둘 다 있습니다: $1, $1.masc-0.89.0" >&2; return 1
       else
         if [ -e "$1" ]; then mv "$1" "$1.masc-0.89.0"; fi
         echo "moved $1" >> "$DOING"
       fi
     }
     aside "$R"
     mkdir "$R"
     tar -C "$R" -xpf "$BACKUP"
     while IFS= read -r p || [ -n "$p" ]; do aside "$p"; done < "$LINKED"
     if [ -s "$LINKED" ]; then tar -C / -xpf "${BACKUP%.tar}-linked.tar"; fi
     aside "$BASE/masc-0.88.0-aside"
     rm "$DOING"
     echo "되돌렸습니다: $R"
   )
   ```

   마지막에 `되돌렸습니다`가 나와야 합니다. `.masc` 안의 기록과 링크, 링크가 가리키던
   곳의 내용이 모두 백업한 때로 돌아옵니다. `.masc`가 링크였다면 링크는 그대로이고
   실제 폴더의 내용이 돌아옵니다.

   **중간에 멈췄으면 서버를 켜지 말고, 오류를 푼 뒤 이 블록을 그대로 다시 실행합니다.**
   이름을 손으로 바꾸지 않습니다. 이 블록은 기록을 지우지 않습니다. 반쯤 푼 것은
   이름 끝에 `.masc-half-<숫자>`를 붙여 옆에 두고 백업에서 다시 풀므로, 그만큼 디스크
   여유가 더 필요합니다. 되돌리기를 마치고 서버를 확인한 뒤, 안을 보고 직접 지웁니다.

   「이미 있습니다」가 나오면 전에 남긴 `.masc-0.89.0`이 있다는 뜻이고, 이번에는 아무것도
   바꾸지 않았습니다. 바로 앞에서 끝낸 되돌리기를 또 실행한 것이 아니라면 **아직 되돌리지
   않은 것**입니다. 나온 경로를 겹치지 않는 다른 이름으로 옮기고 다시 실행합니다.

   「둘 다 있습니다」가 나오면 폴더를 옮기다 멈춘 것이라 한쪽에 파일이 빠져 있을 수
   있습니다. 어느 쪽도 지우지 말고 `diff -rq <경로> <경로>.masc-0.89.0`으로 비교합니다.
   온전한 쪽을 원래 이름에 두고, 다른 쪽은 겹치지 않는 새 이름으로 옮긴 뒤 같은 블록을
   다시 실행합니다. 아래 `[되돌리기-취소]`에서 나와도 같습니다.

   **되돌리기를 마치지 않고 그만두려면** 아래 블록으로 지금 기록을 제자리에 돌려놓습니다.
   `.masc`만 손으로 옮기지 않습니다. 이미 `되돌렸습니다`가 나왔다면 쓰지 않습니다.

   ```sh
   # [되돌리기-취소]
   (
     set -e
     LINKED="$BASE/masc-0.88.0-backup-linked.txt"
     DOING="$BASE/masc-0.88.0-backup-restoring.txt"
     IFS= read -r R < "$DOING"
     echo canceling >> "$DOING"
     { echo "$R"; awk 1 "$LINKED"; echo "$BASE/masc-0.88.0-aside"; } |
       while IFS= read -r p; do
         [ -e "$p.masc-0.89.0" ] || continue
         if [ -e "$p" ]; then
           if grep -Fxq "back $p" "$DOING" || ! grep -Fxq "moved $p" "$DOING"; then
             echo "둘 다 있습니다: $p, $p.masc-0.89.0" >&2; exit 1
           fi
           mv "$p" "$p.masc-half-$(date +%s)-$$"
         fi
         echo "back $p" >> "$DOING"
         mv "$p.masc-0.89.0" "$p"
       done
     rm "$DOING"
     echo "그만두었습니다: $R"
   )
   ```

   `그만두었습니다`가 나와야 합니다. 중간에 멈췄으면 같은 블록을 다시 실행합니다. 2-1에서
   `BACKUP`을 바꿨다면 두 경로도 바꿉니다.

   마운트 지점은 이름을 바꿀 수 없어 `mv`에서 멈춥니다. 그때는 그 안의 내용을 다른
   폴더로 옮기고 같은 `tar` 명령으로 풉니다. 손으로 다 풀었으면
   `$BASE/masc-0.88.0-backup-restoring.txt`를 지웁니다.
2. [백업-4]에서 복사한 계정 저장소도 되돌립니다. 백업한 뒤에 권한이나 자격 증명을 바꿨다면
   `.masc`만 되돌려서는 서버가 시작하지 않습니다. [백업-4]에서 「계정 기록이 없습니다」가
   나왔다면 건너뜁니다.

   ```sh
   # [되돌리기-계정]
   (
     set -e
     ACCOUNTS="${BACKUP%.tar}-accounts.jsonl"
     check() {
       if [ -e "$1.masc-0.89.0" ] && [ -e "$2" ] &&
          ! cmp -s "$2" "$1" && ! cmp -s "$2" "$1.masc-0.89.0"; then
         echo "이미 있습니다: $1.masc-0.89.0" >&2; exit 1
       fi
     }
     put() {
       if [ -e "$2" ] && [ ! -e "$1.masc-0.89.0" ]; then
         cp -p "$2" "$1.masc-0.89.0.new"
         mv "$1.masc-0.89.0.new" "$1.masc-0.89.0"
       fi
       cp -p "$1" "$2.masc-new"
       mv "$2.masc-new" "$2"
     }
     { IFS= read -r STORE; IFS= read -r RECORD; } < "$ACCOUNTS.paths"
     check "$ACCOUNTS" "$STORE"
     check "$ACCOUNTS.record" "$RECORD"
     put "$ACCOUNTS" "$STORE"
     put "$ACCOUNTS.record" "$RECORD"
     echo "되돌렸습니다: $STORE"
   )
   ```

   `되돌렸습니다`가 나와야 합니다. 지금 저장소는 백업 옆에 이름 끝에 `.masc-0.89.0`을 붙여
   남깁니다. 중간에 멈췄으면 그대로 다시 실행합니다.

   「이미 있습니다」가 나오면 전에 되돌릴 때 남긴 파일이 있다는 뜻이고, 이번에는 아무것도
   바꾸지 않았습니다. 백업 옆에서 이름이 `-accounts.jsonl.masc-0.89.0`과
   `-accounts.jsonl.record.masc-0.89.0`으로 끝나는 두 파일을 겹치지 않는 다른 이름으로
   옮기고 다시 실행합니다.
3. 0.89.0을 설치했다면 0.88.0을 다시 설치합니다. 처음 설치할 때와 같은 `--prefix`를
   씁니다. `--force`는 실행 파일을 바꾸고 작업 공간의 설정은 그대로 둡니다.

   ```sh
   # [되돌리기-2]
   OLD="$(mktemp -d)"
   curl -fsSL -o "$OLD/install.sh" \
     https://github.com/jeong-sik/masc/releases/download/v0.88.0/install.sh &&
   bash "$OLD/install.sh" --version v0.88.0 --base-path "$BASE" --force --no-wizard
   masc --version
   ```

   `0.88.0`이 나와야 합니다.
4. **백업한 뒤에 폐기한 자격 증명과 바꾼 권한은 백업한 때의 상태로 돌아가 있습니다.**
   폐기하거나 거둔 것이 없으면 건너뜁니다. 서비스 자격 증명은 서버를 켜기 전에 0.88.0으로
   다시 폐기합니다. `<ID>`는 목록의 첫 칸입니다.

   ```sh
   # [되돌리기-폐기]
   masc auth service-credential list --base-path "$BASE"
   masc auth service-credential revoke --base-path "$BASE" --credential '<ID>'
   ```

   나머지는 서버를 켠 뒤 바로 합니다. 개인 토큰(PAT)은 토큰의 주인만 대시보드에서 폐기할 수
   있습니다. 다른 사람의 토큰은 그 사람에게 폐기를 부탁하거나, 관리자가 그 멤버를 막습니다.
   막는 것은 폐기가 아닙니다. 막은 것을 풀면 토큰도 다시 쓸 수 있으니, 풀면 바로 주인이
   폐기하게 합니다. 멤버의 역할을 바꾸거나 막거나 지우는 일은 관리자가 대시보드의
   Account → Members에서 합니다. 허용 목록은 [계정 서버 설정](account-server-setup.md)의
   방법으로 거둡니다.
5. 평소처럼 서버를 시작합니다.

백업 없이 0.88.0으로 돌아가면 손님 턴이 있던 Keeper의 턴 목록(#61430), 손님 길 패치
(#61590), 끊긴 검토의 거절(#61678), 등록이 담긴 Slack 경로와 늦은 승인(#61720,
#61721), 모델이 기록된 계정(#62065)을 읽지 못합니다. 별명으로 보낸 미전달 메시지는
받는 사람이 지켜지지 않습니다(#61801).

## 문제가 없으면

며칠 써 보고 문제가 없으면 정리합니다. 이 뒤로는 0.88.0으로 돌아갈 수 없습니다.

- `$BASE/masc-0.88.0-aside`와 `$BASE/masc-0.88.0-backup`으로 시작하는 백업 파일을
  지웁니다. 모두 옛 대화와 자격 증명을 담고 있습니다. 백업한 외부 저장소 파일도
  지웁니다.
- [고치기-링크]로 바꾼 것이 있으면, 링크가 가리키던 옛 폴더도 다른 곳에서 쓰지 않는지
  확인하고 지웁니다.
- 3-3에서 `hive_cdn`을 지웠다면 Hive에서 그 CDN 키를 폐기합니다. 폐기는 되돌릴 수
  없습니다 (#61828).
