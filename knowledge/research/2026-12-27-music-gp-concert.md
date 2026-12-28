# 이조 악기와 콘서트 톤

2026-12-27에 [GP8 기보와 이조](https://www.guitar-pro.com/docs/gp8/score/track-settings/tonality-transposition)를
살펴봤다. 트랙에서 악보의 도가 실제로 내는 음과 옥타브를 고른다.
B♭ 클라리넷의 기보 도가 그보다 장2도 낮게 들리는 경우가 예다.
카포 위치나 낮춘 조율에 맞춰 연주자가 익숙한 위치로 적을 수도 있다.
콘서트 톤을 켜면 지휘자가 파트들의 소리와 조표를 같은 기준으로 비교한다.

[alphaTab의 표시 음높이](https://alphatab.net/docs/reference/settings/notation/displaytranspositionpitches)와
[재생 음높이](https://alphatab.net/docs/reference/settings/notation/transpositionpitches)는 다른 설정이다.
저장소의 alphaTab 1.8.4에서 기보 기준은 GPIF 트랙의 Transpose 아래
Octave와 Chromatic으로 읽고 쓴다. 계산은 옥타브 × 12 + 반음이다.
[GPIF 판독기](https://github.com/CoderLine/alphaTab/blob/v1.8.4/packages/alphatab/src/importer/GpifParser.ts)에서
실음 조표는 마디마다 한 번 읽어 각 파트의 기보 조표로 바꾼다.
[음표 모델](https://github.com/CoderLine/alphaTab/blob/v1.8.4/packages/alphatab/src/model/Note.ts)은
실음에서 표시 이조를 빼며 옥타브 기호와 하모닉스는 따로 계산한다.

기보만 바꿀 때는 원래 악기의 소리, 프렛과 카포를 유지한다.
조율마다 바꾸는 폭이 다른 경우에는 한 개의 반음 수로 모든 줄을 보정할 수 없다.
제조사 앱의 모든 스타일시트 옵션이나 자동 보정은 위 자료만으로 보증할 수 없다.
