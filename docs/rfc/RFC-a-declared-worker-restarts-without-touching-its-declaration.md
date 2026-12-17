---
rfc: "a-declared-worker-restarts-without-touching-its-declaration"
title: "선언된 워커 다시 시작: 선언 파일은 그대로 두고, 점검이 워커를 내렸다 올린다"
status: Draft
created: 2026-12-16
updated: 2026-12-16
author: claude
related: []
---

# RFC: 선언된 워커 다시 시작

- 상태: Draft. 결정은 §8 에 있다. 운영자는 2026-12-16 에 방향("추상화 된 렉")과 D4(지금 적용할 수 없는 요청은 대기한다)를 정했다. 나머지는 권하는 쪽으로 진행한다.
- 좌표는 `파일:줄` 이다. 모두 main `b95e05ba82d` 기준이다. §9 에 읽은 범위를 적었다.
- 이 RFC 가 다루는 것은 서버 연산 하나와 대시보드 버튼 하나다. 랙 화면의 다른 부분은 건드리지 않는다.

## 0. 요약

선언된 워커 하나만 다시 시작하는 길이 지금은 없다. 운영자가 쓸 수 있는 길은 둘이고 둘 다 맞지 않는다.

- Detach 는 선언 파일을 지운다. 지운 파일은 운영자가 다시 써야 한다.
- 선언의 `enabled` 를 `false` 로 저장하고 내려간 것을 본 뒤 `true` 로 되돌리는 길은 두 번의 저장이다. 그 사이에 브라우저를 닫으면 선언은 꺼진 채로 남는다.

새 연산 `Restart` 는 워커 항목에 요청 시각을 적고 설정 점검을 깨운다. 점검은 요청이 적힌 워커를 설정이 바뀐 워커와 같은 길로 내리고, 다음 점검이 선언대로 새로 붙인다. 지금 적용할 수 없으면 워커는 그대로 돌고 요청은 대기한다. 막힌 원인이 풀리면 그때의 점검이 적용한다. 요청은 선언 파일에 접근하지 않고, 점검은 다시 시작하려고 선언을 고치거나 지우지 않는다. 새 필드는 워커 항목의 메모리 안 요청 하나다. 저장하지 않는다.

## 1. 문제

1. 선언된 워커가 살아 있는데 이상하게 돈다. 같은 경로의 실행 파일이나 이미지가 제자리에서 바뀌었다. 워커 입력이 바뀌어 revision 이 달라지면 점검이 이미 다시 붙인다. revision 은 `id`, `run_id`, `manifest_path`, 탐색 분류를 뺀 패키지 JSON(`execution_package_json`), `binding` 을 해시한 값이고, 이미지는 이름 문자열로만 들어간다(`lib/lane_addon/lane_addon_config.ml:272-283`, `lane_addon_types.ml:365`). 실행 파일과 이미지의 내용을 해시하는 입력은 읽은 범위에 없다. 내용만 바뀌면 revision 이 그대로라 점검이 알아채지 못한다. 지금 길은 Detach 로 선언을 잃거나 두 번 저장하는 것뿐이다.
2. `Observe` 가 멈춘 워커에게 돌려주는 말이 "detach and attach again to restart" 인데(`lib/lane_addon/lane_addon_runtime.ml:5920`), 선언된 설치본에서 Detach 는 선언 파일을 지운다(§2). 그 말을 따르면 선언을 잃는다. 다만 멈춘 선언된 워커는 점검이 이미 내리고 다시 붙인다(`6404-6415`). 그 말은 선언된 설치본에는 맞지 않는 안내다. 이 RFC 가 푸는 것은 멈춘 워커가 아니라 살아 있지만 다시 시작하고 싶은 워커다.
3. 끄고 켜기는 운영자의 원하는 상태(`enabled`)를 일시적인 동작 하나 때문에 바꾼다. 되돌리기 전에 세션이 끊기면 워커가 꺼진 채 남는다. 선언 파일 본문의 revision(`source_revision`)도 두 번 바뀐다.

## 2. 서버가 이미 하는 일

설계를 정한 사실이다. 모두 코드에서 읽었다.

