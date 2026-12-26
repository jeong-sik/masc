open Llm_provider
open Types
open Test_provider_agnostic_reasoning_replay_fixture

let content_has_tool_use =
  List.exists (function
    | ToolUse _ -> true
    | Text _
    | Thinking _
    | ReasoningDetails _
    | RedactedThinking _
    | ToolReference _ | ToolResult _
    | Image _
    | Document _
    | Audio _ -> false)
;;

let test_source_exactness_and_classification () =
  let left = source All_assistant_messages in
  let same = source All_assistant_messages in
  let other_endpoint = source ~base_url:"https://other.example" All_assistant_messages in
  let other_model = source ~model_id:"model-b" All_assistant_messages in
  check_bool "same exact source" true (Types.Reasoning_source.equal left same);
  check_bool
    "endpoint identity differs"
    false
    (Types.Reasoning_source.equal left other_endpoint);
  check_bool
    "model identity differs"
    false
    (Types.Reasoning_source.equal left other_model);
  (match Types.Reasoning_source.classify (Types.Reasoning_source.metadata left) with
   | Present actual ->
     check_bool "metadata round-trip" true (Reasoning_source.equal left actual)
   | Absent | Invalid | Duplicate -> Alcotest.fail "expected present source");
  let entry = Types.Reasoning_source.entry left in
  match Types.Reasoning_source.classify [ entry; entry ] with
  | Duplicate -> ()
  | Absent | Present _ | Invalid -> Alcotest.fail "expected duplicate source"
;;

let test_whole_history_source_filtering () =
  let target = source All_assistant_messages in
  let foreign = source ~model_id:"foreign" All_assistant_messages in
  let messages =
    [ with_source target Assistant [ Thinking { content = "keep"; signature = None } ]
    ; with_source foreign Assistant [ Thinking { content = "foreign"; signature = None } ]
    ; message Assistant [ Thinking { content = "unsourced"; signature = None } ]
    ; message User [ Text "next" ]
    ]
  in
  match project ~target ~policy:All_assistant_messages messages with
  | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
  | Ok projection ->
    check_int
      "foreign and unsourced drops"
      2
      (List.length projection.reasoning_replay_drops);
    check_int
      "reasoning-only empty assistants removed"
      2
      (List.length projection.removed_empty_assistant_indices);
    check_int "kept assistant plus user" 2 (List.length projection.messages);
    let first = List.hd projection.messages in
    check_bool "exact-source reasoning remains" true (content_has_reasoning first.content)
;;

let test_tool_call_policy_applies_across_history () =
  let target = source Tool_call_assistant_messages_all_history in
  let messages =
    [ with_source
        target
        Assistant
        [ Thinking { content = "tool reasoning"; signature = None }
        ; ToolUse { id = "call"; name = "lookup"; input = `Assoc [] }
        ]
    ; message
        Tool
        [ ToolResult
            { tool_use_id = "call"
            ; content = "ok"
            ; outcome = Tool_succeeded
            ; json = None
            ; content_blocks = None
            }
        ]
    ; with_source
        target
        Assistant
        [ Thinking { content = "plain reasoning"; signature = None }; Text "answer" ]
    ]
  in
  match project ~target ~policy:Tool_call_assistant_messages_all_history messages with
  | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
  | Ok projection ->
    let first = List.nth projection.messages 0 in
    let last = List.nth projection.messages 2 in
    check_bool
      "tool-call assistant keeps reasoning"
      true
      (content_has_reasoning first.content);
    check_bool
      "plain assistant drops reasoning"
      false
      (content_has_reasoning last.content)
;;

let test_latest_user_turn_policy_keeps_only_current_tool_reasoning () =
  let target = source Tool_call_assistant_messages_latest_user_turn in
  let messages =
    [ message User [ Text "first request" ]
    ; with_source
        target
        Assistant
        [ Thinking { content = "old tool reasoning"; signature = None }
        ; ToolUse { id = "old-call"; name = "lookup"; input = `Assoc [] }
        ]
    ; message Tool [ tool_result "old-call" ]
    ; message User [ Text "current request" ]
    ; with_source
        target
        Assistant
        [ Thinking { content = "current tool reasoning"; signature = None }
        ; ToolUse { id = "current-call"; name = "inspect"; input = `Assoc [] }
        ]
    ; message Tool [ tool_result "current-call" ]
    ]
  in
  match
    project ~target ~policy:Tool_call_assistant_messages_latest_user_turn messages
  with
  | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
  | Ok projection ->
    check_int
      "message and tool-result history is lossless"
      6
      (List.length projection.messages);
    check_int
      "only the older reasoning artifact is dropped"
      1
      (List.length projection.reasoning_replay_drops);
    let old_assistant = List.nth projection.messages 1 in
    let current_assistant = List.nth projection.messages 4 in
    check_bool "old tool call remains" true (content_has_tool_use old_assistant.content);
    check_bool
      "old reasoning is removed"
      false
      (content_has_reasoning old_assistant.content);
    check_bool
      "current tool reasoning remains"
      true
      (content_has_reasoning current_assistant.content)
;;

(* Live incident 2026-08-24 (task-514): every keeper provider round appends the
   extra-system-context carrier as a trailing User-role message, so the
   "latest user turn" anchored on the carrier and every reasoning block in the
   request was dropped, every round. The carrier must be invisible to the
   latest-user boundary while a real trailing user message still resets it. *)
let extra_context_carrier () =
  message
    ~origin:Types.System_context
    User
    [ Text "[system context] world state" ]
;;

let test_latest_user_turn_policy_ignores_extra_context_carrier () =
  let target = source Tool_call_assistant_messages_latest_user_turn in
  let messages =
    [ message User [ Text "current request" ]
    ; with_source
        target
        Assistant
        [ Thinking { content = "current tool reasoning"; signature = None }
        ; ToolUse { id = "current-call"; name = "inspect"; input = `Assoc [] }
        ]
    ; message Tool [ tool_result "current-call" ]
    ; extra_context_carrier ()
    ; message ~origin:Recovery_instruction User [Text "correct the rejected tool name"]
    ; message ~origin:Tool_result_followup User [Text "tool image description"]
    ; message ~origin:Agent_instruction User [Text "runtime range preamble"]
    ]
  in
  match
    project ~target ~policy:Tool_call_assistant_messages_latest_user_turn messages
  with
  | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
  | Ok projection ->
    check_int "no reasoning dropped" 0 (List.length projection.reasoning_replay_drops);
    let assistant = List.nth projection.messages 1 in
    check_bool
      "reasoning after the real user turn survives the trailing carrier"
      true
      (content_has_reasoning assistant.content)
