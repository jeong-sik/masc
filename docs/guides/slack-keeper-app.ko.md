# Slack 에서 Keeper 와 대화하기

Slack 앱 하나가 Keeper 하나가 된다. 앱에 DM 을 보내거나 채널에서 앱을 부르면 그 Keeper 가 답한다.
Keeper 는 Slack 계정을 masc 계정에 이은 사람에게 답한다. 이은 사람의 권한은 대시보드에서와 같다.
masc 계정이 없는 사람은 Keeper 의 주인이 손님으로 허락했을 때만 답을 받는다(7번).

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
| `usergroups:read` | 앱을 열 때 그룹 멘션의 이름(`@handle`)을 읽는다. 읽은 이름은 같은 base path 의 앱이 함께 쓴다. 어느 앱도 읽지 못한 그룹은 ID 로 남는다 |
| `files:read`, `files:write` | 받은 파일을 읽고 파일을 올린다 |

받는 이벤트도 매니페스트에 들어 있다.

| 이벤트 | 하는 일 |
|---|---|
| `app_mention`, `message.channels`, `message.groups`, `message.im` | 글을 받는다 |
| `message.mpim` | 그룹 DM 의 글을 받는다. 채널처럼 앱을 부른 글과, Keeper 가 들어간 스레드의 글에 답한다 |
| `reaction_added` | Keeper 가 쓴 글에 사람이 이모지를 달면 Keeper 가 그 글의 스레드에서 턴을 연다. `trigger_policy` 가 `mention_only` 이면 열지 않는다. 다른 글의 반응은 세기만 한다 |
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

저장하기 전에 masc 가 Slack 에 두 토큰을 물어본다. Slack 이 받지 않으면 아무것도 바뀌지 않는다.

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

## 5. 내 Slack 계정 잇기

1. 대시보드에 로그인하고 계정 → Slack(`#/account/slack`)을 연다.
2. 「Slack 연결」을 누르고 Slack 에서 허락한다.
3. 대시보드로 돌아오면 목록에 워크스페이스와 Slack 사용자가 보인다.

- 서버 페이지 `https://<host>/auth/slack/link` 에서 이어도 된다.
- 워크스페이스마다 한 번씩 잇는다.
- 끊기도 같은 화면에서 한다.

### 로그인 앱이 없는 워크스페이스에서 잇기

「Slack 연결」은 4절의 로그인 앱이 있는 워크스페이스 계정만 돌려준다. Keeper 앱을 다른 워크스페이스에 설치했다면 코드로 잇는다.

1. 계정 → Slack 의 「다른 워크스페이스의 Slack 계정」에서 「연결 코드 받기」를 누른다.
2. 이을 Slack 계정으로 그 워크스페이스의 Keeper 앱에 DM 을 열고, 코드만 붙여 보낸다.
3. 앱이 「연결했어요」라고 답하면 대시보드에서 「새로 읽기」를 누른다. 목록에 그 계정이 보인다.

- 코드는 10분 동안 한 번 쓴다. 다시 받으면 앞 코드는 못 쓴다.
- 코드는 받은 사람에게 묶인다. 코드를 DM 으로 보낸 Slack 계정이 그 사람에게 이어진다.
- 채널에 붙인 코드는 읽지 않는다. DM 으로만 보낸다.
- 코드를 남에게 주지 않는다. 받은 사람의 Slack 계정이 내 이름으로 Keeper 에게 말하게 된다. 그렇게 이어진 계정은 목록에서 끊는다.
- 이미 이어진 계정이 보낸 코드는 평소 메시지로 Keeper 에게 간다. 코드는 그대로 남는다.
- 서버를 다시 켜면 살아 있던 코드는 모두 사라진다.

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

## 7. Slack 손님 받기

손님은 masc 계정 없이 Keeper 와 이야기하는 Slack 사람이다.
대시보드 Keeper 설정의 「Slack 손님」에서 사람이나 채널을 허락한다. 운영 Keeper 는 Admin 이, 개인 Keeper 는 주인이 허락한다.
채널을 허락하면 그 채널에 글을 쓰는 사람은 누구나 손님이 된다.