| 사실 | 좌표 |
| --- | --- |
| 선언된 설치본의 Detach 는 워커를 내린 뒤 마지막에 선언 파일을 지운다. 지우는 이유는 지우지 않으면 다음 점검이 방금 내린 워커를 다시 붙이기 때문이다 | `lane_addon_runtime.ml:5032-5033`, `5976-5981` |
| 점검은 선언된 워커를 계속 둘지 내릴지 한 곳에서 정한다(`[e]` 갈래). 적용된 revision 이 같고, 돌고 있고, 멈추는 중이 아니고, 읽기 권한이 같고, 항목의 webhook 출력·액션 목록이 선언에서 나온 목록과 같으면 둔다. 아니면 내린다 | `lane_addon_runtime.ml:6390-6415`, 조건은 `6404-6407` |
| 점검은 내리기만 한다. 붙이는 것은 다음 점검이다(시험 틀의 주석이 같은 말을 한다, `test/test_lane_addon_declaration.ml:689`). 내린 항목이 목록에서 빠질 때 `release_detached` 가 점검을 다시 깨운다 | `lane_addon_runtime.ml:6415`, `1087-1089` |
| 켜진 선언에 목록의 워커가 없고(`live_for` 는 Detached·Failed 항목도 센다) Detached 가 아닌 남은 기록도 없으면, 점검이 모든 관문을 지난 뒤 새로 붙인다 | `lane_addon_runtime.ml:6042`, `6416-6434` |
| 그 관문은 점검 함수 안과 붙이는 함수 안에 흩어져 있다. 점검 전체가 가능한가(`can_apply`), 선언을 막는 기록 오류(`own_faults`), 켜짐 여부, 문서 소유자·연결 검증(`admitted`), 선언의 권한, `admit_declared`, 남은 기록(`pending`), 붙이는 함수 안의 공유 저장소·grant·상태 소유자·연결 검증·패키지 준비 | `lane_addon_runtime.ml:6071`, `6259`, `6281`, `6341`, `6368-6388`, `6417-6418`, `6427`, `4337-4383`, 패키지 준비는 호스트 프로세스 `2115-2127`·컨테이너 이미지 `2355-2360` |
| 점검은 `can_apply`, `own_faults`, 켜짐 여부, `admitted`, 선언의 권한을 모두 지난 뒤에야 `[e]` 갈래에서 워커를 둘지 내릴지 정한다. 그래서 `can_apply` 거짓과 `own_faults` 에서는 돌던 워커가 그대로 돈다. `admitted` 오류는 공유 저장소 워커만 내리고, 꺼진 선언과 권한 오류는 그 자리에서 내린다. 보호 표시가 없는 선언의 워커가 그 표시로만 할 수 있는 일을 하고 있으면 `own_faults` 보다 먼저 내린다 | `lane_addon_runtime.ml:6259-6389`, 마지막은 `6266-6274` |
| 점검은 붙이기 전에 `admit_declared` 로 webhook 허가, 실행 권한, 입력 읽기 권한, 기록 grant 를 본다. 인스턴스를 요구하지 않고, 인자는 모두 `[e]` 갈래에서도 있다 | `lane_addon_runtime.ml:6424-6428`, `4248-4270` |
| 붙이는 함수는 인스턴스를 만들기 전에 `package_ready` 를 부른다. 패키지만 받는다. 컨테이너는 이미지가 있는지, host process 는 실행기와 명령의 첫 단어가 있는지 본다 | `lane_addon_runtime.ml:4341-4345`, `2355-2360`, `2115-2127` |
| 선언에 걸린 이슈가 하나라도 있으면 워커가 돌고 있어도 선언은 `failed` 로 보인다 | `lane_addon_runtime.ml:3384-3386`, `lane_addon_application.ml:12-13` |
| 붙이지 못한 켜진 선언은 점검이 박자마다 다시 붙여 본다 | `lane_addon_runtime.ml:6416-6434` |
| 항목은 메모리의 `entry` 레코드다. 워커를 새로 붙일 때마다 새 `instance_id` 의 항목이 생긴다. 이 레코드를 만드는 곳은 한 곳이다 | `lane_addon_runtime.ml:216-257`, `4365` |
| 점검 주기의 기본값은 60초이고 `nudge` 는 그 주기를 기다리지 않고 한 번 돌린다. 점검이 도는 중에 온 nudge 는 한 번 더 돈다 | `config/runtime.toml:297`, `lane_addon_runtime.ml:6542`, `6548-6553` |
| Detach 의 HTTP 길은 관리자 토큰(`CanAdmin`)만 부르고, 접근 종류는 요청의 자격 증명에서 정해진다 | `lib/server/server_routes_http_routes_lane_addons.ml:1132`, `73-77` |
| 보호 표시된 선언 파일은 operator 접근만 바꾸거나 지울 수 있다. host process 워커는 operator 설정으로만 붙는다 | `lane_addon_runtime.ml:4281-4286`, `4165-4170` |

