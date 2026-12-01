---
rfc: "remote-ssh-readiness-is-checked-by-the-request-not-by-a-clock"
title: "원격 SSH 호출은 준비 확인을 시계로 다시 돌지 않고, 그 요청이 알린다"
status: Draft
created: 2026-11-30
updated: 2026-11-30
author: claude
related: ["host-and-shim-share-one-build-identity", "effect-mode-stays-inside-the-keeper-root"]
---

# 원격 SSH 호출은 준비 확인을 시계로 다시 돌지 않고, 그 요청이 알린다

## 0. 요약

- `remote_ssh` Keeper 의 도구 호출은 60초(쓰기)나 300초(읽기)마다 준비 확인을 다시 돈다. 한 번 돌 때 SSH 연결을 7~8개 차례로 연다. 그동안 명령은 시작하지 않는다.
- 운영 도구 장부 한 주(2026-11-24~30)에서 이 확인이 돈다고 예측한 Execute 호출은 명령 밖에서 중앙값 2.73초를 더 썼다. 합은 9.27시간이다. 확인을 건너뛴 호출의 중앙값은 0.011초다. 명령 밖 10초 이상인 498건 가운데 84% 도 확인을 예측한 호출이다(§1.1).
- 단계 여덟을 하나씩 보면 넷으로 갈린다(§4.1).
  - `test -d` 둘, `git --version`, `rg --version`: 그 요청이나 그 명령이 스스로 알린다. 미리 묻지 않아도 된다.
  - probe: endpoint 가 답하는지는 요청이 알린다. 다만 probe 답(major, capabilities)은 서버가 행동을 고르는 데 쓴다. 그냥 빼면 안 된다.
  - `df`: 요청이 알려 주지 않는다. shim 이 요청 안에서 볼 수 있다.
  - 로그인 둘: 요청이 알려 주지 않는다. 사건으로도 다 잡히지 않는다. 유효한지는 GitHub 에 물어야 안다.
- 층은 셋이다. 층마다 따로 정할 수 있다.
  - **A1**: 호출 경로에서 `test -d` 둘·`git`·`rg` 를 뺀다. 한 번에 8연결이 4연결이 된다. 시계는 그대로다. 새 상태가 없다. 로그인 세 단계는 「돌지 못했다」를 제 갈래로 받는다.
  - **A2**: probe 는 저장된 답이 없을 때만 돈다(요청이나 probe 가 실패하면 답을 지운다). 새 상태는 답 칸의 「지운 횟수」 하나다. 로그인 확인은 호출 경로에서 뺀다. 거절은 저장하지 않는다. 읽기 도구는 연결을 더 열지 않고, 쓰기 호출은 60초에 한 번 `df` 연결 하나를 연다.
  - **B**: shim 이 쓰기 요청 안에서 디스크 바닥을 본다. 없는 root 는 닫힌 생성자로 거절한다. wire major 를 `V4` 로 올린다. D1 이 「예」, D2 가 (가)나 (나), D3 이 (b)일 때만 캐시와 쓰기 수명 설정도 지운다(§7).
- 수명을 늘리거나 SSH 연결을 재사용하는 길은 고르지 않는다(§2, §8).
- 마이그레이션은 없다. 지우는 것과 운영자가 할 일은 §6 표에 있다.

운영자가 정할 것은 §9 표의 D1~D6 이다. D3(로그인 확인을 호출 경로에서 뺄지)은 안전 태도를 바꾸는 결정이라 값을 §4.3 에 따로 적었다.

## 1. 지금

### 1.1 관찰 (운영 도구 장부, 2026-11-24~30, 집계만)

| 사실 | 값 | 조건 |
|---|---|---|
| `remote_ssh` 호출 | Execute 61,373건(+338건은 `runtime_contract.sandbox_profile` 로만 구분), 파일 도구 14,224건 | Execute 는 `execution_evidence.via`, 파일 도구는 `runtime_contract.sandbox_profile` 기준. 이 endpoint 를 쓰는 Keeper 는 11개 |
| Execute `intent` | 없음 48,642 / `auto` 3,979 / `request_effect` 9,090 | `request_effect` 만 쓰기 권한으로 확인한다 |
| 재생으로 예측한 확인 횟수 | 주 11,044회(읽기 5,850, 쓰기 5,194) | 75,935건 재생. Keeper 마다 캐시 한 칸, 읽기 300초·쓰기 60초, 확인이 시작한 때부터 셈. 호출 시작 = `ts − duration_ms` |
| 예측과 관찰의 일치 | 59,706건 가운데 95.5% | 「확인 예측」과 「명령 밖 시간 1초 이상」을 견줌. 확인·느림 8,524 / 확인·빠름 420 / 캐시·느림 2,276 / 캐시·빠름 48,486 |
| 확인을 예측한 Execute 의 명령 밖 시간 | p25 2.33초, p50 2.73초, p75 3.54초, p90 6.50초. 합 9.27시간 | 명령 밖 시간 = 장부 `duration_ms` − envelope `execution_time_ms` |
| 캐시를 예측한 Execute 의 명령 밖 시간 | p50 0.011초, p90 0.367초, p99 3.58초. 합 2.87시간 | 같음 |
| 마지막 확인 뒤 지난 시간별 느린 호출 비율(읽기) | 300초 아래 30초 칸마다 2.2~6.0%. 300~330초 89.4%. 그 위 92~99.5% | Execute, 1초 이상을 느림으로 셈 |
| 같은 비율(쓰기) | 0~30초 5.0%, 30~60초 8.5%. 60~90초 92.6%. 그 위 93~100% | 같음 |
| 파일 도구 `duration_ms` p50, 캐시 → 확인 | Read 0.31 → 2.93초(226회), Grep 0.33 → 3.15초(45회), Edit 0.59 → 3.24초(1,383건 중 356회), Write 0.30 → 3.07초(2,226건 중 1,264회) | Write 호출의 57% 가 확인을 치른다 |
| 혼자 도는 짧은 명령의 `execution_time_ms` p50 | `remote_ssh` 0.478초(157건), microVM 0.249초(43건) | 확인과 상관없는 연결 하나의 바닥값 |

- 연결 하나의 값은 2.73초를 7~8로 나눈 0.34~0.39초로 어림한다. 단계마다 따로 잰 값은 없다.
- 명령 밖 10초 이상 꼬리는 498건, 2.40시간이다. 같은 재생 규칙으로 보면 이 가운데 418건(84%)이 확인을 예측한 호출이고 80건이 캐시를 예측한 호출이다.
  - 초 값은 10초에서 고르게 줄어든다(10~15초 290, 15~20초 104, 20~25초 47, 25~30초 25, 30초 이상 32). 타임아웃 값에 몰린 더미가 없다.
  - 날짜별로 40, 77, 45, 64, 270(11-28), 0, 2건이다. 11-28 에는 17시간에 걸쳐 있고, 바쁜 시간마다 Keeper 6~11개에 퍼져 있다. 한 주로 보면 Keeper 11개가 저마다 20~62건을 갖는다.
  - envelope 의 `ok` 는 483건이 참, 15건이 거짓이다. 장부의 실패 갈래가 붙은 것은 없다.
  - 읽는 법: endpoint 가 느린 날에 같은 7~8 연결이 하나에 1.5~4초씩 걸린 것으로 본다. 잰 것은 「84% 가 겹친다」까지다. 원인으로 증명한 것은 아니다. 남은 80건은 설명하지 못했다.
  - 같은 때 돌던 원격 Execute 수가 0개일 때 0.51%, 4~7개일 때 1.57%였다. 동시 실행도 꼬리와 함께 늘었다. 확인 말고 둘째 원인(자리 대기)이 있는지는 이 측정으로 가르지 못한다.

### 1.2 코드 (main `80840f44ebcd8` 기준으로 읽음)

아래에서 파일 이름 없이 `:줄` 만 적은 것은 `lib/keeper/keeper_sandbox_remote.ml` 이다.

- Execute, Read, Grep, Edit, Write 는 명령을 보내기 전에 모두 `check_preflight` 를 부른다(`lib/keeper/keeper_sandbox_shell_ir_target.ml:346-349`, `lib/keeper/keeper_sandbox_remote_lane.ml:22-28`).
- 도구 장부에 안 남는 호출자도 같은 함수를 지난다. 미디어 읽기, 붙여넣기 전달, 검증 경로, 서버의 원격 checkout 검사다. 이 넷은 기본값인 쓰기 권한으로 부른다(`keeper_sandbox_remote_lane.ml:81`, `:88`).
- 이 호출은 Execute envelope 의 시계가 돌기 전에 끝난다. 그래서 장부에는 길고 envelope 에는 짧다.
- `check_preflight` 는 캐시를 본다(`:2143-2156`, `:1825-1843`).
  - 열쇠는 endpoint, Keeper, `gh` 설정 폴더, 넣어 주는 환경 변수다(`:1809-1811`).
  - 읽기 권한으로 통과한 판정은 `max(쓰기 수명, 읽기 수명)` 동안 다시 쓴다. 기본값으로 300초다. 쓰기 권한과 모든 거절은 60초다.
  - 쓰기 수명이 0 이하면 캐시를 통째로 끈다(`:1826-1828`).
  - 시각은 확인이 시작한 때로 적는다. 호출이 이어져도 늘어나지 않는다.
- 캐시가 낡았으면 단계를 처음부터 끝까지 돈다(`:2121-2138`). 읽기든 쓰기든 같은 단계를 돈다. 권한은 어느 판정을 읽을지만 정한다.

| 순서 | 단계 | 거절 코드 | 위치 |
|---|---|---|---|
| 1 | `masc-exec-shim --probe` | `<lane>_endpoint_unreachable`, `<lane>_probe_invalid`, `remote_shim_version_skew` | `:744-821`, `:2036-2043` |
| 2 | `test -d <endpoint root>` | `<lane>_root_missing` | `:2036-2043` |
| 3 | `test -d <Keeper root>` | `<lane>_keeper_root_missing` | `:2045-2051` |
| 4 | `git --version` | `remote_git_unavailable` | `:2053-2063` |
| 5 | `rg --version` | `remote_ripgrep_unavailable` | `:2053-2063` |
| 6 | `df -Pk <Keeper root>` | `<lane>_disk_low`, `<lane>_disk_probe_failed` | `:2068-2086` |
| 7 | `test -s <gh 설정>/hosts.yml` | 없음(파일이 없으면 8을 건너뜀) | `:2000-2015` |
| 8 | `gh auth status` | `remote_github_identity_missing` | `:2088-2113` |
| 9 | (8이 실패할 때만) `curl` | `remote_github_unreachable` | `:1957-1969` |

- 2~8 단계는 어느 것이든 전송이 실패하면 `<lane>_preflight_unavailable` 로 끝난다(`:1899-1911`).
- 단계의 순서에는 이유가 있다. 앞의 것이 없으면 뒤의 것을 물을 수 없다(`:2116-2120`).
- 단계마다 SSH 연결을 새로 연다. 연결은 재사용하지 않는다(`ControlMaster=no`, `ControlPath=none`, `:368-403`).
- 건강한 endpoint 에서 한 번에 8개, 로그인이 없는 endpoint 에서 7개다. 기존 시험도 8개로 고정한다(`test/test_keeper_ssh_preflight.ml:229`).
- 한 batch 의 도구 호출은 fiber 로 나란히 돈다(`packages/agent_core/lib/agent/agent_tools.ml:1570`, `:1587`). 캐시가 낡은 때 호출 N개가 겹치면 probe 는 하나로 합쳐지고(`:823-841`) 나머지 단계는 저마다 돈다. 연결은 약 1+7N 개다.
- probe 는 endpoint 의 동시 실행 자리(`max_concurrent_sessions`)를 잡지 않는다(`:744-758`). 2~9 단계와 모든 요청은 잡는다(`:1566-1568`). 이 자리는 그 endpoint 를 쓰는 Keeper 들이 같이 쓴다(`:193-199`).
- 확인이 걸린 시간을 적는 서버 로그 줄은 없다. 확인마다 남을 수 있는 줄은 둘이다. 로그인 없는 endpoint 의 info(`:2092-2095`)와 release 가 다른 endpoint 의 WARN(`:668-683`)이다.

## 2. 두 수명이 지키는 것, 그리고 늘려도 안 되는 이유

- 코드 주석이 적은 이유는 둘이다(`:1819-1824`).
  - 읽기 300초: 읽는 호출은 디스크에 남기는 것이 없다. endpoint 가 사라졌으면 그 명령이 스스로 알린다.
  - 쓰기와 거절 60초: 디스크를 비웠거나 로그인을 되살린 것을 그 시간 안에 알아챈다.
- #50012(2026-11-08)가 읽기 수명을 60초에서 300초로 이미 올렸다. 이번 측정은 그 뒤의 값이다.
- 그때의 재생 기록(지금은 저장소에서 지워진 증거 문서, **과거 값**): 11-07~08 창에서 읽기 수명 60/120/300/600/1800초일 때 확인이 1,151/760/466/344/236회였다. 1800초로 올려도 다섯에 하나는 남는다.
- 수명을 늘리면 두 가지가 같이 늘어난다. 덜 도는 횟수, 그리고 낡은 「통과」를 믿는 시간이다. 손잡이 하나로 둘을 맞바꿀 뿐이다.
- 쓰기 수명은 늘릴 수 없다. 디스크 여유는 계속 변하고, 변했다고 알려 주는 사건이 없다.
- 연결 재사용은 코드가 일부러 막았다. 인증을 마친 master 를 다시 쓰면, 자격 증명 파일이나 host 고정 값을 바꾼 뒤에도 새 확인 없이 옛 연결이 계속 일한다(`:368-403` 주석). 이 규칙을 다시 볼지는 이 RFC 밖의 결정이다(D5).

## 3. 규칙

**요청이 스스로 알려 주는 사실은 미리 묻지 않는다. 요청이 알려 주지 않는 사실은 그 요청 안에서 확인한다. 둘 다 안 되는 사실은 호출을 막는 데 쓰지 않는다.**

- 거절은 저장하지 않는다. 거절마다 「이 호출이 온 뒤에 물어봤고 안 됐다」는 근거가 있어야 한다.
  - 이 줄은 A2 부터 선다. A1 은 지금의 캐시를 그대로 둬서 거절이 60초 저장된다.
  - A2 에서 저장되는 것은 probe 답과 `df` 의 통과 둘뿐이다. probe 거절도 `df` 거절도 저장하지 않는다. 강제 확인(`masc_keeper_up`)이 낸 판정도 그렇다(§4.3 「강제 확인이 캐시에 넣는 것」). 이 줄은 D1 이 「예」, D2 가 (가)나 (나)일 때 선다.
  - 통과도 같은 눈으로 가린다. 답이 지워진 뒤에 칸을 읽은 요청은 그 전에 난 통과로 보내지 않는다(§4.3 「답 칸의 규칙」). 기준은 요청이 칸을 읽은 때다. 읽은 뒤 보내기 전에 지워지는 틈은 남는다(§4.3 3번).
  - D3 에서 (c)나 「지금대로」를 고르면 로그인 거절은 저장된다. 막는 것이 그 답의 목적이다. 그때 이 줄은 로그인에 서지 않는다.
  - D1 이 「아니오」면 호출 경로에 남은 2~5 단계의 판정이 지금처럼 저장된다. 거절은 60초다. D2 가 (다)면 probe 의 판정이 그렇다. 강제 확인이 낸 그 단계의 거절도 같이 저장된다(§4.3). 그때 이 줄은 그 단계에 서지 않는다.
