# 두 창에서 기보를 옮길 때의 복사 단위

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
