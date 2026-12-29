### Fixed

- Board, Keeper, 작업, 웹, 브라우저와 DOS·MSX 도구가 인자를 생략하면 각 도구가 공개한 기본값을 적용합니다. 일괄 작업의 우선순위도 항목 선언에서 읽습니다.
- DOS 프로그램을 열거나 저장을 복원할 때 이전 자동 저장을 버리는 동의는 한 번 전달된 불리언 `true`만 인정합니다. OCaml에서 MSX 저장과 조회의 기본 슬롯은 공용 `Msx_tool.default_checkpoint_slot` 대신 각각 `Tool_defaults.Masc_msx_save.slot.default`와 `Tool_defaults.Masc_msx_checkpoint_info.slot.default`로 확인합니다.
