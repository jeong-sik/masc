---
rfc: "the-server-names-no-keeper-for-its-own-work"
title: "서버의 일과 예외를 설정에 적힌 Keeper 이름에 매달지 않는다"
status: Draft
created: 2026-12-07
updated: 2026-12-07
author: dancer + claude
related: ["keeper-world-state-shows-open-work", "operator-quiz-lane", "operator-lesson-lane", "evidence-resolves-at-one-boundary-and-the-judge-reads-the-record"]
---

# RFC: 서버는 자기 일을 Keeper 이름에 맡기지 않는다

## 0. 요약

설정 세 곳이 Keeper 이름을 받는다. 이름이 적힌 Keeper 는 서버의 일이나 예외를 얻는다.

| 키 | 있는 곳 | 이름이 적힌 Keeper 가 얻는 것 |
|---|---|---|
| `[repositories] pr_reader` | 운영 runtime.toml | 서버가 GitHub 을 읽을 때 쓰는 자격(그 Keeper 의 `gh` 로그인 토큰) |
| `[board] moderators` | 저장소 `config/runtime.toml`(바이너리에 들어간다) | 남의 Board 글 닫기와 다시 열기 |
| `[voice.gate] exempt_agents` | 운영 runtime.toml | voice 말하기에서 Gate 승인 건너뛰기 |

이 RFC 가 정하는 것:

1. 세 키를 지운다(hard cut). 옛 키를 읽거나 옮겨 주는 코드는 만들지 않는다.
2. 서버는 GitHub 을 자기 토큰 파일로 읽는다. 파일은 `[repositories] github_token_file` 에 적는다(§3.1).
3. Board 글은 글쓴이만 닫고 다시 연다(§3.2).
4. voice Gate 는 `always_allow` 하나로 켜고 끈다(§3.3).

사용자 결정(2026-12-07): 「Keeper 가 무언가 해야 하는 설정은 다 지운다.」 이슈 #57721.

## 1. 무엇이 일어났나

`pr_reader` 가 가리키는 Keeper 의 sandbox 를 remote_ssh 로 바꾸면 Infra → Repos 의 PR 목록이 멈춘다.
화면에는 이 문구가 뜬다.

```
Keeper(<pr_reader>)의 GitHub 토큰을 쓸 수 없습니다: remote_ssh_github_token_not_on_host: keeper "<pr_reader>" is a Remote_ssh Keeper; its GitHub CLI login lives on its endpoint and masc does not copy that token back to this host, so a GitHub identity that calls from this host cannot use it
```

- 서버는 `pr_reader` Keeper 의 `gh` 로그인 토큰을 빌려 GitHub 을 읽는다(`lib/server/server_repository_pulls.ml` 의 `reader_of_declaration`).
- remote_ssh Keeper 의 로그인은 원격 쪽에 있다. masc 는 그 토큰을 이 호스트로 가져오지 않는다(`lib/keeper/keeper_github_login_lane.ml` 의 `stored_token`).
- 이 거절은 맞다. 호스트에 남은 옛 `hosts.yml` 은 그 Keeper 가 지금 쓰는 로그인이 아니다.
- 고장은 묶임에 있다. Keeper 하나를 옮기는 결정이 서버 기능을 멈춘다.

같은 자격을 쓰는 곳은 모두 같이 멈춘다.

- PR 스냅숏: GraphQL `pullRequests`(`Server_repository_pulls.refresh`)
- `github_pulls` 를 읽는 Add-on(quiz·lesson): `Server_repository_pulls.lane_addon_github`
- 예약 실행의 CI run 읽기: REST `actions/runs`(`Server_github_run_reader`)
- PR 도구가 PR 을 읽을 수 있는지: `Tool_pull_requests.reader_is_ready`

그 Keeper 의 계정은 다른 Keeper 들도 `gh` 로 같이 쓴다(RFC keeper-world-state-shows-open-work).
그래서 서버의 읽기와 Keeper 들의 작업이 GitHub 요청 한도를 나눠 쓴다.

