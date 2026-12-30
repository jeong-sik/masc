### Fixed

- 내보낸 XLSX의 차트 축에 날짜, 쉼표, 비율이 표에 적힌 모양으로 나옵니다. LibreOffice에서 `2026-10-01`이 `46296`으로 보이지 않습니다.
- 눈금이 표의 값 사이에 있어도 반올림하지 않고 적습니다.

### Upgrade notes

- 산출물을 내보내는 서버에서는 MASC를 갱신한 뒤 `masc document-renderer-setup`을 다시 실행합니다.
