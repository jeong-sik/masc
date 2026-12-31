### Changed

- 패치의 walk 가 답 없이 끝났을 때 `out.failed`가 까닭을 더 자세히 말합니다.
  입력이 너무 크면 `input_too_large`, 모든 provider가 밝힌 시각까지 쉬는 중이면 `provider_held`,
  모델이 출력 한도나 거절로 멈췄으면 `model_stopped`입니다. 전에는 모두 `walk_error`였습니다.
- Keeper 설정이나 리뷰어 설정이 틀려서 돌 수 없는 walk 는 `runtime_refused`나 `review_runtime_refused`로 끝납니다.
  전에는 `walk_error`와 `review_error`였습니다.
