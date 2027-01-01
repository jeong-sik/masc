### Added

- [엑셀 첨부를 대시보드에서 고치는 방법](docs/guides/excel-editing.ko.md)을 안내합니다. 편집기를 네트워크 없는
  컨테이너로 켜고, masc와는 소켓 두 개로만 잇습니다. Mac에서는 Apple Container로, Linux에서는 Docker로 켭니다.
  소켓을 둘 폴더를 `runtime.toml`의 `dashboard.office_editor_socket_folder`에 적으면 masc가 편집기 주소에서
  직접 듣고 이어 줍니다.
