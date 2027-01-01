### Changed

- Keeper가 그룹에 등록한 목표 ID와 본인의 판정 대기·반려 건을 읽습니다. 알림을 확인한 뒤에도 반려가 유효하면 Task와 제출 ID가 다음 턴에 남습니다.
- 제출이나 판정 이력이 만료돼도 현재 담당자는 두 ID로 `masc_task_history`에 `include_current=true`와 `limit=1`을 주어 유효한 반려를 확인할 수 있습니다. 판정이 남아 있으면 기존 사유를 읽습니다. 판정이 사라졌으면 `current_review.reason`에 지금 고칠 내용이 표시되고 과거 판정은 비어 있습니다.
