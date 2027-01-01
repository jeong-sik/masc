# Dashboard·Keeper에서 같은 Lane TOML 편집하기

Lane 설치의 정본은 `<resolved-config-root>/lane-addons/*.toml`이다. Dashboard와
Keeper의 선언 편집 경로도 이 파일을 읽고 저장한다. 패키지 구현은 `lane.toml`과
그 패키지가 제공하는 Skills·scripts·실행 환경에 있고, 설치 선언은 사용할 패키지와
MASC 원천·다른 Lane 출력 사이의 연결을 지정한다.

## Dashboard

관리자 계정으로 **Lanes → Add-on**을 연다. 설치할 패키지와 원문을 지정해
새 파일을 만들려면 **+ 등록**에서 패키지와 파일 이름을 고른다. **고급 설정**에서 원문을 확인한 뒤
**설정 저장 및 등록**을 누른다. 기존 설치는 **현재**에서 모듈을 고른 뒤
**연결과 설정**에서 TOML을 열어 편집한다. 파일 안의 경로는
[TOML 설치 가이드](lane-addon-toml.md)를 참고한다.

Webhook 연결이 있는 파일은 **Webhook 설정 → TOML 열기**로 표시된다.
수신·발신 개수, 연결 이름, 출력과 동작은 저장된 파일 기준이다.
**커넥터 타임라인 → 기록**에서 기록 옆의 **Webhook 설정**을 누르면 해당 설치의
현재 설정이 상세 맨 위에 나온다. 예전 기록의 설치를 찾을 수 없으면
다른 파일을 대신 열지 않는다. 연결 설정은 [Webhook 가이드](lane-webhooks.md)를 참고한다.

랙에서 켜기·끄기, 묶음 이동, 입력과 기록 권한 변경을 누르면 설치 ID를 다시 확인한다.
같은 경로에 다른 설치가 들어오면 목록을 새로고침한 뒤 대상을 다시 선택한다.
설치 ID를 보내지 않는 이전 서버에서는 목록과 파일의 버전이 같을 때만 자동 편집한다.
파싱할 수 없는 파일은 일반 랙의 **열기**에서 원문을 직접 고칠 수 있다.

**저장**은 파일을 쓰고 서버가 다음에 설정을 읽을 때 반영한다. 실제 worker와
입력 연결은 Add-on의 적용 상태에서 확인한다. 작업 중 다른 편집자가 파일을
바꿨다면 저장이 거절되고 초안이 남는다. **다시 읽기**는 편집 중인 원문을
현재 파일로 교체한다. 보관할 변경은 다시 읽거나 닫거나 다른 화면으로 이동하기 전에
따로 복사한다.

### 랙에서 입력과 기록 권한 편집하기

Lanes → Add-on 랙에서 모듈을 고르면 선언 카드에 **입력**(`[[binding.sources]]`)과
**기록 권한**(`[[binding.records]]`) 칸이 있다. 파일에 적힌 항목과 worker가 지금 돌고 있는
항목을 나란히 보여 준다. 파일에만 있는 항목은 「worker 에 아직 없음」, worker에만 있는
항목은 「파일에서 빠짐 · worker 에 아직 남음」으로 적는다. 같은 `source_id`라도 값이 다르면
다른 항목으로 보며, `binding.records` 키가 없으면 권한 없음으로 읽는다.

- **입력(`[[binding.sources]]`)**: 같은 묶음(`run_id`)에서 돌고 있는 다른 모듈의 출력을
  골라 **잇기**를 누르면 `lane_output` 입력이 파일에 들어간다. 파일에 이미 있는 id를 적으면
  버튼이 **선 옮기기**가 된다. 그 아래 **다른 입력 소스 추가 · 바꾸기**에서 `snapshot_file`,
  `msx_capture`, `dos_capture`, `browser_document`를 추가하거나 바꿀 수 있고,
  파일에 적힌 비-`lane_output` 줄은 **편집**으로 현재 값을 불러와 고칠 수 있다. 파일에 있는
  모든 입력 줄마다 **빼기**(`remove_source`)가 제공된다.
