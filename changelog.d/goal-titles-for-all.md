### Changed

- 진행 중인 목표는 이름과 제목만 모든 Keeper에게 나갑니다. 성공 조건, 마지막 메모, 측정값, 심사 이유는 그 목표에 이어진 Task를 맡은 Keeper에게 나갑니다. Task를 맡으면 그 답(`claimed_task`)에도 이어진 목표가 `goals`로 모두 실립니다. 전에는 첫 목표의 이름만 `goal_id`로 있었고, 이제 `goal_ids`입니다. 다른 Keeper는 `masc_goal_list`에 `goal_id`를 넣어 읽습니다. 심사에서 되돌아온 목표라는 표시와 사람의 확인을 기다린다는 표시는 모두에게 그대로 나갑니다.
