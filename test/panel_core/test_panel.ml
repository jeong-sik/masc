open Panel_types

module Graph = Panel_seat_graph

let graph_model : Graph.model =
  { order = "same-order"; instructions = "Answer"; web_tools = true;
    max_output_tokens = Some 1024; timeout_s = Some 4.5 }

let part id kind inputs = { Graph.id; kind; inputs }
let request = part "request" Graph.Input []
let output source = part "result" Graph.Output [source]
let call id source = part id (Graph.Model graph_model) [source]
let collect id n inputs = part id (Graph.Collect n) inputs
let compare_call id source = part id (Graph.Compare graph_model) [source]

let compiled = function
  | Ok plan -> plan
  | Error why -> Alcotest.fail (Graph.error_to_string why)

let check_graph_error expected steps =
  let pp fmt why = Format.pp_print_string fmt (Graph.error_to_string why) in
  match Graph.compile steps with
  | Ok _ -> Alcotest.failf "expected %a" pp expected
  | Error actual -> Alcotest.check (Alcotest.testable pp ( = )) "graph error" expected actual

let wave_ids (plan : Graph.plan) =
  List.map (List.map (fun (step : Graph.step) -> step.id)) plan.waves

let test_graph_direct_outputs () =
  let a = call "a" "request" in
  let gather = collect "all" 1 ["a"] in
  let check source steps expected =
    let plan = compiled (Graph.compile (output source :: request :: steps)) in
    Alcotest.(check string) "output utility id" "result" plan.output_id;
    Alcotest.(check (list (list string))) "steps run in dependency order"
      (List.map (fun id -> [id]) expected) (wave_ids plan)
  in
  check "a" [a] ["request"; "a"; "result"];
  check "all" [gather; a] ["request"; "a"; "all"; "result"];
  check "pick" [compare_call "pick" "all"; a; gather]
    ["request"; "a"; "all"; "pick"; "result"];
  check "rewrite" [call "rewrite" "all"; gather; a]
    ["request"; "a"; "all"; "rewrite"; "result"]

let test_graph_composition () =
  let plans =
    [ output "decision"; request; call "b" "request"; call "a" "request";
      call "edited" "a"; collect "first" 2 ["edited"; "request"; "b"];
      compare_call "peer" "first"; call "followup" "peer";
      collect "second" 2 ["followup"; "peer"]; compare_call "decision" "second" ] in
  let plan = compiled (Graph.compile plans) in
  Alcotest.(check (list (list string))) "parallel calls keep their utility ids and declaration order"
    [ ["request"]; ["b"; "a"]; ["edited"]; ["first"]; ["peer"]; ["followup"];
      ["second"]; ["decision"]; ["result"] ] (wave_ids plan);
  let inputs id =
    List.concat plan.waves
    |> List.find_map (fun (step : Graph.step) ->
        if String.equal id step.id then Some step.inputs else None)
  in
  Alcotest.(check (option (list string))) "direct sources keep cable order"
    (Some ["edited"; "request"; "b"]) (inputs "first");
  Alcotest.(check (option (list string))) "no implicit original request"
    (Some ["followup"; "peer"]) (inputs "second")

let test_graph_disconnected () =
  let steps =
    [ part "in" Graph.Input []; part "live" (Graph.Model (Some graph_model)) ["in"];
      part "draft" (Graph.Model None) ["in"]; part "later" (Graph.Collect 2) ["draft"];
      output "live" ] in
  let resolve ~id = function
    | Some model -> Ok model
    | None -> Error (Graph.Invalid_declaration id)
  in
  let plan = compiled (Graph.compile_with ~resolve steps) in
  Alcotest.(check (list (list string))) "an unresolved order and a short quorum off the path are inert"
    [["in"]; ["live"]; ["result"]] (wave_ids plan);
  let active = [request; call "a" "request"; output "a"] in
  check_graph_error (Graph.Cycle "loop")
    (active @ [call "loop" "loop"]);
  check_graph_error (Graph.Unknown_input { source = "missing"; target = "draft" })
    (active @ [call "draft" "missing"])

