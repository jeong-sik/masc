# Prompt Map

`config/prompts` 의 전체 48개 파일이 각각 누구에게 읽히고 wire 의 어느 자리에 붙는지 정리한다.

## 원칙

모델에게 나가는 문장은 코드에 박지 않는다. 제목·행 틀·상태 라벨까지 전부 `config/prompts` 에 있고, 운영자가 재정의할 수 있다.

## 프리셋의 기본 프롬프트 기준

프리셋은 override, Keeper 지시문, Keeper마다 쓰는 순서와 내부 작업의 설정(칸, 켜고 끄기, 출력 한도)을 저장한다. 저장할 때 등록된 기본
프롬프트 본문과 fragment 슬롯의 SHA-256도 `manifest.json`의 `default_revisions`에
기록한다. override가 없는 프롬프트도 포함하며 Markdown frontmatter는 해시에서 제외한다.
기본 Markdown 본문 자체는 프리셋으로 저장하거나 복원하지 않는다.

상세 조회와 복원 결과의 `default_prompts`는 저장 당시와 현재 기본값의 일치 여부와
변경·추가·누락된 키를 보여 준다.
기준 정보가 없으면 `unknown`으로 표시한다. 이 비교는 관측 정보이며 복원을 막지 않는다.

## 자리는 셋뿐이다

모델 호출 하나는 **system prompt · user message · tool result** 로 나뉜다. `config/prompts` 의 파일은 이 셋 중 어디에 붙느냐(또는 비모델 프로토콜 안내인지)로 갈린다.

## Keeper 한 턴

`keeper.md` 하나가 세 자리에 모두 관여한다. 읽는 사람이 하나라서 한 파일이다.

### system 자리 — `keeper_prompt.ml` 의 조립 순서

```
<system> keeper.md 본문(첫 마커 앞) </system>   ← 이 세계가 돌아가는 방식. keeper 전원이 글자 그대로 공유
keeper.md ### worldview                         ← <world> 이 세계의 가치관. 운영자가 덮어쓴다
keeper.md ### constitution                      ← <norms> keeper 가 쓴 규범. 조항이 없으면 빠진다
keeper.md ### identity                          ← "당신은 <이름>이다"
keeper.md ### workspace                         ← 샌드박스 루트
<role> keeper TOML 의 instructions </role>
```

공유 블록이 맨 앞인 것은 의도적이다. keeper 여럿이 같은 접두를 쓰면 provider 의 KV 캐시가 재사용된다. keeper 별로 달라지는 것은 그 뒤에 온다.

본문은 가치관을 담지 않는다. 세계 프리셋이 모두 이 본문 위에 올라가므로, 본문이 무엇을 귀하게 여기라고 말하면 모든 세계에 그 가치가 섞인다. 무엇을 잘한 일로 칠지는 운영자가 `keeper.worldview` 로 정하거나, 정하지 않으면 각 keeper 의 역할(`instructions`)이 정한다. `worldview` 의 배포 기본값이 바로 그 말이다.

### user 자리 — 턴마다 새로 조립되는 세계 상태

```
keeper.md ### world.frame.frame
그 아래 층이 Keeper_context_layers.ordered 순서로:
  active_goals · direct_input_source · goal_observations · goals_awaiting_proof
  current_task · approval_authority · connected_surfaces · namespace_state
  workspace_memory · wiki · lane_updates · autonomous_trigger
  scheduled_automation · completion_authority · task_cancellations
  pending_mentions · own_board_posts · board_activity
  own_recent_actions · recent_work · fleet_messages
```

각 층이 `keeper.md` 의 슬롯을 골라 쓴다. 층에 내용이 없으면 통째로 빠지고, 예산을 넘으면 뒤에서부터 잘린다.

`world.frame.frame` 이 맨 앞에 있는 이유가 있다. `### Your Recent Board Posts` 만 보면 keeper 가 자기가 조회한 결과로 읽고 "보드를 확인했다"고 보고한다. 런타임이 모아준 것이라고 먼저 말해야 그 구분이 생긴다.

Claude Code·Codex처럼 세션을 이어 쓰는 공식 클라이언트는 보낸 프롬프트를 세션이 전부 기억한다. 그래서 이어 쓸 때는 지난번과 글자까지 같은 층을 다시 보내지 않고, `world.frame.unchanged_sections` 한 줄로 그 층 이름만 알린다. 이번 턴에 도착한 것(트리거, 대기 메시지, 보드 활동 같은 층)은 같아도 늘 다시 보낸다. 새 세션이거나 클라이언트가 대화를 압축했으면 모든 층을 다시 보낸다.

