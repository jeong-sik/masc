---
rfc: "effect-mode-stays-inside-the-keeper-root"
title: "Effect 명령도 자기 Keeper root 밖을 읽지 못한다"
status: Active
created: 2026-11-27
updated: 2026-11-29
author: claude
related: []
---

# RFC effect-mode-stays-inside-the-keeper-root: Effect 명령도 자기 Keeper root 밖을 읽지 못한다

- 상태: **Active**. 방향은 운영자가 정했다(2026-11-27). 이 문서는 구현과 같은 stack 으로 병합된다. 2026-11-29 에 1층·2층과 3층의 (a)가 native stack 의 PR 로 올라가 있다. 문서는 #55614 에 올라가 있고 3층의 (b)·(c)는 아직 올라가지 않았다. #37324 의 11-05 댓글이 낸 세 길 가운데 (3) 「같은 endpoint 끼리는 믿고 닫는다」를 거절했다. 운영자 말은 「기계당 다른 계정일 수 있다고 본다」였다.
- 계기: #37324 의 남은 2층. 1층(요청 root 를 Keeper root 로 맞추기)은 #37325 로 병합됐다.
- 코드 좌표는 `origin/main` `424198d565789` 에서 읽었다.
- 운영 숫자는 운영 workspace 의 tool call 장부와 운영자가 만든 endpoint 설정을 2026-11-27 에 읽어 셌다. endpoint·Keeper·계정 이름은 이 문서에서 가린다.
- endpoint 에 접속하거나 명령을 돌리지 않았다. 토큰도 읽지 않았다.

## 0. 요약

- 같은 endpoint 의 Keeper 는 같은 Unix 계정으로 돈다. 각자의 GitHub 토큰은 `<remote_root>/<keeper>/.config/gh` 에 있다.
- shim 은 Effect 명령을 상자 없이 돌린다. 그래서 Keeper A 의 `cat` 이 Keeper B 의 토큰 파일을 읽는다.
- 이 RFC 는 여섯 가지를 정한다.
  1. Effect 도 Landlock 상자 안에서 돈다. 네트워크는 막지 않는다(D1).
  2. 상자는 허용 목록이다. 자기 Keeper root, `/tmp`, 시스템·toolchain 읽기 경로만 연다(D2).
  3. 운영자가 더하는 경로가 Keeper root 를 덮으면 shim 이 설정을 거절한다(D3).
  4. Effect 의 `HOME` 은 자기 Keeper root 다(D4).
  5. 상자를 못 만드는 호스트에서는 Effect 를 거절한다(D5).
  6. 상자는 transport 를 가리지 않는다. microVM guest 도 같은 규칙이다(D6).
- 이 결정은 RFC-0422 §3.1 의 `mode = Effect (* 지금과 같다. 제한 없음 *)` 를 뒤집는다(§2).

## 1. 지금 모습

### 1.1 결함 경로

- Keeper root 는 `<remote_root>/<keeper>` 다(`lib/keeper/keeper_sandbox_remote.ml:234`·`:246`).
- gh 설정은 그 안의 `.config/gh` 다(`:260`). 매 요청에 `GH_CONFIG_DIR` 로 실린다(`:528`).
- #37325 뒤로 요청의 `remote_root` 는 Keeper root 다(`:1548`). shim 은 cwd 가 그 안인지만 본다.
- shim 은 `Effect` 를 `Run_effect` 로 바꾼다(`lib/exec_shim/exec_shim.ml:604`·`:605`). 이 갈래는 상자를 만들지 않는다(`:1466`).
- `cat` 은 관측 명령 표에 있다(`lib/keeper/keeper_gate_readonly.ml:91`). endpoint 의 shim 이 `observe` 를 광고하면 Observe 상자로 judge 없이 가고, 그 상자는 `/` 를 읽기로 연다. 광고하지 않으면 judge 로 간다(`lib/keeper/keeper_gate.ml:233`).
- 경로 검사는 쓰는 명령(`rm`·`cp`·`mv` 등)의 operand 만 본다(`lib/exec_policy/execute_script_paths.ml:300`). 이름을 못 붙인 operand 는 그냥 보낸다(`:23`).
- 그래서 `cat <remote_root>/<이웃>/.config/gh/hosts.yml` 은 상자로도 경로 검사로도 막히지 않는다. 상자가 없으면 Effect 는 상자 없이 돌고, 경로 검사는 읽기 명령의 경로를 보지 않는다. judge 에게 가는 길은 모델의 판단이고, 이 문서는 그것을 경계로 세지 않는다.
- 쓰기도 막히지 않는다. 이웃 checkout 의 `.git/hooks` 에 파일을 쓰면, 이웃이 다음 `git commit` 에서 그 코드를 자기 토큰으로 돌린다.
- 운영 runbook 도 이 경계를 적는다. 「Every keeper on an endpoint logs in as the same unix account」(`docs/operations/ssh-endpoints-runbook.md:281`).
- 오늘 재현하지 않았다. 판정은 코드 읽기다.

### 1.2 운영 endpoint 의 모양

- `remote_ssh` Keeper 13명이 endpoint 4곳을 쓴다(4·4·3·2명).
- endpoint 는 운영자가 만든 Linux 컨테이너 둘에 있다.
  - 컨테이너 A: endpoint 셋이 Unix 계정 셋이다. 계정마다 GitHub 계정 하나를 쓴다. Keeper root 는 그 계정 소유 `0700` 이다. 계정이 다르면 OS 권한이 막는다.
  - 컨테이너 B: Unix 계정 하나에 Keeper 넷이다. 팀 공유 디렉터리 `/masc-shared/<team>`(`0775`)를 따로 둔다.
- 두 컨테이너 모두 `remote_root=/masc-work` 다. `remote_root` 는 어느 계정 `HOME` 아래에도 있지 않다.
- 두 shim 설정의 `path=` 는 `/home/opam/.opam/5.5/bin` 으로 시작한다. env 파일은 `OPAMROOT=/home/opam/.opam` 을 준다.
- 같은 계정의 Keeper 는 그 계정의 `HOME` 도 같이 쓴다.
- 최근 masc PR 에 나온 Keeper 리뷰 계정도 endpoint 마다 하나다. 운영자는 이 배치에 기대지 않기로 했다.
- 커널이 Landlock 을 켰는지, 배포된 shim 이 `observe` 를 광고하는지는 **확인 필요**다. RFC-0422 §1.2 는 다른 Apple container guest 에서 커널 6.18.35 와 `lsm=…landlock…` 을 쟀다(2026-09-05). 이 두 컨테이너는 재지 않았다. shim probe 의 `capabilities` 에 `observe` 가 있으면 Landlock ABI 1 이상이다. 배포 전 준비(§6)이 두 물음을 같이 답한다.

### 1.3 Effect 명령이 실제로 쓰는 것

창은 2026-11-26 09:00 ~ 11-27 13:00 KST 다. `tool=Execute`, `sandbox_profile=remote_ssh` 기록은 10,892건이다. shim 영수증 10,803개는 모두 `mode=effect` 다.

| 명령 글자에 나온 것 | 기록 수 |
|---|---|
| `gh` | 6,779 |
| `git` | 1,118 (`push` 47, `fetch`·`clone`·`pull` 296) |
| `python`·`python3` | 621 |
| `dune` | 365 |
| `npm`·`pnpm`·`npx`·`yarn` | 341 |
| `opam` | 75 |
| `/tmp` | 940 |
| `/masc-work/…` | 1,429 (자기 root 1,415, 이웃 root 5) |
| `/masc-shared/…` | 297 (컨테이너 B 만) |
| `$HOME`·`~/` | 9 |
| `.config/gh`·`hosts.yml`·`/proc/`·`/dev/shm` | 0 |

