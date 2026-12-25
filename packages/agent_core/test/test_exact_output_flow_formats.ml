open Alcotest
open Llm_provider
open Test_exact_output_flow_fixture

module EO = Agent_core.Exact_output

let test_direct_grok_4_7_admits_provider_schema () =
  let target_ref = "xai.xai-grok-4-7" in
  let api_key = "test-key" in
  let target : EO.declared_target =
    { target_ref
    ; binding =
        Provider_config.make
          ~kind:OpenAI_compat
          ~provider_id:"xai"
          ~model_id:"grok-4.7"
          ~base_url:"https://api.x.ai/v1"
          ~request_path:"/chat/completions"
          ~api_key
          ~reasoning_effort:Reasoning_effort.Low
          ()
    ; credential = EO.Credential_resolved (Secret.of_string api_key)
    ; body_timeout_s = Some fixture_body_timeout_s
    ; model_declaration = EO.No_model_declaration
    }
  in
  let snapshot =
    match EO.load_resolver_snapshot ~catalog:(EO.Embedded_with_targets [ target ]) () with
    | Ok snapshot -> snapshot
    | Error _ -> fail "direct Grok 4.7 should bind to the embedded catalog"
  in
  let selected =
    match EO.resolve_target (admitted_target snapshot target_ref) with
    | Ok selected -> selected
    | Error _ -> fail "direct Grok 4.7 should resolve"
  in
  let requirement = EO.make_output_requirement ~schema ~minimum_guarantee:EO.Provider_schema in
  match EO.admit ~target:selected ~messages:[ msg "Report the name." ] requirement with
  | Ok _ -> ()
  | Error error -> failf "direct Grok 4.7 should admit a native schema: %s" (EO.admission_error_reason error)
;;

let flow_advance_failure_id = function
  | EO.Flow_advance_candidate_rejected rejection ->
    (EO.candidate_rejection_identity rejection).candidate_id
  | EO.Flow_advance_execution_failed { candidate; _ } ->
    candidate.visit.identity.candidate_id
;;

