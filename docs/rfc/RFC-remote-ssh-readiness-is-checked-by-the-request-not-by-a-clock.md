---
rfc: "remote-ssh-readiness-is-checked-by-the-request-not-by-a-clock"
title: "원격 SSH 준비 확인은 시계가 아니라 요청과 사건이 한다"
status: Draft
created: 2026-11-30
updated: 2026-11-30
author: claude
related: ["host-and-shim-share-one-build-identity", "effect-mode-stays-inside-the-keeper-root"]
---

# 원격 SSH 준비 확인은 시계가 아니라 요청과 사건이 한다

## 0. 요약

- `remote_ssh` Keeper 의 도구 호출은 60초(쓰기)나 300초(읽기)마다 준비 확인을 다시 돈다. 한 번 돌 때 SSH 연결을 7~8개 차례로 연다. 그동안 명령은 시작하지 않는다.
- 운영 도구 장부 한 주(2026-11-24~30)에서 이 확인이 돈다고 예측한 Execute 호출은 명령 밖에서 중앙값 2.73초를 더 썼다. 합은 9.27시간이다. 확인을 건너뛴 호출의 중앙값은 0.011초다. 명령 밖 10초 이상인 498건 가운데 84% 도 확인을 예측한 호출이다(§1.1).
- 확인 단계 여덟 가운데 다섯은 **모든 요청이 이미 알려 주는 사실**을 미리 한 번 더 묻는다. 둘은 로그인 사실인데, 로그인은 MASC 안에서 **사건**(login lane)으로 바뀐다. 요청도 사건도 알려 주지 않는 것은 디스크 여유 하나다.
- 그래서 이렇게 바꾼다.
  - D1. 호출 경로에서 probe, `test -d` 둘, `git --version`, `rg --version` 을 뺀다. 전체 확인은 `masc_keeper_up` 과 login lane 에 남는다.
  - D2. 로그인 판정은 시계로 버리지 않는다. 통과하면 다음 login 사건까지 믿는다. 거절은 저장하지 않는다.
  - D3. 디스크 바닥 확인은 shim 이 쓰기 요청 안에서 `statvfs` 로 한다. 없는 root 와 cwd 는 문자열이 아니라 닫힌 생성자로 거절한다. 캐시와 수명 설정 둘을 지운다.
  - D4. D3 은 wire 를 바꾼다. 순서는 build-identity RFC 의 L3 뒤로 둔다.
- 층은 둘이다. **A 층**(D1·D2)은 서버만 바꾼다. **B 층**(D3)은 wire 와 endpoint shim 을 바꾼다. A 층 뒤에는 쓰기 호출이 60초에 한 번 `df` 연결 하나를 연다. 읽기 호출은 연결을 더 열지 않는다.
- 수명을 늘리거나 SSH 연결을 재사용하는 길은 고르지 않는다(§2, §8).
- 마이그레이션은 없다. 지우는 것과 운영자가 할 일은 §6 표에 있다.

운영자가 정할 것은 §9 표의 D1~D6 이다.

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
  - 읽는 법: endpoint 가 느린 날에 같은 7~8 연결이 하나에 1.5~4초씩 걸린 것으로 본다. 둘째 원인이 따로 있다고 볼 근거는 없다. 다만 잰 것은 「84% 가 겹친다」까지다. 원인으로 증명한 것은 아니다. 남은 80건은 설명하지 못했다.
  - 같은 때 돌던 원격 Execute 수와는 거의 무관하다(0개 0.51%, 4~7개 1.57%).

### 1.2 코드 (main `330341c945623` 기준으로 읽음)

- Execute, Read, Grep, Edit, Write 는 명령을 보내기 전에 모두 `Keeper_sandbox_remote.check_preflight` 를 부른다(`lib/keeper/keeper_sandbox_shell_ir_target.ml:326-329`, `lib/keeper/keeper_sandbox_remote_lane.ml:22-41`). 붙여넣기 전달, 미디어 읽기, 검증 권한 도구도 같은 함수를 지난다.
- 이 호출은 Execute envelope 의 시계가 돌기 전에 끝난다. 그래서 장부에는 길고 envelope 에는 짧다.
- `check_preflight` 는 캐시를 본다(`lib/keeper/keeper_sandbox_remote.ml:2143-2156`, `:1825-1843`).
  - 열쇠는 endpoint, Keeper, `gh` 설정 폴더, 넣어 주는 환경 변수다.
  - 읽기 권한으로 통과한 판정은 300초, 쓰기 권한과 모든 거절은 60초 동안 다시 쓴다.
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
| 7 | `test -s <gh 설정>/hosts.yml` | 없음(로그인을 준비한 적 없으면 8을 건너뜀) | `:2000-2015` |
| 8 | `gh auth status` | `remote_github_identity_missing` | `:2088-2113` |
| 9 | (8이 실패할 때만) `curl` | `remote_github_unreachable` | `:1954-1970` |

