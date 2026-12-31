---
status: reference
---

# Server & Transport

| 항목 | 값 |
|------|-----|
| Status | Draft |
| Team | Server |
| Maps to | `lib/server/`, `lib/sse.ml`, `lib/transport.ml`, `lib/http_server_eio.ml`, `lib/mcp_server_eio*.ml`, `bin/masc_server_process.ml`, `bin/masc_server_shutdown.ml`, `bin/main_stdio_eio.ml` |
| Modules | `lib/server/` and the files in Maps to are the inventory SSOT |
| LOC | Derived from the source tree, not duplicated here |

---

## 1. Purpose

MCP(Model Context Protocol)를 다중 트랜스포트(HTTP/1.1, HTTP/2(h2c 와 TLS ALPN), stdio)로 제공하는 서버 레이어. JSON-RPC 2.0 기반 MCP 요청을 받아 도구 디스패치로 라우팅하고, SSE(Server-Sent Events)로 이벤트를 스트리밍한다.

핵심 설계 결정:

- **httpun-eio** 기반 HTTP/1.1이 canonical transport. Eio direct-style async.
- SSE는 세션마다 전달 큐를 둔다. 발행 순서는 공유 mutex로 정하고 각 연결에서 별도로 전송한다.
- HTTP/2는 `h2-eio` 기반이다. cleartext 리스너(8935)는 `MASC_USE_H2=auto|1|0`로 mode 를 고르고, 기본값 `auto`는 HTTP/1.1과 h2c를 같은 포트에서 자동 감지한다. TLS 리스너(8938, `transport.https_port`)는 ALPN 으로 h2 또는 http/1.1 을 고른다. 두 리스너와 두 프로토콜은 경로 표 하나(`Server_http_ingress` → `Router`)를 탄다.
- stdio 모드는 Claude Code 등 로컬 MCP 클라이언트의 표준 연결 방식.

---

## 2. Architecture

```mermaid
graph TB
    subgraph Clients["클라이언트"]
        CC[Claude Code<br/>MCP stdio]
        GC[Antigravity<br/>MCP HTTP]
        CX[Codex<br/>MCP HTTP]
        DB[Dashboard<br/>Browser SSE]
    end

    subgraph EntryPoints["Entry Points"]
        STDIO[main_stdio_eio.ml<br/>stdin/stdout]
        HTTP[main_eio.ml<br/>:8935 cleartext · :8938 TLS]
    end

    subgraph TransportLayer["Transport Layer"]
        INGRESS[server_http_ingress<br/>HTTP/1.1 + HTTP/2, 경로 표 하나]
        MCP_HTTP[server_mcp_transport_http<br/>POST /mcp + GET /mcp SSE]
    end

    subgraph CoreServer["Core Server"]
        MCP_EIO[mcp_server_eio<br/>JSON-RPC handler]
        SSE_MOD[sse.ml<br/>event registry + broadcast]
        AUTH[server_auth + auth<br/>token verification]
        ROUTES[server_routes_http<br/>REST API router]
    end

    subgraph Dispatch["Tool Dispatch"]
        TD[tool_dispatch.ml<br/>MCP tool catalog]
    end

    CC -->|stdio| STDIO
    GC -->|HTTP POST| HTTP
    CX -->|HTTP POST| HTTP
    DB -->|HTTP GET SSE| HTTP

    STDIO --> MCP_EIO
    HTTP --> INGRESS
    INGRESS --> MCP_HTTP & ROUTES
    MCP_HTTP --> MCP_EIO

    MCP_EIO --> TD
    MCP_EIO --> SSE_MOD
    MCP_HTTP --> AUTH
    ROUTES --> AUTH
```

---

## 3. Transport Matrix

| Transport | Protocol Stack | Module | Port | 활성화 조건 | Status |
|-----------|---------------|--------|------|------------|--------|
| HTTP/1.1 | httpun-eio | `server_http_ingress` + `server_mcp_transport_http` | 8935 | 기본값 | Canonical |
| HTTP/2 (h2c) | h2-eio | `server_h2_gateway`(연결 어댑터) + `server_http_ingress` | 8935 | `MASC_USE_H2=auto` (기본) 또는 `1` | Available |
| HTTPS (TLS 1.3, ALPN h2 또는 http/1.1) | tls-eio + h2-eio / httpun-eio | `server_bootstrap_http.serve_tls` + `server_http_ingress` | 8938 | 기본 켜짐, `transport.https_port = 0` 으로 끔 | Available |
| stdio | Eio stdin/stdout | `main_stdio_eio` + `mcp_server_eio.run_stdio` | N/A | `masc-stdio` 실행 | Available |

---

### 요청 종류별 경로

| 요청 | 전송과 응답 |
|---|---|
| 도구 호출 | 로컬 프로세스는 stdio로, 원격 클라이언트는 `POST /mcp`로 JSON-RPC를 보낸다. HTTP 클라이언트는 `Accept: application/json, text/event-stream`을 보내고 응답의 Content-Type에 따라 읽는다. |
| MCP 알림 구독 | 세션 기반 MCP의 에이전트 스트림은 `GET /mcp`다. 2026-07-28의 구독은 `POST /mcp`로 보낸 `subscriptions/listen`의 SSE 응답에서 읽는다. |
| Dashboard 실시간 갱신 | 로그인한 사용자는 세션 쿠키로 `GET /api/v1/auth/events`를 구독한다. |
| TUI 관찰과 현재 상태 조회 | 관찰 이벤트는 observer SSE에서, Keeper 수와 운영자 조치 여부는 `GET /api/v1/stream/fleet`에서 읽는다. 서버는 이 스트림에 연결된 클라이언트가 있을 때만 fleet 을 잰다. 초기 상태나 재동기화에 필요한 스냅샷은 해당 HTTP 조회 API에서 읽는다. |
| Presence | `GET /events/presence`의 SSE는 연결 중 발생한 상태 변화를 전한다. |
| AG-UI | `POST /api/v1/keepers/chat/stream`은 Keeper 대화 프레임을, `GET /ag-ui/events`는 MASC 이벤트를 AG-UI 프레임으로 보낸다. 둘 다 SSE 응답이다. |
| VM 터미널 | HTTP/1.1의 `GET /api/v1/infra/sandboxes/workspace-pool/terminal`에서 WebSocket으로 업그레이드한다(§9). |

## 4. MCP Protocol

### 4.1 JSON-RPC 2.0 Wire Format

MCP는 JSON-RPC 2.0 위에 구축된다. 모든 요청은 동일한 구조를 따른다:

```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "method": "tools/call",
  "params": {
    "name": "masc_status",
    "arguments": {}
  }
}
```

응답:

```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "result": {
    "content": [{"type": "text", "text": "..."}]
  }
}
```

에러 응답:

```json
{
  "jsonrpc": "2.0",
  "id": null,
  "error": {
    "code": -32601,
    "message": "Method not found"
  }
}
```

### 4.2 표준 JSON-RPC 에러 코드

코드와 기본 문구는 `lib/mcp_error_code.ml` 이 정한다.

| Code | 이름 | 설명 |
|------|------|------|
| -32700 | Parse Error | JSON 파싱 실패 |
| -32600 | Invalid Request | 유효하지 않은 JSON-RPC 요청 |
| -32601 | Method Not Found | 존재하지 않는 메서드 |
| -32602 | Invalid Params | 유효하지 않은 파라미터 |
| -32603 | Internal Error | 서버 내부 오류 |
| -32001 | `Auth_error` | Unauthorized |
| -32002 | `Not_ready` | 서버가 아직 준비되지 않음 |
| -32003 | `Provider_timeout` | upstream provider timeout |
| -32004 | `Tool_dispatch_failure` | 도구 디스패치 실패 |
| -32005 | `Backpressure_shed` | backpressure 로 끊음. `Last-Event-ID` 로 이어받는다 |
| -32006 | `Session_evicted` | 서버 정책으로 세션 evict |
| -32007 | `Insufficient_scope` | scope 부족 |
| -32020 | `Header_mismatch` | 헤더 불일치 (MCP 2026-07-28 지정) |
| -32022 | `Unsupported_protocol_version` | 지원하지 않는 protocol version (MCP 2026-07-28 지정) |

### 4.3 MCP Protocol Version

`Mcp_transport_protocol.supported_protocol_versions`가 서버에서 지원하는 버전을 정한다. 세션 기반 버전(2025-03-26, 2025-06-18, 2025-11-25)은 `initialize`의 `params.protocolVersion`으로 협상한다. 2026-07-28은 매 요청에 버전을 명시한다.

- `mcp_protocol_versions`: 지원 버전 목록(위 값의 별칭)
- `mcp_protocol_version_default`: 기본 버전(`Mcp_transport_protocol.default_protocol_version` 의 별칭)
- 세션별 버전은 세션 레지스트리에 기록된다(`remember_protocol_version`).
- 동일 세션에서 버전 변경 시도는 `validate_protocol_version_continuity`가 거부한다.

### 4.4 MCP Session Management

세션 기반 MCP에서 세션은 `Mcp-Session-Id` 헤더로 식별된다. 세션 ID는 서버가 발급하는 불투명한 문자열이다. 세션 레코드는 `Session.McpSessionStore.mcp_session`(`lib/session.mli`)이다.

세션 생명주기:

1. **생성**: `initialize` 요청 시 새 session ID 발급. 서버가 `Mcp-Session-Id` 응답 헤더로 반환.
2. **유지**: 이후 모든 요청에 `Mcp-Session-Id` 헤더 포함 필수 (initialize/ping 제외).
3. **삭제**: `DELETE /mcp` 요청 시 세션 종료. SSE 연결 해제 + 리소스 구독 정리.

2026-07-28 요청은 세션 ID를 쓰지 않는다. 각 요청의 `MCP-Protocol-Version`과 본문 `params._meta`가 버전을 지정하며, `Mcp-Method` 헤더는 본문의 메서드와 일치해야 한다.

### 4.5 Tool Profile (Endpoint 분리)

MCP 엔드포인트별로 노출되는 도구 집합이 다르다:

```ocaml
type tool_profile =
  | Full              (* /mcp - 전체 도구 *)
  | Managed_agent     (* /mcp/managed - 제한된 도구 세트 *)
  | Operator_remote   (* /mcp/operator - operator 전용 도구 *)
  | Seat              (* /mcp/play - catalog 권한이 CanPlayMachine 인 도구 *)
```

동일 session ID로 다른 profile의 엔드포인트에 접근하면 `409 Conflict`를 반환한다 (`validate_mcp_session_profile`).

---

## 5. SSE Event Streaming

**소스**: `lib/sse.ml`

### 5.1 동시성 모델

SSE는 per-session `Eio.Stream.t` mailbox 패턴으로 구현된다:

1. SSE 연결 시 `Sse.register`가 session당 `Eio.Stream.t`를 생성한다. capacity 는 256이다.
2. `broadcast`는 세션 종류, workspace instance와 payload 가시성에 맞는 수신자를 선택한다.
3. `delivery_fanout_mutex` 안에서 이벤트 ID 할당, replay 기록, 선택한 세션들의 큐에 넣기를 순서대로 처리한다.
4. 각 연결은 자기 큐를 읽어 HTTP 응답에 쓴다. 큐가 찬 연결은 mutex를 놓은 뒤 종료한다.

### 5.2 Session Kind

SSE 세션은 세 종류로 분류된다(`Sse.session_kind`):

| Kind | 대상 | 수신 이벤트 |
|------|------|-----------|
| `Observer` | Dashboard, 읽기 전용 뷰어 | 관찰 이벤트·스냅샷 갱신 |
| `Agent_stream` | MCP 에이전트 연결 | 해당 세션에 보낸 JSON-RPC 메시지와 `All` 대상 JSON-RPC broadcast |
| `Presence` | presence 스트림 | presence 이벤트. replay buffer 에 넣지 않는다 |

`broadcast_to` 함수로 대상을 지정할 수 있다:

```ocaml
type broadcast_target =
  | All
  | Observers
  | Presence_only
```

서버 프로세스 하나는 base path 하나만 맡는다. 그래서 대상은 세션 종류로만 고른다.

보내기 함수는 모두 주제(`Sse.About.t`)를 필수 인자로 받는다. 주제는 `Workspace`, `Keeper k`, `Operators` 중 하나다.
대상은 세션 종류를 고르고, 주제는 그 안에서 읽는 사람을 고른다.
`Keeper k` 와 `Operators` 사건은 세션이 등록할 때 낸 읽는 사람 함수가 허락할 때만 그 세션이 읽는다.
계정 observer stream(`/api/v1/auth/events`)도 같은 규칙(`Server_keeper_event_readers.reads`)으로 거른다.

`broadcast ~about json`은 `broadcast_to ~about All json`과 동일하다.

### 5.3 Event Format

MCP 알림 한 건의 SSE 예시다.

```
id: 42
event: message
data: {"jsonrpc":"2.0","method":"notifications/message","params":{...}}

```

MCP 스트림의 `data`는 JSON-RPC 메시지다. Presence는 `event: presence`를 쓰고, Keeper 채팅의 `data`는 AG-UI 프레임이다. MASC broadcast ID는 증가하는 정수이며, Keeper 채팅 프레임의 ID는 저널 위치 `<seq>:<index>`다.

