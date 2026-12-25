# 처음 만드는 Lane Add-on

빈 디렉터리에서 작은 worker 하나를 띄우고, 그 출력을 다른 Add-on과
`lane_output`으로 연결하는 가장 짧은 경로입니다. 예제는 한 개의 `value` 행과
그 입력이 완전하다는 `coverage`를 반환합니다. 소비자는 받은 출력의 행 수를
세는 두 번째 worker이며, 첫 worker를 복사해 함수 하나만 바꿉니다.

완료하면 다음을 확인할 수 있습니다.

- Dashboard **Lanes → Add-ons**(`#/lanes/addons`)의 **모듈 목록**에
  `first-addon`과 `count-rows` 모듈이 보입니다.
- `first-addon`을 **관측**한 뒤 `hello` 행의 `fields.message`를 확인합니다.
- `count-rows`에는 `first-addon`의 `hello` 출력을 읽은
  `observed_row_count = 1` 필드가 보입니다.

이 과정은 Keeper나 게임, 브라우저의 소유권을 바꾸지 않습니다. 관측과 출력
구독만으로는 쓰기 권한도 생기지 않습니다.

## 1. 실행기를 고른다

| 실행기 | 준비물 | 주의점 |
| --- | --- | --- |
| Docker(기본값) | `docker`와 manifest의 `image` | guest 네트워크는 닫히고 root filesystem은 읽기 전용입니다. |
| `apple_container` | Apple `container` 1.4.1 이상과 그 실행기의 이미지 | 정수 vCPU와 200 MiB 이상 메모리가 필요하며 `pids`는 쓰지 않습니다. Docker 이미지를 공유하지 않습니다. |
| `host_process` | 서버의 `PATH`에 있는 `masc-native-addon-launcher`와 MCP stdio 실행 파일 | **운영자가 선언에 `operator_authority = true`를 추가해야 합니다. 컨테이너 격리와 CPU·메모리·PID 제한이 없습니다. persistent 상태는 호스트가 정한 디렉터리 하나를 `{state_dir}` 인자로 받습니다.** |

`operator_authority`가 없는 `manifest_path`는 실제 경로가 workspace 안에
있어야 합니다. host process, workspace 밖 파일, 운영자 읽기 권한이 필요한
선언은 운영자가 내용을 검토하고 표시를 추가합니다. Keeper나 인증되지 않은
호출자는 그 선언을 덮어쓰거나 지울 수 없습니다.

아래에서는 Docker를 기본으로 씁니다. host process로 바꾸려면 `lane.toml`에서
`image`를 `runtime = "host_process"`로 바꾸고 `[resources]`에는
`max_reply_bytes`만 남깁니다. `command`는 패키지 디렉터리에서 실행됩니다.

## 2. 빈 패키지를 만든다

```sh
mkdir first-addon
cd first-addon
```

`server.py`를 만듭니다. 이 파일은 JSON-RPC over stdio로 `initialize`,
`tools/list`, `lane_observe`만 구현합니다.

```python
import json
import sys
import time


def answer(request_id, result):
    print(json.dumps({"jsonrpc": "2.0", "id": request_id, "result": result}), flush=True)


def observe():
    now = time.time()
    return {
        "rows": [{
            "id": "first/1",
            "lane_id": "hello",
            "kind": "value",
            "title": "First Lane observation",
            "observed_at": now,
            "subject_id": "first-addon",
            "clock": None,
            "actor": None,
            "fields": {"message": "hello from an empty repository"},
            "evidence": [],
            "related_ids": [],
        }],
        "coverage": [{
            "source_id": "first-addon/self",
            "incarnation": "static",
            "cursor": "1",
            "complete": True,
            "detail": None,
        }],
    }


for line in sys.stdin:
    request = json.loads(line)
    request_id = request.get("id")
    method = request.get("method")
    params = request.get("params", {})
    if method == "initialize":
        answer(request_id, {
            "protocolVersion": "2025-06-18",
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "first-addon", "version": "0.1.0"},
        })
    elif method == "ping":
        answer(request_id, {})
    elif method == "tools/list":
        answer(request_id, {"tools": [{
            "name": "lane_observe",
            "description": "Return one small observation and its coverage",
            "inputSchema": {
                "type": "object",
                "required": ["binding", "sources"],
                "additionalProperties": False,
                "properties": {
                    "binding": {"type": "object"},
                    "sources": {"type": "array", "items": {"type": "object"}},
                },
            },
        }]})
    elif method == "tools/call" and params.get("name") == "lane_observe":
        output = observe()
        answer(request_id, {
            "content": [{"type": "text", "text": json.dumps(output)}],
            "structuredContent": output,
            "isError": False,
        })
    else:
        print(json.dumps({"jsonrpc": "2.0", "id": request_id,
                          "error": {"code": -32601, "message": "Method not found"}}), flush=True)
```

