---
rfc: "keeper-runs-in-its-own-process"
title: "Each Keeper runs in an OS process of its own, and the server only speaks to it"
status: Draft
created: 2026-12-26
updated: 2026-12-26
author: claude
related: ["restart-resumes-running-chat-operations"]
---

# RFC: Keeper 는 저마다 자기 OS 프로세스에서 돈다

- 상태: 초안. 코드가 이 RFC 와 같은 스택에 있다. 서버는 Agent API Keeper 를 이 경로로만 띄운다. 아직 옮기지 못한 것은 §3.2 와 §6 에 있다.
- 코드는 `origin/main` `83e9b22d` 에서 읽었다. 수치는 Linux x64 에서 쟀다. Mac 에서는 재지 않았다.

## 1. 문제

모든 Keeper 가 서버 프로세스 하나에서 돈다.

- 한 Keeper 가 도메인을 붙잡으면 다른 Keeper 와 HTTP 가 같이 멈춘다.
- 서버를 바꾸면 돌던 턴이 모두 끊긴다. 끊긴 턴을 잇는 일은 `restart-resumes-running-chat-operations` 가 맡지만, 끊지 않는 편이 낫다.
- 한 Keeper 가 메모리를 다 쓰거나 C 코드에서 죽으면 서버가 같이 죽는다.

## 2. 결정

1. Keeper 하나가 프로세스 하나다. Owner, heartbeat loop, 채팅 실행, 턴, Keeper 별 저장소가 그 프로세스에 있다.
2. HTTP, 대시보드, 커넥터, Board, Task, Goal, 일정, 승인 목록, 계정 상태, Add-on host 는 서버에 남는다.
3. 같은 실행 파일을 쓴다. 서버가 `masc keeper-process <base path> <keeper>` 로 띄운다. 사람이 쓰는 명령이 아니어서 `--help` 에 없다.
4. 프로세스는 서버보다 오래 산다. 새 서버는 돌던 프로세스에 다시 붙는다.
5. 두 방식을 고르는 설정은 두지 않는다. 옮겨 가면 서버 안에서 Keeper 를 돌리는 코드를 지운다.

## 3. 누가 쓰는가

프로세스는 `<state>/keeper-process/<keeper>/lease` 의 커널 잠금을 쥔다. 잠금이 풀렸으면 쓰던 프로세스는 끝났다. pid 파일이나 heartbeat 로 짐작하지 않는다.

서버가 먼저 lease 를 쥐고, 같은 디렉터리에 `socket` 을 만든 뒤, 둘을 자식에게 descriptor 로 넘긴다. 잠금은 열린 파일에 붙어 있어서 넘겨받은 프로세스가 이어서 쥔다. 자식이 띄우는 것은 물려받지 못한다. 그래서 서버가 띄우는 도중 어느 순간에 죽어도 lease 는 비어 있거나 접속할 수 있는 프로세스가 쥐고 있다. 자식이 첫 줄을 실행하기 전에도 서버가 접속할 수 있다.

소켓은 작업 공간 안에 있어서 운영체제가 임시 파일을 치워도 남는다. 커널은 소켓 경로를 백 바이트쯤만 받는다. 경로가 더 길면 부르는 동안만 임시 디렉터리에 짧은 링크를 만든다.

| lease | 서버가 하는 일 |
|---|---|
| 비어 있다 | 새 프로세스를 띄운다 |
| 누가 쥐었고 같은 wire 를 쓴다 | 그대로 쓴다. 돌던 턴도 이어진다 |
| 누가 쥐었고 다른 wire 를 쓴다 | 프로세스가 스스로 끝난다. lease 가 풀리면 새로 띄운다. 턴은 재기동 경로로 잇는다 |

서버는 신호가 아니라 `Stop` 메시지로 끝낸다. pid 는 그사이 다른 프로세스의 것이 될 수 있다.

### 3.1 넘겨주고 돌려받는다

Keeper 는 한 번에 한 프로세스만 쥔다. 서버는 자기가 쥔 Owner 를 닫고 lease 를 넘긴다. 그 뒤로 Owner, 이벤트 큐, 채팅 작업 저장소, meta 를 쓰는 것은 자식뿐이다. 서버는 다음처럼 한다.

