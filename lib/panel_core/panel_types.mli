(** Observations from a patch's model calls and optional structured comparisons.
    The patch selects which answer or collection reaches the output. *)

(** {1 토큰 사용량} *)

(** 패널·심판 후보의 실행 시도 순서와 관측한 토큰 소계.
    [Not_invoked]는 모델 호출 전의 거절이며 호출 수에서 제외한다.
    [observed_attempts]는 두 수치를 모두 보고한 완료 시도 수다.
    소계는 하나도 관측하지 않은 축에서 [None]이다. 시도 기록 자체가 없으면 횟수도 [None]이다. *)
type attempt_usage =
  | Not_invoked
  | Unreported
  | Partial of { input : int option; output : int option }
  | Reported of { input : int; output : int }
[@@deriving yojson, show, eq]

type usage = private
  { input_tokens : int option
  ; output_tokens : int option
  ; observed_attempts : int option
  ; total_attempts : int option
  ; attempts : attempt_usage list
  }
[@@deriving yojson, show, eq]

val empty_usage : usage
val not_invoked : usage
val unreported_usage : usage
val reported_usage : input:int -> output:int -> usage
val partial_usage : input:int option -> output:int option -> usage
val add_usage : usage -> usage -> usage

(** {1 패널 결과} *)

(** 패널 한 명(한 모델)이 실패하는 방식. silent default 없이 명시된 닫힌 합
    (CLAUDE.md §Unknown→Permissive 회피). [Async_agent.all]이 per-agent 에러를
    격리하므로 한 패널 실패가 나머지를 죽이지 않는다. *)