## 3. 설계

### 3.1 새 연산

`operation` 에 `Restart` 를 더한다(`lane_addon_runtime.ml:6`, `.mli:3`). 인자는 `instance_id` 하나다. Detach 에 `keep_declaration` 같은 불리언을 더하지 않는다. 같은 이름의 연산이 선언을 지우기도 하고 두기도 하면 호출하는 쪽이 이름만 보고 결과를 짐작할 수 없다.

### 3.2 흐름

의사코드다. 요청은 적기만 하고 기다리지 않는다.

```
type restart_request = { requested_at : float; held_by : string option }
entry 의 새 가변 필드: restart_request : restart_request option      (새 항목은 None)

Restart instance_id:                       (dispatch 안, 접근이 Operator_configuration 일 때만)
  e = 목록의 항목 instance_id               없으면 거절
  e.configuration = Some _                  없으면 거절(직접 붙인 워커)
  not e.stopping                            멈추는 중이면 거절
  None 이면 e.restart_request <- Some { requested_at = now; held_by = None }      (이미 있으면 그대로 둔다)
  configuration_nudge ()
  Ok (항목 필드와 요청)

점검의 [e] 갈래(6390-6415):
  기존 keep 조건이 거짓     → retire sw e                     (기존 길)
  기존 keep 조건이 참:
    restart_request = None    → 둔다                          (기존 길)
    restart_request = Some r  →
      admit_declared, 그다음 package_ready d.package       ([] 갈래가 붙일 때와 같은 함수, 같은 순서)
        Ok ()       → retire sw e
        Error 이유   → restart_request <- Some { r with held_by = Some 이유 }, 둔다
다음 점검이 새 항목(restart_request = None)을 §2 의 관문을 지나 붙인다.
```

"둔다"는 기존 keep 갈래가 하는 일을 그대로 한다는 뜻이다. `max_exact_in_flight` 와 옮긴 선언의 `source_path` 를 대기 중에도 반영한다(`6408-6414`).

요청을 지우는 단계가 없다. 항목 하나는 워커를 한 번 붙인 것이고, "이 항목은 바꿔야 한다"는 사실은 그 항목이 사라질 때까지 참이다. 점검은 revision 을 비교할 때처럼 매번 같은 조건을 다시 본다. 점검이 예외로 끝나거나, 박자를 거르거나, 앞 관문에서 멈춰도 다음 점검이 같은 판단을 한다. 새 항목은 요청 없이 만들어지므로 다시 시작이 되풀이되지 않는다.

대기하는 동안 워커는 계속 돈다. 대기하는 경우는 둘이다.

- 점검이 `[e]` 갈래에 닿지 않는다. `can_apply` 거짓, `own_faults`, 공유 저장소가 아닌 워커의 `admitted` 오류, 선언 파일 오류, 설정 폴더 상태 오류(`on_beat` 의 `Invalid_env_status`, `6524-6529`)가 그렇다. 이 상태들은 지금도 이슈로 보인다.
- `[e]` 갈래에서 `admit_declared` 나 `package_ready` 가 거절한다. 까닭은 `held_by` 에 적는다. 이슈로 올리지 않는다. 돌고 있는 워커는 선언을 그대로 만족하는데, 이슈로 올리면 대기가 끝날 때까지 선언이 `failed` 로 보이고 `applied` 를 요구하는 화면에서 그 워커의 출력이 빠진다(`dashboard/src/workspaces/lanes/patchbay-preset-outputs.ts:22`).

대기 중에 선언이 바뀌거나 꺼지거나 지워지면 점검이 원래 규칙대로 워커를 내린다. 항목과 함께 요청도 끝난다. 꺼진 선언을 나중에 다시 켜도 옛 요청은 없다.

두 함수는 붙일 때 쓰는 바로 그 함수다. 관문을 복사하지 않고 먼저 부른다. revision 이 같으므로 `d.package` 는 지금 워커의 패키지와 같다. `package_ready` 가 양보하는 동안 워커가 스스로 끝날 수 있다. 그때의 `retire` 는 이미 멈추는 항목에 다시 부르는 것이고 기존 길에도 있는 일이다.

