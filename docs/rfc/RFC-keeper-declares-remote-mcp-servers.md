---
rfc: "keeper-declares-remote-mcp-servers"
title: "Let one Keeper declare remote MCP servers its official client connects to"
status: Draft
created: 2026-12-15
updated: 2026-12-15
author: vincent
related: []
---

# RFC: Keeper 가 선언한 원격 MCP 서버를 공식 클라이언트에 함께 넘긴다

## 문제

Keeper 는 masc 도구만 씁니다. Figma 처럼 원격 MCP 로만 쓰기를 여는 서비스는
Keeper 가 손댈 수 없습니다. 이런 서비스는 자기 목록에 있는 클라이언트만 받는
경우가 있어서, masc 가 직접 접속하는 길(identity 커넥터)은 등록에서 거절됩니다.
Keeper 턴을 돌리는 Claude Code 는 그 목록에 있습니다.

## 계약

`[keeper.tools.mcp_servers]` 표에 `이름 = "URL"` 을 적습니다.

- 그 Keeper 의 Claude Code 턴에만 `--mcp-config` 에 HTTP 서버로 더합니다.
- 그 서버의 도구 전부(`mcp__<이름>__*`)와 자료 읽기 도구를 허용합니다.
  자료 읽기를 여는 이유는 Figma 처럼 사용 안내서를 자료로만 주는 서버가 있기
  때문입니다.
- `--strict-mcp-config` 는 그대로입니다. 계정에 딸린 커넥터는 계속 빠집니다.
- Keeper 자신의 턴에만 넣습니다. 완료 검증, Slack 손님, 진단, Fusion 호출에는
  넣지 않습니다.
- masc 도구가 하나도 없는 턴(도구를 못 쓰는 런타임, `tools.masc_enabled = false`,
  개인 Keeper 턴)에도 넣지 않고 경고를 남깁니다.
- 로그인과 토큰 보관은 클라이언트의 계정 홈이 맡습니다. masc 는 이름과 URL 만
  압니다.

이름은 영문·숫자·`_`·`-` 이고 `__` 와 `masc` 는 안 되며 `_` 로 시작하거나 끝날 수
없습니다. URL 은 사용자 정보가 없는 http(s) 여야 합니다. URL 은 실행 인자에 그대로
보이므로 비밀값을 넣지 않습니다. 어기면 Keeper 설정을 읽지 못합니다.

## 이 계약이 열어 주는 것

선언한 서버의 호출은 masc 도구 처리기와 Gate 를 거치지 않습니다. 기록에는 도구
이름과 시작·끝만 남습니다. 그 서버가 쓰기를 제공하면 Keeper 는 묻지 않고 씁니다.
masc 는 이런 호출을 "시도한 효과"로 세므로 같은 턴을 다른 후보에서 다시 돌리지
않습니다. 호출을 읽기 전에 연결이 끊기는 경우까지 막으려고, 서버를 선언한 턴은
전송이 끊기거나 프로세스가 죽어도 다시 돌리지 않습니다.

계정 앱을 막은 결정(#55228)은 그대로입니다. 여기서 여는 것은 운영자가 Keeper
설정에 적은 서버뿐입니다.

## 하지 않는 것

- Codex·Antigravity·ACP 턴에는 아직 넘기지 않습니다. lane 이 그쪽으로 넘어가면
  선언한 도구가 없습니다.
- 로그인을 masc 가 대신하지 않습니다. 계정마다 한 번씩 해야 합니다.
  ```sh
  CLAUDE_CONFIG_DIR=<account-home> claude mcp add -s user --transport http <이름> <URL>
  CLAUDE_CONFIG_DIR=<account-home> claude mcp login <이름>
  ```
  로그인이 없거나 연결에 실패하면 그 턴은 도구 없이 진행하고 경고를 남깁니다.
- 서버별·도구별 허용 목록은 두지 않습니다. 필요해지면 더합니다.

## 실측 (2026-12-15, Claude Code 2.1.x, 이 저장소 코드가 아니라 같은 인자로 직접 실행)

`--tools ToolSearch --strict-mcp-config --setting-sources= --permission-mode dontAsk`
와 `--allowedTools mcp__<이름>__*` 로 Figma 서버를 붙였습니다.

| 조건 | 첫 요청 입력 토큰 |
|---|---|
| 서버 없음 | 2,619 |
| Figma 서버(도구 56개) | 6,200 |

Claude Code 는 턴을 시작하기 전에 서버 연결을 기다립니다. 연결을 거부하는 주소는
약 6초, 닿지 않는 주소는 약 86초를 더 썼고 두 경우 모두 그 서버 없이 턴이
돌았습니다. 턴 시작 제한(기본 300초) 안입니다.

도구는 `ToolSearch` 로 불러와 `whoami` 호출에 성공했습니다. `--tools ""` 로 띄우면
도구 정의가 전부 실려 59,415 토큰이 됩니다. masc 는 이미 `ToolSearch` 를 넣습니다.
