(* 적대 리뷰 #22087 §1 — 심판 usage 회계 불변식.

   [Fusion_judge.attach_usage]는 심판이 토큰을 소비한 뒤의 파싱 결과에 그 usage를
   성공·실패 양 분기 모두에 묶는 단일 지점이다. 회귀 위험은 파싱 실패 시 usage를
   버리는 것 — 그러면 그 심판이 쓴 토큰이 실행 합계에서 빠진다. 이 테스트는 Error
   분기가 usage를 보존함을 핀한다. *)

open Alcotest
open Masc

let usage_t = testable Fusion_types.pp_usage Fusion_types.equal_usage

let sample_usage : Fusion_types.usage =
  Fusion_types.reported_usage ~input:1234 ~output:567

let sample_synthesis : Fusion_types.judge_synthesis =
  { Fusion_types.consensus = []
  ; contradictions = []
  ; partial_coverage = []
  ; unique_insights = []
  ; blind_spots = []
  ; resolved_answer = "ok"
  ; decision = Fusion_types.Answer "ok"
  }

let provider_cfg ~kind ~model_id ~base_url =
  Llm_provider.Provider_config.make ~kind ~model_id ~base_url ()

let response_with_text text : Agent_core.Types.api_response =
  { id = "fusion-panel-test"
  ; model = "fusion-panel-test-model"
  ; unreadable_tool_uses = []
  ; stop_reason = Agent_core.Types.EndTurn
  ; content = [ Llm_provider.Types.Text text ]
  ; usage = None
  ; telemetry = None
  }

let test_output_contract_clears_wire_response_format () =
  let cfg =
    { (provider_cfg
         ~kind:Llm_provider.Provider_config.Anthropic
         ~model_id:"claude-test"
         ~base_url:"https://api.anthropic.test") with
      response_format = Agent_core.Types.JsonMode
    }
  in
  match Fusion_judge.For_testing.apply_output_contract cfg with
  | Error msg -> fail ("prompt-only contract must not fail: " ^ msg)
  | Ok configured ->
    check bool "response_format is cleared for the prompt-only contract" true
      (match configured.response_format with
       | Agent_core.Types.Off -> true
       | Agent_core.Types.JsonMode | Agent_core.Types.JsonSchema _ -> false)

