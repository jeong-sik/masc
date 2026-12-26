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

- 상태: 초안. 1단계(§6)의 코드가 이 RFC 와 같은 스택에 있다. 서버는 아직 이 경로로 Keeper 를 띄우지 않는다.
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

서버는 프로세스를 띄우기 전에 소켓을 만들고, 주소를 lease 파일에 적고, 소켓을 자식의 표준 입력으로 넘긴다. 그래서 자식이 첫 줄을 실행하기 전에도 서버가 접속할 수 있고, 기다리며 다시 묻는 코드가 없다.

| lease | 서버가 하는 일 |
|---|---|
| 비어 있다 | 새 프로세스를 띄운다 |
| 누가 쥐었고 같은 wire 를 쓴다 | 그대로 쓴다. 돌던 턴도 이어진다 |
| 누가 쥐었고 다른 wire 를 쓴다 | SIGTERM 을 보내고 lease 가 풀리면 새로 띄운다. 턴은 재기동 경로로 잇는다 |

1단계의 프로세스는 자기를 운영자의 Keeper 로 여기고 권한 기록을 열지 않는다. 그래서 서버가 판정한다. 띄우기 전과 권한 기록이 바뀔 때마다 본다. 운영자의 Keeper 가 아니면 띄우지 않고, 돌고 있으면 끝낸다.

## 4. 메시지

`lib/keeper_process/keeper_process_wire.ml` 에 닫힌 variant 로 적는다. 접속하면 양쪽이 이 파일의 digest 를 먼저 비교한다. 다르면 메시지를 하나도 해석하지 않는다. 버전 번호와 옛 형식을 읽는 코드는 없다.

- 서버 → Keeper: `Standing`(사람 Runtime 목록. 첫 메시지), `Deliver_stimulus`, `Submit_operation`, `Call_answer`, `Board_answer`, `Stop`
- Keeper → 서버: `Hello`, `Stimulus_answer`, `Operation_answer`, `Projection`, `Operation_state`, `Call_server`, `Read_board`, `Call_answer_kept`

접속이 끊기면 양쪽이 답을 못 받은 요청을 새 접속에서 다시 보낸다. 다시 보내도 되는 까닭은 받는 쪽마다 다르다.

- 자극은 Keeper 큐가 한 번만 받는다. 채팅 작업은 `operation_id` 로 한 번만 받는다.
- Tool 호출은 `call_id` 를 단다. 서버는 실행하기 전에 「시작」을, 끝난 뒤에 답을 `calls/<call_id>.json` 에 적는다. 같은 `call_id` 가 다시 오면 적힌 답을 준다. 「시작」만 있고 도는 호출이 없으면 `Outcome_unknown` 을 준다. 다시 실행하지 않는다.
- Board 읽기는 여러 번 해도 같아서 기록하지 않는다.

Keeper 프로세스는 Board 저장소를 열지 않는다. 열면 글을 모두 메모리에 한 번 더 올리고 서버가 쓸 잠금을 잡는다. 여는 코드가 남아 있으면 `Board_held_elsewhere` 예외로 드러난다.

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

앞의 둘은 실행 파일이 크면 생기는 값이라 Keeper 코드로는 줄지 않는다. 초기화를 마친 프로세스 하나에서 `fork` 하면 둘을 모두 나눠 쓴다. 시험해 보니 16.5 MB 였다(§8).

## 6. 단계

1. 프로세스, lease, wire, Board 읽기와 Tool 호출. 서버는 아직 쓰지 않는다. ← 이 스택
2. 계정·provider 허가를 서버가 빌려준다. 접속이 끊기면 거두고, 새 서버에는 `Hello` 로 다시 알린다.
3. 대시보드가 읽는 Keeper 상태, 실시간 채팅, 승인을 메시지로 옮긴다.
4. 커넥터와 일정이 큐 파일에 직접 쓰지 않고 `Deliver_stimulus` 를 쓴다.
5. 서버가 모든 Keeper 를 프로세스로 띄우고, 안에서 돌리던 경로를 지운다.

## 7. 지우는 것

5단계에서 지운다: 서버의 `Keeper_owner_registry.install_from_store` 호출, Keeper 자동 시작과 감독 loop, `Keeper_tool_board_runtime.set_on_board` 와 `Keeper_board_reads.install` 의 서버 쪽 기본값, Keeper 턴을 위한 도메인 pool 과 늘린 minor heap.

## 8. 정할 것

- `fork` 로 띄울지. 메모리는 45 MB 에서 16.5 MB 로 준다(Linux, 시험용 코드로 쟀다). macOS 에는 고정 주소 링크가 없어 차이가 더 클 수 있다(재지 않았다). 대신 모듈 초기화 때 난수 상태를 만드는 곳을 모두 고쳐야 한다. `Random_id`, `Keeper_id`, `Nickname` 을 비롯해 열 곳이 넘고, 하나라도 남으면 두 Keeper 가 같은 id 를 만든다. 컴파일러는 이 실수를 잡지 못한다.
- `call_id` 를 턴 기록의 Tool 시도에서 만들지. 지금은 부를 때마다 새로 만든다. 그래서 Keeper 프로세스가 답을 받기 전에 죽으면, 다음 프로세스는 결과를 모른다고 모델에게 말한다. 서버에는 답이 있는데도 그렇다.
- 사람 Runtime 이 만든 Keeper 와 공식 클라이언트(CLI) 레인. 1단계는 운영자 Keeper 의 Agent API 레인만 돌린다.