- 등록부의 Keeper lane 은 그대로 하나다. 그 lane 이 하는 일이 heartbeat loop 대신 프로세스를 띄우고 지켜보는 것이다.
- Owner 를 찾는 명령과 큐에 넣는 자극은 `Keeper_own_process` 가 가리키는 프로세스로 간다. 부르는 쪽은 Keeper 가 어디서 도는지 모른다.
- 대시보드와 GraphQL 은 자식이 알려 준 상태(`Keeper_owner_registry.observe`)를 읽는다. 채팅 작업 목록은 저장소 파일을 읽기 전용으로 열어 읽는다.
- 프로세스가 아주 끝나면(멈춤, 삭제, 일시 정지한 채로 끝남) 서버가 Owner 를 다시 연다. 프로세스가 받지 못한 명령과 자극은 그때 서버의 Owner 와 큐가 받는다.
- Keeper 를 끄는 예약은 프로세스가 쥔 동안 intake fence 에만 적는다. 다시 연 Owner 가 거기서 읽는다.
- 서버를 켤 때 프로세스가 쥔 Keeper 는 열지도 고치지도 않는다.

### 3.2 아직 서버에서 도는 레인

레인의 종류로만 정한다(`Keeper_own_process.place_of`). 설정은 없다.

| 레인 | 옮기는 데 모자란 것 |
|---|---|
| 턴이 부를 수 있는 Runtime 에 공식 클라이언트(Claude Code, Codex, ACP)가 있는 Keeper | 클라이언트의 세션 저장소와 로그인을 자식이 여는 일. 재기동 뒤 세션을 잇는 일 |
| 사람이 만든 Keeper | 자식에게 주인과 권한을 알려 주는 메시지. 빌린 계정으로 부르는 길이 두 곳(`keeper_model_retry.ml`, `keeper_native_posture.ml`)에서 grant 를 받지 않는다 |

운영자가 Runtime 을 바꿔 자리가 달라지면 프로세스를 끝내고, 다음 자리에서 이어 돌린다.

### 3.3 끝나는 경우

쓸모가 없어진 프로세스는 남지 않는다. lease 파일이나 소켓이 지워졌으면 프로세스가 `keeper_retry_sec` 안에, 또는 접속이 끊길 때 알아채고 아무것도 저장하지 않고 끝난다. 저장하면 지운 작업 공간이 다시 생긴다. 서버가 꺼진 동안 지워진 Keeper 의 프로세스는 다음 서버가 끝낸다(`end_all_but`).

한 Keeper 에서 난 오류는 그 Keeper 의 `fault` 로 남고, 서버와 다른 Keeper 는 계속 돈다. 띄우는 간격은 `keeper_retry_sec` 이상이다. 그보다 오래 돌던 프로세스가 죽으면 바로 다시 띄운다.

1단계의 프로세스는 자기를 운영자의 Keeper 로 여기고 권한 기록을 열지 않는다. 그래서 서버가 판정한다. 띄우기 전과 권한 기록이 바뀔 때마다 본다. 운영자의 Keeper 가 아니면 띄우지 않고, 돌고 있으면 끝낸다.

## 4. 메시지

`lib/keeper_process/keeper_process_wire.ml` 에 닫힌 variant 로 적는다. 접속하면 양쪽이 digest 를 먼저 비교한다. digest 는 이 파일과, 메시지에 JSON 으로 실리는 값을 읽고 쓰는 파일들로 만든다. 목록은 `lib/keeper_process/dune` 에 있다. 다르면 메시지를 하나도 해석하지 않는다. 버전 번호와 옛 형식을 읽는 코드는 없다.

- 서버 → Keeper: `Standing`(사람 Runtime 목록. 첫 메시지), `Deliver_stimulus`, `Command_owner`(채팅 작업 넣기·고치기·취소·순서, 턴 멈추기, 일시 정지와 재개), `Wake`, `Call_answer`, `Board_answer`, `Lending`, `Stop`
- Keeper → 서버: `Hello`, `Stimulus_answer`, `Owner_answer`, `Projection`(phase, 도는 턴, 큐, 채팅 제어 token), `Meta_committed`, `Chat_frame`(실시간 채팅), `Broadcast`(SSE), `Call_server`, `Read_board`, `Calls_settled`, `Lending`

접속이 끊기면 양쪽이 답을 못 받은 요청을 새 접속에서 다시 보낸다. 다시 보내도 되는 까닭은 받는 쪽마다 다르다.

