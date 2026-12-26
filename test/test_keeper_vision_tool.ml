(* This standalone fixture explicitly enables new Browser work. *)
(* History in these fixtures holds media by reference; every agent, runtime
   config and projector here reads the bytes back from this store. *)
let test_media_store = Agent_core.History.Memory_store.create ()

let stored_source ~media_type raw =
  match test_media_store.put ~media_type ~raw with
  | Ok stored -> Agent_core.Types.Stored stored
  | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))

let () = Browser_lane.install_activity_observer (Some (fun _ -> Browser_lane.Enabled))

(* Keeper_vision_tool pure-core tests.

   Locks the two contract-critical pure pieces:
   - stop_reason -> truncated mapping (the 2026-06-25 gemma4 finding: MaxTokens
     means the reply truncated, distinct from an empty/refusal reply);
   - the one-shot message build (image bytes MUST be base64-encoded for the wire
     serializer, which emits data:<media_type>;base64,<data>).

   The I/O orchestration (handle: load + runtime select + provider sub-call) is
   exercised by the env-gated live smoke, not here — it needs global Runtime
   state, an Eio net, and a populated store dir. The early no-Eio branches are
   covered below. *)

module Vt = Masc.Keeper_vision_tool
module Vi = Masc.Keeper_vision_ingest
module Va = Multimodal.Vision_analyze
module Store = Multimodal.Vision_artifact_store

external unsetenv : string -> unit = "masc_test_unsetenv"

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some previous -> Unix.putenv key previous
      | None -> unsetenv key)
    (fun () ->
      Unix.putenv key value;
      f ())

let json_of_output raw =
  try Yojson.Safe.from_string raw with
  | Yojson.Json_error msg -> failwith ("invalid json output: " ^ msg ^ ": " ^ raw)

let assoc_string key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some (`String s) -> s
     | Some other ->
       failwith
         (Printf.sprintf
            "field %s was not a string: %s"
            key
            (Yojson.Safe.to_string other))
     | None -> failwith ("missing field: " ^ key))
  | other -> failwith ("expected object: " ^ Yojson.Safe.to_string other)

let make_meta name : Masc.Keeper_meta_contract.keeper_meta =
  let json = `Assoc [ "name", `String name ] in
match Masc_test_deps.meta_of_json_fixture json with
| Ok meta -> meta
| Error e -> failwith e

let substring_index s needle =
  let s_len = String.length s in
  let n_len = String.length needle in
  let rec loop i =
    if i + n_len > s_len then None
    else if String.sub s i n_len = needle then Some i
    else loop (i + 1)
  in
  if n_len = 0 then Some 0 else loop 0

let artifact_handle_of_placeholder text =
  let marker = "artifact:" in
  match substring_index text marker with
  | None -> failwith ("missing artifact marker: " ^ text)
  | Some marker_pos ->
    let start = marker_pos + String.length marker in
    let rec stop i =
      if i >= String.length text || text.[i] = ' ' || text.[i] = ']'
      then i
      else stop (i + 1)
    in
    String.sub text start (stop start - start)

let ok_response text : Agent_core.Types.api_response =
  let text_json =
    Yojson.Safe.to_string (`Assoc [ "text", `String text ])
  in
  { id = "vision-test"
  ; model = "vision-test-model"
  ; unreadable_tool_uses = []
  ; stop_reason = Agent_core.Types.EndTurn
  ; content = [ Llm_provider.Types.Text text_json ]
  ; usage = None
  ; telemetry = None
  }

let text_response text : Agent_core.Types.api_response =
  { id = "vision-test"
  ; model = "vision-test-model"
  ; unreadable_tool_uses = []
  ; stop_reason = Agent_core.Types.EndTurn
  ; content = [ Llm_provider.Types.Text text ]
  ; usage = None
  ; telemetry = None
  }

let with_temp_base f =
  let path = Filename.temp_file "masc-vision-tool-test-" "" in
  Unix.unlink path;
  Unix.mkdir path 0o755;
  Masc_test_deps.with_workspace path @@ fun () ->
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree path)
    (fun () -> f path)

let store_image meta bytes =
  let store_dir =
    Vt.vision_store_dir ~keeper_name:meta.Masc.Keeper_meta_contract.name ()
  in
  let handle = Agent_core_sha256.hex bytes in
  Fs_compat.mkdir_p store_dir;
  match Fs_compat.save_file_atomic (Filename.concat store_dir handle) bytes with
  | Ok () -> handle
  | Error msg -> failwith msg

let readable bytes = Result.get_ok (Vt.readable_image bytes)

let artifact_args artifact =
  `Assoc [ "artifact", `String artifact; "query", `String "describe" ]

let complete_should_not_run
    ~sw:_
    ~net:_
    ~clock:_
    ~config:_
    ~messages:_
    ?tools:_
    () =
  failwith "vision provider complete should not run"

let metric_value metric ~labels =
  Masc.Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string metric)
    ~labels
    ()
;;

let assert_metric_increment label before after =
  let delta = after -. before in
  if abs_float (delta -. 1.0) > 0.0001
  then
    failwith
      (Printf.sprintf
         "expected metric %s to increment by 1.0, before=%f after=%f"
         label
         before
         after)
;;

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

(* Run [f] with one managed prompt override in place, restoring the previous
   override (or none) however [f] ends. *)
let with_managed_prompt key value f =
  let previous = (Prompt_registry.resolve_prompt key).override_value in
  let set value = match Prompt_registry.set_override key value with
    | Ok () -> () | Error detail -> failwith detail in
  set value;
  Fun.protect ~finally:(fun () -> match previous with
    | Some value -> set value
    | None -> Prompt_registry.clear_prompt_override key) f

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
        "max backoff is at least base"
        2.0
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

let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let no_image_runtime_toml =
  {|
[runtime]
default = "main"

[providers.p0]
protocol = "openai-compatible-http"
endpoint = "https://p0.example/v1"

[runtime.orders.main]
steps = [{ service = "p0", model = "text" }]

[runtime.services.p0.models.text]
max-context = 4096
tools-support = false

[runtime.services.p0.models.text.capabilities]
supports-image-input = false
supports-multimodal-inputs = false
|}

(* Only [p1] reads images. No seat names it, and its order is no Keeper's. *)
let unnamed_vision_runtime_toml =
  no_image_runtime_toml ^ {|
[providers.p1]
protocol = "ollama-http"
endpoint = "https://p1.example/v1"

[runtime.orders.pictures]
steps = [{ service = "p1", model = "vision-a" }]

[runtime.services.p1.models.vision-a]
max-context = 4096
tools-support = false

[runtime.services.p1.models.vision-a.capabilities]
supports-image-input = true
|}

let init_runtime_or_fail path =
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error msg -> failwith ("Runtime.init_default failed: " ^ msg)
;;

let reset_runtime_to_no_image_fixture () =
  let path = Filename.temp_file "masc-vision-runtime-reset-" ".toml" in
  write_file path no_image_runtime_toml;
  Fun.protect
    ~finally:(fun () ->
      try Sys.remove path with
      | _ -> ())
    (fun () -> init_runtime_or_fail path)
;;

let runtime_config_stack = ref []

let with_temp_runtime_toml content f =
  let path = Filename.temp_file "masc-vision-runtime-" ".toml" in
  write_file path content;
  let previous_stack = !runtime_config_stack in
  runtime_config_stack := path :: previous_stack;
  Fun.protect
    ~finally:(fun () ->
      Fun.protect
        ~finally:(fun () ->
          try Sys.remove path with
          | _ -> ())
        (fun () ->
          runtime_config_stack := previous_stack;
          match previous_stack with
          | previous_path :: _ -> init_runtime_or_fail previous_path
          | [] -> reset_runtime_to_no_image_fixture ()))
    (fun () ->
      init_runtime_or_fail path;
      f ())

(* The browser fixture attaches its workers under its own runtime.toml, a
   codex-only config with no vision-capable HTTP fallback, and restores the
   caller's runtime state when it returns. A test that reads pixels through
   the vision reader inside that body re-establishes its vision runtime first:
   under the fixture's config the vision candidate set is empty, so the reader
   answers no image-capable runtime instead of calling the provider. *)
let reinit_vision_runtime_from_stack () =
  match !runtime_config_stack with
  | path :: _ -> init_runtime_or_fail path
  | [] -> ()

let vision_failover_runtime_toml =
  {|
[runtime]
default = "main"

[providers.p1]
protocol = "ollama-http"
endpoint = "https://p1.example/v1"

[providers.p2]
protocol = "ollama-http"
endpoint = "https://p2.example/v1"

[runtime.orders.main]
steps = [{ service = "p1", model = "vision-a" }]

[runtime.orders.vision-b]
steps = [{ service = "p2", model = "vision-b" }]

[runtime.services.p1.models.vision-a]
max-context = 4096
tools-support = false

[runtime.services.p1.models.vision-a.capabilities]
supports-image-input = true
supports-multimodal-inputs = true

[runtime.services.p2.models.vision-b]
max-context = 4096
tools-support = false

[runtime.services.p2.models.vision-b.capabilities]
supports-image-input = true
supports-multimodal-inputs = true
|}


let single_vision_runtime_toml =
  {|
[runtime]
default = "main"

[providers.p3]
protocol = "ollama-http"
endpoint = "https://p3.example/v1"

[runtime.orders.main]
steps = [{ service = "p3", model = "vision-c", temperature = 1.0 }]

[runtime.services.p3.models.vision-c]
max-context = 4096
tools-support = false

[runtime.services.p3.models.vision-c.capabilities]
supports-image-input = true
supports-multimodal-inputs = true
|}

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
    let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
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

let image_capable_vision_runtime_toml =
  {|
[runtime]
default = "main"

[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[runtime.orders.main]
steps = [{ service = "local", model = "vision" }]

[runtime.services.local.models.vision]
max-context = 4096
tools-support = false

[runtime.services.local.models.vision.capabilities]
supports-image-input = true
supports-multimodal-inputs = true
|}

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

let test_failed_vision_candidates_keep_private_response_evidence () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun base_path ->
      let replies = ["~private-first-response~"; {|{"text":42,"private":"~second-response~"}|}] in
      let calls = ref 0 in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
        let raw = List.nth replies !calls in
        incr calls;
        Ok (text_response raw)
      in
      let outcome = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        Vt.run_vision ~base_path ~complete ~tool_use_id:"original-image-call"
          ~trace_id:"original-image-trace" ~sw ~clock:env#clock ~net:env#net
          ~query:"describe" ~image:(readable "\x89PNG\r\n\x1a\nraw") ())) in
      let detail = match outcome with
        | Vt.Vo_invalid_structured_response detail -> detail
        | _ -> failwith "both invalid candidate responses must remain failures" in
      assert (!calls=2);
      assert (not (String.contains detail '~'));
      let directory = Masc.Structured_response_evidence.record_path ~base_path
          (Masc.Structured_response_evidence.invocation_id ()) |> Filename.dirname in
      let rows = Sys.readdir directory |> Array.to_list
        |> List.filter (fun name -> Filename.check_suffix name ".jsonl")
        |> List.map (fun name -> Fs_compat.load_file (Filename.concat directory name)
          |> Yojson.Safe.from_string) in
      assert (List.length rows=2);
      let rows = List.sort (fun a b ->
        Int.compare Yojson.Safe.Util.(member "attempt_index" a |> to_int)
          Yojson.Safe.Util.(member "attempt_index" b |> to_int)) rows in
      let first_invocation = assoc_string "invocation_id" (List.hd rows) in
      List.iteri (fun index row ->
        assert (assoc_string "raw_preview" row = List.nth replies index);
        assert (assoc_string "invocation_id" row = first_invocation);
        assert (assoc_string "runtime_id" row = List.nth ["p1.vision-a";"p2.vision-b"] index);
        assert (assoc_string "tool_use_id" row = "original-image-call");
        assert (assoc_string "trace_id" row = "original-image-trace")) rows;
      assert (String_util.contains_substring detail
        (assoc_string "evidence_id" (List.nth rows 1)))))
;;

let test_explicit_vision_runtime_selection () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-selected" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        let run selected response =
          let calls = ref [] in
          let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
            calls := config.Llm_provider.Provider_config.model_id :: !calls;
            response
          in
          let args = match artifact_args handle with
            | `Assoc fields -> `Assoc (("runtime_id", selected) :: fields)
            | _ -> failwith "artifact fixture must be an object"
          in
          let raw = Vt.handle ~complete ~sw ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env) ~meta ~args () in
          json_of_output raw, List.rev !calls
        in
        let json, calls = run (`String "p2.vision-b") (Ok (ok_response "selected reader")) in
        assert (calls = ["vision-b"]);
        assert (assoc_string "runtime_id" json = "p2.vision-b");
        assert (assoc_string "text" json = "selected reader");
        let json, calls = run (`String "p2.vision-b")
          (Error (Llm_provider.Http_error.HttpError
            { code = 500; body = Llm_provider.Http_error.Received "selected unavailable"; retry_after_header = None })) in
        assert (calls = ["vision-b"]);
        assert (assoc_string "error" json = "provider_error");
        List.iter (fun (selected, code) ->
          let json, calls = run selected (Ok (ok_response "must not run")) in
          assert (calls = []);
          assert (assoc_string "error" json = code))
          [`String "missing.vision", "invalid_request";
           `String "", "invalid_args"; `Int 1, "invalid_args"; `Null, "invalid_args"]))))

let test_retryable_provider_error_tries_next_runtime () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-failover" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let transient_labels =
        [ "runtime_id", "p1.vision-a"
        ; "result", "error"
        ; "reason", "transient_provider_error"
        ]
      in
      let ok_labels =
        [ "runtime_id", "p2.vision-b"
        ; "result", "ok"
        ; "reason", "provider_response"
        ]
      in
      let before_transient =
        metric_value Keeper_metrics.VisionCandidateAttempts
          ~labels:transient_labels
      in
      let before_ok =
        metric_value Keeper_metrics.VisionCandidateAttempts ~labels:ok_labels
      in
      let calls = ref 0 in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        incr calls;
        models := config.Llm_provider.Provider_config.model_id :: !models;
        if !calls = 1 then
          Error
            (Llm_provider.Http_error.HttpError
               { code = 500; body = Llm_provider.Http_error.Received "down"; retry_after_header = None })
        else Ok (ok_response "second runtime answered")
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
              ~args:(artifact_args handle)
              ()))
      in
      let json = json_of_output raw in
      assert (!calls = 2);
      assert (List.rev !models = [ "vision-a"; "vision-b" ]);
      assert (String.equal (assoc_string "text" json) "second runtime answered");
      assert (assoc_string "runtime_id" json = "p2.vision-b");
      assert (assoc_string "requested_model" json = "vision-b");
      assert (assoc_string "response_model" json = "vision-test-model");
      assert_metric_increment
        "vision_candidate transient_provider_error"
        before_transient
        (metric_value Keeper_metrics.VisionCandidateAttempts
           ~labels:transient_labels);
      assert_metric_increment
        "vision_candidate provider_response"
        before_ok
        (metric_value Keeper_metrics.VisionCandidateAttempts ~labels:ok_labels)))

(* 2026-09-12, msx-retro-mania: one candidate answered malformed JSON under
   json_object (unescaped quotes inside the string value) and the walk
   returned that reply as its final verdict -- the terminal composition
   above it killed the whole turn. A broken structured reply is as
   candidate-local as a length stop: which backends break JSON escaping
   differs per model, and the walk exists to move on. *)
let test_invalid_structured_response_tries_next_runtime () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-invalid-json-failover" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let invalid_labels =
        [ "runtime_id", "p1.vision-a"
        ; "result", "error"
        ; "reason", "invalid_structured_output"
        ]
      in
      let ok_labels =
        [ "runtime_id", "p2.vision-b"
        ; "result", "ok"
        ; "reason", "provider_response"
        ]
      in
      let before_invalid =
        metric_value Keeper_metrics.VisionCandidateAttempts
          ~labels:invalid_labels
      in
      let before_ok =
        metric_value Keeper_metrics.VisionCandidateAttempts ~labels:ok_labels
      in
      let calls = ref 0 in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
        incr calls;
        if !calls = 1 then Ok (text_response "not-json")
        else Ok (ok_response "second runtime answered")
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
              ~args:(artifact_args handle)
              ()))
      in
      let json = json_of_output raw in
      assert (!calls = 2);
      assert (String.equal (assoc_string "text" json) "second runtime answered");
      assert (assoc_string "runtime_id" json = "p2.vision-b");
      assert_metric_increment
        "vision_candidate invalid_structured_output"
        before_invalid
        (metric_value Keeper_metrics.VisionCandidateAttempts
           ~labels:invalid_labels);
      assert_metric_increment
        "vision_candidate provider_response"
        before_ok
        (metric_value Keeper_metrics.VisionCandidateAttempts
           ~labels:ok_labels)))