let test_json_syntax_requests_json_mode_when_the_target_can_enforce_it () =
  let (result, advances), posts =
    with_counted_server
      ~measurement_reply:(Measurement_tokens 1)
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog [ catalog_entry ~id:"text-json" ~base_url ~native:true ~json:true () ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "text-json" ]))
    in
    result, !advances
  in
  check int "prompt-only syntax skips measurement" 0 posts.measurement_posts;
  check int "prompt-only syntax posts exactly once" 1 posts.generation_posts;
  check int "successful prompt-only syntax does not advance" 0 advances;
  let request =
    match posts.generation_bodies with
    | [ body ] -> Yojson.Safe.from_string body
    | _ -> fail "prompt-only syntax did not retain its single generation body"
  in
  (match request with
   | `Assoc fields ->
     (* Escalation contract (2026-08-29): a json-mode-capable target gets the
        provider-native syntax fence — the caller's stated requirement is
        exactly "valid JSON", so enforcing it at the provider is not the
        schema escalation the old pin forbade. glm-5-turbo failed the
        librarian lane's JSON on 63 of 67 live runs while this tier sat
        unreachable. *)
     (match List.assoc_opt "response_format" fields with
      | Some (`Assoc format_fields) ->
        check
          bool
          "json-mode-capable target gets response_format json_object"
          true
          (List.assoc_opt "type" format_fields = Some (`String "json_object"))
      | Some _ -> fail "response_format was not an object"
      | None ->
        fail "json-mode-capable target did not receive a response_format fence")
   | _ -> fail "prompt-only syntax request body was not an object");
  let messages = Yojson.Safe.Util.(request |> member "messages" |> to_list) in
  check int "strict JSON instruction is appended last" 2 (List.length messages);
  let instruction =
    match List.rev messages with
    | final :: _ -> Yojson.Safe.Util.(final |> member "content" |> to_string)
    | [] -> fail "text fallback request lost all messages"
  in
  check
    bool
    "final instruction requires a bare JSON value"
    true
    (String.starts_with
       ~prefix:
         "Return exactly one JSON value matching this JSON Schema. Do not use Markdown \
          code fences or include any explanation. JSON Schema:"
       instruction);
  match result with
  | Ok success ->
    check
      string
      "prompt-only syntax candidate serves the request"
      "text-json"
      (candidate_id (EO.flow_success_candidate success));
    check
      bool
      "strict text fallback returns parsed JSON"
      true
      ((EO.flow_success_output success).output = `Assoc [ "name", `String "accepted" ])
  | Error _ -> fail "valid JSON text fallback did not succeed"
;;

let test_json_syntax_stays_prompt_only_without_json_mode () =
  let (result, _advances), posts =
    with_counted_server
      ~measurement_reply:(Measurement_tokens 1)
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"text-only" ~base_url ~native:false ~json:false () ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "text-only" ]))
    in
    result, !advances
  in
  (match result with
   | Ok _ -> ()
   | Error _ -> fail "text-only target failed the accepting validator");
  let request =
    match posts.generation_bodies with
    | [ body ] -> Yojson.Safe.from_string body
    | _ -> fail "text-only syntax did not retain its single generation body"
  in
  match request with
  | `Assoc fields ->
    check
      bool
      "a target without JSON mode still gets no response_format field"
      false
      (List.mem_assoc "response_format" fields)
  | _ -> fail "text-only request body was not an object"
;;

let test_fenced_text_json_advances_to_frozen_successor () =
  let first_response =
    `OK, openai_response "```json\n{\"name\":\"must-not-be-cleaned\"}\n```"
  in
  let (result, observed_advance, advances), posts =
    with_server ~first_response ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"fenced-text" ~base_url ~native:false ~json:false ()
      ; catalog_entry ~id:"bare-text" ~base_url ~native:false ~json:false ()
      ]
    @@ fun snapshot ->
    let observed_advance = ref None in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed ~next ->
          let candidate, failure = flow_execution_failure failed in
          observed_advance
          := Some
               ( candidate_id candidate
               , next.identity.candidate_id
               , failure.EO.cause
               , EO.receipt_phase failure.receipt
               , EO.receipt_dispatch_count failure.receipt );
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "fenced-text"; "bare-text" ]))
    in
    result, !observed_advance, !advances
  in
  check int "invalid then valid fallback performs two POSTs" 2 posts;
  check int "invalid fallback advances once" 1 advances;
  (match observed_advance with
   | Some (failed, next, cause, phase, dispatch_count) ->
     check string "invalid fallback candidate" "fenced-text" failed;
     check string "frozen fallback successor" "bare-text" next;
     check bool "fenced text is invalid JSON" true (cause = EO.Invalid_json_output);
     check bool "invalid fallback receipt holds the response" true (phase = EO.Response_received);
     check int "invalid fallback preserves one POST" 1 dispatch_count
   | None -> fail "invalid fallback did not request its frozen successor");
  match result with
  | Ok success ->
    check
      string
      "bare JSON successor serves the request"
      "bare-text"
      (candidate_id (EO.flow_success_candidate success));
    (match (EO.flow_success_evidence success).advances with
     | [ advance ] ->
       check
         string
         "durable advance binds failed candidate"
         "fenced-text"
         (flow_advance_failure_id advance.failed);
       check
         string
         "durable advance binds declared successor"
         "bare-text"
         advance.next.identity.candidate_id
     | _ -> fail "successful fallback did not retain exactly one advance receipt");
    check
      bool
      "successor output is parsed without cleanup"
      true
      ((EO.flow_success_output success).output = `Assoc [ "name", `String "accepted" ])
  | Error _ -> fail "strict fallback did not advance to its frozen successor"
;;

(* The answer routed into reasoning with empty content used to terminate the
   lane. It is a property of the binding's output dialect, so the declared
   successor gets the request — the same shape as the fenced-JSON case. *)
