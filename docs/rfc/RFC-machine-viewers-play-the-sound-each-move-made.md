---
rfc: "machine-viewers-play-the-sound-each-move-made"
title: "The DOS and MSX viewers play the sound each move made"
status: Draft
created: 2026-12-11
updated: 2026-12-19
author: claude
supersedes: []
superseded_by: null
related: ["0486"]
---

# DOS·MSX 관전 화면은 한 수가 낸 소리를 들려준다

- 저장소에 둘 파일 이름: `docs/rfc/RFC-machine-viewers-play-the-sound-each-move-made.md`
- 근거는 masc main `c6acd3f89b5` 의 코드와 두 코어의 고정 커밋이다.
  - ocaml-dos `7cdb64b` (`scripts/opam-pin-external-deps.sh` 212행 `OCAML_DOS_SHA`)
  - ocaml-msx `581da90` (같은 파일 153행 `OCAML_MSX_SHA`)
  - 코어 소스는 opam switch `5.5.2` 의 `.opam-switch/sources/` 에서 읽었다.
- 아무것도 빌드하거나 실행하지 않았다. 숫자 가운데 「측정」은 주어진 값이거나 코어 저장소가 잰 값이다. 나머지는 코드의 상수로 한 계산이다.
- 이 글에서 「수」는 기계를 진행시킨 호출 하나다. 키 입력, 걸음(step), 클릭이 그렇다.

## 0. 요약

- 지금 DOS·MSX 관전 화면에는 소리가 없다.
- 기계는 실시간으로 돌지 않는다. 수가 있을 때만 간다. 그래서 「지금 나는 소리」는 없다. 있는 것은 「이 수가 진행한 기계 시간 동안 난 소리」다.
- 제안은 이렇다.
  - 수마다 그 수가 진행한 기계 시간의 소리를 WAV 한 토막으로 만든다.
  - 화면 PNG 와 같은 길로 보낸다. 관측 묶음 → 내용 주소 blob → `CanPlayMachine` GET 이다.
  - 브라우저는 사람이 「소리 켜기」를 누른 뒤에만 토막을 받아 튼다.
- 소리를 만드는 일은 코어가 한다.
  - ocaml-dos 는 PC 스피커와 Sound Blaster 8비트 DAC 를 이미 PCM 으로 낸다.
  - OPL2(AdLib)는 아직 소리를 내지 않는다. MSX 코어는 소리를 전혀 내지 않는다.
  - 그래서 첫 단계에서 들리는 것은 PC 스피커를 쓰는 DOS 프로그램뿐이다.

## 1. 무슨 일이 있나

- 사람은 대시보드 **Lanes → Add-ons** 의 **실시간 관전**이나 Play 초대 링크의 게임룸에서 게임을 본다.
- 화면은 바뀌는데 소리가 없다. 메뉴 삑 소리도, 효과음도, 음악도 들리지 않는다.
- 게임이 소리로만 알리는 일을 사람은 놓친다. 예를 들어 잘못된 입력에 내는 경고음이다.
- Keeper 가 둔 수도 사람은 그림으로만 따라간다.

## 2. 본 것

### 2.1 masc 에는 소리가 없다 (주어진 측정)

- 워커는 소리를 잡지 않는다.
- 스트림은 PNG 이름을 담은 `machine_frame` 사건만 보낸다.
- 대시보드 관전 화면과 Play 페이지 어디에도 audio 요소가 없다.
- 기계는 키를 누르거나 Keeper 도구가 걸음을 시킬 때만 간다.
  - 「호출 하나는 게스트가 다음 키를 기다릴 때까지 돈다」(`dashboard/src/workspaces/runtime/machine-spectator.ts` 107행).
- DOS 는 약 1.5시간 동안 약 3억 걸음을 갔다. 화면은 한 시간에 약 4번 바뀌었다.

### 2.2 DOS 코어는 PCM 을 낸다 — PC 스피커와 SB DAC 만

| 장치 | 지금 | 근거 |
|---|---|---|
| PC 스피커 | PCM 을 낸다 | ocaml-dos `lib/dos_audio.mli`, `lib/dos_ports.ml` 458-469행 |
| Sound Blaster 2.0 8비트 DAC | PCM 을 낸다. masc 기계에는 카드가 없다 | `dos_ports.ml` 466행. masc `lib/dos_lane/dos_lane.ml` 1259행 `Dos_machine.create ()`, ocaml-dos `dos_machine.ml` 77-78행의 기본값 `sound_blaster = false` |
| OPL2(AdLib, 388h·389h) | 타이머·상태 포트와 레지스터만 있다. 소리는 없다 | `dos_opl.mli` 12-14행 "Nothing here makes sound yet (stage 5)", README 752-755행 |
| MPU-401 | 바이트를 버린다. masc 기계에는 없다 | `dos_machine.mli` 26-28행 |
| SB ADPCM, OPL3, SB Pro·16 | 없다 | ocaml-dos RFC 0006 「하지 않는 것」 |

- 꺼내는 함수가 있다. `Dos_machine.start_audio : t -> rate:int -> unit` 와 `take_audio : t -> Bytes.t option` 이다(`dos_machine.mli` 267-277행). 표본은 16비트 부호 있는 리틀 엔디언 모노다.
- 표본의 정의는 사이클이다.
  - 표본 i 는 CPU 사이클 구간 [b(i), b(i+1)) 의 평균이다. b(i) = start + i × cpu_hz / rate 다(`dos_audio.mli` 1-9행).
  - 같은 입력이면 같은 표본이다. 몇 번에 나눠 가져가도 같다. ocaml-dos 시험 `dos_audio_machine_test` 가 이것을 본다.
- 소리는 기계 상태가 아니라 관찰자다.
  - 스냅숏에 없다. 되살린 기계는 `start_audio` 를 다시 불러야 한다(`dos_machine.mli` 267-270행).
  - 소리를 켜도 기계가 가는 길은 같다(ocaml-dos RFC 0006 목표 5).
