# Dashboard·Keeper에서 같은 Lane TOML 편집하기

Lane 설치의 정본은 `<resolved-config-root>/lane-addons/*.toml`이다. Dashboard와
Keeper의 선언 편집 경로도 이 파일을 읽고 저장한다. 패키지 구현은 `lane.toml`과
그 패키지가 제공하는 Skills·scripts·실행 환경에 있고, 설치 선언은 사용할 패키지와
MASC 원천·다른 Lane 출력 사이의 연결을 지정한다.

## Dashboard

Lane Add-ons의 **New TOML**에서 파일 이름과 선언 원문을 입력한다. 기존 선언은
설정 목록의 **Edit TOML**로 연다. 파일의 TOML이 잘못되어도 오류 옆에서 원문을
열어 수정할 수 있다. 선언 예제와 상대 경로의 기준은
[TOML 설치 가이드](lane-addon-toml.md)를 따른다.

저장 결과와 설치 상태는 별개다. **File saved**는 선언 파일을 저장했다는 뜻이며,
실제 worker와 입력 연결의 적용 여부는 기존 desired/applied revision과 관측 상태에서
확인한다. 저장 요청이 worker 시작이나 관측 완료를 기다리지는 않는다.

다른 편집자가 파일을 변경했다면 현재 원문과 내 초안을 비교한다. **Use current file
revision**은 내 초안을 유지하면서 다음 저장의 기준을 선택하고, **Replace draft with
current file**은 표시된 현재 원문으로 초안을 바꾼다. 이후 저장 시에도 변경 검사를
다시 수행한다. 오류가 났다는 이유로 사용자의 초안을 버리지 않는다.

편집 세션은 Dashboard 탭의 메모리에 보관한다. Status의 다른 화면으로 이동하거나
편집기를 닫고 다시 열어도 선택한 문서, 새 파일 이름, 파일별 초안이 유지된다.
페이지 새로고침과 브라우저 종료를 넘어 저장하지는 않는다. 저장하지 않은 내용이
있으면 페이지를 떠날 때 브라우저의 확인 절차를 요청한다.

화면을 이동해도 이미 보낸 읽기·저장 요청은 취소하지 않는다. 응답은 원래 문서의
세션에 반영되고, 저장 도중 추가한 편집은 저장되지 않은 초안으로 남는다. 새 파일
생성이 늦게 끝나도 파일 경로로 세션을 옮기고 다음 **New TOML**은 새 초안을 연다.
같은 경로를 별도로 열어 편집했다면 그 초안을 유지하고 생성 중 작성한 내용도 비교할 수
있게 보관한다.

작업공간을 확인할 수 없으면 편집과 저장을 막고 **Verify workspace**로 다시 확인한다.
확인된 작업공간의 설정 목록까지 읽은 뒤 그 작업공간의 초안을 연다. 다른 작업공간으로
전환해도 이전 초안을 합치거나 저장하지 않는다. 요청 도중 작업공간 권한이 바뀐 경우,
요청이 끝날 때까지 해당 문서는 대기 상태로 남고 그 뒤 결과를 미확인으로 표시한다.
원래 작업공간에서 **Read current file**로 현재 파일을 확인한 뒤 필요한 revision을
명시적으로 선택한다. 작업공간 전환은 진행 중 요청의 즉시 취소를 뜻하지 않는다.

Add-ons 목록과 Slice 관측은 현재 확인된 작업공간에만 표시한다. 작업공간을 전환하면
이전 worker의 조작 버튼과 고정한 Slice를 숨긴다. 새 작업공간의 조회가 실패해도 이전
목록으로 조작하지 않는다. 작업공간 확인 전에는 조회·Attach·Slice도 사용할 수 없다.
TOML 초안은 위의 편집 세션 규칙대로 별도로 유지한다.

### 랙에서 입력과 기록 권한 편집하기

Runtime → Add-ons 랙에서 모듈을 고르면 선언 카드에 **입력**(`[[binding.sources]]`)과
**기록 권한**(`[[binding.records]]`) 칸이 있다. 파일에 적힌 항목과 worker가 지금 돌고 있는
항목을 나란히 보여 준다. 파일에만 있는 항목은 「worker 에 아직 없음」, worker에만 있는
항목은 「파일에서 빠짐 · worker 에 아직 남음」으로 적는다. 같은 `source_id`라도 값이 다르면
다른 항목으로 보며, `binding.records` 키가 없으면 권한 없음으로 읽는다.