- 단계마다 SSH 연결을 새로 연다. 연결은 재사용하지 않는다(`ControlMaster=no`, `ControlPath=none`, `:368-411`).
- 건강한 endpoint 에서 한 번에 8개, 로그인이 없는 endpoint 에서 7개다. 기존 시험도 8개로 고정한다(`test/test_keeper_ssh_preflight.ml:229`).
- 한 batch 의 도구 호출은 fiber 로 나란히 돈다(`packages/agent_core/lib/agent/agent_tools.ml:1570`, `:1587`). `check_preflight` 는 같은 열쇠의 확인을 하나로 합치지 않는다. 캐시가 낡은 때 호출 N개가 겹치면 확인도 N번 돈다.
- 확인이 돈 사실과 걸린 시간을 적는 서버 로그 줄은 없다.

## 2. 두 수명이 지키는 것, 그리고 늘려도 안 되는 이유

- 코드 주석이 적은 이유는 둘이다(`:1819-1824`).
  - 읽기 300초: 읽는 호출은 디스크에 남기는 것이 없다. endpoint 가 사라졌으면 그 명령이 스스로 알린다.
  - 쓰기와 거절 60초: 디스크를 비웠거나 로그인을 되살린 것을 그 시간 안에 알아챈다.
- #50012(2026-11-08)가 읽기 수명을 60초에서 300초로 이미 올렸다. 이번 측정은 그 뒤의 값이다.
- 그때의 재생 기록(지금은 저장소에서 지워진 증거 문서, **과거 값**): 11-07~08 창에서 읽기 수명 60/120/300/600/1800초일 때 확인이 1,151/760/466/344/236회였다. 1800초로 올려도 다섯에 하나는 남는다.
- 수명을 늘리면 두 가지가 같이 늘어난다. 덜 도는 횟수, 그리고 낡은 「통과」를 믿는 시간이다. 손잡이 하나로 둘을 맞바꿀 뿐이다.
- 쓰기 수명은 늘릴 수 없다. 디스크 여유는 계속 변하고, 변했다고 알려 주는 사건이 없다.
- 연결 재사용은 코드가 일부러 막았다. 인증을 마친 master 를 다시 쓰면, 자격 증명 파일이나 host 고정 값을 바꾼 뒤에도 새 확인 없이 옛 연결이 계속 일한다(`:368-411` 주석). 이 규칙을 다시 볼지는 이 RFC 밖의 결정이다(D5).

## 3. 규칙

**요청이 스스로 알려 주는 사실은 미리 묻지 않는다. 사건으로만 바뀌는 사실은 사건이 올 때까지 믿는다. 둘 다 아닌 사실은 그 요청 안에서 확인한다.**

- 통과는 근거가 있을 때만 믿는다. 거절은 저장하지 않는다. 고쳤으면 다음 호출이 바로 통과해야 한다.
- 서버는 shim 이 쓴 문장을 읽어 갈래를 고르지 않는다. 갈래는 닫힌 생성자로 온다.

## 4. 설계

### 4.1 단계마다 확인하는 사실과 옮겨 가는 곳

| 단계 | 사실 | 요청마다 이미 알려 주는 곳 | A 층 | B 층 |
|---|---|---|---|---|
| probe | endpoint 가 답한다. shim major 가 맞다 | 모든 요청. 연결 실패는 `Transport_failed`(`lib/keeper/keeper_sandbox_remote.mli:232-240`), major 가 다르면 version error 가 detail 에 이름을 적는다 | 호출 경로에서 뺀다 | 같음 |
| `test -d` endpoint root | root 폴더가 있다 | shim 이 요청마다 설정 root 와 요청 root 를 푼다(`lib/exec_shim/exec_shim.ml:255-292`). 못 풀면 `shim_error` 문장으로 거절한다 | 뺀다. 거절은 shim 문장 그대로 온다 | 닫힌 생성자로 거절 |
| `test -d` Keeper root | Keeper root 가 있다 | 같은 곳 | 뺀다 | 닫힌 생성자로 거절 |
| `git --version`, `rg --version` | 도구가 payload PATH 에 있다 | 그 명령. 실행 파일이 없으면 exit 127 이고 영수증 boundary 가 `Exec_failed` 다(`lib/exec_ssh_protocol/exec_ssh_protocol.mli:278-290`) | 뺀다 | 같음 |
| `df -Pk` | 여유가 바닥 이상이다 | 없다 | 쓰기 권한일 때만, 60초 재사용 | shim 이 쓰기 요청 안에서 `statvfs` |
| `test -s hosts.yml`, `gh auth status` | 로그인이 준비됐고 유효하다 | 없다. 다만 MASC 안에서는 login lane 만 바꾼다 | 사건으로 바뀌는 상태 | 같음 |
| `curl` | `gh` 가 실패한 까닭이 망인지 로그인인지 | 해당 없음 | 검증이 실패할 때만 | 같음 |