- 서버는 shim 이 쓴 문장을 읽어 갈래를 고르지 않는다. 갈래는 닫힌 생성자로 온다.
- 「모른다」를 다른 답으로 읽지 않는다. 모르는 것은 제 생성자를 갖는다.

## 4. 설계

### 4.1 단계마다 확인하는 사실과 옮겨 가는 곳

| 단계 | 사실 | 요청이 이미 알려 주는가 | 옮겨 가는 곳 |
|---|---|---|---|
| 1 probe | (가) endpoint 가 답한다 (나) shim 의 major 와 capabilities | (가)는 그렇다. 연결이 안 되면 그 요청이 `Transport_failed` 로 끝난다(`lib/keeper/keeper_sandbox_remote.mli:232-240`). (나)는 아니다. 서버가 이 답으로 wire major(`:1542`), acceptance frame(`:1543-1547`), 상자(`keeper_sandbox_shell_ir_target.ml:236`)를 고른다 | A2: 저장된 답이 없을 때만 돈다 |
| 2·3 `test -d` | root 폴더가 있다 | 그렇다. shim 이 요청마다 설정 root, 요청 root, cwd 를 풀고 포함 관계를 본 뒤 자식을 만든다(`lib/exec_shim/exec_shim.ml:295-332`, `:1897-1904`). 못 풀면 `shim_error` 문장으로 거절한다. 다만 「폴더인지」는 보지 않는다. root 자리에 파일이 있으면 자식의 `chdir` 에서 실패한다(`:1255`) | A1: 뺀다. B: 닫힌 생성자와 폴더 확인 |
| 4·5 `git`, `rg` | 도구가 payload PATH 에 있다 | 그 명령이 알린다. argv 맨 앞이 그 도구면 exit 127 과 영수증 `Exec_failed` 다(`exec_shim.ml:1284-1316`, `:1391`). 셸 안에서 부르면 exit 127 만 온다. 서버의 checkout 검사는 `git` 칸을 비운 채 보고한다(`lib/keeper/keeper_sandbox_remote_checkouts.ml:113-118`) | A1: 뺀다 |
| 6 `df` | 여유가 바닥 이상이다 | 아니다 | A1: 그대로. A2: 쓰기 권한일 때만 돌고, 통과만 60초 다시 쓴다. B: shim 이 요청 안에서 본다 |
| 7·8 로그인 | 로그인 재료가 있고 유효하다 | 아니다. 유효한지는 GitHub 에 물어야 안다. GitHub 를 쓰는 명령은 인증 실패를 스스로 알린다 | A1: 그대로(세 단계의 결과만 닫힌 갈래로). A2: D3 에 따라 |
| 9 `curl` | 8이 실패한 까닭이 망인지 로그인인지 | 해당 없음 | 8을 따라간다 |

- 「미리 묻지 않아도 되는 것」은 2~5 단계 넷이다. 이것만 지우는 것이 A1 이다.
- `masc_keeper_up` 은 지금처럼 모든 단계를 강제로 돌고 모든 코드를 이름으로 거절한다(`lib/keeper/keeper_turn_up_args.ml:640`).
  - 이 확인은 운영자가 Keeper 를 붙이거나 고칠 때만 돈다(`lib/keeper/keeper_turn_up.ml:66`, `lib/server/server_dashboard_http_keeper_api_post.ml:1234`).
  - 서버를 다시 띄워 Keeper 가 이어 돌 때는 지나지 않는다. 그 사이 `git`·`rg` 가 사라진 endpoint 는 명령 실패로만 보인다.
- login lane 은 시작할 때 probe 와 endpoint root 의 `test -d` 를 돌고(`lib/keeper/keeper_github_login_lane.ml:174`), Keeper root 를 만든 뒤 그 `test -d` 를 돈다(`:180`). 이 길은 바뀌지 않는다.

### 4.2 A1 층: 2~5 단계를 호출 경로에서 뺀다

- `perform_preflight` 의 호출 경로 판에서 `perform_workspace_preflight`, `perform_payload_tool_preflight`, 그리고 `perform_endpoint_preflight` 안의 `test -d` 를 뺀다. 강제 확인(`masc_keeper_up`)은 지금 함수를 그대로 쓴다.
  - 강제 확인의 판정은 지금처럼 캐시에 들어간다(`:2151-2152`). 그래서 `masc_keeper_up` 이 거절된 뒤 60초 안의 호출은 그 코드를 캐시에서 받는다. A1 은 이것을 바꾸지 않는다. A2 가 바꾼다(§4.3).
- 캐시, 두 수명, 열쇠는 건드리지 않는다. 새 상태가 없다.
- 한 번에 여는 연결은 probe, `df`, `test -s`, `gh auth status` 넷이다. 로그인 없는 endpoint 는 셋이다.

**같이 고쳐야 하는 것: 로그인 세 단계의 결과를 읽는 방식**

- 지금 `github_identity_intent`(`:2000-2015`)는 `test -s` 의 결과를 둘로 읽는다. exit 1 이면 「로그인을 준 적 없다」, 그 밖은 전부 「로그인이 있다」다. 전송 실패도 「있다」다. 주석은 이것을 일부러 고른 이유를 적는다. 「모른다」를 「로그인을 기대하지 않는다」로 읽으면 안 된다는 것이다(`:1989-1993`).
- 지금은 앞 단계가 막아 줘서 이 fallback 에 닿는 일이 드물다. `test -d` 를 빼면 닿는다. 없는 Keeper root 에서 이렇게 된다.
  1. `test -s` 요청을 shim 이 거절한다(전송 실패).
  2. 「로그인이 있다」로 읽고 `gh auth status` 를 보낸다. 같은 이유로 실패한다.
  3. `curl` 을 보낸다. 전송 실패는 exit 1 로 읽힌다(`lib/exec/sandbox_target.ml:38-40`).
  4. 거절 코드가 `remote_github_unreachable` 이 된다. runbook 은 이 코드에 「endpoint 의 망부터 고친다」고 적는다(`docs/operations/ssh-endpoints-runbook.md:506`). 운영자가 엉뚱한 곳을 고친다.
- 그래서 A1 은 이 결과를 세 갈래로 받는다.

```ocaml
type github_login_material =
  | Login_present                      (* test -s 가 0 으로 끝났다 *)
  | Login_absent                       (* 1 로 끝났다. 로그인을 준 적 없는 endpoint *)
  | Login_unread of { reason : string } (* 그 밖의 종료, 신호, 전송 실패. 읽지 못했다 *)
```

- `Login_unread` 는 `gh` 와 `curl` 을 돌리지 않고 `<lane>_preflight_unavailable` 로 거절한다. 이 코드는 지금도 「단계를 돌리지 못했다」는 뜻이다. `reason` 은 전송이 준 문장을 그대로 싣는다. 읽어서 갈래를 고르지 않는다.
- 주석이 지키려던 것은 그대로다. 「모른다」는 여전히 통과가 아니다. 달라지는 것은 「모른다」를 「있다」로 읽지 않는 것이다.
- 같은 fallback 이 뒤의 두 단계에도 있다. `test -s` 만 고치면 셋 가운데 하나만 고친 것이다.
  - `gh auth status`: `run_preflight_command` 는 「돌지 못했다」와 「돌았고 실패했다」를 같은 `Error string` 으로 돌려준다(`:1899-1925`). 부른 쪽은 둘 다 인증 실패로 보고 `curl` 로 간다(`:2103-2104`).
  - `curl`: `github_transport` 는 결과를 종료 상태로만 받는다(`:1957-1969`). 전송 실패는 exit 1 이 되고(`lib/exec/sandbox_target.ml:38-40`) 「API 가 답하지 않는다」로 읽힌다.
  - 그래서 `test -s` 가 통과한 직후 endpoint 가 끊기면 `remote_github_unreachable` 이 나온다(`:2106-2111`). `test -s` 만 세 갈래로 고친 A1 에서도 그렇다.
- A1 은 이 둘도 닫힌 갈래로 받는다.

```ocaml
type github_auth_status =
  | Auth_valid                            (* gh auth status 가 0 으로 끝났다 *)
  | Auth_refused of { detail : string }   (* gh 가 돌았고 0 이 아닌 값이나 신호로 끝났다 *)
  | Auth_unread of { reason : string }    (* 전송 실패. gh 의 답을 받지 못했다 *)

type github_transport =
  | Api_reachable
  | Api_unreachable of string
  | Probe_absent
  | Api_unasked of { reason : string }    (* 새 갈래. lane 이 결과를 전하지 못했다. curl 의 답을 받지 못했다 *)
```

- `Auth_unread` 와 `Api_unasked` 는 `Login_unread` 처럼 `<lane>_preflight_unavailable` 로 거절한다. `curl` 로 가는 것은 `Auth_refused` 일 때뿐이다. 지금과 같다.
- 세 단계는 runner 가 준 결과(`Ran`, `Transport_failed`)를 직접 `match` 한다. 오류 문장을 읽어 가르지 않는다.
- payload 시간 초과는 지금처럼 읽는다. `gh` 에서는 `preflight_unavailable` 이다(`:1907-1911`). `curl` 에서는 `Api_unreachable` 이다(exit 124). `Api_unasked` 는 lane 이 결과를 전하지 못한 경우(`Lane_unavailable`)만이다.
- 이 함수들은 `masc_keeper_up` 길에서도 쓰이므로 거기도 같이 바뀐다.

### 4.3 A2 층: probe 는 답이 없을 때만, 로그인 확인은 호출 경로 밖으로

**probe (D2)**

- 서버는 endpoint 마다 probe 답 한 칸을 이미 갖고 있다(`probe_answer`, `:119-125`, `:152-162`). 답이 없으면 `wire_major` 가 요청 전에 probe 를 돈다(`:909-923`). 실패한 probe 는 답을 저장하지 않는다(답은 성공 갈래 `:795` 에서만 쓴다).
- A2 는 이 칸에 담는 값을 바꾼다. 새 상태가 하나 생긴다. 「지운 횟수」다. 답과 한 값으로 묶어 같은 칸에 둔다. 필드 수는 그대로다. 규칙은 아래 「답 칸의 규칙」에 있다.
- 바뀌는 것은 셋이다.
  1. 호출 경로의 `check_preflight` 는 답이 있으면 probe 를 돌지 않는다. 답이 없으면 아래 규칙대로 묻고, 실패하면 그 코드로 거절한다. 요청을 보내기 전이라 Execute 는 지금처럼 「효과 시작 전」으로 보고한다(`lib/keeper/keeper_tool_execute_runtime.ml:602-606`).
  2. 답을 지우는 때를 둘 더한다. 근거는 「endpoint 가 답하지 않았거나, 서버가 믿는 것과 다르게 답했다」다.
     - 준비 확인을 켠 OpenSSH endpoint 로 보낸 요청이 payload 타임아웃이 아닌 실패로 끝나면 답을 지운다. `dispatch_failure` 의 다섯 갈래를 `match` 로 다 적는다(`Remote_timeout` 만 답을 둔다). 다음 호출이 probe 부터 다시 한다. guest 와 `Docker_exec` 의 답은 지금처럼 둔다.
     - 지우는 자리는 wire 에 쓰인 요청의 결과를 기록하는 곳이다(`record_dispatch`. 한 번 보내는 길 `:1676`, 대화형 길 `:1380`, `:1452`). 요청을 만들다 끝난 실패 셋(env, cwd, encode. `:1525`, `:1538`, `:1561`)은 그 자리를 지나지 않으므로 답을 지우지 않는다. `transport_failed` 함수에 걸면 이 셋까지 지우게 된다. 거기에 걸지 않는다.
     - `:1646` 도 `record_dispatch` 를 부르지만 지우는 자리가 아니다. 그 갈래(`Wire_not_sent`)는 guest 에서만 난다(`:1631-1633`). OpenSSH 의 요청은 늘 `Wire_answered` 로 온다(`:1612-1622`). guest 의 답은 지우지 않는다.
     - ssh 프로세스를 띄우지 못한 실패는 길마다 다르게 끝난다.
       - 한 번 보내는 길에서는 종료 상태 127 로 돌아온다(`lib/process/process_eio.ml:1109-1112`, `:1145-1156`). trailer 가 없는 실패로 기록된다(`keeper_sandbox_remote.ml:1688-1703`). 그래서 답을 지운다.
       - 대화형 길에서는 `Process_unavailable` 로 끝난다(`lib/keeper/keeper_sandbox_remote_stdio.ml:55-63`). `record_dispatch` 를 지나지 않는다. 답을 지우지 않는다. 자식 프로세스가 생기기 전의 실패다(`lib/process/process_eio.mli:327-328`). endpoint 는 아무 답도 하지 않았다.
       - 두 길을 맞추지 않는다. 한 번 보내는 길이 타입으로 받는 것은 종료 상태뿐이다(`keeper_sandbox_remote.ml:1613-1622`). 실패의 까닭은 stderr 문장으로만 온다. 문장으로 가르면 문자열 분류가 된다. 값은 다음 호출의 probe 하나다.
     - 실패한 probe 도 답을 지운다. 지금 실패한 probe 는 관찰 기록만 바꾸고 이미 있는 답은 그대로 둔다(`:773-775`, `:816-819`). 실패한 probe 는 실패한 요청과 같은 근거다. 이것을 빼면 `masc_keeper_up` 의 확인이 실패한 뒤에도 다음 호출이 낡은 답으로 요청부터 보낸다. 그 실패는 「효과 모름」으로 보고된다.
     - guest 는 답이 없을 때만 probe 를 돈다(`:909-923`, `:1331-1340`, `:1864-1875`). 답이 있는 채로 probe 를 도는 곳은 준비 확인 하나다(`:2037`). 그래서 guest 는 이 줄로 달라지지 않는다.
  3. 요청은 자리를 잡은 뒤에 칸을 한 번 읽고, 그 값으로 frame 을 만들어 보낸다. 답이 없으면 보내지 않고 **자리를 쥔 채** 묻는다(아래 규칙). 통과하면 칸에 쓰인 그 답으로 보낸다. 실패하면 보내지 않고 끝난다. 관찰은 `Request_not_sent` 다(`:1505` 의 처음 값 그대로). Execute 는 「시작 전」으로 읽는다(`keeper_tool_execute_runtime.ml:56`, `:1160`). 같은 호출의 다른 요청이 이미 돌았으면 지금처럼 「효과 모름」이다(`:65`).
     - 이 거절은 dispatch 로 기록하지 않는다. 답도 지우지 않는다. 보낸 것이 없다. 돌려주는 길은 요청을 만들다 끝난 실패와 같다(`:1525`). `transport_failed` 만 부르고 `record_dispatch` 는 부르지 않는다. 답은 실패한 probe 가 이미 지웠고, 그 실패는 probe 관찰에 남는다(`:773-775`). guest 의 `Wire_not_sent` 갈래(`:1642-1649`)는 dispatch 를 기록한다. 그 갈래를 그대로 베끼면 보내지도 않은 요청이 답을 지우고 지운 횟수를 올린다. 베끼지 않는다. 대화형 길은 지금도 기록 없이 `Probe_unavailable` 로 끝난다(`:1336`).
     - 지금 한 번 보내는 길은 frame 을 자리를 잡기 전에 만든다. major 와 acceptance 값도 칸을 따로 두 번 읽어 정한다(`:1542`, `:1546`). A2 는 순서를 바꾼다. 자리를 잡은 뒤 한 번 읽은 값으로 둘 다 정한다. 대화형 요청 길은 이미 이 순서다(`Stdio_request.with_lease`, `:1344-1368`: 자리를 잡고, 답을 읽고, frame 을 만든다).
     - 칸을 읽은 뒤 frame 을 쓰기 전에 다른 요청이 답을 지울 수 있다. 이 틈은 남는다. 그 요청은 이미 나가 있는 요청과 같은 처지다. 제 실패로 알린다.
     - 자리를 놓고 물으면, 다시 잡은 뒤 답이 또 없어졌는지 봐야 한다. 끝이 정해지지 않은 되풀이가 생긴다. 쥔 채 물으면 되풀이에 끝이 있다(아래 5번).
     - 값: 죽은 endpoint 에서 자리 8개가 probe 하나 동안 묶인다. 패킷을 버리는 host 면 약 10초고, 위쪽 끝은 `connect_timeout_sec + 5`초(기본 15초)다(`:615`, `:753`). 그 endpoint 로는 어차피 아무것도 보낼 수 없는 때다. 살아 있는 endpoint 에서는 연결 하나만큼이다.
     - 이 줄은 요청 길 둘에 다 들어간다. 한 번 보내는 길(`:1566-1568`)과 대화형 길(`with_lease`)이다. 대화형 길은 지금 보통 갈래로 묻는다(`run_probe`, `:1331-1340`). 아래 규칙으로 바꾼다. 그 길의 「probe 는 통과했는데 답이 없다」 갈래(`:1338-1340`)는 지금 거절이다. A2 에서는 5번대로 다시 묻는다.

