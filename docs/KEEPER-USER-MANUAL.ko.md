---
status: runbook
---

# Keeper 운영 매뉴얼

[English](KEEPER-USER-MANUAL.md)

Keeper 는 MASC 가 띄우고 지켜보고 기록하는 상주 에이전트입니다. 공유 작업 공간에서
할 일을 집어 들고, 모델에게 턴을 맡기고, 샌드박스 안에서 파일을 고치고 명령을
실행한 뒤, 무엇을 했는지 보드에 올립니다.

꼭 필요한 건 아닙니다. Keeper 없이 MCP 협업 서버로만 써도 되고, quickstart 기본값이
그쪽입니다. 내가 타이핑하지 않는 동안에도 일이 이어지길 바랄 때 하나 만드세요.

타입이 잡힌 에이전트 엔진은 `packages/agent_core` 를 `masc.agent_core` 내부
라이브러리로 빌드한 것입니다. 따로 배포되는 SDK 버전이나 opam pin 이 없고, MASC 의
커밋과 빌드 식별자가 기준입니다.

### 메모리 처리와 복구

Librarian 대기 상태와 원 결과 복원은
[Keeper 메모리 처리와 복구](guides/KEEPER-MEMORY-RECOVERY.md)를 참고하세요.

### 모델을 바꿀 때의 체크포인트

Keeper를 재개해도 원래 대화, 추론 출처, 완료된 도구 결과는 보존합니다. 모델을
바꿨다는 이유로 체크포인트를 지우거나 과거 도구 호출을 다시 실행하지 않습니다.
MASC는 출처가 유효한 이전 모델의 이력을 임시로 복원한 뒤, 새 사용자 입력과 턴 훅을
반영하고 대상 모델의 재생 규칙을 검사합니다. 이때 `tool_choice=none`에 따른 제외까지
반영해 공급자에게 실제로 보낼 도구 목록을 사용합니다.

대상 모델이 재생하지 않는 추론은 요청에서만 제외하고 원본 체크포인트에는 남깁니다.
최신 사용자 턴만 재생하는 계약에서는 새 사용자 질문이 이전 도구 교환을 닫을 수 있지만,
시스템 후속 메시지는 새 질문으로 취급하지 않습니다. 전송 이력을 축약하면서 원래 사용자
입력이 빠져도 남은 도구 교환이 끝났다고 판단하지 않으며, 필요한 추론을 계속 재생합니다.
진행 중인 교환에 이전 모델의
추론이나 공급자 서명이 여전히 필요하면 전송 전에 거절합니다. 출처가 없거나 손상된
이력도 거절합니다. `checkpoint.reasoning_replay`가 반복되면 대상 모델의 계약과 원본
이력을 확인해야 합니다. 체크포인트를 초기화하면 그 근거도 사라집니다.

## Keeper 하나는 파일 하나

`reviewer` 라는 Keeper 를 만든다면 이 파일 하나입니다.

```text
<base-path>/.masc/config/keepers/reviewer.toml
```

개별 지시문은 이 TOML 안 `keeper.instructions` 에 들어갑니다.
`instructions` 가 비어 있으면 빈 프롬프트로 시작하는 게 아니라
`lib/keeper/keeper_types_profile.ml` 이 로드 단계에서 **거부**합니다.

```toml
[keeper]
name = "reviewer"           # 대시보드에서 편집하려면 파일 이름에서 .toml을 뺀 값과 일치해야 합니다
group = "platform"          # 선택 항목. `groups/platform.toml` 이 있어야 한다
activation_mode = "autonomous"
sandbox_profile = "docker"
sandbox_image = "base"
mention_targets = ["reviewer", "리뷰어"]
board_interests = []

instructions = """
당신은 리뷰 Keeper 입니다. 요약문이 아니라 실제 diff 와 파일 원문을 읽어 주세요.
시그니처가 바뀌었으면 호출처를 전수로 확인해 주세요. 찾은 결함은 file:line 과
재현 조건, 추정 원인까지 같이 적어 주세요.
"""
```

### 대시보드에서 한 Keeper의 설정 바꾸기

관리자는 **Keepers → Operator → Keeper 선택 → 설정 → 지시문 · 동작** 에서
항목을 고칩니다. 세 묶음이 한 화면에 이어서 나옵니다. 고친 내용을 **바뀌는 것 보기**에서
함께 확인하고 **저장**을 누르세요. 다음 턴부터 적용됩니다.

**키보드로 설정하기**

- 입력 오류 옆 **수정**을 누르면 접어 둔 입력칸도 펼치고 그 칸으로 이동합니다.
- ⌘K 또는 Ctrl+K로 명령 팔레트를 엽니다. 검색창에서 ↑·↓로 명령을 고르고 Enter로 실행합니다. Tab으로 닫기 버튼으로 이동하거나 Esc로 이전 화면에 돌아갑니다.
- 워크스페이스 **Settings**의 검색창에서 `/`를 입력해 명령 목록을 열고 ↑·↓와 Enter로 실행합니다. Esc는 목록을 닫고 Tab은 다음 항목으로 이동합니다.

| 묶음 | 여기에서 정하는 것 |
|---|---|
| 기본 (맨 위) | 지시문, 그룹, 언제 일하는지, 멘션 이름, 보드 관심 주제와 스킬을 정합니다. 이 Keeper의 관심 주제는 `keeper.board_interests`입니다. 새 글을 볼 Keeper를 고르는 방법은 **설정 → 판단 맡기기 (TypeSafe AI)**, 기억의 크기는 **설정 → Keeper 기억 · Skill · Wiki**에서 정합니다. |
| 샌드박스 · 도구 | 실행 환경과 도구 접근 범위를 정합니다. Docker와 microVM은 이미지 이름이, 원격 SSH는 등록된 연결 이름이 필요합니다. macOS 외 서버에서 microVM을 쓰려면 백엔드도 지정하세요. `keeper.voice_always_allow`를 켜면 이 Keeper가 음성을 출력할 때 별도 승인을 생략합니다. 꺼도 공통 승인 정책은 적용됩니다. 마이크 권한은 바뀌지 않습니다. |
| 컨텍스트 | 컨텍스트 크기를 정합니다. 비우면 부르는 모델의 창을 따릅니다. `keeper.telemetry_feedback_enabled`를 켜면 최근 모델 호출의 오류율, 지연, 토큰 사용량 요약을 다음 턴의 컨텍스트에 넣습니다. 집계 기간은 기본 24시간입니다. |

