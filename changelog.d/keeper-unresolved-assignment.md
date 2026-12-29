### Fixed

- 상태 조회에서 진행 중인 작업의 담당자를 확인하지 못하면 `active_task_owner_unresolved`로 알립니다. 작업은 `unresolved_active_task_owners`에 표시하고, 확인된 Keeper의 실행 장애는 기존 목록에 따로 집계합니다. 두 경우 모두 운영 경고를 유지합니다.