- 손님은 DM 을 보내거나 채널에서 앱을 멘션해 말을 건다. 손님이 한 번 부른 스레드에서는 다음 말부터 멘션이 없어도 된다.
- 손님의 말은 Keeper 의 턴이 되지 않는다. Keeper 의 대화, 대기열, 기억에 남지 않는다.
- Keeper 는 그 손님과 그 스레드에서 나눈 말만 보고 답한다. 같은 스레드에 다른 사람이 쓴 글은 보지 않는다.
- 답은 스레드에 올라간다. 스레드를 볼 수 있는 사람은 모두 읽는다.
- Codex, Kimi Code, Mistral Vibe 런타임으로 도는 Keeper 는 손님에게 답하지 못한다. 손님은 「지금은 답할 수 없습니다.」를 받는다.

### 채널을 이름으로 고르기

「Slack 손님」 카드는 Keeper 앱의 봇이 들어간 채널을 이름으로 보여 준다. 채널을 고르고 「채널 허락」을 누른다.

- 이미 허락한 채널은 목록에 없다.
- 앱이 열린 뒤 초대한 채널은 그 채널에서 앱이 메시지를 받기 전까지 목록에 없다. 아래 칸에 채널 ID 로 허락한다. 워크스페이스 ID 칸에는 Keeper 앱의 워크스페이스가 들어가 있다.
- 지금 Keeper 에 닿는 앱이 없으면 고를 채널도 없다. 카드가 그렇게 알려 준다.

### 손님 코드로 받기

손님의 워크스페이스 ID 와 Slack 사용자 ID 를 몰라도 된다. 코드를 주면 손님이 스스로 들어온다.

1. 「Slack 손님」 카드에서 「손님 코드 만들기」를 누른다.
2. 나온 코드를 손님에게 준다.
3. 손님은 그 Keeper 의 Slack 앱에 DM 을 열고 코드만 붙여 보낸다.
4. 앱이 「이 Keeper의 손님이 됐어요.」라고 답하면 손님이 된 것이다. 카드에서 「새로 읽기」를 누르면 목록에 나온다.

- 코드는 24시간 동안 한 번 쓴다. 새 코드를 만들어도 앞 코드는 살아 있다.
- 코드는 만든 Keeper 에게 보낸 DM 에서만 읽는다. 다른 Keeper 의 앱이나 채널에 붙인 코드는 읽지 않는다.
- 손님 허락은 코드를 만든 사람이 한 것으로 남는다. 코드를 만든 Admin 이 그사이 Admin 이 아니게 됐거나 계정이 꺼졌거나 보류됐으면 코드는 쓰이고 손님은 되지 않는다. 손님은 「손님이 되지 못했어요.」를 받는다.
- Person Keeper 주인의 계정이 꺼졌거나 보류됐으면 코드를 읽지 않는다. 코드는 그대로 남는다.
- 이미 Keeper 와 대화할 수 있는 사람이나 이미 손님인 사람이 보낸 코드는 평소 메시지로 간다. 코드는 그대로 남는다.
- 턴 권한이 없거나 꺼진 masc 계정에 이어진 Slack 계정, 자기 허락이 취소 보류된 손님은 코드로도 손님이 되지 않는다. 코드는 읽지 않는다.
- 코드를 받은 사람은 누구든 손님이 된다. 손님으로 들일 사람에게만 준다.
- 서버를 다시 켜면 살아 있던 코드는 모두 사라진다.
- 코드 하나만 거두는 길은 없다. 코드가 엉뚱한 사람에게 갔으면 그 사람이 들어온 뒤 카드에서 「허락 취소」를 누른다. 아직 쓰이지 않은 코드를 모두 없애려면 서버를 다시 켠다.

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

손님으로 허락한 사람은 이 표와 따로 답을 받는다(7번).

### 메시지마다

