# 처음 만드는 Lane Add-on

빈 디렉터리에서 작은 worker 하나를 띄우고, 그 출력을 다른 Add-on과
`lane_output`으로 연결하는 가장 짧은 경로입니다. worker는 컨테이너 없이 MASC
서버가 있는 컴퓨터에서 바로 실행됩니다. 예제는 한 개의 `value` 행과
그 입력이 완전하다는 `coverage`를 반환합니다. 소비자는 받은 출력의 행 수를
세는 두 번째 worker이며, 첫 worker를 복사해 함수 하나만 바꿉니다.

완료하면 다음을 확인할 수 있습니다.

- Dashboard **Lanes → Add-on**(`#/lanes/addons`)의 목록에 `first-addon`과
  `count-rows` 모듈이 보입니다.
- `first-addon`의 **메시지**에 `hello from an empty repository`가 보입니다.
- `count-rows`의 **받은 행 수**에 `1`이 보입니다. `first-addon`의 `hello`
  출력에서 읽은 행의 수입니다.

이 과정은 Keeper나 게임, 브라우저의 소유권을 바꾸지 않습니다. 관측과 출력
구독만으로는 쓰기 권한도 생기지 않습니다.

## 1. 실행기를 고른다

| 실행기 | 준비물 | 주의점 |
| --- | --- | --- |
| `host_process` | MCP stdio 실행 파일과 `masc-native-addon-launcher`. launcher는 MASC를 설치할 때 MASC 실행 파일 옆에 같이 깔립니다. | worker가 서버를 켠 사람의 권한으로 실행됩니다. 컨테이너 격리와 CPU·메모리·PID 제한이 없습니다. 운영자가 선언에 `operator_authority = true`를 적어야 시작합니다. |
| Docker, `apple_container` | 컨테이너 실행기와 이미지 | 격리와 자원 제한이 있습니다. |

