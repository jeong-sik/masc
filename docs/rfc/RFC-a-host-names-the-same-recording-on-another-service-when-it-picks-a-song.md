---
rfc: "a-host-names-the-same-recording-on-another-service-when-it-picks-a-song"
title: "진행자가 곡을 고를 때 다른 서비스의 같은 녹음을 함께 적는다"
status: Draft
created: 2026-12-18
updated: 2026-12-18
author: claude
related: []
---

# RFC: 진행자가 곡을 고를 때 다른 서비스의 같은 녹음을 함께 적는다

§1 의 「지금」은 main `8d8b66f0d4e`(2026-12-18) 기준이다.

## 0. 요약

운영자가 2026-12-17 20시에 수신기 페이지에서 Apple Music 을 연결했다. 그 뒤로 Apple Music 으로 나온 곡이 없다.
진행자가 고르는 곡은 거의 YouTube 곡이다. 곡 하나는 출처를 하나만 가진다.
그래서 YouTube 곡이 나오는 동안 페이지는 Apple Music 으로 바꿔 틀 곡을 모른다.

이 RFC 는 진행자 Keeper 가 곡을 고를 때 다른 서비스의 같은 녹음을 함께 적게 한다.

- 곡을 고르는 네 도구에 `same_recording` 칸을 더한다. 값은 `radio_search` 가 보여 준 카탈로그 곡 ID 다.
- 같은 녹음인지는 진행자가 판단한다. 방송국은 제목이 비슷한지, 채널 이름이 공식인지 보지 않는다.
- 방송국은 넷만 확인한다. 카탈로그에 있는 곡인지, 고른 곡과 다른지, Apple Music·YouTube 곡이 출처마다 하나인지, 길이 차이가 `station.toml` 의 값 안인지.
- 짝은 그 고르기 하나에만 붙는다. 다음에 같은 곡을 고르면 다시 적는다.
- 페이지는 바꾸지 않는다. 지금 `[[recordings]]` 짝을 트는 길을 그대로 쓴다.

## 1. 지금 구조

- 곡 행(`addons/radio/store.py` 의 `tracks`)은 `id`·`source` 하나를 가진다. YouTube 곡의 id 는 영상 ID, Apple Music 곡은 `apple:<숫자>` 다.
- 진행자가 곡을 고르는 길은 넷이다.
  - `radio_speak` 의 `track_id`: 곡 소개와 함께 고른다. 방송국 쉼(`uses_station_breaks`)이 있는 방송국은 이 길만 쓴다(`air.py` 의 `play_track` 이 소개 없는 고르기를 거절한다).
  - `radio_play`: 소개가 있으면 `speak` 로 넘긴다.
  - `radio_standby_reply` 의 `track_id`: 대기 제안에 곡으로 답한다.
  - `radio_script_revise` 의 `reselect`: 검수 중인 원고의 곡을 `replacement_track_id` 로 바꾼다.
