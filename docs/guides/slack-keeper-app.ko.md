# Slack 에서 Keeper 와 대화하기

Slack 앱 하나가 Keeper 하나가 된다. 앱에 DM 을 보내거나 채널에서 앱을 부르면 그 Keeper 가 답한다.
Keeper 설정에서 처음 Slack OAuth 인증을 마친 관리자가 그 앱의 주인이 된다.
그 밖의 사람은 주인이 발급한 손님 코드를 이 앱에 DM으로 보내야 답을 받는다.

이 문서는 순서대로 따라 하는 안내와, 설정에 따라 무엇이 달라지는지를 담는다.

## 준비물

- Slack 계정 연결이 들어간 masc 버전. 서버에 이미 깔려 있어야 한다.
- 사람들이 여는 https 주소. GitHub 로그인에 쓰는 주소와 같다. 아래에서는 `<host>` 로 쓴다.
  https 주소가 없으면 아무도 Slack 계정을 이을 수 없고, Slack 앱은 아무에게도 답하지 않는다.
- 앱을 만들 Slack 워크스페이스.

## 1. Keeper 의 Slack 앱 만들기

1. 대시보드 설정 → 커넥터(`#/settings/connectors`) → Slack 에서 「앱 설정 템플릿 복사」를 누른다.
2. <https://api.slack.com/apps> 에서 Create New App → From a manifest 를 고른다.
3. 워크스페이스를 고르고, 복사한 매니페스트를 붙여 넣는다.
4. 이름을 바꾸려면 `display_information.name` 과 `features.bot_user.display_name` 을 고친다.

### 매니페스트가 켜는 권한

| 권한 | 쓰는 곳 |
|---|---|
| `chat:write` | 답장과 스트리밍, 스레드 세션의 상태와 제목을 관리한다 |
| `assistant:write` | 앱의 에이전트 기능과 추천 질문에 사용한다 |
| `app_mentions:read` | 채널에서 앱을 부른 글을 받는다 |
| `im:history`, `im:read` | 앱과 나눈 DM 을 읽는다 |
| `channels:history`, `channels:read` | 앱이 들어간 공개 채널의 글을 읽는다 |
| `groups:history`, `groups:read` | 앱이 들어간 비공개 채널의 글을 읽는다 |
| `mpim:history`, `mpim:read` | 앱이 들어간 그룹 DM 의 글을 읽는다 |
| `reactions:read`, `reactions:write` | 반응 이벤트를 받고, 반응을 단다 |
| `emoji:read` | 워크스페이스가 만든 이모지 이름을 찾는다. 없으면 이 목록만 못 읽는다 |
| `users:read` | `bots.info`로 앱 ID를 확인하고 `users.info`로 작성자와 반응을 남긴 사람을 확인한다 |
| `usergroups:read` | 앱을 열 때 그룹 멘션의 이름(`@handle`)을 읽는다. 읽은 이름은 같은 base path 의 앱이 함께 쓴다. 어느 앱도 읽지 못한 그룹은 ID 로 남는다 |
| `files:read`, `files:write` | 받은 파일을 읽고 파일을 올린다 |