## 2. 원칙

- 설정은 Keeper 에게 서버의 일을 맡기지 않는다. 이름이 적힌 Keeper 가 멈추거나 옮겨지거나 지워지면 서버 기능이 같이 멈춘다.
- 설정은 Keeper 이름으로 예외도 주지 않는다. 예외가 필요하면 모두에게 같은 규칙으로 주거나 권한 모델로 준다.

이 RFC 가 지우지 않는 것: 아래 설정은 Keeper 이름을 받지만, Keeper 에게 서버의 일을 맡기지 않는다.

| 키 | 지우지 않는 이유 |
|---|---|
| `[typesafeai] excluded_keepers` | 그 Keeper 의 글을 외부 vendor 로 보내지 않는 보호 장치다. 지우면 그 글이 바깥으로 나간다. |
| `[runtime.assignments] <keeper>` | 그 Keeper 가 탈 lane 이다. Keeper 자기 설정이다. |
| `[voice.tts] agent_voices` | 그 Keeper 의 목소리다. Keeper 자기 설정이다. |
| `[voice.local_playback] agents` | 운영자가 이 기기 스피커로 들을 목소리를 고른다. |
| `[tui] last_chat_keeper` | 화면 상태다. |
| lane-subscriptions.toml 의 `keeper_name` | 그 Keeper 가 받을 lane 출력이다. Keeper 자기 입력이다. |

## 3. 바꾸는 것

### 3.1 GitHub 읽기 자격: `[repositories] github_token_file`

```toml
[repositories]
github_token_file = "/절대/경로/github-reader-token"
# github_host, graphql_url 은 지금 그대로다.
```

- 서버는 GitHub 을 읽을 때마다 이 파일을 `Runtime_api_key_file.read_file` 로 읽는다.
  - 자격 파일 검사는 하나뿐이다. `client_secret_file` 과 API key 파일도 같은 검사를 거친다.
  - 검사 내용: 절대 경로, 서버 사용자가 가진 일반 파일, 그룹과 남에게 권한 없음, 비어 있지 않음, 한 줄, JSON 문서 아님.
- 토큰은 메모리에만 둔다. 읽을 때마다 새로 읽는 것은 지금과 같다. 파일을 바꾸면 다음 읽기부터 새 토큰을 쓴다.
- 토큰은 운영자가 만든다. 어느 계정의 토큰인지도 운영자가 고른다. Keeper 들과 다른 계정이면 요청 한도를 나눠 쓰지 않는다.
- 서버가 부르는 GitHub API 는 이렇다.
  - GraphQL `pullRequests`: 리뷰와 head 커밋의 `statusCheckRollup` 까지 읽는다.
  - REST `GET /repos/{owner}/{repo}/actions/runs/{id}`, `GET /repos/{owner}/{repo}/actions/runs?head_sha=`