- **입력(`[[binding.sources]]`)**: 같은 묶음(`run_id`)에서 돌고 있는 다른 모듈의 출력을
  골라 **잇기**를 누르면 `lane_output` 입력이 파일에 들어간다. 파일에 이미 있는 id를 적으면
  버튼이 **선 옮기기**가 된다. 그 아래 **다른 입력 소스 추가 · 바꾸기**에서 `snapshot_file`,
  `msx_capture`, `dos_capture`, `fusion_run`, `browser_document`를 추가하거나 바꿀 수 있고,
  파일에 적힌 비-`lane_output` 줄은 **편집**으로 현재 값을 불러와 고칠 수 있다. 파일에 있는
  모든 입력 줄마다 **빼기**(`remove_source`)가 제공된다.
- **기록 권한(`[[binding.records]]`)**: **기록 권한 추가 · 바꾸기**에서 `board`
  (`visibilities`: `public`, `unlisted`, `internal`, `direct` 중 1개 이상), `repository`
  (`repository_id`, 저장소 상대 경로 `paths`), `wiki`, `github_pulls`(`repository_id`)를
  추가하거나 바꿀 수 있다. 파일에 적힌 줄마다 **편집**과 **빼기**(`remove_record`, 마지막
  항목을 빼면 `records = []`)가 있다. 필드를 읽지 못하는 항목은 **빼기**를 유지한 채
  「열기」로 원문을 고치도록 안내한다.

화면은 파일을 지금 상태로 읽고, 아래의 「입력 항목 하나만 고친 글 받기」로 고친 원문을
받아, 수정 요청으로 저장한다. 다시 읽은 파일에서 그 id의 항목이 화면에 보이던 것과 다르면
고치지 않고 알린다(`lane_output` 잇기·옮기기는 `run_id` 변경도 함께 막으며, 기록 권한과
비-`lane_output` 입력은 `run_id` 변경으로 막지 않는다). 서버가 줄 단위로 고치지 못하는 선언은
원문 편집기를 열어 이유를 보여 준다. 저장이 거절되면 파일을 다시 읽어 보여 주고 다시 보내지
않는다.

## Keeper와 공통 API

Keeper는 기존 도구 선택 경로에서 `masc_lane_declaration_read`와
`masc_lane_declaration_save`를 사용한다. MCP에도 같은 이름으로 노출된다. Dashboard도 동일한
선언 소유자와 검증·저장 경로를 사용하는 HTTP API를 호출한다.

| 작업 | HTTP | 요청 |
|---|---|---|
| 읽기 | `GET /api/v1/lane-addons/declaration` | `source_path` query: 설정 목록에 표시된 정확한 선언 경로 |
| 생성 | `POST /api/v1/lane-addons/declaration` | `mode="create"`, `file_name`, `source_text` |
| 수정 | 같은 POST | `mode="save"`, `file_name`, `source_text`, 읽기 결과의 `expected_source_revision` |
| 입력 항목 하나 고친 글 받기 | `POST /api/v1/lane-addons/declaration/edit` | `source_text`, `change` |

마지막 행은 Dashboard가 쓰는 길이다. Keeper 도구로는 내보내지 않는다.

`file_name`은 설정 디렉터리 바로 아래의 `.toml` 파일 이름이다. 임의의 호스트 파일이나
패키지 구현 파일을 편집하는 통로가 아니다. 생성 요청에는 revision을 넣지 않는다.
수정 요청은 읽었던 원문의 SHA-256을 요구하며, 빈 문자열이나 null로 이를 대신하지 않는다.