;;

let test_latest_user_turn_policy_real_trailing_user_still_resets () =
  let target = source Tool_call_assistant_messages_latest_user_turn in
  let messages =
    [ message User [ Text "first request" ]
    ; with_source
        target
        Assistant
        [ Thinking { content = "old tool reasoning"; signature = None }
        ; ToolUse { id = "old-call"; name = "lookup"; input = `Assoc [] }
        ]
    ; message Tool [ tool_result "old-call" ]
    ; message User [ Text "a person actually speaking" ]
    ]
  in
  match
    project ~target ~policy:Tool_call_assistant_messages_latest_user_turn messages
  with
  | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
  | Ok projection ->
    check_int
      "reasoning before the real user turn is dropped"
      1
      (List.length projection.reasoning_replay_drops);
    let assistant = List.nth projection.messages 1 in
    check_bool
      "old reasoning is removed"
      false
      (content_has_reasoning assistant.content)
;;

let test_carrier_only_history_preserves_tool_reasoning () =
  let target = source Tool_call_assistant_messages_latest_user_turn in
  let messages =
    [ extra_context_carrier ()
    ; with_source
        target
        Assistant
        [ Thinking { content = "unscoped reasoning"; signature = None }
        ; ToolUse { id = "call"; name = "lookup"; input = `Assoc [] }
        ]
    ; message Tool [ tool_result "call" ]
    ]
  in
  match
    project ~target ~policy:Tool_call_assistant_messages_latest_user_turn messages
  with
  | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
  | Ok projection ->
    let assistant = List.nth projection.messages 1 in
    check_bool
      "a control carrier cannot prove the retained tool exchange is closed"
      true
      (content_has_reasoning assistant.content)
;;

