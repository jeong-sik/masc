open Llm_provider
open Types
open Test_provider_agnostic_reasoning_replay_fixture

let test_assistant_message_requires_live_source () =
  let response : api_response =
    { id = "response"
    ; model = "model-a"
    ; unreadable_tool_uses = []
    ; stop_reason = EndTurn
    ; content = [ Thinking { content = "reasoning"; signature = None } ]
    ; usage = None
    ; telemetry = None
    }
  in
  (match Types.assistant_message_of_response response with
   | Error Reasoning_source_telemetry_missing -> ()
   | Error _ | Ok _ -> Alcotest.fail "missing telemetry must be explicit");
  let source = source All_assistant_messages in
  let telemetry =
    { Types.default_inference_telemetry with reasoning_source = Some source }
  in
  match
    Types.assistant_message_of_response { response with telemetry = Some telemetry }
  with
  | Error error -> Alcotest.fail (Types.show_assistant_message_error error)
  | Ok assistant ->
    (match Types.Reasoning_source.classify assistant.metadata with
     | Present actual ->
       check_bool "response source persisted" true (Reasoning_source.equal source actual)
     | Absent | Invalid | Duplicate -> Alcotest.fail "expected persisted source")
;;

let preserving_capabilities =
  { Capabilities.default_capabilities with
    reasoning_replay_override = Force_preserve_always
  }
;;

(* A caller that has to size a request before building one asks
   [Complete_common.transmitted_history]. If that answer and the serializer's
   own removal could differ, the caller would budget for bytes the wire drops —
   which is how a keeper ends up charging 23.6% of its window to reasoning the
   provider never receives. Both sides now run the same per-codec function; this
   pins that the answer tracks the replay contract rather than a second
   opinion. *)
let transmitted_history_exn ~config messages =
  match Complete_common.transmitted_history ~config messages with
  | Ok projected -> projected
  | Error error ->
    Alcotest.fail (Reasoning_history_projection.error_to_string error)
;;

let test_transmitted_history_drops_what_the_wire_drops () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"model-a"
      ~base_url:"https://provider.example"
      ~model_capabilities_override:non_replaying_capabilities
      ()
  in
  let dialect = Reasoning_dialect.for_provider_config config in
  check_bool
    "this config replays nothing"
    true
    ((Reasoning_dialect.replay_contract dialect).replay_policy = No_replay);
  let messages = history_with_reasoning (source_for_config config) in
  check_int "the history carries reasoning" 1 (reasoning_block_count messages);
  check_int
    "and the transmitted view carries none"
    0
    (reasoning_block_count (transmitted_history_exn ~config messages));
  check_int
    "while the conversation itself survives"
    3
    (List.length (transmitted_history_exn ~config messages))
;;

let test_transmitted_history_keeps_what_the_wire_keeps () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"model-a"
      ~base_url:"https://provider.example"
      ~model_capabilities_override:preserving_capabilities
      ()
  in
  let messages = history_with_reasoning (source_for_config config) in
  check_int
    "a replaying config transmits its reasoning"
    1
    (reasoning_block_count (transmitted_history_exn ~config messages))
;;

(* Anthropic signs each thinking block against the system prompt, the tools and
   every message before it, and rejects a replayed block when any of them
   changed. A caller that edits its history between requests declares
   [Force_latest_user_turn_tool_calls] on the capability row, and the Messages
   wire has to honor it: only the latest user turn's tool loop carries
   reasoning back, an earlier turn's signed block (tool-call or plain) is left
   out. Dropping is always accepted by the API; a stale block is a 400 that a
   retry cannot clear. *)
