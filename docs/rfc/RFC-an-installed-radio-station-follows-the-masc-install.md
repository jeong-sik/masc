---
rfc: "an-installed-radio-station-follows-the-masc-install"
title: "masc 를 설치하면 깔려 있는 방송국이 따라 올라간다"
status: Draft
created: 2026-12-14
updated: 2026-12-24
author: claude
related: ["every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs"]
---

# RFC: masc 를 설치하면 깔려 있는 방송국이 따라 올라간다

> 2026-12-24: `install-radio.py upgrade`(4.1)와 활성 링크(4.2)는 만들지 않는다. 컨트롤러는 `RFC-every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs` §3.1 대로 masc 가 싣는다. 방송국 서비스와 공개 수신기가 스스로 갈아타는 부분(4.3, 4.4)은 남는다. 무엇을 보고 새 판인지 알지는 그 RFC 의 8층에서 정한다.
>
> 2026-12-27: 깔린 방송국이 이 masc 의 라디오와 같은 판인지는 카드에 보인다. 게시기가 라디오 소스의 이름을 패키지에 적고(`source.json`), masc 는 자기가 빌드된 소스의 이름을 작업자에게 넘긴다(`MASC_RADIO_SOURCE`). 두 이름은 `scripts/lib/radio-source-id.sh` 하나가 만든다. 보이기만 하고 아무것도 바꾸지 않는다.

## 0. 요약

지금 Radio 를 새 코드로 올리려면 사람이 두 가지를 따로 한다.
하나는 설치 옵션을 모두 다시 적어 `scripts/install-radio.py` 로 게시하는 일이다.
다른 하나는 서비스 관리자가 돌리는 방송국 서비스를 새 패키지로 바꿔 다시 띄우는 일이다.
2026-12-14 반영에서 옵션 하나(`--station-socket`)가 빠졌다.
MASC 쪽 Radio 컨트롤러가 10분 동안 1분마다 떴다가 죽었다.

이 RFC 는 세 가지를 바꾼다.

- `scripts/install-local-build.sh` 가 끝날 때 Radio 설치기의 `upgrade` 를 부른다.
- `upgrade` 는 설치된 옵션을 지금 manifest 에서 읽고, 새 패키지를 검사한 뒤 게시한다.
  사람이 옵션을 적지 않는다. 처음 설치하는 전체 설치기도 같은 검사와 활성화 단계를 거친다.
- 방송국 서비스는 자기 패키지가 활성 패키지와 다르면 안전한 순간에 끝난다.
  서비스 관리자가 그 자리에 활성 패키지로 다시 띄운다.

연결(웹훅과 Patchbay 패치)은 업그레이드가 건드리지 않는다.
릴리스로 masc 를 설치한 사람에게는 바뀌는 것이 없다. 릴리스 묶음에 Radio 소스가 없기 때문이다(1.2, 3장).

## 1. 지금 구조

### 1.1 세 겹

| 겹 | 무엇 | 바뀌는 때 |
|---|---|---|
| 연결 | 선언 `config/lane-addons/<id>.toml` 의 `[[webhooks]]`, 패치 `config/patches/<id>.toml` | 진행자·채널·검수선을 바꿀 때 |
| 코드 | 게시된 패키지 `packages/.<id>.published/<digest>/` | 새 코드를 게시할 때 |
| 실행 | 컨트롤러, 방송국 서비스, 공개 수신기 | 코드가 바뀌면 각자 다시 떠야 한다 |

실행 겹의 세 프로세스는 다음과 같다.

- 컨트롤러: MASC 서버가 선언의 `manifest_path` 로 띄우는 Lane 워커다.
  Keeper 도구 호출과 웹훅 전달을 Unix 소켓으로 방송국에 넘긴다.
- 방송국 서비스: `station_service.py --state-dir <state>` 다. 운영자의 서비스 관리자가 돌린다.
  clock, 큐, DB, 오디오, 청취 포트를 쥔다.
  README 「Run the station independently of MASC」가 이 구성을 설명한다.