(* 2026-09-07: glm-coding.glm-4.6v answered HTTP 400 (max_tokens out of its
   range) and the walk stopped there, never reaching the local runtime behind
   it that takes the same pixels. A 400 is one binding's verdict, so the walk
   must advance -- and without the transient backoff, which is for outages. *)
let test_candidate_policy_error_tries_next_runtime () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-policy-failover" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let policy_labels =
        [ "runtime_id", "p1.vision-a"
        ; "result", "error"
        ; "reason", "candidate_policy_error"
        ]
      in
      let ok_labels =
        [ "runtime_id", "p2.vision-b"
        ; "result", "ok"
        ; "reason", "provider_response"
        ]
      in
      let before_policy =
        metric_value Keeper_metrics.VisionCandidateAttempts ~labels:policy_labels
      in
      let before_ok =
        metric_value Keeper_metrics.VisionCandidateAttempts ~labels:ok_labels
      in
      let calls = ref 0 in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        incr calls;
        models := config.Llm_provider.Provider_config.model_id :: !models;
        if !calls = 1 then
          Error
            (Llm_provider.Http_error.HttpError
               { code = 400
               ; body = Llm_provider.Http_error.Received "{\"error\":{\"code\":\"1210\",\"message\":\"max_tokens illegal\"}}"
               ; retry_after_header = None
               })
        else Ok (ok_response "second runtime answered")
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
              ~args:(artifact_args handle)
              ()))
      in
      let json = json_of_output raw in
      assert (!calls = 2);
      assert (List.rev !models = [ "vision-a"; "vision-b" ]);
      assert (String.equal (assoc_string "text" json) "second runtime answered");
      assert (assoc_string "runtime_id" json = "p2.vision-b");
      assert (assoc_string "requested_model" json = "vision-b");
      assert (assoc_string "response_model" json = "vision-test-model");
      assert_metric_increment
        "vision_candidate candidate_policy_error"
        before_policy
        (metric_value Keeper_metrics.VisionCandidateAttempts ~labels:policy_labels);
      assert_metric_increment
        "vision_candidate provider_response"
        before_ok
        (metric_value Keeper_metrics.VisionCandidateAttempts ~labels:ok_labels)))

(* A candidate whose account answered a hard quota rejection moves
   behind the live ones; a success on that account clears the observation. *)
let test_vision_candidates_follow_quota_window () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let now = Unix.gettimeofday () in
      let scope id =
        match Runtime.get_runtime_by_id id with
        | Some rt -> Runtime_instance.quota_scope_of_runtime rt
        | None -> failwith ("missing runtime " ^ id)
      in
      assert (Vt.vision_runtime_ids ~now = [ "p1.vision-a"; "p2.vision-b" ]);
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope:(scope "p1.vision-a");
      assert (Vt.vision_runtime_ids ~now = [ "p2.vision-b"; "p1.vision-a" ]);
      Runtime_quota_window.note_succeeded ~scope:(scope "p1.vision-a");
      assert (Vt.vision_runtime_ids ~now = [ "p1.vision-a"; "p2.vision-b" ])))

(* A 402 from the read walk is recorded on that account, the walk
   moves on at once, and the answering account is recorded as live. *)
let vision_standing_runtime id =
  match Runtime.get_runtime_by_id id with
  | Some runtime -> runtime
  | None -> Alcotest.fail ("missing vision runtime " ^ id)

let vision_has_rate (runtime : Runtime_instance.t) =
  match Runtime_candidate_backpressure.candidate_backpressure
    ~now:(Time_compat.now ()) ~candidate:runtime.candidate_backpressure with
  | Some {rate_limit=Some _; _} -> true
  | Some {rate_limit=None; _} | None -> false

let with_vision_standing ?(runtime_text=vision_failover_runtime_toml) f =
  with_temp_runtime_toml runtime_text (fun () ->
    Runtime_quota_window.reset_for_testing ();
    let a = vision_standing_runtime "p1.vision-a" in
    let b = vision_standing_runtime "p2.vision-b" in
    List.iter (fun (rt : Runtime_instance.t) ->
      Runtime_candidate_backpressure.note_candidate_success ~started_at:Float.infinity ~candidate:rt.candidate_backpressure) [a;b];
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        let run ?runtime_id ?exclude_runtime_ids complete =
          Vt.run_vision ?runtime_id ?exclude_runtime_ids ~complete ~sw
            ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env) ~query:"read the screenshot"
            ~image:(readable "\x89PNG\r\n\x1a\nraw") () in
        f ~a ~b ~run))))

let vision_rate_error = Llm_provider.Http_error.HttpError
  {code=429; body=Received {|{"error":{"retry_after":180}}|}; retry_after_header=Some 360.0}

let test_vision_dispatch_reads_existing_candidate_rate () =
  with_vision_standing (fun ~a ~b:_ ~run ->
    Runtime_candidate_backpressure.note_rate_limit ~candidate:a.candidate_backpressure
      ~retry_after:(Some 180.0);
    let calls = ref [] in
    let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
      calls := config.Llm_provider.Provider_config.model_id :: !calls;
      Ok (ok_response "available candidate answered") in
    ignore (run complete);
    Alcotest.(check (list string)) "actual dispatch skips the rate-limited head"
      ["vision-b"] (List.rev !calls);
    Alcotest.(check bool) "a different candidate's answer preserves head evidence" true (vision_has_rate a))

let test_vision_typed_quota_and_candidate_rate_have_distinct_scope () =
  let credentials = {|
[providers.p1.credentials]
type = "env"
key = "VISION_SHARED_TEST_KEY"
[providers.p2.credentials]
type = "env"
key = "VISION_SHARED_TEST_KEY"
|} in
  with_env "VISION_SHARED_TEST_KEY" "synthetic-no-network" (fun () ->
    with_vision_standing ~runtime_text:(vision_failover_runtime_toml ^ credentials)
      (fun ~a ~b ~run ->
        let scope = Runtime_instance.quota_scope_of_runtime a in
        Alcotest.(check bool) "fixture siblings share the quota owner" true
          (Runtime_quota_window.scope_equal scope (Runtime_instance.quota_scope_of_runtime b));
        let refusal error ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () = Error error in
        ignore (run ~runtime_id:a.id (refusal vision_rate_error));
        Alcotest.(check bool) "coarse 429 leaves shared account quota available" false
          (Runtime_quota_window.is_exhausted ~scope ~now:(Time_compat.now ()));
        Alcotest.(check bool) "coarse 429 affects only attempted candidate" false (vision_has_rate b);
        (* The 429's Retry-After holds [a] until it ends: choosing it by id
           does not call it. The typed quota cases below have to reach it, so the
           hold is cleared after that is checked. *)
        let must_not_call ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
          Alcotest.fail "a runtime held by its Retry-After was called" in
        (match run ~runtime_id:a.id must_not_call with
         | Vt.Vo_runtimes_held _ -> ()
         | _ -> Alcotest.fail "a runtime held by its Retry-After was not answered as held");
        Runtime_candidate_backpressure.note_candidate_success ~started_at:Float.infinity ~candidate:a.candidate_backpressure;
        List.iter (fun retry_after ->
          Runtime_quota_window.reset_for_testing ();
          let before = Time_compat.now () in
          ignore (run ~runtime_id:a.id (refusal (Llm_provider.Http_error.ProviderFailure
            {kind=Hard_quota {retry_after}; message="typed provider account refusal"})));
          let after = Time_compat.now () in
          Alcotest.(check bool) "typed quota reaches shared account" true
            (Runtime_quota_window.is_exhausted ~scope:(Runtime_instance.quota_scope_of_runtime b) ~now:after);
          match retry_after, Runtime_quota_window.active_until ~scope ~now:after with
          | None,None -> ()
          | Some seconds,Some reset ->
            Alcotest.(check bool) "typed provider duration is preserved as an absolute reset" true
              (reset >= before +. seconds && reset <= after +. seconds)
          | None,Some _ | Some _,None -> Alcotest.fail "typed quota reset was invented or lost")
          [None;Some 180.0]))

(* The image is not sent without the key of the account: the next account reads
   it. When the seat names that account alone, or no order and no seat names it
   and no other account reads images, the answer says why nobody does. So does
   the answer to a request for that account by its id. *)
let test_vision_goes_past_an_account_without_its_key () =
  with_vision_standing (fun ~a:_ ~b:_ ~run ->
    let path = match !runtime_config_stack with
      | path::_ -> path | [] -> Alcotest.fail "missing fixture config" in
    let called = ref [] in
    let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
      called := config.Llm_provider.Provider_config.model_id :: !called;
      Ok (ok_response "the next account answered") in
    let without_its_key = {|
[providers.p1.credentials]
type = "file"
path = "/nowhere/no-such-key"
|} in
    let run_on settings =
      write_file path settings;
      (match Runtime.init_default_degraded_report ~config_path:path with
       | Ok () -> ()
       | Error error -> Alcotest.fail error);
      run complete in
    (match run_on (vision_failover_runtime_toml ^ without_its_key) with
     | Vt.Vo_ok _ -> ()
     | _ -> Alcotest.fail "the next account did not read the image");
    List.iter (fun (settings, said) ->
      match run_on settings with
      | Vt.Vo_no_runtime why ->
        Alcotest.(check bool) ("the answer says why: " ^ why) true
          (String_util.contains_substring why said)
      | _ -> Alcotest.fail "the account without its key was asked to read the image")
      [ ( vision_failover_runtime_toml ^ without_its_key
          ^ "[runtime.media]\nvision_reader = { service = \"p1\", model = \"vision-a\" }\n"
        , "cannot: the API key file is missing" )
      ; ( unnamed_vision_runtime_toml ^ without_its_key
        , "can be called: p1.vision-a: the API key file is missing" ) ];
    (match run ~runtime_id:"p1.vision-a" complete with
     | Vt.Vo_invalid_request why ->
       Alcotest.(check string) "the account asked for by its id"
         "requested runtime cannot be called: the API key file is missing" why
     | _ -> Alcotest.fail "the account asked for by its id was not refused");
    Alcotest.(check (list string)) "nobody is asked without a key" ["vision-b"] !called)

let test_vision_inflight_rate_stays_on_frozen_candidate () =
  with_vision_standing (fun ~a ~b:_ ~run ->
    let rebound = ref None in
    let calls = ref [] in
    let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
      let model = config.Llm_provider.Provider_config.model_id in
      calls := model :: !calls;
      if String.equal model "vision-a" then (
        let path = match !runtime_config_stack with
          | path::_ -> path | [] -> Alcotest.fail "missing fixture config" in
        let updated = String.concat "https://rebound.example/v1"
          (Str.split_delim (Str.regexp_string "https://p1.example/v1") vision_failover_runtime_toml) in
        (match Runtime_config_commit.save_config_text ~runtime_config_path:path updated with
         | Ok _ -> () | Error detail -> Alcotest.fail detail);
        rebound := Some (vision_standing_runtime a.id);
        Error vision_rate_error)
      else Ok (ok_response "fallback answered old request") in
    ignore (run complete);
    Alcotest.(check (list string)) "frozen walk completes through its fallback" ["vision-a";"vision-b"] (List.rev !calls);
    let replacement = match !rebound with Some rt -> rt | None -> Alcotest.fail "catalog was not rebound" in
    Alcotest.(check bool) "rebound runtime owns a new candidate" false
      (a.candidate_backpressure == replacement.candidate_backpressure);
    Alcotest.(check bool) "old response records the actual old candidate" true (vision_has_rate a);
    Alcotest.(check bool) "old response does not mark replacement candidate" false (vision_has_rate replacement))

(* An image runtime whose provider stated a reset is not called before it. When
   every one waits, the tool names the earliest time instead of answering
   "no runtime". *)
let test_vision_every_runtime_held_answers_held () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      Runtime_quota_window.reset_for_testing ();
      Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
        let now = Unix.gettimeofday () in
        let hold id resets_at =
          Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
            ~scope:(Runtime_instance.quota_scope_of_runtime (vision_standing_runtime id))
            ~resets_at in
        let earliest = now +. 1800.0 in
        hold "p1.vision-a" (now +. 3600.0);
        hold "p2.vision-b" earliest;
        Alcotest.(check (list string)) "held runtimes are not walked" []
          (Vt.vision_runtime_ids ~now);
        let meta = make_meta "vision-every-runtime-held" in
        let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
        let calls = ref 0 in
        let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
          incr calls;
          Ok (ok_response "a held runtime answered") in
        let outcome, raw =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              let clock = Eio.Stdenv.clock env and net = Eio.Stdenv.net env in
              let outcome =
                Vt.run_vision ~complete ~sw ~clock ~net ~query:"read the screenshot"
                  ~image:(readable "\x89PNG\r\n\x1a\nraw") () in
              outcome, Vt.handle ~complete ~sw ~clock ~net ~meta ~args:(artifact_args handle) ()))
        in
        Alcotest.(check int) "no held runtime is called" 0 !calls;
        (match outcome with
         | Vt.Vo_runtimes_held { until } ->
           Alcotest.(check (float 0.0)) "the earliest stated reset" earliest until
         | _ -> Alcotest.fail "every runtime held was not answered as held");
        let json = json_of_output raw in
        Alcotest.(check string) "tool error names the hold" "runtimes_held"
          (assoc_string "error" json);
        Alcotest.(check string) "a hold is a dependency wait" "dependency_unavailable"
          (assoc_string "failure_class" json))))

(* A held runtime is not called by any path. Chosen by id, or left alone after
   the turn's spent runtimes, it answers the hold. A walk whose callable runtime
   fails ends on that runtime's failure: the held runtime gave no verdict to
   stand in for it, and a hold answered there would tell the reader to wait for
   days after one timeout. *)
let test_vision_held_runtime_is_not_called_by_any_path () =
  with_vision_standing (fun ~a ~b:_ ~run ->
    let a_reset = Unix.gettimeofday () +. 3600.0 in
    Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(Runtime_instance.quota_scope_of_runtime a) ~resets_at:a_reset;
    let calls = ref [] in
    let refuse ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
      calls := config.Llm_provider.Provider_config.model_id :: !calls;
      Error (Llm_provider.Http_error.HttpError
        { code = 400
        ; body = Received {|{"error":{"code":"1210","message":"max_tokens illegal"}}|}
        ; retry_after_header = None }) in
    let held label outcome =
      match outcome with
      | Vt.Vo_runtimes_held { until } -> Alcotest.(check (float 0.0)) label a_reset until
      | _ -> Alcotest.fail (label ^ ": the held runtime was not answered as held") in
    held "chosen by id" (run ~runtime_id:a.id refuse);
    held "left after the spent runtime" (run ~exclude_runtime_ids:[ "p2.vision-b" ] refuse);
    Alcotest.(check (list string)) "neither path calls the held runtime" [] !calls;
    (match run refuse with
     | Vt.Vo_provider _ -> ()
     | Vt.Vo_runtimes_held _ ->
       Alcotest.fail "a held runtime hid the callable runtime's failure"
     | _ -> Alcotest.fail "a failed walk did not end on the callable runtime's failure");
    Alcotest.(check (list string)) "only the callable runtime is called" [ "vision-b" ]
      (List.rev !calls))

let test_vision_402_marks_the_account_exhausted_and_moves_on () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      Runtime_quota_window.reset_for_testing ();
      Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
        let meta = make_meta "vision-402-failover" in
        let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
        let scope id =
          match Runtime.get_runtime_by_id id with
          | Some rt -> Runtime_instance.quota_scope_of_runtime rt
          | None -> failwith ("missing runtime " ^ id)
        in
        let calls = ref 0 in
        let models = ref [] in
        let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
          incr calls;
          models := config.Llm_provider.Provider_config.model_id :: !models;
          if !calls = 1 then
            Error
              (Llm_provider.Http_error.HttpError
                 { code = 402
                 ; body = Llm_provider.Http_error.Received "{\"error\":{\"message\":\"Insufficient Balance\"}}"
                 ; retry_after_header = None
                 })
          else Ok (ok_response "second account answered")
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
                ~args:(artifact_args handle)
                ()))
        in
        let json = json_of_output raw in
        assert (!calls = 2);
        assert (List.rev !models = [ "vision-a"; "vision-b" ]);
        assert (String.equal (assoc_string "text" json) "second account answered");
        let now = Unix.gettimeofday () in
        assert (Runtime_quota_window.is_exhausted ~scope:(scope "p1.vision-a") ~now);
        assert (not (Runtime_quota_window.is_exhausted ~scope:(scope "p2.vision-b") ~now));
        assert (Vt.vision_runtime_ids ~now = [ "p2.vision-b"; "p1.vision-a" ]))))