- probe 는 `check_preflight` 밖에서 계속 돈다. 서버 프로세스가 endpoint 로 처음 보낼 때(`:909-923`. 저장된 probe 답이 없으면 그때 묻는다. 실패해도 거절하지 않고 가장 새 major 로 보낸다), `masc_keeper_up` 에서 강제로 한 번(`lib/keeper/keeper_turn_up_args.ml:640`), login lane 이 시작할 때 한 번(`lib/keeper/keeper_github_login_lane.ml:174`).
- `masc_keeper_up` 은 지금처럼 모든 단계를 돌고 모든 코드를 이름으로 거절한다. Keeper 를 붙이는 때는 한 번이고, 그때 운영자가 화면 앞에 있다.

### 4.2 A 층: 호출 경로의 `check_preflight`

```ocaml
(* 프로세스 안에만 둔다. 저장하지 않는다 *)
type login_state =
  | Unverified                           (* 시작, login 사건 뒤 *)
  | Verified of github_identity_intent   (* 검증이 통과했다. 다음 사건까지 믿는다 *)
```

- 열쇠는 지금 캐시와 같다(`:1809-1811`). 「거절」은 상태가 아니다. 검증이 실패하면 `Unverified` 로 남고 다음 호출이 다시 검증한다.
- 호출 경로가 하는 일은 둘이다.
  1. 상태가 `Unverified` 면 7·8(실패하면 9)을 돌린다. 통과하면 `Verified` 로 바꾼다. `Verified` 면 연결을 열지 않는다.
  2. 쓰기 권한이면 디스크 값을 본다. 60초 안에 읽은 값이 있으면 그 값을 쓰고, 없으면 `df` 연결 하나를 연다. **이 시계 하나는 B 층까지 남는다.**
- 사건은 코드에 이미 있는 자리 그대로다. login lane 의 네 곳(`keeper_github_login_lane.ml:179, 195, 209, 220`)이 `Unverified` 로 돌린다. `invalidate_preflight` 를 부르는 곳은 이 넷뿐이다(`rg` 로 확인).
- 같은 열쇠의 검증과 `df` 는 하나로 합친다. probe 가 이미 쓰는 방식이다(`:823-843`). 먼저 온 호출이 돌리고 나머지는 그 결과를 받는다.
- 검증이 도는 사이 사건이 오면 그 검증 결과는 저장하지 않는다. 열쇠마다 세대 번호를 두고, 시작할 때의 번호와 끝날 때의 번호가 같을 때만 `Verified` 로 바꾼다.
- 읽기 수명 설정(`MASC_KEEPER_SSH_PREFLIGHT_READ_TTL_SEC`)은 읽는 곳이 없어지므로 이 층에서 지운다.
- 이 상태는 새 Gate 가 아니다. 지금 캐시 칸에서 시각을 뺀 것이다. 디스크에 쓰지 않고, 재시작하면 `Unverified` 에서 다시 시작한다.

**A 층 뒤 연결 수(호출 경로)**

| 경우 | 지금 | A 층 뒤 |
|---|---|---|
| 읽기, 상태 `Verified` | 300초마다 7~8 | 0 |
| 쓰기, 60초 안에 `df` 값 있음 | 0 | 0 |
| 쓰기, `df` 값이 낡음 | 60초마다 7~8 | 1 |
| 서버 시작 뒤 열쇠의 첫 호출, login 사건 뒤 첫 호출 | 7~8 | 2(로그인 없는 endpoint 는 1), 쓰기면 +1. 서버가 그 endpoint 로 보내는 첫 요청이면 probe +1 |
| 로그인이 거절되는 동안의 호출 | 60초마다 8~9 | 호출마다 2~3(겹친 호출은 합쳐서 한 번) |

- 「쓰기 확인 5,194회가 연결 하나씩으로 줄어든다」는 그대로 옮길 수 없다. 지금은 읽기 호출이 시작한 확인도 쓰기 판정을 같이 새로 채운다(캐시 한 칸에 `readable` 과 `writable` 이 같이 있다, `:1794-1802`). A 층에서는 읽기 호출이 `df` 를 돌리지 않는다. 그래서 `df` 횟수는 「앞 60초 안에 `df` 가 없던 쓰기 호출 수」다. 위쪽 끝은 쓰기 호출 전체 12,699건(Execute 9,090 + Edit 1,383 + Write 2,226)이다. 실제 값은 같은 재생에 이 규칙을 넣어 다시 세야 한다.
- 읽기 호출의 「0」은 상태가 `Verified` 일 때의 값이다. 위 표의 넷째·다섯째 줄이 예외다.

**A 층에서 운영자가 잃는 것**

| 지금 호출 때 나오는 코드 | A 층 뒤 호출 때 보이는 것 | 이름 붙은 코드가 남는 곳 |
|---|---|---|
| `<lane>_endpoint_unreachable`, `<lane>_probe_invalid`, `remote_shim_version_skew` | 그 요청의 전송 실패(`Transport_failed`). ssh 가 255 로 끝나면 「ssh client exited 255」(`:589`) | `masc_keeper_up`, login lane |
| `<lane>_root_missing`, `<lane>_keeper_root_missing` | shim 의 거절 문장 `remote_ssh_path_jail_violation: cannot resolve …`(`Shim_refused`) | `masc_keeper_up`, login lane. B 층에서 호출 때도 돌아온다 |
| `remote_git_unavailable`, `remote_ripgrep_unavailable` | 그 명령의 exit 127 과 `Exec_failed` 영수증. Grep 은 `…_read_failed … exit=127`(`lib/keeper/keeper_sandbox_read_backend.ml:200-204`) | `masc_keeper_up` |
| `remote_github_identity_missing`, `remote_github_unreachable` | 검증이 도는 호출에서만 | `masc_keeper_up` |
| `<lane>_disk_low`, `<lane>_disk_probe_failed` | 그대로(쓰기 권한) | 그대로 |