[Slack의 에이전트 전환 안내](https://docs.slack.dev/changelog/2026/08/20/agent-updates/)에 따라
`features.agent_view`를 쓴다. 예전 `assistant_view`는 2027년 2월에 지원 중단 예정이다.
[추천 질문](https://docs.slack.dev/reference/methods/assistant.threads.setSuggestedPrompts/)은
계속 `assistant.threads.setSuggestedPrompts`로 설정하며 이 앱에서는 `thread_ts`를 보내지 않는다.

받는 이벤트도 매니페스트에 들어 있다.

| 이벤트 | 하는 일 |
|---|---|
| `app_mention`, `message.channels`, `message.groups`, `message.im` | 글을 받는다 |
| `message.mpim` | 그룹 DM 의 글을 받는다. 채널처럼 앱을 부른 글과, Keeper 가 들어간 스레드의 글에 답한다 |
| `reaction_added` | Keeper 가 쓴 글에 사람이 이모지를 달면 Keeper 가 그 글의 스레드에서 턴을 연다. `trigger_policy` 가 `mention_only` 이면 열지 않는다. 다른 글의 반응은 세기만 한다 |
| `agent_session_stopped` | 주인이 같은 스레드에서 요청한 작업을 중지한다 |
| `app_home_opened` | 메시지 탭을 열면 추천 질문을 보인다 |
| `app_context_changed` | 사람이 보고 있는 채널을 Keeper 에게 알려 준다 |
| `agent_session_title_changed` | 대화 제목이 바뀐 것을 받는다 |

Socket Mode 를 켜기 때문에 이 앱이 이벤트를 받는 데는 공개 주소가 필요 없다. 공개 주소는 4번의 계정 연결에만 쓴다.

## 2. 토큰 두 개 만들기

1. 앱 설정 Basic Information → App-Level Tokens 에서 `connections:write` 권한으로 토큰을 만든다. `xapp-` 로 시작한다.
2. Install App 에서 워크스페이스에 설치한다. OAuth & Permissions 의 Bot User OAuth Token 을 복사한다. `xoxb-` 로 시작한다.

토큰은 채팅이나 Git 에 붙이지 않는다.

## 3. Keeper 에 붙이기

Admin 만 할 수 있다.

1. 대시보드에서 그 Keeper 의 설정 탭(`#/keepers/<keeper>/config?section=slack-bot`)을 연다.
   Operator Keeper 는 「메신저 연결」 카드 안에, Person Keeper 는 「Slack 전용 봇」 카드에 칸이 있다.
2. 「전용 봇 등록」을 누르고 두 토큰을 넣는다.
3. 저장하면 재시작 없이 붙는다.

저장 전에 MASC는 Slack의 `auth.test`와 `bots.info`로 봇과 앱 ID를 확인한다.
이미 다른 Keeper가 등록한 앱은 토큰을 다시 발급해도 저장되지 않는다. 다른 Keeper에는 새 앱을 만든다.
Slack이 어느 한 토큰을 거절하거나 확인할 수 없으면 기존 설정이 유지된다.

저장이 끝나면 해당 카드에서 연결 상태를 확인한다. 소켓의 `hello`가 같은 앱 ID를 알려줘야 응대가 시작된다.
서로 다른 앱의 토큰을 짝지었다면 연결이 닫힌다. 같은 앱의 두 토큰을 다시 저장한다.

이 칸은 `<base>/.masc/connectors/slack/apps/<keeper>.toml` 파일(권한 600)을 쓴다. 파일을 직접 써도 된다.
직접 쓴 파일은 서버를 다시 켜거나 Slack 커넥터를 껐다가 켤 때 읽는다.
설정 → 커넥터 → Slack 과 런타임 → 도구 탭은 Keeper 앱 목록을 보여 주기만 한다.

```toml
app_token = "xapp-..."
bot_token = "xoxb-..."
```

이 앱이 받는 모든 이벤트는 그 Keeper 에게 간다. 채널을 따로 묶지 않는다.
Keeper 하나는 자기 앱 하나로만 Slack 에 닿는다. 앱이 없는 Keeper 는 Slack 에 닿지 않는다.
채널에서 쓰려면 그 채널에 앱을 초대한다(`/invite @앱이름`).

## 4. 주인 인증에 사용할 Slack 앱 설정

**Keeper 하나에 Slack 앱 하나**를 연결한다. 같은 워크스페이스에 여러 Keeper를 설치해도 앱마다
[Sign in with Slack](https://docs.slack.dev/authentication/sign-in-with-slack/#app-setup)을 설정한다.
계정 서버의 `slack_apps`에 각 앱의 App ID와 해당 앱에서 발급한 Client ID를 등록한다.
서로 다른 두 앱에 같은 Client ID를 설정하면 서버가 시작되지 않는다.

1. 1번에서 만든 Keeper 앱의 **OAuth & Permissions → Redirect URLs**에
   `https://<host>/auth/slack/link/callback`을 넣고 저장한다. 모든 앱에 같은 주소를 등록한다.
2. **Basic Information**에서 **App ID**를 확인한다. 같은 앱의 **App Credentials**에서 **Client ID**와 **Client Secret**을 확인한다.
   App ID는 서버가 앱을 찾는 키이고 Client ID는 Slack에 인증을 요청할 때 보낼 값이다.
3. 서버를 실행하는 사용자로 앱마다 별도 파일에 Client Secret을 저장한다. 아래의 `A0123456789`는 예시 App ID다.
   실제 App ID와 `<base>` 바깥의 절대경로로 바꾼다. 비밀값을 붙여 넣은 뒤 Ctrl-D를 누른다.

   ```sh
   (umask 077 && cat > '/<절대경로>/slack-A0123456789')
   chmod 600 '/<절대경로>/slack-A0123456789'
   ```

4. `<base>/.masc/auth/config.json`의 최상위에 `slack_apps`를 추가한다. 기존 `github`, `google`, `slack` 항목은 유지한다.
   앱이 여러 개면 `slack_apps` 안에 실제 App ID를 키로 하나씩 추가한다.

   ```json
   {
     "slack_apps": {
       "A0123456789": {
         "client_id": "<Client ID>",
         "redirect_uri": "https://<host>/auth/slack/link/callback",
         "client_secret_file": "/<절대경로>/slack-A0123456789"
       }
     }
   }
   ```

   환경 변수를 쓰려면 `client_secret_file`을 `"client_secret_env": "SLACK_A0123456789_SECRET"`으로 교체하고
   서버 프로세스에 해당 변수를 설정한다. 두 항목 중 하나만 쓴다. JSON에는 비밀값을 직접 쓰지 않는다.

5. 서버를 다시 시작한다.

**서버가 인증에 사용할 앱을 고르는 기준**

| 인증 상황 | 사용하는 설정 |
|---|---|
| 주인 인증 시 App ID가 `slack_apps`에 있음 | 서버가 확인한 App ID와 일치하는 항목을 사용한다. 이 앱에서 인증이 실패해도 공용 앱으로 재시도하지 않는다. |
| 주인 인증 시 App ID가 `slack_apps`에 없음 | 인증을 시작하지 않고 `slack_keeper_login_unavailable`을 반환한다. 해당 앱 설정을 등록하고 서버를 다시 시작한다. |
| 계정 → Slack에서 개인 계정 OAuth 연결 | 공용 `slack` 설정만 사용한다. 이 설정을 생략해도 `slack_apps`에 등록한 앱으로 주인을 인증할 수 있다. |

개인 계정 연결에도 앱 하나를 사용하려면 같은 클라이언트를 `slack_apps`와 같은 수준의 `slack` 항목에 따로 등록한다. 값은 위 예시에서 App ID 아래에 있는 세 항목과 같은 형식이다.
MASC는 봇 설치와 별도로 사용자에게 `openid profile` 두 권한만 요청한다. 매니페스트의 봇 권한에 추가하지 않는다.
이전 버전은 모르는 설정이 있으면 시작하지 못하므로 서버를 업그레이드한 뒤 설정을 추가한다.
비밀 파일의 조건은 [계정 서버 설정 1절](account-server-setup.md)에 있다.

## 5. Keeper의 Slack 주인 등록

Keeper 설정에서 인증을 시작하면 서버가 소켓에서 확인한 워크스페이스를 Slack 로그인의 `team`에 지정한다. 인증 결과와 설치 상태를 다시 확인한 뒤에만 주인을 등록한다.

Keeper 한 명에 Slack 앱 하나를 연결한다. 같은 앱의 토큰을 다시 발급해도 다른 Keeper와 공유할 수 없다.
서버가 소켓 연결과 봇 정보를 대조해 이 Keeper의 앱 ID와 워크스페이스를 확인한 뒤에 주인을 등록할 수 있다.

같은 앱 ID를 여러 Keeper가 열면 충돌한 연결은 모두 닫힌다. 다른 Keeper의 설정을 지우거나 별도 앱으로 바꾼 뒤 사용하려는 Keeper의 앱을 다시 저장한다. 충돌한 설정이 남아 있으면 같은 앱을 세 번째 Keeper에도 열 수 없다.

1. 대시보드에서 해당 Keeper의 설정 → 외부 연결 · 시크릿 → Slack 손님을 연다.
2. 「Slack으로 주인 인증」을 누르고 **해당 앱을 설치한 워크스페이스**에서 사용할 Slack 계정으로 인증한다.
3. 같은 설정에서 표시된 워크스페이스와 사용자 ID를 확인한다.

개인 Keeper는 소유자만, 운영 Keeper는 관리 권한이 있는 Admin 중 한 사람만 등록한다.
인증 도중 앱이 바뀌거나 확인할 수 없으면 설정을 확인한 뒤 처음부터 다시 인증한다.
로그인한 워크스페이스가 다르면 주인이 등록되지 않는다. 같은 앱과 워크스페이스에서 토큰을 교체하면 기존 주인이 유지된다.
서버가 처음 기록한 masc 사용자와 Slack 워크스페이스·사용자 조합이 그 Keeper에 고정된다.
다른 관리자, 다른 Keeper에 연결한 계정, 개인 계정의 Slack 연결 코드에는 이 권한이 없다.
기존에 계정 → Slack에서 연결한 사람도 Keeper 설정에서 한 번 인증한다.

### 등록을 복구할 때

등록을 시작한 MASC 세션은 기록을 저장하는 시점까지 유효해야 한다. 다른 탭에서 로그아웃했거나 그사이 세션이 만료됐다면 다시 로그인한 뒤 Keeper 설정에서 인증을 처음부터 시작한다.

| 상황 | 조치 |
|---|---|
| 계정 → Slack에서 주인 연결을 끊었다 | 이 연결을 쓰는 앱은 응대를 멈춘다. 처음 등록한 관리자가 원래 워크스페이스와 같은 Slack 계정으로 다시 인증한다. 새 연결에서는 손님 코드도 다시 발급한다. |
| 같은 워크스페이스에서 앱을 교체했다 | 새 앱의 로그인 설정을 확인한다. 처음 등록한 관리자가 같은 Slack 계정으로 다시 인증하고 손님을 새로 초대한다. |
| 앱을 다른 워크스페이스에 설치했다 | 3번에서 원래 워크스페이스의 Keeper 앱과 연결을 복구한다. 로그인 앱은 4번 설정을 확인한다. 다른 워크스페이스에서는 사용자 ID가 같아도 원래 주인으로 인증할 수 없다. |
| 처음 등록한 관리자가 로그인할 수 없다 | 먼저 해당 관리자의 MASC 계정과 관리 권한, 원래 Slack 계정의 접근을 복구한다. 이를 복구할 수 없으면 해당 Keeper의 Slack 응대는 중단된 상태로 둔다. |

첫 등록은 연결 해제 후에도 유지된다. 다른 관리자가 이 Keeper를 인수하는 절차는 없다. DM으로 받은 개인 연결 코드는 계정 연결에만, 손님 코드는 손님 등록에만 쓴다. 어느 코드로도 주인을 등록하거나 바꿀 수 없다.

## 6. 말 걸어 보기

- DM: Slack 에서 앱의 메시지 탭을 열고 아무 말이나 쓴다.
- 채널: 앱을 초대하고 `@앱이름` 으로 부른다.

Keeper 가 받은 메시지에는 반응이 달려 턴이 어디쯤인지 보인다.

| 반응 | 뜻 |
|---|---|
| 👀 | Keeper 의 대기열이 받았다 |
| ⏳ | 턴이 돌고 있다. 👀 는 떨어진다 |
| ✅ | 답했다 |
| ❌ | 답하지 못하고 끝났다 |
| ⏹️ | 누군가 멈췄거나 대기열에서 뺐다 |

끝나면 끝 표시 하나만 남는다. Slack 이 반응을 거절해도 턴은 그대로 돈다.

### 질문, 버튼, 드롭다운

Slack 앱의 **Interactivity & Shortcuts**를 켠다. Socket Mode에서는 Request URL을 비워 둔다.
운영 Keeper에게 공개해도 되는 선택 질문을 한 번에 하나만 요청한다.

- 짧은 단일 선택은 버튼이나 드롭다운으로 받는다. 여러 항목을 고른 경우에는 **답 보내기**를 눌러야 확정된다.
- 등록된 주인이 원래 질문 메시지에서 답한다. 이미 답했거나 Keeper가 철회한 질문에 다시 응답해도 앱은 답을 추가로 기록하거나 Keeper를 다시 깨우지 않는다.
- 답변이 끝났거나 철회된 질문은 원래 메시지에 처리 결과를 표시한다. 메시지 수정에 실패하면 응답한 사람에게만 알림이 갈 수 있다.
- 채널 참여자는 질문을 읽을 수 있다. 도구 승인은 운영 Keeper와 주인의 DM, 대시보드, TUI에서 한다.
- 지원 범위를 벗어난 질문은 대시보드에서 연다. [블록과 질문 예시](../../skills/slack-keeper/SKILL.md)에 선택지와 본문의 제한이 있다.

### 표와 첨부를 확인하는 법

이미지, 문서 또는 음성을 첨부해 DM으로 보내고 원본에서 확인할 수 있는 내용을 물어본다.
파일을 읽지 못한 경우에는 그 이유가 사용자 메시지 기록에 남는다.
미리보기만 있거나 재생할 수 있는 파일 참조만 있는 경우 실제 내용을 인식했는지 따로 확인한다.

표와 차트를 요청할 때는 축과 단위, 비교할 항목을 함께 적는다.
예를 들어 “주문 수를 1분기 124건, 2분기 168건으로 두고 표와 막대 차트를 함께 보여줘”라고 한다.
커넥터 타임라인에서 같은 대화의 질문과 답변을 열고 수치, 표, 첨부를 대조한다.
자동 답장이나 승인 후 보낸 글에 파일이 있으면 **첨부**를 펼쳐 묶음별 결과와 Slack 파일 ID를 확인한다.
자동 답장에서 보충 파일이 빠지면 파일명과 내부 오류를 제외하고 미발신·미확인·읽기 실패 건수를 한 번 안내한다.
미발신 파일은 전송하지 못한 것으로 확인된 파일이다.
미확인 파일은 실제로 도착했을 수도 있으므로 원래 스레드를 확인한 뒤 빠진 파일만 다시 요청한다.
이전 기록에 첨부 전송 결과가 없으면 파일 수를 추정하지 않는다.

긴 글은 **원문 전체 보기**에서 확인한다. 계정이 바뀌거나 접근할 수 없게 된 원문은 다시 불러오지 않는다.

## 7. Slack 손님 받기

등록한 주인만 이 Keeper의 「Slack 손님」에서 코드를 만들고 손님 허락을 취소할 수 있다.
코드를 쓴 Slack 워크스페이스와 사용자 한 쌍에 허락이 주어진다. 채널에 참여하는 것만으로는 응대를 받지 못한다.

- 손님은 DM 을 보내거나 채널에서 앱을 멘션해 말을 건다. 손님이 한 번 부른 스레드에서는 다음 말부터 멘션이 없어도 된다.
- 손님의 말은 Keeper 의 턴이 되지 않는다. Keeper 의 대화, 대기열, 기억에 남지 않는다.
- Keeper 는 그 손님과 그 스레드에서 나눈 말만 보고 답한다. 같은 스레드에 다른 사람이 쓴 글은 보지 않는다.
- 답은 스레드에 올라간다. 스레드를 볼 수 있는 사람은 모두 읽는다.
- Codex, Kimi Code, Mistral Vibe 런타임으로 도는 Keeper 는 손님에게 답하지 못한다. 손님은 「지금은 답할 수 없습니다.」를 받는다.

### 손님 코드로 받기

손님의 워크스페이스 ID 와 Slack 사용자 ID 를 몰라도 된다. 코드를 주면 손님이 스스로 들어온다.

1. 「Slack 손님」 카드에서 「손님 코드 만들기」를 누른다.
2. 「코드 복사」로 초대할 사람에게만 코드를 전달한다. 나중에 초대를 구분할 수 있도록 「초대 관리 ID」를 따로 적어 둔다. 이 ID로는 가입할 수 없다. 「코드 가리기」나 「새로 읽기」를 누르면 코드 원문은 사라진다.
3. 손님은 그 Keeper 의 Slack 앱에 DM 을 열고 코드만 붙여 보낸다.
4. 앱이 「이 Keeper의 손님이 됐어요.」라고 답하면 손님이 된 것이다. 카드에서 「새로 읽기」를 누르면 목록에 나온다.

- 코드는 24시간 동안 한 번 쓴다. 새 코드를 만들어도 앞 코드는 살아 있다.
- 코드는 만든 Keeper 에게 보낸 DM 에서만 읽는다. 다른 Keeper 의 앱이나 채널에 붙인 코드는 읽지 않는다.
- 손님 허락에는 코드를 발급한 주인이 남는다. 등록 시점에 주인의 연결과 관리 권한을 다시 확인한다. 코드가 소비된 뒤 등록이 거절되면 손님은 「손님이 되지 못했어요.」를 받는다. 새 초대가 필요하다.
- 개인 Keeper의 주인이 비활성 상태이거나 허락 취소가 보류 중이면 코드 확인 단계로 넘어가지 않는다.
- 주인이나 이미 등록된 손님이 보낸 초대 코드, 만료된 코드와 다른 앱용 코드도 대화로 넘기지 않는다.
- 턴 권한이 없거나 꺼진 masc 계정에 이어진 Slack 계정, 자기 허락이 취소 보류된 손님은 코드로도 손님이 되지 않는다. 코드는 읽지 않는다.
- 서버를 다시 켜면 살아 있던 코드는 모두 사라진다.

### 초대 하나를 거두거나 손님의 허락 취소하기

1. 주인으로 로그인하고 해당 Keeper의 「Slack 손님」에서 「새로 읽기」를 누른다.
2. 「아직 쓰지 않은 초대」에서 「초대 관리 ID」와 발급·만료 시각을 확인하고 「코드 폐기」 → 「폐기 확인」을 누른다. 목록을 다시 열어도 코드 자체는 표시되지 않는다. 다른 초대와 이미 등록된 손님은 그대로 남는다.
3. 상대가 먼저 코드를 사용했다면 갱신된 손님 목록에서 워크스페이스와 사용자 ID를 확인한다. 응대를 중지하려면 해당 손님의 「허락 취소」 → 「취소 확인」을 누른다. 「취소 보류」가 표시되면 응대는 중단된 상태이며 취소를 다시 시도할 수 있다.

코드를 쓰는 동작과 폐기하는 동작 중 먼저 처리된 한쪽만 성공한다. 이미 소비된 코드로 손님 등록이 끝나기 전이라면 잠시 후 「새로 읽기」로 결과를 확인한다.

### 손님에게 답하는 방식 바꾸기

운영 Keeper 는 패치로 손님에게 답하는 방식을 정할 수 있다. 패치가 없으면 도구도 기억도 없이 대화만 한다.
개인 Keeper 의 손님은 패치와 상관없이 늘 대화만 한다.

패치는 「walk」 둘과 케이블 둘로 되어 있다. walk 는 Keeper 의 지시문과 런타임을 빌려 한 번 도는 실행이다.

```text
손님 말 ──▶ answer 가 초안을 쓴다 ──▶ check 가 읽는다 ──▶ 통과하면 손님에게 보낸다
                                          └─▶ 막으면 초안은 나가지 않는다
```

1. [slack-guest-answer-patch.toml](../examples/slack-guest-answer-patch.toml) 을 `<base-path>/.masc/config/patches/slack-guests.toml` 로 복사한다.
2. 파일의 `concierge` 를 모두 운영 Keeper 이름으로 바꾼다.
3. `enabled = true` 로 바꾸고 저장한다. 서버를 다시 켜지 않아도 다음 손님 말부터 적용된다.
4. 대시보드 패치베이의 「설정 오류」에 이 패치가 없는지 본다. 오타나 규칙을 어긴 배선은 여기에 나온다. 모든 자리에 같은 틀린 이름을 적었거나 검토하는 walk 의 Keeper 이름만 틀린 것은 나오지 않으니 이름을 한 번 더 본다.
5. 손님으로 허락한 계정으로 말을 걸어 본다.

파일 대신 대시보드에서 만들 수도 있다. Admin 만 할 수 있다. 패치베이의 「선반」에서 새 패치를 만들고 이렇게 한다.

1. 선반 walk 자리의 「walk 만들기」로 walk 둘을 만든다. 하나는 답하고 하나는 검토한다. Keeper 는 운영 Keeper 중에서 고른다. 「추가」의 「walk」로도 만든다.
2. 답하는 walk 의 「검토자」에 검토하는 walk 를 고르고, 두 walk 의 「지시문」을 적는다.
3. 「직접 받은함」 카드의 「+N 잭」을 눌러 그 Keeper 의 「손님 메시지」 잭을 펼친다. 이 잭을 답하는 walk 의 「실행」 잭에 꽂고, 그 walk 의 「답함」 잭을 Keeper 의 「손님에게 답장」 잭에 꽂는다.
4. 패치를 켜고 저장한다. 아래 배선 규칙을 어기면 저장되지 않는다. 어긴 규칙은 알림에 나오고, walk 에 관한 것은 그 walk 밑에도 나온다.

3번의 케이블은 「신호 단」에서도 꽂을 수 있다. walk 를 만들고 지시문을 적는 일은 「선반」에서 한다.

1. 「+ 모듈 꽂기」에서 답하는 walk 를 골라 단에 놓는다. 그 walk 를 맡은 Keeper 의 카드가 없으면 「Keeper」로 그 Keeper 를 놓는다. 손님 잭은 walk 를 맡은 Keeper 의 카드에만 나온다.
2. Keeper 카드의 「잇기」를 누르고 walk 카드를 고른다. 내보냄 잭은 「손님 메시지」를 고른다.
3. walk 카드의 「잇기」를 누르고 Keeper 카드를 고른다. 내보냄 잭은 「답함」, 받음 잭은 「손님에게 답장」을 고른다. 같이 묻는 「발신자 본인 제외 (자기 리뷰·재귀 깨우기 방지)」와 「피드백 루프 깨우기 방식」은 그대로 둔다. 손님 케이블에서는 쓰이지 않는 값이다.

「신호 단」은 케이블을 하나씩 받으므로 배선 규칙은 여기서 보지 않는다. 저장할 때 본다.

`instructions` 는 고쳐 쓴다. 두 walk 에서 고칠 수 있는 칸은 다음과 같다.

| 칸 | 값 | 뜻 |
|---|---|---|
| `tools` | `["masc_web_search"]` 또는 `[]` | 웹 검색을 쓰게 할지. 검토하는 walk 에는 줄 수 없다 |
| `memory` | `"none"` 또는 `"digest"` | Keeper 의 기억 요약을 읽게 할지. 웹 검색과 같이 쓸 수 없다 |
| `review` | 같은 패치의 다른 walk | 초안을 검토할 walk. 손님에게 답하는 walk 에는 꼭 있어야 한다 |

검토하는 walk 의 `keeper` 는 다른 운영 Keeper 여도 된다. 그때는 손님 말과 초안을 그 Keeper 의 런타임도 읽는다.

`memory = "digest"` 로 두면 Keeper 가 기억하는 내용이 답에 섞일 수 있다. 검토가 막지 못하면 손님이 읽는다.
Keeper 지시문은 두 walk 에 늘 들어간다. 손님을 받는 Keeper 의 지시문에는 비밀을 적지 않는다.

### 지켜야 하는 배선

아래를 어기면 서버가 패치를 받지 않는다. 괄호 안은 까닭이다.

1. `keeper:<이름>.out.guest_message` 는 `walk:<id>.in.run` 에만 꽂는다. 그 walk 의 `keeper` 는 같은 Keeper 다. (손님 말이 Keeper 의 보통 턴이 되거나, 다른 Keeper 가 대신 답하지 않게 한다)
2. 한 Keeper 의 `out.guest_message` 케이블은 켜진 패치를 모두 합쳐 하나다. (한 말에 답이 두 번 나가지 않게 한다)
3. 그 walk 에는 `review` 가 있다. (검토하지 않은 글이 나가지 않게 한다)
4. 그 walk 의 `in.run` 에는 다른 케이블을 꽂지 않는다. (손님 말이 아닌 사건의 답이 손님에게 가지 않게 한다)
5. 그 walk 의 `out.answered` 는 같은 Keeper 의 `in.guest_reply` 로 가는 케이블 하나만 있다. (손님이 답을 꼭 한 번 받고, 답이 다른 곳으로 새지 않게 한다)
6. `in.guest_reply` 에는 그 walk 의 `out.answered` 만 꽂는다. (검토를 거치지 않은 글이 손님에게 가지 않게 한다)
7. 두 케이블에는 조건(`when`)과 Gate 를 두지 않는다. (손님 말을 조용히 버리지 않게 한다)

막혔거나 실패한 것을 알고 싶으면 `walk:<id>.out.blocked` 와 `out.failed` 를 `keeper:<이름>.in.inbox` 에 꽂는다. 까닭의 코드만 가고 초안은 가지 않는다. walk 를 시작하지 못한 실패는 이 잭으로 나오지 않고 서버 로그에만 남는다.

파일을 손으로 고쳐 같은 Keeper 를 적은 켜진 패치가 둘이 되면, 파일 이름이 앞선 것만 쓰고 나머지는 「설정 오류」에 나온다.

### 손님이 보는 것

| 일어난 일 | 손님이 받는 것 |
|---|---|
| 검토를 통과했다 | 답 |
| 검토가 막았거나 walk 가 실패했다 | 「지금은 답할 수 없습니다.」 |
| 패치 폴더나 그 안의 파일을 하나라도 열지 못했다(권한, 디스크) | 「지금은 답할 수 없습니다.」 |
| 패치가 없거나 꺼져 있다 | 도구와 기억 없이 쓴 답 |
| 파일에 오타가 있거나 배선을 어겨 서버가 그 패치를 뺐다 | 도구와 기억 없이 쓴 답. 검토도 거치지 않는다 |

## 설정에 따라 달라지는 것

### 누가 대화할 수 있나

| 동작 | 등록된 주인 | 코드를 쓴 손님 | 그 밖의 사람 |
|---|---|---|---|
| DM, 멘션, 참여한 스레드의 답글 | Keeper 턴 | 해당 손님과의 대화 | 본인에게만 안내 |
| 그 밖의 채널 글 | 관찰 | 무시 | 무시 |
| 메시지 탭을 열 때 | 추천 질문 | 무시 | 무시 |
| 중지 버튼 | 같은 스레드에서 직접 요청한 작업만 중지 | 무시 | 무시 |
| 답변의 좋은 점·아쉬운 점 버튼 | 운영 지표에 반영 | 무시 | 무시 |
| 운영 Keeper의 질문에 답하기 | 등록된 선택지로 답변 | 거절 | 거절 |
| 운영 Keeper의 도구 승인 | 주인과의 DM에서만 표시 | 거절 | 거절 |
| 손님 코드 발급·폐기 및 허락 취소 | 대시보드에서 가능 | 거절 | 거절 |

개인 Keeper의 도구 승인은 대시보드 또는 TUI에서 한다. 주인에게도 대시보드의 턴 권한과 Keeper 관리 권한이 필요하다.
계정 관리가 꺼져 있거나 인증 기록을 확인할 수 없을 때 Slack에 턴 권한을 부여하지 않는다.
손님이 코드를 받을 수 있을 때만 초대를 안내한다. 같은 워크스페이스에서는 등록된 Slack 주인을 멘션한다.
손님 메시지를 처리할 때와 답을 보낼 때 처음 받은 허락의 ID를 확인한다. 허락을 취소한 뒤 새로 초대해도 예전 요청은 처리하지 않는다.

[중지 이벤트](https://docs.slack.dev/reference/events/agent_session_stopped/)는 Slack이 기록한 시각을 기준으로 처리한다.
연결이 끊겼다가 늦게 도착한 중지 신호로는 그 뒤에 보낸 메시지를 취소하지 않는다.
한 번에 처리하는 여러 요청에 중지 후의 글이 섞여 있으면 그 묶음을 그대로 둔다.
실행을 끝내는 중 재시도로 돌아간 요청도 다음 실행 전에 중지 대상인지 다시 확인한다.
이전 앱에서 보낸 클릭이나 작성자의 워크스페이스를 확인할 수 없는 과거 기록은 변경하지 않는다.

### 어떤 글이 턴이 되나 (`trigger_policy`)

1번 화면의 「2.」 칸이나 `runtime.toml` 의 `[slack].trigger_policy` 로 정한다. 모든 앱에 같이 쓰인다.

| 값 | 채널 | DM | Keeper 글에 단 이모지 |
|---|---|---|---|
| `mention_or_thread` (기본) | 멘션, Keeper 가 들어간 스레드의 답글 | 모두 턴 | 턴 |
| `mention_only` | 멘션만 | 모두 턴 | 세기만 한다 |
| `all` | 사람이 쓴 모든 글 | 모두 턴 | 턴 |
| `user_only:<U…>` | 그 사람이 쓴 모든 글 | 그 사람의 글만 | 그 사람의 이모지만 턴 |

- 주인의 글 중 턴이 되지 않은 채널 글은 관찰 기록으로 남는다. 손님과 그 밖의 사람의 글은 관찰 기록에 남지 않는다.
- 이 표를 통과한 글도 「누가 대화할 수 있나」를 한 번 더 지난다.

서버 쪽 설정과 상태 값은 [CONNECTOR-CONFIG-SCHEMA.md](../CONNECTOR-CONFIG-SCHEMA.md) 의 Slack 절에 있다.

## 공용 앱을 쓰던 서버

masc 는 이제 공용 Slack 앱을 열지 않는다. 공용 앱으로 Slack 을 쓰던 서버는 Keeper 마다 앱을 깔아야 다시 Slack 에 닿는다(1~3번).
이 절은 이전에 공용 앱으로 대화를 받았던 설치에만 해당한다. 새 설치는 건너뛴다.
서버를 멈추고 이전 버전의 기록을 접근이 제한된 곳에 먼저 백업한다.
옛 형식의 기록을 확인한 뒤 해당 기록만 분리한다. 현재 형식의 파일은 유지한다.
아래 예시의 `<base>`와 `<keeper>`는 실제 경로와 Keeper 이름으로 바꾼다.

- `<base>/.masc/keepers/<keeper>/slack-guests/inbox.jsonl`에 공용 앱으로 받은 손님 글이 남아 있으면 해당 Keeper가 새 손님 글을 거절한다. 오류에 표시된 파일을 백업한 뒤 옛 기록만 들어 있는지 확인하고 별도 보관한다.
- `<base>/.masc/keeper-forks.sqlite3`에는 다른 대화도 있다. 공용 앱을 명시한 티켓만 아래 순서로 정리한다. 앱 종류가 없거나 알 수 없는 기록은 그대로 두고 해당 Keeper의 오류와 백업을 대조한다.

먼저 `sqlite3 -bail "<base>/.masc/keeper-forks.sqlite3"`로 기존 파일을 연다. 같은 세션에서 대상부터 확인한다.

```sql
BEGIN IMMEDIATE;
CREATE TEMP TABLE shared_forks AS
SELECT ticket, keeper FROM forks
 WHERE json_extract(input,'$[9][0]')='dialogue'
   AND json_extract(input,'$[9][1][0][0][0]')='slack'
   AND json_extract(input,'$[9][1][0][0][3]')='shared';
SELECT keeper, ticket FROM shared_forks ORDER BY keeper, ticket;
```

출력된 Keeper와 티켓이 모두 공용 앱의 것인지 확인한다. 대상이나 백업이 불확실하면 `ROLLBACK;`을 실행하고 종료한다.
복구할 수 있고 대상이 맞는 경우에만 같은 세션에서 아래를 실행한다.

```sql
DELETE FROM fork_events WHERE ticket IN (SELECT ticket FROM shared_forks);
DELETE FROM fork_live WHERE ticket IN (SELECT ticket FROM shared_forks);
DELETE FROM forks WHERE ticket IN (SELECT ticket FROM shared_forks);
COMMIT;
```

공용 앱을 쓰던 설정도 정리한다.

- `<base>/.masc/connectors/slack/shared_credentials.toml`에는 기존 토큰이 남아 있다. 공용 앱의 토큰을 폐기하고 파일을 정리한다.
- 같은 폴더의 Slack 연결 행 파일(`bindings.json`), `direct_messages.json`, `binding_audit.jsonl`: 지워도 된다.
- 서버 환경의 `SLACK_APP_TOKEN`, `SLACK_BOT_TOKEN`: 빼도 된다.
- runtime.toml 의 `slack.poll_enabled`, `slack.poll_interval_sec` 줄: 남아 있어도 무시한다.

## 안 될 때

| 보이는 것 | 볼 곳 |
|---|---|
| 서버가 뜨지 않는다 | 옛 버전에 `slack` 칸을 넣었는지, `config.json` 이 JSON 으로 읽히는지, 비밀 파일 권한이 600 인지, `redirect_uri` 경로가 `/auth/slack/link/callback` 인지 |
| Slack 로그인 화면에 redirect 오류 | 앱의 Redirect URLs 와 `redirect_uri` 가 글자까지 같은지 |
| 계정 → Slack 에 「이 서버에는 Slack 연결이 설정되어 있지 않습니다.」 | `config.json` 의 `slack` 칸, 서버 재시작 |
| 「…이 Keeper와 대화할 수 없습니다.」 | 이 Keeper에 등록된 주인인지, 손님이라면 코드를 DM으로 보냈는지 |
| 아무 반응이 없다 | 채널에 앱이 있는지, `trigger_policy`, 채널이면 멘션했는지 |
| 손님에게 패치대로 답하지 않는다 | 패치베이의 「설정 오류」에 그 패치가 있는지, `enabled = true` 인지, 파일의 Keeper 이름이 맞는지 |
| 손님에게 늘 「지금은 답할 수 없습니다.」 | 서버 로그의 `slack guest got no answer from the patch` 줄. 막은 까닭이나 실패 까닭이 적혀 있다 |
| 도구 승인 버튼이 안 뜬다 | 운영 Keeper와 등록된 주인의 DM인지 확인한다. 채널과 개인 Keeper의 승인은 대시보드나 TUI에서 한다 |