| 슬롯 그룹 | 무엇 |
|---|---|
| `world.*` | 목표·과제·보드·메시지·일정의 제목, 행, 상태 문장 |
| `context.*` | 체크아웃 현황과 승인 권한 |
| `observation.*` | 이전 턴이 왜 멈췄는지, 현재 과제를 왜 못 봤는지 |

### tool result 자리

| 파일·슬롯 | 언제 |
|---|---|
| `tool_failure.md` 5슬롯 | 도구가 실패했을 때 등급별 다음 수 (의존성 없음 / 정책 거부 / 런타임 실패 / 워크플로 거부 / 운영자 취소) |
| `keeper.md ### gate_cable.*` | 패치의 도구 케이블이 이 호출을 왜 실행하지 않았는지. 심판이 멈췄거나, 판정이 없거나, 케이블이 닫혔거나 그사이 바뀌었거나, 판정한 뒤 패치를 다시 읽지 못한 경우 |
| `keeper.md ### gate_replay.*` | 승인된 조작을 호스트가 대신 실행한 뒤 "다시 요청하지 마라" |

## 나머지 프롬프트 파일

각각 다른 모델 호출이거나 프로토콜·도구 안내 본문이다.

| 파일 | 호출하는 곳 | 자리 |
|---|---|---|
| `librarian.ask.md` | `librarian/librarian_ask.ml` — 대화에서 기억으로 남길 것과 지금 하는 일을 정리하기 | user (system 은 빈 문자열) |
| `librarian.md` | `keeper_librarian_runtime.ml` — 아직 처리하지 않은 입력을 상황별로 묶기 | user (system 은 빈 문자열) |
| `workspace_memory_curator.md` | `server/server_workspace_memory_curator.ml` — 여러 Keeper의 기억에서 같은 것과 어긋나는 것 가려내기 | system / user |
| `verification.md` | `task/anti_rationalization.ml` — Task 완료 검증 | system. 계약·증거·조회도구 슬롯이 본문에 끼워짐 |
| `judge.md ### effect` | `keeper/hitl_summary_flow_prepare.ml` — 외부 효과 승인 판정 | system. `effect.output_contract` 가 JSON 계약. `keeper_instructions` 는 Keeper 의 지시문을 심판에게 보여 줄 때만 끼워짐. `results` 와 `read_text` 자리에는 도구가 돌려준 글을 심판에게 보내면 같은 이름의 슬롯, 보내지 않으면 `_unseen` 슬롯이 끼워짐 |
| `judge.md ### board` | `keeper/keeper_board_attention_exact_flow.ml` | system |
| `judge.md ### tool_call` | `patchbay_judgment.ml` — 패치의 심판이 도구 호출 하나를 판정 | system / user. 기준은 패치의 `[[judges]]` 가 적음. `effect` 와 같은 `input_speaker`, `destination` 슬롯을 공유. `destination` 은 호출이 가는 곳을 심판에게 알려 줄 때만 끼워짐. `results` 자리에는 도구가 돌려준 글을 보내면 `tool_call.results`, 보내지 않으면 `tool_call.results_unseen` 이 끼워짐 |
| `goal_verification.md` | `goal_verification_agent.ml` — metric 이 target 에 닿았나 | system. `lookup` 이 `proof` 안에 끼워짐 |
| `fusion.judge.md` | `fusion/fusion_judge.ml` — Patchbay에서 질문과 패널 답, 연결된 심판의 판단을 전달 | user. 두 서식이 `output`을 공유한다. system 지시문은 패치의 `[[utilities]]`에 자리별로 적는다. |
| `candle_appraiser_grade.md`, `candle_appraiser_relation.md`, `candle_appraiser_weights.md` | Candle 보상의 기여 평가 | system / user |
| `subset_rewrite.md` | Shell IR 재작성 | system |
| `agent_core.md` | agent core 기본 프롬프트 슬롯 | system |
| `tool_guidance.md`, `tool_help.md`, `mcp.tool_help.md` | 도구 사용 안내 및 도움말 텍스트 | 도구 설명 / 결과 보조 |
| `keeper.autonomous.wake.txt` | 자율 깨우기 기본 입력 문구 | user |
| `mcp.md` | `mcp_server_eio_tool_profile.ml` | MCP 프로토콜의 instructions 필드 (모델 호출 아님) |
| `play.agent_guide.md` | `server/server_routes_http_routes_play_guide.ml` | `GET /play/agent.md` 응답 본문. 초대 링크를 받은 외부 에이전트가 읽는다 (모델 호출 아님) |
| `patchbay.lane_cover.md` | `graphql_lane_covers.ml` — 레인 표지 이미지 만들기 | 이미지 모델의 prompt. `motif.*`가 `image` 안에 끼워짐 |
| `lane_cli_probe.md` | `bin/masc_lane_cli_probe.ml` | system+user 픽스처 쌍 |
| `eval.calibration.few_shot.md` | `eval_calibration.ml` | 다른 프롬프트 안에 끼워짐 |
| `goal_criterion_review.md` | `goal_criterion_agent.ml` — Goal 성공 조건의 실재성·도달 가능성 심사 | system (`primary`) |
| `judge.md` (`judge.decision`) | `system_one/system_one_order.ml` — 일반 모델 순서로 질문마다 선택지 하나를 판정 | `request_json` |
| `judge.board_policy.md`, `judge.board_system_one.md` | `system_one/system_one_board_attention.ml` — 전체·System One Board 관련성 정책 및 질의 | 조립용 슬롯 (`fragment`) |
| `keeper.antigravity.native_none.md` | `keeper/keeper_acp_runtime.ml` — Antigravity ACP 내장 도구 차단과 MASC MCP 경로 안내 | system (`primary`) |
| `keeper.codex.native_read.md` | `keeper/keeper_codex_runtime.ml` — Codex 내장 읽기 모드와 MASC 파일 변경 경로 안내 | system (`primary`) |
| `keeper.fork.md`, `keeper.fork.channel.md`, `keeper.fork.panel.md` | `keeper_fork/keeper_fork_runner.ml`, `keeper/keeper_fork_walk.ml` — 독립 분기 작업, 채널 응답 분기, 라디오 패널 분기 | system (`primary`) |
| `keeper.memory.selection.md`, `keeper.memory.selection.candidate.md` | `keeper/keeper_memory_select.ml`, `keeper/keeper_workspace_memory_selection.ml` — 목적별 Memory 항목 선택 지침 및 후보 배치 | system / user (`primary`) |
| `keeper.memory.selection.criteria.md`, `keeper.memory.selection.request_context.md` | `keeper/keeper_memory_select.ml` — Memory 선택 기준 및 요청 맥락 조각 | 조립용 슬롯 (`fragment`) |
| `keeper.official_client.resume.md` | `keeper/keeper_direct_checkpoint_continuation.ml` — 공식 클라이언트 중단 작업 이어가기 | user (`primary`) |
| `keeper.postcard.memory.md`, `keeper.postcard.subject.md`, `keeper.postcard.visit.md` | `keeper/keeper_postcard_art.ml` — 기억·방문 엽서 그림 및 Keeper 피사체 묘사 | 이미지 모델 prompt (`primary`) |
| `keeper.vision.extraction_query.md`, `keeper.vision.output.md`, `keeper.vision.request_header.md` | `keeper/keeper_vision_ingest.ml`, `keeper/keeper_vision_tool.ml` — 첨부 이미지 텍스트 추출 질의, 요청 안내, 출력 지침 | system / user (`primary`) |
| `librarian.context_review.md` | `keeper/keeper_librarian_context_review.ml` — 작업 문맥 변경안의 의미 보존 검토 | 조립용 슬롯 (`fragment`) |
| `runtime_verification.challenge.md` | `runtime/runtime_verification.ml` — 런타임 연결 점검 시 도구 호출·반환 확인 질의 | user (`primary`) |
| `skill.applicability.md`, `skill.applicability_advice.md`, `skill.applicability_projection.md`, `skill.applicability_unavailable.md` | `system_one/system_one_skill_applicability.ml`, `keeper/keeper_instruction_skill.ml` — 고정 Skill 적용 적합성 판정 및 안내 투영 | 조립용 슬롯 (`fragment`) |

