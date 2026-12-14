---
status: runbook
---

# 업무 서비스를 Keeper 에 붙이기

[English](KEEPER-IDENTITY-MANUAL.md)

Keeper 하나에 Jira 나 Notion 같은 서비스를 붙이면, 그 서비스의 도구가 그 Keeper
표면에 올라옵니다. 붙이는 건 브라우저에서 한 번 승인하는 일이고, 승인하고 나면
토큰은 그 Keeper 전용 시크릿으로 들어갑니다. 다른 Keeper 는 못 씁니다.

`config/identity/` 에 선언된 서비스가 89개입니다. 목록은 화면이 보여주니 여기
적지 않습니다.

## 두 가지 경우

| | 서비스 | 준비 |
|---|---|---|
| **바로 됨** | 71개 — Atlassian, Linear, Notion, Sentry, Stripe, Algolia, CircleCI, DeepL, Postman, Sanity … | 없음 |
| **앱을 먼저** | Slack, Figma, Google 8개, Asana, Zendesk 등 | 각 서비스에서 앱 하나 |

갈리는 이유는 하나입니다. 앞쪽은 masc 가 필요할 때 스스로 클라이언트를 등록할 수
있고, 뒤쪽은 그 창구를 안 열어 둡니다. masc 는 로그인할 때마다 그때 서버가 받는
callback 주소로 클라이언트를 새로 등록합니다. 그래서 서버 base URL 을 바꿔도 예전
주소로 등록된 클라이언트 때문에 로그인이 막히지 않습니다. Google 은 아예 안 하고, Figma 는 열어는
뒀는데 아무나 쓰면 403 을 냅니다.

GitHub 은 어느 쪽도 아닙니다. 그 Keeper 의 GitHub CLI 가 이미 가진 토큰으로
붙습니다. 그러니 먼저 `masc keeper-github login --keeper <이름>` 으로 Keeper 를
로그인시킵니다. `remote_ssh` Keeper 의 로그인은 그 기기에 남습니다. masc 는 그
Keeper 의 GitHub 요청을 그 기기에서 보냅니다. 그래서 그 기기에는 `gh` 와 `curl` 이
있어야 합니다.

## 바로 되는 것

대시보드 Keeper 화면의 `업무 서비스 연결` 에서 `연결` 을 누릅니다. 새 브라우저
탭에 서비스의 동의 화면이 열립니다. 안 열리면 패널에 링크가 나옵니다.

## 앱을 먼저 만들어야 하는 것

만들 때 **redirect URI** 를 이 masc 의 콜백 주소로 넣어야 합니다.

```
<이 서버의 base URL>/api/v1/keepers/oauth/callback
```

만든 다음 id 와 secret 을 넣습니다.

- 대시보드: 그 서비스 줄의 `내 앱 쓰기`
- 직접: `POST /api/v1/keepers/oauth/client`
  `{"provider":"slack","client_id":"…","client_secret":"…"}`

이 값은 Keeper 하나가 아니라 **이 masc 전체**가 씁니다. 한 번 넣으면 끝입니다.
응답은 비밀키가 저장됐는지만 알려주고 값은 돌려주지 않습니다.

**Google 은 여덟 개가 앱 하나를 같이 씁니다.** Cloud 프로젝트에서 OAuth 클라이언트를
하나 만들고 어느 한 곳에 넣으면 Gmail·Drive·Docs·Sheets·Slides·Calendar·Chat·
Contacts 가 다 그걸 읽습니다. 클라이언트는 원래 서비스가 아니라 인증 서버에 속하는
것이고, 여덟 개가 같은 `accounts.google.com` 을 쓰기 때문입니다.

### 순서

**0. 콜백 주소부터 정합니다**

앱을 만들 때 넣을 주소는 이겁니다.

```
<접속한 masc 주소>/api/v1/keepers/oauth/callback
```

