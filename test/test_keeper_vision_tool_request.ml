open Test_keeper_vision_tool_fixture

module Vt = Masc.Keeper_vision_tool

module Va = Multimodal.Vision_analyze

let complete_should_not_run
    ~sw:_
    ~net:_
    ~clock:_
    ~config:_
    ~messages:_
    ?tools:_
    () =
  failwith "vision provider complete should not run"

let test_structured_response_states_never_accept_valid_vision_json () =
  List.iter
    (fun (stop_reason, expected_class) ->
       let response = { (ok_response "must not be accepted") with stop_reason } in
       match Vt.outcome_of_response ~runtime_id:"test.vision" ~requested_model:"vision-test"
               response with
       | Vt.Vo_provider { failure_class; _ } ->
         Alcotest.(check bool) "terminal response state retains failure class"
           true (failure_class = expected_class)
       | Vt.Vo_ok _ | Vt.Vo_invalid_request _ | Vt.Vo_no_runtime _ | Vt.Vo_runtimes_held _
       | Vt.Vo_timeout | Vt.Vo_invalid_structured_response _ | Vt.Vo_official_failure _
       | Vt.Vo_empty | Vt.Vo_truncated ->
         Alcotest.fail "response state became successful JSON or parse/budget failure")
    [ Agent_core.Types.Refusal, Tool_result.Policy_rejection
    ; ContentFilter, Policy_rejection
    ; RepetitionTruncation, Runtime_failure
    ; ContextWindowExceeded, Runtime_failure
    ; PauseTurn, Runtime_failure
    ; Compaction, Runtime_failure
    ; UnmatchedToolCalls, Runtime_failure
    ; StopToolUse, Runtime_failure
    ; Unknown "private-stop-description", Runtime_failure
    ]

(* One User message [frozen prompt text; image]: the text is the managed
   vision prompt, not the raw query. Image data is base64 of the raw bytes
   (NOT the raw bytes), media_type preserved, source_type "base64". The JSON
   response contract is explicit prompt prose because the provider request has
   [response_format = Off]. *)
let test_message_of_request () =
  let bytes = "\x89PNG\r\n\x1a\n\x00raw\xffbytes" in
  match
    Va.make_request ~query:"what color?" ~image_media_type:"image/png"
      ~image_bytes:bytes
  with
  | Error e -> failwith e
  | Ok req ->
    let prompt = "FROZEN_VISION_REQUEST" in
    let msg = Vt.message_of_request ~prompt req in
    assert (msg.Llm_provider.Types.role = Agent_core.Types.User);
    (match msg.Llm_provider.Types.content with
     | [ Llm_provider.Types.Text q; Llm_provider.Types.Image img ] ->
       assert (String.equal q prompt);
       assert (String.equal img.media_type "image/png");
       assert (
         String.equal
           (Agent_core.Types.media_source_wire_tag img.source)
           "base64");
       let data = Agent_core.Types.media_source_payload img.source in
       assert (String.equal data (Base64.encode_string bytes));
       assert (not (String.equal data bytes))
     | _ -> assert false)

let test_provider_for_vision_preserves_configured_max_tokens () =
  let base =
    Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat
      ~model_id:"vision-model"
      ~base_url:"http://example.invalid"
      ()
  in
  let configured =
    Vt.provider_for_vision ~stated_thinking:None { base with max_tokens = Some 4096 }
  in
  assert (configured.max_tokens = Some 4096);
  let fallback =
    Vt.provider_for_vision ~stated_thinking:None { base with max_tokens = None }
  in
  assert (fallback.max_tokens = Some (Vt.vision_default_max_tokens ()));
  (match configured.response_format with
   | Agent_core.Types.Off -> ()
   | Agent_core.Types.JsonMode
   | Agent_core.Types.JsonSchema _ -> failwith "vision provider must not request a wire format")

(* The 2026-08 fix: vision must NOT force enable_thinking=false. The models
   that read images are entirely /v1 "none" thinking-control lanes —
   reasoning-capable models with no wire field to disable thinking — where a
   disable request is fail-closed by the agent_core guard (Disable_not_encodable),
   which broke every image analysis. Leaving enable_thinking=None lets the guard
   admit the call (complete_common: None -> admitted); the reply is still kept
   clean by preserve_thinking=false, which strips any
   reasoning the model emits without requesting an impossible disable. *)