- 이 숫자는 명령 글자에 그 낱말이 나온 기록 수다. 프로그램이 실제로 연 파일 수가 아니다. 예를 들어 `gh` 는 `hosts.yml` 을 글자 없이 읽는다.
- 이웃 root 5건은 모두 컨테이너 B 다. 둘은 이웃 root 의 opam toolchain 을 빌려 썼다. 셋은 이웃이 모은 데이터를 읽었다.
- 이 5건(0.05%)은 상자가 들어가면 실패한다. 공유할 것은 Keeper root 밖으로 옮겨야 한다(§6 배포 전 준비).

### 1.4 microVM 과 Docker

- microVM guest 는 workspace 와 Keeper 한 쌍에 하나다. 이름은 `masc-keeper-vm-<keeper>-<network>-<base_path>` 다(`lib/keeper/keeper_sandbox_container_name.ml:110`).
- guest 에 붙는 것은 자기 identity(읽기 전용), 자기 work·build volume, shim(읽기 전용), workspace 설정(읽기 전용)이다(`lib/keeper/keeper_turn_sandbox_runtime_start_failure.ml:207`).
- 이웃 Keeper 의 토큰은 guest 안에 없다. microVM 에는 이 결함이 없다.
- Docker 는 이미 Effect 를 거절한다(`keeper_sandbox_remote.ml:1513` `docker_observe_mode_required`).

## 2. RFC-0422 이 Effect 를 열어 둔 이유

RFC-0422 는 #53438 숙청으로 지워졌다. 원문은 `git show 3027df8afc334^:docs/rfc/RFC-0422-the-executor-proves-observation-the-judge-sees-only-what-the-sandbox-refused.md` 로 읽는다.

RFC-0422 의 주제는 judge 를 건너뛸 관측 증명이었다. Effect 를 열어 둔 근거는 따로 쓰지 않았다. 본문에서 읽히는 근거는 넷이고, 지금 맞는지는 이렇다.

| RFC-0422 의 근거 | 지금 |
|---|---|
| 승인된 요청은 replay 가 Effect 로 다시 돈다(§3.2). Effect 를 지키는 것은 표와 judge 다. | **맞지 않다.** 표와 judge 는 글자를 본다. `cat` 은 judge 없이 돈다. 경로는 커널만 강제한다. RFC-0422 도 상자를 「표나 파서가 틀릴 자리가 없다」고 골랐다. |
| guest 의 파일 쓰기는 호스트에 닿지 않고, 밖으로 나가는 길은 네트워크뿐이다(§1.2). | **microVM 에는 맞다.** §1.4 대로 guest 에 이웃이 없다. |
| Effect 는 네트워크와 쓰기가 필요하다(`gh pr create`, `git push`, `dune build`). Observe 상자는 둘 다 막는다. | **맞다.** 그래서 이 RFC 의 상자는 파일 시스템만 다룬다. 소켓은 막지 않는다. |
| 한 머신에 Keeper 계정이 여럿이면 「disposable guest」 전제가 성립하지 않을 수 있고, 성립시킬 의무도 없다(§1.2). 공유 계정은 §3.4 의 `private_home` 선언으로 `guest_local` 에서만 다뤘다. | **운영자가 뒤집었다**(2026-11-27). 같은 endpoint 의 Keeper 도 서로의 토큰을 읽지 못해야 한다. |

이 RFC 는 RFC-0422 §3.1 의 `mode = Effect (* 지금과 같다. 제한 없음 *)` 를 뒤집는다. Observe 와 Guest_local 의 상자는 그대로 둔다.

## 3. 결정

### D1. Effect 도 Landlock 상자 안에서 돈다

- 상자는 지금 Observe 상자와 같은 자리에서 건다. shim 이 fork 한 자식에서 exec 직전에 `no_new_privs` 와 Landlock ruleset 을 건다.
- `execution_plan` 의 `Run_effect` 는 없어진다. Effect 는 상자 있는 갈래 하나로만 돈다.
- seccomp 소켓 필터는 걸지 않는다. Effect 는 `gh`·`git` 으로 네트워크에 나가야 한다.
- 상자가 다루는 권한은 지금 Observe 와 같다. 커널 ABI 가 아는 파일 시스템 권한 전부다(`lib/exec_shim/observe_stub.c` `handled_fs_for_abi`).
- 상자의 root 는 요청의 `remote_root` 다. shim 은 이미 그것이 설정의 `remote_root` 안인지 본다.
- 서버가 endpoint root 로 보내는 요청이 둘 있다. 첫 `mkdir -p <keeper root>`(`:1777`)와 endpoint 점검(`:1947`)이다. 이 둘의 상자는 endpoint root 전체를 연다. 명령은 서버가 고정하고, Keeper 는 요청 root 를 고르지 못한다.

### D2. 상자는 허용 목록이다

| 경로 | 권한 |
|---|---|
| 요청 root(`<remote_root>/<keeper>`) | 상자가 다루는 권한 전부 |
| `/tmp` | 상자가 다루는 권한 전부 |
| `/usr` `/bin` `/sbin` `/lib` `/lib64` `/etc` `/opt` `/proc` `/sys` | 읽기·디렉터리 읽기·실행 |
| `/dev/null` | 읽기·쓰기(지금 상자와 같은 장치 번호 검사) |
| `/dev/zero` `/dev/urandom` `/dev/random` | 읽기 |
| shim 설정 `read_roots=` | 읽기·디렉터리 읽기·실행 |
| shim 설정 `write_roots=` | 상자가 다루는 권한 전부 |

- 그 밖에는 허용 규칙이 없다. 이웃 Keeper root 가 공유 허용 경로 밖에 있으면 Effect 프로세스의 직접 파일 읽기와 쓰기가 거절된다. 로컬 IPC의 운영 조건은 §5를 따른다.
- 호스트에 없는 내장 경로(예: `/lib64`)는 규칙을 만들지 않는다. 열 것이 없다.
- 호스트에 없는 `write_roots` 항목도 규칙을 만들지 않고 요청은 돈다. 쓰기 root 는 접근을 더하기만 하므로, 없으면 더해지는 것이 없을 뿐이다. guest 의 build volume 은 backend 에 따라 있다(D6). 호스트에 없는 `read_roots` 항목은 요청을 거절한다. `path=` 가 그 아래의 toolchain 을 가리킬 수 있고, 거절이 몇 번째 항목인지 말한다.
- 건너뛴 `write_roots` 항목은 어디에도 남지 않으면 운영자가 volume 이름을 틀리게 적은 것을 payload 의 실패로만 알게 된다. 상자를 만든 결과에 항목 번호가 남고(오름차순), shim 의 요청 trace 에 `plan=effect_boxed_without_write_roots=<번호,…>` 줄이 요청 줄 다음에 하나 더 적힌다. 모든 항목이 있으면 그 줄이 없다. trace 는 shim 이 시작할 때의 `TMPDIR` 아래 `masc-shim-<uid>/requests.log` 다(보통 `/tmp`). build volume 이 없는 guest 에서는 이 줄이 요청마다 적힌다. 거기서는 이름을 틀렸다는 신호가 아니다.
- 공유 `/tmp` 와 `write_roots` 는 그 계정의 모든 Keeper 가 쓴다. 거기 둔 프로그램을 다른 Keeper 가 바꾸면, 다음 payload 는 그것을 자기 토큰으로 돌린다. 그래서 `read_roots`·`write_roots` 의 항목이 `/tmp` 이거나 그 아래이고, `read_roots`·`path` 의 항목이 `write_roots` 항목이거나 그 아래이면 설정을 거절한다(D3). `write_roots` 항목이 시스템 읽기 root 아래에 있어도 `path` 는 그 아래를 가리킬 수 없다. 공유 toolchain 은 둘 다 아닌 곳에 둔다.
- `env_file` 은 모든 payload 에게 주어진다. payload 가 쓸 수 있는 곳(`/tmp`, `write_roots` 항목 아래)에 있으면 다음 payload 에게 다른 환경을 줄 수 있어서 거절한다.
- `/proc` 을 열어도 이웃 프로세스의 민감한 `/proc` 파일은 커널이 막는다. Landlock 은 도메인 밖 프로세스에 ptrace 계열 접근을 막는다(kernel 문서 「Ptrace restrictions」).
- 운영 컨테이너 둘은 `read_roots=/home/opam/.opam` 을 적는다. 컨테이너 B 는 `write_roots=/masc-shared/<team>` 을 적는다.

