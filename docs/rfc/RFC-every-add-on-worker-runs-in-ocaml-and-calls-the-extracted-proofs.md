---
rfc: "every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs"
title: "Add-on 워커는 모두 OCaml 로 돌고, Rocq 가 뽑은 함수를 직접 부른다"
status: Draft
created: 2026-12-18
updated: 2026-12-24
author: vincent + claude
supersedes: []
superseded_by: null
related: ["an-add-on-act-runs-at-most-once-and-its-ledger-records-what-the-worker-did", "server-carries-its-machine-addon-packages", "the-radio-station-core-runs-in-ocaml-on-a-rocq-proved-channel-state", "a-trpg-campaign-picks-a-ruleset-and-the-game-master-draws-each-scene"]
---

# RFC: Add-on 워커는 모두 OCaml 로 돌고, Rocq 가 뽑은 함수를 직접 부른다

## 0. 요약

- 랙에서 도는 Add-on 의 판단은 Rocq 에서 뽑은 함수만 한다. 손으로 쓴 판단도, 대신할 구현도 두지 않는다(§2.1).
- Python 으로 쓴 Add-on 20개 가운데 9개를 OCaml 로 옮기고, 11개는 옮기지 않고 지운다(§7).
- Add-on 에 남는 Python 은 radio 의 음성 합성 여섯 파일과 그 시험 하나다(§7). `say_live` `weather_voice` `voice_server` `voice_meari` `voice_voxtream` 과 `local_voice` 의 서버 쪽이다.
- TRPG Add-on(`trpg-table`)과 radio 는 Rocq 에서 뽑은 함수를 직접 부른다. Python 은 그 함수를 못 불러 규칙을 다시 썼다.
- act 워커는 호스트와 같은 답 코덱을 쓴다. 답 문자열을 손으로 적는 곳이 없어진다.
- 층 하나가 PR 하나다. 그 층의 Python 코드와 시험을 같이 지운다. radio 만 radio RFC §6 의 층을 따르고, 그동안 두 벌이 있다.
- radio 는 OCaml 이 되기 전에 먼저 싣는다. masc 를 깔고 켜면 방송국도 그 판이 된다(§3.3).
- 운영자가 선언을 `package = "<id>"` 로 한 번 바꾸면 그 뒤로는 masc 를 깔 때마다 워커도 새 판이 된다(§5).
- 설치마다 다른 값은 선언의 `arguments` 에 적는다. 값 때문에 패키지를 복사하지 않는다(§3.1).
- 이미 OCaml 로 도는 워커도 판단은 손으로 썼다. 9~14층이 그 판단을 증명한 함수로 바꾼다(§4).
- 새 설정 키는 `arguments` 하나다. 허용 목록과 상태는 만들지 않는다.

## 1. 지금

기준은 `origin/main` `8bea364e54b` 다.

- 호스트는 워커를 MCP stdio 로만 부른다(`lib/lane_addon/lane_addon_native_worker.ml:199`). 언어는 모른다.
- OCaml 워커는 이미 셋 있다. MSX·DOS·브라우저다(`bin/dune:369`, `:376`, `:390`).
- DOS 워커는 `Mcp_protocol_eio.Server` 위에서 `lane_observe` 를 낸다(`lib/dos_worker/dos_addon_worker.ml:232`, `:362`).
- Python Add-on 20개는 모두 `addons/protocol.py` 를 import 한다. MCP 틀과 행 도우미가 거기 있다.

| 묶음 (`.py`, `wc -l`) | 줄 |
|---|---|
| Add-on 20개 | 59,315 |
| 그 가운데 옮기는 9개 | 55,552 |
| 그 가운데 radio | 40,806 |
| 공용 `protocol` `records` `exact_worker` `fusion_*` | 2,283 |
| `addons/tests` 시험 89파일 | 72,267 |

브라우저 파일(`.js` `.mjs`)은 옮기지 않는다. 그리기만 하고 판단하지 않는다(§2.1). 저장소 밖에서 만든 패키지는 이 RFC 밖이다. 호스트는 언어를 가리지 않는다.

dos-world 는 Node 로 쓴 워커가 직접 판단한다. 운영 설정에 선언이 없다. 지울지 옮길지는 정하지 않았다(§7).

Python 이 뽑은 함수를 못 불러서 생긴 일이 둘 있다.

- TRPG 는 `rules.py` 에 규칙을 다시 썼고, 시험이 뽑은 함수와 견준다(`scripts/ci/tests/test_rocq_trpg_rules.py:1~6`).
- radio 는 `masc-radio-decide` 를 따로 띄워 한 줄씩 묻고, 답이 없으면 다시 띄운다(`addons/radio/clock_decider.py:1`, `:55`, `:62`).

## 2. 워커가 쓰는 증명

| 묶음 | 워커가 쓰는 것 | 기대는 정리 | Add-on |
|---|---|---|---|
| `lane_action` | act 답의 타입 `package_status`(`proofs/lane_action/LaneActionLaws.v:33`)와 그 코덱 | `a_confirmed_receipt_had_one_call_and_its_answer`(`:214`), `no_effect_means_no_call_or_the_package_said_so`(`:242`) | act 포트가 있는 5개 |
| `trpg_rules` | `modifier` `seated` `max_hp` `check` `dice_fit` `kept` `affected` `kept_assumptions`(`proofs/trpg_rules/Extract.v`) | `success_never_falls`(`TrpgRulesLaws.v:280`), `a_scene_never_heals`(`:319`), `a_roll_stays_on_its_dice`(`:364`) | trpg-table |
| `radio_clock` | `clock` `timed_slot`(`lib/radio_clock_laws/radio_clock_laws.mli:95`, `:97`) | `timed_clip_only_when_due`(`RadioClockLaws.v:204`), `no_occurrence_airs_twice`(`:385`) | radio |

act 포트가 있는 5개는 webhook, camera, trpg-table, operator-quiz, signal-triggers 다.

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
| 채널의 다음 할 일을 고른다 | DB 를 읽고 시각을 재는 일. 그 사실로 채널 상태를 만드는 일은 radio RFC 3층부터 뽑은 함수가 맡는다 |
| — | 상태 파일 I/O, MCP 틀, HTTP, 음성 합성 |

### 2.1 판단은 뽑은 함수만 한다

2026-12-22 에 사용자가 정했다. 랙에서 도는 Add-on 은 Rocq 의 닫힌 구현만으로 동작한다.

닫힌 구현은 공리와 빈 증명 없이 끝난 묶음에서 뽑은 함수다. CI 는 묶음의 선언마다 `Closed under the global context` 를 확인하고, 커밋한 `.ml` 이 새로 뽑은 것과 같은지 본다(`proofs/README.md`).

우리가 답을 고르면 판단이다. 형식이나 바깥 세계가 답을 정해 두면 판단이 아니다.

| 판단이다 | 판단이 아니다 |
|---|---|
| 다음에 할 일을 고른다 | 파일·DB·HTTP 를 읽고 쓴다 |
| 요청을 받거나 거절한다 | JSON·TOML·시각을 형식대로 읽는다 |
| 같은 것인지, 끝났는지 정한다 | MCP 메시지를 주고받는다 |
| 무슨 일이 일어났다고 답할지 정한다 | 화면을 그린다 |
| 곡 제목의 「(MR)」을 반주로 본다 | 에뮬레이터와 음성 모델을 돌린다 |

규칙은 넷이다.

1. **판단은 뽑은 함수만 한다.** 손으로 쓴 코드는 사실을 모아 넘기고, 받은 답대로 움직인다.
2. **대신할 구현을 두지 않는다.** 같은 판단을 다른 파일이나 다른 언어에 다시 쓰지 않는다. radio 처럼 판단하는 프로그램이 따로 돌면 답이 없을 수 있다. 그때는 아무것도 하지 않고 오류를 남긴다.
3. **잰 사실을 넘긴다.** 「때가 됐다」가 아니라 지금 시각과 정한 시각을 넘긴다. 이미 판단한 값을 넘기면 증명이 그 판단을 보지 못한다. DB·파일·설정 입력은 확인한 값, 확인한 부재, 읽기 실패를 구분한다. 읽기 실패를 빈 목록, 부재, 기본값으로 바꿔 넘기지 않는다. 입력을 읽지 못한 상태에서 할 일과 오류 응답도 뽑은 함수가 정한다.
4. **화면은 판단하지 않는다.** 버튼을 누를 수 있는지는 워커가 정해 보낸다.