- 자극은 Keeper 큐가 한 번만 받는다. 채팅 작업은 `operation_id` 로 한 번만 받는다. 고치기, 일시 정지, 재개는 두 번 해도 같다.
- 취소, 순서 바꾸기, 턴 멈추기는 다시 보내지 않는다. 답을 받기 전에 프로세스가 죽으면 부른 쪽에 실패로 알린다. 리뷰 판정 자극도 그렇다. 보내는 쪽이 backlog 잠금을 쥐고 기다리다가 스스로 다시 보낸다.
- Tool 호출에는 프로세스가 0부터 센 번호 `call_id` 를 단다. 서버는 실행하기 전에 「시작」을, 끝난 뒤에 답을 적는다. 같은 `call_id` 가 다시 오면 적힌 답을 준다. 「시작」만 있고 도는 호출이 없으면 `Outcome_unknown` 을 준다. 다시 실행하지 않는다.
- 프로세스는 답을 다 받은 번호의 끝을 `Calls_settled` 로 알린다. 서버는 그 번호를 먼저 디스크에 적고 기록을 지운다. 그보다 작은 번호는 실행하지 않으므로, 기록이 없다는 말은 실행한 적이 없다는 뜻이다.
- Board 읽기는 여러 번 해도 같아서 기록하지 않는다.

누구의 요청인지는 서버가 어느 Keeper 의 소켓에 접속했는지로 정한다. 메시지에는 부른 Keeper 가 없고, Board Tool 의 인자에 적힌 작성자는 서버가 덮어쓴다.

양쪽은 보낼 메시지를 줄에 넣고 fiber 하나가 쓴다. 상대가 읽지 않아도 서버는 멈추지 않고 끝날 수 있다. 줄의 길이에는 한도가 없다.

Keeper 프로세스는 Board 저장소를 열지 않는다. 열면 글을 모두 메모리에 한 번 더 올리고 서버가 쓸 잠금을 잡는다. 여는 코드가 남아 있으면 `Board_held_elsewhere` 예외로 드러난다.

### 4.1 빌려주는 것

기계에 하나여야 하는 것은 서버가 센다. provider 허가, 공식 클라이언트 자리, 계정 하나에 한 번인 호출이다. Keeper 프로세스는 `Lending` 메시지로 빌린다. 메시지는 `keeper_process_lending_wire.ml` 에 있다. 순서는 서버 안에서 부를 때와 같다(Priority, Standard, Background. 같은 급은 온 순서). 자식이 직접 세려 하면 `Slots_held_elsewhere` 예외로 드러난다.

빌린 것은 접속이 아니라 프로세스의 것이다. 접속이 끊겨도 보낸 provider 요청은 계속 돌기 때문이다. 끊길 때 거두면 한도를 넘는다.

| 일 | 빌린 것 |
|---|---|
| 접속이 끊겼다 | 그대로 센다 |
| 다시 접속했다 | `Hello` 에 쥔 것과 기다리는 것이 있다. 없는 것은 거둔다 |
| 프로세스가 죽었다 | lease 가 풀리면 바로 거둔다 |
| 서버가 바뀌었다 | 살아 있는 프로세스가 모두 `Hello` 를 보내거나 끝날 때까지 서버는 아무에게도 빌려주지 않는다. 서버가 하는 일도 줄을 선다 |

그래서 새 서버는 첫 scheduler 를 만들기 전에 `Server_keeper_lending.reserve` 를 부른다. 살아 있는 프로세스는 하나도 빠짐없이 맡거나 끝내야 한다. 서버가 바뀌면 같은 급 안의 순서는 다시 접속한 순서가 된다.

사람 계정은 서버가 호출을 빌려줄 때 권한을 판정하고, 계정이 어느 폴더에 있는지를 같이 보낸다. 자식은 권한 기록을 열지 않는다. 다른 Keeper 의 턴을 대면 거절한다.

계정과 후보가 막혔다는 사실(다 쓴 quota, 거절된 credential, 429)은 프로세스마다 사본이 있다. 한 프로세스가 적으면 서버가 받아 적고 나머지에 알린다. 접속할 때 서로 가진 것을 모두 주고받는다. 받는 순서가 바뀌거나 두 번 받아도 결과가 같다.

## 5. 메모리

쉬는 Keeper 프로세스 하나의 `Private_Dirty` 다. 10개를 띄우고 10초 뒤 `smaps_rollup` 을 읽어 평균을 냈다. 작업 공간은 비어 있다. 앞의 세 줄은 만드는 도중의 실행 파일로, 마지막 줄은 이 스택의 실행 파일로 다섯 번 쟀다.

| | MB |
|---|---:|
| 처음 | 82.1 |
| 고정 주소로 링크(`-no-pie`, Linux 만) | 60.8 |
| GraphQL 스키마, HTML 글자 표, Add-on 꾸러미를 처음 쓸 때 만든다 | 48.6 |
| 시작한 뒤 `Gc.compact` 한 번 | 43.2~45.1 |