| 메시지 | 허락된 사람 | 잇지 않은 사람 | 이었지만 허락되지 않은 사람 |
|---|---|---|---|
| DM, 멘션, Keeper 가 들어간 스레드의 답글 | Keeper 가 답한다 | 본인에게만 보이는 손님 안내(아래) | Keeper 가 받지 않는 사람은 손님 안내. 턴 권한이 없거나 꺼진 계정은 「이 Slack 계정에 연결된 masc 계정은 이 Keeper와 대화할 수 없습니다.」 |
| 그 밖의 채널 글 | Keeper 가 읽고, 필요하면 깨어난다 | 남지 않는다. 안내도 없다 | 남지 않는다. 안내도 없다 |
| 메시지 탭을 열 때 | Keeper 에 맞춘 추천 질문을 보낸다 | 맞춤 질문을 보내지 않는다 | 맞춤 질문을 보내지 않는다 |
| 도구 승인 버튼을 누를 때 | 승인된다 | 본인에게만 보이는 안내 | 본인에게만 보이는 안내 |

손님 안내는 「이 Keeper는 허락받은 사람에게만 답해요. @주인 님에게 손님 코드를 받아 이 앱에 DM으로 보내 주세요.」다.

- 「@주인」 자리에는 손님을 허락할 수 있는 사람을 멘션한다. Operator Keeper 는 Admin 모두, Person Keeper 는 주인이다.
- 그중 글쓴이와 같은 워크스페이스에 Slack 계정을 이은 사람만 부른다. 아무도 없으면 「이 Keeper 주인에게」라고 쓴다.
- 이 앱에 보낸 DM 이 이 Keeper 에게 가지 않으면 「…님에게 손님으로 허락해 달라고 해 주세요.」라고 쓴다. Keeper 앱이 열려 있지 않을 때다. 서버가 막 켜져 Keeper 앱을 읽는 동안이 그렇다.
- 코드로도 들어올 수 없는 사람은 코드를 받으라는 말을 받지 않는다. 자기 허락이 취소 보류된 손님과, 주인 계정이 꺼졌거나 보류된 Person Keeper 의 손님이 그렇다. 채널 허락만 취소 보류된 채널에서 쓴 사람은 코드 안내를 받는다. 잇지 않은 사람은 첫 문장만, 이은 사람은 「…대화할 수 없습니다.」를 받는다.
- 손님을 허락할 사람이 아무도 없는 Keeper 에서는 첫 문장만 보인다.
- masc 주소는 넣지 않는다. 손님 코드는 7번을 본다.

### 도구 승인 버튼

- Operator Keeper 가 위험한 도구를 쓰기 전에 Slack 스레드에 [승인] [거절] 버튼을 띄운다. `trigger_policy` 와는 상관없다.
- 버튼은 위 표의 「허락된 사람」, 곧 Slack 계정을 이은 Admin 이 누를 수 있다.
- Person Keeper 의 승인은 대시보드나 TUI 에서 한다.

### 어떤 글이 턴이 되나 (`trigger_policy`)

1번 화면의 「2.」 칸이나 `runtime.toml` 의 `[slack].trigger_policy` 로 정한다. 모든 앱에 같이 쓰인다.

| 값 | 채널 | DM | Keeper 글에 단 이모지 |
|---|---|---|---|
| `mention_or_thread` (기본) | 멘션, Keeper 가 들어간 스레드의 답글 | 모두 턴 | 턴 |
| `mention_only` | 멘션만 | 모두 턴 | 세기만 한다 |
| `all` | 사람이 쓴 모든 글 | 모두 턴 | 턴 |
| `user_only:<U…>` | 그 사람이 쓴 모든 글 | 그 사람의 글만 | 그 사람의 이모지만 턴 |

- 턴이 되지 않은 채널 글은 Keeper 의 기록에 남고, Keeper 는 깨어나 그 글을 볼지 스스로 정한다(위 「그 밖의 채널 글」).
- 이 표를 통과한 글도 「누가 대화할 수 있나」를 한 번 더 지난다.

서버 쪽 설정과 상태 값은 [CONNECTOR-CONFIG-SCHEMA.md](../CONNECTOR-CONFIG-SCHEMA.md) 의 Slack 절에 있다.