- 늦게 알게 되는 것은 셋이다.
  - 도구가 없다는 사실을 그 도구를 처음 쓸 때 안다.
  - MASC 밖에서 토큰을 지우거나 `hosts.yml` 을 손으로 없앤 것은 preflight 가 아니라 `gh`·`git` 명령의 실패로 안다. 서버를 재시작하거나 login lane 을 돌리면 다시 검증한다.
  - 재부팅 관찰(`boot_id` 변화)과 shim release 차이 WARN 은 probe 에 실려 온다. probe 가 줄어서 lane 상태 도구와 대시보드의 이 칸이 덜 자주 바뀐다(`lib/keeper/keeper_tool_lane_status.ml:76-93`, `lib/server/server_dashboard_http_infra_sandboxes.ml:227-234`). 이 값으로 행동을 고르는 코드는 없다(`rg` 로 확인. 값을 만드는 곳 `:693` 과 표시하는 두 곳뿐이다).
- 지금은 거절도 60초 동안 다시 쓴다. 그래서 endpoint 가 죽으면 그 60초 동안의 호출은 연결을 열지 않고 바로 거절된다. A 층 뒤에는 호출마다 연결을 시도하고 endpoint 의 `connect_timeout_sec` 만큼 기다린다. 거절을 저장하지 않는다는 규칙의 값이다.

**A 층은 워크어라운드인가**

- 저장소의 거부 기준으로 하나씩 봤다.
  - 보이게만 하고 안 고침: 아니다. 단계를 지운다.
  - 문자열 분류기: 넣지 않는다. A 층은 shim 의 거절 문장을 읽어 `root_missing` 으로 바꿔 부르지 않는다. 그렇게 바꾸면 이 기준에 걸린다. 문장은 그대로 전달하고, 이름은 B 층의 생성자가 준다.
  - cap·cooldown·dedup: 새로 넣지 않는다. 겹친 검증을 합치는 것은 같은 사실을 같은 순간에 두 번 묻지 않는 것이고, 시간 창이 없다.
  - M곳 중 K곳: 여덟 단계 가운데 일곱을 시계에서 뗀다(다섯은 지우고 로그인 둘은 상태로 바꾼다). 남는 하나(`df` 의 60초)는 이 RFC 가 B 층에서 지운다고 적는다. 새로 생기는 시계는 없다.
- 그래서 A 층을 받는다. 고친 점은 셋이다. 읽기 수명 설정을 A 층에서 지운다. 겹친 검증을 합치는 일을 A 층에 넣는다. 「쓰기 5,194회에 연결 하나」는 다시 재야 하는 값으로 적는다.

### 4.3 B 층: 요청 안에서 확인하고 닫힌 생성자로 거절한다

```ocaml
(* lib/exec_ssh_protocol/exec_ssh_protocol.mli *)
type request =
  { ...
  ; min_free_kib : int option
    (* Some n: 요청 root 가 놓인 파일 시스템의 여유가 n KiB 아래면 실행하지 않는다.
       None: 보지 않는다(읽기 권한). wire 에서는 없으면 None *)
  }

type execution_boundary =
  | ...                                  (* 지금의 일곱 *)
  | Refused_config_root_unresolved       (* 이 host 의 root 를 못 풀었거나 폴더가 아니다 *)
  | Refused_request_root_unresolved      (* 요청 root 를 못 풀었거나 폴더가 아니다 *)
  | Refused_cwd_unresolved               (* cwd 를 못 풀었거나 폴더가 아니다 *)
  | Refused_disk_low of { available_kib : int; floor_kib : int }
  | Refused_disk_unread                  (* statvfs 가 실패했다 *)
```

- shim 은 jail 확인 자리(`exec_shim.ml:255-292`, `:1413-1442`)에서 이 생성자를 고른다. 자식을 만들기 전이다. root 밖으로 나가는 경로(`escapes`)는 지금처럼 `Refused` 다. 이 RFC 는 그 갈래를 건드리지 않는다.
- 디스크 값은 요청 root 에 `statvfs` 를 불러 `f_bavail × f_frsize` 로 얻는다. `df -Pk` 의 「Available」 칸과 같은 양이다. 바닥 값은 서버가 요청에 싣는다(`MASC_KEEPER_SSH_PREFLIGHT_DISK_FREE_MIN_KIB`, 기본 1,048,576). shim 은 숫자를 정하지 않는다.
- decoder 는 전체 함수다. 모르는 boundary 는 지금처럼 `Error` 다(`lib/exec_ssh_protocol/exec_ssh_protocol.ml:505-514`). `refused_disk_low` 에 숫자 둘 가운데 하나라도 없으면 `Error` 다. 기본값으로 채우지 않는다.
- 서버는 생성자를 지금 쓰는 코드에 `match` 로 잇는다. `_ ->` 는 쓰지 않는다.