요청은 `configuration_mutex` 를 잡지 않는다. 가변 필드 하나를 쓰고 nudge 하는 것이 전부이고, 점검과 같은 owner domain 에서 돈다(`Eio_context.run_on_owner_domain`). 점검이 도는 중에 온 nudge 는 한 번 더 점검을 돌린다(`lib/pulse/pulse.ml:175-177`).

### 3.3 거절

모두 이유 문장을 돌려주고 아무것도 바꾸지 않는다. 지금 Detach 의 거절과 같다.

| 경우 | 이유 |
| --- | --- |
| 접근이 `Operator_configuration` 이 아니다 | §3.5 |
| 목록에 그 항목이 없다 | 다시 시작할 워커가 없다. 켜진 선언이면 점검이 붙인다 |
| 선언이 없다(직접 붙인 워커) | 내리면 되돌릴 길이 없다. Detach 와 같다 |
| 이미 멈추는 중이다 | 정리가 끝난 뒤에도 켜진 선언이 유효하면 점검이 다시 붙인다. `Observe` 도 같은 경우를 거절한다(`5919`) |

선언이 꺼져 있거나 읽히지 않는 경우는 미리 거절하지 않는다. 꺼진 선언의 워커는 점검이 어차피 내리고, 읽히지 않는 선언이면 요청이 대기한다(§3.2).

`Observe` 의 "detach and attach again to restart" 는 선언된 설치본이면 "다음 설정 점검이 선언대로 다시 붙이고, 못 붙이면 이슈로 알린다" 를 뜻하는 말로 바꾼다(`lane_addon_runtime.ml:5920`).

### 3.4 답

`Restart` 는 항목 필드에 `restart_request`(`requested_at`, `held_by`)를 더해 돌려준다. 영수증은 설정 저장 때처럼 요청을 접수했다는 뜻이다(`lane_addon_runtime.mli:677-679`).

목록과 `Inspect` 는 `snapshot` 의 `live_json` 에서 같은 필드를 더한다(`lane_addon_runtime.ml:3836-3838`, `5720-5723`). `runtime_presence` 와 `host_requests` 가 이미 그 자리에서 더해진다. 워커가 멈추는 중인지(`stopping`)도 같은 자리에서 더한다. 스스로 끝난 워커는 정리가 끝날 때까지 단계가 `failed` 로 남아서, 단계만으로는 멈추는 중인지 알 수 없다(`lane_addon_runtime.ml:1907-1914`). 요청 값이 있고 `stopping` 이 거짓이면 "다시 시작 대기 중"이다.

`entry_fields` 와 `entry_fields_with` 에는 넣지 않는다. 둘 다 저장소에 닿는다. `persist` 는 `entry_fields_with` 를 바인딩에 쓰고(`1014-1018`), Evidence 는 `entry_json` 을 통째로 고정해 저장한다(`5774-5787`).

### 3.5 권한

HTTP 길 하나를 더한다. `Token_permission CanAdmin` 이고 Detach 와 같다(`server_routes_http_routes_lane_addons.ml:1132`). 가시성 검사는 Detach 와 같은 `Private_mutate` 범위를 쓴다(`lane_addon_runtime.ml:5706`).

`dispatch` 는 공개 함수라서 라우트 권한만으로는 부족하다(Keeper 도구가 `dispatch` 를 자기 접근으로 부른다. `lib/tool_misc.ml:339`). Retain 처럼 `dispatch` 안에서 접근을 본다(`lane_addon_runtime.ml:5693-5697`). `Operator_configuration` 만 다시 시작할 수 있다. 이유는 둘이다. host process 워커는 operator 설정으로만 붙으므로 다시 시작도 operator 몫이다(`4165-4170`). 보호 표시된 선언의 워커를 Keeper 가 내리게 두면 operator 가 보증한 워커를 operator 없이 멈출 수 있다(`4281-4286`). Keeper 도구는 더하지 않는다(§8 D2).

### 3.6 대시보드

랙 상세의 「워커 제어」 카드에 「다시 시작」 버튼을 둔다. Detach 버튼 옆이다. 보이는 조건은 서버가 받는 조건과 같다. 관리자이고, 워커 행이 `runtime_presence = "live"` 이고, 그 행에 `configuration` 이 있고, `stopping` 이 거짓이다. 랙의 `isRunning` 은 쓰지 않는다(`dashboard/src/workspaces/runtime/addon-rack.ts:655`). 관측에 실패한 워커는 돌고 있어도 `isRunning` 이 거짓인데, 점검이 스스로 바꾸지 않아서 다시 시작이 가장 필요한 워커다(`lane_addon_runtime.ml:1984-1990`, `4443-4448`).