### D3. 설정이 Keeper root 를 덮으면 shim 이 거절한다

- Landlock 은 허용만 한다. 허용한 부모 아래의 경로 하나를 뺄 방법이 없다(kernel 문서). 그래서 겹침은 설정에서 막는다.
- `read_roots`·`write_roots` 의 항목이 `remote_root` 와 같거나, 그 조상이거나, 그 안이면 `remote_ssh_shim_config_error` 다.
- 내장 경로도 같은 검사를 받는다. 예를 들어 `remote_root` 가 `/opt` 아래면 설정을 거절한다. 이 검사는 글자를 본다. 링크를 지나 시스템 읽기 root 아래로 풀리는 요청 root 는 요청 때 거절한다(§5). 설정의 `read_roots`·`write_roots` 항목과 요청 root 는 링크여서는 안 된다. shim 이 그 경로를 따라가지 않고 거절한다. 시스템 읽기 root 는 링크를 따라간다(merged-/usr).
- 설정의 경로 값에 NUL 바이트가 있으면 거절한다. 커널은 NUL 에서 경로를 끝내므로, 글자로는 다른 경로가 커널에는 허용 목록 안의 경로가 될 수 있다.
- `path=` 의 항목이 시스템 읽기 root 나 `read_roots` 항목 아래가 아니면 거절한다. 실행 때 `EACCES` 로 알기 전에 설정을 읽을 때 안다. `write_roots` 는 프로그램을 허용하지 않는다(D2).
- `read_roots`·`write_roots` 의 항목이 `/tmp` 이거나 그 아래면 거절한다. `read_roots` 의 항목이 `write_roots` 항목이거나 그 아래면 거절한다. `path` 의 항목이 `write_roots` 항목이거나 그 아래면 거절한다. `env_file` 이 `/tmp` 나 `write_roots` 항목 아래면 거절한다(D2). 글자를 접어(`.`·`..`) 본다.
- 글자 검사는 경로 중간의 링크를 지나간다. 그래서 요청 때, 상자를 만들기 전에, 호스트에 있는 항목을 풀어서 다시 본다. `read_roots`·`write_roots` 항목이 `remote_root` 나 그 안, 또는 그 위의 디렉터리로 풀리면(글자 검사의 `overlaps_jail` 과 같은 둘 다의 방향), `read_roots`·`path` 항목이나 `env_file` 이 `/tmp` 나 `write_roots` 항목 아래로 풀리면 `effect_box_error` 로 거절한다. 오류는 키와 항목 번호를 말하고 경로는 말하지 않는다. 호스트에 없는 경로는 이 검사에 들어가지 않는다. 없는 `write_roots` 항목은 요청이 돈다(D2).
- slash 를 써서 요청되지 않은 이름을 `path=` 에서 찾으면, 찾은 프로그램의 풀린 경로에 같은 규칙을 한 번 더 적용한다. `path=` 의 항목이 깨끗해도 그 안에 선 링크가 쓰기 root 나 다른 Keeper root 의 프로그램을 가리킬 수 있다. slash 를 써서 직접 가리킨 프로그램은 그 Keeper 의 자기 선택이고 상자 안에서 도니 보지 않는다. 거절은 payload 가 시작하기 전에 오고 `Refused` 영수증에 `effect_box_error` 로 적힌다. 거절된 요청은 trace 에 `plan=refused_effect_box` 로 적힌다.
- 컨테이너 B 의 이웃 root 사용 5건은 이 규칙 때문에 설정으로 풀 수 없다. 공유할 것은 Keeper root, `/tmp`, `write_roots` 밖에 둔다.

### D4. Effect 의 `HOME` 은 자기 Keeper root 다

- 같은 계정의 Keeper 는 `HOME` 을 같이 쓴다(§1.2). `HOME` 이 같이 쓰기 가능하면 상자를 돌아가는 길이 생긴다.
  - A 가 `~/.gitconfig` 에 `core.hooksPath`·`credential.helper`·`core.fsmonitor` 를 적는다.
  - B 의 다음 `git` 이 그 명령을 B 의 상자 안에서 돌린다. 그 상자는 B 의 토큰을 읽는다.
- `HOME` 을 읽기 전용으로 두면 `npm`(341건)과 `~/.cache` 를 쓰는 도구가 깨진다.
- 그래서 Effect 의 `HOME` 은 요청 root 다. `TMPDIR` 은 `<요청 root>/.tmp` 다. shim 이 없으면 `0700` 으로 만든다.
- gh 는 바뀌지 않는다. `GH_CONFIG_DIR` 은 이미 `<요청 root>/.config/gh` 이고, 이것이 새 `~/.config/gh` 다.
- git 은 계정 `HOME` 의 `.gitconfig` 를 더 읽지 않는다. bootstrap 이 로그인 뒤 두 줄을 더 돌린다(`lib/keeper/keeper_remote_git_config.ml`). `HOME=<keeper root>`·`GH_CONFIG_DIR=<keeper root>/.config/gh` 로 `gh auth setup-git` 을 돌려 credential helper 를 Keeper root 에 두고, 계정의 `~/.gitconfig` 에 `user.email` 이 있으면 그것을 Keeper root 에 적는다. 읽을 때 프로필의 `GIT_CONFIG_GLOBAL` 은 빼는데, shim 이 payload 환경에 그 변수를 넣지 않으니 Keeper 의 git 이 전에 읽던 파일이 `~/.gitconfig` 이기 때문이다. 다시 돌리면 계정에 email 이 있을 때만 root 에 있던 값을 계정의 값으로 바꾼다. 줄이 실패하면 bootstrap 은 0 이 아닌 값으로 끝난다. 첫 줄이 실패하면 로그인은 끝나 있고(`hosts.yml` 이 root 에 있다) `.gitconfig` 은 없다. 둘째 줄만 실패하면 helper 는 있고 email 은 없다. 둘 다 bootstrap 을 다시 돌리면 끝난다. endpoint 의 로그인 셸에 `git` 이 없으면 첫 줄이 로그인 뒤에 실패한다. 두 줄은 쓸 파일도 `GIT_CONFIG_GLOBAL=<keeper root>/.gitconfig` 로 이름한다. 계정 프로필이 그 변수를 내보내는 세션에서는 `git config --global` 이 그 변수가 가리키는 파일에 쓴다. 2026-11-29 실측: 변수를 넣으면 두 줄이 exit 0 으로 끝나고 helper 는 그 파일에 가서 Keeper root 에는 없었다. Keeper 의 git 은 그 변수를 받지 못하니 root 의 파일만 읽는다. author 이름은 모든 lane 이 env 로 Keeper 이름을 넣는다. 계정의 `~/.npmrc`·`~/.netrc`·`~/.ssh` 는 이 문서가 옮기지 않는다. 쓰는 endpoint 는 운영자가 Keeper root 에 따로 둔다.
- 캐시도 Keeper 마다 따로 생긴다. 디스크를 더 쓰고 첫 빌드가 느려진다. 대신 이웃이 캐시를 바꿔치기할 수 없다.

