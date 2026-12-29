open Fusion_types

let base_group : Fusion_policy.panel_group =
  { Fusion_policy.models = [ "a"; "b"; "c" ]
  ; label = ""
  ; system_prompt = "panel"
  ; web_tools = false
  ; max_output_tokens = None
  ; timeout_s = None
  }

(* validated preset에서 raw preset 필드를 읽는 coercion 단축. *)
let raw = Fusion_policy.Validated_preset.preset

let mk_preset ?(panels = [ base_group ]) ?(judge = "j") ?(judge_prompt = "synthesize")
    ?(judges = []) ?(min_answered = Fusion_policy.default_min_answered)
    (name : string) : Fusion_policy.preset =
  { Fusion_policy.name
  ; panels
  ; judge = { jmodel = judge; jlabel = ""; jsystem_prompt = judge_prompt;
              jmax_output_tokens = None; jtimeout_s = None; jweb_tools = false }
  ; judges
  ; min_answered
  }

let test_validated_ok () =
  match Fusion_policy.Validated_preset.of_preset (mk_preset "ok") with
  | Ok vp ->
    Alcotest.(check int) "validated preset reads panels via coercion" 1
      (List.length (raw vp).Fusion_policy.panels)
  | Error _ -> Alcotest.fail "expected Ok for a valid preset"

let test_validated_no_panel_models () =
  let empty_group = { base_group with Fusion_policy.models = [] } in
  match
    Fusion_policy.Validated_preset.of_preset (mk_preset ~panels:[ empty_group ] "empty")
  with
  | Error Fusion_policy.Validated_preset.No_panel_models -> ()
  | _ -> Alcotest.fail "expected No_panel_models for zero models"

let test_validated_missing_prompt () =
  let no_prompt = { base_group with Fusion_policy.system_prompt = "" } in
  match Fusion_policy.Validated_preset.of_preset (mk_preset ~panels:[ no_prompt ] "np") with
  | Error Fusion_policy.Validated_preset.Missing_prompt -> ()
  | _ -> Alcotest.fail "expected Missing_prompt for empty system_prompt"

let test_validated_missing_judge () =
  match Fusion_policy.Validated_preset.of_preset (mk_preset ~judge:"" "nj") with
  | Error Fusion_policy.Validated_preset.Missing_judge_model -> ()
  | _ -> Alcotest.fail "expected Missing_judge_model for empty judge"

let test_validated_duplicate_panelist () =
  let g model = { base_group with Fusion_policy.models = [ model ] } in
  match
    Fusion_policy.Validated_preset.of_preset (mk_preset ~panels:[ g "x"; g "x" ] "dup")
  with
  | Error (Fusion_policy.Validated_preset.Duplicate_panelist "x") -> ()
  | _ -> Alcotest.fail "expected Duplicate_panelist x for same model no label"

let test_validated_bad_max_output_tokens () =
  let bad = { base_group with Fusion_policy.max_output_tokens = Some 0 } in
  match Fusion_policy.Validated_preset.of_preset (mk_preset ~panels:[ bad ] "mot") with
  | Error (Fusion_policy.Validated_preset.Bad_max_output_tokens 0) -> ()
  | _ -> Alcotest.fail "expected Bad_max_output_tokens 0"

(* --- JOJ 1차 심판 목록 검증 --- *)

let base_judge : Fusion_policy.judge_spec =
  { Fusion_policy.jmodel = "jm"
  ; jlabel = ""
  ; jsystem_prompt = "lens"
  ; jweb_tools = false
  ; jmax_output_tokens = None
    ; jtimeout_s = None
  }

(* judges=[]면 유효하다: preset 의 [judge] 하나만 쓴다. *)
let test_validated_judges_empty_ok () =
  match Fusion_policy.Validated_preset.of_preset (mk_preset ~judges:[] "je") with
  | Ok _ -> ()
  | Error _ -> Alcotest.fail "empty judges must stay valid"

(* 두 1차 심판이 같은 lens(다른 model)면 통과; 같은 정체성이면 Duplicate_judge. *)
let test_validated_judges_ok () =
  let j m = { base_judge with Fusion_policy.jmodel = m } in
  match Fusion_policy.Validated_preset.of_preset (mk_preset ~judges:[ j "a"; j "b" ] "jok") with
  | Ok _ -> ()
  | Error _ -> Alcotest.fail "distinct judge models must validate"

