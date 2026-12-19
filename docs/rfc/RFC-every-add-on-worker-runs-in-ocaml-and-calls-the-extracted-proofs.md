---
rfc: "every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs"
title: "Add-on 워커는 모두 OCaml 로 돌고, Rocq 가 뽑은 함수를 직접 부른다"
status: Draft
created: 2026-12-18
updated: 2026-12-19
author: vincent + claude
supersedes: []
superseded_by: null
related: ["an-add-on-act-runs-at-most-once-and-its-ledger-records-what-the-worker-did", "server-carries-its-machine-addon-packages", "the-radio-station-core-runs-in-ocaml-on-a-rocq-proved-channel-state", "a-trpg-campaign-picks-a-ruleset-and-the-game-master-draws-each-scene"]
---

# RFC: Add-on 워커는 모두 OCaml 로 돌고, Rocq 가 뽑은 함수를 직접 부른다

## 0. 요약

- Python 으로 쓴 Add-on 워커 20개를 OCaml 로 옮긴다. 남는 Python 은 §7 에 적었다.
- TRPG Add-on(`trpg-table`)과 radio 는 Rocq 에서 뽑은 함수를 직접 부른다. Python 은 그 함수를 못 불러 규칙을 다시 썼다.
- act 워커는 호스트와 같은 답 코덱을 쓴다. 답 문자열을 손으로 적는 곳이 없어진다.
- 층 하나가 PR 하나다. 그 층의 Python 코드와 시험을 같이 지운다. radio 만 radio RFC §6 의 층을 따르고, 그동안 두 벌이 있다.
- 새 Gate·허용 목록·설정 키·상태·증명을 만들지 않는다.

## 1. 지금

기준은 `origin/main` `8bea364e54b` 다.

- 호스트는 워커를 MCP stdio 로만 부른다(`lib/lane_addon/lane_addon_native_worker.ml:199`). 언어는 모른다.
- OCaml 워커는 이미 셋 있다. MSX·DOS·브라우저다(`bin/dune:369`, `:376`, `:390`).
- DOS 워커는 `Mcp_protocol_eio.Server` 위에서 `lane_observe` 를 낸다(`lib/dos_worker/dos_addon_worker.ml:232`, `:362`).
- Python 워커 20개는 모두 `addons/protocol.py` 를 import 한다. MCP 틀과 행 도우미가 거기 있다.

| 묶음 (`.py`, `wc -l`) | 줄 |
|---|---|
| Add-on 20개 | 59,315 |
| 그 가운데 radio | 40,806 |
| 공용 `protocol` `records` `exact_worker` `fusion_*` | 2,283 |
| `addons/tests` 시험 89파일 | 72,267 |

Node 로 쓴 dos-world 와 브라우저 파일(`.js` `.mjs`)은 이 RFC 밖이다.

Python 이 뽑은 함수를 못 불러서 생긴 일이 둘 있다.

- TRPG 는 `rules.py` 에 규칙을 다시 썼고, 시험이 뽑은 함수와 견준다(`scripts/ci/tests/test_rocq_trpg_rules.py:1~6`).
- radio 는 `masc-radio-decide` 를 따로 띄워 한 줄씩 묻고, 답이 없으면 다시 띄운다(`addons/radio/clock_decider.py:1`, `:55`, `:62`).

## 2. 워커가 쓰는 증명

| 묶음 | 워커가 쓰는 것 | 기대는 정리 | Add-on |
|---|---|---|---|
| `lane_action` | act 답의 타입 `package_status`(`proofs/lane_action/LaneActionLaws.v:33`)와 그 코덱 | `a_confirmed_receipt_had_one_call_and_its_answer`(`:214`), `no_effect_means_no_call_or_the_package_said_so`(`:242`) | act 포트가 있는 7개 |
| `trpg_rules` | `modifier` `seated` `max_hp` `check` `dice_fit` `kept` `affected` `kept_assumptions`(`proofs/trpg_rules/Extract.v`) | `success_never_falls`(`TrpgRulesLaws.v:280`), `a_scene_never_heals`(`:319`), `a_roll_stays_on_its_dice`(`:364`) | trpg-table |
| `radio_clock` | `clock` `timed_slot`(`lib/radio_clock_laws/radio_clock_laws.mli:95`, `:97`) | `timed_clip_only_when_due`(`RadioClockLaws.v:204`), `no_occurrence_airs_twice`(`:385`) | radio |