누르면 Detach 와 같은 확인 창이 뜬다. 문장은 다음 넷을 말한다.

- 점검이 워커를 내리고 그때도 유효한 선언으로 다시 시작합니다. 그동안 이 워커가 내는 출력은 멈춥니다.
- 지금 적용할 수 없으면 워커는 계속 돌고 요청은 대기합니다. 막힌 원인이 풀리는 대로 다시 시작합니다.
- 진행 중인 exact 호출과 액션은 결과를 확인하지 못할 수 있습니다. 다시 실행하기 전에 이전 워커의 영수증을 확인하세요.
- 새 워커가 올라오지 못하면 내려간 채 이슈로 남고, 점검이 계속 다시 시도합니다.

확인 창은 누른 선언과 기존 `instance_id` 에 연결한다. 영수증을 받으면 목록을 다시 읽는다.

「다시 시작 대기 중」과 요청 시각은 선언 카드가 아니라 워커 행의 `restart_request` 에서 읽는다. 선언 파일이나 폴더를 읽지 못하면 랙은 그 워커를 선언 없는 모듈로 그려서 선언 카드가 없기 때문이다(`addon-rack.ts:530-533`). 까닭은 `held_by` 와 선언 카드의 이슈, 랙의 "읽히지 않음" 목록(`addon-rack-view.ts:436-441`)을 함께 보인다. `held_by` 는 `[e]` 갈래까지 간 마지막 점검이 적은 까닭이다. 그 까닭이 풀린 뒤 선언 파일을 읽지 못하게 되면 점검이 `[e]` 갈래에 닿지 않아 옛 까닭이 남는다. 그때 지금 막는 것은 이슈에 있다.

첫 조회에 기존 인스턴스가 `applied` 로 보일 수 있다. 같은 선언의 다른 `instance_id` 가 `application.kind = "applied"` 일 때만 새 워커가 실행 중이라고 표시한다(`lane_addon_application.ml:15-25`). 폴더 전체에 걸린 이슈가 있으면 새 워커가 돌아도 `failed` 로 보인다(`lane_addon_runtime.ml:3384-3386`). 그때는 이슈와 새 워커의 단계를 그대로 보인다. 선언이 꺼졌거나 사라졌다면 재시작을 약속하지 않는다.

## 4. 고르지 않은 길

- 요청이 워커를 직접 내리고 끝나기를 기다린다(첫 초안, Detach 에서 선언 지우기만 뺀 모양). 독립 리뷰가 세 결함을 짚었다.
  - 점검의 관문을 건너뛴다. 관문(§2)이 점검 함수 안과 붙이는 함수 안에 흩어져 있어서, 요청이 일부를 복사하면 점검과 어긋난다. 점검 전체가 안 도는 상태, 읽지 못하는 다른 기록 하나, 문서 소유자 검증 오류에서 모두 "내리기만 하고 못 붙인다".
  - 요청이 `configuration_mutex` 를 내림이 끝날 때까지 잡는다. 그동안 선언 읽기·저장, 직접 붙이기, 점검이 모두 선다. 내림 시간은 재지 않았다.
  - 내림 중의 오류 경로(기록 쓰기 실패, 내림 실패)를 요청이 돌려줘야 하고, 선언이 그 사이에 바뀐 경우의 판정이 Detach 의 revision 검사(`5045-5047`)와 달라진다.
  지금 설계는 이 셋을 점검에 맡긴다. 점검이 설정 변경에 하는 판정이 그대로 적용된다.
