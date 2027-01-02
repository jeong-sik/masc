# TOML로 Lane Add-on 설치하기

[사용 안내](web-lane-addons.md)에서 연결 뒤 Keeper 턴에 들어가는 내용,
Dashboard 설치, 패키지 업데이트를 확인할 수 있다.

Lane Add-on은 패키지를 파일로 설치·변경·제거하는 경로다. 기존 MSX 머신,
Browser 세션, Keeper의 실행과 도구를 재사용한다. 패키지 하나가 여러 관측·관계 Lane을
제공할 수 있다. MCP는 worker와 통신하는 규약이며, 설치 단위의 의미는 패키지가 제공하는
관측과 관계다. 이 문서는 구현된 설치 계약을 설명한다. 자체 환경과 선택적 행동을 가진
패키지도 같은 경로로 연결하며, 실제 검증 범위는 [행동 계약](lane-world-actions.md#qualification-boundary)과
[출력 연결](lane-output-composition.md)의 고정 revision별 기록으로 구분한다.

## 설치 위치와 예제

서버는 기존 config resolver가 선택한 `<resolved-config-root>/lane-addons/*.toml`을 읽는다.
위치는 `<base-path>/.masc/config/lane-addons/`다.
저장소의 `config/`를 실행 중 설정으로 자동 사용하지 않는다. Dashboard의 **TOML configuration**에
실제로 읽는 디렉터리가 표시된다.

Dashboard의 **New TOML / Edit TOML**과 Keeper의 선언 편집 도구도 같은 파일을
읽고 저장한다. 원문 편집·충돌 확인·저장 영수증은
[공통 선언 편집 가이드](lane-declaration-editor.md)를 따른다.

[MSX 설치 예제](../examples/lane-addons/msx-machine.toml)는 현재 지원하는 형식이다.
다음 순서로 설치한다.

1. 이 선언은 MSX 머신을 하나 띄운다. 같은 `run_id`의 다른 설치가 그 머신의 출력을 읽는다.
2. [MSX 패키지 manifest](../../addons/msx-machine/lane.toml)가 가리키는 worker 이미지를 준비한다.
   이미지 구성은 [패키지 안내](../../addons/README.md)를 따른다. 설치 선언이 이미지를 빌드하지 않는다.
3. 패키지를 서버의 workspace(`<base-path>`) 안에 둔다. 예제를 활성 config root의 `lane-addons/`
   바로 아래에 복사하고, `manifest_path`를 패키지 manifest의 절대 경로나 **설치한 선언 파일 기준**
   상대 경로로 바꾼다. 예제의 상대 경로는 저장소의 원래 위치에서만 유효하다.
4. 다른 설치와 겹치지 않는 `id`와 관측 묶음의 `run_id`를 정하고 저장한다. Dashboard를 새로 읽어
   설정 적용 상태와 인스턴스의 관측 상태를 각각 확인한다.

설치 선언의 필수 최상위 필드는 `id`, `run_id`, `[binding]`과 패키지를 고르는 필드 하나다.
패키지는 `manifest_path`나 `package` 중 하나로 고른다. 둘 다 적거나 둘 다 빠지면 거절한다.
선택적인 `arguments`, `tool_hooks`와 `exact_outputs`는 아래에서 각각 설정한다.
선택 필드 `max_exact_in_flight`는 host가 이 설치의 exact 요청을 함께 실행하는 수다. 1 이상의 정수이고,
없으면 1이다. 이 수를 바꿔도 worker는 다시 뜨지 않는다. 이 키를 모르는 서버 빌드는 그 선언을
거절하므로, 그 선언 파일을 읽는 서버가 모두 이 키를 아는 빌드일 때 넣고 되돌릴 때는 키부터 지운다.
패키지의 `lane.toml`은 image·command·contributions·worker 자원 한도를 정의하는 별도 문서다.
설치 선언의 `id`는 유지할 설치의 식별자이며, 패키지 ID나 실행 인스턴스 ID와 구분한다.

### 설치마다 다른 실행 인자

포트나 파일 경로처럼 이 컴퓨터에서만 맞는 값은 최상위 `arguments`에 적는다.
서버는 이 문자열들을 패키지 `command` 뒤에 그대로 붙여 워커를 띄운다.

```toml
package = "camera"
arguments = ["--port", "19500"]
```

서버가 가진 패키지의 `lane.toml`을 `manifest_path`로 적은 선언은 거절한다. 복사한 폴더는 masc를 새로 깔아도
옛 워커로 돌기 때문이다. 서버는 `id`가 같은 패키지를 사본으로 본다. 고친 사본을 쓰려면 그 `lane.toml`의 `id`를 바꾼다.
DOS·MSX의 컨테이너 패키지는 서버가 가진 패키지가 아니어서 그대로 `manifest_path`로 적는다.
합친 명령은 manifest의 `command`와 같은 규칙을 지킨다. 빈 문자열은 거절하고, `{state_dir}`는 전체에 하나뿐이다.
어떤 인자를 받는지는 워커가 정한다. 같은 옵션을 두 번 받는 방법도 워커마다 다르다.
값이 바뀌면 revision이 바뀌어 워커를 새로 띄운다. 시크릿은 적지 않고 그 값을 담은 파일의 경로를 적는다.
이 키를 모르는 서버 빌드는 그 선언을 거절한다.

### 서버가 가진 패키지

`package = "candle-appraiser"`처럼 이름을 적으면 서버 빌드가 함께 가진 패키지를 쓴다.

| 이름 | 실행 방식 | 싣는 파일 |
|---|---|---|
| `candle-appraiser` | `host_process`, `masc-addon-worker candle-appraiser` | `addons/candle-appraiser/lane.toml`과 `schemas/` 아래 `.json` 파일 |
| `dos-machine-host`, `msx-machine-host` | `host_process` | `addons/dos-machine/`·`addons/msx-machine/`의 `lane.host.toml`과 `skills/` 아래 `.md` 파일 |
| `webhook` | `host_process`, `masc-addon-worker webhook` | `addons/webhook/lane.toml` |
| `camera` | `host_process`, `masc-addon-worker camera` | `addons/camera/lane.toml` |
| `operator-quiz` | `host_process`, `masc-addon-worker operator-quiz` | `addons/operator-quiz/lane.toml`과 `schemas/` 아래 `.json` 파일 |
| `signal-triggers` | `host_process`, `masc-addon-worker signal-triggers`. 신호를 듣고 보내는 다리는 운영자가 따로 돌린다([README](../../addons/signal-triggers/README.md)) | `addons/signal-triggers/lane.toml` |
| `trpg-table` | `host_process`, `masc-addon-worker trpg-table` | `addons/trpg-table/lane.toml`과 `schemas/` 아래 `.json` 파일 |
| `vst-phrase` | `host_process`, `masc-addon-worker vst-phrase` | `addons/vst-phrase/lane.toml` |
| `music-studio` | `host_process`, `masc-addon-worker music-studio` | `addons/music-studio/lane.toml` |
| `design-studio` | `host_process`, `masc-addon-worker design-studio` | `addons/design-studio/lane.toml`, `skills/` 아래 `.md` 파일, `engine/` 아래 파일. `engine/`은 `scripts/build-design-studio.sh`가 빌드 전에 만든다 |
| `theme-studio` | `host_process`, `masc-addon-worker theme-studio` | `addons/theme-studio/lane.toml`, `bases.json`, `prompts/palette.md`와 `schemas/` 아래 `.json` 파일 |
| `mac-apps` | `host_process`, `masc-addon-worker mac-apps`. 맥에서만 동작한다([맥 앱 쓰기](mac-apps.md)) | `addons/mac-apps/lane.toml`과 `skills/` 아래 `.md` 파일 |
| `madeof` | `host_process`, `masc-addon-worker madeof`([README](../../addons/madeof/README.md)) | `addons/madeof/lane.toml`과 `schemas/` 아래 `.json` 파일 |

[Theme Studio](../examples/lane-addons/theme-studio.toml)는 `[binding]`에 `sources = []`와
`records = []`가 모두 있어야 한다. [VST Phrase](../examples/lane-addons/vst-phrase.toml)는
`source_id = "vst-phrase"`, `kind = "snapshot_file"`인 입력에 해당 호스트의 스냅샷 경로를
적는다. 상대 경로의 기준은 선언 파일이 있는 폴더다. `~`는 홈 폴더로 확장되지 않는다.
[Compute](../../addons/compute/README.md)는 별도 설치한 매니페스트를 `manifest_path`로
지정하고 Linux 워커 접속 설정과 워커 ID를 인자로 전달한다.

서버는 이름을 `<base-path>/.masc/packages/<이름>-<revision>-<digest>/` 폴더로 바꿔 읽는다.
`<revision>`은 그 서버 빌드가 가진 manifest의 값이다.
`<digest>`는 실은 파일의 경로와 바이트로 만든 SHA-256의 앞 12자다.
그래서 revision을 올리지 않은 변경도 새 폴더를 쓴다. 내용이 같은 업그레이드는 같은 폴더를 그대로 쓴다.
서버는 폴더가 이 빌드가 가진 파일과 같을 때만 선언을 받는다.

`masc carried-addon-setup --base-path <base-path>`가 그 폴더를 쓴다.
`scripts/install-local-build.sh`는 설치 끝에 이 명령을 부른다.
`--declared`를 주면 workspace의 선언이 `package`로 부르는 package와 `masc-addon-worker`가 도는 package를 모두
설치한다. 선언은 서버와 같은 규칙으로 읽고, 폴더가 아직 없어도 이름은 센다. 릴리스 설치(`scripts/install.sh`)는
설치마다 이렇게 부른다.
`masc init`과 `masc setup`도 같은 package를 쓴다. 그래서 설치를 마친 뒤에 만든 workspace에도 폴더가 있다.
쓰지 못한 package는 이름을 적어 알리고 명령은 계속한다. `masc init --config-only`와 `--skills-only`는 쓰지 않는다.

로컬 설치와 설정을 포함한 릴리스 설치 모두 같은 명령으로 운영자가 등록한 패키지도 확인할 수 있다.
개인 계정의 `~/.local/bin/masc`를 일반 사용자로 실행하는 경우에만 동작한다.
로컬 설치 파일과 현재 릴리스 설치 링크를 모두 지원한다. 이전 릴리스 폴더에서 직접 실행하면 호출하지 않는다.
운영자가 직접 관리하는 `~/.local/bin/masc-operator-addon-setup.workspace`에 작업 공간의
실제 절대 경로 한 줄과 마지막 줄바꿈을 저장한다. 이 파일의 권한은 `0600`이다.
같은 위치의 `masc-operator-addon-setup`은 권한 `0700`인 운영자 소유 프로그램이다.
두 파일은 링크를 허용하지 않는다. 홈·`.local`·`bin`은 본인 소유여야 하고 다른 사용자에게 쓰기를 허용하지 않는다.
선택한 작업 공간에 한해 설치기가 이 프로그램에 `--base-path`와 경로를 두 인자로 전달한다.
표준 입력은 닫혀 있고 환경에는 계정 홈, 시스템 경로와 언어만 전달한다. 프로그램은 런타임을 시작하거나
기존 작업과 선언을 교체하지 않고, 등록된 버전을 확인하고 빠진 파일만 복구하도록 구성한다.
프로그램 실패는 명령의 종료 코드 1로 보고한다. 설치기는 경고를 남기고 기존 서버의 실행 상태를 유지한다.
등록 파일을 두지 않은 작업 공간은 기존 패키지 설치만 수행한다.

- 폴더가 없을 때만 쓴다. 이미 있는 폴더는 다시 쓰지 않는다. 파일이 다른 폴더는 그 파일 이름을 적어 알린다.
- 폴더를 쓰지 못하면 그 package만 실패로 알리고 나머지는 계속한다.
- 선언은 운영자가 쓴다. 맥의 `mac-apps`만 명령이 선언한다. 이 package를 부르는 선언이 없을 때
  `lane-addons/mac-apps.toml`을 쓰고, 이미 있으면 `enabled = false`여도 그대로 둔다.
  설정 폴더가 아직 없는 workspace에는 쓰지 않는다.
- DOS·MSX `host_process` 패키지는 `--host-packages`를 줄 때만 쓴다. `scripts/install-local-build.sh`는 DOS·MSX
  worker를 masc 옆에 깐 실행에서만 이 옵션을 준다. 옵션이 없으면 이름만 한 줄 적고 건너뛴다.
  worker를 깔지 않은 설치가 새 패키지를 옛 worker와 짝짓지 않게 하려는 것이다.
- 나머지는 옵션 없이 쓴다. 이들을 도는 `masc-addon-worker`는 설치마다 같은 빌드에서 masc 옆에 깔린다.
- 이들은 `--declared`에서도 선언이 없어도 쓴다. 그래서 대시보드에서 처음 만든 webhook·신호 모듈도 폴더를 찾는다.

- 폴더가 없으면 패키지가 설치되지 않았다고 거절한다.
- 파일이 빠졌거나, 더 있거나, 바이트가 다르면 그 파일 이름을 적어 거절한다.
- 폴더 안의 심볼릭 링크도 다른 파일로 보고 거절한다.
- 서버가 모르는 이름이면 서버가 가진 이름을 나열해 거절한다.
- 이 패키지들의 worker는 masc 실행 파일 옆에서만 찾는다. `PATH`는 보지 않는다.
  옆에 없으면 붙지 않고, 「is not installed beside MASC」로 알린다. 다른 판의 worker가 `PATH`에
  있어도 쓰지 않는다.
- 다른 `host_process` 선언처럼 운영자 설정의 선언에서만 뜬다. Keeper가 저장한 선언은
  「host_process execution requires operator configuration」으로 거절한다.
- 이 확인들은 `package` 선언에만 있다. `manifest_path` 선언은 worker를 `PATH`에서 찾는다.

`package` 키를 모르는 서버 빌드는 그 선언을 거절한다. 그런 서버로 되돌릴 때는 masc를 멈춘 뒤 선언의 `package`를
`manifest_path`로 바꾸고 옛 서버를 띄운다.

`manifest_path`와 `binding.sources`의 `snapshot_file.path`는 선언 파일이 있는 디렉터리를 기준으로
해석한다. 그 밖의 package-specific binding 문자열을 파일 경로로 추측하거나 확장하지 않는다.
`operator_authority = true`가 없는 선언의 `manifest_path`는 심볼릭 링크를 해석한 실제 경로도
workspace(`<base-path>`) 안에 있어야 한다. workspace 밖의 패키지가 필요한 경우 운영자가 대상
manifest를 확인한 뒤 설치 선언 최상위에 `operator_authority = true`를 추가한다.
현재 source 종류는 `snapshot_file`, `msx_capture`, `dos_capture`, `browser_document`, `lane_output`이다.
`lane_output`은 같은 run의 다른 설치가 완료한 출력을 읽는다. `browser_document`는 이미 열린
정확한 Browser 대상을 요구하며, 선언을 추가한다고 새 세션이나 탭을 만들지 않는다.
`browser_document`의 `installation_id`에는 문서를 읽을 browser Add-on 설치의 선언 `id`(예: `browser-ego`)를
적는다. 이 필드가 없는 선언은 읽을 때 거절한다. 그 browser 설치가 관측을 새로 올리거나, 실패하거나,
분리되면 이 소스를 쓰는 설치가 다시 읽는다. run이 달라도 같다.
MSX 예제는 incarnation을 고정하지 않으므로 기존 머신의 load/restore를 구분해서 계속 관측한다.

## 실행기 선택

패키지 `lane.toml`에 `runtime = "apple_container"`를 선언하면 Apple `container`의 전용 microVM에서 실행한다. 생략하면 기존 Docker 실행을 유지한다. 이미지도 선택한 실행기의 저장소에 준비해야 한다. Docker에만 있는 이미지는 Apple 실행기가 읽을 수 없다. Apple `container`는 1.4.1 이상이어야 한다. 그 전 버전은 `container system status`에서 실행 위치를 다른 자리에 출력한다. 그러면 호스트가 엔진을 알아보지 못해 설치를 시작하지 않는다.

```toml
runtime = "apple_container"
# 나머지 package 필드
[resources]
cpus = 1
memory_bytes = 268435456
max_reply_bytes = 16777216
```

Apple에서는 정수 vCPU와 정확한 MiB 단위 메모리를 사용하고 `pids`를 생략한다. 메모리는 200 MiB(`209715200`) 이상이어야 한다. Apple `container`는 그보다 작은 microVM을 만들지 않으므로, 더 작은 값은 선언을 읽을 때 거절한다. Docker의 PID·swap·no-new-privileges 제한과 같은 보장이라고 표시하지 않는다. 두 실행기 모두 guest 네트워크를 닫고 root filesystem을 읽기 전용으로 연결하며 capability를 제거한다. Keeper의 작업 디스크·토큰을 Add-on에 연결하지 않는다.

`world.state.mode = "persistent"`인 기존 설치의 runtime을 바꿀 때는 새 설치 ID를 사용한다. 서로 다른 실행기의 같은 이름 volume은 동일한 데이터가 아니다. 기존 설치의 runtime 전환을 거절하여 빈 상태로 교체되는 일을 막고, 과거 worker 정리는 저장된 원래 runtime으로 수행한다.

`runtime = "host_process"`는 설치한 MCP stdio 실행 파일을 호스트에서 실행한다. 운영자만 설치 선언의 최상위에 `operator_authority = true`를 추가할 수 있으며, 이 표시가 있어야 host process가 붙는다.
기록 grant나 작업 공간 밖 스냅샷에 운영자 읽기 권한이 필요한 선언도 표시가 필요하다. Keeper 전용 선언의 읽기 권한은 표시가 있어도 해당 Keeper로 유지된다.
한 Keeper만 읽는 선언도 표시가 필요하다. 웹훅이 그 Keeper의 신원을 쓰거나, 그 Keeper만 읽는 위층 Lane 출력을 읽는 선언이다.
표시가 있는 파일은 운영자 것이다. Keeper나 인증 없는 호출자는 그 파일을 덮어써 저장하거나 Detach로 지울 수 없다.
표시를 지우면 다음 reconcile에서 host process가 멈춘다. 같은 바퀴에 선언을 적용하지 못해도 멈춘다.
기존 browser 선언은 setup이 수정하지 않는다. setup 출력에 표시된 파일을 검토한 뒤 운영자가 필요한 표시를 추가한다.
`command`는 패키지 디렉터리에서 실행하며 `image`를 쓰지 않는다. `[resources]`에는
`max_reply_bytes`만 선언한다. 컨테이너 격리나 CPU·메모리·PID 한도를 제공하지 않는다.

`[world.state] mode = "persistent"`인 host process 패키지는 `command`의 실행 파일 뒤에 `{state_dir}` 인자를 정확히 하나 둔다.
호스트는 그 인자를 설치 선언과 패키지 ID가 정하는 비공개 디렉터리의 절대 경로로 바꿔 워커를 시작한다.
`command = ["masc-dos-addon-worker", "--base-path", "{state_dir}"]`가 그 예다.
`{state_dir}`가 없거나 둘 이상이거나, 인자 하나가 정확히 `{state_dir}`인데 패키지가 ephemeral이거나 컨테이너이면 manifest를 읽을 때 거절한다.

`command`의 실행 파일 뒤 인자 하나가 정확히 `{max_reply_bytes}`이면 호스트는 그 인자를 `[resources] max_reply_bytes` 값으로 바꿔 워커를 시작한다.
host process와 컨테이너 모두 같다. 워커는 호스트가 답을 읽는 한도를 이 값으로 안다.
`command = ["masc-dos-addon-worker", "--base-path", "{state_dir}", "--max-reply-bytes", "{max_reply_bytes}"]`가 그 예다.
실행 파일 자리에 `{max_reply_bytes}`를 두면 manifest를 읽을 때 거절한다.

디렉터리는 `<lane-addons 저장소>/native-state/<해시>/state`다. 같은 디렉터리의 `owner` 파일에 설치 ID와 패키지 ID가 적히고 워커는 `state`만 받는다.
다른 설치가 만든 디렉터리, 소유자 표시가 없고 내용이 있는 디렉터리, 심볼릭 링크는 재사용하지 않고 거절한다. 호스트는 이 디렉터리를 지우지 않는다.
이 위치는 workspace 안에 있어서 workspace를 옮기면 상태도 같이 옮겨진다. 설치 선언 ID나 패키지 ID를 바꾸면 다른 디렉터리를 쓴다.
Docker 볼륨의 내용은 자동으로 옮기지 않는다. 같은 설치 ID에서 컨테이너 persistent 패키지를 host process로 바꾸는 것은 위의 '새 설치 ID' 규칙대로 거절한다.
`masc-native-addon-launcher`가 MASC 실행 파일 옆이나 PATH에 설치돼 있어야 한다.

호스트는 설치 ID별 private 실행 슬롯을 준비하고, 정리 권한을 기록한 뒤 실행한다.
해제 영수증은 원래 프로세스와 실행 그룹의 종료·슬롯 정리를 확인한 뒤 남긴다.
서버 재시작 후에도 같은 실행 기록으로 복구하며, 정리를 확인하기 전에는 새 실행을
겹치지 않는다. Native 실행은 `ephemeral` 상태와, `{state_dir}` 인자를 두는 `persistent` 상태를 지원하며,
패키지가 선언하고 설치에서 선택한 Exact Output은 비공개 host broker로 실행한다.
observation sampling은 해당 호스트 계약을 연결하기 전까지 거절한다. Chrome의 전용
유지 프로필은 패키지 상태와 별도인 브라우저 설정이다.

### 재부팅 뒤 남은 호스트 실행

호스트 실행은 커널의 부팅 UUID와 프로세스 시작 정보를 기록한다. 잠금 소유자와 원래 프로세스가
없다면 다른 부팅에서 재사용한 그룹 번호는 분리를 막지 않는다. 같은 부팅의 자식 프로세스가
남아 있거나 부팅을 구별할 수 없으면 기다린다. 그룹 번호로 종료 신호를 보내지 않는다.

macOS에서 부팅 UUID 없이 남은 실행은 먼저 일반 분리를 시도한다. 그룹 번호 재사용 때문에
분리가 보류된 경우, 운영자가 원래 호스트의 부팅 이력과 실행 로그에서 **그 실행 당시의 부팅 UUID**를
독립적으로 확인했을 때만 아래 명령을 쓴다. 시작 시각만으로 추정하거나 새 UUID를 발급하지 않는다.
확인할 수 없으면 그룹이 끝난 뒤 일반 분리를 다시 시도한다.

`masc_lane_inspect`에 정리할 `instance_id`를 전달한다. 인자 없이 조회하면 현재 실행 목록만 나온다.
설치 ID는 반환된 `execution_authority.installation_id`다. 선언 없이 직접 시작한 실행은 설치 ID와
`instance_id`가 같다. `slot`은 `<lane-addons 저장소>/native-claims/<설치 ID의 SHA-256 소문자 16진수>`의
절대 경로다. 실행 ID, `resource.pid`, `resource.started`를 `owner.json`과 대조한 뒤 아래 순서대로 입력한다.

```sh
masc-native-addon-launcher confirm-previous-boot \
  --instance "$instance_id" --slot "$slot" --pid "$pid" \
  --started "$started" --boot-id "$previous_boot_uuid"
```

명령은 실행이 이미 철회됐고 잠금 소유자와 해당 PID가 없으며 현재 부팅보다 앞선 실행인지 확인한다.
입력한 UUID의 출처는 운영자가 검증한다. 확인한 값은 `confirmed_boot`로 한 번만 기록된다.
이후 해당 인스턴스에 `masc_lane_detach`를 다시 요청하고 `native_released` 결과를 확인한다.
선언으로 관리하는 인스턴스를 분리하면 선언도 지워질 수 있으므로 실행 대상을 먼저 확인한다.

## Ego 설치별 Space

Ego 설치 하나는 Space 하나를 맡는다. `[binding]`의 `space`에 Space 선언 하나를 둘 수 있다.
선언은 `[browser.live.ego.space]`와 같은 키를 쓴다. `name`과 `profile`은 그 Profile
(`profiles()`의 `id`)에 Space를 만들거나 이어 연다. `agent_space_id`는 이미 있는
agent Space를 번호로 재개한다. `operator_space_id`는 운영자가 만든 Space를 Keeper가
요청할 때 claim하는 선언이다. `space`를 생략하면 `[browser.live.ego.space]`를 쓴다.
둘 다 없으면 그 설치는 시작하지 않는다. 잘못된 값은 저장·Attach 전에 거절하고 기본값으로
바꾸지 않는다. Space를 여럿 쓰려면 설치를 여럿 둔다. 실행 파일은 기존 host 설정을 유지한다.
서로 다른 Space의 연결은 함께 표시되며 정확한 `clientId`로 해당 worker에만 보낸다.
같은 client 또는 같은 native Space를 여러 controller가 광고하면 입력 전에 거절한다.
live publisher 관측이 실패했거나 아직 준비되지 않았으면 다른 Ego controller가
숨겨져 있을 수 있으므로 명시한 Ego 연결과 document read도 거절한다.
Space ID는 이 workspace가 사용하는 단일 Ego native runtime 안의 식별자다.

`browser-masc` 설치도 같은 `space` 선언을 쓴다. 기본값은 `[browser.live.masc.space]`에서 읽고,
Profile은 `Default` 하나뿐이다. Space 번호와 충돌은 브라우저마다 따로 본다.

선언 예제와 종료 의미는 [Browser 패키지 안내](../../addons/browser/README.md)를
따른다. `run_id`는 격리 권한이나 ACL이 아니다. 자신의 새 Space를
끝낼 때만 확인된 `finish_space` 영수증을 남기고 해당 설치를 detach한다.

## 도구 Hook 선택

Browser 패키지는 `bash scripts/install-local-build.sh` 한 번으로 설치된다. 이 스크립트는
Add-on 실행 파일 3개(`masc-native-addon-launcher`, `masc-browser-addon-worker`,
`masc-addon-worker`)를 masc와 같은 prefix에 설치한다. 그리고 새로 설치한 masc로
`masc browser-lane-setup --mode addon`을 실행한다. 이 명령은 masc 바이너리에 들어 있는
패키지를 workspace 가 쓰는 browser 출처마다 `.masc/packages/browser-<출처>`에 쓰고, 그 출처의
선언이 없으면 `browser-<출처>.toml`을 만든다. workspace 가 쓰는 출처는 runtime.toml 에 자기 표가
있거나 이번 실행이 그 표를 쓰는 출처다. 출처를 켜고 끄는 것은 그 선언의 `enabled` 하나다. runtime.toml 의 `[browser.*]` 표는 어떻게 띄울지만 담고
`enabled` 키를 받지 않는다. 표가 없는 출처의 선언은 시작하지 못하고, 패키지 줄이 그 이유를 보여
준다. 이미 있는 선언은 바꾸지 않는다. Add-on이 필요 없으면 `--no-browser-addon`을 준다. 그러면 실행
파일을 빌드·설치하지 않고 선언도 그대로 두며, 브라우저 경로는 동작하지 않는다. 선택한 prefix를
서버 프로세스의 `PATH`에 포함한다. release
다운로드에는 이 실행 파일이 없다. 자세한 내용은 [Browser 패키지 안내](../../addons/browser/README.md)를 따른다.

패키지의 `[world.tools]`에 `hooks = ["validate_input", "validate_output"]`을
선언하면 도구 호출 전 입력과 호출 후 성공 응답을 각각 검증한다. 설치 TOML의
최상위 `tool_hooks` 배열로 그 설치만 덮어쓸 수 있다.

```toml
id = "checked-browser"
run_id = "browser-work"
manifest_path = "../packages/browser-ego/lane.toml"
tool_hooks = ["validate_input", "validate_output"]

[binding]
sources = []
```

키를 생략하면 패키지 선택을 따르고, `tool_hooks = []`이면 두 선택 검사를 끈다.
각 Hook은 따로 선택할 수 있다. 입력 검사는 dispatch 전에 거절한다. 출력 검사는
성공 응답의 `structuredContent`를 해당 worker가 광고한 `outputSchema`와 비교한다.
응답이 잘못됐으면 이미 수행된 조작의 결과는 불확실하며 재전송하지 않는다.
실패 응답은 원래 실패·효과 metadata를 유지한다.

선택한 Hook의 스키마는 지원되는 명시적 JSON Schema subset을 사용한다.
객체는 `additionalProperties` 정책을 명시해야 한다. `true`이면 가변 결과·인자를
허용하면서 선언된 필드와 JSON 유효성을 검사한다. Add-on 행동 봉투는 재귀적으로
닫힌 객체만 허용한다.
선택한 출력 검사가 있으면 **모든 export 도구**에 지원되는 `outputSchema`가 있어야
장착할 수 있다. 임의 JSON Schema 전체 지원을 뜻하지 않는다. Hook 변경은 설치
revision과 worker 교체에 반영된다. 이 선택은 LLM을 호출하거나 모델 route를 바꾸지
않는다.

## LLM Exact Output 선택

패키지가 `[world.exact_outputs.<name>]`으로 선언한 모델 출력은 설치 TOML의
최상위 `exact_outputs` 배열에서 따로 선택한다. 키를 생략하면 패키지에 선언된
출력 전체를 사용하고, `exact_outputs = []`이면 해당 설치의 모든 Exact Output을
끈다. 예를 들어 `plan`과 `extract`를 선언한 패키지에서 다음 설정은 `plan`만
선택하고 선택적인 도구 입력·출력 검사는 끈다.

```toml
id = "planner"
run_id = "planner-work"
manifest_path = "../packages/planner/lane.toml"
exact_outputs = ["plan"]
tool_hooks = []

[binding]
sources = []
```

이 예제는 `plan`을 선언한 도구 패키지를 가정한다.
선택 배열에는 패키지가 선언한 이름만 한 번씩 쓴다. 스키마나 모델·자격 증명을
설치 배열에서 주입할 수 없다. 이름 순서는 패키지 순서로 정규화하며, 유효 선택이
같으면 worker revision도 같다. 선택을 바꾸면 설치 revision에 반영돼 기존 worker와
교체 worker를 구분한다. 이 설정은 `tool_hooks`와 observation sampling의
`model_access`를 바꾸지 않는다. 권한과 필수 wire 검증도 그대로 적용한다.

설치의 유효 패키지에 허용된 출력만 남긴다. 공용 Exact-output 실행기는 native와
container worker의 비공개 host 요청 포트에 연결된다. `exact_outputs = []`이면 그 설치에
host 요청 포트를 만들지 않고 모델 호출도 하지 않는다. 패키지 worker가 요청 목록과 결과
소비 포트를 구현해야 실제로 사용한다.

브라우저 패키지(`service = "browser"`)는 Exact Output과 operator asks를 선언할 수 없다.
브라우저 worker는 host 요청 포트를 열지 않으므로, 선언하면 manifest를 읽을 때 거절한다.

### Browser의 도구 검사 선택

`browser-lane-setup`이 만든 출처별 선언에 `tool_hooks` 배열을 더한다. `manifest_path`는
setup이 쓴 값을 그대로 둔다.

```toml
id = "browser-ego"
enabled = true
run_id = "browser-ego"
manifest_path = "/absolute/path/to/workspace/.masc/packages/browser-ego/lane.toml"
tool_hooks = ["validate_input", "validate_output"]

[binding]
sources = []
```

| 설정 | 선택 |
| --- | --- |
| `tool_hooks = ["validate_input"]` | dispatch 전 입력 스키마 검사 |
| `tool_hooks = ["validate_output"]` | 성공 응답 스키마 검사 |
| `tool_hooks = ["validate_input", "validate_output"]` | 두 도구 검사 |
| `tool_hooks = []` | 선택적인 도구 검사 끄기 |

배열을 생략하면 패키지 기본 선택을 따른다. 지원 기능은 연결된 backend의 inventory로
확인한다. 배열을 비워도 caller 권한·worker incarnation·필수 wire decode·문서와
viewport 결속·정리 검사는 계속 적용된다. Hook을 임의 코드로 삽입하는 설정은 없으며,
현재 제공하는 middleware 이름만 선택할 수 있다.

완료된 다운로드는 이 선택과 별개로 호스트가 산출물로 보관한다.
원본 응답 기록 뒤 파일 전달을 끝내고, 그 최종 응답에 선택한 출력 검증을 적용한다.
`tool_hooks = []`에서도 같은 파일 권한·전달·정리 경계를 거친다.
전달이 끝난 응답은 worker 경로 대신 `keeper_artifact_read` 참조를 제공한다.

## 반영 시점과 화면 읽기

서버 시작 시 한 번 읽고, 기존 maintenance cadence를 쓰는 독립 Pulse에서 다시 읽는다.
간격은 `runtime.toml` 의 `[maintenance] pulse_interval_sec` 를 같이 쓴다(빌드 값 60초).
소유한 worker의 정리가 끝나면 추가 재조정을 알린다. 파일 저장 즉시 실행되는 watcher나
Keeper 턴의 필수 선행조건은 없다. Dashboard의 Refresh는 현재 결과를 읽는 동작이다.
worker 시작이나 복구 의존성이 실패하면 기존 maintenance cadence에서 다시 시도하며,
실패 자체로 즉시 재시도 루프를 만들지 않는다.

| 표시 | 의미 |
|---|---|
| `desired_revision` | 읽기에 성공한 선언·해석된 패키지·binding의 의미적 revision |
| `applied_revision` | 현재 인스턴스에 연결된 설치 revision. 없으면 아직 적용 전 |
| `phase` | 해당 인스턴스의 attached / observing / failed / detaching / detached 상태 |
| `configuration.complete` | 설정 파일 목록과 읽기의 완전성. 모든 선언의 유효성이나 관측 성공을 뜻하지 않음 |
| `configuration.issues` | source 파일 경로와 함께 표시하는 읽기·파싱·검증·적용 오류 |

원하는 revision이 적용돼도 관측은 실패할 수 있다. 파싱 오류는 파일 자체를 읽은 경우
`complete=true`와 함께 나타날 수 있다. 오류가 있는 파일은 원하는 선언 목록에서 빠져도
이전에 설치한 인스턴스와 그 설정 경로·revision은 계속 표시된다.

## 변경과 제거

같은 디렉터리에서 파일 이름, 주석, 테이블 키 순서만 바꾸면 설치 revision은 유지된다.
큰 호스트 결과를 이어 읽는 도중에 등록 파일 이름을 바꿔도 그 결과의 주소를 유지한다.
영속 설치는 교체 워커도 이어 읽는다. 권한과 입력은 읽을 때마다 확인한다.
배열 순서, binding, run ID, 해석된 package 변경은 revision에 반영된다. 코드나 이미지 내용의
변경은 manifest의 revision과 이미지 참조에 명시해야 한다. 선언 해시는 관측 결과나 산출물 해시가 아니다.

잘못된 TOML·알 수 없는 필드·잘못된 source는 오류로 남기고 해당 기존 설치를 보존한다.
같은 `id`가 여러 파일에 있으면 임의의 파일을 선택하지 않는다. 디렉터리나 파일을 읽지 못한
불완전한 목록으로 삭제를 추론하지 않는다. binding에는 문자열·정수·유한 실수·불리언·배열·테이블을
쓸 수 있다. TOML 날짜·시각 값은 직접 지원하지 않으므로 필요한 경우 명시적인 문자열로 쓴다.

유효한 설정 변경은 기존 관측 worker를 제거하고 정리를 확인한 뒤 새 인스턴스로 반영한다.
그동안 기존 Keeper·MSX·Browser owner는 계속 자신의 lifecycle을 유지한다. 새 관측 worker의
시작이나 관측 성공까지 이전 worker가 유지되는 무중단 교체를 보장하는 것은 아니다.

선언 파일을 제거하면 다음 완전한 설정 읽기에서 해당 설치를 detach한다. 디렉터리 자체가 없는
경우도 비어 있는 설정으로 취급한다. 제거 대상은 그 선언이 소유한 관측 worker이며, 기존 환경
owner나 다른 설치를 종료하지 않는다. 과거 관측과 이미 보존한 선택 근거는 남는다.

선언 파일은 Dashboard의 **등록 해제**나 `masc_lane_declaration_save` 도구의 `mode="remove"`로
지운다. 꺼 둔 선언과 잘못된 선언도 지울 수 있다. 읽은 뒤에 파일이 바뀌었으면 지우지 않는다.
요청과 답은 [공통 선언 편집 가이드](lane-declaration-editor.md)에 있다.

`masc_lane_detach` 도구는 돌고 있는 인스턴스를 가리킨다. TOML로 관리되는 설치라면 일치하는
선언 파일도 제거한다. 그래야 다음 재조정에서 다시 설치되지 않는다.
선언이 이미 다른 revision으로 바뀌었거나 ID가 중복되어 소유권이 불명확하거나 선언이 잘못됐으면
그 파일을 임의로 지우지 않고 오류를 반환한다. 이때는 선언을 고치거나 `mode="remove"`로 지운다.
제거 중 새로 저장된 파일을 이전 revision으로 간주해 지우지 않도록, 실제 제거 대상을 분리한 뒤
검증한다. 수동 Attach로 만든 설치는 TOML 관리 대상으로 편입되지 않는다.

서버 재시작 후에는 보존한 인스턴스의 worker 정리를 확인한 뒤 선언을 다시 적용한다.
create 영수증에 container ID가 남지 않았어도 해당 인스턴스의 정확한 container 이름으로 찾고
소유권 label과 ID를 검증한다. Docker 조회가 실패하거나 소유권을 확인할 수 없으면 정리 완료로
표시하지 않는다. 재시작 복구가 관측 이력의 삭제를 뜻하지는 않는다.

## 패키지에 포함된 Skill

패키지의 `lane.toml`은 선택적으로 다음 선언을 지원한다. 설치 파일의 `[binding]`에 쓰는 설정은 아니다.

```toml
[world.skills]
directory = "skills"
```

`directory`는 패키지 루트 아래의 Skill source 디렉터리다. 각 Skill은 기존 MASC 파서가 읽는
`skills/<skill-name>/SKILL.md` 구조를 따른다. 본문이 참조하는 스크립트와 문서는 그 Skill 디렉터리
아래에 둔다. [DOS 놀이 Skill](../../addons/dos-machine/skills/dos-play/SKILL.md)은 실제 예제다.

설치된 패키지의 source는 기존 Skill snapshot service에 read-only로 추가된다. 원래 설정한
Skill source와 순서를 보존하며 `runtime.toml`이나 Keeper instructions를 수정하지 않는다.
선언형 설치의 source identity는 선언 ID에 묶이므로 worker 교체로 새 이름을 만들지 않는다.
수동 설치는 해당 instance에 묶인다. 실제 선택에는 카탈로그가 돌려준 정확한 Skill reference를 쓴다.

Keeper는 기존 `keeper_skill`로 본문을 읽고, 같은 reference에 `file`을 지정해
Skill 디렉터리 안의 스크립트나 참조 문서(예: `references/notes.md`)를 읽을 수 있다. 리소스는 Skill 파일
상한(1 MiB)까지 읽는다. 인라인 tool-result 경계(16 KiB)를 넘는 파일은 미리보기가 붙은 artifact
handle로 돌아오고, 상한을 넘는 파일은 크기와 상한을 담은 오류로 거절된다. `[skills]` 설정이 없으면
패키지 source의 이용 불가를 진단하며 임의의 한도를 만들지 않는다. 기존 Keeper의 Skill 선택과
도구 실행 제어는 그대로 적용된다.

`content_revision`은 정확한 `SKILL.md` bytes에서 기존 Skill 규칙으로 만든 불투명한 식별자다.
도메인 구분을 포함한 해시이므로 원문만의 SHA-256과 같다고 해석하지 않는다. 스크립트·참조 파일은 이 revision에
포함되지 않고 요청 시 읽은 bytes와 별도의 SHA-256을 돌려준다. 읽기가 스크립트 실행이나 sandbox
mount 확장을 뜻하지 않는다. 예제 스크립트는 명시적으로 선택한 관측의 좌표만 출력하며 머신을
생성·조작하지 않는다.

잘못된 Skill 문서는 새 카탈로그에서 진단하고 제외하되 다른 Skill과 Keeper 활동을 막지 않는다.
detach가 확인되면 해당 source는 이후 discovery에서 빠진다. 이미 턴에 고정된 Skill 본문을
소급해서 지우지 않는다. 이것은 실제 모델의 Skill 활용·게임 플레이를 증명하는 조건과 별개다.
선언부터 카탈로그·원문 reader까지의 기능 테스트는 CI에서 검증하며, 실제 Keeper 활용은 후속 실측이다.

## Add-on 도구의 지연 로딩

설치가 내보내는 도구는 Keeper의 Agent Core 실행에서 `keeper_tool_search`로 필요할 때
로딩한다. 처음에는 검색 목록에 이름이 나타나며, 선택한 도구의 스키마가 같은 실행의 다음
모델 요청부터 전달된다. Browser 서비스(`service = "browser"`) 패키지의 export 는
공개 도구가 아니라서 이 목록에 오르지 않는다. Keeper 는 host 의 `Browser*` 도구를 쓰고,
host 가 고른 설치의 export 를 그 신원으로 부른다.
Browser 서비스 패키지는 `browser_backend` 로 자기 worker 가 맡는 browser 출처 하나를 적는다
(ego lite 는 `ego`, masc 가 직접 띄우는 Chromium 은 `masc`). 이 키가 없는 browser 패키지는
manifest 오류다. masc 가 가진 패키지는 `browser-ego` 와 `browser-masc` 다. 한 출처는 붙은 설치 하나만 맡는다. 맡은 설치가 없거나 둘이면 그 출처만 쓰지 못하고, 다른
출처는 그대로 쓴다. live 출처를 두 설치가 맡으면 그 두 설치가 올린 연결은 쓰지 않는다. 연결은 자기가
어느 출처에서 왔는지 말하지 않기 때문이다.
설치별 도구 접근 권한과 Keeper의 `tool_deny`는 검색 전에 적용한다.

공식 클라이언트 연결에도 같은 지연 로딩 계획을 전달한다. Codex에는 `deferLoading`을,
Claude Code에는 기본 도구 검색 정책을 사용한다. 호스트가 클라이언트에 전체 스키마를
등록하는 것과 모델의 첫 요청에 스키마를 싣는 것은 별개다.

실행 도중 도구 목록을 늘릴 수 없는 런타임에는 기존처럼 전체 스키마를 전달한다.
로딩된 도구도 원래 설치와 export 세대에 묶인다. 끄거나 교체한 설치를 이름만으로
다시 찾아 실행하지 않으며, 새 턴의 도구 검색은 현재 장착된 설치를 반영한다.

### 누가 받나

`callers`는 내보낸 도구를 누가 보고 부르는지 정한다.

```toml
[world.tools]
export = ["inbox_read", "inbox_send"]
callers = "keeper"
```

| 값 | 받는 쪽 |
| --- | --- |
| `any` | 설치를 볼 수 있는 Keeper와 masc MCP 서버에 붙은 에이전트. 적지 않으면 이 값이다. |
| `keeper` | Keeper만 |
| `keeper_with_mac_apps` | 설정이 `[keeper.tools] mac_apps = true`인 Keeper만. 다른 Keeper의 턴에는 패키지의 Skill도 들어가지 않는다. `read_tools`에 없는 도구는 부를 때마다 [승인을 거친다](#부를-때마다-승인받는-도구). |

### 읽기만 하는 도구

남의 글을 읽은 대화에서 Keeper가 도구를 부르면 승인을 물을 수 있다(Patchbay `[[outside_text]]`).
내보낸 도구는 무엇을 하는지 알 수 없어 바깥에 쓰는 일(`writes_outside`)로 다룬다.
읽기만 하는 도구는 `read_tools`에 적으면 묻지 않는다.

```toml
[world.tools]
export = ["inbox_read", "inbox_send"]
read_tools = ["inbox_read"]
```

- 부르면 아무것도 바뀌지 않고, 부른 쪽이 준 값을 작업자 밖으로 내보내지 않는 도구만 적는다.
- **밖에 쓰는 도구를 잘못 적으면 묻지 않고 실행된다.** masc는 적힌 내용이 맞는지 확인하지 않는다.
- 남의 글을 읽은 대화만이 아니라 보통 대화의 Auto 승인도 묻지 않게 된다.
- Keeper가 고칠 수 없는 곳에 둔 패키지에만 적는다. 패키지 파일을 고칠 수 있는 Keeper는 이 목록도 고칠 수 있다.
- `export`에 없는 이름, 같은 이름 두 번은 거절한다.
- `operator_authority = true`인 공유 설치에만 적용된다. 표시가 없는 선언이나 손으로 붙인 패키지에서는
  지금처럼 묻는다.
- 작업자의 `readOnlyHint`와 `lane_tool_effects` 응답으로는 바뀌지 않는다.
- 읽은 글의 글쓴이는 그대로 기록된다. 그 뒤에 밖으로 나가는 일은 계속 묻는다.
- 이 키를 읽는 서버를 먼저 설치한다. 이전 서버는 `[world.tools]`에 모르는 키가 있는 패키지를 거절한다.

### 부를 때마다 승인받는 도구

`callers = "keeper_with_mac_apps"`인 패키지에서 `read_tools`에 없는 도구가 여기에 든다.
Patchbay 규칙이 없어도, Keeper의 승인 설정이 무엇이어도 부를 때마다 판정 모델이 먼저 보고, 정하지 못하면 사람이 정한다.
masc MCP 서버에서는 물을 곳이 없어 이 도구를 내주지 않는다.

인자에 작업자만 아는 번호가 들어가면 승인하는 쪽은 무엇을 하는 호출인지 알 수 없다.
그래서 작업자는 `tools/list`에 `lane_explain` 도구를 넣고 `inputSchema`에
`"x-io.github.jeong-sik/masc.explained-calls": {"version": 1}`을 선언한다.
호스트는 승인을 묻기 전에 `lane_call`과 같은 `tool`, `arguments`, `caller`로 이 도구를 부른다.
작업자는 그 일을 하지 않고, 번호 옆에 뜻을 적은 인자를 `structuredContent`로 답한다.

```json
{
  "arguments": {"window": "412, of Notes", "steps": [{"kind": "click", "element": "[17] button \"Save\""}]},
  "window": {"app": "Notes", "title": "Slow bread"}
}
```

- 뜻이 같은 호출에는 늘 같은 `arguments`를 답한다. 승인된 뒤 다시 부를 때 이 값이 다르면 새로 묻는다.
- 창 제목처럼 저절로 바뀌는 것은 `window`에 적는다. 창이 아직 없으면 `window`를 뺀다.
- 할 수 없는 호출이면 `isError`와 까닭을 답한다. 그러면 아무에게도 묻지 않고, Keeper가 그 까닭을 읽는다.
- 이 답을 기다리는 동안 호스트는 같은 작업자에게 다른 호출을 보내지 않는다. 바로 답할 수 있는 것만 담는다.
- `lane_explain`이 없는 작업자의 호출은 인자를 그대로 보여 준다.

### 답에 파일 넣기

도구가 만든 파일은 답의 `content`에 `resource` 항목으로 넣는다. 종류는 가리지 않는다.
`blob`에는 파일을 표준 base64로 적는다. 줄을 바꾸지 않고, 끝의 `=`도 빼지 않는다.

```json
{
  "content": [
    {"type": "text", "text": "보고서를 만들었다."},
    {"type": "resource", "resource": {
      "uri": "file:///reports/december.pdf",
      "mimeType": "application/pdf",
      "blob": "JVBERi0xLjcK..."
    }}
  ]
}
```

서버는 파일을 저장하고 그 자리에 글 두 개를 넣는다. Keeper는 이 글만 읽는다. 파일 내용은 모델에게 가지 않는다.

```text
File file:///reports/december.pdf (application/pdf, 48213 bytes) is stored. keeper_artifact_transfer action=materialize writes it to a path in your sandbox; pass the sha256 below as its artifact.
[masc:blob sha256=<64자리 16진수> bytes=48213 mime=application/pdf preview=""]
```

Keeper는 이 sha256으로 파일을 자기 작업 폴더에 꺼낸다. 그다음 대화에 붙이거나 게시한다.

- `resource`에는 이름 칸이 없어서 Keeper가 `uri`를 이름으로 읽는다. 파일 이름이 보이게 적는다.
- `mimeType`이 없으면 `no type given`이라고 알리고 `application/octet-stream`으로 저장한다.
- 파일 하나는 32 MiB까지다. 더 크거나 base64가 잘못된 파일은 저장하지 않고, 그 자리에 까닭을 적는다.
  답의 나머지는 그대로 전한다.
- base64는 파일보다 3분의 1 길다. 답 전체가 `[resources] max_reply_bytes`를 넘으면 연결이 끊기고 작업자가 멈춘다.
  Keeper는 그 호출이 어떻게 끝났는지 알 수 없다. 가장 큰 파일이 들어가도록 값을 정한다.
- 실패한 답(`"isError": true`)에 든 파일도 저장한다.
- 모델이 봐야 하는 그림은 `image` 항목으로 넣는다. `resource`로 넣은 그림은 파일로만 남는다.
- `image`는 Keeper의 답에 첨부로 붙는다. 창을 찍은 그림처럼 Keeper만 보면 되는 것에는
  `"annotations": {"audience": ["assistant"]}`를 적는다. 그 그림도 저장되고 도구 호출 화면에 보이지만 답에는 붙지 않는다.

### 인자로 저장된 파일 받기

masc는 긴 도구 결과, 내려받은 파일, 첨부를 저장해 둔다. Keeper는 앞의 둘을 sha256으로, 첨부를 `att_`로 시작하는 ID로 안다.
도구가 이런 파일을 받으려면 `inputSchema`에서 그 인자에 표시를 단다.

```json
"page": {
  "type": "string",
  "description": "The sha256 of a saved page.",
  "x-io.github.jeong-sik/masc.stored-file": {"max_bytes": 1048576}
}
```

Keeper가 이 도구를 부르면 서버가 파일을 읽어 `lane_call`의 `files`에 넣는다. 인자에는 Keeper가 적은 값이 그대로 남는다.

```json
{
  "tool": "import_page",
  "arguments": {"page": "<Keeper가 적은 값>"},
  "caller": {"kind": "keeper", "name": "designer"},
  "files": {"<Keeper가 적은 값>": {"mime_type": "image/png", "data": "<base64>"}}
}
```

한 번에 여러 파일을 받으려면 목록에 든 항목에 표시를 단다.

```json
"pictures": {
  "type": "array",
  "items": {
    "type": "object",
    "properties": {
      "name": {"type": "string"},
      "artifact": {"type": "string", "x-io.github.jeong-sik/masc.stored-file": {"max_bytes": 33554432}}
    },
    "additionalProperties": false
  }
}
```

- 표시는 `"type": "string"`인 자리에만 단다. `properties`와 `items` 안이면 몇 겹이든 된다. `oneOf` 안에는 달지 못한다.
- `max_bytes`는 이 표시로 한 번에 받을 수 있는 크기다. 목록이면 그 안의 파일을 모두 합친 크기다. 1부터 33554432(32 MiB)까지 적는다.
- `invocation = "host_context"`인 패키지에서만 쓴다.
- Keeper의 모델은 이 표시를 보지 못한다. 무엇을 보내야 하는지는 `description`에 적는다.
- 표시를 잘못 달았거나 서버가 모르는 `x-io.github.jeong-sik/masc.` 표시가 있으면 작업자를 시작하지 않는다.
- 인자는 객체로 적는다. `"page": "string"`처럼 한 낱말로 적으면 표시를 달 자리가 없고, 작업자도 시작하지 않는다.
- 부른 Keeper가 읽을 수 있는 파일만 넘긴다. 다른 Keeper가 아직 올리지 않은 첨부와 Keeper가 아닌 쪽의 호출은 거절한다.
- 한 호출에 같은 파일을 두 번 적으면 `files`에는 한 번만 들어가고, 크기도 한 번만 센다.
- 파일이 없거나 `max_bytes`를 넘으면 작업자를 부르지 않고 Keeper에게 까닭을 알린다. 목록이면 `pictures/1/artifact`처럼 어느 항목인지 적는다. 승인을 묻기 전에 먼저 확인한다. 승인을 기다리는 동안 파일이 지워지면 승인한 뒤에 거절한다.
- 승인을 묻는 화면에는 첨부의 이름과 크기가 보인다. 도구 결과와 내려받은 파일에는 이름이 없어서 sha256 앞 12자와 크기가 보인다.
- `mime_type`은 서버가 파일 내용을 보고 적는다. 알아보지 못한 파일은 `application/octet-stream`이다. HTML도 그렇다.
- 이 표시를 읽는 서버를 먼저 설치한다. 이전 서버는 `validate_input`을 고른 패키지를 거절하고, 고르지 않은 패키지에는 파일을 넘기지 않는다.

### 부른 모델 알기

누가 만들었는지 기록하는 작업자는 부른 Keeper가 쓰는 모델을 알아야 한다. 도구 인자로 물으면 모델이 제 이름을 짐작해 적는다.
`invocation = "host_context"`인 패키지의 작업자가 `tools/list`에 든 `lane_call`의 `inputSchema`에
`"x-io.github.jeong-sik/masc.caller-model": {"version": 1}`을 선언하면, 호스트가 봉투에 `model`을 넣는다.

```json
{"tool": "import_page", "arguments": {}, "caller": {"kind": "keeper", "name": "designer"}, "model": "claude-opus-5-6"}
```

- 값은 이 호출을 한 모델이다. 호스트가 실행 환경에 청한 이름이다. 한 턴이 도중에 다른 모델이나 실행 환경으로 넘어가면 그쪽의 모델이 된다.
- 실행 환경이 모델을 스스로 고르면 `model`이 없다. Keeper가 아닌 쪽이 부를 때와 브라우저 도구로 부를 때도 없다. 작업자는 모른다고 기록한다.
- 선언하지 않은 작업자에게는 보내지 않는다. 이 선언을 모르는 이전 서버에서는 `model`이 없을 뿐 그대로 돈다.

### 같은 턴에서 교체된 작업자의 상태 확인

운영자가 선언한 공유 설치는 다음처럼 패키지의 상태 조회와 재확인할 도구를 지정할 수 있다.
이 설정을 읽는 서버를 먼저 설치한다. 양쪽 패키지가 모두 같은 규약을 선언한 뒤부터 적용된다.

```toml
[world.state]
mode = "persistent"
[world.tools]
invocation = "host_context"
export = ["radio_status", "radio_search", "radio_speak", "radio_play"]
replacement_check = { read = "radio_status", scope = "channel", revision = "queue_revision", tools = ["radio_search", "radio_speak", "radio_play"] }
```

Keeper가 이전 연결로 보낸 요청이 실행 전에 거절되면 현재 도구 목록을 다시 읽는다.
설치 ID, 실행 ID, 선언 경로, 패키지 ID, 바인딩, 도구 Hook과 재확인 규약이 일치해야 한다.
해당 턴에서 허용한 도구 두 개와 현재 도구의 정의가 각각 같아야 하며, 상태 조회에는
`readOnlyHint = true`와 두 연결의 비공개 `lane_tool_effects` 응답에서 확인한
`reads_only` 선언이 모두 필요하다. 설치가 사라졌거나 이름이 충돌하면 호출을 넘기지 않는다.

호스트는 연결할 때 `initialize`와 `tools/list`를 처리한 뒤 도구를 Keeper에게 내준다.
`tools/list`의 `lane_tool_effects` 도구가 action이나 export 이름에 포함되지 않고
`inputSchema`에 `"x-io.github.jeong-sik/masc.observation-effects": {"version": 1}`을
선언하면, 호스트는 도구를 내주기 전에 `lane_tool_effects`도 호출한다.
이 핸드셰이크로 준비를 확인하는 작업자는 현재 컨트롤러에 응답을 보낸 뒤에 Keeper를 부른다.
연결이 바뀌면 새 컨트롤러의 핸드셰이크를 기다린다.

호스트와 작업자는 메시지를 한 번에 하나씩 주고받는다. 답이 늦는 호출 하나가 뒤의 호출을
모두 세운다. 오래 걸리는 일이 있는 작업자는 `tools/list`에 `lane_wait` 도구를 넣고
`inputSchema`에 `"x-io.github.jeong-sik/masc.unfinished-calls": {"version": 1}`을 선언한다.
그러면 끝나지 않은 호출에 `_meta`의 `"io.github.jeong-sik/masc.unfinished-call": <번호>`로
답할 수 있다. 호스트는 기다리던 다른 호출을 먼저 보낸 뒤 `lane_wait`에 `{"ticket": <번호>}`를
물어, 번호표가 아닌 답이 올 때까지 되풀이한다. 작업자는 그 물음에 끝난 답을 주거나, 잠깐
기다린 뒤 같은 번호표를 다시 준다. export한 도구와 `lane_operator`의 호출에만 쓴다.
전송된 호출을 취소해 호스트가 연결을 닫으면, 같은 연결의 다른 대기 호출도 결과를 알 수 없다는 오류를 받는다.
OCaml 작업자는 `Lane_worker_server.run ~unfinished`로 이것을 켠다.

조회는 새 작업자가 응답한다. 다른 도구는 먼저 `scope`에 지정한 필드만으로 조회한다.
새 작업자의 `structuredContent` 최상위에 있는 리비전과 요청의 리비전이 다르거나 누락되면
원래 동작을 실행하지 않고 조회 내용을 돌려준다. Keeper는 대기열을 확인하고 필요할 때만
현재 리비전을 담아 새로 요청한다. 작업자는 리비전을 실행 세대와 호출자, 대상과 상태에
묶는다. 라디오는 검색을 시작할 때 검사하고 송출은 비동기 준비 후 대기열 저장 직전에도
다시 검사한다. 조회를 포함해 전송 결과가 불명인 호출은 자동으로 재시도하지 않는다.

## 패키지가 선언하는 exact output

패키지는 host에게 받고 싶은 출력 형식을 이름 붙여 선언할 수 있다. 답의 JSON Schema는 패키지 안의 파일이다.

```toml
[world]
exact_protocol = 1

[world.exact_outputs.author]
description = "운영자에게 낼 문제를 만듭니다."
schema = "schemas/author.json"
```

- `description` 은 모델이 무슨 일을 하는지 운영자에게 알리는 한 줄이다. 「모델」 화면의 내부 작업에서 이름 아래에 보이고, 접어 둔 작업을 여는 버튼에도 쓰이니 짧게 적는다. 모델에게는 보내지 않는다. 적은 말 그대로 보이고 화면 언어에 따라 바뀌지 않는다. 생략하면 이름만 보인다. 비어 있거나 줄이 나뉜 글은 거절한다.
- exact output 을 선언한 패키지는 `[world]` 의 `exact_protocol` 에 자기가 쓰인 Exact 규약 판을 정수로 적는다. 규약은 host 요청 목록과 결과 전달, Exact submit·status 의 답이다. 지금 판은 1 이다.
- 서버는 자기 판과 같은 패키지만 붙인다. 판이 없거나 다르면 manifest 를 거절하고, 거절 문장에 두 판을 적는다. exact output 이 없는 패키지에 판이 있어도 거절한다.
- 이름은 `a-z`, `0-9`, `_` 로 쓰고 소문자로 시작한다.
- `schema` 는 패키지 루트 기준 상대 경로다. symlink 를 풀어도 패키지 안이어야 한다.
- `route` 는 출력별 전달 방식이다. 생략하거나 `"lane_or_patch"` 로 지정하면 설치에 연결된
  모델 레인을 쓰고, 레인 표가 없을 때 Patchbay에 묻는다. `"patch"` 를 지정하면
  walk만 답할 수 있다. 실행 중인 레지스트리에 해당 레인의 표가 있으면 꺼진 표도
  충돌로 처리한다. 호스트는 모델에 전송하지 않고 `not_allowed` 를 돌려준다.
  기존 레인의 응답도 대신 쓰지 않는다. 레지스트리를 읽을 수 없으면 다음 확인까지 기다린다.
- 파일은 지원되는 출력 schema 검사를 통과하고 object를 설명해야 한다. object마다
  명시적인 `additionalProperties` 정책이 필요하며, 출력 계약은 `true`도 허용한다.
- description, schema, route와 요청별 schema 권한은 패키지 값에 들어간다. 선언을 추가·수정·삭제하면
  설치 revision이 바뀐다. 이 표가 없는 패키지는 revision이 그대로다.

요청마다 다른 모델 응답 schema를 사용하는 SDK 패키지는 해당 출력에만 권한을 선언한다.

```toml
[world.exact_outputs.extract]
schema = "schemas/extract-baseline.json"
request_schema = true
```

`request_schema`를 생략하거나 `false`로 두면 패키지 schema만 사용한다. `true`는
worker 요청의 선택적인 `schema` JSON object를 모델 요구사항으로 쓸 수 있게 한다.
이 경우에도 패키지 baseline은 항상 검사한다. 추가로 요청 schema의 필수 object 키,
방문한 기본 타입과 `anyOf`를 부분 검사한다. `$ref`, 배열 items, enum 등 전체 dialect의
검증은 결과를 사용하는 SDK가 맡는다. 이 부분 검사를 전체 JSON Schema 검증으로
해석하면 안 된다. 모델 경로는 기존 `Json_syntax` Exact Output runner를 재사용한다.

설치의 `exact_outputs` 선택은 이 패키지 권한을 보존하며 새 권한을 만들지 않는다.
입력·출력 tool hook의 선택은 이 모델 권한과 별개다. Worker 설정에도 baseline과 권한을
함께 고정하므로, 권한 변경은 이전 incarnation의 요청에 조용히 적용되지 않는다.

어떤 모델로 답을 받을지는 운영자가 설치마다 정한다. 켜 둔 설치가 선언한 출력은 표가 없어도 「모델」 화면의
「내부 작업」에 나온다. 거기서 모델을 고르거나 기본 순서를 따르게 하면 `runtime.toml` 에 표가 생긴다. 직접 적을
때는 이렇게 쓴다.

```toml
[runtime.addon_exact_lanes.operator-quiz.author]
steps = [
  { service = "glm-coding", model = "glm-5.3" },
  { service = "claude-code", model = "claude-haiku-5-5" },
]
max_output_tokens = 8192
```

- 첫 키는 설치 선언의 `id`, 둘째 키는 출력 이름이다. 선언 `id` 가 bare key 가 아니면 따옴표로 감싼다.
- 표의 키와 규칙은 `[runtime.exact_output_lanes.<작업>]` 과 같다([참고 문서](../RUNTIME-TOML-REFERENCE.md#runtimeaddon_exact_lanesdeclarationoutput)). `enabled`, `steps`, `max_output_tokens` 를 쓴다.
- `steps` 는 답할 모델의 순서다. 칸마다 서비스와 모델을 적고, 그 서비스의 계정이 적힌 순서대로 답한다. `steps` 가 없는 표는 기본 순서를 따른다.
- 공식 클라이언트 계정은 `[providers.<계정>]` 에 `max-concurrent` 를 적는다. 부를 때마다 이 기계에 프로세스가 하나 뜨기 때문에, 적힌 수만큼만 띄운다. 없으면 로드가 거절된다.
- HTTP 계정은 `exact-body-timeout-s` 를 적는다. 없는 계정을 새로 부르게 하는 저장은 거절된다.
- 출력 스키마를 따로 받지 못하는 ACP 클라이언트도 부를 수 있다. 스키마 안내문을 프롬프트 끝에 붙이고 답의 JSON 을 엄격하게 읽는다.
- add-on lane 은 필수가 아니다. `enabled = false` 로 꺼도 서버는 시작하고, 그 lane 은 `Exact_lane_off` 로 답한다.
- `runtime.toml` 은 설치 선언보다 먼저 읽힌다. 그래서 선언에 없는 이름의 표도 로드된다. 선언된 출력에 표가 없으면 그 lane 은 `Exact_lane_unconfigured` 로 답한다.
- 표가 없는 출력의 요청은 Patchbay 로 나간다. `out.exact:<출력>` 잭에 이어 둔 walk 가 스키마에 맞는 JSON 으로 답하면 그 답이 결과다. 이어 둔 walk 가 없으면 요청은 `lane_unconfigured` 로 기다린다. `enabled = false` 인 표나 부를 모델이 없는 표가 있으면 나가지 않는다. 예시와 기다리는 까닭은 [운영자 퀴즈](operator-quiz.md#패치의-walk-에게-맡기기)에 있다.
- 계정 연결을 끊으면 이 표의 칸에서도 그 계정이 빠지고, 그 계정만 부르던 칸은 칸째 빠진다. 화면은 같이 빠질 칸을 보여 주고 한 번 묻는다. 칸이 하나도 안 남은 표는 기본 순서를 따른다. prompt preset 은 이 표의 `steps`, `enabled`, `max_output_tokens` 를 저장하고 되돌린다.

### host 에게 요청하기

유효한 exact output이나 운영자 질문, 웹 검색, 공유 폴더를 사용하는 패키지 worker는 비공개 도구 둘을 한 번씩 광고해야 한다.
선택한 상태에서 도구가 없거나 중복이면 Ready가 되지 않는다. native와 container가 같은
프로토콜을 쓰며, 두 도구는 export할 수 없다. 선택이 꺼진 상태에서는 도구를 광고해도
host가 호출하지 않는다.

`binding.records`에 읽기 권한이 있고 관측에 모델을 쓰지 않는 패키지는 첫
`lane_observe`로 현재 권한을 받은 뒤에 호스트 요청을 나열한다. 첫 관측이 실패하면
액션 접수와 목록 조회를 보류한다. 다음 관측이 성공하면 보류한 첫 조회를 진행한다.
첫 조회가 끝나기 전에는 `host_requests.waiting_complete`가 `false`이므로 빈 목록만
보고 대기 중인 요청이 없다고 판단할 수 없다.

- `lane_host_requests`: 패키지가 기다리는 요청 전부를 `{"requests": [...]}` 로 돌려준다. 첫 호출에는 인자가 없다.
  - manifest의 `[world]` 테이블에 `host_request_pages = true`가 있는 패키지는 여러 장으로 답한다. 한 장은 기다리는 요청을 request id가 커지는 바이트 순서로, 답 하나의 frame에 들어가는 만큼 싣는다. 출력 형식은 같은 `{"requests": [...]}`다.
  - 새 요청을 준비 중인 워커는 첫 장에만 `{"requests": [], "preparing": true}`처럼 알릴 수 있다. 준비를 마친 요청은 같은 장에 함께 싣는다. 호스트는 현재 목록의 끝에 도달하면 다음 유지보수 주기에 첫 장을 다시 묻는다. 빈 목록만으로는 다시 묻지 않는다. 새 첫 장이 `preparing`을 생략하거나 `false`로 답하면 이 예약은 끝난다. 이어 읽는 장과 한 번에 답하는 패키지는 이 필드를 쓸 수 없다.
  - host 는 장의 마지막 request id 를 `{"after": "id"}` 인자로 넘겨 다음 장을 받고, 빈 장을 받으면 멈춘다. id 가 `after` 보다 크지 않거나 앞 id 보다 크지 않은 장이 오면 그 목록을 거절한다.
  - 혼자서도 frame 에 들어가지 않는 요청은 장에 싣지 않고 다음 요청으로 넘어간다. 패키지는 그 요청에 「너무 큼」 판정을 적어, 묻는 쪽이 끝없이 기다리지 않게 한다.
  - 선언이 없는 패키지는 `after` 인자를 받지 않는다. host 는 한 번만 묻는다.
  - 한 번에 64장까지 읽고 다른 액션과 관측에 차례를 준다. 끝까지 읽기 전에 차례를
    양보하면 마지막 아이디 다음 장부터 이어 읽는다. 전달한 결과가 없으면 다음 유지보수
    주기에 이어 읽는다. 이어 읽기를 예약한 뒤에도 새 알림이 오면 앞쪽 64장을 먼저
    확인하고 보관한 위치로 돌아간다. 앞쪽을 확인하는 중이나 돌아가기 직전에 알림이
    더 오면, 뒷부분을 최대 64장 읽은 뒤 다음 유지보수 주기를 기다리지 않고 앞쪽을
    다시 확인한다.
- `lane_host_result`: `{"request_id", "result"}` 를 받고 `{"accepted": bool}` 로 답한다. 결과를 소비하는 기록을 패키지가 디스크에 쓴 뒤에만 `true` 로 답한다.

패키지가 Exact 결과를 저장하고 `accepted: true`로 답하면 호스트는 같은 설치의
다른 요청이 끝나기 전에도 최신 행을 읽는다. 여러 결과가 연달아 오면 한 번에 읽을 수 있다.
읽는 동안 새 결과가 오면 한 번 더 읽는다. 이때 이미 처리한 요청을 다시 실행하지 않는다.

중간 결과는 대시보드에서 볼 수 있고, 행이 바뀐 출력 포트에 연결된 Patchbay도
알림을 받는다. 이와 별도로 `lane_output`을 읽는 다른 Add-on의 자동 갱신은 마지막
관측까지 미룬다. 관측 도중 모델을 쓰는 독자가 연결되더라도 중간 결과마다 호출되지 않는다.
해당 설치 자체가 `host_sampling`을 사용하면 호스트는 연달아 대기한 목록을 처리한
뒤 한꺼번에 관측한다. 이 경우 중간 결과를 먼저 표시하지 않는다.

설치마다 한 번에 한 목록만 처리한다. 처리 중 들어온 다음 실행 신호는 하나로 합친다.
중간 결과를 보여 주는 설치는 현재 처리가 끝나면 마지막 관측을 먼저 시도한 뒤
대기 중인 동작과 다음 목록을 처리한다.
따라서 대시보드에서 먼저 끝난 행을 보는 동안 `host_requests`에는 직전 회차의 대기가
보일 수 있다. 행의 변경과 회차 완료는 서로 다른 시점에 기록한다.
결정 규칙은 [호스트 진행 상태 전이](../../proofs/lane_host_progress/LaneHostProgressLaws.v)에서 추출한다.

요청 하나는 다음과 같다. 다른 키, 빈 id, 메시지가 없는 요청은 거절된다.

```json
{"kind": "exact_output", "request_id": "r-17", "output": "author",
 "system": "선택", "messages": [{"role": "user", "text": "사용자 메시지"},
                          {"role": "assistant", "text": "이전 모델 응답"}]}
```

- 요청 최상위에 `"unconfigured": "refuse"`를 적으면, 그 출력의 표가 없거나 꺼져 있거나 부를 수 있는
  모델이 하나도 없을 때 기다리지 않고 `not_allowed`로 답한다. 생략하면 설정이 바뀔 때까지 기다린다.
  한도 대기나 lane 목록을 아직 읽지 못한 때에는 적었더라도 기다린다.
- 각 메시지는 `role`(`user` 또는 `assistant`)과 문자열 `text`를 갖는다. System
  지시는 선택적인 `system` 필드로 보낸다. 도구 발화·모르는 역할과 중복 키는 거절한다.
- `user` 메시지에만 비어 있지 않은 `images` 배열을 더할 수 있다. 각 항목에는
  `media_type`(예를 들어 `image/png`)과 `data`(표준 Base64 문자열)를 넣는다.
  호스트는 이미지 형식과 크기 헤더를 읽어 선언한 MIME과 대조한다. 파일 경로나
  외부 URL은 받지 않는다. 이미지는 원래 요청에 보관되고 해당 출력에 설정한
  모델 제공자에게 전송될 수 있다. 목록 응답 전체에 `max_reply_bytes`가 적용된다.
- 호스트는 발화 역할과 순서, 한 발화 안의 이미지 배열 순서를 보존한다. 글과
  이미지의 전송 형식은 제공자마다 다르다. 한 번의 `user` 발화에 질문과 이미지를
  함께 담으면 이미지를 읽는 모델을 HTTP 서비스와 공식 클라이언트 어느 쪽 칸으로든 적을 수 있다.
  이미지가 여러 발화에 걸치거나 assistant 이력이 있으면 호스트가 공식 클라이언트를 건너뛴다.
  이때 이미지를 받을 수 있는 HTTP 서비스의 칸이 필요하다. 이미지를 받을 수 없는 HTTP 부름은
  실행 기록의 `excluded`에 남고, 공식 클라이언트가 이미지를 뺀 질문으로 대신 답하는 일은 없다.
  부를 수 있는 것이 없으면 설정 거절로 남고 설정 변경 후 같은 요청을 다시 낼 수 있다.
- 독자 시험에서는 정답이나 제작 기록을 빼고 같은 화면의 조작 전후 이미지와 질문을
  한 요청에 담는다. 다른 화면 폭이나 수정본은 새 요청으로 보낸다. 역할, 이미지 내용,
  순서를 포함해 요청을 식별하므로 같은 ID로 이미지를 바꾸면 `request_id_reused`다.
- 권한을 가진 요청만 선택적인 `schema` object를 보낼 수 있다. 정규화된 schema도
  digest에 포함되므로 같은 ID로 schema를 바꿀 수 없다. 권한 철회는 보관한 답을 지우지
  않고 전달만 거절한다. 권한 복구 후에는 원래 답을 현재 baseline과 원래 부분 구조로
  다시 검사하며, 결과가 불확실했던 호출은 재전송하지 않는다.
- 지금 host 가 아는 종류는 `exact_output`, `read_records`, `read_file`, `read_result`, `ask`, `withdraw_ask`, `web_search`, `storage_list`, `storage_files`, `storage_read`, `storage_add` 다. 모르는 종류가 하나라도 있거나, 같은 `request_id` 가 두 번 나오면 그 목록 전체를 읽지 않고 instance 에 `listing_refused` 를 보인다.
- 워커 초기화, 해당 인스턴스의 동작 완료, 워커 도구의 응답, 해당 설치의 모델 연결 변경 게시, 설치 질문에 대한 운영자 답변이 호스트의 요청 처리를 깨운다. 선언 변경으로 워커가 교체되면 초기화부터 시작한다.
- 지금 호출할 수 있는 모델이 없고 공급자가 대기 시각을 명시한 연결이 있으면
  `every_slot_held`의 `until`에 가장 이른 시각을 Unix 초 단위로 기록한다.
  그 시각을 지난 뒤 설정 서비스의 다음 점검에서 요청 처리를 깨운다.
  `provider_unavailable` 요청에는 재시도가 예약되지 않는다. 공급자가 `Retry-After`로
  연결을 언제 다시 쓸 수 있는지 알려 줬어도 그 값만으로 이 요청에 시각을 예약하지 않는다.
  호스트는 설치 단위로 대기 목록을 다시 확인한다. 예를 들어 같은 설치의 다른 요청이
  `every_slot_held.until`을 지나면 다음 점검에서 이 요청도 함께 확인할 수 있다.
  모델 연결 변경, 워커 동작 완료, 워커 도구의 응답과 운영자 답변도 요청 처리를 깨운다.
  상태를 다시 읽어도 모델을 호출하지 않는다.
- 한 주기는 목록을 받아 순서대로 처리한다. host 가 이미 최종 결과를 가진 요청은 모델을 부르지 않고 그 결과를 준다. 없으면 한 번 시도하고, 결과가 최종이면 준다. 최종이 아니면 다음 사건까지 기다린다. 목록의 요청이 모두 끝난 뒤, 결과를 준 목록이면 다시 목록을 받고 아무것도 주지 않은 목록이면 끝난다. 끝나면 관측을 한 번 한다.
- `exact_output` 요청은 걷는 자리 옆에서 실행한다. 실행 중인 exact 요청이 설치 선언의 `max_exact_in_flight` 개면 하나가 끝날 때까지 다음 요청으로 가지 않는다. 1이면 요청마다 끝나기를 기다린다. 그 밖의 요청은 걷는 자리에서 처리한다.
- 같은 주기에 이미 준 요청이 다시 나오면 주기를 끝내고 `relisted_delivered_request` 를 보인다.
- 결과를 담은 전체 인자가 `max_reply_bytes` 보다 크면 원래 결과 JSON 바이트와 요청·주인·현재 선언과 grant 권한을 먼저 디스크에 저장한다. 주인은 `[world.state] mode = "persistent"` 패키지면 설치이고, 그 밖의 패키지면 instance 다. 성공한 뒤에만 `{"status": "result_exceeds_frame", "original_request_id", "source_id", "retained_sha256", "bytes", "encoding": "json-utf8", "complete": false}` 를 준다. 기록 페이지의 `next_cursor` 도 이 응답에 남는다. 저장 실패는 instance 의 `result_delivery_failed` 이며 참조를 보내지 않는다.
- 최종 결과의 `status` 는 `answered`(`output`, 답한 쪽, 선택 `usage`), `invalid_output`, `input_refused`(`kind`), `outcome_unknown`, `not_allowed`, `request_id_reused` 다. 답한 쪽은 모델 slot 이면 `slot`, 패치의 walk 면 `patch_walk`(`patch_id`, `walk_id`)이고 둘 중 하나만 온다. 자세한 운영 흐름은 [운영자 퀴즈 안내](operator-quiz.md)를 참고한다.
- 요청 ID와 body의 동일성은 출력 허용 여부보다 먼저 확인한다. 새 거절도 최종 결과로
  보관하므로, 거절된 ID를 허용된 다른 body에 재사용하면 `request_id_reused`다.
  이미 보관한 답을 선택 해제로 전달하지 않는 경우에는 원래 답과 거절 이력을 함께
  보존한다. 다시 선택하면 모델을 다시 부르지 않고 원래 답을 전달한다.
- 분리가 시작되면 해당 Exact 실행만 즉시 취소하고 다음 요청·결과 전달은 시작하지 않는다.
  시작 기록은 있지만 결과가 없는 provider 호출은 `outcome_unknown`으로 남는다.
  이 취소는 worker 전체를 먼저 닫지 않으므로 브라우저 Retire와 자원 정리를 계속할 수 있다.
- Inspect의 `host_requests`에서 주기 수와 대기·중단 사유를 볼 수 있다.
  `waiting_complete = false`이면 아직 다음 장이 남았거나 이전 대기 일부를 생략했거나
  조회에 문제가 생긴 상태다. 이때 `waiting`의 길이는 전체 대기 건수로 쓸 수 없다.
- 모델 연결을 조회한 요청에는 `waiting[].model.job`에 실제로 조회한 `설치 ID/출력 이름`이 들어간다.
  `provider_unavailable`과 함께 `model.http_429_observed = true`가 오면 이번 실행에서
  HTTP 429 응답이 적어도 한 건 있었다. 같은 시도에서 HTTP 401과 403을 받았는지는
  `model.http_401_observed`와 `model.http_403_observed`로 각각 확인한다.
  여러 값이 동시에 참일 수 있다. 예를 들어 한 연결에서 429, 다른 연결에서 401이 오면
  대기 사유는 그대로 두고 두 응답을 함께 표시한다. 각 응답을 보낸 연결의 이름이나
  거절의 구체적 원인, 요청의 재시도 시각은 이 값만으로 알 수 없다.
  연결 조회에 도달하지 않은 요청과 이전 서버 응답에는 `model`이 없을 수 있다.

큰 결과는 다음 요청으로 이어 읽는다. `source_id` 는 원래 기록·파일 요청의 값이고 `exact_output`, `ask`, `withdraw_ask` 이면 `null` 이다. SHA만 아는 것으로 다른 주인이나 요청의 결과를 읽을 수 없다. persistent 패키지는 서버 재시작 등으로 worker 가 바뀌어도 나머지를 이어 읽는다. 그래서 persistent 패키지는 worker 가 바뀐 뒤에도 이미 쓴 `request_id` 를 다른 요청에 다시 쓰지 않아야 한다.

```json
{"kind": "read_result", "request_id": "r-17-part-0", "original_request_id": "r-17",
 "source_id": null, "sha256": "<retained_sha256>", "offset": 0}
```

`result_chunk` 는 `content`(base64), `offset`, `next_offset`, `eof`, 원본의 `bytes` 와 `sha256` 을 돌려준다. 각 결과 인자 전체가 프레임 안에 들어간다. 패키지는 base64를 풀어 `eof` 까지 바이트를 합치고 원본 SHA-256을 확인한 뒤 JSON을 읽어야 한다. 그 뒤에 원본의 페이지 완료 여부와 `next_cursor` 를 적용한다. 같은 원래 요청을 다시 올리면 처음 저장한 결과를 받는다. 선언이나 grant가 바뀌면 이전 결과의 이어읽기는 거절된다. 변경 없는 저장 파일은 범위만 읽으며, 같은 SHA의 파일이 다시 게시돼 식별 정보가 바뀌면 전체 SHA를 재검증한 뒤 식별 정보를 저장한다.

### 운영자에게 묻기

manifest 에 `[world.asks] operator = true` 가 있는 패키지는 운영자에게 질문할 수 있다. 질문하는 쪽은 설치(선언 id 와 패키지 제목)이고, 답은 패키지가 받는다. 패키지가 어떤 Keeper 를 대신해 물었으면 그 Keeper 도 답을 받는다.

- `ask` 요청에는 `kind`, `request_id`, `questions`를 넣는다. `questions`는 Keeper 질문과 같은 모양이다(`question_id`, `header`, `prompt`, `choices`, `mode`, `free_text`). `request_id`가 질문 묶음의 ID다. `context`와 `keeper`는 빼도 된다.
- `presentation.study`를 선언한 운영자 전용 설치가 직접 물을 때는 `study_notes` 배열을 보낼 수 있다. 질문 순서대로 문항마다 `{"question_id":"q1","topic":"복습","summary":"지난 회차에서 놓친 문항을 다시 풉니다.","quotes":["이전 문항과 인용문을 재사용한다."]}`처럼 적는다. 인용은 하나 이상 필요하다. 서버가 질문과 함께 기록하고 운영자에게 질문 목록에서 돌려준다. `keeper`를 지정할 수 없고 같은 요청 ID로 노트를 바꿀 수 없다.
- host 는 같은 `request_id` 의 질문을 한 번만 기록한다. 같은 id 로 다른 질문을 내거나 다른 `keeper` 를 적으면 `request_id_reused` 다. 패키지 제목만 바뀌면 같은 질문이다.
- 운영자가 답할 때까지 결과는 주지 않고 `awaiting_operator` 로 기다린다. 답하면 그 설치의 주기가 돌아 `{"status": "answered", "answers", "responder", "answered_at"}` 를 준다. worker 가 내려가 있으면 답은 저장돼 있다가 다음 worker 가 질문을 다시 낼 때 전달된다.
- 철회는 패키지만 한다: `{"kind": "withdraw_ask", "request_id", "ask_id", "reason"}`. 결과는 `withdrawn` 이고, 이미 답한 질문이면 `already_answered` 다. 그 뒤 질문 자체도 `{"status": "withdrawn"}` 로 끝난다.
- `GET /api/v1/lane-addons/asks`는 읽을 수 있는 설치의 열린 질문을 보여 준다. 질문을 만들 때 정한 공개 범위에도 속해야 한다. GraphQL의 `laneAddonAsks`와 `LaneAddonAsk` Node가 같은 규칙을 쓴다.
- 기록 권한이 있는 설치, 삭제된 설치의 질문과 공개 범위를 기록하지 않은 질문은 운영자만 읽는다. 설치 ID가 같아도 예전 질문의 답을 더 넓은 범위의 워커에 전하지 않는다.
- 공개 범위를 기록하기 전에 낸 질문을 공유 설치나 Keeper 전용 설치가 다시 요청하면 `request_id_reused`다. 운영자가 이미 보낸 답도 이 요청에는 돌아오지 않는다. 옛 질문이 열려 있으면 패키지가 `withdraw_ask`로 철회하고, 새 `request_id`로 묻는다. 철회해도 옛 ID를 다시 쓸 수 없다.
- `include_resolved=true`를 붙이면 답하거나 철회한 질문도 나온다. 질문과 상태는 Keeper 질문 목록과 같은 모양이다. 각 행의 `declaration_id`와 `ask_id`가 질문을 구분한다. `title`과 `keeper`도 함께 온다. 학습 결과를 읽을 워커가 하나일 때 운영자에게만 `study`에 그 워커와 결과 위치가 온다.
- 운영자 세션(`CanAdmin`)에서만 `GET /api/v1/lane-addons/asks?declaration_id=설치ID`로 그 설치의 학습 기록 위치만 찾는다. 응답은 `declaration_id`, `ask_id`, `resolution`, `study` 네 칸이다. 이때 `ask_id`와 `resolution`은 `null`이다.
- `&ask_id=질문ID`를 더하면 `resolution.state`에 `open`, `answered`, `withdrawn` 중 하나가 온다. 모르는 질문은 `resolution`이 `null`이다. 이 조회는 답한 질문에만 `study`를 준다. 워커가 교체 중이거나 위치를 특정할 수 없으면 `study`가 `null`이다.
- 두 조회 모두 질문 내용과 답을 보내지 않는다. `include_resolved`를 함께 쓰거나 ID를 비우거나 중복하면 400을 받는다.
- 답은 `POST /api/v1/lane-addons/ask-answer` 에 `{"declaration_id", "ask_id", "answers", "session_id"}` 로 보낸다. `answers` 는 Keeper 질문에 답할 때와 같다. 운영자(admin) 토큰만 답할 수 있고, Keeper 토큰은 403 이다. 없는 질문은 404, 이미 답했거나 철회된 질문은 409, 질문에 맞지 않는 답은 400 이다.
- `[world.asks]` 가 없는 패키지나 수동 Attach 의 질문은 `not_allowed` 다.
- 기한은 없다. 열린 질문은 답하거나 철회할 때까지 열려 있다.

**Keeper 를 대신한 질문.** Keeper 가 도구를 불러 부탁한 일을 사람에게 물을 때는 `keeper` 에 그 Keeper 의 이름을 적는다. 적지 않거나 `null` 이면 누구를 대신한 질문도 아니다. Keeper 이름이 될 수 없는 값이면 목록 전체를 읽지 않는다.

- host 는 패키지가 적은 이름만 믿고 답을 보내지 않는다. 그 Keeper 가 이 설치의 도구를 부른 것을 서버가 보았을 때만 보낸다. 도구 호출이 끝나자마자 낸 질문은 본 것에 든다. `masc_lane_act` 로 시킨 액션은 도구 호출이 아니라서 세지 않는다. 설치가 보낸 webhook 을 전하느라 host 가 Keeper 이름으로 부른 것도 세지 않는다.
- 보았는지는 질문을 기록할 때 한 번 정하고 질문과 함께 저장한다. 그 뒤로는 서버가 다시 켜져도 바뀌지 않는다. 도구를 부른 사실은 서버 메모리에만 있다. 그래서 부른 뒤 질문을 기록하기 전에 서버가 다시 켜지면 보지 못한 것이 된다.
- 열려 있는 질문에 `keeper` 를 나중에 붙이거나 바꿀 수는 없다. 같은 `request_id` 로 다시 내면 `request_id_reused` 다. 사람 앞에는 옛 질문이 남고, 바뀐 요청으로는 그 답을 받지 못한다. 옛 질문은 `withdraw_ask` 로 철회하고, 새 `request_id` 로 묻는다. 쓰던 패키지를 고쳐 `keeper` 를 적기 시작할 때도 같다.
- 질문 목록의 `keeper` 는 `null` 이거나 `{"name", "called"}` 다. 보지 못했으면 `called` 가 `false` 이고 `detail` 에 까닭이 있다. 그때도 사람은 질문을 받지만 답은 패키지에만 간다.
- 답하면 Keeper 는 답한 사람이 보낸 대화 메시지로 받는다. 대시보드에서 직접 쓴 메시지와 같은 길로 가고, 같은 권한을 본다. 메시지에는 패키지 제목, 질문, 고른 항목의 이름과 `choice_id`, 직접 쓴 말이 들어간다. 패키지가 쓴 말은 인용으로 표시한다.
- 답을 보낸 응답의 `told` 가 결과를 말한다. 대신한 Keeper 가 없으면 `null`, 보냈으면 `{"keeper", "delivered": true}`, 못 보냈으면 `{"keeper", "delivered": false, "detail"}` 이다. 그 Keeper 가 없거나, 답한 사람이 그 Keeper 에게 쓸 수 없거나, Keeper 의 대기열이 받지 않으면 못 보낸다. 답은 그때도 저장된다.
- 답을 먼저 저장하고 메시지를 보낸다. 그 사이에 서버가 꺼지면 패키지는 답을 받지만 Keeper 는 받지 못한다. 나중에 다시 보내지도 않는다. 메시지가 Keeper 의 대기열에 들어간 뒤에는 서버가 꺼져도 남는다.
- 철회한 질문은 Keeper 에게 알리지 않는다.

### 공유 폴더

서버에 있는 동기화 폴더를 `masc storage set studio "/path/to/Studio" --unassigned`로
등록한다. **기존 이름에 `storage set`을 실행하면 Keeper와 Lane 권한을 모두 교체한다.**
패키지 manifest의 `[world]`에 `shared_storage = true`를 넣고 설치 선언 최상위에
`operator_authority = true`를 둔다. 설치한 뒤 운영자가 폴더별로 읽기 또는 읽기·추가를
할당한다. 이 패키지는 처음부터 운영자만 볼 수 있다. 수동 Attach나 Keeper 전용
입력과는 결합할 수 없다. 선언만으로는 접근 가능한 폴더가 없다.

운영자 소유 Keeper도 자신의 턴에서는 운영자 전용 Lane에 액션을 요청하거나
그 결과를 구독할 수 없다. Keeper가 직접 파일을 주고받으려면 해당 Keeper에
폴더 권한을 따로 할당한다.

권한은 설치 ID와 적용된 워커 설정의 버전에 연결된다. 같은 설정으로 다시 시작해도
유지된다. 실행 패키지, 실행 ID, 바인딩 등 버전 입력을 바꾸면 기존 권한을 회수한 뒤
다시 할당한다. 같은 이름의 Keeper 권한과는 독립적이다. 폴더를 마운트하거나
동기화 서비스에 로그인하지 않는다. 파일 변경을 감시해 워커를 깨우지도 않는다.
영구 상태에 비공개 자료가 남을 수 있어 공개 범위를 넓히는 변경에는 새 설치 ID를 쓴다.

다음은 각각 별도 요청이다. 워커가 `lane_host_requests`의 `requests` 배열에 넣으면
host가 같은 `request_id`의 `lane_host_result`로 답한다.

```json
[
  {"kind":"storage_list","request_id":"a"},
  {"kind":"storage_files","request_id":"b","storage":"studio"},
  {"kind":"storage_read","request_id":"c","storage":"studio","directory":["drafts"],"name":"take.bin"},
  {"kind":"storage_add","request_id":"d","storage":"studio","name":"note.txt","content_base64":"aGkK"}
]
```

- `storage_list`는 허용된 이름과 권한만 `folders`에 담는다. 항목은 `{"storage":"studio","access":"read_write"}` 모양이고 읽기 전용이면 `read`다. 서버 경로와 다른 사용자의 권한은 제공하지 않는다.
- `storage_files`는 `files`의 각 `name`과 `bytes`, `directories`와 `unavailable` 목록을 돌려준다. `directory`는 기존 하위 폴더 이름의 배열이다. 생략하면 등록한 폴더에서 시작한다.
- `storage_read`와 `storage_add`는 한 파일을 다룬다. 성공하면 `status`가 `ok`이고 `bytes`, `sha256`을 받는다. 읽기 결과와 추가 요청의 `content_base64`는 표준 패딩이 있는 Base64다. 같은 이름에 같은 바이트를 다시 보내도 성공한다. 다른 바이트는 `different_file`로 거절한다. 덮어쓰기, 삭제, 디렉터리 생성은 지원하지 않는다.
- 접근 권한은 요청마다 검사한다. `not_allowed`, `unavailable`, `invalid_name`은 권한, 폴더 또는 파일 이름을 확인한다. `publication_incomplete`나 `publication_uncertain`이면 재시도 전에 대상 파일을 확인한다. 회수해도 이미 받은 복사본은 남는다.
- Keeper의 파일 전송 크기 제한과 패키지의 `max_reply_bytes`가 함께 적용된다. 공유 폴더의 응답은 한 프레임에서만 전달한다. 큰 결과는 `too_large`로 답하고 오류 응답조차 안 들어가면 전달 실패로 기록한다. `read_result`용 복사본을 저장하지 않는다. 워커가 관측이나 출력에 포함한 내용은 해당 설치에 남을 수 있다.

### 웹 검색

manifest 의 `[world]` 테이블에 `web_search = true` 가 있는 패키지는 host 의 웹 검색을 쓸 수 있다. provider 연쇄와 credential, 캐시, rate limit 은 host 쪽에 남는다. 요청이나 결과 어디에도 비밀 값은 실리지 않는다.

- 요청: `{"kind": "web_search", "request_id", "query", "limit"}`. `limit` 은 1~10, 없으면 host 기본값(5)을 쓴다.
- `query` 검증, 캐시 창, provider fallback 순서는 Keeper 가 쓰는 `masc_web_search` 도구와 같다. 캐시 창 안의 같은 요청은 캐시에서 답한다.
- 결과: `{"serving_provider", "provider_errors", "search"}`. `search` 는 provider 고유의 결과 envelope(rows 또는 grounded `context_text` + `sources`)이고, `provider_errors` 는 연쇄가 남긴 provider 별 오류다.
- runner 가 없으면 주기가 `no_web_search_runner` 이슈로 멈춘다. `[world]` 의 `web_search` 가 없는 패키지의 요청은 `not_allowed` 다.

### 기록 읽기

운영자가 TOML 선언의 `binding.records`로 읽을 기록을 고른다.
선언 맨 위에는 `operator_authority = true`가 필요하다.
기록을 읽는 설치의 질문과 결과는 운영자만 볼 수 있다.
Keeper나 인증하지 않은 호출자는 이 선언을 저장할 수 없다.
수동 Attach나 Keeper 소유 설치에는 기록 권한을 줄 수 없다.

선택한 기록은 패키지의 모델 제공자에게 전달될 수 있다.
[운영자 퀴즈](operator-quiz.md)는 출제와 채점에 자료를 쓴다.
두 제공자가 읽어도 되는 자료만 고른다.

항목의 모양은 선언을 저장할 때 본다. 이런 항목이 있으면 저장이 거절되고, 문구는 `binding.records:` 로 시작한다.

- `kind`가 지원하는 기록 종류에 없다.
- 그 종류에 필요한 칸이 빠졌다.
- 그 종류에 없는 칸이 있다.
- 두 항목의 `source_id` 가 같다.
- `paths` 가 저장소 밖을 가리킨다.

선언 파일을 직접 고쳐 이렇게 되면 고친 선언은 반영되지 않고, 문구는 `configuration.issues` 에 나온다. 돌던 worker 는 내려가지 않는다. 그 대신 선언을 다시 읽는 일은 파일을 고칠 때까지 거절된다. 운영자 호출, 패키지가 내보낸 도구 호출, 예약 실행, Detach 가 그렇다.

```toml
[[binding.records]]
source_id = "board"
kind = "board"
visibilities = ["public", "unlisted"]
```

- `kind`는 `board`, `repository`, `wiki`, `artifacts`, `tasks`, `goals`, `world_memory`, `github_pulls` 중에서 고른다.
- `board`에는 `visibilities`가 필요하다. `public`, `unlisted`, `internal`, `direct` 중에서 읽을 범위를 적는다. 기본값은 없다.
- 요청은 `{"kind": "read_records", "request_id", "source_id", "after"}` 다. `after` 는 이전 결과의 `next_cursor` 이거나, 처음부터 읽을 때는 없거나 `null` 이다.
- 첫 요청에 `since`(Unix 시각, 초)를 보내면 그때부터 읽는다. 이때 `after`는 생략하거나 `null`로 둔다.
- Board는 글·댓글을 쓴 시각을 쓴다. `repository`와 `github_pulls`는 기본 브랜치의 커밋 시각을 쓴다. Wiki는 `log.md`에 찍힌 분을 쓴다.
- `records`가 비어도 `next_cursor`가 올 수 있다. PR이 없는 커밋을 지나쳤거나 발행물과 Task, Goal을 처음 읽을 때도 다음에 비교할 위치가 생긴다.
- 결과는 `{"status": "records", "source_id", "records", "next_cursor", "complete", "sha256"}` 다. 오래된 것부터, frame 에 들어가는 만큼 담는다. 도중에 읽을 수 없는 커밋이나 pull request 를 만나면 그 앞까지 `complete: false` 로 준다. Board 기록은 글(id, 작성자, 작성·수정 시각, visibility, 제목, 본문)과 그 글의 댓글(id, 글 id, 작성자, 작성 시각, 본문)이다.
- host 는 답하기 전에 `records` 배열을 Lane store 에 blob 으로 보존한다. `sha256` 은 그 blob 이름이라, 나중에 글이 고쳐지거나 만료돼도 인용한 바이트를 확인할 수 있다.
- 권한이 없는 `source_id`나 잘못된 커서는 `not_allowed`다. Board는 커서의 모양만 본다. 저장소를 읽을 수 없으면 `source_unavailable`로 다음 사건을 기다린다.

`repository` 권한은 등록된 저장소의 기본 브랜치를 읽는다.

```toml
[[binding.records]]
source_id = "masc-repo"
kind = "repository"
repository_id = "masc"
paths = ["changelog.d/", "CHANGELOG.md"]
```

- `paths` 는 저장소 루트 기준 상대 경로다. `/` 로 끝나면 디렉터리, 아니면 파일 하나다. `..` 와 절대 경로는 거절된다.
- `read_records` 는 기본 브랜치의 first-parent 커밋을 오래된 것부터 준다: SHA, 작성자 이름, 커밋 시각, 제목, 본문, 첫 부모 대비 바뀐 경로. 바뀐 경로만 8.25 MiB 를 넘는 커밋은 `paths` 를 비우고 `paths_omitted: true` 를 붙인다. 결과의 `head` 는 읽은 브랜치 끝이고, 커서는 커밋 SHA 다. 그 끝이 닿지 않는 커서는 `not_allowed` 다.
- `read_file` 은 `{"kind": "read_file", "request_id", "source_id", "commit", "path"}` 다. 기본 브랜치 끝이 닿는 커밋에서, `paths` 안의 파일 하나의 바이트를 `{"status": "file", "source_id", "commit", "path", "encoding", "content", "bytes", "sha256"}` 로 준다. 텍스트면 `encoding` 이 `utf-8`, 아니면 `base64` 다. 바이트는 blob 으로 먼저 보존한다.
- `paths` 밖의 파일, 기본 브랜치가 닿지 않는 커밋, 그 커밋에 없는 파일은 `not_allowed` 다. 8.25 MiB 를 넘는 파일과 메시지가 그보다 큰 커밋도 읽지 않고 `not_allowed` 로 답한다. 등록되지 않았거나 읽을 수 없는 저장소는 `source_unavailable` 로 기다린다.

`wiki` 권한은 이 workspace 의 wiki 를 읽는다. `source_id` 와 `kind` 말고 다른 키는 없다.

```toml
[[binding.records]]
source_id = "wiki"
kind = "wiki"
```

- wiki 는 page 마다 본문을 하나만 두고, 고치면 그 본문을 바꾼다. 쓴 순서는 `log.md` 에만 남는다.
- 그래서 `read_records` 는 page 를 그 page 의 마지막 `log.md` 줄 자리에서 한 번씩 준다: 이름, revision, 제목, 요약, 작성자, 지금 본문. 커서 뒤에 고친 page 는 새 revision 으로 다시 나온다.
- 지난 revision 의 본문은 그때 읽어 보존한 blob 에만 있다. page 가 지워졌거나 header 를 읽을 수 없으면 그 줄은 기록을 내지 않는다.
- 커서는 `log.md` 줄 하나를 위치와 page, revision 으로 가리킨다. 지금 log 의 그 위치에 같은 줄이 없으면 `not_allowed` 다. `log.md` 가 없는 wiki 는 기록이 없고, 파일을 읽을 수 없으면 `source_unavailable` 로 기다린다.
- `since` 는 page 의 마지막 `log.md` 줄에 찍힌 분으로 판다. log 는 분까지만 찍으므로 그 시각보다 1분 안쪽 앞에 쓴 page 도 같이 읽는다. 찍힌 시각을 읽을 수 없는 줄은 읽지 못한 줄로 세고 기록을 내지 않는다.
- `read_file` 은 `wiki` 를 읽지 않는다(`not_allowed`).

`artifacts`는 발행한 문서를 버전별로 읽는다.
`tasks`와 `goals`는 지난번에 읽은 뒤 내용이 달라진 항목을 읽는다.
아래에서 필요한 항목만 설치 선언에 추가한다.

```toml
[[binding.records]]
source_id = "reports"
kind = "artifacts"
visibilities = ["shared"]

[[binding.records]]
source_id = "work"
kind = "tasks"

[[binding.records]]
source_id = "targets"
kind = "goals"

[[binding.records]]
source_id = "memory"
kind = "world_memory"
```

- `artifacts`에는 `visibilities`가 필요하다. 외부 공유를 켠 문서는 `shared`, 끈 문서는 `private`이다. 둘 다 읽으려면 `["shared", "private"]`를 적는다.
- 본문을 고를 때 문서의 현재 공유 상태를 확인한다. 허용된 문서는 발행된 각 버전의 제목과 본문을 읽는다. 초안과 본문이 가리키는 미디어 파일은 읽지 않는다.
- `tasks`는 현재 작업 목록에서 제목, 설명, 상태, 담당자와 우선순위를 읽는다. 완료 메모나 취소 사유가 있으면 함께 읽는다. 인수인계 내용과 검증 요청 원문은 제외한다.
- `goals`는 목표의 제목, 단계, 우선순위, 성공 기준과 측정 절차를 읽는다. 마감일과 최근 검토 메모가 있으면 함께 읽는다.
- `world_memory`는 `World_memory_change_log.max_rows` 범위에서 공유 항목의 추가와 수정을 읽는다.
  같은 시점의 원문과 변경 당시 버전이 같고, 현재도 활성 상태여야 한다.
  항목을 제안한 Keeper 중 운영자가 읽을 수 없는 Keeper가 있으면 제외한다.
  Keeper 개인 메모와 출처 ID는 보내지 않는다. 기록 시각이 `since`와 같거나 뒤일 때만 처음 읽는다.
  저장소가 없으면 빈 목록, 읽을 수 없으면 `source_unavailable`로 답한다.
  `world_fact`에는 분류, 단계, 버전과 공유 문장을 담는다. 인용은 항목 ID와 읽은 내용의 해시로 고정한다.
- `since`는 발행 시각, Task의 마지막 상태 변경 시각, Goal의 수정 시각과 비교한다. 같은 초에 쓴 기록도 포함한다. `Todo`인 Task는 생성 시각을 쓴다.
- 다음 요청에는 받은 커서를 그대로 쓴다. 발행물은 문서별 버전, Task와 Goal은 항목별 내용을 비교한다. 두 번 읽는 사이에 사라진 항목과 중간 상태는 Task·Goal 자료에 남지 않는다.
- 커서는 해당 출처와 읽기 범위로만 쓸 수 있다. 네 종류 모두 `read_records`로 읽는다. `read_file`은 `not_allowed`로 거절된다.

`github_pulls` 권한은 등록된 저장소에 merge 된 pull request 를 GitHub 에서 읽는다.

```toml
[[binding.records]]
source_id = "masc-prs"
kind = "github_pulls"
repository_id = "masc"
```

- GitHub은 merge된 pull request를 만든 시각이나 고친 시각 순으로만 나열한다. 그래서 순서는 등록된 checkout의 기본 브랜치 first-parent 커밋에서 가져온다. 커서도 `repository`처럼 커밋 SHA다.
- host 는 커밋마다 그 커밋을 merge commit 으로 가진 pull request 를 GitHub 에 묻는다. 기록 하나는 그 pull request 다: 번호, 제목, 본문, merge commit, merge 시각, 작성자, 그리고 review 전부(id, 작성자, 제출 시각, 상태, 본문)와 review 마다의 댓글(id, 작성자, 시각, 경로, 줄, 본문). review 와 댓글은 page 를 끝까지 넘겨 읽는다.
- pull request 가 merge 하지 않은 커밋(브랜치에 바로 올린 커밋, rebase merge 의 앞쪽 커밋)은 기록을 내지 않고 커서만 지나간다. 시각은 GitHub 이 쓴 그대로이고, 지운 계정의 작성자는 `null` 이다.
- GitHub 은 runtime.toml `[repositories] github_token_file` 에 적힌 서버 토큰 파일로 읽는다. PR 개요가 쓰는 것과 같은 reader 다. reader 가 없거나 준비되지 않았거나, GitHub 이 rate limit·인증 거절·오류로 답하면 `source_unavailable` 로 다음 사건을 기다린다.
- `read_file` 은 `github_pulls` 를 읽지 않는다(`not_allowed`).

## 세계와 연결되는 통로

패키지는 TOML 설치, Skill 본문·스크립트·참조 문서 읽기, manifest가 선택한 실행기와 선택적인 행동 포트를 연결한다.
[출력 연결](lane-output-composition.md)의 `lane_output` source를 통해 다른 설치의 완료된 관측을
통계 패키지 입력으로 전달한다. [세계 행동 계약](lane-world-actions.md)의 `[world.actions]`는
패키지가 광고한 행동을 자신의 worker에서 실행하고 영속 receipt와 근거를 반환한다.
[DOS 패키지](../../addons/dos-world/README.md)는 자체 환경·프로그램·Skill을 포함하는 예제다.
관측 전용 MSX·Browser 패키지는 기존 환경의 소유권을 유지한다.

설치 선언에 임의의 `skills`, `scripts`, `environment` 최상위 필드를 추가하는 방식은 지원하지 않는다.
Skill과 행동은 패키지 manifest의 `world`에, 실행 환경은 image·command에, 입력 연결은 설치의
binding에 선언한다. 이미지를 준비하는 작업과 TOML 설치는 구분한다. 설치하면 패키지의 command를
worker에서 실행하지만, Skill helper 스크립트는 본문이나 파일을 읽는 것만으로 실행되지 않는다.
각 패키지의 실행·비간섭·행동 활용은 별도 실측으로 검증한다. 이 계약은 machine checkpoint·fork나
생산성 향상을 보장하지 않는다.

구현 경계: [선언 loader](../../lib/lane_addon/lane_addon_config.mli),
[설치 runtime](../../lib/lane_addon/lane_addon_runtime.mli).