act 포트가 있는 7개는 webhook, shared-folders, camera, trpg-table, operator-lesson, operator-quiz, signal-triggers 다.

- `lane_action` 에서 워커가 쓰는 것은 함수가 아니라 타입이다. Python 은 이 규칙을 다시 쓰지 않았다. 답 문자열 하나를 돌려줄 뿐이다(`addons/webhook/server.py:68`).
- 지금 호스트는 그 문자열을 자기 디코더로 읽는다(`lib/lane_addon/lane_addon_action.ml:246~251`). 이 디코더와 인코더를 `lane_action_laws` 옆 작은 라이브러리로 옮겨 호스트와 워커가 같이 쓴다(§3).
- 뽑은 함수를 실제로 부르는 워커는 trpg-table 과 radio 둘이다.
- TRPG 워커는 룰셋을 읽을 때 `kept_assumptions` 로 여섯 전제(`TrpgRulesLaws.v:166~167`)를 확인한다. 하나라도 거짓이면 룰셋을 받지 않는다. `success_never_falls`(`:281`)와 `a_scene_never_heals`(`:320`)는 이 전제 위에서만 맞다. 지우는 대조 시험이 보던 거절(`scripts/ci/tests/test_rocq_trpg_rules.py:25~26`)을 이 확인이 맡는다.
- `patchbay_addon_chain`·`patchbay_loop`·`patch_walk` 와 `lane_action` 의 `next`·`admission_of` 는 호스트만 부른다.
- 그 상태를 쓰는 쪽은 호스트 하나다. 워커가 같은 판정을 돌리면 쓰는 쪽이 둘이 된다.
- 워커는 그 정리의 전제를 지킨다. 예: 장부 RFC 의 A11 「워커를 한 번 부르면 요청은 한 번 나간다」.
- 장부 RFC 3층(#60606)은 병합됐다(`lib/patchbay_addon/patchbay_addon_chain.ml:871`). 4층이 남았다.

| 정리가 맡는다 | 전제로 남는다 |
|---|---|
| act 답은 세 상태 가운데 하나다(타입) | 워커가 말한 상태가 실제로 한 일과 같다 |
| 룰셋 판정이 법칙을 지킨다 | 룰셋 파일을 레코드로 읽는 일. 여섯 전제는 `kept_assumptions` 가 확인한다 |
| 채널의 다음 할 일을 고른다 | DB·시각으로 채널 상태를 만드는 일 |
| — | 상태 파일 I/O, MCP 틀, HTTP, 음성 합성 |

## 3. 워커 모양

- 자리는 DOS 와 같다. 코드는 `lib/<id>_worker/`, 진입점은 `bin/` 이다. `addons/<id>/` 에는 manifest·Skill·README·브라우저 파일만 남는다.
- 실행 파일은 `masc-addon-worker` 하나이고, 첫 인자로 Add-on 을 고른다.
  - 릴리스 설치는 브라우저 워커를 동반 파일로 깐다(`scripts/install.sh:962`, `:1159`). 그 목록에 하나를 더한다.
  - Add-on 마다 실행 파일을 두면 동반 파일이 20개 는다.
- 패키지는 서버가 싣는다. DOS·MSX RFC 의 D1~D5 길이다. `Lane_addon_carried.id`(`lib/lane_addon/lane_addon_carried.ml:3`)에 생성자를 더한다.
  - 릴리스 설치는 지금 host 패키지를 깔지 않는다. `scripts/install.sh:1758` 은 `carried-addon-setup --declared` 만 부르고, `--host-packages` 가 없으면 host 패키지를 건너뛴다(`lib/carried_addon_setup.ml:121~124`). 0층에서 `masc-addon-worker` 를 깐 설치는 `--host-packages` 를 준다. `scripts/install-local-build.sh:1028~1031` 이 DOS·MSX 워커에 하는 것과 같다.
- 실린 패키지는 서버 빌드의 파일과 바이트까지 같아야 한다(`docs/guides/lane-addon-toml.md:59`, `:74~75`). 그래서 설치마다 실행 인자가 다른 두 Add-on 은 싣지 않는다.
  - radio 의 설치 스크립트는 명령에 설치별 인자 20여 개(경로, 포트, 키 파일, `--voice-python` 등)를 붙인다(`scripts/install-radio.py:640~708`).
  - music-studio 의 설치 스크립트도 `--node`·`--companion`·`--project-root` 를 붙이고 revision 을 바꾼다(`scripts/install-music-studio-lane.py:72~79`).
  - 두 Add-on 은 설치 스크립트와 `manifest_path` 선언을 그대로 둔다. 스크립트가 만드는 명령의 첫 단어만 `masc-addon-worker` 로 바뀐다. 새 설정 통로를 만들지 않는다.
  - 나머지 Add-on 의 설치 스크립트(`scripts/install-trpg-table.py` 등)는 명령을 바꾸지 않으므로 그 층에서 지운다.
- MCP 는 `Mcp_protocol_eio.Server` 로 한다. 워커가 호스트 모델을 부르는 API 는 `request_sampling` 이다(설치된 `mcp_protocol` 의 `eio/server.mli:34`).
  - 호스트 쪽에는 아직 그 요청을 받는 길이 없다. host_process 와 `model_access = "host_sampling"` 을 함께 쓰면 시작을 거절한다(`lib/lane_addon/lane_addon_runtime.ml:2131~2133`). 모델 호출 broker 는 컨테이너 길에만 붙어 있다(`lib/lane_addon/lane_addon_worker.ml:309~314`).
  - 이 manifest 를 쓰는 Add-on 은 fusion-compute 하나다(`addons/fusion-compute/lane.toml:19`). §4 의 8층에서 다룬다.
- 공용 라이브러리 `masc.addon_worker` 하나에 `protocol.py` 의 Source·row·coverage 를 옮긴다. `records.py` 의 덧붙이기 로그는 trpg-table 때 넣는다. 부르는 곳이 생길 때만 함수를 더한다.

뽑은 모듈 둘의 자리를 바꾼다.

- `lane_action_laws` 를 `lib/patchbay_addon_chain_laws/dune` 모양의 작은 라이브러리로 뺀다. act 답 코덱도 같은 라이브러리에 둔다.
  - 지금은 큰 `masc` 라이브러리 안이다(`lib/lane_addon/` 에 `dune` 이 없다). 그대로면 워커가 서버 전체를 링크한다.
  - 장부 RFC §6 은 「고칠 `dune` 이 없다」며 이 자리를 골랐다. 부르는 쪽이 `masc` 하나일 때만 맞는 이유다.
  - 장부 RFC 4층과 같은 파일을 만지니 그 층과 순서를 맞춘다.
- `trpg_rules` 의 대상을 `proofs/trpg_rules` 에서 `lib/trpg_rules_laws` 로 옮긴다.
  - 루트 `dune` 은 `proofs` 를 빌드하지 않는다(`dune:28`). 대상은 `lib/…` 이거나 묶음 폴더다(`proofs/proof_inventory.py:134`).
  - TRPG RFC §4.4 의 첫 이유는 「`lib/` 에 두면 TRPG 를 아는 코드가 코어에 생긴다」다. `lib/trpg_rules_laws` 는 `masc` 가 링크하지 않는 자기 라이브러리이고, 부르는 쪽은 워커 하나다. 그래서 코어에는 TRPG 를 아는 코드가 생기지 않는다.

바깥 작성자의 Add-on 은 언어를 가리지 않는다. 호스트는 MCP stdio 만 본다(§1). 작성 안내(`docs/guides/lane-addon-first.md:261`, `skills/lane-addon-author/references/package-recipe.md:3`, `:69`, `:206`)는 `protocol.py` 를 복사하라고 하는 대신 MCP 약속을 적도록 9층에서 고친다.

## 4. 옮기는 순서

증명을 부르는 trpg-table 을 앞에 두되, 토대를 시험할 작은 act 워커를 먼저 옮긴다. 층 하나가 PR 하나다. 5·7·8층은 한 층에 둘 이상을 옮긴다.

| 층 | Add-on | Python 줄 | 시험 줄 | 쓰는 증명 | 같이 지우는 것 |
|---|---|---|---|---|---|
| 0 | 토대(§3) | — | — | `lane_action` 코덱 | — |
| 1 | webhook | 121 | 51 | `lane_action` 코덱 | — |
| 2 | shared-folders | 193 | 47 | `lane_action` 코덱 | — |
| 3 | camera | 453 | 546 | `lane_action` 코덱 | — |
| 4 | trpg-table | 3,876 | 3,457 | `trpg_rules`, `lane_action` 코덱 | 대조 시험, `table_driver.ml`, 설치 스크립트 |
| 5 | operator-lesson, operator-quiz | 4,016 | 3,853 | `lane_action` 코덱 | `records.py` 1,033 |
| 6 | signal-triggers | 7,006 | 3,476 | `lane_action` 코덱 | — |
| 7 | candle-appraiser, hitl-auto-judge | 136 | 356 | — | `exact_worker.py` 620, 실린 컨테이너 패키지 길 |
| 8 | 아래 열 개 가운데 쓰는 것 | 2,708 | 5,116 | — | `fusion_*.py` 192, probe 의 Dockerfile |
| 9 | radio | 40,806 | 55,365 | `radio_clock` | `protocol.py` 438 |

- 시험 줄은 그 층에서 지우는 `addons/tests` 파일의 합이다. 다 더하면 72,267 이다.
- 1층의 webhook 은 act 에 늘 `failed_before_effect` 로 답한다(`addons/webhook/server.py:63~71`). 그래서 1층은 세 상태 가운데 하나만 거친다. 나머지 두 상태는 2·3층에서 거친다.
- 4층 trpg-table 의 설치 스크립트는 명령을 바꾸지 않는다. 그래서 이 층부터 서버가 싣는다.

### 7층: 실린 컨테이너 패키지

candle-appraiser 와 hitl-auto-judge 는 서버가 이미 싣는 컨테이너 패키지다(`lib/lane_addon/lane_addon_carried.ml:3`). 쓰는지 따지지 않고 옮긴다.

- `package` 선언은 그 서버 빌드의 파일로 풀린다(`docs/guides/lane-addon-toml.md:55~59`). 그래서 새 masc 를 까는 순간 옛 선언이 새 host 패키지를 가리킨다.
- 이때 셋 가운데 하나로 거절된다.
  - 선언에 `operator_authority` 가 없다(`lib/lane_addon/lane_addon_runtime.ml:4183`).
  - 같은 설치 ID 에 상태가 있다(`:4054`, "Persistent state belongs to a different runtime").
  - `--host-packages` 없이 깔았다(`lib/lane_addon/lane_addon_carried.ml:233~239`).
- 그래서 넘기기 순서가 다르다. 운영자가 새 masc 를 깔기 전에 새 설치 ID 와 `operator_authority = true` 를 적은 새 선언을 쓰고, 옛 선언을 지운다. 그 사이 두 Add-on 은 새 masc 가 뜰 때까지 멈춘다.
- 되돌리기는 옛 masc 판을 다시 까는 것이다. 새 masc 에서 옛 선언을 되살리면 다시 host 패키지로 풀린다. 컨테이너 이미지 label 도 이 서버 digest 와 달라 붙지 않는다(같은 문서 `:80~83`).
- 이 층에서 지우는 것: 컨테이너로 싣던 길(`lib/embedded_carried_addons/dune:83~91` 의 `exact_worker.py`·`protocol.py` 의존), `carried-addon-setup` 의 Docker 이미지 길(`lib/carried_addon_setup.ml:43~113`). 이 층 뒤에는 실린 컨테이너 패키지가 없다.

### 8층: 증명을 부르지 않는 열 개

vst-phrase, output-statistics, msx-observer, web-project, frame-progress, value-difference, music-studio, fusion-compute, fusion-results, fusion-report.

- 첫 일은 운영 설치 목록을 읽는 것이다. 쓰는 것은 옮기고, 쓰지 않는 것은 지운다. 그 목록은 8층을 시작할 때 읽는다.
- output-statistics 는 컨테이너 manifest(`lane.toml`)와 host manifest(`lane.host.toml`)를 둘 다 가진다. 운영이 어느 쪽을 쓰는지도 그 목록에서 읽는다.
- fusion-compute 를 쓰고 있으면, 옮기기 전에 호스트의 모델 호출 broker 를 native 워커의 `request_sampling` 에 잇는 층을 하나 둔다(§3). 쓰지 않으면 지우고, 그 층은 만들지 않는다.
- music-studio 는 §3 대로 설치 스크립트를 남긴다. 워커가 import 하던 `tools/alphatex/studio_diagnostics.py`(`addons/music-studio/server.py:20`)의 진단은 OCaml 워커가 맡는다.
- 지우는 것: fusion-compute·fusion-report 의 Dockerfile 로 이미지를 짓는 probe workflow 단계(`.github/workflows/linux-x64-probe.yml:632~647`).
- fusion-results 의 `export_snapshot.py` 는 운영자 CLI 다(`addons/fusion-results/README.md:41`). fusion-results 를 옮기면 같은 일을 `masc-addon-worker` 의 하위 명령이 한다.

### 9층: radio

radio 는 이 RFC 의 일반 절차(§5)를 따르지 않는다. radio RFC §6 의 0~6층과 그 되돌리기(§6.3)를 따른다.

- radio RFC 3~5층 동안은 Python 핵심과 OCaml 핵심이 둘 다 있다. 3층 실행기가 같은 시나리오를 두 워커에 넣어 비교하고, 5층의 되돌리기는 워커 명령을 되돌리는 것이다. 이 RFC 의 「두 벌 없음」은 radio 에 걸지 않는다.
- Python 핵심과 그 시험은 radio RFC 6층에서 지운다. 이 RFC 의 9층은 그 6층과 같은 PR 이다.
- 설치 스크립트는 남는다(§3). 스크립트의 시계 잠금 확인(`scripts/install-radio.py:440~470`)도 남는다. 소켓 없이 게시한 컨트롤러는 embedded clock 을 띄운다. 따로 도는 방송국이 잠금을 쥐고 있으면 붙을 때마다 끝난다. 그래서 OCaml 워커도 같은 확인을 거친 명령으로만 뜬다.
- 서비스 관리자가 `.radio.published/current/` 에서 띄우는 `public_receiver.py` 와 `station_service.py`(`docs/rfc/RFC-an-installed-radio-station-follows-the-masc-install.md:146`, `:221~224`)도 radio RFC 5층의 전환 때 OCaml 명령으로 바꾼다. 바꾸지 않으면 옛 Python 프로세스가 계속 돈다.
- radio RFC 의 Python 자식 표(그 RFC §5) 가운데 음성 합성만 남는다(§7). 판정하거나 상태를 가진 자식은 OCaml 로 옮긴다.
- `addons/tests/keeper_fork_station.py` 는 `test/test_keeper_fork_timeline.ml:336` 의 짝으로 방송국 역할을 한다. 9층에서 같은 일을 OCaml 시험 도우미가 맡고, `docs/guides/KEEPER-FORKS.md` 의 실행 절차를 고친다.
- `scripts/ci/addon-tests-each-file.sh` 와 `stdio_fixture.py`, `bin/lane_fusion_container_probe.ml:348` 의 `addons/protocol.py` 읽기는 이 층에서 지운다. 브라우저 시험 다섯(`.cjs` `.mjs`)은 남는다.

## 5. 넘기기와 되돌리기

이 절은 radio 를 뺀 Add-on 에 걸린다(radio 는 §4 9층). 넘기는 PR 이 병합되면 그 Add-on 의 Python 은 저장소에 없다. 둘을 고르는 플래그도 없다.

- 상태 파일 형식은 바꾸지 않는다. OCaml 워커는 Python 이 쓰던 형식을 자기 형식으로 읽는다.
- 그래서 옮길 데이터가 없고, 되돌린 Python 도 OCaml 이 쓴 상태를 읽는다.
- 형식은 넘긴 뒤 따로 바꾼다. 그 뒤로 되돌리면 빈 상태에서 시작한다.
- 선언을 바꾼 뒤에는 `masc carried-addon-setup --declared --host-packages` 를 다시 돌린다. `--declared` 는 선언에 적힌 이름만 깐다(`docs/guides/lane-addon-toml.md:63~64`).

host_process 에서 host_process 로(webhook, camera, signal-triggers, trpg-table, music-studio, output-statistics 의 host manifest):

- 설치 ID 와 패키지 `id` 가 같으면 상태 폴더도 같다(`lib/lane_addon/lane_addon_runtime.ml:390~398`).
- 설치 ID 마다 native lease 가 있어서 옛 워커와 새 워커가 같은 폴더를 동시에 쓰지 않는다(`:2120~2122`).
- 넘기기: 그 masc 판을 깔고, 운영자가 선언의 `manifest_path` 를 `package = "<id>"` 로 바꾼다. music-studio 는 §3 대로 `manifest_path` 를 두고 설치 스크립트를 다시 돌린다.
- 되돌리기: 선언을 옛 `manifest_path` 줄로 되돌린다. 호스트는 지금처럼 Python host_process 패키지를 받는다.
- 설치 스크립트는 digest 폴더에 쓰고 옛 폴더를 지우지 않는다(`scripts/install-trpg-table.py:202`, `scripts/install-music-studio-lane.py:106~109`, `:293`).
- 설치 스크립트가 없는 Add-on(webhook, camera, signal-triggers, output-statistics)의 선언이 어디를 가리키는지는 확인 못 함. 저장소 안이면 옛 커밋이 있어야 되돌린다.

container 에서 host_process 로(7층의 둘을 뺀 열한 개):

- 서버는 상태가 있는 설치의 실행기 전환만 거절한다(`lib/lane_addon/lane_addon_runtime.ml:4045~4054`).
- 상태가 없는 아홉은 같은 설치 ID 로 바꾼다. 운영자가 그 선언을 `package = "<id>"` 와 `operator_authority = true` 로 고친다.
- 상태가 있는 둘(operator-lesson, operator-quiz)은 새 설치 ID 가 있어야 한다. 운영자가 옛 선언을 지우고, 새 `id` 와 `package = "<id>"`, `operator_authority = true` 를 적은 선언을 쓴다. 옛 볼륨은 둔다.
- host_process 는 운영자 설정의 선언에서만 뜬다(`docs/guides/lane-addon-toml.md:87~88`, `:129`). Keeper 가 저장한 선언은 넘긴 뒤 거절된다.
- 되돌리기: 새 선언을 지우고 옛 선언(옛 설치 ID, 옛 이미지)을 되살린다. 넘긴 뒤 쌓인 상태는 따라가지 않는다.

컨테이너에서 나오면 격리를 잃는다.

- 컨테이너는 네트워크를 닫고, 루트 파일시스템을 읽기 전용으로 두고, capability 를 지운다(`docs/guides/lane-addon-toml.md:125`, `lib/lane_addon/lane_addon_engine.ml:83~89`). 비특권 사용자로 도는지는 probe 가 확인한다(`bin/lane_fusion_container_probe.ml:340~346`).
- CPU·메모리·프로세스 한도도 없어진다(`lib/lane_addon/lane_addon_manifest.ml:479`).
- host_process 는 이 가운데 아무것도 없다(같은 문서 `:135~136`). 워커는 호스트 사용자 권한으로 네트워크와 파일에 닿는다.
- 그래서 그 층의 PR 이 Add-on 마다 판정한다. 그 Add-on 이 네트워크에 닿는지, 자기 상태 폴더 밖의 파일을 쓰는지 코드로 확인해 본문에 적는다. 닿는다면 그 이유를 적는다. `Dockerfile` 은 같은 PR 에서 지운다.

## 6. 시험

- 그 Add-on 의 Python 시험은 그 PR 에서 같이 지운다.
- 지우기 전에 한 번 견준다. 워커를 프로세스로 띄우는 시험은 명령만 OCaml 실행 파일로 바꿔 돌리고, 결과를 PR 본문에 적는다.
- 내부 모듈을 import 하는 시험은 이렇게 못 돌린다. 그 동작이 같다는 확인은 없다.
- OCaml 시험은 남는 동작 가운데 P0~P2 에만 쓴다. 예: 끝이 끊긴 마지막 줄은 다음 쓰기가 잘라 낸다(`addons/records.py:9~14`).
- act 답 코덱은 호스트와 워커가 같은 함수를 쓰므로 둘이 어긋날 수 없다. 코덱이 세 상태를 왕복하는지는 0층에서 시험한다.

## 7. 정한 것과 남는 Python

2026-12-18 에 정했다.

1. radio 의 음성 합성은 Python 자식으로 남는다.
   - `supertonic` TTS 와 `numpy` 를 쓴다(`addons/radio/say_live.py:11~12`, `addons/radio/voice_server.py:237`). 날씨 음성도 `numpy` 로 소리를 다룬다(`addons/radio/weather_voice.py:15`, `:36~47`).
   - 이 자식은 받은 글을 소리로 바꾸는 I/O 일 뿐이고, 판정을 하지 않는다. 모델과 목소리는 방송국과 대시보드가 고른다(`addons/radio/voice_server.py:20`).
   - 지금 `voice_server.py` 는 방송국 핵심 `models`(StationConfig 등)를 import 한다(`:17~18`). radio RFC 3층이 이 import 를 끊는다. 그 뒤 자식은 핵심 없이 돈다.
   - 판정하거나 상태를 가진 것은 모두 OCaml 로 간다.
2. 상태가 있는 컨테이너 넷은 host_process 로 옮기고, 새 설치 ID 의 빈 상태에서 시작한다. 코드는 새 설치 ID 까지만 요구한다(`lib/lane_addon/lane_addon_runtime.ml:4045~4054`). 빈 상태는 그 위에 정한 것이다. 옛 볼륨을 새 상태 폴더로 옮기지 않는다(§5).
3. 8층 열 개는 운영에서 쓰는 것만 옮기고, 나머지는 지운다(§4).

이 결정들 뒤에도 남는 Python 은 둘이다.

- radio 의 음성 합성 자식(`say_live.py`, `voice_server.py`, `local_voice.py`, `weather_voice.py`).
- msx-observer Skill 의 `summarize.py`. Skill 이 `python3 summarize.py` 로 부르는 자료다(`addons/msx-observer/skills/msx-observation-rows/SKILL.md:22`). 워커가 아니라 Skill 이므로 §3 대로 남는다. 그 시험(`test_skill_resources.py`)은 8층에서 지우지 않고 남긴다.

## 8. 대가

- Python 61,598줄을 다시 쓴다. radio 가 그 가운데 40,806줄이다.
- 워커를 고치려면 masc 판이 나가야 한다. radio·music-studio 는 지금처럼 설치 스크립트로 따로 나간다.
- 컨테이너에서 나오는 열세 개는 네트워크·파일시스템·capability 격리와 자원 한도를 잃는다(§5).
- fusion-compute 를 쓰면 호스트 모델 호출을 native 워커에 잇는 층이 하나 더 든다(§4 8층).
- 7층을 넘길 때 두 Add-on 은 새 masc 가 뜰 때까지 멈춘다.
- 실행 파일 크기와 빌드 시간이 얼마나 느는지는 재지 않았다.
