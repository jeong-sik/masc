# 악보 파일을 편집하고 다시 연주할 때 남아야 하는 것

2026-12-27에 [Guitar Pro 8 공식 매뉴얼](https://www.guitar-pro.com/docs/gp8/basics/intro/overview)을 읽었다.
편집과 연습, 파일 교환에서 사용자가 확인할 동작을 골랐다.
매뉴얼에 적힌 기능만으로 다른 앱에서 만든 파일의 호환성을 판정할 수 없다.

| 작업 | 공식 문서 | Studio에서 확인할 것 |
|---|---|---|
| 악보 편집 | [성부](https://www.guitar-pro.com/docs/gp8/score/voices), [반복과 이동](https://www.guitar-pro.com/docs/gp8/score/directions) | 두 번 연주하는 한 마디를 한 번만 적고, 한 성부를 바꿔도 다른 성부를 유지한다. |
| 주법 | [주법 목록](https://www.guitar-pro.com/docs/gp8/playeffects), [벤드](https://www.guitar-pro.com/docs/gp8/playeffects/touch-effects/bends) | 음표에 붙는 기호와 박 전체 표기를 구분한다. 벤드는 시점별 음높이를 기록한다. |
| 연습 | [속도 설정](https://www.guitar-pro.com/docs/gp8/audio/playback/speed) | 반복할 때 연주 속도만 바꾼다. 악보의 템포 지도는 바꾸지 않는다. |
| 연주 입력 | [박별 MIDI 입력](https://www.guitar-pro.com/docs/gp8/tools/midi-capture), [튜너](https://www.guitar-pro.com/docs/gp8/tools/tuner) | 화음을 한 번에 입력한다. 튜닝과 녹음은 별개다. |
| 조판 | [트랙 표시](https://www.guitar-pro.com/docs/gp8/display-options/track-visibility), [페이지](https://www.guitar-pro.com/docs/gp8/display-options/design-mode), [인쇄](https://www.guitar-pro.com/docs/gp8/import-export/print) | 같은 구간의 다른 트랙에서 마디선을 맞춘다. 빈 마디도 출력한다. |
| 작곡 | [코드 다이어그램](https://www.guitar-pro.com/docs/gp8/tools/chords-diagrams), [명령 팔레트](https://www.guitar-pro.com/docs/gp8/tools/command-palette) | 현재 튜닝으로 연주할 수 있는 운지를 고르고 선택한 박에 적용한다. |
| 트랙 | [자동화](https://www.guitar-pro.com/docs/gp8/audio/automations/volume-pan-tempo), [오디오 동기화](https://www.guitar-pro.com/docs/gp8/audio/backing-track) | 재생 위치와 트랙별 음량, 좌우 위치를 시간에 따라 바꾼다. |
| 파일 교환 | [가져오기](https://www.guitar-pro.com/docs/gp8/import-export/import), [내보내기](https://www.guitar-pro.com/docs/gp8/import-export/export) | 파일 생성 뒤 다시 열어 곡의 구조와 기호를 대조한다. |

## 현재 경로

기준 커밋은 `4aef2b46c524e71ceb387f9d62dc684a6a828301`이다.
`tools/alphatex/studio-import.mjs`는 원본에서 연주 순서대로 MIDI를 만든다.
`studio-gp-copy.mjs`는 그 MIDI에서 프렛과 줄을 되찾는다.
반복 전후의 두 연주가 같은 마디라는 사실은 MIDI만으로 알 수 없다.
`studio-gp.mjs`는 이 MIDI를 새 파일에 적으므로 원본 성부나 기호를
직접 고치려면 별도의 기보 편집 경로가 필요하다.

제조사 음색과 온라인 악보 서비스는 별도 제품 자산이다.
로컬 악기와 직접 만든 연습용 입력으로 검사한다.
외부 앱에서 다시 열어 보지 않은 파일은 그 앱에서 검증했다고 쓰지 않는다.
