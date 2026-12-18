---
rfc: "every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs"
title: "Add-on 워커는 모두 OCaml 로 돌고, Rocq 가 뽑은 함수를 직접 부른다"
status: Draft
created: 2026-12-18
updated: 2026-12-18
author: vincent + claude
supersedes: []
superseded_by: null
related: ["an-add-on-act-runs-at-most-once-and-its-ledger-records-what-the-worker-did", "server-carries-its-machine-addon-packages", "the-radio-station-core-runs-in-ocaml-on-a-rocq-proved-channel-state", "a-trpg-campaign-picks-a-ruleset-and-the-game-master-draws-each-scene"]
---

# RFC: Add-on 워커는 모두 OCaml 로 돌고, Rocq 가 뽑은 함수를 직접 부른다

## 0. 요약

- Python 으로 쓴 Add-on 워커 20개를 OCaml 로 옮긴다. Python 으로 남는 것은 radio 의 음성 합성 자식 하나다(§7).
- OCaml 워커는 Rocq 에서 뽑은 함수를 직접 부른다. Python 은 그 함수를 못 불러 규칙을 다시 쓴다.
- PR 하나가 Add-on 하나를 옮기고, 그 Python 코드와 시험을 같이 지운다. 두 벌 실행은 없다.
- 새 Gate·허용 목록·설정 키·상태·증명을 만들지 않는다. 있는 증명 셋을 부른다.

## 1. 지금

기준은 `origin/main` `e185dd0cb14` 다.

- 호스트는 워커를 MCP stdio 로만 부른다(`lib/lane_addon/lane_addon_native_worker.ml:199`). 언어는 모른다.
- OCaml 워커는 이미 셋 있다. MSX·DOS·브라우저다(`bin/dune:369`, `:376`, `:390`).
- DOS 워커는 `Mcp_protocol_eio.Server` 위에서 `lane_observe` 를 낸다(`lib/dos_worker/dos_addon_worker.ml:232`, `:362`).
- Python 워커 20개는 모두 `addons/protocol.py` 를 import 한다. MCP 틀과 행 도우미가 거기 있다.

| 묶음 (`.py`, `wc -l`) | 줄 |
|---|---|
| Add-on 20개 | 59,311 |
| 그 가운데 radio | 40,802 |
| 공용 `protocol` `records` `exact_worker` `fusion_*` | 2,283 |
| `addons/tests` 시험 89파일 | 72,238 |

Node 로 쓴 dos-world 와 브라우저 파일(`.js` `.mjs`)은 이 RFC 밖이다.

Python 이 뽑은 함수를 못 불러서 생긴 일이 둘 있다.

- TRPG 는 `rules.py` 에 규칙을 다시 썼고, 시험이 뽑은 함수와 견준다(`scripts/ci/tests/test_rocq_trpg_rules.py:1~6`).
- radio 는 `masc-radio-decide` 를 따로 띄워 한 줄씩 묻고, 답이 없으면 다시 띄운다(`addons/radio/clock_decider.py:1`, `:55`, `:62`).

## 2. 워커가 부르는 증명

| 묶음 | 워커가 부르는 것 | 기대는 정리 | Add-on |
|---|---|---|---|
| `lane_action` | act 답의 타입 `package_status`(`proofs/lane_action/LaneActionLaws.v:33`) | `a_confirmed_receipt_had_one_call_and_its_answer`(`:214`), `no_effect_means_no_call_or_the_package_said_so`(`:242`) | act 포트가 있는 7개 |
| `trpg_rules` | `modifier` `seated` `max_hp` `check` `dice_fit` `kept` `affected`(`proofs/trpg_rules/Extract.v`) | `success_never_falls`(`TrpgRulesLaws.v:280`), `a_scene_never_heals`(`:319`), `a_roll_stays_on_its_dice`(`:364`) | trpg-table |
| `radio_clock` | `clock` `timed_slot`(`lib/radio_clock_laws/radio_clock_laws.mli:95`, `:97`) | `timed_clip_only_when_due`(`RadioClockLaws.v:204`), `no_occurrence_airs_twice`(`:385`) | radio |

act 포트가 있는 7개는 webhook, shared-folders, camera, trpg-table, operator-lesson, operator-quiz, signal-triggers 다.

- `patchbay_addon_chain`·`patchbay_loop`·`patch_walk` 와 `lane_action` 의 `next`·`admission_of` 는 호스트만 부른다.
- 그 상태를 쓰는 쪽은 호스트 하나다. 워커가 같은 판정을 돌리면 쓰는 쪽이 둘이 된다.
- 워커는 그 정리의 전제를 지킨다. 예: 장부 RFC 의 A11 「워커를 한 번 부르면 요청은 한 번 나간다」.
- 호스트가 뽑은 함수를 부르는 일은 장부 RFC 3·4층이다. 둘 다 아직 병합되지 않았다.

| 정리가 맡는다 | 전제로 남는다 |
|---|---|
| act 답은 세 상태 가운데 하나다(타입) | 워커가 말한 상태가 실제로 한 일과 같다 |
| 룰셋 판정이 법칙을 지킨다 | 룰셋 파일을 레코드로 읽는 일 |
| 채널의 다음 할 일을 고른다 | DB·시각으로 채널 상태를 만드는 일 |
| — | 상태 파일 I/O, MCP 틀, HTTP, 음성 합성 |