- 요청을 점검 한 번에서만 쓰고, 적용하지 못하면 지우고 이슈로 알린다. 운영자가 예상하지 못한 시각에 워커가 내려가지 않는 것이 장점이다. 그러나 지우는 단계가 생긴다. 점검은 중간에 예외로 끝날 수 있어서(`retire_admission` 이 취소 훅의 예외를 다시 던지고 Pulse 는 그것을 기록한 뒤 계속 돈다, `lane_addon_runtime.ml:258-270`, `lib/pulse/pulse.ml:123-137`) 지우는 자리와 늦게 온 요청을 따로 다뤄야 한다. 이슈는 점검마다 새로 만들어지므로(`6036`, `6461`) 다음 점검이 알림을 지우고, 운영자는 요청이 사라진 것을 모를 수 있다.
- 선언 id 마다 다시 시작 번호를 두고 워커가 붙을 때의 번호와 비교한다. 결과는 §3.2 와 같다. 항목이 이미 워커를 한 번 붙인 것이라 번호를 둘 자리와 지울 때를 더 정할 이유가 없다.
- 끄고 켜기를 대시보드가 두 번 저장으로 한다. 서버를 안 고쳐도 되는 것이 장점이다. 그러나 §1 의 세 번째 문제가 그대로 남고, 중간에 끊기면 운영자의 선언이 꺼진 채 남는다.
- Detach 에 `keep_declaration` 인자를 더한다. 연산이 하나 덜 는다. 그러나 선언을 지우는 연산의 이름 아래 지우지 않는 모드가 생겨 호출하는 쪽이 읽고 판단해야 한다.
- 선언 파일을 한 줄 고쳐 revision 을 바꾼다. revision 은 worker 입력(`id`, `run_id`, `manifest_path`, 패키지 JSON, `binding`)의 해시라서 주석 한 줄로는 안 바뀐다. 입력을 억지로 바꾸는 것은 선언을 거짓으로 만든다.

## 5. 단점

- 막힌 원인이 늦게 풀리면 워커도 그때 내려간다. 며칠 뒤일 수 있다. 화면의 "다시 시작 대기 중"과 요청 시각이 그 사실을 계속 보여 준다. 요청만 취소하는 연산은 없다.
- 내린 뒤 새 워커가 올라오지 못하면 꺼진 채 이슈가 남고 점검이 박자마다 다시 붙여 본다. 내리기 전에 거르는 것은 `[e]` 갈래 앞의 관문, `admit_declared`, `package_ready` 까지다. 시작하자마자 죽는 워커와 붙이는 함수 안에만 있는 검사(`validate_live_connections`, 저장 상태의 소유자, 호스트 모델 경로를 보는 `prepare_sampling_handler`)는 거르지 못한다. `package_ready` 는 host process 명령의 첫 단어만 본다. `python3 worker.py` 같은 명령은 `worker.py` 가 없어도 통과한다(§8 D3).
- 대기하는 컨테이너 워커마다 점검이 이미지를 한두 번 조회한다(`lane_addon_worker.ml:184-187`). 조회 한 번의 제한은 기본 5초이고(`config/runtime.toml:526`) 그동안 `configuration_mutex` 를 쥔다. 선언 저장과 붙이기, Detach 가 그만큼 기다린다. 없는 이미지를 붙여 볼 때 이미 있는 비용이고, 대기하는 동안 되풀이된다.
- 다시 시작하는 동안 그 워커가 내는 출력은 멈춘다. 비우고 넘기는 단계가 없다. 방송·게임처럼 끊기면 눈에 띄는 워커는 그 시간 동안 멎는다. 그 설치본의 `lane_output` 을 읽는 다른 워커도 그동안 생산자가 없는 것을 본다(읽기에서 추론했고 확인하지 않았다. `wake_dependents`, `lane_addon_runtime.ml:1089`, `4403`).
- 점검이 내릴 때 진행 중인 exact 호출을 취소한다. 발송 전 대기 중에는 시작 표시가 없을 수 있다. 시작 표시가 있고 결과 증거가 없으면 `Outcome_unknown` 으로 남겨 다시 돌리지 않고, 증거가 있으면 그 결과로 마친다. 원래 워커가 사라진 뒤 미결 영수증을 조회하면 실행 중이던 액션은 결과 미상, 대기 중이던 액션은 효과 전 실패가 된다(`lane_addon_runtime.ml:258-270`, `5129-5137`, `lane_addon_exact.ml:1413-1426`, `1488-1506`).
- 얼마나 걸리는지 모른다. 설정 하나가 바뀌어 워커가 내려갔다 다시 붙기까지 몇 분 걸렸다는 운영자 관측이 있지만 어느 구간이 느렸는지는 재지 않았다. 점검 주기의 기본값은 60초인데 `nudge` 가 그것을 건너뛰므로 주기만으로는 설명이 안 된다. §7 의 첫 단계가 구간별로 잰다.
- 닫힌 `operation` 합타입이 하나 늘어, `dispatch` 앞의 `match` 셋(허용 인자 `lane_addon_runtime.ml:5681`, Retain 검사 `5693-5697`, 가시성 범위 `5703-5708`)과 `dispatch` 본문(`5717` 이후)을 고쳐야 한다. 컴파일러가 빠진 곳을 알려 준다.
- 대시보드는 새 연산의 실패를 지금 Detach 와 같은 자리에 보여 준다. 올라오지 못한 이유는 선언 카드의 이슈에서 읽는다.
- 요청은 메모리에만 있다. 서버가 다시 뜨면 요청은 사라지고 워커는 저장한 선언대로 새로 붙으므로 요청한 결과와 같다. 서버가 내려가는 중에 온 요청은 점검이 이미 멈춰 있어 처리되지 않는다(`detach_native_for_shutdown` 이 점검 서비스를 멈추고 nudge 를 빈 함수로 바꾼다, `lane_addon_runtime.ml:6569-6572`).
- 컨테이너 항목이 기다림 상태(`Failed` 와 `Wait_until` 치유)일 때는 `retire` 가 아무것도 하지 않는다(`6094-6098`). 이때 요청은 대기한다. 기다림이 풀리면 점검이 내린다.

