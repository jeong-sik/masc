# 두 창에서 기보를 옮길 때의 복사 단위

## 주법을 옮길 때

2026-12-28에 직접 만든 GP와 alphaTab 1.9.0의 소스를 대조했다.
음표가 같아도 주법과 강세가 바뀌면 연주가 달라진다.

- [쓰기](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/exporter/GpifWriter.ts#L225-L293)에서 스타카토와 악센트는 한 숫자의 서로 다른 비트다. 운지와 비브라토는 각 음표에 붙는다.
- [읽기](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/importer/GpifParser.ts#L2277-L2290)에서는 한 강세가 다른 강세를 덮을 수 있다. 겹친 표시를 확인하려면 원본의 비트도 살펴야 한다.
- [피킹과 암 비브라토](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/exporter/GpifWriter.ts#L718-L743)는 박 전체에 붙는다.

곡 파일을 주고받지 않고도 Studio의 주법 메뉴에 있는 값으로 이 차이를 표현할 수 있다.

## 구간 선택

2026-12-28에 [GP8 복사와 붙여넣기](https://www.guitar-pro.com/docs/gp8/score/assistant/copy-paste)를 확인했다.
한 트랙의 박을 복사하는 경우와 총보 구조까지 복사하는 경우의 범위가 다르다.
Studio에는 마디와 박의 복사 기능이 있다. 두 기능은 각각 창 안의 객체를 기억한다.
한 보표의 성부를 옮기는 경우에도 마디 경계를 유지할 방법이 필요하다.

[브라우저의 텍스트 복사](https://developer.mozilla.org/en-US/docs/Web/API/Clipboard/writeText)는
보안 연결에서 동작하며 사용자 설정에 따라 거절될 수 있다.
[붙여넣기](https://developer.mozilla.org/en-US/docs/Web/API/Element/paste_event)는
사용자가 초점을 둔 입력란으로 텍스트를 넣는다.
받을 곳을 직접 고르면 페이지가 클립보드 전체를 읽을 필요가 없다.
곡을 창별로 자동 연결하지 않아도 사용자가 고른 악보끼리만 옮길 수 있다.