- 공개 수신기: `public_receiver.py` 다. 방송국이 끊긴 동안 청취를 이어 준다.

### 1.2 확인한 사실

인용한 줄은 main `91958a95b3d` 기준이다.

- `install-local-build.sh`(1027행)와 `install.sh`(1761행)가 쓰는 Add-on 패키지는
  `masc exact-addon-setup` 이 쓰는 것뿐이다. 그 목록(`lib/lane_addon/lane_addon_carried.ml`)은
  `candle-appraiser`, `hitl-auto-judge` 둘이고, 둘 다 Docker 로 도는 Exact 패키지다.
- 릴리스 런타임 묶음은 `lib/`, `python/`, `licenses/` 만 싣는다(`install.sh` 1259행).
  Radio 는 저장소 체크아웃에서만 게시된다.
- 설치 옵션은 manifest `command` 에 들어간다. `_render_manifest` 는 템플릿 7칸 뒤에
  `--station-socket`, `--base-path` 순서로 옵션을 붙인다(`install-radio.py` 567–571행).
  `--steer` 처럼 연결만 바꾸는 옵션은 command 에 남지 않는다.
  12-14 에는 사람이 옵션을 `--base-path` 뒤부터 옮겨 `--station-socket` 을 잃었다.
- 컨트롤러와 방송국은 연결할 때 신원을 맞춘다(`station_service.identity`, 89–101행).
  신원은 워커 인자 전부, 상태 폴더, 패키지 경로, Python 경로의 digest 다.
  신원이 다르면 방송국은 연결을 말없이 닫고(163행), 컨트롤러는 `IncompleteReadError` 로 끝난다.
- `run_published` 는 자기 경로를 해석해 그 digest 폴더로 들어간다.
  그래서 링크 경로로 띄운 방송국도 컨트롤러와 신원이 맞는다.
- `RadioStore` 는 열 때 스키마를 만들고 고친다(`store.py` 498–510행).
- 대시보드 카탈로그는 `packages/` 바로 아래 폴더의 `lane.toml` 을 나열한다
  (`lane_addon_catalog.ml` 44–74행). `packages/.<id>.published/` 에는 `lane.toml` 이 바로 없다.
- 게시기가 만드는 `packages/<id>` 는 처음 설치면 `.<id>.published` 를,
  옛 폴더를 이어받은 설치면 `.<id>.previous` 를 가리키는 링크다(`install-radio.py` 326–335행).
- 12-14 실측(1회): 게시부터 새 컨트롤러 시작까지 약 40초였다.
  방송국 서비스를 내리고 새 패키지로 띄우는 데 26초 걸렸다. 음원 목록을 읽는 시간이 들어 있다.
  새 방송국은 같은 항목을 같은 경과 시간에서 이어 갔다.

## 2. 경계

| 주체 | 하는 것 | 하지 않는 것 |
|---|---|---|
| `install-local-build.sh` | 바이너리를 설치한 뒤 `install-radio.py upgrade` 를 한 번 부르고 결과를 출력한다 | Radio 설치 여부를 판단하지 않는다. 결과 때문에 설치를 실패시키지 않는다 |
| `install-radio.py upgrade` | 설치를 찾고, 옵션을 manifest 에서 읽고, 4.2 의 활성화를 부른다 | 옵션을 묻지 않는다. 연결을 바꾸지 않는다. 방송 프로세스를 멈추거나 띄우지 않는다. 방송 DB 를 열지 않는다 |
| `install-radio.py`(전체 설치) | 옵션과 연결을 새로 그린 뒤 4.2 의 활성화를 부른다 | 활성화를 건너뛰고 선언만 쓰지 않는다 |
| MASC 서버 | 바뀐 `manifest_path` 로 컨트롤러를 다시 띄운다 | 이 RFC 로 바뀌는 코드가 없다 |
| 방송국 서비스 | 활성 링크가 자기 패키지와 다르면 안전한 순간에 저장을 마치고 끝난다. 기다리는 이유를 `<state>/switch.json` 에 쓴다 | 새 프로세스를 띄우지 않는다. 연결 설정을 읽거나 쓰지 않는다 |
| 공개 수신기 | 방송국이 활성 패키지로 돈 뒤, 자기 패키지가 다르면 끝난다 | 방송국보다 먼저 갈아타지 않는다 |
| 서비스 관리자 | 끝난 서비스를 활성 링크 경로로 다시 띄운다 | masc 코드 밖이다 |
| 연결(웹훅·패치) | 그대로 남는다 | 업그레이드로 바뀌지 않는다. 바꾸려면 처음 설치처럼 전체 설치기를 쓴다 |

