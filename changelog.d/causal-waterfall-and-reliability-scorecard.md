### Added

- GraphQL `causalWaterfall`에서 Keeper 턴을 기준으로 위임, Patchbay 전달, 검증 요청의 앞뒤 관계를 확인할 수 있습니다. 서버를 다시 시작해도 저장된 기록에서 읽습니다. 다른 사람의 개인 Keeper는 공유 여부와 관계없이 표시하지 않습니다.
- GraphQL `reliabilityScorecard`에서 작업 공간의 `artifacts/benchmarks/<campaign>/scorecard.json` 중 가장 최근에 쓴 보고서를 읽습니다. 외부 공식 평가와 내부 스모크 테스트를 따로 보여 주며, 보고서가 없거나 읽을 수 없으면 `UNAVAILABLE`을 반환합니다.
- OpenTelemetry를 켜면 Patchbay 전달, 검증 실행, Keeper 위임, Firecracker 가상 머신 준비와 삭제에 걸린 시간을 추적할 수 있습니다.
