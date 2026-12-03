# Transport Practical Playbook

`masc`의 transport는 많지만, 다 같은 문제를 풀지 않는다. 이 문서는 실제 운영에서 어떤 경로를 우선 쓰고, 어떤 지표를 보며, 어떤 명령으로 검증하는지에 집중한다.

프로토콜별 요청과 응답 형식은 [서버 전송 명세](spec/09-server-transport.md#요청-종류별-경로)에 있다.

## Quick View

| 시나리오 | 권장 transport | 이유 | 대시보드에서 볼 것 |
| --- | --- | --- | --- |
| 대시보드·현황판 | `observer SSE` (`GET /api/v1/auth/events`) | 같은 출처의 세션 쿠키로 상태 변경을 구독함 | `SSE observer`, `queue max`, `broadcast avg` |
| MCP 스크립트·worker 초기화 | `Streamable HTTP` (`POST /mcp`) | curl/harness에서 가장 단순하고 canonical | `primary path`, `recent messages`, `active ops` |
| 브라우저 다중 탭 / 다중 stream | `HTTPS :8938` (TLS, ALPN h2) | 브라우저는 TLS 에서만 HTTP/2 를 말한다. 한 연결에 SSE 스트림 여럿, origin 당 6연결 상한 밖 | `https_listener.status`, `https_listener.alpn_h2_total` |
| 스크립트·harness 의 HTTP/2 | `h2c` (8935, `--http2-prior-knowledge`) | TLS 없이 한 연결 멀티플렉스. 경로 표는 8938 과 같다 | `HTTP listener_mode` |

## Dashboard

### Surfaces

- overview: `http://127.0.0.1:8935/dashboard#/overview`
- transport snapshot API: `http://127.0.0.1:8935/api/v1/dashboard/transport-health`

이 surface는 다음을 한 번에 보여준다.

- live SSE observer/agent stream 수
- queue/backpressure hot session
- 현재 workspace / active operation
- transport별 practical path 추천

## Truth Harness

Before changing transport health reporting, run the truth harness:

```bash
./scripts/harness/transport/verify_truth.sh
```

This is the explicit drift harness. It is included in
`./scripts/harness/transport/run_all.sh` and therefore also runs in the CI
transport harness suite. Run it directly when iterating on transport truth so
reported truth vs. live probe drift fails fast without waiting for the full
suite. It returns non-zero when those surfaces disagree.

It bootstraps an isolated server when needed and compares:

- `/health`
- dashboard read model: `/api/v1/dashboard/transport-health`
- live reachability probes for Streamable HTTP, observer SSE, and h2c when advertised

Mismatch output names the transport and the disagreeing surfaces, for example:
`observer-sse truth mismatch: dashboard=true health=true actual=false path=/mcp?sse_kind=observer`.
Use that output as the regression proof before and after transport truth fixes.

## Recipes

MCP 요청에는 `masc mcp-config`가 발급한 PAT를
`-H "Authorization: Bearer ${MASC_TOKEN}"`으로 보낸다. 발급 방법은
[로그인하기](guides/sign-in.ko.md)에 있다.

### 1. Streamable HTTP POST

```bash
curl -sS http://127.0.0.1:8935/mcp \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H 'MCP-Protocol-Version: 2026-07-28' \
  -H 'Mcp-Method: server/discover' \
  -d '{
    "jsonrpc":"2.0",
    "id":1,
    "method":"server/discover",
    "params":{"_meta":{
      "io.modelcontextprotocol/protocolVersion":"2026-07-28",
      "io.modelcontextprotocol/clientInfo":{"name":"playbook","version":"1.0"},
      "io.modelcontextprotocol/clientCapabilities":{}
    }}
  }'
```

### 2. Observer SSE for dashboard/wallboard

서버가 실행 중인 컴퓨터에서 [로그인하기](guides/sign-in.ko.md#스크립트와-curl)의
`admin_curl`을 준비한 뒤 대시보드의 관찰 스트림을 확인한다.

```bash
admin_curl -N -H 'Accept: text/event-stream' "$MASC/api/v1/auth/events"
```

### 3. HTTP/2 h2c path

```bash
MASC_USE_H2=1 ./start-masc.sh --http --port 8935

curl --http2-prior-knowledge -fsS http://127.0.0.1:8935/health
```

### 3b. HTTPS path (TLS, ALPN h2)

```bash
curl -k --http2 -sv https://127.0.0.1:8938/health 2>&1 | rg 'ALPN|HTTP/2 200'
```

같은 경로 표라 응답은 8935 와 같다. 자체 서명 인증서면 `-k`. 포트·인증서·cloudflared 설정은 `docs/guides/https-and-http2.md`.

## Operating Notes

- queue pressure가 `watch` 이상이면 먼저 SSE `hot_sessions`를 본다.
- canonical public control path는 `POST /mcp`다.
- 브라우저 탭이 HTTP/2 로 붙었는지는 DevTools 의 Protocol 열이나 `https_listener.alpn_h2_total` 로 본다. `https_listener.status` 가 `bind_failed` 면 cleartext 8935 만 산다.