읽기 결과에는 원문과 `source_revision`, `desired_revision`, 검증 진단이 들어 있다.
loader가 그 원문에서 읽은 `enabled`, `run_id`, `binding`도 들어 있다(`enabled`는
원문에서 생략되면 `true`). loader가 선언을 거절하면 셋 다 null이고, 그때는
`desired_revision`도 null이다. 저장 영수증의 `document`와 Keeper 도구의 결과도 같은
문서다.
기존 파일이 잘못되어도 원문을 읽어 고칠 수 있다. 저장할 새 선언이 잘못되었거나
다른 선언의 설치 ID와 충돌하면 파일을 교체하지 않고 오류를 반환한다. 기존 worker는
그 오류 때문에 중단되지 않는다.

## 입력 항목 하나만 고친 글 받기

`POST /api/v1/lane-addons/declaration/edit`는 선언 원문과 요청 하나를 받아
`binding.sources`·`binding.records`의 항목 하나 또는 루트 키(`enabled`, `run_id`)를
고친 원문을 돌려준다. 파일을 읽지 않고 쓰지 않는다.
받은 원문은 위의 수정 요청(`mode="save"`)으로 저장한다. 권한, 검증, revision 확인은
그 저장이 한다. 두 배열의 항목은 모두 `source_id`로 가리킨다.

| `change.kind` | 하는 일 | 거절 |
|---|---|---|
| `add_source` | `source_id`와 `fields`로 새 항목을 마지막 항목 뒤에 붙인다 | 그 id가 이미 있으면 409 `source_exists` |
| `replace_source` | 그 id의 항목이 `source_id`와 `fields`만 갖게 한다. 요청에 없는 옛 필드는 지운다 | 그 id가 없으면 404 `no_such_source` |
| `remove_source` | 그 id의 항목을 지운다. 마지막 항목이 빠지면 한 줄 `sources = []`를 적는다 | 그 id가 없으면 404 `no_such_source` |
| `add_record` | `add_source`와 같다. `[[binding.records]]`에 붙인다 | 그 id가 이미 있으면 409 `record_exists` |
| `replace_record` | `replace_source`와 같다 | 그 id가 없으면 404 `no_such_record` |
| `remove_record` | 그 id의 항목을 지운다. 마지막 항목이 빠지면 한 줄 `records = []`를 적는다 | 그 id가 없으면 404 `no_such_record` |
| `set_enabled` | 루트 `enabled`를 `change.enabled`(불리언)로 바꾼다. 키가 없을 때 `true`면 원문을 그대로 돌려주고, `false`면 `enabled = false`를 추가한다 | `enabled`가 불리언이 아니면 422 `uneditable_form` |
| `set_run_id` | 기존 루트 `run_id`를 `change.run_id`(공백이 아닌 문자열)로 제자리에서 바꾸고 줄 끝 주석을 남긴다 | `run_id`가 없거나 문자열이 아니면 422 `uneditable_form` |

`fields`의 값은 문자열, 정수, 실수, 불리언, 문자열 배열이다. 문자열 배열은 한 줄로
적는다(`visibilities = ["public"]`). 여러 줄로 적힌 배열을 바꾸면 그 줄을 모두
바꾸고, 닫는 괄호 뒤의 주석은 새 줄 끝에 남긴다. 문자열이 아닌 원소가 섞인 배열,
불리언이 아닌 `set_enabled.enabled`, 공백이거나 문자열이 아닌 `set_run_id.run_id`,
모르는 `kind`와 키, 두 번 적은 키, `fields` 안의 `source_id`는 400
`invalid_request`다. 답은 `{"source_text": …}`이다.

주석과 요청이 가리키지 않은 줄은 그대로 남는다. 하나만 다르다. 빈 배열을 항목으로
바꿀 때 그 키의 줄이 사라지고, 그 줄 끝의 주석과 여러 줄로 적은 빈 배열 안의 주석도
같이 사라진다. 다음 조건을 채운 원문만 고친다. `set_enabled`·`set_run_id`는 1번과
해당 루트 키의 타입만 검사하므로 `[binding]`의 배열 형식 때문에 거절되지 않는다.
배열 변경은 요청이 가리키는 배열(`sources` 또는 `records`)에만 2~4번을 적용한다.
어긋나면 422 `uneditable_form`으로 답하고, 그 원문은 위의 원문 편집으로 고친다.
이 판정은 id를 보기 전에 한다.