let test_provider_for_vision_leaves_thinking_uncontrolled () =
  let base =
    Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat
      ~model_id:"vision-model"
      ~base_url:"http://example.invalid"
      ()
  in
  let configured = Vt.provider_for_vision ~stated_thinking:None base in
  assert (configured.enable_thinking = None);
  assert (configured.preserve_thinking = Some false);
  let turned_off = Vt.provider_for_vision ~stated_thinking:(Some false) base in
  assert (turned_off.enable_thinking = Some false)

let test_max_image_bytes_reads_env_config () =
  with_env "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" "128" (fun () ->
    assert (Vt.max_image_bytes () = 128))

let assert_float_eq label expected actual =
  if abs_float (expected -. actual) > 0.000001
  then
    failwith
      (Printf.sprintf "%s: expected %f, got %f" label expected actual)
;;

let test_vision_env_knobs_are_bounded () =
  with_env "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" "999999999" (fun () ->
    assert (Vt.max_image_bytes () = 10 * 1024 * 1024));
  with_env "MASC_KEEPER_VISION_MAX_OUTPUT_TOKENS" "999999999" (fun () ->
    assert (Vt.vision_default_max_tokens () = 128 * 1024));
  with_env "MASC_KEEPER_VISION_MAX_OUTPUT_TOKENS" "1" (fun () ->
    assert (Vt.vision_default_max_tokens () = 4096));
  with_env "MASC_KEEPER_VISION_CANDIDATE_BACKOFF_BASE_SEC" "999" (fun () ->
    assert_float_eq
      "base backoff ceiling"
      5.0
      (Env_config_keeper.KeeperVision.candidate_backoff_base_sec ()));
  with_env "MASC_KEEPER_VISION_CANDIDATE_BACKOFF_MAX_SEC" "999" (fun () ->
    assert_float_eq
      "max backoff ceiling"
      30.0
      (Env_config_keeper.KeeperVision.candidate_backoff_max_sec ()));
  with_env "MASC_KEEPER_VISION_CANDIDATE_BACKOFF_BASE_SEC" "2.0" (fun () ->
    with_env "MASC_KEEPER_VISION_CANDIDATE_BACKOFF_MAX_SEC" "1.0" (fun () ->
      assert_float_eq
        "a longer base does not lift the max backoff"
        1.0
        (Env_config_keeper.KeeperVision.candidate_backoff_max_sec ())))