`rows`는 실제 관측 결과이고, `coverage`는 각 입력을 어디까지 읽었는지를
뜻합니다. `complete = false`와 `detail`은 실패·누락을 숨기지 않고 남깁니다.
빈 성공 결과와 읽기 실패를 같은 모양으로 반환하지 마세요. 행의 `id`,
`lane_id`, `kind`, `title`, `observed_at`, `subject_id`, `clock`, `actor`,
`fields`, `evidence`, `related_ids`는 모두 필수이며 `kind`는 `event`,
`value`, `relation` 중 하나입니다.

`lane.toml`을 만듭니다.

```toml
id = "first-addon"
revision = "0.1.0"
title = "First Lane observation"
ui_category = "analysis"
contributions = ["observe"]
image = "first-addon:0.1.0"
command = ["python3", "server.py"]

[world.outputs.hello]
lanes = ["hello"]

[resources]
cpus = 0.5
memory_bytes = 134217728
pids = 16
max_reply_bytes = 4194304
```

`[world.outputs.hello]`는 다른 설치가 선택할 수 있는 출력 포트 이름이고,
`lanes = ["hello"]`는 worker가 반환한 package-local `lane_id`입니다.
`Dockerfile`도 추가합니다.

```dockerfile
FROM python:3.12-slim
WORKDIR /addon
COPY server.py /addon/server.py
USER 65534:65534
CMD ["python3", "server.py"]
```

실행기가 `host_process`이면 `image` 대신 `runtime = "host_process"`를 쓰고
이미지를 만들지 않습니다. Apple `container`를 쓰면
`runtime = "apple_container"`로 바꾸고 그 실행기에 이미지를 준비합니다.

## 3. 설치 전에 worker를 확인한다

Docker 이미지를 만듭니다.

```sh
docker build -t first-addon:0.1.0 .
```

로컬 Python으로도 stdio 계약을 먼저 검사할 수 있습니다. 다음 명령은 마지막
응답에 `structuredContent.rows[0].fields.message`가 있는지 확인합니다.

```sh
python3 - <<'PY'
import json
import subprocess

requests = [
    {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
    {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
    {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
     "params": {"name": "lane_observe", "arguments": {"binding": {}, "sources": []}}},
]
completed = subprocess.run(
    ["python3", "server.py"],
    input="".join(json.dumps(item) + "\n" for item in requests),
    text=True, capture_output=True, check=True,
)
print(completed.stdout, end="")
responses = [json.loads(line) for line in completed.stdout.splitlines()]
output = responses[2]["result"]["structuredContent"]
assert output["rows"][0]["fields"]["message"] == "hello from an empty repository"
assert output["coverage"][0]["complete"] is True
PY
```

성공적인 로컬 호출은 이미지 생성, live 설치, Dashboard 표시를 각각 증명하지
않습니다. 이후 단계를 따로 확인하세요.

## 4. 첫 설치를 선언한다

서버는 `<resolved-config-root>/lane-addons/*.toml`을 읽습니다. 위치는
`<base-path>/.masc/config/lane-addons/`입니다. repository의 `config/`는 런타임 기본값을 쓰지 않습니다.

`first-addon.toml`을 그 디렉터리에 만듭니다. `manifest_path`는 선언 파일의
디렉터리를 기준으로 해석되므로 실제 패키지 위치로 바꿉니다.

```toml
id = "first-addon"
run_id = "first-addon-demo"
manifest_path = "/absolute/path/to/first-addon/lane.toml"

[binding]
sources = []
```

host process manifest를 쓰는 경우에만 운영자가 다음 줄도 추가합니다.

```toml
operator_authority = true
```