(* When every candidate answers 400 the walk still ends as a policy rejection
   carrying the last verdict, so a keeper learns the field, not "no runtime". *)
let test_policy_error_on_every_candidate_is_reported () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-policy-exhausted" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let calls = ref 0 in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
        incr calls;
        Error
          (Llm_provider.Http_error.HttpError
             { code = 400; body = Llm_provider.Http_error.Received "field refused"; retry_after_header = None })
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
              ~args:(artifact_args handle)
              ()))
      in
      let json = json_of_output raw in
      assert (!calls = 2);
      assert (String.equal (assoc_string "error" json) "provider_error");
      assert (String.equal (assoc_string "failure_class" json) "policy_rejection");
      assert (String_util.contains_substring (assoc_string "detail" json) "field refused")))

(* Mixed order: a 400 the walk moved past, then a 500 on the last candidate.
   The outcome is the last candidate's -- what ended the walk -- and the 400
   verdict lives on the candidate counter, not in the tool result. *)
let test_policy_error_then_transient_reports_the_last_candidate () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-policy-then-transient" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let calls = ref 0 in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
        incr calls;
        if !calls = 1 then
          Error
            (Llm_provider.Http_error.HttpError
               { code = 400; body = Llm_provider.Http_error.Received "field refused"; retry_after_header = None })
        else
          Error
            (Llm_provider.Http_error.HttpError
               { code = 500; body = Llm_provider.Http_error.Received "down"; retry_after_header = None })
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
              ~args:(artifact_args handle)
              ()))
      in
      let json = json_of_output raw in
      assert (!calls = 2);
      assert (String.equal (assoc_string "error" json) "provider_error");
      assert (String.equal (assoc_string "failure_class" json) "dependency_unavailable");
      assert (String_util.contains_substring (assoc_string "detail" json) "down")))

let test_capacity_failover_preserves_image () =
  let errors =
    [ Llm_provider.Http_error.ProviderFailure
        { kind = Llm_provider.Http_error.Context_overflow { limit = Some 4096 }
        ; message = "image context exceeds this candidate"
        }
    ; Llm_provider.Http_error.HttpError
        { code = 413; body = Llm_provider.Http_error.Received "payload refused"; retry_after_header = None }
    ]
  in
  List.iter
    (fun error ->
      with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
        let calls = ref [] in
        let first_messages = ref None in
        let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages ?tools:_ () =
          calls := config.Llm_provider.Provider_config.model_id :: !calls;
          match !first_messages with
          | None ->
            first_messages := Some messages;
            Error error
          | Some original ->
            assert (messages = original);
            assert
              (List.exists
                 (fun (message : Llm_provider.Types.message) ->
                   List.exists
                     (function Llm_provider.Types.Image _ -> true | _ -> false)
                     message.content)
                 messages);
            Ok (ok_response "image read on the next runtime")
        in
        let outcome =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Vt.run_vision ~complete ~sw
                ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
                ~query:"read the screenshot" ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
        in
        assert (List.rev !calls = [ "vision-a"; "vision-b" ]);
        (match outcome with
           | Vt.Vo_ok reading ->
             assert (reading.text = "image read on the next runtime");
             assert (reading.runtime_id = "p2.vision-b");
             assert (reading.requested_model = "vision-b");
             assert (reading.response_model = "vision-test-model")
           | _ -> failwith "expected successful fallback reading")))
    errors

let test_capacity_exhaustion_retains_size_failure () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    let calls = ref 0 in
    let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
      incr calls;
      Error
        (Llm_provider.Http_error.HttpError
           { code = 413; body = Llm_provider.Http_error.Received "payload refused"; retry_after_header = None })
    in
    let outcome =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.run_vision ~complete ~sw
            ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
            ~query:"read the screenshot" ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
    in
    assert (!calls = 2);
    match outcome with
    | Vt.Vo_provider { failure_class = Tool_result.Runtime_failure; detail } ->
      assert (String_util.contains_substring detail "413")
    | _ -> failwith "exhausted image capacity must remain a visible runtime failure")

let test_candidate_failover_is_not_cut_off_by_local_deadline () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-deadline-provider-error" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let calls = ref 0 in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        incr calls;
        models := config.Llm_provider.Provider_config.model_id :: !models;
        Error
          (Llm_provider.Http_error.HttpError
             { code = 500; body = Llm_provider.Http_error.Received "down"; retry_after_header = None })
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
              ~args:(artifact_args handle)
              ()))
      in
      let json = json_of_output raw in
      assert (!calls = 2);
      assert (List.rev !models = [ "vision-a"; "vision-b" ]);
      assert (String.equal (assoc_string "error" json) "provider_error");
      assert (String.equal (assoc_string "failure_class" json) "dependency_unavailable")))

(* A 401 is one binding's key being refused; the next candidate carries its
   own key. It used to end the walk after one call. *)
let test_credential_error_tries_next_runtime () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-credential-failover" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let policy_labels =
        [ "runtime_id", "p1.vision-a"
        ; "result", "error"
        ; "reason", "candidate_policy_error"
        ]
      in
      let before_policy =
        metric_value Keeper_metrics.VisionCandidateAttempts ~labels:policy_labels
      in
      let calls = ref 0 in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        incr calls;
        models := config.Llm_provider.Provider_config.model_id :: !models;
        if !calls = 1 then
          Error
            (Llm_provider.Http_error.HttpError
               { code = 401; body = Llm_provider.Http_error.Received "bad credentials"; retry_after_header = None })
        else Ok (ok_response "second runtime answered")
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
              ~args:(artifact_args handle)
              ()))
      in
      let json = json_of_output raw in
      assert (!calls = 2);
      assert (List.rev !models = [ "vision-a"; "vision-b" ]);
      assert (String.equal (assoc_string "text" json) "second runtime answered");
      assert (assoc_string "runtime_id" json = "p2.vision-b");
      assert (assoc_string "requested_model" json = "vision-b");
      assert (assoc_string "response_model" json = "vision-test-model");
      assert_metric_increment
        "vision_candidate candidate_policy_error (401)"
        before_policy
        (metric_value Keeper_metrics.VisionCandidateAttempts ~labels:policy_labels)))

let test_accept_rejected_advances_to_the_next_candidate () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-accept-rejected" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let calls = ref 0 in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        incr calls;
        models := config.Llm_provider.Provider_config.model_id :: !models;
        Error
          (Llm_provider.Http_error.AcceptRejected
             { reason = "provider rejected the image" })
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
              ~args:(artifact_args handle)
              ()))
      in
      let json = json_of_output raw in
      (* A refusal made before any call is this candidate's verdict, so the
         walk visits the next one; when every candidate refuses, the last
         refusal is the outcome. *)
      assert (!calls = 2);
      assert (List.rev !models = [ "vision-a"; "vision-b" ]);
      assert (String.equal (assoc_string "error" json) "provider_error");
      assert (String.equal (assoc_string "failure_class" json) "policy_rejection")))

let test_accept_rejected_first_candidate_lets_the_second_answer () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-accept-rejected-then-answer" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let models = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        let model = config.Llm_provider.Provider_config.model_id in
        models := model :: !models;
        if String.equal model "vision-a"
        then
          Error
            (Llm_provider.Http_error.AcceptRejected
               { reason = "reasoning effort is not accepted by this candidate" })
        else Ok (ok_response "the second candidate answered")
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
              ~args:(artifact_args handle)
              ()))
      in
      let json = json_of_output raw in
      assert (List.rev !models = [ "vision-a"; "vision-b" ]);
      assert (String.equal (assoc_string "text" json) "the second candidate answered")))

let test_eager_eviction_reason_preserves_typed_outcome () =
  let reason = Vi.eager_read_eviction_reason_of_outcome in
  assert (reason (Vt.outcome_of_response ~runtime_id:"test.vision" ~requested_model:"vision-test" (ok_response "text")) = None);
  assert (reason Vt.Vo_empty = Some "eager_empty");
  assert (reason Vt.Vo_truncated = Some "eager_truncated");
  assert (reason Vt.Vo_timeout = Some "eager_timeout");
  assert (reason (Vt.Vo_no_runtime "missing") = Some "eager_no_runtime");
  assert (reason (Vt.Vo_runtimes_held { until = 0.0 }) = Some "eager_runtimes_held");
  assert (reason (Vt.Vo_invalid_request "bad") = Some "eager_invalid_request");
  assert
    (reason (Vt.Vo_invalid_structured_response "bad json")
     = Some "eager_invalid_structured_response");
  assert
    (reason
       (Vt.Vo_provider { failure_class = Tool_result.Runtime_failure; detail = "boom" })
     = Some "eager_provider_error")

let test_delegate_eager_eviction_stores_image_and_removes_inline_block () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-ingest-delegate" in
    let bytes = "\x89PNG\r\n\x1a\ninline-image" in
    let metric_labels =
      [ "mode", "eager"; "result", "ok"; "reason", "stored_unread" ]
    in
    let before =
      metric_value Keeper_metrics.VisionIngestEvictions ~labels:metric_labels
    in
    let media_store = Agent_core.History.Memory_store.create () in
    let stored =
      match media_store.put ~media_type:"image/png" ~raw:bytes with
      | Ok stored -> stored
      | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))
    in
    let blocks =
      [ Agent_core.Types.Text "before"
      ; Agent_core.Types.Image
          { media_type = "image/png"; source = Agent_core.Types.Stored stored }
      ; Agent_core.Types.Text "after"
      ]
    in
    match
      (Vi.fallback_projector ~media_store ~keeper_name () ~mode:Vi.Eager blocks).blocks
    with
    | [ Agent_core.Types.Text "before"
      ; Agent_core.Types.Text placeholder
      ; Agent_core.Types.Text "after"
      ] ->
      assert (String_util.contains_substring placeholder "[image artifact:");
      assert (String_util.contains_substring placeholder "media_type:image/png");
      assert (String_util.contains_substring placeholder "not yet read");
      assert
        (String_util.contains_substring placeholder
           "call keeper_analyze_image to read it");
      let handle = artifact_handle_of_placeholder placeholder in
      (match
         Vt.load_artifact
           ~dir:(Vt.vision_store_dir ~keeper_name ())
           (Store.of_string handle)
       with
       | Ok stored -> assert (String.equal stored bytes)
       | Error msg -> failwith (Store.load_error_to_string msg));
      assert_metric_increment
        "vision_ingest stored_unread"
        before
        (metric_value Keeper_metrics.VisionIngestEvictions ~labels:metric_labels)
    | _ -> failwith "delegate eviction should replace the image with text")

let test_fallback_projection_preserves_artifacts_and_caches_each_mode () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-fallback-projection" in
    let bytes = "\x89PNG\r\n\x1a\noriginal-image" in
    let media_store = Agent_core.History.Memory_store.create () in
    let image =
      match media_store.put ~media_type:"image/png" ~raw:bytes with
      | Ok stored ->
        Agent_core.Types.Image { media_type = "image/png"; source = Agent_core.Types.Stored stored }
      | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))
    in
    let nested =
      Agent_core.Types.ToolResult
        { tool_use_id = "read-screen"; content = "screenshot"
        ; outcome = Agent_core.Types.Tool_succeeded; json = None
        ; content_blocks = Some [ image ] }
    in
    let original = [ Agent_core.Types.Text "inspect"; image; nested ] in
    let canonical_before = original in
    let project = Vi.fallback_projector ~media_store ~keeper_name () in
    let labels = [ "mode", "eager"; "result", "ok"; "reason", "stored_unread" ] in
    let before = metric_value Keeper_metrics.VisionIngestEvictions ~labels in
    let projected = project ~mode:Vi.Eager original in
    assert (projected.delegated_images = 2);
    assert (project ~mode:Vi.Eager original = projected);
    assert_metric_increment "repeated and nested image reads cached" before
      (metric_value Keeper_metrics.VisionIngestEvictions ~labels);
    let assert_stored = function
      | Agent_core.Types.Text placeholder ->
        let handle = artifact_handle_of_placeholder placeholder |> Store.of_string in
        (match Vt.load_artifact ~dir:(Vt.vision_store_dir ~keeper_name ()) handle with
         | Ok stored -> assert (stored = bytes)
         | Error error -> failwith (Store.load_error_to_string error))
      | _ -> failwith "fallback image must carry its durable artifact"
    in
    (match projected.blocks with
     | [ Agent_core.Types.Text "inspect"; direct
       ; Agent_core.Types.ToolResult
           { content_blocks = Some [ nested ]; content = "screenshot"; _ } ] ->
       assert_stored direct;
       assert (direct = nested)
     | _ -> failwith "fallback must preserve nested tool result structure");
    let labels = [ "mode", "store_only"; "result", "ok"; "reason", "stored" ] in
    let before = metric_value Keeper_metrics.VisionIngestEvictions ~labels in
    let historical = project ~mode:Vi.Store_only [ image; nested ] in
    assert (project ~mode:Vi.Store_only [ image; nested ] = historical);
    assert_metric_increment "historical duplicate image stored once" before
      (metric_value Keeper_metrics.VisionIngestEvictions ~labels);
    (match historical.blocks with
     | direct :: _ -> assert_stored direct
     | [] -> failwith "historical image lost");
    assert (original = canonical_before);
    assert
      (Runtime_agent.For_testing.required_modalities_of_content_blocks original
       = [ "image" ]))

(* Each delegation must avoid the candidates this walk already tried (#34829). *)
let test_fallback_read_receives_the_walks_excluded_runtimes () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-fallback-exclusion" in
    let bytes = "\x89PNG\r\n\x1a\nexclusion-fixture" in
    let media_store = Agent_core.History.Memory_store.create () in
    let image =
      match media_store.put ~media_type:"image/png" ~raw:bytes with
      | Ok stored ->
        Agent_core.Types.image_block ~media_type:"image/png" ~source:(Agent_core.Types.Stored stored)
      | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))
    in
    let seen = ref [] in
    let read ~exclude_runtime_ids (_ : Vt.readable_image) =
      seen := exclude_runtime_ids :: !seen;
      Some (Ok "reading")
    in
    let project =
      Vi.For_testing.fallback_projector ~media_store
        ~exclude_runtime_ids:[ "glm-coding.glm-5.3"; "deepseek.deepseek-v4-flash" ]
        ~read ~keeper_name ()
    in
    ignore (project ~mode:Vi.Eager [ image ]);
    match !seen with
    | [ ids ] ->
      assert (ids = [ "glm-coding.glm-5.3"; "deepseek.deepseek-v4-flash" ])
    | other ->
      failwith
        (Printf.sprintf "expected one delegated read, got %d" (List.length other)))

let test_fallback_semantic_read_is_cached_after_completion () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-fallback-read" in
    let bytes = "\x89PNG\r\n\x1a\nsemantic-reading-fixture" in
    let image = Agent_core.Types.image_block ~media_type:"image/png"
        ~source:((stored_source ~media_type:"image/png" bytes)) in
    let calls = ref 0 in
    let read ~exclude_runtime_ids:_ (image : Vt.readable_image) =
      incr calls;
      assert (String.equal image.bytes bytes);
      Some (Ok "The screenshot says deployment failed, code 413.")
    in
    let project = Vi.For_testing.fallback_projector ~media_store:test_media_store ~read ~keeper_name () in
    let first = project ~mode:Vi.Eager [ image; image ] in
    assert (!calls = 1 && first.delegated_images = 2);
    assert (project ~mode:Vi.Eager [ image; image ] = first);
    assert (!calls = 1);
    (match first.blocks with
     | [ Agent_core.Types.Text reading; repeated ] ->
       assert (repeated = Agent_core.Types.Text reading);
       assert (String_util.contains_substring reading "deployment failed, code 413");
       let handle = artifact_handle_of_placeholder reading |> Store.of_string in
       (match Vt.load_artifact ~dir:(Vt.vision_store_dir ~keeper_name ()) handle with
        | Ok original -> assert (original = bytes)
        | Error detail -> failwith (Store.load_error_to_string detail))
     | _ -> failwith "semantic fallback lost its reading or artifact");
    let history = project ~mode:Vi.Store_only [ image ] in
    assert (!calls = 1);
    (match history.blocks with
     | [ Agent_core.Types.Text reference ] ->
       assert (String_util.contains_substring reference "artifact:");
       assert (not (String_util.contains_substring reference "image read:"))
     | _ -> failwith "checkpoint projection must preserve an unread artifact"))