- 토큰 종류와 권한(GitHub 문서 기준, 2026-12-07 확인)
  - classic 토큰: private 저장소가 있으면 `repo`, 모두 public 이면 `public_repo` 범위다.
    근거: [Forming calls with GraphQL](https://docs.github.com/en/graphql/guides/forming-calls-with-graphql),
    [Workflow runs](https://docs.github.com/en/rest/actions/workflow-runs)("need the repo scope … with a private repository").
  - fine-grained 토큰: Actions, Contents, Commit statuses, Pull requests 를 읽기로 준다.
    다만 fine-grained 토큰에는 Checks 권한이 없다.
    GitHub 은 「fine-grained 토큰으로 Checks API 부르기」를 지원하지 않는 일로 적어 두었다
    ([Managing your personal access tokens](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens)).
    그래서 `statusCheckRollup` 의 check run 을 못 읽을 수 있다. GraphQL 에서도 그런지는 문서에 없다.
  - L1 의 Upgrade notes 는 classic 토큰을 권한다. fine-grained 토큰은 실제 호출로 check run 이 읽히는 것을 본 뒤에 권한다.

reader 상태(`Repository_pulls.reader`)는 이렇게 바뀐다.

| 지금 | 바뀐 뒤 | 언제 |
|---|---|---|
| `Reader_not_declared` | `Reader_not_declared` | `github_token_file` 이 없다 |
| `Reader_declaration_invalid` | `Reader_declaration_invalid` | 표를 못 읽는다, 모르는 키가 있다(옛 `pr_reader` 도), 값이 문자열이 아니다 |
| `Reader_keeper_missing` | 지운다 | |
| `Reader_token_unavailable { keeper; reason }` | `Reader_token_unreadable of Runtime_api_key_file.file_error` | 파일 검사에 걸렸다 |
| `Reader_ready { keeper }` | `Reader_ready` | 토큰을 읽었다 |

- wire(JSON)에서 `keeper` 필드가 빠진다. `token_unreadable` 은 이유를 문자열이 아니라 `file_error` 코드로 싣는다. Dashboard 와 TUI 가 코드마다 문구를 고른다.
- 화면 문구
  - `not_declared`: 「PR 을 읽을 GitHub 토큰 파일이 정해져 있지 않습니다. runtime.toml `[repositories] github_token_file` 에 적으세요.」
  - `token_unreadable`: 「GitHub 토큰 파일을 읽지 못했습니다: <코드의 문구>」
- §1 의 나머지 세 곳(`lane_addon_github`, `Server_github_run_reader`, `Tool_pull_requests`)은 같은 reader 를 받는다. variant 가 바뀌니 match 와 문구만 고친다.
- `Keeper_github_login_lane.stored_token` 은 `Keeper_identity_tools` 가 계속 쓴다. 이 RFC 는 그 함수를 고치지 않는다.

### 3.2 `[board] moderators` 를 지운다

- `lib/board_tool_adapter/board_tool_handlers.ml` 의 moderators 읽기와 내장 기본값을 지운다.
- 저장소 `config/runtime.toml` 의 `[board]` 표를 지운다. 그 표의 키는 `moderators` 하나다.
- Board 글 닫기와 다시 열기는 글쓴이만 한다(`post_close_authorization`). 운영자가 닫는 길은 지금 없고, 이 RFC 도 만들지 않는다.
- 잃는 것: 지금 moderator 인 `e-masc-the-leader` 가 남의 글을 닫던 길이 없어진다. 댓글 한도에 닿은 타래, 지워진 Keeper 의 글은 열린 채 남는다.
- 남의 글을 닫아야 할 때가 오면 운영자 경로나 권한 모델로 준다. 이름 목록으로 주지 않는다.
- 범위 밖: 글쓴이 판정도 이름 비교다(`same_agent_id post.author actor`). 같은 이름으로 다시 만든 Keeper 는 옛 Keeper 의 글을 닫을 수 있다. 이 RFC 는 이것을 고치지 않는다.
- runtime.toml 은 모르는 표를 거절하지 않는다. 그래서 `[board]` 가 남은 설정은 그 표를 무시한다. 옛 키를 거절하는 코드는 만들지 않는다(헌법 legacy_residue).

### 3.3 `[voice.gate] exempt_agents` 를 지운다

- `Voice_config.gate` 에서 `exempt_agents` 를 지운다. workspace 전체는 `[voice.gate] always_allow` 가 정한다.
- Keeper 하나만 Gate 를 건너뛰게 하는 길은 이미 있다. 그 Keeper 자기 설정의 `voice_always_allow`(또는 `always_allow`)다(`lib/keeper/keeper_tool_voice_runtime.ml`). 이것은 Keeper 자기 선언이라 남긴다.
- 운영 설정의 `exempt_agents` 에 적힌 Keeper 가 예외를 계속 받아야 하면, 운영자가 그 Keeper 설정에 `voice_always_allow = true` 를 적는다(§4).
- `voice_gate_always_allow_for_agent config agent_id` 는 agent 를 볼 일이 없어진다. 인자를 빼고 이름을 고친다.
- voice 설정 쪽(`Server_voice_setup_actions`)의 `exempt_agents` 도 지운다.
- `[voice.gate]` 는 모르는 키를 이름과 함께 거절한다. 그래서 `exempt_agents` 가 남은 설정은 voice 설정 전체를 싣지 못한다(§4).

## 4. hard cut 과 올리는 순서

옛 키를 읽어 주거나 옮겨 주는 코드는 만들지 않는다. 운영자가 설정을 고친다.

1. `[voice.gate] exempt_agents` 를 지운다. 예외가 필요한 Keeper 는 그 Keeper 설정에 `voice_always_allow = true` 를 적는다. 옛 빌드도 이 키가 없으면 빈 목록으로 읽으니 언제 해도 된다.
2. 토큰 파일을 만든다. 권한은 `0600` 이다.
3. 새 빌드로 재시작할 때 `[repositories]` 에서 `pr_reader` 를 지우고 `github_token_file` 을 적는다.
   - 옛 빌드는 `github_token_file` 을 모르는 키로 보고 PR 읽기만 멈춘다. 그래서 2와 3은 같은 재시작에 한다.
   - 새 빌드는 남은 `pr_reader` 를 모르는 키로 보고 PR 읽기만 멈춘다. 서버는 뜬다.

L2 는 운영자가 할 일이 없다. `[board] moderators` 는 바이너리에 든 저장소 `config/runtime.toml` 에만 있다.

각 층의 changelog `Upgrade notes` 에 위 순서를 적는다.

## 5. 층

| 층 | 바꾸는 것 | 확인 |
|---|---|---|
| L1 | GitHub 읽기 자격(§3.1): `Repository_pulls`, `Server_repository_pulls`, run reader 와 PR 도구의 match, TUI wire, Dashboard, 문서, 시험 | 파일이 없을 때, `0644` 일 때, 비었을 때, 옛 `pr_reader` 가 남았을 때, 정상일 때를 시험한다. 운영 기기에서 PR 목록이 읽히는 것을 화면으로 확인한다. |
| L2 | `[board] moderators`(§3.2) | 글쓴이가 아닌 Keeper 의 닫기가 거절된다. 글쓴이는 닫는다. |
| L3 | `[voice.gate] exempt_agents`(§3.3) | 남은 키가 이름과 함께 거절된다. `always_allow` 만으로 Gate 가 열리고 닫힌다. |

- 세 층은 서로 기대지 않는다. 따로 병합한다.
- L1 이 지금 멈춘 화면을 고치니 먼저 한다.
- 층마다 본문이 이 키를 말하는 문서를 같이 고친다.
  - `docs/guides/lane-addon-toml.md`, `docs/guides/operator-quiz.md`, `docs/spec/00-glossary.md`
  - `docs/examples/lane-addons/operator-lesson.toml`, `docs/examples/lane-addons/operator-quiz.toml`
  - frontmatter `related` 의 RFC 넷

## 6. 다른 길

- **다른 Keeper 를 `pr_reader` 로 바꿔 끼운다.** 그 Keeper 가 옮겨지면 같은 일이 생긴다.
- **remote_ssh 원격에서 `gh auth token` 으로 토큰을 가져온다.** masc 가 일부러 막은 길이다. 원격의 자격을 호스트로 옮기면 원격에 둔 뜻이 없어진다.
- **운영자 자신의 `gh` 로그인을 빌린다.** 서버가 사람 계정의 로그인을 든다. 토큰 파일이면 운영자가 사람 로그인과 떨어진 계정과 범위를 고른다.
- **서버용 GitHub App 을 쓴다.** 한 시간짜리 설치 토큰이라 더 좁고, Checks 도 읽는다. 발급 코드(`Keeper_github_app_broker`)도 Keeper 용으로 이미 있다. 대신 App 등록과 비밀 키 관리가 더 든다. 필요해지면 같은 `[repositories]` 자리에 다른 자격 종류로 더한다.
