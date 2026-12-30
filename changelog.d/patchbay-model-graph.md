### Changed

- 패치베이에서 모델 한 번으로 답을 내거나, 여러 답을 모아 그대로 보내거나, 원하는 비교와 후속 호출을 이을 수 있습니다. [Fusion · trio](config/patch-templates/fusion-trio.toml)는 [OpenRouter가 설명한 흐름](https://openrouter.ai/docs/guides/routing/routers/fusion-router)을 이 부품으로 구성한 예제입니다.
- 웹훅의 `panel_result`에는 한 답이면 `resolved_answer`, 비교 결과이면 여기에 `decision`, 수집한 답이면 `responses` 배열과 해당 수집에서 응답이 빠진 입력 수 `missing_count`가 옵니다. 다음 흐름에도 선택한 출력이나 공개 실패 사유만 전합니다. 실행이 막혀도 이미 호출한 단계의 비용과 경로는 내부 기록에 남습니다.

### Fresh state required

- 서버와 대시보드를 함께 교체합니다. GraphQL 유틸리티는 `PANEL_INPUT`, `MODEL`, `COLLECT`, `COMPARE`, `PANEL_OUTPUT`을 씁니다. ID는 `id`로 통일합니다. `panelMember`는 없고 `minAnswered`는 수집 모듈의 속성입니다.
- 기존 패치는 중지한 상태에서 바꿉니다. 입력과 출력 사이에 `model`을 배치하고 여러 답을 모을 곳에 `collect`와 양의 정수 `min_answered`를 넣습니다. 비교가 필요하면 수집 뒤에 `compare`를, 글을 쓸 때는 `model`을 잇습니다. 원문도 필요하면 입력을 수집에 직접 연결하세요. 기존 `seat` 필드와 `panel_answer`·`panel_judge`·`panel_final` 종류는 거절됩니다. 패치 ID와 시작 케이블 ID, `preset`은 유지합니다.
- 기존 설치에서 입력을 멈추고 `.masc/patchbay/panel-receipts/`에 남은 모든 영수증의 `phase.state`와 기존 상담의 종결 여부를 확인합니다. 미전달 건이나 읽지 못한 파일은 기존 버전에서 해결한 뒤 교체합니다. 새 실행 증거는 3판이며 영수증은 2판입니다. 2판 증거는 새 서버가 다시 읽거나 전송할 수 없습니다. 완료한 증거·영수증은 이력과 중복 실행 방지를 위해 그대로 보관합니다.

### Removed

- 별도 자문단 Python 실행기와 전용 확인 도구를 제거했습니다. 기존 명령을 쓰던 곳은 [패치로 자문 요청하기](docs/guides/keeper-council.md)를 따라 시작 게시판과 수신자를 확인하고, 새 안건부터 공유 가능한 원글 한 건으로 요청하세요. 개인 대화, 접수한 안건과 결과 기록은 자동으로 옮기거나 재실행하지 않습니다.