let test_missing_eio_context_is_runtime_failure () =
  let raw =
    Vt.handle
      ~meta:(make_meta "vision-missing-eio")
      ~args:
        (`Assoc
          [ "artifact", `String (String.make 64 'a')
          ; "query", `String "describe"
          ])
      ()
  in
  let json = json_of_output raw in
  assert (String.equal (assoc_string "error" json) "eio_context_unavailable");
  assert (String.equal (assoc_string "failure_class" json) "runtime_failure")

let test_missing_clock_is_runtime_failure_without_provider_call () =
  with_temp_base (fun _ ->
    let meta = make_meta "vision-missing-clock" in
    let raw =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.handle
            ~complete:complete_should_not_run
            ~sw
            ~net:(Eio.Stdenv.net env)
            ~meta
            ~args:(artifact_args (String.make 64 'a'))
            ()))
    in
    let json = json_of_output raw in
    assert (String.equal (assoc_string "error" json) "eio_context_unavailable");
    assert (String.equal (assoc_string "failure_class" json) "runtime_failure"))

let test_unknown_magic_bytes_are_policy_rejection () =
  with_temp_base (fun _ ->
    let meta = make_meta "vision-unknown-magic" in
    let handle = store_image meta "definitely not an image" in
    let metric_labels =
      [ "result", "error"; "reason", "invalid_media_type" ]
    in
    let before =
      metric_value Keeper_metrics.VisionAnalyze ~labels:metric_labels
    in
    let raw =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.handle
            ~complete:complete_should_not_run
            ~sw
            ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env)
            ~meta
            ~args:(artifact_args handle)
            ()))
    in
    let json = json_of_output raw in
    assert (String.equal (assoc_string "error" json) "invalid_media_type");
    assert (String.equal (assoc_string "failure_class" json) "policy_rejection");
    assert_metric_increment
      "vision_analyze invalid_media_type"
      before
      (metric_value Keeper_metrics.VisionAnalyze ~labels:metric_labels))

let test_oversize_image_is_runtime_failure_before_provider_call () =
  with_temp_base (fun _ ->
    let meta = make_meta "vision-oversize" in
    let handle = store_image meta (String.make (Vt.max_image_bytes () + 1) '\000') in
    let raw =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.handle
            ~complete:complete_should_not_run
            ~sw
            ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env)
            ~meta
            ~args:(artifact_args handle)
            ()))
    in
    let json = json_of_output raw in
    assert (String.equal (assoc_string "error" json) "image_too_large");
    assert (String.equal (assoc_string "failure_class" json) "runtime_failure"))

(* [p4.vision-a] is the image-capable runtime this case wants reached. The
   capped [p0.text] stays ahead of it, which is the point -- the vision path
   must not inherit that cap. *)
let uncapped_vision_fallback_runtime_toml =
  {|
[runtime]
default = "main"

[providers.p0]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"

[providers.p4]
protocol = "ollama-http"
endpoint = "http://127.0.0.1:2/v1"

[runtime.orders.main]
steps = [{ service = "p0", model = "text" }]

[runtime.orders.vision-a]
steps = [{ service = "p4", model = "vision-a" }]

[runtime.services.p0.models.text]
max-context = 4096
tools-support = false

[runtime.services.p0.models.text.capabilities]
supports-image-input = false
supports-multimodal-inputs = false

[runtime.services.p4.models.vision-a]
max-context = 4096
tools-support = false

[runtime.services.p4.models.vision-a.capabilities]
supports-image-input = true
supports-multimodal-inputs = true
|}

let test_provider_for_vision_uses_runtime_temperature () =
  with_temp_runtime_toml single_vision_runtime_toml (fun () ->
    match Vt.vision_runtime_ids ~now:(Unix.gettimeofday ()) with
    | [] -> failwith "expected a configured vision runtime"
    | runtime_id :: _ ->
      (match Runtime.get_runtime_by_id runtime_id with
       | None -> failwith "selected vision runtime should resolve"
       | Some runtime ->
         (match runtime.Runtime_instance.execution with
          | Runtime_execution.Codex_app_server _
          | Runtime_execution.Claude_code _
          | Runtime_execution.Acp _ ->
            failwith "selected vision runtime should be agent_core"
          | Runtime_execution.Agent_core sealed ->
            let configured =
              Vt.provider_for_vision ~stated_thinking:None (Masc_test_deps.api_config sealed)
            in
            assert (configured.temperature = Some 1.0))))

let test_uncapped_vision_fallback_reaches_provider () =
  with_temp_runtime_toml uncapped_vision_fallback_runtime_toml (fun () ->
    let provider_calls = ref 0 in
    let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
      incr provider_calls;
      Ok (ok_response "uncapped vision reached provider")
    in
    let outcome =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.run_vision
            ~complete
            ~sw
            ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env)
            ~query:"describe"
            ~image:(readable "\x89PNG\r\n\x1a\nraw")
            ()))
    in
    assert (!provider_calls = 1);
    match outcome with
    | Vt.Vo_ok { text = "uncapped vision reached provider"; _ } -> ()
    | _ -> failwith "uncapped vision fallback should reach provider")

let test_temp_runtime_toml_restores_runtime_cache () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    let before = Runtime.get_runtime_ids () in
    with_temp_runtime_toml single_vision_runtime_toml (fun () ->
      assert (Runtime.get_runtime_ids () = [ "p3.vision-c-temperature-1" ]));
    assert (Runtime.get_runtime_ids () = before));
  assert (Vt.vision_runtime_ids ~now:(Unix.gettimeofday ()) = [])

let test_image_capable_vision_runtime_is_admitted_without_schema_capability () =
  with_temp_runtime_toml image_capable_vision_runtime_toml (fun () ->
    assert (Vt.vision_runtime_ids ~now:(Unix.gettimeofday ()) = [ "local.vision" ]))

let test_invalid_structured_vision_response_is_runtime_failure () =
  with_temp_runtime_toml single_vision_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-invalid-structured-response" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
        Ok (text_response "not-json")
      in
      let outcome =
        Eio_main.run (fun env ->
          Eio.Switch.run (fun sw ->
            Vt.handle_with_outcome
              ~complete
              ~sw
              ~clock:(Eio.Stdenv.clock env)
              ~net:(Eio.Stdenv.net env)
              ~meta
              ~args:(artifact_args handle)
              ()))
      in
      assert (outcome.failure_effect_disposition = Tool_result.Proven_pre_effect);
      let raw = outcome.raw_output in
      let json = json_of_output raw in
      assert
        (String.equal
           (assoc_string "error" json)
           "invalid_structured_response");
      assert (String.equal (assoc_string "failure_class" json) "runtime_failure");
      assert (String_util.contains_substring (assoc_string "detail" json) "Structured output parse error")))

let test_run_vision_invalid_structured_response_is_typed () =
  with_temp_runtime_toml single_vision_runtime_toml (fun () ->
    let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
      Ok (text_response "not-json")
    in
    let outcome =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.run_vision
            ~complete
            ~sw
            ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env)
            ~query:"describe"
            ~image:(readable "\x89PNG\r\n\x1a\nraw")
            ()))
    in
    match outcome with
    | Vt.Vo_invalid_structured_response detail ->
      assert (String_util.contains_substring detail "Structured output parse error")
    | _ -> failwith "expected Vo_invalid_structured_response")

let test_request_names_the_format_of_the_bytes () =
  with_temp_runtime_toml single_vision_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-format-of-the-bytes" in
      let jpeg = "\xff\xd8\xff\xe0raw" in
      let handle = store_image meta jpeg in
      let sent = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages ?tools:_ () =
        sent :=
          List.concat_map
            (fun (message : Llm_provider.Types.message) ->
              List.filter_map
                (function
                  | Llm_provider.Types.Image
                      { media_type; source = Llm_provider.Types.Base64 data } ->
                    Some (media_type, Base64.decode_exn data)
                  | _ -> None)
                message.content)
            messages;
        Ok (ok_response "a photo")
      in
      let raw =
        Eio_main.run (fun env ->
          Eio.Switch.run (fun sw ->
            Vt.handle
              ~complete
              ~sw
              ~clock:(Eio.Stdenv.clock env)
              ~net:(Eio.Stdenv.net env)
              ~meta
              ~args:
                (`Assoc
                  [ "artifact", `String handle
                  ; "query", `String "describe"
                  ; "media_type", `String "image/png"
                  ])
              ()))
      in
      assert (String.equal (assoc_string "text" (json_of_output raw)) "a photo");
      assert (!sent = [ "image/jpeg", jpeg ])))
;;

let test_vision_output_tokens_default_and_env () =
  (* Reasoning models count thinking as output tokens; a 4096 cap let the
     reasoning phase truncate the answer (2026-08-27 MiniMax M3 live probe).
     The default is now generous (65536, above the ~25000 reasoning-plus-output
     reserve) so reasoning has room for the answer, and operators can retune it
     through the env knob. *)
  assert (Vt.vision_default_max_tokens () = 65536);
  with_env "MASC_KEEPER_VISION_MAX_OUTPUT_TOKENS" "50000" (fun () ->
    assert (Vt.vision_default_max_tokens () = 50000))

let test_truncated_structured_response_reads_as_truncation () =
  (* mid-JSON parse failure + MaxTokens stop = the budget cut the reply short,
     not a malformed model. Report the real cause so the remedy (a larger
     budget) is legible instead of a misleading parser fault. *)
  (match
     Vt.outcome_of_response ~runtime_id:"test.vision" ~requested_model:"vision-test"
       (truncated_json_response ~stop_reason:Agent_core.Types.MaxTokens)
   with
   | Vt.Vo_truncated -> ()
   | _ -> failwith "MaxTokens-cut mid-JSON must classify as Vo_truncated");
  (* The same broken text with a clean stop is a genuine structured failure. *)
  (match
     Vt.outcome_of_response ~runtime_id:"test.vision" ~requested_model:"vision-test"
       (truncated_json_response ~stop_reason:Agent_core.Types.EndTurn)
   with
   | Vt.Vo_invalid_structured_response _ -> ()
   | _ ->
     failwith
       "mid-JSON parse failure with a clean stop must stay \
        Vo_invalid_structured_response");
  (* A well-formed reply is unaffected by the reclassification. *)
  match Vt.outcome_of_response ~runtime_id:"test.vision" ~requested_model:"vision-test" (ok_response "a red circle") with
  | Vt.Vo_ok reading -> assert (reading.text = "a red circle")
  | _ -> failwith "valid structured JSON must classify as Vo_ok"

let test_artifact_failures_are_classified () =
  with_temp_base (fun _ ->
    let meta = make_meta "vision-artifact-errors" in
    let dir = Vt.vision_store_dir ~keeper_name:meta.name () in
    let corrupt = store_image meta "original image" in
    Out_channel.with_open_bin (Filename.concat dir corrupt)
      (fun oc -> output_string oc "tampered image");
    let unreadable = String.make 64 'b' in
    Unix.mkdir (Filename.concat dir unreadable) 0o700;
    let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
      failwith "artifact errors must not invoke a vision provider" in
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      List.iter (fun (artifact, expected_code, expected_class) ->
        let raw = Vt.handle ~complete ~sw ~clock:(Eio.Stdenv.clock env)
          ~net:(Eio.Stdenv.net env) ~meta ~args:(artifact_args artifact) () in
        let json = json_of_output raw in
        assert (assoc_string "error" json = expected_code);
        assert (assoc_string "failure_class" json = expected_class))
        [ "bad-reference", "invalid_artifact", "policy_rejection"
        ; String.make 64 'a', "artifact_not_found", "workflow_rejection"
        ; corrupt, "artifact_load_failed", "runtime_failure"
        ; unreadable, "artifact_load_failed", "runtime_failure" ])))

(* Real PNG bytes through the production sandbox runner and store, with a fake
   Docker transport and provider spy. This proves byte admission/transport, not
   an actual container execution or semantic image understanding. *)
let test_missing_vision_guidance_never_calls_provider () =
  let directory = match Prompt_registry.get_markdown_dir () with
    | Some value -> value | None -> failwith "fixture prompt directory unavailable" in
  let empty = Filename.temp_dir "missing-vision-guidance-" "" in
  Fun.protect
    ~finally:(fun () -> Prompt_registry.set_markdown_dir directory; Fs_compat.remove_tree empty)
    (fun () ->
      Prompt_registry.set_markdown_dir empty;
      with_temp_runtime_toml image_capable_vision_runtime_toml (fun () ->
        Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
          let calls = ref 0 in
          let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
            incr calls;
            failwith "missing guidance reached provider" in
          let result = Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env) ~query:"Read the image"
            ~image:(readable (Base64.decode_exn "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")) () in
          assert (!calls = 0);
          match result with
          | Vt.Vo_provider {failure_class=Tool_result.Runtime_failure;detail} ->
              assert (String_util.contains_substring detail Prompt_names.keeper_vision_request_header)
          | _ -> failwith "missing guidance was not a runtime configuration failure"))))

let suites =
  [ ( "request and answer"
    , [ Alcotest.test_case "structured response states never accept valid vision json" `Quick test_structured_response_states_never_accept_valid_vision_json
      ; Alcotest.test_case "message of request" `Quick test_message_of_request
      ; Alcotest.test_case "provider for vision preserves configured max tokens" `Quick test_provider_for_vision_preserves_configured_max_tokens
      ; Alcotest.test_case "provider for vision leaves thinking uncontrolled" `Quick test_provider_for_vision_leaves_thinking_uncontrolled
      ; Alcotest.test_case "provider for vision uses runtime temperature" `Quick test_provider_for_vision_uses_runtime_temperature
      ; Alcotest.test_case "max image bytes reads env config" `Quick test_max_image_bytes_reads_env_config
      ; Alcotest.test_case "vision env knobs are bounded" `Quick test_vision_env_knobs_are_bounded
      ; Alcotest.test_case "vision output tokens default and env" `Quick test_vision_output_tokens_default_and_env
      ; Alcotest.test_case "truncated structured response reads as truncation" `Quick test_truncated_structured_response_reads_as_truncation
      ; Alcotest.test_case "missing eio context is runtime failure" `Quick test_missing_eio_context_is_runtime_failure
      ; Alcotest.test_case "missing clock is runtime failure without provider call" `Quick test_missing_clock_is_runtime_failure_without_provider_call
      ; Alcotest.test_case "unknown magic bytes are policy rejection" `Quick test_unknown_magic_bytes_are_policy_rejection
      ; Alcotest.test_case "oversize image is runtime failure before provider call" `Quick test_oversize_image_is_runtime_failure_before_provider_call
      ; Alcotest.test_case "missing vision guidance never calls provider" `Quick test_missing_vision_guidance_never_calls_provider
      ; Alcotest.test_case "artifact failures are classified" `Quick test_artifact_failures_are_classified
      ; Alcotest.test_case "temp runtime toml restores runtime cache" `Quick test_temp_runtime_toml_restores_runtime_cache
      ; Alcotest.test_case "image capable vision runtime is admitted without schema capability" `Quick test_image_capable_vision_runtime_is_admitted_without_schema_capability
      ; Alcotest.test_case "uncapped vision fallback reaches provider" `Quick test_uncapped_vision_fallback_reaches_provider
      ; Alcotest.test_case "invalid structured vision response is runtime failure" `Quick test_invalid_structured_vision_response_is_runtime_failure
      ; Alcotest.test_case "run vision invalid structured response is typed" `Quick test_run_vision_invalid_structured_response_is_typed
      ; Alcotest.test_case "request names the format of the bytes" `Quick test_request_names_the_format_of_the_bytes
      ] )
  ]