목표 40 MB 에는 닿지 못했다. 남은 것은 다음과 같다.

- 16 MB: OCaml 런타임이 시작할 때 만드는 스택 정보 표. 항목이 543,164개다. 524,288개를 넘으면 표가 8 MB 에서 16 MB 로 두 배가 된다.
- 14.6 MB: 4,645개 모듈이 초기화하며 고친 정적 데이터 쪽.
- 약 9 MB: 살아 있는 heap. 절반은 내장 Tool 정의다.

앞의 둘은 실행 파일이 크면 생기는 값이라 Keeper 코드로는 줄지 않는다. 초기화를 마친 프로세스 하나에서 `fork` 하면 둘을 모두 나눠 써서 16.5 MB 가 된다(Linux, 시험용 코드로 쟀다). 그래도 `exec` 로 띄운다. macOS 에서 `exec` 없는 `fork` 는 안전하지 않다. 또 난수 상태를 만드는 곳이 열 곳을 넘는데, 하나라도 빠뜨리면 두 Keeper 가 같은 id 를 만들고 아무 오류도 나지 않는다.

## 6. 단계

1. 프로세스, lease, wire, Board 읽기와 Tool 호출. ← 이 스택
2. 계정·provider 허가를 서버가 빌려준다(§4.1). ← 이 스택
3. 서버가 Agent API Keeper 를 프로세스로만 띄운다. 자극, Owner 명령, 상태, 실시간 채팅이 메시지로 오간다. ← 이 스택
4. 아래에 적은 것을 메시지로 옮긴다.
5. §3.2 의 레인을 옮기고, 서버 안에서 돌리던 경로를 지운다.

3단계에서 프로세스로 도는 Keeper 에 아직 안 되는 것:

- 승인. 서버의 승인 목록에 자식의 요청이 나타나지 않는다. Keeper 별 승인 방식(`tool-approval-mode`)도 자식에 닿지 않는다.
- 턴 미리보기. 채팅 글은 실시간으로 나오지만, `keeperTurns.preview` 는 비어 있다.
- runtime.toml, Keeper TOML, Skill 변경은 도는 프로세스에 닿지 않는다. 프로세스를 다시 띄워야 읽는다.
- Task Tool 은 자식이 공용 파일에 직접 쓴다. 파일 잠금으로만 지킨다.
- 커넥터가 「턴 옆에서 갈래로 답할까」를 물으면 큐에서 차례를 기다린다. 대화 하나의 작업을 한꺼번에 멈추는 명령은 거절한다.
- 볼륨 감시와 정리 작업은 프로세스로 도는 Keeper 를 건너뛴다.
- 종료를 받은 순간에 새로 시작한 턴은 종료 기록에 「도는 턴 없음」으로 남을 수 있다. 상태를 메시지로 받아서 조금 늦기 때문이다.

## 7. 지우는 것

5단계에서 지운다: 서버의 `Keeper_owner_registry.install_from_store` 호출, Keeper 자동 시작과 감독 loop, `Keeper_tool_board_runtime.set_on_board` 와 `Keeper_board_reads.install` 의 서버 쪽 기본값, Keeper 턴을 위한 도메인 pool 과 늘린 minor heap.

## 8. 정할 것

- `call_id` 를 턴 기록의 Tool 시도에서 만들지. 지금은 부를 때마다 새로 만든다. 그래서 Keeper 프로세스가 답을 받기 전에 끝나면, 다음 프로세스는 결과를 모른다고 모델에게 말한다. 서버에 답이 있을 때도, 서버가 꺼져 있어 호출이 가지 못했을 때도 그렇다.
- wire 가 다른 프로세스는 턴을 멈추고 끝난다. 그 턴을 다음 프로세스가 이으려면 `restart-resumes-running-chat-operations` 의 계획된 멈춤이 있어야 한다. 이 스택에는 아직 없어서 그 턴은 `Interrupted_by_restart` 로 끝난다.
- 턴 도중에 죽은 프로세스의 턴을 이을 때, 첫 요청에 마지막 Tool 결과만 실릴 수 있다. 그러면 모델은 사람의 말과 앞서 한 일을 보지 못하고 같은 Tool 을 되풀이한다. 시험에서 Keeper 하나가 같은 글을 136번 올렸다. 고치는 커밋은 `restart-resumes-running-chat-operations` 쪽에 있고 이 스택에는 아직 없다. 그 커밋을 받기 전에는 이 스택을 배포하지 않는다.