- 즉흥 소개(`ad_lib`)는 곡 구간을 바로 대기열에 넣는다. 원고 소개(`scripted`)는 원고에 곡을 두었다가, 검수가 끝나 대기열에 들어갈 때 곡 구간을 만든다(`script_desk.py` 의 `commit`, `radio_scripts.track_segment_id`). 그때 부르는 쪽은 진행자가 아니라 편집자다.
- 같은 녹음의 다른 출처는 운영자가 `station.toml` 의 `[[recordings]]` 에만 적는다(`models.py` 의 `_recordings`). 지금 운영 방송국에는 0개다.
- `/on-air` 는 지금 곡과 같은 `[[recordings]]` 묶음의 다른 곡을 `track.alternatives` 로 보낸다(`web.py`, `store.other_recordings`). 이때 카탈로그 길이(초 단위)가 지금 곡과 같은 곡만 보낸다(`store._recording_sets`). `addons/radio/README.md` 도 받는 쪽이 초 단위 길이가 다른 짝을 건너뛴다고 적는다(「The receiver skips alternatives whose duration in whole seconds differs」). `README.ko.md` 는 이 절을 영문 README 로 넘긴다.
- 페이지(`site/listening.js` 의 `options`)는 `alternatives` 의 Apple Music 곡을 Apple 을 연결한 청취자에게 튼다. 탭이 숨어 있으면 Automatic 에서도 YouTube 를 건너뛰고 Apple 로 간다(`skipVideo`). YouTube 임베드는 숨은 탭에서 틀 수 없다.
- 거꾸로 Apple Music 곡에 같은 녹음의 YouTube 영상이 붙으면, Apple 을 연결하지 않은 청취자는 그 영상을 듣는다(`fallbackVideo`).
- 페이지는 짝의 길이를 비교하지 않는다. 곡 칸은 고른 곡의 길이를 따르고, MusicKit 은 칸의 지금 위치로 건너뛴다. 짝이 더 길면 칸 끝에서 잘리고, 더 짧으면 그만큼 조용하다.
- #59428(2026-12-14)은 방송국이 제목·채널 이름·넉넉한 길이 허용치로 짝을 짓던 코드와 카탈로그의 `fallback_video` 칸을 지웠다. 다른 녹음(리마스터·라이브)을 묶었기 때문이다. 그 뒤로 짝은 `[[recordings]]` 뿐이다.

## 2. 무엇이 문제인가

2026-12-18 10:30 KST 기준 72시간 운영 기록(`segments`·`tracks`·`listener_hours`)이다.

| 항목 | 값 |
|---|---|
| 방송된 곡 | YouTube 464회(275곡), Spotify 29회, Apple Music 3회 |
| YouTube 곡 중 발매 정보가 붙은 Topic 영상 | 49회(11%) |
| `[[recordings]]` 짝 | 0개 |
| Apple 을 연결한 수신기가 Apple Music 으로 들은 시간 | 0시간 |

- `prefer_auto_sources = true` 라서 섞인 검색은 Apple 연결 없이 틀 수 있는 곡(YouTube)을 앞에 둔다. 운영자는 2026-12-17 에 이 설정을 유지하기로 했다.
- 짝이 없으니 Apple 을 연결해도 YouTube 곡은 Apple 로 바뀌지 않는다. 숨은 탭에서는 YouTube 를 틀 수 없다.
- Topic 영상만 발매 정보로 정확히 맞추면 11% 만 늘어난다. 나머지는 뮤직비디오와 라이브 세션이다. 이것들은 Apple 앨범판과 다른 녹음인 경우가 많다.

## 3. 결정

운영자는 2026-12-18 에 「진행자가 같은 녹음이라 지정」을 골랐다.

- 같은 녹음인지 아는 쪽은 곡을 고르는 진행자다. 진행자는 영상 제목, 채널, 길이, 검색이 보여 준 Apple 곡의 앨범을 함께 본다.
- #59428 이 막은 것은 방송국 코드의 추측이다. 진행자의 선언은 누가, 언제, 어느 곡에 대해 적었는지 남는다.
- 진행자가 틀리면 Apple 을 연결한 청취자에게 다른 판이 나간다. 운영자는 이 위험을 받아들였다.

## 4. 설계

### 4.1 `same_recording` 칸

곡을 고르는 네 도구(`radio_speak`, `radio_play`, `radio_standby_reply`, `radio_script_revise` 의 `reselect`)에 선택 칸 하나를 더한다. 곡 ID 가 있을 때만 받는다.

```json
"same_recording": {
  "type": "array",
  "items": {"type": "string", "maxLength": 128},
  "minItems": 1,
  "maxItems": 2
}
```

같은 ID 를 두 번 적으면 방송국이 받지 않는다. Lane Add-on 동작 스키마의 허용 키(`lib/lane_addon/lane_addon_action.ml`)에 `uniqueItems` 가 없어서, 방송국이 직접 확인한다.

도구 설명에는 한 문장만 더한다. 「같은 녹음의 다른 서비스 곡 ID 를 `radio_search` 결과에서 골라 적는다. 라이브·뮤직비디오·리마스터처럼 확실하지 않으면 적지 않는다.」

### 4.2 방송국이 확인하는 것