| 생성자 | 운영자에게 보이는 코드 |
|---|---|
| `Refused_config_root_unresolved` | `<lane>_root_missing` |
| `Refused_request_root_unresolved` | `<lane>_keeper_root_missing` |
| `Refused_cwd_unresolved` | `<lane>_cwd_missing`(새 코드) |
| `Refused_disk_low { available_kib; floor_kib }` | `<lane>_disk_low: … available_kib=… minimum_kib=…`(지금과 같은 문장) |
| `Refused_disk_unread` | `<lane>_disk_probe_failed` |

- 서버는 쓰기 권한 요청에 `min_free_kib` 를 싣는다. 디스크 거절은 그 요청의 결과로 온다. 호출 경로에 `df` 연결이 없다.
- `masc_keeper_up` 의 디스크 확인도 같은 길로 간다. `true` 를 `min_free_kib` 와 함께 보내는 요청 하나다. `df` 출력을 읽는 코드(`:2024`, `:2068-2086`)를 지운다.
- 지우는 것: `preflight_cache`, `cached_preflight`, `store_preflight`, `preflight_verdict`, `For_testing.clear_preflight_cache`, `MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC`. 옛 값을 읽어 주는 코드는 만들지 않는다.
- 남는 것: `MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED`(전체 스위치), `MASC_KEEPER_SSH_PREFLIGHT_DISK_FREE_MIN_KIB`(바닥 값), A 층의 `login_state`.
- 바닥 아래에서 `request_effect` 로 보낸 명령은 지금도 거절된다. B 층 뒤에도 같다. 자리를 비우는 명령을 어느 권한으로 보내는지는 이 RFC 가 바꾸지 않는다.

### 4.4 B 층의 순서 (D4)

- 섞인 짝은 돌리면 안 된다.
  - 새 서버 + 옛 shim: 옛 shim 은 요청 필드를 이름으로 찾고, 모르는 키를 거절하는 코드가 없다(`exec_ssh_protocol.ml:359-429`, 읽어서 확인). `min_free_kib` 를 무시하고 실행한다. 바닥 확인이 조용히 빠진다.
  - 옛 서버 + 새 shim: 옛 서버는 새 boundary 를 못 읽는다. 그 거절은 전송 오류로 보인다. 실행은 안 됐으니 안전하지만 이름을 잃는다.
- #55599(Effect 상자)는 같은 까닭으로 boundary 를 늘리지 않았다. 「shim 을 서버보다 먼저 바꿔도 그 서버가 읽을 수 있어야 한다」가 그때의 결정이다. (이 문장은 그 커밋의 설명에서 읽었다. 읽은 checkout 에는 그 코드가 없다.)
- build-identity RFC 의 D2·D4 가 이 제약을 없앤다. 서버는 자기와 같은 소스의 shim 만 쓰고(D2), 원격 endpoint 도 probe 에서 신원을 견준다(D4, L3). 같은 소스면 같은 wire 다. 필드나 생성자를 더할 때 버전도 capability 도 필요 없다.
- 읽은 checkout 에서 신원은 microVM hello 까지만 들어와 있다(`exec_ssh_protocol.mli:478-484`). 원격 probe 는 아직 release 문자열을 견주고 WARN 만 낸다(`keeper_sandbox_remote.ml:668-686`). L3 의 PR 상태는 확인하지 않았다.
- 그래서 고를 수 있는 순서는 둘이다.
  - (가) L3 뒤에 B 층을 넣는다. 버전 코드가 없다. B 층은 L3 를 기다린다.
  - (나) L3 전에 넣는다. `major` 에 `V4` 를 더하고, V4 가 아닌 shim 의 endpoint 는 `remote_shim_version_skew` 로 모든 요청을 거절한다. 옛 shim 을 위해 `df` 길을 남기지 않는다. 운영자는 서버를 재시작하기 전에 모든 endpoint 의 shim 을 바꿔야 한다.
- 권장은 (가)다. (나)는 L3 가 들어오면 지울 `V4` 갈래를 만든다.

## 5. 왜 닫히나

| 지금 느린 길 | 닫는 곳 |
|---|---|
| 읽기 호출이 300초마다 7~8 연결 | A 층. 미리 묻던 다섯 단계가 없고 로그인은 상태다 |
| 쓰기 호출이 60초마다 7~8 연결 | A 층에서 1 연결, B 층에서 0 |
| Write 호출의 57% 가 확인을 치름 | 같음 |
| 캐시가 낡은 때 겹친 호출이 확인을 N번 돎 | A 층. 같은 열쇠의 검증을 합친다 |
| endpoint 가 느린 날 확인 하나가 10초를 넘김(꼬리 498건 중 418건이 겹침) | A 층·B 층. 느린 연결이 7~8개에서 0~1개로 준다. 연결 하나가 느린 것 자체는 그대로다 |
| 로그인을 고쳤는데 60초 동안 거절 | A 층. 거절을 저장하지 않는다 |
| 없는 root 가 요청 때는 문장으로만 옴 | B 층. 닫힌 생성자 |
| 디스크가 60초 사이에 바닥 아래로 내려감 | B 층. 쓰기 요청마다 본다 |