## 3. 하지 않는 것

- 처음 설치. 지금처럼 `install-radio.py` 에 옵션을 주고 실행한다.
- 릴리스로 설치하는 다른 사람. 릴리스에 Radio 소스가 없어서 올릴 것이 없다. 6장에 남긴다.
- Radio 를 carried package 로 바꾸는 일. 호스트 실행 방식과 옵션 위치를 함께 바꿔야 해서 범위가 크다.
- 설치할 때 Add-on 을 고르는 화면.
- `packages/<id>` 링크와 `.<id>.previous` 폴더. 아직 그 폴더에서 도는 프로세스가 있을 수 있어 그대로 둔다.
- 쌓이는 옛 digest 폴더 정리, 터널과 엣지 서비스.

## 4. 제안

이 장은 바뀐 뒤의 모습을 적는다. `upgrade` 서브커맨드, `current` 링크, `<digest>.source`, `--check`, `--supervised`,
`<state>/switch.json` 은 지금 코드에 없고 5장의 PR 이 만든다. 지금 코드에 있는 것은 1.2 에만 적는다.

### 4.1 `install-radio.py upgrade`

`upgrade --base-path <base> [--config-dir <dir>] [--installation <id>]` 는 게시 잠금 안에서
아래 순서로 움직이고 결과 하나를 낸다. 미리보기 ID 는 받지 않는다.
한 번의 실행 안에서 읽고 바꾸며, 아래 거절 조건이 오래된 계획을 막는다.

1. 선언이 없거나, 선언의 `manifest_path` 가 `packages/.<id>.published/<digest>/lane.toml` 꼴이 아니면
   `Not_installed` 로 끝난다. 이 설치기가 게시한 방송국만 올린다.
   `--config-dir` 을 바꿔 설치한 운영자는 같은 값을 준다. `install-local-build.sh` 는 기본값만 쓴다.
2. 옵션을 읽는다. 옛 `command` 의 0번 칸이 `--python`, 1–6번 칸이 옛 템플릿이다.
   나머지를 설치기 자신의 인자 파서로 읽는다. 읽지 못하면 `Refused Options_unreadable` 다.
   읽은 옵션을 옛 템플릿에 다시 그려 옛 `command` 와 칸마다 비교한다.
   다르면 역시 `Options_unreadable` 다. 옵션이 빠지거나 바뀌는 일을 여기서 막는다.
   옵션 검사가 지금 파일 시스템에서 실패하면 `Refused Options_invalid` 다.
   예: `brew upgrade` 뒤 사라진 `--ffmpeg` 경로.
3. 출처를 확인한다. `origin/main` 을 받아 와서, HEAD 가 그 조상이 아니면 `Refused Not_merged` 다.
   받아 오지 못하면 `Refused Source_unverifiable` 이다.
   가지 이름은 묻지 않는다. `install-local-build.sh --from origin/main` 의 배포 worktree 는 HEAD 가 떨어져 있다.
   지금처럼 게시 파일이 HEAD 의 내용과 같은지 확인한다.
4. 되돌림을 막는다. 활성 패키지는 선언의 `manifest_path` 가 가리키는 패키지다.
   그 출처 commit 은 `packages/.<id>.published/<digest>.source` 에 적혀 있다.
   그 commit 이 HEAD 의 조상이 아니면 `Refused Would_downgrade` 다. `--allow-downgrade` 를 줄 때만 지나간다.
   기록이 없으면 `Refused Source_unrecorded` 다. 4.5 의 첫 전환에서 한 번만 `--accept-unrecorded-source` 로 지나간다.
