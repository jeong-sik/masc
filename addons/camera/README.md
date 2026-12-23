# Camera · 이 기기의 카메라

이 Lane은 카메라가 연결된 컴퓨터에서 사용합니다. Mac 내장, USB, 외부 카메라 중
브라우저가 영상 입력으로 제공하는 장치를 선택할 수 있습니다. MASC의 다른 Lane이나
공개 방송을 설치할 필요가 없습니다.

1. [로컬 미리보기](http://127.0.0.1:19473/)를 엽니다. 요청이 오면 거절하거나 직접 켤 수 있습니다.
2. **미리보기 켜기**를 누르고 브라우저가 요청하면 카메라 사용을 허용합니다.
   macOS의 개인정보 보호 설정에서도 해당 브라우저에 카메라 권한이 필요합니다.
3. **영상 입력**에서 다른 카메라를 고릅니다. 새 영상을 재생할 수 있을 때 기존 입력을 놓습니다.
   두 카메라를 동시에 열 수 없는 경우에는 기존 입력을 계속 보여 줍니다.
4. **카메라 끄기**를 누르거나 창을 닫습니다. 사용 중인 카메라를 뽑아 영상 트랙이
   끝나더라도 다른 장치를 자동으로 켜지 않습니다.

이 컴퓨터의 브라우저에서만 영상을 보여 줍니다. 마이크, 캡처와 녹화, 원격 송출,
장치 이름·장치 ID 전송은 제공하지 않습니다. 상태는 브라우저가 보고한 마지막 연결
상황입니다. 다른 앱의 장치 사용 여부는 알 수 없습니다.

## 설치

서버가 이 패키지를 싣고 있습니다. 워커는 설치할 때 masc 옆에 함께 놓이는 `masc-addon-worker`입니다.

[설치 선언 예시](../../docs/examples/lane-addons/camera.toml)를 Lane Add-ons의 선언 편집기에서
`camera.toml`로 새로 등록합니다. 선언은 `package = "camera"`로 이 패키지를 고릅니다.
서버 워크스페이스에서 `masc carried-addon-setup --declared`를 실행하면 패키지 폴더를 씁니다.
릴리스 설치는 설치 끝에 이 명령을 실행합니다.
결과 행의 `preview_url`에 실제 주소가 표시됩니다.
서버가 실행되는 컴퓨터에서 그 주소를 엽니다. 공개 프록시로 전달하지 마세요.

설치를 빼려면 해당 케이블을 끄고 먼저 창에서 카메라를 끕니다. 선언의 최상위에
`enabled = false`를 설정해 저장하면 다음 재조정에서 워커를 정리합니다.
브라우저에 열려 있던 영상은 워커 연결이 끊겨도 다음 응답 확인 때 해제됩니다.
다시 설치해도 이전 권한으로 자동 시작하지 않습니다.

### 포트를 바꾸거나 서명 연결을 쓸 때

서버가 싣는 패키지 폴더는 고칠 수 없습니다. 바이트가 다르면 서버가 선언을 거절합니다.
기본 포트 19473을 이미 쓰고 있거나 아래 서명 연결을 쓰려면 패키지 사본을 만듭니다.

```sh
BASE=/absolute/path/to/workspace
COPY="$BASE/.masc/packages/camera-studio"
install -d -m 700 "$COPY"
install -m 600 addons/camera/lane.toml "$COPY/"
command -v masc-addon-worker
```

사본의 `command` 첫 항목을 마지막 명령이 보여 준 절대 경로로 바꿉니다.
사본은 masc 옆이 아니라 서버의 `PATH`에서 실행 파일을 찾기 때문입니다.
포트는 `--port` 값만 바꿉니다. 선언에서는 `package` 줄을 지우고
`manifest_path = "<사본>/lane.toml"`을 적습니다.

## Patchbay로 연결

[비활성 케이블 예시](example-patch.toml)의 송신 잭과 수신 Keeper를 실제 설치에 맞춰
교체합니다. 예시 입력은 [서명된 Webhook](../../docs/guides/lane-webhooks.md)입니다.
방송 제작진의 신호 등 다른 입력도 연결할 수 있습니다. 설치 ID와 run ID를 바꾸면
잭의 `studio/camera` 부분도 같이 바꿉니다. 연결 요청에는 패치의 운영자 권한이 필요합니다.

| 잭 | 의미 |
| --- | --- |
| `addon:studio/camera.in.act:request_preview` | 이 컴퓨터에 2분간 요청을 표시합니다. 대기 중인 요청은 연장하지 않습니다. |
| `addon:studio/camera.out.action_completed:request_preview` | 요청 처리 확인입니다. 화면이 켜졌는지는 다음 상태를 확인하세요. |
| `addon:studio/camera.out.connection` | 기본 설치에서는 관측한 상태가 바뀌면 전달합니다. 아래 서명 연결을 설정하면 로컬 상태 변경으로 직접 전달합니다. |
| `addon:studio/camera.in.refresh` | 다음 확인을 앞당겨 상태를 다시 읽습니다. |
| `addon:studio/camera.in.act:disconnect` | 요청을 취소하거나 현재 미리보기에 해제를 요청합니다. 케이블 TOML에서 지정하거나 Lane 결과 행에서 실행합니다. |

Lane 결과 행이나 `masc_lane_act`로 직접 요청할 때는
`{"action_id":"request_preview","revision":0}` 또는 `{"action_id":"disconnect","revision":2}`처럼
현재 상태 행의 `revision`을 함께 전달합니다. 값이 바뀌었다면 행을 다시 확인하세요.
Patchbay 케이블은 호스트의 여섯 필드 액션을 그대로 받습니다.
참조 원문은 조회하지 않습니다. 표준 영수증은 호스트가 보관합니다.

`camera/status`의 `fields`에는 `state`, `revision`, `preview_url`만 있습니다.
`requested`는 요청 대기, `opening`은 허용 또는 장치 대기, `live`는 이 브라우저에서
영상 재생 확인, `stopping`은 해제 대기, `stopped`는 중단 확인입니다.
직접 거절은 `declined`, 권한 거절은 `denied`, 취소는 `cancelled`, 요청 만료는
`expired`, 장치 오류는 `unavailable`, 연결 끊김은 `lost`입니다.
15초 동안 사용 중인 탭의 응답이 없으면 `unconfirmed`입니다. 창과 표시등을 확인하세요.
워커가 다시 시작하면 `idle`에서 시작합니다. 상태는 관측 시점의 값이며 짧은 중간 상태는
관측 사이에 지나갈 수 있습니다.

## 연결 상태를 바뀔 때마다 전달하기

기본 설치에는 입력 소스가 없어 장치의 변화가 저절로 재관측되지는 않습니다.
필요할 때 `masc_lane_observe`를 쓰거나 다른 장비의 신호를 `in.refresh`에 연결합니다.
권한 허용, 거절, 해제와 응답 만료를 별도 조회 없이 Patchbay로 받으려면
이 설치의 `connection` 출력에 [로컬 서명 Webhook](../../docs/guides/lane-webhooks.md)을 연결하세요.

1. 호스트의 해당 설치와 입력 바인딩만 사용하는 전용 키를 만듭니다. 기존 키를 덮어쓰지 마세요.

   ```sh
   KEY_DIR="$BASE/.masc/secrets/lane-webhooks/camera/changes"
   install -d -m 700 "$KEY_DIR"
   (umask 077; set -C; python3 -c 'import secrets,sys;sys.stdout.write(secrets.token_hex(32))' > "$KEY_DIR/signing")
   ```

2. 위에서 만든 패키지 사본의 `lane.toml`에서 `command`에
   `"--masc-port", "8935", "--webhook-key", "/absolute/path/to/workspace/.masc/secrets/lane-webhooks/camera/changes/signing"`
   을 추가하세요. 실제 MASC HTTP 포트와 절대 경로를 사용합니다. 설치 ID와 바인딩 ID는
   키 경로의 마지막 두 디렉터리 이름입니다. 키 자체는 명령이나 선언에 적지 마세요.
3. **설치 선언**에 다음 표를 추가합니다. 패키지 명령과 함께 적용합니다.

   ```toml
   [[webhooks]]
   id = "changes"
   direction = "inbound"
   protocol = "masc_v1"
   identity = { kind = "installation" }
   output_id = "connection"
   secret_name = "signing"
   ```

이 모드의 출력은 호스트가 받은 서명 사건으로 채워집니다. 사건의 `payload`에는
`state`와 `revision` 두 값만 있습니다. 하트비트로 같은 사건을 반복하지 않습니다.
응답이 늦으면 같은 식별자로 재시도하고, 상태가 더 바뀌었다면 최신 상태로 따라잡습니다.
이전 워커의 미전달 사건은 재시작 후 재송신하지 않습니다. 마지막으로 전달한 상태는
Webhook 수신 기록에서 확인합니다. 대시보드의 Lane 결과 행은 마지막 관측 시점 값이므로
행 버튼을 쓰기 전에 `masc_lane_observe`로 갱신하세요.

## 검증

누가 카메라를 켤 수 있는지, 상태를 무엇이라고 부를지, 누구의 요청에 답할지는
[`proofs/camera_preview`](../../proofs/camera_preview/CameraPreviewLaws.v)에서 증명하고 뽑은 함수가 정합니다.
`test/test_camera_worker.ml`이 요청 상태, 로컬 페이지의 출처 검사, 서명 전달,
MCP 포트를 확인합니다. 브라우저 확인은 따로 실행합니다.

```sh
python3 -B addons/tests/camera_browser.py --worker "$(command -v masc-addon-worker)" --chrome "/absolute/path/to/Chrome for Testing"
```

Python Playwright가 필요합니다. 새 컨텍스트의 가상 카메라 두 대로만
확인합니다. 실제 내장 및 USB 장치의 작동은 권한, 운영체제 및 장치 연결 상태에 따릅니다.