정리는 사용자가 겪는 일로 적는다. 예: 「랙의 요청만으로는 카메라가 켜지지 않는다.」

손으로 쓴 코드에 판단이 남았는지는 CI 가 모른다. 그래서 §2.2 의 표로 센다. 리뷰에서 표에 없는 판단을 찾으면 줄을 더한다.

### 2.2 손으로 쓴 판단

2026-12-22 에 `origin/main` `d1847a04846` 을 읽고 적었다. 지금 뽑은 함수가 정하는 것은 radio 의 음원 고르기뿐이다.

| Add-on | 손으로 쓴 판단 | 증명할 것 | 층 |
|---|---|---|---|
| act 워커 모두 | 무슨 일이 일어났다고 답할지 | 보내거나 쓴 뒤에 실패하면 「모름」이다. 보낸 것도 쓴 것도 없을 때만 「아무 일 없음」이다 | 9 |
| camera | 카메라를 켜도 되는지, 누구의 말을 믿는지 | 랙의 요청만으로는 켜지지 않는다. 답이 끊긴 카메라를 「꺼짐」이라고 하지 않는다 | 10 |
| dos-machine | 자동 저장을 덮을지, 다시 켤 때 무엇을 이을지, 누가 누를 수 있는지 | 묻지 않고 마지막 저장을 덮지 않는다. 빼낸 게임은 돌아오지 않는다. 조종권을 쥔 사람의 키만 들어간다 | 11 |
| browser-ego | 어느 작업 공간을 여는지, 눌린 것을 놓았는지, 실패를 어떻게 말할지 | 운영자의 공간은 설치가 이름을 적었을 때만 연다. 누른 것마다 놓았다는 증거가 있어야 「놓음」이다 | 12 |
| operator-quiz | 채점, 이의, 다음에 읽을 기록 | 고른 답이 정답과 같으면 순서와 상관없이 맞다. 답은 모두 채점되거나, 기다리거나, 실패했다고 보인다 | 13 |
| msx-machine | 어느 저장을 고르고 지울지, 디스크를 바꾸기 전 백업, 키 묶음 | 이름을 대지 않으면 저장을 지우지 않는다. 키 묶음은 모두 들어가거나 하나도 안 들어간다 | 14 |
| trpg-table | 규칙과 캠페인 진행(증명한 함수의 사본), 차례, 라운드 닫기 | 「네 차례」가 보이면 선언을 받는다. 쓰러진 사람을 기다리지 않는다 | 4 |
| signal-triggers 의 브리지 | 예약한 분, 노크, 소리, MQTT 주제, 보낼 수 있는 주소, 받아들일 호출, 다시 알릴 변화 | 맞는 분마다 한 번만 울린다. 토큰은 다른 주소로 따라가지 않는다. 토큰이 맞아야 들어온다. masc 가 못 받은 변화는 다음에 볼 때 다시 알린다 | 6 |
| candle-appraiser | 같은 요청에 다시 답할지 | 요청 하나의 판정은 하나다 | 7 |
| music-studio | 누가 곡을 여는지, 편곡 요청의 상태 | 고르지 않은 구절은 저장하지 않는다 | 7 |
| radio | 상태 만들기, 곡과 음원 고르기, 제목 읽기, 대본과 대기열 | radio RFC 가 정한다 | 8 |

- webhook, signal-triggers 의 랙 워커, vst-phrase 는 판단하지 않는다.
- signal-triggers 의 브리지는 masc 밖에서 돈다. 6층에서 `masc-addon-worker` 의 하위 명령이 되므로 같은 규칙을 따른다.
- 증명을 새로 쓰는 층은 판단을 하나씩 PR 본문에 적는다. 위 표는 묶음의 이름표다.

## 3. 워커 모양

- 자리는 DOS 와 같다. 코드는 `lib/<id>_worker/`, 진입점은 `bin/` 이다. `addons/<id>/` 에는 manifest·Skill·README·브라우저 파일만 남는다.
- 실행 파일은 `masc-addon-worker` 하나이고, 첫 인자로 Add-on 을 고른다.
  - 릴리스 설치는 브라우저 워커를 동반 파일로 깐다(`scripts/install.sh:962`, `:1159`). 그 목록에 하나를 더한다.
  - Add-on 마다 실행 파일을 두면 동반 파일이 9개 는다.
- 패키지는 서버가 싣는다. DOS·MSX RFC 의 D1~D5 길이다. `Lane_addon_carried.id`(`lib/lane_addon/lane_addon_carried.ml:3`)에 생성자를 더한다.
  - 릴리스 설치는 지금 host 패키지를 깔지 않는다. `scripts/install.sh:1758` 은 `carried-addon-setup --declared` 만 부르고, `--host-packages` 가 없으면 host 패키지를 건너뛴다(`lib/carried_addon_setup.ml:121~124`).
  - 2층부터 `masc-addon-worker` 로 도는 host 패키지는 `--host-packages` 없이 깐다. 어느 패키지인지는 `Lane_addon_carried.needs_host_packages` 의 match 가 정한다.
  - 이 워커는 모든 설치가 masc 와 한 빌드에서 masc 옆에 둔다. `install-local-build.sh` 는 `--no-browser-addon` 이어도 깐다. 그래서 새 패키지가 옛 워커를 만나지 않는다.
  - 설치가 플래그를 주는 길은 쓰지 않는다. 플래그는 어느 워커를 깔았는지 말하지 못한다. 그 설치가 깔지 않은 DOS·MSX 워커 옆에도 새 패키지를 쓰게 되는데, 머신 Add-on RFC 3.4 가 막는 일이다.
- 실린 패키지는 서버 빌드의 파일과 바이트까지 같아야 한다(`docs/guides/lane-addon-toml.md:59`, `:74~75`). 설치마다 다른 실행 인자는 선언이 준다(§3.1). music-studio 는 7층부터 실렸고, radio 는 Python 워커인 채로 먼저 싣는다(§3.3).
  - radio 의 설치 스크립트는 명령에 설치별 인자 20여 개(경로, 포트, 키 파일, `--voice-python` 등)를 붙인다(`scripts/install-radio.py:640~708`).
  - 이 인자는 선언의 `arguments` 로 옮긴다. manifest 를 고쳐 쓰는 일은 없어진다.
  - music-studio 의 선언은 `--project-root` 하나만 준다. Node 와 음악 프로그램은 워커가 `PATH` 에서 찾는다.
  - 나머지 Add-on 의 설치 스크립트(`scripts/install-trpg-table.py` 등)는 명령을 바꾸지 않으므로 그 층에서 지운다.
- MCP 는 `Mcp_protocol_eio.Server` 로 한다.
- 옮기는 9개는 호스트 모델을 부르지 않는다. 그 manifest 에 `model_access` 가 없다. host_process 와 `model_access = "host_sampling"` 을 함께 쓰면 시작을 거절하는데(`lib/lane_addon/lane_addon_runtime.ml:2131~2133`), 그렇게 쓰던 fusion-compute 는 1층에서 지운다.
- 공용 라이브러리 `masc.addon_worker` 하나에 `protocol.py` 의 Source·row·coverage 를 옮긴다. `records.py` 의 덧붙이기 로그는 operator-quiz 때 넣는다. 부르는 곳이 생길 때만 함수를 더한다.

뽑은 모듈 둘의 자리를 바꾼다.