let test_missing_output_advances_to_frozen_successor () =
  let first_response = `OK, missing_output_response in
  let (result, observed_advance, advances, frozen_endpoint), posts =
    with_server ~first_response ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"missing-text" ~base_url ~native:false ~json:false ()
      ; catalog_entry ~id:"present-text" ~base_url ~native:false ~json:false ()
      ]
      @@ fun snapshot ->
      let observed_advance = ref None in
      let advances = ref 0 in
      let result =
        execute_with_accepting_test_validator
          ~clock
          ~net
          ~on_measurement_terminal:(fun _ -> Ok ())
          ~before_measurement_dispatch:(fun _ -> Ok ())
          ~before_dispatch:(fun _ -> Ok ())
          ~before_advance:(fun ~failed ~next ->
            let candidate, failure = flow_execution_failure failed in
            observed_advance
            := Some
                 ( candidate_id candidate
                 , next.identity.candidate_id
                 , failure.EO.cause
                 , EO.receipt_phase failure.receipt
                 , EO.receipt_dispatch_count failure.receipt );
            incr advances;
            Ok ())
          (start_flow (frozen_flow snapshot [ "missing-text"; "present-text" ]))
      in
      result, !observed_advance, !advances, base_url ^ "/v1/chat/completions"
  in
  check int "missing then valid fallback performs two POSTs" 2 posts;
  check int "missing output fallback advances once" 1 advances;
  (match observed_advance with
   | Some (failed, next, cause, phase, dispatch_count) ->
     check string "missing output fallback candidate" "missing-text" failed;
     check string "missing output frozen successor" "present-text" next;
     check bool "empty content with reasoning is missing output" true (cause = EO.Missing_output);
     (* The failure is raised when the response is normalized, before the
        receipt turns terminal — unlike fenced JSON, which fails at parse. *)
     check
       bool
       "missing output fails at response-received phase"
       true
       (phase = EO.Response_received);
     check int "missing output fallback preserves one POST" 1 dispatch_count
   | None -> fail "missing output did not request its frozen successor");
  match result with
  | Ok success ->
    check
      string
      "content-bearing successor serves the request"
      "present-text"
      (candidate_id (EO.flow_success_candidate success));
    (* Every list of the evidence reads in the order the flow walked: the
       failed candidate, then its successor. [attempts] used to read newest
       first while [admissions] and [advances] read oldest first (#38530). *)
    check
      (list string)
      "attempts are listed in the order the flow walked them"
      [ "missing-text"; "present-text" ]
      (List.map
         (fun (attempt : EO.flow_attempt_snapshot) -> attempt.visit.identity.candidate_id)
         (EO.flow_success_evidence success).attempts);
    List.iter (fun (attempt : EO.flow_attempt_snapshot) ->
      let receipt = attempt.receipt in
      let binding = EO.generation_receipt_snapshot_binding receipt in
      check string "each predecessor retains its frozen wire endpoint"
        frozen_endpoint binding.endpoint;
      check string "model identity is the original candidate's"
        (attempt.visit.identity.candidate_id ^ "-model") binding.model_id;
      check bool "each executed attempt has its own observed start" true
        (Option.is_some (EO.generation_receipt_snapshot_execution_started_at receipt));
      check bool "a returned failed or successful executor has an observed finish" true
        (Option.is_some (EO.generation_receipt_snapshot_execution_finished_at receipt)))
      (EO.flow_success_evidence success).attempts
  | Error _ -> fail "missing output did not advance to its frozen successor"
;;

let test_provider_schema_still_requires_native_capability () =
  let requirement =
    EO.make_output_requirement ~schema ~minimum_guarantee:EO.Provider_schema
  in
  let (result, evidence), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response:"unused"
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"no-native-schema" ~base_url ~native:false ~json:false () ]
    @@ fun snapshot ->
    let flow =
      start_flow
        (frozen_candidates ~requirement [ flow_candidate snapshot "no-native-schema" ])
    in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ ->
          fail "provider-schema rejection reached measurement terminal")
        ~before_measurement_dispatch:(fun _ ->
          fail "provider-schema rejection reached measurement dispatch")
        ~before_dispatch:(fun _ ->
          fail "provider-schema rejection reached generation dispatch")
        ~before_advance:(fun ~failed:_ ~next:_ ->
          fail "single provider-schema rejection requested a successor")
        flow
    in
    result, EO.flow_attempt_evidence flow
  in
  check
    int
    "provider-schema rejection performs no measurement POST"
    0
    posts.measurement_posts;
  check
    int
    "provider-schema rejection performs no generation POST"
    0
    posts.generation_posts;
  check
    int
    "provider-schema rejection allocates no attempt"
    0
    (List.length evidence.attempts);
  match result with
  | Error (EO.Flow_candidates_exhausted { rejection; evidence = terminal_evidence }) ->
    check
      bool
      "provider-schema rejection starts no outward dispatch"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch);
    (match EO.candidate_rejection_disposition rejection with
     | EO.Output_requirement_rejected -> ()
     | _ -> fail "provider-schema rejection lost its typed disposition");
    check
      string
      "provider-schema rejection keeps its original cause"
      "provider_schema_unavailable"
      (EO.candidate_rejection_reason rejection)
  | Ok _ | Error _ -> fail "missing native schema support was not rejected pre-dispatch"
;;

let test_exact_anthropic_frozen_artifact_parity () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"thinking-parity-model","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let successes, posts =
    with_counted_server
      ~check_request:(fun request body ->
        let open Yojson.Safe.Util in
        let thinking = Yojson.Safe.from_string body |> member "thinking" in
        match thinking with
        | `Assoc fields when List.mem_assoc "block_binding" fields ->
          let beta = Cohttp.Header.get (Cohttp.Request.headers request) "anthropic-beta" in
          check (option string) "frozen generation includes required beta"
            (Some "thinking-binding-controls-2026-08-01") beta
        | _ -> ())
      ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~model_id:"thinking-parity-model"
          ~anthropic_thinking_control:"adaptive_between_tools"
          ~enable_thinking:true
          ~id:"thinking-unmeasured"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~model_id:"thinking-parity-model"
          ~anthropic_thinking_control:"adaptive_between_tools"
          ~enable_thinking:true
          ~serving_constraint:true
          ~serving_accepted_through_tokens:10
          ~serving_rejected_from_tokens:11
          ~id:"thinking-measured"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~model_id:"thinking-default-implicit-model"
          ~anthropic_thinking_control:"adaptive_default"
          ~id:"thinking-default-implicit"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~model_id:"thinking-default-disabled-model"
          ~anthropic_thinking_control:"adaptive_default"
          ~enable_thinking:false
          ~id:"thinking-default-disabled"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~model_id:"thinking-between-tools-model"
          ~anthropic_thinking_control:"adaptive_between_tools"
          ~enable_thinking:false
          ~id:"thinking-between-tools"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let execute id =
      let flow = start_flow (frozen_flow snapshot [ id ]) in
      match execute_ok ~net ~clock flow with
      | Error _ -> failf "%s did not execute" id
      | Ok success -> EO.flow_success_output success
    in
    let unmeasured = execute "thinking-unmeasured" in
    let measured = execute "thinking-measured" in
    let implicit = execute "thinking-default-implicit" in
    let disabled = execute "thinking-default-disabled" in
    let between_tools = execute "thinking-between-tools" in
    [ unmeasured; measured; implicit; disabled; between_tools ]
  in
  check int "exact artifact measures only constrained request" 1 posts.measurement_posts;
  check int "exact artifact generates all five requests" 5 posts.generation_posts;
  List.iter
    (fun (success : EO.success) ->
       match
         EO.receipt_phase success.receipt, EO.receipt_provider_trace success.receipt
       with
       | EO.Terminal, Some _ -> ()
       | _ -> fail "terminal generation receipt lost its late provider trace")
    successes;
  let unmeasured_body, measured_body, implicit_body, disabled_body, between_tools_body =
    match posts.generation_bodies with
    | [ unmeasured; measured; implicit; disabled; between_tools ] ->
      unmeasured, measured, implicit, disabled, between_tools
    | _ -> fail "frozen artifact fixture lost generation request bodies"
  in
  let measurement_body =
    match posts.measurement_bodies with
    | [ body ] -> body
    | _ -> fail "frozen artifact fixture lost measurement request body"
  in
  let measured_success : EO.success =
    match successes with
    | [ _; measured; _; _; _ ] -> measured
    | _ -> fail "frozen artifact fixture lost measured success"
  in
  check
    string
    "measured generation receipt binds the actual wire bytes"
    (Agent_core_sha256.hex measured_body)
    (EO.receipt_request_body_sha256 measured_success.receipt);
  let unmeasured_json = Yojson.Safe.from_string unmeasured_body in
  let measured_json = Yojson.Safe.from_string measured_body in
  let implicit_json = Yojson.Safe.from_string implicit_body in
  let disabled_json = Yojson.Safe.from_string disabled_body in
  let measurement_json = Yojson.Safe.from_string measurement_body in
  let thinking json = Yojson.Safe.Util.member "thinking" json in
  check
    bool
    "catalog thinking control reaches actual generation bytes"
    true
    (thinking measured_json = `Assoc [
       "block_binding", `Assoc ["prefix_mismatch_behavior", `String "drop_block"];
       "type", `String "adaptive" ]);
  check
    bool
    "measured and unmeasured generation use the same frozen thinking control"
    true
    (thinking unmeasured_json = thinking measured_json);
  check
    bool
    "count request derives thinking from the frozen generation artifact"
    true
    (thinking measurement_json = `Assoc [ "type", `String "adaptive" ]);
  check
    bool
    "unset target thinking policy emits no thinking control"
    true
    (thinking implicit_json = `Null);
  check
    bool
    "explicit false target thinking policy emits disabled control"
    true
    (thinking disabled_json = `Assoc [ "type", `String "disabled" ]);
  check bool "frozen catalog preserves the between_tools policy" true
    (thinking (Yojson.Safe.from_string between_tools_body)
     = `Assoc [ "type", `String "between_tools" ]);
  check
    int
    "frozen output-token receipt reaches actual generation bytes"
    1024
    Yojson.Safe.Util.(measured_json |> member "max_tokens" |> to_int);
  let count_projection =
    match measured_json with
    | `Assoc fields ->
      `Assoc
        (List.filter
           (fun (name, _) ->
              not
                (List.mem
                   name
                   [ "max_tokens"; "stream"; "temperature"; "top_p"; "top_k" ]))
           fields
         |> List.map (function
           | "thinking", `Assoc fields -> "thinking", `Assoc (List.remove_assoc "block_binding" fields)
           | field -> field))
    | _ -> fail "Anthropic generation request must be a JSON object"
  in
  check
    bool
    "count body is the exact frozen generation projection"
    true
    (measurement_json = count_projection);
  check
    string
    "count body bytes are the exact frozen generation projection bytes"
    (Yojson.Safe.to_string count_projection)
    measurement_body
;;

let test_gemini_structural_sibling_rejects_before_outer_dispatch () =
  let id = "gemini-structural-sibling-flow" in
  let string_branch =
    `Assoc [ "type", `String "string"; "enum", `List [ `String "ready" ] ]
  in
  let invalid_schema =
    `Assoc
      [ "anyOf", `List [ string_branch; `Assoc [ "type", `String "null" ] ]
      ; "type", `String "string"
      ]
  in
  let requirement =
    EO.make_output_requirement
      ~schema:invalid_schema
      ~minimum_guarantee:EO.Provider_schema
  in
  let (result, evidence), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response:"unused"
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"gemini"
          ~request_path:""
          ~id
          ~base_url:(base_url ^ "/v1beta/models")
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow =
      start_flow (frozen_candidates ~requirement [ flow_candidate snapshot id ])
    in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~before_measurement_dispatch:(fun _ ->
          fail "schema rejection reached measurement intent")
        ~on_measurement_terminal:(fun _ ->
          fail "schema rejection reached measurement terminal")
        ~before_dispatch:(fun _ -> fail "schema rejection allocated generation")
        ~before_advance:(fun ~failed:_ ~next:_ ->
          fail "single rejected schema requested successor advance")
        flow
    in
    result, EO.flow_attempt_evidence flow
  in
  check int "invalid Gemini schema performs no measurement POST" 0 posts.measurement_posts;
  check int "invalid Gemini schema performs no generation POST" 0 posts.generation_posts;
  check int "invalid Gemini schema allocates no attempt" 0 (List.length evidence.attempts);
  match result with
  | Error
      (EO.Flow_candidates_exhausted { rejection; evidence = terminal_evidence })
    ->
    check
      bool
      "invalid Gemini schema starts no generation dispatch"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch);
    (match EO.candidate_rejection_disposition rejection with
     | EO.Output_requirement_rejected -> ()
     | _ -> fail "invalid Gemini schema lost its output-requirement disposition");
    check
      bool
      "invalid Gemini schema records no measurement dispatch"
      true
      (EO.candidate_rejection_measurement_dispatch_fact rejection
       = EO.No_measurement_dispatch);
    check
      bool
      "invalid Gemini schema records local invalid measurement outcome"
      true
      (EO.candidate_rejection_measurement_outcome rejection = EO.Measurement_local_invalid);
    check
      int
      "terminal invalid Gemini schema retains no attempt"
      0
      (List.length terminal_evidence.attempts)
  | Ok _ | Error _ -> fail "invalid Gemini schema lost typed candidate exhaustion"
;;

let suites =
  [ ( "output formats"
    , [ test_case
            "JSON syntax requests JSON mode when the target can enforce it"
            `Quick
            test_json_syntax_requests_json_mode_when_the_target_can_enforce_it
      ; test_case
            "JSON syntax stays prompt-only when the target cannot enforce it"
            `Quick
            test_json_syntax_stays_prompt_only_without_json_mode
      ; test_case
            "fenced JSON advances to frozen successor"
            `Quick
            test_fenced_text_json_advances_to_frozen_successor
      ; test_case
            "missing output advances to frozen successor"
            `Quick
            test_missing_output_advances_to_frozen_successor
      ; test_case
            "direct Grok 4.7 admits a native schema from the embedded catalog"
            `Quick
            test_direct_grok_4_7_admits_provider_schema
      ; test_case
            "provider schema still requires native capability"
            `Quick
            test_provider_schema_still_requires_native_capability
      ; test_case
            "frozen Anthropic artifact parity"
            `Quick
            test_exact_anthropic_frozen_artifact_parity
      ; test_case
            "Gemini structural sibling rejects before outer dispatch"
            `Quick
            test_gemini_structural_sibling_rejects_before_outer_dispatch
      ] )
  ]