진행자가 도구를 부를 때 확인하고 결과를 응답으로 돌려준다. 원고는 제출할 때와 `reselect` 할 때 돌려준다. 검수가 끝나 대기열에 들어갈 때는 편집자가 부르므로 진행자가 그 결과를 보지 못한다. 그때는 같은 규칙으로 한 번 더 확인해 §4.3 의 행에 적는다.

| 확인 | 어기면 남기는 이유 |
|---|---|
| 카탈로그(`tracks`)에 있는 곡이다 | `not_in_catalog` |
| 고른 곡과 다르다 | `same_as_pick` |
| 출처가 `apple_music` 또는 `youtube` 다 | `source` |
| 출처마다 하나뿐이다. 고른 곡의 출처도 하나로 센다 | `second_of_source` |
| 고른 곡과 초 단위 길이 차이가 `same_recording_seconds` 이하다 | `length` |

- 받지 않은 ID 가 있어도 곡은 고른 대로 들어간다. 응답의 `same_recording` 에 받은 ID 와 받지 않은 ID·이유를 돌려준다. 곡 고르기를 막지 않는다.
- 출처를 둘로 묶는 이유가 있다. 페이지가 다른 출처로 트는 길은 Apple Music(MusicKit)과 YouTube 임베드뿐이다. Spotify 는 로컬 Soloist 에서 고른 곡일 때만 튼다. 로컬·보관함 파일은 운영자 선언(`[[recordings]]`, 로컬은 `local_sha256` 까지)으로만 공개 수신기에 열린다. 진행자 선언은 그 권한이 되지 않는다.
- **길이 규칙.** `[[recordings]]` 는 지금처럼 초 단위 길이가 같아야 한다. 진행자 선언은 `same_recording_seconds` 이하의 차이를 받는다. 기본값은 1초다. Apple 길이는 밀리초를 반올림하고 YouTube 길이는 yt-dlp 의 정수 초라서, 같은 마스터도 1초 어긋날 수 있다. 1초 차이는 칸 끝에서 1초 잘리거나 1초 조용한 것으로 끝난다.
- **길이를 모르는 곡.** 지금 검색은 Apple 결과에 길이(`trackTimeMillis`)가 없으면 210초로 채운다(`search.py` 의 `_safe_millis_to_seconds`). 이 값으로는 길이를 확인할 수 없다. 구현 PR 은 길이 없는 Apple 결과를 카탈로그 후보에서 뺀다.

### 4.3 저장

곡 구간 하나에 행 하나를 둔다. 짝을 적지 않은 고르기도 행을 둔다. §5 의 분모가 된다.
`CREATE TABLE IF NOT EXISTS` 로 만들어서 옛 데이터베이스를 옮기는 코드가 없다.

```sql
CREATE TABLE IF NOT EXISTS pick_recordings (
    segment_id TEXT PRIMARY KEY REFERENCES segments(id) ON DELETE CASCADE,
    track_id TEXT NOT NULL,      -- 진행자가 고른 곡
    accepted_json TEXT NOT NULL, -- 받은 ID 목록
    refused_json TEXT NOT NULL,  -- 받지 않은 ID 와 이유(§4.2 표의 이유)
    declared_by TEXT NOT NULL,
    declared_at REAL NOT NULL
);
```