### D5. 상자를 못 만들면 Effect 를 거절한다

- shim 은 Landlock ABI 가 3 미만이면 Effect 요청을 거절한다. 오류 코드는 `effect_box_unsupported` 다. ABI 1·2 에서는 truncate 를 막지 못해 Keeper A 가 Keeper B 의 토큰 파일을 비울 수 있고, ABI 1 에서는 자기 root 안에서도 디렉터리를 넘는 rename 이 실패한다.
- 지금 규칙과 같다. `plan_for_mode` 는 「a box the kernel cannot build is a refusal, never a quiet fall back to running unboxed」 다(`exec_shim.ml:602`). Observe·Guest_local 은 `observe_unsupported`, Docker Effect 는 `docker_observe_mode_required` 로 거절한다. runbook 머리말도 「The lane is fail-closed」다.
- 상자 없이 돌리면 운영자가 거절한 (3)과 같아진다.
- probe 는 Landlock ABI 가 3 이상일 때만 새 capability `effect_box` 를 광고한다. ABI 번호는 노출하지 않고 임계값만 판정한다. 배포 전에는 새 shim 을 임시 경로에 띄워 그 probe 의 `effect_box` 유무로 ABI 3 이상을 확인한다(배포된 옛 shim 은 `effect_box` 를 광고하지 않는다). Observe 의 `observe` 와 따로 둔다. Effect 상자는 seccomp 가 없어도 된다.
- 서버는 probe 에 `effect_box` 가 없는 shim 에 Effect 를 보내지 않는다. 옛 shim 은 Effect 를 상자 없이 돌리기 때문이다. 거절은 typed 갈래로 오고 endpoint 점검이 보여 준다.
- 상자를 걸다 실패하면 지금처럼 거절 영수증으로 온다. payload 는 시작하지 않는다.

### D6. 상자는 transport 를 가리지 않는다

- shim 은 요청의 mode 와 커널의 답으로만 정한다. Effect 는 어디서 돌든 상자 안이다.
- microVM guest 는 이웃이 없어도 같은 규칙을 탄다. 규칙이 둘이면 둘째 규칙이 어느 날 remote_ssh 로 샌다.
- guest shim 설정은 masc 가 쓴다(`lib/keeper/keeper_sandbox_microvm_shim.ml` `shim_config_content`). 그 설정에 build volume `/masc-build` 을 `write_roots` 로, 이미지의 toolchain root 를 `read_roots` 로 적는다.
  - `write_roots=/masc-build`: Apple guest 에서 Keeper 의 `_build` 는 build volume 으로 가는 링크다(`keeper_microvm_build_plan.build_link_target`). 쓰기 권한이 없으면 boxed 빌드가 첫 쓰기에서 실패한다. Nerdctl_kata·Microsandbox guest 는 build volume 을 마운트하지 않는다(`keeper_turn_sandbox_runtime_work_volume.ml` `microvm_build_volume`). 거기에는 `/masc-build` 이 없고 항목은 규칙을 만들지 않는다(D2). 그 guest 에서 재지는 않았다. 코드 읽기다(**확인 필요**). build volume 없이 `/masc-build` 항목을 건너뛰는 것은 keeper 이미지에서 재었다(D2, 2026-11-29).
  - `read_roots`: 이미지의 카탈로그 항목 `read_roots` 다(`config/sandbox-images.toml`, RFC guest-shim-config-follows-its-image). `ocaml` 이미지는 `/home/opam/.opam` 이고, 그 `path=` 와 같이 keeper 이미지에서 쟀다. `path=` 의 항목은 시스템 읽기 root 나 이 root 아래여야 한다. 그래서 `read_roots` 없이 opam 경로를 `path=` 에 두면 shim 이 설정을 거절하고 guest 의 모든 요청이 `remote_ssh_shim_config_error` 로 끝난다(2026-11-29 실측, keeper 이미지·Linux 6.18.35). 카탈로그의 이미지 항목에는 `path` 와 `read_roots` 를 같이 적는다. toolchain 이 시스템 읽기 root 아래에만 있는 이미지는 `read_roots = []` 다.
  - 떠 있는 guest 도 같은 파일을 요청마다 읽는다. 이 줄을 쓰는 서버와 이 줄을 읽는 shim 은 같은 창에 교체한다(§6).
- Docker 는 지금처럼 Effect 를 거절한다.

### 헌법과의 관계

- `budget_gate` 는 안전·자원 경계를 금지 대상에서 뺀다. 이 상자는 그 경계다.
- 숫자나 문자열로 Keeper 흐름을 막지 않는다. 커널이 파일 접근을 거절하고, 명령은 `EACCES` 를 받는다.
- `gates/order` 는 게이트 추가를 success_bar 뒤로 미룬다. 이 상자는 흐름 게이트가 아니라 파일 권한 경계다. 운영자가 11-27 에 (3)을 거절하며 정했다.

## 4. 고르지 않은 길

### 4.1 endpoint 마다 Keeper 하나(#37324 의 (2))

- Keeper 마다 Unix 계정과 endpoint 를 따로 둔다. runbook 이 지금 권하는 길이다(`:284`).
- 장점:
  - 커널 DAC 가 막는다. Landlock 이 필요 없다.
  - Landlock 이 못 막는 것도 막는다. `chmod`·`stat`·신호·`/tmp` 바꿔치기다(§5).
  - 허용 목록을 관리하지 않는다.
- 단점:
  - endpoint 4개가 13개가 된다. 계정·SSH 키·host key pin·세션 상한도 13벌이다.
  - masc 는 두 endpoint 가 같은 Unix 계정인지 모른다. 설정 검사로 「Keeper 하나」를 강제해도 이름만 본다.
  - 공유 디렉터리는 그룹 권한으로 다시 짜야 한다.
- 이 RFC 는 이 길을 막지 않는다. 더 강한 분리를 원하는 운영자는 계정을 나눌 수 있다. 상자는 그 위에서도 그대로 돈다.

### 4.2 같은 endpoint 끼리는 믿고 닫는다(#37324 의 (3))

- 할 일이 없다.
- 운영자가 거절했다. 같은 기계의 Keeper 가 서로 다른 GitHub 계정일 수 있다.
- 읽기만의 문제가 아니다. 이웃의 `.git/hooks` 에 쓰면 이웃의 토큰으로 코드가 돈다(§1.1).

### 4.3 경로 검사표를 넓힌다