어느 모델이 답하는지는 그 아래 **모델 순서** 카드에서 고릅니다. 누르면 바로 저장되고
위의 **저장**을 기다리지 않습니다. 고른 순서는 `runtime.toml`의 `[runtime.assignments]`에
적힙니다. 고르지 않은 Keeper는 기본 순서를 따릅니다. 순서를 만들고 그 안의 모델을 바꾸는
곳은 **모델** 화면입니다([어느 모델이 답하나](#어느-모델이-답하나)).

스킬과 연동 도구에서 **목록으로 제한**을 끄면 사용 가능한 항목 전체가 대상입니다.
켜고 목록을 비워 저장하면 해당 종류의 항목을 하나도 사용하지 않습니다.

### 실제로 필요한 항목

한 대의 운영 중인 런타임에서 Keeper 11개를 센 결과입니다 (2026-08-25).

| 항목 | 쓰는 곳 | 무엇을 정하나 |
|---|---:|---|
| `activation_mode` | — | `manual`: 운영자가 켜기 전에는 꺼져 있습니다. `on_demand`: 서버와 함께 켜지고 메시지·멘션·board 글·예약 같은 이벤트가 올 때만 일합니다. `autonomous`: 서버와 함께 켜지고 스스로도 일합니다 |
| `instructions` | 11/11 | Keeper 의 프롬프트 전부. 비면 거부됩니다 |
| `sandbox_profile` | 11/11 | `docker`, `microvm`, `remote_ssh` 중 하나. Keeper 는 그 안에서 돌거나 아예 돌지 않습니다 |
| `group` | — | Pulse·Keepers·Runtime 화면이 Keeper 를 묶는 데 쓰는 그룹 id. `config/groups/<id>.toml` 의 파일 이름이고, 그 파일이 있어야 한다. 비우거나 생략하면 그룹에 속하지 않습니다. |
| `mention_targets` | 7/11 | 보드에서 이 Keeper 를 부르는 이름들 |
| `network_mode` | 6/11 | 샌드박스에서 네트워크가 닿는 범위 |
| `name` | 5/11 | 파일 이름과 표시 이름이 다를 때 |
| `always_allow` | 2/11 | 이 Keeper 의 도구 호출을 승인 대기열에 안 넣음 |

앞의 셋은 그 런타임의 모든 Keeper 가 씁니다. 나머지는 실제로 겪어 본 문제에 대한
답일 때만 넣으세요.

모르는 키가 있으면 거부합니다. 항목 전체 규칙은
[`docs/KEEPER-FILE-MODEL.md`](KEEPER-FILE-MODEL.md) 에 있습니다.

### 서버 재시작 뒤 Apple MicroVM 재사용

시작 시 현재 Keeper TOML과 `keeper.name` 별칭에서 계산한 Apple guest는 이전 서버
PID의 생존 여부와 관계없이 보존합니다. 선언 목록이나 런타임 전체 목록을 읽지 못해도
VM을 보존합니다. 턴은 실제 부팅 정보와 요청한 plan을 대조하고
`<base-path>/.masc/microvm/identity/apple_container/`의 불변 인증 사본을
검증한 뒤 실행 중인 guest를 재사용합니다. 사실을 읽을 수 없거나 같은 plan인데 실제
설정이 다르면 guest를 보존하고 재사용을 거부합니다.

Apple 부팅은 이미지의 entrypoint를 요청한 실행 파일로 덮어씁니다. 재사용 시 읽기 전용
이미지 조회는 guest의 이미지 descriptor와 정확한 platform에 일치해야 하고, 실제 명령은
요청한 명령과 같아야 합니다. 이미지 정보가 없거나 모호하면 guest를 보존하고 재사용을
거부하며, 교체를 허가하지 않습니다. 요청이 같은 guest는 plan label을 바꾸지 않고
재사용할 수 있습니다.

`microvm_guest_ownership_unverified`는 예상한 이름의 Apple guest에서 작업 공간,
Keeper, 종류, 네트워크 또는 백엔드 라벨이 없거나 다르다는 뜻입니다. MASC는 해당
guest를 보존하고 요청을 거부합니다. inspect 결과를 읽을 수 없을 때도 guest를
보존합니다. 이 확인은 부팅 plan 라벨과 다릅니다. plan 라벨만 없거나 다른 경우에는
다른 허용 조건을 모두 통과한 뒤 교체될 수 있지만, 소유 범위 라벨이 없으면 거부합니다.

운영자는 전체 목록과 MASC가 보고한 정확한 guest 이름을 변경 없이 확인할 수 있습니다.

```sh
container list --all --format json
container inspect "$guest_name"  # 먼저 확인된 정확한 이름을 guest_name에 넣으세요
```

guest의 상태와 `masc.mcp.component`, `masc.mcp.base_path_hash`,
`masc.mcp.keeper`, `masc.mcp.kind`, `masc.mcp.network`,
`masc.mcp.microvm_backend` 라벨을 실제 작업 공간과 Keeper 설정에 대조하세요.
해시와 라벨은 관측값이며 소유권 증명이나 조회 이후 교체를 막는 장치가 아닙니다.
inspect 출력에는 환경 변수와 마운트 정보가 들어갈 수 있으므로 관련 소유자가 허용한
범위에서만 공유하세요. 독립 근거로 소유자를 확인할 수 없다면 guest와 볼륨을 보존하고,
경고를 없애기 위해 라벨을 바꾸거나 삭제·재시작하지 마세요.

공유 exec shim 설정은 endpoint를 받기 전에 초기화합니다. 설치가 없거나 잘못되면
오류를 표시합니다. shim 설치를 수리하면 다음 endpoint 접속에서 시작 시 실패를 다시
확인하므로 설정을 안전하게 준비할 수 있다면 서버 재시작이 필요하지 않습니다. 실행 중
복구할 때 호스트 shim 설정 파일이 없으면 기존 파일을 덮어쓰지 않고 다시 만듭니다.
이때 읽을 수 없거나 예상과 다른 파일은 보존하고 오류로
표시합니다. 캡처한 외부 읽기도 같은 endpoint를 유지하면서 호스트 설정을 다시 확인합니다.
외부 파일 읽기는 호스트의 인증 사본과 shim을 검증하며 VM 시작이나 빌드 삭제를 하지
않습니다. Apple에서는 guest의 범위 라벨도 확인합니다. 이런 확인은 guest가 마운트를
보고 읽을 수 있다는 사실이나 실제 마운트된 인증 inode를 증명하지 못하며, 확인 이후
guest 교체도 막지 못합니다. 서버 프로세스의 첫 소유 턴 접속은 보존 표시가 없는 실제 `_build`를 별도
디렉토리로 옮긴 뒤 삭제합니다. `.masc-keep-build`가 있으면 해당 출력을 보존합니다.

#### 빌드 준비가 실패를 보고할 때

`microvm_build_link_mkdir_failed` 또는 `microvm_build_link_apply_failed`는 0이 아닌
종료 상태나 signal을 보고할 수 있습니다. 127은 인터프리터를 시작하지 못한 경우일 수
있습니다. 로컬 종료 상태만으로 원인이나 guest 효과의 미실행을 판단하지 마세요.
guest·볼륨·링크를 보존하고 확인하세요. 서비스나 guest를 재시작해도 미확인 효과는
해결되지 않습니다.

같은 서버 프로세스에서는 backend와 Keeper 작업 볼륨마다 cleanup 기회를 한 번만
소비합니다. workspace나 network mode가 달라도 같은 이력을 사용합니다. 명시적인
request-not-sent도 이후 턴이 새 빌드 출력을 만들 수 있으므로 다시 보내지 않습니다.
영수증으로 확인된 성공은 반복하지 않습니다. 종료 상태와 일치하는 영수증이 있는
실패·signal·shim timeout·실행 전 거부도 cleanup을 소비하고 실제 `_build` 항목을 보존한 채 준비를
이어 갑니다. 영수증 누락·예외·취소 때도 runner의 명확한 request-not-sent 근거가
없으면 cleanup 결과를 미확인으로 남깁니다.
`microvm_build_cleanup_effect_unverified`는 새 실행 handoff를 제공할 수 없는 Keeper를
표시합니다. 원래 cleanup이 나중에 생긴 출력을 옮길 수 있기 때문입니다. guest와
identity를 검증할 수 있으면 진단용 attached 읽기는 가능하지만 cleanup의 종료를
증명하지는 않습니다.

준비 캐시를 무효화하면 링크를 읽기 전용으로 다시 조사합니다. build 볼륨은 일회성이므로
대상 디렉터리 생성은 멱등적으로 다시 수행할 수 있습니다. 결과가 미확인인 symlink 생성은
다른 workspace·network 이름에서도 재전송하지 않습니다. 현재 올바른 링크와 안전한 생성
계획 모두에 대상 디렉터리를 준비합니다. 조사 때 링크가 없었더라도 이전 미확인 생성이
뒤늦게 적용될 수 있기 때문입니다. 실제 디렉터리와 다른 대상을 가리키는 링크는 보존합니다.

attached 정기 정리도 같은 작업 볼륨에 자기 실행 시도를 예약합니다.
`microvm_build_maintenance_effect_unverified`는 결과가 미확인인 정리의 operation ID를
표시하며, 그 정리를 다시 보내지 않고 새 실행과 정리를 거절합니다. 명확한 종료 또는
request-not-sent 근거가 있으면 예약을 해제합니다. 진단용 읽기는 유지합니다. 기존 workspace
감사 로그의 `custom:keeper_microvm_build_maintenance`에 실행 전 intent와 결과, operation ID,
민감 정보를 가린 boundary·exit·signal·timeout·shim 오류를 기록합니다. 명령 출력과 인증
정보는 저장하지 않습니다. intent를 기록할 수 없으면 정리를 보내지 않습니다. 이 로그는
flush된 조사 근거이며 fsync 기반 실행 권위나 서버 재시작 후 자동 복구 원장이 아닙니다.

현재 읽기 전용 조사만으로 원래 symlink 생성이 종료됐다고 증명할 수 없으므로, 그 결과가
미확인이면 실행 handoff를 거부합니다. 실행 endpoint는 현재 guest 준비 세대에서 링크 조사와
필요한 대상 준비가 완료됐을 때만 제공합니다. 읽기 전용 조사 실패는 후속 handoff에서 다시
확인할 수 있습니다. 영속 symlink 결과가 미확인이 아니라면 대상 mkdir만 실패한 경우도
guest 중지나 준비 캐시 초기화 없이 같은 세대에서 재시도합니다. 경고만 남기고 실행
endpoint를 제공하지는 않습니다.

이 이력은 현재 프로세스의 이름 기반 기록입니다. 서버를 재시작하면 사라지고 첫 handoff가
cleanup을 다시 시도할 수 있습니다. 미확인 효과를 복구하려고 재시작하지 마세요. 서버
재시작을 넘는 durable no-replay, 물리 볼륨 identity와 다른 프로세스의 변경을 막는 fencing은
제공하지 않습니다. guest 라벨도 외부 인스턴스나 mount 교체를 막지 못합니다.

영향받은 guest 안에서 root와 Keeper uid·gid **양쪽으로** 고정 경로를 확인하세요. 대상
디렉터리 준비는 root, 링크 생성은 Keeper 권한으로 실행되므로 한 사용자의 확인으로 다른
사용자의 접근을 판단할 수 없습니다. helper는
`/usr/bin/python3`, `/usr/local/bin/python3` 순서로 선택하며 둘 다 `-x`를 통과하지
못하면 인터프리터를 선택하지 않고 127로 종료합니다. 아래 확인은 권한만 읽으며 실행
여부를 검증하지 않습니다.

```sh
for guest_runtime in /usr/bin/python3 /usr/local/bin/python3; do
  if [ -x "$guest_runtime" ]; then
    printf '%s: -x check passed; execution is not verified\n' "$guest_runtime"
  else
    printf '%s: absent or not executable for this user\n' "$guest_runtime"
  fi
done
```

확인 결과와 이후 진단 출력은 영향받는 소유자가 허용한 공유 범위 안에 두세요. Python 경로가 `-x`를
통과한 뒤 실행에 실패하면 helper는 다음 후보로 넘어가지 않습니다. 권한 확인만으로 실행
파일, 로더, guest 전송 경로나 이전 효과가 정상이라고 판단할 수 없습니다. 남은 효과의
결과와 다른 작업 공간의 소유자를 확인한 뒤 변경을 계획하세요. 이 확인만으로 소프트웨어를 설치하거나
guest를 교체하고, 서비스를 재시작하거나 재시도하지 마세요. 선택된 런타임을 사용할 수
없다면 운영자에게 신뢰할 수 있는 호환 이미지 또는 인터프리터 준비를 요청하세요. 아래
진단에도 이 두 경로 중 신뢰할 수 있는 Python이 필요합니다. 원격 checkout 탐색과 예약된
attached build 정리는 별도로 guest의 `PATH`에서 `python3`를 호출하므로, 고정 경로 확인만으로
이 명령들의 실행 가능성을 판단할 수 없습니다.

#### `_build` 항목 확인하기

링크 경고에는 체크아웃 경로가 나오지 않습니다. 심볼릭 링크가 아닌 기존 `_build`는
디렉터리일 수도, 다른 종류의 항목일 수도 있습니다. 링크 탐색은 이를 바꾸지 않습니다.
`dune-project`가 있는 체크아웃의 실제 `_build` 디렉터리는 새 서버 프로세스의 첫 소유
handoff 등 이후 handoff에서, 검사 시 체크아웃의 `.masc-keep-build`가 존재하는 것으로
확인되지 않으면 staging된 뒤 삭제될 수 있습니다. 이 마커는 해당 체크아웃의 staging을
막지만 이미 `.masc-build-removing`에 옮겨진 출력을 되살리거나 다른 쓰기 작업을 막지는
못합니다. 변경 전 영향받는 모든 소유자와 조율하고, 경고 확인만을 위해 서비스나 guest를
재시작하지 마세요.

신뢰할 수 있는 guest의 허가된 실행 경로에서 첫 handoff를 수행하는 Keeper uid·gid로
실제 작업 루트에 접근하세요. root로만 확인해서는 Keeper가 무엇을 읽을 수 있는지 알 수
없습니다. 아래 `reviewer`는 해당 Keeper의 정규화된 이름으로 바꿉니다. 이 읽기 전용 탐색은 루트 아래
세 단계까지 `_build` 심볼릭 링크, 실제 디렉터리와 다른 항목을 구분해 표시합니다. `.git`,
`_build`와 루트의 예약된 `.masc-build-removing` 트리는 건너뛰고 디렉터리 심볼릭 링크는
따라가지 않습니다. 루트 자체와 더 깊은 디렉터리는 체크아웃 탐색 범위 밖입니다.
`dune-project: True`는 해당 표시가 존재하는 것으로 해석됐다는 뜻이고,
`.masc-keep-build: True`는 그 시점에 보존 표시가 존재하는 것으로 해석됐다는 뜻입니다.
대상이 없는 표시 링크는 `False`, 표시 읽기 오류는 `unverified`입니다. 다른 오류는
stderr에 표시되며 목록이 불완전할 수 있습니다. pending 상태는 staging된 내용물을 열어
보지 않습니다. 확인 직후에도 상태는 바뀔 수 있습니다.

출력에 공유 볼륨의 경로와 링크 대상이 드러날 수 있으므로 영향받는 모든 작업 공간
소유자가 허용한 공유 범위 안에서만 보고, 보관하고, 전달하세요. 고정 경로의 인터프리터는
신뢰할 수 있는 guest 이미지에 있어야 합니다. 격리 옵션은 신뢰할 수 없는 실행 파일을
안전하게 만들지 않습니다. 루트 확인은 한 시점의 관측이며 이후 교체를 막지 않습니다.

```sh
keeper_work_root=/masc-work/reviewer  # replace with the actual guest path
[ ! -L "$keeper_work_root" ] || { printf '%s\n' 'Work root is a symlink; stop.' >&2; exit 1; }
cd -- "$keeper_work_root" || exit 1
if [ -x /usr/bin/python3 ]; then
  guest_python=/usr/bin/python3
elif [ -x /usr/local/bin/python3 ]; then
  guest_python=/usr/local/bin/python3
else
  printf '%s\n' 'No supported Python; ask the operator.' >&2
  exit 1
fi
"$guest_python" -I -S -B - <<'PY'
import os, stat, sys

def report(error):
    print("cannot inspect:", repr(error.filename), repr(error), file=sys.stderr)

def exists(path):
    try:
        os.stat(path)
        return True
    except FileNotFoundError:
        return False
    except OSError as error:
        report(error)
        return "unverified"

try:
    os.lstat("./.masc-build-removing")
    print("pending cleanup: present; contents not inspected")
except FileNotFoundError:
    print("pending cleanup: absent")
except OSError as error:
    report(error)
    print("pending cleanup: unverified")

for base, dirs, _ in os.walk(".", topdown=True, followlinks=False, onerror=report):
    rel = os.path.relpath(base, ".")
    depth = 0 if rel == "." else len(rel.split(os.sep))
    dirs[:] = [] if depth >= 3 else [d for d in dirs if d not in (".git", "_build")]
    if rel == ".":
        dirs[:] = [d for d in dirs if d != ".masc-build-removing"]
        continue
    entry = os.path.join(base, "_build")
    try:
        mode = os.lstat(entry).st_mode
    except FileNotFoundError:
        continue
    except OSError as error:
        report(error)
        continue
    if stat.S_ISLNK(mode):
        kind = "symlink"
        try:
            target = repr(os.readlink(entry))
        except OSError as error:
            report(error)
            target = "<unverified>"
    elif stat.S_ISDIR(mode):
        kind, target = "directory", "-"
    else:
        kind, target = "other", "-"
    print("checkout:", repr(rel), "_build:", kind, "target:", target,
          "dune-project:", exists(os.path.join(base, "dune-project")),
          ".masc-keep-build:", exists(os.path.join(base, ".masc-keep-build")))
PY
```

#### 체크아웃을 옮긴 뒤 보존된 `_build` 링크

MASC는 `_build` 심볼릭 링크가 현재 체크아웃에 기대되는 빌드 대상과 다르면 소유자를
확인할 수 없어 그대로 둡니다. 예를 들어 체크아웃을 `old`에서 `new`로 옮겨도 링크는
`/masc-build/old`를 가리킬 수 있습니다. 새 부팅 때 build volume이 비워져 링크가
끊기면 Dune 빌드가 실패할 수 있습니다. MASC는 이전 대상을 만들거나 링크를 자동으로
바꾸지 않습니다. Keeper 작업 루트 바로 아래 `new`의 기대 대상은 `/masc-build/new`,
`repos/new`의 기대 대상은 `/masc-build/repos:new`입니다. 이름에 `:`이 들어가면 이
방식으로 매핑할 수 없으므로 대상을 추측하지 말고 운영자에게 확인하세요. 위 읽기 전용
탐색에서 영향받는 링크를 찾을 수 있습니다.

해당 Keeper의 실행 경로 또는 허가된 guest 셸로 **해당 guest 안의 체크아웃**에서
탐색에 나온 정확한 경로를 선택하고 다음을 실행해 확인하세요. 경로는 하나의 인자로
인용하고, 이스케이프된 표시를 셸 명령으로 그대로 취급하지 마세요. 명령은 현재 경로와
링크만 읽습니다. `False`는 대상이 없거나,
접근할 수 없거나, 디렉터리가 아니라는 뜻일 수 있습니다.

```sh
if [ -x /usr/bin/python3 ]; then
  guest_python=/usr/bin/python3
elif [ -x /usr/local/bin/python3 ]; then
  guest_python=/usr/local/bin/python3
else
  printf '%s\n' 'No supported Python; ask the operator.' >&2
  exit 1
fi
"$guest_python" -I -S - <<'PY'
import os
print("checkout:", repr(os.getcwd()))
print("_build link:", repr(os.readlink("_build")) if os.path.islink("_build") else "<not a symlink>")
print("target is a directory:", os.path.isdir("_build"))
PY
```

`_build`가 심볼릭 링크가 아니거나 체크아웃·마운트가 예상한 곳이 아니라면 복구를
멈추고 실제 항목부터 살펴보세요. 기존 디렉터리에는 빌드 데이터가 있을 수 있습니다.

변경하기 전에 Keeper, 작업 공간, 체크아웃과 링크의 소유자를 확인하세요. 서로 다른
작업 공간의 동명 Keeper가 볼륨을 공유할 수 있습니다. 관련 소유자와 조율해 어느 빌드나
다른 쓰기 작업도 체크아웃과 대상을 사용하지 않는지 확인하세요. 한 guest의 프로세스
목록만으로 독점 소유를 증명할 수는 없습니다. 소유권이나 작업 상태가 불확실하면 링크와
대상을 보존하고 운영자에게 확인을 요청하세요.

체크아웃 소유자가 빌드해도 안전하다고 확인하고 운영자가 guest의 `/tmp`가 해당 guest만의
임시 저장 공간인지 확인했다면, 그 안에 새 디렉터리를 만들어 기존 링크와 이전 대상을
건드리지 않고 Dune 명령을 복구할 수 있습니다. `/tmp`에 쓸 수 있는 허가된 guest 실행
경로에서만 실행하세요.

```sh
umask 077
recovery_dir=$(mktemp -d /tmp/masc-dune-recovery.XXXXXXXX) || exit 1
printf 'Recovery build directory: %s\n' "$recovery_dir"
DUNE_BUILD_DIR="$recovery_dir" dune build
```

이후 Dune 명령에도 같은 `DUNE_BUILD_DIR`을 사용하세요. guest의 `/tmp`는 용량이 제한돼
있고 guest 메모리를 사용할 수 있으며, guest가 중지되거나 교체되면 내용이 사라질 수
있습니다. 디렉터리 권한이 0700이어도 같은 uid의 다른 프로세스와는 격리되지 않습니다.
자동으로 정리하지 않으므로 소유자와 사용 중인 빌드가 없음을 확인한 뒤 승인된 운영
절차로 그 정확한 디렉터리만 정리하세요. `/tmp`가 guest 전용인지 확인하지 못했거나 해당
실행 경로에서 쓸 수 없다면 운영자에게 요청하세요. 소유권이 불확실한 공유 볼륨으로 이
우회 경로를 옮기지 마세요. `_build`를 강제로 사용하는 스크립트는 여전히 실패할 수
있습니다.

링크를 영구 복구하려면 소유자·운영자와 조율해 이전 링크와 대상을 보존하고, 현재
체크아웃의 정확한 대상이 이 작업 공간 소유이며 사용 중이지 않은지 확인한 뒤 강제
덮어쓰기나 일괄 삭제 없이 교체하고 결과를 확인하세요. 이전 링크를 살린다는 이유로
`/masc-build/old`를 만들지 마세요. 다른 체크아웃이 쓸 수 있습니다.

작업 볼륨 확인은 guest가 마운트 부재를 직접 보고한 경우
(`microvm_work_volume_not_mounted`)와 확인 명령이 실패하거나 시간 초과된 경우
(`microvm_work_volume_probe_unverified`)를 구분합니다. 후자는 마운트 상태를
모르는 것이므로 guest와 실행 경로를 살펴본 뒤 복구 방법을 정하세요. 어느 결과도
그 자체로 GitHub 인증 정보가 잘못됐다는 뜻은 아닙니다. 두 경우 모두 guest 사용은
거부합니다.

Sandbox 상태는 work volume의 현재 discard 기본값을 `set`, `absent`, `unreadable`로
보여 줍니다. 작업 공간별 소유권이 확인되기 전에는 새 부팅에서 discard 설정을 바꾸는
helper를 자동 실행하지 않습니다. 기존 설정이 없다면 파일을 지워도 호스트 디스크가
즉시 반환되지 않을 수 있습니다. 같은 이름의 trim 또는 repair helper가 있거나 목록을
확인할 수 없으면 Apple guest의 새 부팅 또는 프로세스의 첫 인수 시 사용을 거부하고
helper를 보존합니다. 이미 캐시된 연결과 연결된 파일 읽기는 이 검사를 다시 하지 않습니다.
종료 시에도 helper를 삭제하지 않고 확인 결과를 알립니다. 이 확인은 한 시점의 관측이며 다른
프로세스의 이후 실행을 막거나 볼륨 소유권을 증명하지는 않습니다. build volume은 새
부팅 때 다시 만들며 Nerdctl/Kata의 프로세스 소유 규칙은 유지합니다.
확인 가능한 경우 `container list --all --format json`과 `container inspect <helper-이름>`으로
helper의 상태와 마운트를 읽어 책임 작업과 다른 작업 공간의 사용 여부를 조사하세요.
목록이 응답하지 않거나 소유자·작업 종료를 확인하지 못하면 helper와 볼륨을 보존하세요.

`masc_keeper_status`에 `include_kata_name_observation=true`를 넘기면 설정된 Kata
런타임에 현재 네트워크 모드의 예상 게스트 이름이 목록에 보이는지 따로 묻습니다.
목록 조회 불가, 이름 미발견, 다른 런타임으로 보고된 이름, 런타임 정보가 빠진 이름을
서로 구분해 보고합니다. 예상 런타임으로 이름이 보여도 소유권 증명은 아닙니다.
범위 인스턴스 목록과 이름 목록은 별도 조회이고, 라벨이 바뀌거나 다른 소유자를
가리킬 수 있습니다. 이 결과가 이후 시작이나 정리를 막아 주지는 않습니다.
Kata 상태 목록, 이름 관측, 로컬 로그 목록과 로그 명령은 각각 턴 시작/점검 시점에
수집해 정리한 환경과 작업 디렉터리를 씁니다. 기존 이미지·볼륨 helper는 대신 호스트
환경을 물려받을 수 있습니다. 알려진 호스트와 턴의 CLI 선택자가 다르거나 비교할 수
없으면 이름 관측은 사용할 수 없음으로 보고합니다. 비교가 불가능해도 유효한 명시적
실행 컨텍스트가 있으면 목록과 로그는 계속 볼 수 있으며 UI는 불확실성을 표시합니다.
선택자가 일치한다는 사실도 한 시점의 환경 비교일 뿐, CLI 바이너리·래퍼·설정 내용·
containerd 신원·이후 호출을 검증하지는 않습니다. 실행 파일 탐색도 수집한 자식 환경
대신 spawn 시점 프로세스 `PATH`를 쓸 수 있습니다. 프로세스 cwd를 쓸 수 없으면 이
조회들은 턴 실행기의 `base-path`, `HOME`, 임시 폴더 순의 fallback을 쓰며, 관측할 수
없거나 디렉터리가 아닌 fallback은 사용할 수 없습니다. 디렉터리 확인이 이전 턴이 쓴
디렉터리를 증명하지는 않습니다. 이들은 다른 프로세스를 막는 원자적 펜스가 아니라
서로 별개인 조회입니다. 도구는 관측 결과를 함께 반환하며, 명령당 제한 시간은 전체
합산 시간의 상한이 아닙니다.

### `mention_targets` 는 목록이고, 한 칸이 이름 하나입니다

```toml
mention_targets = ["reviewer", "리뷰어"]   # 이름 두 개
mention_targets = ["reviewer, 리뷰어"]     # 아무도 안 칠 이름 한 개
```

각 칸은 대소문자만 접히고 통째로 보관됩니다. 문자열 안의 쉼표는 칸을 나누지 않고,
그 결과를 거부하는 곳도 없습니다. 그래서 잘못 쓰면 **아무 멘션도 안 닿는 채로
조용히 지나갑니다.** 이건 자기 설정에서 한 번 다시 읽어 볼 값입니다.

워크스페이스 방송에선 위 첫 설정의 `@리뷰어 확인 부탁해요`가 해당 Keeper에게만
들어갑니다. 한글 별칭 뒤에는 공백을 두세요. 공백이 든 별칭은 한 주소로 읽히지
않으니 공백 없는 이름을 쓰세요. 등록되지 않은 `@이름`은 공유 기록에 글을 남기고
해당 멘션의 전달 실패를 알립니다. `@@리뷰어`나 `@alpha/path`만 적은 글은 예전에는
전원에게 전달됐지만 이제는 게시 전에 거절합니다. 방송은 워크스페이스 기록과 스트림에 공개됩니다.
외부 `masc_broadcast`나 HTTP 요청에 주소가 없으면 `workspace_only=true`를 반환하고
Keeper 대화와 세션 수신함에 복사하지 않습니다. 전원 공지에 쓰는 `@@all`은
개별 이름보다 우선하며 특정 Keeper를 깨우지 않습니다. Keeper가 직접 보낸 공지와
브라우저 관리자가 확인한 공지는 주소가 없어도 전원에게 전달됩니다.

작업 기록 사이에서 공지만 찾으려면 `masc_messages`에
`{"posted_only":true,"limit":10}`을 넘기세요. 발신 경로가 외부 요청·운영자·Keeper로
기록된 글 중 최신 10건까지 보여 줍니다. 대상 없이 공개 기록에만 남긴 공지도 포함합니다.
시스템이 자동으로 남긴 작업 캐시 정정 기록은 원래 발신 경로가 남아 있어도 제외합니다.
`posted_only`를 생략하면 작업 기록과 발신 경로가 없는 글도 함께 보입니다.
오래된 글부터 읽으려면 첫 조회에 `"since_seq":0`을 추가하세요. 이후에는 같은 필터로
마지막에 표시된 순번을 `since_seq`에 넣어 이어 읽을 수 있습니다.

MCP 리소스에서도 `masc://messages?posted_only=true`로 같은 글을 읽을 수 있습니다.
텍스트는 `since_seq`를 주면 다음 글부터 순서대로 보여 줍니다.
`masc://messages.json?posted_only=true`는 지정한 순번 이후의 최신 글부터 보여 줍니다.

### `group` 은 그룹 id 이며 보드 라우팅이 아닙니다

```toml
[keeper]
group = "platform"   # 선택 항목. `groups/platform.toml` 이 있어야 한다. 비우면 그룹 없음
```

`keeper.group` 은 `.masc/config/keepers/<name>.toml` 의 `[keeper]` 에 두는
그룹 id 입니다. 그룹 하나는 `.masc/config/groups/<id>.toml` 파일 하나이고, id 는
파일 이름입니다. 서버는 그룹 파일이 있는 id 만 저장합니다. 파일이 없는 id 를
저장하려 하면 `group 'platform' has no group file; create the group first`
로 거절합니다. 대시보드 **Keepers** 탭에서 Keeper 의 그룹에 아직 없는 id 를 적으면
그룹 파일이 만들어져요. 그룹 칩의 **설정**에서 이름·설명·지시문·Goal 을 고쳐요.
TOML 을 직접 써도 됩니다.

서버는 앞뒤 공백을 제거하고, 값이 없거나 공백뿐이면 `null` 을 보냅니다. 이름이
있는 그룹은 알파벳순으로 정렬되고 그룹이 없는 Keeper 는 마지막에 표시됩니다.
TUI 플릿 목록에서는 그룹이 없는 Keeper 를 공통 이름 접두어나 `Other` 로
표시합니다.

**펄스(Pulse)**, **키퍼(Keepers, `회사별` 모드)**, **런타임 → 효율·지출** 화면이
`keeper.group` 으로 Keeper 를 묶고 활동·지출을 집계합니다. 기존 Keeper 는
`.masc/config/keepers/<name>.toml` 파일(또는 `target=keeper:<name>` 의
`POST /api/v1/config/patch`, `next_turn` 반영 범위), 대시보드 Keeper 설정 패널의
`keeper.group` 필드, 또는 TUI **4 키퍼 → 상세 → 설정**(같은 스키마 필드)에서 수정하고,
상세 요약 행에서는 읽기 전용으로만 확인할 수 있으며, 새 Keeper 를 만들 때는
**4 키퍼**(또는 설정 `,` 의 `4 키퍼 · 회사` 탭)에서 `n` 생성 폼에 바로 지정할 수
있습니다. 어디서 지정하든 그룹 파일이 있는 id 만 저장됩니다. TUI 에는 그룹 파일을
만드는 화면이 없으니 먼저 파일을 만들어야 합니다.

`keeper.group` 은 보드 멘션 라우팅(`mention_targets`)이나 수신자 없는 글의 관심 주제
탐색(`board_interests`)과 완전히 별개이며 권한에도 영향을 주지 않습니다. 멘션 주소는
`mention_targets`, 관심 주제는 `board_interests` 에 따로 적어 주세요.

## 작업 표면 (playground)

Docker 안의 작업 디렉토리는 `/home/keeper/playground/<이름>/`이고 호스트
디렉토리는 `<base>/.masc/playground/` 아래에 있다. microVM의 실행 경로는
`/masc-work/<정규화된 이름>/`이며 작업 트리는 런타임의 이름 있는 볼륨에 있다.
remote_ssh는 엔드포인트의 작업 루트를 사용한다. Apple container의 새 볼륨은 이름에
작업 공간이 들어가서(`masc-keeper-ws-<작업 공간 해시>-work-<이름>`) 다른 작업 공간과
섞이지 않는다. 그 볼륨이 없고 옛 이름의 볼륨(`masc-keeper-work-<이름>`)이 있으면 옛
볼륨을 계속 쓴다. 지운 Keeper의 볼륨이 남아 있으면 같은 이름의 새 Keeper는 번호를 넣은
빈 볼륨(`masc-keeper-ws-<작업 공간 해시>-new-<번호>-<이름>`)으로 시작한다. 옛 이름과 다른 백엔드의 볼륨 이름에는 작업 공간이 없으므로, 같은
런타임 저장소의 동명 Keeper는 서로의 트리를 공유할 수 있다.

remote_ssh Keeper 폴더(`remote_root/<keeper>`)에는 엔드포인트 사용자만 들어갈 수
있어야 한다. bootstrap 이 그 폴더를 `0700` 으로 만든다. 그룹이나 다른 사용자가
들어올 수 있는 권한이면 매시간 도는 작업 폴더 정리가 그 Keeper 는 아무것도 지우지
않는다. 이때 서버 로그에 폴더 권한과 고치는 방법이 남는다. 컨테이너 entrypoint 가
폴더를 직접 만들 때도 같은 권한으로 둔다. 자세한 내용은
[SSH endpoint runbook](operations/ssh-endpoints-runbook.md#keeper-directory-mode)에 있다.

`remote_ssh` endpoint에서 Effect 명령은 Effect 상자 안에서 돈다. 자기 root,
`/tmp`, endpoint의 `read_roots`·`write_roots`에는 닿고 시스템 경로는 읽는다. 이때
`HOME`은 Keeper 자기 root라서 계정의 `~/.gitconfig`·`~/.ssh`는 자기 것으로 읽지
않는다. bootstrap이 Keeper의 git 설정을 자기 root에 쓴다. 읽기 전용 명령(`cat`,
`ls`)은 judge를 거친다. 단 endpoint가 `private_home = true`를 선언하고 Keeper의
`observation_run`이 상자를 요청하면 거치지 않는다. 설정 키와 배포 순서는
[SSH endpoint runbook](operations/ssh-endpoints-runbook.md#tools-and-environment-the-host-declares)에 있다.

microVM에서 `observation_run = "guest_local"`을 설정해도 관측 단계는 볼륨의
독점 소유권을 확인할 수 없어 이 상자를 실행하지 않고 judge로 넘긴다. 다른 허가
경로나 승인된 실행에서 공유 볼륨에 쓰는 것은 이 제한만으로 막지 못한다. 현재
Keeper 트리 안의 `Write`/`Edit`도 별도 Gate 없이 원격 쓰기 경로로 갈 수 있다.

Auto Judge에서는 `file`, `uniq`, `git ls-remote`, `git cat-file`,
`git rev-list`, `git shortlog`를 알아보면 관측 실행보다 먼저 judge에게 묻는다.
읽기만 하는 형태도 대기할 수 있다. 기존 승인이나 Always Allow가 먼저 적용될 수
있고, 인식할 수 없는 동적 명령까지 모두 판별하는 기능은 아니다.

진단을 정확하게 만드는 세 가지 사실:

- **비어 있을 수 있다.** 새 작업 트리는 비어 있을 수 있다. 빈 디렉토리에 `ls`가
  성공했다면 표면은 도달 가능하고 아직 내용이 없을 뿐이다. 기존 microVM 볼륨을
  재사용하는 경우에는 이전 파일이 남아 있을 수 있다.
- **저장소는 Keeper 가 playground 안에 직접 clone 한다.** 관습 위치는
  `playground/<이름>/repos/<repo>` 다 (예:
  `gh repo clone <owner>/<repo> repos/<repo> -- --depth 50`).
  실행 위치 추적이 이 모양을 인식해 호출을 `repo_root` / `repo_subpath` 로
  분류하므로 Gate 와 관측이 어느 저장소를 건드렸는지 읽는다. 다른 위치에
  clone 해도 동작은 하지만 `playground_subpath` 로만 분류된다.
- **playground 밖 경로 스킴은 없다.** `/home/keeper/repos/<repo>` 를
  만들어 주거나 호스트 체크아웃을 sandbox 에 mount 하는 장치는 존재하지
  않는다. playground 가 쓰기 가능한 표면의 전부다.

### 여러 Keeper와 호스트 폴더 공유하기

MASC 서버에 있는 폴더 하나를 고릅니다. Dropbox, Google Drive, iCloud Drive에
공유 전용 하위 폴더를 만들어도 됩니다. 서버를 실행하는 사용자 계정으로
워크스페이스에서 다음 명령을 실행하세요. 경로는 이 컴퓨터에서 보이는 실제
폴더 위치로 바꿉니다. 다른 워크스페이스는 각 명령에 `--base-path PATH`로 지정합니다.

```sh
masc storage set studio "/path/to/synced/Studio" --write composer --read reviewer
masc storage list
```

`--read`는 목록 조회와 파일 가져오기를 허용합니다. `--write`는 여기에 파일 추가도
허용합니다. 여러 명에게 권한을 주려면 옵션을 반복하세요. 한 번 이상 기동한 Keeper의
이름과 저장된 ID를 함께 등록합니다. 같은 이름으로 새로 만든 Keeper에게는 권한을
다시 부여해야 합니다.

권한을 나중에 할당하려면 `masc storage set studio "/path/to/synced/Studio" --unassigned`로
빈 등록을 만드세요. 이미 등록된 이름에 이 명령을 실행하면 모든 Keeper의 권한을
회수합니다. `--unassigned`와 `--read` 또는 `--write`는 함께 쓸 수 없습니다.

`set`을 다시 실행하면 해당 이름의 경로와 **권한 목록 전체**가 바뀝니다.
`masc storage remove studio`는 등록을 해제합니다. 다음 요청부터 바뀐 권한이
적용되며 두 명령 모두 폴더와 그 안의 파일을 그대로 둡니다. 호스트는 등록 정보를
Docker에 마운트하는 설정 디렉터리와 분리해 `<base-path>/.masc/storage/studio.toml`에
저장합니다. 공유 폴더는 서버 사용자 소유여야 하고 그룹과 기타 사용자의 쓰기 권한이
없어야 합니다. 워크스페이스의 `.masc` 및 현재 설정 디렉터리와 겹치지 않는 실제
폴더를 지정하세요. 심볼릭 링크는 등록할 수 없습니다. 폴더 교체나 재마운트로
장치 번호 또는 inode가 바뀌면 내용을 확인한 뒤 `set`으로 다시 등록합니다.
`list`에는 삭제한 Keeper도 등록 당시의 이름과 ID로 표시됩니다.

쓰기 권한이 있는 관리자는 Dashboard의 **설정 → 공유 폴더**(`#/settings/storage`)에서도
폴더를 연결하고 해제합니다. **폴더 더 연결하기**에는 서버가 찾은 클라우드 앱 폴더, 외장 드라이브,
로컬 폴더와 S3 · Cloudflare R2 버킷이 한 줄씩 나옵니다. 다른 경로는 위 명령으로 등록한 뒤
**새로고침**을 누르세요. Keeper와 Lane Add-on의 권한도 이 화면에서 하나씩 관리합니다.

1. 폴더에서 **Keeper 할당**을 누릅니다. 한 번 이상 기동했고 프로필에서
   `keeper_artifact_transfer`를 허용한 운영자 Keeper를 선택합니다.
2. 목록 조회와 파일 가져오기는 **읽기**, 새 파일도 올리려면 **읽기 · 추가**를
   선택하고 **할당 저장**을 누릅니다. 화면에서 저장된 권한을 다시 읽어 확인합니다.
3. 권한을 바꾸려면 **변경**, 없애려면 **회수 → 회수 확인**을 누릅니다.
   폴더가 오프라인이어도 회수할 수 있습니다. 마지막 권한을 회수해도 폴더 등록은
   유지되며 이미 Keeper가 가져간 파일은 남습니다.

**Keepers → Files → 공유 폴더**로 들어가면 해당 이름으로 등록한 폴더만 보입니다.
같은 이름의 Keeper가 교체되면 이전 권한을 회수한 뒤 새로 할당하세요.
ID를 확인할 수 없으면 먼저 Keeper를 확인하세요. 다른 사람이 등록 정보를
바꾼 경우 최신 권한을 확인한 뒤 변경할 내용을 다시 선택하세요.
등록 당시의 폴더와 다르거나 폴더를 읽을 수 없으면 **경로 확인 필요**가 보입니다.
클라우드 동기화 진행 상황은 각 동기화 앱에서 확인하세요.
경로가 확인된 폴더에는 그 폴더가 있는 디스크의 사용 가능 용량과 사용률이 보입니다.
색 기준은 호스트 스토리지 카드와 같습니다. 그 디스크에 워크스페이스의 `.masc`도
있으면 카드에 따로 표시합니다. 이 폴더가 커지면 Keeper가 쓸 공간도 줄기 때문입니다.
용량은 그 폴더가 놓인 파일 시스템이 서버에 알려 준 값입니다.
클라우드 앱이 이 컴퓨터에 동기화하는 폴더라면 이 컴퓨터의 디스크 용량이 보입니다.
네트워크 드라이브나 FUSE 마운트라면 그 파일 시스템이 알려 준 값이 보입니다.
크기를 알려 주지 않는 파일 시스템에는 용량이 보이지 않습니다. 요금제 용량은 각 앱에서 확인하세요.

**Lane Add-on 연결**은 다음 순서로 진행합니다.

1. 패키지의 `[world]`에 `shared_storage = true`를 선언하고([저장소 요청](guides/lane-addon-toml.md)) 설치 파일 최상위에
   `operator_authority = true`를 둡니다. 이 설치는 운영자만 볼 수 있습니다.
2. **설정 → 공유 폴더 → Add-on 할당**에서 실행 중인 설치를 선택합니다.
   **Lanes → Add-ons**에서 해당 설치를 열고 **공유 폴더 → 폴더 연결**을
   눌러도 됩니다. 기본 권한은 읽기입니다. 파일을 새로 만들 대상 폴더에는
   **읽기 · 추가**를 선택하고 **할당 저장**을 누릅니다.
3. 예제에서 **copy** 액션을 실행하면 먼저 접수증이 표시됩니다. 전송 결과의
   **액션 요청 ID**가 접수증과 같고 `storage_add · ok`가 표시되면 복사가
   완료된 것입니다. 파일을 덮어쓰거나
   지울 수 없습니다. 파일이 생겼다고 자동으로 실행되지 않습니다.
4. 권한은 설치 ID와 워커 설정 버전에 연결됩니다. 구성이 바뀌면 기존 권한을
   회수한 뒤 다시 할당하세요. 설치를 제거한 뒤에도 **설정 → 공유 폴더**에서 회수할 수 있습니다.
   회수는 다음 요청부터 적용됩니다. 기존 이름에 `masc storage set`을 다시 실행하면
   Keeper와 Lane 권한을 모두 교체하므로 개별 변경에는 Dashboard를 사용하세요.

이 폴더는 샌드박스에 마운트되지 않습니다. 각 Keeper가 `keeper_artifact_transfer`로
자기 작업 폴더와 공유 폴더 사이에서 파일을 복사합니다. 예를 들어 `studio`에
`renders` 폴더가 있으면 `composer`가 녹음 파일을 올리고 `reviewer`가 받아 볼 수 있습니다.

| 호출하는 Keeper | `keeper_artifact_transfer` 인자 |
| --- | --- |
| 둘 다 | `{"action":"storage_list"}` |
| composer | `{"action":"to_storage","storage":"studio","directory":"renders","path":"mix/take.wav"}` |
| reviewer | `{"action":"storage_files","storage":"studio","directory":"renders"}` |
| reviewer | `{"action":"from_storage","storage":"studio","directory":"renders","name":"take.wav","path":"review/take.wav"}` |

`directory`를 생략하면 공유 폴더의 최상위를 사용합니다. `name`에는 파일명 하나만
적으며 생략하면 `path`의 마지막 이름을 씁니다. `from_storage`는 평소 쓰기 절차를
거쳐 샌드박스의 기존 파일을 교체할 수 있습니다. 받을 때 `to_storage`가 반환한
`sha256`을 함께 보내면 내용이 일치할 때만 씁니다. 공유 폴더에는 같은 내용을 다시
보낼 수 있고, 내용이 다르면 새 이름을 써야 합니다. 공유 파일을 삭제하는 기능은 없습니다.
채팅의 도구 승인 모드가 Auto이면 `to_storage`를 실행하기 전에 승인을 요청합니다.
채팅 승인을 생략해도 서버는 등록된 권한을 확인합니다.

하위 폴더와 파일에도 같은 소유자와 쓰기 권한 조건을 적용합니다. 링크, 특수 파일,
`[peer_artifact].max_bytes`를 초과한 파일은 전송할 수 없습니다. 목록을 볼 때는 파일
본문을 열지 않습니다. 온라인 전용 파일을 열면 다운로드가 시작될 수 있으니 필요한
자료는 이 컴퓨터에 보관하세요. 전송 성공은 로컬 복사가 끝났다는 뜻입니다. 다른
기기와의 동기화와 충돌 처리는 호스트의 클라우드 앱이 맡습니다.

### 호스트와 파일 주고받기

서버 호스트에서 `masc keeper-files scout`를 실행하면 현재 워크스페이스에 Scout 전용 교환 폴더를 만들고 위치를 출력합니다. 워크스페이스는 `--base-path PATH`로 선택할 수도 있습니다. 서버를 실행하는 사용자 계정으로 Finder나 파일 관리자에서 이 폴더를 여세요.

```sh
exchange=$(masc keeper-files scout)
cp "./reference.png" "$exchange/to-keeper/"
```

Scout는 `keeper_artifact_transfer`에 `{"action":"host_list"}`를 보내 파일명을 확인합니다. 이어서 `{"action":"from_host","name":"reference.png","path":"references/reference.png"}`로 자기 샌드박스에 받습니다. 결과를 보낼 때는 `{"action":"to_host","path":"renders/result.png"}`를 사용합니다. 호스트는 `"$exchange/from-keeper/result.png"`를 원하는 위치에 복사할 수 있습니다. 같은 이름의 다른 결과가 있으면 새 이름을 지정하세요. 왕복 모두 기존 Keeper 파일 전송 크기 설정을 따릅니다.

Keeper마다 독립된 교환 폴더가 생깁니다. 호스트에 연결된 드라이브나 클라우드 동기화 폴더에도 파일 관리자로 선택한 파일을 복사할 수 있습니다.

#### 운영자 증거를 Keeper task 에 넘기기

운영자 세션은 Keeper 샌드박스에 직접 쓸 수 없고, Keeper 는 운영자 playground
(`<base-path>/.masc/playground/<operator>/evidence/`) 같은 호스트 경로를 읽을 수
없습니다. 위 교환 폴더가 이 전달의 정식 경로입니다. 호스트가 증거 파일을
`to-keeper/` 에 복사합니다:

```sh
exchange=$(masc keeper-files <keeper>)
cp "<base-path>/.masc/playground/<operator>/evidence/screen-1.png" "$exchange/to-keeper/"
```

Keeper 는 `{"action":"host_list"}` 로 도착을 확인하고
`{"action":"from_host","name":"screen-1.png","path":"evidence/operator/screen-1.png"}` 로
자기 샌드박스로 받습니다. `from_host` 의 선택 인자 `sha256` 에 파일 해시를 넣으면
바이트가 다를 때 복사가 실패합니다. 파일이 Keeper 샌드박스 루트 안에 생겼으므로
task 제출에서 `artifact:evidence/operator/screen-1.png` 로 인용하면 검증기가 다른
제출 artifact 와 똑같이 읽습니다.

## 샌드박스 프로필 선택

`sandbox_profile`은 Keeper가 파일을 다루고 명령을 실행하는 환경을 고릅니다.
어느 모델이 답할지는 따로 정합니다([어느 모델이 답하나](#어느-모델이-답하나)).

| 필요한 것 | 프로필 | 도구가 실행되는 곳 |
|---|---|---|
| 이미 운영 중인 신뢰할 수 있는 Linux 환경에서 대화·조사·가벼운 리뷰 | `remote_ssh` | 운영자가 관리하는 Linux 서버, VM 또는 컨테이너입니다. 엔드포인트 하나에 Unix 계정 하나를 씁니다. Keeper별로 계정 접근을 분리하려면 계정과 엔드포인트를 각각 만드세요. |
| 같은 도구 버전으로 빌드·테스트를 반복 | `docker` | Keeper마다 컨테이너가 하나 생깁니다. Linux Docker Engine에서는 호스트 커널을, macOS Docker Desktop에서는 Linux VM의 커널과 자원을 함께 씁니다. |
| 호스트가 신뢰하지 않는 코드 실행 등 Keeper마다 별도 커널이 필요한 작업 | `microvm` | MASC가 Keeper마다 게스트를 띄웁니다. Linux에서는 `nerdctl_kata`, 지원되는 Mac에서는 `apple_container`를 씁니다. 물리 호스트의 CPU·메모리·디스크는 함께 씁니다. |

MASC 서버가 있는 머신의 빌드 부하를 줄이려면 `remote_ssh`를 별도 빌드 서버에
연결하세요. 같은 머신에서 기존 게스트를 함께 쓰면 게스트를 여러 대 띄우는 비용을
줄일 수 있습니다. 명령은 여전히 그 머신의 자원을 쓰고, SSH 연결은 명령마다
새로 엽니다. Linux 클라우드 VM에서 Kata에 필요한 가상화를 쓸 수 없다면 커널을
공유해도 되는 작업에는 Docker를 쓰고, 별도 커널이 필요하면 운영자가 준비한
별도 Linux VM에 SSH로 연결하세요.

설정 방법은 [설치 가이드](INSTALL.ko.md#이미지와-linuxmicrovm의-경계)와
[SSH 엔드포인트 런북](operations/ssh-endpoints-runbook.md)을 참고하세요.
커널과 자원 공유 방식은 [Docker의 컨테이너·VM 비교](https://docs.docker.com/learn/content/what-is-a-container/#containers-versus-virtual-machines)와
[Docker Desktop VM 자원 설정](https://docs.docker.com/desktop/settings-and-maintenance/settings/#vm-resources)에 나와 있습니다.

## 샌드박스 용량과 배치 조합

프로필은 실행 방식과 격리 방식을 고르는 설정입니다. 고른다고 해서 게스트가
정상으로 떠 있다는 뜻은 아닙니다. 아래 숫자는 지금 구현된 기본값이고, 권장하는
Keeper 수가 아닙니다. 기본값은 `lib/config/env_config_sandbox.ml`과
`lib/runtime/exec_ssh_endpoint.ml`에 있고, 이 표와 코드가 다르면 코드가
맞습니다. Keeper 전체 수나 호스트 메모리 총량을 제한하는 기능은 아직 없습니다.

| 프로필 / backend | 실행 단위와 지금 제한 | 네트워크와 공유 범위 |
|---|---|---|
| `microvm` + `apple_container` | Keeper마다 게스트가 하나씩 계속 떠 있습니다. 기본은 4 vCPU, 2 GiB이고 `microvm_cpus`, `microvm_memory`로 Keeper마다 바꿀 수 있습니다. work·build 볼륨 기본값 256g/128g는 늘어날 수 있는 최대 크기이고, 지금 호스트에서 차지하는 용량이 아닙니다. | `none`, `inherit`, `policy`를 지원합니다. Keeper마다 VM이 따로 있고, `policy`의 네트워크와 허용 목록(allowlist)도 Keeper별로 씁니다. 방법은 [egress 정책 runbook](operations/egress-policy-runbook.md)에 있습니다. |
| `microvm` + `nerdctl_kata` | 같은 CPU·메모리 설정을 쓰는 Keeper별 게스트입니다. 작업 볼륨은 호스트 파일시스템의 용량을 씁니다. | `none`과 `inherit`를 지원합니다. |
| `microvm` + `microsandbox` | 백엔드에서 필수 격리 옵션을 적용할 수 없어 MASC가 부팅을 거부합니다. [microVM 런북](MICROVM-REMOTE-RUNBOOK.md#백엔드별-부팅과-작업-볼륨-계약) 참고 | `policy`는 거부합니다. |
| `docker` | Keeper마다 컨테이너가 하나씩 계속 떠 있습니다. 모든 컨테이너에 같은 기본 제한이 걸립니다(메모리 2 GiB, pids 128, nofile 245760, tmpfs 256m). Keeper TOML 필드가 아니라 workspace 공통 설정입니다. | `none`, `inherit`만 지원하고 `policy`는 거부합니다. 컨테이너는 Keeper마다 따로 있습니다. |
| `remote_ssh` | 운영자가 엔드포인트와 CPU·메모리 제한을 관리합니다. 엔드포인트 하나의 기본 동시 세션은 8개이고, 연결된 Keeper가 나눠 씁니다. | `inherit`를 쓰고 네트워크 정책은 엔드포인트에서 적용합니다. 같은 엔드포인트를 쓰는 Keeper는 Unix 계정, 커널, `/tmp`, `write_roots`를 공유합니다. Effect 상자는 다른 Keeper의 작업 디렉터리에 직접 접근하지 못하게 합니다. |

동시에 실행할 게스트와 컨테이너, MASC 서버에 필요한 메모리를 합산하세요.
SSH는 엔드포인트가 있는 호스트에서 용량을 따로 계산합니다. SSH 세션 한도는
동시 요청 수를, sparse 볼륨 상한은 디스크 용량을 뜻합니다. 프로필을 비교하려면
같은 작업을 실행하고 각 머신의 메모리 압박, swap 사용량, 도구 실행 시간을
확인하세요.

### Linux에서 Kata microVM으로 Keeper 실행

Linux에서는 `nerdctl_kata`를 명시합니다. MASC는 `nerdctl`과 실행 중인
containerd에서 `io.containerd.kata.v2` 런타임으로 게스트를 띄웁니다. nerdctl
이미지 저장소에 이미지를 준비하고 게스트 CPU에 맞는 릴리스 shim을 설치하세요.
방법은 [Linux 설치 절차](INSTALL.ko.md#이미지와-linuxmicrovm의-경계)와
[microVM 런북](MICROVM-REMOTE-RUNBOOK.md)에 있습니다.

```toml
# <base>/.masc/config/keepers/linux-worker.toml
[keeper]
activation_mode = "manual"
sandbox_profile = "microvm"
microvm_backend = "nerdctl_kata"
sandbox_image = "base"
network_mode = "none"
instructions = "지정된 파일을 살펴보고 근거를 보고한다."
```

네트워크가 필요한 작업에는 `network_mode = "inherit"`를 쓰세요.

### Keeper 한 명에 Apple microVM 한 대

sandbox 이미지 이름은 workspace의 허용 이미지 목록(admitted sandbox image
catalog)에 있어야 합니다.

```toml
# <base>/.masc/config/keepers/builder.toml
[keeper]
activation_mode = "autonomous"
sandbox_profile = "microvm"
microvm_backend = "apple_container"
sandbox_image = "ocaml"
network_mode = "inherit"
microvm_memory = "6g"
microvm_cpus = 4
instructions = "현재 변경을 빌드하고 검토하며 정확한 증거를 보고한다."
```

이 Keeper만 쓰는 GitHub 계정은 device code 방식으로 로그인합니다.

```sh
masc keeper-github login --keeper builder --base-path /srv/masc-workspace
```

특정 주소만 열고 싶으면 `network_mode`를 `"policy"`로 바꾸고, 실제 runtime TOML에
허용 목록을 적습니다.

```toml
[egress.keepers.builder]
allow = ["github.com", "api.github.com", "*.githubusercontent.com"]
```

호스트만 적으면 443 포트를 허용합니다. `*.githubusercontent.com` 같은 wildcard는
`githubusercontent.com` 자체를 포함하지 않습니다. `policy`를 지원하지 않는
backend는 `inherit`로 몰래 바꾸지 않고 요청을 거부합니다.

Apple container 게스트는 모든 요청을 게스트 agent 로 받습니다.
게스트의 첫 프로세스가 shim agent 이고,
agent 소켓의 호스트 쪽 끝은 `<base>/.masc/microvm/agent/` 아래에 있습니다.
Keeper TOML 에는 이것을 고르는 키가 없습니다. `nerdctl_kata` 게스트는
요청마다 shim 을 exec 로 하나씩 띄웁니다.

### Keeper 한 명에 Docker 컨테이너 하나

```toml
# <base>/.masc/config/keepers/reviewer.toml
[keeper]
activation_mode = "autonomous"
sandbox_profile = "docker"
sandbox_image = "ocaml"
network_mode = "inherit"
instructions = "현재 diff를 검토하고 정확한 증거를 보고한다."
```

이 Keeper는 턴이 바뀌어도 자기 컨테이너를 계속 씁니다. playground는 컨테이너에
마운트한 호스트 디렉터리입니다. 메모리·pids 제한은 workspace 공통 설정이라
`microvm_memory`와 `microvm_cpus`는 적용되지 않습니다.

### SSH endpoint 하나에 Keeper 셋 — 컨테이너 한 대도 가능

endpoint는 한 번만 선언합니다.

```toml
# <base>/.masc/config/runtime.toml
[exec.ssh.endpoints.team]
host = "builder.example.net"
user = "masc-exec"
port = 22
remote_root = "/srv/masc/playground"
connect_timeout_sec = 10
max_concurrent_sessions = 8
env_allowlist = ["LANG"]
private_home = false
```

Keeper마다 endpoint 아래에 자기만의 작업 디렉터리와 GitHub 설정을 둡니다.

```toml
# <base>/.masc/config/keepers/research-a.toml
[keeper]
activation_mode = "autonomous"
sandbox_profile = "remote_ssh"
remote_endpoint = "team"
network_mode = "inherit"
instructions = "배정된 작업을 조사하고 1차 출처를 인용한다."
```

```toml
# <base>/.masc/config/keepers/research-b.toml
[keeper]
activation_mode = "autonomous"
sandbox_profile = "remote_ssh"
remote_endpoint = "team"
network_mode = "inherit"
instructions = "배정된 변경을 검토하고 정확한 증거를 인용한다."
```

```toml
# <base>/.masc/config/keepers/research-c.toml
[keeper]
activation_mode = "autonomous"
sandbox_profile = "remote_ssh"
remote_endpoint = "team"
network_mode = "inherit"
instructions = "현재 조사 결과를 요약하고 출처 링크를 보존한다."
```

`max_concurrent_sessions = 8`은 Keeper마다 8개가 아니라, 셋이 함께 쓰는 전체
한도입니다. 작업 디렉터리와 GitHub 계정은 아래 명령으로 Keeper마다 따로 만들어
줍니다.

```sh
masc-exec-ssh-bootstrap \
  --base-path /srv/masc-workspace \
  --endpoint team \
  --shim /opt/masc/masc-exec-shim \
  --github-token-file research-a=/secure/tmp/research-a.token

masc-exec-ssh-bootstrap \
  --base-path /srv/masc-workspace \
  --endpoint team \
  --shim /opt/masc/masc-exec-shim \
  --github-token-file research-b=/secure/tmp/research-b.token

masc-exec-ssh-bootstrap \
  --base-path /srv/masc-workspace \
  --endpoint team \
  --shim /opt/masc/masc-exec-shim \
  --github-token-file research-c=/secure/tmp/research-c.token
```

endpoint는 운영자가 미리 만들어 둔 Linux 컨테이너 한 대여도 됩니다. 이 컴퓨터에
있어도 되고 다른 호스트에 있어도 됩니다. MASC는 그 컨테이너의 SSH 포트에 접속할
뿐, 컨테이너를 만들거나 다시 시작하거나 제한하지 않습니다. CPU·메모리·swap·pids
상한은 Docker나 쓰고 있는 컨테이너 런타임에서 직접 거세요. 계정을 같이 쓰므로
`private_home = false`는 그대로 둡니다.

세 Keeper는 디렉터리 jail과 GitHub 설정 디렉터리를 각자 갖지만, 커널과 Unix
계정은 함께 씁니다. 서로 믿을 수 있는 Keeper끼리 묶을 때 맞는 구성입니다. 다른
Keeper와 더 확실히 떼어 놓아야 하면 endpoint와 Unix 계정을 따로 선언하세요.

그래서 빌드를 하는 Keeper는 microVM으로 하나씩 떼어 놓고, 서로 믿을 수 있는
가벼운 Keeper는 공유 SSH 컨테이너에 두는 식으로 섞어 쓸 수도 있습니다. 이 배치는
운영자가 직접 고르는 설정입니다. 자동 배치나 Keeper별 cgroup 예산은 없습니다.

### 자격증명을 바꾸기 전에 샌드박스 오류를 구분하세요

Keeper Up과 대시보드의 프로필 적용은 SSH endpoint에 설정된 GitHub 로그인을
확인합니다. 이미 실행 중인 SSH Keeper는 GitHub에 장애가 있어도 SSH 작업 공간
점검을 통과하면 파일을 읽고 수정하거나 로컬 명령을 실행할 수 있습니다. GitHub를
쓰는 명령은 endpoint의 네트워크와 Keeper 자신의 자격증명을 사용합니다.

| 신호 | 뜻 | 먼저 할 일 |
|---|---|---|
| `sandbox_guest_unavailable` (`microvm_work_volume_probe_unverified`가 들어 있는 경우 포함) | 게스트를 띄우거나, 떠 있는 게스트를 이어받거나, 교체하는 단계가 실패했습니다. 명령을 게스트로 보내는 연결(transport)이 실패한 경우도 같습니다. GitHub가 토큰을 거부했다는 증거는 아직 없습니다. | 게스트와 transport부터 확인하세요. 다시 로그인하거나 `gh auth status`를 반복하면, 이미 문제가 있는 게스트에 요청만 더 쌓입니다. |
| `github_identity_snapshot_unavailable` | 이 Keeper의 GitHub 로그인 정보에서 문제가 생겼습니다. 로그인 정보를 갱신하거나, 스냅샷을 만들거나, revision을 검사하는 단계가 실패한 경우입니다. 게스트나 컨테이너를 띄우다가 로그인 정보가 올바르지 않아 멈춘 경우도 같습니다. | `masc keeper-github status`나 GitHub 탭에서 이 Keeper의 GitHub 계정을 확인하세요. |
| `remote_github_unreachable` | SSH Keeper를 올리는 중 GitHub API에 연결할 수 없어 로그인을 확인하지 못했습니다. | endpoint의 네트워크와 DNS부터 고친 뒤 인증을 다시 확인하세요. |
| `remote_github_identity_missing` | SSH Keeper를 올리는 중 endpoint에 설정된 로그인을 확인하지 못했습니다. | 로그인 정보를 다시 설정하기 전에 `masc keeper-github status`로 확인하세요. |

2026-10-28부터 29일까지 이어진 Apple 장애
[#46602](https://github.com/jeong-sik/masc/issues/46602)가 첫 번째 경우입니다.
멈춘 runtime과 API 서버의 전역 락 때문에 여러 게스트의 `exec`가 막혔는데, 예전
MASC 오류 메시지는 이를 GitHub 로그인 실패처럼 보여 줬습니다. transport와 네트워크
문제를 확인하는 방법은 [SSH endpoint runbook](operations/ssh-endpoints-runbook.md)과
[egress 정책 runbook](operations/egress-policy-runbook.md)에 있습니다.

## 어느 모델이 답하나

Keeper 는 자기 모델을 정하지 않고 **순서**를 하나 씁니다. 순서에는 부를 서비스와
모델이 차례로 적혀 있고, 앞의 것이 답하지 못하면 다음 것을 부릅니다. 따로 고르지
않은 Keeper 는 기본 순서를 씁니다.

대시보드의 **모델** 화면에서 Keeper 를 다른 순서로 옮기면 `runtime.toml` 에 이렇게
적힙니다.

```toml
[runtime.assignments]
reviewer = "careful"
```

계정을 연결하고 순서를 만드는 법과 왜 이 모델이 답했는지 보는 법은
[모델 안내서](guides/models.md)에 있습니다.

MCP 클라이언트는 운영자 Keeper 한 명의 줄을
`masc_keeper_runtime_assign(name="reviewer", runtime_id="careful")` 로 씁니다.
`runtime_id` 에는 순서의 이름을 적습니다. Admin 브라우저 세션이나, 주인이 Admin 이고
범위에 `use_tool`·`manage_operator_keeper`·`manage_own_keeper` 를 적은 PAT 로 됩니다.
범위가 `all` 인 PAT 는 거절됩니다. 없는 순서를 적으면 고를 수 있는 이름과 함께
거절되고, 아무것도 쓰지 않습니다. 사람의 Keeper 는 `masc_my_keeper_assign` 으로
정합니다.

키로 쓰는 계정은 `runtime.toml` 의 `[providers.<계정>.credentials]` 에 키가 있는 곳을 적어야
합니다. 적지 않으면 서버는 그 계정을 부르지 않고 순서의 다음 계정으로 넘어가며, 알림이 그
계정을 알려 줍니다. 안전하게 바꾸고 확인하는 차례는
[리뷰어 쿼터 복구](operations/reviewer-quota-recovery.md)에 있습니다.

### 순서에 칸을 하나만 두지 마세요

위에서 센 서버에서 8월 한 달 동안 턴 27,136개가 종료됐습니다. 21,365개는 끝났고
5,706개는 실패했습니다. 그중 5,405개의 운영자 판정이 `fail_open_next_runtime`
이었습니다 — 순서의 다음 칸으로 넘어가서 계속 갔다는 뜻입니다.

현재 영수증은 실행 전에 막힌 턴에 이 값을 쓰지 않습니다. `operator_action_required`
와 함께 이유를 둘 중 하나로 적습니다. 운영자가 할 일이 서로 다르기 때문입니다.
설정값이 거부되면 `config_invalid` 이고, 서비스가 요청을 거절하면
`authorization_refused` 입니다. 뒤쪽은 실제로는 주간·5시간 사용량 한도라서, 설정을
고치는 게 아니라 다른 계정이나 모델을 부르게 해야 합니다. 둘 다 다음 칸으로 넘어갔다고
주장하지 않습니다.

fallback이 관측되지 않은 최종 network/timeout 오류는 `retry_later`와
`transient_runtime_retry`를 기록합니다. 현재 턴은 끝났고 Keeper는 살아 있어 이후
keepalive 주기에 다시 시도할 수 있지만, 순서의 다른 칸을 불렀다고 주장하지 않습니다.

invalid request나 response parse failure처럼 fallback이 관측되지 않은 다른 최종 provider
오류도 `retry_later`를 씁니다. 사유는 `provider_runtime_error`로 유지해 transient network
recovery로 가장하지 않습니다.

영수증에 재시도 기록(`degraded_retry_applied`, `degraded_retry_deferred`)이 없는 최종
내부 오류와 accept 거절도 `retry_later`를 씁니다. 사유는 `internal_error`,
`accept_rejected` 그대로입니다. 현재 턴은 끝났고 Keeper는 살아 있어 이후 keepalive
주기에 다시 시도할 수 있습니다.

실패의 대부분은 버그가 아니었습니다. 가장 많았던 사유는 `config_error`,
`api_error_invalid_request`, `api_error_payment_required`,
`api_error_rate_limited` 입니다. 전부 칸이 하나뿐인 순서가 못 버티는 상황입니다.
한도가 떨어지고, 키가 만료되고, 서비스가 특정 요청 모양을 거절하면, Keeper 는
넘어가는 대신 멈춥니다.

이 서버와 비슷한 모양이라면 칸을 하나만 두는 것은 턴 다섯에 하나를 그냥 버리는
선택입니다. 숫자를 그대로 옮기지 말고 자기 서버에서 재 보세요.

### 결제 한도로 요청이 거절될 때

공급자가 HTTP 402와 함께 유효한 재시도 시각을 알려 주면 그 시각을 따릅니다.
재시도 시각이 없어도 첫 거절을 받으면 곧바로 다음 계정이나 칸으로 넘어갑니다. 해당 계정에
거절 기록이 유효한 동안 같은 계정을 다시 쓰는 Keeper는 대화 이력과 도구를 뺀
한 문장을 먼저 보냅니다. 이 요청도 402로 거절되면 본문을 조립하지 않고 넘어갑니다.
응답을 받으면 새로 생긴 대기 시각이 없는 한 같은 시도에서 바로 본문을 보냅니다.
짧은 호출에도 비용이 들 수 있습니다. 런타임 기록의 `smallest_request_sent`에서
재개 시각 없는 402는 `routing_reason: payment_refused`로, 대기 시각이 있는 한도
거절은 `routing_reason: provider_wait`로 확인합니다.

## 켜고, 끄고, 지켜보기

```text
masc_keeper_up(name="reviewer")
masc_keeper_status(name="reviewer")
masc_keeper_down(name="reviewer")
```

`activation_mode = "autonomous"` 또는 `"on_demand"` 면 서버와 같이 뜨니까, 이 명령들은 평소 부팅용이 아니라
중간에 마음을 바꿀 때 씁니다.

상태는 축이 **두 개**이고, 둘이 같이 보이는 건 정상입니다.

- **health** 는 하트비트와 준비 검사가 괜찮은지 답합니다.
- **lifecycle** 은 Keeper 프로세스가 살아 있는지 답합니다.

그래서 `running` 이면서 `stale` 일 수 있습니다. 프로세스는 살아 있고 하트비트가
늦다는 뜻이고, 죽은 프로세스와는 다른 문제입니다.

여럿을 한눈에 보기엔 터미널 UI 가 가장 빠릅니다. 그룹별 플릿 명단과 5-탭 상세는
**4 키퍼(Keepers)** 화면, 실시간 이벤트와 시스템 로그는 **6 인프라 → 활동·로그**
화면에서 볼 수 있습니다. [`docs/TUI-GUIDE.md`](TUI-GUIDE.md) 를 보세요.

## 하루가 도는 방식

작업은 `todo` → `claimed` → `in_progress` → `awaiting_verification` 을 거쳐
`done` 이나 `cancelled` 로 끝납니다. 검증에서 반려되면 `in_progress` 로 돌아갑니다.

1. 누군가 작업을 만듭니다. MCP 클라이언트나 Keeper 가 `masc_add_task` 로 만들거나,
   내가 TUI 대화에서 Keeper 에게 생성을 요청합니다.
2. Keeper 가 그 작업을 집어 들고 턴을 돌기 시작합니다.
3. 파일 수정, 명령 실행, 보드 글로 결과가 쌓입니다.
4. 끝났는지는 검증이 판정합니다. 위 런타임에서는 일한 Keeper 가 아니라 **다른
   주체**가 했습니다. 보드 글을 가장 많이 쓴 둘이 `system` 과 `verifier_exact`
   였습니다.

보드가 이걸 다 보여줍니다. 그 런타임에는 글 2,670개와 댓글 1,639개가 쌓였고,
대부분이 기계가 쓴 것입니다. 이건 예상된 모습이고, 보드에 하나의 피드 대신
하위 보드와 검색이 있는 이유이기도 합니다.

## Gate

도구 호출이 사람 승인을 기다릴지는 **세 층**이 정합니다. 넓은 쪽에서 좁은 쪽으로
확인하고, 승인을 안 물어보는 이유는 이 중 아무 층이나 될 수 있습니다.

| 층 | 어디 있나 | 적용 범위 |
|---|---|---|
| 모드 | `gate/mode.json` | 런타임 전체 |
| Keeper 항목 | Keeper TOML 의 `always_allow` | Keeper 하나 |
| 상시 규칙 | `gate/always-allowed.json` | Keeper 하나 · 도구 하나 · 요청 모양 하나 |

상시 규칙은 자기가 어느 승인에서 나왔는지 기록합니다. 그래서 뜬금없어 보이는
규칙도 누가 언제 허용했는지까지 거슬러 갈 수 있습니다.

Gate 는 승인 절차입니다. 샌드박스도 아니고 자격증명 경계도 아닙니다.
`local` 프로파일은 내 컴퓨터에서 내 권한으로 그대로 돕니다.

### 나를 기다리는 일이 생길 때

Keeper의 질문, 승인을 기다리는 도구 호출이나 Gate 요청, 최종 확인이 필요한 Goal은
대기가 시작될 때 알려 줍니다. Auto Judge가 맡은 Gate 요청은 판정자가 사람에게
넘기거나 멈췄을 때만 알립니다.

| 알리는 곳 | 필요한 것 |
|---|---|
| 서버 호스트의 데스크톱(운영자 본인 Keeper) | 서버 `PATH`에 `terminal-notifier`가 있는 macOS 또는 `osascript`. 대시보드를 열어 둘 필요는 없습니다. |
| 대시보드 알림(브라우저 알림 허용 시 브라우저 알림 포함) | 열려 있는 대시보드 |

알림을 누르면 **Work → Inbox**의 해당 항목으로 열립니다. 답하거나 결정하면 데스크톱
알림은 사라지고 대시보드 알림은 읽음으로 바뀝니다. `osascript`가 띄운 알림은 클릭을
받지 않고 직접 닫을 때까지 남으며, 서버가 멈출 때 보류 중이던 도구 호출 알림도
같습니다. 서버를 시작할 때나 대시보드를 열 때 이미 기다리고 있던 항목은 Inbox에
있으며 다시 알리지 않습니다.

## 위임 후보 비교

후보 이름은 `masc_keeper_list`로 찾습니다. `total`, `limit`, `truncated`로
목록 범위를 확인하세요. `detailed=true`는 각 후보의 상세 정보를 보여 줍니다.
이름을 알고 있다면
`masc_keeper_delegate_targets` 한 번으로 1명에서 16명까지 비교할 수 있습니다.
같은 이름을 두 번 넣지 마세요.

```json
{"names":["reviewer","writer"],"include_roster":true}
```

`targets`는 요청 순서대로 각 후보의 현재 턴과 대기열을 보여 줍니다.
`include_roster`를 켜면 등록된 운영자 Keeper의 `roster`에 상태, 단계, 건강 상태,
일시 정지 여부와 `runtime_path_rest`가 함께 옵니다. 실행 경로가 `resting`이면
`release_at`에서 재개 시각을 확인합니다. 대기열과 상태는 따로 읽습니다.
조회만으로 작업이 배정되지는 않습니다.

개인 Keeper이거나 등록·설정·실행 경로를 확인할 수 없으면 `roster`는
`null`입니다. 대기열 조회 자체가 실패하면 `name`과 `unavailable`만 옵니다.
대기열과 현재 턴만 필요하면 옵션을 생략하세요. 최근 턴이나 실패 원인이
필요할 때만 `masc_keeper_list`에 `name`을 지정해 상세 정보를 읽습니다.
맡길 일은 선택한 한 명에게 `masc_keeper_delegate`로 보내고,
처음 지목한 대상과 작업 ID로 처리 결과를 확인하세요.

## 직접 요청을 보낸 사람 구분하기

MASC는 직접 요청을 받은 모델에 원래 요청 ID와 발신 출처도 알려 줍니다. 등록된
Keeper가 보낸 요청과 발신자가 확인되지 않은 `local_request`를 구분합니다. 로컬
요청이라는 표시는 운영자 인증을 뜻하지 않습니다. MCP 클라이언트처럼 Keeper 턴이
아닌 세션이 도구로 보낸 요청은 `agent_session`이고, 그 세션이 밝힌 이름이 붙습니다.
MASC는 그 이름을 확인하지 않습니다. 채팅 기록에도 운영자가 아니라 에이전트 세션으로
남습니다. 도구를 사용하거나 호스트의 재개
문구를 받아도 이 출처는 원래 요청에만 해당합니다. 출처만으로 운영자 권한이나 Task
소유권이 생기지는 않습니다.

## 턴에서 Board 댓글·반응 확인하기

Keeper의 턴을 열고 **입력과 실행**을 선택합니다. **같은 턴의 Board 댓글·반응**에서
작성한 댓글, 부모 댓글, 반응 대상 글이나 댓글을 원본으로 엽니다. 반응 추가와 제거도
구분합니다. 최근 목록 밖의 실행은 해당 턴의 실행 ID로 읽습니다. 같은 턴 안에서
끝난 Skill의 하위 실행도 포함합니다. 턴이 끝난 뒤 완료된 비동기 작업을 이미 끝난
턴의 행동으로 덧붙이지는 않습니다.

도구 기록 조회에는 기존 Admin 권한이 필요하며, 원본 Board의 읽기 권한도 그대로
적용됩니다. 여러 입력을 받은 턴의 동작이 어느 입력 때문인지는 확정하지 않습니다.
기록이 없으면 댓글·반응 여부와 무응답 이유를 알 수 없습니다. 이 증거가 추가되기 전의
기록도 미확인으로 남습니다.

## 턴별 프롬프트 캡처와 차이 비교하기

구 `/last-prompt` 엔드포인트는 제거되었고, 턴 단위로 저장된 프롬프트 이력은 Admin
권한(`CanAdmin`)이 필요한 세 경로로 조회합니다.

- `GET /api/v1/keepers/<name>/prompt-captures?limit=...` — 최신순 캡처 턴 목록
- `GET /api/v1/keepers/<name>/prompt-capture?turn_ref=<ref>` — 특정 턴의 전체
  프롬프트 블록과 조립 결과
- `GET /api/v1/keepers/<name>/prompt-diff?from=<ref>&to=<ref>` — 두 턴 사이의
  블록 단위·줄 단위 차이

TUI에서는 **Keepers → 트레이스(Trace) → 컨텍스트(Context) → Prompt Blocks**에서
`<` / `>`로 턴을 오가고, `Space`로 4가지 보기(블록 본문 · 블록 diff · 시스템
프롬프트 · 조립 결과)를 전환하며, `w`로 턴 비교 모드(`Block Diff`)에 들어가 기준
턴을 바꿀 수 있습니다. 프롬프트 캡처는 직렬화된 조립 프롬프트 스냅샷이며, 프로바이더가
수락한 전체 요청 패킷과 동일하지는 않습니다.

## Slack이나 Discord에서 Keeper 쓰기

[Slack 설치와 게스트 안내](guides/slack-keeper-app.ko.md)를 따라 Slack 앱 하나를
Keeper 하나에 연결하고 소유자를 등록하세요. 미사용 초대 코드와 활성 게스트 권한은
서로 다른 항목입니다. 사용 전에는 코드를 철회하고, 사용 뒤에는 권한을 해지합니다.
Discord는 [서버·채널 연결 설정](CONNECTOR-CONFIG-SCHEMA.md#discord-in-process-gateway)을
확인하세요.

| 작업 | Slack | Discord |
|---|---|---|
| 운영자 Keeper의 지원 질문에 답하기 | 등록된 소유자가 버튼이나 드롭다운을 씁니다. 복수 선택은 **답 보내기**로 확정합니다. | 요청한 사람이 버튼, 더 보기 메뉴, 선택 목록, 텍스트 모달을 씁니다. |
| 작업 승인하기 | 운영자 Keeper만 등록된 소유자의 DM에서 물을 수 있습니다. 대시보드와 TUI에서도 승인합니다. | 대시보드나 TUI에서 검토합니다. |
| 값 비교하기 | 표와 차트를 요청하세요. Slack은 네이티브 표와 그래프를 표시할 수 있습니다. | 정렬된 행, 값 텍스트가 포함된 차트 이미지, 또는 큰 표의 경우 텍스트 파일로 답할 수 있습니다. |
| 긴 스레드 확인하기 | 커넥터 타임라인에서 **기록**을 열고 메시지의 **원문 전체 보기**를 고릅니다. | 같은 조작을 씁니다. 없는 기록은 사용할 수 없음으로 남습니다. |

일반 채널 구성원도 질문·선택지·답변을 볼 수 있습니다. 비공개 결정은 비공개 대화에서
하세요. 전달이 완전하지 않으면 원래 메시지를 확인하세요. 동작이 실제로 반영된 뒤에
타임아웃이 날 수 있습니다. Keeper에게 다시 해 달라고 하기 전에
[전달 상태 확인](CONNECTOR-CONFIG-SCHEMA.md#delivery-status-and-the-connector-timeline)을
먼저 보세요.

## Discord에서 이번 질문에 쓸 모델 고르기

평소처럼 봇을 멘션하고 질문하면 바로 시작합니다. 모델을 고르고 싶을 때만 다음 순서로 보내세요.
아래의 `@봇`은 Discord에서 실제 봇을 선택하라는 뜻입니다.

1. Keeper에 연결한 채널에서 `@봇 /모델 달은 왜 한쪽만 보일까?`라고 보냅니다.
   봇이 그 채널에서 쓸 수 있는 모델을 번호와 함께 보여 줍니다. 이때는 아직 모델을 호출하지 않습니다.
2. 봇이 보낸 **목록에 답장**을 누릅니다. 예를 들어 원하는 모델이 2번이면
   `@봇 /선택 2`를 보냅니다. 기본 순서를 쓰려면 `@봇 /선택 1`, 그만두려면 `@봇 /선택 취소`를 보냅니다.
   모델이 하나면 1번으로 질문을 보낼 수 있습니다.
3. 먼저 `@봇 /모델`만 보냈다면 답장에 질문도 적습니다.
   예를 들어 `@봇 /선택 1 달은 왜 한쪽만 보일까?`라고 보낼 수 있습니다.

목록은 처음 요청한 사람만 같은 대화에서 15분 안에 한 번 쓸 수 있습니다.
새 목록을 열거나 연결이 바뀌거나 서버가 다시 시작되면 새로 고르세요.
텍스트 질문만 지원합니다. 그림이나 파일을 첨부할 때는 일반 멘션을 쓰세요.

선택한 모델을 이 Keeper가 이번 질문에서 먼저 시도합니다. 한도나 도구 제한에 따라
다른 모델이 답할 수 있습니다. 다음 질문과 다른 담당 Keeper의 모델은 그대로입니다.
질문을 보내면 모델 비용이 들 수 있으며, 연결한 도구의 외부 전송과 자동 제출 설정이 적용됩니다.
**설정 → 메신저 · 웹훅 → Discord → 이번 질문에 쓸 모델 고르기**에서 실제 전송 없이 답장을 연습할 수 있습니다.

## Lane Add-on을 연결한 Keeper의 턴

연결된 패키지는 해당 Keeper에게 허용된 도구와 읽기 전용 Skill을 제공할 수 있다.
예를 들어 `msx-observe`를 불러오고 `masc_msx_screen`을 호출하면 그 턴의 도구 응답으로
MSX 화면 PNG와 프레임 번호를 받는다. 출력을 구독하면 새 관측의 참조가 턴에 들어오고
Keeper는 `masc_lane_updates`로 원본 관측을 읽는다.
[설치 전후와 턴 입력 예시](guides/web-lane-addons.md#keeper-컨텍스트는-어떻게-달라지나)

라디오 진행자와 검수자는 [방송 원고 검수 절차](../addons/radio/README.ko.md#방송-제작자를-위한-원고-검수)에서
수정 요청, 재동의, 재검수와 실제 송출 확인 방법을 볼 수 있습니다.

## 뭔가 잘못됐을 때

| 보이는 것 | 대개 이런 뜻입니다 |
|---|---|
| 배경 실행에서 `request_id`를 받았는데 결과가 오지 않는다 | 서버 로그에서 그 요청 ID를 찾으세요. `is still open`이 있는 줄에 무엇이 실패했는지 적혀 있고, 서버는 정기 점검 때마다 다시 시도합니다. 재실행 전에 명령이 바꿀 수 있는 파일이나 서비스의 상태부터 확인하세요. |
| 명단에 Keeper 가 없다 | TOML 로드가 실패했습니다. `instructions` 가 비었거나 모르는 키가 있으면 막고 멈춥니다 |
| 멘션이 안 닿는다 | `mention_targets` 한 칸에 구분자가 들어간 문자열이 통째로 있습니다 |
| 같은 사유 코드로 턴이 몰아서 실패한다 | 서비스 쪽 상태입니다 — 한도, 키, 요청 제한. **모델** 화면에서 그 순서의 계정들을 보세요 |
| `running` 인데 `stale` 이다 | 프로세스는 살아 있고 하트비트가 늦은 겁니다. 죽은 게 아닙니다 |
| TUI 에서 `0` 대신 `—` 나 실패·로딩 상태가 보인다 | 조회가 아직 끝나지 않았거나 실패한 상태입니다(`Observed.t`는 `0`을 지어내지 않습니다). `I`로 장애 이력 서랍을 확인하고 `r`로 새로고침하세요 |
| 고쳤는데 전부 옛날 값으로 보인다 | 경로가 둘입니다. 로그인한 `/health` 의 `effective_base_path` 와 `effective_masc_root` 를 확인하세요 |

`the receipt was not written`과 `cannot verify the background run's Keeper`가 함께
남았다면 서버가 영수증을 저장하려 할 때 원래 Keeper의 등록 정보를 확인할 수 없었습니다.
결과는 저장돼 있습니다. 등록 정보를 다시 읽을 수 있게 되면 영수증이 도착하고, 기다리던
대화는 그때까지 기다립니다.

영수증의 `not_started`는 서버가 명령을 실행한 적이 없다는 뜻입니다. `unfinished`는
서버가 실행을 끝까지 지켜보지 못했다는 뜻이라, 명령이 파일이나 서비스를 바꿨을 수 있습니다.

`wake deferred`나 `wake held by shutdown`이 남았다면 서버가 결과를 저장했습니다.
서버는 수신이 다시 가능해지면 읽지 않은 결과의 알림을 다시 시도합니다.
대시보드에서 영구 삭제한 뒤 같은 이름으로 만든 Keeper에는 이전 실행의 결과가 전달되지 않습니다.

`.masc/config/` 밖의 파일은 입력이 아닙니다. Keeper 스냅샷, 작업 저장소, 보드 로그,
영수증, 승인 기록은 서버가 씁니다. 손으로 고치면 아무도 서로 동의하지 않는 상태가
됩니다.

## 목적에 맞는 기억 회수

Keeper의 도구 목록에 `keeper_memory_select`가 있으면 `purpose`에
“현재 E17 production에 적용되는 승인 절차는?”처럼 질문이나 판단 목적을
전달합니다. 현재 일반 기억과 파일에 근거한 기억을 계보와 함께 평가합니다.
`keeper_memory_search`는 과거 기록을 명시적으로 찾는 경우를 포함한 텍스트
검색 도구로 유지됩니다.

개인 기억 안내는 정책이 허용하고 선택 도구가 직접 제공되거나, 제공된 탐색
도구와 활성 로더를 통해 불러올 수 있을 때 목적에 따른 선택을 안내합니다.
안내를 만드는 것만으로 선택을 호출하거나 저장된 문장을 주입하지는 않습니다.
그 외에는 실제 제공된 도구에 따라 기존 검색, 아티팩트 읽기 또는 회수 불가
안내를 유지합니다.

선택에는 `typesafeai.workspace_memory_selection_enabled`, 활성 TypeSafe 레인과
사용 가능한 목적지가 필요하며 Keeper 제외 설정도 적용됩니다. 결과는
`current_decision`과 `comparison`으로 구분됩니다. 비교용 기억은 원래 사건과
환경에 속하며 현재 사건의 상태를 입증하지 않습니다. 반환에는 현재 문장과
출처 식별자 또는 개수가 들어가고, 전체 과거 근거는 비공개 평가 기록에 남습니다.

변경됐거나 확인하지 못한 근거는 미해결로 남습니다. 선택 결과가 비어 있다고
관련 정책이 없다는 뜻은 아닙니다. 선택적인 양의 정수 `limit`은 평가 뒤에
적용되며 잘린 결과 수를 별도로 알립니다. 도구 호출은 해당 요청을 위해 기억을
회수하며 자동 프롬프트 주입을 켜지는 않습니다.

### 기억을 엽서로 그리기

**Keepers → Memory**에서 현재 기억이나 Discord 개인 기억을 골라 엽서를 여세요. **엽서 그리기**를 누르면 선택한 기억의 문장이 그림을 그리는 모델에 전달됩니다. 그림에는 Keeper의 Candle 외형과 현재 착용한 장비가 반영됩니다. 그림을 읽는 모델에는 초상화도 함께 전달할 수 있습니다. 개인 Keeper는 주인의 계정으로 HTTP 모델을 부르며, 그 모델이 그림을 그릴 수 있어야 합니다.

마음에 드는 그림에서 **이 판본 보관**을 누르면 다음에 그 기억을 열 때 같은 그림이 나옵니다. **다시 그리기**는 새 판본을 추가합니다. TUI의 개인 기억 목록에서는 기억을 선택한 뒤 `o`를 눌러 브라우저에서 엽서를 열 수 있습니다. 해당 Keeper의 개인 기억을 볼 수 있는 계정으로 브라우저에 로그인하세요.

Dashboard나 TUI 의상실에서 **예배당**이나 **일식**을 열면, 이미지 모델이 그 Keeper의 현재 일반 기억에서 한 가지 세부를 골라 방문 시각에 어울리는 장면으로 그립니다. 다시 열 때마다 새로 그리고, 열어 둔 동안에는 매시 00·15·30·45분에 다음 그림을 그립니다. 그릴 기억이 아직 없거나 Keeper가 사용할 이미지 생성 모델이 없으면 의상실에 그 이유가 표시됩니다.

## 샌드박스 파일을 대화로 보내기

Keeper가 샌드박스에서 만든 파일을 Slack이나 Discord로 보낼 때는 두 번 부릅니다.
먼저 `keeper_artifact_transfer`에 `{"action":"attach","path":"reports/summary.pdf"}`를
보냅니다. 그 파일이 Keeper의 첨부가 되고 `attachment_id`가 돌아옵니다. 그 id를
`keeper_surface_post`의 `attachment_ids`에 넣습니다. `name`을 주면 받는 사람이
보는 파일 이름이 바뀝니다. 서버가 읽지 못하는 형식(압축 파일 등)은 내려받기 파일로
보냅니다. HTML이나 SVG 마크업으로 시작하는 파일은 거절하므로 SVG 는 먼저 비트맵
이미지로 바꿉니다. 기본 샌드박스 이미지에는 이럴 때 쓰는 `convert` 가 있습니다
(`convert icon.svg icon.png`). 이 첨부는 만든
Keeper만 보낼 수 있습니다. 아직 보내지 않은 첨부는 Keeper마다 정해진 임시 용량을
나눠 쓰고, 넘치면 오래된 것부터 지워지므로 보내기 직전에 첨부합니다.

Slack과 Discord에서는 선택한 응답에서 생성한 적격 미디어가 최종 답에 함께
붙을 수 있습니다. `keeper_voice_clip`은 호스트에서 재생하지 않고 첨부 파일을
만듭니다. `keeper_surface_post`로 끝나는 턴은 답이 없으므로, 그 글의
`attachment_ids`에 파일을 넣어야 합니다. 화면 캡처, 샌드박스 파일, 사람이 보낸
파일은 `keeper_surface_post`로 보낼 때만 나갑니다. 첨부 ID를 보관하고 실제로
공유하려는 목적지만 지정하세요. [Slack](../skills/slack-keeper/SKILL.md)과
[Discord](../skills/discord-keeper/SKILL.md) 예시를 참고하세요.

## 보고서를 아티팩트로 게시하기

대화 밖에서 다시 열어볼 보고서는 Keeper에게 아티팩트로 게시해 달라고
요청하세요. `keeper_artifact_publish`에 `title`, `summary`, `format`
(`markdown` 또는 `html`), 전체 `content`를 전달합니다. `task_id`와
`goal_id`를 함께 전달하면 해당 작업으로 연결됩니다. 작성자는 실행 중인
Keeper의 이름으로 기록됩니다.

웹 대시보드의 **Work → Artifacts**에서 목록을 검색하고 문서를 열 수 있습니다
(TUI v2.6에서는 **3 지식 → 위키·산출물**에서 `Space`로 전환해 산출물 메타데이터를
확인하고 `y`로 SHA-256 해시를 복사할 수 있으며, HTML 미리보기와 다운로드는
웹 대시보드/API에서 제공합니다).
문서는 화면 전체를 채워 열립니다. **목록으로** 버튼으로 돌아갈 수 있고,
**보고서 정보**를 펼치면 작성자와 연결된 작업을 확인할 수 있습니다.
미리보기, 원본 보기, 버전 선택, 링크 복사, 다운로드를 제공합니다.
HTML 다운로드는 미리보기와 같은 문서(기본 스타일과 합성한 차트 포함)를 받고,
본문 복사는 저장된 원본을 그대로 복사합니다.
HTML에는 인라인 JavaScript와 CSS를 넣을 수 있습니다. 미리보기에서는
외부 스크립트 로딩과 fetch가 차단됩니다.

수정할 때는 문서 `id`와 최신 `expected_revision`을 교체할 내용과 함께
전달하세요. 오래된 버전으로 수정하면 거절됩니다. 이전 버전은 버전 링크로
계속 읽을 수 있습니다. 기존 파일은 Keeper나 인증된 운영자가 그 내용을
명시적으로 게시한 뒤 목록에 나타납니다.

[아티팩트 설계와 HTTP 규칙](design/report-artifacts.md)을 참고하세요.

## 이 숫자들의 출처

여기 적힌 수치는 전부 2026-08-25 에 **운영 중인 런타임 한 대**에서 읽은 것입니다.
Keeper 11개, `.masc` 하나. 그 런타임을 설명할 뿐이고 다른 환경을 보장하지 않습니다.
턴 수치는 `.masc/keepers/*/execution-receipts/`, 항목 수치는
`.masc/config/keepers/*.toml`, 보드 수치는 보드 JSONL 파일에서 셌습니다. 목표치로
삼기 전에 자기 경로에서 다시 세 보세요.

## 같이 볼 문서

| 문서 | 용도 |
|---|---|
| [`docs/KEEPER-IDENTITY-MANUAL.ko.md`](KEEPER-IDENTITY-MANUAL.ko.md) | Jira·Notion 같은 업무 서비스를 Keeper 에 붙이기 |
| [`docs/KEEPER-FILE-MODEL.md`](KEEPER-FILE-MODEL.md) | Keeper TOML 항목 규칙 전체 |
| [`docs/TUI-GUIDE.md`](TUI-GUIDE.md) | 터미널 UI 화면과 키 |
| [`docs/ENV-CONTRACT.md`](ENV-CONTRACT.md) | 런타임이 읽는 환경 변수 |
| [`docs/guides/sign-in.ko.md`](guides/sign-in.ko.md) | 대시보드·TUI·MCP 클라이언트 로그인과 Admin 요청 |
| [`README.ko.md`](../README.ko.md) | 설치, MCP 클라이언트 설정, 대시보드 |

`activation_mode`는 Keeper 실행 방식의 단일 설정입니다. `manual`은 owner를
자동 복구하지 않지만 명시적 요청이 들어오면 실행할 수 있습니다. `on_demand`는
시작 시 owner를 복구하고 요청을 기다립니다. `autonomous`는 여기에 주기 자율
턴을 허용합니다. 직접 메시지, 승인 후속 작업, 실행 시각이 된 예약은 모든 모드에서
요청 작업으로 처리하며, 운영자 일시정지와 shutdown 상태가 실행보다 우선합니다.
전역 `autonomous.enabled`는 자동 시작과 자발적 작업을 제어합니다.
주기 설정은 `runtime.toml`의 `heartbeat.interval_sec`이고, 저장하면 바로 적용됩니다. 기상 힌트만으로 작업을
생성하거나 다음 주기 실행 시각을 다시 미루지 않습니다. 실행 시각이 된 예약을 받은 턴이
끝까지 돌고 받은 입력을 모두 처리하면, 다음 주기 턴은 그 턴에서 한 주기 뒤에 옵니다.
그래서 자기 반복 예약이 주기보다 짧고 그 턴들이 끝까지 돌면, 주기 턴이 따로 오지 않습니다.
실패하거나 체크포인트로 멈춘 턴, 처리하지 못한 입력이 남은 묶음은 다음 주기 실행 시각을
그대로 둡니다.

## Keeper가 바쁠 때의 예약 작업

실행 시각이 된 Keeper 예약은 실행 중인 턴이 끝날 때까지 큐에서 기다리고,
다음 턴이 받아 갑니다.

Dashboard의 **Work → 예약**에서 Keeper를 고른 뒤 예정 목록이나
보존된 원장을 볼 수 있습니다. 예약 상세에는 저장된 프롬프트, 다음 예정 시각,
최근 결과와 최근 실패 사유가 표시됩니다. 최초 등록과 마지막 수정 시각은 원장 기록을
사용합니다. 예전 예약의 최초 등록 시각이 확인되지 않으면 기록된 요청 시각을 표시합니다.
**실패만**으로 조회하면 이전 설정에 연결된 실패도 함께 확인할 수 있습니다.
전달 성공·실패는 선택 범위의 보존된 회차를 세고, 턴 결과 집계는 현재 페이지의
예약별 최근 회차에서 확인한 값을 보여줍니다.

목록의 **새 예약**에서 대상 Keeper, 프롬프트, 예정 시각과 반복 규칙을 선택합니다.
활성 예약 상세의 **수정**에서 실행 내용과 시각을 변경하고, **예약 취소**에서 앞으로의
실행을 중단할 수 있습니다. 관리자라면 **전체 이력**에서 종료된 예약을 골라
**실행 기록 삭제**를 선택하거나, 목록 상단의 **완료된 예약 정리**로
워크스페이스의 끝난 예약을 정리할 수 있습니다.

TUI의 **작업 → 일정**에서 **w**를 누르면 선택한 행의 Keeper로 범위를 좁히거나
필터를 해제합니다. **v**로 예정 목록과 원장을 전환합니다. 목록의 시작이나 끝에서
**PgUp** 또는 **PgDn**을 누르면 다른 쪽을 읽습니다. **n**으로 추가하고 **Enter**로
선택한 예약의 회차 원장을 엽니다. 두 화면 모두 시각에 날짜와 UTC 오프셋을 표시합니다.

예약 지연을 조사할 때는 GraphQL에 그 예약 하나를 물어봅니다.
`scheduledAutomation(scheduleId: "<id>")`의 답에서 다음을 구분합니다.

- `lastWake.dispatchReceipt`는 전달 당시의 접수 기록입니다. enqueue나 그 안의
  `awaiting_ack`만으로 현재 소비 여부를 판단할 수 없습니다.
  `masc_schedule_get`은 같은 기록을 `last_wake.dispatch_receipt`로 돌려줍니다.
  그 옆의 `last_wake.current_consumption`은 반응 원장을 지금 읽은 값입니다.
  `lastWake.keeperReactionEvidence.status`와 같은 값이고, GraphQL은 대문자로 적습니다.
- `keeperQueueEvidence`는 현재 대기·소비 관측을 schedule instance,
  해당 실행의 예정 시각과 payload digest에 결속합니다.
- `lastWake.keeperReactionEvidence`는 턴 시작·종료와 큐 ACK를 구분합니다.
- `runnerHold.reason.previousOccurrenceUnconsumed`는 이전 wake가 아직
  소비되지 않았다는 뜻입니다. 반복 예약의 다음 실행을 중복 생성하지 않고
  보류합니다.
- `runnerHold.reason`의 타입이 `ScheduleHoldTargetNotStarted`이면, runner가
  마지막으로 물었을 때 이 예약의 Lane 동작이 시작하지 않았다는 뜻입니다. runner는
  틱마다 묻습니다. 그때 무엇을 기다렸는지는 `wait`에 있습니다. 값은
  `TARGET_UNREAD`, `NO_WORKER`, `IN_QUEUE`입니다
  ([예약한 동작](guides/lane-world-actions.md#scheduled-actions)).

정상 heartbeat나 runner만으로 특정 입력의 진행을 증명할 수 없습니다. 그 입력의
진입부터 종단 영수증까지 확인하세요. 다음 시각을 정상처럼 보이게 만들려고 큐를
비우거나 ACK를 만들어 넣지 않습니다.

## Goal 일시정지와 재개

[Goal 상태 제어](guides/GOAL-LIFECYCLE.md)에서 Pause/Resume과 Block/Unblock을
설명합니다. Goal 진행과 새 검증 작업의 진입을 중단하며, 연결된 Task와 다른
Keeper 턴은 각자의 상태에 따라 계속 진행됩니다.
