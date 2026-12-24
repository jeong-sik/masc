---
rfc: "keeper-reads-cubase-projects-and-their-waves"
title: "Keeper 가 Cubase 프로젝트와 그 파형을 읽고 새 파트를 제안한다"
status: Draft
created: 2026-12-05
updated: 2026-12-05
author: claude
supersedes: []
superseded_by: null
related: []
---

# Keeper 가 Cubase 프로젝트와 그 파형을 읽고 새 파트를 제안한다

## 0. 요약

음악가가 Music Studio 에서 Cubase 프로젝트(`.cpr`)를 열면 편곡 화면이 보인다. 트랙, 템포, 박자, 이벤트, MIDI 음표, 음소거, fade, 색, 파형이 나온다(stack #57206). 그런데 이 내용은 그 기기의 브라우저나 TUI 안에만 있다.

- Keeper 는 워크스페이스 음악 라이브러리의 프로젝트만 도구로 읽는다. CPR 은 라이브러리에 들어가지 않는다.
- 파형은 음악가가 프로젝트 폴더를 골라야 그려진다. 라이브러리 WAV 프로젝트의 파형도 Keeper 에게는 나가지 않는다.
- 그래서 "이 곡의 베이스 트랙 8마디를 듣고 드럼을 붙여 줘" 같은 일을 Keeper 와 같이 할 수 없다.

바꾸는 것은 넷이다.

1. CPR 을 라이브러리 프로젝트(kind `cubase`)로 넣는다. 원본 CPR, CPR 의 MIDI 파트를 옮긴 backing MIDI, 편곡 요약을 저장한다. CPR 파일은 고치지 않는다.
2. MASC host 가 CPR 이 가리키는 오디오 파일을 읽을 수 있으면 파형 요약을 만들어 둔다. Studio 는 그것으로 그린다. 읽지 못한 파일만 지금처럼 폴더를 골라 그린다.
3. Keeper 도구:
   - `music_inspect` 가 `cubase` 프로젝트를 연다.
   - 새 `music_read_events` 가 트랙의 이벤트를 읽는다(오디오 이벤트, 파트, 마커와 그 음소거·fade·볼륨·색).
   - 새 `music_read_waveform` 이 오디오 이벤트 구간의 파형 요약을 읽는다.
4. 편곡 요청(#57125)을 `cubase` 프로젝트에 건다. Keeper 는 MIDI 트랙의 음표와 오디오 트랙의 파형을 읽고 새 MIDI 파트를 제안한다. 음악가가 들어 보고 적용하면, 그 파트는 `cubase` 프로젝트에 더해진다. MIDI 로 내보내 Cubase 에 넣을 수 있다.

사용자가 정한 것(2026-12-05):

- CPR 은 Studio 에서 "라이브러리에 넣기" 를 눌러야 들어간다. 여는 것만으로는 저장하지 않는다.
- 같은 CPR 을 다시 넣으면 같은 프로젝트의 새 revision 이 된다. 적용한 파트와 Keeper 권한은 남는다.
- host 는 CPR 이 가리키는 오디오 파일을 §2.3 의 제한 안에서 읽는다.

사용자가 정한 것(2026-12-06):

- iCloud Drive 처럼 내려받지 않은 파일은 읽지 않고 그렇다고 표시한다. 열면 내려받기가 시작되기 때문이다.

## 1. 지금 구조 (main 0cf7efaaa87, CPR reader 는 stack #57206)

### 1.1 Keeper 도구

- `addons/music-studio/lane.toml` 12행이 도구 일곱 개를 내보낸다.
  - 내보내는 도구: `music_projects`, `music_inspect`, `music_read_notes`, `music_add_phrase`, `music_edit_audio`, `music_get_arrangement`, `music_propose_arrangement`.
  - 응답 한도는 256 KiB 다(22행).
- 도구 schema 와 설명은 `lib/music_studio_worker/music_studio_tools.ml` 에 있다.
- worker 는 Keeper 호출을 받으면 권한 DB(`lib/music_studio_worker/music_studio_access.ml`)에서 그 Keeper 가 그 프로젝트를 초대받았는지 본다. 그다음 Node 자식 `studio-action.mjs` 에 넘긴다.
- `studio-action.mjs` 의 `project`(38~50행)가 Keeper 가 보는 모양을 만든다.
  - WAV 프로젝트는 sample rate, channels, frames, edit 만 낸다(39~42행). 파형은 내지 않는다.
  - 다른 프로젝트는 트랙과 음표 수를 낸다.
- 쪽(page)은 20개나 60 KiB 까지다.

### 1.2 라이브러리

- 프로젝트는 `<base>/.masc/music/projects/studio-<uuid>/` 에 있다.
  - `info.json`: id, kind, 제목, 원본 이름.
  - `document.json`: 지금 revision.
  - `revision-<sha256>`: 각 revision.
  - `original`: 원본 파일.
  - `backing.mid`: 원본을 옮긴 MIDI.
  - `waveform.json`: WAV 만.
- kind 는 `gp | midi | phrase | dawproject | audio` 다섯이다(`tools/alphatex/studio-command.mjs` 51행). `studioList` 는 모든 프로젝트의 metadata 를 읽으므로, 모르는 kind 가 하나라도 있으면 목록 전체가 실패한다.
- 가져오기는 확장자로 갈린다(같은 파일 113~118행). `.wav` 는 audio, 나머지는 `importBacking` 이 MIDI 로 옮긴다.
- Dashboard 는 base64 JSON 으로 올린다. HTTP 본문은 기본 20 MiB 다(`lib/http_server_eio.ml` 440행).

### 1.3 CPR 은 기기 안에만 있다

- Dashboard 의 Studio 는 `.cpr` 을 브라우저에서 읽어 편곡 화면을 그린다. 아무것도 올리지 않는다(`studio.mjs` 파일 입력 처리).
- TUI 는 `readStudioCpr` 로 경로에서 읽어 목록을 보인다(`studio-tui-commands.mjs`).
- 남는 것은 `cpr_open` 진단 한 줄뿐이다.

### 1.4 파형

- WAV 프로젝트는 가져올 때 최대 1024쌍의 최솟값·최댓값을 `waveform.json` 에 둔다. `op: 'waveform'` 이 구간을 다시 계산한다(`studio-command.mjs` 209~211행).
- CPR 편곡 화면(stack #57205 이후)은 음악가가 고른 폴더에서 파일을 찾는다.
  - 클립 이름으로 찾고, Cubase 가 저장한 폴더를 우선한다(`cubase-audio.mjs` 의 `indexFiles`, `matchClipFile`).
  - 128 프레임마다 최솟값·최댓값을 두고 4배씩 거친 단계를 쌓는다(`filePeaks`).
  - 읽을 수 있는 형식은 무압축 WAV, RF64/BW64, AIFF/AIFC 다.
- CPR 은 클립마다 파일 이름과 Cubase 가 저장한 폴더(절대 경로)를 가진다(`cubase-timeline.mjs` 의 `readClip`).

### 1.5 편곡 요청 (#57125)

- 음악가가 트랙에서 마디 구간을 고르고 Keeper 와 지시를 적는다. 그러면 operator `request_arrangement` 가 요청을 저장한다(`lib/music_studio_worker/music_studio_arrangements.ml`).
- Keeper 는 `music_get_arrangement` 로 구간의 음표, 템포·박자, 마디를 읽는다. 그리고 `music_propose_arrangement` 로 새 멜로디 MIDI 파트 하나를 낸다.
- 음악가는 원곡 구간과 제안을 넣은 구간을 들어 본 뒤 적용하거나 버린다.
- audio 프로젝트와 native MIDI 는 거절한다. CPR 은 라이브러리에 없어서 걸 수 없다.

## 2. 설계

### 2.1 kind `cubase`

가져오기: `op: 'import'` 에 `.cpr` 이 오면 `createProject` 가 `cubase` 프로젝트를 만든다.

| 파일 | 내용 |
|---|---|
| `original` | CPR 바이트 그대로 |
| `backing.mid` | SMF type 1, 480 PPQ. 템포 맵, 박자, CPR 의 MIDI·악기 트랙마다 한 트랙. 음표는 파트 시작 − offset + 음표 위치의 절대 tick 이고, 음소거한 파트의 음표는 넣지 않는다 |
| `waves/` | 클립 파일마다 파형 요약(§2.3) |
| `info.json` | kind `cubase`, 제목, 원본 이름, CPR reader 가 partial 이면 `warnings` |
| `document.json` | 다른 kind 와 같다. 더한 파트(Keeper 가 제안해 적용한 것)가 들어간다 |

- CPR 읽기는 Studio 가 쓰는 `cubase-project.mjs` 를 Node 에서 그대로 쓴다. TUI 가 이미 그렇게 쓴다.
- 템포 ramp 는 SMF 에 없다. 16분음표마다 템포 이벤트로 끊어 옮기고, 그 사실을 `warnings` 에 적는다.
- kind 목록에 `cubase` 를 더한다. companion 과 worker 는 설치기가 함께 바꾸므로 옛 companion 이 새 kind 를 만나는 일은 설치 중에만 생긴다. 그 사이 목록이 실패하는 것은 받아들인다.

다시 넣기: 요청이 `project_id` 를 가지면 그 `cubase` 프로젝트의 새 revision 을 만든다.

- `original`, `backing.mid` 를 바꾸고, `document.json` 의 더한 파트는 그대로 둔다.
- revision 은 지금처럼 compare-and-swap 으로 올린다. 그사이 다른 저장이 있었으면 conflict 다.
- Studio 는 같은 원본 이름의 `cubase` 프로젝트가 있으면 "새 revision 으로 넣기" 와 "새 프로젝트로 넣기" 를 묻는다.

Studio:

- CPR 을 열면 지금처럼 기기 안에서 보이고, 위에 "라이브러리에 넣기" 버튼이 있다.
- 라이브러리의 `cubase` 프로젝트를 열면 `original` 을 받아 같은 편곡 화면을 그린다. `waves/` 가 있으면 폴더를 고르지 않고 파형을 그린다.
- 더한 파트는 편곡 화면 아래 트랙으로 보인다. piano roll 로 고칠 수 있다.

### 2.2 편곡 요약

CPR 트랙과 이벤트의 요약이다. Keeper 와 Studio 가 같이 읽는다. 파일로 두지 않고 요청마다 `original` 에서 읽는다. 저장해 두면 reader 가 바뀐 뒤에도 옛 요약이 남는다. 같은 CPR 을 다시 넣어도 같은 해시라 바뀌지 않았다(#57481). 가장 큰 로컬 CPR 도 34 ms 에 읽힌다.


```json
{
  "ppq": 480,
  "tracks": [
    { "index": 7, "name": "Guitar", "kind": "Audio", "depth": 0, "color": "#41dbdb",
      "events": [
        { "index": 0, "type": "audio", "start_tick": 7680, "end_tick": 9600,
          "name": "Take 1", "clip": "Take_01", "file": "Take_01.wav",
          "muted": false, "layer": -1, "volume_db": 0, "fade_in_s": 0.004, "fade_out_s": 0.004,
          "color": null, "wave": "c3" }
      ] }
  ],
  "markers": [ { "start_tick": 7680, "name": "B" } ],
  "complete": { "track_list": true, "timeline": true }
}
```

- 이벤트 위치는 tick 이다. 길이는 템포 맵으로 tick 으로 옮긴다. 오디오 이벤트의 offset 은 초로 같이 둔다.
- 공유 파트의 복사본은 이벤트마다 적고, 음표는 backing 에만 있다.
- 오디오 파트 안의 이벤트는 그 파트 이벤트 아래 `events` 로 둔다.
- `wave` 는 `waves/` 의 클립 키다. 파일을 못 찾았으면 없다.

### 2.3 파형 요약

host 가 읽는 파일은 이렇게 제한한다.

- CPR 의 클립이 가리키는 파일만 읽는다. 그 목록(폴더, 파일 이름, 샘플 주기)은 명령마다 저장한 CPR 에서 구한다. 따로 저장하지 않으니 CPR 하나만 기준이다. 로컬 205개 중 가장 큰 CPR(10.2 MB)도 34 ms 에 읽힌다.
- 후보는 클립의 폴더 + 파일 이름이다. TUI 로 넣었으면 CPR 이 있는 폴더의 `Audio/` + 파일 이름도 후보다. 옮긴 프로젝트를 열면 Cubase 도 프로젝트 폴더의 `Audio/` 에서 찾았다(2026-12-05, 복사본으로 확인).
  - CPR 폴더는 프로젝트마다 `cpr-folder.json` 에 둔다. 같은 CPR 을 Dashboard 로 넣은 뒤 TUI 로 다시 넣어도 폴더가 남는다. 다른 이름으로 저장해도 따라간다.
- 확장자가 `.wav`, `.wave`, `.aif`, `.aiff` 인 일반 파일만 읽는다. 파일 이름에 경로 구분자가 있거나 클립 폴더가 상대 경로면 읽지 않는다. 파일 자체가 symlink 면 읽지 않는다(`lstat` 후 `O_NOFOLLOW` 로 연다). 거쳐 가는 폴더의 링크는 따라간다. CPR 이 어느 폴더든 가리킬 수 있으니 막아도 얻는 것이 없다.
- 헤더를 읽지 못하면 `unreadable` 이다. 요약하기에 너무 긴 파일(2^31 프레임 넘게)은 헤더만 보고 거절한다.
- 내려받지 않은 파일은 열지 않고 `remote` 로 답한다. 다른 후보에 내려받은 사본이 있으면 그것을 읽는다. Node 는 macOS 의 dataless 표시를 읽지 못한다. 그래서 크기가 0 보다 크고 할당된 블록이 0 인 파일로 가린다. 로컬 클립 파일 2,700개에서 두 값이 모두 맞았다.
- 오디오를 복사하지 않는다. 남기는 것은 요약뿐이다.
- 읽을 경로를 주는 요청은 없다. 명령은 CPR 이 저장한 (폴더, 이름)을 받고, host 는 그 짝이 클립 목록에 있을 때만 받는다. 번호로 부르면 도중에 CPR 을 다시 넣었을 때 다른 파일을 가리킨다. Dashboard 와 TUI(operator)가 부른다.

명령:

- `{ op: 'waves', id }`: 파일 목록과 요약이 있는지.
- `{ op: 'waves', id, folder, file }`: 한 파일의 요약. 없거나 파일의 크기·수정 시각이 바뀌었으면 그 자리에서 만든다. 바뀐 파일이 읽히지 않으면 옛 요약을 주지 않는다. 파일이 사라졌거나 내려받지 않은 상태면 남은 요약을 준다.
- `{ op: 'put_waves', id, folder, file, data }`: Studio 가 고른 폴더로 만든 요약. 클립의 샘플레이트, 그리고 host 가 아는 그 파일의 크기와 맞아야 남긴다. 크기는 host 의 사본에서 읽는다(내려받지 않은 파일도 `lstat` 이 크기를 안다). 사본이 없으면 남은 요약의 크기를 쓴다. 그래서 다른 곡 폴더의 같은 이름 파일은 거절된다.

파일 하나씩 부르는 까닭은 읽는 시간이다. host 는 초당 약 100 MB 를 읽는다. 10분짜리 스테레오 24비트 파일이 1.8초다. 가장 큰 로컬 프로젝트는 처음에 약 17초다. 한 요청에 몰면 가져오기가 그만큼 멈춘다.

요약의 꼴:

- 클립 파일마다 `waves/<sha256(폴더, 파일 이름)>.bin` 을 둔다.
  - 머리: sample rate, frames, channels, 블록 크기 1024 프레임, 만든 파일의 크기와 수정 시각.
  - 본문: 블록마다 채널을 합친 최솟값·최댓값 Int16 두 개, RMS UInt16 하나, 가장 큰 샘플이 놓인 블록 안 프레임 UInt16 하나, 8 바이트.
- 16비트는 약 -90 dB 까지 남긴다. 8비트면 -42 dB 아래가 모두 0 이 되어 Keeper 가 잔향과 무음을 가르지 못한다.
- 피크 프레임이 없으면 Keeper 가 클릭의 위치를 블록 단위(21 ms)로만 안다. 로컬 클릭 트랙을 16분음표 한 칸씩 읽었을 때, 클릭의 피크가 박 앞 칸에 나왔다. 클릭은 박 위치를 버림한 프레임에서 시작하고(16개 중 16개), 블록은 그보다 앞의 소리까지 담기 때문이다.
- 48 kHz 오디오 1분이 블록 2,813개, 22 KB 다. 로컬 205개 프로젝트에서 6 바이트 블록일 때 요약이 가장 큰 프로젝트가 2.2 MB 였으니, 8 바이트면 약 3 MB 다.
- 브라우저에서 폴더를 고른 경우 Studio 가 같은 꼴로 만들어 `put_waves` 로 올린다. host 가 읽지 못한 파일의 요약이 그렇게 채워진다.
- Studio 의 확대 화면은 고른 폴더가 있으면 128 프레임 단계를 쓴다. 저장된 요약은 1024 프레임 단계라 많이 확대하면 거칠다. 같은 화면을 두 방식으로 그려 보면 520,460 픽셀 중 127~164 픽셀이 다르다.

### 2.4 Keeper 도구

| 도구 | 입력 | 출력 |
|---|---|---|
| `music_inspect` | `project_id` | `cubase` 면 위와 같은 트랙 목록(MIDI 트랙은 `music_read_notes` 로 읽는 id), 그리고 `cubase: { track_count, event_count, waves: { ready, missing }, warnings }` |
| `music_read_events` | `project_id`, `revision`, `track_index`, 선택 `start_tick`·`end_tick`, `offset` | 그 트랙의 이벤트 쪽. §2.2 의 칸 그대로 |
| `music_read_waveform` | `project_id`, `revision`, `track_index`, `start_tick`, `end_tick`, `columns`(1~256) | 열마다 `{ tick, peak_db, rms_db }`. 그 트랙에서 실제로 들리는 소리다. 겹친 이벤트는 위에 있는 것만 들리고, 이벤트 볼륨과 fade 를 곱한다. 위아래는 Cubase 가 이벤트마다 저장한 layer 로 정하고, 같으면 목록에서 나중 것이 위다. 음소거한 이벤트는 무음이고, 위에 있으면 아래도 가린다. 오디오 파트는 위에 있으면 창 전체로 아래를 가리고, 음소거한 파트는 아무것도 가리지 않는다(#57481). crossfade 로 이은 두 이벤트는 겹친 구간에서 함께 소리 나고, 그 칸은 두 피크와 두 RMS 를 진폭으로 더한 상한을 `crossfade` 와 함께 낸다. 요약이 없는 파일은 §2.3 의 제한 안에서 그 자리에서 만든다. 읽지 못한 파일의 구간은 `missing`·`remote` 처럼 까닭을 적는다 |

- 세 도구 모두 지금처럼 초대받은 Keeper 만 쓸 수 있다.
- `music_read_waveform` 은 수로 준다. 이미지는 주지 않는다. Keeper 는 수로 박자 위치, 무음, 커지는 곳을 찾는다.
- 256열 × 세 수는 10 KB 안이다.

### 2.5 편곡 요청

- `request_arrangement` 가 `cubase` 프로젝트를 받는다. 원본 트랙은 MIDI 트랙(`part_id`)이거나 오디오 트랙(`track_index`)이다.
- 오디오 트랙이면 `music_get_arrangement` 의 `source` 에 음표 대신 구간의 이벤트를 넣는다. Keeper 는 `music_read_waveform` 으로 그 구간을 듣듯이 읽는다.
- 제안은 지금처럼 새 MIDI 파트다. 드럼 파트(`percussion: true`)도 받는다. `music_add_phrase` 는 이미 받고, 제안만 막혀 있다.
- 들어 보기는 backing MIDI 와 제안을 같이 튼다. 오디오 트랙은 Studio 에서 들리지 않는다(§4).
- 적용하면 `document.json` 에 파트가 더해진다. Studio 의 "MIDI 내보내기" 로 받아 Cubase 의 File > Import > MIDI File 로 넣는다.

## 3. 단계

각 단계는 PR 하나이고 앞 단계 위에 쌓는다. CPR reader stack #57206 이 먼저 들어간다.

1. kind `cubase`. 가져오기(Dashboard 버튼, TUI `:import`), `backing.mid`, 편곡 요약, 다시 넣기를 만든다. Studio 가 라이브러리의 `cubase` 프로젝트를 연다. `music_inspect`·`music_read_notes` 가 그 MIDI 트랙을 읽는다.
   → 확인: 로컬 CPR 205개를 넣는다. backing 의 음표 수가 reader 의 음소거 안 한 음표 수와 같은지, 원본이 바이트 그대로인지 본다.
2. `music_read_events`.
   → 확인: Cubase DAWproject 두 개와 이벤트 위치·길이·이름·음소거·fade·색을 견준다(§1 의 비교 도구).
3. host 파형 요약, `waves/`, `put_waves`, Studio 가 저장된 요약으로 그리기.
   → 확인: 로컬 프로젝트에서 클립을 찾은 수, 거절한 경로 시험(목록 밖, symlink, 다른 확장자, 깨진 헤더).
   → 결과(2026-12-06): 205개 프로젝트, 파일 8,013개 중 477개를 읽었고 7,160개는 내려받지 않은 파일, 376개는 찾지 못했다. 실패 0. 호출마다 3초 안이다. 돌린 뒤에도 dataless 파일은 그대로였다.
4. `music_read_waveform`.
   → 확인: 클릭 트랙처럼 박이 알려진 오디오에서 열의 최댓값이 박 위치에 오는지 본다.
   → 겹침 확인(2026-12-06, #57481): 복사한 프로젝트에서 클릭 이벤트 둘을 겹치고 Cubase Audio Mixdown 을 네 번 냈다.
     - 위아래는 목록 순서가 아니라 이벤트 꼬리의 부호 있는 정수(layer)가 정한다. Move to Back 은 -2, Move to Front 는 0 으로 바꿨다. 편집으로 만든 이벤트는 -1 이다.
     - 음소거한 이벤트를 위에 두면 그 구간이 조용해진다.
     - 파트도 속성 목록 뒤에 layer 를 둔다. 이벤트 하나를 파트로 만들고 창을 그 이벤트 너머로 늘이자, 맨 앞(1)의 파트는 빈 자리까지 아래 이벤트를 가렸다. 음소거하자 아무것도 가리지 않았고, 맨 뒤(-2)로 보내자 위 이벤트가 소리 났다.
     - 저장한 여섯 상태를 4박마다 읽은 피크가 mixdown 과 모든 창에서 같다. 고치기 전 코드는 이벤트 상태 하나와 파트 상태 둘을 틀렸다.
   → 결과(2026-12-06): 로컬 클릭 트랙 전체를 16분음표 한 칸씩 읽었다. 543박 모두 박 칸에 피크가 있고, 다른 칸에는 없다. 칸은 첫 순간이 놓인 프레임부터 센다. 블록보다 좁은 칸은 블록 안 위치를 가릴 수 없어서, 닿는 블록을 모두 센다.
5. 편곡 요청을 `cubase` 프로젝트에 건다. 오디오 트랙 원본과 드럼 제안을 받는다.
   → 확인: 실제 Keeper 하나에 로컬 CPR 의 구간을 요청해 제안·들어 보기·적용까지 간다.

## 4. 남는 한계

- Studio 에서 오디오 트랙은 들리지 않는다. 오디오를 라이브러리에 복사하지 않기 때문이다. 들어 보기에 오디오가 필요하면 다음 RFC 다.
- 저장된 파형 요약은 1024 프레임 단계다. Keeper 가 그보다 잘게 읽을 일은 아직 없다.
- 템포 ramp 는 16분음표 단위로 끊긴다.
- crossfade 구간의 레벨은 상한이다.
  - Cubase 로 확인한 동작(2026-12-06): crossfade 로 이은 두 이벤트는 겹친 구간에서 함께 소리 나고, 각자 fade 를 곱해 더해진다. CPR 에는 나중 이벤트의 `vPFC` 속성에 앞 이벤트를 가리키는 참조로 들어 있다. 로컬 205개 중 56개 프로젝트에 40,453개가 있다.
  - 요약으로는 두 소리가 얼마나 같이 움직이는지 모른다. 그래서 두 소리가 같이 움직인다고 보고 더한 값을 낸다.
  - 클릭 두 테이크의 mixdown 은 피크가 모든 박에서 같았다. RMS 는 클릭이 다른 박에서 최대 2.7 dB 낮았다. 에너지를 더하면 다른 박에서 최대 3.2 dB 낮게 읽는다.
  - Cubase 로 확인하지 않은 모양은 레벨을 내지 않고 `unread`(status `crossfade`)로 둔다. 음소거한 이벤트가 낀 crossfade, 같은 구간에 세 번째로 이은 이벤트, 두 이벤트 사이 layer 에 낀 다른 이벤트다. 로컬 40,453쌍 중 28쌍이다.
- 브라우저와 MASC host 가 다른 기기면 host 는 오디오 파일을 읽지 못한다. 그때는 폴더를 골라 `put_waves` 로 올린다.
- 내려받지 않은 파일은 Finder 에서 내려받기 전까지 파형이 없다. 로컬에서는 클립 파일의 89% 가 그렇다.
- 파일 내용이 바뀌어도 크기와 수정 시각이 같으면 남은 요약을 쓴다.
- 이전 revision 도 지금 파일의 요약을 본다. 요약은 revision 이 아니라 프로젝트에 붙는다.
- CPR reader 가 partial 이면(코드 이벤트, 모르는 이벤트) 읽은 것만 넣고 `warnings` 에 적는다.