let test_failed_read_keeps_its_artifact_and_the_next_image_is_read () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-independent-readings" in
    let before = "\x89PNG\r\n\x1a\nbefore" and after = "\x89PNG\r\n\x1a\nafter" in
    let image bytes =
      let media_type = "image/png" in
      Agent_core.Types.image_block ~media_type ~source:(stored_source ~media_type bytes)
    in
    let reads = ref [] in
    let excluded = [ "primary.text_model" ] in
    let observation = "After: build 412 is running." in
    let read ~exclude_runtime_ids (source : Vt.readable_image) =
      assert (exclude_runtime_ids = excluded);
      reads := source.bytes :: !reads;
      if String.equal source.bytes before then Some (Error "eager_timeout")
      else Some (Ok observation)
    in
    let project = Vi.For_testing.fallback_projector ~media_store:test_media_store
        ~exclude_runtime_ids:excluded ~read ~keeper_name () in
    let subject = [image before; image after; image before] in
    let result = project ~mode:Vi.Eager subject in
    assert (project ~mode:Vi.Eager subject = result);
    assert (List.rev !reads = [before; after]);
    let original text =
      let handle = artifact_handle_of_placeholder text |> Store.of_string in
      match Vt.load_artifact ~dir:(Vt.vision_store_dir ~keeper_name ()) handle with
      | Ok bytes -> bytes
      | Error error -> failwith (Store.load_error_to_string error)
    in
    match result.blocks with
    | [Agent_core.Types.Text failed; Agent_core.Types.Text read; repeated] ->
      assert (String.equal (original failed) before);
      assert (String.equal (original read) after);
      assert (String_util.contains_substring read observation);
      assert (not (String_util.contains_substring failed observation));
      assert (repeated = Agent_core.Types.Text failed)
    | _ -> failwith "one unread image suppressed the other image or lost its reference")

let test_cancelled_fallback_read_can_retry_without_cached_failure () =
  with_temp_base (fun _ ->
    let keeper_name = "vision-fallback-cancellation" in
    let image = Agent_core.Types.image_block ~media_type:"image/png"
        ~source:((stored_source ~media_type:"image/png" "\x89PNG\r\n\x1a\nretry-fixture")) in
    let cancelled = Eio.Cancel.Cancelled (Failure "cancel image reading") in
    let calls = ref 0 in
    let read ~exclude_runtime_ids:_ (_ : Vt.readable_image) =
      incr calls;
      if !calls = 1 then raise cancelled;
      Some (Ok "The retried image contains a green checkmark.")
    in
    let project = Vi.For_testing.fallback_projector ~media_store:test_media_store ~read ~keeper_name () in
    (try
       ignore (project ~mode:Vi.Eager [ image ]);
       failwith "cancelled reading unexpectedly produced a projection"
     with
     | Eio.Cancel.Cancelled _ as observed -> assert (observed == cancelled));
    let retried = project ~mode:Vi.Eager [ image ] in
    assert (!calls = 2);
    (match retried.blocks with
     | [ Agent_core.Types.Text reading ] ->
       assert (String_util.contains_substring reading "green checkmark")
     | _ -> failwith "retry did not complete the semantic reading");
    assert (project ~mode:Vi.Eager [ image ] = retried);
    assert (!calls = 2))

let with_image_walk ?(settings = vision_failover_runtime_toml) f =
  with_temp_runtime_toml settings @@ fun () ->
  with_temp_base @@ fun base_path ->
  Runtime_quota_window.reset_for_testing ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing @@ fun () ->
  List.iter (fun id ->
    let rt = vision_standing_runtime id in
    Runtime_candidate_standing.observe
      ~candidate:(Some rt.candidate_backpressure)
      ~quota_scope:(Some (Runtime_instance.quota_scope_of_runtime rt))
      (Runtime_candidate_standing.Answered { started_at = Some Float.infinity }))
    ["p1.vision-a"; "p2.vision-b"];
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env and net = Eio.Stdenv.net env in
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
    (fun () -> f ~base_path ~sw ~clock ~net)

let walk_image n =
  let media_type = "image/png" in
  let bytes = Printf.sprintf "\x89PNG\r\n\x1a\nimage-%d" n in
  Agent_core.Types.image_block ~media_type ~source:(stored_source ~media_type bytes)

let test_answer_retries_share_only_this_walks_successes () =
  with_image_walk @@ fun ~base_path ~sw:_ ~clock:_ ~net:_ ->
  let calls = ref 0 in
  let complete ~sw:_ ~clock:_ ~net:_ ~config:_ ~messages:_ ?tools:_ () =
    incr calls;
    Ok (ok_response (Printf.sprintf "observation %d" !calls))
  in
  let walk keeper_name =
    Vi.projectors_for_walk ~base_path ~media_store:test_media_store ~keeper_name ~complete ()
  in
  let images = List.init 5 walk_image in
  let first_attempt = ["text.a"] in
  let retries = [["text.b"; "text.a"]; ["text.c"; "text.b"; "text.a"]] in
  let exclusions = first_attempt :: retries in
  let keeper = "image-walk" in
  (* Control: each candidate owns a new reader, as before. *)
  List.iter (fun exclude_runtime_ids ->
    ignore (walk keeper ~exclude_runtime_ids ~mode:Vi.Eager images)) exclusions;
  Alcotest.(check int) "independent readers each read every image"
    (List.length images * List.length exclusions) !calls;
  calls := 0;
  let attempt = walk keeper in
  let first = attempt ~exclude_runtime_ids:first_attempt ~mode:Vi.Eager images in
  List.iter (fun exclude_runtime_ids ->
    let retry = attempt ~exclude_runtime_ids ~mode:Vi.Eager (List.rev images) in
    Alcotest.(check bool) "each reading follows its image after reordering"
      true (retry.blocks = List.rev first.blocks)) retries;
  let past = attempt ~exclude_runtime_ids:[] ~mode:Vi.Store_only images in
  Alcotest.(check bool) "history gets references, never eager readings"
    true (past.blocks <> first.blocks);
  Alcotest.(check int) "one provider call per distinct current image"
    (List.length images) !calls;
  let next = walk keeper ~exclude_runtime_ids:[] ~mode:Vi.Eager images in
  Alcotest.(check bool) "another turn acquires new readings" true (next.blocks <> first.blocks);
  ignore (walk "another-keeper" ~exclude_runtime_ids:[] ~mode:Vi.Eager images);
  Alcotest.(check int) "each turn and Keeper has its own reader"
    (3 * List.length images) !calls

let test_partial_walk_retries_unfinished_images () =
  with_image_walk @@ fun ~base_path ~sw:_ ~clock:_ ~net:_ ->
  let calls = ref 0 in
  let complete ~sw:_ ~clock:_ ~net:_ ~config:_ ~messages:_ ?tools:_ () =
    incr calls;
    match !calls with
    | 2 -> Ok { (ok_response "partial") with stop_reason = Agent_core.Types.MaxTokens }
    | 3 -> raise (Eio.Cancel.Cancelled (Failure "cancelled read"))
    | _ -> Ok (ok_response (Printf.sprintf "reading %d" !calls))
  in
  let walk = Vi.projectors_for_walk ~base_path ~media_store:test_media_store
      ~keeper_name:"partial-walk" ~complete () in
  let project () =
    walk ~exclude_runtime_ids:["p2.vision-b"] ~mode:Vi.Eager [walk_image 0; walk_image 1]
  in
  let first = project () in
  (match project () with
   | exception Eio.Cancel.Cancelled _ -> ()
   | _ -> Alcotest.fail "cancellation was swallowed");
  let recovered = project () in
  Alcotest.(check int) "a cut and then a cancelled read both retry" 4 !calls;
  (match first.blocks, recovered.blocks with
   | [a; failed], [same_a; b] ->
     Alcotest.(check bool) "only the failed image is read again" true
       (a = same_a && failed <> b)
   | _ -> Alcotest.fail "a picture disappeared");
  Alcotest.(check bool) "recovered readings survive the next retry" true
    (project () = recovered);
  Alcotest.(check int) "no further call after recovery" 4 !calls

let test_reuse_respects_reader_choice_and_holds () =
  with_image_walk @@ fun ~base_path ~sw ~clock ~net ->
  let calls = ref [] in
  let complete ~sw:_ ~clock:_ ~net:_ ~config ~messages:_ ?tools:_ () =
    let model = config.Llm_provider.Provider_config.model_id in
    calls := model :: !calls;
    Ok (ok_response model)
  in
  let read = Vt.reader_for_walk ~base_path ~complete () in
  let image = readable "\x89PNG\r\n\x1a\nchoice" in
  let ask exclude_runtime_ids = read ~sw ~clock ~net ~query:"observe" ~image ~exclude_runtime_ids in
  let expect runtime_id excluded =
    match ask excluded with
    | Vt.Vo_ok reading -> Alcotest.(check string) "chosen reader" runtime_id reading.runtime_id
    | _ -> Alcotest.fail "eligible reader did not answer"
  in
  let a = "p1.vision-a" and b = "p2.vision-b" in
  expect a [];
  expect b [a];
  (match Vt.run_vision ~base_path ~complete ~sw ~clock ~net ~runtime_id:a
           ~query:"observe" ~image () with
   | Vt.Vo_ok _ -> ()
   | _ -> Alcotest.fail "standalone read was refused");
  (match ask [a; b] with
   | Vt.Vo_no_runtime _ -> ()
   | _ -> Alcotest.fail "a spent reader supplied an answer");
  let hold id =
    Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(Runtime_instance.quota_scope_of_runtime (vision_standing_runtime id))
      ~resets_at:(Eio.Time.now clock +. 3600.)
  in
  hold a;
  expect b [];
  hold b;
  (match ask [] with
   | Vt.Vo_runtimes_held _ -> ()
   | _ -> Alcotest.fail "a held reader supplied an answer");
  Alcotest.(check (list string)) "eligible readers reuse only in their own walk"
    ["vision-a"; "vision-b"; "vision-a"] (List.rev !calls)

let test_failed_reader_still_precedes_saved_fallback () =
  with_image_walk @@ fun ~base_path ~sw ~clock ~net ->
  let calls = ref [] in
  let complete ~sw:_ ~clock:_ ~net:_ ~config ~messages:_ ?tools:_ () =
    let model = config.Llm_provider.Provider_config.model_id in
    calls := model :: !calls;
    if String.equal model "vision-a" then
      Ok { (ok_response "partial") with stop_reason = Agent_core.Types.MaxTokens }
    else Ok (ok_response "second reader")
  in
  let read = Vt.reader_for_walk ~base_path ~complete () in
  let ask () =
    match read ~sw ~clock ~net ~query:"observe" ~exclude_runtime_ids:[]
            ~image:(readable "\x89PNG\r\n\x1a\nordered") with
    | Vt.Vo_ok reading ->
      Alcotest.(check string) "the fallback answered" "p2.vision-b" reading.runtime_id
    | _ -> Alcotest.fail "fallback did not read"
  in
  ask ();
  ask ();
  Alcotest.(check (list string)) "the first reader retries before reuse of the second"
    ["vision-a"; "vision-b"; "vision-a"] (List.rev !calls)

let test_reuse_rechecks_pinned_account_and_prompt () =
  let pinned = vision_failover_runtime_toml ^ {|
[runtime.media]
vision_reader = { service = "p1", model = "vision-a" }
|} in
  let settings = pinned ^ {|
[providers.p1.credentials]
type = "env"
key = "MASC_TEST_VISION_WALK_KEY"
|} in
  with_env "MASC_TEST_VISION_WALK_KEY" "fixture-first" @@ fun () ->
  with_image_walk ~settings @@ fun ~base_path ~sw ~clock ~net ->
  let calls = ref [] in
  let complete ~sw:_ ~clock:_ ~net:_ ~config ~messages:_ ?tools:_ () =
    calls := config.Llm_provider.Provider_config.model_id :: !calls;
    Ok (ok_response (string_of_int (List.length !calls)))
  in
  let read = Vt.reader_for_walk ~base_path ~complete () in
  let image = readable "\x89PNG\r\n\x1a\naccount" in
  let ask () = read ~sw ~clock ~net ~query:"observe" ~image ~exclude_runtime_ids:[] in
  let answer () = match ask () with
    | Vt.Vo_ok reading -> reading.text
    | _ -> Alcotest.fail "pinned reader did not answer"
  in
  let first = answer () in
  Alcotest.(check string) "same prompt and account" first (answer ());
  with_managed_prompt Prompt_names.keeper_vision_request_header "changed instructions" (fun () ->
    Alcotest.(check bool) "new guidance requires a new reading" true (answer () <> first));
  with_env "MASC_TEST_VISION_WALK_KEY" "fixture-second" (fun () ->
    reinit_vision_runtime_from_stack ();
    Alcotest.(check bool) "same runtime id with a new account" true (answer () <> first));
  let path = match !runtime_config_stack with
    | path :: _ -> path | [] -> Alcotest.fail "missing fixture config" in
  write_file path (pinned ^ {|
[providers.p1.credentials]
type = "file"
path = "/nowhere/no-such-key"
|});
  (match Runtime.init_default_degraded_report ~config_path:path with
   | Ok () -> () | Error detail -> Alcotest.fail detail);
  (match ask () with
   | Vt.Vo_no_runtime _ -> ()
   | _ -> Alcotest.fail "a pinned reader without its key supplied an answer");
  Alcotest.(check (list string)) "no old account result and no unchosen provider"
    ["vision-a"; "vision-a"; "vision-a"] (List.rev !calls)

let test_vision_candidate_cancellation_does_not_failover () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    let calls = ref 0 in
    let cancelled = Eio.Cancel.Cancelled (Failure "cancel vision candidate") in
    let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
      incr calls;
      raise cancelled
    in
    (try
       Eio_main.run (fun env ->
         Eio.Switch.run (fun sw ->
           ignore (Vt.run_vision ~complete ~sw ~clock:env#clock ~net:env#net
                     ~query:"inspect" ~image:(readable "\x89PNG\r\n\x1a\nprovider-cancel") ())));
       failwith "provider cancellation was swallowed"
     with
     | Eio.Cancel.Cancelled _ as observed -> assert (observed == cancelled));
    assert (!calls = 1))