이 안내는 `host_process`를 씁니다. 격리나 자원 제한이 필요하면
[컨테이너로 실행한다](#컨테이너로-실행한다)를 봅니다. `lane.toml`에 `runtime`을
적지 않으면 서버는 Docker 패키지로 읽습니다.

## 2. 빈 패키지를 만든다

패키지 폴더는 Keeper가 고칠 수 없는 곳에 둡니다. 여기 있는 프로그램이 서버를
켠 사람의 권한으로 실행되기 때문입니다. 이 안내는 workspace 밖에 둡니다.

```sh
mkdir -p ~/lane-addons/first-addon
cd ~/lane-addons/first-addon
```

`server.py`를 만듭니다. 이 파일은 JSON-RPC over stdio로 `initialize`,
`tools/list`, `lane_observe`만 구현합니다. `id`가 없는 알림에는 답하지 않습니다.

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
    elif request_id is not None:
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
runtime = "host_process"
command = ["python3", "server.py"]

[world.outputs.hello]
lanes = ["hello"]

[resources]
max_reply_bytes = 4194304

[interface]
presentation = '''{
  "readings": [
    {"lane_id": "hello", "path": ["message"], "label": "메시지", "format": "text"}
  ]
}'''
```

`command`는 패키지 디렉터리에서 실행되고, `python3`는 서버의 `PATH`에서
찾습니다. host process의 `[resources]`에는 `max_reply_bytes`만 적습니다.
`[world.outputs.hello]`는 다른 설치가 선택할 수 있는 출력 포트 이름이고,
`lanes = ["hello"]`는 worker가 반환한 package-local `lane_id`입니다.
`presentation`의 `readings`는 화면에 보여 줄 값을 정합니다. 여기서는 `hello` 행의
`fields.message`를 **메시지**라는 이름으로 보여 줍니다.

## 3. 설치 전에 worker를 확인한다

로컬 Python으로 stdio 계약을 먼저 검사합니다. 다음 명령은 마지막
응답에 `structuredContent.rows[0].fields.message`가 있는지 확인합니다.

```sh
python3 - <<'PY'
import json
import subprocess

messages = [
    {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
    {"jsonrpc": "2.0", "method": "notifications/initialized"},
    {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
    {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
     "params": {"name": "lane_observe", "arguments": {"binding": {}, "sources": []}}},
]
completed = subprocess.run(
    ["python3", "server.py"],
    input="".join(json.dumps(item) + "\n" for item in messages),
    text=True, capture_output=True, check=True,
)
print(completed.stdout, end="")
responses = [json.loads(line) for line in completed.stdout.splitlines()]
assert [response["id"] for response in responses] == [1, 2, 3]
output = responses[2]["result"]["structuredContent"]
assert output["rows"][0]["fields"]["message"] == "hello from an empty repository"
assert output["coverage"][0]["complete"] is True
PY
```

성공적인 로컬 호출은 live 설치나 Dashboard 표시를 증명하지 않습니다.
이후 단계를 따로 확인하세요.

## 4. 첫 설치를 선언한다

서버는 `<resolved-config-root>/lane-addons/*.toml`을 읽습니다. 위치는
`<base-path>/.masc/config/lane-addons/`입니다. repository의 `config/`에 둔 선언은
읽지 않습니다.

`first-addon.toml`을 그 디렉터리에 만듭니다. 디렉터리가 없으면 먼저 만듭니다.
`manifest_path`는 `lane.toml`의 절대 경로로 바꿉니다. 서버는 `~`를 홈 디렉터리로
바꾸지 않습니다.

```toml
id = "first-addon"
run_id = "first-addon-demo"
operator_authority = true
manifest_path = "/absolute/path/to/first-addon/lane.toml"

[binding]
sources = []
```

`operator_authority = true`는 운영자가 이 선언과 선언이 가리키는 파일을 믿고
실행을 허락한다는 표시입니다. 이 줄이 없으면 host process는 시작하지 않습니다.
workspace 밖에 있는 패키지도 실행기와 상관없이 이 줄이 필요합니다. `[binding]`보다
위에 적습니다. 아래에 적으면 `binding`의 값이 되어 표시로 읽히지 않습니다.
Keeper나 인증되지 않은 호출자가 이 줄을 넣어 저장하면 서버가 거절합니다. 이 줄이
있는 선언을 덮어쓰거나 지우는 것도 거절합니다.

손으로 저장한 파일은 서버를 재시작하지 않아도 다음 maintenance pulse에
읽습니다. 기본 간격은 60초입니다. 간격은 `runtime.toml`의
`[maintenance] pulse_interval_sec`로 바꾸고, 바꾼 간격은 서버를 재시작해야
적용됩니다.

Dashboard에서 같은 파일을 만들 수도 있습니다.
**+ 등록**을 누르고 **파일 경로로 찾기**를 고릅니다. `lane.toml`의 절대 경로를 적은
다음 **이 컴퓨터에서 직접 실행하도록 허용**을 켭니다. 설치 ID는 `first-addon`,
실행 그룹은 `first-addon-demo`로 적습니다. **설정 저장 및 등록**을 누르면 서버가
파일을 쓰고 바로 읽습니다.

**Lanes → Add-on**(`#/lanes/addons`)의 **현재**에서 `first-addon`을 선택합니다.
worker는 시작하면 스스로 한 번 관측합니다. **고급 설정과 실행 기록 → 상태 자세히
보기**를 열고 **메시지**가 `hello from an empty repository`인지 확인합니다.
**상태 갱신**을 누르면 worker가 다시 관측합니다.

`server.py`를 고친 뒤에는 **고급 설정과 실행 기록 → 다시 시작**에서 worker를 다시
시작합니다. 돌고 있는 worker는 시작할 때 읽은 코드로 계속 돕니다.

화면에서 확인했으면 5단계로 넘어가도 됩니다. 스크립트로 확인하려면 API를 씁니다.
읽기 자격을 붙이는 법은 [로그인 안내의 「Scripts and `curl`」](sign-in.md#scripts-and-curl)에 있습니다.

읽기 자격으로 `GET /api/v1/lane-addons`를 호출하면 더 자세한 상태를 확인할 수
있습니다. `configuration.declarations`에서 각 선언의 `desired_revision`,
`applied_revision`, `instance_id`, `application`을 대조합니다. worker가 붙었다는
표시만으로 관측이 성공한 것은 아니므로, 반환된 행도 slice에서 확인합니다.
서버는 행을 인스턴스마다 나눠 저장합니다. 그래서 행의 `lane_id`는
`<instance_id>/hello`입니다. API 응답에서 읽은 `instance_id`로 `GET
/api/v1/lane-addons/slice?run_id=first-addon-demo&lane_id=<instance_id>/hello`를
읽습니다. `rows`에서 `fields.message`가 `hello from an empty repository`인 행과
그 coverage를 대조하세요. instance ID 없이 `lane_id=hello`로 물으면
거절합니다. 한 인스턴스의 행을 모두 보려면 `instance_id`로 묻습니다.

서버가 선언을 거절하면 Add-on 화면에 이유가 보입니다. `GET /api/v1/lane-addons`
응답의 `configuration.issues`에도 있습니다. `configuration.complete = false`이면
목록이 불완전하므로 성공으로 추정하지 마세요. 흔한 원인은 틀린 `manifest_path`,
빠진 `operator_authority`, launcher 부재, 서버의 `PATH`에 없는 `python3`입니다.
launcher는 `scripts/install-local-build.sh --no-browser-addon`으로 설치하면
빠집니다. 터미널에서 3단계가 통과해도 서비스로 켠 서버의 `PATH`는 다를 수
있습니다. 이때는 `native Add-on executable is unavailable`이 보이고, `command`에
`python3`의 절대 경로를 적으면 됩니다.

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
`title`을 `Row count`로 바꾸고 `[world.outputs.hello]` 표를 지웁니다. `[interface]`
표는 다음으로 바꿉니다.

```toml
[interface]
presentation = '''{
  "readings": [
    {"lane_id": "outputs/first-addon/count", "path": ["observed_row_count"], "label": "받은 행 수", "format": "number"}
  ]
}'''
```

같은 설정 디렉터리에 `count-rows.toml`을 만듭니다.

```toml
id = "count-rows"
run_id = "first-addon-demo"
operator_authority = true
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

`count-rows` 모듈을 선택하고 **상태 갱신**을 누른 뒤, **고급 설정과 실행 기록 →
상태 자세히 보기**에서 **받은 행 수**가 `1`인지 확인합니다. 0이면 생산자
manifest의 `lanes`가 worker가 반환한 `lane_id`와 다른 것입니다. API로는 `GET
/api/v1/lane-addons/slice?run_id=first-addon-demo&lane_id=<instance_id>/outputs/first-addon/count`의
`rows`에 있는 `observed_row_count`입니다. 여기서 `<instance_id>`는 `count-rows`의
instance ID입니다. 같은 출력을 다시 읽어도 누적 세기가 늘지
않습니다. 반환되는 값은 `first-addon`이 이번 완료 출력에 실제로 공급한 행
수이며 세계 전체 사건 수가 아닙니다.

`lane_output`은 읽기 전용 연결입니다. 순환 연결은 거절되고, 생산자 교체·삭제는
소비자에게 입력 부재를 알립니다. 원래 행의 ID·시각·actor·evidence는
보존하지만 서로 다른 시계를 하나로 합치지는 않습니다.

## 6. 등록을 해제한다

출력을 받는 `count-rows`부터 해제합니다. 모듈을 선택하고 **연결과 설정**에서
**등록 해제**를 누릅니다. 확인하면 서버가 선언 파일을 지우고, 설정 폴더를 다음에
읽을 때 worker를 멈춥니다. `first-addon`도 같은 방법으로 해제합니다.

패키지 폴더는 만든 사람의 것이므로 서버가 지우지 않습니다. 더 쓰지 않으면 직접
지웁니다. 선언을 남기고 worker만 멈추려면 같은 자리에서 **끄기**를 누릅니다.

## 필요할 때만 Exact output을 추가한다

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

표가 없거나 표에 `enabled = false`가 있으면 요청은 답을 받지 않고 기다립니다.
Add-on 화면은 그 까닭을 **답할 모델·패치 없음**이나 **모델 연결 꺼짐**으로 보여
줍니다. 표 대신 패치가 답하게 하는 방법은
[운영자 퀴즈](operator-quiz.md)에 있습니다. 요청에 `"unconfigured": "refuse"`를 적으면 기다리는 대신 `status`가
`not_allowed`인 답을 받습니다. host는 유효한 선택이 있는 패키지에
`lane_host_requests`와 `lane_host_result`가 각각 한 번씩 광고되기를 요구하며,
이 비공개 도구는 export되지 않습니다. 일반 `lane_observe`만 쓰는 첫 예제에
이 도구나 모델 표를 추가하지 마세요.

## 다음 확장의 경계

- `[interface] presentation`은 읽기 표시를 선언합니다. 잘못된 타입이나
  누락 값은 0이나 성공이 아니라 unavailable로 남깁니다.
- Keeper 구독은 `lane-subscriptions.toml`의 `keeper_name`, `run_id`,
  `installation_id`, `output_id`로 지정합니다. `read`와 `acknowledge`는
  읽은 receipt의 처리이지 결과의 정확성이나 프로젝트 완료 승인이 아닙니다.
  수동으로 붙인 워커는 선언을 통한 구독 대상에서 빠집니다. 보관 기록이 손상돼도
  어느 실행 그룹과 설치에 속하는지 알면 해당 설치만 보류합니다. 파일명과 인스턴스가
  다르거나 선언의 소속을 확정할 수 없으면 구독 조회와 읽음 확인, 자동 깨우기 후보
  확인을 보류합니다. 파일이 가리키는 인스턴스를 확인하지 못하면 켜진 다른 선언의
  적용과 주인 없는 관측·동작 폴더를 고르는 정리 작업도 보류합니다.
  운영자는 Add-on 화면이나 `masc_lane_inspect`의 `configuration.issues`에서
  문제가 생긴 파일을 확인하세요. 쓰기 작업을 중단하고 원본과 관련 기록을
  보존한 뒤 [바인딩 복구 절차](DURABLE-STORE-HARD-CUT.md#lane-add-on-bindings)에
  따라 올바른 기록을 복원하세요. 별도 사본임이 확인된 파일만 바인딩 폴더 밖으로
  옮기세요. 다른 저장소의 초기화 목록에 같은 파일이 있으면 복구 후 다시 점검하세요.
  다음 점검에서 소속이 확인되면 기존에 읽은 위치부터 이어갑니다.
- `[world.actions] tool = "lane_act"`와 `contributions = ["observe", "act"]`는
  명시적인 쓰기 동작이 필요할 때만 추가합니다. observation이나 presentation은
  이 권한을 부여하지 않습니다.
- worker를 다시 시작해도 남길 상태가 있으면 `[world.state] mode = "persistent"`를
  적습니다. host process는 `command`에 `{state_dir}` 인자를 하나 두고, 서버가 그
  자리에 넣어 주는 디렉터리에 상태를 저장합니다.
- `revision`을 바꾸고 manifest 경로를 갱신하면 새 instance와 incarnation이
  생깁니다. 이전 worker의 결과를 새 worker의 실행 증거로 세지 마세요.

이 순서를 마치면 패키지의 다음 기능도 같은 흐름으로 확장할 수 있습니다:
입력 선언 → worker 관측 → coverage 확인 → named output → 같은 run의
`lane_output` 소비 → 필요한 경우에만 구독·Exact·action 추가.

## 컨테이너로 실행한다

격리나 자원 제한이 필요할 때만 씁니다. `lane.toml`에서 `runtime = "host_process"`를
`image = "first-addon:0.1.0"`으로 바꾸고 `[resources]`를 다음으로 바꿉니다.

```toml
[resources]
cpus = 0.5
memory_bytes = 134217728
pids = 16
max_reply_bytes = 4194304
```

`Dockerfile`을 추가하고 이미지를 만듭니다.

```dockerfile
FROM python:3.12-slim
WORKDIR /addon
COPY server.py /addon/server.py
USER 65534:65534
CMD ["python3", "server.py"]
```

```sh
docker build -t first-addon:0.1.0 .
```

`count-rows`도 이미지를 따로 만들고 그 이름을 `image`에 적습니다.

컨테이너의 네트워크는 닫히고 root filesystem은 읽기 전용입니다. 패키지가
workspace 안에 있으면 선언에 `operator_authority`를 적지 않아도 됩니다.

Apple `container`(1.4.1 이상)를 쓰려면 `runtime = "apple_container"`도 적습니다.
`cpus`는 정수, 메모리는 200 MiB 이상이어야 하고 `pids`는 쓰지 않습니다. Docker
이미지를 공유하지 않으므로 그 실행기로 이미지를 따로 만듭니다. 나머지 조건은
[실행기 선택](lane-addon-toml.md#실행기-선택)에 있습니다.