일반 서비스는 요청이 들어온 주소를 그대로 따릅니다. `MASC_HTTP_BASE_URL` 에
터널 공개 주소가 들어 있더라도 대시보드나 TUI 를 `http://127.0.0.1:<port>` 로
열면 `http://127.0.0.1:<port>/api/v1/keepers/oauth/callback` 을 쓰고, 공개
`https://` 주소로 열면 그 공개 콜백을 씁니다. 요청 맥락이 없을 때는
`MASC_HTTP_BASE_URL` (없으면 바인딩 주소)을 씁니다. 대시보드의 `앱 설정`
창이 해당 서비스가 실제로 쓸 콜백 주소를 그대로 보여줍니다.

**Slack 과 Calendly 는 이 주소가 https 여야 합니다(`callback = "https"`).**
Slack 문서가 "Redirect URL must also use HTTPS" 라고 못박고, Calendly 도
프로덕션 등록에서 평문 `http://` loopback 을 거절하므로 `http://127.0.0.1:8935/...`
로는 연결할 수 없습니다. `callback = "https"` 가 선언된 서비스는 로컬 HTTP 로
로그인을 시작해도 `https://` 인 `MASC_HTTP_BASE_URL` (또는 `https://` 요청
주소)을 씁니다. 이 서비스들을 쓸 거면 `MASC_HTTP_BASE_URL` 을 밖에서 닿는 https
주소로 두고 masc 를 다시 켭니다. 그 값은 콜백 주소만 바꾸는 게 아니라 서버가
자기 것으로 인정하는 Host 도 정합니다 — 안 맞으면 터널로 들어온 요청이
`request_authority_untrusted` 로 거절됩니다.

Google 과 Figma 는 http 로컬 주소를 받는지 문서에 안 나옵니다. 지금 주소로 먼저
해보고, 거절당하면 Slack 과 같은 https 주소를 씁니다.

**1. Slack**

1. `api.slack.com/apps` 에서 앱을 만듭니다.
2. OAuth & Permissions → Redirect URLs 에 위 콜백 주소를 넣습니다.
3. 필요한 User Token Scopes 를 지정합니다.
4. Basic Information 에서 Client ID 와 Client Secret 을 복사합니다.
5. 대시보드 → 그 Keeper → `업무 서비스 연결` → Slack 줄의 `내 앱 쓰기` 에 넣고
   저장합니다.
6. Slack 을 눌러 연결합니다.

**2. Figma**

1. `figma.com/developers/apps` 에서 앱을 만듭니다.
2. Redirect URL 에 콜백 주소를 넣습니다.
3. Client ID 와 Client Secret 을 복사합니다. **Secret 은 이때 한 번만 보여줍니다.**
4. `내 앱 쓰기` 에 넣고 저장합니다.
5. Figma 를 눌러 연결합니다.

**3. Google — 여덟 개가 앱 하나**

1. Google Cloud Console 에서 프로젝트를 고르고 APIs & Services → Credentials 로
   갑니다.
2. OAuth client ID 를 만듭니다(Web application).
3. Authorized redirect URIs 에 콜백 주소를 넣습니다.
4. Client ID 와 Secret 을 `내 앱 쓰기` 에 **한 번만** 넣습니다. Gmail 에 넣든
   Sheets 에 넣든 여덟 개가 다 읽습니다.
5. 쓰고 싶은 제품을 하나씩 눌러 연결합니다. 앱은 하나지만 **동의는 제품마다 한 번**
   입니다 — 각 제품이 자기 권한을 따로 요구합니다.

**4. Asana**

1. Asana Developer Console(`app.asana.com/0/my-apps`)에서 일반 API 앱이 아닌 **MCP app**을 만듭니다.
2. OAuth Redirect URLs에 `앱 설정` 창이 보여 주는 콜백 주소(로컬 loopback 또는 공개 `https://`)를 넣습니다.
3. **Manage distribution**에서 Keeper가 접근할 Asana 워크스페이스를 허용합니다.
4. Asana 줄의 `앱 설정`에 Client ID와 필수 항목인 Client Secret을 모두 넣고 저장합니다. OAuth Scopes는 비워 두세요(masc가 Asana의 `default` 스코프를 보내며, 세부 스코프를 직접 넣으면 MCP app에서 거절됩니다).
5. Asana를 눌러 연결합니다. 이전에 Asana v1으로 연결했던 Keeper도 v2 앱 저장 후 다시 연결해야 합니다.