## 6. 시험

새로 더하는 연산이므로 시험을 쓴다. `test/test_lane_addon_declaration.ml` 의 틀(`with_fixture`, `reconcile`, `reconcile_after_stop`(`:690-693`), `one_live`)을 쓴다.

기본 `with_fixture` 의 패키지는 컨테이너다(`:34-45`). host process 워커는 `operator_authority = true` 선언과 `host_manifest`(`:676-684`)로만 만들어진다. 본보기는 `test_operator_line_runs_host_process_and_its_removal_stops_it`(`:742-756`)이다.

1. 켜진 선언의 컨테이너 워커에 operator 접근으로 `Restart` 하면 답에 `restart_request` 가 있고, `reconcile_after_stop` 뒤에 같은 선언 id 로 다른 `instance_id` 의 워커가 하나 살고, 새 항목에는 요청이 없고, 선언 파일의 바이트가 그대로다. 점검을 한 번 더 돌려도 `instance_id` 가 그대로다.
2. 1 과 같은 일을 보호 표시된 host process 선언에서 한다.
3. Keeper 접근과 인증 없는 접근의 `Restart` 는 거절된다. 거절 뒤 점검을 한 번 돌려도 같은 `instance_id` 가 돌고 요청이 없다.
4. 직접 붙인 워커와 목록에 없는 id 의 `Restart` 는 거절된다. 직접 붙인 워커는 거절 뒤 점검을 한 번 돌려도 그대로 돈다. 시험 틀의 정리는 선언된 워커만 내리므로(`:127-131`) 시험이 끝에서 직접 Detach 한다.
5. 선언 파일을 읽을 수 없게 고친 뒤 `Restart` 한다. 점검을 두 번 돌려도 같은 워커가 돌고 요청이 남아 있다. 파일을 되돌리고 `reconcile_after_stop` 하면 새 워커가 하나 산다.
6. 입력의 `snapshot_file` 을 없애 `admit_declared` 가 거절하게 한 뒤 `Restart` 한다. 같은 워커가 계속 돌고, `held_by` 에 까닭이 있고, 그 까닭이 이슈에는 없다. 파일을 되돌리면 새 워커가 하나 산다.
7. 첫 점검 전에 시간을 두고 `Restart` 를 두 번 보내면 첫 시각이 남고 새 워커는 하나다.
8. 요청이 대기하는 동안 Observe 로 바인딩을 다시 쓰게 하고 Evidence 를 고정한다. 저장된 바인딩과 고정된 증거 어디에도 `restart_request` 가 없다.
9. `test/test_lane_addon_reconcile.ml` 의 틀에서 본다. 이 틀은 실제 설정 서비스를 띄우고(`:865`) `package_ready` 를 바꿀 수 있다(`:179-180`). 이미지가 없는 동안 `Restart` 하면 같은 워커가 돌고 `held_by` 에 까닭이 있고 선언은 `applied` 그대로다. 이미지가 생기면 새 워커가 하나 산다. 주기를 기다리지 않고 요청의 nudge 로 점검이 도는 것도 여기서 본다.

1~8 의 틀에서 `configuration_nudge` 는 아무것도 하지 않는다(`lane_addon_runtime.ml:2391`). 그래서 1~8 은 점검의 판단만 확인한다.