1. loader의 parser로 읽히고 열린 채 끝나는 값이 없다.
2. 첫 표 머리줄 앞에 `binding`으로 시작하는 키가 없다(`binding.sources = …`, `binding = { … }`).
3. `binding`이 없거나 표다. 그 배열은 없거나, 빈 배열이거나, 모든 항목이
   `[[binding.sources]]` 또는 `[[binding.records]]`로 적혀 있다.
4. 항목마다 한 줄 문자열 `source_id`가 있고 서로 다르다.

고친 원문은 내보내기 전에 다시 읽어, 원래 문서에 요청만 적용한 것과 같은지 본다.
항목 아래 하위 표가 있는 선언처럼 줄 단위 편집이 다른 값을 건드리는 경우는 여기서
422가 된다. 마지막 항목을 빼면 한 줄 `sources = []`나 `records = []`로 적는다.
`[binding]`에 다른 키나 주석이 없는 `sources = []` 선언은 항목을 넣고 뺀 뒤 원문
바이트가 그대로 돌아온다. 다른 키나 주석이 함께 있던 빈 배열은 자리가 달라질 수
있지만 읽은 내용은 같다. `records`가 없던 선언에 넣었다 빼면 한 줄 `records = []`가
남는다. 운영자 소유 선언에서 loader는 이를 권한 없음으로 읽는다. 다른
소유자의 선언은 `records` 키가 있으면 빈 배열이라도 거절한다.

## 세 revision과 저장 영수증

| 값 | 뜻 |
|---|---|
| `source_revision` | 읽은 파일 원문 bytes의 SHA-256. 주석만 바뀌어도 바뀐다. 편집 충돌 확인에 사용한다. |
| `desired_revision` | 패키지와 입력 연결을 해석한 의미적 설정 revision. 잘못된 선언에는 없을 수 있다. |
| `applied_revision` | 실제 설치에 적용된 설정 revision. 기존 Lane 설정 상태에서 확인한다. |

저장 영수증은 `created`, `saved`, `unchanged`를 구분한다. 파일 교체 뒤 디렉터리의
영속화를 확인하지 못한 경우 `durability="unconfirmed"`와 상세 내용을 반환한다.
이 결과를 파일이 바뀌지 않았다는 뜻으로 해석하거나 성공한 작업을 무조건 반복하지 않는다.
현재 원문과 실제 적용 상태를 다시 확인한다.

같은 MASC 프로세스의 HTTP·Keeper 편집과 재조정·제거는 같은 설정 잠금을 사용한다.
두 편집기 요청이 같은 원문 revision으로 저장하면 하나만 적용되고 나머지는 변경 충돌을
받는다. 이 보장은 해당 소유자를 통해 이루어진 저장 사이에 적용된다.

외부 프로그램의 직접 파일 수정은 계속 사용할 수 있지만 이 잠금을 공유하지 않는다.
저장 전 두 번의 원문 확인은 이미 보이는 외부 변경을 검출한다. 마지막 확인 이후 파일
교체 직전의 외부 저장까지 원자적으로 막지는 못하며, 그 구간에서는 나중 저장이 앞선
변경을 덮어쓸 수 있다. Dashboard/Keeper와 외부 프로그램이 동시에 같은 파일을 저장할
때는 이 차이를 고려해야 한다. 원문 revision만으로 임의의 외부 편집기까지 분산
compare-and-swap을 보장하지 않는다. 잘못된 외부 변경은 기존 재조정 진단으로 표시된다.

삭제는 Dashboard의 **Remove TOML + worker**를 쓰거나 선언 파일을 제거한다.
TOML 관리 설치의 제거 요청은 일치하는 선언 파일도 디스크에서 삭제한다. 변경된 선언은 거절하며
다른 인스턴스가 이어받은 선언은 보존한다. 수동 Attach 인스턴스의 **Remove worker**는
선언 파일 없이 해당 worker를 정리한다. 해당 설치가 소유한 자원만 정리하며,
이전 관측과 선택한 근거를 삭제하는 기능은 아니다.
이 편집 경로는 Keeper의 기존 도구 권한이나 다른 활동의 필수 절차를 추가하지 않는다.

A retained draft needs a fresh file read after workspace authority changes. Reading a comparison leaves the draft unchanged; choose **Use current file revision** or **Replace draft with current file** before saving it.