## 공용 앱을 쓰던 서버

masc 는 이제 공용 Slack 앱을 열지 않는다. 공용 앱으로 Slack 을 쓰던 서버는 Keeper 마다 앱을 깔아야 다시 Slack 에 닿는다(1~3번).
masc 는 옛 기록을 옮기지도, 고쳐 읽지도 않는다. 아래 파일은 masc 가 지우지 않으니 운영자가 지운다.

업그레이드하기 전에 지운다.

- `<base>/.masc/keepers/<keeper>/slack-guests/inbox.jsonl`: 공용 앱으로 받은 손님 말이 남은 Keeper 의 파일이다. 남아 있으면 그 Keeper 는 이 파일을 읽지 못하고, 새 손님 말을 모두 거절한다. 오류에 이 파일 경로가 나온다.
- `<base>/.masc/keeper-forks.sqlite3`: 파일은 두고, 공용 앱으로 시작한 fork 만 지운다. 남아 있으면 그 Keeper 의 fork 기록과 기다리는 fork 를 읽지 못한다. 오류에 그 fork 와 Keeper 가 나오고, 다른 Keeper 는 그대로 읽는다. masc 를 멈추고 아래를 실행한다.

  ```sh
  sqlite3 <base>/.masc/keeper-forks.sqlite3 <<'SQL'
  CREATE TEMP TABLE unread AS SELECT ticket FROM forks
   WHERE json_extract(input,'$[9][0]')='dialogue'
     AND json_extract(input,'$[9][1][0][0][0]')='slack'
     AND json_extract(input,'$[9][1][0][0][3]') IS NOT 'dedicated';
  DELETE FROM fork_events WHERE ticket IN unread;
  DELETE FROM fork_live WHERE ticket IN unread;
  DELETE FROM forks WHERE ticket IN unread;
  SQL
  ```

masc 가 더는 읽지 않는 것이다.

- `<base>/.masc/connectors/slack/shared_credentials.toml`: 쓰던 토큰이 그대로 들어 있다. 꼭 지운다.
- 같은 폴더의 Slack 연결 행 파일(`bindings.json`), `direct_messages.json`, `binding_audit.jsonl`: 지워도 된다.
- 서버 환경의 `SLACK_APP_TOKEN`, `SLACK_BOT_TOKEN`: 빼도 된다.
- runtime.toml 의 `slack.poll_enabled`, `slack.poll_interval_sec` 줄: 남아 있어도 무시한다.

## 안 될 때

| 보이는 것 | 볼 곳 |
|---|---|
| 서버가 뜨지 않는다 | 옛 버전에 `slack` 칸을 넣었는지, `config.json` 이 JSON 으로 읽히는지, 비밀 파일 권한이 600 인지, `redirect_uri` 경로가 `/auth/slack/link/callback` 인지 |
| Slack 로그인 화면에 redirect 오류 | 앱의 Redirect URLs 와 `redirect_uri` 가 글자까지 같은지 |
| 계정 → Slack 에 「이 서버에는 Slack 연결이 설정되어 있지 않습니다.」 | `config.json` 의 `slack` 칸, 서버 재시작 |
| 「…이 Keeper와 대화할 수 없습니다.」 | Operator Keeper 면 Admin 인지, Person Keeper 면 주인인지 |
| 아무 반응이 없다 | 채널에 앱이 있는지, `trigger_policy`, 채널이면 멘션했는지 |
| 손님에게 패치대로 답하지 않는다 | 패치베이의 「설정 오류」에 그 패치가 있는지, `enabled = true` 인지, 파일의 Keeper 이름이 맞는지 |
| 손님에게 늘 「지금은 답할 수 없습니다.」 | 서버 로그의 `slack guest got no answer from the patch` 줄. 막은 까닭이나 실패 까닭이 적혀 있다 |
| 도구 승인 버튼이 안 뜬다 | Operator Keeper 인지. Person Keeper 는 대시보드나 TUI 에서 승인한다 |
