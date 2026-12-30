(* Model graph observations and typed output selection. *)

type attempt_usage =
  | Not_invoked
  | Unreported
  | Partial of { input : int option; output : int option }
  | Reported of { input : int; output : int }
[@@deriving yojson, show, eq]

type usage =
  { input_tokens : int option
  ; output_tokens : int option
  ; observed_attempts : int option
  ; total_attempts : int option
  ; attempts : attempt_usage list
  }
[@@deriving yojson, show, eq]

let valid_count = function
  | Some n when n >= 0 -> Some n
  | None | Some _ -> None

let summarize attempts =
  (* An overflow disables that subtotal for the whole walk, including later
     attempts. No observations is also absent, never a measured zero. *)
  let add acc = function
    | None -> acc
    | Some n -> match acc with
      | Error () -> Error ()
      | Ok None -> Ok (Some n)
      | Ok (Some prior) ->
        if prior > max_int - n then Error () else Ok (Some (prior + n)) in
  let input, output, observed_attempts, total_attempts =
    List.fold_left (fun ((i,o,observed,total) as state) -> function
      | Not_invoked -> state
      | Unreported -> i, o, observed, total + 1
      | Partial {input;output} -> add i input, add o output, observed, total + 1
      | Reported {input;output} -> add i (Some input), add o (Some output), observed + 1, total + 1)
      (Ok None, Ok None, 0, 0) attempts in
  { input_tokens=Result.value input ~default:None; output_tokens=Result.value output ~default:None
  ; observed_attempts=Some observed_attempts; total_attempts=Some total_attempts; attempts }

let unavailable_usage =
  { input_tokens=None; output_tokens=None; observed_attempts=None; total_attempts=None; attempts=[] }
let empty_usage = summarize []
let not_invoked = summarize [Not_invoked]
let unreported_usage = summarize [Unreported]

let partial_usage ~input ~output =
  match valid_count input, valid_count output with
  | None, None -> unreported_usage
  | input, output -> summarize [Partial { input; output }]

let reported_usage ~input ~output =
  if input < 0 || output < 0 then partial_usage ~input:(Some input) ~output:(Some output)
  else summarize [Reported {input;output}]

let sum_usage rows =
  if List.exists (fun row -> Option.is_none row.total_attempts) rows then unavailable_usage
  else summarize (List.concat_map (fun row -> row.attempts) rows)

let add_usage a b = sum_usage [a;b]

let usage_of_yojson json =
  Result.bind (usage_of_yojson json) (fun saved ->
    let valid = function
      | Not_invoked | Unreported -> true
      | Partial {input;output} ->
        (Option.is_some input || Option.is_some output)
        && valid_count input = input && valid_count output = output
      | Reported {input;output} -> input >= 0 && output >= 0 in
    if equal_usage saved unavailable_usage
       || (List.for_all valid saved.attempts && equal_usage saved (summarize saved.attempts))
    then Ok saved
    else Error "panel usage differs from its recorded attempts")

type panel_failure =
  | Timeout
  | Bridge_error of string
  | Provider_error of string
  | Invalid_structured_response of string
  | Empty_response of string
  | Invalid_max_output_tokens of int
  | Invalid_timeout_s of float
  | Unknown_route of string
[@@deriving to_yojson, show, eq]

