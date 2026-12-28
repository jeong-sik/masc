# 이조 악기의 MusicXML 기보음과 실음

2026-12-28에 Studio의 GP·MusicXML 왕복 경로를 대조했다.
GP의 표시 설정은 같은 음표가 보이는 높이만 바꾼다.
기존 MusicXML 저장에서는 파트의 조표를 쓴 뒤 음표에는 실음을 썼다.
실음으로 비교하는 검사만으로는 B♭ 악기가 도를 낼 때 악보에도 도가 남는 문제를 찾지 못한다.

- MusicXML 4.0의 [transpose](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/transpose/)는
  기보음에서 실음으로 가는 차이를 지정한다.
  [chromatic](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/chromatic/)은 반음 수,
  [diatonic](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/diatonic/)은 음이름 간의 칸 수다.
  한 옥타브 이상이면 [octave-change](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/octave-change/)를 분리한다.
  예를 들어 기보 C4가 실음 B♭2인 악기는 각각 −2, −1, −1이다.
- [key](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/key/)와 이조에는 보표 번호를 붙일 수 있다.
  [attributes 순서](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/attributes/)에서
  조표는 박자 앞이고 이조는 보표 상세 뒤다.
  [음자리표의 옥타브](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/clef-octave-change/)는
  악기의 이조와 별개다. 음표의 [옥타브](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/octave/)는 0~9다.
- [TAB 조율](https://www.w3.org/2021/06/musicxml40/tutorial/tablature/)은 낮은 줄부터 적는다.
  [카포](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/capo/)만큼은 개방현에 미리 더하지 않는다.
- alphaTab 1.9.0은 [표시 이조](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/importer/MusicXmlImporter.ts#L1923-L1948)와
  [보표별 조표](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/importer/MusicXmlImporter.ts#L2108-L2157)를 따로 읽는다.
  [음표를 보표에 넣은 뒤](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/importer/MusicXmlImporter.ts#L3137-L3154)
  이조를 더하므로 기보음으로 저장해야 실음이 유지된다.
  [음자리표](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/importer/MusicXmlImporter.ts#L2008-L2024)의
  양방향 두 옥타브 이동은 같은 값으로 읽는다.