(* Verdict vrf-5378dc2e (2026-09-14): the join must be readable from the
   ledger itself, not from the caller's narrative. Every candidate arm opens
   with a start row and closes with its attempt row, both carrying the
   parent call's tool_use_id/trace_id. *)
let vision_candidate_rows () =
  match Masc.Keeper_tool_call_log.read_recent ~keeper_name:"system" ~n:50 () with
  | Ok rows ->
    List.filter_map
      (fun row ->
        match Yojson.Safe.Util.member "tool" row with
        | `String "vision_candidate" -> Some row
        | _ -> None)
      rows
  | Error (Masc.Keeper_tool_call_log.Index_unavailable detail) ->
    failwith ("tool call index unavailable: " ^ detail)

let row_input_fields row =
  match Yojson.Safe.Util.member "input" row with
  | `Assoc fields -> fields
  | other ->
    failwith ("vision_candidate input is not an object: " ^ Yojson.Safe.to_string other)

let row_string_field key fields =
  match List.assoc_opt key fields with
  | Some (`String s) -> s
  | _ -> failwith ("vision_candidate input missing string field: " ^ key)

let row_int_field key fields =
  match List.assoc_opt key fields with
  | Some (`Int i) -> i
  | _ -> failwith ("vision_candidate input missing int field: " ^ key)

let row_top_string row key =
  match Yojson.Safe.Util.member key row with
  | `String s -> s
  | _ -> failwith ("vision_candidate row missing " ^ key)

let row_duration_ms row =
  Yojson.Safe.Util.(member "duration_ms" row |> to_number)

let with_candidate_row_ledger f =
  with_temp_base (fun base ->
    Masc.Keeper_tool_call_log.reset_for_testing ();
    Masc.Keeper_tool_call_log.init ~base_path:base ();
    Fun.protect
      ~finally:(fun () -> Masc.Keeper_tool_call_log.reset_for_testing ())
      f)

let test_candidate_rows_join_parent_tool_call () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_candidate_row_ledger (fun () ->
      with_env "MASC_KEEPER_VISION_CANDIDATE_BACKOFF_BASE_SEC" "0" (fun () ->
        let calls = ref 0 in
        let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
          incr calls;
          if !calls = 1 then
            Error
              (Llm_provider.Http_error.HttpError
                 { code = 500; body = Llm_provider.Http_error.Received "down"; retry_after_header = None })
          else Ok (ok_response "second runtime answered")
        in
        let outcome =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
                ~net:(Eio.Stdenv.net env) ~tool_use_id:"call-vision-join"
                ~trace_id:"trace-vision-join" ~query:"read the screenshot"
                ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
        in
        (match outcome with
         | Vt.Vo_ok reading -> assert (reading.runtime_id = "p2.vision-b")
         | _ -> failwith "expected the walk to reach the second candidate");
        let rows = vision_candidate_rows () in
        assert (List.length rows = 4);
        let events =
          List.map
            (fun row -> row_input_fields row |> row_string_field "result")
            rows
        in
        assert (events = [ "started"; "error"; "started"; "ok" ]);
        List.iter
          (fun row ->
            assert (row_top_string row "tool_use_id" = "call-vision-join");
            assert (row_top_string row "trace_id" = "trace-vision-join"))
          rows;
        match rows with
        | [ start_a; error_a; start_b; ok_b ] ->
          assert (row_top_string start_a "record_kind" = "lifecycle_event");
          assert (row_top_string error_a "record_kind" = "lifecycle_event");
          assert (row_top_string error_a "wire_outcome" = "error");
          assert (row_top_string start_b "record_kind" = "lifecycle_event");
          assert (row_top_string ok_b "record_kind" = "lifecycle_event");
          assert (row_top_string ok_b "wire_outcome" = "ok");
          assert
            (row_string_field "runtime_id" (row_input_fields start_a)
             = "p1.vision-a");
          assert (row_int_field "attempt_index" (row_input_fields start_a) = 0);
          assert
            (row_int_field "candidate_count" (row_input_fields start_a) = 2);
          assert
            (row_string_field "reason" (row_input_fields error_a)
             = "transient_provider_error");
          assert
            (row_string_field "runtime_id" (row_input_fields start_b)
             = "p2.vision-b");
          assert (row_int_field "attempt_index" (row_input_fields start_b) = 1);
          assert
            (row_string_field "runtime_id" (row_input_fields ok_b)
             = "p2.vision-b");
          (* The row that ends an arm says how long the arm took. *)
          assert (row_duration_ms error_a > 0.0);
          assert (row_duration_ms ok_b > 0.0)
        | _ -> failwith "unexpected vision_candidate row shape")))

(* The repro's exact shape: the parent cancels the in-flight provider call.
   Before this the walk re-raised with no row at all; now the arm leaves the
   start row and a cancelled row, both joined to the parent call. *)
let test_cancelled_candidate_leaves_start_and_cancelled_rows () =
  with_temp_runtime_toml vision_failover_runtime_toml (fun () ->
    with_candidate_row_ledger (fun () ->
      let calls = ref 0 in
      (* A real cancellation, not a [Cancelled] value raised by hand:
         [complete] cancels the context the walk runs in, so the cancelled
         row is written from a fiber whose context is cancelled. The append
         guard yields before each ledger write, standing in for the store's
         mutex held by another writer -- the one place that write suspends.
         Written without protection, the row is lost at that yield. *)
      (try
         Eio_main.run (fun env ->
           Dated_jsonl.set_append_guard (fun append ->
             Eio.Fiber.yield ();
             append ());
           Fun.protect
             ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ()))
             (fun () ->
               Eio.Switch.run (fun sw ->
                 Eio.Cancel.sub (fun walk ->
                   let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
                     incr calls;
                     Eio.Cancel.cancel walk (Failure "cancel vision candidate");
                     Eio.Fiber.check ();
                     failwith "a cancelled context did not raise at its check"
                   in
                   ignore (Vt.run_vision ~complete ~sw ~clock:env#clock ~net:env#net
                             ~tool_use_id:"call-vision-cancel"
                             ~query:"inspect" ~image:(readable "\x89PNG\r\n\x1a\nprovider-cancel") ())))));
         failwith "provider cancellation was swallowed"
       with
       | Eio.Cancel.Cancelled _ -> ());
      assert (!calls = 1);
      let rows = vision_candidate_rows () in
      assert (List.length rows = 2);
      let events =
        List.map
          (fun row -> row_input_fields row |> row_string_field "result")
          rows
      in
      assert (events = [ "started"; "cancelled" ]);
      assert (row_top_string (List.hd rows) "record_kind" = "lifecycle_event");
      let cancelled_row = List.nth rows 1 in
      assert (row_top_string cancelled_row "record_kind" = "lifecycle_event");
      assert (row_top_string cancelled_row "wire_outcome" = "error");
      let fields = row_input_fields cancelled_row in
      assert (row_string_field "runtime_id" fields = "p1.vision-a");
      assert (row_string_field "reason" fields = "parent_cancelled");
      assert (row_duration_ms cancelled_row > 0.0);
      assert (row_top_string cancelled_row "tool_use_id" = "call-vision-cancel")))

let test_fallback_reference_projection_is_explicitly_unread () =
  let image source = Agent_core.Types.Image { source; media_type = "image/png" } in
  let original =
    [ image (Agent_core.Types.Url "https://example.invalid/screenshot.png")
    ; image (Agent_core.Types.File_id "file-screen-123") ]
  in
  let project = Vi.fallback_projector ~media_store:test_media_store ~keeper_name:"vision-reference-projection" () in
  let projected = project ~mode:Vi.Eager original in
  assert (projected.delegated_images = 2);
  (match projected.blocks with
   | [ Agent_core.Types.Text url; Agent_core.Types.Text file ] ->
     assert (String_util.contains_substring url "unread image URL:");
     assert (String_util.contains_substring url "https://example.invalid/screenshot.png");
     assert (String_util.contains_substring file "unread image file ID:");
     assert (String_util.contains_substring file "file-screen-123");
     assert (not (String_util.contains_substring url "artifact:"));
     assert (not (String_util.contains_substring file "artifact:"))
   | _ -> failwith "reference fallback must retain an honest unread reference");
  assert (Runtime_agent.For_testing.required_modalities_of_content_blocks original = [ "image" ])

let test_delegate_eviction_reads_the_bytes_not_the_declared_type () =
  with_temp_base (fun _ ->
    let evict bytes =
      (Vi.fallback_projector ~media_store:test_media_store
         ~keeper_name:"vision-ingest-declared-type" ()
         ~mode:Vi.Store_only
         [ Agent_core.Types.Image
             { media_type = "image/png"
             ; source = (stored_source ~media_type:"image/png" bytes)
             }
         ]).blocks
    in
    (match evict "\xff\xd8\xff\xe0inline-image" with
     | [ Agent_core.Types.Text placeholder ] ->
       assert (String_util.contains_substring placeholder "media_type:image/jpeg")
     | _ -> failwith "a JPEG must be kept whatever type the block declares");
    let metric_labels =
      [ "mode", "store_only"; "result", "error"; "reason", "invalid_media_type" ]
    in
    let before =
      metric_value Keeper_metrics.VisionIngestEvictions ~labels:metric_labels
    in
    match evict "not an image" with
    | [ Agent_core.Types.Text placeholder ] ->
      assert (not (String_util.contains_substring placeholder "artifact:"));
      assert_metric_increment
        "vision_ingest invalid_media_type"
        before
        (metric_value Keeper_metrics.VisionIngestEvictions ~labels:metric_labels)
    | _ -> failwith "bytes of no image format must surface as a text placeholder")

let test_delegate_eviction_rejects_oversize_before_store () =
  with_env "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" "8" (fun () ->
    with_temp_base (fun _ ->
      let keeper_name = "vision-ingest-oversize" in
      let bytes = "\x89PNG\r\n\x1a\ninline-image" in
      match
        (Vi.fallback_projector ~media_store:test_media_store ~keeper_name ()
           ~mode:Vi.Store_only
           [ Agent_core.Types.Image
               { media_type = "image/png"
               ; source = (stored_source ~media_type:"image/png" bytes)
               }
           ]).blocks
      with
      | [ Agent_core.Types.Text placeholder ] ->
        assert (String_util.contains_substring placeholder "image too large")
      | _ -> failwith "oversize image must surface as a text placeholder"))

let test_projected_blocks_have_no_image_modality () =
  with_temp_base (fun _ ->
    let bytes = "\x89PNG\r\n\x1a\nmodality-test" in
    let original =
      [ Agent_core.Types.Text "look at this"
      ; Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" bytes)
          }
      ]
    in
    let modalities = Runtime_agent.For_testing.required_modalities_of_content_blocks in
    let project blocks =
      (Vi.fallback_projector ~media_store:test_media_store
         ~keeper_name:"vision-ingest-modality" () ~mode:Vi.Store_only blocks).blocks
    in
    assert (List.mem "image" (modalities original));
    let projected = project original in
    assert (not (List.mem "image" (modalities projected)));
    assert (project projected = projected))

let truncated_json_response ~stop_reason : Agent_core.Types.api_response =
  (* A reply cut off mid-JSON: the closing quote and brace never arrive, so the
     structured parse fails. This is what a MaxTokens budget cut produces. *)
  { id = "vision-test"
  ; model = "vision-test-model"
  ; unreadable_tool_uses = []
  ; stop_reason
  ; content = [ Llm_provider.Types.Text {|{"text":"a red circle on a white backg|} ]
  ; usage = None
  ; telemetry = None
  }

let vision_output_limit_runtime_toml =
  {|
[runtime]
default = "main"
[providers.p1]
protocol = "openai-compatible-http"
endpoint = "https://p1.example/v1"
[providers.p2]
protocol = "openai-compatible-http"
endpoint = "https://p2.example/v1"
[runtime.orders.main]
steps = [{ service = "p1", model = "vision-a", max-tokens = 65536 }]
[runtime.orders.vision-b]
steps = [{ service = "p2", model = "vision-b", max-tokens = 60000 }]
[runtime.services.p1.models.vision-a]
max-context = 131072
tools-support = false
[runtime.services.p1.models.vision-a.capabilities]
max-output-tokens = 32768
supports-image-input = true
supports-multimodal-inputs = true
[runtime.services.p2.models.vision-b]
max-context = 131072
tools-support = false
[runtime.services.p2.models.vision-b.capabilities]
max-output-tokens = 49152
supports-image-input = true
supports-multimodal-inputs = true
|}

let limited_vision_a = "p1.vision-a-max-tokens-65536"
let limited_vision_b = "p2.vision-b-max-tokens-60000"

let test_max_tokens_failover_preserves_image_and_candidate_wire_limits () =
  let well_formed_cut =
    { (ok_response "partial answer") with stop_reason = Agent_core.Types.MaxTokens }
  in
  List.iter
    (fun cut ->
      with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
        let calls = ref [] in
        let first_messages = ref None in
        let limit_labels =
          [ "runtime_id", limited_vision_a; "result", "error"; "reason", "output_token_limit" ]
        in
        let before_limit =
          metric_value Keeper_metrics.VisionCandidateAttempts ~labels:limit_labels
        in
        let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages ?tools:_ () =
          let requested, ceiling =
            match config.Llm_provider.Provider_config.model_id with
            | "vision-a" -> 65536, 32768
            | "vision-b" -> 60000, 49152
            | _ -> failwith "unexpected vision candidate"
          in
          assert (config.max_tokens = Some requested);
          let wire =
            Llm_provider.Backend_openai.build_request_assoc ~config ~messages ()
          in
          assert (Yojson.Safe.Util.member "max_tokens" wire = `Int ceiling);
          calls := config.model_id :: !calls;
          match !first_messages with
          | None -> first_messages := Some messages; Ok cut
          | Some original ->
            assert (messages = original);
            assert
              (List.exists
                 (fun (message : Llm_provider.Types.message) ->
                   List.exists
                     (function Llm_provider.Types.Image _ -> true | _ -> false)
                     message.content)
                 messages);
            Ok (ok_response "complete screenshot reading")
        in
        let outcome =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
                ~net:(Eio.Stdenv.net env) ~query:"read the screenshot"
                ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
        in
        assert (List.rev !calls = [ "vision-a"; "vision-b" ]);
        assert_metric_increment "one output limit despite duplicate configured candidate"
          before_limit
          (metric_value Keeper_metrics.VisionCandidateAttempts ~labels:limit_labels);
        (match outcome with
           | Vt.Vo_ok reading ->
             assert (reading.text = "complete screenshot reading");
             assert (reading.runtime_id = limited_vision_b);
             assert (reading.requested_model = "vision-b");
             assert (reading.response_model = "vision-test-model")
           | _ -> failwith "expected successful fallback reading")))
    [ truncated_json_response ~stop_reason:Agent_core.Types.MaxTokens; well_formed_cut ]

let test_max_tokens_exhaustion_remains_visible_tool_failure () =
  with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
    with_temp_base (fun _ ->
      let meta = make_meta "vision-output-exhausted" in
      let handle = store_image meta "\x89PNG\r\n\x1a\nraw" in
      let calls = ref [] in
      let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
        calls := config.Llm_provider.Provider_config.model_id :: !calls;
        Ok (truncated_json_response ~stop_reason:Agent_core.Types.MaxTokens)
      in
      let raw =
        Eio_main.run (fun env ->
          Eio.Switch.run (fun sw ->
            Vt.handle ~complete ~sw ~clock:(Eio.Stdenv.clock env)
              ~net:(Eio.Stdenv.net env) ~meta ~args:(artifact_args handle) ()))
      in
      let json = json_of_output raw in
      assert (List.rev !calls = [ "vision-a"; "vision-b" ]);
      assert (assoc_string "error" json = "truncated_extraction");
      assert (assoc_string "failure_class" json = "runtime_failure")))

let test_non_length_response_does_not_trigger_vision_failover () =
  (* A Refusal or ContentFilter stop is the model answering "no"; re-rolling
     the same pixels on the next candidate cannot change that verdict. *)
  List.iter
    (fun stop_reason ->
      with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
        let calls = ref 0 in
        let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
          incr calls;
          Ok { (ok_response "must not be accepted after refusal") with stop_reason }
        in
        let outcome =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
                ~net:(Eio.Stdenv.net env) ~query:"read the screenshot"
                ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
        in
        assert (!calls = 1);
        match outcome with
        | Vt.Vo_provider { failure_class = Tool_result.Policy_rejection; _ } -> ()
        | _ -> failwith "provider refusal must retain its terminal policy classification"))
    [ Agent_core.Types.Refusal; Agent_core.Types.ContentFilter ]

(* A finished reply (EndTurn) whose JSON broke mid-string is the json_object
   flake, not a verdict: the walk advances, and when every candidate breaks
   the same way the exhausted walk still reports the typed failure. *)
let test_end_turn_broken_json_walks_and_exhaustion_reports_typed_failure () =
  with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
    let calls = ref 0 in
    let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
      incr calls;
      Ok (truncated_json_response ~stop_reason:Agent_core.Types.EndTurn)
    in
    let outcome =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env) ~query:"read the screenshot"
            ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
    in
    assert (!calls = 2);
    match outcome with
    | Vt.Vo_invalid_structured_response detail ->
      (* the exhausted walk reports the LAST candidate that answered *)
      assert (String_util.contains_substring detail limited_vision_b)
    | _ -> failwith "exhausted broken-json walk must report the typed failure")