- `lane_action_laws` 를 `lib/patchbay_addon_chain_laws/dune` 모양의 작은 라이브러리로 뺀다. act 답 코덱은 그 옆 `masc.lane_action_wire` 에 둔다. 뽑은 파일만 든 라이브러리와 손으로 쓴 wire 를 나누는 `radio_clock_laws`·`radio_clock_wire` 와 같은 모양이다.
  - 지금은 큰 `masc` 라이브러리 안이다(`lib/lane_addon/` 에 `dune` 이 없다). 그대로면 워커가 서버 전체를 링크한다.
  - 장부 RFC §6 은 「고칠 `dune` 이 없다」며 이 자리를 골랐다. 부르는 쪽이 `masc` 하나일 때만 맞는 이유다.
  - 장부 RFC 4층과 같은 파일을 만지니 그 층과 순서를 맞춘다.
- `trpg_rules` 의 대상을 `proofs/trpg_rules` 에서 `lib/trpg_rules_laws` 로 옮긴다. `trpg_campaigns` 도 `lib/trpg_campaigns_laws` 로 옮긴다.
  - 루트 `dune` 은 `proofs` 를 빌드하지 않는다(`dune:28`). 대상은 `lib/…` 이거나 묶음 폴더다(`proofs/proof_inventory.py:134`).
  - TRPG RFC §4.4 의 첫 이유는 「`lib/` 에 두면 TRPG 를 아는 코드가 코어에 생긴다」다. `lib/trpg_rules_laws` 는 `masc` 가 링크하지 않는 자기 라이브러리이고, 부르는 쪽은 워커 하나다. 그래서 코어에는 TRPG 를 아는 코드가 생기지 않는다.

바깥 작성자를 위한 안내(`docs/guides/lane-addon-first.md:261`, `skills/lane-addon-author/references/package-recipe.md:3`, `:69`, `:206`)는 `protocol.py` 를 복사하라고 한다. 8층에서 이 안내를 MCP 약속을 적는 글로 고친다.

### 3.1 설치마다 다른 값은 선언이 준다

2026-12-24 의 운영 설치 16개를 보니 다섯만 `package` 로 떴다. 여섯은 masc 에 들었거나 들 Add-on 인데 복사한 폴더에서 떴다.

- 복사한 폴더는 masc 를 새로 깔아도 그대로다. 그래서 넘기는 PR 을 병합하고 masc 를 깔아도 운영은 옛 워커로 돌았다.
- 복사가 필요했던 까닭은 값을 적을 자리가 manifest 의 `command` 뿐이었기 때문이다. camera 의 안내도 포트를 바꾸려면 사본을 만들라고 했다.

그래서 선언에 `arguments` 를 둔다.

- 문자열의 배열이다. 서버는 패키지의 `command` 뒤에 붙이고, 합친 명령을 manifest 의 `command` 와 같은 검사로 읽는다.
- 값의 뜻은 워커의 인자 파서가 안다. 서버는 옵션 이름을 모른다. 옵션마다 설정 키나 스키마를 만들지 않는다.
- 권한은 늘지 않는다. host_process 는 지금도 `operator_authority = true` 인 선언에서만 뜨고, 그 선언은 이미 `manifest_path` 로 어떤 명령이든 띄울 수 있다.
- 비밀값은 적지 않는다. 지금처럼 키 파일의 경로를 적는다.
- 판마다 바뀌는 경로도 적지 않는다. 적어 두면 그 값이 옛 판에 묶인다. music-studio 의 음악 프로그램은 판마다 다른 폴더에 있으므로, 워커가 `PATH` 의 `masc-alphatex` 가 가리키는 폴더를 물을 때마다 찾는다. 화면과 명령이 패키지에 담기면(§3.2) 찾을 것도 없어진다.

복사본을 옮기는 순서다.

| 설치 | 옮기는 때 |
|---|---|
| camera | `arguments` 를 아는 masc 를 깐 뒤 |
| vst-phrase | 7층의 패키지를 실은 masc 를 깐 뒤 |
| candle-appraiser | 진행 중인 지급이 없을 때. 새 설치 ID 가 필요하다(§5) |
| music-studio | 7층의 패키지를 실은 masc 를 깐 뒤 |
| radio | 8-2층의 패키지를 실은 masc 를 깐 뒤(§3.3) |

15층에서 복사하는 길을 닫는다(§4). 실린 패키지와 `id` 가 같은 패키지를 `manifest_path` 로 적은 선언은 읽을 때 거절하고, 고칠 줄을 알려 준다. DOS·MSX 는 컨테이너 manifest 가 실린 것과 `id` 가 같으므로, 그 층이 둘을 어떻게 할지 먼저 정한다.

`RFC-an-installed-radio-station-follows-the-masc-install` 의 `install-radio.py upgrade` 는 만들지 않는다. 컨트롤러는 여기서 정한 대로 masc 를 따라간다. masc 밖에서 도는 방송국 서비스와 공개 수신기가 안전한 순간에 스스로 갈아타는 부분은 그 RFC 에 남는다. 그 둘이 무엇을 보고 새 판인지 알지는 그 RFC 와 공개 수신기 RFC 가 정한다.

### 3.2 Studio 의 화면과 명령도 패키지에 담는다

워커만 실으면 Studio 는 둘로 나뉜 채다. 워커는 masc 와 함께 오는데, 화면과 명령은 `scripts/install-alphatex.sh` 가 따로 까는 폴더에서 온다.

