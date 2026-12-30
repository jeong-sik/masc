### Removed

- 쓰는 화면이 없던 HTTP 주소 넷을 없앴습니다: `/api/v1/ide/lsp`, `/api/v1/ide/events`, `/api/v1/ide/presence`, `/api/v1/ide/asks`. 정의와 쓰는 곳은 `/api/v1/lsp/question` 으로 묻고, Keeper 가 바꾼 파일은 `/api/v1/ide/repository-activity` 와 `/api/v1/ide/file-activity` 로 읽습니다.