let test_validated_judge_prompt_missing () =
  let no_lens = { base_judge with Fusion_policy.jsystem_prompt = "" } in
  match
    Fusion_policy.Validated_preset.of_preset (mk_preset ~judges:[ base_judge; no_lens ] "jnp")
  with
  | Error Fusion_policy.Validated_preset.Judge_panel_prompt_missing -> ()
  | _ -> Alcotest.fail "expected Judge_panel_prompt_missing for empty judge lens"

let test_validated_duplicate_judge () =
  let j m = { base_judge with Fusion_policy.jmodel = m } in
  match
    Fusion_policy.Validated_preset.of_preset (mk_preset ~judges:[ j "x"; j "x" ] "jdup")
  with
  | Error (Fusion_policy.Validated_preset.Duplicate_judge "x") -> ()
  | _ -> Alcotest.fail "expected Duplicate_judge x for same judge identity"

let test_validated_judge_bad_max_output_tokens () =
  let bad = { base_judge with Fusion_policy.jmax_output_tokens = Some (-1) } in
  match Fusion_policy.Validated_preset.of_preset (mk_preset ~judges:[ bad ] "jmot") with
  | Error (Fusion_policy.Validated_preset.Bad_max_output_tokens (-1)) -> ()
  | _ -> Alcotest.fail "expected Bad_max_output_tokens -1 for judge"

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
  match Fusion_judge_parse.of_string valid_judge_json with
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
  match Fusion_judge_parse.of_string s with
  | Ok js ->
    Alcotest.check jdecision "recommend"
      (Recommend { action = "claim task 5"; rationale = "best fit" }) js.decision
  | Error e -> Alcotest.failf "expected Ok, got %s" e

let test_judge_insufficient () =
  let s =
    {|{ "resolved_answer": "", "decision": { "kind": "insufficient", "missing": ["data","time"] } }|}
  in
  match Fusion_judge_parse.of_string s with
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
          match Fusion_judge_parse.of_string (Yojson.Safe.to_string json) with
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
  match Fusion_judge_parse.of_string (Yojson.Safe.to_string json) with
  | Ok synthesis -> Alcotest.(check string) "meaningful content is preserved"
      answer synthesis.resolved_answer
  | Error detail -> Alcotest.fail detail

let test_judge_unknown_kind () =
  match
    Fusion_judge_parse.of_string
      {|{ "resolved_answer": "r", "decision": { "kind": "frobnicate" } }|}
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected Error on unknown decision kind"

let test_judge_missing_resolved () =
  match
    Fusion_judge_parse.of_string {|{ "decision": { "kind": "answer", "answer": "a" } }|}
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected Error on missing resolved_answer"

let test_judge_missing_decision () =
  match Fusion_judge_parse.of_string {|{ "resolved_answer": "r" }|} with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected Error on missing decision"

let test_judge_code_fence () =
  let s =
    "```json\n{ \"resolved_answer\": \"r\", \"decision\": { \"kind\": \"answer\", \"answer\": \"a\" } }\n```"
  in
  match Fusion_judge_parse.of_string s with
  | Ok js -> Alcotest.(check string) "fenced resolved" "r" js.resolved_answer
  | Error e -> Alcotest.failf "expected Ok, got %s" e

