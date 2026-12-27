### Upgrade notes

- 새 필드를 지원하지 않는 버전으로 돌아가기 전에 Keeper 설정에서 `docker_memory`, `docker_pids_limit`, `docker_nofile_limit`, `docker_tmpfs_size`를 지우세요.

### Added

- Docker에서 일하는 Keeper마다 메모리와 PID 수, 프로세스당 열린 파일 수, 임시 공간의 한도를 설정할 수 있습니다.
  Keeper 설정에서 항목을 지우면 작업 공간의 해당 기본값을 다시 따릅니다.
