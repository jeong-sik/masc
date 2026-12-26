open Llm_provider
open Types

let check_bool = Alcotest.(check bool)

let check_int = Alcotest.(check int)

let contract replay_policy : Reasoning_replay_contract.t =
  { replay_policy; streaming = No_streaming_reasoning; output_wire = No_output_control; content_carrier = Canonical_blocks }
;;

let source
      ?(kind = Provider_config.OpenAI_compat)
      ?(base_url = "https://provider.example")
      ?(request_path = "/v1/chat/completions")
      ?(model_id = "model-a")
      replay_policy
  =
  match
    Types.Reasoning_source.create
      ~provider_kind:kind
      ~provider_instance:
        (Types.Reasoning_source.provider_instance ~base_url ~request_path)
      ~canonical_model_id:model_id
      ~replay_contract:(contract replay_policy)
  with
  | Ok source -> source
  | Error detail -> Alcotest.fail detail
;;

let message ?(origin=Types.Conversation) ?(metadata = []) role content : message =
  { origin; role; content; name = None; tool_call_id = None; metadata }
;;

let with_source source role content =
  message ~metadata:(Types.Reasoning_source.metadata source) role content
;;

let reasoning_supported = function
  | Thinking _ | ReasoningDetails _ | RedactedThinking _ -> true
  | Text _ | ToolUse _ | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ -> false
;;

(* Rotation defaults to the strictest declared rule so existing expectations
   keep exercising exact-source matching; the rotation-specific cases pass
   [~rotation] explicitly. *)
let project
      ?(rotation = Reasoning_replay_contract.Require_identical_source)
      ~target
      ~policy
      messages
  =
  let replay_capability : Reasoning_dialect.replay_capability =
    { target
    ; contract =
        { Reasoning_replay_contract.replay_policy = policy
        ; streaming = Reasoning_replay_contract.No_streaming_reasoning
        ; output_wire = Reasoning_replay_contract.No_output_control; content_carrier = Canonical_blocks
        }
    ; rotation
    }
  in
  Reasoning_history_projection.project
    ~assistant_has_payload:(fun content -> content <> [])
    ~reasoning_block_supported:reasoning_supported
    ~replay_capability
    messages
;;

let content_has_reasoning content =
  List.exists (function
    | Thinking _ | ReasoningDetails _ | RedactedThinking _ -> true
    | Text _ | ToolUse _ | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ -> false)
    content
;;

let tool_result tool_use_id =
  ToolResult
    { tool_use_id
    ; content = "ok"
    ; outcome = Tool_succeeded
    ; json = None
    ; content_blocks = None
    }
;;

let non_replaying_capabilities =
  { Capabilities.default_capabilities with
    supports_reasoning = true
  ; reasoning_replay_override = Force_no_replay
  }
;;

let latest_user_turn_capabilities =
  { Capabilities.default_capabilities with
    supports_reasoning = true
  ; thinking_control_format = Chat_template_kwargs
  ; preserve_thinking_control_format = Chat_template_kwargs_preserve_thinking
  ; reasoning_replay_override = Force_latest_user_turn_tool_calls
  }
;;

let source_for_config config =
  match Reasoning_dialect.reasoning_source_for_provider_config config with
  | Ok source -> source
  | Error detail -> Alcotest.fail detail
;;

let reasoning_block_count messages =
  List.fold_left
    (fun total (message : message) ->
       total
       + List.length (List.filter reasoning_supported message.content))
    0
    messages
;;

let history_with_reasoning source =
  [ message User [ Text "first request" ]
  ; with_source source Assistant [ Thinking { content = "deliberation"; signature = None }; Text "answer" ]
  ; message User [ Text "second request" ]
  ]
;;

(* Creation-prefix binding: a signed thinking block replays only while the
   system prompt, the tools, the controls, and every byte before it are
   unchanged. The live failure these pin: round one carries an extra-context
   block the post-tool round drops, so round two's replay of round one's
   thinking fails the whole request with an unretryable "Invalid signature
   in thinking block" 400. The fold drops the stale block instead, and the
   turn proceeds. *)

let anthropic_build_config () =
  Provider_config.make
    ~kind:Anthropic
    ~model_id:"claude-sonnet-5-5"
    ~base_url:"https://api.anthropic.com"
    ~max_tokens:4096
    ~system_prompt:"keeper system"
    ~model_capabilities_override:
      { (Capabilities.capabilities_of_kind Provider_config.Anthropic) with
        reasoning_replay_override = Capabilities.Force_latest_user_turn_tool_calls
      }
    ()
;;