**답 칸의 규칙**

endpoint 하나에 두는 것은 넷이다. 새로 생기는 것은 첫 줄의 「지운 횟수」 하나다.

| 무엇 | 지금 | A2 |
|---|---|---|
| 답 칸 | `probe_answer option Atomic.t`(`:152`) | 같은 `Atomic.t` 하나에 `{ erased : int; answer : probe_answer option }` 을 담는다. 바꿀 때는 값 전체를 `compare_and_set` 으로 바꾼다 |
| 마지막으로 끝난 probe | `probe_completion`(`:144`). 시작할 때의 번호와 결과 | 그대로 |
| 번호 | `probe_requests`(`:149`) | 그대로. 요청도 번호를 받는다 |
| probe lock | `probe_lock`(`:140`). probe 는 한 번에 하나만 돈다 | 그대로 |

사건마다 칸이 바뀌는 법은 이렇다.

| 사건 | 칸 | 잡는 lock |
|---|---|---|
| probe 시작 | 안 바뀐다. 그때의 `erased` 를 `e0` 로, 번호를 `requests_before_start` 로 적어 둔다 | probe lock |
| probe 통과 | `erased` 가 아직 `e0` 면 답을 쓴다. 다르면 쓰지 않는다. 확인과 쓰기는 `compare_and_set` 한 번이다 | probe lock |
| probe 실패 | 답을 지우고 `erased` 를 1 올린다 | probe lock |
| 요청이 답을 지우는 실패로 끝남(`Local_timeout`, `Transport_failed`, `Shim_refused`, `Trailer_disagreement`) | 답을 지우고 `erased` 를 1 올린다. 답이 이미 없어도 올린다 | 없음. `compare_and_set` 을 될 때까지 되풀이한다(`Lockfree_atomic.update`) |
| 요청이 성공하거나 payload 타임아웃으로 끝남 | 안 바뀐다 | 없음 |

- 지우기는 예외 없이 `erased` 를 올린다. 답이 없을 때 올리지 않으면, probe 가 도는 중에 난 요청 실패를 그 probe 의 통과가 덮는다. probe 는 대개 답이 없을 때 돈다.
  - probe 의 실패도 올린다. 올리지 않아도 지금 코드에서는 어긋나지 않는다. probe 는 lock 안에서만 돌아서(`run_probe_locked` 를 부르는 곳은 `:839` 하나다) 실패한 때에 도는 다른 probe 가 없다. 그래도 예외를 두지 않는다. 그 예외는 lock 에 기댄다. lock 을 뺀 모형에서 「올리지 않음」은 낡은 통과를 답으로 남겼고, 「올림」은 그러지 않았다(호출 둘, 답을 지우는 요청 하나, endpoint 가 한 번 뒤집힘. 177,058 상태와 208,086 상태다. §7 의 탐색보다 좁다. probe 가 겹쳐 돌면 상태가 빨리 늘어서다). 지우는 함수가 하나면 구현이 고를 것이 없다.
  - 지우는 함수는 하나다. 요청의 실패도 probe 의 실패도 같은 함수로 지운다. `compare_and_set` 을 될 때까지 되풀이한다(`Lockfree_atomic.update`).
- 지우기는 probe lock 을 잡지 않는다. probe 는 lock 을 쥔 채 길게는 `connect_timeout_sec + 5`초(기본 15초)를 돈다(`:826-840`, 시간 제한은 `:615`, `:753`). 지우기가 그 lock 을 기다리면 실패한 요청이 자리를 쥔 채 그만큼 선다.
- lock 없이도 지우기가 사라지지 않는 까닭은 칸이 하나여서다. 통과한 probe 의 「확인하고 쓰기」와 지우기는 같은 칸에 대한 `compare_and_set` 이다. 지우기가 먼저면 `erased` 가 달라져 쓰기가 포기한다. 쓰기가 먼저면 지우기가 그 답을 지운다.
- 늦게 끝난 성공은 칸을 바꾸지 않는다. 답을 되살리지도 않고, 도는 probe 를 무효로 만들지도 않는다. 답을 쓰는 것은 probe 의 통과뿐이다. 그 값은 다음 호출의 probe 하나다.
- 취소된 probe 는 지금처럼 기록을 남기지 않는다(`:146-148`). 칸도 바꾸지 않는다.
- probe 를 부르는 곳은 여섯이다. 어느 갈래로 묻는지가 다르다.

| 부르는 곳 | 지금 | A2 |
|---|---|---|
| 호출 경로의 `check_preflight` | 보통 갈래(`:2037`). 수명이 지나면 답이 있어도 돈다 | 아래 「묻는다」. 답이 있으면 돌지 않는다 |
| 준비 확인을 켠 OpenSSH 의 요청(길 둘) | 답이 없을 때 보통 갈래(`:909-923`, `:1331-1340`) | 아래 「묻는다」. 자리를 잡은 뒤에 한다 |
| `masc_keeper_up` | forced 갈래(`:2151` → `:2037`). 답이 있어도 돈다 | 그대로 |
| login lane(`keeper_github_login_lane.ml:174`) | 보통 갈래(`:2140` → `:2037`). 기다리는 동안 끝난 probe 가 있으면, 내가 오기 전에 시작한 것이어도 그 결과를 받는다(`:828-836`) | forced 갈래로 바꾼다. `check_endpoint_preflight` 가 `~force_probe:true` 를 넘긴다. 거절은 내가 온 뒤에 시작한 probe 의 것만 받는다(§3) |
| `observe_supported`(`:1864-1880`) | 답이 없을 때 보통 갈래. 실패하면 「아니오」다. 거절하지 않는다 | 그대로 |
| guest, 준비 확인을 끈 설정 | 답이 없을 때 보통 갈래. 실패해도 보낸다(`:909-923`) | 그대로 |

- 누가 돌리든 probe 는 위 표대로 칸을 쓰고 지운다. bootstrap 은 다른 프로세스라 서버의 칸에 닿지 않는다(`bin/dune:199-200`). bootstrap 도 `check_endpoint_preflight` 를 부른다(`bin/masc_exec_ssh_bootstrap.ml:776`). forced 갈래와 보통 갈래는 겹친 호출이 없으면 결과가 같다.
- login lane 을 forced 갈래로 바꾸는 것은 D2 가 (가)나 (나)일 때 넣는다. 답 칸과 상관없이 §3 의 「거절은 이 호출이 온 뒤에 물은 것」을 지키는 변경이다. (다)는 probe 거절을 60초 저장하므로 넣지 않는다.
- `observe_supported` 는 상자를 고를 때 칸을 따로 읽는다(`keeper_sandbox_shell_ir_target.ml:236`). 3번의 「자리를 잡은 뒤 한 번 읽기」와 다른 때다. 그 사이에 답이 바뀌면 서버가 고른 상자와 frame 의 답이 어긋날 수 있다. 그때는 shim 이 스스로 거절한다(§4.6 표의 둘째 줄). 그 거절이 답을 지운다. 이 읽기를 3번 안으로 옮기지는 않는다. 상자는 target 을 만들 때 정해야 한다.

호출이 답을 얻는 법(「묻는다」)은 이렇다.

1. 번호를 받는다. `check_preflight` 는 묻기 시작할 때 받는다. 요청은 runner 에 들어온 자리에서, 자리를 기다리기 전에 받는다.
2. 칸을 읽는다. 답이 있으면 그 답을 쓴다. probe 를 돌지 않는다.
3. 답이 없으면 probe lock 을 잡고 칸을 다시 읽는다. 답이 있으면 쓴다.
4. 아직 없고, 마지막으로 끝난 probe 가 실패였고, 내 번호보다 뒤에 시작했으면(`번호 < requests_before_start`, `:835` 의 비교) 그 실패로 거절한다.
5. 그 밖에는 probe 를 돈다. 실패하면 거절한다. 통과했고 답이 쓰였으면 그 답을 쓴다. 통과했는데 쓰이지 못했으면(도는 중에 지우기가 있었다) lock 을 쥔 채 5번을 다시 한다.

- 통과는 칸에서만 읽는다. 끝난 probe 의 기록에 남은 통과는 보낼 근거로 쓰지 않는다. 그 통과 뒤에 답이 지워졌을 수 있다.
- 실패에는 `erased` 조건이 없다. 「내 번호 뒤에 시작했다」만 본다. 그래서 probe 가 시작하기 전에 들어와 기다리던 호출 N개는 실패한 probe 하나를 같이 쓴다. 기다림이 N 에 따라 늘지 않는다.
- 5번의 되풀이에는 끝이 있다. 한 번 되풀이하려면 probe 가 도는 중에 요청 하나가 답을 지우는 실패로 끝나야 한다. 답이 없는 동안에는 새 요청이 나가지 않는다. 3번의 거절은 답을 지우지 않는다. 그런 요청은 이미 나가 있던 것뿐이고, 많아야 자리 수(기본 8)다. 한 호출이 제 손으로 도는 probe 는 많아야 1 + 자리 수 번이다(하나에 길게는 15초). lock 을 기다린 시간은 이 셈 밖이다. 이 끝은 글의 논증이다. 모형은 자리를 세지 않는다(§7).
- 번호를 호출이 아니라 요청마다 받는다. 한 호출이 요청을 여러 번 보낼 수 있어서다(§4.8). 호출이 들어온 때의 번호를 끝까지 쓰면, 둘째 요청이 첫 요청의 성공보다 먼저 난 실패로 거절될 수 있다.
- 새 코드는 셋이다. 칸의 `erased`, runner 가 받은 번호를 넘기는 인자(지금 번호는 `run_probe_coalescing` 안에서 받는다, `:824`), 3~5번을 하는 함수다. 이미 있는 forced 갈래(`:823-841`)는 기록의 통과도 돌려주므로 그대로 쓰지 못한다. 번호 비교(`:835`)만 같다.
- `masc_keeper_up` 은 지금의 forced 갈래를 그대로 쓴다. 요청을 보내지 않고 결과만 보고하기 때문이다. 그 뒤의 단계는 요청으로 나가므로 3번(자리를 잡은 뒤 읽기)을 지난다.
- 이 규칙에는 값이 있다. probe 가 도는 중에 들어온 호출은 그 probe 의 실패를 받지 못한다. 끝나기를 기다린 뒤 probe 를 하나 더 돈다(같이 기다린 호출끼리는 그 하나를 같이 쓴다). 죽은 endpoint 에서 이 값이 얼마인지는 §4.4 에 있다.
- `masc_keeper_up` 의 강제 확인이 통과하면 위 표대로 그 probe 가 답을 새로 쓴다. 실패하면 답을 지운다.
- guest(microVM)와 준비 확인을 끈 설정은 바뀌지 않는다. 이 둘은 `check_preflight` 를 지나지 않고, 답이 없을 때 probe 가 실패해도 지금처럼 가장 새 major 로 보낸다(`:909-923`). 2번의 「요청 실패가 답을 지운다」와 3번도 이 둘에는 넣지 않는다.
- D2 를 (나)로 고르면 답 칸은 바뀌지 않는다. 지운 횟수도, 2번의 지우기도, 3번도 없다. 호출 경로는 probe 를 돌지 않고, 답은 지금처럼 답이 없을 때 처음 묻는 곳(`wire_major`, 대화형 길, `observe_supported`)과 `masc_keeper_up`, login lane 에서만 쓰인다. 낡은 답(§4.6)은 그때까지 남는다. 죽은 endpoint 는 호출마다 제 요청으로 안다(§4.4).
  - (나)에서 요청 실패만 답을 지우게 하면 안 된다. 답이 없어진 다음 요청이 보통 갈래로 probe 를 돌고(`:909-923`), 지운 횟수가 없으니 지우기와 겹친 통과가 답으로 남는다. 이 절이 막으려는 순서다. 지우려면 (가)다.

**이것이 cooldown 이 아닌 이유**

- 시계가 없다. 답이 없는 동안에는 오는 호출마다(겹친 것끼리는 묶어서) 지금 물어본다.
- 지난 실패만으로 거절하지 않는다. 거절은 그 호출 뒤에 시작한 probe 가 실패했을 때만 나온다. endpoint 가 살아나면 바로 다음 호출의 probe 가 통과한다.
- 순서나 일정을 정하지 않는다. 디스크에 쓰지 않는다. 재시작하면 「답 없음」에서 시작한다.

**로그인 확인 (D3)**

- 초안은 「로그인은 login lane 사건으로만 바뀐다」고 봤다. 틀렸다. 사건 없이 바뀌는 길이 셋 있다.
  1. bootstrap CLI 가 서버 밖에서 `gh auth login --with-token` 을 돌린다(`bin/masc_exec_ssh_bootstrap.ml:636-688`). runbook 은 서버가 도는 동안 이것을 다시 돌리라고 한다(`ssh-endpoints-runbook.md:454-456`).
  2. Keeper 자신의 명령. `gh` 설정 폴더는 Keeper root 아래다(`:260`). Keeper 가 `gh auth` 를 돌리면 바뀐다.
  3. 토큰 만료와 취소. GitHub 쪽에서 일어난다(`bin/main_eio.ml:3227-3229` 가 PAT 를 받는다).
- 그래서 고를 수 있는 길은 셋이다.

| | 내용 | 얻는 것 | 잃는 것·남는 것 |
|---|---|---|---|
| (a) 사건을 늘린다 | 통과하면 다음 사건까지 믿는다. bootstrap 과 Keeper 의 `gh auth` 를 사건으로 만든다 | 읽기 호출 연결 0 | bootstrap 은 다른 프로세스다. Keeper 의 명령은 shim 안에서 돈다. 만료와 취소는 사건이 없다. 「믿는다」가 참이 될 수 없다 |
| (b) 호출 경로에서 뺀다 | 미리 확인하지 않는다. `gh`·`git` 원격 명령이 인증 실패를 스스로 알린다. `masc_keeper_up` 과 login lane 은 지금처럼 확인한다 | 읽기 호출 연결 0. 로그인 쪽에는 낡을 상태가 없다. 로그인 판정을 합치는 일도 없다 | 아래 「(b)가 잃는 것」 |
| (c) 호출 경로 밖에서 다시 확인한다 | 판정을 지금의 수명대로 쓴다. 읽기 호출의 통과는 300초, 쓰기 호출의 통과와 모든 거절은 60초다(`:1825-1843`). 낡았으면 호출은 그대로 보내면서 뒤에서 다시 확인한다. 다음 호출부터 새 판정을 쓴다 | 호출이 기다리지 않는다. 깨진 로그인을 지금과 같은 창(읽기 약 300초, 쓰기 약 60초)에 호출 하나를 더한 시간 안에 막는다 | 시계 둘이 남는다. 로그인 거절은 저장된다. 뒤에서 도는 일, 합치기, 세대 번호가 생긴다. 뒤에서 연결 2개를 쓴다. 읽기만 하는 Keeper 는 300초에 한 번, 쓰기 권한 호출이 이어지는 Keeper 는 60초에 한 번이다 |