## 3. 워커 모양

- 자리는 DOS 와 같다. 코드는 `lib/<id>_worker/`, 진입점은 `bin/` 이다. `addons/<id>/` 에는 manifest·Skill·README·브라우저 파일만 남는다.
- 실행 파일은 `masc-addon-worker` 하나이고, 첫 인자로 Add-on 을 고른다.
  - 릴리스 설치는 브라우저 워커를 동반 파일로 깐다(`scripts/install.sh:962`, `:1159`). 그 목록에 하나를 더한다.
  - Add-on 마다 실행 파일을 두면 동반 파일이 20개 는다.
- 패키지는 서버가 싣는다. DOS·MSX RFC 의 D1~D5 길이다. `Lane_addon_carried.id`(`lib/lane_addon/lane_addon_carried.ml:3`)에 생성자를 더하고, 그 Add-on 의 설치 스크립트는 지운다.
- MCP 는 `Mcp_protocol_eio.Server` 로 한다. 호스트 샘플링은 `request_sampling` 이다(설치된 `mcp_protocol` 의 `eio/server.mli:34`).
- 공용 라이브러리 `masc.addon_worker` 하나에 `protocol.py` 의 Source·row·coverage 를 옮긴다. `records.py` 의 덧붙이기 로그는 trpg-table 때 넣는다. 부르는 곳이 생길 때만 함수를 더한다.

뽑은 모듈 둘의 자리를 바꾼다.

- `lane_action_laws` 를 `lib/patchbay_addon_chain_laws/dune` 모양의 작은 라이브러리로 뺀다.
  - 지금은 큰 `masc` 라이브러리 안이다(`lib/lane_addon/` 에 `dune` 이 없다). 그대로면 워커가 서버 전체를 링크한다.
  - 장부 RFC §6 은 「고칠 `dune` 이 없다」며 이 자리를 골랐다. 부르는 쪽이 `masc` 하나일 때만 맞는 이유다.
  - 장부 RFC 4층과 같은 파일을 만지니 그 층과 순서를 맞춘다.
- `trpg_rules` 의 대상을 `proofs/trpg_rules` 에서 `lib/trpg_rules_laws` 로 옮긴다.
  - 루트 `dune` 은 `proofs` 를 빌드하지 않는다(`dune:28`). 대상은 `lib/…` 이거나 묶음 폴더다(`proofs/proof_inventory.py:134`).
  - TRPG RFC §4.4 는 부르는 쪽이 빌드 밖이라 `proofs` 에 두었다. 이제 부르는 쪽이 빌드 안에 있다.

## 4. 옮기는 순서

증명을 부르는 것을 먼저, 그 안에서는 작은 것을 먼저 옮긴다. 층 하나가 PR 하나다.

| 층 | Add-on | Python 줄 | 시험 줄 | 부르는 증명 | 같이 지우는 공용 |
|---|---|---|---|---|---|
| 0 | 토대(§3) | — | — | `lane_action` | — |
| 1 | webhook | 121 | 51 | `lane_action` | — |
| 2 | shared-folders | 193 | 47 | `lane_action` | — |
| 3 | camera | 453 | 546 | `lane_action` | — |
| 4 | trpg-table | 3,876 | 3,457 | `trpg_rules`, `lane_action` | 대조 시험, `table_driver.ml` |
| 5 | operator-lesson, operator-quiz | 4,016 | 3,853 | `lane_action` | `records.py` 1,033 |
| 6 | signal-triggers | 7,006 | 3,476 | `lane_action` | — |
| 7 | candle-appraiser, hitl-auto-judge | 136 | 356 | — | `exact_worker.py` 620 |
| 8 | 아래 열 개 | 2,708 | 5,116 | — | `fusion_*.py` 192 |
| 9 | radio | 40,802 | 55,336 | `radio_clock` | `protocol.py` 438 |

- 시험 줄은 그 층에서 지우는 `addons/tests` 파일의 합이다. 다 더하면 72,238 이다.
- 8층: vst-phrase, output-statistics, msx-observer, web-project, frame-progress, value-difference, music-studio, fusion-compute, fusion-results, fusion-report.
- 1층은 가장 작은 act 워커로 토대를 시험한다. webhook 의 act 는 늘 `failed_before_effect` 로 답한다(`addons/webhook/server.py:63~71`).
- 7층은 서버가 이미 싣는 Exact 패키지라 쓰는지 따지지 않고 옮긴다.
- 8층의 첫 일은 운영 설치 목록을 읽는 것이다. 쓰는 것은 옮기고, 쓰지 않는 것은 지운다. 그 목록은 8층을 시작할 때 읽는다.
- 9층은 radio RFC 의 층을 따른다. 그 RFC 가 Python 자식으로 남긴 것(그 RFC §5 의 표) 가운데 음성 합성만 남고, 판정하거나 상태를 가진 자식은 OCaml 로 옮긴다.