let anthropic_build_config_variant
      ?(system = "keeper system")
      ?temperature
      ?tool_choice
      ?cache_system_prompt
      ?cap_override
      ()
  =
  let model_capabilities_override =
    match cap_override with
    | Some caps -> caps
    | None ->
      { (Capabilities.capabilities_of_kind Provider_config.Anthropic) with
        reasoning_replay_override = Capabilities.Force_latest_user_turn_tool_calls
      }
  in
  Provider_config.make
    ~kind:Anthropic
    ~model_id:"claude-sonnet-5-5"
    ~base_url:"https://api.anthropic.com"
    ~max_tokens:4096
    ~system_prompt:system
    ?temperature
    ?tool_choice
    ?cache_system_prompt
    ~model_capabilities_override
    ()
;;

let prefix_test_tool_schema =
  `Assoc
    [ "name", `String "inspect"
    ; "description", `String "inspect something"
    ; "input_schema", `Assoc [ "type", `String "object" ]
    ]
;;

let stamped_assistant ~config ~request_messages ~tools response_content =
  let prefix =
    Backend_anthropic.transmitted_reasoning_prefix
      ~config
      ~messages:request_messages
      ~tools
      ~response_content
      ()
  in
  check_bool "the producing request records a digest" true (Option.is_some prefix);
  let telemetry =
    { Types.default_inference_telemetry with
      reasoning_source = Some (source_for_config config)
    ; reasoning_prefix = prefix
    }
  in
  let response =
    { Types.id = "msg_test_round_one"
    ; model = "claude-sonnet-5-5"
    ; unreadable_tool_uses = []
    ; stop_reason = Types.EndTurn
    ; content = response_content
    ; usage = None
    ; telemetry = Some telemetry
    }
  in
  match Types.assistant_message_of_response response with
  | Ok message -> message
  | Error _ -> Alcotest.fail "a sourced response must stamp"
;;

let wire_content_types body =
  let open Yojson.Safe.Util in
  Yojson.Safe.from_string body |> member "messages" |> to_list
  |> List.map (fun message ->
      message |> member "content" |> to_list
      |> List.map (fun block -> block |> member "type" |> to_string))
;;

let valid_prefix_for_tag_tests =
  { Types.Reasoning_prefix.request_digest = Agent_core_sha256.digest_string "request"
  ; message_digest = Agent_core_sha256.digest_string "message"
  }
;;

let invalid_prefix_entries =
  let key, _ = Types.Reasoning_prefix.entry valid_prefix_for_tag_tests in
  [ ( key
    , `Assoc
        [ "request_digest", `String "not-hex"
        ; "message_digest", `String (String.make 64 'b')
        ] )
  ]
;;

let drop_testable =
  Alcotest.testable Reasoning_history_projection.pp_prefix_drop ( = )
;;

let fold_role_tag = function
  | System -> "system"
  | User -> "user"
  | Assistant -> "assistant"
  | Tool -> "tool"
;;

let fold ~head messages =
  Reasoning_history_projection.verify_prefix_binding
    ~head
    ~encode_block:Api_common.content_block_to_json
    ~message_header:(fun (message : message) -> ["role",`String (fold_role_tag message.role)])
    messages
;;

let assistant_with_prefix_entries ~config entries content =
  message
    ~metadata:(Types.Reasoning_source.metadata (source_for_config config) @ entries)
    Assistant
    content
;;

let stored_message_digest_exn (message : message) =
  match Types.Reasoning_prefix.classify message.metadata with
  | Present prefix -> prefix.Types.Reasoning_prefix.message_digest
  | Absent | Invalid | Duplicate -> Alcotest.fail "expected a stamped message"
;;

(* Stamps a response the way the record side does: the request digest is the
   chain over what the request would send, drops included. *)
let stamp_over ~head ~request_messages content =
  let verdict = fold ~head request_messages in
  let prefix =
    { Types.Reasoning_prefix.request_digest =
        verdict.Reasoning_history_projection.final_digest
    ; message_digest =
        Reasoning_history_projection.content_wire_digest
          ~encode_block:Api_common.content_block_to_json
          content
    }
  in
  message
    ~metadata:
      (Types.Reasoning_source.metadata (source_for_config (anthropic_build_config ()))
       @ Types.Reasoning_prefix.metadata prefix)
    Assistant
    content
;;

(* A restart reads the history back from its stored form. *)
let reload_through_checkpoint (stored : message) =
  let media_store = Agent_core.History.Memory_store.create () in
  let media_failed error = Alcotest.fail (Agent_core.History.show_media_error error) in
  match Agent_core.History.of_wire_message media_store stored with
  | Error error -> media_failed error
  | Ok history ->
    let json = Agent_core.Checkpoint.message_to_json history in
    (match
       Agent_core.Checkpoint.message_of_json
         (Yojson.Safe.from_string (Yojson.Safe.to_string json))
     with
     | Error _ -> Alcotest.fail "the checkpoint round trip failed"
     | Ok reloaded ->
       (match Agent_core.History.to_wire_message media_store reloaded with
        | Ok reloaded -> reloaded
        | Error error -> media_failed error))
;;