- **(b)가 잃는 것.** 지금 이 확인이 주는 안전은 하나다. 「로그인을 준 endpoint 에서 그 로그인이 깨지면, 읽기는 300초·쓰기는 60초 안에 모든 도구를 이름 붙은 코드로 막는다」. 코드는 이것을 「identity 없이 일하는 Keeper 를 막는다」고 적는다(`:1989-1993`).
  - (b) 뒤에는 Keeper 가 계속 일한다. GitHub 를 쓰는 명령만 `gh`·`git` 의 문장으로 실패한다. `remote_github_identity_missing` 은 `masc_keeper_up` 에서만 나온다.
  - 로그인을 준 적 없는 endpoint 는 지금도 이 확인 없이 일한다(`:1972-1988`, #35412). 그러니 「로그인 없이 일하는 Keeper」는 이미 허용된 상태다. 잃는 것은 「깨졌다는 것을 일찍, 이름으로 안다」다.
  - shim 이 대신 질 수 있는가: 없다. 파일이 있는지는 shim 이 볼 수 있지만 그것은 거절 사유가 아니다. 유효한지는 GitHub 에 물어야 안다. 그 물음을 요청마다 넣으면 지금보다 느려진다.
- **권장은 (b)다.** 이 확인은 Gate 다. 없어도 틀린 기록이 남지 않는다. 깨진 로그인으로는 push 도 PR 도 되지 않기 때문이다. 다만 운영자가 일부러 둔 안전 태도를 바꾸는 일이라 D3 으로 묻는다. 이 태도를 지키려면 (c)다. (a)는 고르지 않는다.
- 규칙이 금지하는 길은 없다. (c)의 시계는 코드가 이미 「판정의 신선도일 뿐 권한도 정책도 아니다」라고 적어 둔 그 시계다(`:2144-2145`).
- **(c)의 쓰기 수명.** 지금 쓰기 호출이 기대는 로그인 판정은 60초다(`:1840`). (c)를 300초 하나로 만들면 쓰기 쪽 창이 다섯 배가 된다. (c)는 지금의 막음을 지키려고 고르는 답이다. 그래서 60초를 그대로 둔다. 300초 하나로 줄이는 것은 따로 정할 태도 변화다. 값은 쓰기 수명 설정이 B 층 뒤에도 남는 것이다(§7).
- `invalidate_preflight` 의 네 호출(`keeper_github_login_lane.ml:179, 195, 209, 220`)은 지키는 것이 다르다.
  - 그 파일의 `:195`, `:209`, `:220` 은 로그인이 바뀐 뒤 저장된 판정을 지운다. (b)에서는 저장된 로그인 판정이 없다.
  - 그 파일의 `:179` 는 로그인과 상관없다. Keeper root 를 만든 직후에 불린다(`keeper_github_login_lane.ml:175-180`). root 가 없을 때 저장된 거절을 지워서, 만든 뒤의 호출이 60초 더 거절되지 않게 한다.
  - A2 는 디스크 거절을 저장하지 않는다(아래 「디스크」). 강제 확인도 호출 경로가 저장하지 않는 거절은 캐시에 넣지 않는다(아래 「강제 확인이 캐시에 넣는 것」). D1 이 「예」, D2 가 (가)나 (나), D3 이 (b)면 강제 확인의 거절은 하나도 저장되지 않는다. root 가 없으면 `df` 요청은 shim 이 거절하므로 저장된 통과도 없다. 그래서 D1 이 「예」면 `:179` 의 호출이 지킬 `df` 판정은 없다.
  - D1 이 「아니오」면 `test -d <Keeper root>` 가 호출 경로에 남고, 그 거절은 캐시에 60초 저장된다(`:1840`, `:1845-1849`). login lane 이 root 를 만든 직후 그것을 지우는 것이 `:179` 다. 그때는 남긴다.
  - D2 가 (다)면 probe 거절이 캐시에 60초 저장된다. `:179` 는 login lane 의 probe 가 통과한 직후(`keeper_github_login_lane.ml:174`)에 불리므로 그 낡은 거절도 같이 지운다. 그때도 남긴다.
  - 정리하면 이렇다. `:195`, `:209`, `:220` 은 D3 이 (b)면 지운다. 함수와 `:179` 는 저장되는 거절이 하나도 없을 때만 지운다. D1 이 「예」, D2 가 (가)나 (나), D3 이 (b)일 때다. D3 이 (c)거나 「지금대로」면 넷을 모두 남긴다.
  - 읽기 수명 설정도 같은 조건에서만 지운다. 캐시에 통과가 남아 있으면 읽기 호출이 그 수명으로 다시 쓴다(`:1836-1839`). D1 이 「아니오」면 2~5 단계의 통과가, D2 가 (다)면 probe 의 통과가 그렇다.

**디스크 (B 층 전까지)**

- 쓰기 권한 호출은 앞 60초 안에 통과한 `df` 가 있으면 그것을 다시 쓴다. 없으면 `df` 연결 하나를 연다. **이 시계 하나는 B 층까지 남는다.**
- 거절은 저장하지 않는다(§3). `disk_low`, `disk_probe_failed`, `preflight_unavailable` 로 거절된 호출 다음의 쓰기 호출은 `df` 를 다시 돈다.
  - 값: 거절이 이어지는 동안 쓰기 권한 호출마다 `df` 연결 하나를 쓴다. 지금은 60초 동안 0개다. root 가 없을 때는 shim 거절이 probe 답도 지우므로 호출마다 연결 둘이다.
  - 받아들이는 이유: 거절된 호출은 어차피 일을 하지 못한다. 서버는 그 호출을 다시 보내지 않는다. 그래서 연결 수는 Keeper 가 부른 횟수를 넘지 않는다. 대신 디스크를 비우거나 root 를 만든 뒤 첫 호출이 바로 통과한다. 지금은 길게는 60초 더 거절된다.
  - 거절된 쓰기 호출이 주에 몇 건인지는 세지 않았다(§10).
- `MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC=0` 은 지금 캐시를 끈다는 뜻이다. A2 에서는 「쓰기 호출마다 `df` 를 돈다」가 된다.
- 같은 열쇠로 겹친 `df` 는 probe 와 같은 규칙으로 합친다. 통과는 먼저 시작한 `df` 의 것도 받는다. 60초 안의 통과를 다시 쓰는 것과 뜻이 같다. 거절은 내 호출 뒤에 시작한 `df` 의 것만 받는다.

**강제 확인이 캐시에 넣는 것**

- 지금 `check_preflight ~force:true` 는 캐시를 읽지 않지만(`:2148`), 낸 판정은 캐시에 넣는다(`:2151-2152`). 여덟 단계가 다 든 판정이다(`:2121-2138`). 호출 경로는 같은 열쇠로 그 캐시를 읽는다.
  - 열쇠는 endpoint identity, Keeper 이름, `gh_config_dir`, `injected_env` 다(`:1809-1810`). 두 길 다 `Keeper_sandbox_ssh.create` 로 endpoint 값을 만든다(`keeper_turn_up_args.ml:635`, `keeper_sandbox_shell_ir_target.ml:334`, `keeper_sandbox_remote_lane.ml:37`).
  - OpenSSH 의 `injected_env` 는 늘 빈 목록이다(`:261`). `gh_config_dir` 는 remote root 와 Keeper 이름에서 나온다(`:260`). identity 는 base path, endpoint 선언, `ssh_bin` 에서 나온다(`:188-190`, `:9-14`). 운영의 세 호출 자리는 `ssh_bin` 을 넘기지 않아 셋 다 기본값 `"ssh"` 다(`keeper_sandbox_ssh.ml:83-87`). 시험이 한 길에만 `?ssh_bin` 을 넘기면 열쇠가 달라진다.
  - 그래서 같은 Keeper 가 같은 endpoint 선언을 쓰면 열쇠가 같다. 다른 것은 선언을 찾는 이름이다. 강제 확인은 `masc_keeper_up` 이 받은 이름으로 찾는다(`keeper_turn_up_args.ml:626-627`). 호출 경로는 Keeper manifest 의 이름으로 찾는다(`keeper_sandbox_remote_lane.ml:33-34`, `keeper_tool_execute_runtime.ml:385`).
  - `masc_keeper_up` 이 endpoint 를 다른 것으로 바꾸는 호출이면 열쇠가 다르다. 그때는 캐시가 겹치지 않아 아래 두 순서가 생기지 않는다.
- A2 에서 이것을 그대로 두면 「거절은 저장하지 않는다」가 서지 않는다.
  - `masc_keeper_up` 이 `gh` 실패로 거절된다. 그 뒤 60초 안의 호출이 캐시에서 `remote_github_identity_missing` 을 받는다. D3 (b)의 「호출 때는 안 나온다」와 어긋난다.
  - `masc_keeper_up` 이 없는 Keeper root 로 거절된다. login lane 이 root 를 만든다. `:179` 를 지웠으면 그 뒤의 호출이 60초 더 거절된다.
- A2 부터 강제 확인은 캐시에 호출 경로와 같은 것만 넣는다. 호출 경로가 도는 단계의, 호출 경로가 저장하는 결과다.
  - 권장 조합(D1 「예」, D2 (가)나 (나), D3 (b))에서는 `df` 의 통과 하나다. 거절도, 다른 단계의 판정도 넣지 않는다.
  - 그 조합에서 캐시 값은 열쇠마다 「`df` 가 통과한 때」 하나가 된다. `preflight_verdict` 의 `(unit, string) result` 둘(`:1794-1797`)이 없어진다. 거절을 담을 자리가 타입에 없다.
  - 그 밖의 조합에서는 남은 단계의 판정이 지금 모양대로 캐시에 남는다(§7). 그때도 호출 경로가 돌지 않는 단계의 판정은 넣지 않는다. D3 이 (b)면 로그인 판정이 그렇다.
- 「아예 넣지 않는다」를 고르지 않은 까닭: `df` 의 통과는 누가 돌렸든 같은 사실이다. 넣지 않으면 `masc_keeper_up` 직후의 쓰기 호출이 `df` 연결 하나를 더 연다. 얻는 것이 없다.
- `masc_keeper_up` 의 결과는 달라지지 않는다. 여덟 단계를 돌고 모든 코드를 이름으로 거절한다. 달라지는 것은 그 판정이 뒤따르는 호출에 60초 동안 되풀이되지 않는 것이다. 값은 `masc_keeper_up` 이 통과한 직후의 호출이 남은 단계를 한 번 더 도는 것이다. 권장 조합에서는 0연결이다.

### 4.4 연결 수 (호출 경로, 호출 하나)

| 경우 | 지금 | A1 만 | A1 + A2 (D2 가, D3 b) |
|---|---|---|---|
| 읽기 도구, 판정이 신선함 | 0 | 0 | 0 |
| 읽기 도구, 300초 지남 | 7~8 | 3~4 | 0 |
| 쓰기 권한, 60초 안 | 0 | 0 | 0 |
| 쓰기 권한, 60초 지남 | 7~8 | 3~4 | 1 (`df`) |
| 서버가 그 endpoint 로 보내는 첫 호출 | 확인에 포함 | 확인에 포함 | probe +1 |
| 앞 요청이 실패한 뒤 첫 호출 | 캐시대로 | 캐시대로 | probe +1 (겹친 호출은 하나를 같이 씀) |
| 없는 Keeper root | 3 (probe, `test -d` 둘) 뒤 거절. 60초 저장 | 3 (probe, `df`, `test -s`) 뒤 `preflight_unavailable`. 60초 저장 | 읽기: 요청 1 (shim 거절). 쓰기: `df` 1 에서 `preflight_unavailable`. 저장하지 않는다. 둘 다 shim 거절이 답을 지워서 다음 호출부터 probe 1 이 앞에 붙는다. 같은 endpoint 의 다른 Keeper 도 그렇다(§4.5) |
| endpoint 가 답하지 않음 | 아래 | 지금과 같음 | 아래 |

- 「읽기 도구」는 Read, Grep, `intent` 가 없거나 `auto` 인 Execute 다. 미디어 읽기는 읽기지만 쓰기 권한으로 불러서 `df` 를 연다(§11).
- `df` 횟수는 「앞 60초 안에 `df` 가 없던 쓰기 권한 호출 수」다. 지금은 읽기 호출이 시작한 확인도 쓰기 판정을 같이 채운다(`:1794-1802`). A2 에서는 읽기 호출이 `df` 를 돌리지 않는다. 그래서 재생의 「쓰기 확인 5,194회」를 그대로 옮길 수 없다. 장부의 쓰기 도구 12,699건(Execute 9,090 + Edit 1,383 + Write 2,226)도 위쪽 끝이 아니다. 장부에 없는 쓰기 권한 호출자 넷(§1.2)이 더 있다. 같은 재생에 이 규칙을 넣어 다시 세야 한다.

**endpoint 가 답하지 않을 때 (기본값 `connect_timeout_sec` 10초, 자리 8개, 패킷을 버리는 host. Keeper 11개가 3개씩 나란히 불러 33건)**

| 설계 | 한 batch 가 기다리는 시간 | 자리 |
|---|---|---|
| 지금 | 겹친 probe 하나, 약 10초. 그 뒤 60초 동안은 Keeper 마다 바로 거절 | 쥐지 않는다 |
| 초안(v1) | 호출마다 연결 셋(`test -s`, `gh`, `curl`). 99 × 10 ÷ 8 ≈ 124초. batch 마다 되풀이 | 연결마다 10초씩 쥔다 |
| A2, D2 (나): probe 를 그냥 뺀다 | 호출마다 제 요청으로 안다. 33 × 10 ÷ 8 ≈ 41초(다섯 차례로 끊기면 50초). batch 마다 되풀이 | 호출마다 10초씩 쥔다 |
| A2, D2 (가): 답이 없을 때만 probe | 처음 부딪힌 8건은 제 요청으로 약 10초. 그때 이미 들어와 있던 25건은 probe 하나를 같이 써서 약 20초. 그 뒤로는 호출마다 10~20초다(돌고 있는 probe 를 기다린 뒤 하나 더). probe 가 도는 중에 들어온 호출은 batch 가 처음 부딪힌 때부터 세어 30초 근처에 끝난다 | 두 차례 쥔다. 요청을 보낸 8건이 약 10초, 쥔 채 다시 묻는 8건이 약 10초다. 답이 없는 채로 들어온 호출은 쥐지 않는다 |

- (가)의 「10~20초」는 4번의 번호 비교에서 나온다(§4.3. `:835` 와 같은 비교다). probe 가 도는 중에 들어온 호출은 그 실패를 받지 못한다. 끝나기를 기다린 뒤 probe 를 하나 더 돈다. Keeper 들의 턴은 따로따로 들어온다. 그래서 답이 없는 동안 probe 가 줄줄이 이어지고, 호출 하나는 10~20초를 기다린 뒤 거절된다.
- 「약 10초」는 ssh 가 `ConnectTimeout` 으로 끝나는 때다(`:399`). probe 를 감싼 시간 제한은 `connect_timeout_sec + 5`초(기본 15초)다(`:615`, `:753`). 연결은 됐는데 그 뒤가 멈추는 host 면 probe 하나가 15초까지 간다. 그때 위 셈의 10 은 15 가 된다.
- 지금보다 나빠지는 점이다. 지금은 죽은 endpoint 에 Keeper 마다 60초에 한 번 약 10초를 기다리고, 나머지 호출은 바로 거절된다. (가)는 호출마다 10~20초를 기다린다. 거절을 저장하지 않는 값이다.
- 한 batch 의 fiber 들이 번호를 받는 순서는 실행해 보지 않았다. 그 순서에 따라 10초 쪽인지 20초 쪽인지가 갈린다(§11).
- 살아 있는 endpoint 에서는 값이 하나 더 있다. 요청 실패가 probe 와 겹치면 그 probe 의 통과는 쓰이지 않고, 묻던 호출이 probe 를 한 번 더 돈다. 겹친 실패 하나에 연결 하나다. 많아야 자리 수만큼이다(§4.3).
- 이 셈은 코드의 기본값으로 한 것이다. 운영 값과 죽은 host 의 모양(패킷을 버리는지 바로 끊는지)은 확인하지 않았다. 바로 끊는 host 는 훨씬 짧다.

### 4.5 호출 때 달라지는 것

| 일 | 지금 호출 때 | 뒤 호출 때 | 효과 판정(Execute) | 층 |
|---|---|---|---|---|
| 없는 endpoint root, 없는 Keeper root | `<lane>_root_missing`, `<lane>_keeper_root_missing` | 읽기: shim 문장 `remote_ssh_path_jail_violation: cannot resolve …`(`Shim_refused`). 쓰기: `<lane>_preflight_unavailable`(reason 에 같은 문장) | 지금 「시작 전」. 뒤에는 읽기 길이 「모름」(`keeper_tool_execute_runtime.ml:53-66`). Keeper 는 「효과가 났을 수 있으니 살펴보라」를 받는다(`:1166-1168`). 실제로는 shim 이 자식을 만들기 전에 거절했다 | A1. B 가 되돌린다 |
| root 자리에 파일 | 같은 코드 | 자식의 `chdir` 실패. exit 127 | 「모름」 또는 결과 관찰 | A1. B 가 되돌린다 |
| `git`·`rg` 없음 | `remote_git_unavailable`, `remote_ripgrep_unavailable` | argv 맨 앞이면 exit 127 과 `Exec_failed`. 셸 안이면 exit 127. Grep 은 `…_read_failed … exit=127`(`lib/keeper/keeper_sandbox_read_backend.ml:200-204`). 서버의 checkout 검사는 거절 대신 `git` 칸이 빈 행을 낸다 | 결과 관찰 | A1 |
| endpoint 가 답하지 않음 | `<lane>_endpoint_unreachable`(probe) | 답이 없는 동안: 같은 코드, 보내기 전 거절. 답이 있을 때 처음 부딪힌 호출: 그 요청의 전송 실패(「ssh client exited 255」, `:589`) | 앞은 「시작 전」. 뒤는 「모름」 | A2 |
| shim major 가 다름 | `remote_shim_version_skew`(probe) | 처음 부딪힌 요청은 version error 로 실패. 그다음부터 probe 가 같은 코드로 거절 | 앞은 「모름」, 뒤는 「시작 전」 | A2 |
| 로그인이 깨짐 | `remote_github_identity_missing`, `remote_github_unreachable` | D3 (b): 호출 때는 안 나온다. `gh`·`git` 의 실패로 보인다 | — | A2 |
| 단계의 전송 실패 | `<lane>_preflight_unavailable`(2~8 단계 어디서든) | 남은 단계(`df`)에서만 | 「시작 전」 | A1·A2 |
| 디스크 | `<lane>_disk_low`, `<lane>_disk_probe_failed` | 그대로(쓰기 권한) | 「시작 전」 | — |
| 요청을 여러 번 보내는 호출(`Sequence`, `Pipeline`)에서 디스크가 도중에 바닥 아래로 내려감 | 첫 요청 전에 한 번 본다(60초 안이면 저장된 통과를 쓴다). 도중에는 보지 않는다 | B 층: 요청마다 본다. 앞 단계가 실행된 뒤 뒤 단계가 `Refused_disk_low` 로 거절된다 | 「모름」. 실행된 단계와 보내지 않은 단계가 섞인다(§4.8) | B |

- Write·Edit 은 실패 분류가 바뀐다. 지금 준비 확인 거절은 `Dependency_unavailable` 이다(`lib/keeper/keeper_tool_filesystem_remote_write.ml:519-523`). 뒤에는 쓰기 길이 `df` 에서 먼저 걸리므로 대개 그대로다. `df` 값이 신선한 60초 안에 root 가 사라지면 `Runtime_failure` 로 온다(`:397-404`). 로그 수준이 Warn 에서 Error 로 바뀐다(`lib/tool_types/tool_result.ml:46-52`).
- lane 상태 도구와 대시보드의 `last_dispatch` 는 뜻이 바뀐다. 지금은 준비 단계도 dispatch 로 적힌다(`:1676`). 그래서 이 칸이 자주 `gh auth status` 같은 확인 명령을 가리킨다. 뒤에는 payload 를 가리킨다.
- 재부팅 관찰(`boot_id`)과 release 차이 WARN 은 probe 에 실려 온다. A2 뒤에는 probe 가 드물어 이 칸이 덜 자주 바뀐다. 이 두 값으로 행동을 고르는 코드는 없다(`rg` 로 확인. 만드는 곳 `:693`, 표시하는 곳 `lib/keeper/keeper_tool_lane_status.ml:89-93`, `lib/server/server_dashboard_http_infra_sandboxes.ml:227-234`).
- 없는 root 에서 읽기 호출은 shim 거절이 답을 지우므로 호출마다 probe 하나와 요청 하나를 쓴다. 고칠 때까지 그렇다.
- 답은 endpoint 의 모든 Keeper 가 같이 쓴다(`:152-162`. 칸은 endpoint 정체성마다 하나다, `:193-199`). 그래서 한 Keeper 의 요청이 답을 지우면, 같은 endpoint 의 다른 Keeper 도 다음 호출에 probe 하나를 더 낸다(겹친 호출은 하나를 같이 쓴다).
  - `Shim_refused` 한 갈래(`:1725-1728`)에 「endpoint 가 바뀌었다」와 「이 요청이 잘못됐다」가 섞여 있다. root 밖 cwd(`lib/exec_shim/exec_shim.ml:305-314`), Effect 상자를 만들다 난 오류(`effect_box_error`, `exec_shim.ml:1011`), 한 Keeper 만 root 가 없는 경우가 뒤쪽이다.
  - host 쪽에서 출력을 담다 실패한 일(`binary_stdout_capture_failed`, `:1684-1686`)도 `Transport_failed` 로 기록돼 답을 지운다. endpoint 탓이 아니다.
  - A2 는 이 값을 받아들인다. 갈래를 나누려면 shim 이 이유를 생성자로 줘야 한다. 그것은 B 층이다(§4.8). 지금의 문장을 읽어 가르면 문자열 분류기다.
  - 크기는 재지 않았다. 위쪽 끝은 「그런 실패 하나에 probe 하나」다. probe 하나는 연결 하나다(어림 0.3~0.5초. 연결 하나의 값은 따로 잰 적이 없다). 답을 지우는 실패가 주에 몇 건인지는 장부에서 세지 않았다(§10).

### 4.6 probe 답이 낡는 문제

- 지금은 확인 한 번마다 probe 가 답을 덮어쓴다(`:2036-2037` → `:795`). 그래서 답이 낡아도 바쁜 Keeper 에서는 길어야 60~300초고, 쉬던 Keeper 는 다음 호출이 다시 묻는다.
- A2 뒤에는 답이 다음 넷에서만 새로 쓰인다. 서버가 그 endpoint 로 보내는 첫 호출, 실패한 요청이나 실패한 probe 다음 호출, `masc_keeper_up`, login lane.
- 서버가 도는 동안 endpoint 의 shim 을 바꾸면 이렇게 된다.

| 바뀐 shim 이 하는 일 | 결과 |
|---|---|
| 서버가 보낸 major 를 모른다 | version error 로 거절한다. 답이 지워지고 다음 호출이 새로 묻는다. 호출 하나를 잃는다 |
| 서버가 믿는 상자를 못 만든다(`observe_unsupported`, `effect_box_unsupported`) | shim 이 스스로 거절한다(`exec_shim.ml:2009`). 답이 지워지고 새로 묻는다 |
| 서버가 모르는 능력을 새로 갖췄다 | 서버가 쓰지 않을 뿐이다. 관측 명령은 judge 로 간다 |
| Effect 상자를 모르는 옛 shim(#55599 이전)이다 | **거절하지 않고 Effect 를 상자 없이 돌린다.** 서버는 알 길이 없다 |

- 넷째가 남는 구멍이다. 지금 서버는 답의 `effect_box` 를 보지 않는다(아래). 그래서 지금은 옛 shim 이면 답이 새것이든 낡았든 Effect 가 늘 상자 없이 돈다. 창의 길이와 상관없다.
- A2 가 바꾸는 것은 서버가 낡은 답을 들고 있는 시간이다. 지금은 길어야 60~300초다. A2 뒤에는 다음 실패나 재시작까지다. 서버 쪽 gate 가 들어오면 그 시간만큼 gate 가 낡은 답을 본다.
- 이 구멍에 기대는 코드는 아직 main 에 없다. effect-mode RFC 3층 (b)가 「probe 에 `effect_box` 가 없으면 Effect 를 보내지 않는다」를 정했지만(`docs/rfc/RFC-effect-mode-stays-inside-the-keeper-root.md:164`, `:235`) 서버 쪽 확인은 아직 들어오지 않았다(`rg effect_box lib/keeper lib/server` 0건).
- 그래서 이렇게 정한다.
  - A2 는 전제 하나를 적는다. **서버가 도는 동안 bootstrap 에 더 옛 shim 을 넘기지 않는다.**
    - bootstrap 은 돌 때마다 `--shim` 으로 받은 파일을 조건 없이 다시 깐다(`bin/masc_exec_ssh_bootstrap.ml:773`).
    - runbook 의 한 창 절차는 서버를 멈추고 서버와 shim 을 같이 바꾼다(`ssh-endpoints-runbook.md:444-454`). 그런데 3번은 서버를 띄운 뒤에 Keeper 마다 bootstrap 을 다시 돌린다(`ssh-endpoints-runbook.md:455`). 서버가 도는 동안에도 shim 은 다시 깔린다.
    - 그러니 「서버가 도는 동안 shim 을 바꾸지 않는다」는 지킬 수 없는 전제다. 지킬 수 있는 것은 「더 옛 것을 넘기지 않는다」다.
    - 이 전제는 코드가 지켜 주지 않는다. runbook 에 적는 약속이다. 코드로 막는 것은 B 층의 major 다(§4.8).
  - effect-mode 3층 (b)를 만들 때는 저장된 답을 「지금의 사실」로 읽지 않는다. 새 shim 은 상자를 못 만들면 스스로 거절하므로, 그 gate 가 막아야 하는 것은 「상자를 모르는 shim」뿐이다. 그것은 B 층의 major 가 요청마다 막는다(§4.8).
  - build-identity RFC D4 는 「첫 dispatch 전 probe 에서」 신원을 견준다(`docs/rfc/RFC-host-and-shim-share-one-build-identity.md:122`). A2 뒤에는 그 비교가 위 넷에서 돈다. 어긋나지 않는다. 다만 도는 중에 바뀐 shim 을 probe 만으로는 못 잡는 것은 그 RFC 도 같다. 거기서 정할 일이라 여기서는 적기만 한다.

### 4.7 워크어라운드 점검

저장소의 거부 기준으로 층마다 봤다.

- 보이게만 하고 안 고침: 아니다. 단계를 지운다.
- 문자열 분류기: 넣지 않는다. A 층은 shim 의 거절 문장을 읽어 `root_missing` 으로 바꿔 부르지 않는다. 문장은 그대로 전달하고, 이름은 B 층의 생성자가 준다.
- fallback 해석: 지금 코드에 하나 있다. 「읽지 못했다」를 「로그인이 있다」로 읽는다. 앞 단계를 빼면 이것이 첫 판단이 된다. 같은 fallback 이 `gh` 와 `curl` 단계에도 있다. A1 이 세 단계를 모두 닫힌 갈래로 받는다(§4.2). 하나만 고치면 M곳 중 K곳이다. 초안은 이 항목을 빠뜨렸다.
- cap·cooldown·dedup: 새로 넣지 않는다. 지금의 「거절 60초 저장」이 사실상 cooldown 이다. A2 는 이것을 호출 경로의 probe 와 `df` 에서 걷어 내고, 겹친 것을 하나로 합치는 것(지금 있는 규칙)만 남긴다. 값은 §4.3 「디스크」와 §4.4 에 적었다.
- catch-all: `dispatch_failure` 다섯 갈래와 B 층의 boundary 를 `_ ->` 없이 적는다.
- 답을 지우는 갈래: `Shim_refused` 한 갈래에 「endpoint 가 바뀌었다」와 「이 요청이 잘못됐다」가 섞여 있다. A2 는 문장으로 가르지 않고 둘 다 답을 지운다. 값은 같은 endpoint 의 다른 Keeper 가 다음 호출에 내는 probe 하나다(§4.5). 크기는 재지 않았다. B 층의 생성자가 생기면 갈래를 나눈다.
- 「실패하면 답을 지운다」가 retry·cooldown·repair 인가: 아니다. 호출을 다시 보내지 않는다. 시간을 기억하지 않는다. 상태를 고쳐 쓰지 않고 버린다.
- 새 상태: A2 가 더하는 것은 답 칸의 「지운 횟수」 하나다. 시계가 아니다. 순서만 센다. 디스크에 쓰지 않는다. 행동을 고르는 데 쓰지 않는다. 지워진 뒤에 낡은 통과가 답으로 쓰이는 것을 막는 데만 쓴다. 이것이 없으면 「통과 → 지움 → 낡은 통과가 다시 쓰임」을 막을 길이 lock 뿐인데, 지우기가 probe lock 을 기다릴 수는 없다(§4.3).
- M곳 중 K곳: A1 은 여덟 단계 가운데 넷을 지운다. A2 는 probe 와 로그인을 호출 경로에서 떼고, `df` 의 60초 하나를 남긴다. 남는 하나는 B 층이 지운다. 새로 생기는 시계는 없다.
- 판정: A1 은 워크어라운드가 아니다. A2 도 아니다. 다만 A2 의 D3 은 구조가 아니라 안전 태도의 결정이다. 운영자가 (c)를 고르면 시계 둘(읽기 수명, 쓰기 수명)이 남고, 그것은 이 RFC 가 지우지 못한 것으로 적어야 한다.

### 4.8 B 층: 요청 안에서 확인하고 닫힌 생성자로 거절한다

```ocaml
(* lib/exec_ssh_protocol/exec_ssh_protocol.mli *)
type major = V4          (* V2 와 V3 을 지운다 *)

type request =
  { ...
  ; min_free_kib : int option
    (* Some n: 요청 root 가 놓인 파일 시스템의 여유가 n KiB 아래면 실행하지 않는다.
       None: 보지 않는다(읽기 권한) *)
  }

type execution_boundary =
  | ...                                  (* 지금의 일곱 *)
  | Refused_config_root_unresolved       (* 이 host 의 root 를 못 풀었거나 폴더가 아니다 *)
  | Refused_request_root_unresolved      (* 요청 root 를 못 풀었거나 폴더가 아니다 *)
  | Refused_cwd_unresolved               (* cwd 를 못 풀었거나 폴더가 아니다 *)
  | Refused_disk_low of { available_kib : int; floor_kib : int }
  | Refused_disk_unread                  (* statvfs 가 실패했다 *)
```

- shim 은 jail 확인 자리(`exec_shim.ml:295-332`, `:1897-1904`)에서 이 생성자를 고른다. 자식을 만들기 전이다. 지금은 `realpath` 만 보므로 폴더인지 보는 `stat` 하나를 더한다. root 밖으로 나가는 경로(`escapes`)는 지금처럼 `Refused` 다.
- 디스크 값은 요청 root 에 `statvfs` 를 불러 `f_bavail × f_frsize` 로 얻는다. `df -Pk` 의 「Available」 칸과 같은 양이고 같은 파일 시스템이다(지금 `df` 도 Keeper root 를 본다). 바닥 값은 서버가 요청에 싣는다(`MASC_KEEPER_SSH_PREFLIGHT_DISK_FREE_MIN_KIB`). shim 은 숫자를 정하지 않는다.
- `statvfs` stub 은 새로 쓴다. shim 이 싣는 C 파일은 지금 `/` 의 `f_flag` 만 읽는다(`lib/exec_shim/agent_stub.c:86-87`, `:131-132`). 헤더와 libc 심볼은 이미 링크된다.
- decoder 는 전체 함수다. 모르는 boundary 는 지금처럼 `Error` 다(`lib/exec_ssh_protocol/exec_ssh_protocol.ml:513-523`). `refused_disk_low` 에 숫자 둘 가운데 하나라도 없으면 `Error` 다. 기본값으로 채우지 않는다.
- 서버는 생성자를 지금 쓰는 코드에 `match` 로 잇는다.

| 생성자 | 운영자에게 보이는 코드 |
|---|---|
| `Refused_config_root_unresolved` | `<lane>_root_missing` |
| `Refused_request_root_unresolved` | `<lane>_keeper_root_missing` |
| `Refused_cwd_unresolved` | `<lane>_cwd_missing`(새 코드) |
| `Refused_disk_low { available_kib; floor_kib }` | `<lane>_disk_low: … available_kib=… minimum_kib=…`(지금과 같은 문장) |
| `Refused_disk_unread` | `<lane>_disk_probe_failed` |

- 이 다섯은 shim 의 부모가 자식을 만들기 전에 고른다. 그래서 Execute 는 이 영수증을 「시작 전」으로 읽는다. 지금은 `shim_error` 가 있는 영수증을 모두 「모름」으로 읽는다(`keeper_tool_execute_runtime.ml:53-66`). Write·Edit 은 `Dependency_unavailable` 로 돌아온다. A1 이 잃은 것(§4.5 첫 두 행)을 B 가 되돌린다.
- 이 다섯으로 끝난 요청은 probe 답을 지우지 않는다. shim 이 요청을 읽고 제 이유를 생성자로 답했다. 「endpoint 가 바뀌었다」는 근거가 아니다. 서버는 답을 지울지 고를 때 영수증의 boundary 를 같이 `match` 한다. A2 가 받아들인 값(§4.5) 가운데 없는 root 와 없는 cwd 의 몫이 여기서 사라진다. root 밖 cwd 와 상자 오류는 지금처럼 문장으로 오고 답을 지운다.
- 한 호출이 요청을 여러 번 보낼 수 있다. Execute 의 `Sequence` 는 단계마다 요청 하나를 보낸다(`lib/exec/exec_dispatch.ml:1075-1102`). `Pipeline` 도 OpenSSH 에서는 stage 마다 요청 하나다. OpenSSH target 에는 pipeline runner 가 없다(`lib/keeper/keeper_sandbox_shell_ir_target.ml:143-144`, `:368`, `lib/exec/sandbox_target.ml:148`). 그래서 stage 를 차례로 돌리고 앞 stage 의 출력을 다음에 넘긴다(`exec_dispatch.ml:474-503`, `:934`).
  - B 층에서는 앞 요청이 실행된 뒤 다음 요청이 `Refused_disk_low` 로 거절될 수 있다. 지금은 준비 확인이 호출마다 한 번, 첫 요청 전에 막는다(`keeper_sandbox_shell_ir_target.ml:346-349`).
  - 그 호출은 「시작 전」이 아니다. `command_observation` 은 「보내지 않은 단계 + 실행된 단계」를 「효과 모름」으로 합친다(`keeper_tool_execute_runtime.ml:53-66`). 새 생성자의 영수증 하나는 「시작 전」으로 세되, 이 합치기를 그대로 탄다.
- `masc_keeper_up` 의 디스크 확인도 같은 길로 간다. `true` 를 `min_free_kib` 와 함께 보내는 요청 하나다. `df` 출력을 읽는 코드(`:2024`, `:2068-2086`)를 지운다.
- 지우는 것: `preflight_cache`, `cached_preflight`, `store_preflight`, `preflight_verdict`, `For_testing.clear_preflight_cache`, `MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC`. 옛 값을 읽어 주는 코드는 만들지 않는다.
  - 이 목록은 호출 경로에 시계로 되풀이하는 단계가 하나도 남지 않을 때만 선다. D1 이 「예」, D2 가 (가)나 (나), D3 이 (b)일 때다. 그 밖에는 남은 단계가 이 캐시를 쓴다(`:1825-1849`). 그때 B 층은 `df` 단계와 `df` 읽는 코드만 지운다(§7).
- 남는 것: `MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED`(전체 스위치), `MASC_KEEPER_SSH_PREFLIGHT_DISK_FREE_MIN_KIB`(바닥 값).
- 바닥 아래에서 `request_effect` 로 보낸 명령은 지금도 거절된다. B 층 뒤에도 같다.

**major 를 올려야 하는 이유 (D4)**

- 섞인 짝은 돌리면 안 된다.
  - 새 서버 + 옛 shim: 옛 shim 은 요청 필드를 이름으로 찾고, 모르는 키를 거절하는 코드가 없다(`exec_ssh_protocol.ml:360-430`). `min_free_kib` 를 무시하고 실행한다. 바닥 확인이 조용히 빠진다.
  - 옛 서버 + 새 shim: 옛 서버는 새 boundary 를 못 읽는다. 그 거절은 전송 오류로 보이고 Execute 는 「모름」을 낸다. 실행은 안 됐다.
- 초안은 「build-identity L3 뒤에 넣으면 버전 코드가 없어도 된다」고 했다. 틀렸다. L3 의 신원 비교도 probe 에 선다. §4.6 대로 probe 답은 낡을 수 있다. 서버가 도는 동안 옛 shim 을 다시 깔면 L3 뒤에도 첫째 짝이 생긴다.
- 낡은 답과 상관없이 옛 shim 이 스스로 거절하게 만드는 것은 frame 의 major 뿐이다. shim 은 모르는 major 를 자식을 만들기 전에 거절한다(`exec_ssh_protocol.ml:355-358`, version error). 그래서 B 층은 major 를 올린다.
- `V4` 하나만 남긴다. V2 와 V3 을 지우면 컴파일러가 그 갈래를 쓰던 곳을 모두 가리킨다. 서버는 `V4` 로만 보내고, probe 가 `V4` 가 아닌 endpoint 는 `remote_shim_version_skew` 로 거절한다.
  - 이것으로 §4.6 의 넷째 구멍도 닫힌다. Effect 상자를 모르는 shim 은 `V4` frame 을 받지 못한다.
  - microVM guest 의 shim 은 서버 host 에서 마운트되고 hello 에서 신원을 견준다(`lib/exec_ssh_protocol/exec_ssh_protocol.mli:486-490`). 같이 바뀐다.
- 값: 서버와 endpoint shim 을 한 창에서 같이 바꿔야 한다. runbook 이 Effect 상자 때 이미 적은 절차다(`ssh-endpoints-runbook.md:438-456`). 새 부담은 아니지만 이번부터 예외가 아니라 규칙이 된다. 그 절차의 3번은 서버를 띄운 뒤에 bootstrap 을 돌린다(`ssh-endpoints-runbook.md:455`). 그 사이 옛 shim 이 남은 endpoint 는 probe 가 `V4` 를 답하지 않으므로 `remote_shim_version_skew` 로 거절된다. 돌리지 않고 거절한다. 지금 mli 는 「한 release 떨어진 서버와 shim 도 말이 통해야 한다」고 적는다(`lib/exec_ssh_protocol/exec_ssh_protocol.mli:32-38`). 이 문장을 버리는 결정이다.
- 다른 길: V3 과 V4 를 같이 읽고, `min_free_kib` 가 있는 요청만 V4 로 보낸다. 읽기는 옛 shim 에서도 돈다. 대신 옛 shim 으로 가는 쓰기는 거절해야 하고(조용히 바닥을 빼면 안 된다), §4.6 의 넷째 구멍은 남는다.
- 이 순서는 build-identity L3 와 무관하다. 어느 쪽이 먼저 가도 된다.

## 5. 왜 닫히나

| 지금 느린 길 | 닫는 곳 |
|---|---|
| 읽기 호출이 300초마다 7~8 연결 | A1 에서 3~4, A2 에서 0 |
| 쓰기 호출이 60초마다 7~8 연결 | A1 에서 3~4, A2 에서 1, B 에서 0 |
| Write 호출의 57% 가 확인을 치름 | 같음 |
| 캐시가 낡은 때 겹친 호출이 단계를 저마다 돎(약 1+7N) | A1 에서 약 1+3N. A2 에서 겹친 `df` 하나 |
| endpoint 가 느린 날 확인 하나가 10초를 넘김(꼬리 498건 중 418건이 겹침) | 느린 연결이 7~8개에서 0~1개로 준다. 연결 하나가 느린 것 자체는 그대로다 |
| 로그인을 고쳤는데 60초 동안 거절 | A2 (D3 b). 호출 경로가 로그인을 보지 않는다 |
| 디스크를 비웠거나 root 를 만들었는데 60초 동안 거절 | A2. 거절을 저장하지 않는다 |
| 없는 root 가 요청 때는 문장으로만 옴 | B. 닫힌 생성자 |
| 디스크가 60초 사이에 바닥 아래로 내려감 | B. 쓰기 요청마다 본다 |
| 「돌지 못했다」가 「로그인이 있다」·「인증 실패」·「API 가 답하지 않는다」로 읽힘 | A1. 로그인 세 단계의 닫힌 갈래 |

## 6. 하드컷

| 무엇 | 언제 | 운영자가 하는 일 |
|---|---|---|
| 호출 때 나오던 `root_missing`·`keeper_root_missing`·`git`·`rg` 코드 | A1 | 이 코드로 건 알림이 있으면 `masc_keeper_up` 결과와 §4.5 표의 새 모양으로 바꾼다 |
| `remote_github_unreachable` 이 죽은 단계 때문에 나오던 경우 | A1 | 없음. `preflight_unavailable` 로 나온다 |
| 호출 때의 로그인 코드, `invalidate_preflight` 의 호출 셋(`keeper_github_login_lane.ml:195, 209, 220`) | A2 (D3 b) | 로그인 점검은 `masc_keeper_up` 과 login lane 으로 한다. (c)나 「지금대로」면 이 행은 없다 |
| `MASC_KEEPER_SSH_PREFLIGHT_READ_TTL_SEC`, `invalidate_preflight` 함수와 Keeper root 를 만든 뒤의 호출(`keeper_github_login_lane.ml:179`) | A2. D1 이 「예」, D2 가 (가)나 (나), D3 이 (b)일 때만 | 그 조건이면 설정해 둔 값은 읽지 않는다. 하나라도 다르면 셋 다 남는다. 캐시에 남은 통과를 읽기 호출이 그 수명으로 다시 쓰고, 캐시에 남은 거절을 `:179` 가 지운다(§4.3) |
| 사용자 설명서의 오류 표(`docs/KEEPER-USER-MANUAL.md:754-755`, `docs/KEEPER-USER-MANUAL.ko.md:655-656`)와 시험 주석(`test/test_sandbox_image_recipe.ml:36-38`) | A2 (D3 b) | 없음. 같은 PR 이 고친다. 설명서의 sandbox 실패 신호 표에 두 로그인 코드가 있다. 뒤에는 이 둘이 도구 호출에서는 나오지 않고 `masc_keeper_up` 에서만 나온다고 적는다. 시험 주석은 guest 가 이 확인을 돈다고 적는다. guest 는 지금도 돌지 않는다(`lib/keeper/keeper_sandbox_remote_lane.ml:43-52`) |
| probe 거절과 `df` 거절의 60초 재사용 | A2. probe 거절은 D2 가 (가)나 (나)일 때만 | 없음. 거절이 이어지는 동안 쓰기 호출마다 `df` 연결 하나를 쓴다. 고친 뒤 첫 호출이 바로 통과한다. D2 가 (다)면 probe 거절은 지금처럼 60초 저장된다 |
| `probe_answer` 필드와 그 주석(`lib/keeper/keeper_sandbox_remote.ml:152-162`, 「preflight 캐시를 지우거나 재시작할 때만 다시 묻는다」), 수명 주석(`:1819-1824`) | A2 (D2 가, 나) | 없음. 같은 PR 이 고친다. (가): 칸은 지운 횟수와 답을 한 값으로 담는다. 주석은 「실패한 요청이나 실패한 probe 가 답을 지우고, 다음 호출이 다시 묻는다」가 된다. (나): 칸은 그대로다. 주석만 「답이 없을 때 처음 묻는 곳, `masc_keeper_up`, login lane 이 묻는다」로 고친다. 캐시를 지워도 호출 경로가 probe 를 돌지 않기 때문이다 |
| runbook 의 수명 설명(`ssh-endpoints-runbook.md:345-351`)과 오류 표(`:498-506`) | 층마다 | 없음. 같은 PR 이 고친다 |
| `df` 단계와 `df` 출력 읽기 | B (wire) | 없음. D1~D3 의 답과 상관없이 지운다 |
| `MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC`, preflight 캐시 | B (삭제). D1 이 「예」, D2 가 (가)나 (나), D3 이 (b)일 때만 | 그 조건이면 없음. 설정해 둔 값은 읽지 않는다. 하나라도 다르면 설정과 캐시는 남고, 설정해 둔 값은 그대로 쓰인다. 남은 단계가 그 시계를 쓴다. D1 「아니오」면 2~5 단계, D2 (다)면 probe, D3 (c)나 「지금대로」면 로그인 판정이다(§7) |
| wire major V2·V3, endpoint 의 옛 shim | B (wire). D4 가 「예」일 때 | 서버를 멈추고 서버와 모든 endpoint 의 shim 을 한 창에서 바꾼다. 변경 기록에 「Fresh state required」로 적는다. D4 를 「V3·V4 같이」로 고르면 V3 은 남고, 옛 shim 은 읽기 요청을 계속 받는다 |

## 7. 층과 시험

| 층 | 내용 | 수용 시험 |
|---|---|---|
| A1 | 호출 경로에서 2~5 단계 삭제, 로그인 세 단계의 결과를 닫힌 갈래로 | A1-1 ~ A1-5 |
| A2 | probe 는 답이 없을 때만, 실패한 요청과 실패한 probe 가 답을 지움, 답 칸에 지운 횟수, 자리를 잡은 뒤 칸을 읽고 없으면 쥔 채 물음(요청 길 둘)(여기까지 D2 가), login lane 은 forced 갈래(D2 가, 나), 로그인 확인 삭제(D3 b), `df` 는 통과만 60초 다시 쓰고 겹치면 합침, 강제 확인은 캐시에 호출 경로와 같은 것만 넣음. 읽기 수명 설정과 `invalidate_preflight` 함수는 저장되는 거절이 없을 때만 삭제(§6) | A2-1 ~ A2-9. 답 칸 spec 은 D2 (가)일 때 |
| B (wire) | major `V4`, `min_free_kib`, boundary 다섯, shim 의 `statvfs`·`stat`, 서버의 `match`, `df` 단계와 `df` 읽기 삭제 | B-1 ~ B-4, B-6 |
| B (삭제) | 캐시와 쓰기 수명 삭제 | B-5 |

**순서와 앞 조건**

- A1 다음에 A2 다. A2 의 연결 수는 A1 을 전제로 센다.
- B (wire)는 D1~D3 의 답과 상관없이 선다. A1·A2 와 순서도 없다. `test -d` 가 남아 있어도 생성자는 돈다.
- B (삭제)는 호출 경로에 시계로 되풀이하는 단계가 하나도 없을 때만 선다. D1 이 「예」, D2 가 (가)나 (나), D3 이 (b)일 때다.
  - D3 이 (c)거나 「지금대로」면 로그인 판정을 담는 칸과 그 수명이 남는다.
  - D2 가 (다)면 probe 를, D1 이 「아니오」면 2~5 단계를 그 캐시의 시계가 되풀이한다(`:1825-1849`).
  - 그때 B 는 (wire)에서 멈춘다. `df` 만 캐시에서 빠진다.

시험은 연결 수, 보낸 argv, 생성자를 본다. 문장의 낱말은 보지 않는다. A 층 시험은 지금 있는 가짜 ssh 를 쓴다(`test/test_keeper_ssh_preflight.ml`, 부른 횟수를 파일에 센다).

- A1-1. 건강한 endpoint 의 확인 한 번은 연결 4개다. 로그인 없는 endpoint 는 3개다.
- A1-2. Keeper root 가 없는 가짜 endpoint(그 root 로 온 요청을 shim 거절로 답한다): 거절 코드가 `<lane>_preflight_unavailable` 이고, `gh` 와 `curl` 은 한 번도 불리지 않는다.
- A1-3. `test -s` 의 결과 읽기: 0 은 `Login_present`, 1 은 `Login_absent`, 그 밖의 종료·신호·전송 실패는 `Login_unread` 다.
- A1-4. `masc_keeper_up` 길은 지금처럼 여덟 단계를 돌고, 고장마다 지금과 같은 코드로 거절한다. 지금의 `test_named_failures`(`:285`)가 이 길로 옮겨 간다.
- A1-5. `gh` 요청이 전송 실패로 끝나는 가짜 endpoint: 거절 코드가 `<lane>_preflight_unavailable` 이고 `curl` 은 불리지 않는다. `curl` 요청만 전송 실패로 끝나도 같은 코드다. `remote_github_unreachable` 은 `curl` 이 돌고 0 도 127 도 아닌 값으로 끝났을 때만 나온다.
- A2-1. 답이 있는 endpoint 에서 읽기 호출 N번은 준비 연결 0개다. 시계를 얼마나 돌려도 0개다.
- A2-2. 쓰기 권한은 첫 호출에 `df` 하나다. 통과한 뒤 60초 안의 다음 호출은 0개, 60초 뒤는 1개다. 쓰기 수명 0이면 호출마다 1개다. `df` 가 바닥 아래를 답하는 가짜 endpoint 에서는 60초 안에도 호출마다 1개다. 바닥 위로 바꾼 뒤 첫 호출이 통과한다.
- A2-3. 전송이 실패한 요청 다음 호출은 probe 하나를 먼저 돈다. 그 probe 가 실패하면 요청은 보내지지 않고(가짜 ssh 가 요청 frame 을 받지 않는다) 거절은 `check_preflight` 의 `Error` 로 온다.
- A2-4. 답이 없을 때 fiber N개가 같이 부르면 probe 는 하나다. 실패한 probe 가 끝난 뒤에 온 호출은 그 결과를 받지 않고 새로 돈다. probe 가 도는 중에 온 호출도 그 결과를 받지 않는다. 번호 비교를 뺀 변이에서 이 시험이 실패해야 한다.
- A2-5. 자리를 기다리던 요청은, 그 사이 답이 지워졌으면 자리를 쥔 채 묻는다. probe 가 실패하면 보내지지 않고 `Request_not_sent` 로 끝난다. 그 거절은 dispatch 로 기록되지 않고 지운 횟수를 올리지 않는다. 한 번 보내는 길과 대화형 길에 시험을 하나씩 둔다. 아래 순서 여섯을 따로 고정한다. 가짜 ssh 는 probe 와 요청의 답을 시험이 정한 차례로 내보낸다.
  1. 통과한 probe → 다른 요청이 실패해 답이 지워짐 → 기다리던 요청. 기다리던 요청은 probe 를 새로 돈다. 변이: 기록에 남은 통과를 돌려준다.
  2. 답이 있을 때 시작한 probe 가 도는 중에 요청이 실패한다. probe 가 통과해도 답은 쓰이지 않고, 묻던 호출이 probe 를 다시 돈다. 변이: `erased` 를 확인하지 않고 쓴다.
  3. 답이 없을 때 시작한 probe 가 도는 중에 요청이 실패한다(먼저 실패한 요청이 답을 지운 뒤다). 결과는 2번과 같다. 변이: 답이 없을 때는 `erased` 를 올리지 않는다.
  4. probe 가 도는 중에 옛 답으로 보낸 요청이 성공으로 끝난다. probe 의 통과는 쓰인다. probe 없이 성공만 끝나면 답은 없는 채로 남고 다음 호출이 probe 를 돈다.
  5. 통과한 적 있는 endpoint 가 죽는다. probe 가 시작하기 전에 들어온 요청 N개에 probe 는 하나다. 그 probe 가 기다리던 요청의 것이든 `masc_keeper_up` 의 것이든 같다. 변이: 실패에도 `erased` 조건을 건다.
  6. `Sequence` 의 첫 요청이 도는 동안 다른 호출의 probe 가 실패하고, 첫 요청은 성공으로 끝난다. 둘째 요청은 그 실패를 받지 않고 새로 묻는다. 변이: 호출이 들어온 때의 번호를 둘째 요청에도 쓴다.
- A2-6. `gh` 가 실패하는 가짜 endpoint 에서 호출은 통과한다. `masc_keeper_up` 은 `remote_github_identity_missing` 으로 거절한다. 강제 확인이 캐시에 넣는 것은 순서 셋으로 따로 고정한다.
  1. 그 endpoint 에서 `masc_keeper_up` 이 먼저 거절된다. 바로 뒤(60초 안)의 읽기 호출과 쓰기 호출은 통과한다. 로그인 코드는 호출 때 나오지 않는다. 변이: 강제 확인이 판정을 그대로 캐시에 넣는다.
  2. 로그인은 되는데 Keeper root 가 없는 endpoint 에서 `masc_keeper_up` 이 거절된다. root 를 만든다. 바로 뒤의 쓰기 호출이 통과한다. `invalidate_preflight` 를 부르지 않고 그렇다.
  3. `masc_keeper_up` 이 통과한 뒤 60초 안의 쓰기 호출은 `df` 를 돌지 않는다.
- A2-7. `dispatch_failure` 갈래마다 답이 지워지는지: `Remote_timeout` 만 남기고 넷은 지운다.
- A2-8. 답이 있는 endpoint 에서 `masc_keeper_up` 의 probe 가 실패하면 답이 지워진다. 다음 호출은 요청을 보내지 않고 probe 부터 돈다. 그 probe 가 통과하면 답이 쓰이고 요청이 나간다. login lane 의 probe 도 같다.
- A2-9. 요청을 만들다 끝난 실패(`:1525`, `:1538`, `:1561` 가운데 하나)는 답을 지우지 않는다. 다음 호출의 준비 연결은 0개다.
- B-1. 요청과 영수증의 encode → decode 가 원래 값을 돌려준다. 모르는 boundary 와 숫자가 빠진 `refused_disk_low` 는 `Error` 다. V3 frame 은 version error 다.
- B-2. shim(Linux): 바닥을 `max_int` 로 보내면 `Refused_disk_low` 이고 `available_kib` 가 0보다 크다. 자식은 만들어지지 않는다. 바닥 0이면 실행한다.
- B-3. shim: 없는 요청 root, 없는 cwd, 파일인 root 가 각각 제 생성자로 거절된다.
- B-4. 서버: 생성자마다 §4.8 표의 코드로 이어진다. 이 다섯 영수증은 Execute 에서 「시작 전」으로, Write·Edit 에서 `Dependency_unavailable` 로 읽힌다. 이 다섯은 probe 답을 지우지 않는다. `Sequence` 와 `Pipeline` 에서 첫 단계가 실행된 뒤 둘째 단계가 `Refused_disk_low` 로 거절되면 「시작 전」이 아니라 「효과 모름」이다.
- B-5. 가짜 ssh: 쓰기 호출을 60초 넘게 띄워 여러 번 보내도 연결 수는 명령 수와 같다.
- B-6. probe 가 V3 를 답하는 가짜 endpoint 는 `remote_shim_version_skew` 로 거절되고 요청은 0개다.

**TLA+**

- 원격 준비 확인이나 로그인 상태를 다루는 spec 은 없다. 저장소의 `.tla` 44개 가운데 `remote_ssh`·preflight·login·shim 을 말하는 것은 `specs/boundary/SandboxDispatch.tla` 하나다. 이 spec 은 profile 이 어느 경로로 가는지만 본다. 변수는 `meta_profile`, `request_pending`, `dispatched_via` 셋이다.
- A2 는 D2 가 (가)면 D3 의 답과 상관없이 답 칸의 spec 을 같이 넣는다. (나)와 (다)에는 답 칸의 규칙이 없다. 저장소 규칙은 spec 이 있을 때 버그를 모델로 적으라고만 한다. 그래도 넣는다. 답 칸의 규칙에는 lock 하나, lock 없이 도는 지우기, 번호 비교가 얽힌다. 글로만 적은 규칙에서 리뷰가 어긋나는 순서 셋을 차례로 찾았다.
  - 변수: 칸(`erased`, 답), 마지막으로 끝난 probe, 번호, lock 을 쥔 이.
  - 불변식. (1) 보낸 요청마다, 그 요청이 칸을 읽은 때에, 읽은 답을 쓴 probe 가 시작한 뒤로 지우기가 없었다. (2) 칸의 답을 쓴 probe 가 도는 동안 지우기가 없었다. (3) 거절된 호출마다, 그 근거인 probe 는 그 호출이 번호를 받은 뒤에 시작했다. (4) endpoint 가 내내 죽어 있으면, 제 번호 뒤에 시작한 probe 가 이미 있는 호출은 probe 를 새로 돌지 않는다. 같이 기다린 호출이 실패 하나를 같이 쓴다는 뜻이다.
  - spec 은 자리 수도 상수로 둔다. 다섯째로 「한 호출이 도는 probe 는 1 + 자리 수를 넘지 않는다」를 본다. §4.3 5번의 끝이다. 아래 탐색은 자리를 세지 않아 이것을 보이지 못했다.
  - spec 은 「칸을 읽는다」와 「보낸다」를 다른 걸음으로 둔다. 읽기 → 지우기 → 보내기는 §4.3 3번이 받아들인 틈이다. 정상 cfg 가 이 순서에서 어긋나면 안 된다. 그래서 (1)의 기준이 보낸 때가 아니라 읽은 때다.
  - `BugAction` 다섯: 기록에 남은 통과를 돌려준다. `erased` 를 확인하지 않고 쓴다. 답이 없을 때 `erased` 를 올리지 않는다. 실패에도 `erased` 조건을 건다. 늦게 끝난 성공이 답을 되살린다. 정상 cfg 와 buggy cfg 를 둘 다 돌린다(`specs/bug-models/` 의 짝과 같은 모양).
  - 이 RFC 를 고치면서 같은 규칙을 작은 상태 탐색으로 돌려 봤다(호출 셋, 답을 지우는 요청 둘, 강제 확인 하나, endpoint 가 두 번까지 살았다 죽음). 정상 규칙은 약 421만 상태에서 어긋남이 없었다. 변이 다섯은 저마다 불변식 하나 이상을 어겼다. 이것은 모형이지 구현이 아니다. 저장소에는 spec 으로 넣는다.
  - 모형이 보지 않는 것: 자리(semaphore)와 5번 되풀이의 끝, 읽기와 보내기 사이의 틈(모형은 한 걸음으로 묶는다), 한 호출이 요청을 여러 번 보내는 경우, login lane 과 `observe_supported` 의 갈래, 3번 거절의 기록, 강제 확인의 캐시. 앞의 둘은 spec 이 맡는다(위). 뒤의 넷은 시험이 지킨다(A2-5, A2-6, A2-8).
- `df` 합치기는 같은 번호 비교를 쓴다. 답 칸이 없어서 `erased` 는 없다. A2-2 가 지킨다.
- D3 을 (c)로 고르면 「뒤에서 도는 확인」과 「판정을 읽는 호출」이 겹친다. 그때는 spec 을 같이 넣는다.
  - 규칙: 호출은 자기가 도착한 뒤에 시작한 확인만 받는다.
  - 불변식: 통과시킨 호출마다, 그 호출이 기댄 확인은 그 호출이 본 마지막 변경 뒤에 시작했다.
  - `BugAction`: 변경보다 먼저 시작한 확인의 결과를 그 뒤에 온 호출에 준다. 정상 cfg 와 buggy cfg 를 둘 다 돌린다.

## 8. 고르지 않은 것

| 대안 | 고르지 않은 이유 |
|---|---|
| 수명을 더 늘린다(600초, 1800초) | 과거 재생에서 1800초도 다섯에 하나가 남았다. 낡은 통과를 믿는 시간이 같이 늘어난다. 쓰기 쪽은 늘릴 수 없다 |
| 호출이 올 때마다 수명을 민다 | 바쁜 Keeper 는 영영 다시 확인하지 않는다. 시계가 뜻을 잃는다 |
| 전체 확인을 뒤에서 미리 돌려 둔다 | 쉬는 Keeper 를 위해 연결 7~8개를 쓴다. 시계는 그대로다 |
| SSH master 재사용(`ControlMaster`) | 자격 증명을 바꾼 뒤에도 옛 연결이 일한다. 코드가 일부러 막았다. 따로 정할 일이다(D5) |
| 단계를 나란히 돌린다 | 단계는 endpoint 의 동시 실행 자리를 차지한다(`:1566-1568`). 확인 하나가 자리 여럿을 잡는다. 연결 수는 그대로다 |
| 단계를 `sh -c` 한 줄로 묶는다(8 → 4) | 묶음 스크립트와 그 출력 읽는 코드가 새로 생긴다. A1 은 그런 코드 없이 같은 4에 닿는다 |
| 로그인을 「사건까지 믿는 상태」로 둔다(초안의 D2) | 사건 없이 바뀌는 길이 셋 있다(§4.3). 「믿는다」가 참이 될 수 없다 |
| 죽은 endpoint 를 시간으로 기억해 바로 거절한다 | cooldown 이다. 살아난 endpoint 의 일을 그 시간 동안 막는다 |
| 돌고 있는 probe 가 실패하면 그 결과를 뒤에 온 호출도 받는다 | 죽은 endpoint 의 기다림이 10~20초에서 10초 아래로 준다. 하지만 그 실패는 호출이 오기 전에 이미 난 일일 수 있다. 「이 호출이 온 뒤에 물어봤다」는 근거가 못 된다. 고르려면 운영자가 정한다 |
| probe 답을 모든 응답에 실어 온다 | 한 번 돌고 난 뒤에야 안다. 상자 없는 실행 하나를 막지 못한다. major 는 돌기 전에 막는다 |
| Write·Edit 스크립트 안에서 `df` 를 본다 | 그 둘은 되지만 `request_effect` Execute 는 못 한다. B 층 전까지 디스크 확인이 두 벌이 된다 |
| shim 문장을 읽어 `root_missing` 으로 바꿔 부른다 | 문자열 분류기다 |

## 9. 운영자가 정할 것

| | 무엇 | 고를 수 있는 답과 그 결과 | 권장 |
|---|---|---|---|
| D1 | 호출 경로에서 `test -d` 둘·`git`·`rg` 확인을 뺀다(A1) | **예**: 확인 한 번이 8연결에서 4연결이 된다. 없는 root 와 없는 도구는 그 요청의 실패로 안다. 이름 붙은 코드는 `masc_keeper_up` 에서만 나오고, 서버 재시작 뒤에는 그 확인이 돌지 않는다. 없는 root 의 읽기 호출은 Execute 가 「효과 모름」으로 보고한다(B 가 되돌린다). **아니오**: 지금대로다 | 예 |
| D2 | probe 를 호출 경로에서 어떻게 할지(A2) | **(가) 답이 없을 때만**: 건강할 때 0연결. 죽은 endpoint 에서 처음 부딪힌 호출들은 약 10~20초, 그 뒤로는 호출마다 10~20초를 기다린 뒤 거절된다(지금은 Keeper 마다 60초에 한 번 약 10초, 나머지는 바로 거절). 한 Keeper 의 요청이 거절로 끝나면 같은 endpoint 의 다른 Keeper 가 다음 호출에 probe 하나를 더 낸다(§4.5). 요청 실패가 probe 와 겹치면 그 probe 를 한 번 더 돈다(겹친 실패 하나에 연결 하나, 많아야 자리 수만큼). **(나) 그냥 뺀다**: 건강할 때 0연결. 죽은 endpoint 에서 batch 마다 약 41~50초, 자리 8개를 쥔다. 답 칸은 지금 그대로다. 낡은 답은 `masc_keeper_up` 이나 login lane 이 다시 물을 때까지 남는다(§4.6). **(다) 지금대로**: 시계마다 probe 1연결 | (가) |
| D3 | 로그인 확인을 호출 경로에서 뺄지(A2) | **(b) 뺀다**: 깨진 로그인은 `gh`·`git` 의 실패로 안다. 깨진 채로 다른 일은 계속한다. 이름 붙은 코드는 `masc_keeper_up` 에서만. **(c) 호출 경로 밖에서 지금의 수명대로 다시 본다**(읽기 300초, 쓰기 60초): 지금의 막음을 그대로 두고 호출이 기다리는 것만 없앤다. 낡은 판정으로 호출 하나가 더 나간다. 시계 둘과 뒤에서 도는 일이 남는다. 쓰기 수명 설정은 B 뒤에도 남는다. **지금대로**: 읽기 호출이 300초마다 연결 2개를 기다린다. **(a) 사건으로**: 고르지 않는다(§4.3) | (b) |
| D4 | 디스크 바닥을 shim 이 쓰기 요청 안에서 보고, wire major 를 `V4` 하나로 올린다(B) | **예**: 쓰기 호출의 `df` 연결이 사라진다. 없는 root 가 이름으로, 「시작 전」으로 거절되고 다른 Keeper 의 probe 를 부르지 않는다. Effect 상자를 모르는 shim 은 frame 을 받지 못한다. 서버와 endpoint shim 을 늘 한 창에서 같이 바꿔야 한다. 캐시와 쓰기 수명(마지막 시계)까지 지우는 것은 D1 이 「예」, D2 가 (가)나 (나), D3 이 (b)일 때뿐이다. 그 밖에는 남은 단계가 캐시를 쓰므로 `df` 만 뺀다. **V3·V4 같이**: 읽기는 옛 shim 에서도 돈다. §4.6 의 구멍이 남는다. **아니오**: 앞에서 고른 층에서 멈춘다. A2 까지 갔다면 쓰기 호출이 60초마다(거절이 이어지면 호출마다) `df` 연결 하나를 쓰고 `MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC` 가 남는다 | 예 |
| D5 | SSH 연결은 요청마다 새로 연다는 규칙을 다시 본다 | **다시 본다**: 모든 명령의 연결 값(짧은 명령 p50 0.478초, microVM 은 0.249초)이 줄 수 있다. 대신 자격 증명을 바꾼 뒤에도 옛 연결이 일하는 창이 생긴다. 따로 RFC 와 측정이 필요하다. **그대로**: 이 RFC 는 그 위에서 선다 | 이 RFC 에서는 정하지 않는다 |
| D6 | microVM 에서 턴의 첫 sandbox 호출이 느린 것을 따로 본다 | **본다**: 아래 측정으로 후속을 연다. guest 를 이어받는지 바꾸는지를 먼저 잰다. **그대로 둔다** | 따로 후속 |

- D1 은 혼자 설 수 있다. D2 와 D3 은 따로 고를 수 있다.
- D4 의 wire 부분(major, `min_free_kib`, 생성자)은 D1~D3 의 답과 상관없이 선다. 「D1 이 잃은 이름을 되돌린다」는 D4 를 고를 이유일 뿐 순서가 아니다.
- D4 의 삭제 부분(캐시, 쓰기 수명)은 D1 이 「예」, D2 가 (가)나 (나), D3 이 (b)일 때만 선다. D3 이 (c)거나 「지금대로」면 B 층은 로그인 판정을 담는 칸과 그 수명을 남긴다. D2 가 (다)거나 D1 이 「아니오」여도 남은 단계가 그 캐시를 쓴다(§7).
- D2 에서 (다), D3 에서 「지금대로」를 고르면 A2 는 없고 A1 만 남는다. 그때 확인 한 번은 4연결이다.

**D6 의 측정(2026-11-24~30, microVM, Execute 19,515건·파일 도구 2,409건, Keeper 턴 2,518개)**

| | 호출 수 | p50 | p75 | p90 | p99 | 2초 이상 | 10초 이상 | 합 |
|---|---|---|---|---|---|---|---|---|
| 턴의 첫 sandbox 호출 | 2,413 | 0.406초 | 1.14초 | 4.54초 | 41.4초 | 17.7% | 6.1% | 1.65시간 |
| 그 뒤 호출 | 16,922 | 0.007초 | 0.020초 | 0.12초 | 1.93초 | 1.0% | 0.0% | 0.44시간 |

- Read 가 턴의 첫 sandbox 호출일 때 p50 0.70초·p90 11.65초(33건)이고, 그 뒤에는 0.09초·0.44초(1,023건)다.
- microVM 명령 밖 시간의 79%(2.09시간 중 1.65시간)가 턴의 첫 호출에 있다. 10초 이상은 약 147건이다.
- 크기: 턴의 첫 호출 1.65시간은 원격 확인 값(Execute 만 9.27시간)의 18%다. microVM 명령 밖 시간 전체 2.09시간으로 보면 23%다. guest 를 누가 갖고 있는지의 문제라 이 RFC 와 원인이 다르다. 서버 로그는 읽지 않았다. 이 RFC 는 설계하지 않는다.

## 10. 배포 뒤 재는 것

같은 재생을 같은 규칙(읽기 300초·쓰기 60초)으로 다시 돌린다. 옛 규칙이 「확인」이라고 예측한 줄을 본다.

| 값 | 지금 | A1 뒤 기대 | A2 뒤 기대 | B 뒤 기대 |
|---|---|---|---|---|
| 확인을 예측한 Execute 의 명령 밖 p50(읽기) | 2.73초(읽기·쓰기 합친 값) | 절반쯤(어림 1.2~1.6초) | 캐시 줄과 같은 수준(0.011초 근처) | 같음 |
| 같은 값(쓰기) | 같음 | 절반쯤 | 연결 하나만큼(어림 0.3~0.5초) | 캐시 줄과 같은 수준 |
| 느린 호출 비율, 읽기 300초 위 칸 | 89~99.5% | 여전히 높다(1초 기준이라) | 300초 아래 칸과 같은 2~6% | 같음 |
| 느린 호출 비율, 쓰기 60초 위 칸 | 92.6~100% | 여전히 높다 | 60초 아래 칸에 가깝게 | 60초 아래 칸과 같게 |
| 파일 도구 p50, 확인 예측 줄 | Read 2.93 / Grep 3.15 / Edit 3.24 / Write 3.07초 | 절반쯤 | Read·Grep 은 0.31·0.33초 근처. Edit·Write 는 캐시 값에 연결 하나 | Edit 0.59, Write 0.30초 근처 |
| 확인을 예측한 Execute 의 명령 밖 합 | 9.27시간 | 다시 잰다 | 다시 잰다 | 다시 잰다 |
| `disk_low` 거절 수 | 배포 전에 같은 창으로 센다 | 비슷 | 비슷 | 비슷하거나 조금 는다(요청마다 본다) |
| `remote_github_identity_missing` 거절 수 | 배포 전에 같은 창으로 센다 | 비슷 | D3 (b)면 호출 때 0 | 같음 |
| 로그인이 깨진 채 `gh`·`git` 이 인증 실패로 끝난 호출 수 | 세지 않았다 | — | 세어서 D3 의 값을 본다 | 같음 |
| Execute 「효과 모름」 수 | 배포 전에 센다 | 없는 root 만큼 는다 | 죽은 endpoint 에 처음 부딪힌 호출만큼 는다 | 없는 root 몫이 사라진다 |
| 답을 지운 실패 수(갈래별), 그 뒤에 돈 probe 수, 지우기와 겹쳐 쓰이지 못한 통과 수 | 해당 없음 | 해당 없음 | 센다. §4.5 가 받아들인 값의 크기다 | 없는 root·cwd 몫이 빠진다 |
| 거절된 쓰기 호출이 연 `df` 연결 수 | 0(거절 60초 저장) | 0 | 센다 | 0(`df` 가 없다) |

- 「기대」 칸의 초 값은 예측이다. 연결 하나의 값을 따로 잰 적이 없다.
- 10초 이상 꼬리(지금 498건, 2.40시간)를 같은 창 길이로 다시 센다. 확인과 겹친 418건이 정말 확인 때문이면 A2 뒤에 읽기 쪽이 사라지고 쓰기 쪽은 연결 하나만큼만 남는다. 줄지 않으면 「겹친다」가 원인이 아니었다는 뜻이다. 캐시를 예측한 80건은 그대로 남을 것으로 본다.

## 11. 확인하지 않은 것과 열린 질문

**확인하지 않은 것**

- 실행해 본 것은 없다. 모두 코드를 읽은 판단이다. dune 과 `masc` 는 돌리지 않았다.
- OpenSSH 의 `ConnectTimeout` 이 연결 뒤의 banner 와 키 교환까지 덮는지. 덮지 않으면 반쯤 죽은 host 에서 §4.4 의 기다림이 더 길다.
- 운영 endpoint 의 실제 `connect_timeout_sec`·`max_concurrent_sessions` 와 죽은 host 의 모양. §4.4 의 셈은 코드 기본값이다(`lib/runtime/exec_ssh_endpoint.ml:31-32`).
- §1.1 의 재생이 장부 밖 호출자(checkout 검사, 검증 경로, 붙여넣기, 미디어, `masc_keeper_up`)를 넣었는지. 넣지 않았다면 「캐시·느림 2,276」 일부의 원인일 수 있다.
- 낡은 답 때문에 서버가 acceptance frame 을 요청했는데 shim 이 쓰지 않을 때 서버가 어떻게 끝나는지.
- Grep 과 Execute 가 Keeper 에게 보여 주는 최종 문장. 갈래와 코드는 읽었다.
- A2 뒤의 `df` 횟수(§4.4). 재생을 다시 돌려야 한다.
- `gh auth status` 하나가 걸리는 시간.
- Keeper 의 `gh auth login`·`logout` 이 judge 를 지나 실제로 도는지. 읽기 전용 목록에 없다는 것까지만 읽었다(`lib/keeper/keeper_gate_readonly.ml:124-129`).
- build-identity L3 가 어디까지 왔는지.
- 한 batch 의 fiber 들이 runner 에 들어와 번호를 받는 순서. §4.4 의 기다림이 10초 쪽인지 20초 쪽인지를 정한다.
- 답 칸의 규칙은 모형으로만 돌려 봤다. OCaml 코드로 쓴 것이 아니다. 모형은 호출 셋·지우는 요청 둘까지만 본다. 넷째 호출이나 셋째 지우기가 있는 범위는 돌리지 않았다. 모형이 보지 않는 것은 §7 에 적었다.
- 3번의 거절이 lane 상태 도구에 어떻게 보이는지. dispatch 로 기록하지 않으므로 `last_dispatch` 에는 없고 probe 관찰에만 남는다. 새 코드라 읽을 것이 없다.
- bootstrap 이 `check_endpoint_preflight` 를 겹쳐 부르는 일이 있는지. 한 번 부르는 자리(`bin/masc_exec_ssh_bootstrap.ml:776`)만 읽었다.
- 대화형 길에서 자식 프로세스가 생긴 뒤 callback 이 예외로 끝나는 경우. 그 예외는 기록 없이 위로 올라간다(`lib/keeper/keeper_sandbox_remote_stdio.ml:113-127`). 그러면 답이 남고, 다음 요청이 제 실패로 알린다. 어떤 예외가 실제로 나는지는 따라가지 않았다.
- 강제 확인의 base path(`ctx.config.base_path`)와 호출 경로의 base path(`config.base_path`)가 같은 값인지. 두 값이 어디서 오는지 따라가지 않았다. 다르면 캐시 열쇠가 달라 §4.3 의 두 순서가 생기지 않는다.
- Eio 밖의 호출자가 probe lock 을 쥔 채 5번을 되풀이할 때 다른 domain 을 얼마나 막는지(`Cross_context_mutex`).
- 준비 확인을 끈 OpenSSH 설정을 A2 의 2·3번에서 빼는 갈래가 runner 한 곳에 들어가는지.
- command substitution 이 든 명령이 요청 몇 개가 되는지. `Sequence` 와 `Pipeline` 만 읽었다(§4.8).
- 답을 지우는 실패(shim 거절, 전송 실패, host 쪽 출력 담기 실패)가 주에 몇 건인지. §4.5 의 값이 얼마나 큰지 모른다.
- 대화형 요청 길의 호출자가 모두 `check_preflight` 를 지나는지. 이 길을 쓰는 것이 미디어 읽기 모듈과 stdio 묶음 모듈이라는 것까지만 `rg` 로 봤다.
- login lane 이 로그인 코드 둘을 스스로 내는지. §6 은 「`masc_keeper_up` 에서만」이라고 적었다.

**범위 밖에서 본 것**

- 미디어 읽기는 읽기인데 쓰기 권한 기본값으로 endpoint 를 잡는다(`lib/keeper/keeper_media_reading_producer.ml:55`). A2 에서 `df` 를 열고, 디스크가 바닥 아래면 읽기가 막힌다. 지금도 그렇다. 이 RFC 는 고치지 않는다.

**열린 질문**

- Q1. 재부팅 관찰(`boot_id`)을 계속 자주 보고 싶은지. 지금은 표시에만 쓰여서 따로 싣지 않았다.
- Q2. `Refused_cwd_unresolved` 의 새 코드 이름(`<lane>_cwd_missing`). B 층 PR 에서 정한다.
- Q3. D3 을 (b)로 고를 때, 로그인 상태를 lane 상태 도구에 표시로 남길지(마지막으로 확인한 때와 결과). 막는 데 쓰지 않는 표시다.
