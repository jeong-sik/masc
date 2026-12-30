### Added

- 대시보드의 `.xlsx` 첨부에 「엑셀 편집」 단추가 생겼어요. `runtime.toml`의 `dashboard.office_editor_url`과 `dashboard.office_editor_masc_url`, 환경 변수 `MASC_OFFICE_EDITOR_SECRET`으로 따로 설치한 ONLYOFFICE Docs를 이어야 보여요. 저장하면 새 첨부가 생기고 원본은 그대로예요. 이 두 키를 모르는 이전 버전은 `runtime.toml`을 거절하니, 되돌리기 전에 지워 주세요.