### 5.4 Resumability

MASC broadcast 스트림은 전달 이력을 보관한다.

- 최근 이벤트를 replay buffer(`event_buffer`)에 둔다. 크기는 1000, TTL 은 300초다
- 단일 사용자 observer는 응답의 `X-Masc-Sse-Instance-Id`와 `X-Masc-Sse-Replay`를 확인한다. 재연결 시 같은 인스턴스 ID와 마지막 이벤트의 `Last-Event-ID`를 함께 보낸다. 인스턴스가 바뀌었거나 보관 범위를 벗어났으면 스냅샷을 다시 읽는다.
- 대시보드 observer는 서버가 커서에서 빠짐없이 이어 준 연결(`resumed`)이 아니면, 스트림이 붙기 전에 읽은 화면에 다시 읽으라고 알린다. 커서 없이 처음 붙은 연결(`fresh`)도 같다. 읽은 뒤 스트림이 붙기 전에 바뀐 것은 어떤 프레임도 알리지 않는다.
- 2026-07-28의 `subscriptions/listen`은 요청 단위 스트림이다. 위 observer 커서의 적용 대상은 단일 사용자 MASC observer다.

### 5.5 Connection Guard

SSE 재연결 폭주(connection storm)를 방지하는 rate limiter:

| `runtime.toml` `[transport]` 키 | 기본값 | 설명 |
|---------|--------|------|
| `sse_reconnect_min_interval_s` | 1.0 | session별 최소 재연결 간격 (`<= 0` 이면 비활성) |
| `sse_connect_window_s` | 60.0 | sliding window 크기 (`<= 0` 이면 비활성) |
| `sse_connect_max_in_window` | 10 | window 내 최대 연결 수 (`<= 0` 이면 비활성) |

제한 초과 시 `429 Too Many Requests` + `Retry-After` 헤더를 반환한다.

### 5.6 External Subscriber Hook

SSE 레지스트리 밖의 소비자(play 방 이벤트 스트림, model·tool metrics 스트림)가 broadcast 이벤트를 수신할 수 있다:

```ocaml
Sse.subscribe_external ~id:"play-123"
  ~is_alive:(fun () -> not (Server_sse_response.is_closed response))
  ~callback:(fun event -> Server_sse_pump.Queue.push queue event)
  ()
```

- `is_alive`가 `false`를 반환하면 자동 제거 (리소스 누수 방지)
- broadcast 완료 후 동기적으로 호출됨

### 5.7 Transport resource boundaries

Each client owns its stream buffer and request-scoped cancellation. A slow or
closed client may end only that transport connection; it cannot block the
broadcast producer, another client, or a Keeper lane. Replay/pagination uses a
durable cursor rather than age/count-based deletion of canonical events.

Transport buffer sizes and request timeouts, when required by the HTTP stack,
are explicit deployment inputs and observations. They are not hardcoded Keeper
admission or lifecycle policy.

HTTP/1.1 연결 설정은 `Server_bootstrap_http.h1_config` 가 만들고 cleartext·Auto·TLS 가 같이 쓴다. httpun 은 요청 줄을 읽고 나서 한 번, 헤더 줄 하나를 읽을 때마다 한 번씩 읽은 바이트를 버퍼에서 비운다. 그래서 요청 줄 하나와 헤더 줄 하나하나가 읽기 버퍼(`transport.h1_read_buffer_size`, 기본 16384)에 들어가야 하고, 머리 전체는 버퍼보다 커도 된다. 버퍼보다 긴 줄은 경로에 닿기 전에 거절된다. 대시보드는 URL 이 7,500자 이하인 GraphQL 읽기를 GET 으로 보내고(`dashboard/src/core/relay-environment.ts` 의 `GRAPHQL_GET_URL_LIMIT`), 그 URL 은 요청 줄에 그대로 들어간다. httpun 기본값 4096 은 URL 4,498자 Goals 쿼리를 400 으로 거절했다. HTTP/2 는 이 키를 쓰지 않는다.

---

## 6. HTTP Route Map

### 6.0 Request authority admission

라우팅, 인증, credential I/O보다 먼저 `Server_request_authority`가 요청의
authority를 한 번만 분류한다. HTTP/1.1은 case-insensitive `Host` 필드 전체를
읽어 `Missing | Single authority | Multiple | Malformed | Untrusted`로 닫고,
configured bind identity 또는 명시된 base URL(runtime.toml
`transport.http_base_url`) identity와 일치하는
`Single`만 request fiber에 바인딩한다. 바인딩 값은 `(scheme, authority,
trust_class)`를 함께 보존한다. HTTP/2는 `:authority`만 authority 원천으로 쓰며
`Host`가 함께 있으면 정규화한 host와 typed `:scheme` 기본 port가 같은지 교차
검증한다.
반복 `:authority`, 반복 `Host`, userinfo, 불완전 IPv6/port, 두 authority의
불일치와 미신뢰 Host는 모두 route projection 전에 400이다. H2의 authority 없는
`OPTIONS *`는 일반 missing authority와 합치지 않고 지원하지 않는 request
target으로 명시적으로 거부한다.

Auth/CORS, redirect, OpenAPI, discovery/runtime projection은 이
typed authority만 소비한다. downstream에서 raw `Host`/`:authority`를 다시
고르거나 설정 host로 fallback하는 경로는 두지 않는다.

### 6.0.1 Workspace precondition

