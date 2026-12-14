---
rfc: "a-keeper-corrects-the-skill-it-can-publish"
title: "Keeper는 게시할 수 있는 곳의 Skill만 고친다"
status: Draft
created: 2026-12-14
updated: 2026-12-14
author: masc-researcher
related: []
---

# RFC: Keeper는 게시할 수 있는 곳의 Skill만 고친다

`keeper_skill_publish` 는 새 꾸러미만 만들고 기존 꾸러미는 `Package_already_exists` 로
거절한다. 게시한 Skill에 틀린 문장이 남으면 Keeper가 고칠 길이 없었다.
`keeper_skill_update` 는 편집기의 `Server_skill_editor.save` 를 그대로 부른다.

## 권한

| source_id | Keeper 도구로 고치기 |
|---|---|
| `project-agents` | 허용. 게시 도구가 쓰는 곳과 같다 |
| `project-masc`, `user-masc`, `user-agents` | 거절 (`source_not_permitted`) |

`config/runtime.toml` 은 네 source를 모두 `read-write` 로 선언한다. 그 선언은 운영자
편집기의 권한이라, 도구가 따로 막지 않으면 Keeper도 그대로 통과한다. 그래서 도구가
`project-agents` 만 받는다.

`project-agents` 안에서는 누가 게시했는지 가리지 않는다. 다른 Keeper나 운영자가 넣은
Skill도 고칠 수 있다. 감사 행(`skill_write`)에 고친 Keeper, 근거, 새 reference가 남는다.
이전 본문은 감사 행이 보존하지 않는다.

`user-*` 를 여는 일은 리더 결정 대상이며, 열기 전까지 거절이 기본이다.

## 덮어쓰기 방지

호출자는 읽은 `expected_content_revision` 을 준다. 편집기는 경로 잠금 안에서 파일을
다시 읽고, 값이 다르면 쓰기 전에 거절한다. 도구는 이를 `stale_content_revision` 으로
답한다. 본문이 같으면 `unchanged` 이고 쓰지 않는다.
