### Added

- Keeper가 공유 기억을 문장으로 물어볼 수 있습니다. `keeper_workspace_memory_read`에
  `question`을 주면 따로 둔 모델이 그 Keeper가 읽을 수 있는 공유 기억을 모두 읽고,
  도움이 되는 것을 골라 원문 그대로 돌려줍니다. 낱말이 달라도 찾습니다.
  처음에는 꺼져 있습니다. 모델 화면에서 「공유 기억 질문」을 켜거나
  `[runtime.exact_output_lanes.workspace_memory_reader]`에 `enabled = true`를 적습니다.
  질문마다 공유 기억을 모두 보내므로, 맡길 모델과 비용을 보고 켜세요.