## 6. 하드컷

| 무엇 | 언제 | 운영자가 하는 일 |
|---|---|---|
| `MASC_KEEPER_SSH_PREFLIGHT_READ_TTL_SEC` | A 층 | 없음. 설정해 둔 값은 읽지 않는다 |
| 호출 때 나오던 `root_missing`·`keeper_root_missing`·`git`·`rg`·probe 코드 | A 층 | 이 코드로 건 알림이 있으면 `masc_keeper_up` 결과와 §4.2 표의 새 모양으로 바꾼다 |
| 거절의 60초 재사용 | A 층 | 없음 |
| runbook 의 수명 설명(`docs/operations/ssh-endpoints-runbook.md:262-270`) | A 층, B 층 | 없음. 같은 PR 이 고친다 |
| `MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC`, preflight 캐시, `df` 출력 읽기 | B 층 | 없음 |
| endpoint 의 shim | B 층 | (가)면 L3 의 절차를 따른다. (나)면 서버 재시작 전에 모든 endpoint 에서 shim 을 다시 설치한다. 변경 기록에 「Fresh state required」로 적는다 |

## 7. 층과 시험

| 층 | 내용 | 수용 시험 |
|---|---|---|
| A | 호출 경로에서 1~5 단계 삭제, `login_state`, 검증 합치기와 세대 번호, 읽기 수명 설정 삭제 | 아래 A1~A8 |
| B | `min_free_kib`, boundary 다섯, shim 의 `statvfs`, 서버의 `match`, 캐시·쓰기 수명·`df` 읽기 삭제 | 아래 B1~B5 |

시험은 연결 수와 생성자를 본다. 문장의 낱말은 보지 않는다. A 층 시험은 지금 있는 가짜 ssh 를 쓴다(`test/test_keeper_ssh_preflight.ml`, 부른 횟수를 파일에 센다).

- A1. 읽기 권한 첫 호출은 검증 연결 2개다(probe 답이 아직 없으면 probe 하나가 더 붙는다). 둘째 호출부터 0개다. 시계를 얼마나 돌려도 0개다.
- A2. 로그인이 없는 endpoint 는 첫 호출의 검증 연결이 1개, 그 뒤 0개다.
- A3. 쓰기 권한은 첫 호출에 `df` 하나가 더 붙는다. 60초 안의 다음 호출은 0개, 60초 뒤는 1개다.
- A4. login 사건 뒤 첫 호출은 다시 2개다.
- A5. `gh` 가 실패하는 동안은 호출마다 다시 검증한다. 가짜 ssh 를 성공으로 바꾸면 바로 다음 호출이 통과한다.
- A6. fiber N개가 같은 열쇠로 동시에 부르면 검증 연결은 2개다. 2N개가 아니다.
- A7. 검증이 도는 사이 login 사건이 오면 그 결과는 저장되지 않는다. 다음 호출이 다시 검증한다. 세대 번호 비교를 지운 변이에서 이 시험이 실패해야 한다.
- A8. `masc_keeper_up` 길은 지금처럼 여덟 단계를 돌고, 고장마다 지금과 같은 코드로 거절한다. 지금의 `test_named_failures` 가 이 길로 옮겨 간다.
- B1. 요청과 영수증의 encode → decode 가 원래 값을 돌려준다(새 필드, 새 생성자 다섯). 모르는 boundary 와 숫자가 빠진 `refused_disk_low` 는 `Error` 다.
- B2. shim(Linux): 바닥을 `max_int` 로 보내면 `Refused_disk_low` 이고 `available_kib` 가 0보다 크다. 자식은 만들어지지 않는다. 바닥 0이면 실행한다.
- B3. shim: 없는 요청 root, 없는 cwd, 폴더가 아닌 root 가 각각 제 생성자로 거절된다.
- B4. 서버: 생성자마다 §4.3 표의 코드로 이어진다. `match` 가 닫혀 있어 생성자를 더하면 컴파일이 멈춘다.
- B5. 가짜 ssh: 쓰기 호출을 60초 넘게 띄워 여러 번 보내도 연결 수는 명령 수와 같다.

**TLA+**

- 원격 준비 확인이나 로그인 상태를 다루는 spec 은 없다. 저장소의 `.tla` 44개 가운데 `remote_ssh`·preflight·login·shim 을 말하는 것은 `specs/boundary/SandboxDispatch.tla` 하나다. 이 spec 은 profile 이 어느 경로로 가는지만 본다. 변수는 `meta_profile`, `request_pending`, `dispatched_via` 셋이다.
- A 층은 동시성 규칙 하나를 새로 넣는다(검증과 login 사건이 겹칠 때). 그래서 작은 spec 을 A 층에 같이 넣기를 권한다.
  - 불변식: 상태가 `Verified` 면, 마지막 login 사건보다 뒤에 시작한 검증이 통과한 것이다.
  - `BugAction`: 사건보다 먼저 시작한 검증의 결과를 저장한다. `NextBuggy` 에서 불변식이 깨져야 한다. 정상 cfg 와 buggy cfg 를 둘 다 돌린다.