let test_graph_quorum () =
  let a = call "a" "request" in
  let b = call "b" "request" in
  let graph n = [request; a; b; collect "all" n ["a"; "request"]; output "all"] in
  check_graph_error (Graph.Insufficient_answers { id = "all"; required = 2; available = 1 })
    (graph 2);
  Alcotest.(check bool) "zero quorum" true (Result.is_error (Graph.compile (graph 0)));
  check_graph_error (Graph.Insufficient_answers { id = "last"; required = 2; available = 1 })
    [request; a; b; collect "all" 2 ["a"; "b"]; compare_call "review" "all";
     collect "last" 2 ["review"]; output "last"];
  check_graph_error (Graph.Missing_input "b")
    [request; a; part "b" (Graph.Model graph_model) [];
     collect "all" 1 ["a"; "b"]; output "all"]

let test_graph_endpoints () =
  let a = call "a" "request" in
  let live = [request; a; output "a"] in
  check_graph_error (Graph.Input_count 0) [a; output "a"];
  check_graph_error (Graph.Input_count 2) (part "extra" Graph.Input [] :: live);
  check_graph_error (Graph.Output_count 0) [request; a];
  check_graph_error (Graph.Output_count 2) (part "extra" Graph.Output ["a"] :: live);
  check_graph_error (Graph.Missing_input "result") [request; a; part "result" Graph.Output []];
  check_graph_error (Graph.Duplicate_step "a") (a :: live);
  check_graph_error (Graph.Cycle "a") [request; call "a" "b"; call "b" "a"; output "a"];
  check_graph_error (Graph.Duplicate_cable { source = "a"; target = "all" })
    [request; a; collect "all" 2 ["a"; "a"]; output "all"];
  check_graph_error (Graph.Multiple_inputs "result")
    [request; a; call "b" "request"; part "result" Graph.Output ["a"; "b"]];
  check_graph_error (Graph.Multiple_inputs "b")
    [request; a; part "b" (Graph.Model graph_model) ["a"; "request"]; output "b"]

let test_graph_connections () =
  let reject source target steps =
    check_graph_error (Graph.Invalid_cable { source; target }) steps in
  let a = call "a" "request" in
  reject "request" "result" [request; output "request"];
  reject "a" "review" [request; a; compare_call "review" "a"; output "review"];
  reject "all" "again"
    [request; a; collect "all" 1 ["a"]; collect "again" 1 ["all"]; output "again"];
  reject "a" "request" [part "request" Graph.Input ["a"]; a; output "a"];
  reject "result" "a" [request; call "a" "result"; output "a"]

let test_graph_model_limits () =
  let reject label settings =
    let invalid kind source prefix =
      let steps = request :: prefix @ [part "bad" kind [source]; output "bad"] in
      Result.is_error (Graph.compile steps) in
    Alcotest.(check bool) (label ^ " on a model") true
      (invalid (Graph.Model settings) "request" []);
    Alcotest.(check bool) (label ^ " on a comparison") true
      (invalid (Graph.Compare settings) "all" [call "a" "request"; collect "all" 1 ["a"]])
  in
  reject "empty order" { graph_model with order = " " };
  reject "empty prompt" { graph_model with instructions = "" };
  reject "zero tokens" { graph_model with max_output_tokens = Some 0 };
  List.iter (fun s -> reject "invalid deadline" { graph_model with timeout_s = Some s })
    [0.; -0.2; Float.infinity; Float.nan]

let jdecision = Alcotest.testable pp_judge_decision equal_judge_decision

let valid_judge_json =
  {|{
    "consensus": [ { "text": "X is true", "supporting_models": ["a","b"] } ],
    "contradictions": [ { "topic": "Y", "positions": [ {"model":"a","stance":"yes"}, {"model":"b","stance":"no"} ], "evidence": ["e1"] } ],
    "partial_coverage": [ { "topic": "Z", "addressed_by": ["a"], "missing": "depth" } ],
    "unique_insights": [ { "text": "novel", "model": "b" } ],
    "blind_spots": [ "edge case" ],
    "resolved_answer": "the answer",
    "decision": { "kind": "answer", "answer": "the answer" }
  }|}