- `declared_by` 는 곡을 고른 Keeper 이름이다. 즉흥 소개와 `radio_play` 는 도구를 부른 Keeper, 대기 답은 대타 진행자, 승인된 원고는 원고를 쓴 Keeper(`author`)다. 부른 Keeper 가 없으면 그 시각 진행자, 그도 없으면 기본 진행자나 `station` 이다. `declared_at` 은 행을 적은 시각, 곧 곡 구간이 대기열에 들어간 시각이다. 원고는 제출 시각이 아니라 승인되어 대기열에 들어간 시각이다.
- 행은 곡 구간을 대기열에 넣는 트랜잭션에서 적는다. 즉흥 소개, `radio_play`, 대기 답, 승인된 원고가 모두 이 자리를 지난다. 그때 카탈로그로 다시 확인한다.
- 원고 소개는 짝을 원고 사본(`copy.same_recording`)에 함께 둔다. 사본은 판마다 따로 저장된다. 승인된 원고가 대기열에 들어갈 때 사본이 그대로 `speak` 로 가서 위 행이 생긴다. 원고용 표는 따로 두지 않는다.
- `reselect` 는 옛 곡의 짝을 사본에서 지우고 새 선언만 둔다. 곡을 빼는 `drop_track` 도 짝을 지운다. 그래서 A → B → A 로 돌아와도 옛 A 의 짝이 되살아나지 않는다.
- 짝은 고르기 하나에만 붙는다. 같은 영상을 다음에 고르면 진행자가 다시 적는다.
- 카탈로그 전체에 붙이지 않는 이유: 틀린 선언이 다음 방송에 퍼지지 않는다. 지우는 도구도 필요 없다. 다시 적는 비용은 §5 로 잰다.

### 4.4 페이지까지 가는 길

- `store.other_recordings` 가 지금 곡 구간의 `pick_recordings` 행을 읽어, `track_id` 가 구간의 곡과 같으면 받은 ID 를 `[[recordings]]` 묶음 뒤에 붙인다. 묶음이 이미 가진 서비스의 선언은 붙이지 않는다. 운영자 선언이 먼저다.
- 진행자 선언은 `_recording_sets` 의 「길이가 같아야 한다」를 거치지 않는다. 대신 내보낼 때 카탈로그에서 다시 찾아 `same_recording_seconds` 로 확인한다. 그 사이 카탈로그에서 지워졌거나 길이가 바뀐 곡은 뺀다.
- `station.toml` 을 읽지 못하면 지금처럼 `[[recordings]]` 짝을 거둔다. 진행자 선언도 함께 거둔다. 길이 값을 모르기 때문이다.
- `/on-air` 의 `track.alternatives` 모양은 그대로다. 페이지 코드는 바꾸지 않는다.
- 파일 접근(`web.py`)은 `handle_media` 가 무대에 올라온 자산과 지금 칸의 `vault:` 짝을, `handle_local_track` 이 `local:` 짝을 연다. 짝은 `active_recordings` 로 찾고, 이 함수는 구간 ID 없이 `other_recordings` 를 부른다. 진행자 선언은 Apple Music·YouTube ID 뿐이라 파일 접근이 늘지 않는다.
- 검색 순위(`auto_sources`)는 카탈로그와 `[[recordings]]` 를 보므로 바뀌지 않는다.
- 구간 없이 나가는 무대 큐(stage cue)는 짝을 받지 않는다.
- `addons/radio/README.md` 의 길이 문장은 `[[recordings]]` 짝으로 좁힌다. 바로 뒤의 무대 큐 문장도 고친다. 무대 큐는 구간이 없어서 진행자 선언을 받지 않는다.

### 4.5 Rocq

모델에 넣지 않는다. 짝 선언은 방송 시계의 상태를 바꾸지 않는다. 어느 출처로 들을지는 수신기가 고르고, 방송 시계는 고른 곡의 길이대로 간다.

## 5. 측정

`addons/radio/` 에 보고서 하나를 둔다. 셋을 센다.

- **짝 비율**: `pick_recordings` 의 행 중 방송된 구간(`segments.started_at` 있음)에서, 고른 곡이 YouTube·Spotify 이고 받은 ID 에 Apple Music 곡이 있는 비율. 분모는 진행자의 고르기뿐이다. 방송국이 스스로 고른 곡(대기 채움, 예비곡, 낭독 칸 곡)은 행이 없어서 들어가지 않는다. 이 비율은 고를 때 받은 선언으로 센다. 내보낼 때 다시 확인해 빠진 짝(카탈로그 행이 지워지거나 다시 측정됨, `station.toml` 읽기 실패)은 여기 잡히지 않는다. 청취자가 실제로 들은 것은 아래 「Apple 로 들은 시간」이 잰다.
- **거른 선언**: `refused_json` 의 이유별 수, `length` 이유의 길이 차이 분포. §7 Q1 의 근거다. 원고는 승인되어 대기열에 들어간 판의 선언만 센다.
- **Apple 로 들은 시간**: `listener_hours` 에서 `apple = 1` 인 시간 중 `source = 'apple_music'` 인 비율. 지금은 0이다. 이 표는 시간·출처 단위라서 진행자 선언으로 들은 것과 Apple 곡을 바로 고른 것을 나누지 못한다. 바로 고른 Apple 곡은 72시간에 3회라서 보고서에 그 수를 함께 적는다.