선언 파일을 저장한 뒤 **Lanes → Add-ons**(`#/lanes/addons`)를 열고
새로고침합니다. **현재**에서 `first-addon`을 선택합니다. **연결과 설정**에서
등록한 설치를 확인하고 **고급 설정과 실행 기록 → 상태 자세히 보기**에서 이 실행의
관측을 확인합니다. **패키지 탐색 → 미리보기 → 등록 없이 실행**을 누르면 별도
worker가 시작됩니다. 여기서는 앞서 저장한 파일이 적용됐는지 확인하므로 이 버튼은 쓰지 않습니다.

읽기 자격으로 `GET /api/v1/lane-addons`를 호출하면 더 자세한 상태를 확인할 수
있습니다. `configuration.declarations`에서 각 선언의 `desired_revision`,
`applied_revision`, `instance_id`, `application`을 대조합니다. 적용된
목록에서 `first-addon`을 선택하고 **관측**을 누릅니다. worker가 붙었다는
표시만으로 관측이 성공한 것은 아니므로, 반환된 행도 slice에서 확인합니다.
서버는 행을 인스턴스마다 나눠 저장합니다. 그래서 행의 `lane_id`는
`<instance_id>/hello`입니다. API 응답에서 읽은 `instance_id`로 `GET
/api/v1/lane-addons/slice?run_id=first-addon-demo&lane_id=<instance_id>/hello`를
읽습니다. `rows`에서 `fields.message`가 `hello from an empty repository`인 행과
그 coverage를 대조하세요. instance ID 없이 `lane_id=hello`로 물으면
거절합니다. 한 인스턴스의 행을 모두 보려면 `instance_id`로 묻습니다.

거절 사유는 `GET /api/v1/lane-addons` 응답의
`configuration.issues`에 표시됩니다. `configuration.complete = false`이면 목록이
불완전하므로 성공으로 추정하지
마세요. 흔한 원인은 이미지 부재, manifest 경로, host process의
`operator_authority` 또는 launcher 부재, output port와 실제 `lane_id`
불일치입니다.

## 5. 다른 Add-on 출력과 `lane_output`으로 잇는다

소비자로 받은 출력의 행 수를 세는 `count-rows`를 만듭니다. `first-addon`
디렉터리를 `count-rows`로 복사하고 `server.py`의 `observe`를 다음으로 바꿉니다.
host가 `lane_output` 입력을 `sources`로 넘기므로 그 인자를 받습니다.

```python
def observe(sources):
    rows, coverage = [], []
    for source in sources:
        outputs = [item for item in source["observations"] if item.get("kind") == "lane_output"]
        for item in outputs:
            producer = item["producer"]["installation_id"]
            rows.append({
                "id": f"count/{source['source_id']}/{item['id']}",
                "lane_id": f"outputs/{producer}/count",
                "kind": "value",
                "title": "Rows in the supplied output",
                "observed_at": item["observed_at"],
                "subject_id": producer,
                "clock": None,
                "actor": None,
                "fields": {"observed_row_count": len(item["output"]["rows"])},
                "evidence": item["evidence"],
                "related_ids": [],
            })
        coverage.append({
            "source_id": source["source_id"],
            "incarnation": source["incarnation"],
            "cursor": source["cursor"],
            "complete": source["complete"] and bool(outputs),
            "detail": source["detail"],
        })
    return {"rows": rows, "coverage": coverage}
```

`tools/call` 분기의 `output = observe()`는
`output = observe(params["arguments"]["sources"])`로 바꾸고, `serverInfo`의
`name`도 `count-rows`로 바꿉니다. `lane.toml`에서는 `id`를 `count-rows`,
`title`을 `Row count`, `image`를 `count-rows:0.1.0`으로 바꾸고
`[world.outputs.hello]` 표를 지웁니다. 이미지는 3단계처럼
`docker build -t count-rows:0.1.0 .`로 만듭니다.

같은 설정 디렉터리에 `count-rows.toml`을 만듭니다.

```toml
id = "count-rows"
run_id = "first-addon-demo"
manifest_path = "/absolute/path/to/count-rows/lane.toml"

[binding]

[[binding.sources]]
source_id = "first-output"
kind = "lane_output"
installation_id = "first-addon"
selection = "latest_completed"
output_id = "hello"
```