5. 새 manifest 를 만든다. 새 템플릿에 2번의 옵션을 그리고, 출력 목록은 옛 manifest 것을 그대로 쓴다.
   새 템플릿이 고정 출력을 더하거나 빼면 `Refused Wiring_would_change` 다.
6. 패키지 digest 가 활성 패키지와 같으면 `Unchanged` 다. 이때도 4.2 의 맞추기를 한다.
7. 다르면 4.2 의 활성화를 부른다. 선언에서는 `manifest_path` 한 줄만 바꾸고 나머지 바이트와 패치는 쓰지 않는다.
   끝나면 `Published <digest>` 다.

결과는 닫힌 합이다. `Not_installed | Unchanged | Published of digest | Refused of reason`.
reason 도 닫힌 합이다. `Options_unreadable | Options_invalid | Not_merged | Source_unverifiable | Would_downgrade | Source_unrecorded | Wiring_would_change | Check_failed | Declaration_refused | Io_failed`.
`Io_failed` 는 링크·기록·스테이징의 파일 시스템 오류를 담는다. 게시 잠금은 기다린다.
`upgrade` 는 어떤 결과든 종료 코드 0 으로 끝나고 결과를 한 줄로 출력한다.
`install-local-build.sh` 는 `set -e` 아래서 부르므로 이 약속이 필요하다.
`Published` 일 때는 「방송국은 다음 안전한 순간에 갈아탄다」와 확인 명령(`radio-ctl.py status`)을 출력한다.

### 4.2 활성화와 활성 링크

활성 패키지는 선언의 `manifest_path` 하나가 정한다.
활성 링크 `packages/.<id>.published/current` 와 출처 기록 `<digest>.source` 는 그 값에서 끌어낸 것이다.
`packages/` 바로 아래가 아니어서 `current` 는 대시보드 카탈로그에 나오지 않는다.
서비스 관리자는 `.<id>.published/current/station_service.py` 와 `.<id>.published/current/public_receiver.py` 로 실행한다.

활성화는 전체 설치와 `upgrade` 가 함께 쓰는 한 단계다.

1. 새 패키지를 스테이징하고 검사한다.
   manifest 의 Python 으로 `-B <staged>/station_service.py --check --state-dir <state>` 를 돌린다.
   검사는 모듈을 불러오고 manifest 와 방송국 설정 파일을 읽는다.
   방송 DB 를 열지 않고, 포트와 clock 도 잡지 않는다.
   검사 뒤 스테이징 폴더의 digest 를 다시 계산해 그대로인지 본다.
   검사가 실패하거나, 시간 한도를 넘기거나, digest 가 바뀌면 `Refused Check_failed` 이고 아무것도 바뀌지 않는다.
   시간 한도는 설치기 옵션이고, 기본값은 1번 PR 에서 재서 정한다.
2. 출처 기록 `<digest>.source` 에 HEAD 를 쓴다.
3. 선언을 쓴다. 쓰기가 거절되면 `Refused Declaration_refused` 이고 여기서 멈춘다.
4. `current` 를 새 링크로 만든 뒤 rename 으로 바꿔 끼운다.

맞추기: `upgrade` 는 할 일이 없을 때(`Unchanged`)도 `current` 가 선언과 같은 패키지를 가리키게 하고,
활성 패키지에 출처 기록이 없으면 HEAD 를 쓴다. 이 패키지의 내용은 HEAD 가 만드는 내용과 같기 때문이다.
3번과 4번 사이에 프로세스가 끊겨도 다음 실행이 둘을 맞춘다.
맞추기는 늘 링크를 선언 쪽으로 옮긴다. 선언을 링크에 맞추는 일은 없다.
활성화가 선언(3번)을 링크(4번)보다 먼저 쓰므로, 링크만 새 패키지를 가리키는 상태는 생기지 않는다.
그동안 새 컨트롤러는 옛 방송국에 붙지 못하고, 방송은 옛 패키지로 계속된다.