let test_latest_user_turn_policy_without_user_preserves_tool_reasoning () =
  let target = source Tool_call_assistant_messages_latest_user_turn in
  let messages =
    [ with_source
        target
        Assistant
        [ Thinking { content = "unscoped reasoning"; signature = None }
        ; ToolUse { id = "call"; name = "lookup"; input = `Assoc [] }
        ]
    ; message Tool [ tool_result "call" ]
    ]
  in
  match
    project ~target ~policy:Tool_call_assistant_messages_latest_user_turn messages
  with
  | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
  | Ok projection ->
    let assistant = List.hd projection.messages in
    check_bool "tool call remains" true (content_has_tool_use assistant.content);
    check_bool
      "a missing caller boundary preserves compatible tool reasoning"
      true
      (content_has_reasoning assistant.content)
;;

let test_selected_unsupported_block_fails_closed () =
  let target = source All_assistant_messages in
  let result =
    Reasoning_history_projection.project
      ~assistant_has_payload:(fun content -> content <> [])
      ~reasoning_block_supported:(fun _ -> false)
      ~replay_capability:
        { target
        ; contract =
            { Reasoning_replay_contract.replay_policy = All_assistant_messages
            ; streaming = Reasoning_replay_contract.No_streaming_reasoning
            ; output_wire = Reasoning_replay_contract.No_output_control; content_carrier = Canonical_blocks
            }
        ; rotation = Reasoning_replay_contract.Require_identical_source
        }
      [ with_source target Assistant [ Thinking { content = "x"; signature = None } ] ]
  in
  match result with
  | Error (Unsupported_reasoning_block _) -> ()
  | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
  | Ok _ -> Alcotest.fail "unsupported selected reasoning must fail"
;;

let test_explicit_preserve_promotes_latest_user_policy_to_full_history () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"model-a"
      ~base_url:"https://provider.example"
      ~model_capabilities_override:latest_user_turn_capabilities
      ~preserve_thinking:true
      ()
  in
  let source = source_for_config config in
  let dialect = Reasoning_dialect.for_provider_config config in
  check_bool
    "explicit preserve selects all assistant messages"
    true
    ((Reasoning_dialect.replay_contract dialect).replay_policy = All_assistant_messages);
  let messages =
    [ message User [ Text "first request" ]
    ; with_source
        source
        Assistant
        [ Thinking { content = "old tool reasoning"; signature = None }
        ; ToolUse { id = "old-call"; name = "lookup"; input = `Assoc [] }
        ]
    ; message Tool [ tool_result "old-call" ]
    ; message User [ Text "current request" ]
    ]
  in
  match
    Reasoning_history_projection.project_for_provider_config
      ~assistant_has_payload:(fun content -> content <> [])
      ~reasoning_block_supported:reasoning_supported
      config
      messages
  with
  | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
  | Ok projection ->
    let old_assistant = List.nth projection.messages 1 in
    check_bool
      "explicit preserve retains prior-turn reasoning"
      true
      (content_has_reasoning old_assistant.content)
;;

(* ── Agent Core contract S1.1/S3.1: identity read once, replay read from the record ── *)

let resolved_replay_policy config =
  (Reasoning_dialect.for_provider_config config).replay_policy
;;

let clear_thinking_capabilities preserve_thinking_control_format =
  { Capabilities.default_capabilities with
    supports_reasoning = true
  ; preserve_thinking_control_format
  }
;;

(* Pins provider replay policies and the distinction between a cleared user
   turn and the interleaved reasoning still needed by an active tool exchange. *)