- `cat`·`find`·`python3` 의 operand 를 표에 더한다.
- #37324 본문이 이미 거절했다. 변수·glob·다른 언어 안의 경로는 이름을 못 붙이고, 표는 그때 통과시킨다(`execute_script_paths.ml:23`).
- 헌법 `string_matching` 과도 맞지 않는다.

## 5. 남는 위험

- **공유 `/tmp`.** 같은 uid 라 sticky bit 와 `protected_symlinks` 가 막지 못한다. (1) A 가 `/tmp` 의 파일을 바꾸고 B 가 그것을 실행하면 B 의 상자 안에서 B 의 토큰을 읽는다. B 가 직접 실행해야 열리는 길이다. D2 는 설정으로 여는 길을 막는다(`read_roots`·`path` 가 `/tmp` 아래면 거절). (2) B 가 글자로 `/tmp/<이름>` 에 쓴 출력은 A 가 읽는다. 열린 질문 1.
- **Landlock 이 못 막는 호출.** `chdir`·`stat`·`flock`·`chmod`·`chown`·`setxattr`·`utime`·`fcntl`·`access` 다(kernel 문서 「Current limitations」). A 는 이웃 파일이 있는지 알고, 모드를 바꿀 수 있다. 내용은 읽지 못한다.
- **로컬 IPC.** 현재 Effect ruleset은 Unix 소켓 연결을 제한하지 않는다. 공유 SSH endpoint는 호스트 권한으로 요청을 처리하거나 다른 프로세스에서 명령을 실행하는 로컬 서비스에 접근할 수 없는 전용 계정을 사용한다. `effect_box` probe는 커널 ABI를 확인하므로 서비스 접근 권한은 운영자가 별도로 확인한다. 경로형 Unix 소켓 연결을 다루는 Landlock 권한은 [ABI 9부터 제공된다](https://docs.kernel.org/userspace-api/landlock.html#pathname-unix-sockets-abi-9).
- **신호.** 같은 uid 라 A 는 이웃 프로세스를 죽일 수 있다. 토큰 문제는 아니다. 열린 질문 3.
- **이름이 같은 Keeper.** 다른 workspace 의 같은 이름 Keeper 가 한 endpoint 를 쓰면 Keeper root 가 같다. 이 RFC 는 그것을 나누지 않는다.
- **`/tmp` 아래의 endpoint root.** 상자는 `/tmp` 를 모든 payload 에게 연다. `remote_root` 가 `/tmp` 아래면 Keeper root 들도 그 안이라 서로 읽고 쓴다. 운영 endpoint(`/masc-work`)는 해당하지 않는다. 설정 검사는 이 겹침을 막지 않는다. 막으면 시험 픽스처(remote root 를 임시 디렉터리로 둔다)가 전부 깨져서 따로 정한다. 시험 `test_exec_shim_effect_box` 는 endpoint root 를 home 아래에 둔다.
- **Observe 상자가 같은 길을 연다(2층에서 막았다).** `Observe` 상자는 `/` 를 읽기로 열고, 읽은 것을 judge 없이 요청 결과로 돌려준다. 새 shim 은 `observe` 도 광고한다(ABI 1 이상이면 된다). 공유 계정 endpoint 에서 관측 명령(`cat`)이 이 상자로 가면 이웃 토큰이 그대로 돌아온다. 그래서 서버는 `private_home = true` 가 없는 OpenSSH endpoint 의 `Observe` 를 `No_box` 로 보낸다(`lib/keeper/keeper_sandbox_shell_ir_target.ml` `observe_route_for_endpoint`, `Guest_local` 과 같은 규칙). 요청은 judge 를 거쳐 Effect 로 돌고 Effect 상자가 이웃을 거절한다. 운영 endpoint 는 `private_home` 을 선언하지 않는다. 그래서 이 서버 아래에서는 `observe` 를 광고하는 shim 에서도 Observe 는 judge 를 거친다.
- **`/proc`(2026-11-29 실측, Linux 6.18.35).** 같은 계정의 다른 프로세스에 대해 `environ`·`maps` 는 거절된다(다른 Landlock 도메인). `cmdline`·`stat` 은 읽힌다. 이웃 명령이 argv 에 토큰을 넣었다면 그 토큰이 `cmdline` 으로 읽힌다. `/proc/<pid>/fd` 의 이름도 읽힌다. 이름은 열면 그 파일로 풀려서 상자가 거절한다(`/proc/<pid>/fd/3` 으로 연 이웃 토큰, `/proc/<pid>/cwd/...` 의 경로 모두). `CAP_SYS_PTRACE` 가 있는 계정은 `environ`·`maps` 도 읽을 수 있다. 시험은 root 면 두 경우를 기록만 한다.
- **shim 의 부모.** 부모는 상자 없이 파이프를 쥔다. shim 은 요청을 읽기 전에 dumpable 을 끈다(`PR_SET_DUMPABLE 0`, guest agent 과 같은 방식). root 아닌 계정에서 payload 가 부모의 `/proc/<ppid>/environ` 읽기·쓰기와 `maps` 읽기는 거절된다.
- **링크.** 상자는 풀린 경로로 판정한다. 자기 root 안에서 이웃을 가리키는 링크를 만들어도 닿지 않는다. 설정이나 요청이 이름 붙인 root(`read_roots`·`write_roots`·요청 root)가 링크면 요청을 거절한다. 그 root 의 상위 디렉터리를 쓸 수 있는 payload 가 링크를 이웃 root 로 돌릴 수 있기 때문이다. 시스템 읽기 root 는 링크를 따라간다(merged-/usr). D3 의 `remote_root` 검사는 글자를 보므로, 요청 때 풀린 요청 root 가 시스템 읽기 root 아래면 거절한다. 설정이 이름 붙인 root 와 `path`·`env_file` 도 요청 때 풀어서 본다(D3). 경로 중간의 링크는 글자 검사를 지나가기 때문이다.
  - **검사와 exec 사이의 창.** 검사는 링크를 한 순간 읽는다. 선언 경로가 지나는 디렉터리를 쓸 수 있는 Keeper 는 디렉터리를 잠깐 치워 검사를 건너뛰거나(다섯 번째 리뷰), 검사와 exec 사이에 링크를 돌릴 수 있다. 찾은 프로그램을 다시 읽으면 첫 길은 항목 검사에서는 닫히고, 프로그램 검사에서는 풀리지 않는 프로그램을 거절해 닫는다. 둘째 창은 그 검사에서 exec 까지(trace 를 쓰고 pipe 를 여는 사이)로 줄어든다. 닫지는 못 한다. 닫으려면 검사한 파일을 descriptor 로 exec 해야 하는데 shebang 스크립트가 그 길에서 깨진다. 올바른 설정에는 Keeper 가 쓸 수 있는 선언 경로의 디렉터리가 없다. 그래서 선언 경로의 상위 디렉터리와 설정 파일은 endpoint 계정이 쓸 수 없는 소유여야 한다(runbook).
  - **payload 가 나중에 찾는 프로그램(여섯 번째 리뷰).** 검사는 요청이 slash 없이 이름한 프로그램 하나만 읽는다. `sh -c 'node build.js'` 처럼 셸이나 인터프리터가 `PATH`(`path=` 그대로) 에서 나중에 찾는 프로그램은 읽지 않는다. 운영자가 깨끗한 `path=` 디렉터리에 쓰기 root 로 가는 링크를 두었다면(예: `/opt/tools/bin/node -> /masc/team/node`) 한 Keeper 가 그 대상을 바꿔 다음 Keeper 의 토큰으로 돌게 할 수 있다. 그런 링크는 운영자만 만들 수 있다. `path=` 디렉터리는 상자에서 읽기 전용이기 때문이다. 그래서 운영자의 규칙은 「`path=` 디렉터리에는 Keeper 가 쓸 수 있는 곳으로 가는 링크를 두지 않는다」이고, shim 은 그중 요청이 이름한 프로그램만 검사한다. 싸게 닫는 코드 길은 찾지 못했다.
  - **하드 링크.** `realpath` 는 같은 inode 의 다른 이름을 보여 주지 않는다. 깨끗한 `path=` 디렉터리의 파일이 쓰기 root 에도 이름을 가지면(하드 링크) 쓰기 root 쪽에서 내용을 바꿀 수 있고 검사는 통과시킨다. 하드 링크를 만들려면 `path=` 디렉터리에 쓸 수 있어야 하니 운영자의 행위다. `st_nlink` 로 거절하지 않는다. 하드 링크로 applet 을 두는 배포판이 있는지는 확인하지 않았다(확인 필요).
  - **bind mount.** `realpath` 는 mount 를 넘지 않는다. write root 를 다른 경로로 bind mount 해서 `path=` 에 쓰면 글자 검사도 풀린 경로 검사도 못 본다. bind mount 에는 root 권한이 필요하니 운영자의 설정이다.
  - **Keeper root 안으로 풀리는 `env_file`(고치지 않음).** `env_file` 이 링크로 어떤 Keeper root 안의 파일을 가리키면 그 Keeper 의 payload 가 그 파일을 바꿔 다음 payload 의 환경을 자기 것으로 만들 수 있다. 글자 검사도 풀린 경로 검사도 `/tmp` 와 `write_roots` 만 본다. 고치면 `remote_root` 아래에 env 파일을 둔 기존 시험 픽스처(`test_exec_shim.ml` 둘)와 호스트 시험이 함께 바뀌어야 해서 이 stack 에서는 하지 않았다.
- **장치의 ioctl(확인 필요).** Landlock ABI 5 부터 `IOCTL_DEV` 권한이 따로 있다(kernel 문서). 장치 규칙에는 넣지 않았다. 상자 안에서 새로 연 장치 fd 의 ioctl 은 ABI 5 이상에서 거절된다. 실측하지 않았다.
- **설정 값의 NUL.** 커널은 NUL 에서 경로를 끝낸다. `read_roots=/masc\000-x` 는 글자로는 `/masc` 와 겹치지 않지만 커널에는 `/masc` 다. 설정 검사는 NUL 이 든 경로 값을 거절한다.

## 6. 층

- 층: 한 native stack 에 쌓는다. 맨 아래 층만 `main` 을 base 로 삼는다. 한 층이 20k token 출력을 넘으면 더 나눈다.
  1. shim 설정이 `read_roots=`·`write_roots=` 를 읽고 D3 의 겹침을 거절한다. 아무도 이 키를 쓰지 않으므로 동작은 그대로다. `lib/exec_shim/exec_shim.ml` 의 `config`·`render_config`, `test/test_exec_shim.ml`.
  2. shim 의 Effect 상자. `observe_stub.c` 에 허용 목록 ruleset, `plan_for_mode` 의 Effect 갈래, `effect_box_unsupported`, probe 의 `effect_box`, D4 의 `HOME`·`TMPDIR`, D3 의 `path=` 검사. Linux 전용 시험(§9). Effect 만 상자에 넣고 Observe 길을 열어 두면 이웃 토큰을 읽는 길이 옮겨 갈 뿐이므로, 같은 층에 서버의 Observe 경로(§5)와 shim 부모의 dumpable 끄기가 들어간다. microVM guest 설정의 두 root(D6)도 이 층이다. 이 층의 `path=` 검사가 `read_roots` 없는 guest 설정을 거절하므로 떼면 guest 의 모든 요청이 `remote_ssh_shim_config_error` 로 끝난다(2026-11-29 실측, keeper 이미지). 요청 때 풀린 경로로 다시 보는 검사(D3)와 건너뛴 `write_roots` 항목의 기록(D2)도 이 층이다.
  3. 서버. 셋이다. (a) bootstrap 이 Keeper 마다 git 설정을 심는다(D4). (b) probe 에 `effect_box` 가 없으면 Effect 를 거절한다(`runner_for_root`, interactive `prepare`, endpoint 점검 문구). (c) 영수증에 상자를 적는 멤버(§7-5).
  4. 문서(§10, #55614).
- 배포 전 준비(운영자):
  - 각 endpoint 에서 새 2층 shim 을 임시 경로에 띄워 그 probe `capabilities` 를 읽는다. `effect_box` 가 있으면 Landlock ABI 3 이상이고, `observe` 가 있으면 배포된 shim 도 관측 상자를 광고한다(§1.2). 교체 전의 배포된 shim 은 `effect_box` 를 광고하지 않으므로 그 probe 를 읽으면 항상 없음이다.
  - 운영 root 에서 2층 shim 으로 두 가지를 잰다. 자기 root 에 쓰기가 되는지, 이웃 root 읽기가 거절되는지. `effect_box` 광고는 ABI 번호만 보고 filesystem 은 보지 않는다. Docker Desktop 의 virtiofs bind mount 에서는 자기 root 규칙이 접근을 허용하지 않았다. 거기서는 영수증이 `sandbox_applied` 인데 Effect 명령이 자기 root 에서 `EACCES` 로 실패한다(2026-11-29 실측).
  - 컨테이너 B 에서 이웃 root 를 쓰던 toolchain 과 데이터를 Keeper root, `/tmp`, `write_roots` 밖으로 옮긴다(D2).
  - **이미 있는 Keeper 는 bootstrap 을 토큰과 함께 다시 돌린다.** D4 로 Effect 의 `HOME` 이 Keeper root 로 바뀌면 계정의 `~/.gitconfig`(credential helper)·`~/.npmrc`·`~/.netrc`·`~/.ssh` 를 더 읽지 못한다. OpenSSH lane 은 `GIT_CONFIG_GLOBAL` 을 넣지 않고 author 이름만 넣는다. bootstrap 이 로그인 뒤 helper 를 Keeper root 에 쓰고 계정의 `user.email` 을 복사한다. 새 Keeper 는 처음부터 받는다. 심지 않으면 사설 저장소의 `git fetch`·`git push` 가 helper 없이 실패한다.
- 배포 순서: 서버는 바이너리 하나라 아래는 한 창에서 일어난다.
  1. 서버를 멈춘다. 떠 있는 microVM guest 도 host 의 shim 파일과 설정 파일을 요청마다 읽는다(D6).
  2. 서버와 shim 을 같은 창에 교체한다. OpenSSH endpoint 마다 shim 설정에 D2 의 `read_roots=`·`write_roots=` 를 넣는다. 옛 shim 이 키를 읽으면 모르는 키라 모든 요청을 거절하고, 새 shim 이 키 없는 설정을 읽으면 `path=` 의 opam 경로가 거절된다. Observe 경로를 고친 서버가 새 shim 보다 먼저 가야 한다. 반대면 새 shim 이 `observe` 를 광고하는 동안 공유 계정의 관측 명령이 judge 없이 Observe 상자로 간다.
  3. 서버를 시작한다.
  4. OpenSSH endpoint 마다 bootstrap 을 각 Keeper 의 토큰과 함께 다시 돌린다. bootstrap 은 endpoint 의 기존 설정을 읽으므로 `read_roots` 가 없으면 거기서 멈춘다. 2에서 넣었다.
  - 1층 shim 은 따로 갈 것이 없다. stack 이 한 번에 병합되고 2층 shim 이 그 설정 검사를 품는다.
  - 3층의 (b)가 들어가도 같은 규칙이다. 서버가 shim 보다 먼저 가면 그 사이에 옛 shim 의 endpoint 에서 Effect 가 모두 거절된다.

## 7. 열린 질문

1. **`/tmp` 를 나눌지.** 940건(8.6%)이 `/tmp` 를 글자로 쓴다. 후보는 셋이다.
   - 그대로 같이 쓴다(이 RFC 의 기본). §5 의 길이 남는다.
   - 요청마다 mount namespace 로 `/tmp` 를 `<요청 root>/.tmp` 에 붙인다. 비특권 user namespace 가 필요하다. 두 컨테이너가 허용하는지 확인해야 한다.
   - `/tmp` 를 목록에서 빼고 `TMPDIR` 만 둔다. 글자로 `/tmp` 를 쓰는 명령이 실패한다.
2. **`/dev/shm` 을 열지.** 창 안에서 0건이다. 열면 `/tmp` 와 같은 공유 길이 하나 더 생긴다.
3. **ABI 6 의 범위 제한을 같이 걸지.** ABI 6 은 범위 제한 둘을 준다. 도메인 밖 프로세스에 보내는 신호와 abstract unix socket 연결을 막는다. ABI 6 미만 커널에서는 걸지 못한다.
4. **Landlock 없는 호스트에 Keeper 하나만 둔 endpoint.** 이웃이 없어도 D5 는 거절한다. 예외를 두면 「이 endpoint 는 혼자다」라는 선언을 다시 믿어야 한다.
5. **거절 영수증의 갈래 이름.** 지금 Landlock 실패는 `Refused_write` 로 온다. Effect 상자는 읽기도 막으므로 이름이 맞지 않는다. 새 갈래를 둘지 2층에서 정한다.
   - **정했다(2026-11-29, 2층).** 새 갈래를 두지 않는다. 부모가 fork 전에 ruleset 을 만들고 규칙을 다 걸어서, 못 거는 경로는 요청을 아직 거절할 수 있을 때 안다. 그 거절은 `Refused` 에 `shim_error = effect_box_error: ...`(키와 항목 번호, 경로는 없음)로 온다. 자식이 상자를 쓰다 실패하면 지금의 `Setup_failed` 로 온다. wire 의 boundary 는 그대로라 3층 이전의 서버도 읽는다.
   - 영수증 `plan` 의 Effect 값은 `"unrestricted"` 그대로다. 옛 서버는 이 이름만 받는다. 상자가 바뀌었으니 이 이름은 이제 틀린 설명이다. 이름을 바꾸지 않고 옆에 멤버를 하나 더하는 길은 열려 있다. 영수증 reader 는 찾는 키만 읽으므로 옛 서버는 모르는 멤버를 받는다(예: 상자를 적는 멤버). 장부가 그것을 남기게 할지는 3층에서 정한다.
6. **서버 `allowed_paths` 와 shim `write_roots` 를 어떻게 이을지(#38895).** 선언 루트는 지금 두 군데에 따로 적힌다.
   - 서버: `runtime.toml` endpoint 의 `allowed_paths` 다. 경로 문자열로 판정한다(`keeper_sandbox_remote_lane.ml` `extra_root_match`). 운영 endpoint 하나가 `["/masc-shared/wkbl"]` 을 쓴다.
   - shim: D2 의 `write_roots=` 다. 커널이 판정한다.
   - 둘이 맞는지 보는 곳이 없다. `allowed_paths` 에만 있는 루트는 서버가 통과시키고 커널이 거절한다.
   - 후보는 셋이다.
     - 서버가 probe 로 받은 `write_roots` 를 읽고, 두 목록이 다르면 endpoint 점검이 보여 준다.
     - 서버가 요청에 쓰기 루트를 실어 보낸다. shim 은 자기 목록 안의 것만 받는다.
     - `allowed_paths` 를 지우고 shim 설정을 하나뿐인 원본으로 둔다.
   - 선언 루트가 링크면 2층 shim 이 그 root 를 거절한다(§5). D3 은 Keeper root 와 겹치는지만 본다.

## 8. 하지 않는 것

- Observe·Guest_local 상자와 judge·표는 바꾸지 않는다.
- Effect 의 네트워크를 막지 않는다.
- Keeper 마다 Unix 계정을 만드는 자동화를 만들지 않는다(§4.1).
- 이웃 root 를 쓰던 5건을 위해 예외를 두지 않는다. 운영자가 옮긴다.
- `/proc` 을 숨기거나 PID namespace 를 만들지 않는다.
- 이름이 같은 Keeper 를 workspace 로 나누지 않는다.

## 9. 검증

- shim 시험(`test/test_exec_shim_effect_box.ml`, `test/dune` 에 `(enabled_if (= %{system} linux))`):
  - 임시 endpoint root 아래 `a/` 와 `b/.config/gh/hosts.yml` 을 만든다. `hosts.yml` 에는 표식 문자열을 넣는다.
  - 요청 root `a` 의 Effect 로 `cat <root>/b/.config/gh/hosts.yml` 을 돌린다. exit 가 0 이 아니고, stderr 에 `Permission denied` 가 있고, stdout 에 표식이 없다.
  - 같은 요청의 `ls <root>/b` 와 `sh -c 'echo x > <root>/b/x'` 도 실패한다. `b/x` 는 생기지 않는다.
  - 같은 요청의 `cat <root>/a/.config/gh/hosts.yml`, `a` 와 `/tmp` 쓰기, `sh -c 'echo ok'` 는 성공한다.
  - 같은 요청에서 `python3 -c 'import os; os.truncate("<root>/b/.config/gh/hosts.yml", 0)'` 처럼 truncate(2) 를 직접 부르는 호출도 실패해야 한다. GNU `truncate -s 0` 이나 셸 리다이렉션(`sh -c ': > file'`)은 파일을 쓰기 모드로 먼저 열어 쓰기 권한에서 이미 막히므로 시험이 되지 않는다. ABI 1·2 커널에서는 직접 truncate(2) 호출이 성공한다.
  - B 의 cwd 에서 B 의 토큰을 연 descriptor 로 기다리는 프로세스를 띄우고 A 의 Effect 로 `cat /proc/<pid>/cwd/.config/gh/hosts.yml` 과 `cat /proc/<pid>/fd/3` 을 돌린다. 둘 다 실패한다(2026-11-29 실측, §5). root 아닌 계정에서는 `environ`·`maps` 도 실패한다.
  - `HOME` 과 `TMPDIR` 이 D4 대로 오는지 본다.
  - A 의 root 안에서 B 를 가리키는 링크를 만들고 그 링크로 토큰을 읽고 쓴다. 둘 다 실패한다.
  - `read_roots` 로 연 경로는 읽히고 실행되고, 거기에 쓰지 못한다. `write_roots` 로 연 경로에는 쓴다. 그 바깥에는 쓰지 못한다.
  - `read_roots`·`write_roots` 의 항목이 링크면 요청이 `effect_box_error` 로 거절된다. 링크가 endpoint root 안이나 그 위로 가면, 그리고 읽기 root 가 `/tmp` 이나 쓰기 root 로 가면 요청 때 풀린 경로로 거절된다. 그 밖의 곳으로 가면 규칙을 걸 때 거절된다.
  - `path` 항목이나 `read_roots` 항목이 중간의 링크를 지나 쓰기 root 나 `/tmp` 로 풀리면 요청이 거절된다. `write_roots` 항목이 링크를 지나 endpoint root 를 품는 디렉터리로 풀려도 거절된다. 같은 모양으로 무해한 곳으로 가는 링크는 돈다. 요청이 프로그램을 실행하기 전에(항목 검사 → 상자 빌드 → 찾은 프로그램 검사) 거절되면 trace 에 `refused_effect_box` 로 적히고 `effect_boxed` 로는 적히지 않는다. `effect_boxed` 는 상자를 만들고 프로그램을 읽었다는 뜻이지 실행됐다는 뜻이 아니다. 그 뒤의 fork·exec 실패에는 trace 줄이 없다.
  - `path=` 의 깨끗한 디렉터리에 선 링크가 쓰기 root 의 프로그램을 가리키면, 항목은 통과하고 찾은 프로그램이 거절된다. 심어 둔 프로그램은 돌지 않고 요청은 `refused_effect_box` 로 적힌다. 무해한 프로그램을 가리키는 같은 모양의 링크는 돈다. 요청이 slash 를 써서 직접 가리킨 같은 파일은 상자 안에서 돈다(Keeper 의 자기 선택).
  - 찾은 프로그램 검사가 프로그램의 경로를 푸는 데 읽기 권한은 필요 없다. 실행만 되는 프로그램(`0111`)과 읽기 비트가 없는 디렉터리 안의 프로그램이 descriptor 를 다 쓴 뒤에도 풀린다. glibc 2.39 와 musl 1.2.6(배포 shim 을 만드는 이미지) 에서 2026-11-29 에 `Unix.realpath` 로 실측했다. musl 1.2.6 의 `realpath` 는 경로를 따라 `readlink` 만 부른다. 그래서 「찾은 프로그램을 풀 수 없다」는 거절은 프로그램이 사라졌거나, 가는 길의 디렉터리에 실행 비트가 없어 계정이 못 지나갈 때만 나온다.
  - 상자가 `write_roots` 항목을 건너뛰면 그 번호가 상자의 결과에 남고 trace 에 줄이 하나 더 적힌다. 모든 항목이 있으면 그 줄이 없다.
  - 시스템 읽기 root 아래의 요청 root 는 상자를 만들기 전에 거절된다(`test_exec_shim`. 커널에 묻기 전이라 어느 호스트·계정에서나 돈다).
  - root 아닌 계정에서 payload 가 부모(`/proc/$PPID`)의 `environ`·`maps` 를 읽지 못한다(root 에서는 skip). 상자 밖의 같은 계정 프로세스, 시험 프로세스 자신도 부모의 `environ` 을 열지 못한다. payload 가 시작한 뒤에만 묻는다. 끝난 프로세스의 `/proc` 항목도 root 소유로 바뀌어 닫혀 보이기 때문이다.
- shim 설정 시험(`test/test_exec_shim.ml`): `read_roots` 가 `remote_root` 와 겹치면 거절, `path=` 가 목록 밖이면 거절. host 가 microVM guest 에 쓰는 설정(`shim_config_content`)이 `parse_config` 를 통과하고 `read_roots`·`write_roots` 가 그대로 읽힌다. 풀린 경로의 규칙은 규칙만 따로 시험한다. 커널에 묻지 않아서 어느 호스트·계정에서나 돈다. 글자 검사와 풀린 경로 검사 둘 다에서 이름만 같게 시작하는 이웃 디렉터리(`/masc-shared/team` 와 `/masc-shared/team-sdk`)는 겹치지 않고, endpoint root 자체는 「안」으로 센다. 찾은 프로그램의 규칙도 규칙만 따로 시험한다(쓰기 root 로 가는 링크와 다른 Keeper root 로 가는 링크는 거절, 깨끗한 디렉터리의 프로그램은 통과, 찾았는데 풀리지 않는 프로그램은 거절).
- 서버 시험: probe 에 `effect_box` 가 없으면 Effect 요청을 보내지 않고 typed 거절을 낸다. `private_home = true` 가 없는 OpenSSH endpoint 의 `Observe` 는 `No_box`(`test_keeper_sandbox_remote.ml`).
- bootstrap 시험(`test_keeper_remote_git_config.ml`): 그 두 줄을 `/bin/sh` 가 계정 `HOME` 에서 돌린다. gh 와 git 은 진짜다. Keeper root 에 helper 와 계정의 email 이 생기고, 계정의 파일은 그대로다. 프로필이 `GIT_CONFIG_GLOBAL` 로 다른 파일을 가리키는 세션에서도 같고, 그 파일은 그대로다. root 이름에 작은따옴표와 공백을 넣어 따옴표를 본다. gh 나 git 이 없는 host 는 skip 한다. `test_exec_ssh_bootstrap.py` 는 bootstrap 이 그 줄을 ssh 로 보내는지를 본다.
- 실측(운영자, 배포 뒤):
  - 같은 계정의 Keeper A 로 `cat <remote_root>/<B>/.config/gh/hosts.yml` 을 돌린다. tool call 결과에 `Permission denied` 가 남는다. 장부의 영수증 `plan` 은 Effect 를 `"unrestricted"` 로 적으므로(§7-5) 장부만으로 상자 안에서 돈 것인지는 알 수 없다.
  - A 의 `gh pr view`, `git fetch`, `git push`, `dune build`, `npm ci` 가 성공한다.
  - 하루 뒤 같은 방법으로 장부를 센다. Effect 실패 가운데 자기 root 밖 경로의 `EACCES` 를 따로 센다.

## 10. 바뀌는 문서

문서는 stack 의 문서 층(#55614)에서 고쳤다. 3층의 (b)·(c)가 들어가면 그때 runbook 의 서버 쪽 거절을 더 적는다.

- `docs/operations/ssh-endpoints-runbook.md`: 「What one endpoint separates, and what it does not」(계정이 여전히 함께 쓰는 것의 목록), 「Tools and environment the host declares」의 `HOME`·`TMPDIR`·`read_roots`·`write_roots`·설정 거절·풀린 경로 검사, 「Verify and upgrade」의 한 창 배포, 오류 표에 `effect_box_unsupported`·`effect_box_error`.
- `docs/KEEPER-USER-MANUAL.md`·`.ko.md`: `remote_ssh` 행과 문단 하나에 요약. 세부는 runbook 으로 링크한다.

## 출처

- RFC-0422 원문: 위 §2 의 `git show` 명령.
- Landlock 문서 <https://docs.kernel.org/userspace-api/landlock.html> (2026-11-27 확인): 허용만 하는 모델, Ptrace restrictions, Current limitations 의 호출 목록, ABI 6 범위 제한.
- 운영 숫자: 운영 workspace `.masc/tool_calls/2026-11/26*.jsonl`·`27*.jsonl`. `tool=Execute`, `sandbox_profile=remote_ssh`, 위 창의 `ts`. 명령 글자는 `input.command` 또는 `input.argv`, 영수증은 `execution_evidence.shim_execution_evidence.receipts[].receipt.mode`.
- endpoint 모양: 운영 workspace `.masc/ssh/` 아래 두 컨테이너의 entrypoint 와 `masc-exec-shim.conf`, env 파일의 변수 이름과 `OPAMROOT`. 토큰 파일과 키는 열지 않았다.