## 파일 경계의 규칙

- **읽는 사람이 같으면 한 파일.** `keeper.md` 는 자리가 셋으로 나뉘어도 독자가 keeper 하나라 한 파일이다.
- **호출이 다르면 다른 파일.** `judge.md` 의 board, effect, tool_call 은 성격이 같아 한 파일이지만 서로 다른 호출이고, 서로 다른 슬롯이다.
- **키 접두사가 파일을 정한다.** 슬롯 키는 `<파일 키>.<마커>` 다. 그래서 `keeper.world.frame.frame` 은 `keeper.md` 의 `world.frame.frame` 마커에 산다. 파일을 합칠 때 마커가 옛 파일 이름을 지면 키가 그대로 남고 소비 코드가 안 바뀐다.

## system 자리에 실제로 실리는 것

`config/prompts` 는 그 일부다. 블록의 목록은 `lib/types/prompt_block_id.ml` 의 `all_known` 이 정한다.

2026-09-03 11:10Z, analyst 한 턴의 실측 배분:

| 조각 | 바이트 | 비중 |
|---|---|---|
| 도구 스키마 | 66,271 | 43.4% |
| 기억 회상 | 40,761 | 26.7% |
| 세계 상태 | 15,196 | 9.9% |
| 도구 결과 | 13,367 | 8.7% |
| keeper 지침 | 10,698 | 7.0% |
| 나머지 | 6,510 | 4.3% |