### 4.3 방송국이 스스로 갈아탄다

방송국은 clock tick 마다 `current` 를 해석한다. MASC 가 꺼져 있어도 이 확인은 돈다.
`current` 가 자기 패키지 폴더와 다르면 「갈아탐 대기」 상태로 들어간다.

이 상태에서 컨트롤러는 붙지 못한다. 새 컨트롤러의 신원이 다르기 때문이다.
방송국은 상태와 기다리는 이유를 `<state>/switch.json` 에 쓴다.
`radio-ctl.py status` 는 MASC 를 거치지 않고 이 파일을 직접 읽어 보인다. 컨트롤러가 붙지 못하는 동안에도 보인다.
공개 포트의 `/station` 에는 싣지 않는다.

모든 채널이 아래 가운데 하나면 안전한 순간이다.

- 쉬고 있다.
- 지금 항목의 남은 시간이 방송국이 다시 뜨는 데 걸릴 시간보다 길다.
  새 프로세스가 뜨는 시간은 미리 알 수 없다. 그래서 지금 프로세스가 잰 자기 시작 시간을 추정값으로 쓴다.
  방송국은 자기 프로세스 시작 시각과 청취 포트를 연 시각을 재 둔다. 1.2 의 26초는 서비스를 내리고 다시 띄운 전체 시간이라 이 값보다 작지 않다.
  1.2 의 40초는 컨트롤러가 다시 뜨기까지의 시간이라 쓰지 않는다.
  새 패키지가 더 느리게 뜨면 그 차이만큼 항목 끝을 넘긴다. 그동안은 공개 수신기가 청취를 이어 준다(6장).

길이를 모르는 항목이 나오는 채널은 그 항목이 끝난 뒤 다음 항목을 시작하지 않고 쉰다.
그래서 기다림은 어느 채널에서든 지금 항목이 끝날 때를 넘지 않는다.
패널 질문, 큐, 원고 검토는 DB 에 남아 새 방송국이 이어 가므로 조건에 넣지 않는다.

안전한 순간이 오면 새 작업을 받지 않고, 저장을 마치고, clock 과 포트를 놓고, 종료 코드 75 로 끝난다.
자동 종료는 `--supervised` 로 시작한 방송국만 한다.
`run_published` 는 이 인자를 `--station-service` 와 함께 워커에 넘긴다. clock 을 돌리는 쪽이 워커이기 때문이다.
2번 PR 은 `identity` 가 `station_service` 처럼 `supervised` 도 빼고 계산하게 고친다. 그래서 컨트롤러와 신원이 어긋나지 않는다.
지금 `identity` 는 `station_service` 만 뺀다(`station_service.py` 96행).
`--supervised` 없이 돈 방송국은 상태 응답에 「서비스 재시작 필요」만 보인다. 감독 없이 끝나면 다시 뜨지 않기 때문이다.

서비스 관리자는 종료 코드와 상관없이 다시 띄워야 한다. launchd 는 `KeepAlive = true`, systemd 는 `Restart=always` 다.
README 에 두 예를 적는다.

### 4.4 공개 수신기

방송국은 `/station` 응답에 자기 패키지 digest 를 싣는다. digest 는 내용의 해시라 공개해도 된다.
수신기는 아래가 모두 참일 때만 끝난다.

- 수신기가 `.<id>.published/<digest>/` 에서 돈다. 소스 체크아웃에서 도는 수신기는 끝나지 않는다.
- 방송국이 알려 준 digest 가 `current` 의 digest 와 같다. 방송국이 이미 갈아탄 뒤라는 뜻이다.
- 그 digest 가 수신기 자기 digest 와 다르다.
- `--supervised` 로 시작했다.

방송국이 아직 옛 패키지로 돌면 수신기는 기다린다. 그래서 수신기가 먼저 끝나 되풀이하는 일이 없다.

