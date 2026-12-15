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

## 선택 설치

서버의 워크스페이스 경로를 지정하고 저장소 루트에서 실행합니다.
Python 3.10 이상과 표준 라이브러리만 사용합니다. 패키지와 선언 예시는 분리돼 있습니다.

```sh
BASE=/absolute/path/to/workspace
PACKAGE="$BASE/.masc/packages/camera-0.1.0"
install -d -m 700 "$PACKAGE"
install -m 600 addons/protocol.py addons/camera/{lane.toml,server.py,local.py,preview.py,index.html,camera.css,camera.js} "$PACKAGE/"
```

[설치 선언 예시](../../docs/examples/lane-addons/camera.toml)를 복사해
`manifest_path`를 위에서 설치한 `lane.toml`의 절대 경로로 고칩니다.
Lane Add-ons의 선언 편집기에서 `camera.toml`로 새로 등록합니다.
기본 포트 19473을 이미 사용 중이라면 별도 패키지 사본의 `command`에서
`--port` 값만 바꿉니다. 결과 행의 `preview_url`에 실제 주소가 표시됩니다.
서버가 실행되는 컴퓨터에서 그 주소를 엽니다. 공개 프록시로 전달하지 마세요.

설치를 빼려면 해당 케이블을 끄고 먼저 창에서 카메라를 끕니다. 선언의 최상위에
`enabled = false`를 설정해 저장하면 다음 재조정에서 워커를 정리합니다.
브라우저에 열려 있던 영상은 워커 연결이 끊겨도 다음 응답 확인 때 해제됩니다.
다시 설치해도 이전 권한으로 자동 시작하지 않습니다.

## Patchbay로 연결

[비활성 케이블 예시](example-patch.toml)의 송신 잭과 수신 Keeper를 실제 설치에 맞춰
교체합니다. 예시 입력은 [서명된 Webhook](../../docs/guides/lane-webhooks.md)입니다.
방송 제작진의 신호 등 다른 입력도 연결할 수 있습니다. 설치 ID와 run ID를 바꾸면
잭의 `studio/camera` 부분도 같이 바꿉니다. 연결 요청에는 패치의 운영자 권한이 필요합니다.

| 잭 | 의미 |
| --- | --- |
| `addon:studio/camera.in.act:request_preview` | 이 컴퓨터에 2분간 요청을 표시합니다. 대기 중인 요청은 연장하지 않습니다. |
| `addon:studio/camera.out.action_completed:request_preview` | 요청 처리 확인입니다. 화면이 켜졌는지는 다음 상태를 확인하세요. |
| `addon:studio/camera.out.connection` | 관측으로 확인한 상태가 바뀌면 전달합니다. 하트비트는 같은 행을 유지합니다. |
| `addon:studio/camera.in.refresh` | 다음 확인을 앞당겨 상태를 다시 읽습니다. |
| `addon:studio/camera.in.act:disconnect` | 요청을 취소하거나 현재 미리보기에 해제를 요청합니다. 케이블 TOML에서 지정하거나 Lane 결과 행에서 실행합니다. |

Lane 결과 행이나 `masc_lane_act`로 직접 요청할 때는
`{"action_id":"request_preview"}` 또는 `{"action_id":"disconnect"}`를
`action`으로 전달합니다. Patchbay 케이블은 호스트의 여섯 필드 액션을 그대로 받습니다.
참조 원문은 조회하지 않습니다. 표준 영수증은 호스트가 보관합니다.

`camera/status`의 `fields`에는 `state`, `revision`, `preview_url`만 있습니다.
`requested`는 요청 대기, `opening`은 허용 또는 장치 대기, `live`는 이 브라우저에서
영상 재생 확인, `stopping`은 해제 대기, `stopped`는 중단 확인입니다.
직접 거절은 `declined`, 권한 거절은 `denied`, 취소는 `cancelled`, 요청 만료는
`expired`, 장치 오류는 `unavailable`, 연결 끊김은 `lost`입니다.
15초 동안 사용 중인 탭의 응답이 없으면 `unconfirmed`입니다. 창과 표시등을 확인하세요.
워커가 다시 시작하면 `idle`에서 시작합니다. 상태는 관측 시점의 값이며 짧은 중간 상태는
관측 사이에 지나갈 수 있습니다.

## 검증

```sh
python3 -B -m unittest discover -s addons/tests -p test_camera.py
python3 -B addons/tests/camera_browser.py --chrome "/absolute/path/to/Chrome for Testing"
```

둘째 명령은 Python Playwright가 필요합니다. 새 컨텍스트의 가상 카메라 두 대로만
확인합니다. 실제 내장 및 USB 장치의 작동은 권한, 운영체제 및 장치 연결 상태에 따릅니다.