let test_length_failover_preserves_candidate_http_recovery () =
  List.iter
    (fun code ->
      with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
        with_env "MASC_KEEPER_VISION_CANDIDATE_BACKOFF_BASE_SEC" "0" (fun () ->
          let calls = ref 0 in
          let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
            incr calls;
            if !calls = 1 then
              Error (Llm_provider.Http_error.HttpError
                { code
                ; body = Llm_provider.Http_error.Received "max_tokens request rejected"
                ; retry_after_header = None
                })
            else Ok (ok_response "candidate HTTP fallback")
          in
          let outcome =
            Eio_main.run (fun env ->
              Eio.Switch.run (fun sw ->
                Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
                  ~net:(Eio.Stdenv.net env) ~query:"read the screenshot"
                  ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
          in
          assert (!calls = 2);
          (match outcome with
           | Vt.Vo_ok reading ->
             assert (reading.text = "candidate HTTP fallback");
             assert (reading.runtime_id = limited_vision_b);
             assert (reading.requested_model = "vision-b");
             assert (reading.response_model = "vision-test-model")
           | _ -> failwith "expected successful fallback reading"))))
    [ 400; 422; 429 ]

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

let test_browser_screenshot_reaches_vision_reader () =
  with_temp_base (fun ambient_base ->
    let base_path = Filename.concat ambient_base "served-workspace" in
    Unix.mkdir base_path 0o700;
    let config = Masc.Workspace.default_config base_path in
    with_temp_runtime_toml single_vision_runtime_toml (fun () ->
      let meta = make_meta "browser-screenshot" in
      let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
      let image_bytes = Base64.decode_exn encoded in
      let viewport = `Assoc ["documentId", `String "captured-document";
        "width", `Float 800.; "height", `Float 600.;
        "scrollX", `Float 0.; "scrollY", `Float 120.] in
      let verify_pointer_receipt source data =
        let field key = Yojson.Safe.Util.member key data in
        assert (assoc_string "source" data = source);
        assert (field "viewport" = viewport);
        let route = match field "clientId" with `String _ as id -> ["clientId", id] | _ -> [] in
        let request = Masc.Browser_interaction.parse (`Assoc (route @ [
          "lane", field "source"; "tabId", field "tabId";
          "expectedUrl", field "url"; "viewport", field "viewport";
          "action", `String "click_at";
          "point", `Assoc ["x", `Float 0.5; "y", `Float 0.25]])) in
        match request with
        | Ok {action = Browser_lane.Click_at {viewport = observed; _}; _} ->
          assert (observed.document_id = "captured-document");
          assert (observed.scroll_y = 120.)
        | _ -> failwith "persisted screenshot cannot address its observed viewport" in
      let seen_image = ref false in
      let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages ?tools:_ () =
        seen_image := List.exists (fun (message : Llm_provider.Types.message) ->
          List.exists (function
            | Llm_provider.Types.Image {media_type="image/png";source=Llm_provider.Types.Base64 data} -> data=encoded
            | _ -> false) message.content) messages;
        Ok (ok_response "stored browser pixels reached vision") in
      Eio_main.run (fun env ->
        Time_compat.set_clock (Eio.Stdenv.clock env);
        Eio.Switch.run (fun sw ->
          let client suffix browser =
            let raw="30000000-0000-4000-8000-" ^ suffix in
            {Browser_lane.client_id=Result.get_ok (Browser_lane.client_id_of_string raw);
              browser;version="fixture";transport=Browser_lane.Ego_task_space;engine_version="155.0.1";
              space=Some {Browser_lane.id=int_of_string suffix;name="fixture Space"}} in
          let first=client "000000000001" Browser_lane.Ego_lite in
          let second=client "000000000002" Browser_lane.Ego_lite in
          let live_calls=ref [] in
          let respond ~route verb =
            (match route with
             | Browser_lane.Live_route (Some id) -> live_calls:=id::!live_calls;
                 assert (id=first.client_id)
             | Live_route None -> failwith "unexpected screenshot route");
            let data=match verb with
              | Browser_lane.Page_capture {tab_id=73;options=None} -> `Assoc ["tabId",`Int 73;
                  "url",`String "https://example.org/form";"title",`String "Form";
                  "mimeType",`String "image/png";"viewport",viewport;"data",`String encoded]
              | Page_elements {tab_id=Some 73;_} -> `Assoc ["tabId",`Int 73;"elements",`List []]
              | _ -> failwith "unexpected screenshot command" in
            Browser_lane.Answered (`Assoc ["ok",`Bool true;"data",data]) in
          Browser_addon_fixture.with_workers ~env ~config
            ~workers:[{serves=Browser_lane.Backend.Ego;clients=[first;second];exports=true}]
            ~respond:(fun ~serves:_ ~route verb -> respond ~route verb) (fun _workers ->
          reinit_vision_runtime_from_stack ();
          let client_id = Browser_lane.client_id_to_string first.client_id in
          let screenshot = `Assoc ["lane",`String "live";"clientId",`String client_id;
            "mode",`String "screenshot";"tabId",`Int 73] in
          let result = Masc.Keeper_tool_in_process_runtime.handle_browser_read_with_outcome
            ~config ~meta ~args:screenshot in
          assert (result.disposition = Tool_result.Completed ());
          let data = match result.data with Some data -> data | None -> failwith "no screenshot metadata" in
          assert (not (String_util.contains_substring result.raw_output encoded));
          (* The call names the one attachment it stored, from the store's
             record of the write. *)
          assert (result.made_attachments
                  = [ Attachment_store.id_prefix ^ assoc_string "artifact" data ]);
          verify_pointer_receipt "live" data;
          (* A caller with no Keeper workspace gets the observation as text and
             the checked PNG as an image block, and the observation without
             the bytes. *)
          (match Masc.Browser_addon_tools.handle ~config ~access:Masc.Lane_addon_sources.Operator_configuration
              ~principal:Lane_addon_call_context.Operator ~reserved:[] ~keeper_name:None
              ~tool:Masc.Browser_capabilities.Read ~tool_name:"masc_browser_read" ~start_time:(Tool_timing.start ())
              screenshot with
           | Tool_result.Completed {content_blocks=Some [Llm_provider.Types.Text text;
               Llm_provider.Types.Image {media_type="image/png";source=Base64 image}];data=observed;_}, [] ->
               assert (image=encoded);
               assert (Yojson.Safe.from_string text=observed);
               assert (Yojson.Safe.Util.member "data" observed=`Null);
               assert (Yojson.Safe.Util.member "viewport" observed=viewport);
               assert (Yojson.Safe.Util.(observed |> member "browserSelection" |> member "lane")=`String "live");
               assert (assoc_string "url" observed="https://example.org/form")
           | (Tool_result.Completed _|Deferred _|Failed _), _ -> failwith "a screenshot without a Keeper did not return its image block, or stored one");
          let handle = assoc_string "artifact" data in
          let root_dir = Vt.vision_store_dir ~base_path ~keeper_name:meta.name () in
          (* The test executable adopts the last workspace it opened, which
             after the attach is the served one, so the ambient store is
             named by its base, not read from the adopted workspace. *)
          let ambient_dir = Vt.vision_store_dir ~base_path:ambient_base ~keeper_name:meta.name () in
          assert (root_dir <> ambient_dir);
          let att_store = Attachment_store.create ~base_path in
          let ambient_att_store = Attachment_store.create ~base_path:ambient_base in
          (match Attachment_store.get_meta_by_sha256 att_store ~sha256:handle with
           | Ok (Some m) ->
             assert (String.equal (Attachment_store.retention_to_wire_string m.retention) "ephemeral")
           | _ -> failwith "browser screenshot must be stored as ephemeral in workspace Attachment_store");
          assert (Attachment_store.get_meta_by_sha256 ambient_att_store ~sha256:handle = Ok None);
          let wrong_config = Masc.Workspace.default_config ambient_base in
          let wrong = Masc.Keeper_image_read.handle ~config:wrong_config ~meta
            ~args:(`Assoc ["artifact",`String handle]) () in
          assert (wrong.disposition <> Tool_result.Completed ());
          (* A native image read failure keeps its code in the typed data;
             the raw output is the store's sentence. *)
          let wrong_data = match wrong.data with
            | Some data -> data
            | None -> failwith "native read failure did not retain its typed data" in
          assert (assoc_string "error" wrong_data = "artifact_not_found");
          let wrong_reader = Vt.handle ~base_path:ambient_base ~complete ~sw
            ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
            ~meta ~args:(artifact_args handle) () |> json_of_output in
          assert (assoc_string "error" wrong_reader = "artifact_not_found");
          assert (not !seen_image);
          let reader = Vt.handle ~base_path ~complete ~sw ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
            ~meta ~args:(artifact_args handle) () |> json_of_output in
          assert (!seen_image);
          assert (assoc_string "text" reader = "stored browser pixels reached vision");
          (match Attachment_store.get_meta_by_sha256 att_store ~sha256:handle with
           | Ok (Some m) ->
             assert (String.equal (Attachment_store.retention_to_wire_string m.retention) "durable")
           | _ -> failwith "vision reader must promote browser screenshot to durable");
          assert (Attachment_store.get_meta_by_sha256 ambient_att_store ~sha256:handle = Ok None);
          let native = Masc.Keeper_image_read.handle ~config ~meta
            ~args:(`Assoc ["artifact",`String handle]) () in
          assert (native.disposition = Tool_result.Completed ());
          (match native.content_blocks with
           | Some [Llm_provider.Types.Text _; Llm_provider.Types.Image {source=Base64 data;_}] ->
               assert (Base64.decode_exn data = image_bytes)
           | _ -> failwith "workspace-bound screenshot did not reach native image reader");
          let module Context = Masc.Keeper_context_core in
          let checkpoint_keeper = "browser-checkpoint" in
          let checkpoint_base = Filename.concat base_path "sessions" in
          let checkpoint_trace = "browser-image-scope" in
          let session = Context.create_session ~session_id:checkpoint_trace ~base_dir:checkpoint_base in
          let context = Context.create ~eio:true ~system_prompt:"scoped image checkpoint"
            |> fun ctx -> Context.append ctx (Agent_core.Types.make_message ~role:User
                 [Agent_core.Types.Image {media_type="image/png";source=
                   (match (Tool_blob_media_store.of_base_path ~base_path).put
                            ~media_type:"image/png" ~raw:image_bytes with
                    | Ok stored -> Agent_core.Types.Stored stored
                    | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error)))}]) in
          (match Context.save_agent_core_checkpoint ~base_path ~runtime_id:"unconfigured-text-only-fixture"
             ~keeper_name:checkpoint_keeper ~session ~agent_name:checkpoint_keeper ~ctx:context with
           | Ok _ -> ()
           | Error error -> failwith (Context.checkpoint_write_error_to_string
               ~persistence_error_to_string:Fun.id error));
          let checkpoint = match Context.load_context_from_checkpoint ~trace_id:checkpoint_trace ~base_dir:checkpoint_base with
            | _,Some ctx -> ctx | _,None -> failwith "scoped image checkpoint disappeared" in
          (match Context.messages_of_context checkpoint with
           | [{content=[Agent_core.Types.Image _];_}] -> ()
           | _ -> failwith "checkpoint must preserve canonical Image block without destructive eviction");
          assert (Vt.load_artifact ~dir:root_dir (Store.of_string handle) = Ok image_bytes);
          (* Each read below goes to the named client once. *)
          live_calls := [];
          List.iter (fun mode ->
            let result=Masc.Keeper_tool_in_process_runtime.handle_browser_read_with_outcome ~config ~meta
              ~args:(`Assoc ["lane",`String "live";"clientId",`String client_id;
                "mode",`String mode;"tabId",`Int 73]) in
            assert (List.length !live_calls=(if mode="elements" then 1 else 2));
            assert (not (List.mem second.client_id !live_calls));
            assert (result.disposition = Tool_result.Completed ());
            let data = match result.data with Some data -> data | None -> failwith "missing client receipt" in
            assert (assoc_string "clientId" data = client_id);
            (* The stored screenshot is rebuilt from checked fields; the
               connection's transport is one of them. *)
            assert (assoc_string "transport" data = "ego_task_space");
            if mode = "screenshot" then verify_pointer_receipt "live" data) ["elements";"screenshot"])))))

let test_native_browser_screenshot_artifact_scope () =
  with_temp_base (fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "native-browser-screenshot" in
    let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let space : Browser_lane.ego_space = {id=51;name="SDK Space"} in
    let client_id = Result.get_ok (Browser_lane.client_id_of_string "30000000-0000-4000-8000-000000000051") in
    let client : Browser_lane.client_info = {client_id;browser=Ego_lite;version="fixture";
      transport=Ego_task_space;engine_version="155.0.1";space=Some space} in
    let expected = ref (Result.get_ok (Browser_lane.Capture.of_json (`Assoc []))) in
    let echo = ref None and extra = ref [] in
    let respond ~route verb =
      assert (route=Browser_lane.Live_route (Some client_id));
      match verb with
      | Browser_lane.Page_capture {tab_id=73;options=Some options} ->
        assert (options = !expected);
        let echoed = match !echo with None -> Browser_lane.Capture.to_json options | Some value -> value in
        Browser_lane.Answered (`Assoc ["ok",`Bool true;"data",`Assoc ([
          "tabId",`Int 73;"url",`String "https://example.org/form";"title",`String "Form";
          "mimeType",`String "image/png";"captureOptions",echoed;
          "data",`String encoded] @ !extra)])
      | _ -> failwith "native screenshot request lost its options or target" in
    Eio_main.run (fun env ->
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Browser_addon_fixture.with_workers ~env ~config
        ~workers:[{serves=Browser_lane.Backend.Ego;clients=[client];exports=true}]
        ~respond:(fun ~serves:_ ~route verb -> respond ~route verb) (fun _workers ->
        reinit_vision_runtime_from_stack ();
        let capture options = Masc.Keeper_tool_in_process_runtime.handle_browser_read_with_outcome
          ~config ~meta ~args:(`Assoc ["lane",`String "live";
            "clientId",`String (Browser_lane.client_id_to_string client_id);
            "tabId",`Int 73;"mode",`String "screenshot";"screenshotOptions",options]) in
        List.iter (fun options ->
          expected := Result.get_ok (Browser_lane.Capture.of_json options);
          let result = capture options in
          assert (result.disposition = Tool_result.Completed ());
          let data = match result.data with Some data -> data | None -> failwith "no native image metadata" in
          assert (assoc_string "scope" data = "page");
          assert (Yojson.Safe.Util.member "captureOptions" data = Browser_lane.Capture.to_json !expected);
          (match data with `Assoc fields -> assert (not (List.mem_assoc "viewport" fields))
           | _ -> failwith "native image metadata must be an object");
          assert (Yojson.Safe.Util.member "browserSpace" data = Browser_lane.ego_space_to_json space);
          assert (assoc_string "clientId" data = Browser_lane.client_id_to_string client_id);
          assert (assoc_string "transport" data = "ego_task_space");
          assert (Yojson.Safe.Util.member "width" data = `Int 1);
          assert (Yojson.Safe.Util.member "height" data = `Int 1);
          assert (not (String_util.contains_substring result.raw_output encoded));
          let handle = assoc_string "artifact" data in
          let root_dir = Vt.vision_store_dir ~base_path ~keeper_name:meta.name () in
          assert (Vt.load_artifact ~dir:root_dir (Store.of_string handle) = Ok (Base64.decode_exn encoded));
          let native = Masc.Keeper_image_read.handle ~config ~meta
            ~args:(`Assoc ["artifact",`String handle]) () in
          assert (native.disposition = Tool_result.Completed ());
          (match native.content_blocks with
           | Some [Llm_provider.Types.Text _;Llm_provider.Types.Image {source=Base64 data;media_type="image/png"}] ->
             assert (data=encoded)
           | _ -> failwith "native capture artifact did not reach the image reader"))
          [`Assoc [];`Assoc ["fullPage",`Bool true;"scale",`String "css";"raw",`Bool true]];
        let options = Browser_lane.Capture.to_json !expected in
        let list_meta_files () =
          let meta_root = List.fold_left Filename.concat base_path [ ".masc"; "attachments"; "meta" ] in
          if not (Sys.file_exists meta_root) then []
          else
            Sys.readdir meta_root |> Array.to_list |> List.concat_map (fun shard ->
              let d = Filename.concat meta_root shard in
              Sys.readdir d |> Array.to_list |> List.map (fun f -> shard ^ "/" ^ f))
            |> List.sort String.compare
        in
        let stored = list_meta_files () in
        echo := Some (`Assoc []);
        assert ((capture options).disposition <> Tool_result.Completed ());
        echo := None;
        extra := ["viewport",`Assoc ["documentId",`String "forged-pointer-frame";
          "width",`Float 800.;"height",`Float 600.;"scrollX",`Float 0.;"scrollY",`Float 0.]];
        assert ((capture options).disposition <> Tool_result.Completed ());
        assert (list_meta_files () = stored))))

let test_browser_screenshot_preserves_space () =
  with_temp_base (fun base_path ->
    let space : Browser_lane.ego_space = {id=51;name="SDK Space"} in
    let encoded="iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let client_id="30000000-0000-4000-8000-000000000001" in
    let result=Masc.Browser_screenshot.persist ~base_path ~keeper_name:"space-screenshot"
      (`Assoc ["tabId",`Int 73;"url",`String "https://example.org";"title",`String "Page";
        "data",`String encoded;"clientId",`String client_id;"transport",`String "ego_task_space";
        "browserSpace",Browser_lane.ego_space_to_json space]) in
    match result with
    | Error detail -> failwith detail
    | Ok (json, _) ->
      assert (Yojson.Safe.Util.member "browserSpace" json=Browser_lane.ego_space_to_json space);
      assert (assoc_string "clientId" json=client_id);
      assert (assoc_string "transport" json="ego_task_space");
      assert (Yojson.Safe.Util.member "artifact" json<>`Null))