두 전송의 공용 입구 `Server_http_ingress` 는 rate limit 과 MCP origin 검사 다음,
라우팅 바로 앞에서 `Server_workspace_precondition` 확인을 거친다(#43356). 한
작업 공간을 보고 요청하는 client 는 두 헤더를 같이 보낸다.

| 헤더 | 값 |
|---|---|
| `x-masc-expected-base-path` | `/health` 의 `paths.effective_base_path` |
| `x-masc-expected-masc-root` | `/health` 의 `paths.effective_masc_root` |

서버는 헤더가 붙은 요청마다 자기 작업 공간 경로를 `/health` 와 같은 함수
(`Server_base_path_diagnostics.served_paths`)로 풀어서 문자열로 비교한다. 그래서
`/health` 와 이 확인은 늘 같은 경로를 말하고, 부팅 뒤에 symlink 가 바뀌면 둘 다
새 경로를 말한다. 다르게 적은 경로(끝의 `/`, symlink)는 다른 작업 공간이다.
헤더가 없는 요청은 경로를 풀지 않는다.

| 경우 | 응답 |
|---|---|
| 두 헤더가 다 없음 | 확인 없이 라우팅 |
| 하나만 있음, 반복, 빈 값, 상대 경로 | 400 `invalid_workspace_precondition` |
| 다른 작업 공간 | 409 `workspace_precondition_failed` |
| 서버 상태가 아직 없거나 ready 전 | 503 `server_booting`, `retry-after: 1` |

형식이 틀리면 다른 것을 보기 전에 400 이다. 서버 상태가 있으면 ready 전이라도
다른 작업 공간이면 409 다. 본문은 `Server_refusal` 모양(`error` 문장과 `code`)이고
서버 경로를 담지 않는다.

`/health` 는 확인하지 않는다. 거절을 받은 client 가 서버가 어느 작업 공간을
보는지 읽는 곳이라서다. 작업 공간 경로는 서버 상태를 읽을 수 있는 요청에만
준다(6.0.2). 이 확인은 route 인증보다 먼저 돈다. 그래서 인증 없는 client 도 자기가
적은 경로가 서버의 경로와 같은지는 알 수 있다.

### 6.0.2 Health probe

`GET /health`, `GET /health/live`, `GET /health/ready` 는 route 인증 없이 누구에게나
답한다(`Always_public`). 서버 상태를 읽을 수 없는 요청은 세 handler 에서 아래
공개 probe 만 받는다. 호스트, 작업 공간, 빌드, 프로세스에 관한 값은 없다
(`Server_health_public`).

| 경로 | 공개 probe 본문 | 상태 |
|---|---|---|
| `/health` | `server`(`"masc"`), `version`(release 버전), `account_mode`, `auth_methods` 네 키 | 200 |
| `/health/live` | `live` | 200 |
| `/health/ready` | `ready`, `phase` | 준비됐으면 200, 아니면 503 |

`phase` 는 `blocking`, `ready`, `degraded` 중 하나다. `/health/live` 와
`/health/ready` 는 credential 을 읽지 않고 모든 요청에 같은 본문을 준다.

`/health` 는 `Auth_gate` 로 요청이 누구인지 판정한다
(`Server_routes_http_runtime.serve_multi_account_health`). credential 은 7.2 를 따른다.

| 요청 | `/health` | `/health?full=1` |
|---|---|---|
| credential 없음 | 공개 probe | 401 |
| Admin 의 세션 | 전체 본문 | 요청할 때 잰 full health |
| Worker 의 세션, `Read_state` 범위의 PAT, service credential | 전체 본문 | 403 |
| Player credential | 403 | 403 |
| 7.2 에서 거절되는 credential | 401 | 401 |
| 권한 기록을 읽지 못함 | credential 이 없으면 공개 probe, 있으면 503 | 503 |

전체 본문은 공개 probe 의 네 키에 `paths`, `build`, `startup` 같은 서버 상태를 더한
응답이다.
작업 공간이 게시되기 전에는 `/health` 가 공개 probe 를 준다.

client 별 rate limit 은 credential 을 읽지 않는 probe 만 건너뛴다. `/health/live` 와
`/health/ready` 는 늘 건너뛴다. `/health` 는 `Authorization` 과
`x-masc-internal-token` 이 둘 다 없는 요청만 건너뛴다. 둘 중 하나라도 있으면 서버가
credential 을 확인하므로 다른 요청처럼 센다
(`Server_http_ingress.health_probe_exempt`). 계정 서버의 `/health` 는 credential 을
읽지 않아서 경로만으로 건너뛴다.

### 6.1 MCP 엔드포인트 (`Server_routes_http_routes_frontend` 가 경로 표에 등록, 두 전송 공용)

| Method | Path | Handler | 설명 |
|--------|------|---------|------|
| POST | `/mcp` | `handle_post_mcp ~profile:Full` | MCP JSON-RPC (전체 도구) |
| GET | `/mcp` | `handle_get_mcp` | SSE 스트림. 기본은 `Agent_stream`, `sse_kind=observer`는 관찰 스트림을 연다 |
| DELETE | `/mcp` | `handle_delete_mcp` | MCP 세션 종료 |
| POST | `/mcp/managed` | `handle_post_mcp ~profile:Managed_agent` | 관리 에이전트 MCP |
| DELETE | `/mcp/managed` | `handle_delete_mcp ~profile:Managed_agent` | 관리 에이전트 세션 종료 |
| POST | `/mcp/operator` | `handle_post_mcp ~profile:Operator_remote` | Operator MCP |
| GET | `/mcp/operator` | `handle_get_mcp ~profile:Operator_remote` | Operator SSE |
| DELETE | `/mcp/operator` | `handle_delete_mcp ~profile:Operator_remote` | Operator 세션 종료 |
| POST | `/mcp/play` | `handle_post_mcp ~profile:Seat` | Seat MCP. GET 은 없다(405) |
| DELETE | `/mcp/play` | `handle_delete_mcp ~profile:Seat` | Seat 세션 종료 |
| OPTIONS | `*` | `options_handler` | CORS preflight. `Server_http_ingress` 가 라우팅 전에 답한다 |

### 6.2 REST API 라우트 (server_routes_http 조립)

`lib/server/server_routes_http.ml` 의 `make_routes` 가 `Server_routes_http_routes_<이름>.add_routes` 를
차례로 이어 붙여 HTTP Router 를 만든다. 라우트 모듈의 목록과 순서는 그 파일이 기준이다.

주요 REST 라우트 그룹:

| 그룹 | Prefix | 모듈 | 예시 경로 |
|------|--------|------|----------|
| Frontend | `/`, `/health` | `_frontend` | `GET /health`, `GET /api/v1/openapi.json` |
| Dashboard | `/api/v1/dashboard/*` | `_dashboard` | `GET /api/v1/dashboard/transport-health` |
| Workspace | `/api/v1/workspace/*`, `/api/v1/git/*` | `_workspace` | `GET /api/v1/workspace/children` |
| Provider Runs | `/api/v1/providers`, `/api/v1/models/*` | `_provider_runs` | `GET /api/v1/providers` |
| Runtime | `/api/v1/runtime/*` | `_dashboard` / `_activity` | `GET /api/v1/runtime/alerts` |
| Activity | `/api/v1/activity/*` | `_activity` | `GET /api/v1/activity/events` |
| Channel Gate | `/api/v1/gate/*` | `_channel_gate` | `GET /api/v1/gate/keepers` |
| Lane Add-ons | `/api/v1/lane-addons/*` | `_lane_addons` | `GET /api/v1/lane-addons` |
| Board | `/api/v1/board/karma/ledger`, `/api/v1/tools/masc_board_*` | `_activity` | `POST /api/v1/tools/masc_board_post` |
| OpenAPI | `/api/v1/openapi.json` | `_frontend` (`Transport.Rest`) | OpenAPI 3.1 문서 자동 생성 |

### 6.3 Dashboard Static Files

| Path | 제공 방식 |
|------|----------|
| `/dashboard`, `/dashboard/` | `assets/dashboard/index.html` (SPA entry) |
| `/dashboard/assets/*` | Vite 빌드 산출물 정적 파일 |

---

## 7. Authentication

**소스**: `lib/auth_gate.ml`, `lib/auth/authz_credential_presentation.ml`,
`lib/auth/authz_browser_request.ml`, `lib/server/server_auth_context.ml`

### 7.1 인증 모델

모든 서버는 다계정 서버다. 누가 무엇을 할 수 있는지는 권한 기록
`.masc/auth/authz.jsonl` 과 base path 밖의 외부 high-water 저장소가 정한다.
요청마다 `Auth_gate` 가 credential 하나를 읽고, 경로의 `Route_access` 가 요구하는
권한과 비교한다. 거절은 `{"error":"<이유>"}` 로 답한다
(`Auth_gate.answer`).

```
.masc/auth/
  config.json                -- 로그인 클라이언트(github, google). 다른 키가 있으면 서버가 시작하지 않는다
  authz.jsonl                -- 권한 기록. 첫 줄은 Fresh_bootstrap 모드 사건
  local-operator.key         -- 로컬 운영자의 비밀 값. loopback 의 POST /api/v1/auth/local-login 이 받는다
  local-operator.session     -- 로컬 운영자의 세션 쿠키 값
  local-operator.pat         -- masc mcp-config 가 마지막으로 발급한 PAT
  local-operator-link.html   -- masc dashboard 가 마지막으로 연 일회용 로그인 페이지
  credential-use.json        -- 자격 증명마다 마지막으로 맞은 요청의 시각과 User-Agent. 판단에 쓰지 않는다
  slack-guest-codes.json     -- 아직 쓰지 않은 Slack 손님 초대 코드의 해시와 발급한 사람·Keeper·시각. 코드 원문은 없다
```

### 7.2 Credential

요청은 credential 을 하나만 낸다.

| Credential | 전달 | 주체와 role |
|---|---|---|
| 브라우저 세션 | 쿠키 `__Host-masc_session` | 사람. 권한 기록의 Admin, Worker, Player |
| PAT | `Authorization: Bearer mpat_…` | 사람. 7.4 의 PAT 규칙을 따른다 |
| Service credential | `Authorization: Bearer msvc_…` | 서비스. Worker |
| Player credential | `Authorization: Bearer mplay_…` | Player 손님 |

아래는 401 이다.

- 접두어가 없는 bearer 와 `x-masc-internal-token`: `multi-account mode refuses a legacy bearer`
- `/mcp` 와 `/api/v1/auth/events` 의 query string credential: `multi-account mode reads no credential from a query string`
- 두 개 이상의 credential(쿠키와 bearer 를 함께 보낸 요청 포함)
- `mat_` 로 시작하는 MCP OAuth token
- 읽을 수 없거나, 만료됐거나, 폐기된 credential

권한 기록을 읽지 못하면 503 이다. 잘못된 credential 과 일시적 저장소 오류를
같은 상태로 답하지 않는다.

### 7.3 세션 요청

`GET`·`HEAD` 는 같은 origin 이거나 `Origin` 이 없어야 한다. 그 밖의 method 는 같은
origin 의 `Origin` 과, 세션의 CSRF token 을 담은 `x-masc-csrf-token` 을 보내야 한다.
CSRF token 은 `GET /auth/session` 의 `csrf_token` 이다. 다른 origin 의 요청은
method 와 상관없이 거절한다(`Authz_browser_request.unsafe_needs`).

### 7.4 권한 체계 (RBAC)

| Role | 권한 범위 |
|------|----------|
| `Admin` | 모든 권한 (`CanAdmin`, `CanInit`, `CanReset` 포함) |
| `Worker` | 읽기, 도구 호출, broadcast, task 추가·claim·complete, vote, `CanPlayMachine` |
| `Player` | 머신/게임 레인 조작 (`CanPlayMachine` 하나) |

PAT 는 `CanAdmin`, `CanInit`, `CanReset` 을 받지 않는다(403,
`a PAT does not get …`). 나머지 권한은 PAT 범위의 효과로 본다. `CanReadState` 는
`Read_state`, task·broadcast·vote·`CanPlayMachine` 은 `Use_tool` 이다
(`Auth_gate.pat_effect`).

도구 호출은 `Tool_catalog` 에 등록된 도구별 `required_permission` 을 요구한다.
등록되지 않은 도구 이름은 접두사와 상관없이 거부한다(`Auth_gate.tool_need`).

### 7.5 Admin 인증

Admin 전용 HTTP 경로는 `Route_access.Permission CanAdmin`,
`Token_permission CanAdmin`, `Private_token_permission CanAdmin` 이다. Admin 인 사람의 세션만 통과한다. 로컬 운영자는
`local-operator.key` 로 받은 세션을 쓴다. `masc dashboard`, `masc login`, TUI 가
그 세션을 받는다. 운영자 로그인과 클라이언트 연결은
[Signing in](../guides/sign-in.md)을 따른다.

### 7.6 CORS

```
Access-Control-Allow-Origin: <origin>
Access-Control-Allow-Methods: GET, POST, DELETE, OPTIONS
Access-Control-Allow-Headers: Content-Type, Accept, Origin, Authorization,
  Idempotency-Key, Mcp-Session-Id, Mcp-Protocol-Version, Last-Event-Id,
  X-MASC-Agent, X-MASC-Agent-Name
Access-Control-Expose-Headers: Mcp-Session-Id, Mcp-Protocol-Version
Access-Control-Allow-Credentials: true
```

HTTP/1.1과 HTTP/2 모두 MCP 경로(`/mcp`, `/mcp/managed`,
`/mcp/operator`, `/mcp/play`)에서 같은 typed request authority를 기준으로
Origin을 비교한다. `Origin`은 `get_multi`로 정확히 한 필드만 허용하고, path,
query, fragment, trailing bytes 없이 HTTP(S) serialized-origin 문법 전체를
소비한다. scheme/host/effective-port가 모두 같아야 `Same_origin`이며,
HTTP(S)가 아닌 scheme, userinfo, 부분 파싱 값은 거부한다. Origin이 없는 native
client는 허용한다. 로컬 Vite cross-port는 명시된 loopback dev-origin 목록의
정확한 typed 값일 때만 별도 `Allowed_dev_origin`으로 허용하며 loopback alias를
`Same_origin`으로 합치지 않는다.

---

## 8. HTTP/2

**소스**: `lib/server/server_h2_gateway.ml`(연결 어댑터), `lib/http_reqd.ml`(응답 손잡이), `lib/http_h2_response_ledger.ml`(응답 자원 원장), `lib/server/server_bootstrap_http.ml`(리스너, `h2_config`), `lib/server/server_http_ingress.ml`(공용 입구)

### 8.1 활성화

cleartext 리스너(8935): `MASC_USE_H2=auto`는 같은 포트에서 HTTP/1.1과 HTTP/2 prior-knowledge 연결을 첫 바이트로 판별한다. `1`/`h2_only`는 HTTP/2만, `0`/`h1_only`는 HTTP/1.1만 받는다. 그 밖의 값은 서버 시작 전에 거부된다.

TLS 리스너(8938, `transport.https_port`, 0 이면 끔): TLS 1.3 handshake 의 ALPN 결과로 h2 또는 http/1.1 연결 핸들러를 고른다. ALPN 없이 끝난 handshake 는 http/1.1 핸들러로 가고 `https_listener.alpn_none_total` 에 센다. 인증서는 `transport.tls_cert_file`/`tls_key_file`, 없으면 `<base>/.masc/tls/` 의 자체 서명 인증서다. 브라우저와 cloudflared 는 ALPN 으로만 HTTP/2 를 고르므로 HTTP/2 멀티플렉싱은 이 리스너로 받는다. 설정·인증서·확인 명령은 `docs/guides/https-and-http2.md` 에 있다.

### 8.2 동작 방식

경로 표는 하나다. H2 어댑터는 연결 층만 맡는다: 스트림 registry 와 요청 fiber(`Server_h2_stream_registry`), `H2.Request.t` 를 `Httpun.Request.t` 로 옮기기(`Http_reqd.request_of_h2`: `:authority` 가 `host` 로, version 2.0), `:scheme`/`:authority` 검사(`Server_request_authority.classify_h2_request`), `Http_reqd.Http2` 손잡이 만들기. 그 뒤는 HTTP/1.1 과 같은 `Server_http_ingress.serve` 를 부른다(rate limit → MCP origin·버전 검사 → workspace 전제조건 → `Router.dispatch`, 인증은 route 안). 핸들러 서명이 `Httpun.Request.t -> Http_reqd.t -> unit` 하나라서 한쪽 전송에만 경로를 더하는 일이 생기지 않는다.

응답은 `Http_reqd`(닫힌 합타입 `Http1 | Http2`)가 전송별로 쓴다. H2 쪽은 응답 자원 원장(`Http_h2_response_ledger`)에 바이트를 예약하고 flush 뒤 돌려준다. 예약이 안 되면 빈 503 `no-store` 로 답하고, 스트리밍 중 용량이 다하면 그 스트림만 리셋한다(`docs/guides/h2-response-resources.md`). connection 전용 헤더(`connection`, `keep-alive`, `proxy-connection`, `transfer-encoding`, `upgrade`)는 H2 응답에서 뺀다(RFC 9113 §8.2.2).

H2 연결 설정은 `Server_bootstrap_http.h2_config` 하나가 만들고 cleartext·TLS 가 같이 쓴다: server push 끔(RFC 9113 §8.4), `transport.h2_max_concurrent_streams`(100), `transport.h2_initial_window_size`(기본 134217728 = 2^27, h2 라이브러리 기본). 최대 프레임 크기는 라이브러리 기본 16384 로 고정이고 키는 두지 않는다(#49940).

HTTP/1.1 과 다른 점: 한 연결에 SSE 스트림을 여럿 둘 수 있다(브라우저의 origin 당 6연결 상한 밖). WebSocket 업그레이드 경로(`/api/v1/infra/sandboxes/workspace-pool/terminal`)는 426 이다(h2 에 RFC 8441 extended CONNECT 가 없다). `subscriptions/listen` 의 막힌 구독자는 HTTP/1.1 과 같은 규칙으로 내려간다(stall 또는 reset). 스트림·연결 하나의 예외는 그 H2 연결 안에서만 처리되고 리스너나 다른 세션을 멈추지 않는다.

### 8.3 Cloudflare Tunnel

```
Browser --[HTTPS/HTTP2]--> Cloudflare --[HTTP/1.1 :8935 | HTTPS+HTTP/2 :8938]--> MASC
```

cloudflared 는 origin 에 HTTP/2 를 TLS 로만 보낸다. `service: https://127.0.0.1:8938` 과 `originRequest.http2Origin: true`(자체 서명이면 `noTLSVerify: true`)로 바꾸면 origin 도 HTTP/2 다. 그대로 두면 origin 은 8935 HTTP/1.1 이고 Cloudflare 가 브라우저에만 HTTP/2 를 준다.

---

## 9. WebSocket 업그레이드

**소스**: `lib/server/server_websocket_upgrade.ml`

관리하는 Firecracker VM 의 터미널은 RFC 6455 업그레이드로 양방향 연결을 연다.

- `ws_upgrade_accept`: 업그레이드 요청의 `Sec-WebSocket-Key`(16바이트)와 `Sec-WebSocket-Version: 13` 을 검사하고 accept 토큰을 만든다.
- `respond_and_drive_upgrade`: 101 을 보낸 뒤 소켓을 ws-direct 런타임에 넘긴다.
- 인바운드 상한: `[transport] ws_max_inbound_frame_bytes`(기본 1 MiB), `ws_max_inbound_message_bytes`(기본 2 MiB). 넘으면 close code 1009 로 닫는다.

이 도구를 부르는 경로는 VM 터미널(`/api/v1/infra/sandboxes/workspace-pool/terminal`, `server_workspace_terminal.ml`) 하나다.

---

## 10. Stdio Transport

**소스**: `bin/main_stdio_eio.ml`, `lib/mcp_server_eio.ml` (`run_stdio`), `lib/mcp_server_eio_protocol.ml` (`detect_mode`)

### 10.1 Protocol Detection

```ocaml
type transport_mode = Framed | LineDelimited
```

stdin의 첫 줄을 읽어 Content-Length 프레이밍 여부를 판단한다:
- `Content-Length:` 로 시작: `Framed` 모드 (표준 MCP)
- 그 외: `LineDelimited` 모드 (한 줄 = 한 JSON-RPC 메시지)

### 10.2 동작

- stdin에서 JSON-RPC 요청을 읽고, `mcp_server_eio.handle_request`로 처리한 후 stdout으로 응답을 쓴다.
- 서버 상태 초기화는 HTTP 서버와 동일하게 `Server_runtime_bootstrap`를 통해 수행한다.
- BasePath lease 를 잡은 뒤 HTTP 부팅과 같은 계정 모드 판정(`Authz_boot_mode_read.boot`)을 거친다. 단일 사용자가 아니면 부팅을 거절한다. 이 판정이 만든 단일 사용자 값으로 process 의 접근 값을 올리고(`Runtime_account_access.publish`), `initialize_owner_state_blocking` 은 올린 접근 값만 받는다.
- Keeper bootstrap, background maintenance, board flush 등 모든 부트스트랩 절차를 거친다.

---

## 11. Request Flow

### 11.1 HTTP/1.1 POST /mcp 처리 흐름

```mermaid
sequenceDiagram
    participant C as MCP Client
    participant H as main_eio (httpun)
    participant A as Auth_gate
    participant T as server_mcp_transport_http
    participant M as mcp_server_eio
    participant D as tool_dispatch
    participant S as Sse

    C->>H: POST /mcp (JSON-RPC body)
    H->>H: Origin 검증
    H->>H: Protocol version 검증
    H->>A: decide(route access, request)
    A-->>H: Authenticated caller / Error

    alt Auth 실패
        H-->>C: 401 Unauthorized
    end

    H->>T: handle_post_mcp(deps ~admitted:principal, request, reqd)
    T->>T: Session ID 추출/생성
    T->>T: Profile 검증 (Full/Managed/Operator)
    T->>T: Accept header 분류 (Json / Sse / Rejected)
    T->>M: handle_request(state, body_str)
    M->>M: JSON-RPC 파싱
    M->>D: execute_tool_eio(name, arguments)
    D-->>M: (success, result_json)
    M-->>T: Yojson.Safe.t 응답

    alt Notification (id = null)
        T-->>C: 202 Accepted (빈 body)
    else Response
        T-->>C: 200 OK + JSON-RPC response
        T->>S: broadcast(event) [if SSE-worthy]
    end
```

### 11.2 SSE 연결 흐름

```mermaid
sequenceDiagram
    participant C as Client
    participant H as main_eio
    participant T as server_mcp_transport_http_conn
    participant S as Sse

    C->>H: GET /mcp (Accept: text/event-stream)
    H->>T: handle_get_mcp(request, reqd)
    T->>T: check_sse_connect_guard(session_id)
    alt Rate limited
        T-->>C: 429 Too Many Requests
    end
    T->>S: register(~auth, ~on_disconnect, session_id, ~last_event_id)
    S-->>T: (client_id, delivery_stream)
    T-->>C: 200 OK (Transfer-Encoding: chunked, Content-Type: text/event-stream)
    T->>T: Event replay (replay_after_for_session last_id)
    T-->>C: Replayed events

    loop SSE Connection
        S->>T: pop(session_id) -> event
        T-->>C: id: N\nevent: message\ndata: {...}\n\n
    end

    C->>H: Connection close
    T->>S: unregister_if_current(session_id, client_id)
```

---

## 12. Server Bootstrap

**소스**: `lib/server/server_runtime_bootstrap.ml`

부트스트랩 순서 (`run_server` -> `Server_runtime_bootstrap.run`):

1. `init_runtime_context`: Eio 환경(clock, net, proc_mgr, fs) 추출
2. `create_server_state`: 서버 상태 생성 (Workspace config, Eio context 설정)
3. `bootstrap_server_state_blocking`: 단일 루트 `<base-path>/.masc` Workspace 초기화(`Workspace.init`), SSE broadcast callback 연결
4. `claim_and_start_keeper_persistence`: Keeper loop 시작(`Server_bootstrap_loops.start_keeper_loops`)
5. `start_background_maintenance`: 주기적 cleanup fiber 시작
6. HTTP 서버 listen 시작

### 12.1 Graceful Shutdown

`bin/masc_server_shutdown.ml`(1~3, 6)과 `bin/masc_server_process.ml`(4, 5)에서 구현:

1. `notifications/shutdown` SSE broadcast -> 200ms 대기
2. `Shutdown_hooks.run_all` 실행. Keeper 를 먼저 멈추고, 여기에는 `cleanup_timeout_sec` 를 걸지 않는다. 다 멈춘 뒤 SSE 닫기와 등록된 정리(남은 기록 저장 등)를 `cleanup_timeout_sec` 안에서 한다. Keeper 가 늦게 멈춰 `force_timeout_sec` 까지 남은 시간이 적으면, 거기서 Board 저장에 쓸 2초를 뺀 만큼만 정리한다. Lane Add-on 떼어 내기와, 켜져 있으면 Hive 사용량 보고의 마지막 전송은 처음부터 나란히 하고 각각 `cleanup_timeout_sec` 까지 기다린다
3. `Board_dispatch.flush()` (dirty 데이터 저장)
4. `close_all_sse_connections()`
5. `Graceful_shutdown` 예외로 switch 를 끝내 남은 background fiber 를 취소한다
6. `force_timeout_s`(기본 10초)가 지나면 별도 Thread 의 watchdog 이 exit code 124 로 강제 종료한다 (`Shutdown.start_process_deadline_watchdog`)

---

## 13. Configuration

### 13.1 서버 설정

| 환경변수 | 기본값 | 설명 |
|---------|--------|------|
| `MASC_HOST` | `127.0.0.1` | 바인드 주소 |
| `--port` / `-p` | `8935` | 리스닝 포트 |
| `--base-path` | `.masc/config` 가 있는 지금 폴더, 그다음 기록해 둔 기본값 | workspace/base 경로. runtime root는 `<base-path>/.masc` |

### 13.2 트랜스포트 설정

| 환경변수 | 기본값 | 설명 |
|---------|--------|------|
| `MASC_USE_H2` | `auto` | HTTP listener mode (`auto`, `1`=`h2_only`, `0`=`h1_only`) |

### 13.3 인증 설정

인증은 환경변수로 켜거나 끄지 않는다. 로그인 클라이언트 설정은
[계정 서버 설정](../guides/account-server-setup.md)에 있다.

### 13.4 SSE 설정

SSE 연결 제한은 [5.5 Connection Guard](#55-connection-guard)의 `[transport]` 키로 정한다.

### 13.5 HTTP Compression

`Http_response_payload` 모듈이 `Accept-Encoding` 을 보고 응답 본문을 압축한다:

- `zstd`: 클라이언트가 `zstd` 를 받아들이면 zstd 로 압축한다 (`Compression_codec`)
- `gzip`: `zstd` 는 안 받고 `gzip` 은 받아들이면 gzip 으로 압축한다 (`Compression_gzip`)
- 둘 다 안 받아들이면 압축하지 않는다. 32바이트 미만이거나 압축해도 줄지 않는 본문도 그대로 보낸다
- 압축을 협상하는 응답에는 `Vary: Accept-Encoding` 을 항상 붙인다. 압축하지 않고 보내는 응답도 포함한다

---

## 14. OpenAPI Document Generation

`Transport.Rest.generate_openapi_document`가 OpenAPI 3.1 문서를 런타임에 생성한다:

- `GET /api/v1/openapi.json`으로 접근
- 모든 REST-바인딩된 MCP 도구를 OpenAPI path로 변환
- `x-mcp-operations`: MCP 도구 카탈로그 (inputSchema, tags, help entry)
- `x-agent-core-tools`: Agent Core 바인딩
- `/mcp` POST 엔드포인트에 전체 operation catalog 첨부

---

## 15. Invariants

**INV-SERVER-001**: cleartext 리스너는 기본(`MASC_USE_H2=auto`)으로 HTTP/1.1과 h2c를 함께 받는다. `1`/`h2_only`는 HTTP/2만, `0`/`h1_only`는 HTTP/1.1만 받는다.

**INV-SERVER-002**: 모든 MCP POST 요청은 `initialize`/`ping` 제외 `Mcp-Session-Id` 헤더 필수. 없으면 `validate_session_requirement`가 거부한다.

**INV-SERVER-003**: 동일 session ID로 다른 tool_profile의 엔드포인트 접근 불가 (`validate_mcp_session_profile` -> 409 Conflict).

**INV-SERVER-004**: 동일 세션에서 protocol version 변경 불가 (`validate_protocol_version_continuity`).

**INV-SERVER-005**: SSE broadcast는 registry에 global write-lock을 잡지 않는다. 발행 순서·replay·enqueue는 `delivery_fanout_mutex`로 직렬화하고, 외부 구독자에게는 mutex를 놓은 뒤 알린다.

**INV-SERVER-006**: `Sse.register`가 `max_clients` (200) 도달 시 client 하나를 evict하고 새 client를 받는다. 새 client까지 세어 가장 많이 연결한 에이전트의 가장 오래된 client가 나가고, 수가 같으면 지금 연결하는 에이전트의 것이 나간다. 그래서 한 에이전트가 연결을 되풀이해도 그보다 많이 연결하지 않은 다른 에이전트의 client는 남는다. 토큰·세션 검증에 실패한 등록은 `registration_error`로 거절한다. evict 한 client 와 idle 로 정리한 client 는 자기 `on_disconnect` 가 자기 연결만 닫는다. 같은 session ID 로 다시 붙은 연결은 닫지 않는다.

**INV-SERVER-007**: SSE event ID는 `Atomic.fetch_and_add`로 단조 증가한다. 동일 ID가 두 번 발급되지 않는다.

**INV-SERVER-008**: `POST /mcp` 는 bind 주소와 상관없이 7.2 의 credential 을 요구한다. credential 이 없으면 401 이다.

**INV-SERVER-009**: 권한 기록은 PAT, service credential, Player credential 의 secret 을 SHA256 digest 로만 남긴다. `local-operator.key`, `local-operator.session`, `local-operator.pat` 은 raw 값이라 mode `0600` 으로 쓰고, 그 파일과 값이 담긴 출력은 비밀로 다룬다.

**INV-SERVER-010**: SSE 레지스트리 밖의 소비자(play 방 이벤트, model·tool metrics 스트림)는 `Sse.subscribe_external`로 broadcast를 수신한다. SSE 레지스트리와 독립적인 세션 관리를 유지하면서 이벤트 통합은 external subscriber hook으로 달성한다.

**INV-SERVER-011**: SIGTERM/SIGINT 수신 시 `force_timeout_s`(기본 10초) 안에 graceful shutdown을 마친다. 넘기면 exit code 124로 끝낸다. Shutdown notification이 모든 SSE 클라이언트에 broadcast된 후 종료한다.

**INV-SERVER-012**: Admin 전용 HTTP 경로는 Admin 인 사람의 세션만 통과시킨다. PAT, service credential, Player credential 은 403 이다.

---

## 16. Module Inventory

### 16.1 Core Server (lib/)

| Module | 역할 |
|--------|------|
| `mcp_server_eio.ml` | JSON-RPC 핸들러 조립 (include 기반) |
| `mcp_server_eio_protocol.ml` | initialize/ping/tools 메서드 디스패치 |
| `mcp_server_eio_execute.ml` | 도구 실행 엔진 |
| `mcp_server_eio_call_tool.ml` | 도구 호출 래퍼 |
| `mcp_server_eio_tool_profile.ml` | Profile별 도구 필터링 |
| `mcp_server_eio_resource.ml` | MCP Resource/Prompt 핸들러 |
| `sse.ml` | SSE event registry + broadcast |
| `keeper/keeper_event_bridge.ml` | Agent Core Event_bus -> SSE 이벤트 브릿지 |
| `transport.ml` | 프로토콜 바인딩 추상화 + OpenAPI 생성 |
| `http_server_eio.ml` | httpun-eio 래퍼 (Router, Compression) |
| `auth/auth.ml` | 인증/인가 코어 |
| `server_utils.ml` | 공용 유틸리티 |

### 16.2 Server Sub-library (lib/server/)

| Module | 역할 |
|--------|------|
| `server_runtime_bootstrap.ml` | 서버 부트스트랩 전체 |
| `server_mcp_transport_http.ml` | HTTP MCP 트랜스포트 통합 |
| `server_mcp_transport_http_session.ml` | MCP 세션 상태 관리 |
| `server_mcp_transport_http_conn.ml` | SSE 연결 registry + rate limiter |
| `server_mcp_transport_http_headers.ml` | HTTP 헤더 유틸리티 |
| `server_mcp_transport_http_protocol.ml` | 프로토콜 버전/세션 유효성 |
| `server_h2_gateway.ml` | HTTP/2 연결 어댑터 |
| `server_http_ingress.ml` | HTTP/1.1·HTTP/2 공용 입구 |
| `server_websocket_upgrade.ml` | WebSocket 업그레이드 도구 (§9) |
| `server_auth.ml` | HTTP 레벨 인증/권한 |
| `server_routes_http.ml` | 라우트 조립 진입점 |
| `server_routes_http_routes_dashboard.ml` | 대시보드 라우트 |
| `server_routes_http_routes_keeper_gate.ml` | Keeper Gate 대시보드 라우트 |
| `server_dashboard_http.ml` | Dashboard API 핸들러 |

---

## 17. References

| 문서 | 위치 |
|------|------|
| MCP Specification | https://modelcontextprotocol.io/specification |
| Streamable HTTP와 요청 단위 SSE | https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http |
| SSE 프레임과 EventSource | https://html.spec.whatwg.org/multipage/server-sent-events.html |
| httpun-eio | https://github.com/anmonteiro/httpun |
| h2-eio | https://github.com/anmonteiro/ocaml-h2 |
| Cloudflare Tunnel | `docs/spec/01-system-overview.md` |
| README quickstart | `README.md#start-here` |
