open Llm_provider
open Types
open Test_provider_agnostic_reasoning_replay_fixture

let test_repeated_caller_boundary () =
  let policy = Reasoning_replay_contract.Tool_call_assistant_messages_latest_user_turn in
  let target = source policy in
  let caller = message User [Text "same query"] in
  let command id = with_source target Assistant
      [Thinking {content=id;signature=None}; ToolUse {id;name="lookup";input=`Assoc []}] in
  let quote = {caller with origin=Outside_context} in
  let history = [caller; command "old"; message Tool [tool_result "old"];
                 caller; quote; command "current"; message Tool [tool_result "current"]; quote] in
  match project ~target ~policy history with
  | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
  | Ok projection ->
    let drops = List.map (fun (d : Reasoning_history_projection.reasoning_replay_drop) ->
        d.message_index) projection.reasoning_replay_drops in
    Alcotest.(check (list int)) "only the earlier call loses reasoning" [1] drops;
    let retained = List.filter_map (fun (m : message) ->
        List.find_map (function Thinking {content;_} -> Some content | _ -> None) m.content)
        projection.messages in
    Alcotest.(check (list string)) "the repeated request opens a distinct turn" ["current"] retained
;;

let test_opaque_failure_coordinates () =
  let module P = Reasoning_history_projection in
  let policy = Reasoning_replay_contract.Provider_opaque_state in
  let target = source policy in
  let seen = ref [] in
  let opaque = RedactedThinking "opaque" in
  let supported block =
    seen := block :: !seen;
    match !seen with [_] -> true | _ -> false
  in
  let result =
    P.project ~control_lowering:Omit_historical_system_context
      ~assistant_has_payload:(fun _ -> true)
      ~reasoning_block_supported:supported
      ~replay_capability:{target; contract=contract policy; rotation=Require_identical_source}
      [ message ~origin:Historical_system_context User [Text "expired"]
      ; with_source target Assistant
          [ Thinking {content="removed";signature=None}; Text "kept"; opaque
          ; Thinking {content="removed again";signature=None}; opaque; RedactedThinking "later" ]
      ]
  in
  check_bool "only retained reasoning up to the refusal reaches the codec" true (!seen = [opaque; opaque]);
  match result with
  | Error (P.Unsupported_reasoning_block
      {message_index=1; block_index=4; block_kind=Redacted_thinking_block}) -> ()
  | Error error -> Alcotest.fail (P.error_to_string error)
  | Ok _ -> Alcotest.fail "unsupported opaque reasoning admitted"
;;

let test_request_tools_selects_full_history_reasoning () =
  let caps =
    { Capabilities.default_capabilities with
      supports_reasoning = true
    ; thinking_control_format = Thinking_object
    ; reasoning_replay_override = Force_preserve_with_request_tools }
  in
  let config = Provider_config.make ~kind:OpenAI_compat
      ~model_id:"request-tools-fixture" ~base_url:"https://request-tools.example"
      ~max_tokens:1024 ~model_capabilities_override:caps () in
  let source = source_for_config config in
  let reasoning content = Thinking {content; signature=None} in
  let messages =
    [ message User [Text "First question"]
    ; with_source source Assistant [reasoning "plain prior reasoning"; Text "First answer"]
    ; message User [Text "Second question"]
    ; with_source source Assistant [reasoning "prior tool reasoning";
        ToolUse {id="lookup"; name="lookup"; input=`Assoc []}]
    ; message Tool [ToolResult {tool_use_id="lookup"; content="result";
        outcome=Tool_succeeded; json=None; content_blocks=None}]
    ; message User [Text "A real later human question"]
    ; message ~origin:Recovery_instruction User [Text "Continue the request"] ] in
  let tools = [`Assoc ["name", `String "lookup"; "description", `String "Lookup";
      "input_schema", `Assoc ["type", `String "object"; "properties", `Assoc []]]] in
  let build ~config ~tools ~stream = Backend_openai_request.build_request
      ~config ~messages ~tools ~stream () |> Yojson.Safe.from_string in
  let wire_reasoning body =
    let open Yojson.Safe.Util in
    body |> member "messages" |> to_list |> List.filter_map (fun item ->
      match member "reasoning_content" item with
      | `String value -> Some value
      | `Null -> None
      | _ -> Alcotest.fail "reasoning_content must be a string") in
  List.iter (fun stream ->
    let enabled = build ~config ~tools ~stream in
    Alcotest.(check (list string)) "all prior reasoning on outgoing tool request"
      ["plain prior reasoning"; "prior tool reasoning"] (wire_reasoning enabled);
    let without = build ~config ~tools:[] ~stream in
    Alcotest.(check (list string)) "no replay when tools is absent" []
      (wire_reasoning without);
    let disabled = build ~config:{config with tool_choice=Some None_} ~tools ~stream in
    Alcotest.(check (list string)) "tool-choice suppression also suppresses replay" []
      (wire_reasoning disabled);
    check_bool "disabled tools are absent on the wire" true
      (Yojson.Safe.Util.member "tools" disabled = `Null)) [false;true];
  let projected tools config =
    match Complete_common.transmitted_history ~tools ~config messages with
    | Ok messages -> reasoning_block_count messages
    | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error) in
  check_int "read-only projection uses outgoing tools" 2 (projected tools config);
  check_int "read-only projection knows tool omission" 0 (projected [] config);
  check_int "read-only projection applies tool-choice suppression" 0
    (projected tools {config with tool_choice=Some None_});
  let capability tools_present =
    match Reasoning_dialect.replay_capability_for_provider_config ~tools_present config with
    | Ok capability -> capability
    | Error detail -> Alcotest.fail detail in
  let enabled = capability true and disabled = capability false in
  check_bool "request tools never alter producing-source identity" true
    (Reasoning_source.equal enabled.target disabled.target);
  check_bool "enabled replay contract" true
    (enabled.contract.replay_policy = All_assistant_messages);
  check_bool "disabled replay contract" true
    (disabled.contract.replay_policy = No_replay);
  let previous_source : Reasoning_source.t =
    { source with replay_contract =
        {source.replay_contract with replay_policy = Tool_call_assistant_messages_all_history} } in
  let previous_history = List.map (fun (item : message) ->
    match item.role with
    | Assistant -> {item with metadata = Reasoning_source.metadata previous_source}
    | User | System | Tool -> item) messages in
  (match Backend_openai_serialize.project_history ~tools_present:true config previous_history with
   | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
   | Ok projection ->
     check_int "a changed producing contract is not migrated by request-tools selection" 0
       (reasoning_block_count projection.messages);
     check_int "both artifacts retain an explicit incompatibility reason" 2
       (List.length projection.reasoning_replay_drops);
     List.iter (fun (drop : Reasoning_history_projection.reasoning_replay_drop) ->
       match drop.reason with
       | Incompatible_reasoning_source actual ->
         check_bool "excluded source is the previous producing contract" true
           (Reasoning_source.equal previous_source actual)
       | Replay_policy_excluded _ | Missing_reasoning_source | Reasoning_on_non_assistant ->
         Alcotest.fail "policy transition must be classified as source incompatibility")
       projection.reasoning_replay_drops)
;;

let test_bare_model_control_lowering_respects_wire () =
  let catalog =
    match Model_catalog.of_toml_string ~source:"bare replay fixture" {|
[[providers]]
id = "qwen-proxy"
kind = "openai_compat"
base_url = "https://template.example"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
serves_bare_models = ["qwen3.6"]

[[models]]
model_id = "qwen3.6"
base = "openai_chat"
supports_reasoning = true
reasoning_replay = "initial_system_latest_user_turn_tool_calls"

[[models]]
model_id = "strict-template"
provider_name = "qwen-proxy"
base = "openai_chat"
reasoning_replay = "initial_system_latest_user_turn_tool_calls"
|} with
    | Ok catalog -> catalog
    | Error error -> Alcotest.fail error
  in
  let config ?provider_id ?request_path ~kind ~model_id () =
    let provider = match provider_id with
      | Some id -> Model_catalog.Declared_provider id
      | None -> Model_catalog.Anonymous_wire kind
    in
    let policy = Capabilities.resolve_request_policy_from_catalog ~catalog:(Some catalog)
        ~wire:kind ~provider ~model_id in
    Provider_config.make ?provider_id ?request_path ~kind ~model_id
      ~base_url:"https://template.example" ~max_tokens:1024 ()
    |> Provider_config.with_request_policy policy
  in
  let replay config =
    match Provider_config.capabilities_for_config_model config with
    | Some caps -> caps.reasoning_replay_override
    | None -> Alcotest.fail "fixture did not select the catalog model"
  in
  let origin_policy config expected =
    match Message_origin_lowering.policy_for_provider_config config with
    | Ok actual -> check_bool "control lowering matches the wire" true (actual = expected)
    | Error error -> Alcotest.fail (Message_origin_lowering.error_to_string error)
  in
  let messages = [message User [Text "Read this"]] in
  let check_wire config path body =
    check_bool "keeps latest-turn tool-call replay" true
      (replay config = Force_latest_user_turn_tool_calls);
    let payload = Yojson.Safe.from_string body in
    check_bool ("built wire request with " ^ path) true
      (Yojson.Safe.Util.member path payload <> `Null)
  in
  let anthropic = config ~kind:Anthropic ~model_id:"qwen3.6" () in
  origin_policy anthropic Message_origin_lowering.Preserve_positions;
  check_wire anthropic "messages"
    (Backend_anthropic.build_request ~config:anthropic ~messages ());
  let gemini = config ~kind:Gemini ~model_id:"qwen3.6" () in
  origin_policy gemini Message_origin_lowering.Omit_historical_system_context;
  check_wire gemini "contents" (Backend_gemini.build_request ~config:gemini ~messages ());
  let chat = config ~kind:OpenAI_compat ~provider_id:"qwen-proxy" ~model_id:"qwen3.6" () in
  origin_policy chat Message_origin_lowering.Initial_system_tool_response_media;
  check_bool "chat retains initial-System declaration" true
    (replay chat = Force_initial_system_latest_user_turn_tool_calls);
  let responses = { chat with request_path = "/v1/responses?fixture=1" } in
  origin_policy responses Message_origin_lowering.Omit_historical_system_context;
  check_wire responses "input"
    (Backend_openai_responses.build_request ~config:responses ~messages ());
  let strict_config = config ~kind:OpenAI_compat ~provider_id:"qwen-proxy"
      ~request_path:"/v1/responses" ~model_id:"strict-template" () in
  let assert_refused config =
    match Message_origin_lowering.policy_for_provider_config config with
    | Error Unsupported_codec -> ()
    | Error error -> Alcotest.fail (Message_origin_lowering.error_to_string error)
    | Ok _ -> Alcotest.fail "incompatible explicit wire declaration must be refused"
  in
  assert_refused strict_config;
  assert_refused { responses with
    model_capabilities_override = Provider_config.capabilities_for_config_model chat }
;;

let test_initial_system_control_lowering () =
  let caps = {latest_user_turn_capabilities with
      reasoning_replay_override = Force_initial_system_latest_user_turn_tool_calls;
      supports_image_input = true; modality_priority = Modality.Visual_first} in
  let config = Provider_config.make ~kind:OpenAI_compat ~model_id:"initial-system-fixture"
      ~base_url:"https://template.example" ~system_prompt:"Configured system policy"
      ~preserve_thinking:false ~max_tokens:1024 ~model_capabilities_override:caps () in
  let source = source_for_config config in
  let tool id = ToolUse {id; name="inspect"; input=`Assoc []} in
  let reasoning content = Thinking {content; signature=None} in
  let control origin text = message ~origin User [Text text] in
  let messages =
    [ message System [Text "Canonical system policy"]
    ; message User [Text "Old human query"]
    ; with_source source Assistant [reasoning "OLD_REASONING"; tool "old"]
    ; message Tool [tool_result "old"]
    ; control Recovery_instruction "OLD_RECOVERY"
    ; message User [Text "Current human query"]
    ; with_source source Assistant [reasoning "CURRENT_REASONING"; tool "current"]
    ; message Tool [tool_result "current"]
    ; control Recovery_instruction "ANSWERED_RECOVERY"
    ; message Assistant [Text "Recovery answered"]
    ; control Recovery_instruction "CURRENT_RECOVERY"
    ; control Historical_system_context "HISTORICAL_CONTEXT"
    ; control System_context "CURRENT_CONTEXT"
    ; control Agent_instruction "CURRENT_AGENT_INSTRUCTION" ] in
  let body messages config = Backend_openai_request.build_request ~config ~messages ()
      |> Yojson.Safe.from_string in
  let open Yojson.Safe.Util in
  let has_substring ~needle haystack =
    let n = String.length needle and h = String.length haystack in
    let rec loop i =
      if i + n > h then false
      else if String.sub haystack i n = needle then true
      else loop (i + 1)
    in
    n = 0 || loop 0
  in
  let wire = body messages config |> member "messages" |> to_list in
  Alcotest.(check (list string))
    "one initial System, original transcript roles, and trailing System_context User"
    ["system"; "user"; "assistant"; "tool"; "user"; "assistant"; "tool"; "assistant"; "user"]
    (List.map (fun item -> member "role" item |> to_string) wire);
  let system = List.hd wire |> member "content" |> to_string in
  let system_lines = String.split_on_char '\n' system in
  check_bool "configured and canonical system policy are both present" true
    (List.mem "Configured system policy" system_lines && List.mem "Canonical system policy" system_lines);
  check_bool "per-turn System_context is not hoisted into initial System" false
    (List.mem "CURRENT_CONTEXT" system_lines || has_substring ~needle:"CURRENT_CONTEXT" system);
  (match List.rev wire with
   | trailing :: _ ->
     Alcotest.(check string) "trailing System_context stays a User message"
       "user" (member "role" trailing |> to_string);
     Alcotest.(check string) "trailing User message carries CURRENT_CONTEXT"
       "CURRENT_CONTEXT" (member "content" trailing |> to_string)
   | [] -> Alcotest.fail "wire messages cannot be empty");
  check_bool "Historical_system_context is absent from initial System" false
    (has_substring ~needle:"HISTORICAL_CONTEXT" system);
  check_bool "Historical_system_context is absent from all wire messages" true
    (List.for_all
       (fun item -> not (has_substring ~needle:"HISTORICAL_CONTEXT" (Yojson.Safe.to_string item)))
       wire);
  let reasoning_values wire = List.filter_map (fun item ->
    match member "reasoning_content" item with `String text -> Some text | _ -> None) wire in
  Alcotest.(check (list string)) "only current trajectory reasoning survives controls"
    ["CURRENT_REASONING"] (reasoning_values wire);
  let new_human = messages @ [message User [Text "<tool_response>Real new human</tool_response>"]] in
  Alcotest.(check (list string)) "actual human closes the trajectory regardless of text"
    [] (body new_human config |> member "messages" |> to_list |> reasoning_values);
  Alcotest.(check (list string)) "preserve_thinking=true is still explicit full-history opt-in"
    ["OLD_REASONING";"CURRENT_REASONING"]
    (body messages {config with preserve_thinking=Some true}
     |> member "messages" |> to_list |> reasoning_values);
  (match Backend_openai_serialize.project_history config messages with
   | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
   | Ok projection ->
     Alcotest.(check (list int)) "diagnostics retain canonical source coordinates" [2]
       (List.map (fun (drop : Reasoning_history_projection.reasoning_replay_drop) ->
          drop.message_index) projection.reasoning_replay_drops));
  let lower = match Message_origin_lowering.lower Initial_system_tool_response_media messages with
    | Ok lower -> lower | Error error -> Alcotest.fail (Message_origin_lowering.error_to_string error) in
  (match lower.messages with
   | {role=System; content=[Text text]; _} :: _ ->
     let active = String.split_on_char '\n' text in
     check_bool "answered and past recoveries are not standalone active instructions" true
       (not (List.mem "OLD_RECOVERY" active) && not (List.mem "ANSWERED_RECOVERY" active));
     check_bool "fresh recovery remains active" true (List.mem "CURRENT_RECOVERY" active)
   | _ -> Alcotest.fail "missing consolidated System");
  let invalid = messages @ [message ~origin:Agent_instruction User
      [image_block ~media_type:"image/png" ~source:(Base64 "image")]] in
  (match Backend_openai_serialize.project_history config invalid with
   | Error (Invalid_control_lowering (Non_text_control {message_index=14})) -> ()
   | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
   | Ok _ -> Alcotest.fail "template cannot hoist image Agent_instruction to System");
  let image_system_context = messages @ [message ~origin:System_context User
      [image_block ~media_type:"image/png" ~source:(Base64 "image")]] in
  (match Backend_openai_serialize.project_history config image_system_context with
   | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
   | Ok projection ->
     match List.rev projection.messages with
     | {role=User; origin=System_context; content=[Image _]; _} :: _ -> ()
     | _ -> Alcotest.fail "System_context with image should stay in trailing User slot, not System");
  (match Backend_openai_serialize.project_history config [control Recovery_instruction "Continue"] with
   | Error (Invalid_control_lowering Missing_caller_query) -> ()
   | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
   | Ok _ -> Alcotest.fail "control cannot manufacture a human query");
  (match Message_origin_lowering.policy_for_provider_config {config with kind=Anthropic} with
   | Error Unsupported_codec -> ()
   | Error error -> Alcotest.fail (Message_origin_lowering.error_to_string error)
   | Ok _ -> Alcotest.fail "initial-system policy cannot rewrite a signed Anthropic prefix");
  let image = image_block ~media_type:"image/png" ~source:(Base64 "png") in
  let image_history = [message User [Text "Inspect"];
    with_source source Assistant [reasoning "MEDIA_REASONING"; tool "media"];
    message Tool [ToolResult {tool_use_id="media";content="image";outcome=Tool_succeeded;
      json=None;content_blocks=Some [Text "image result";image]}];
    control System_context "Still the same query"] in
  let media_wire = body image_history config |> member "messages" |> to_list in
  let followup, trailing_context =
    match List.rev media_wire with
    | trailing :: followup_msg :: _ ->
      member "content" followup_msg |> to_list, trailing
    | _ -> Alcotest.fail "expected tool_response media followup before trailing System_context"
  in
  check_bool "trailing System_context stays after tool_response media followup" true
    (member "role" trailing_context = `String "user"
     && member "content" trailing_context = `String "Still the same query");
  check_bool "protocol opening is before media even with Visual_first" true
    (member "text" (List.hd followup) = `String "<tool_response>");
  check_bool "protocol closing follows every media part" true
    (member "text" (List.rev followup |> List.hd) = `String "</tool_response>")
;;

(* Native scoped context must retain the exact signed creation prefix after its
   origin becomes historical and a client tool result clears its effect. *)
let native_context_config () =
  anthropic_build_config_variant
    ~cap_override:{ (Capabilities.capabilities_of_kind Provider_config.Anthropic) with
      reasoning_replay_override = Force_turn_scoped_system_context_preserve_always }
    ()
;;

let test_native_context_signed_tool_round_trip () =
  let open Yojson.Safe.Util in
  let config = native_context_config () in
  let tools = [prefix_test_tool_schema] in
  let caller = message User [Text "inspect workspace"] in
  let fresh = message ~origin:System_context User [Text "workspace version one"] in
  let response_content =
    [ Thinking {content="inspect first";signature=Some "synthetic-fixture-signature"}
    ; ToolUse {id="call-1";name="inspect";input=`Assoc []} ] in
  let assistant = stamped_assistant ~config ~request_messages:[caller;fresh] ~tools response_content in
  let historical = {fresh with origin=Historical_system_context} in
  let result = message Tool [tool_result "call-1"] in
  let next = message ~origin:System_context User [Text "workspace version two"] in
  let history = [caller;historical;assistant;result;next] in
  let wire history = Backend_anthropic.build_request ~config ~messages:history ~tools ()
      |> Yojson.Safe.from_string |> member "messages" |> to_list in
  let first = wire [caller;fresh] and second = wire history in
  Alcotest.(check string) "historical carrier is identical to its creation frame"
    (Yojson.Safe.to_string (List.nth first 1))
    (Yojson.Safe.to_string (List.nth second 1));
  let context = List.nth second 4 in
  Alcotest.(check string) "fresh context is a system message" "system" (context |> member "role" |> to_string);
  Alcotest.(check string) "tool results also clear the preceding context" "next_user_message"
    (context |> member "clear_at" |> to_string);
  check_bool "scoped content has no cache marker" true
    (List.for_all (fun block -> member "cache_control" block = `Null) (context |> member "content" |> to_list));
  check_bool "thinking survives the native tool continuation" true
    (List.mem "thinking" (List.nth (wire_content_types (Backend_anthropic.build_request ~config ~messages:history ~tools ())) 2));
  (match Backend_anthropic.retained_prefix_reasoning_indices ~config ~tools history with
   | Ok (Some indices) -> check_bool "source occurrence stays at index two" true (List.mem 2 indices)
   | _ -> Alcotest.fail "expected retained native reasoning occurrence");
  let changed = {historical with content=[Text "edited old workspace"]} in
  check_bool "editing the historical prefix drops its reasoning" false
    (List.mem "thinking" (List.nth (wire_content_types (Backend_anthropic.build_request
       ~config ~messages:[caller;changed;assistant;result;next] ~tools ())) 2));
  check_bool "canonical context retains its User role" true (historical.role=User);
  let count_body = Backend_anthropic.build_count_tokens_request ~config ~messages:history ~tools () in
  let count_frames = Yojson.Safe.from_string count_body |> member "messages" |> to_list in
  Alcotest.(check string) "count tokens uses the same scoped messages"
    (Yojson.Safe.to_string (`List second)) (Yojson.Safe.to_string (`List count_frames));
  let headers = Backend_anthropic.request_headers ~body:count_body ["Anthropic-Beta","custom-beta"] in
  let beta = List.assoc "anthropic-beta" headers in
  check_bool "count-token transport adds the scoped beta" true
    (List.mem "mid-conversation-system-clear-at-2026-08-21" (String.split_on_char ',' beta));
  check_bool "required betas merge idempotently" true
    (headers = Backend_anthropic.request_headers ~body:count_body headers)
;;

(* Histories saved before and after the canonical-role storage both reach this
   lane: an earlier server stored the context row with the System role, and a
   current one stores it as User. The same row in either role puts the same
   bytes on the wire and binds the same creation prefix, so signed thinking
   keeps replaying across the deployment. *)
let test_native_context_stored_role_is_not_on_the_wire () =
  let config = native_context_config () in
  let tools = [prefix_test_tool_schema] in
  let caller = message User [Text "inspect workspace"] in
  let fresh role = message ~origin:System_context role [Text "workspace version one"] in
  let assistant = stamped_assistant ~config ~request_messages:[caller; fresh User] ~tools
      [ Thinking {content="inspect first";signature=Some "synthetic-fixture-signature"}
      ; ToolUse {id="call-1";name="inspect";input=`Assoc []} ] in
  let history role =
    [ caller; {(fresh role) with origin=Historical_system_context}; assistant
    ; message Tool [tool_result "call-1"]
    ; message ~origin:System_context role [Text "workspace version two"] ] in
  let body role = Backend_anthropic.build_request ~config ~messages:(history role) ~tools () in
  Alcotest.(check string) "the stored role does not reach the wire" (body System) (body User);
  let prefix role =
    Backend_anthropic.transmitted_reasoning_prefix ~config ~messages:[caller; fresh role] ~tools
      ~response_content:assistant.content ()
  in
  check_bool "both roles bind the same creation prefix" true (prefix System = prefix User);
  List.iter (fun role ->
    match Backend_anthropic.retained_prefix_reasoning_indices ~config ~tools (history role) with
    | Ok (Some retained) ->
      Alcotest.(check (list int)) "the signed thinking replays in either stored role" [2] retained
    | Ok None -> Alcotest.fail "the native lane binds reasoning to its request"
    | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error))
    [System; User]
;;

(* #49450: an Anthropic turn leaves its context in the history. An Anthropic
   request sends the row back in place; a request to any other provider sends
   only the current context, with the other messages at their canonical
   coordinates. *)
let test_other_providers_omit_historical_context () =
  let module Lower = Message_origin_lowering in
  let open Yojson.Safe.Util in
  let openai = Provider_config.make ~kind:OpenAI_compat ~model_id:"preserve-fixture"
      ~base_url:"https://openai.example" ~max_tokens:1024 () in
  let kimi = Provider_config.make ~kind:Kimi ~model_id:"kimi-fixture"
      ~base_url:"https://kimi.example" ~max_tokens:1024 () in
  let anthropic = anthropic_build_config () in
  let caller = message User [Text "inspect workspace"] in
  let historical = message ~origin:Historical_system_context User [Text "old workspace context"] in
  let answer = message Assistant [Text "inspected"] in
  let next = message User [Text "inspect again"] in
  let current = message ~origin:System_context User [Text "current workspace context"] in
  let history = [caller; historical; answer; next; current] in
  let policy config =
    match Lower.policy_for_provider_config config with
    | Ok policy -> policy
    | Error error -> Alcotest.fail (Lower.error_to_string error)
  in
  check_bool "an OpenAI-compatible request omits historical context" true
    (policy openai = Lower.Omit_historical_system_context);
  check_bool "a Kimi request omits it although Kimi speaks Anthropic Messages" true
    (policy kimi = Lower.Omit_historical_system_context);
  check_bool "an Anthropic request keeps it in place" true
    (policy anthropic = Lower.Preserve_positions);
  (match Lower.lower Lower.Omit_historical_system_context history with
   | Error error -> Alcotest.fail (Lower.error_to_string error)
   | Ok lowered ->
     Alcotest.(check (list int)) "the other messages keep their canonical coordinates"
       [0; 2; 3; 4] lowered.source_indices);
  let texts body =
    Yojson.Safe.from_string body |> member "messages" |> to_list
    |> List.concat_map (fun item ->
      match member "content" item with
      | `String text -> [text]
      | `List parts ->
        List.filter_map (fun part ->
          match member "text" part with `String text -> Some text | _ -> None) parts
      | _ -> [])
  in
  let openai_texts = texts (Backend_openai_request.build_request ~config:openai ~messages:history ()) in
  check_bool "the OpenAI-compatible wire has no historical context" false
    (List.mem "old workspace context" openai_texts);
  check_bool "the OpenAI-compatible wire keeps the current context" true
    (List.mem "current workspace context" openai_texts);
  check_bool "the Anthropic wire keeps the historical context" true
    (List.mem "old workspace context"
       (texts (Backend_anthropic.build_request ~config:anthropic ~messages:history ())))
;;

let test_native_context_placement_and_removed_assistant () =
  let module Lower = Message_origin_lowering in
  let policy = Lower.Turn_scoped_system_context in
  let caller = message User [Text "caller"] in
  let context = message ~origin:System_context User [Text "current context"] in
  let text_assistant = message Assistant [Text "answer"] in
  let valid history = Result.is_ok (Lower.lower policy history) in
  check_bool "context group may end the request" true (valid [caller;context;context]);
  (* A group the composition cannot place inside its own turn is spent — the
     wire clears it at the next user message — so lowering drops it and the
     canonical coordinates of the surviving rows stay (#49549). *)
  let lowered history = match Lower.lower policy history with
    | Ok lowered -> lowered.Lower.messages, lowered.Lower.source_indices
    | Error error -> Alcotest.fail (Lower.error_to_string error)
  in
  List.iter
    (fun (label, history, kept_messages, kept_indices) ->
       let messages, indices = lowered history in
       Alcotest.(check (list string)) label kept_messages
         (List.map (fun (message : Types.message) ->
            match message.content with
            | [Types.Text text] -> text
            | _ -> "?") messages);
       Alcotest.(check (list int)) (label ^ " coordinates") kept_indices indices)
    [ "spent leading context lowers away", [context; caller], ["caller"], [1]
    ; "context after an assistant lowers away", [caller; text_assistant; context],
      ["caller"; "answer"], [0; 1]
    ; "context before another caller lowers away", [caller; context; caller],
      ["caller"; "caller"], [0; 2]
    ; "context between tool use and result lowers away",
      [ caller
      ; message Assistant [ToolUse {id="call-1";name="inspect";input=`Assoc []}]
      ; context
      ; message Tool [tool_result "call-1"] ],
      ["caller"; "?"; "?"], [0; 1; 3] ];
  check_bool "carried nontext context still refused" false
    (valid [caller; {context with content=[RedactedThinking "opaque"]}]);
  let config = native_context_config () in
  let invalid = [caller; context; caller; {context with content=[]}] in
  (match Backend_anthropic.project_history config invalid with
   | Error (Invalid_control_lowering (Non_text_control {message_index=3})) -> ()
   | Error error -> Alcotest.fail (Reasoning_history_projection.error_to_string error)
   | Ok _ -> Alcotest.fail "invalid context admitted after an expired group");
  let unbound = with_source (source_for_config config) Assistant
      [Thinking {content="unbound";signature=Some "synthetic"}] in
  let history = [caller;context;unbound;caller] in
  (* The removed assistant spends the context row; the request lowers it away
     instead of refusing, so the stamp readers answer over the transcript the
     wire really sends. *)
  check_bool "spent context after a removed assistant keeps reporting indices" true
    (Result.is_ok (Backend_anthropic.retained_prefix_reasoning_indices ~config ~tools:[] history));
  check_bool "spent context after a removed assistant still stamps a response" true
    (Backend_anthropic.transmitted_reasoning_prefix ~config ~messages:history ~tools:[]
       ~response_content:[Thinking {content="answer";signature=Some "synthetic"}] () <> None);
  let empty_assistant = message Assistant [Thinking {content="orphan";signature=Some "synthetic"}] in
  check_bool "removed assistant leaves no phantom header" true
    ((fold ~head:[] [caller;empty_assistant]).final_digest = (fold ~head:[] [caller]).final_digest)
;;

(* The wedge of #49549: a lane switch left a context row the next user
   message had already cleared, and every retry rebuilt the same refused
   request. The wire drops the spent row and keeps the current carrier. *)
let test_spent_context_row_does_not_refuse_the_request () =
  let open Yojson.Safe.Util in
  let config = native_context_config () in
  let instruction = message ~origin:Agent_instruction User [Text "working state"] in
  let spent = message ~origin:System_context System [Text "residue from the prior lane"] in
  let caller = message User [Text "start the turn"] in
  let fresh = message ~origin:System_context User [Text "current context"] in
  let body =
    Backend_anthropic.build_request ~config ~messages:[instruction; spent; caller; fresh] ()
  in
  let rows = Yojson.Safe.from_string body |> member "messages" |> to_list in
  let row_texts row =
    match member "content" row with
    | `String text -> [text]
    | `List parts ->
      List.filter_map (fun part -> match member "text" part with
        | `String text -> Some text | _ -> None) parts
    | _ -> []
  in
  let all_texts = List.concat_map row_texts rows in
  check_bool "the spent row is not on the wire" false
    (List.mem "residue from the prior lane" all_texts);
  check_bool "the current carrier stays" true
    (List.mem "current context" all_texts);
  let carrier_row =
    List.find_opt (fun row ->
       List.mem "current context" (row_texts row) && member "role" row = `String "system")
      rows
  in
  check_bool "the carrier row carries clear_at" true
    (match carrier_row with
     | Some row -> member "clear_at" row = `String "next_user_message"
     | None -> false)
;;

(* Reasoning with no producer leaves the request, and the context row it
   answered goes with it. The request that sends the history reports that
   once; asking about the same history reports nothing. *)
let test_only_the_request_reports_a_spent_context_row () =
  let config = native_context_config () in
  let context = message ~origin:System_context User [Text "current context"] in
  let orphan = message Assistant [Thinking {content="orphan"; signature=Some "synthetic"}] in
  let messages = [message User [Text "first"]; context; orphan; message User [Text "second"]] in
  let reports ask =
    let count = ref 0 in
    Diag.with_sink
      (fun _ ~ctx:_ line ->
         match Yojson.Safe.from_string line with
         | `Assoc fields when List.assoc_opt "event" fields = Some (`String "spent_context_lowered")
           -> incr count
         | _ | (exception Yojson.Json_error _) -> ())
      ask;
    !count
  in
  check_int "the request reports the row" 1
    (reports (fun () -> ignore (Backend_anthropic.build_request ~config ~messages () : string)));
  check_int "a question about its reasoning reports nothing" 0
    (reports (fun () ->
       check_bool "the history can be read" true
         (Result.is_ok
            (Backend_anthropic.retained_prefix_reasoning_indices ~config ~tools:[] messages))));
  check_int "stamping its response reports nothing" 0
    (reports (fun () ->
       check_bool "the response is stamped" true
         (Option.is_some
            (Backend_anthropic.transmitted_reasoning_prefix ~config ~messages ~tools:[]
               ~response_content:[Thinking {content="answer"; signature=Some "synthetic"}] ()))))
;;

let test_inline_carrier_admission () =
  let module P = Reasoning_history_projection in
  let module I = Inline_content_replay in
  let target = source All_assistant_messages in
  let content = [ Text "t" ] in
  let inline = I.metadata (Result.get_ok (I.make ~content ~raw_content:"t" ~block_indices:[0])) in
  let invalid_group = Response_replay.metadata_key, `Null in
  let control metadata =
    message ~origin:Historical_system_context ~metadata User content
  in
  let check_both detail row =
    let history = [message Assistant [Thinking {content="unbound";signature=None}]; row] in
    let expect = function
      | Error (P.Invalid_response_replay {message_index=1; detail=actual}) ->
        Alcotest.(check string) "carrier failure before continuity" detail actual
      | Error error -> Alcotest.fail (P.error_to_string error)
      | Ok _ -> Alcotest.fail "admitted invalid carrier"
    in
    expect (P.validate_replay_continuity_for_provider_config
              ~boundary:Checkpoint_restore (anthropic_build_config ()) history);
    expect (P.project ~control_lowering:Omit_historical_system_context
              ~assistant_has_payload:(fun _ -> true)
              ~reasoning_block_supported:reasoning_supported
              ~replay_capability:{target;contract=contract All_assistant_messages;
                                  rotation=Require_identical_source} history)
  in
  check_both "inline_content_replay:non_assistant" (control [inline;invalid_group]);
  check_both "inline_content_replay:duplicate_metadata" (control [inline;inline]);
  check_both "responses_replay:invalid_metadata" (control [invalid_group]);
  let row = message ~metadata:(inline :: Reasoning_source.metadata target) Assistant content in
  let projected = P.project ~assistant_has_payload:(fun _ -> false)
      ~reasoning_block_supported:reasoning_supported
      ~replay_capability:{target;contract=contract All_assistant_messages;
                          rotation=Require_identical_source} [row]
  in
  match projected with
  | Ok projection -> check_bool "scalar alone is payload" true (projection.messages = [row])
  | Error error -> Alcotest.fail (P.error_to_string error)
;;

let suites =
  [ ( "carriers, context rows and the caller boundary"
    , [ Alcotest.test_case "inline carrier role, priority and payload" `Quick
            test_inline_carrier_admission
      ; Alcotest.test_case "filtered blocks retain original error coordinates" `Quick
            test_opaque_failure_coordinates
      ; Alcotest.test_case "native context preserves the signed tool prefix" `Quick
            test_native_context_signed_tool_round_trip
      ; Alcotest.test_case "native context stored role is not on the wire" `Quick
            test_native_context_stored_role_is_not_on_the_wire
      ; Alcotest.test_case "native context validates post-filter placement" `Quick
            test_native_context_placement_and_removed_assistant
      ; Alcotest.test_case "a spent context row does not refuse the request" `Quick
            test_spent_context_row_does_not_refuse_the_request
      ; Alcotest.test_case "only the request reports a spent context row" `Quick
            test_only_the_request_reports_a_spent_context_row
      ; Alcotest.test_case "other providers omit historical context" `Quick
            test_other_providers_omit_historical_context
      ; Alcotest.test_case "initial System preserves the native caller boundary" `Quick
            test_initial_system_control_lowering
      ; Alcotest.test_case "bare initial-System replay respects the actual codec" `Quick
            test_bare_model_control_lowering_respects_wire
      ; Alcotest.test_case "request tools select full-history replay" `Quick
            test_request_tools_selects_full_history_reasoning
      ; Alcotest.test_case "repeated caller boundary" `Quick test_repeated_caller_boundary
      ] )
  ]