## 8. 고르지 않은 것

| 대안 | 고르지 않은 이유 |
|---|---|
| 수명을 더 늘린다(600초, 1800초) | 과거 재생에서 1800초도 다섯에 하나가 남았다. 낡은 통과를 믿는 시간이 같이 늘어난다. 쓰기 쪽은 늘릴 수 없다 |
| 호출이 올 때마다 수명을 민다 | 바쁜 Keeper 는 영영 다시 확인하지 않는다. 시계가 뜻을 잃는다. 그 결과는 사건 없는 A 층이다 |
| 뒤에서 미리 돌려 둔다 | 쉬는 Keeper 를 위해 연결을 쓴다. 시계는 그대로다. 겹친 호출 문제도 남는다 |
| SSH master 재사용(`ControlMaster`) | 자격 증명을 바꾼 뒤에도 옛 연결이 일한다. 코드가 일부러 막았다. 따로 정할 일이다(D5) |
| 단계를 나란히 돌린다 | 단계는 endpoint 의 동시 실행 자리(`max_concurrent_sessions`, Keeper 들이 같이 쓴다)를 차지한다(`:1566`). 확인 하나가 자리 여럿을 잡는다. 연결 수는 그대로다 |
| 단계를 `sh -c` 한 줄로 묶는다(8 → 4) | 연결 넷이 남고, 묶음 스크립트와 그 출력 읽는 코드가 새로 생긴다. 없앨 수 있는 단계를 싸게 만드는 일이다. D1 을 받지 않을 때의 차선이다 |
| Write·Edit 스크립트 안에서 `df` 를 본다 | 그 둘은 되지만 `request_effect` Execute 는 못 한다. B 층 전까지 디스크 확인이 두 벌이 된다 |
| shim 문장을 읽어 `root_missing` 으로 바꿔 부른다 | 문자열 분류기다 |

## 9. 운영자가 정할 것

| | 무엇 | 예 | 아니오 | 권장 |
|---|---|---|---|---|
| D1 | 호출 경로에서 probe·`test -d` 둘·`git`·`rg` 확인을 뺀다 | 읽기 확인이 사라진다. 없는 root·도구·죽은 endpoint 는 그 요청의 실패로 안다. 이름 붙은 코드는 `masc_keeper_up` 에 남는다(§4.2 표) | 지금대로 한 번에 7~8 연결. 줄이려면 `sh -c` 묶음(연결 4)뿐이다 | 예 |
| D2 | 로그인 판정을 시계로 버리지 않고 login 사건으로만 바꾼다 | MASC 밖에서 토큰이 사라진 것은 `gh`·`git` 실패로 안다. 고친 로그인은 다음 호출에 바로 통한다 | 읽기 호출이 300초마다 연결 2개를 계속 쓴다. 시계가 남는다 | 예 |
| D3 | 디스크 바닥을 shim 이 쓰기 요청 안에서 본다(wire 변경, shim 다시 설치) | 쓰기 호출의 `df` 연결과 마지막 시계가 사라진다. 없는 root 가 다시 이름으로 거절된다 | A 층에서 멈춘다. 쓰기 호출이 60초마다 연결 하나를 쓰고 `MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC` 가 남는다 | 예 |
| D4 | B 층을 build-identity L3 뒤에 넣는다 | 버전 코드 없이 들어간다. L3 를 기다린다 | L3 전에 `V4` 로 넣는다. 서버 재시작 전에 모든 endpoint shim 을 바꿔야 하고, 나중에 지울 갈래가 생긴다 | 예(뒤에) |
| D5 | SSH 연결은 요청마다 새로 연다는 규칙을 다시 본다 | 모든 명령의 연결 값(짧은 명령 p50 0.478초, microVM 은 0.249초)이 줄 수 있다. 대신 자격 증명을 바꾼 뒤에도 옛 연결이 일하는 창이 생긴다. 따로 RFC 와 측정이 필요하다 | 지금 규칙 그대로다. 이 RFC 는 그 위에서 선다 | 이 RFC 에서는 정하지 않는다 |
| D6 | microVM 에서 턴의 첫 sandbox 호출이 느린 것을 따로 본다 | 아래 측정으로 후속을 연다. guest 를 이어받는지 바꾸는지를 먼저 잰다 | 그대로 둔다 | 따로 후속 |

**D6 의 측정(2026-11-24~30, microVM, Execute 19,515건·파일 도구 2,409건, Keeper 턴 2,518개)**

| | 호출 수 | p50 | p75 | p90 | p99 | 2초 이상 | 10초 이상 | 합 |
|---|---|---|---|---|---|---|---|---|
| 턴의 첫 sandbox 호출 | 2,413 | 0.406초 | 1.14초 | 4.54초 | 41.4초 | 17.7% | 6.1% | 1.65시간 |
| 그 뒤 호출 | 16,922 | 0.007초 | 0.020초 | 0.12초 | 1.93초 | 1.0% | 0.0% | 0.44시간 |