let test_provider_replay_policy_matrix_pinned () =
  let cfg
        ?request_path
        ?enable_thinking
        ?preserve_thinking
        ~kind
        ~model_id
        ~base_url
        ()
    =
    Provider_config.make
      ?request_path
      ?enable_thinking
      ?preserve_thinking
      ~kind
      ~model_id
      ~base_url
      ()
  in
  let check label expected config =
    check_bool
      (Printf.sprintf
         "%s resolves %s (got %s)"
         label
         (Reasoning_replay_contract.show_replay_policy expected)
         (Reasoning_replay_contract.show_replay_policy (resolved_replay_policy config)))
      true
      (resolved_replay_policy config = expected)
  in
  check
    "anthropic"
    Reasoning_replay_contract.All_assistant_messages
    (cfg
       ~kind:Provider_config.Anthropic
       ~model_id:"claude-sonnet-5"
       ~base_url:"https://api.anthropic.com"
       ());
  check
    "gemini"
    Reasoning_replay_contract.All_assistant_messages
    (cfg
       ~kind:Provider_config.Gemini
       ~model_id:"gemini-3-pro"
       ~base_url:"https://generativelanguage.googleapis.com"
       ());
  check
    "ollama"
    Reasoning_replay_contract.Tool_call_assistant_messages_latest_user_turn
    (cfg
       ~kind:Provider_config.Ollama
       ~model_id:"qwen3"
       ~base_url:"http://localhost:11434"
       ());
  check
    "kimi"
    Reasoning_replay_contract.All_assistant_messages
    (cfg
       ~kind:Provider_config.Kimi
       ~model_id:"kimi-for-coding"
       ~base_url:"https://api.moonshot.ai"
       ());
  check
    "openai chat"
    Reasoning_replay_contract.No_replay
    (cfg
       ~kind:Provider_config.OpenAI_compat
       ~model_id:"gpt-5.4"
       ~base_url:"https://api.openai.com"
       ());
  check
    "openai responses"
    Reasoning_replay_contract.Provider_opaque_state
    (cfg
       ~request_path:"/v1/responses"
       ~kind:Provider_config.OpenAI_compat
       ~model_id:"gpt-5.4"
       ~base_url:"https://api.openai.com"
       ());
  List.iter
    (fun model_id ->
       let base_url = "https://api.z.ai" in
       let label suffix = Printf.sprintf "glm/%s %s" model_id suffix in
       (* An undeclared row keeps every assistant message as
          sent; only a declared [preserve_thinking = false] clears completed
          user turns. *)
       check
         (label "default")
         Reasoning_replay_contract.All_assistant_messages
         (cfg ~kind:Provider_config.Glm ~model_id ~base_url ());
       check
         (label "enable_thinking only")
         Reasoning_replay_contract.All_assistant_messages
         (cfg ~enable_thinking:true ~kind:Provider_config.Glm ~model_id ~base_url ());
       check
         (label "preserve only")
         Reasoning_replay_contract.All_assistant_messages
         (cfg ~preserve_thinking:true ~kind:Provider_config.Glm ~model_id ~base_url ());
       check
         (label "declared clearing")
         Reasoning_replay_contract.Tool_call_assistant_messages_latest_user_turn
         (cfg ~preserve_thinking:false ~kind:Provider_config.Glm ~model_id ~base_url ());
       check
         (label "disabled thinking overrides preservation")
         Reasoning_replay_contract.No_replay
         (cfg ~enable_thinking:false ~preserve_thinking:true
            ~kind:Provider_config.Glm ~model_id ~base_url ());
       check
         (label "thinking disabled")
         Reasoning_replay_contract.No_replay
         (cfg ~enable_thinking:false ~kind:Provider_config.Glm ~model_id ~base_url ());
       check
         (label "enable + preserve")
         Reasoning_replay_contract.All_assistant_messages
         (cfg
            ~enable_thinking:true
            ~preserve_thinking:true
            ~kind:Provider_config.Glm
            ~model_id
            ~base_url
            ());
       check
         (label "enable + declared clearing")
         Reasoning_replay_contract.Tool_call_assistant_messages_latest_user_turn
         (cfg
            ~enable_thinking:true
            ~preserve_thinking:false
            ~kind:Provider_config.Glm
            ~model_id
            ~base_url
            ()))
    [ "glm-5"; "glm-5.2"; "glm-unlisted" ]
;;