let test_anthropic_honors_a_latest_turn_replay_declaration () =
  let config =
    Provider_config.make
      ~kind:Anthropic
      ~model_id:"claude-sonnet-5-5"
      ~base_url:"https://api.anthropic.com"
      ~model_capabilities_override:
        { (Capabilities.capabilities_of_kind Provider_config.Anthropic) with
          reasoning_replay_override = Capabilities.Force_latest_user_turn_tool_calls
        }
      ()
  in
  let source = source_for_config config in
  let signed content = Thinking { content; signature = Some "signature-of-the-producing-request" } in
  let messages =
    [ message User [ Text "first request" ]
    ; with_source source Assistant [ signed "plain answer reasoning"; Text "first answer" ]
    ; message User [ Text "current request" ]
    ; with_source
        source
        Assistant
        [ signed "current tool reasoning"
        ; ToolUse { id = "current-call"; name = "inspect"; input = `Assoc [] }
        ]
    ; message Tool [ tool_result "current-call" ]
    ]
  in
  let projected = transmitted_history_exn ~config messages in
  check_int "the conversation itself survives" 5 (List.length projected);
  check_bool
    "an earlier turn's signed reasoning is not replayed"
    false
    (content_has_reasoning (List.nth projected 1).content);
  check_bool
    "the earlier answer text remains"
    true
    (List.exists (function Text "first answer" -> true | _ -> false) (List.nth projected 1).content);
  check_bool
    "the current tool loop keeps its reasoning"
    true
    (content_has_reasoning (List.nth projected 3).content)
;;

(* The agent pipeline admits every request body before it dispatches
   ([Pipeline_stage_route]: [admit_request_body], then [complete_serialized]
   or [complete_stream_serialized]), so a Keeper turn's response always
   arrives with an admitted body. It must still record its prefix, or the
   next round drops every thinking block as [Prefix_digest_absent]. *)
let admitted_round_one ~stream =
  let config = anthropic_build_config () in
  let tools = [ prefix_test_tool_schema ] in
  let carrier = message User [ Text "trigger"; Text "extra context block" ] in
  let response =
    { Types.id = "msg_admitted_round_one"
    ; model = "claude-sonnet-5-5"
    ; unreadable_tool_uses = []
    ; stop_reason = Types.EndTurn
    ; content =
        [ Thinking { content = "admitted round reasoning"; signature = Some "sig-admitted" }
        ; Text "admitted round text"
        ; ToolUse { id = "call-1"; name = "inspect"; input = `Assoc [] }
        ]
    ; usage = None
    ; telemetry = None
    }
  in
  let transport =
    Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
        (fun _ -> { Llm_transport.response = Ok response; latency_ms = None })
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> Ok response)
    })
  in
  let completed =
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let net = Eio.Stdenv.net env in
    let prepared = Complete.prepare_request ~config ~messages:[ carrier ] ~tools () in
    match Complete.admit_request_body ~stream prepared with
    | Error _ -> Alcotest.fail "the round-one body must be admitted"
    | Ok serialized ->
      if stream
      then
        (Complete.complete_stream_serialized
          ~sw
          ~net
          ~transport
          serialized
          ~on_event:ignore
          ()).Llm_provider.Completion_outcome.result
      else (Complete.complete_serialized ~sw ~net ~transport serialized ()).Llm_provider.Completion_outcome.result
  in
  match completed with
  | Error _ -> Alcotest.fail "the stubbed admitted completion must succeed"
  | Ok resp -> config, tools, carrier, resp
;;

let check_admitted_round_two_keeps_thinking ~stream =
  let config, tools, carrier, resp = admitted_round_one ~stream in
  check_bool
    "the admitted response records its prefix"
    true
    (match resp.telemetry with
     | Some telemetry -> Option.is_some telemetry.reasoning_prefix
     | None -> false);
  match Types.assistant_message_of_response resp with
  | Error _ -> Alcotest.fail "the admitted response must stamp"
  | Ok assistant ->
    let round_two = [ carrier; assistant; message Tool [ tool_result "call-1" ] ] in
    let body = Backend_anthropic.build_request ~config ~messages:round_two ~tools () in
    check_bool
      "round one's thinking replays in round two"
      true
      (List.mem "thinking" (List.nth (wire_content_types body) 1))
;;

let test_an_admitted_completion_keeps_thinking_for_the_next_round () =
  check_admitted_round_two_keeps_thinking ~stream:false