- Read 가 턴의 첫 sandbox 호출일 때 p50 0.70초·p90 11.65초(33건)이고, 그 뒤에는 0.09초·0.44초(1,023건)다.
- microVM 명령 밖 시간의 79%(2.09시간 중 1.65시간)가 턴의 첫 호출에 있다. 10초 이상은 약 147건이다.
- 크기는 원격 확인 값(Execute 만 9.27시간)의 다섯에 하나쯤이다. guest 를 누가 갖고 있는지의 문제라 이 RFC 와 원인이 다르다. 서버 로그는 읽지 않았다. 이 RFC 는 설계하지 않는다.

## 10. 배포 뒤 재는 것

같은 재생을 같은 규칙(읽기 300초·쓰기 60초)으로 다시 돌린다. 옛 규칙이 「확인」이라고 예측한 줄을 본다.

| 값 | 지금 | A 층 뒤 기대 | B 층 뒤 기대 |
|---|---|---|---|
| 확인을 예측한 Execute 의 명령 밖 p50(읽기) | 2.73초(읽기·쓰기 합친 값) | 캐시 줄과 같은 수준(0.011초 근처) | 같음 |
| 같은 값(쓰기) | 같음 | 연결 하나만큼(어림 0.3~0.5초) | 캐시 줄과 같은 수준 |
| 느린 호출 비율, 읽기 300초 위 칸 | 89~99.5% | 300초 아래 칸과 같은 2~6% | 같음 |
| 느린 호출 비율, 쓰기 60초 위 칸 | 92.6~100% | 60초 아래 칸에 가깝게(연결 하나는 대개 1초 아래) | 60초 아래 칸과 같게 |
| 파일 도구 p50, 확인 예측 줄 | Read 2.93 / Grep 3.15 / Edit 3.24 / Write 3.07초 | Read·Grep 은 0.31·0.33초 근처. Edit·Write 는 캐시 값에 연결 하나를 더한 값 | Edit 0.59, Write 0.30초 근처 |
| 확인을 예측한 Execute 의 명령 밖 합 | 9.27시간 | 다시 잰다 | 다시 잰다 |
| `disk_low` 거절 수 | 배포 전에 같은 창으로 센다 | 비슷해야 한다 | 비슷하거나 조금 는다(요청마다 본다) |
| `remote_github_identity_missing` 거절 수 | 배포 전에 같은 창으로 센다 | 같거나 준다 | 같음 |
| 로그인이 깨진 채 통과한 뒤 `gh`·`git` 이 인증 실패로 끝난 호출 수 | 세지 않았다 | 세어서 D2 의 값을 본다 | 같음 |

- 「기대」 칸의 초 값은 예측이다. 연결 하나의 값을 따로 잰 적이 없다.
- 10초 이상 꼬리(지금 498건, 2.40시간)를 같은 창 길이로 다시 센다. 확인과 겹친 418건이 정말 확인 때문이면 A 층 뒤에 읽기 쪽이 사라지고 쓰기 쪽은 연결 하나만큼만 남는다. 줄지 않으면 「겹친다」가 원인이 아니었다는 뜻이다. 캐시를 예측한 80건은 그대로 남을 것으로 본다.

## 11. 확인하지 않은 것과 열린 질문

**확인하지 않은 것**

- 실행해 본 것은 없다. 모두 코드를 읽은 판단이다. dune 과 `masc` 는 돌리지 않았다.
- shim 이 `statvfs` stub 을 링크할 수 있는지. shim 이 이미 `statvfs(2)` 를 부르는 C 파일을 싣고 있고(`lib/exec_shim/agent_stub.c:86`), stub 선언은 두 빌드가 같이 읽는 `lib/exec_shim/shim_libraries.inc` 에 있다. 빌드는 하지 않았다.
- Grep 이 `rg` 없는 endpoint 에서 Keeper 에게 보여 주는 최종 문장. `…_read_failed … exit=127` 로 간다고 읽었다.
- Execute 가 `Shim_refused` 와 전송 실패를 Keeper 에게 보여 주는 최종 문장.
- 서버가 직접 돌리는 `git` 명령이 `git` 없는 endpoint 에서 내는 문장.
- A 층 뒤의 `df` 횟수(§4.2). 재생을 다시 돌려야 한다.
- `gh auth status` 하나가 걸리는 시간.
- build-identity L3 가 어디까지 왔는지.

**열린 질문**

- Q1. 재부팅 관찰(`boot_id`)을 계속 자주 보고 싶으면 B 층에서 trailer 에 실을 수 있다. 지금은 표시에만 쓰여서 넣지 않았다.
- Q2. `Refused_cwd_unresolved` 의 새 코드 이름(`<lane>_cwd_missing`). B 층 PR 에서 정한다.
- Q3. A 층의 `df` 재사용 60초를 B 층 전에 설정에서 떼어 상수로 둘지. B 층이 곧 따라오면 그대로 둔다.