let test_judge_decision_schema_branches () =
  let open Yojson.Safe.Util in
  let branches =
    Fusion_judge_parse.output_schema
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
      match Fusion_judge_parse.of_string (Yojson.Safe.to_string json) with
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
        match Fusion_judge_parse.of_string json with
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
        { role = Single
        ; synthesis = synth (Answer "a")
        ; usage = reported_usage ~input:1 ~output:2 }
    ; Synthesized
        { role = First "skeptic (claude)"
        ; synthesis = synth (Recommend { action = "do"; rationale = "why" })
        ; usage = unreported_usage }
    ; Synthesized
        { role = First "coverage"
        ; synthesis = synth (Insufficient { missing_for_decision = [ "x" ] })
        ; usage = unreported_usage }
    ; Judge_failed
        { failed_role = First "evidence"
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

(* An empty panel result is objective input absence, not an N-of-M policy. *)
let test_panels_unavailable_failure () =
  let reason = No_panel_answers { total = 3 } in
  let failure : judge_failure = Panels_unavailable reason in
  Alcotest.(check string) "failure_code tag" "panels_unavailable"
    (judge_failure_tag failure);
  Alcotest.(check string) "failure text = rendered skip reason"
    "fusion aborted: none of 3 panels returned an answer"
    (judge_failure_text failure)

(* --- min_answered 런타임 quorum 강제: judge 실행 전 panel 입력 계약 검사 ---
   orchestrator는 judge dispatch 전에 [judge_skip_reason]을 호출해 미달 시 typed
   [Panels_unavailable]로 skip한다 (미달 응답을 judge에 넘기는 silent degrade 금지 —
   quorum은 입력 계약이다). 판정은 순수 함수로 분리해 여기서 exhaustive하게 핀다. *)

let quorum_answered model : panel_outcome =
  Answered { model; answer = "a"; usage = unreported_usage }

let quorum_failed model : panel_outcome =
  Failed { failed_model = model; reason = Provider_error "boom"; usage = unreported_usage }

let skip_reason_t = Alcotest.testable pp_skip_reason equal_skip_reason

(* (a) min_answered=2인데 응답 1개 → typed skip (judge 미실행). *)
let test_quorum_shortfall () =
  let panel = [ quorum_answered "a"; quorum_failed "b"; quorum_failed "c" ] in
  Alcotest.(check (option skip_reason_t)) "answered 1 < min_answered 2"
    (Some (Quorum_shortfall { answered = 1; required = 2 }))
    (judge_skip_reason ~panel ~min_answered:2)

(* (b) min_answered=2, 응답 2개 → judge 진행 (skip 사유 없음). *)
let test_quorum_met () =
  let panel = [ quorum_answered "a"; quorum_answered "b"; quorum_failed "c" ] in
  Alcotest.(check (option skip_reason_t)) "answered 2 >= min_answered 2" None
    (judge_skip_reason ~panel ~min_answered:2)

(* (c) 기본값(default_min_answered=1)은 강제 전과 정확히 같은 동작:
   응답 1개면 judge 실행, 0개면 No_panel_answers. *)
let test_quorum_default_preserves_current_behavior () =
  Alcotest.(check (option skip_reason_t)) "1 answered, default -> judge runs" None
    (judge_skip_reason
       ~panel:[ quorum_answered "a"; quorum_failed "b" ]
       ~min_answered:Fusion_policy.default_min_answered);
  Alcotest.(check (option skip_reason_t)) "0 answered, default -> No_panel_answers"
    (Some (No_panel_answers { total = 2 }))
    (judge_skip_reason
       ~panel:[ quorum_failed "a"; quorum_failed "b" ]
       ~min_answered:Fusion_policy.default_min_answered)

(* (d) min_answered=패널 수(3)인데 전원 실패 → 응답 0 = 입력 부재 typed skip.
   전멸은 정족수 정책이 아니라 objective input absence라 No_panel_answers를 유지한다
   (위 test_panels_unavailable_failure의 구분과 동일). *)
let test_quorum_full_panel_all_failed () =
  let panel = [ quorum_failed "a"; quorum_failed "b"; quorum_failed "c" ] in
  Alcotest.(check (option skip_reason_t)) "min_answered 3, all failed -> typed skip"
    (Some (No_panel_answers { total = 3 }))
    (judge_skip_reason ~panel ~min_answered:3)

(* quorum 미달도 패널-측 사유로 분류된다 — judge 메커니즘 실패로 오귀속하지 않게
   failure_code는 panels_unavailable을 유지하고 텍스트에 도달/요구 수를 노출한다. *)
let test_quorum_shortfall_failure_surface () =
  let failure : judge_failure =
    Panels_unavailable (Quorum_shortfall { answered = 1; required = 2 })
  in
  Alcotest.(check string) "failure_code tag" "panels_unavailable"
    (judge_failure_tag failure);
  Alcotest.(check string) "failure text = rendered skip reason"
    "fusion aborted: panel quorum not met (1 of 2 required answers)"
    (judge_failure_text failure)

(* min_answered must be in the policy range 1..total panels (inclusive).
   base_group has 3 models, so 0 and 4 are rejected; full-panel quorum (3) is allowed. *)
let test_validated_bad_min_answered () =
  let check_bad mn label =
    match Fusion_policy.Validated_preset.of_preset (mk_preset ~min_answered:mn label) with
    | Error (Fusion_policy.Validated_preset.Min_answered_below_min got)
    | Error (Fusion_policy.Validated_preset.Min_answered_above_max got) ->
      Alcotest.(check int) (label ^ " reports value") mn got
    | _ -> Alcotest.failf "%s: expected min_answered error" label
  in
  check_bad 0 "min_answered=0";
  check_bad 4 "min_answered>panels";
  (* full-panel quorum is now allowed (3 answered required for 3 panels). *)
  (match Fusion_policy.Validated_preset.of_preset (mk_preset ~min_answered:3 "ok3") with
   | Ok _ -> ()
   | Error _ -> Alcotest.fail "min_answered=3 with 3 panels should be Ok");
  (* in-range stays Ok (3 models, require 2) *)
  match Fusion_policy.Validated_preset.of_preset (mk_preset ~min_answered:2 "ok2") with
  | Ok _ -> ()
  | Error _ -> Alcotest.fail "min_answered=2 with 3 panels should be Ok"

let test_min_answered_constants () =
  Alcotest.(check int) "default_min_answered" 1 Fusion_policy.default_min_answered;
  Alcotest.(check int) "min_answered_floor" 1 Fusion_policy.min_answered_floor

let test_deliberation_evidence_roundtrip () =
  let actor = Panel_actor "panel-a" in
  let preview = { text = {|{"query":"fusion"}|}; bytes = 18; truncated = false } in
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
  let evidence : Fusion_types.deliberation_evidence =
    { question = "Which implementation is sound?"
    ; panel = []
    ; judge = Error Fusion_types.Empty_result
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
        [ { seat = Panel_seat "skeptic (fusion-panel)"
          ; route = "fusion-panel"
          ; answered_by = Some "claude_code.claude-sonnet-5"
          ; failed_attempts =
              [ { attempt_runtime = "ollama_cloud.deepseek-v4-pro"
                ; attempt_failure = Panel_attempt_failed (Bridge_error "bootstrap")
                }
              ]
          }
        ; { seat = Judge_seat (First "lens (fusion-judge)")
          ; route = "fusion-judge"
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
  let encoded = Fusion_types.deliberation_evidence_to_yojson evidence in
  (match Fusion_types.deliberation_evidence_of_yojson encoded with
  | Ok decoded ->
    Alcotest.(check bool)
      "typed evidence is lossless"
      true
      (Fusion_types.equal_deliberation_evidence evidence decoded)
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
  Alcotest.run "fusion_core"
    [ ( "validated_preset"
      , [ Alcotest.test_case "ok" `Quick test_validated_ok
        ; Alcotest.test_case "no_panel_models" `Quick test_validated_no_panel_models
        ; Alcotest.test_case "missing_prompt" `Quick test_validated_missing_prompt
        ; Alcotest.test_case "missing_judge" `Quick test_validated_missing_judge
        ; Alcotest.test_case "duplicate_panelist" `Quick test_validated_duplicate_panelist
        ; Alcotest.test_case "bad_max_output_tokens" `Quick
            test_validated_bad_max_output_tokens
        ; Alcotest.test_case "judges_empty_ok" `Quick test_validated_judges_empty_ok
        ; Alcotest.test_case "judges_ok" `Quick test_validated_judges_ok
        ; Alcotest.test_case "judge_prompt_missing" `Quick test_validated_judge_prompt_missing
        ; Alcotest.test_case "duplicate_judge" `Quick test_validated_duplicate_judge
        ; Alcotest.test_case "judge_bad_max_output_tokens" `Quick
            test_validated_judge_bad_max_output_tokens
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
    ; ( "panel_guard"
      , [ Alcotest.test_case "min_answered_range" `Quick test_validated_bad_min_answered
        ; Alcotest.test_case "min_answered_constants" `Quick test_min_answered_constants
        ; Alcotest.test_case "panels_unavailable_failure" `Quick
            test_panels_unavailable_failure
        ; Alcotest.test_case "quorum_shortfall" `Quick test_quorum_shortfall
        ; Alcotest.test_case "quorum_met" `Quick test_quorum_met
        ; Alcotest.test_case "quorum_default_preserves_current_behavior" `Quick
            test_quorum_default_preserves_current_behavior
        ; Alcotest.test_case "quorum_full_panel_all_failed" `Quick
            test_quorum_full_panel_all_failed
        ; Alcotest.test_case "quorum_shortfall_failure_surface" `Quick
            test_quorum_shortfall_failure_surface
        ] )
    ]