## 붙고 나면

도구 이름은 `<서비스>_<원래이름>` 입니다. Jira 이슈 조회는 `atlassian_getJiraIssue`
가 됩니다. 서비스가 이름을 겹쳐 써도 섞이지 않습니다.

도구 실행 상세를 볼 수 있는 사람은 Dashboard의 **Keeper 채팅**과 **도구 상세**에서
검색·조회 결과를 카드로 볼 수 있습니다. Confluence 문서, Jira 이슈, Atlassian Rovo 검색,
GitHub 이슈와 PR, Google Drive 파일을 지원합니다. 제목 옆에 원문 링크가 있으면 새 탭으로
열립니다. 카드 아래에서 나머지 항목과 결과 원문을 펼칠 수 있습니다.

이전 대화에서 도구를 펼치면 저장된 결과를 불러옵니다. MASC가 긴 원문을 나눠 보냈다면
마지막 부분까지 불러온 뒤에 서비스별 카드가 표시됩니다. 실패하거나 형식이 맞지 않으면
원문을 볼 수 있습니다. 이 화면에서 결과를 확인해도 외부 도구는 다시 실행되지 않습니다.

**여기서 보기**를 누르면 해당 응답에 담긴 본문과 항목별 정보가 펼쳐집니다.
검색 결과에 발췌문만 있으면 그 부분까지 읽을 수 있습니다. **Confluence에서 열기**처럼
서비스명이 있는 링크는 확인 가능한 원문 주소가 있을 때 표시합니다.
좁은 창에서는 **넓게 보기**를 누르세요. 표 필터나 문서 페이지를 유지한 채 큰 창으로
옮겨집니다. Esc로 돌아올 수 있습니다.

### 여러 Keeper의 커넥터 호출을 시간순으로 보기

관리자는 Dashboard 왼쪽 **Keepers** 바로 아래의 **커넥터 타임라인**에서 워크스페이스에
연결된 서비스의 호출을 함께 볼 수 있습니다. 사이드바를 접으면 시계 아이콘으로 표시됩니다.
모바일은 **More → 커넥터 타임라인**을 누르세요. 키보드로는 **⌘K** 또는 **Ctrl+K**를
누르고 `타임라인`을 검색하세요. 바로 가기 주소는 `#/keepers?view=connectors`입니다.
공용 Keeper 목록에서 도구 기록을 읽을 권한이 있는 Keeper만 포함합니다.
서비스를 꺼 두었다면 기록 옆에 **현재 꺼짐**으로 표시합니다. 연결을 제거하면
다음 연결 목록을 읽은 뒤 해당 서비스의 기록도 타임라인에서 빠집니다.
서비스를 켜고 끌 때는 선택한 필터와 조회 범위를 유지합니다. 관리자 화면은 한 번에
최대 200명씩 명단을 이어 읽습니다. 조회 도중 워크스페이스나 명단이 바뀌면
**다시 불러오기**로 처음부터 읽으세요. 서버가 다음 페이지를 지원하지 않거나
읽지 못한 항목이 있을 때는 **Keeper 목록 일부**가 표시되고, 확인한 Keeper의
호출만 보입니다.

- **Keeper**에서 한 명 또는 여러 명을 고르고 **서비스**에서 Slack과 GitHub처럼
  비교할 서비스를 선택하세요. 결과의 Keeper 이름이나 서비스명을 누르면 그 항목만
  남습니다. 여러 항목을 선택하고 **완료**를 누르면 첫 결과부터 볼 수 있습니다.
  서비스 한 곳에서 여러 작업을 했다면 **작업**으로 더 좁힐 수 있습니다.