두 선언의 `run_id`가 같아야 합니다. `installation_id`는 생산자 선언의 안정된
`id`이고 `output_id`는 manifest의 포트 이름입니다. 서버가 실제 instance,
revision과 완료된 observation sequence를 함께 캡처하므로 임의의 과거
instance를 지정하지 않습니다. 다른 run, 없는 생산자, 없는 출력 이름은
전체 출력으로 대체하지 않고 incomplete coverage가 됩니다.

`count-rows` 모듈을 선택하고 **관측**을 누른 뒤, `GET
/api/v1/lane-addons/slice?run_id=first-addon-demo&lane_id=<instance_id>/outputs/first-addon/count`의
`rows`에서 `observed_row_count = 1`을 확인합니다. 여기서 `<instance_id>`는
`count-rows`의 instance ID입니다. 같은 출력을 다시 읽어도 누적 세기가 늘지
않습니다. 반환되는 값은 `first-addon`이 이번 완료 출력에 실제로 공급한 행
수이며 세계 전체 사건 수가 아닙니다.

`lane_output`은 읽기 전용 연결입니다. 순환 연결은 거절되고, 생산자 교체·삭제는
소비자에게 입력 부재를 알립니다. 원래 행의 ID·시각·actor·evidence는
보존하지만 서로 다른 시계를 하나로 합치지는 않습니다.

## 6. 필요할 때만 Exact output을 추가한다

일반 `lane_observe`에는 모델 설정이 필요 없습니다. 패키지가 host 모델 호출의
결과를 정해진 JSON Schema로 받으려면 먼저 패키지 파일에 schema를 두고
`lane.toml`에 다음을 선언합니다.

```toml
[world]
exact_protocol = 1

[world.exact_outputs.answer]
description = "질문 하나에 답합니다."
schema = "schemas/answer.json"
```

이름은 소문자로 시작하고 `a-z`, `0-9`, `_`만 씁니다. schema는 패키지 루트의
object schema여야 하고 host와 protocol 판이 같아야 합니다. Exact output이
없으면 `exact_protocol`도 쓰지 않습니다. `description`은 「모델」 화면에서 이 작업의
이름 아래에 보이는 한 줄입니다.

설치 선언의 `id`와 출력 이름으로 `runtime.toml`에 답할 모델을 적습니다.

```toml
[runtime.addon_exact_lanes.first-addon.answer]
steps = [
  { service = "glm-coding", model = "glm-5.3" },
  { service = "claude-code", model = "claude-haiku-5-5" },
]
max_output_tokens = 8192
```

`steps`에는 부를 서비스와 모델을 차례대로 적습니다. 공식 클라이언트의 계정은
`max-concurrent`를, HTTP 계정은 `exact-body-timeout-s`를 적어야 이 일을 맡습니다.

표가 없으면 `Exact_lane_unconfigured`로 응답합니다. `enabled = false`는
`Exact_lane_off`입니다. host는 유효한 선택이 있는 패키지에
`lane_host_requests`와 `lane_host_result`가 각각 한 번씩 광고되기를 요구하며,
이 비공개 도구는 export되지 않습니다. 일반 `lane_observe`만 쓰는 첫 예제에
이 도구나 모델 표를 추가하지 마세요.

## 7. 다음 확장의 경계

- `[interface] presentation`은 읽기 표시를 선언합니다. 잘못된 타입이나
  누락 값은 0이나 성공이 아니라 unavailable로 남깁니다.
- Keeper 구독은 `lane-subscriptions.toml`의 `keeper_name`, `run_id`,
  `installation_id`, `output_id`로 지정합니다. `read`와 `acknowledge`는
  읽은 receipt의 처리이지 결과의 정확성이나 프로젝트 완료 승인이 아닙니다.
- `[world.actions] tool = "lane_act"`와 `contributions = ["observe", "act"]`는
  명시적인 쓰기 동작이 필요할 때만 추가합니다. observation이나 presentation은
  이 권한을 부여하지 않습니다.
- `revision`을 바꾸고 manifest 경로를 갱신하면 새 instance와 incarnation이
  생깁니다. 이전 worker의 결과를 새 worker의 실행 증거로 세지 마세요.

이 순서를 마치면 패키지의 다음 기능도 같은 흐름으로 확장할 수 있습니다:
입력 선언 → worker 관측 → coverage 확인 → named output → 같은 run의
`lane_output` 소비 → 필요한 경우에만 구독·Exact·action 추가.