프롬프트 파일을 정리해도 모델이 읽는 양의 대부분은 도구 스키마와 기억 회상이다. 창을 줄이려면 그 둘을 봐야 한다.

## 등급의 기준

**운영자가 고쳤을 때 제품 동작이 바뀌면 `primary`, 아니면 조각이다.** 라벨(`CURRENT GOAL:`), 진단 CLI 픽스처, 내부 템플릿은 config 에 남되 목록에는 안 나온다.

| 파일 | 운영자용 키 |
|---|---|
| `keeper.md` | `keeper`, `keeper.worldview`, `keeper.identity`, `keeper.workspace` |
| `librarian.ask.md` | `librarian.ask` |
| `librarian.md` | `librarian.working_context` |
| `workspace_memory_curator.md` | `workspace_memory_curator` |
| `verification.md` | `verification` |
| `judge.md` | `judge.board`, `judge.effect`, `judge.effect.results`, `.results_unseen`, `.read_text`, `.read_text_unseen`, `judge.tool_call`, `judge.tool_call.results`, `.results_unseen`, `judge.input_speaker`, `judge.destination`, `judge.keeper_instructions` |
| `goal_verification.md` | `goal_verification.proof` |
| `fusion.judge.md` | `fusion.judge`, `.meta`, `.output` |
| `mcp.md` | `mcp.full`, `.managed_agent`, `.operator_remote`, `.seat` |
| `play.agent_guide.md` | `play.agent_guide` |
| `patchbay.lane_cover.md` | `patchbay.lane_cover.image` |
| `goal_criterion_review.md` | `goal_criterion_review` |
| `keeper.antigravity.native_none.md`, `keeper.codex.native_read.md`, `keeper.official_client.resume.md` | 파일명과 동일한 키 (`primary`) |
| `keeper.fork.md`, `keeper.fork.channel.md`, `keeper.fork.panel.md` | 파일명과 동일한 키 (`primary`) |
| `keeper.memory.selection.md`, `keeper.memory.selection.candidate.md` | 파일명과 동일한 키 (`primary`) |
| `keeper.postcard.memory.md`, `keeper.postcard.subject.md`, `keeper.postcard.visit.md` | 파일명과 동일한 키 (`primary`) |
| `keeper.vision.extraction_query.md`, `keeper.vision.output.md`, `keeper.vision.request_header.md` | 파일명과 동일한 키 (`primary`) |
| `runtime_verification.challenge.md` | `runtime_verification.challenge` |
| `tool_failure.md`, `lane_cli_probe.md`, `eval.calibration.few_shot.md`, `judge.board_*.md`, `keeper.memory.selection.{criteria,request_context}.md`, `librarian.context_review.md`, `skill.applicability*.md` 외 보조 파일 | 없음 (`fragment`) |

슬롯은 기본이 조각이고, 운영자가 따로 손대는 것만 마커 끝에 `[primary: 설명]` 을 단다. 설명을 적지 않으면 그룹 파일의 설명을 쓰는데, 그러면 목록의 모든 행이 같은 문장을 말한다. 파일을 읽는 사람 기준으로 접었더니 한 파일 안에 운영자용 프롬프트와 조립용 조각이 같이 살게 됐고, 등급이 파일 단위면 그 둘을 구분할 수 없다.

파일 frontmatter의 `operator_surface`는 `primary` 또는 `fragment`다. 생략하면
본문은 `primary`로 등록된다. 모르는 값을 쓰면 본문은 목록에 계속 보이지만,
프롬프트 목록 API의 `authoring_issues`에 `invalid_operator_surface` 진단과
`field`, 원래 `value`, 실제 읽은 `source_file` 경로가 남는다. 본문이 없는 그룹도
슬롯 행에 같은 파일 진단을 싣는다. `operator_surface`는 적용된 목록 등급이고,
`authoring_issues`는 작성 오류이므로 override가 적용돼도 진단은 유지된다.
해당 파일을 고치고 다시 등록하면 진단이 사라진다.

서식도 config 에 남는다. 운영자가 바꿀 일이 드물 뿐 바꿀 수 있어야 한다. 다만 재정의 목록에서 문장과 서식이 같은 무게로 보이면 목록이 읽히지 않으므로, 표시 등급은 따로 다룬다 (#32890).
