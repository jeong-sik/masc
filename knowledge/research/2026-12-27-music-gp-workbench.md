# 악보 파일을 편집하고 다시 연주할 때 남아야 하는 것

2026-12-27에 [Guitar Pro 8 공식 매뉴얼](https://www.guitar-pro.com/docs/gp8/basics/intro/overview)을 읽었다.
편집과 연습, 파일 교환에서 사용자가 확인할 동작을 골랐다.
매뉴얼에 적힌 기능만으로 다른 앱에서 만든 파일의 호환성을 판정할 수 없다.

| 작업 | 공식 문서 | Studio에서 확인할 것 |
|---|---|---|
| 악보 편집 | [성부](https://www.guitar-pro.com/docs/gp8/score/voices), [반복과 이동](https://www.guitar-pro.com/docs/gp8/score/directions) | 두 번 연주하는 한 마디를 한 번만 적고, 한 성부를 바꿔도 다른 성부를 유지한다. |
| 주법 | [주법 목록](https://www.guitar-pro.com/docs/gp8/playeffects), [벤드](https://www.guitar-pro.com/docs/gp8/playeffects/touch-effects/bends) | 음표에 붙는 기호와 박 전체 표기를 구분한다. 벤드는 시점별 음높이를 기록한다. |
| 표시 | [표기 방식](https://www.guitar-pro.com/docs/gp8/display-options/notations), [숫자보](https://www.guitar-pro.com/docs/gp8/score/note/jianpu) | 숫자보의 1은 으뜸음, 0은 쉼표다. 옥타브 점과 음가 밑줄, 연장선을 구분한다. 슬래시로 바꿔도 녹음한 높이는 보존한다. |
| 조표 | [표준 MIDI 파일 형식 1.0, 12쪽](https://lzzet.com/api/static/pdf/StandardMIDIFiles.pdf#page=12) | 조표 메타 이벤트의 첫 바이트는 올림표·내림표 수, 둘째는 장조·단조를 뜻한다. 연주 순서에 맞춰 변화 시점을 확인한다. |
| 연습 | [속도 설정](https://www.guitar-pro.com/docs/gp8/audio/playback/speed) | 반복할 때 연주 속도만 바꾼다. 악보의 템포 지도는 바꾸지 않는다. |
| 연주 입력 | [박별 MIDI 입력](https://www.guitar-pro.com/docs/gp8/tools/midi-capture), [튜너](https://www.guitar-pro.com/docs/gp8/tools/tuner) | 화음을 한 번에 입력한다. 튜닝과 녹음은 별개다. |
| 조판 | [트랙 표시](https://www.guitar-pro.com/docs/gp8/display-options/track-visibility), [페이지](https://www.guitar-pro.com/docs/gp8/display-options/design-mode), [인쇄](https://www.guitar-pro.com/docs/gp8/import-export/print) | 같은 구간의 다른 트랙에서 마디선을 맞춘다. 빈 마디도 출력한다. |
| 작곡 | [코드 다이어그램](https://www.guitar-pro.com/docs/gp8/tools/chords-diagrams), [명령 팔레트](https://www.guitar-pro.com/docs/gp8/tools/command-palette) | 현재 튜닝으로 연주할 수 있는 운지를 고르고 선택한 박에 적용한다. |
| 트랙 | [자동화](https://www.guitar-pro.com/docs/gp8/audio/automations/volume-pan-tempo), [오디오 동기화](https://www.guitar-pro.com/docs/gp8/audio/backing-track) | 재생 위치와 트랙별 음량, 좌우 위치를 시간에 따라 바꾼다. |
| 파일 교환 | [가져오기](https://www.guitar-pro.com/docs/gp8/import-export/import), [내보내기](https://www.guitar-pro.com/docs/gp8/import-export/export) | 파일 생성 뒤 다시 열어 곡의 구조와 기호를 대조한다. |

## 악보 교환

[MusicXML 4.0](https://www.w3.org/2021/06/musicxml40/tutorial/structure-of-musicxml-files/)은
파트와 마디를 두 가지 순서로 적는다. [음가](https://www.w3.org/2021/06/musicxml40/tutorial/midi-compatible-part/)는
4분음표를 몇 조각으로 나눴는지에 따라 읽는다.
[TAB](https://www.w3.org/2021/06/musicxml40/tutorial/tablature/)에서는 개방현을
낮은 줄부터, 음표의 줄 번호를 높은 줄부터 센다.
[주법](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/technical/)은
음표에 따로 적을 수 있다.
현재 고정한 alphaTab 1.8.4의 ScoreLoader는 일반 XML과 압축 MusicXML,
AlphaTex를 읽는다. 압축 MusicXML과 GP7·8은 모두 ZIP이다.
파일 앞부분만 읽으면 두 형식을 구별할 수 없다.

## 기보 사본 출력

- [Guitar Pro의 MusicXML 내보내기](https://www.guitar-pro.com/docs/gp8/import-export/export/export-musicxml)와
  [MusicXML 음표](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/note/)를 대조했다.
  한 화음의 둘째 음부터는 같은 시점을 쓴다. 다른 성부나 보표를 시작할 때
  [backup](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/backup/)으로
  직전 성부에서 진행한 길이만 되돌린다.
  [타악기 MIDI 번호](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/midi-unpitched/)는 1에서 시작한다.
- [압축 MusicXML](https://www.w3.org/2021/06/musicxml40/tutorial/compressed-mxl-files/)은
  첫 파일에 압축하지 않은 형식 이름을 두고 컨테이너에 악보 경로를 쓴다.
- [ScoreRenderer](https://alphatab.net/docs/reference/types/rendering/scorerenderer/)에
  트랙 번호를 함께 넣으면 한 페이지에 여러 파트를 그릴 수 있다.
  같은 원본 기보를 화면, 출력과 재생에서 공유한다.

## 현재 경로

[마디 관리](https://www.guitar-pro.com/docs/gp8/score/bars)와
[붙여넣기](https://www.guitar-pro.com/docs/gp8/score/assistant/copy-paste)는
한 마디의 박, 여러 성부와 트랙에 걸친 마디 선택을 구분한다.
[편집 도구](https://www.guitar-pro.com/docs/gp8/score/assistant/note-score-assistants)의
음가 합계와 부족한 박을 채우는 기능은 마디 길이를 먼저 알아야 한다.

[ASCII 가져오기](https://www.guitar-pro.com/docs/gp8/import-export/import/import-ascii)와
[내보내기](https://www.guitar-pro.com/docs/gp8/import-export/export/export-ascii)는
각 줄의 프렛 번호와 열 위치로 음을 표현한다.
텍스트에 음가나 튜닝 정보가 없으면 정확한 소리를 단정할 수 없다.
[오디오 내보내기](https://www.guitar-pro.com/docs/gp8/import-export/export/export-audio)와
[믹서](https://www.guitar-pro.com/docs/gp8/audio/mixtable)는 어떤 트랙과 구간을
들을지 정한 다음 소리를 파일로 만드는 작업이다.
[트랙 설정](https://www.guitar-pro.com/docs/gp8/score/track-settings)에서는
[MIDI 채널과 포트](https://www.guitar-pro.com/docs/gp8/audio/midi)를
[음색 설정](https://www.guitar-pro.com/docs/gp8/audio/soundsetup/sound-settings)과 함께 다룬다.

기준 커밋은 `4aef2b46c524e71ceb387f9d62dc684a6a828301`이다.
`tools/alphatex/studio-import.mjs`는 원본에서 연주 순서대로 MIDI를 만든다.
`studio-gp-copy.mjs`는 그 MIDI에서 프렛과 줄을 되찾는다.
반복 전후의 두 연주가 같은 마디라는 사실은 MIDI만으로 알 수 없다.
`studio-gp.mjs`는 이 MIDI를 새 파일에 적으므로 원본 성부나 기호를
직접 고치려면 별도의 기보 편집 경로가 필요하다.

제조사 음색과 온라인 악보 서비스는 별도 제품 자산이다.
로컬 악기와 직접 만든 연습용 입력으로 검사한다.
외부 앱에서 다시 열어 보지 않은 파일은 그 앱에서 검증했다고 쓰지 않는다.

## 악기 입력과 튜닝

- [박별 MIDI 입력](https://www.guitar-pro.com/docs/gp8/tools/midi-capture)에서
  화음을 묶는 간격과 기타의 채널별 줄 지정을 확인했다.
  [Web MIDI](https://www.w3.org/TR/webmidi/)의 입력 포트는 명시적으로 열고 닫는다.
  같은 이름의 다른 기기로 저절로 전환하지 않는다.
- [마이크 권한 요청](https://developer.mozilla.org/en-US/docs/Web/API/MediaDevices/getUserMedia)은
  응답을 받기 전에 창이 닫힐 수 있다. 뒤늦게 열린 입력도 중단해야 한다.
- [튜너](https://www.guitar-pro.com/docs/gp8/tools/tuner)는 트랙의 튜닝을 기준으로
  한 줄과 여러 줄을 확인한다. 단음에는 [YIN](https://pubmed.ncbi.nlm.nih.gov/12002874/)의
  주기 추정 방식을 참고한다. 여러 줄은 [Web Audio의 주파수 분석](https://www.w3.org/TR/webaudio/#fft-windowing-and-smoothing-over-time)
  결과에서 각 개방현 주파수 근처의 봉우리를 찾는다.
  한 마이크로 같은 음높이의 두 줄이나 서로 겹치는 배음을 구분할 수 없다.

## 코드와 음계 다이어그램

[코드 다이어그램](https://www.guitar-pro.com/docs/gp8/tools/chords-diagrams)에서
베이스와 생략음을 정하고, 다른 운지를 고르거나 프렛을 직접 고칠 수 있다.
같은 코드에도 여러 운지가 있다. 줄 번호와 실제 음높이의 순서가
다른 튜닝에서는 베이스를 줄 번호로 판단할 수 없다.

[음계 다이어그램](https://www.guitar-pro.com/docs/gp8/tools/scales-diagrams)은
열린 지판에서 직접 위치를 찍거나 고른 음표에서 시작한다.
같은 음높이라도 사용자가 고른 줄이 다를 수 있으므로 줄과 프렛을 함께 본다.
기준 음계에 속하는 자리와 실제로 고른 자리를 구분한다.

## 로컬 반주와 연습 속도

[반주 트랙](https://www.guitar-pro.com/docs/gp8/audio/backing-track)의
시작 위치 조절과 동기화점 관리를 확인했다. 사용자가 직접 고른 녹음에서
첫 마디에 맞는 시각과 이후 마디의 시각을 지정한다.
반복으로 같은 마디가 두 번 나오면 연주 순서로 구분한다.
[연습 속도](https://www.guitar-pro.com/docs/gp8/audio/playback/speed)에서는
곡의 빠르기 변화를 유지하는 비율 재생과 고정 BPM을 구분한다.

브라우저의 [오디오 해독](https://developer.mozilla.org/en-US/docs/Web/API/BaseAudioContext/decodeAudioData)은
결과를 해당 컨텍스트의 표본 주파수로 변환한다.
[오디오 처리](https://developer.mozilla.org/en-US/docs/Web/API/AudioWorkletProcessor/process)는
소리 스레드에서 한 블록씩 이뤄진다.
같은 블록에서 악보의 재생 위치에 맞는 오디오 표본을 읽으면
화면을 다시 그리는 시점에 반주가 의존하지 않는다.

## 기보를 보는 자리에서 편집하기

[음표 입력](https://www.guitar-pro.com/docs/gp8/score/note/note-input)은
커서 이동과 입력, 속성 변경을 구분한다. TAB에서 숫자는 프렛이며
두 자리 수일 수 있다. 한 음을 편집한 후 취소하면 직전 음을 보아야 한다.
[명령 팔레트](https://www.guitar-pro.com/docs/gp8/tools/command-palette)는
명령을 찾는 일과 입력 위치에서 실행 가능한지 확인하는 일을 나눈다.
명령 이름은 한국어로 표시하고, 영문과 알려진 키로도 찾을 수 있게 한다.

[조율과 카포](https://www.guitar-pro.com/docs/gp8/score/track-settings/track-tuning)를
바꿀 때 기존 운지를 유지하면 소리가 달라진다. 소리를 유지하면
다른 줄과 프렛이 필요하다. 같은 코드의 다른 음과 줄이 겹치거나
악기의 음역을 벗어나는지 모든 음을 함께 봐야 한다.
[이조](https://www.guitar-pro.com/docs/gp8/tools/tools-transposition)와
[기보의 음높이](https://www.guitar-pro.com/docs/gp8/score/track-settings/tonality-transposition)는
구분된다. 들리는 음을 옮길 때에는 저장 후에도 같은 음정만큼 바뀌어야 한다.
[트랙 추가와 삭제](https://www.guitar-pro.com/docs/gp8/score/project/new-track)는
사용자가 고른 악기와 각 마디에서 해당하는 보표를 함께 바꾼다.

[악기 화면](https://www.guitar-pro.com/docs/gp8/display-options/instrument-views)과
[음계 분석](https://www.guitar-pro.com/docs/gp8/tools/scales)은 현재 위치와
선택 구간, 현재 악기의 조율을 쓴다. 인접 마디로 넘어갈 때마다
구간을 다시 고르지 않아도 그 마디의 후보음과 지판이 달라져야 한다.
짧은 구간에서 음계나 코드가 하나로 정해지지 않을 수 있다.
Studio의 기존 음계·코드 분석과 장르별 제안을 사용하고
사용자가 실제 들리는 음을 확인하고 결정할 수 있게 한다.

트랙의 [음량과 좌우](https://www.guitar-pro.com/docs/gp8/audio/automations/volume-pan-tempo),
[음색 변경](https://www.guitar-pro.com/docs/gp8/audio/automations/sound-automation)은
마디 중간에도 일어날 수 있다. 음표와 달리 다음 변경까지 이어진다.
파일에 적힌 값, 미리 듣기, MIDI와 오디오 파일에서 바뀌는 시점을 대조한다.

## 믹서, 곡 전체의 소리와 입력

[믹서](https://www.guitar-pro.com/docs/gp8/audio/mixtable)에서
트랙의 레벨과 좌우, 음소거와 솔로를 쓴다. 시간에 따라 바뀌는 값은
시작값과 구분된다. 변화 지점 사이에서 이전 값을 유지하거나 다음 값까지
점진적으로 바꾼다. [트랙 음색](https://www.guitar-pro.com/docs/gp8/audio/soundsetup/sound-settings)은
한 트랙에 여러 개를 지정할 수 있다. 악기 설정과 특정 박에서의 변경을
같은 편집으로 취급하면 기존 음색을 쓰는 부분까지 바뀐다.

설치 버전 alphaTab 1.8.4의 GPIF 파서는 Sound 변경을 읽어
해당 마디 첫 박에 둔다. 내보내는 MIDI에서 해당 박의 시작점을 사용한다.
Tempo는 마디 길이에 상대 위치를 곱한다. Volume과 Pan의 GPIF 값은
이 버전의 파서에서 읽지 않는다. 사용자 파일에 있는 값을 임의로
해석하지 않는다. GP 기보에 원래 들어 있는 정보와 Studio 재생용 설정을
구분하고 두 곳에서 같은 정보를 고치지 않도록 한다.

[곡 전체 효과](https://www.guitar-pro.com/docs/gp8/audio/score-mastering)는
다이내믹 처리, 잔향, 주파수 조절의 순서를 정한다. 효과를 끈 상태에서
같은 파일의 소리가 바뀌지 않는지 확인한다. [프리셋](https://www.guitar-pro.com/docs/gp8/audio/soundsetup/custom-sounds)을
적용할 때는 장치의 녹음 권한이나 모니터링 상태를 함께 복구하지 않는다.
[파일 출력](https://www.guitar-pro.com/docs/gp8/import-export/export/export-audio)에서는
선택 구간 앞에 소리가 시작된 경우와 마지막 음 뒤 잔향도 확인한다.

[라인 입력](https://www.guitar-pro.com/docs/gp8/audio/line-in)은
기타나 인터페이스를 직접 연결하는 작업이다. 브라우저에서 입력을 열고
소리를 스피커에 내보내는 일은 구별한다. 레벨을 본 뒤 헤드폰을 연결하고
직접 모니터링을 켜도록 한다. 입력을 닫거나 취소한 뒤 늦게 도착한
스트림도 멈춰야 한다. 녹음이나 서버 전송은 사용하지 않는다.

[W3C Audio EQ Cookbook의 필터 계산식](https://www.w3.org/TR/audio-eq-cookbook/#filters)을
저음과 고음의 셸프 필터, 중음의 피크 필터에 사용한다.
Studio에서는 180 Hz, 1 kHz, 4.5 kHz를 기준으로 삼는다.
음악가가 설정한 이득은 기기 표본율이 달라도 같은 위치에서 확인한다.

[WAI-ARIA 창 분리선](https://www.w3.org/WAI/ARIA/apg/patterns/windowsplitter/)의
조작 원칙을 따라 악보 아래 도구의 높이를 포인터와 키보드로 바꾼다.
높이를 바꿔도 악보 폭이 그대로라면 음표와 마디 좌표를 다시 만들지 않는다.

## 박과 성부로 편집하기

[복사할 단위](https://www.guitar-pro.com/docs/gp8/score/assistant/copy-paste)가
한 트랙이면 박과 성부를 다룬다. 모든 트랙을 선택하면 박자표와
마디 경계도 움직인다. 여러 번 붙이거나 가사 이외의 문구, 구간과
변화 지점을 뺄 때 원본의 포함 여부를 바꾸지 않아야 한다.
타악기와 선율 악기 사이에서는 리듬만 옮길 수 있다.

[음표 입력](https://www.guitar-pro.com/docs/gp8/score/note/note-input)에서는
한 번 눌러 커서를 옮기고 다음 입력으로 음표를 바꾼다.
[성부](https://www.guitar-pro.com/docs/gp8/score/voices)의 위치는
같은 보표 안에서 서로 다르다. 한 성부에 빈 박을 넣을 때에도
다른 성부의 첫 음과 마지막 음은 원래 자리에 남아야 한다.

[편집 보조](https://www.guitar-pro.com/docs/gp8/score/assistant/note-score-assistants)의
줄별 팜 뮤트와 울림, 자동 운지, 성부 교환과 박자 검사를 구분한다.
[마디 관리](https://www.guitar-pro.com/docs/gp8/score/bars)에서는
여러 트랙이 마디를 공유한다. 마디를 넘는 음을 버리면 사용자가 쓴
선율이 변한다. 필요한 시간은 정확한 분수로 계산하고, 다음 마디가
필요하면 붙임줄로 연결할 수 있는지 확인한다.

## 악보를 보며 쓰고 인쇄하기

[표시할 트랙](https://www.guitar-pro.com/docs/gp8/display-options/track-visibility)은
한 파트, 고른 파트와 전체로 나눌 수 있다. 이 선택은 재생 트랙과 다르다.
[확대](https://www.guitar-pro.com/docs/gp8/display-options/zoom)와
[화면 및 페이지](https://www.guitar-pro.com/docs/gp8/display-options/page-screen)는
같은 기보를 세로로 읽거나 옆으로 연속해서 읽는 방법이다.
[조판 모드](https://www.guitar-pro.com/docs/gp8/display-options/design-mode)에서는
마디의 폭과 한 줄에 있는 마디 수를 바꿀 수 있다.
그때 같은 박을 다시 눌러도 다른 트랙의 음표가 바뀌면 안 된다.

[코드 도표](https://www.guitar-pro.com/docs/gp8/tools/chords-diagrams)는
사용자가 짚은 줄과 프렛을 표시한다. 조율과 카포를 반영하고 근음, 구성음,
베이스를 바꿔 다른 운지를 찾는다. 코드 이름만 있으면 실제 운지를
단정하지 않는다. [음계도](https://www.guitar-pro.com/docs/gp8/tools/scales-diagrams)는
한 줄의 여러 프렛, 이름과 강조 기호를 표시한다. 코드 운지와는 따로 편집한다.
기호를 추가해도 음이 저절로 생기지 않는다.

[가사](https://www.guitar-pro.com/docs/gp8/score/lyrics)는 다섯 줄까지
시작 마디를 따로 잡는다. 공백과 붙임표를 사용해 음절을 박에 배분한다.
[기보 기호](https://www.guitar-pro.com/docs/gp8/score/note/symbols/notation)의
기둥·빔·경과 시간과 가사를 편집할 때는 재생 음가와 글자를 따로 확인한다.

[용지와 악보](https://www.guitar-pro.com/docs/gp8/preferences-stylesheet/stylesheet/page-format)의
크기와 여백, [단과 보표](https://www.guitar-pro.com/docs/gp8/preferences-stylesheet/stylesheet/systems-staves)의
간격과 악기 이름, [머리말과 꼬리말](https://www.guitar-pro.com/docs/gp8/preferences-stylesheet/stylesheet/header-footer)의
악보 정보와 페이지 번호를 각각 조절할 수 있다.
[글꼴](https://www.guitar-pro.com/docs/gp8/preferences-stylesheet/stylesheet/texts-styles)과
[리듬과 운지 표시](https://www.guitar-pro.com/docs/gp8/preferences-stylesheet/stylesheet/notation)는
악보를 읽는 사람에 따라 달라질 수 있다. 인쇄 미리 보기와 내려받는
페이지의 줄바꿈과 표기를 대조한다.
