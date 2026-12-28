# 코드의 구성음과 베이스를 구분하는 편집

2026년 12월 28일에 다음 자료를 확인했다.

- [Guitar Pro 8의 코드 도표](https://www.guitar-pro.com/docs/gp8/tools/chords-diagrams) 중 Building the Chord에서
  근음과 종류, 7·9·11·13도, 5·9·11·13도의 올림과 내림, 저음과 전위, 생략을 따로 다룬다.
  [이조](https://www.guitar-pro.com/docs/gp8/tools/tools-transposition)할 때 코드 이름만으로는 구성이 정해지지 않는다.
- [MusicXML의 코드 종류](https://www.w3.org/2021/06/musicxml40/musicxml-reference/data-types/kind-value/)에서 기본 구성음을 정하고
  [degree-type-value](https://www.w3.org/2021/06/musicxml40/musicxml-reference/data-types/degree-type-value/)로 음의 추가·변경·생략을 구분한다.
  파일 형식과 음악가가 입력하는 기호의 표기는 별개다.

Studio는 기존 코드 목록에서 기호를 찾기 전에 슬래시에서 이름을 나눴다.
그래서 `C6/9`의 9를 저음으로 읽으려 했고 `C6/9/E`도 거절했다.
GP 도표와 Studio 운지표, 이조에서 각각 이 분리를 했다.
음악가가 자유롭게 붙인 이름을 임의로 해석하지 않으면서
구성음과 운지를 같이 바꿀 수 있는 [입력 범위](../../docs/rfc/RFC-music-chord-degrees.md)를 정한다.
