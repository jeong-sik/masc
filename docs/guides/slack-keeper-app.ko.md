# Slack 에서 Keeper 와 대화하기

Slack 앱 하나가 Keeper 하나가 된다. 앱에 DM 을 보내거나 채널에서 앱을 부르면 그 Keeper 가 답한다.
Keeper 는 Slack 계정을 masc 계정에 이은 사람에게만 답한다. 이은 사람의 권한은 대시보드에서와 같다.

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
| `chat:write` | 답장을 쓴다 |
| `assistant:write` | 에이전트 화면의 진행 상태, 제목, 추천 질문 |
| `app_mentions:read` | 채널에서 앱을 부른 글을 받는다 |
| `im:history`, `im:read` | 앱과 나눈 DM 을 읽는다 |
| `channels:history`, `channels:read` | 앱이 들어간 공개 채널의 글을 읽는다 |
| `groups:history`, `groups:read` | 앱이 들어간 비공개 채널의 글을 읽는다 |
| `mpim:history`, `mpim:read` | 앱이 들어간 그룹 DM 의 글을 읽는다 |
| `reactions:read`, `reactions:write` | 반응 이벤트를 받고, 반응을 단다 |
| `emoji:read` | 워크스페이스가 만든 이모지 이름을 찾는다. 없으면 이 목록만 못 읽는다 |
| `users:read` | 글쓴이 이름을 찾고, 반응을 단 사람이 누구인지 확인한다 |
| `files:read`, `files:write` | 받은 파일을 읽고 파일을 올린다 |

받는 이벤트도 매니페스트에 들어 있다.

| 이벤트 | 하는 일 |
|---|---|
| `app_mention`, `message.channels`, `message.groups`, `message.im` | 글을 받는다 |
| `message.mpim` | 그룹 DM 의 글을 받는다. 채널처럼 앱을 부른 글과, Keeper 가 들어간 스레드의 글에 답한다 |
| `reaction_added` | Keeper 가 쓴 글에 사람이 이모지를 달면 Keeper 가 그 글의 스레드에서 턴을 연다. 다른 글의 반응은 세기만 한다 |
| `agent_session_stopped` | Slack 의 중지 버튼으로 진행 중인 턴을 멈춘다 |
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

「공용 봇 채널·DM 연결을 같이 풀기」는 켜 둔다.
공용 앱의 채널 묶기나 워크스페이스 DM 묶기가 이 Keeper 를 가리키고 있으면 전용 앱이 켜지지 않는다.
이미 붙인 뒤 그렇게 됐으면 같은 칸의 「겹치는 공용 연결 해제」를 누른다.

이 칸은 `<base>/.masc/connectors/slack/apps/<keeper>.toml` 파일(권한 600)을 쓴다. 파일을 직접 써도 된다.
설정 → 커넥터 → Slack 과 런타임 → 도구 탭은 전용 앱 목록을 보여 주기만 한다.

```toml
app_token = "xapp-..."
bot_token = "xoxb-..."
```

이 앱이 받는 모든 이벤트는 그 Keeper 에게 간다. 채널 묶기는 필요 없다.
채널에서 쓰려면 그 채널에 앱을 초대한다(`/invite @앱이름`).

## 4. Slack 로그인 설정

서버에 한 번만 한다. 이 설정이 없으면 아무도 Slack 계정을 이을 수 없다. 그래서 Keeper 는 Admin 에게도 답하지 않는다.

1번에서 만든 앱을 써도 되고, 로그인 전용 앱을 따로 만들어도 된다.

1. 그 앱의 OAuth & Permissions → Redirect URLs 에 `https://<host>/auth/slack/link/callback` 을 넣고 저장한다.
   Slack 은 이 주소를 글자 그대로 비교한다.
2. Basic Information → App Credentials 에서 Client ID 와 Client Secret 을 확인한다.
3. Client Secret 을 파일로 저장한다. 붙여 넣은 뒤 Ctrl-D 를 누른다.

   ```sh
   (umask 077 && cat > /<절대경로>/slack-client-secret)
   chmod 600 /<절대경로>/slack-client-secret
   ```

4. `<base>/.masc/auth/config.json` 에 `slack` 칸을 넣는다. 파일이 없으면 이대로 만든다.

   ```json
   {
     "slack": {
       "client_id": "<Client ID>",
       "redirect_uri": "https://<host>/auth/slack/link/callback",
       "client_secret_file": "/<절대경로>/slack-client-secret"
     }
   }
   ```

   `github` 같은 칸이 이미 있으면 그 칸은 그대로 두고, 칸 사이에 쉼표를 찍어 `"slack": { … }` 을 더한다.

5. 서버를 다시 시작한다.

권한(scope)을 더하거나 앱을 다시 설치할 필요는 없다. masc 가 로그인 주소에 `openid profile` 을 붙여 요청한다.

주의할 것:

- `slack` 칸은 새 버전을 깐 뒤에 넣는다. 옛 버전은 모르는 칸이 있으면 서버가 뜨지 않는다.
- 비밀 파일의 규칙과 서버가 뜨지 않는 경우는 GitHub 로그인과 같다([account-server-setup.md](account-server-setup.md) 1절).
- 서버에 `MASC_HTTP_BASE_URL` 이 있으면 Slack 안내 메시지에 연결 링크가 들어간다. 없으면 「연결 페이지 주소는 운영자에게 물어 주세요」라고만 쓴다.

