### Upgrade notes

- 산출물을 내보내는 서버에서는 MASC를 갱신한 뒤 `masc document-renderer-setup`을 다시 실행합니다.

### Fixed

- 표로 끝나는 Word 파일을 열 때 변환이 멈추지 않습니다. pandoc이 만든 파일이 이렇게 끝나며, 전에는 제한 시간까지 기다린 뒤 실패했습니다.
- 내보낸 Word 문서에서 표 바로 아래 글과 목록이 표에 붙지 않습니다. 간격은 `After Table`과 `Compact After Table` 스타일에 있습니다.
