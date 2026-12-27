# 앞 한 마디와 앞 두 마디 반복

2026-12-27에 [Guitar Pro의 마디 기호](https://www.guitar-pro.com/docs/gp8/score/note/symbols/bars)와 [마디 편집](https://www.guitar-pro.com/docs/gp8/score/bars)을 확인했다. 한 마디 기호는 바로 앞 마디를, 두 마디 기호는 앞선 두 마디를 차례로 연주한다. 시작·끝 도돌이표는 곡 전체의 진행 순서를 바꾼다.

현재 쓰는 alphaTab의 GPIF에는 보표마다 `SimileMark`가 있다. `Simple`은 한 마디, `FirstOfDouble`과 `SecondOfDouble`은 각각 두 마디를 거슬러 올라간다. 재생기는 앞 마디에도 기호가 있으면 원래 연주가 나타날 때까지 따라간다. 따라서 표시에만 기호를 그려 두면 내보낸 MIDI와 악보가 달라진다.

Studio는 [MusicXML 마디 반복](../../docs/rfc/RFC-musicxml-measure-repeat.md)에서 이미 이 범위를 계산한다. GP 편집과 기호 펼치기에서도 같은 계산을 사용한다. 특정 보표와 다른 손이 따로 움직이는 대보표를 구분한다.