let test_browser_screenshot_rejects_bad_pixels () =
  with_temp_base (fun _ ->
    List.iter (fun encoded ->
      let result = Masc.Browser_screenshot.persist ~base_path:(Config_dir_resolver.base_path_or_cwd ()) ~keeper_name:"bad-browser-pixels"
        (`Assoc ["tabId",`Int 73;"url",`String "https://example.org";
          "title",`String "Page";"data",`String encoded]) in
      assert (Result.is_error result)) ["not base64!";Base64.encode_string "not a PNG"])

let test_browser_screenshot_rejects_invalid_client () =
  let live_id = `String "30000000-0000-4000-8000-000000000001" in
  List.iter (fun (connection, expected) ->
    let result = Masc.Browser_screenshot.persist ~base_path:(Config_dir_resolver.base_path_or_cwd ()) ~keeper_name:"invalid-browser-client"
      (`Assoc (["tabId",`Int 73;"url",`String "https://example.org";
        "title",`String "Page";"data",`String ""] @ connection)) in
    match result with
    | Error detail when String.equal detail expected -> ()
    | _ -> failwith "malformed routing identity must fail before pixel persistence")
    [["clientId",`String "not-a-client"], "invalid_client_id";
     ["clientId",`Int 73], "invalid_connection_fields";
     ["clientId",live_id], "client_without_transport";
     ["clientId",live_id;"transport",`String "carrier_pigeon"], "unsupported_browser_transport";
     ["transport",`String "ego_task_space"], "invalid_connection_fields";
     ["clientId",live_id;"transport",`String "ego_task_space"], "ego_connection_without_space"]

let test_browser_screenshot_rejects_invalid_observation () =
  with_temp_base (fun _ ->
    let pixels = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    List.iter (fun metadata ->
      let result = Masc.Browser_screenshot.persist ~base_path:(Config_dir_resolver.base_path_or_cwd ()) ~keeper_name:"invalid-observation"
        (`Assoc (metadata @ ["tabId", `Int 73; "url", `String "https://example.org";
          "title", `String "Page"; "data", `String pixels])) in
      assert (Result.is_error result))
      [["source", `String "unknown"];
       ["viewport", `Null];
       ["viewport", `Assoc ["documentId", `String "doc"; "width", `Int 0;
          "height", `Int 600; "scrollX", `Int 0; "scrollY", `Int 0]]])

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

let test_generated_sandbox_image_reaches_vision () =
  with_managed_prompt Prompt_names.keeper_vision_request_header "MANAGED_VISION_HEADER" @@ fun () ->
  with_managed_prompt Prompt_names.keeper_vision_output "MANAGED_VISION_OUTPUT" @@ fun () ->
  with_temp_runtime_toml image_capable_vision_runtime_toml (fun () ->
    with_temp_base (fun base ->
      Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ "base", "alpine:test" ];
      let meta = { (make_meta "generated-image") with
        sandbox_profile = Keeper_types_profile_sandbox.Docker;
        sandbox_image = Some "base" } in
      let config = Masc.Workspace.default_config base in
      let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
      let rec mkdir path =
        if not (Sys.file_exists path) then (mkdir (Filename.dirname path); Unix.mkdir path 0o755)
      in
      mkdir root;
      let bytes = Base64.decode_exn "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
      let source = Filename.concat root "generated.png" in
      write_file source bytes;
      let host_root = Unix.realpath root in
      let container_root = Masc.Keeper_sandbox.container_root meta.name in
      let docker = Filename.concat base "docker" in
      let script = Sandbox_read_fixture.confined_file ~image:"alpine:test"
        ~mounts:[container_root, host_root] in
      write_file docker script; Unix.chmod docker 0o755;
      with_env "PATH" (base ^ ":" ^ Sys.getenv "PATH") (fun () ->
      with_env "MASC_TEST_FAKE_DOCKER_PATH" docker (fun () ->
      with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" (fun () ->
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        (* The server spawns sandbox processes through an initialised
           Process_eio; the image read's binary capture needs its pipe EOF. *)
        Process_eio.init
          ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
          ~proc_mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env);
        Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
        let calls = ref 0 in
        let complete ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages ?tools:_ () =
          incr calls;
          let expected = Vt.message_of_request
              ~prompt:"MANAGED_VISION_HEADER\nread generated image\n\nMANAGED_VISION_OUTPUT"
              { Va.query = "read generated image"; image_media_type = "image/png"; image_bytes = bytes } in
          assert (messages = [expected]);
          Ok (ok_response "generated image read") in
        let invoke args = Masc.Keeper_tool_in_process_runtime.handle_analyze_image_with_outcome
            ~complete ~config ~sw ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
            ~meta ~args () in
        let native args = Masc.Keeper_image_read.handle ~config ~meta ~args () in
        let native_result = native (`Assoc ["path", `String "generated.png"]) in
        assert (native_result.disposition = Tool_result.Completed ());
        (match native_result.content_blocks with
         | Some [Llm_provider.Types.Text _; Llm_provider.Types.Image {source = Base64 data; _}] ->
           assert (Base64.decode_exn data = bytes)
         | _ -> failwith "sandbox image pixels did not reach the native reader");
        assert (!calls = 0);
        assert ((native (`Assoc ["path", `String "/etc/passwd"])).disposition
          <> Tool_result.Completed ());
        let result = invoke (`Assoc ["path", `String "generated.png"; "query", `String "read generated image"]) in
        if result.disposition <> Tool_result.Completed ()
        then failwith ("analyze_image did not complete: " ^ result.raw_output);
        let output = json_of_output result.raw_output in
        let handle = assoc_string "artifact" output in
        assert (assoc_string "text" output = "generated image read");
        assert (Vt.load_artifact ~dir:(Vt.vision_store_dir ~keeper_name:meta.name ()) (Store.of_string handle) = Ok bytes);
        let again = invoke (`Assoc ["artifact", `String handle; "query", `String "read generated image"]) in
        assert (again.disposition = Tool_result.Completed ());
        assert (!calls = 2);
        let bad_query = invoke (`Assoc ["path", `String "generated.png"; "query", `Int 7]) in
        assert (assoc_string "error" (json_of_output bad_query.raw_output) = "invalid_args");
        let invalid = invoke (`Assoc ["artifact", `String handle; "path", `String source; "query", `String "read generated image"]) in
        assert (assoc_string "error" (json_of_output invalid.raw_output) = "invalid_args");
        let escaped = invoke (`Assoc ["path", `String "/etc/passwd"; "query", `String "read generated image"]) in
        assert (escaped.disposition <> Tool_result.Completed ());
        assert (!calls = 2);
        Unix.symlink "/etc/passwd" (Filename.concat root "outside.png");
        let symlink = invoke (`Assoc ["path", `String "outside.png"; "query", `String "read generated image"]) in
        assert (symlink.disposition <> Tool_result.Completed ());
        assert ((native (`Assoc ["path", `String "outside.png"])).disposition
          <> Tool_result.Completed ());
        write_file source "not an image";
        let non_image = invoke (`Assoc ["path", `String "generated.png"; "query", `String "read generated image"]) in
        assert (assoc_string "error" (json_of_output non_image.raw_output) = "invalid_media_type");
        with_env "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" "32" (fun () ->
          write_file source bytes;
          let oversized = invoke (`Assoc ["path", `String "generated.png"; "query", `String "read generated image"]) in
          assert (assoc_string "error" (json_of_output oversized.raw_output) = "image_too_large"));
        assert (!calls = 2)
      ))))))))

let test_native_image_read_artifact_and_authority () =
  (* No Eio net, provider callback or runtime configuration is available here:
     successful reading consists only of loading and delivering original bytes. *)
  with_temp_base (fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "native-image-owner" in
    let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let bytes = Base64.decode_exn encoded in
    let handle = (Result.get_ok (Vt.store_frame ~keeper_name:meta.name bytes)).Vt.handle
      |> Store.to_string in
    let invoke meta args = Masc.Keeper_image_read.handle ~config ~meta ~args () in
    let args = `Assoc ["artifact", `String handle] in
    let result = invoke meta args in
    assert (result.disposition = Tool_result.Completed ());
    (match result.content_blocks with
     | Some [Llm_provider.Types.Text _;
         Llm_provider.Types.Image {media_type="image/png"; source = Base64 data}] ->
       assert (data = encoded)
     | _ -> failwith "native read must deliver the original PNG pixels");
    let output = json_of_output result.raw_output in
    assert (Yojson.Safe.Util.member "visual_input" output = `Bool true);
    assert (Yojson.Safe.Util.member "width" output = `Int 1);
    assert (Yojson.Safe.Util.member "height" output = `Int 1);
    (* Successful reads promote ephemeral frames to Durable in Attachment_store. *)
    let att_store = Attachment_store.create ~base_path in
    (match Attachment_store.get_meta_by_sha256 att_store ~sha256:handle with
     | Ok (Some m) ->
       assert (String.equal (Attachment_store.retention_to_wire_string m.retention) "durable")
     | _ -> failwith "native read must promote frame to Durable in Attachment_store");
    assert (Attachment_store.get_bytes_by_sha256 att_store ~sha256:handle = Ok (Some bytes));
    assert ((invoke meta args).content_blocks = result.content_blocks);
    let expect_error meta args code =
      let rejected = invoke meta args in
      assert (rejected.disposition <> Tool_result.Completed ());
      assert (rejected.content_blocks = None);
      let data = match rejected.data with
        | Some data -> data
        | None -> failwith "native read failure did not retain its typed data" in
      assert (assoc_string "error" data = code)
    in
    let private_frame_bytes = bytes ^ "private-ephemeral" in
    let private_handle =
      (Result.get_ok (Vt.store_frame ~keeper_name:meta.name private_frame_bytes)).Vt.handle
      |> Store.to_string
    in
    expect_error (make_meta "other-image-owner")
      (`Assoc ["artifact", `String private_handle]) "artifact_not_found";
    expect_error meta (`Assoc ["artifact", `String "bad-reference"]) "invalid_artifact";
    expect_error meta (`Assoc []) "invalid_args";
    expect_error meta (`Assoc ["artifact", `String handle; "path", `String "image.png"]) "invalid_args";
    expect_error meta (`Assoc ["artifact", `String handle; "artifact", `String handle]) "invalid_args";
    expect_error meta (`Assoc ["path", `Int 7]) "invalid_args";
    expect_error meta (`Assoc ["path", `String " "]) "invalid_args";
    with_env "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" "32" (fun () ->
      expect_error meta args "image_too_large");
    let non_image = store_image meta "not an image" in
    expect_error meta (`Assoc ["artifact", `String non_image]) "invalid_media_type";
    (* WebP is supported by the MIME reader while dimensions are intentionally
       unavailable. Metadata must not prevent delivery of supported pixels. *)
    let webp = Base64.decode_exn "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA" in
    let webp_handle = store_image meta webp in
    let webp_result = invoke meta (`Assoc ["artifact", `String webp_handle]) in
    assert (webp_result.disposition = Tool_result.Completed ());
    (match webp_result.content_blocks with
     | Some [Llm_provider.Types.Text _; Llm_provider.Types.Image {media_type="image/webp";source=Base64 data}] ->
       assert (Base64.decode_exn data = webp)
     | _ -> failwith "supported WebP bytes must remain readable");
    let shard = String.sub handle 0 2 in
    let blob_path =
      List.fold_left Filename.concat base_path [ ".masc"; "attachments"; "blobs"; shard; handle ]
    in
    (try Unix.chmod blob_path 0o600 with _ -> ());
    write_file blob_path "tampered pixels";
    expect_error meta args "artifact_load_failed")

(* An image handle of an ended turn names the SHA-256 of an image the Keeper
   history holds in the Agent Core media store, which no attachment holds.
   A successful read also keeps the bytes as an attachment, so every failure
   is read first, while the media store alone holds them. *)
let test_native_image_read_history_media () =
  with_temp_base (fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "history-image-owner" in
    let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let bytes = Base64.decode_exn encoded in
    let put raw =
      match (Tool_blob_media_store.of_base_path ~base_path).put ~media_type:"image/png" ~raw with
      | Ok stored -> Agent_core_sha256.to_hex stored.Agent_core.History.sha256
      | Error error -> failwith (Agent_core.Error.to_string (Agent_core.Error.Media error))
    in
    let sha256 = put bytes in
    let tampered = put (bytes ^ "tampered later") in
    let attachments = Attachment_store.create ~base_path in
    assert (Attachment_store.get_bytes_by_sha256 attachments ~sha256 = Ok None);
    let invoke artifact =
      Masc.Keeper_image_read.handle ~config ~meta ~args:(`Assoc ["artifact", `String artifact]) ()
    in
    let expect_error artifact code =
      let rejected = invoke artifact in
      assert (rejected.disposition <> Tool_result.Completed ());
      assert (rejected.content_blocks = None);
      match rejected.data with
      | Some data -> assert (assoc_string "error" data = code)
      | None -> failwith "history image read failure did not retain its typed data"
    in
    with_env "MASC_KEEPER_VISION_MAX_IMAGE_BYTES" "32" (fun () ->
      expect_error sha256 "image_too_large");
    expect_error (String.make 64 'a') "artifact_not_found";
    let sha1_like = String.make 40 'b' in
    (match invoke sha1_like with
     | { disposition; content_blocks = None; data = Some data; _ }
       when disposition <> Tool_result.Completed () ->
       assert (assoc_string "error" data = "invalid_artifact");
       assert (String_util.contains_substring (assoc_string "detail" data) "40-char hex")
     | _ -> failwith "40-char hex handle must fail with invalid_artifact and report length");
    let tampered_path =
      List.fold_left Filename.concat
        (Tool_blob_store.root_dir (Tool_blob_store.create ~base_path))
        [ String.sub tampered 0 2; tampered ]
    in
    Unix.chmod tampered_path 0o600;
    write_file tampered_path "tampered pixels";
    expect_error tampered "artifact_load_failed";
    assert (Attachment_store.get_bytes_by_sha256 attachments ~sha256 = Ok None);
    let result = invoke sha256 in
    assert (result.disposition = Tool_result.Completed ());
    (match result.content_blocks with
     | Some [Llm_provider.Types.Text _;
         Llm_provider.Types.Image {media_type="image/png"; source = Base64 data}] ->
       assert (Base64.decode_exn data = bytes)
     | _ -> failwith "a history image must reach the model as its original bytes"))

let test_native_image_admission () =
  let invocation = Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:"native-image-test" ~turn:1
      ~schedule:{planned_index=0; batch_index=0; batch_size=1; execution_mode=Serial}
      ~completion:Continue_after_success in
  let event tool_name = Agent_core.Hooks.PreToolUse
      {invocation; tool_name; input=`Assoc ["artifact", `String "opaque"];
       usage=None} in
  let admitted = Masc.Keeper_image_read.admission_hook ~accepts_image_input:true in
  let rejected = Masc.Keeper_image_read.admission_hook ~accepts_image_input:false in
  assert (admitted (event "keeper_image_read") = Agent_core.Hooks.Continue);
  (match rejected (event "keeper_image_read") with
   | Agent_core.Hooks.Block detail -> assert (String.length detail > 0)
   | _ -> failwith "a text-only runtime must reject native pixels before execution");
  assert (rejected (event "keeper_analyze_image") = Agent_core.Hooks.Continue)