let test_judge_valid () =
  match Panel_judge_parse.of_string valid_judge_json with
  | Ok js ->
    Alcotest.(check string) "resolved" "the answer" js.resolved_answer;
    Alcotest.(check int) "consensus" 1 (List.length js.consensus);
    Alcotest.(check int) "contradictions" 1 (List.length js.contradictions);
    Alcotest.(check int) "positions" 2
      (List.length (List.hd js.contradictions).positions);
    Alcotest.(check int) "blind_spots" 1 (List.length js.blind_spots);
    Alcotest.check jdecision "decision" (Answer "the answer") js.decision
  | Error e -> Alcotest.failf "expected Ok, got %s" e

let test_judge_recommend () =
  let s =
    {|{ "resolved_answer": "r", "decision": { "kind": "recommend", "action": "claim task 5", "rationale": "best fit" } }|}
  in
  match Panel_judge_parse.of_string s with
  | Ok js ->
    Alcotest.check jdecision "recommend"
      (Recommend { action = "claim task 5"; rationale = "best fit" }) js.decision
  | Error e -> Alcotest.failf "expected Ok, got %s" e

let test_judge_insufficient () =
  let s =
    {|{ "resolved_answer": "", "decision": { "kind": "insufficient", "missing": ["data","time"] } }|}
  in
  match Panel_judge_parse.of_string s with
  | Ok js ->
    Alcotest.check jdecision "insufficient"
      (Insufficient { missing_for_decision = [ "data"; "time" ] }) js.decision
  | Error _ -> Alcotest.fail "expected Ok"

