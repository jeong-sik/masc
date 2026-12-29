### Added

- 시간을 정해 SRT나 RTMP로 중계할 때 `--save-reference`로 송신 원본을 남길 수 있습니다. `scripts/radio-check-receiver.py`가 별도 수신기의 MP4를 열어 전체 해상도 영상, AAC 패킷과 재생 시각을 대조합니다.

### Fixed

- SRT 중계가 영상과 음성을 재생 시간 순으로 묶은 뒤 전송합니다. 입력 조각 하나에 든 패킷이 한꺼번에 전송돼 짧은 회선 중단에도 수신 내용이 손상되던 문제를 줄였습니다.