- **범위**에서 여러 워크스페이스, 프로젝트, Webhook 설치, Task를 고르면 하나라도
  해당하는 활동을 모읍니다. 행에서 범위를 누르면 그 항목만 봅니다. 프로젝트는
  호출에 명시된 GitHub 소유자와 저장소, Sentry 조직과 프로젝트, Atlassian
  클라우드와 프로젝트 키를 사용합니다. 검색어나 결과 본문에서 추측하지 않습니다.
  **Task 열기**로 호출에 기록된 Task를 확인할 수 있습니다.
- **목록**에서 필요한 행만 **결과 보기**로 펼치거나 **상세**로 카드를 함께 보세요.
  **기간**의 시간대별 막대는 나머지 필터에 맞고 시각이 기록된 활동을 집계합니다.
  09를 누르면 선택한 날짜마다 오전 9시부터 9시 59분까지의 기록을 봅니다.
- **기간**은 브라우저의 현지 날짜로 호출일을 거릅니다. **최신순**을 누르면 오래된
  호출부터 봅니다. 문서의 수정일이나 메시지 작성일은 카드 안에 따로 나옵니다.
  **활동 상태**가 완료여도 조회된 배포나 테스트는 실패일 수 있습니다.
- 검색은 Keeper, 서비스, 작업 이름을 대상으로 합니다. **대화 열기**는 해당 Keeper의
  채팅으로 이동합니다. **필터 초기화**로 전체 목록으로 돌아가세요.
- 처음에는 Keeper마다 최근 도구 호출 50건에서 연결 서비스 호출을 찾습니다.
  **이전 호출 50건 더 확인**으로 Keeper당 최대 200건까지 넓힐 수 있습니다.
  기간 필터도 읽어 온 기록에만 적용됩니다. 실패나 공백이 표시되면 해당 목록을
  펼쳐 어느 Keeper인지 확인하고 **새로고침**을 누르세요.
- 화면 가까이 온 결과부터 읽습니다. 응답이 여러 페이지이면 **이어서 불러오기**로
  끝까지 받았을 때 지원되는 카드가 나타납니다. 전용 보기가 없는 작업은 **결과 원문**을 펼치세요.
- 같은 호출의 원본이 준비 중이거나 보관되지 않은 경우 **호출 기록 미리보기**에서
  기록에 남은 부분을 확인할 수 있습니다. **다시 확인**으로 원본을 받으면 미리보기를 대체합니다.
  **저장 참조** 옆의 크기는 별도 보관된 응답의 크기입니다. 참조를 펼치면 기록된 위치 정보만 보입니다.

### Webhook과 채널 메시지를 함께 보기

**전체**는 도구 호출, 수발신 기록, 패치 활동을 시간순으로 보여 줍니다. **수신**과
**발신**으로 방향을 고른 다음 서비스를 선택하세요. 예를 들어 **발신 → Webhook**에서
등록 이름, 연결 이름, 응답 코드를 확인하거나 **수신 → Slack**에서 채널 이름을
검색할 수 있습니다. **도구 호출**을 누르면 기존 결과 카드만 보입니다.

- **패치**에는 저장된 케이블별 **마지막 신호**와 아직 **전달 대기** 중인 항목이
  나옵니다. **범위**에서 패치 ID를 고르거나 **패치 열기**로 현재 설정을 확인하세요.
  마지막 신호 옆에는 현재 배선을, 전달 대기에는 계획 당시의 배선을 표시합니다.
  대기 항목의 시각은 전달 계획의 기준 시각입니다. 케이블이 울린 뒤 수신이나
  작업이 완료됐는지는 해당 기록에서 확인하세요. 이 목록은 전체 실행 이력이
  아니며 새로고침하면 처리된 대기 항목은 사라집니다.
- 관리자는 수발신 기록에서 **Webhook 설정**을 누르면 해당 설치의 선언 파일을
  바로 볼 수 있습니다. 기록이 없어도 **Lanes → Add-ons**에서 설치를 고를 수 있습니다.
  **Webhook 설정**에는 저장된 파일 기준으로 수신·발신 연결 수와 이름, 연결된
  출력·동작이 표시됩니다. **TOML 열기**에서 `[[webhooks]]`를 편집하세요.
  파일을 저장하면 서버가 다음에 설정을 읽을 때 반영합니다. 연결 수는 전송 실적이나
  실행 상태를 뜻하지 않습니다. [Webhook 설치와 연결 안내](guides/lane-webhooks.md)를 참고하세요.
