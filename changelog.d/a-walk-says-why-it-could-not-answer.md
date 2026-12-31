### Changed

- 패치의 walk 가 답 없이 끝났을 때 `out.failed`가 까닭을 더 자세히 말합니다. 전에는 모두 `walk_error`였습니다.
  - 입력이 너무 크면 `input_too_large`입니다.
  - 부른 모델은 모두 거절했고 남은 모델은 provider가 밝힌 시각까지 쉬는 중이면 `provider_held`입니다.
  - 모델이 출력 한도나 거절로 멈췄거나 같은 말을 되풀이하다 끊겼으면 `model_stopped`입니다.
- 리뷰어의 입력이 너무 크거나 리뷰어의 모델이 쉬는 중일 때도 `input_too_large`와 `provider_held`로 끝납니다.
  전에는 `review_error`였습니다.
- Keeper 설정이나 리뷰어 설정이 틀려서 돌 수 없는 walk 는 `runtime_refused`나 `review_runtime_refused`로 끝납니다.
  전에는 `walk_error`와 `review_error`였습니다. 설정 파일을 잠깐 못 읽은 것은 전처럼 `walk_error`와 `review_error`입니다.

### Upgrade notes

- 새 까닭(`input_too_large`, `provider_held`, `model_stopped`)이 적힌 walk 기록은 이전 버전이 읽지 못합니다. 이전 버전으로 되돌리면 그 기록은 깨진 것으로 보입니다.
