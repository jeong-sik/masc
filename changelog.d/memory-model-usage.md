### Added

- Librarian의 기억 쓰기와 World Memory 분류가 사용한 모델 토큰을 관리자용 `/health?full=1`의 `memory_model_usage`와 OpenTelemetry에서 작업별로 볼 수 있습니다. 출력 한도에서 끝난 응답과 의미 검증에서 거절된 응답의 사용량을 따로 셉니다. CLI 호출 전 보류와 사용량 미보고도 구분합니다.
