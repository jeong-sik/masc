### Fixed

- `heartbeat.turn_tick_sec`를 줄이면 대기 중인 입력도 더 이른 틱에 Keeper를 깨웁니다. `off`로 바꾸면 다음 대기 확인 때 깨웁니다. 이미 더 이른 깨움은 미루지 않습니다.