;;

let test_an_admitted_stream_keeps_thinking_for_the_next_round () =
  check_admitted_round_two_keeps_thinking ~stream:true
;;

(* Every codec has to answer, because the caller asks before it knows which
   serializer will run. The expectation is not written down per codec — it is
   read off that codec's own replay contract, so a codec whose dispatch was
   forgotten fails here instead of quietly returning unprojected history, and a
   codec whose contract legitimately differs is not forced to match its
   neighbours. *)
let test_every_codec_answers_its_own_contract () =
  List.iter
    (fun (label, kind, base_url) ->
       let config =
         Provider_config.make
           ~kind
           ~model_id:"model-a"
           ~base_url
           ~model_capabilities_override:non_replaying_capabilities
           ()
       in
       let dialect = Reasoning_dialect.for_provider_config config in
       (* The history's assistant message carries no tool call. *)
       let expected =
         match dialect.replay_policy with
         | Reasoning_dialect.All_assistant_messages -> 1
         | Reasoning_dialect.No_replay
         | Reasoning_dialect.Provider_opaque_state
         | Reasoning_dialect.Tool_call_assistant_messages_all_history
         | Reasoning_dialect.Tool_call_assistant_messages_latest_user_turn -> 0
       in
       let messages = history_with_reasoning (source_for_config config) in
       Alcotest.(check int)
         (label ^ ": transmits exactly what its contract replays")
         expected
         (reasoning_block_count (transmitted_history_exn ~config messages)))
    [ "openai-compatible", Provider_config.OpenAI_compat, "https://provider.example"
    ; "anthropic", Provider_config.Anthropic, "https://api.anthropic.com"
    ; "ollama", Provider_config.Ollama, "http://localhost:11434"
    ]
;;

let test_openai_chat_request_uses_whole_history_projection () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"model-a"
      ~base_url:"https://provider.example"
      ~model_capabilities_override:preserving_capabilities
      ()
  in
  let source = source_for_config config in
  let body =
    Backend_openai.build_request
      ~config
      ~messages:
        [ with_source
            source
            Assistant
            [ Thinking { content = "reasoning"; signature = None }; Text "answer" ]
        ]
      ()
    |> Yojson.Safe.from_string
  in
  let assistant = Yojson.Safe.Util.(body |> member "messages" |> to_list |> List.hd) in
  check_bool
    "reasoning stays in dedicated field"
    true
    Yojson.Safe.Util.(assistant |> member "reasoning_content" |> to_string = "reasoning");
  check_bool
    "visible answer remains distinct"
    true
    Yojson.Safe.Util.(assistant |> member "content" |> to_string = "answer")
;;

(* Ollama's OpenAI-compat layer reads incoming assistant [reasoning] into the
   template's thinking slot and ignores unknown members, so replay emitted as
   a fixed "reasoning_content" never reached the model there. The request-side
   field must mirror the dialect's declared streaming field. *)
let test_openai_chat_replay_field_mirrors_streaming_field () =
  let capabilities =
    { preserving_capabilities with
      reasoning_streaming_format = Capabilities.Delta_reasoning_field "reasoning"
    }
  in
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"model-a"
      ~base_url:"https://provider.example"
      ~model_capabilities_override:capabilities
      ()
  in
  let source = source_for_config config in
  let body =
    Backend_openai.build_request
      ~config
      ~messages:
        [ with_source
            source
            Assistant
            [ Thinking { content = "replayed"; signature = None }; Text "answer" ]
        ]
      ()
    |> Yojson.Safe.from_string
  in
  let assistant = Yojson.Safe.Util.(body |> member "messages" |> to_list |> List.hd) in
  check_bool
    "reasoning replays into the dialect's own field"
    true
    Yojson.Safe.Util.(assistant |> member "reasoning" |> to_string = "replayed");
  check_bool
    "the fixed field name is not emitted alongside"
    true
    Yojson.Safe.Util.(assistant |> member "reasoning_content" = `Null)
;;

(* OpenCode Go streams deepseek-v4.1-flash reasoning under either member, so
   its row declares both. Replay still writes one member: the first, which is
   the one the gateway documents. Writing both would send the text twice. *)
let test_openai_chat_replay_writes_the_first_of_two_declared_members () =
  let capabilities =
    { preserving_capabilities with
      reasoning_streaming_format =
        Capabilities.Delta_reasoning_field_either
          { replayed = "reasoning_content"; also_read = "reasoning" }
    }
  in
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"model-a"
      ~base_url:"https://provider.example"
      ~model_capabilities_override:capabilities
      ()
  in
  let source = source_for_config config in
  let body =
    Backend_openai.build_request
      ~config
      ~messages:
        [ with_source
            source
            Assistant
            [ Thinking { content = "replayed"; signature = None }; Text "answer" ]
        ]
      ()
    |> Yojson.Safe.from_string
  in
  let assistant = Yojson.Safe.Util.(body |> member "messages" |> to_list |> List.hd) in
  check_bool
    "reasoning replays into the first declared member"
    true
    Yojson.Safe.Util.(assistant |> member "reasoning_content" |> to_string = "replayed");
  check_bool
    "the second declared member is read only, never written"
    true
    Yojson.Safe.Util.(assistant |> member "reasoning" = `Null)
;;

let test_ollama_request_replays_native_thinking_field () =
  let capabilities =
    { preserving_capabilities with thinking_control_format = Ollama_think }
  in
  let config =
    Provider_config.make
      ~kind:Ollama
      ~model_id:"model-a"
      ~base_url:"http://localhost:11434"
      ~model_capabilities_override:capabilities
      ()
  in
  let source = source_for_config config in
  let body =
    Backend_ollama.build_request
      ~config
      ~messages:
        [ with_source
            source
            Assistant
            [ Thinking { content = "native reasoning"; signature = None }; Text "answer" ]
        ]
      ()
    |> Yojson.Safe.from_string
  in
  let assistant = Yojson.Safe.Util.(body |> member "messages" |> to_list |> List.hd) in
  check_bool
    "native thinking field"
    true
    Yojson.Safe.Util.(assistant |> member "thinking" |> to_string = "native reasoning")
;;

let ollama_native_capabilities reasoning_replay_override =
  { Capabilities.ollama_capabilities with
    supports_reasoning = true
  ; reasoning_replay_override
  }
;;

let test_ollama_native_default_replays_only_latest_user_turn_tool_thinking () =
  let config =
    Provider_config.make
      ~kind:Ollama
      ~model_id:"native-thinking-model"
      ~base_url:"http://localhost:11434"
      ~model_capabilities_override:(ollama_native_capabilities Default_reasoning_replay)
      ()
  in
  let dialect = Reasoning_dialect.for_provider_config config in
  check_bool
    "native default is latest-user-turn tool replay"
    true
    ((Reasoning_dialect.replay_contract dialect).replay_policy
     = Tool_call_assistant_messages_latest_user_turn);
  let source = source_for_config config in
  let body =
    Backend_ollama.build_request
      ~config
      ~messages:
        [ message User [ Text "old request" ]
        ; with_source
            source
            Assistant
            [ Thinking { content = "old reasoning"; signature = None }
            ; ToolUse { id = "old-call"; name = "old_lookup"; input = `Assoc [] }
            ]
        ; message Tool [ tool_result "old-call" ]
        ; message User [ Text "current request" ]
        ; with_source
            source
            Assistant
            [ Thinking { content = "current reasoning"; signature = None }
            ; ToolUse { id = "current-call"; name = "current_lookup"; input = `Assoc [] }
            ]
        ; message Tool [ tool_result "current-call" ]
        ]
      ()
    |> Yojson.Safe.from_string
  in
  let wire_messages = Yojson.Safe.Util.(body |> member "messages" |> to_list) in
  let expected_tool_call id name =
    `Assoc
      [ "id", `String id
      ; "type", `String "function"
      ; "function", `Assoc [ "name", `String name; "arguments", `Assoc [] ]
      ]
  in
  let expected_wire_messages =
    `List
      [ `Assoc [ "role", `String "user"; "content", `String "old request" ]
      ; `Assoc
          [ "tool_calls", `List [ expected_tool_call "old-call" "old_lookup" ]
          ; "role", `String "assistant"
          ; "content", `Null
          ]
      ; `Assoc
          [ "role", `String "tool"
          ; "tool_name", `String "old_lookup"
          ; "content", `String "ok"
          ]
      ; `Assoc [ "role", `String "user"; "content", `String "current request" ]
      ; `Assoc
          [ "thinking", `String "current reasoning"
          ; "tool_calls", `List [ expected_tool_call "current-call" "current_lookup" ]
          ; "role", `String "assistant"
          ; "content", `Null
          ]
      ; `Assoc
          [ "role", `String "tool"
          ; "tool_name", `String "current_lookup"
          ; "content", `String "ok"
          ]
      ]
  in
  check_bool
    "native replay preserves exact thinking/tool/result order"
    true
    (Yojson.Safe.equal (`List wire_messages) expected_wire_messages);
  let old_assistant = List.nth wire_messages 1 in
  let current_assistant = List.nth wire_messages 4 in
  check_bool
    "older turn thinking dropped"
    true
    Yojson.Safe.Util.(old_assistant |> member "thinking" = `Null);
  check_bool
    "current tool turn thinking retained"
    true
    Yojson.Safe.Util.(
      current_assistant |> member "thinking" |> to_string = "current reasoning")
;;

let test_ollama_native_catalog_replay_overrides_win () =
  let cases =
    [ Capabilities.Force_no_replay, Reasoning_replay_contract.No_replay
    ; ( Capabilities.Force_drop_without_tool_preserve_with_tool
      , Reasoning_replay_contract.Tool_call_assistant_messages_all_history )
    ; ( Capabilities.Force_latest_user_turn_tool_calls
      , Reasoning_replay_contract.Tool_call_assistant_messages_latest_user_turn )
    ; Capabilities.Force_preserve_always, Reasoning_replay_contract.All_assistant_messages
    ]
  in
  List.iteri
    (fun index (override, expected) ->
       let config =
         Provider_config.make
           ~kind:Ollama
           ~model_id:(Printf.sprintf "native-replay-override-%d" index)
           ~base_url:"http://localhost:11434"
           ~model_capabilities_override:(ollama_native_capabilities override)
           ()
       in
       let actual =
         Reasoning_dialect.for_provider_config config
         |> Reasoning_dialect.replay_contract
         |> fun contract -> contract.replay_policy
       in
       check_bool "catalog replay override remains authoritative" true (actual = expected))
    cases
;;

(* Every ollama_cloud row that states no replay contract of its own gets the
   provider's, on both wires a deployment may point at: the native /api/chat
   and the /v1 one. The rows are read from the default catalog, so a row added
   later is covered without being named here. *)
let test_undeclared_ollama_cloud_rows_replay_within_the_user_turn_on_both_wires () =
  let catalog =
    match Model_catalog.load_default () with
    | Ok catalog -> catalog
    | Error detail -> Alcotest.failf "default catalog did not load: %s" detail
  in
  let undeclared =
    Model_catalog.model_entries catalog
    |> List.filter (fun (entry : Model_catalog.model_entry) ->
      entry.provider_name = Some "ollama_cloud" && Option.is_none entry.reasoning_replay)
  in
  check_bool "ollama_cloud has rows without their own declaration" true (undeclared <> []);
  let wires =
    [ "native", Provider_config.Ollama, "https://ollama.com", "/api/chat"
    ; "/v1", Provider_config.OpenAI_compat, "https://ollama.com/v1", "/chat/completions"
    ]
  in
  List.iter
    (fun (entry : Model_catalog.model_entry) ->
       let model_id = Model_identifiers.Model_id.to_string entry.model_id in
       List.iter
         (fun (wire, kind, base_url, request_path) ->
            let config =
              Provider_config.make
                ~provider_id:"ollama_cloud"
                ~kind
                ~model_id
                ~base_url
                ~request_path
                ()
            in
            let actual = (Reasoning_dialect.for_provider_config config).replay_policy in
            check_bool
              (Printf.sprintf
                 "%s over %s replays the latest user turn's tool-call reasoning (got %s)"
                 model_id
                 wire
                 (Reasoning_replay_contract.show_replay_policy actual))
              true
              (actual
               = Reasoning_replay_contract.Tool_call_assistant_messages_latest_user_turn))
         wires)
    undeclared
;;

let test_openai_responses_replays_only_opaque_item () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"model-a"
      ~base_url:"https://api.example"
      ~request_path:"/v1/responses"
      ()
  in
  let source = source_for_config config in
  let opaque =
    Yojson.Safe.to_string
      (`Assoc
          [ "type", `String "reasoning"
          ; "id", `String "reasoning-item"
          ; "summary", `List []
          ; "encrypted_content", `String "opaque"
          ])
  in
  let body =
    Backend_openai_responses.build_request
      ~config
      ~messages:
        [ with_source
            source
            Assistant
            [ Thinking { content = "generic"; signature = None }
            ; RedactedThinking opaque
            ]
        ]
      ()
    |> Yojson.Safe.from_string
  in
  let input = Yojson.Safe.Util.(body |> member "input" |> to_list) in
  check_int "only opaque reasoning item remains" 1 (List.length input);
  check_bool
    "opaque item preserved"
    true
    Yojson.Safe.Util.(List.hd input |> member "type" |> to_string = "reasoning")
;;

let suites =
  [ ( "one codec at a time"
    , [ Alcotest.test_case
            "response source required"
            `Quick
            test_assistant_message_requires_live_source
      ; Alcotest.test_case
            "OpenAI chat boundary"
            `Quick
            test_openai_chat_request_uses_whole_history_projection
      ; Alcotest.test_case
            "replay field mirrors the streaming field"
            `Quick
            test_openai_chat_replay_field_mirrors_streaming_field
      ; Alcotest.test_case
            "replay writes the first of two declared members"
            `Quick
            test_openai_chat_replay_writes_the_first_of_two_declared_members
      ; Alcotest.test_case
            "Ollama native boundary"
            `Quick
            test_ollama_request_replays_native_thinking_field
      ; Alcotest.test_case
            "Ollama native latest-turn default"
            `Quick
            test_ollama_native_default_replays_only_latest_user_turn_tool_thinking
      ; Alcotest.test_case
            "Ollama catalog replay override wins"
            `Quick
            test_ollama_native_catalog_replay_overrides_win
      ; Alcotest.test_case
            "undeclared ollama_cloud rows replay within the user turn on both wires"
            `Quick
            test_undeclared_ollama_cloud_rows_replay_within_the_user_turn_on_both_wires
      ; Alcotest.test_case
            "OpenAI Responses opaque boundary"
            `Quick
            test_openai_responses_replays_only_opaque_item
      ; Alcotest.test_case
            "transmitted history drops what the wire drops"
            `Quick
            test_transmitted_history_drops_what_the_wire_drops
      ; Alcotest.test_case
            "transmitted history keeps what the wire keeps"
            `Quick
            test_transmitted_history_keeps_what_the_wire_keeps
      ; Alcotest.test_case
            "anthropic honors a latest-turn replay declaration"
            `Quick
            test_anthropic_honors_a_latest_turn_replay_declaration
      ; Alcotest.test_case
            "an admitted completion keeps thinking for the next round"
            `Quick
            test_an_admitted_completion_keeps_thinking_for_the_next_round
      ; Alcotest.test_case
            "an admitted stream keeps thinking for the next round"
            `Quick
            test_an_admitted_stream_keeps_thinking_for_the_next_round
      ; Alcotest.test_case
            "every codec answers its own contract"
            `Quick
            test_every_codec_answers_its_own_contract
      ] )
  ]