## 5. 넘기기와 되돌리기

넘기는 PR 이 병합되면 그 Add-on 의 Python 은 저장소에 없다. 둘을 고르는 플래그도 없다.

- 상태 파일 형식은 바꾸지 않는다. OCaml 워커는 Python 이 쓰던 형식을 자기 형식으로 읽는다.
- 그래서 옮길 데이터가 없고, 되돌린 Python 도 OCaml 이 쓴 상태를 읽는다.
- 형식은 넘긴 뒤 따로 바꾼다. 그 뒤로 되돌리면 빈 상태에서 시작한다.

host_process 에서 host_process 로(webhook, camera, signal-triggers, trpg-table, music-studio, output-statistics, radio):

- 설치 ID 와 패키지 `id` 가 같으면 상태 폴더도 같다(`lib/lane_addon/lane_addon_runtime.ml:390~398`).
- 넘기기: 그 masc 판을 깔고, 운영자가 선언의 `manifest_path` 를 `package = "<id>"` 로 바꾼다.
- 되돌리기: 선언을 옛 `manifest_path` 줄로 되돌린다. 호스트는 지금처럼 Python host_process 패키지를 받는다.
- 설치 스크립트는 digest 폴더에 쓰고 옛 폴더를 지우지 않는다(`scripts/install-trpg-table.py:202`, `scripts/install-radio.py:5~6`).
- 설치 스크립트가 없는 Add-on 의 선언이 어디를 가리키는지는 확인 못 함. 저장소 안이면 옛 커밋이 있어야 되돌린다.

container 에서 host_process 로(나머지 열세 개):

- 서버는 상태가 있는 설치의 실행기 전환만 거절한다(`lib/lane_addon/lane_addon_runtime.ml:4045~4054`). 상태가 없으면 같은 설치 ID 로 바꾼다.
- 상태가 있는 넷(candle-appraiser, hitl-auto-judge, operator-lesson, operator-quiz)은 새 설치 ID 의 빈 상태에서 시작한다(`docs/guides/lane-addon-toml.md:127`, `:151`). 옛 볼륨은 둔다.
- 넘기기: 운영자가 옛 선언을 지우고, 새 `id` 와 `package = "<id>"`, `operator_authority = true` 를 적은 선언을 쓴다.
- host_process 는 운영자 설정의 선언에서만 뜬다(같은 문서 `:87~88`, `:129`). Keeper 가 저장한 선언은 넘긴 뒤 거절된다.
- 컨테이너의 CPU·메모리·프로세스 한도는 없어진다(`lib/lane_addon/lane_addon_manifest.ml:479`). `Dockerfile` 은 같은 PR 에서 지운다.
- 되돌리기: 새 선언을 지우고 옛 선언(옛 설치 ID, 옛 이미지)을 되살린다. 넘긴 뒤 쌓인 상태는 따라가지 않는다.

## 6. 시험

- 그 Add-on 의 Python 시험은 그 PR 에서 같이 지운다.
- 지우기 전에 한 번 견준다. 워커를 프로세스로 띄우는 시험은 명령만 OCaml 실행 파일로 바꿔 돌리고, 결과를 PR 본문에 적는다.
- 내부 모듈을 import 하는 시험은 이렇게 못 돌린다. 그 동작이 같다는 확인은 없다.
- OCaml 시험은 남는 동작 가운데 P0~P2 에만 쓴다. 예: 끝이 끊긴 마지막 줄은 다음 쓰기가 잘라 낸다(`addons/records.py:9~14`).
- act 답이 세 상태 가운데 하나라는 것은 타입이 맡으니 시험을 쓰지 않는다.
- `scripts/ci/addon-tests-each-file.sh` 와 `stdio_fixture.py` 는 9층에서 지운다. 브라우저 시험 다섯(`.cjs` `.mjs`)은 남는다.

## 7. 정한 것

2026-12-18 에 정했다.

1. radio 의 음성 합성은 Python 자식으로 남는다.
   - `supertonic` TTS 와 `numpy` 를 쓴다(`addons/radio/say_live.py:11~12`, `addons/radio/voice_server.py:237`).
   - 이 자식은 받은 글을 소리로 바꾸는 I/O 일 뿐이고, 판정을 하지 않는다. 모델과 목소리는 방송국과 대시보드가 고른다(`addons/radio/voice_server.py:20`).
   - 판정하거나 상태를 가진 것은 모두 OCaml 로 간다.
2. 상태가 있는 컨테이너 넷은 host_process 로 옮기고, 새 설치 ID 의 빈 상태에서 시작한다(`lib/lane_addon/lane_addon_runtime.ml:4045~4054`, §5).
3. 8층 열 개는 운영에서 쓰는 것만 옮기고, 나머지는 지운다(§4).

## 8. 대가

- Python 61,594줄을 다시 쓴다. radio 가 그 가운데 40,802줄이다.
- 워커를 고치려면 masc 판이 나가야 한다. 지금 radio·trpg-table 은 설치 스크립트로 따로 나간다.
- 실행 파일 크기와 빌드 시간이 얼마나 느는지는 재지 않았다.