게시 뒤 사흘 기록을 보고 세 숫자를 운영자에게 보고한다. 성공 기준은 숫자를 보고 운영자가 정한다. 이 RFC 는 기준을 미리 정하지 않는다.

## 6. 단계

1. 구현 PR 하나: 표, 네 도구의 칸과 확인, 원고 사본에 짝 두기, `other_recordings` 합치기, `station.toml` 값, 길이 없는 Apple 결과 빼기, 보고서, 시험, README(영·한). 진행자에게 주는 설명은 도구 스키마의 칸 설명 하나로 끝낸다. 스킬 문서는 고치지 않는다.
   확인: 선언한 Apple 곡이 `/on-air` 의 `alternatives` 에 나온다. 1초 차이는 나오고 2초 차이는 응답에 `length` 로 나온다. 로컬·보관함 ID 는 `source` 로 나온다. `reselect` A → B → A 뒤 옛 짝이 나오지 않는다. `station.toml` 을 읽지 못하면 짝이 나오지 않는다.
2. 운영 게시. 게시는 운영자에게 묻는다.
3. 사흘 뒤 §5 보고.

## 7. 열린 질문

- **Q1. 길이 차이 기본값.** 1초를 제안한다. 반올림 차이만 받는 값이다. 사흘 기록의 「거른 선언」에서 `length` 로 거른 선언이 2초에 몰려 있으면 다시 묻는다.
- **Q2. 카탈로그 전체로 넓히기.** 사흘 기록에서 같은 영상을 다시 고를 때 진행자가 짝을 다시 적는 비율이 낮으면, 선언을 카탈로그에 붙이는 것을 따로 묻는다. 그때는 선언을 지우는 길도 함께 정한다.

## 8. 위험

- 진행자가 다른 녹음을 같은 녹음이라고 적으면 Apple 청취자에게 그 판이 나간다. 길이 확인은 앞뒤가 긴 뮤직비디오는 거르지만, 길이가 같은 리마스터는 거르지 못한다.
- 고른 곡의 길이가 자리 채움 값일 수 있다. URL 로 넣은 Spotify 곡과 yt-dlp 가 길이를 주지 못한 YouTube 곡은 210초로 들어간다. 그러면 진짜 짝이 `length` 로 거절되거나, 210초 근처의 다른 판이 통과한다. 2026-12-18 운영 카탈로그에서 정확히 210초인 곡은 YouTube 3,052곡 중 11곡, Spotify 2,961곡 중 16곡이다. 진짜 3분 30초 곡도 섞여 있다. 길이를 쟀는지 적는 칸은 이 RFC 에 넣지 않는다.
- 진행자가 짝을 적으려면 Apple 결과를 봐야 한다. `prefer_auto_sources` 가 켜져 있어 섞인 검색에서는 Apple 곡이 뒤로 밀린다. 진행자는 `source` 를 `apple_music` 으로 다시 검색해야 할 수 있다. 검색 한 번이 늘어난다.
- 청취자 신청곡도 짝을 받는다. 같은 녹음이라는 선언이라서 신청한 곡이 바뀌지 않는다는 원칙과 맞는다. 다른 판을 원한 신청이면 진행자가 짝을 적지 않는다.
- 되풀이 규칙(`one_play_per_day`, `song_cooldown_hours`)은 곡 ID, `[[recordings]]`, 가수·제목 일치로 같은 곡을 알아본다(`song_rotation.py`). 진행자 선언은 여기에 더하지 않는다. 그래서 가수·제목 표기가 다른 Apple 판을 원래 곡 바로 뒤에 다시 고를 수 있다.