let panel_failure_of_yojson = function
  | `List [ `String "Timeout" ] -> Ok Timeout
  | `List [ `String "Bridge_error"; `String detail ] -> Ok (Bridge_error detail)
  | `List [ `String "Provider_error"; `String detail ] -> Ok (Provider_error detail)
  | `List [ `String "Invalid_structured_response"; `String detail ] ->
    Ok (Invalid_structured_response detail)
  | `List [ `String "Empty_response"; `String detail ] -> Ok (Empty_response detail)
  | `List [ `String "Invalid_max_output_tokens"; `Int value ] ->
    Ok (Invalid_max_output_tokens value)
  | `List [ `String "Invalid_timeout_s"; `Float value ] -> Ok (Invalid_timeout_s value)
  | `List [ `String "Unknown_route"; `String route ] -> Ok (Unknown_route route)
  | json ->
    Error
      (Printf.sprintf
         "Panel_types.panel_failure_of_yojson: unsupported shape %s"
         (Yojson.Safe.to_string json))

type panel_answer =
  { model : string
  ; answer : string
  ; usage : usage
  }
[@@deriving yojson, show, eq]

type panel_error =
  { failed_model : string
  ; reason : panel_failure
  ; usage : usage
  }
[@@deriving yojson, show, eq]

type panel_outcome =
  | Answered of panel_answer
  | Failed of panel_error
[@@deriving yojson, show, eq]

let answered_of outcomes =
  List.filter_map
    (function Answered a -> Some a | Failed _ -> None)
    outcomes

type skip_reason =
  | No_panel_answers of { total : int }
  | Quorum_shortfall of
      { answered : int
      ; required : int
      }
[@@deriving yojson, show, eq]

type claim =
  { text : string
  ; supporting_models : string list
  }
[@@deriving yojson, show, eq]

type contradiction =
  { topic : string
  ; positions : (string * string) list
  ; evidence : string list
  }
[@@deriving yojson, show, eq]

type coverage_gap =
  { gap_topic : string
  ; addressed_by : string list
  ; missing : string option  (** 무엇이 빠졌는지. 미상이면 None (""로 압축하지 않음). *)
  }
[@@deriving yojson, show, eq]

type insight =
  { insight_text : string
  ; from_model : string
  }
[@@deriving yojson, show, eq]

type recommendation =
  { action : string
  ; rationale : string
  }
[@@deriving yojson, show, eq]

type insufficiency = { missing_for_decision : string list }
[@@deriving yojson, show, eq]

type judge_decision =
  | Answer of string
  | Recommend of recommendation
  | Insufficient of insufficiency
[@@deriving yojson, show, eq]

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

type judge_role = Comparison of string
[@@deriving yojson, show, eq]

type tool_judge_actor =
  { role : judge_role
  ; identity : string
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
  ; events : tool_trace_event list
  ; dropped_events : int
  ; gaps : tool_trace_gap list
  }
[@@deriving yojson, show, eq]

let max_tool_trace_events = 256

let empty_tool_trace =
  { observed_actors = []; events = []; dropped_events = 0; gaps = [] }

let merge_tool_traces traces =
  let all_events = List.concat_map (fun trace -> trace.events) traces in
  let rec take remaining acc = function
    | _ when remaining <= 0 -> List.rev acc
    | [] -> List.rev acc
    | event :: rest -> take (remaining - 1) (event :: acc) rest
  in
  let events = take max_tool_trace_events [] all_events in
  let ledger_drops = List.length all_events - List.length events in
  { observed_actors = List.concat_map (fun trace -> trace.observed_actors) traces
  ; events
  ; dropped_events =
      ledger_drops
      + List.fold_left (fun total trace -> total + trace.dropped_events) 0 traces
  ; gaps = List.concat_map (fun trace -> trace.gaps) traces
  }
;;

type judge_node =
  { role : judge_role
  ; synthesis : judge_synthesis
  ; usage : usage
  }
[@@deriving yojson, show, eq]

(* 심판(judge) 실패의 닫힌 합. {!panel_failure}와 동형이되 심판 도메인 전용 사유
   ([Empty_result]/[Build_error]/[Parse_error])를 추가한다.
   [Panel_judge] 계열이 {!Agent_core.Error}의 [Timeout] variant를 match에서 잡아 typed로
   반환하므로, 호출자는 string substring 분류 없이 exhaustive match로 분류한다
   (CLAUDE.md §string-classifier 안티패턴 회피). [panel_failure]를 공유하지 않는 이유는
   mli 주석 참조. *)
type judge_failure =
  | Timeout
  | Provider_error of string
  | Empty_response of string
  | Empty_result
  | Build_error of string
  | Parse_error of string
  | Unknown_route of string
[@@deriving yojson, show, eq]

let judge_failure_text = function
  | Timeout -> "timeout"
  | Provider_error detail -> detail
  | Empty_response detail -> detail
  | Empty_result -> "judge: empty result"
  | Build_error detail -> detail
  | Parse_error detail -> detail
  | Unknown_route route -> Printf.sprintf "the judge is on %S, and no order has that name" route

let judge_failure_tag = function
  | Timeout -> "timeout"
  | Provider_error _ -> "provider_error"
  | Empty_response _ -> "empty_response"
  | Empty_result -> "empty_result"
  | Build_error _ -> "build_error"
  | Parse_error _ -> "parse_error"
  | Unknown_route _ -> "unknown_route"

type judge_error_node =
  { failed_role : judge_role
  ; failure : judge_failure
  ; usage : usage
      (** 실패해도 태운 토큰 — 관측 record가 비용을 버리지 않는다(적대 리뷰 #22112 E).
          패널 실패와 마찬가지로 보고된 사용량을 보존한다. *)
  }
[@@deriving yojson, show, eq]

(* 심판 한 명의 실행 결과 — 성공 또는 격리된 실패. [panel_outcome] (Answered/Failed)와
   구조 동형이다. *)
type judge_outcome =
  | Synthesized of judge_node  (** panel [Answered] 대칭. *)
  | Judge_failed of judge_error_node  (** panel [Failed] 대칭. *)
[@@deriving yojson, show, eq]

type seat =
  | Panel_seat of string
  | Judge_seat of judge_role
[@@deriving yojson, show, eq]

type attempt_failure =
  | Panel_attempt_failed of panel_failure
  | Judge_attempt_failed of judge_failure
[@@deriving yojson, show, eq]

type seat_attempt =
  { attempt_runtime : string
  ; attempt_failure : attempt_failure
  }
[@@deriving yojson, show, eq]

type seat_route =
  { seat : seat
  ; route : string
  ; answered_by : string option
  ; failed_attempts : seat_attempt list
  }
[@@deriving yojson, show, eq]

let panel_total rows =
  sum_usage (List.map (function Answered row -> row.usage | Failed row -> row.usage) rows)

let judge_total rows =
  sum_usage (List.map (function Synthesized row -> row.usage | Judge_failed row -> row.usage) rows)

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
  ; seat_routes : seat_route list
  }
[@@deriving yojson, show, eq]

let seat_id = function
  | Panel_seat id | Judge_seat (Comparison id) -> id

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

module Observations = Map.Make (String)
module Names = Set.Make (String)

let resolve_output evidence =
  let open Result.Syntax in
  let* () =
    if equal_usage evidence.panel_usage (panel_total evidence.panel)
       && equal_usage evidence.judge_usage (judge_total evidence.judges)
    then Ok () else Error "panel totals differ from their seat observations" in
  let model = function
    | Answered a -> Panel_seat a.model, Ok (Model_text a.answer)
    | Failed e -> Panel_seat e.failed_model, Error (Call_failed e.reason)
  in
  let comparison = function
    | Synthesized {role; synthesis; usage = _} ->
        Judge_seat role, Ok (Compared {
            resolved_answer = synthesis.resolved_answer; decision = synthesis.decision })
    | Judge_failed {failed_role; failure; _} -> Judge_seat failed_role, Error (Comparison_failed failure)
  in
  let present = function
    | Compared {decision = Insufficient _; _} -> true
    | Model_text text | Compared {resolved_answer = text; decision = (Recommend _ | Answer _)} ->
        String.trim text <> ""
  in
  let add view acc item =
    let* known = acc in
    let seat, answer = view item in
    let id = seat_id seat in
    if String.trim id = "" || Observations.mem id known then
      Error ("missing or duplicate model step id " ^ id)
    else if not (Result.fold ~ok:present ~error:(Fun.const true) answer) then
      Error ("empty model step result " ^ id)
    else Ok (Observations.add id (seat, answer) known)
  in
  let models = List.fold_left (add model) (Ok Observations.empty) evidence.panel in
  let* known = List.fold_left (add comparison) models evidence.judges in
  let select source =
    let id = seat_id source in
    match Observations.find_opt id known with
    | Some (seat, Ok answer) when equal_seat source seat -> Ok answer
    | None | Some _ -> Error ("unconfirmed output of model step " ^ id)
  in
  let rec collect seen acc = function
    | [] -> Ok (Responses (List.rev acc))
    | source :: rest ->
        let id = seat_id source in
        if Names.mem id seen then Error ("repeated output of model step " ^ id)
        else
          let* answer = select source in
          collect (Names.add id seen) ((id, answer) :: acc) rest
  in
  match evidence.output with
  | Blocked (Failed_input source) ->
      let id = seat_id source in
      (match Observations.find_opt id known with
       | Some (seat, Error cause) when equal_seat source seat -> Ok (Unavailable cause)
       | None | Some _ -> Error ("unconfirmed failure of model step " ^ id))
  | Blocked (Too_few_inputs {collector; shortage}) ->
      let possible = match shortage with
        | No_panel_answers {total} -> total > 0
        | Quorum_shortfall {answered; required} -> answered > 0 && answered < required in
      if String.trim collector = "" || Observations.mem collector known || not possible then
        Error "invalid collection shortfall"
      else Ok (Unavailable (Collection_shortfall shortage))
  | Returned source -> let+ answer = select source in Available (One answer)
  | Collected [] -> Error "the output collection has no answers"
  | Collected refs -> let+ batch = collect Names.empty [] refs in Available batch

let validate_evidence evidence = Result.map (fun _ -> ()) (resolve_output evidence)

let deliberation_evidence_of_yojson json =
  let open Result.Syntax in
  let* evidence = deliberation_evidence_of_yojson json in
  let+ () = validate_evidence evidence in
  evidence

(* 앞 심판의 종합을 meta 심판 프롬프트에 실어 보낼 lossless 텍스트 렌더. judge_synthesis의
   7필드 + 닫힌 합 decision을 모두 보존한다(CLAUDE.md 워크어라운드 #2 "두 개념을 한 string
   채널에 압축" 회피 — resolved_answer 한 줄로 collapse하지 않는다). 빈 리스트는 "(none)"으로
   렌더해 구조를 항상 노출(테스트 가능). decision은 닫힌 합 exhaustive match라 새 변형 추가 시
   컴파일 에러로 갱신을 강제한다. 순수 — 테스트 가능. *)
let render_prior_synthesis (s : judge_synthesis) : string =
  let bullets to_line = function
    | [] -> "(none)"
    | xs -> String.concat "\n" (List.map (fun x -> "- " ^ to_line x) xs)
  in
  let consensus =
    bullets
      (fun (c : claim) ->
        Printf.sprintf "%s (supported by: %s)" c.text
          (String.concat ", " c.supporting_models))
      s.consensus
  in
  let contradictions =
    bullets
      (fun (c : contradiction) ->
        let positions =
          c.positions
          |> List.map (fun (model, stance) ->
                 Printf.sprintf "%s says \"%s\"" model stance)
          |> String.concat "; "
        in
        Printf.sprintf "%s: %s [evidence: %s]" c.topic positions
          (String.concat "; " c.evidence))
      s.contradictions
  in
  let partial_coverage =
    bullets
      (fun (g : coverage_gap) ->
        Printf.sprintf "%s (addressed by: %s; missing: %s)" g.gap_topic
          (String.concat ", " g.addressed_by)
          (match g.missing with Some m -> m | None -> "unspecified"))
      s.partial_coverage
  in
  let unique_insights =
    bullets
      (fun (i : insight) ->
        Printf.sprintf "%s (from: %s)" i.insight_text i.from_model)
      s.unique_insights
  in
  let blind_spots = bullets (fun (b : string) -> b) s.blind_spots in
  let decision =
    match s.decision with
    | Answer text -> Printf.sprintf "Answer: %s" text
    | Recommend r -> Printf.sprintf "Recommend action \"%s\" — %s" r.action r.rationale
    | Insufficient i ->
      Printf.sprintf "Insufficient — missing: %s"
        (String.concat "; " i.missing_for_decision)
  in
  Printf.sprintf
    {|CONSENSUS:
%s
CONTRADICTIONS:
%s
PARTIAL COVERAGE:
%s
UNIQUE INSIGHTS:
%s
BLIND SPOTS:
%s
RESOLVED ANSWER:
%s
DECISION: %s|}
    consensus contradictions partial_coverage unique_insights blind_spots
    s.resolved_answer decision