- Slack 워크스페이스 ID와 Discord 서버 ID는 수신하거나 답장할 때 확인한 값입니다.
  채널 이름이 같다면 ID로 검색하세요. 과거 기록과 소속을 확인할 수 없는 발신에는
  ID가 없습니다. 현재 설정으로 과거 소속을 추정하지 않습니다.
- 도구 연결이 없는 Keeper도 Slack과 Discord의 메시지 수신, 채널 관찰, 답장과
  게시 기록을 볼 수 있습니다. Telegram과 iMessage도 지원되는 수발신 경로에서
  기록합니다. Keeper가 지정되지 않은 Webhook은 **공용**으로 표시되며
  특정 Keeper를 선택하면 목록에서 빠집니다.
- **수신됨**은 MASC가 접수했다는 뜻입니다. **전송 확인**은 채널이 성공을
  반환했거나 Webhook이 HTTP 2xx를 반환했다는 뜻입니다. 상대방의 열람 여부나
  후속 작업 완료 여부는 알 수 없습니다. **전송 미확인**이면 중복 발송을 피하도록
  수신처에서 확인하세요. **발신 안 됨**은 전송 전 중단된 경우입니다.
- 최신 수발신 100건부터 읽습니다. **이전 수발신 더 보기**로 범위를 넓히고
  **새로고침**으로 최신 기록을 다시 읽으세요. 숫자와 필터는 불러온 기록 기준입니다.
  수발신 조회만 실패하면 **수발신 다시 시도**로 도구 결과를 유지한 채 다시 읽습니다.
- 기록 기능이 설치된 뒤 접수하거나 전송한 활동부터 표시합니다. 본문, 헤더, URL은
  이 목록에 저장하지 않습니다. 서버 종료, 저장 실패, 대기열 초과 시 일부 활동은
  빠질 수 있습니다. 이 화면에서는 다시 보내지 않습니다.

### 받은 결과 탐색하기

| 받은 결과 | Dashboard에서 할 수 있는 일 |
| --- | --- |
| Jira·GitHub·Asana 작업, Slack 대화, Gmail·Resend 메일, Notion 페이지 | 여러 건이면 **표**로 정렬합니다. 상태·담당자·채널 같은 필드가 있으면 **차트**에서 집계 기준을 고릅니다. 막대를 누르면 그 항목만 표에 남습니다. **필터 해제**로 전체를 봅니다. |
| Google Sheets 범위, Supabase SQL 행 | Sheets에서 제목 줄이 있으면 **첫 행을 열 이름으로**를 켭니다. **차트**에서 항목 열과 숫자 열을 고르고 막대와 선을 바꿉니다. 넓은 범위는 열을 나눠 탐색합니다. |
| Datadog 지표와 로그, Amplitude 지표 | 계열을 골라 표·막대·선으로 봅니다. 측정값이 없는 시점은 선을 끊습니다. 로그는 본문과 등급을 함께 읽습니다. |
| Railway 배포, Cloudflare Workers, Sentry 이슈, GitHub Actions | 상태와 환경, 오류 건수 등 응답에 있는 정보를 비교합니다. |
| Google Docs·Slides, Drive·Dropbox, Figma | 본문과 슬라이드의 글을 넘겨 읽거나 파일 목록, 프레임 크기, 단색 채우기를 봅니다. |
| 이미지가 포함된 결과와 Keeper 첨부 파일 | 썸네일을 누른 뒤 좌우 방향키로 넘깁니다. `+`·`-`로 확대·축소하고 `R`·`Shift+R`로 회전합니다. `0`은 원래 방향으로 화면에 맞추고 `Esc`는 창을 닫습니다. 원본은 바뀌지 않습니다. |