## 5. 내 Slack 계정 잇기

1. 대시보드에 로그인하고 계정 → Slack(`#/account/slack`)을 연다.
2. 「Slack 연결」을 누르고 Slack 에서 허락한다.
3. 대시보드로 돌아오면 목록에 워크스페이스와 Slack 사용자가 보인다.

- 서버 페이지 `https://<host>/auth/slack/link` 에서 이어도 된다.
- Slack 안내 메시지의 링크로 열면 그 워크스페이스가 미리 골라져 있다.
- 워크스페이스마다 한 번씩 잇는다.
- 끊기도 같은 화면에서 한다.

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

## 설정에 따라 달라지는 것

### 누가 대화할 수 있나

대시보드에서 그 Keeper 와 대화할 수 있는 사람과 같다.

| Keeper | 대화할 수 있는 사람 |
|---|---|
| Operator Keeper | Admin |
| Person Keeper | 그 Keeper 의 주인 |

다음 사람은 이었어도 대화할 수 없다.

- Player
- 권한 묶음으로 좁혀져 Keeper 에게 턴을 보낼 권한이 빠진 Member
- 꺼진 계정

Admin 도 다른 사람의 Person Keeper 와는 대화할 수 없다.

### 메시지마다

| 메시지 | 허락된 사람 | 잇지 않은 사람 | 이었지만 허락되지 않은 사람 |
|---|---|---|---|
| DM, 멘션, Keeper 가 들어간 스레드의 답글 | Keeper 가 답한다 | 본인에게만 보이는 안내. 서버 주소가 설정돼 있으면 연결 링크가 붙는다 | 본인에게만 보이는 「이 Slack 계정에 연결된 masc 계정은 이 Keeper와 대화할 수 없습니다.」 |
| 그 밖의 채널 글 | Keeper 가 읽고, 필요하면 깨어난다 | 남지 않는다. 안내도 없다 | 남지 않는다. 안내도 없다 |
| 메시지 탭을 열 때 | Keeper 에 맞춘 추천 질문을 보낸다 | 맞춤 질문을 보내지 않는다 | 맞춤 질문을 보내지 않는다 |
| 도구 승인 버튼을 누를 때 | 승인된다 | 본인에게만 보이는 안내 | 본인에게만 보이는 안내 |

### 도구 승인 버튼

- Operator Keeper 가 위험한 도구를 쓰기 전에 Slack 스레드에 [승인] [거절] 버튼을 띄운다. `trigger_policy` 와는 상관없다.
- 버튼은 위 표의 「허락된 사람」, 곧 Slack 계정을 이은 Admin 이 누를 수 있다.
- Person Keeper 의 승인은 대시보드나 TUI 에서 한다.

### 어떤 글이 턴이 되나 (`trigger_policy`)

1번 화면의 「2.」 칸이나 `runtime.toml` 의 `[slack].trigger_policy` 로 정한다. 모든 앱에 같이 쓰인다.

| 값 | 채널 | DM |
|---|---|---|
| `mention_or_thread` (기본) | 멘션, Keeper 가 들어간 스레드의 답글 | 모두 턴 |
| `mention_only` | 멘션만 | 모두 턴 |
| `all` | 사람이 쓴 모든 글 | 모두 턴 |
| `user_only:<U…>` | 그 사람이 쓴 모든 글, 그리고 누구든 앱을 멘션한 글 | 그 사람의 글만 |

- 턴이 되지 않은 채널 글은 Keeper 가 읽기만 한다.
- 이 표를 통과한 글도 「누가 대화할 수 있나」를 한 번 더 지난다.

### 앱 방식

| | Keeper 전용 앱 (이 문서) | 공용 앱 |
|---|---|---|
| 토큰 | `apps/<keeper>.toml` | 서버 환경 변수 `SLACK_APP_TOKEN`, `SLACK_BOT_TOKEN` |
| 어느 Keeper 가 받나 | 늘 그 Keeper | 채널 묶기와 워크스페이스 DM 묶기로 정한다 |
| 누가 대화할 수 있나 | 같다 | 같다 |

공용 앱 설정은 [CONNECTOR-CONFIG-SCHEMA.md](../CONNECTOR-CONFIG-SCHEMA.md) 의 Slack 절에 있다.

## 안 될 때

| 보이는 것 | 볼 곳 |
|---|---|
| 서버가 뜨지 않는다 | 옛 버전에 `slack` 칸을 넣었는지, `config.json` 이 JSON 으로 읽히는지, 비밀 파일 권한이 600 인지, `redirect_uri` 경로가 `/auth/slack/link/callback` 인지 |
| Slack 로그인 화면에 redirect 오류 | 앱의 Redirect URLs 와 `redirect_uri` 가 글자까지 같은지 |
| 계정 → Slack 에 「이 서버에는 Slack 연결이 설정되어 있지 않습니다.」 | `config.json` 의 `slack` 칸, 서버 재시작 |
| 「…이 Keeper와 대화할 수 없습니다.」 | Operator Keeper 면 Admin 인지, Person Keeper 면 주인인지 |
| 아무 반응이 없다 | 채널에 앱이 있는지, `trigger_policy`, 채널이면 멘션했는지 |
| 도구 승인 버튼이 안 뜬다 | Operator Keeper 인지. Person Keeper 는 대시보드나 TUI 에서 승인한다 |