### 4.5 한 번 하는 운영자 작업

5장의 PR 셋이 모두 병합되고 그 main 으로 설치한 뒤, 운영자는 아래를 차례로 한 번 한다.
그 전에는 `upgrade` 와 `--supervised` 가 없어서 이 단계를 돌릴 수 없다.

1. 병합된 main 에서 `install-radio.py upgrade --accept-unrecorded-source` 를 돌린다.
   출처 기록과 `current` 링크가 생긴다.
2. `readlink <base>/.masc/packages/.radio.published/current` 로 활성 패키지를 확인한다.
3. 서비스 관리자 설정을 바꾼다.
   - 방송국: `"$PYTHON" -B .radio.published/current/station_service.py --state-dir <state> --supervised`
   - 수신기: `"$PYTHON" -B .radio.published/current/public_receiver.py ... --supervised`
   - `$PYTHON` 은 워커와 같은 Python 이다. 패키지 파일은 0600 이라 직접 실행하지 않는다.
4. 두 서비스를 한 번 다시 띄운다. 12-14 처럼 방송국을 먼저, 수신기를 나중에 한다.

그 뒤로는 `install-local-build.sh --from origin/main` 한 번으로 방송국이 따라 올라간다.

## 5. 순서

PR 셋의 native stack 으로 올린다.

1. `install-radio.py upgrade`, `current` 링크, 출처 기록, `--check`, README 와 README.ko.
   전체 설치기도 같은 활성화를 쓰게 고친다.
   시험: 옵션 왕복 비교가 빠진 옵션을 잡는다, 선언의 나머지와 패치가 바이트 그대로다,
   되돌림이 거절된다, `--check` 뒤 방송 DB 파일·스키마와 패키지 digest 가 그대로다,
   `Unchanged` 가 빠진 출처 기록을 채우고 어긋난 링크를 선언 쪽으로 옮긴다.
2. 방송국과 수신기의 갈아탐 대기, 안전한 순간, `--supervised`, 종료 코드 75, README 와 README.ko.
   시험: `--supervised` 가 신원을 바꾸지 않는다, 수신기가 방송국보다 먼저 끝나지 않는다,
   쉬는 채널과 길이를 모르는 항목에서 기다림이 끝난다, 시작 시간 추정은 지금 프로세스가 잰 값이다.
3. `install-local-build.sh` 가 `upgrade` 를 부른다.

## 6. 위험과 나중에 볼 것

- 게시부터 방송국 전환까지는 컨트롤러가 붙지 못한다. 방송은 계속되지만 Keeper 의 Radio 도구 호출은 실패한다.
  보통은 몇 분 안에 모든 채널이 안전한 순간을 맞는다. 짧은 항목만 이어지는 채널이 있으면 더 길어진다.
- 새 방송국이 검사는 통과했지만 시작에 실패하면 서비스 관리자가 재시도만 한다.
  자동으로 옛 패키지로 되돌리지 않는다. 되돌리려면 옛 commit 에서 `upgrade --allow-downgrade` 를 돌린다.
  그 전에 changelog 의 Upgrade notes 를 본다. 저장 형식이 바뀐 판은 되돌리기에 조건이 붙는다.
  1번 PR 보다 앞선 commit 의 설치기는 `current` 링크를 모르므로 그 commit 으로는 되돌리지 않는다.
- 방송국 재시작마다 20~30초 동안 공개 수신기가 청취를 이어 준다.
- 릴리스로 설치하는 사람에게 Radio 를 주려면 릴리스에 Add-on 소스를 실어야 한다. 따로 RFC 로 쓴다.

## 7. 정한 것

- 2026-12-14 운영자: 반드시 올라가야 하는 것은 설치할 때 알아서 깔리면 된다. 설치 때 고르는 화면은 범위 밖이다.
- 2026-12-14 운영자: 웹훅은 업그레이드와 별개다.
- 2026-12-14 운영자: 경계를 분명하게 쓴다.
