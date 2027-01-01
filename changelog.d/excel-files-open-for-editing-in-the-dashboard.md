### Added

- 대시보드의 `.xlsx` 첨부에 「엑셀 편집」 단추가 생겼어요. `runtime.toml`의 `dashboard.office_editor_url`, `dashboard.office_editor_masc_url`, `dashboard.office_editor_secret_file`로 따로 설치한 ONLYOFFICE Docs를 이어야 보여요. 저장하면 새 첨부가 생기고 원본은 그대로예요.

### Upgrade notes

- `runtime.toml`에 엑셀 편집 키(`dashboard.office_editor_url`, `dashboard.office_editor_masc_url`, `dashboard.office_editor_secret_file`, `dashboard.office_editor_socket_folder`)를 하나라도 적었다면 이전 버전으로 되돌리기 전에 지워 주세요. 이전 버전은 이 키를 몰라서 `runtime.toml`을 거절해요.