집계는 이번에 받은 행만 사용합니다. 서비스가 다음 페이지나 미완료 검색을 알리면
빈 페이지에서도 안내합니다. 다음 페이지는 자동으로 불러오지 않습니다.
카드·표·차트는 JSON 원문 보기와 같은 기준으로 민감한 값을 가립니다.
숫자로 확정할 수 없는 값은 차트에서 0으로
채우지 않습니다. 이미지에는 실제 PNG·JPEG·GIF·WebP 데이터나 MASC가 확인한 첨부가
필요합니다. 경로, 외부 이미지 주소 또는 이미지 설명만으로 파일을 가져오지 않습니다.

**표준 MCP 이미지**는 서비스 전용 보기가 없어도 사용할 수 있습니다. 관리자는
채팅에서 성공한 도구를 펼치거나 도구 상세를 열어 **도구 이미지**를 확인합니다.
서버가 해당 실행에 보관한 이미지 중 사용자와 모델이 함께 볼 수 있는 것만 표시합니다.
텍스트 전용 모델을 사용해도 볼 수 있습니다. 처음 8개 후보를 확인하고 같은 이미지는
한 번만 보관합니다. 합산 상한은 20 MiB이며 서버 설정에 따라 더 작을 수 있습니다.

실행 기록과 이미지 원본이 남아 있어야 합니다. 기능 도입 전 기록이나 승인 후 별도로
재실행한 도구에는 갤러리가 없을 수 있습니다. 이미지 요청에 실패하면 **다시 시도**로
저장된 이미지를 다시 읽습니다. 외부 도구는 다시 호출하지 않습니다.

도구 이름과 응답 형식이 모두 맞아야 전용 보기가 열립니다. 별도로 연결한 도구에도
일치하는 결과가 있으면 적용됩니다. 예를 들어 `aws_ec2_describe_instances`는 EC2 목록,
`runpod_list_pods`는 목표 상태, `microsoft_list_messages`는 메일, `icloud_list_files`는
파일 목록, `daw_list_tracks`는 초 단위 클립 배치를 표시합니다. Spotify와 Apple Music은
곡 정보, YouTube는 사용자가 재생을 누른 뒤에만 열리는 플레이어를 제공합니다.
Playwright·ego-lite·ADB·VS Code·Xcode 등은 탭, 캡처, 기기, 테스트 또는 진단 형식에
따라 표시합니다. PPT·HWP·문서 읽기 도구의 추출 텍스트 보기와 첨부 문서의 페이지
보기는 별도입니다. 이 표시 기능으로 계정이 연결되거나 읽기 권한이 추가되지 않습니다.

도구 목록은 붙는 순간 한 번 받아 옵니다. 그 뒤로는 자동으로 안 봅니다 — 서비스가
도구를 늘렸으면 대시보드에서 `도구 새로고침` 을 누르세요.

토큰은 만료 전에 알아서 갱신합니다. 선언에 적힌 여유 시간만큼 미리 바꿉니다.

읽기 전용이라고 표시하지 않은 도구는 승인 대기로 갑니다. 서비스가 그 표시를 안
달아 두면 전부 대기에 걸리니, 그 Keeper 를 어떤 승인 태세로 둘지 같이 보세요.

### 원문과 결과 보기 비교하기

도구 상세에서 실행 이름과 **결과 원문**을 확인하세요. 아래는 응답 일부를 단순화한
예시입니다. 같은 도구도 응답 구조에 따라 표시가 달라집니다.