- 로컬 설치는 masc 를 깐 뒤 이 폴더도 새로 깐다(`scripts/install-local-build.sh`). 이쪽만 실패하면 경고를 내고 끝나서, 서버는 새 판이고 Studio 는 옛 판으로 돈다.
- 서버는 두 판이 다르면 화면에 알린다(#57537). 다른 판으로 도는 것을 막지는 않는다.
- 릴리스로 설치한 masc 에는 Studio 가 없다. `scripts/install.sh` 는 이 폴더를 깔지 않는다.

그래서 화면과 명령을 `music-studio` 패키지에 담는다.

| 파일 | 부르는 곳 | 크기 |
|---|---|---|
| `studio.mjs`, `studio.css` | 브라우저 | 207 KB |
| `studio-command.mjs`, `studio-action.mjs` 와 둘이 나눠 쓰는 조각 | 서버와 워커가 띄우는 Node | 1.6 MB. 그 가운데 1.2 MB 는 악보 파일을 열 때만 읽는다 |

만들기:

- esbuild 로 묶는다. 묶은 파일은 `node_modules` 를 찾지 않는다. Node 는 지금처럼 `PATH` 에 있어야 한다.
- 묶은 파일은 커밋하지 않는다. `addons/music-studio/studio/` 에 만들고 `.gitignore` 에 적는다.
- dune 은 있는 파일을 싣기만 하고 Node 를 부르지 않는다.
- 그래서 dune 보다 먼저 만든다. 릴리스에서는 대시보드를 만드는 job 이 같이 만들고, 서버를 빌드하는 job 이 빌드 전에 내려받는다. 로컬 설치도 dune 앞에서 만든다.
- 이 파일 없이 빌드한 masc 에는 Studio 가 없다. 화면이 그렇게 말한다. 따로 깐 폴더를 대신 쓰지 않는다.

쓰기:

- 서버는 깔린 패키지 폴더에서 화면을 주고 명령을 띄운다. 폴더는 `Lane_addon_carried` 가 찾고, 서버 빌드의 파일과 같은지도 이미 거기서 본다.
- 워커는 자기 패키지 폴더에서 뜬다(`lib/lane_addon/lane_addon_runtime.ml` 의 `~cwd`). 그 안의 `studio-action.mjs` 를 부른다.

지우는 것:

- 두 판을 비교하던 것: `music_companion_expected` 규칙(`lib/server/dune`), 응답의 `companion_revision`, 대시보드의 알림.

그대로 두는 것:

- `masc-alphatex` 는 남는다. 터미널의 악보와 재생, 녹음, VST, Keeper 의 WAV 가 쓴다. Swift 프로그램과 Python 환경을 그 컴퓨터에서 만들므로 패키지에 담지 않는다.
- 서버의 Studio 전용 경로(`lib/server/server_routes_http_routes_music.ml`)도 남는다. Add-on 이 자기 화면을 가져오는 길이 생겨야 없앨 수 있고, 그 길은 이 RFC 가 정하지 않는다.

먼저 고칠 것이 하나 있다. `tools/alphatex/engine.mjs` 는 악보를 읽는 코드와 그리는 코드를 함께 둔다. 읽기만 해도 그리기에 쓰는 글꼴을 `node_modules` 에서 찾는다. 그래서 그냥 묶으면 Guitar Pro 악보를 못 연다. 읽는 코드를 따로 뺀다.

2026-12-24 에 재 봤다. `studio-command.mjs` 를 부르는 시험 파일 12개(시험 118개)를 묶은 파일로 돌렸다. 그냥 묶으면 넷이 실패했고, 읽는 코드를 빼고 묶으면 모두 통과했다. 명령을 프로세스로 띄우는 시험은 원래 파일로 돌았다. `studio-action.mjs` 는 묶이는 것과 크기만 봤다.

### 3.3 radio 는 OCaml 이 되기 전에 싣는다

전에는 핵심이 OCaml 이 된 뒤에 싣기로 했다. 2026-12-24 에 사용자가 순서를 바꿨다. 핵심을 옮기는 일은 4만 줄이고, 그동안 라디오만 masc 를 따로 따라가야 하기 때문이다.

운영에서 도는 패키지와 저장소의 `addons/radio/` 를 비교했다. 다른 것은 셋뿐이다.

| 다른 것 | 지금 | 실은 뒤 |
|---|---|---|
| 실행 옵션(경로, 포트, 키 파일) | 설치 스크립트가 manifest 의 `command` 를 고쳐 쓴다 | 선언의 `arguments`(§3.1) |
| 진행자마다 있는 출력(`mic-<이름>` 등 26개) | 설치 스크립트가 manifest 에 `[world.outputs.*]` 를 더한다 | 선언의 `[[webhooks]]` 에 이미 적힌 `output_id` |
| 판단 프로그램 둘(`masc-radio-decide`, `masc-radio-recording`) | 사람이 지어서 설치 스크립트에 경로를 준다 | `masc-addon-worker` 의 하위 명령 |

**출력.** radio 의 진행자별 출력은 웹훅으로만 채워진다. 선언은 그 웹훅을 이미 모두 적고 있다. manifest 에 같은 이름을 다시 적는 것은 서버가 패키지에 없는 출력을 거절하기 때문이다(`lib/lane_webhook_config.ml:149`).

- manifest 에 `[world.webhooks]` 의 `outputs = "declared"` 를 둔다. 그 패키지의 선언은 패키지에 없는 출력 이름으로 들어오는 웹훅을 적을 수 있다. 그 이름은 그 설치의 출력이 된다.
- 지금은 `webhook` 과 `signal-triggers` 의 이름이 코드에 적혀 있다(`Lane_webhook_config.is_dynamic_port_package`). 둘의 manifest 에도 같은 줄을 적고 그 목록을 지운다.
- 관측이 채우는 출력은 그대로다. radio 의 `air` 는 관측이 채우고 `mic-<이름>` 은 요청이 채운다. 서버는 이미 웹훅의 출력을 관측에서 뺀다(`Lane_addon_runtime.observed_outputs`).
- 워커는 어느 출력이 이어졌는지 알아야 한다. 지금은 자기 `lane.toml` 을 읽는다. `command` 에 `{webhook_outputs}` 자리를 두고, 서버가 선언의 이름을 쉼표로 이어 넣는다. `{state_dir}` 와 같은 방식이다. 이름이 바뀌면 명령이 바뀌므로 워커를 새로 띄운다. 지금도 그렇다.

**워커.** `command` 는 `masc-addon-worker radio` 로 시작한다. 이 하위 명령은 `--python` 이 가리키는 Python 으로 패키지의 `worker.py` 를 띄운다. 핵심이 OCaml 이 되면 이 자리에서 OCaml 핵심이 돈다. 선언에서는 `--python` 만 뺀다.

- `--python` 은 꼭 적는다. 없으면 시작하지 않고, `aiohttp` 가 든 Python 의 경로를 적으라고 알려 준다. 핵심에 꼭 필요한 바깥 라이브러리는 `aiohttp` 뿐이다. `cryptography` 가 없으면 청취자에게 말을 미리 보내는 일(`voice_buffer.py`)만 꺼진다.
- 판단은 전과 같이 뽑은 함수가 한다. 하위 명령 `radio-decide` 와 `radio-recording` 은 지금의 두 프로그램과 같은 코드다. 워커와 한 파일이므로 판이 어긋날 수 없다. 실행 파일 둘은 없앤다.

**설치.** `scripts/install-radio.py` 는 선언과 패치만 쓴다. 패키지를 만들고, 옮기고, 옛 판을 치우는 코드와 그 시험은 지운다. 시계를 누가 맡는지 확인하는 `_keep_clock_owner` 도 지운다(§4 8층).

**갈아타는 때.** 방송 시계는 masc 가 띄우는 워커 안에서 돈다. masc 를 새로 깔면 어차피 다시 켜야 하고, 그때 새 워커가 뜬다. 갈아타려고 방송을 한 번 더 끊지 않는다. `--station-socket` 으로 방송국을 따로 띄우는 설치는 그 방송국을 사람이 다시 띄운다.

대가는 둘이다.

- 라디오만 고칠 때도 masc 판이 나가야 한다. 되돌릴 때도 이전 masc 를 깐다.
- masc 에 라디오의 Python 파일이 들어간다. 라디오를 쓰지 않는 설치도 그만큼 커진다. 지금 파일은 2.6 MB 다(문서를 뺀 `addons/radio/`, 2026-12-24).

## 4. 옮기는 순서

0층은 act 답 코덱을 놓는다. 1층은 안 쓰는 9개를 지우고 공용 라이브러리를 들인다. 2층부터 작은 act 워커를 옮긴다. 층 하나가 PR 하나다. §3 의 조각은 부르는 곳이 처음 생기는 층에서 들어온다.

- 0층: `lane_action_laws` 작은 라이브러리와 act 답 코덱. 호스트가 그날부터 코덱으로 워커 답을 읽는다.
- 1층: `masc.addon_worker`. 첫 사용자는 Docker 검사의 시험 전용 워커다.
- 2층: `masc-addon-worker` 실행 파일과 릴리스 동반 파일. 이 워커로 도는 host 패키지는 `--host-packages` 없이 깐다. 첫 사용자는 webhook 이다.
- 4층: `trpg_rules` 를 `lib/trpg_rules_laws` 로 옮긴다.

| 층 | 하는 일 | Python 줄 | 시험 줄 | 쓰는 증명 | 같이 지우는 것 |
|---|---|---|---|---|---|
| 0 | `lane_action` 라이브러리와 코덱 | — | — | `lane_action` 코덱 | — |
| 1 | 9개 지우기 | 2,057 | 4,103 | — | `fusion_*.py` 192 |
| 2 | webhook | 121 | 51 | `lane_action` 코덱 | shared-folders 193·47 |
| 3 | camera | 453 | 546 | `lane_action` 코덱 | — |
| 4 | trpg-table | 3,876 | 3,457 | `trpg_rules`, `lane_action` 코덱 | 대조 시험, `table_driver.ml`, 설치 스크립트 |
| 5 | operator-quiz | 2,503 | 3,051 | `lane_action` 코덱 | `records.py` 1,033, operator-lesson 1,513·802 |
| 6 | signal-triggers | 7,006 | 3,476 | `lane_action` 코덱 | — |
| 7 | candle-appraiser, vst-phrase, music-studio | 787 | 1,369 | — | `exact_worker.py` 620, 실린 컨테이너 패키지 길 |
| 8 | radio | 40,806 | 55,225 | `radio_clock` | `protocol.py` 438 |

- 시험 줄은 그 층에서 지우는 `addons/tests` 파일의 합이다. 「같이 지우는 것」 칸의 시험은 그 칸에 따로 적었다.
  - 시험 줄 칸을 더하면 71,278 이다. 따로 적은 시험 849줄(shared-folders 47, operator-lesson 802)과 8층에 남는 시험 140줄을 더하면 §1 의 72,267 이다.
- act 답은 2~6층의 다섯 Add-on 이 코덱으로 낸다. 2층 webhook 이 처음이다. webhook 은 늘 `failed_before_effect` 로 답한다(`addons/webhook/server.py:63~71`). 3층 camera 가 `confirmed` 를 처음 낸다.
  - 옮기는 Add-on 가운데 act 에 `outcome_unknown` 으로 답하는 것은 없다. operator-quiz 는 호스트가 준 결과의 `outcome_unknown` 을 읽기만 한다(`addons/operator-quiz/quiz_flow.py:592`, `:735`).

- 4·6·7·8층은 Python 의 판단을 OCaml 로 옮겨 쓰지 않는다. 바로 묶음으로 쓰고 뽑는다.

9~14층은 이미 OCaml 로 도는 워커다. 언어는 그대로 두고 손으로 쓴 판단만 바꾼다. 0~8층을 기다리지 않는다.

15층은 실린 패키지의 사본을 가리키는 선언을 거절한다(§3.1). §3.1 의 표에 있는 설치를 모두 옮긴 뒤 마지막으로 한다.

| 층 | 묶음 | 같이 지우는 것 |
|---|---|---|
| 9 | `lane_action` 에 act 답을 고르는 함수를 더한다. 입력은 전송·쓰기의 미시작, 시작 뒤 결과 미확인, 결과 확인과 응답 수신 여부를 구분한다 | 워커마다 적은 상태 고르기 |
| 10 | camera 의 허락과 화면 상태 | `lib/camera_worker` 의 판단 |
| 11 | dos-machine 의 저장과 조종권 | `lib/dos_lane` `lib/dos_tools` 의 판단 |
| 12 | browser-ego 의 작업 공간, 눌린 입력, 실패의 뜻 | `lib/browser_ego_*` 의 판단 |
| 13 | operator-quiz 의 채점과 진행 | `lib/operator_quiz` 의 판단 |
| 14 | msx-machine 의 저장과 키 | `lib/msx_lane` `lib/msx_tools` 의 판단 |

- 9층이 먼저다. act 워커가 모두 쓰고, 지금 두 곳이 틀리게 답할 수 있다. 기록 한 줄을 쓴 뒤 디스크에 맞추는 일만 실패해도 「아무 일 없음」이라고 답한다(`lib/operator_quiz_worker/operator_quiz_worker_state.ml:123~136`, `addons/trpg-table/server.py:342~346`). 코드를 읽어 찾았고 재현하지는 않았다. 9층은 퀴즈와 TRPG 양쪽에서 기록 쓰기를 시작한 뒤 `fsync` 실패를 주입해 `outcome_unknown`을 반환하는 회귀 시험을 통과해야 한다. `failed_before_effect`는 어떠한 효과도 시작하지 않았음이 확인된 실패에만 쓴다. TRPG 4층이 먼저 착지하면 9층에서 이전된 경로에 이 계약과 시험을 적용한다. 9층이 먼저 착지하면 4층이 그 계약과 회귀 시험을 이어받는다.
- 그다음은 틀리면 되돌릴 수 없는 것부터다. 카메라가 켜지고, 마지막 저장이 덮이고, 끝난 클릭이 되풀이된다.
- 호스트와 DOS·MSX 가 함께 쓰는 판단은 묶음 하나로 쓴다. 조종권의 절반은 호스트에 있다(`lib/machine_addon_host.ml:11~34`).

### 1층: 9개 지우기

frame-progress, fusion-compute, fusion-report, fusion-results, hitl-auto-judge, msx-observer, output-statistics, value-difference, web-project.

지울 11개 가운데 둘은 뒤층에서 지운다. 지금 지우면 호스트 기능의 유일한 시험이 사라지거나, 곧 버릴 Python 을 고쳐야 한다.

- shared-folders 는 2층에서 지운다. 호스트 공유 폴더 연결의 끝단 시험(`test/test_lane_addon_native_runtime.ml` `storage_connection`)이 이 워커를 띄운다. 운영자 권한을 준 뒤 `copy` act 를 보내고, 워커가 호스트에 저장소 읽기·쓰기를 요청한다. `masc.addon_worker` 는 2층에서 act 를 받는다. 그때 이 시험의 워커를 `test/` 아래 OCaml 워커로 바꾸고 패키지를 지운다.
- operator-lesson 은 5층에서 지운다. operator-quiz 의 수업 따라가기(`lane.toml` 의 「Quiz after a lesson」 갈래, `quiz_flow.py` 의 `LESSON_PORT`, `addons/tests/test_operator_quiz_lesson.py`)가 이 패키지의 출력을 읽는다. 5층에서 quiz 를 옮길 때 이 갈래를 옮기지 않고, 수업 패키지와 안내서를 같이 지운다.

- Fusion 은 호스트가 Fusion 설정마다 Patchbay 템플릿으로 만든다(`lib/patchbay_templates.ml:338`). fusion Add-on 셋은 그 템플릿이 쓰지 않는 따로 된 패키지다. `lib/` 에서 셋을 부르는 곳이 없다.
- 이 이름을 부르는 저장소 안 자리(시험, `docs/examples/lane-addons/`, 안내서, 대시보드 목록, 사용자 설명서)는 같은 PR 에서 고친다. 자리는 `rg -l <id>` 로 찾는다.
- 호스트 기능의 시험이 이 패키지를 fixture 로 쓰던 곳은 시험 안의 작은 manifest 로 바꾼다. 출력 잇기(`docs/guides/lane-output-composition.md`) 안내서의 예제도 그렇게 바꾼다. 호스트의 출력 잇기 기능은 그대로다.
- hitl-auto-judge 는 서버가 싣는 패키지다. `Lane_addon_carried.id` 의 생성자와 `lib/embedded_carried_addons/dune` 의 규칙을 같이 지운다.
  - 밑줄 이름 `hitl_auto_judge`(`lib/runtime/lane_run_identity.ml:13`, `config/runtime.toml:681`)는 패키지가 아니다. 런타임 slot 으로 도는 호스트의 내장 exact lane 이다.
  - Add-on 은 그 lane 을 맡을 수 있던 다른 길이었다(`lib/runtime/runtime_exact_output_registry.mli:159~163`). 1층은 이 lane 을 남긴다. 패키지 이름을 부르는 자리(`bin/main_eio.ml:1962` 의 도움말 등)만 고친다.
- Docker 검사(`.github/workflows/linux-x64-probe.yml:632~647`, `bin/lane_fusion_container_probe.ml`)는 fusion-compute·fusion-report 를 실제 컨테이너 일감으로 쓴다. 이 일감을 `test/` 아래 시험 전용 OCaml 워커로 바꾼다.
  - 그 워커는 1층이 들이는 `masc.addon_worker` 의 MCP 틀과 Source·row·coverage 를 모두 쓴다. 지금 두 일감이 `protocol.py` 에서 쓰는 것과 같다(`addons/fusion-compute/server.py:16`, `addons/fusion-report/server.py:192`, `:450`). 검사는 그 행과 coverage 를 읽는다(`bin/lane_fusion_container_probe.ml:321`).
  - 그 워커는 호스트 모델 호출을 한 번 한다(`addons/fusion-compute/server.py:251`). 이 호출 코드는 `test/` 의 워커 안에 둔다. 옮기는 9개는 호스트 모델을 부르지 않는다(§3).
  - 그 워커는 act 를 받지 않는다. 그래서 0층의 코덱을 부르지 않고, 1층은 0층에 기대지 않는다.
- 검사가 이미지 안의 `protocol.py` 를 저장소 파일과 견주던 확인(`bin/lane_fusion_container_probe.ml:348~351`)은 일감과 함께 없어진다. 네트워크·읽기 전용 루트·capability 확인(`:340~346`)은 남는다.
- fusion-results 의 운영자 CLI `export_snapshot.py`(`addons/fusion-results/README.md:41`)도 같이 지운다.

### 6층: signal-triggers

- 워커는 `server.py` 122줄뿐이다. 나머지는 운영자가 masc 밖에서 돌리는 브리지다. `hub.py`(824)와 `bridge.py`(3,645)가 UDP·OSC·MQTT·MIDI 같은 22가지 신호를 서명한 webhook 으로 넘긴다(`addons/signal-triggers/lane.toml:82`).
- 브리지는 `masc-addon-worker signal-hub` 와 `signal-bridge` 하위 명령이 된다. Python 은 표준 라이브러리와 OS 명령만 썼다. OCaml 도 masc 가 이미 쓰는 것(`tls-eio`, `ca-certs`, `dune-project:135~139`) 밖의 의존을 들이지 않는다.
- 이 층은 PR 여럿으로 나눈다. 첫 PR 이 워커와 실린 패키지를 옮기고, 뒤 PR 들이 브리지를 옮긴다.
- 대시보드가 운영자에게 보여 주는 브리지 명령(`dashboard/src/workspaces/runtime/addon-webhooks.ts:751`, `:961`)은 Python 브리지를 지우는 마지막 PR 에서 바꾼다.
- 패키지 id 는 그대로라 `lib/lane_webhook_config.ml:42` 는 바뀌지 않는다.
- Patchbay 서랍과 트리거 마법사는 새 모듈을 `package = "signal-triggers"` 로 적는다. webhook 원본은 `package = "webhook"` 이다. 서버가 싣는 패키지라 복사한 `manifest_path` 를 찾지 않는다.

### 7층: 실린 컨테이너 패키지와 나머지 둘

candle-appraiser 는 서버가 싣는 컨테이너 패키지다(`lib/lane_addon/lane_addon_carried.ml:3`).

- `package = "candle-appraiser"` 선언은 그 서버 빌드의 파일로 풀린다(`docs/guides/lane-addon-toml.md:55~59`). 새 masc 를 까는 순간 옛 선언이 새 host 패키지를 가리키고, 둘 가운데 하나로 거절된다.
  - 선언에 `operator_authority` 가 없다(`lib/lane_addon/lane_addon_runtime.ml:4183`).
  - 같은 설치 ID 에 상태가 있다(`:4054`, "Persistent state belongs to a different runtime").
- 그래서 이렇게 선언한 설치는 이 순서로 넘긴다. 옛 masc 를 멈춘다. 새 설치 ID 와 `operator_authority = true` 를 적은 새 선언을 쓴다. 새 masc 를 깔고 띄운다.
  - 옛 masc 가 새 선언으로 그 설치를 띄우면 상태가 컨테이너 실행기에 묶인다. 그러면 새 masc 가 같은 설치 ID 를 거절한다(`lib/lane_addon/lane_addon_runtime.ml:4045~4054`).
- 되돌리기는 옛 masc 판을 다시 까는 것이다. `manifest_path` 로 복사한 폴더를 가리키는 설치는 §5 를 따른다.
- vst-phrase 는 상태 없는 컨테이너, music-studio 는 host_process 다(§3).
- music-studio 는 둘로 나눠 옮긴다. 워커를 먼저 OCaml 로 바꾼다. 그 뒤 화면과 명령을 패키지에 담는다(§3.2). 둘째가 들어가기 전까지 워커는 따로 깐 폴더의 명령을 부른다.
- 이 층에서 지우는 것: 컨테이너로 싣던 길(`lib/embedded_carried_addons/dune:83~91` 의 `exact_worker.py`·`protocol.py` 의존), `carried-addon-setup` 의 Docker 이미지 길(`lib/carried_addon_setup.ml:43~113`). 이 층 뒤에는 실린 컨테이너 패키지가 없다.

### 8층: radio

세 층으로 나눈다. 앞의 둘은 radio RFC 의 층을 기다리지 않는다.

- 8-1층: manifest 의 `[world.webhooks]` 와 `{webhook_outputs}`(§3.3). `is_dynamic_port_package` 를 지운다.
- 8-2층: `radio`·`radio-decide`·`radio-recording` 하위 명령을 놓고 패키지를 싣는다. `install-radio.py` 는 선언과 패치만 쓴다. 이 판을 깔기 전에 선언을 `package = "radio"` 로 바꾼다. 15층보다 먼저 깔아도, 나중에 깔아도 된다. 다만 15층이 든 판에서는 선언을 바꾸기 전까지 라디오가 켜지지 않는다.
- 8-3층: 핵심을 OCaml 로 옮긴다. 아래는 이 층의 이야기다.

8-3층은 이 RFC 의 일반 절차(§5)를 따르지 않는다. radio RFC §6 의 0~6층과 그 되돌리기(§6.3)를 따른다.

- radio RFC 3~5층 동안은 Python 핵심과 OCaml 핵심이 둘 다 있다. 3층 실행기가 같은 시나리오를 두 워커에 넣어 비교하고, 5층의 되돌리기는 워커 명령을 되돌리는 것이다. 이 RFC 의 「두 벌 없음」은 radio 에 걸지 않는다.
- Python 핵심과 그 시험은 radio RFC 6층에서 지운다. 옮긴 자식 21개의 Python 파일과 시험도 같이 지운다. 이 RFC 의 8-3층은 그 6층과 같은 PR 이다.
- 시계를 누가 맡는지는 선언의 `arguments` 가 말한다. `--station-socket` 이 있으면 그 방송국이, 없으면 MASC 안의 워커가 맡는다.
  - 지금은 게시할 때마다 설치 스크립트가 명령을 새로 써서, 소켓을 빠뜨리면 시계가 말없이 옮겨 갈 수 있다. 그것을 막는 것이 `scripts/install-radio.py` 의 `_keep_clock_owner` 다. masc 를 새로 깔아도 선언은 그대로이므로 이 확인은 스크립트의 게시와 함께 없어진다.
  - 소켓을 적지 않은 워커는 시계 잠금을 잡지 못하면 끝난다. 다른 방송국이 잠금을 쥐고 있고 `arguments` 에 `--station-socket` 을 적으면 된다고 이유에 적는다.
- 서비스 관리자가 따로 띄우는 `public_receiver.py` 와 `station_service.py`(`docs/rfc/RFC-an-installed-radio-station-follows-the-masc-install.md:146`, `:221~224`)도 radio RFC 5층의 전환 때 OCaml 명령으로 바꾼다. 바꾸지 않으면 옛 Python 프로세스가 계속 돈다. 어느 폴더의 프로그램을 띄우고 새 판을 무엇으로 아는지는 이 층에서 정한다.
- radio RFC §5 의 Python 자식 27개 가운데 음성 합성 여섯 파일만 Python 으로 남는다. 나머지 21개는 OCaml 로 옮긴다. 파일마다의 행선지는 아래 표에 있다.
- `addons/tests/keeper_fork_station.py` 는 `test/test_keeper_fork_timeline.ml:336` 의 짝으로 방송국 역할을 한다. 이 층에서 같은 일을 OCaml 시험 도우미가 맡고, `docs/guides/KEEPER-FORKS.md` 의 실행 절차를 고친다.
- `stdio_fixture.py` 는 이 층에서 지운다. `scripts/ci/addon-tests-each-file.sh` 는 남는 시험 하나를 돌리므로 둔다. 브라우저 시험 다섯(`.cjs` `.mjs`)도 남는다.
- 바깥 작성자 안내(§3 끝)를 이 층에서 고친다. 그 뒤 저장소에는 `protocol.py` 가 없다.

#### radio 자식 27개의 행선지

radio RFC §5 는 자식 27개를 네 묶음으로 나눈다. 가르는 기준은 Python 전용 음성 모델 라이브러리를 쓰는가다. 이 절의 `.py` 경로는 `addons/radio/` 아래다.

| radio RFC §5 묶음 | Python 으로 남는다 | OCaml 로 옮긴다 |
|---|---|---|
| 목소리와 소리 처리 10 | `say_live` `voice_server` `voice_meari` `voice_voxtream` `local_voice`(서버 쪽) | `voice` `spot_mix` `voice_desk` `voice_config` `spotify_bridge` |
| 바깥에서 가져오기 9 | `weather_voice` | `news_wire` `weather_desk` `weather_kma` `weather_points` `weather_audio` `traffic` `search` `report_excerpt` |
| 보관함 5 | — | `hub` `media_vault` `stage` `human_bridge` `external_intake` |
| 하루 정리 3 | — | `daily_studio` `daily_page` `daily_view` |
| 합 27 | 6 | 21 |

남는 여섯은 음성 모델을 돌린다.

- `say_live`·`weather_voice` 는 Supertonic 과 `numpy` 로 글을 소리로 바꾼다(`say_live.py:11~12`, `weather_voice.py:15~16`). 워커가 설치한 음성 환경(`voice_python`)으로 띄운다(`voice.py:781`, `weather_audio.py:72`).
- `voice_server` 는 로컬 음성 모델을 띄워 둔다(`voice_server.py:134`, `:188`, `:237`). `voice_meari`·`voice_voxtream` 은 `voice_server` 만 import 한다(`:248`, `:251`).
- `voice_meari` 는 `onnxruntime` 을, `voice_voxtream` 은 `torch` 를 쓴다(`voice_meari.py:21`, `voice_voxtream.py:8`).
- `local_voice` 는 서버 쪽 함수(`reserve_model` `listener` `serve`)만 남는다. `voice_server` 가 이 함수로 소켓을 연다(`voice_server.py:16`).

옮기는 21개는 음성 모델을 돌리지 않는다.

- 바깥 라이브러리는 `aiohttp` 하나만 쓴다(`voice.py:158`, `news_wire.py:171`, `traffic.py:111`, `weather_kma.py:220`). 나머지는 표준 라이브러리와 바깥 명령(`ffmpeg`, `yt-dlp`, `say`, `masc voice-render`)이다.
- HTTP·WebSocket·SQLite·XML·HTML·zip·HMAC 은 masc 가 이미 쓰는 라이브러리가 맡는다(`dune-project:124`, `:146`, `:173`, `:181`, `:195`, `:198~199`).
- 판정하거나 상태를 가진 것도 있다. `voice` 는 합성 길을 고르고 ElevenLabs 의 쉬는 시간을 기억한다(`voice.py:426~427`, `:622`). `voice_config` 는 운영자 TOML 을 고친다(`voice_config.py:1`). 보관함 다섯은 `broadcast.sqlite3` 에 쓴다(`hub.py:1~6`). `search` 는 라디오 DB 의 곡 목록을 쓴다(`search.py:4~6`).
- 판정도 상태도 없는 `weather_points`(관측소 표)와 `daily_view`(HTML 틀)도 음성 합성이 아니므로 옮긴다.
- 음성 모델을 쓰지 않는 합성 길도 옮긴다. `voice` 의 ElevenLabs·`masc voice-render`·`say` 길(`voice.py:3~7`)과 `spot_mix` 의 `ffmpeg` 섞기(`spot_mix.py:1~9`)다.

경계와 시점은 이렇다.

- OCaml 워커와 남는 여섯 사이는 지금의 경계를 그대로 쓴다.
  - `say_live` 는 표준 입력의 글을 WAV 로 표준 출력에 낸다(`say_live.py:25`, `:50`).
  - `weather_voice` 는 표준 입력의 JSON 을 받아 MP3 파일을 쓴다(`weather_voice.py:25`, `:50`).
  - `voice_server` 는 `local_voice` 소켓으로 PCM 을 돌려준다.
- `local_voice` 의 클라이언트 쪽(`synthesize_local`, `engine_running`)은 OCaml 이 맡는다(`local_voice.py:71`, `:124`). 두 쪽은 소켓 이름(`:30~38`)과 PCM 머리(`:27`)를 같이 지킨다.
- 옮기는 21개는 radio RFC 3층에서 OCaml 핵심과 같이 짓는다. 그래서 3층이 핵심 import 를 끊는 자식은 남는 여섯뿐이다.
- `broadcast.sqlite3` 는 옮긴 보관함만, 라디오 DB 는 핵심만 쓴다. 파일마다 쓰는 쪽이 하나라는 radio RFC §5.1 의 규칙은 그대로다.
- 남는 시험 `addons/tests/test_radio_voice_server.py`(140줄)는 지우지 않는다. 이 시험이 import 하는 `models`(`:13`)는 radio RFC 3층이 `voice_server.py` 의 import 와 같이 끊는다.

## 5. 넘기기와 되돌리기

이 절은 radio 를 뺀 Add-on 에 걸린다(radio 는 §4 8층). 넘기는 PR 이 병합되면 그 Add-on 의 Python 은 저장소에 없다. 둘을 고르는 플래그도 없다.

병합과 넘기기는 따로 일어난다.

- `manifest_path` 가 저장소 밖에 복사한 패키지 폴더를 가리키는 설치는 새 masc 판을 깔아도 그 폴더의 Python 워커로 돈다. 복사본을 모두 옮긴 뒤 이 길을 닫는다(§3.1). 호스트와 워커 사이의 MCP 와 act 답 형식은 이 RFC 에서 바뀌지 않는다.
- 넘기기는 운영자가 선언 한 줄을 `package = "<id>"` 로 바꾸는 일이다. 그래서 여러 층의 넘기기를 모아 한 번에 할 수 있다.
- 선언을 바꾼 뒤에는 `masc carried-addon-setup --declared` 를 다시 돌린다. `--declared` 는 선언에 적힌 이름만 깐다(`docs/guides/lane-addon-toml.md:63~64`).
- radio 는 8-2층의 판을 깔 때까지 `manifest_path` 를 두고 설치 스크립트를 다시 돌린다(§3.3).

상태 파일은 그대로 둔다.

- 상태 파일 형식은 바꾸지 않는다. OCaml 워커는 Python 이 쓰던 형식을 자기 형식으로 읽는다.
- 그래서 옮길 데이터가 없고, 되돌린 Python 도 OCaml 이 쓴 상태를 읽는다.
- 형식은 넘긴 뒤 따로 바꾼다. 그 뒤로 되돌리면 빈 상태에서 시작한다.

host_process 에서 host_process 로(webhook, camera, trpg-table, signal-triggers, music-studio):

- 설치 ID 와 패키지 `id` 가 같으면 상태 폴더도 같다(`lib/lane_addon/lane_addon_runtime.ml:390~398`).
- 설치 ID 마다 native lease 가 있어서 옛 워커와 새 워커가 같은 폴더를 동시에 쓰지 않는다(`:2120~2122`).
- 되돌리기: 선언을 옛 `manifest_path` 줄로 되돌린다. 설치 스크립트와 복사한 폴더는 옛 폴더를 지우지 않는다(`scripts/install-trpg-table.py:202`).

container 에서 host_process 로(operator-quiz, candle-appraiser, vst-phrase):

- 서버는 상태가 있는 설치의 실행기 전환만 거절한다(`lib/lane_addon/lane_addon_runtime.ml:4045~4054`).
- 상태가 없는 vst-phrase 는 같은 설치 ID 로 바꾼다. 운영자가 그 선언을 `package = "vst-phrase"` 와 `operator_authority = true` 로 고친다.
- 상태가 있는 둘(operator-quiz, candle-appraiser)은 새 설치 ID 가 있어야 한다. 운영자가 옛 선언을 지우고, 새 `id` 와 `package = "<id>"`, `operator_authority = true` 를 적은 선언을 쓴다. 옛 볼륨은 둔다.
- host_process 는 운영자 설정의 선언에서만 뜬다(`docs/guides/lane-addon-toml.md:87~88`, `:129`). Keeper 가 저장한 선언은 넘긴 뒤 거절된다.
- 되돌리기: 새 선언을 지우고 옛 선언(옛 설치 ID, 옛 이미지)을 되살린다. 넘긴 뒤 쌓인 상태는 따라가지 않는다.

컨테이너에서 나오면 격리를 잃는다.

- 컨테이너는 네트워크를 닫고, 루트 파일시스템을 읽기 전용으로 두고, capability 를 지운다(`docs/guides/lane-addon-toml.md:125`, `lib/lane_addon/lane_addon_engine.ml:83~89`).
- CPU·메모리·프로세스 한도도 없어진다(`lib/lane_addon/lane_addon_manifest.ml:479`).
- host_process 는 이 가운데 아무것도 없다(같은 문서 `:135~136`). 워커는 호스트 사용자 권한으로 네트워크와 파일에 닿는다.
- 그래서 그 층의 PR 이 Add-on 마다 판정한다. 그 Add-on 이 네트워크에 닿는지, 자기 상태 폴더 밖의 파일을 쓰는지 코드로 확인해 본문에 적는다. 닿는다면 그 이유를 적는다. `Dockerfile` 은 같은 PR 에서 지운다.

## 6. 시험

- 그 Add-on 의 Python 시험은 그 PR 에서 같이 지운다.
- 지우기 전에 한 번 견준다. 워커를 프로세스로 띄우는 시험은 명령만 OCaml 실행 파일로 바꿔 돌리고, 결과를 PR 본문에 적는다.
- 내부 모듈을 import 하는 시험은 이렇게 못 돌린다. 그 동작이 같다는 확인은 없다.
- OCaml 시험은 남는 동작 가운데 P0~P2 에만 쓴다. 예: 끝이 끊긴 마지막 줄은 다음 쓰기가 잘라 낸다(`addons/records.py:9~14`).
- act 답 코덱은 호스트와 워커가 같은 함수를 쓰므로 둘이 어긋날 수 없다. 코덱이 세 상태를 왕복하는지는 0층에서 시험한다.
- 판단을 옮길 때는 손으로 쓴 판단의 시험 입력을 뽑은 함수에 모두 넣어 답을 견준다. 결과를 PR 본문에 적는다. 손으로 쓴 판단과 그 시험은 같은 PR 에서 지운다.

## 7. 정한 것과 남는 Python

2026-12-18 에 정했다.

1. radio 의 음성 합성은 Python 자식으로 남는다.
   - 남는 것은 음성 합성 여섯 파일이다. 다섯은 Python 전용 음성 모델 라이브러리를 쓴다. `local_voice` 는 `voice_server` 가 여는 소켓의 서버 쪽만 남는다. 파일마다의 근거는 §4 8층에 있다.
   - `supertonic` TTS 와 `numpy` 를 쓴다(`addons/radio/say_live.py:11~12`, `addons/radio/voice_server.py:237`). 날씨 음성도 `numpy` 로 소리를 다룬다(`addons/radio/weather_voice.py:15`, `:36~47`).
   - 이 자식은 받은 글을 소리로 바꾸는 I/O 일 뿐이고, 판정을 하지 않는다. 모델과 목소리는 방송국과 대시보드가 고른다(`addons/radio/voice_server.py:20`).
   - 지금 `voice_server.py`(`:17`)와 `local_voice.py`(`:20`)는 방송국 핵심 `models` 를 import 한다. radio RFC 3층이 이 import 를 끊는다. 그 뒤 자식은 핵심 없이 돈다.
   - 판정하거나 상태를 가진 것은 모두 OCaml 로 간다. 음성 모델을 쓰지 않는 합성 길도 OCaml 로 간다(§4 8층).
2. 상태가 있는 컨테이너는 host_process 로 옮기고, 새 설치 ID 의 빈 상태에서 시작한다. 코드는 새 설치 ID 까지만 요구한다(`lib/lane_addon/lane_addon_runtime.ml:4045~4054`). 빈 상태는 그 위에 정한 것이다. 옛 볼륨을 새 상태 폴더로 옮기지 않는다(§5).
3. 증명을 부르지 않는 Add-on 은 운영에서 쓰는 것만 옮긴다.

2026-12-19 에 운영 설정을 읽고 정했다.

4. 운영 설정에 선언이 없는 11개는 옮기지 않고 지운다(§4 1·2·5층). 다시 필요하면 지운 커밋에서 꺼내 OCaml 로 옮긴다.
5. signal-triggers 는 운영 선언이 없지만 대시보드의 신호 트리거 기능이 쓰므로 옮긴다. 운영자 브리지도 같이 옮긴다(§4 6층).

2026-12-22 에 정했다.

6. 랙에서 도는 Add-on 은 Rocq 의 닫힌 구현만으로 동작한다(§2.1).

2026-12-24 에 정했다.

7. masc 가 싣는 Add-on 은 masc 와 함께 새 판이 된다. 설치마다 다른 값은 선언의 `arguments` 가 주고, 패키지를 복사하는 길은 닫는다(§3.1). 「새 설정 통로를 만들지 않는다」던 결정을 바꾼 것이다.
8. Studio 의 화면과 명령은 서버 본체가 아니라 `music-studio` 패키지에 담는다(§3.2). Studio 도 Add-on 이기 때문이다.

정하지 않은 것이 하나 있다. dos-world 를 지울지, 판단을 묶음으로 옮길지다. 운영 선언이 없고 시험과 안내서가 예제로 쓴다.

Add-on 에 남는 Python 은 radio 의 음성 합성 여섯 파일과 그 시험 하나다.

- `addons/radio/` 의 `say_live.py`, `weather_voice.py`, `voice_server.py`, `voice_meari.py`, `voice_voxtream.py`, `local_voice.py` 의 서버 쪽.
- 시험 `addons/tests/test_radio_voice_server.py`.

## 8. 대가

- Python 55,552줄 가운데 음성 합성 여섯 파일 706줄을 뺀 54,846줄을 다시 쓴다. radio 는 그 가운데 40,100줄이다.
- `local_voice.py` 는 클라이언트 함수 둘(`synthesize_local`, `engine_running`)만 OCaml 로 다시 쓴다.
- 지우는 11개는 3,763줄이다. 출력 잇기 안내서의 예제 패키지가 시험 안 manifest 로 바뀐다.
- 워커를 고치려면 masc 판이 나가야 한다. radio·music-studio 도 실린 뒤에는 같다.
- Studio 의 화면과 명령도 그렇다. masc 는 1.8 MB 커지고, 빌드 앞에 Node 를 쓰는 단계가 하나 는다(§3.2).
- 터미널과 Studio 는 같은 곡 폴더를 연다. 지금은 한 폴더에서 깔려 판이 같지만, 나누면 터미널만 옛 판일 수 있다. 곡을 저장하는 형식을 바꾸는 PR 은 옛 터미널이 그 곡을 어떻게 여는지 확인한다.
- 새 masc 에 문제가 있으면 실린 Add-on 이 한꺼번에 영향을 받는다. 하나만 옛 판으로 둘 수 없고, 되돌리려면 이전 masc 를 다시 깐다.
- 컨테이너에서 나오는 셋은 네트워크·파일시스템·capability 격리와 자원 한도를 잃는다(§5).
- Docker 검사의 일감이 시험 전용 OCaml 워커로 바뀐다(§4 1층).
- `package` 로 candle-appraiser 를 선언한 설치는 7층을 넘길 때 새 masc 가 뜰 때까지 멈춘다.
- 판단 하나를 고치려면 정의와 정리를 같이 고친다. 증명은 CI 에서만 확인하므로 고칠 때마다 CI 를 한 번 더 기다린다.
- 증명은 뽑은 함수가 정리를 지킨다는 것만 보인다. 정리가 사용자의 뜻과 다르면 잡지 못한다.
- 판단하는 프로그램이 멈추면 그 일도 멈춘다. radio 는 `masc-radio-recording` 이 답하지 않으면 유튜브 곡을 다른 서비스의 음원과 잇지 않고, 제목을 읽어야 하는 유튜브 영상을 찾은 곡에 넣지 않는다.
- 실행 파일 크기와 빌드 시간이 얼마나 느는지는 재지 않았다.