let test_clear_thinking_replay_requires_catalog_reasoning_support () =
  let previous = Llm_provider.Catalog_snapshot.current () in
  let restore () = Llm_provider.Catalog_snapshot.publish previous in
  let catalog = match Model_catalog.load_default () with
    | Ok catalog -> catalog
    | Error detail -> Alcotest.fail detail in
  Fun.protect ~finally:restore (fun () ->
    Llm_provider.Catalog_snapshot.publish
      (Agent_core_test_deps.admit_catalogs ~models:(Some catalog));
    List.iter (fun model_id ->
      let config = Provider_config.make
          ~kind:Glm ~provider_id:"glm" ~model_id ~base_url:"https://api.z.ai"
          () in
      let caps = match Provider_config.capabilities_for_config_model config with
        | Some caps -> caps
        | None -> Alcotest.failf "missing catalog row for glm/%s" model_id in
      check_bool (model_id ^ " declares reasoning support") true
        caps.supports_reasoning;
      check_bool (model_id ^ " declares the clear-thinking wire") true
        (caps.preserve_thinking_control_format = Thinking_object_clear_thinking);
      let source = source_for_config config in
      let messages =
        [ message User [Text "question"]
        ; with_source source Assistant
            [ Thinking {content="catalog reasoning"; signature=None}
            ; ToolUse {id="catalog-call";name="inspect";input=`Assoc []} ]
        ; message Tool [tool_result "catalog-call"] ]
        |> List.map reload_through_checkpoint in
      List.iter (fun (label, config) ->
        let wire = Backend_glm.build_request ~config ~messages ()
          |> Yojson.Safe.from_string in
        let open Yojson.Safe.Util in
        let wire_messages = wire |> member "messages" |> to_list in
        let reasoning = wire_messages |> List.filter_map (fun item ->
          match member "reasoning_content" item with
          | `String value -> Some value
          | _ -> None) in
        Alcotest.(check (list string)) (model_id ^ " " ^ label)
          ["catalog reasoning"] reasoning;
        Alcotest.(check string) "capability gating retains the tool call" "catalog-call"
          (List.nth wire_messages 1 |> member "tool_calls" |> to_list |> List.hd
           |> member "id" |> to_string);
        Alcotest.(check string) "capability gating retains the tool result" "catalog-call"
          (List.nth wire_messages 2 |> member "tool_call_id" |> to_string))
        [ "default thinking", config
        ; "explicit thinking", {config with enable_thinking=Some true}
        ; "explicit preservation",
          {config with enable_thinking=Some true; preserve_thinking=Some true} ])
      ["glm-5.2";"glm-5.3-flash"])
;;

(* No GLM catalog row declares [supports_reasoning = false], so the other
   direction of the gate is driven through an injected capability: a row that
   declares the clear-thinking wire but no reasoning support sends no
   [reasoning_content], and the tool call and its result stay on the wire. *)
let test_clear_thinking_replay_drops_reasoning_without_support () =
  let capabilities =
    { (clear_thinking_capabilities Capabilities.Thinking_object_clear_thinking) with
      Capabilities.supports_reasoning = false }
  in
  let config =
    Provider_config.make
      ~kind:Glm
      ~provider_id:"glm"
      ~model_id:"injected-glm-without-reasoning"
      ~base_url:"https://api.z.ai"
      ~model_capabilities_override:capabilities
      ()
  in
  let source = source_for_config config in
  let messages =
    [ message User [Text "question"]
    ; with_source source Assistant
        [ Thinking {content="stored reasoning"; signature=None}
        ; ToolUse {id="injected-call";name="inspect";input=`Assoc []} ]
    ; message Tool [tool_result "injected-call"] ]
    |> List.map reload_through_checkpoint in
  List.iter (fun (label, config) ->
    let wire = Backend_glm.build_request ~config ~messages ()
      |> Yojson.Safe.from_string in
    let open Yojson.Safe.Util in
    let wire_messages = wire |> member "messages" |> to_list in
    let reasoning = wire_messages |> List.filter_map (fun item ->
      match member "reasoning_content" item with
      | `String value -> Some value
      | _ -> None) in
    Alcotest.(check (list string)) label [] reasoning;
    Alcotest.(check string) (label ^ " retains the tool call") "injected-call"
      (List.nth wire_messages 1 |> member "tool_calls" |> to_list |> List.hd
       |> member "id" |> to_string);
    Alcotest.(check string) (label ^ " retains the tool result") "injected-call"
      (List.nth wire_messages 2 |> member "tool_call_id" |> to_string))
    [ "default thinking", config
    ; "explicit thinking", {config with enable_thinking=Some true}
    ; "explicit preservation",
      {config with enable_thinking=Some true; preserve_thinking=Some true} ]
;;

(* The preserved-thinking replay gate is selected by the declared
   [preserve_thinking_control_format], not by the provider kind. Both directions
   are asserted: the gate turns on for a non-GLM kind that declares the wire and
   stays off for the GLM kind that does not. Reverting to a [config.kind = Glm]
   predicate turns both red. *)
let test_clear_thinking_gate_is_capability_not_identity () =
  let preserved kind capabilities =
    Provider_config.make
      ~kind
      ~model_id:"gate-probe"
      ~base_url:"https://gate.example"
      ~model_capabilities_override:capabilities
      ~enable_thinking:true
      ~preserve_thinking:true
      ()
  in
  let cleared kind capabilities =
    Provider_config.make
      ~kind
      ~model_id:"gate-probe"
      ~base_url:"https://gate.example"
      ~model_capabilities_override:capabilities
      ~enable_thinking:true
      ~preserve_thinking:false
      ()
  in
  let declared =
    clear_thinking_capabilities Capabilities.Thinking_object_clear_thinking
  in
  let undeclared =
    clear_thinking_capabilities Capabilities.No_preserve_thinking_control
  in
  check_bool
    "non-GLM kind declaring the wire gets conditional replay"
    true
    (resolved_replay_policy (preserved Provider_config.OpenAI_compat declared)
     = Reasoning_replay_contract.All_assistant_messages);
  check_bool
    "declared default thinking permits preservation without a provider identity"
    true
    (resolved_replay_policy
       { (preserved Provider_config.OpenAI_compat declared) with enable_thinking = None }
     = Reasoning_replay_contract.All_assistant_messages);
  check_bool
    "non-GLM kind declaring the wire keeps the active tool exchange when clearing"
    true
    (resolved_replay_policy (cleared Provider_config.OpenAI_compat declared)
     = Reasoning_replay_contract.Tool_call_assistant_messages_latest_user_turn);
  check_bool
    "GLM kind without the declared wire does not get the gate"
    true
    (resolved_replay_policy (preserved Provider_config.Glm undeclared)
     = Reasoning_replay_contract.No_replay);
  check_bool
    "GLM kind declaring the wire still gets conditional replay"
    true
    (resolved_replay_policy (preserved Provider_config.Glm declared)
     = Reasoning_replay_contract.All_assistant_messages);
  check_bool
    "a declared wire on a row without reasoning support replays nothing"
    true
    (resolved_replay_policy
       (preserved
          Provider_config.Glm
          { declared with Capabilities.supports_reasoning = false })
     = Reasoning_replay_contract.No_replay)
;;

let check_glm_clear_thinking_retains_active_tool_exchange ~has_off_switch model_id =
  let config =
    Provider_config.make
      ~kind:Provider_config.Glm
      ~provider_id:"glm-coding"
      ~model_id
      ~base_url:"https://api.z.ai/api/coding/paas/v4"
      ~enable_thinking:true
      ~preserve_thinking:false
      ()
  in
  let source = source_for_config config in
  let assistant id reasoning =
    with_source source Assistant
      [ Thinking { content = reasoning; signature = None }
      ; ToolUse { id; name = "inspect"; input = `Assoc [] }
      ]
  in
  let messages =
    [ message User [ Text "Previous question" ]
    ; assistant "old-call" "OLD_REASONING"
    ; message Tool [ tool_result "old-call" ]
    ; message Assistant [ Text "Previous answer" ]
    ; message User [ Text "Current question" ]
    ; assistant "current-call" "CURRENT_REASONING\n  kept exactly  "
    ; message Tool [ tool_result "current-call" ]
    ; message ~origin:System_context User [ Text "World State changed" ]
    ]
  in
  let messages = List.map reload_through_checkpoint messages in
  let tools =
    [ `Assoc
        [ "name", `String "inspect"
        ; "description", `String "Inspect a value"
        ; "input_schema", `Assoc [ "type", `String "object" ]
        ]
    ]
  in
  let body config messages =
    Backend_glm.build_request ~config ~messages ~tools ()
    |> Yojson.Safe.from_string
  in
  let open Yojson.Safe.Util in
  let reasoning_values body =
    body |> member "messages" |> to_list
    |> List.filter_map (fun item ->
      match member "reasoning_content" item with
      | `String text -> Some text
      | _ -> None)
  in
  let check_reasoning label expected config messages =
    Alcotest.(check (list string)) label expected
      (body config messages |> reasoning_values)
  in
  let active = [ "CURRENT_REASONING\n  kept exactly  " ] in
  let cleared = body config messages in
  Alcotest.(check bool) "cross-turn thinking is cleared on the wire" true
    (cleared |> member "thinking" |> member "clear_thinking" |> to_bool);
  check_reasoning "clearing past turns preserves active tool reasoning"
    active config messages;
  check_reasoning "default thinking preserves active tool reasoning"
    active { config with enable_thinking = None } messages;
  check_reasoning "preserved thinking includes completed user turns"
    ("OLD_REASONING" :: active) { config with preserve_thinking = Some true }
    messages;
  check_reasoning "undeclared retention keeps completed user turns as sent"
    ("OLD_REASONING" :: active) { config with preserve_thinking = None }
    messages;
  if has_off_switch
  then
    check_reasoning "disabled thinking does not replay reasoning"
      [] { config with enable_thinking = Some false } messages;
  check_reasoning "plain assistant reasoning is not an active tool exchange"
    [] config
    [ message User [ Text "Current question" ]
    ; with_source source Assistant
        [ Thinking { content = "PLAIN_REASONING"; signature = None }; Text "Answer" ]
    ];
  check_reasoning "a new caller closes the old tool exchange"
    [] config (messages @ [ message User [ Text "Next question" ] ]);
  let wire = cleared |> member "messages" |> to_list in
  let calls = wire |> List.concat_map (fun item ->
    match member "tool_calls" item with `List calls -> calls | _ -> []) in
  Alcotest.(check (list string)) "tool calls survive reasoning selection"
    [ "old-call"; "current-call" ]
    (List.map (fun call -> call |> member "id" |> to_string) calls);
  let results = wire |> List.filter (fun item -> member "role" item = `String "tool") in
  Alcotest.(check (list string)) "tool results retain their call identities"
    [ "old-call"; "current-call" ]
    (List.map (fun item -> item |> member "tool_call_id" |> to_string) results)
;;

let test_glm_clear_thinking_retains_active_tool_exchange () =
  check_glm_clear_thinking_retains_active_tool_exchange ~has_off_switch:true "glm-5.2";
  (* GLM-5.3 and later always think: a request that turns it off is refused. *)
  check_glm_clear_thinking_retains_active_tool_exchange ~has_off_switch:false
    "glm-5.3-flash"
;;

(* ── Agent Core contract S3.1: the rotation drop is a declared policy ── *)

let test_rotation_policy_is_declared_per_dialect () =
  let rotation ?request_path ~kind ~model_id ~base_url () =
    Provider_config.make ?request_path ~kind ~model_id ~base_url ()
    |> Reasoning_dialect.for_provider_config
    |> Reasoning_dialect.rotation_policy
  in
  let check label expected actual =
    check_bool
      (Printf.sprintf
         "%s declares %s"
         label
         (Reasoning_replay_contract.show_rotation_policy expected))
      true
      (actual = expected)
  in
  check
    "anthropic signed thinking blocks"
    Reasoning_replay_contract.Require_identical_source
    (rotation
       ~kind:Provider_config.Anthropic
       ~model_id:"claude-sonnet-5"
       ~base_url:"https://api.anthropic.com"
       ());
  check
    "gemini thought signatures"
    Reasoning_replay_contract.Require_identical_source
    (rotation
       ~kind:Provider_config.Gemini
       ~model_id:"gemini-3-pro"
       ~base_url:"https://generativelanguage.googleapis.com"
       ());
  check
    "openai responses opaque state"
    Reasoning_replay_contract.Require_identical_source
    (rotation
       ~request_path:"/v1/responses"
       ~kind:Provider_config.OpenAI_compat
       ~model_id:"gpt-5.4"
       ~base_url:"https://api.openai.com"
       ());
  check
    "glm reasoning_content side channel"
    Reasoning_replay_contract.Allow_endpoint_rotation
    (rotation ~kind:Provider_config.Glm ~model_id:"glm-5" ~base_url:"https://api.z.ai" ());
  check
    "ollama thinking side channel"
    Reasoning_replay_contract.Allow_endpoint_rotation
    (rotation
       ~kind:Provider_config.Ollama
       ~model_id:"qwen3"
       ~base_url:"http://localhost:11434"
       ());
  check
    "kimi reasoning_content side channel"
    Reasoning_replay_contract.Allow_endpoint_rotation
    (rotation
       ~kind:Provider_config.Kimi
       ~model_id:"kimi-for-coding"
       ~base_url:"https://api.moonshot.ai"
       ())
;;

(* Only the Anthropic Messages wire lets a request omit selected
   reasoning, and only before the latest caller query. Every other wire keeps
   the whole selection required until its documents are read again. *)
let test_replay_obligation_is_declared_per_dialect () =
  let obligation ?request_path ~kind ~model_id ~base_url () =
    Provider_config.make ?request_path ~kind ~model_id ~base_url ()
    |> Reasoning_dialect.for_provider_config
    |> Reasoning_dialect.replay_obligation
  in
  let check label ~open_exchange actual =
    check_bool
      (Printf.sprintf "%s requires %s" label
         (if open_exchange then "only the open exchange" else "every selected message"))
      open_exchange
      (match actual with
       | Reasoning_replay_contract.Open_exchange_messages -> true
       | Every_selected_message -> false)
  in
  check "anthropic thinking" ~open_exchange:true
    (obligation
       ~kind:Provider_config.Anthropic
       ~model_id:"claude-sonnet-5"
       ~base_url:"https://api.anthropic.com"
       ());
  check "gemini thought signatures" ~open_exchange:false
    (obligation
       ~kind:Provider_config.Gemini
       ~model_id:"gemini-3-pro"
       ~base_url:"https://generativelanguage.googleapis.com"
       ());
  check "openai responses opaque state" ~open_exchange:false
    (obligation
       ~request_path:"/v1/responses"
       ~kind:Provider_config.OpenAI_compat
       ~model_id:"gpt-5.4"
       ~base_url:"https://api.openai.com"
       ());
  check "deepseek chat reasoning_content" ~open_exchange:false
    (obligation
       ~kind:Provider_config.OpenAI_compat
       ~model_id:"deepseek-v4.1-flash"
       ~base_url:"https://api.deepseek.com"
       ());
  check "glm reasoning_content side channel" ~open_exchange:false
    (obligation ~kind:Provider_config.Glm ~model_id:"glm-5" ~base_url:"https://api.z.ai" ());
  check "ollama thinking side channel" ~open_exchange:false
    (obligation
       ~kind:Provider_config.Ollama
       ~model_id:"qwen3"
       ~base_url:"http://localhost:11434"
       ());
  check "kimi reasoning_content side channel" ~open_exchange:false
    (obligation
       ~kind:Provider_config.Kimi
       ~model_id:"kimi-for-coding"
       ~base_url:"https://api.moonshot.ai"
       ())
;;

let incompatible_drop_count (projection : Reasoning_history_projection.t) =
  List.length
    (List.filter
       (fun (drop : Reasoning_history_projection.reasoning_replay_drop) ->
          match drop.reason with
          | Incompatible_reasoning_source _ -> true
          | Replay_policy_excluded _
          | Missing_reasoning_source
          | Reasoning_on_non_assistant -> false)
       projection.reasoning_replay_drops)
;;

(* Continuity across a rotation follows the declared rule, not a bare identity
   comparison: the same stored artifact and the same target are dropped under
   [Require_identical_source] and kept under [Allow_endpoint_rotation], while a
   model or replay-contract change is dropped under both. *)
let test_rotation_policy_drives_incompatible_drop () =
  let target = source All_assistant_messages in
  let rotated_endpoint =
    source ~base_url:"https://rotated.example" All_assistant_messages
  in
  let other_model = source ~model_id:"model-b" All_assistant_messages in
  let other_contract = source ~base_url:"https://rotated.example" No_replay in
  let history stored =
    [ with_source stored Assistant [ Thinking { content = "prior"; signature = None } ]
    ; message User [ Text "next" ]
    ]
  in
  let run ~rotation stored =
    match project ~rotation ~target ~policy:All_assistant_messages (history stored) with
    | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
    | Ok projection -> projection
  in
  check_int
    "identical-source rule drops an endpoint rotation"
    1
    (incompatible_drop_count
       (run ~rotation:Reasoning_replay_contract.Require_identical_source rotated_endpoint));
  let kept =
    run ~rotation:Reasoning_replay_contract.Allow_endpoint_rotation rotated_endpoint
  in
  check_int "endpoint-rotation rule keeps the artifact" 0 (incompatible_drop_count kept);
  check_bool
    "rotated reasoning survives into the projection"
    true
    (content_has_reasoning (List.hd kept.messages).content);
  check_int
    "endpoint-rotation rule still drops a model change"
    1
    (incompatible_drop_count
       (run ~rotation:Reasoning_replay_contract.Allow_endpoint_rotation other_model));
  check_int
    "endpoint-rotation rule still drops a replay-contract change"
    1
    (incompatible_drop_count
       (run ~rotation:Reasoning_replay_contract.Allow_endpoint_rotation other_contract))
;;

let suites =
  [ ( "replay policy"
    , [ Alcotest.test_case
            "provider replay policy matrix"
            `Quick
            test_provider_replay_policy_matrix_pinned
      ; Alcotest.test_case
            "clear-thinking replay requires catalog reasoning support"
            `Quick
            test_clear_thinking_replay_requires_catalog_reasoning_support
      ; Alcotest.test_case
            "clear-thinking replay drops reasoning without support"
            `Quick
            test_clear_thinking_replay_drops_reasoning_without_support
      ; Alcotest.test_case
            "clear-thinking gate is capability not identity"
            `Quick
            test_clear_thinking_gate_is_capability_not_identity
      ; Alcotest.test_case
            "GLM cleared thinking retains its active tool exchange"
            `Quick
            test_glm_clear_thinking_retains_active_tool_exchange
      ; Alcotest.test_case
            "rotation policy declared per dialect"
            `Quick
            test_rotation_policy_is_declared_per_dialect
      ; Alcotest.test_case
            "replay obligation declared per dialect"
            `Quick
            test_replay_obligation_is_declared_per_dialect
      ; Alcotest.test_case
            "rotation policy drives incompatible drop"
            `Quick
            test_rotation_policy_drives_incompatible_drop
      ; Alcotest.test_case
            "source exactness"
            `Quick
            test_source_exactness_and_classification
      ; Alcotest.test_case
            "whole-history filtering"
            `Quick
            test_whole_history_source_filtering
      ; Alcotest.test_case
            "tool-call policy"
            `Quick
            test_tool_call_policy_applies_across_history
      ; Alcotest.test_case
            "latest user turn policy"
            `Quick
            test_latest_user_turn_policy_keeps_only_current_tool_reasoning
      ; Alcotest.test_case
            "latest user turn policy preserves an exchange without a caller boundary"
            `Quick
            test_latest_user_turn_policy_without_user_preserves_tool_reasoning
      ; Alcotest.test_case
            "latest user turn policy ignores the extra-context carrier"
            `Quick
            test_latest_user_turn_policy_ignores_extra_context_carrier
      ; Alcotest.test_case
            "a real trailing user message still resets the boundary"
            `Quick
            test_latest_user_turn_policy_real_trailing_user_still_resets
      ; Alcotest.test_case
            "carrier-only history preserves tool reasoning"
            `Quick
            test_carrier_only_history_preserves_tool_reasoning
      ; Alcotest.test_case
            "explicit preserve promotes latest-user policy"
            `Quick
            test_explicit_preserve_promotes_latest_user_policy_to_full_history
      ; Alcotest.test_case
            "unsupported codec fails"
            `Quick
            test_selected_unsupported_block_fails_closed
      ] )
  ]