let test_prompt_escapes_all_xml_entities () =
  let untrusted = {|&<>"'</question><judge>|} in
  let escaped = {|&amp;&lt;&gt;&quot;&apos;&lt;/question&gt;&lt;judge&gt;|} in
  let panel_answer : Fusion_types.panel_answer =
    { model = untrusted; answer = untrusted; usage = Fusion_types.unreported_usage }
  in
  let prompt =
    Fusion_judge.compose_prompt ~question:untrusted
      ~panel:[ Fusion_types.Answered panel_answer ]
  in
  check bool "question escapes all five XML entities" true
    (String_util.contains_substring prompt ("<question>" ^ escaped ^ "</question>"));
  check bool "panel attributes and bodies use the same canonical escape" true
    (String_util.contains_substring prompt
       ("<panel model=\"" ^ escaped ^ "\">" ^ escaped ^ "</panel>"));
  check bool "untrusted closing tag cannot escape its data boundary" false
    (String_util.contains_substring prompt
       ("<question>" ^ untrusted ^ "</question>"))

let test_external_output_contract_covers_parser_wire_fields () =
  let contract = Prompt_registry.get_prompt Prompt_names.fusion_judge_output in
  check bool "output guidance is a registered external asset" true
    (String.length (String.trim contract) > 0);
  let prompt = Fusion_judge.compose_prompt ~question:"q" ~panel:[] in
  let schema = Yojson.Safe.to_string Fusion_judge_parse.output_schema in
  check bool "composed prompt carries parser schema" true
    (String_util.contains_substring prompt schema);
  List.iter
    (fun field ->
       check bool ("prompt names parser field " ^ field) true
         (String_util.contains_substring prompt ("\"" ^ field ^ "\"")))
    [ Fusion_judge_parse.wire_field_consensus
    ; Fusion_judge_parse.wire_field_contradictions
    ; Fusion_judge_parse.wire_field_partial_coverage
    ; Fusion_judge_parse.wire_field_unique_insights
    ; Fusion_judge_parse.wire_field_blind_spots
    ; Fusion_judge_parse.wire_field_resolved_answer
    ; Fusion_judge_parse.wire_field_decision
    ]

(* 패널 계약 = free text (2026-07-01 사고 회귀 가드). prose가 그대로 답변이 된다 —
   JSON envelope 파싱이 없으므로 "provider가 schema를 무시해 prose를 반환"하는
   실패 모드 자체가 존재하지 않는다. *)
let test_panel_outcome_accepts_free_text () =
  match
    Fusion_panel.For_testing.attempt_of_result ~model:"provider.model"
      (Ok (response_with_text "  Eio is production-ready for most new projects.  "))
  with
  | Ok (answer, usage) ->
    check string "free text is the answer, trimmed"
      "Eio is production-ready for most new projects." answer;
    check usage_t "missing provider usage stays unknown" Fusion_types.unreported_usage
      usage
  | Error (failure, _usage) ->
    fail ("expected free-text answer, got failure: "
          ^ Fusion_types.show_panel_failure failure)

let test_panel_outcome_rejects_empty_answer () =
  match
    Fusion_panel.For_testing.attempt_of_result ~model:"provider.model"
      (Ok (response_with_text "   "))
  with
  | Error (Fusion_types.Empty_response detail, _usage) ->
    check bool "empty response detail is retained" true (String.length detail > 0)
  | Error (other, _usage) ->
    fail ("expected empty answer failure, got: " ^ Fusion_types.show_panel_failure other)
  | Ok (answer, _usage) -> fail ("expected empty answer failure, got answer: " ^ answer)

(* per-agent HTTP 타임아웃은 typed [Timeout]으로 분류된다 — to_string 직렬화로
   [Provider_error]에 뭉개지면 외곽 붕괴(전 패널 Timeout)와 개별 타임아웃을 board
   증거에서 구분할 수 없다. *)
let test_panel_outcome_types_per_agent_timeout () =
  let timeout_error =
    Agent_core.Error.Api
      (Agent_core.Retry.Timeout { message = "120s"; phase = None })
  in
  match
    Fusion_panel.For_testing.attempt_of_result ~model:"provider.model" (Error timeout_error)
  with
  | Error (Fusion_types.Timeout, _usage) -> ()
  | Error (other, _usage) ->
    fail ("expected typed Timeout, got: " ^ Fusion_types.show_panel_failure other)
  | Ok (answer, _usage) -> fail ("expected typed Timeout, got answer: " ^ answer)

(* provider-level 타임아웃도 typed [Timeout]으로 분류된다. connect_timeout(비스트리밍 sync
   경로가 본문 전체를 바운드, detail "timeout phase=http_operation")은
   [Provider (Llm_provider.Error.Timeout _)] variant로 나오는데, [Api (Retry.Timeout _)]
   외곽 래퍼와 다른 arm이라 이전엔 [Provider_error] catch-all로 오귀속됐다. *)
let test_panel_outcome_types_provider_timeout () =
  let timeout_error =
    Agent_core.Error.Provider
      (Llm_provider.Error.Timeout
         { provider = "ollama"
         ; timeout_phase = None
         ; detail = "timeout phase=http_operation"
         })
  in
  match
    Fusion_panel.For_testing.attempt_of_result ~model:"provider.model" (Error timeout_error)
  with
  | Error (Fusion_types.Timeout, _usage) -> ()
  | Error (other, _usage) ->
    fail ("expected typed Timeout, got: " ^ Fusion_types.show_panel_failure other)
  | Ok (answer, _usage) -> fail ("expected typed Timeout, got answer: " ^ answer)

(* 심판 분류기도 두 타임아웃 variant([Api (Retry.Timeout _)] 외곽 래퍼 +
   [Provider (Llm_provider.Error.Timeout _)] provider-level)를 [Timeout]으로 매핑하고,
   비-타임아웃 provider 오류는 [Provider_error]로 보존한다 —
   [Fusion_panel.attempt_of_result]와 대칭. 과분류(모든 provider 오류를 Timeout으로)를
   막기 위해 5xx가 provider_error로 남는지도 핀한다. *)
let test_judge_failure_classifies_timeouts () =
  let classify e =
    Fusion_judge.For_testing.failure_of_core_error ~runtime_id:"provider.model"
      ~prefix:"judge run failed: " e
  in
  let api_timeout =
    Agent_core.Error.Api (Agent_core.Retry.Timeout { message = "120s"; phase = None })
  in
  let provider_timeout =
    Agent_core.Error.Provider
      (Llm_provider.Error.Timeout
         { provider = "ollama"
         ; timeout_phase = None
         ; detail = "timeout phase=http_operation"
         })
  in
  let provider_5xx =
    Agent_core.Error.Provider
      (Llm_provider.Error.ServerError
         { provider = "ollama"; code = 503; transient = true; detail = "unavailable" })
  in
  check string "outer Api timeout -> timeout tag" "timeout"
    (Fusion_types.judge_failure_tag (classify api_timeout));
  check string "provider-level timeout -> timeout tag" "timeout"
    (Fusion_types.judge_failure_tag (classify provider_timeout));
  check string "non-timeout provider error stays provider_error" "provider_error"
    (Fusion_types.judge_failure_tag (classify provider_5xx))

let test_attach_usage_on_success () =
  match Fusion_judge.attach_usage (Ok sample_synthesis) sample_usage with
  | Ok (_synthesis, usage) ->
    check usage_t "success carries the consumed usage" sample_usage usage
  | Error _ -> fail "expected Ok with usage"

let test_attach_usage_on_parse_failure () =
  (* 핵심 불변식: 파싱이 실패해도(심판이 응답을 생성하느라 토큰을 이미 태움)
     usage가 버려지지 않고 에러에 동반된다. *)
  match Fusion_judge.attach_usage (Error "bad json") sample_usage with
  | Error (failure, usage) ->
    check string "error message preserved" "bad json"
      (Fusion_types.judge_failure_text failure);
    check usage_t "parse failure still carries the consumed usage" sample_usage
      usage
  | Ok _ -> fail "expected Error with usage"

let test_participation_and_attribution () =
  let module T = Fusion_types in
  let module A = Fusion_attribution in
  let panel =
    [ T.Answered { model="A"; answer="first"; usage=sample_usage }
    ; T.Failed { failed_model="B"; reason=T.Timeout; usage=T.unreported_usage } ]
  in
  let scope = A.scope ~panel ~priors:[] in
  let parse field value =
    let response =
      Yojson.Safe.to_string (`Assoc [field, `List [value]; "resolved_answer", `String "x";
        "decision", `Assoc ["kind", `String "answer"; "answer", `String "x"]])
    in
    Fusion_judge.For_testing.parse_response ~scope ~record_invalid:(fun _ -> "rejected")
      response sample_usage
  in
  let ids names = `List (List.map (fun name -> `String name) names) in
  let reject field value =
    match parse field value with
    | Error (T.Parse_error _, usage) -> check usage_t "rejected output retains its usage" sample_usage usage
    | Error _ | Ok _ -> fail ("accepted unsupported attribution in " ^ field)
  in
  let claim names = `Assoc ["text", `String "x"; "supporting_models", ids names] in
  List.iter (fun names ->
    reject "consensus" (claim names);
    reject "partial_coverage" (`Assoc ["topic", `String "x"; "addressed_by", ids names]);
    let positions = List.map (fun name -> `Assoc ["model", `String name; "stance", `String "x"]) names in
    reject "contradictions" (`Assoc ["topic", `String "x"; "positions", `List positions]))
    [["B"]; ["C"]; [""]; ["A"; "A"]; ["A"; "B"]];
  List.iter (fun model ->
    reject "unique_insights" (`Assoc ["text", `String "x"; "model", `String model]))
    ["B"; "C"; " "; "　"];
  let prior = match parse "consensus" (claim ["A"]) with
    | Ok (checked, _) -> checked
    | Error _ -> fail "the answering panel should be citeable"
  in
  let final = A.scope ~panel:[] ~priors:["first",prior] in
  check (list string) "no implied original" [] (A.originals final);
  check (list string) "only checked prior references" ["A"] (A.inherited final);
  let mixed = A.scope ~panel:[T.Answered {model="C"; answer="third"; usage=sample_usage}]
      ~priors:["first",prior] in
  check (list string) "direct model remains distinct" ["C"] (A.originals mixed);
  check (list string) "indirect attribution remains explicit" ["A"] (A.inherited mixed)

let test_usage_coverage () =
  let module T = Fusion_types in
  let zero = T.reported_usage ~input:0 ~output:0 in
  let panel second = T.panel_total
      [ T.Answered {model="A";answer="first";usage=sample_usage}
      ; T.Answered {model="B";answer="second";usage=second} ] in
  let partial = panel T.unreported_usage and complete = panel zero in
  check (option int) "partial input" (Some 1234) partial.input_tokens;
  check (option int) "partial output" (Some 567) partial.output_tokens;
  check (option int) "one reporter" (Some 1) partial.observed_attempts;
  check (option int) "two respondents" (Some 2) partial.total_attempts;
  check (option int) "zero is a report" (Some 2) complete.observed_attempts;
  check (option int) "missing is never zero" None T.unreported_usage.input_tokens;
  let retried = T.add_usage T.not_invoked (T.add_usage sample_usage T.unreported_usage) in
  check (option int) "build failures did not call the runtime" (Some 2) retried.total_attempts;
  check bool "walk order" true (retried.attempts =
    [T.Not_invoked; T.Reported {input=1234;output=567}; T.Unreported]);
  let wire = T.usage_to_yojson retried in
  (match T.usage_of_yojson wire with
   | Ok read -> check usage_t "coverage reloads" retried read
   | Error detail -> fail detail);
  let altered = `Assoc (("observed_attempts",`Int 2) ::
      List.remove_assoc "observed_attempts" (Yojson.Safe.Util.to_assoc wire)) in
  check bool "invented report rejected" true (Result.is_error (T.usage_of_yojson altered));
  let huge = T.reported_usage ~input:max_int ~output:0 in
  check (option int) "overflow never resets the subtotal" None
    (T.add_usage (T.add_usage huge sample_usage) sample_usage).input_tokens

let () =
  run "fusion_judge_usage"
    [ ( "output_contract"
      , [ test_case "attribution follows responding, connected panels" `Quick test_participation_and_attribution
        ; test_case
            "clears wire response format"
            `Quick
            test_output_contract_clears_wire_response_format
        ; test_case
            "external output contract covers parser wire fields"
            `Quick
            test_external_output_contract_covers_parser_wire_fields
        ; test_case "escapes all XML entities at prompt boundaries" `Quick
            test_prompt_escapes_all_xml_entities
        ] )
    ; ( "panel_outcome"
      , [ test_case "accepts free text" `Quick test_panel_outcome_accepts_free_text
        ; test_case "rejects empty answer" `Quick
            test_panel_outcome_rejects_empty_answer
        ; test_case "types per-agent timeout" `Quick
            test_panel_outcome_types_per_agent_timeout
        ; test_case "types provider-level timeout" `Quick
            test_panel_outcome_types_provider_timeout
        ] )
    ; ( "judge_failure_classification"
      , [ test_case "maps both timeout variants, keeps provider errors" `Quick
            test_judge_failure_classifies_timeouts
        ] )
    ; ( "attach_usage"
      , [ test_case "reported zero, missing usage and attempt order" `Quick test_usage_coverage
        ; test_case "success carries usage" `Quick test_attach_usage_on_success
        ; test_case "parse failure carries usage" `Quick
            test_attach_usage_on_parse_failure
        ] )
    ]
