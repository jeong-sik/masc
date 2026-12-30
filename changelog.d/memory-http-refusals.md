### Added

- 관리자용 `/health?full=1`에서 일반 기억 읽기와 공유 기억 정리 중 발생한 HTTP 429를 다른 거절과 구별할 수 있습니다. `memory_model_usage.http_refusals`는 실제 응답 상태를 확인한 실패만 집계합니다.
