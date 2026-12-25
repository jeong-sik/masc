# 0.91.0에서 0.92.0으로 올리기

## 환경 변수로 정하던 설정 열네 개

0.91.0은 아래 설정을 `runtime.toml`과 환경 변수 두 곳에서 받았고, 환경 변수가 이겼습니다. 0.92.0은
`runtime.toml`만 읽습니다. 서버를 켜는 셸이나 서비스 파일에 이 변수를 적었다면 값을 오른쪽 키로 옮기고
변수를 지웁니다. 남아 있으면 서버가 켜질 때 로그에 그 변수를 무시했다고 적습니다.

**`MASC_TLS_CERT_FILE`과 `MASC_TLS_KEY_FILE`을 썼으면 꼭 먼저 옮깁니다.** 옮기지 않으면 HTTPS 포트가
masc가 만든 인증서로 켜져서, 접속하던 프로그램이 인증서 오류를 냅니다.

**`MASC_RATE_LIMIT`, `MASC_RATE_BURST`, `MASC_AGENT_RATE_LIMIT`, `MASC_AGENT_RATE_BURST`로 속도 제한을 낮춰 두었어도
먼저 옮깁니다.** 옮기지 않으면 배포본의 값(주소마다 1초에 100번, Agent마다 1초에 20번)이 됩니다. 접속은 그대로
되어서 느슨해진 것을 알아채기 어렵습니다.

| 환경 변수 | `runtime.toml` |
|---|---|
| `MASC_KEEPER_HEARTBEAT_INTERVAL_SEC` | `[heartbeat]` `interval_sec` |
| `MASC_KEEPER_BODY_TIMEOUT_SEC` | `[heartbeat]` `body_timeout_sec` |
| `MASC_TLS_CERT_FILE` | `[transport]` `tls_cert_file` |
| `MASC_TLS_KEY_FILE` | `[transport]` `tls_key_file` |
| `MASC_RATE_LIMIT` | `[transport]` `rate_limit_per_sec` |
| `MASC_RATE_BURST` | `[transport]` `rate_burst` |
| `MASC_AGENT_RATE_LIMIT` | `[transport]` `agent_rate_limit_per_sec` |
| `MASC_AGENT_RATE_BURST` | `[transport]` `agent_rate_burst` |
| `MASC_SSE_CONNECT_MAX_IN_WINDOW` | `[transport]` `sse_connect_max_in_window` |
| `MASC_SSE_RECONNECT_MIN_INTERVAL_S` | `[transport]` `sse_reconnect_min_interval_s` |
| `MASC_SSE_CONNECT_WINDOW_S` | `[transport]` `sse_connect_window_s` |
| `MASC_TCP_LISTEN_BACKLOG` | `[transport]` `tcp_listen_backlog` |
| `MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH` | `[transport]` `channel_gate_max_content_bytes` |
| `MASC_BOARD_FLUSHER_INBOX_CAPACITY` | `[board]` `flusher_inbox_capacity` |

## Apple 컨테이너의 작업 볼륨

`apple_container`에서 같은 이름의 Keeper를 둔 작업 공간이 둘 이상이면, 옛 이름의 작업 볼륨
(`masc-keeper-work-<keeper>`)을 함께 써 왔을 수 있습니다. 볼륨의 표식에 다른 작업 공간이 적혀 있으면 그
Keeper는 켜지지 않고 질문이 올라옵니다. 답은 셋입니다.

- **복사해서 쓴다**: 파일을 이 작업 공간의 새 볼륨으로 복사합니다. 그만큼 디스크가 더 듭니다. 같은 볼륨을
  쓰는 다른 쪽 Keeper가 켜져 있으면 먼저 끕니다.
- **새로 시작한다**: 빈 볼륨을 씁니다. 작업 폴더가 비어 있게 됩니다.
- **그대로 쓴다**: 지금처럼 함께 씁니다. 서로의 파일을 고치고 지울 수 있습니다.

작업 공간 하나만 쓰던 볼륨은 묻지 않고 그대로 씁니다. 답은 운영자 도구 `masc_sandbox_volume_choose_again`으로
나중에 바꿀 수 있습니다. 어느 답이든 원본은 남습니다. **되돌리지 않겠다고 정한
뒤에 원본을 지웁니다.** 지울 볼륨은 운영자 도구 `masc_sandbox_old_volumes`가 보여 주고, 이름을 주면 지웁니다.

### 0.91.0으로 되돌리면

masc는 되돌린 동안 한 일과 올린 뒤에 한 일을 합치지 않습니다. 볼륨을 함께 쓰던 작업 공간은 되돌리기 전에
다른 쪽의 같은 이름 Keeper를 멈춥니다.

| 올린 뒤에 고른 것 | 되돌리면 | 다시 올리면 |
|---|---|---|
| 옛 이름의 볼륨을 복사했다 | 원본으로 켜집니다. 올린 뒤에 한 일은 복사본에 남아 있습니다 | 복사본으로 켜집니다. 되돌린 동안 한 일은 원본에 남습니다 |
| 폴더를 옮겨 복사했다 | 옛 이름의 볼륨이 있으면 그것으로, 없으면 빈 볼륨으로 켜집니다. 원본과 복사본은 남습니다 | 복사본으로 켜집니다 |
| 함께 쓰던 볼륨에서 한쪽만 복사해 나갔다 | 나간 쪽이 원본을 다시 함께 씁니다. 남은 쪽은 묻지 않습니다 | 나간 쪽은 복사본으로 켜집니다 |
| 복사하다 끊겼다 | 원본으로 켜집니다 | 복사가 덜 됐다고 다시 묻습니다 |
| 새로 시작했다 | `-work-` 이름이면 그대로 이어집니다. 번호가 든 `-new-` 이름이면 찾지 못하고, 이미 있던 `-work-` 볼륨으로 켜집니다 | 새로 시작한 볼륨으로 켜집니다 |
| 그대로 쓴다 | 그대로 이어집니다 | 그대로 이어집니다 |
| 복사하고 원본을 지웠다 | 빈 볼륨으로 켜집니다. 파일은 복사본에 있습니다 | 복사본으로 켜집니다 |