| 실행 이름 | 예시 응답 | 화면에서 보이는 내용 |
| --- | --- | --- |
| `atlassian_searchConfluence` | `{"results":[{"content":{"id":"42","title":"Release notes"}}]}` | 문서 제목이 있는 카드 |
| `slack_search_messages` | `{"messages":{"matches":[],"pagination":{"page":1,"page_count":2}}}` | 현재 페이지가 비었고 다음 페이지가 있다는 안내 |
| `datadog_search_logs` | `{"logs":[{"content":{"service":"api","message":"Slow request"}}],"nextLogId":"more"}` | 로그 본문과 다음 페이지 안내 |
| `datadog_search_logs` | `{"data":[{"attributes":{"service":"api","message":"Ready","status":"info"}}]}` | 서비스 이름과 로그 본문, 등급 |
| `sentry_search_issues` | `{"issues":[{"shortId":"APP-1","title":"Timeout","count":"8","userCount":0}]}` | 건수 8과 사용자 수 0 |
| `googlesheets_get_values` | `{"range":"A1:B3","values":[["Day","Runs"],["Mon",4],["Tue",7]]}` | 첫 행을 열 이름으로 쓰면 요일별 실행 횟수를 차트로 볼 수 있습니다. |
| `datadog_get_datadog_metric` | `{"series":[{"metric":"rate","pointlist":[[0,0],[1000,null],[2000,3]]}]}` | 0과 3 사이에 결측값이 있는 시계열 |
| `daw_list_tracks` | `{"tracks":[{"name":"Piano","clips":[{"name":"Intro","start":0,"duration":8}]}]}` | 피아노 트랙의 8초짜리 클립 |
| `hwp_read_document` | `{"title":"Brief.hwp","pages":[{"text":"Intro"},{"text":"Notes"}]}` | 두 쪽의 추출 텍스트 |

**다음 페이지가 있습니다**는 외부 서비스에 결과가 더 남았다는 뜻입니다.
더 보려면 Keeper에게 해당 검색의 다음 페이지를 요청하세요. 표에서 필터를 해제하면
이번에 받은 행이 다시 보입니다. 원문을 더 불러오거나 필터를 바꿔도 새 검색은 실행되지 않습니다.

## 서비스 떼어내기

admin 토큰으로 `POST /api/v1/keepers/oauth/disconnect` 를 보냅니다. 본문은
`{"keeper":"<keeper>","provider":"<서비스 id>"}` 입니다. 대시보드 패널에는
떼어내기 버튼이 없습니다. 응답은 무엇을 지웠는지, 그리고 서비스에 남은 토큰을
폐기해 달라고 했는지를 말합니다. 이 둘은 다른 사실입니다.

- **저장된 토큰.** refresh 토큰 파일 엔트리와 access 토큰·만료 env 엔트리를
  지우고, 그 Keeper·서비스의 도구 카탈로그도 함께 지웁니다. 다음 턴부터 그
  도구를 건네받지 않습니다.
- **공급자 revoke.** 서비스가 폐기 엔드포인트를 공개했으면 masc 이 refresh 토큰을
  그리로 best effort 로 보냅니다. 결과는 응답의 `revocation.kind` 에 있습니다.
  `revoked` 는 서비스가 답했다는 뜻입니다. `failed` 는 거절했거나 닿지 못했다는
  뜻이며 로컬 삭제는 그대로입니다. `not_published` 는 보낼 곳이나 보낼 것이
  없었다는 뜻입니다. 서비스가 폐기 엔드포인트를 공개하지 않았거나 masc 가 가진
  refresh 토큰이 없었습니다. 여기서는 사라졌지만 서비스는 만료되거나 그쪽
  설정에서 폐기할 때까지 이 토큰을 계속 받아들일 수 있습니다. `not_sent` 는
  토큰을 발급받은 클라이언트를 masc 가 알아내지 못해 요청을 보내지 않았다는
  뜻입니다.

로컬 삭제와 서비스 쪽 폐기는 같은 일이 아닙니다. 떼어내기는 항상 지우지만,
서비스에는 *부탁*만 할 수 있습니다. 응답이 `failed`, `not_published`, `not_sent`
중 하나이고 지금 서비스가 토큰을 잊어야 한다면, 서비스 계정 설정에서 직접
폐기하세요.

떼어내기는 스위치와 다릅니다. 스위치(대시보드의 `끄기` / `켜기`)는 그 Keeper 에게
서비스를 꺼 두고 토큰은 남기므로, 다시 켤 때 새로 동의하지 않아도 됩니다.
떼어내기는 토큰을 잊고, 다시 붙이려면 새로 동의해야 합니다.