시험하지 않는 것: 시작하자마자 죽는 워커, 동시에 한 `Restart` 와 Detach, 진행 중인 exact 호출, 컨테이너 기다림 상태.

대시보드는 버튼이 서버와 같은 조건에서 보이는 것(관측에 실패한 워커 포함), 확인 뒤의 요청, 선언 카드가 없을 때도 보이는 대기 중 표시, 기존 ID가 계속 보일 때와 새 ID가 적용됐을 때의 구별을 vitest 로 본다.

## 7. 구현 순서

Native Stack 둘이다. 각 PR 은 작업 단위 20k token 안이다.

1. 서버: `Restart` 연산, `restart_request` 필드와 점검의 한 갈래, 라우트, `dispatch` 안의 접근 검사, `Observe` 문구, 시험 1~9. 요청부터 새 워커가 준비되기까지의 구간은 한 번 재서 PR 본문에 적는다. 로그에 남는 시각은 요청, 내림 시작, 내림 끝, 붙임 넷이다. 앞의 둘은 새로 더하고 뒤의 둘은 이미 있다. 워커 준비는 로그에 없으므로 잴 때 `Inspect` 의 `observation_seq` 로 본다.
2. 대시보드: 「다시 시작」 버튼, 확인 창, 대기 중 표시, vitest.

## 8. 결정

- D1. 어떻게 내리는가. 권한다: 요청은 적기만 하고 점검이 내린다(§3.2, 필드 하나). 요청이 직접 내리고 기다리는 길(§4 첫째)은 필드가 필요 없다는 것이 장점이지만 §4 의 세 결함이 따라온다. 연산을 새로 만드는지 Detach 에 인자를 더하는지도 이 결정에 묶인다. 권한다: 새 연산(§3.1).
- D2. Keeper 도구도 더하는가. 권한다: 첫 조각은 HTTP 만, `dispatch` 안에서는 operator 접근만(§3.5). 보호 표시된 선언의 워커를 Keeper 가 다시 시작해도 되는지는 따로 정해야 하고, 지금 필요한 곳이 없다.
- D3. 올라오지 못할 워커를 얼마나 거를 것인가. 권한다: `[]` 갈래가 붙일 때 부르는 `admit_declared` 와 `package_ready` 를 내리기 전에 먼저 부른다. 같은 함수라서 점검과 어긋나지 않는다. 나머지까지 거르려면 붙이는 함수의 검사를 인스턴스를 만드는 부분과 먼저 갈라야 한다. 그 일은 이 연산보다 크므로 실제로 사고가 나면 별도 RFC 로 한다.
- D4. 지금 적용할 수 없는 요청을 어떻게 하는가. 정했다(운영자, 2026-12-16): 대기하고, 막힌 원인이 풀리면 적용한다. 선언을 맞춰 가는 점검과 같은 방식이고 다시 누를 필요가 없다. 대가는 늦은 시각에 내려갈 수 있는 것이다(§5).

## 9. 읽은 범위

작성자와 검토자가 다음 범위를 읽었다. 대기 방식으로 바꾸면서 점검의 관문 순서(`6259-6436`), `admit_declared`, 붙이는 함수의 앞부분(`4336-4384`), `package_ready`, 항목 JSON 이 저장소에 닿는 자리, 랙의 워커 행을 다시 대조했다.

`lane_addon_runtime.ml` 의 `operation`, `dispatch` 앞의 `match` 셋, Detach 갈래, `detach_entry`, `await_settled`, `release_detached`, `retire_admission`, `change_declaration_file`, `authorize_execution`, 점검의 선언 적용 부분(`6029` 이후 `6259-6436`), `detach_native_for_shutdown`, `nudge_configuration`. `lib/pulse/pulse.ml` 의 nudge. HTTP 라우트 목록과 접근 결정. `config/runtime.toml` 의 점검 주기. `test_lane_addon_declaration.ml` 의 틀과 host process 시험 하나.

다음 항목은 확인하지 않았다. 점검 중 고아 컨테이너 쓸기(`6108-6243`)의 세부. `stop_entry` 와 네이티브 워커의 프로세스 종료·잠금 반납이 얼마나 걸리는지. `Lane_addon_config.load` 가 이슈를 만드는 모든 경우. 이 RFC 의 어느 문장도 코드를 실행해서 확인한 것은 없다. 시험 1 이 "요청한 워커를 점검이 내리고 다음 점검이 붙인다"를 처음 실행으로 확인한다.