- **기록 권한(`[[binding.records]]`)**: **기록 권한 추가 · 바꾸기**에서 `board`
  (`visibilities`: `public`, `unlisted`, `internal`, `direct` 중 1개 이상), `repository`
  (`repository_id`, 저장소 상대 경로 `paths` 를 한 줄에 하나씩), `wiki`,
  `github_pulls`(`repository_id`)를 추가하거나 바꿀 수 있다. 파일에 적힌 줄마다 **편집**과 **빼기**(`remove_record`, 마지막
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
| 읽기 | `GET /api/v1/lane-addons/declaration` | 설정 목록의 정확한 `source_path` 또는 운영자가 생성한 `file_name` 중 하나 |
| 생성 | `POST /api/v1/lane-addons/declaration` | `mode="create"`, `file_name`, `source_text` |
| 수정 | 같은 POST | `mode="save"`, `file_name`, `source_text`, 읽기 결과의 `expected_source_revision` |
| 삭제 | 같은 POST | `mode="remove"`, `file_name`, 읽기 결과의 `expected_source_revision` |
| 입력 항목 하나 고친 글 받기 | `POST /api/v1/lane-addons/declaration/edit` | `source_text`, `change` |

마지막 행은 Dashboard가 쓰는 길이다. Keeper 도구로는 내보내지 않는다.

운영자는 생성 응답을 받지 못했을 때 요청에 넣었던 `file_name`으로 같은 파일을
조회할 수 있다. 서버는 현재 설정 디렉터리에서 직접 읽으므로 목록 갱신을 기다릴
필요가 없다. 다른 운영자가 먼저 같은 이름의 파일을 만들 수도 있다. 응답의
`source_text`가 보낸 원문과 일치하는지 확인하고 설치 ID와 연결까지 대조한 뒤
키 등록이나 배선을 진행한다. HTTP 404와 `code="not_found"`를 함께 받으면 조회 시점에
파일이 없다. 조회 실패나 목록에서 보이지 않는다는 이유로 파일이 없다고 판단하지
않는다. 생성 재시도에도 같은 파일명을 사용한다. 먼저 도착한 생성이 있으면 나중
요청은 충돌로 거절된다. Keeper의 조회에는 기존대로 `source_path`를 사용한다.

`file_name`은 설정 디렉터리 바로 아래의 `.toml` 파일 이름이다. 임의의 호스트 파일이나
패키지 구현 파일을 편집하는 통로가 아니다. 생성 요청에는 revision을 넣지 않는다.
수정과 삭제 요청은 읽었던 원문의 SHA-256을 요구하며, 빈 문자열이나 null로 이를 대신하지
않는다. 삭제 요청에는 `source_text`를 넣지 않는다.

읽기 결과에는 원문과 `source_revision`, `desired_revision`, 검증 진단이 들어 있다.
로더가 읽은 `installation_id`, `enabled`, `run_id`, `binding`, `webhook_ports`도
들어 있다. `enabled`의 기본값은 `true`다. 각 Webhook 항목에는 연결 이름 `id`,
방향 `direction`과 `port`가 있다. 수신(`inbound`)의 포트는 출력 ID,
발신(`outbound`)의 포트는 동작 ID다. 연결이 없으면 빈 배열이다. 로더가 선언을
거절하면 이 다섯 필드와 `desired_revision`은 모두 null이다. 저장 영수증의
`document`와 Keeper 도구의 결과도 같은 형식을 쓴다.

기존 파일이 잘못되어도 원문을 읽어 고칠 수 있다. 저장할 새 선언이 잘못되었거나
다른 선언의 설치 ID와 충돌하면 파일을 교체하지 않고 오류를 반환한다. 기존 worker는
그 오류 때문에 중단되지 않는다.

## 입력 항목 하나만 고친 글 받기

`POST /api/v1/lane-addons/declaration/edit`는 선언 원문과 요청 하나를 받아
`binding.sources`·`binding.records`의 항목 하나, `binding`의 문자열 설정 하나 또는 루트 키(`enabled`, `run_id`)를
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
| `set_binding_string` | `binding` 안에서 `change.key` 하나를 문자열 `change.value`로 설정한다. 키는 따옴표 없이 적을 수 있는 이름 하나다 | `sources`, `records`, 경로, 문자열이 아닌 요청 값은 400 `invalid_request`. 기존 값의 타입이 다르면 422 `uneditable_form` |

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

저장 영수증은 `created`, `saved`, `unchanged`, `removed`를 구분한다. `removed`의
`document`는 지운 파일에 있던 내용이다. 파일을 바꾸거나 지운 뒤 디렉터리의 영속화를
확인하지 못한 경우 `durability="unconfirmed"`와 상세 내용을 반환한다.
이 결과를 파일이 바뀌지 않았다는 뜻으로 해석하거나 성공한 작업을 무조건 반복하지 않는다.
현재 원문과 실제 적용 상태를 다시 확인한다.

파일이 바뀐 후 소유자 기록 갱신이나 권한 재확인이 실패해도 파일 작업의 결과는
유지된다. `write.owner_recheck_required=true`이면 현재 파일과 소유자 기록을
다시 확인한다. 이때 운영자 이외의 호출자에게는 `document` 대신 `null`을 반환한다.

Dashboard는 영수증의 작업 종류와 파일명, 원문을 보낸 요청과 대조한다. 수정과
삭제는 처음 읽은 경로와 버전도 대조한다. 결과를 확인할 수 없으면 원문 편집기의
초안을 유지한다. Patchbay 연결 마법사는 디스크 반영이나 소유자 확인이 끝나지
않으면 키 등록과 케이블 연결을 중단한다. 모듈 목록에서 파일과 실행 묶음, 포트를
확인하고 이미 등록된 모듈의 설정에서 이어간다.

마법사의 **저장한 선언 확인**은 원문을 읽기만 한다. 생성하려던 파일이 없거나
수정 전 원문과 버전이 그대로일 때만 **같은 파일에 다시 저장**을 제공한다.
이미 반영되었다면 **기존 설정으로 이어가기**로 같은 버전과 같은 본문을 보내
디스크 반영과 소유자 확인을 마친다. 원래 키가 이 화면에 남아 있을 때만 사용할 수
있다. 키가 비어 있을 때만 등록하고, 중간에 패치나 대상이 바뀌면 배선을 건너뛴다.
다른 탭에 다녀오면 파일을 조회하고 기존 트리거 설정을 열 수 있다. 입력했던 키는
탭을 떠날 때 지운다. 초안을 닫아도 서버에 저장된 파일은 삭제되지 않는다.

키 등록 요청의 응답이 끊기거나 다른 연결의 정보가 오면 **키 상태만 확인**을
누를 수 있다. 연결을 읽을 때 키가 있었는지만 확인한다. 키와 배선을 변경하지
않으며, 저장된 키가 내가 입력한 값과 같은지는 알 수 없다.

마법사의 첫 키 등록과 **서명 키 다시 저장**은 모두 `create_only=true`를 쓴다.
등록 결과가 확인되지 않으면 케이블도 보류한다. 재시도할 때는 해당 설치의 연결과
키 상태부터 다시 읽는다. 서버가 이 조건을 지원하지 않으면 조건을 빼고 재전송하지 않는다.

키가 이미 있다면 앞선 요청에서 저장된 키일 수도 있다. 서버는 그 값을 보여 주지 않는다.
입력한 키를 확인하려면 이 화면을 닫기 전에 복사한다. 기존 키를 유지하려면 교체하지 않고
모듈에서 설정을 확인한다. **이 키로 교체하고 이어가기**를 누르면 선언 버전과 소유자,
연결, 원래 선택한 패치와 대상을 다시 확인하고 기존 키를 덮어쓴다. 이전 키를 쓰는
발신자도 새 키로 바꿔야 한다. 키 등록이 확인되고 연결 대상이 그대로일 때만 배선한다.

이미 연결한 뒤 **서명 키 변경**에서 응답을 확인하지 못했다면 입력한 값은 현재
교체 폼에만 남는다. 폼을 닫거나 페이지를 떠나면 지운다. 이전 키는 복사와 예제에서
빼고, 키 저장이 확인될 때까지 발신자 예제와 설치 절차, 테스트 신호 전송과 외부
서비스 등록을 보류한다. 조회나 저장 권한이 거절되면 입력을 지운다.
**키 상태만 확인**은 현재 연결과 키 유무를 읽는다. **새 키 등록**은 자리가 비어
있을 때만 저장한다. **입력한 키로 교체**는 저장 시점의 기존 키를 덮어쓴다.
키가 계속 있는 상태에서 값만 바뀌면 조회로는 그 변경을 구별할 수 없다.
기존 케이블을 다시 저장하거나 외부 서비스 등록을 자동으로 반복하지 않는다.

같은 MASC 프로세스의 HTTP·Keeper 편집과 재조정·제거는 같은 설정 잠금을 사용한다.
두 편집기 요청이 같은 원문 revision으로 저장하면 하나만 적용되고 나머지는 변경 충돌을
받는다. 이 보장은 해당 소유자를 통해 이루어진 저장 사이에 적용된다.

외부 프로그램의 직접 파일 수정은 계속 사용할 수 있지만 이 잠금을 공유하지 않는다.
저장 전 두 번의 원문 확인은 이미 보이는 외부 변경을 검출한다. 마지막 확인 이후 파일
교체 직전의 외부 저장까지 원자적으로 막지는 못하며, 그 구간에서는 나중 저장이 앞선
변경을 덮어쓸 수 있다. 삭제도 원문을 확인한 뒤 지우기 직전에 들어온 외부 저장은 막지
못한다. Dashboard/Keeper와 외부 프로그램이 동시에 같은 파일을 저장할
때는 이 차이를 고려해야 한다. 원문 revision만으로 임의의 외부 편집기까지 분산
compare-and-swap을 보장하지 않는다. 잘못된 외부 변경은 기존 재조정 진단으로 표시된다.

삭제 요청(`mode="remove"`)은 읽었던 revision 그대로인 선언 파일 하나만 지운다. 꺼 둔 선언과
loader가 거절하는 선언도 지운다. 복사본은 남기지 않는다. 돌고 있던 worker는 다음
완전한 설정 읽기에서 정리된다. 폴더에 읽지 못하는 다른 파일이 있으면 그 파일을 고칠 때까지 계속 돈다.
읽은 뒤에 파일이 바뀌었으면 지우지 않고 `revision_conflict`로 답한다.
운영자에게는 지금 원문도 함께 돌려준다. 파일이 없으면 `not_found`다. Keeper는 자기가 고칠 수
있는 파일만 지운다. `operator_authority = true`가 적힌 파일은 운영자만 지운다.
Dashboard의 **등록 해제**가 이 요청을 보낸다. 누르면 파일을 읽고, 확인하면 그때 읽은 revision을 보낸다.

`masc_lane_detach`는 돌고 있는 인스턴스를 가리킨다. worker를 먼저
정리하고, 그 인스턴스를 붙인 선언 파일도 디스크에서 삭제한다. 변경된 선언은 거절하며 다른
인스턴스가 이어받은 선언은 보존한다. 수동 Attach 인스턴스는 지울 선언 파일이 없어 worker만
정리한다. 정리 전에 확인한 원문과 경로가 정리 중 바뀌면 파일을 남기고
`kept`와 `changed_during_cleanup`을 반환한다. 정리 후 삭제할 파일을 다시 확인할 수
없을 때는 `recheck_failed`로 알린다. 두 경우 모두 워커 정리는 완료됐고 현재 선언에
따라 워커가 다시 실행될 수 있다. 두 방법 모두 해당 설치가 소유한 자원만 정리하며, 이전 관측과 선택한 근거를
삭제하는 기능은 아니다.
이 편집 경로는 Keeper의 기존 도구 권한이나 다른 활동의 필수 절차를 추가하지 않는다.

A retained draft needs a fresh file read after workspace authority changes. Reading a comparison leaves the draft unchanged; choose **Use current file revision** or **Replace draft with current file** before saving it.