let test_native_image_admission_continues_turn () =
  let module Core = Agent_core in
  List.iter (fun accepts_image_input ->
    with_temp_base (fun base_path ->
      let config = Masc.Workspace.default_config base_path in
      let meta = make_meta "native-image-loop" in
      let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
      let handle = store_image meta (Base64.decode_exn encoded) in
      let reads = ref 0 and analyses = ref 0 and requests = ref 0 in
      let native = Core.Tool.create ~name:"keeper_image_read" ~description:"Read pixels" ~parameters:[]
          (fun _ ->
            incr reads;
            let result = Masc.Keeper_image_read.handle ~config ~meta
                ~args:(`Assoc ["artifact", `String handle]) () in
            assert (result.disposition = Tool_result.Completed ());
            Ok {Core.Types.content=result.raw_output; content_blocks=result.content_blocks; _meta=None}) in
      let analysis = Core.Tool.create ~name:"keeper_analyze_image" ~description:"Delegated reading" ~parameters:[]
          (fun _ -> incr analyses;
            Ok {Core.Types.content="delegated reading";content_blocks=None;_meta=None}) in
      let next () =
        incr requests;
        match !requests with
        | 1 -> { (text_response "") with stop_reason=Core.Types.StopToolUse;
            content=[Llm_provider.Types.ToolUse {id="read-image";name="keeper_image_read";input=`Assoc []}] }
        | 2 when not accepts_image_input ->
          { (text_response "") with stop_reason=Core.Types.StopToolUse;
            content=[Llm_provider.Types.ToolUse {id="analyse-image";name="keeper_analyze_image";input=`Assoc []}] }
        | _ -> text_response "inspection completed"
      in
      let transport : Llm_provider.Llm_transport.t =
        Llm_provider.Llm_transport.custom ({ complete_sync=(fun _ -> {response=Ok (next ());latency_ms=None})
        ; complete_stream=(fun ?on_telemetry:_ ~on_event:_ _ -> Ok (next ())) }) in
      let provider_config = Llm_provider.Provider_config.make
          ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"test"
          ~api_key:"" ~base_url:"http://mock.local" ~request_path:"/v1/chat/completions"
          ~model_id:"mock-model" () in
      let hooks = {Core.Hooks.empty with pre_tool_use=Some
          (Masc.Keeper_image_read.admission_hook ~accepts_image_input)} in
      let options = {Core.Agent.default_options with hooks;
          provider_config=Some provider_config;transport=Some transport} in
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        let agent = Core.Agent.create ~media_store:test_media_store ~net:(Eio.Stdenv.net env)
            ~config:(Core.Types.default_config ~model:"mock-model") ~options ~tools:[native;analysis] () in
        (
          (match Core.Agent.run ~sw agent "inspect the screenshot" with
           | Ok _ -> ()
           | Error error -> failwith (Core.Error.to_string error));
          assert (!reads = if accepts_image_input then 1 else 0);
          assert (!analyses = if accepts_image_input then 0 else 1);
          let checkpoint = Core.Agent.checkpoint ~session_id:"native-read" agent in
          let blocks = List.concat_map (fun (message : Core.Types.message) -> message.content)
              checkpoint.messages in
          let saw_pixels = List.exists (function
            | Core.Types.ToolResult {tool_use_id="read-image";content_blocks=Some nested;_} ->
              List.exists (function
                | Core.Types.Image {media_type="image/png";source=Core.Types.Stored stored} ->
                  stored = Agent_core.History.stored_of_raw (Base64.decode_exn encoded)
                | _ -> false) nested
            | _ -> false) blocks in
          assert (saw_pixels = accepts_image_input)))))) [true; false]

let run_candidate_standing () =
  test_vision_dispatch_reads_existing_candidate_rate ();
  test_vision_typed_quota_and_candidate_rate_have_distinct_scope ();
  test_vision_inflight_rate_stays_on_frozen_candidate ();
  test_vision_goes_past_an_account_without_its_key ();
  test_vision_every_runtime_held_answers_held ();
  test_vision_held_runtime_is_not_called_by_any_path ()

let test_acp_failure_advances_timeout_standing_and_exception_handling () =
  let module F = Masc.Fusion_official_client in
  let can_advance = Vt.For_testing.official_failure_can_advance in
  (* P1 #9a: retryable ACP failures advance to the next vision candidate *)
  assert (can_advance (F.Acp_failure (Runtime_acp_error.Spawn_refused (Process_eio.Executable_not_found "kimi"))));
  let invalid_config_failures =
    [ F.Acp_failure (Runtime_acp_error.Invalid_config "image_input_unsupported")
    ; F.Codex_failure (Runtime_codex_error.Invalid_config "native posture refused")
    ; F.Claude_admission_failure (Runtime_claude_error.Invalid_config "native posture refused")
    ; F.Claude_failure (Runtime_claude_error.Invalid_config "native posture refused")
    ]
  in
  List.iter
    (fun failure ->
       assert (can_advance failure);
       let json =
         json_of_output
           (Vt.For_testing.execution_of_vision_outcome
              (Vt.Vo_official_failure { runtime_id = "rt"; failure })).raw_output
       in
       assert (String.equal (assoc_string "failure_class" json) "runtime_failure");
       assert (String.equal (assoc_string "error" json) "provider_error"))
    invalid_config_failures;
  assert (can_advance (F.Acp_failure (Runtime_acp_error.Protocol_error { stage = "prompt"; detail = "eof" })));
  assert
    (can_advance
       (F.Acp_failure
          (Runtime_acp_error.Timeout (Runtime_timeout_payload.of_acp ~stage:"prompt" ~timeout_s:30.0))));
  assert (can_advance (F.Acp_failure (Runtime_acp_error.Process_exited { detail = "exited 1"; stderr_tail = ""; last_activity = None })));
  assert (can_advance (F.Acp_failure Runtime_acp_error.Client_closed));
  let acp ?(code = -32000) ?data message =
    F.Acp_failure (Runtime_acp_error.rpc_error ~method_name:"session/prompt" ~code ~message ~data)
  in
  List.iter (fun status -> assert (can_advance (acp ~code:status "provider refused request")))
    [ 429; 401; 403; 503 ];
  List.iter (fun code ->
    assert (can_advance (acp ~data:(`Assoc [ "code", `String code ]) "provider refused request"));
    assert (not (can_advance (acp ~code:(-32602) ("prior error: " ^ code)))))
    [ "exceeded_current_quota_error"; "context_length_exceeded" ];
  assert (not (can_advance (acp "permission denied")));
  (* P1 #9b: TimeoutError observes uniform standing & advances; ordinary exceptions log/format Printexc; Sys.Break re-raises *)
  with_temp_runtime_toml vision_output_limit_runtime_toml (fun () ->
    let calls = ref [] in
    let complete ~sw:_ ~net:_ ~clock:_ ~config ~messages:_ ?tools:_ () =
      calls := config.Llm_provider.Provider_config.model_id :: !calls;
      if String.equal config.model_id "vision-a"
      then Error (Llm_provider.Http_error.TimeoutError { message = "gateway timed out"; phase = Llm_provider.Http_error.Wall_clock })
      else Ok (ok_response "recovered after timeout")
    in
    let outcome =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.run_vision ~complete ~sw ~clock:(Eio.Stdenv.clock env)
            ~net:(Eio.Stdenv.net env) ~query:"read" ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
    in
    assert (List.rev !calls = [ "vision-a"; "vision-b" ]);
    (match outcome with
     | Vt.Vo_ok r -> assert (String.equal r.runtime_id limited_vision_b)
     | _ -> failwith "expected failover after TimeoutError");
    (* Ordinary exception surfaces Printexc.to_string *)
    let outcome_fail =
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Vt.run_vision
            ~complete:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () ->
              failwith "synthetic_vision_boom")
            ~sw ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
            ~query:"read" ~image:(readable "\x89PNG\r\n\x1a\nraw") ()))
    in
    (match outcome_fail with
     | Vt.Vo_provider { detail; _ } ->
       assert (String_util.contains_substring detail "synthetic_vision_boom")
     | _ -> failwith "expected Vo_provider carrying exception text");
    (* Reserved Sys.Break must NOT be swallowed *)
    let reraised =
      try
        ignore
          (Eio_main.run (fun env ->
             Eio.Switch.run (fun sw ->
               Vt.run_vision
                 ~complete:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () ->
                   raise Sys.Break)
                 ~sw ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env)
                 ~query:"read" ~image:(readable "\x89PNG\r\n\x1a\nraw") ())));
        false
      with
      | Sys.Break -> true
    in
    assert reraised)
;;

(* An evicted ephemeral capture must not read as "never stored": the prune
   deletes pin, metadata and bytes together but leaves the eviction marker,
   and an ephemeral attachment reserved for another Keeper is a retention
   boundary, not eviction. *)
let test_native_image_read_absent_cause () =
  with_temp_base (fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "absent-cause-reader" in
    let store = Attachment_store.create ~base_path in
    let png =
      Base64.decode_exn
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    in
    let put_ephemeral ~keeper ~now bytes =
      match
        Attachment_store.put
          ~ephemeral_max_entries:1
          ~now
          ~origin:Attachment_store.Tool_capture
          ~created_by:keeper
          ~retention:(Attachment_store.Ephemeral { keeper })
          store
          ~bytes
      with
      | Ok m -> m
      | Error err -> failwith (Attachment_store.put_error_to_string err)
    in
    let first = put_ephemeral ~keeper:meta.name ~now:100.0 png in
    let survivor = put_ephemeral ~keeper:meta.name ~now:200.0 (png ^ "-survivor") in
    (* The prune deleted the first capture's pin, metadata and bytes together. *)
    assert (Attachment_store.get_meta_by_sha256 store ~sha256:first.sha256 = Ok None);
    assert (Attachment_store.get_bytes_by_sha256 store ~sha256:first.sha256 = Ok None);
    assert (Attachment_store.evicted_marker_exists store ~sha256:first.sha256);
    assert (not (Attachment_store.evicted_marker_exists store ~sha256:survivor.sha256));
    (match Attachment_store.check_ephemeral_pin store ~keeper:meta.name ~sha256:survivor.sha256 with
     | Ok true -> ()
     | Ok false -> failwith "survivor pin present must not fold into absent"
     | Error detail -> failwith ("survivor pin check failed: " ^ detail));
    let invoke artifact =
      Masc.Keeper_image_read.handle ~config ~meta
        ~args:(`Assoc [ "artifact", `String artifact ]) ()
    in
    let detail_of artifact =
      let rejected = invoke artifact in
      assert (rejected.disposition <> Tool_result.Completed ());
      let data =
        match rejected.data with
        | Some data -> data
        | None -> failwith "absent read failure did not retain its typed data"
      in
      assert (assoc_string "error" data = "artifact_not_found");
      assoc_string "detail" data
    in
    let evicted_detail = detail_of first.sha256 in
    assert (String_util.contains_substring evicted_detail "evicted by the store's LRU prune");
    assert (not (String_util.contains_substring evicted_detail "never stored"));
    let unknown_detail = detail_of (String.make 64 'a') in
    assert (String_util.contains_substring unknown_detail "never stored");
    assert (not (String_util.contains_substring unknown_detail "LRU prune"));
    let other = put_ephemeral ~keeper:"other-frame-owner" ~now:300.0 (png ^ "-other-owner") in
    let other_detail = detail_of other.sha256 in
    assert (String_util.contains_substring other_detail "reserved for Keeper other-frame-owner");
    assert (String_util.contains_substring other_detail "retention boundary, not eviction");
    (* Shared bytes: another Keeper still pins them, so evicting this Keeper's
       pin leaves the metadata behind and the cause names the lost pin. *)
    let shared = put_ephemeral ~keeper:meta.name ~now:400.0 png in
    ignore (put_ephemeral ~keeper:"other-frame-owner" ~now:410.0 png);
    ignore (put_ephemeral ~keeper:meta.name ~now:500.0 (png ^ "-next"));
    assert (Attachment_store.get_meta_by_sha256 store ~sha256:shared.sha256 <> Ok None);
    assert (not (Attachment_store.evicted_marker_exists store ~sha256:shared.sha256));
    let shared_detail = detail_of shared.sha256 in
    assert (String_util.contains_substring shared_detail "ephemeral pin for it is gone");
    assert (String_util.contains_substring shared_detail "not a read failure");
    assert (not (String_util.contains_substring shared_detail "eviction marker remains")))
;;

let run_all () =
  test_acp_failure_advances_timeout_standing_and_exception_handling ();
  test_native_image_admission_continues_turn ();
  test_native_image_read_artifact_and_authority ();
  test_native_image_read_history_media ();
  test_native_image_read_absent_cause ();
  test_native_image_admission ();
  test_structured_response_states_never_accept_valid_vision_json ();
  test_missing_vision_guidance_never_calls_provider ();
  test_generated_sandbox_image_reaches_vision ();
  test_artifact_failures_are_classified ();
  test_browser_screenshot_rejects_invalid_client ();
  test_browser_screenshot_rejects_invalid_observation ();
  test_browser_screenshot_reaches_vision_reader ();
  test_browser_screenshot_rejects_bad_pixels ();
  test_browser_screenshot_preserves_space ();
  test_native_browser_screenshot_artifact_scope ();
  test_vision_output_tokens_default_and_env ();
  test_truncated_structured_response_reads_as_truncation ();
  test_max_tokens_failover_preserves_image_and_candidate_wire_limits ();
  test_max_tokens_exhaustion_remains_visible_tool_failure ();
  test_non_length_response_does_not_trigger_vision_failover ();
  test_length_failover_preserves_candidate_http_recovery ();
  test_message_of_request ();
  test_provider_for_vision_preserves_configured_max_tokens ();
  test_provider_for_vision_leaves_thinking_uncontrolled ();
  test_max_image_bytes_reads_env_config ();
  test_vision_env_knobs_are_bounded ();
  test_missing_eio_context_is_runtime_failure ();
  test_missing_clock_is_runtime_failure_without_provider_call ();
  test_unknown_magic_bytes_are_policy_rejection ();
  test_oversize_image_is_runtime_failure_before_provider_call ();
  test_temp_runtime_toml_restores_runtime_cache ();
  test_image_capable_vision_runtime_is_admitted_without_schema_capability ();
  test_provider_for_vision_uses_runtime_temperature ();
  test_uncapped_vision_fallback_reaches_provider ();
  test_invalid_structured_vision_response_is_runtime_failure ();
  test_run_vision_invalid_structured_response_is_typed ();
  test_request_names_the_format_of_the_bytes ();
  test_failed_vision_candidates_keep_private_response_evidence ();
  test_explicit_vision_runtime_selection ();
  test_retryable_provider_error_tries_next_runtime ();
  test_invalid_structured_response_tries_next_runtime ();
  test_end_turn_broken_json_walks_and_exhaustion_reports_typed_failure ();
  test_candidate_policy_error_tries_next_runtime ();
  test_policy_error_on_every_candidate_is_reported ();
  test_policy_error_then_transient_reports_the_last_candidate ();
  test_capacity_failover_preserves_image ();
  test_capacity_exhaustion_retains_size_failure ();
  test_candidate_failover_is_not_cut_off_by_local_deadline ();
  test_credential_error_tries_next_runtime ();
  test_accept_rejected_advances_to_the_next_candidate ();
  test_accept_rejected_first_candidate_lets_the_second_answer ();
  test_eager_eviction_reason_preserves_typed_outcome ();
  test_delegate_eager_eviction_stores_image_and_removes_inline_block ();
  test_fallback_projection_preserves_artifacts_and_caches_each_mode ();
  test_fallback_reference_projection_is_explicitly_unread ();
  test_fallback_semantic_read_is_cached_after_completion ();
  test_failed_read_keeps_its_artifact_and_the_next_image_is_read ();
  test_answer_retries_share_only_this_walks_successes ();
  test_partial_walk_retries_unfinished_images ();
  test_reuse_respects_reader_choice_and_holds ();
  test_failed_reader_still_precedes_saved_fallback ();
  test_reuse_rechecks_pinned_account_and_prompt ();
  test_fallback_read_receives_the_walks_excluded_runtimes ();
  test_cancelled_fallback_read_can_retry_without_cached_failure ();
  test_vision_candidate_cancellation_does_not_failover ();
  test_candidate_rows_join_parent_tool_call ();
  test_cancelled_candidate_leaves_start_and_cancelled_rows ();
  test_delegate_eviction_reads_the_bytes_not_the_declared_type ();
  test_delegate_eviction_rejects_oversize_before_store ();
  test_projected_blocks_have_no_image_modality ();
  test_vision_candidates_follow_quota_window ();
  test_vision_402_marks_the_account_exhausted_and_moves_on ();
  run_candidate_standing ();
  print_endline "test_keeper_vision_tool: all assertions passed"

let () =
  match Array.to_list Sys.argv with
  | [_] -> run_all ()
  | [_; "--browser-screenshot"] ->
      test_browser_screenshot_reaches_vision_reader ();
      test_browser_screenshot_preserves_space ();
      test_native_browser_screenshot_artifact_scope ();
      print_endline "test_keeper_vision_tool: browser screenshot scenario passed"
  | [_; "--candidate-standing"] ->
      run_candidate_standing ();
      print_endline "test_keeper_vision_tool: candidate standing scenarios passed"
  | _ -> invalid_arg "usage: test_keeper_vision_tool.exe [--browser-screenshot|--candidate-standing]"