- `take_audio` 는 SB 사건이 남아 있으면 그 사건 앞까지만 준다. 나머지는 다음 번에 온다(`dos_ports.mli` 135-139행).
- 표본률은 49,716Hz 다(`Dos_audio.opl2_rate`). OPL2 칩이 3.579545MHz 를 72로 나눠 내는 값이다.
- 비용은 ocaml-dos 가 잰 값이 있다(RFC 0006 68행, #180, release 빌드).
  - 스피커를 반주기마다 걷는다. 가장 짧은 주기(카운트 2)도 게스트 1초에 51ms 다.
  - 1kHz 음은 게스트 1초에 0.6ms 다.
  - 소리를 켜지 않으면 표본을 만들지 않는다.
- ocaml-dos 의 RFC 0006 은 아직 「제안」 상태다. 1~4단계와 6단계는 들어갔고, 5단계(OPL2 합성)는 남았다(코어 git 기록 `f209c613c`, `af1df375f`, `df1a4be2e`, `ec24d9377`, `76d66120c`).

### 2.3 MSX 코어는 아직 소리를 내지 않는다

- `msx.mli` 7행: "Sound output remains unimplemented."
- PSG(AY-3-8910)는 레지스터 16개를 저장만 한다(`msx.ml` 211-212행, 923-924행).
- SCC 는 뱅크 전환만 있다. 소리는 없다(`msx.mli` 42행).
- YM2413(OPLL, MSX-MUSIC·FM-PAC) 합성기는 있다.
  - emu2413 v1.6.3(MIT) 이식이다. 72 클록마다 표본 하나를 낸다. 3.58MHz 에서 49,716Hz 다(`ym2413.mli` 1-9행).
  - openMSX 의 NukeYKT 코어와 견주는 시험이 있다(`test/ym2413/nukeykt.txt`).
  - 그러나 따로 떨어진 라이브러리 `ocaml-msx.ym2413core` 다. 기계에 연결되지 않았다. `msx.ml` 에는 포트 0x7C·0x7D 처리가 없다.
- MSX-AUDIO(Y8950)는 없다.
- 표본을 꺼내는 함수가 없다.
- 로드맵에 이 일이 있다.
  - P3 「디스크·사운드 — FDC(.DSK), PSG, YM2413, PAC」(`ocaml-msx`의 `ROADMAP.md` 26행)
  - 원칙 「오디오: 코어는 샘플 버퍼만 채운다. 스피커로 내보내는 건 클라이언트 몫」(58행)

### 2.4 걸음과 기계 시간

DOS:

- masc 기계는 4.77MHz 다. cpu_hz = 4 × 1,193,182 = 4,772,728Hz 다(ocaml-dos `dos_ports.ml` 23-30행).
- 표본 하나는 약 96 사이클이다.
- 걸음 하나는 명령 하나이거나, 입력을 기다리는 2 사이클짜리 공회전이다(`dos_machine.mli` 79-85행, `cpu86_exec.ml` 14-16행).
- 걸음 수로는 시간이 정해지지 않는다. 명령마다 사이클이 다르다.
- 호출 결과에 이미 `elapsed_cycles` 가 있다(masc `lib/dos_tools/dos_machine_tools.ml` 100행).
  - 그래서 한 수의 소리 길이는 `elapsed_cycles / 4,772,728` 초다.
- 호출 하나는 걸음을 많아야 4,000,000번 간다(`dos_lane.ml` 112행).
- 걸음 하나가 2 사이클보다 짧은 길은 코드에서 찾지 못했다. 그렇다면 다음이 성립한다(신뢰도 Medium).
  - 예산을 다 쓴 호출은 적어도 800만 사이클, 1.68초다.
  - 주어진 3억 걸음은 적어도 125.7초의 게스트 시간이다. 벽시계 1.5시간의 2.3% 이상이다.

MSX:

- 걸음은 프레임이다. 한 프레임은 262줄 × 228 = 59,736 T-state 다(`msx.ml` 7행, `msx.mli` 181-185행).
- 프레임 경계는 밀리지 않는다. 넘친 사이클은 다음 프레임에서 뺀다.
- Z80 과 OPLL 은 같은 클록을 쓴다. 그래서 OPLL 표본 i 는 T-state 72 × i 에서 난다.
  - 코어에 Hz 상수는 없다. 3.579545MHz 는 MSX 표준 값이다(`ym2413.mli` 의 "49716 Hz at 3.58 MHz" 와 맞다).
- 한 프레임은 829.67 표본이다. 프레임과 표본 경계는 맞지 않는다.
- 호출 하나는 많아야 300 프레임이다(`msx_lane.ml` 57행). 17,920,800 T-state, 5.006초, 248,900 표본이다.
- masc 는 초를 셀 때 60 프레임을 1초로 본다(`msx_lane.ml` 56행). 실제는 59.92 프레임이다.
  - 소리 길이를 프레임 수로 계산하면 0.13% 어긋난다. 토막은 자기 표본 수를 들고 다녀야 한다.

두 기계 모두:

- 호출과 호출 사이에 기계 시간은 멈춘다. 그래서 연이은 수의 소리는 기계 시간으로 빈틈 없이 이어진다.
- DOS 는 입력을 기다리는 동안에도 2 사이클씩 가고 IRQ0 처리기가 돈다. 타이머로 음악을 트는 게임은 호출이 끝나기 전까지는 소리를 낸다.
- 호출이 끝나면 소리도 멈춘다. 실기처럼 사람이 생각하는 동안 음악이 계속 흐르지 않는다.

### 2.5 화면이 브라우저에 가는 길

1. 기계를 바꾸는 호출이 끝나면 host 가 워커의 `lane_observe` 를 부른다.
   - 워커는 관측 묶음으로 답한다. `machine_live` JSON 과 화면 PNG 가 base64 artifact 로 들어 있다(`lib/machine_observation_packet/machine_observation_packet.ml` 43-60행, `lib/dos_worker/dos_addon_worker.ml` 330-385행, `lib/msx_worker/msx_addon_worker.ml` 108-151행).
2. host 는 artifact 를 저장한다(`lib/lane_addon/lane_addon_packet.ml` 26-30행).
   - `image/png` 는 `evidence/<sha256>.png`, 이름 `lane-png:<sha256>` 이다.
   - 나머지는 JSON blob 이다.
   - blob 형식은 닫힌 합 `Json | Png` 다(`lane_addon_store.ml` 128행).
3. 관측 요청은 합쳐진다. 호출 둘이 관측 한 번 전에 끝나면 관측은 한 번이다(`lane_addon_runtime.ml` 689-697행).
   - 관측은 「지금 상태」다. 호출마다의 기록이 아니다.
4. `machine_frame` 사건은 그림의 크기와 참조만 싣는다(#49804).
   - 그림은 `GET /api/v1/lane-addons/live/screen.png?source_kind=` 가 준다(`server_routes_http_routes_lane_addons.ml` 600-645행, 992행).
   - 이 주소는 프레임이 아니라 기계를 가리킨다. 더 새 그림을 줘도 된다.
5. 워커의 답은 `max_reply_bytes = 4194304` 안이어야 한다(`addons/dos-machine/lane.toml` 30행, `addons/msx-machine/lane.toml` 31행).
   - host 가 이 한도를 지킨다. 워커는 이 숫자를 받지 않는다(`lane_addon_native_worker.ml` 200행).
6. DOS `change_count` 는 기계를 돌린 호출마다, load·eject 마다 오른다. 「한 값이 두 화면을 가리키지 않는다」(`dos_lane.ml` 236-248행, 460-477행).
7. lane evidence blob 은 서버가 켜질 때 지운다. 남아 있는 기록이 가리키지 않는 것만 지운다(`lib/lane_addon/lane_addon_retained_gc.mli`).

### 2.6 브라우저로 가는 전송과 인증

| 전송 | 지금 있는 것 | 인증 | 소리에 맞는가 |
|---|---|---|---|
| SSE | `/api/v1/machines/stream`, `/api/v1/play/events` | 대시보드는 세션 쿠키, Play 는 `Authorization: Bearer` 헤더. 둘 다 fetch 로 읽는다 | 글자만 싣는다(`Sse_wire.format_event`). 바이트는 base64 로 3분의 1 늘고 모든 구독자에게 간다. #49804 가 PNG 를 사건에서 뺀 까닭과 같다 |
| WebSocket | VM 터미널 하나(`server_websocket_upgrade.mli` 1-3행) | 처리기가 요청마다 직접 본다(`Route_access.Websocket_upgrade`) | 새 인증 길이 든다. 흘릴 표본이 대부분 없다 |
| 긴 HTTP 응답 | SSE 가 이 방식이다 | 같음 | `<audio src>` 는 bearer 헤더를 못 보낸다(`server_routes_http_routes_voice.ml` 13-17행). Play 페이지는 bearer 로만 인증한다 |
| blob GET | `screen.png`(`Permission CanPlayMachine`), 음성 토막 `voice/audio/<token>`(audio/mpeg) | 두 화면 모두 fetch 로 받는다 | 맞는다. 바이트 하나, 길이가 정해져 있고, 인증이 같다 |

- HTTP/1.1 과 HTTP/2 는 같은 경로 표를 쓴다(`server_h2_gateway.mli` 1-3행). 새 경로는 한 곳에만 단다.
- 대시보드에는 Web Audio 재생기가 이미 있다. `WebAudioSynthOutput` 이 `AudioBufferSourceNode` 로 예약해 틀고, 틀 때 `resume()` 한다(`dashboard/src/components/common/alphatab-score.ts` 652-720행).
- 브라우저 자동 재생 규칙: 사용자 동작 전에 만든 AudioContext 는 `suspended` 로 시작한다. 동작 안에서 `resume()` 해야 소리가 난다.
  - 출처: Chrome "Autoplay policy in Chrome", MDN "Autoplay guide for media and Web Audio APIs".
  - 이 세션에서 다시 읽지 않았다. 확인 필요. 신뢰도 Medium.

## 3. 지킬 것

- 소리는 projection 이다. durable truth 가 아니다.
  - 입력 원장과 체크포인트가 기계를 정한다. 소리는 거기서 다시 만들 수 있다.
  - 토막을 잃어도 기계, 원장, 화면은 그대로다.
- Gate 를 더하지 않는다.
  - 소리는 수, 화면, Keeper 호출을 막거나 늦추지 않는다.
  - 소리를 만들거나 저장하지 못해도 화면은 갱신된다.
- 소리를 켜도 기계는 같은 길을 간다. 걸음 수, `elapsed_cycles`, 화면 digest 가 같다.
- 운영 값은 TOML 에 둔다. 칩의 물리 상수(표본률, 클록, 믹서 이득)는 운영 값이 아니다. 코어의 상수다.
- 상태는 닫힌 합으로 둔다. 「소리 없음」을 빈 문자열이나 길이 0 으로 나타내지 않는다.
- hard cut 이다. 서버와 워커는 같은 커밋에서 빌드한다(`docs/guides/machine-addon-state.md` 66-72행). 옛 관측을 읽는 reader 를 두지 않는다.
- 텔레메트리로 고친 척하지 않는다. 버린 표본 수를 세는 카운터는 해결이 아니다. 잘린 토막은 자기 첫 표본 번호로 그 사실을 드러낸다(5.6).

## 4. 선택지

### A. 실시간 PCM 스트림

워커가 표본을 내는 대로 host 를 거쳐 브라우저로 흘린다. WebSocket 이나 긴 HTTP 응답을 쓴다.

- 장점
  - 기계가 실시간으로 돈다면 음악이 끊기지 않는 유일한 길이다.
  - 표본이 나오는 순간부터 들을 수 있다.
- 단점
  - 기계는 실시간이 아니다. 수가 없는 동안 표본이 없다. 스트림은 대부분 비어 있다.
  - 표본은 몰려서 나온다. DOS 호출 하나는 벽시계 약 170ms(`dos_lane.ml` 274행의 이 파일 측정)에 끝난다. 예산을 다 쓴 호출이면 그 안에 1.68초 이상의 소리를 낸다. 브라우저는 어차피 몰아 받아 쌓아야 한다. B 의 토막과 같아진다.
  - 워커에서 host 로 흐르는 길이 없다. 지금은 MCP 요청과 응답뿐이다. 새 포트가 든다.
  - 바이너리 전송이 없다. SSE 는 글자다. WebSocket 은 IDE 전용 인증이다.
  - 다시 붙으면 놓친 몫을 채우지 않는다(RFC-0486 §2.4). 몰려 온 소리가 중간에서 끊긴다.
  - 서버는 브라우저가 무엇을 들었는지 확인할 수 없다.

### B. 수마다 한 토막 (추천)

한 관측이 덮는 기계 시간의 표본을 WAV 하나로 만든다. 화면 PNG 와 같은 길로 보낸다.

- 장점
  - 토막 길이가 그 수의 기계 시간과 같다. 표본이 사이클에서 나오므로 걸음 시계와 맞는다.
  - 새 전송이 없다. 관측 묶음 artifact → 내용 주소 blob → `CanPlayMachine` GET 이다. #49804 가 PNG 를 옮긴 길이다.
  - 합성기가 하나다(코어). 서버가 낸 바이트의 해시가 곧 브라우저가 튼 바이트다. 시험이 바이트를 견줄 수 있다.
  - 대시보드(쿠키)와 Play 페이지(bearer) 둘 다 fetch 로 받는다.
  - 두 코어가 이미 이 모양을 골랐다. ocaml-dos 에는 `take_audio` 가 있다. ocaml-msx 로드맵은 「코어는 샘플 버퍼만 채운다」고 적는다.
  - 소리가 없는 수는 바이트가 없다(5.2 의 `Silent`).
- 단점
  - 수와 수 사이는 조용하다. 기계 시간이 멈추기 때문이다. 사람이 생각하는 동안 흐르는 배경 음악은 없다.
  - 그림은 수가 끝난 모습 하나뿐이다. 소리가 나는 동안의 중간 그림은 없다. 그림과 소리를 프레임 단위로 맞출 수 없다.
  - 바이트가 든다. 게스트 1초에 99,432 바이트다(49,716 × 2). MSX 300 프레임 호출은 497,800 바이트다. DOS 는 S0 에서 잰다.
  - 쌓인다. lane evidence blob 은 기록이 가리키는 동안 남는다(Q3).
  - 답 크기에 걸린다. 관측 답은 4MiB 안이어야 한다. base64 를 빼면 3MiB, 게스트 약 31.6초다. 넘는 토막은 잘라야 한다(5.6).
  - 목표 게임의 음악은 코어가 OPL2(DOS)와 PSG·OPLL(MSX)을 합성한 뒤에야 난다.

### C. 레지스터 기록을 브라우저가 다시 연주

코어가 칩 레지스터 쓰기를 (사이클, 레지스터, 값)으로 남긴다. 브라우저의 JS·WASM 칩 에뮬레이터가 연주한다.

- 장점
  - FM·PSG 음악은 바이트가 작다. 쓰기 하나에 몇 바이트다.
  - MSX PSG 는 코어 합성을 기다리지 않아도 된다. 쓰기 자리가 한 곳이다(`msx.ml` 924행).
  - OPLL 은 emu2413(MIT)를 WASM 으로 쓸 수 있다. ocaml-msx 이식과 원본이 같다. 출력이 바이트까지 같은지는 확인 필요다.
- 단점
  - 합성기가 둘이 된다. 서버는 브라우저가 낸 소리를 해시할 수 없다. 시험하려면 서버 쪽 합성기가 또 든다. 그러면 B 를 만든 셈이다.
  - PCM 원천은 기록이 줄지 않는다. SB DMA 는 포트 쓰기가 아니라 메모리 읽기다. 표본 바이트를 그대로 실어야 한다. PC 스피커 PWM 재생은 표본마다 포트를 쓴다.
  - 중간에 들어온 사람에게는 칩 상태가 없다. 레지스터 스냅숏을 같이 보내야 한다. 합성기 안쪽 상태(위상, 엔벨로프)는 레지스터에 없다(ocaml-dos RFC 0006 「결정할 것」 4).
  - 두 코어에 쓰기 훅을 새로 낸다. Play 페이지(OCaml 문자열 안의 JS)에 WASM 을 싣는 일이 따로 든다.
  - 브라우저마다 같은 소리가 나는지 보장할 길이 없다.

### 견주어 보기

| | A 스트림 | B 수마다 토막 | C 레지스터 기록 |
|---|---|---|---|
| 걸음 시계와 맞음 | 아니다. 실시간을 가정한다 | 맞다. 표본 = 사이클 | 맞다. 기록에 사이클이 있다 |
| 새 전송·인증 | 든다 | 없다 | 없다(blob 으로 보내면) |
| 서버가 들은 소리를 확인 | 못 한다 | 바이트 해시로 한다 | 못 한다 |
| 합성기 수 | 1 | 1 | 2 |
| PCM 원천(SB, PWM) | 된다 | 된다 | 기록이 커진다 |
| 바이트 | B 와 같다 | 게스트 1초 99,432 | 음악은 작다 |
| 지금 코어로 들리는 것 | DOS 스피커·SB | DOS 스피커·SB | 코어에 훅이 생긴 뒤 |

## 5. 제안

### 5.1 코어가 PCM 을 낸다

- DOS 는 지금 함수를 쓴다.
  - masc 가 할 일은 기계를 만드는 자리와 되살리는 자리에서 `start_audio ~rate:Dos_audio.opl2_rate` 를 부르는 것이다.
  - 그 두 자리는 이미 INT 관찰자를 다는 자리다(`dos_lane.ml` 347-348행, 1259-1260행, 1721-1722행).
- MSX 는 ocaml-msx 가 P3 를 끝낸 뒤 같은 모양으로 한다.
  - 코어에 생겨야 할 것: PSG 합성, OPLL 을 포트 0x7C·0x7D 에 연결, `start_audio`·`take_audio` 같은 꺼내는 함수.
  - masc 쪽 자리: `msx_lane.ml` 475행(만들기), 1024행·1116행(되살리기).
  - 그 전까지 MSX 관측의 소리는 `Off` 다.

### 5.2 토막은 화면 표시(mark)에 묶인다

- 호출이 끝날 때마다 lane 잠금 안에서 `take_audio` 로 표본을 받아 쌓는다. 자리는 `running` 의 `mark_change` 옆이다.
- 관측은 앞 관측 뒤로 쌓인 표본을 한 토막으로 봉한다. 그 토막을 그때의 표시(`incarnation`, `change_count`)에 묶는다.
- 같은 표시로 다시 관측하면 같은 토막을 다시 보낸다.
  - 그래서 한 표시는 한 소리를 가리킨다. `dos_lane` 의 「한 값이 두 화면을 가리키지 않는다」와 같은 약속이다.
  - 예외가 하나 있다. 다시 보내는 응답에서 토막 밖의 부분(`observed_at`, 행동 기록, 조종권)이 커져 응답 한도(5.6)를 넘으면, 같은 표본에서 끝나는 더 짧은 꼬리를 보낸다. 화면은 늘 간다.
  - 그래서 한 표시의 사건이 sha256 을 둘 가질 수 있다. 둘째는 첫째의 꼬리다. 서버 경로는 그 표시의 마지막 관측이 남긴 토막을 준다.
- 관측이 합쳐져 표시가 k 만큼 뛰면, 토막은 k 수를 덮는다. 수 사이에 기계 시간이 멈추므로 이어 붙여도 빈틈이 없다.
- load, restore, eject 는 쌓은 표본을 버리고 새로 시작한다. incarnation 이 바뀐다.
  - MSX 의 디스크 교체도 쌓은 표본을 버리고 새로 시작한다. 교체한 기계는 복원한 사본이라 소리가 꺼져 있기 때문이다. incarnation 은 그대로고 `origin` 이 바뀐다.
  - 그래서 `origin` 이 바뀌면 새 녹음이다. 표본 번호는 0 부터 다시 센다.
- 토막의 정체는 다음 넷이다.
  - `origin`: 녹음을 시작한 사이클(DOS) 또는 프레임 번호(MSX).
    - MSX 코어는 T-state 를 밖에 내주지 않는다. PAL 프레임은 71,364 T-state 라서 프레임 수로 T-state 를 셈할 수도 없다.
    - 녹음은 프레임이 끝난 자리에서 시작한다(load 의 0, restore·디스크 교체의 그 프레임).
    - 프레임은 끝을 넘긴 명령이 마칠 때 끝난다. 그래서 실제 시작은 경계보다 몇 T-state 늦을 수 있다. 프레임 번호는 시작점을 표본 하나 안쪽으로 가리킨다.
    - 표본 0 은 그 시점 전의 소리가 닿지 않는 첫 격자 표본이다. load 는 전원을 켤 때부터 녹음하니 격자의 첫 표본이다. restore 와 디스크 교체는 코어의 저역 필터와 23ms 평균을 지나야 해서 약 24ms 뒤다.
  - `first_sample`: 이 토막 첫 표본의 번호. origin 에서 센다.
  - `samples`: 표본 수.
  - `rate`: 표본률.
- 다음 토막의 `first_sample` 은 앞 토막의 `first_sample + samples` 다. 다르면 그 사이가 잘린 것이다(5.6).
- 타입은 워커와 서버가 같이 쓰는 `Machine_observation_packet` 에 둔다.

```ocaml
type sound_range = { origin : int; first_sample : int; samples : int; rate : int }

type sound =
  | Off                                  (* 이 기계는 소리를 녹음하지 않는다 *)
  | Silent of sound_range                (* 표본이 모두 0 이다. blob 을 쓰지 않는다 *)
  | Clip of sound_range * Wav_reference.t (* lane-wav:<sha256> *)
```

- wire 는 `machine_live.sound` 다. `{"kind":"off"}`, `{"kind":"silent", ...}`, `{"kind":"clip", ..., "wav":{"uri","sha256"}}` 셋만 받는다. 다른 모양은 해독 오류다.
- 대시보드와 Play 페이지도 이 셋만 받는다. `sound` 가 없는 관측은 오류다(hard cut).

### 5.3 WAV blob

- 묶음 artifact 에 `audio/wav` 를 더한다.
  - 해독은 mime 문자열을 한 번 `Png | Wav | Json` 으로 바꾼다.
  - `image/png` 가 아닌 모든 것을 JSON 으로 두는 지금 규칙은 이 RFC 가 바꾸지 않는다.
- `Lane_addon_store.blob_format` 에 `Wav` 를 더한다.
  - 이름은 `lane-wav:<sha256>`, 파일은 `evidence/<sha256>.wav` 다.
  - 쓰기 전에 머리 44바이트를 본다. RIFF/WAVE, PCM, 모노, 16비트, data 길이가 맞아야 한다. `write_png_blob` 이 PNG 를 보는 것과 같은 자리다.
- WAV 머리는 코어의 `Dos_audio.wav_header` 로 만든다.
- 토막은 `machine_live` 행의 evidence 로 선언한다. 화면 PNG 와 같다(`lane_addon_sources.ml` 486행의 검사와 같은 모양).

### 5.4 서버 경로

```
GET /api/v1/lane-addons/live/sound.wav?source_kind=dos_capture&incarnation=<i>&change_count=<n>
```

- 권한은 `Server_route.Permission Masc_domain.CanPlayMachine` 이다. `screen.png` 과 같다.
- 지금 관측의 표시가 요청과 같고 `Clip` 이면 200 이다.
  - `content-type: audio/wav`, `cache-control: no-store`, `x-content-type-options: nosniff`, 길이를 명시한다.
- 표시가 다르면 409 다. 보는 쪽은 다음 사건을 기다린다.
- `Silent` 나 `Off` 면 404 다.
- 표시를 받는 까닭이 있다.
  - `screen.png` 은 더 새 그림을 줘도 괜찮다. 그림은 덮어 그리면 그만이다.
  - 소리는 더 새 토막을 받으면, 그 토막의 사건이 뒤따라 와서 같은 소리가 두 번 난다.
- SSE 와 Play events 는 바꾸지 않는다. `sound` 는 `machine_live` 필드라서 `machine_frame` 과 live JSON 에 그대로 실린다.

### 5.5 보는 쪽: 켜기, 틀기, 동기

켜기:

- 소리는 꺼진 채 시작한다.
- 꺼져 있으면 AudioContext 를 만들지 않는다. 토막도 받지 않는다.
- **소리 켜기** 버튼을 누르면, 그 클릭 처리기 안에서 AudioContext 를 만들고 `resume()` 한다. 켜진 동안 버튼 글자는 「소리 끄기」다. 글자가 다음 클릭이 할 일을 말한다.
  - 처음에는 글자를 「소리 켜기」로 두고 `aria-pressed` 로만 상태를 알렸다. 켠 뒤에도 단추가 「켜기」로 읽혀, 다시 눌러 소리를 끄는 일이 생겼다(2026-12-19). 글자가 상태를 말하므로 `aria-pressed` 는 달지 않는다.
- 화면 클릭이나 키 입력은 소리를 켜지 않는다. 사용자 동작이지만 켜겠다는 뜻은 아니다.
- AudioContext 가 `running` 이 아니게 되면 「소리가 멈췄어요 · 다시 켜기」를 보인다. 사용자 동작 밖에서 `resume()` 을 부르지 않는다.

틀기:

1. 사건이 `Clip` 을 가리키고 소리가 켜져 있다.
2. 그림은 지금처럼 바로 그린다.
3. 토막을 표시와 함께 받는다(5.4).
4. 44바이트 머리를 직접 읽는다. PCM, 모노, 16비트만 받는다.
5. `createBuffer(1, samples, rate)` 로 토막의 표본률 그대로 버퍼를 만든다.
   - `decodeAudioData` 는 쓰지 않는다. 컨텍스트 표본률로 바꿔 버려서 표본 수를 견줄 수 없다.
6. 바로 튼다. 앞 토막이 아직 울리면 멈춘다. 가장 새 토막 하나만 운다(Q4).

동기:

- 기계에는 벽시계가 없다. 토막은 「이 수가 기계 시간으로 얼마 동안 무슨 소리를 냈나」다.
- 그림은 수가 끝난 모습이다. 소리는 수의 처음부터 끝까지다.
- 그림을 소리 끝까지 미루지 않는다.
  - 미루면 다음 입력이 토막 길이만큼 늦는다. 관전 화면은 그림이 `live` 일 때만 입력을 받는다(`machine-spectator.ts` 134-137행).
- 대시보드 TS 와 Play 페이지 JS 에 각각 쓴다. 두 화면은 지금도 그림 읽기를 따로 한다. 공용 모듈을 새로 만들지 않는다.

### 5.6 토막의 크기

- 관측 답이 `max_reply_bytes` 를 넘으면 화면도 가지 못한다. 소리 때문에 화면이 멈추면 안 된다.
- 워커는 토막을 답 한도 안에 맞춘다.
  - 맞지 않으면 가장 새 표본 쪽을 남기고 앞을 자른다.
  - `first_sample` 이 잘린 만큼 뒤로 간다. 앞 토막과 이어지지 않는 것으로 잘림이 드러난다.
- 한도 숫자를 새로 만들지 않는다. host 가 이미 지키는 `max_reply_bytes` 를 워커가 알게 한다(Q2).

### 5.7 TOML 에 둘 것과 코어에 둘 것

| 값 | 둘 곳 | 까닭 |
|---|---|---|
| 표본률 49,716Hz | 코어 상수 `Dos_audio.opl2_rate` | 칩의 물리 값이다. 바꾸면 OPL2 를 다시 샘플링해야 한다 |
| CPU·Z80 클록 | 코어 | 기계의 정의다. DOS 는 이미 `speed` 로 기계에 들어 있다 |
| 믹서 이득(`speaker_high`, `sb_step`) | 코어 상수 | 에뮬레이션 값이다 |
| 토막 한도 | 패키지 manifest 의 `max_reply_bytes`(있는 TOML) | 자원 경계다. 새 숫자를 만들지 않는다 |
| DOS 기계의 Sound Blaster 유무 | TOML(Q1) | 게스트가 가는 길이 바뀐다. 운영자가 고른다 |
| 소리 녹음 끄기 | 1단계에는 두지 않는다 | 끌 까닭이 S1 측정에서 나오면 `[machines.dos]` 에 더한다 |
| 소리 켜짐·음량 | 브라우저 | 사람마다 다르다. 서버 설정이 아니다 |

## 6. 하지 않는 것

- 기계를 실시간으로 돌리지 않는다. 수 사이에 음악을 이어 주려고 기계를 돌리지 않는다.
- 수 중간의 그림을 내지 않는다.
- Keeper 에게 소리를 주지 않는다. 도구 결과, capture, Keeper 문맥에 소리가 없다.
- TUI 에서 소리를 내지 않는다. TUI 는 `sound` 필드를 읽지 않는다.
- 손실 압축(Opus, MP3)을 쓰지 않는다. 바이트를 견주는 시험이 깨진다. 무손실 전송 압축(gzip·zstd 협상)은 S0·S1 에서 바이트를 잰 뒤 다시 본다.
- 스테레오, MIDI(MPU-401), SB ADPCM, OPL3, SCC, MSX-AUDIO 는 코어 RFC 의 범위를 따른다.
- 체크포인트에 소리를 담지 않는다. replay 도구로 소리를 다시 만드는 일은 따로 다룬다.
- 버린 표본 수 같은 카운터를 해결책으로 더하지 않는다.
- WebSocket 이나 새 스트림을 열지 않는다.

## 7. 결정할 것

- **Q1. DOS 기계에 Sound Blaster 2.0 을 꽂을까?** — 꽂지 않는다(2026-12-11). 목표 게임은 SB 를 쓰지 않는다(Q6 의 S0 결과). 필요한 게임이 생기면 다시 연다.
  - 지금 masc 기계는 카드가 없다. `dosplay` 는 기본으로 꽂는다(ocaml-dos `28524e7eb`).
  - 꽂으면 SB 를 고른 게임이 디지털 효과음을 낸다.
  - 카드를 찾는 게임이 가는 길이 바뀐다. 모델에 없는 전송(ADPCM)을 고른 게임은 IRQ 를 기다리며 멈출 수 있다(`dos_machine.mli` 30-32행).
  - 지금 체크포인트는 카드 없이 만들어졌다. hard cut 이면 새로 시작한다.
  - 둘 곳의 후보는 `[machines.dos]`(host, 지금은 `enabled` 하나)와 프로그램마다의 설정이다. 프로그램 폴더는 `.masc/dos/programs/<game>/` 이고(`scripts/machines/README.md` 13행), 프로그램마다의 TOML 은 지금 없다. 어느 쪽이든 워커가 load 때 받아야 한다.
- **Q2. 토막 한도를 워커가 어떻게 알까?** — (a) 로 정했다(2026-12-11).
  - (a, 추천) host 가 manifest 명령의 자리표시 `{max_reply_bytes}` 를 채운다. `{state_dir}` 를 채우는 방식과 같다. 새 숫자가 없다. host 코드가 바뀐다.
  - (b) manifest 명령에 `--sound-clip-max-bytes N` 을 적는다. 같은 파일에 숫자가 둘이 되어 어긋날 수 있다.
- **Q3. 토막을 얼마나 둘까?** — (a) 로 정했다(2026-12-11). S1 에서 하루치 크기를 잰 뒤 다시 본다.
  - (a, 추천) lane evidence blob 으로 둔다. 길이 하나다. 같은 소리는 한 파일이다. 기록이 가리키는 동안 쌓인다. S1 에서 하루치 크기를 잰다.
    - 아래 한계: 소리가 늘 난다면 주어진 3억 걸음(1.5시간)은 적어도 12.5MB 다(2.4 의 계산).
  - (b) host 메모리에만 둔다. 쌓이지 않는다. 「묶음 artifact 는 모두 저장한다」는 지금 규칙에 예외가 생긴다. 재시작하면 마지막 토막을 잃는다.
  - (c) (a) 에 시작 때 청소를 더한다. 남아 있는 기록이 가리키지 않는 소리·그림·JSON 을 지운다. 이 청소가 지금 들어 있다(2.5 의 7).
- **Q4. 수가 소리보다 빨리 오면?** — (a) 로 정했다(2026-12-11).
  - (a, 추천) 가장 새 토막만 튼다. 앞 토막은 끊는다. 그림 규칙과 같다.
  - (b) 맞닿은 토막(`first_sample` 이 이어지는 것)은 줄을 세워 끊김 없이 튼다. 소리가 그림보다 점점 늦을 수 있다.
- **Q5. 「소리 켜기」를 브라우저가 기억할까?** — 기억하지 않는다(2026-12-11). 기억해도 다음 방문에는 사용자 동작이 있어야 소리가 나서 얻는 것이 적다.
- **Q6. 무엇부터 할까?** — 둘을 나란히 한다(2026-12-11).
  - S0 에서 목표 게임의 소리 장치를 확인했다. 삼국지3 이 띄우는 `FMDRV.COM`(5,055바이트)은 머리 문자열이 「OPL-II Sound Driver Version 3.11, Copyright (C) 1991 KOEI」 다.
    - 기계어에 `mov dx,388h` 가 6번, `mov dx,389h` 가 2번 있다. PC 스피커 포트 61h 를 건드리는 명령은 읽기·쓰기 한 번씩이고, PIT 채널 2(42h)에 쓰는 명령은 없다. SB(22xh)와 MPU(330h) 포트는 없다.
    - 그래서 PC 스피커 길만으로는 이 게임에서 아무것도 들리지 않는다. 사람이 듣는 첫 소리는 S4 뒤에 온다.
  - masc 길(S1~S3)은 PC 스피커 시험 프로그램으로 끝까지 잇는다. 코어의 S4 는 코어 저장소에서 같이 시작했다.
  - S4 의 합성기 상태(위상, 엔벨로프, LFO)는 기계 상태가 아니라 관찰자 상태로 둔다. ocaml-dos 스냅숏 형식은 45 그대로다.
    - 까닭: 코어는 지금 형식의 스냅숏만 읽는다(`Dos_snapshot.restore` 의 `Wrong_format`). 형식이 바뀌면 지금 있는 DOS 저장이 모두 되살아나지 않는다.
    - 값: 되살린 직후에 울리던 음은 다음 key-on 까지 나지 않는다. masc 워커는 수 사이에 기계를 메모리에 두므로 되살리기는 드물다.

## 8. 검증 (Harness First)

정답이 정해진 입력:

- DOS: PIT 채널 2 를 모드 3, 카운트 1193 으로 둔 COM 프로그램이다(1000.15Hz).
  - ocaml-dos `test/dos_audio_machine_test` 의 프로그램과 같은 바이트다. 시험 안에서 바이트로 만든다. 게임 미디어가 필요 없다.
- MSX(코어 준비 뒤): PSG 채널 A 에 음 주기를 쓰는 작은 ROM. OPLL 은 ocaml-msx 의 `test/ym2413/events.txt` 와 NukeYKT 기준값.

검사. 모두 값이 정해진 것이다.

1. 머리: RIFF/WAVE, PCM, 모노, 16비트, `rate` = 49,716, data 길이 = `samples` × 2.
2. 음: 직류를 뺀 표본에서 0.5초에 부호가 1000±2번 바뀐다. ocaml-dos 1단계 기준과 같다.
3. 나눠 가도 같다: 같은 걸음을 한 번에 간 것과 k 번에 나눠 간 것의 토막을 이으면 sha256 이 같다.
4. 코어와 같다: masc 토막을 이은 바이트가, 같은 프로그램을 `Dos_machine` 으로 직접 돌려 `take_audio` 로 받은 바이트와 같다. 기준값을 저장하지 않는다. 시험이 그 자리에서 만든다.
5. 기계 길: 소리를 켠 실행과 끈 실행의 걸음 수, `elapsed_cycles`, 화면 digest 가 같다.
6. 이어짐: 다음 토막의 `first_sample` = 앞 토막의 `first_sample + samples`.
7. 조용한 수: `Silent` 이고 `evidence/*.wav` 파일 수가 늘지 않는다.
8. 큰 수: 한도를 넘는 수 뒤에도 화면이 바뀐다. 토막의 `first_sample` 이 잘린 몫만큼 뒤에 있다.
9. 경로: 지금 표시는 200, 지난 표시는 409, `Silent` 는 404, 권한이 없으면 401·403 이다. Player bearer 로 받는다. 받은 바이트의 sha256 이 그 표시의 마지막 사건의 sha256 과 같다.
10. 브라우저(scratch 서버, ego-browser):
    - 켜기 전: AudioContext 가 없고 `sound.wav` 요청이 0번이다.
    - 켜고 한 수 뒤: 요청 1번, 버퍼 `sampleRate` 49,716, `length` = `samples`.
    - AnalyserNode 로 잰 가장 큰 주파수 칸이 1000Hz 를 담는다.
    - 증거는 PR 본문에 둔다.

나눈 책임:

- 소리가 맞는지는 코어 저장소가 시험한다(ocaml-dos RFC 0006 단계별 확인, ocaml-msx 의 YM2413 시험).
- masc 는 길을 시험한다. 바이트가 바뀌지 않고, 빠지지 않고, 이어지는지 본다.
- 화면 문구는 시험하지 않는다(헌장 `build_and_ci`).

## 9. 단계

| 단계 | 내용 | 확인 |
|---|---|---|
| S0 | 측정만 한다. 운영 DOS 호출의 `elapsed_cycles` 하루치, MSX 호출의 프레임 수, 목표 게임이 고르는 소리 장치 | 수마다의 게스트 초 p50·p95·최대, 그것으로 본 수당·시간당 바이트 표 |
| S1 | DOS 워커와 lane: `start_audio` 두 자리, 표시별 토막, `sound` 합, `audio/wav` artifact, `lane-wav` blob | §8 의 1~8 |
| S2 | 서버 경로 `sound.wav` | §8 의 9 |
| S3 | 대시보드 관전 화면과 Play 페이지의 켜기·틀기 | §8 의 10 |
| S4 | (ocaml-dos) RFC 0006 5단계 OPL2 합성. 그 뒤 masc 가 pin 을 올린다 | ocaml-dos 5단계 기준. masc 는 §8 의 1, 3~6 을 AdLib 시험 프로그램으로 다시 돌린다. 삼국지3 제목 화면까지 간 수의 토막이 `Clip` 이고 RMS 가 0 보다 크다 |
| S5 | (ocaml-msx) P3: PSG 합성, OPLL 연결, 꺼내는 함수. 그 뒤 masc MSX 워커가 S1 과 같은 일을 한다 | PSG 음 주파수, OPLL 의 NukeYKT 창 비교, masc §8 의 1, 3~9 |

- S1~S3 은 masc 의 native stack 하나다. 층마다 PR 하나다.
- S4·S5 는 코어 저장소의 일이다.

## 부록. 근거 위치

masc (`c6acd3f89b5`):

- `lib/dos_lane/dos_lane.ml` 112, 191, 236-248, 274, 347-348, 460-477, 632-697, 1259-1260, 1721-1722행
- `lib/dos_tools/dos_machine_tools.ml` 100행
- `lib/msx_lane/msx_lane.ml` 53-58, 475, 565-574, 1024, 1116행
- `lib/dos_worker/dos_addon_worker.ml` 73-79, 330-385행
- `lib/msx_worker/msx_addon_worker.ml` 108-151, 211-218행
- `lib/machine_observation_packet/machine_observation_packet.ml` 35-60행
- `lib/lane_addon/lane_addon_packet.ml` 17-31행
- `lib/lane_addon/lane_addon_store.ml` 126-160행
- `lib/lane_addon/lane_addon_runtime.ml` 689-697, 2854-2880행
- `lib/lane_addon/lane_addon_sources.ml` 453-500행
- `lib/server/server_routes_http_routes_lane_addons.ml` 365-395, 429-534, 600-645, 992행
- `lib/server/server_routes_http_routes_machine_stream.ml` 5-6, 126-155행
- `lib/server/server_routes_http_routes_play_page.ml` 166-174, 1020-1045, 1119-1150행
- `lib/server/server_routes_http_routes_voice.ml` 1-27, 55-69행
- `lib/server/server_websocket_upgrade.mli` 1-3행, `lib/server/server_h2_gateway.mli` 1-3행
- `lib/route_access.mli` 20-22, 57-66행, `lib/auth_gate.ml` 154-162행
- `lib/machine_configuration/machine_configuration.ml`, `lib/machine_addon_host.ml` 87-96행
- `addons/dos-machine/lane.toml` 30행, `addons/msx-machine/lane.toml` 31행
- `dashboard/src/workspaces/runtime/machine-spectator.ts` 39-52, 107-137, 187-236행
- `dashboard/src/components/common/alphatab-score.ts` 652-720행
- `docs/guides/machine-addon-state.md` 46-72행, `scripts/machines/SANGOKUSHI.md` 184-186행

ocaml-dos (`7cdb64b`):

- `docs/rfc/0006-audio-output.md` 전체, 68행
- `lib/dos_audio.mli`, `lib/dos_audio.ml` 3, 74, 111-113행
- `lib/dos_ports.ml` 23-30, 108, 458-485행, `lib/dos_ports.mli` 127-141행
- `lib/dos_machine.ml` 77-78행, `lib/dos_machine.mli` 26-32, 73-107, 267-277행
- `lib/dos_opl.mli` 1-14행, `lib/cpu86_exec.ml` 14-16행
- `README.md` 535-547, 610-643, 752-755행
- `test/dos_audio_machine_test/dos_audio_machine_test.ml`

ocaml-msx (`581da90`):

- `lib/msx.mli` 7, 42, 181-185행, `lib/msx.ml` 7, 211-212, 923-924행
- `lib/ym2413.mli` 1-9행, `lib/dune`
- `test/ym2413_test.ml`, `test/ym2413/nukeykt.txt`
- `ROADMAP.md` 26, 38, 58행