## 안 될 때

메시지가 원인을 말합니다.

| 메시지 | 뜻 | 할 일 |
|---|---|---|
| `offers no registration endpoint` | 앱을 직접 만들어야 하는 서비스 | 위 절차 |
| `publishes no S256` | 이 서버는 PKCE 를 안 씀 | 붙일 수 없음 |
| `could not find out where authorization lives` | 서비스가 안내 문서를 안 냄 | 주소가 맞는지 확인 |
| `the provider refused the exchange` | 서비스가 거절함 | 뒤에 붙은 서비스 쪽 이유를 읽기 |
| `returned no refresh token` | 실패가 아니라 경고. 서비스는 붙었지만 토큰이 만료되고 갱신할 수 없음 | 만료되면 다시 붙이기 |
| `callback echoed a state this exchange did not send` | 승인 창을 너무 오래 두었거나 서버가 재시작됨 | 다시 누르기 |

## 어디에 저장되나

| 무엇 | 자리 |
|---|---|
| access token / 만료 시각 | 그 Keeper 시크릿의 환경 항목 (선언이 이름을 정함) |
| refresh token | 그 Keeper 시크릿의 파일 항목 |
| 직접 만든 앱 (id / secret / 권한) | `.masc/identity/apps/<client_group>.json` — masc 전체 공용 |
| 로그인이 쓴 클라이언트 | `.masc/identity/clients/<keeper>/<서비스>.json` — 갱신과 떼어내기는 이 클라이언트를 씁니다. refresh token 은 발급받은 클라이언트에만 묶이기 때문입니다 |
| 도구 목록 | `.masc/identity/catalogs/<keeper>/<서비스>.json` |
| 떼어내기 영수증 | `.masc/identity/disconnects/<keeper>/<서비스>.json` |

## 서비스를 하나 더 넣으려면

`config/identity/` 에 TOML 한 장을 놓고 다시 빌드하면 됩니다. OCaml 은 건드리지
않습니다. 파일 이름과 `id` 는 같아야 합니다.

| 항목 | |
|---|---|
| `id` | 경로 한 칸. 파일 이름과 같아야 함 |
| `label` | 화면에 뜨는 이름 |
| `mcp_url` | MCP 종단점. https 만 |
| `access_token_env` / `expires_at_env` | 토큰이 들어갈 환경 항목 이름 |
| `refresh_token_file` | refresh token 이 들어갈 컨테이너 절대 경로 |
| `renew_before_sec` | 만료 몇 초 전에 갱신할지 |
| `client_group` | 앱을 나눠 쓸 이름. 안 적으면 `id` |
| `[authorize_params]` | 그 서비스가 추가로 요구하는 항목 |
| `callback` | RFC 8252 redirect(`http://127.0.0.1:<port>/api/v1/keepers/oauth/callback`)만 받는 서비스면 `"loopback"`, 평문 `http://` loopback 을 거절하고 `https://` 콜백(`MASC_HTTP_BASE_URL` 또는 `https://` 요청 주소)이 필요한 서비스면 `"https"`(예: Slack·Calendly). 없으면 요청이 들어온 주소(없으면 `MASC_HTTP_BASE_URL` 또는 바인딩 loopback)를 씁니다. 적기 전에 직접 재 보세요. |

여기 적지 않는 것: authorize·token·등록 주소, 권한 목록, 비밀키가 필요한지 여부.
전부 서비스가 스스로 내놓는 문서에서 가져오니 이 파일에서 낡을 수가 없습니다.

## 같이 볼 문서

| 문서 | 용도 |
|---|---|
| [`docs/KEEPER-USER-MANUAL.ko.md`](KEEPER-USER-MANUAL.ko.md) | Keeper 를 만들고 운영하기 |
| [`docs/guides/sign-in.ko.md`](guides/sign-in.ko.md) | 대시보드 로그인과 Admin 요청 |