type panel_failure =
  | Timeout  (** 구조적 타임아웃 (Masc_agent_core_bridge) *)
  | Bridge_error of string  (** MASC/AGENT_CORE bridge bootstrap or wrapper error *)
  | Provider_error of string  (** provider/transport 에러, 메시지 보존 *)
  | Invalid_structured_response of string
      (** provider returned non-empty output that violated the requested panel
          answer JSON schema. *)
  | Empty_response of string
      (** 모델이 빈 응답. detail에는 stop_reason/usage/content shape만 보존하고,
          reasoning/thinking 본문은 노출하지 않는다. *)
  | Invalid_max_output_tokens of int
      (** Runtime defense-in-depth: output token override must be positive. *)
  | Invalid_timeout_s of float
      (** Runtime defense-in-depth: a response deadline must be finite and
          positive. Config load already rejects these
          ({!Panel_policy.valid_timeout_s}), so reaching this means a direct
          [build_agent] caller supplied one — fail loudly instead of dropping
          the deadline. *)
  | Unknown_route of string
      (** 자리에 적힌 경로 이름이 lane 도 런타임도 아니다 ([Runtime.resolve_assignment]
          가 [`Missing]). payload 는 적힌 이름이다. 후보를 하나도 시도하지 않았다. *)
[@@deriving to_yojson, show, eq]

val panel_failure_of_yojson : Yojson.Safe.t -> (panel_failure, string) result
(** Accepts the ppx-style tagged-list encoding only. The bare string forms of
    [Timeout] / [Empty_response], and an [`Int] in the [Invalid_timeout_s]
    float slot, are rejected like any other unsupported shape. *)

(** 성공한 패널 한 명의 답. (variant inline record는 ppx_deriving_yojson 비호환이라
    named record로 분리한다.) *)
type panel_answer =
  { model : string
      (** Utility ID supplied to the model call. The route records the runtime. *)
  ; answer : string
  ; usage : usage
  }
[@@deriving yojson, show, eq]

(** 실패한 패널 한 명. *)
type panel_error =
  { failed_model : string  (** 패널 정체성 (panel_answer.model과 동일 의미). *)
  ; reason : panel_failure
  ; usage : usage  (** 소진된 시도들이 태운 토큰 합. Answered와 같은 합산. *)
  }
[@@deriving yojson, show, eq]

(** 패널 한 명의 결과 — 성공 또는 격리된 실패. *)
type panel_outcome =
  | Answered of panel_answer
  | Failed of panel_error
[@@deriving yojson, show, eq]

(** 성공한 답만 추출 (심판 입력 구성용). 입력 순서 보존. *)
val answered_of : panel_outcome list -> panel_answer list

(** A collection did not receive enough successful inputs. *)
type skip_reason =
  | No_panel_answers of { total : int }
  | Quorum_shortfall of
      { answered : int  (** 실제로 응답한 패널 수 *)
      ; required : int  (** The collecting utility's min_answered. *)
      }
      (** 응답은 있으나 런타임 quorum(min_answered) 미달 — N-of-M 정책.
          전멸([No_panel_answers])과 구분되는 사유다. *)
[@@deriving yojson, show, eq]

(** {1 심판 구조화 출력}

    심판의 JSON 답을 [Panel_judge_parse]가 읽어 만드는 닫힌 타입. *)

(** 패널 다수가 동의한 지점 — 높은 확신으로 취급. *)
type claim =
  { text : string
  ; supporting_models : string list
  }
[@@deriving yojson, show, eq]

(** 모델 간 불일치 — 입장(모델×stance)과 근거. *)
type contradiction =
  { topic : string
  ; positions : (string * string) list  (** (model, stance) *)
  ; evidence : string list
  }
[@@deriving yojson, show, eq]

(** 일부만 다룬 주제 — 누구는 다뤘으나 불완전. *)
type coverage_gap =
  { gap_topic : string
  ; addressed_by : string list
  ; missing : string option  (** 무엇이 빠졌는지. 미상이면 None. *)
  }
[@@deriving yojson, show, eq]

(** 한 모델만 낸 고유 통찰. *)
type insight =
  { insight_text : string
  ; from_model : string
  }
[@@deriving yojson, show, eq]

(** 심판이 권고하는 액션 (advisory — 키퍼가 평소대로 수행). *)
type recommendation =
  { action : string
  ; rationale : string
  }
[@@deriving yojson, show, eq]

(** 패널이 부족해 심의가 무효일 때 빠진 것. *)
type insufficiency = { missing_for_decision : string list }
[@@deriving yojson, show, eq]

(** 심판의 결정 — 닫힌 합. v1은 advisory(side-effect 없음). *)
type judge_decision =
  | Answer of string  (** resolved 텍스트 답 *)
  | Recommend of recommendation  (** 키퍼가 수행할 권고 *)
  | Insufficient of insufficiency  (** 심의 무효 *)
[@@deriving yojson, show, eq]

(** 심판의 구조화 종합 — 다섯 필드 + resolved + decision. *)
type judge_synthesis =
  { consensus : claim list
  ; contradictions : contradiction list
  ; partial_coverage : coverage_gap list
  ; unique_insights : insight list
  ; blind_spots : string list
  ; resolved_answer : string
  ; decision : judge_decision
  }
[@@deriving yojson, show, eq]

(** {1 심판 실행 관측}

    실제로 실행된 심판 노드의 *사후* record. *관측 데이터*(무엇이 실행됐나)이지
    *실행 추상*(어떻게 조립하나)이 아니다. *)

(** A comparison's identity is the patch utility ID, independent of route,
    position and whether the comparison is connected to the output. *)
type judge_role = Comparison of string
[@@deriving yojson, show, eq]

(** {1 Actual panel tool execution trace}

    Tool availability is configuration, not proof of use. These records are
    produced only from AGENT_CORE [ToolCalled]/[ToolCompleted] events emitted
    by an executing panel or judge agent. Payloads are bounded previews with
    exact original byte counts and an explicit truncation bit. *)

type tool_judge_actor =
  { role : judge_role
  ; identity : string
      (** Execution card identity, including the configured model where known. *)
  }
[@@deriving yojson, show, eq]

type tool_trace_actor =
  | Panel_actor of string
  | Judge_actor of tool_judge_actor
[@@deriving yojson, show, eq]

type tool_trace_preview =
  { text : string
  ; bytes : int
  ; truncated : bool
  }
[@@deriving yojson, show, eq]

type tool_trace_error_class =
  | Trace_transient
  | Trace_deterministic
  | Trace_unknown
[@@deriving yojson, show, eq]

type tool_trace_failure =
  { output : tool_trace_preview
  ; recoverable : bool
  ; error_class : tool_trace_error_class option
  }
[@@deriving yojson, show, eq]

type tool_trace_completion =
  | Tool_trace_succeeded of tool_trace_preview
  | Tool_trace_failed of tool_trace_failure
[@@deriving yojson, show, eq]

type tool_called_event =
  { actor : tool_trace_actor
  ; agent_name : string
  ; tool_use_id : string
  ; turn : int
  ; planned_index : int
  ; tool_name : string
  ; input : tool_trace_preview
  }
[@@deriving yojson, show, eq]

type tool_completed_event =
  { actor : tool_trace_actor
  ; agent_name : string
  ; tool_use_id : string
  ; turn : int
  ; planned_index : int
  ; tool_name : string
  ; completion : tool_trace_completion
  }
[@@deriving yojson, show, eq]

type tool_trace_event =
  | Tool_called of tool_called_event
  | Tool_completed of tool_completed_event
[@@deriving yojson, show, eq]

type tool_trace_gap_reason = Official_client_uninstrumented
[@@deriving yojson, show, eq]

type tool_trace_gap =
  { actor : tool_trace_actor
  ; reason : tool_trace_gap_reason
  }
[@@deriving yojson, show, eq]

type tool_trace =
  { observed_actors : tool_trace_actor list
      (** Actors backed by a private AGENT_CORE Tool-event subscriber. *)
  ; events : tool_trace_event list
  ; dropped_events : int
      (** EventBus overflow plus run-level ledger-cap drops. Non-zero means the
          ledger is partial. *)
  ; gaps : tool_trace_gap list
      (** Actors whose execution substrate cannot publish AGENT_CORE tool events. *)
  }
[@@deriving yojson, show, eq]

val max_tool_trace_events : int
val empty_tool_trace : tool_trace
val merge_tool_traces : tool_trace list -> tool_trace

(** 심판(judge) 한 명이 실패하는 방식. {!panel_failure}와 동형인 닫힌 합이되, 심판
    도메인에만 존재하는 사유([Empty_result]/[Build_error]/[Parse_error])
    를 추가로 담는다. [panel_failure]를 literal하게 공유하지 않는 이유: 판(panel) 전용인
    [Invalid_max_output_tokens]가 심판에서 dead variant가 되기 때문이다.

    근원에서 typed로 propagate한다: [Panel_judge.run] 계열이 {!Agent_core.Error}의
    [Timeout] variant를 match에서 잡아 [Timeout]으로, provider/transport 에러를
    [Provider_error]로 반환한다. 호출자는 [string]을 역분류하지 않고 exhaustive match로
    분류한다. *)
type judge_failure =
  | Timeout  (** 구조적 타임아웃 — Agent_core.Error.Api (Retry.Timeout _)에서 propagate *)
  | Provider_error of string  (** provider/transport 에러, to_string 보존 *)
  | Empty_response of string  (** 모델이 빈 응답 *)
  | Empty_result  (** Async_agent.all 이 빈 결과를 반환 *)
  | Build_error of string  (** Panel_agent_core.build_agent 실패 *)
  | Parse_error of string  (** Panel_judge_parse.of_string 파싱 실패 *)
  | Unknown_route of string
      (** 심판 자리의 경로 이름이 lane 도 런타임도 아니다. {!panel_failure} 의 같은
          갈래와 같은 뜻이다. *)
[@@deriving yojson, show, eq]

(** 로그와 증거 파일에 쓰는 사람-가독 문자열. *)
val judge_failure_text : judge_failure -> string

(** 정규화 태그(timeout/provider_error/...). *)
val judge_failure_tag : judge_failure -> string

(** 성공한 심판 노드 — 역할 + 종합 + 노드별 실측 usage. *)
type judge_node =
  { role : judge_role
  ; synthesis : judge_synthesis
  ; usage : usage
  }
[@@deriving yojson, show, eq]

(** 격리된 심판 실패 노드. 타임아웃은 [failure]의 [Timeout]이 말한다. *)
type judge_error_node =
  { failed_role : judge_role
  ; failure : judge_failure
  ; usage : usage
      (** 실패해도 태운 토큰 — 관측 record가 비용을 버리지 않는다(적대 리뷰 #22112 E). *)
  }
[@@deriving yojson, show, eq]

(** 심판 한 명의 실행 결과 — [panel_outcome] (Answered/Failed)와 동형. *)
type judge_outcome =
  | Synthesized of judge_node
  | Judge_failed of judge_error_node
[@@deriving yojson, show, eq]

(** {1 자리 경로}

    panel 한 명과 judge 하나는 각각 한 자리다. 자리에 적힌 값은 경로 이름이고
    ([Runtime.resolve_assignment] 로 푼다), 그 경로의 후보를 차례로 시도해 처음 쓸 수
    있는 답을 낸 후보에서 멈춘다. 이 기록은 그 과정의 사후 관측이다. 자리의 결과
    자체는 [panel_outcome] / [judge_outcome] 이 그대로 나르고, 이 기록은 누가 답했고
    누구를 거쳤는지만 더한다. *)

(** References to the model and comparison observations of this run. *)
type seat =
  | Panel_seat of string
  | Judge_seat of judge_role
[@@deriving yojson, show, eq]

(** 실패한 시도 한 번의 사유. 자리 종류마다 실패 어휘가 달라 둘로 나눈다. *)
type attempt_failure =
  | Panel_attempt_failed of panel_failure
  | Judge_attempt_failed of judge_failure
[@@deriving yojson, show, eq]

type seat_attempt =
  { attempt_runtime : string  (** 시도한 후보 런타임 id *)
  ; attempt_failure : attempt_failure
  }
[@@deriving yojson, show, eq]

type seat_route =
  { seat : seat
  ; route : string  (** 자리에 적힌 순서 이름 *)
  ; answered_by : string option
      (** 답을 낸 후보 런타임 id. 모든 후보가 실패했거나 경로를 못 풀었으면 [None]. *)
  ; failed_attempts : seat_attempt list
      (** 답 전에 실패한 시도, 시도한 순서대로. [answered_by = None] 이면 시도 전부다.
          경로를 못 풀었으면 빈 목록이다. *)
  }
[@@deriving yojson, show, eq]

val panel_total : panel_outcome list -> usage
val judge_total : judge_outcome list -> usage

(** The output is a reference to actual successful observations or the
    typed failure that prevented the connected output. A collection retains
    cable order. It never exports its optional question or a private error. *)
type blocked =
  | Failed_input of seat
  | Too_few_inputs of { collector : string; shortage : skip_reason }
[@@deriving yojson, show, eq]

type output =
  | Returned of seat
  | Collected of seat list
  | Blocked of blocked
[@@deriving yojson, show, eq]

type deliberation_evidence =
  { question : string
  ; panel : panel_outcome list
  ; output : output
  ; judges : judge_outcome list
  ; panel_usage : usage
  ; judge_usage : usage
  ; tool_trace : tool_trace
      (** An empty ledger — no events, drops, or gaps — proves that the
          instrumented actors made no tool calls. *)
  ; seat_routes : seat_route list
      (** Routes in graph order. A skipped call has no route. *)
  }
[@@deriving yojson, show, eq]

type public_answer =
  | Model_text of string
  | Compared of { resolved_answer : string; decision : judge_decision }

type public_output =
  | One of public_answer
  | Responses of (string * public_answer) list

type blocked_cause =
  | Call_failed of panel_failure
  | Comparison_failed of judge_failure
  | Collection_shortfall of skip_reason

type resolved_output = Available of public_output | Unavailable of blocked_cause

val validate_evidence : deliberation_evidence -> (unit, string) result
(** Verify usage against the calls and resolve any selected output. A blocked
    run still records the calls it made. *)

val resolve_output : deliberation_evidence -> (resolved_output, string) result
(** Look up the selected answers or the exact failed step. An ambiguous
    reference or an inconsistent result is a record error. A model failure
    is a valid observation whose private details must stay in the store. *)

(** 앞 심판의 종합을 meta 심판 프롬프트에 실을 lossless 텍스트로 렌더한다.
    [judge_synthesis]의 7필드 + 닫힌 합 [decision]을 모두 보존한다(resolved_answer 한 줄로
    collapse하지 않음 — CLAUDE.md 워크어라운드 #2 회피). 빈 리스트는 "(none)". 순수. *)
val render_prior_synthesis : judge_synthesis -> string
