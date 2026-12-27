# GP의 연주를 외부 MIDI 기기로 듣기

2026-12-27에 공식 안내와 브라우저 API를 확인했다.

- [Guitar Pro의 MIDI](https://www.guitar-pro.com/docs/gp8/audio/midi)에서는 포트와 채널, 음색 뱅크와 프로그램을 고른다. 벤드 같은 주법은 주 채널과 별개로 연주할 수 있다. 같은 출력과 채널을 공유하면 다른 파트의 음색과 벤드가 간섭한다.
- [MIDIOutput.send](https://developer.mozilla.org/en-US/docs/Web/API/MIDIOutput/send)는 브라우저의 시간 원점부터 센 밀리초로 보낼 때를 정한다. [clear](https://developer.mozilla.org/en-US/docs/Web/API/MIDIOutput/clear)는 전송 대기열을 비운다. 이미 시작한 소리와 페달은 따로 풀어야 한다.
- [MIDIAccess.statechange](https://developer.mozilla.org/en-US/docs/Web/API/MIDIAccess/statechange_event)로 연결 변화를 관찰한다. 열린 포트가 없어지면 다른 기기로 자동 전환하지 않는다.

Studio가 만든 GP 연주에는 악기와 채널, 템포 변화, 도돌이표와 선택 범위가 이미 반영된다. 독립 출력 창은 이 연주 데이터만 읽는다. 브라우저 음원과 외부 신시사이저의 소리가 겹치지 않게 내장 재생을 중지한다. 장비별 실제 지연과 음색 차이는 합성 장치로 검증할 수 없다.