let test_judge_rejects_blank_conclusions () =
  List.iter
    (fun blank ->
      let answer text = `Assoc [ "kind", `String "answer"; "answer", `String text ] in
      let recommend action rationale =
        `Assoc [ "kind", `String "recommend"; "action", `String action
               ; "rationale", `String rationale ] in
      List.iter
        (fun (resolved, decision, field) ->
          let json = `Assoc [ "resolved_answer", `String resolved; "decision", decision ] in
          match Panel_judge_parse.of_string (Yojson.Safe.to_string json) with
          | Error detail -> Alcotest.(check string) "blank field is diagnosed"
              ("judge." ^ field ^ ": expected nonblank string") detail
          | Ok _ -> Alcotest.fail (field ^ " accepted a blank conclusion"))
        [ blank, answer "supported", "resolved_answer"
        ; "supported", answer blank, "decision.answer"
        ; blank, recommend "act" "evidence", "resolved_answer"
        ; "supported", recommend blank "evidence", "decision.action"
        ; "supported", recommend "act" blank, "decision.rationale"
        ])
    [ ""; " \t\n\r\012"; "\u{00a0}"; "\u{0085}"; "\u{3000}"
    ; "\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200a}\u{2028}\u{2029}\u{202f}\u{205f}"
    ];
  let answer = "\u{00a0}근거를 보존합니다. Evidence.\u{3000}\n" in
  let json = `Assoc [ "resolved_answer", `String answer
    ; "decision", `Assoc [ "kind", `String "answer"; "answer", `String answer ] ] in
  match Panel_judge_parse.of_string (Yojson.Safe.to_string json) with
  | Ok synthesis -> Alcotest.(check string) "meaningful content is preserved"
      answer synthesis.resolved_answer
  | Error detail -> Alcotest.fail detail

let test_judge_unknown_kind () =
  match
    Panel_judge_parse.of_string
      {|{ "resolved_answer": "r", "decision": { "kind": "frobnicate" } }|}
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected Error on unknown decision kind"

let test_judge_missing_resolved () =
  match
    Panel_judge_parse.of_string {|{ "decision": { "kind": "answer", "answer": "a" } }|}
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected Error on missing resolved_answer"

let test_judge_missing_decision () =
  match Panel_judge_parse.of_string {|{ "resolved_answer": "r" }|} with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected Error on missing decision"

let test_judge_code_fence () =
  let s =
    "```json\n{ \"resolved_answer\": \"r\", \"decision\": { \"kind\": \"answer\", \"answer\": \"a\" } }\n```"
  in
  match Panel_judge_parse.of_string s with
  | Ok js -> Alcotest.(check string) "fenced resolved" "r" js.resolved_answer
  | Error e -> Alcotest.failf "expected Ok, got %s" e

let test_judge_decision_schema_branches () =
  let open Yojson.Safe.Util in
  let branches =
    Panel_judge_parse.output_schema
    |> member "oneOf"
    |> to_list
    |> List.map (fun branch -> branch |> member "properties" |> member "decision")
  in
  let actual =
    List.map
      (fun branch ->
        let kind =
          branch |> member "properties" |> member "kind" |> member "enum"
          |> to_list |> List.hd |> to_string
        in
        let required =
          branch |> member "required" |> to_list |> List.map to_string
        in
        kind, required)
      branches
  in
  Alcotest.(check (list (pair string (list string))))
    "decision schema requires exactly the fields its decoder reads"
    [ "answer", [ "kind"; "answer" ]
    ; "recommend", [ "kind"; "action"; "rationale" ]
    ; "insufficient", [ "kind" ]
    ]
    actual

let test_judge_rejects_null_optional_and_unknown_field () =
  let required =
    [ "resolved_answer", `String "r"
    ; "decision", `Assoc [ "kind", `String "answer"; "answer", `String "a" ]
    ]
  in
  let cases =
    [ ( "null optional field"
      , `Assoc
          (("partial_coverage",
            `List
              [ `Assoc [ "topic", `String "t"; "missing", `Null ] ])
           :: required)
      , "judge.partial_coverage[0].missing: expected string" )
    ; ( "unknown field"
      , `Assoc (("confidence", `Float 0.8) :: required)
      , "judge.confidence: unknown field" )
    ]
  in
  List.iter
    (fun (label, json, expected) ->
      match Panel_judge_parse.of_string (Yojson.Safe.to_string json) with
      | Error detail -> Alcotest.(check string) label expected detail
      | Ok _ -> Alcotest.fail (label ^ " was accepted"))
    cases

let test_judge_rejects_lossy_collections () =
  let required =
    [ "resolved_answer", `String "r"
    ; "decision", `Assoc [ "kind", `String "answer"; "answer", `String "a" ]
    ]
  in
  let claim text = `Assoc [ "text", `String text ] in
  let position model stance =
    `Assoc [ "model", `String model; "stance", `String stance ]
  in
  let cases =
    [ ( "consensus item"
      , "consensus"
      , `List [ claim "kept"; `Assoc [ "supporting_models", `List [] ] ] )
    ; ( "contradiction item"
      , "contradictions"
      , `List [ `Assoc [ "positions", `List [] ] ] )
    ; ( "nested position"
      , "contradictions"
      , `List
          [ `Assoc
              [ "topic", `String "t"
              ; "positions",
                  `List
                    [ position "a" "yes"
                    ; `Assoc [ "model", `String "b" ]
                    ]
              ]
          ] )
    ; ( "coverage item"
      , "partial_coverage"
      , `List [ `Assoc [ "addressed_by", `List [] ] ] )
    ; ( "insight item"
      , "unique_insights"
      , `List [ `Assoc [ "text", `String "novel" ] ] )
    ; ( "blind spot"
      , "blind_spots"
      , `List [ `String "kept"; `Int 7 ] )
    ; ( "supporting model"
      , "consensus"
      , `List
          [ `Assoc
              [ "text", `String "point"
              ; "supporting_models", `List [ `String "a"; `Int 7 ]
              ]
          ] )
    ; ( "wrong collection type"
      , "consensus"
      , `String "not an array" )
    ]
  in
  let accepted =
    List.fold_left
      (fun accepted (label, field, value) ->
        let json = `Assoc ((field, value) :: required) |> Yojson.Safe.to_string in
        match Panel_judge_parse.of_string json with
        | Error detail ->
          Alcotest.(check bool)
            (label ^ " names the malformed field") true
            (String.starts_with ~prefix:("judge." ^ field) detail);
          accepted
        | Ok _ -> label :: accepted)
      [] cases
    |> List.rev
  in
  if accepted <> [] then
    Alcotest.failf "accepted %d/%d malformed collections without error: %s"
      (List.length accepted) (List.length cases) (String.concat ", " accepted)

(* ---- render_prior_synthesis (meta 프롬프트 입력) ----------------------- *)

let str_contains ~needle haystack =
  let nl = String.length needle and hl = String.length haystack in
  if nl = 0 then true
  else begin
    let rec scan i =
      if i + nl > hl then false
      else if String.equal (String.sub haystack i nl) needle then true
      else scan (i + 1)
    in
    scan 0
  end

let full_synthesis decision : judge_synthesis =
  { consensus = [ { text = "C-TEXT"; supporting_models = [ "m1"; "m2" ] } ]
  ; contradictions =
      [ { topic = "TOPIC-X"
        ; positions = [ ("m1", "yes"); ("m2", "no") ]
        ; evidence = [ "EV-1" ]
        }
      ]
  ; partial_coverage =
      [ { gap_topic = "GAP-Y"; addressed_by = [ "m1" ]; missing = Some "MISS-Z" } ]
  ; unique_insights = [ { insight_text = "INSIGHT-W"; from_model = "m3" } ]
  ; blind_spots = [ "BLIND-V" ]
  ; resolved_answer = "RESOLVED-U"
  ; decision
  }

let check_contains label needle hay =
  Alcotest.(check bool) (Printf.sprintf "contains %s" label) true
    (str_contains ~needle hay)

(* lossless: 7필드 전부 렌더 문자열에 살아남는다 (resolved_answer로 collapse하지 않음 —
   B2/워크어라운드#2 회피의 회귀 가드). *)
let test_render_lossless_fields () =
  let r = render_prior_synthesis (full_synthesis (Answer "ANS-T")) in
  check_contains "consensus text" "C-TEXT" r;
  check_contains "supporting model" "m2" r;
  check_contains "contradiction topic" "TOPIC-X" r;
  check_contains "contradiction stance" "no" r;
  check_contains "evidence" "EV-1" r;
  check_contains "coverage gap" "GAP-Y" r;
  check_contains "coverage missing" "MISS-Z" r;
  check_contains "insight" "INSIGHT-W" r;
  check_contains "insight model" "m3" r;
  check_contains "blind spot" "BLIND-V" r;
  check_contains "resolved answer" "RESOLVED-U" r

(* decision 닫힌 합 3변형이 서로 구분되게 렌더된다 (exhaustive match, catch-all 없음). *)
let test_render_decision_answer () =
  let r = render_prior_synthesis (full_synthesis (Answer "ANS-T")) in
  check_contains "answer decision" "Answer: ANS-T" r

let test_render_decision_recommend () =
  let r =
    render_prior_synthesis
      (full_synthesis (Recommend { action = "ACT-R"; rationale = "WHY-R" }))
  in
  check_contains "recommend action" "ACT-R" r;
  check_contains "recommend rationale" "WHY-R" r

let test_render_decision_insufficient () =
  let r =
    render_prior_synthesis
      (full_synthesis (Insufficient { missing_for_decision = [ "NEED-A"; "NEED-B" ] }))
  in
  check_contains "insufficient label" "Insufficient" r;
  check_contains "insufficient missing a" "NEED-A" r;
  check_contains "insufficient missing b" "NEED-B" r

(* 빈 리스트는 "(none)"으로 렌더 — 섹션 구조가 항상 노출되어 테스트/모델이 의존 가능. *)
let test_render_empty_lists () =
  let empty : judge_synthesis =
    { consensus = []
    ; contradictions = []
    ; partial_coverage = []
    ; unique_insights = []
    ; blind_spots = []
    ; resolved_answer = ""
    ; decision = Answer ""
    }
  in
  let r = render_prior_synthesis empty in
  check_contains "consensus header" "CONSENSUS:" r;
  check_contains "blind spots header" "BLIND SPOTS:" r;
  check_contains "none placeholder" "(none)" r

(* --- judge_outcome 관측 record yojson round-trip ---
   판 노드 관측이 직렬화/역직렬화 무손실인지(board judges:[] emit + 디스크/SSE 호환).
   First는 panelist_id를, decision 닫힌 합 3변형을, 성공/실패 노드를 모두 핀한다. *)
let test_judge_outcome_roundtrip () =
  let synth d : judge_synthesis =
    { consensus = [ { text = "c"; supporting_models = [ "m" ] } ]
    ; contradictions = []
    ; partial_coverage = []
    ; unique_insights = []
    ; blind_spots = [ "b" ]
    ; resolved_answer = "ra"
    ; decision = d }
  in
  let nodes =
    [ Synthesized
        { role = Comparison "review"
        ; synthesis = synth (Answer "a")
        ; usage = reported_usage ~input:1 ~output:2 }
    ; Synthesized
        { role = Comparison "skeptic (claude)"
        ; synthesis = synth (Recommend { action = "do"; rationale = "why" })
        ; usage = unreported_usage }
    ; Synthesized
        { role = Comparison "coverage"
        ; synthesis = synth (Insufficient { missing_for_decision = [ "x" ] })
        ; usage = unreported_usage }
    ; Judge_failed
        { failed_role = Comparison "evidence"
        ; failure = Provider_error "boom"
        ; usage = reported_usage ~input:9 ~output:10
        }
    ]
  in
  List.iter
    (fun o ->
      match judge_outcome_of_yojson (judge_outcome_to_yojson o) with
      | Ok o' ->
        Alcotest.(check bool) "judge_outcome roundtrip" true (equal_judge_outcome o o')
      | Error e -> Alcotest.failf "judge_outcome roundtrip failed: %s" e)
    nodes

let test_deliberation_evidence_roundtrip () =
  let actor = Panel_actor "panel-a" in
  let preview = { text = {|{"query":"panel"}|}; bytes = 18; truncated = false } in
  let called : tool_called_event =
    { actor
    ; agent_name = "panel-a"
    ; tool_use_id = "tool-1"
    ; turn = 1
    ; planned_index = 0
    ; tool_name = "masc_web_search"
    ; input = preview
    }
  in
  let evidence : Panel_types.deliberation_evidence =
    { question = "Which implementation is sound?"
    ; panel = []
    ; output = Blocked (Comparison_failed Panel_types.Empty_result)
    ; judges = []
    ; panel_usage = empty_usage
    ; judge_usage = empty_usage
    ; tool_trace =
        { observed_actors = [ actor ]
        ; events = [ Tool_called called ]
        ; dropped_events = 0
        ; gaps = []
        }
    ; seat_routes =
        [ { seat = Panel_seat "skeptic (panel-panel)"
          ; route = "panel-panel"
          ; answered_by = Some "claude_code.claude-sonnet-5"
          ; failed_attempts =
              [ { attempt_runtime = "ollama_cloud.deepseek-v4-pro"
                ; attempt_failure = Panel_attempt_failed (Bridge_error "bootstrap")
                }
              ]
          }
        ; { seat = Judge_seat (Comparison "lens (panel-judge)")
          ; route = "panel-judge"
          ; answered_by = None
          ; failed_attempts =
              [ { attempt_runtime = "ollama_cloud.deepseek-v4-pro"
                ; attempt_failure = Judge_attempt_failed (Parse_error "not json")
                }
              ; { attempt_runtime = "claude_code.claude-sonnet-5"
                ; attempt_failure = Judge_attempt_failed Timeout
                }
              ]
          }
        ]
    }
  in
  let encoded = Panel_types.deliberation_evidence_to_yojson evidence in
  (match Panel_types.deliberation_evidence_of_yojson encoded with
  | Ok decoded ->
    Alcotest.(check bool)
      "typed evidence is lossless"
      true
      (Panel_types.equal_deliberation_evidence evidence decoded)
  | Error detail -> Alcotest.fail detail)
;;

let test_tool_trace_merge_caps_with_explicit_drops () =
  let actor = Panel_actor "panel-a" in
  let preview = { text = "{}"; bytes = 2; truncated = false } in
  let events =
    List.init (max_tool_trace_events + 1) (fun index ->
      Tool_called
        { actor
        ; agent_name = "panel-a"
        ; tool_use_id = "tool-" ^ string_of_int index
        ; turn = 1
        ; planned_index = index
        ; tool_name = "masc_web_search"
        ; input = preview
        })
  in
  let merged =
    merge_tool_traces
      [ { observed_actors = [ actor ]; events; dropped_events = 0; gaps = [] } ]
  in
  Alcotest.(check int) "run ledger cap" max_tool_trace_events
    (List.length merged.events);
  Alcotest.(check int) "cap overflow is explicit" 1 merged.dropped_events;
  Alcotest.(check int) "observed actor survives cap" 1
    (List.length merged.observed_actors)
;;

let () =
  Alcotest.run "panel_core"
    [ ( "model_graph"
      , [ Alcotest.test_case "direct outputs" `Quick test_graph_direct_outputs
        ; Alcotest.test_case "compose and retain cable order" `Quick test_graph_composition
        ; Alcotest.test_case "disconnected drafts" `Quick test_graph_disconnected
        ; Alcotest.test_case "direct answer quorum" `Quick test_graph_quorum
        ; Alcotest.test_case "unique endpoints and edges" `Quick test_graph_endpoints
        ; Alcotest.test_case "allowed connections" `Quick test_graph_connections
        ; Alcotest.test_case "model and comparison limits" `Quick test_graph_model_limits
        ] )
    ; ( "judge_parse"
      , [ Alcotest.test_case "valid" `Quick test_judge_valid
        ; Alcotest.test_case "recommend" `Quick test_judge_recommend
        ; Alcotest.test_case "insufficient" `Quick test_judge_insufficient
        ; Alcotest.test_case "blank conclusions are rejected" `Quick
            test_judge_rejects_blank_conclusions
        ; Alcotest.test_case "unknown_kind" `Quick test_judge_unknown_kind
        ; Alcotest.test_case "missing_resolved" `Quick test_judge_missing_resolved
        ; Alcotest.test_case "missing_decision" `Quick test_judge_missing_decision
        ; Alcotest.test_case "code_fence" `Quick test_judge_code_fence
        ; Alcotest.test_case "decision_schema_branches" `Quick
            test_judge_decision_schema_branches
        ; Alcotest.test_case "reject_null_and_unknown" `Quick
            test_judge_rejects_null_optional_and_unknown_field
        ; Alcotest.test_case "reject_lossy_collections" `Quick test_judge_rejects_lossy_collections
        ] )
    ; ( "render_prior_synthesis"
      , [ Alcotest.test_case "render_lossless_fields" `Quick test_render_lossless_fields
        ; Alcotest.test_case "render_decision_answer" `Quick test_render_decision_answer
        ; Alcotest.test_case "render_decision_recommend" `Quick
            test_render_decision_recommend
        ; Alcotest.test_case "render_decision_insufficient" `Quick
            test_render_decision_insufficient
        ; Alcotest.test_case "render_empty_lists" `Quick test_render_empty_lists
        ] )
    ; ( "judge_outcome"
      , [ Alcotest.test_case "roundtrip" `Quick test_judge_outcome_roundtrip
        ; Alcotest.test_case "deliberation evidence roundtrip" `Quick
            test_deliberation_evidence_roundtrip
        ; Alcotest.test_case "tool trace cap records drops" `Quick
            test_tool_trace_merge_caps_with_explicit_drops
        ] )
    ]
