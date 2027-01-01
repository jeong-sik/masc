(** A direct owner request must carry the workspace Goal without an ID hint
    from the owner. The receiver inspects actual serialized HTTP bytes after
    direct preparation, the Keeper context assembler and AGENT_CORE injection.
    This is a deterministic local peer, not an autonomous-Keeper success test. *)
open Alcotest
open Masc

module Prompt = Keeper_unified_prompt
module Direct = Keeper_direct_turn_context
module Json = Yojson.Safe.Util

(* A System with no amendments, as a turn without a basis issues it. *)
let system_of_text text =
  match
    Keeper_turn_system.issue ~held:None ~lane:Keeper_turn_system.Without_basis
      ~render:(fun (_ : World_constitution_types.t list) -> text) ~current:[]
      ~status:World_constitution_store.Resolved
      ~at:{ World_constitution_store.end_offset = 0; digest = "" }
      ~articles_at:(fun (_ : World_constitution_store.position) -> Ok None)
  with
  | Ok (system, (_ : Keeper_turn_system.held)) -> system
  | Error () -> Alcotest.fail "a turn without a basis reads no ledger"

type source = Current | Revised | Measurement_unavailable | Goal_unavailable | Empty

let contains ~needle text = Astring.String.is_infix ~affix:needle text
let owner_request = "Create a Task for the remaining result and inspect its evidence."
let reported_value = "1/2 independently inspected results"
let model_id = "direct-goal-wire-fixture"
let anthropic_model_id = "direct-goal-wire-anthropic-fixture"
let peer_name = "peer-request-wire"
let peer_operation = "kmsg-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

(* The mark a host key in a throwaway folder gives an operation. *)
let input_marker_for operation_id =
  let dir = Filename.temp_dir "input-marker-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       match Keeper_input_marker.load_or_create ~dir with
       | Ok key -> Keeper_input_marker.of_operation key operation_id
       | Error error -> fail (Keeper_input_marker.error_to_string error))

(* One mark for the peer operation, the one every request of it announces. *)
let peer_marker =
  lazy
    (match Keeper_chat_operation.Operation_id.of_string peer_operation with
     | Ok operation_id -> input_marker_for operation_id
     | Error detail -> fail detail)

let peer_input_source () =
  let operation_id =
    match Keeper_chat_operation.Operation_id.of_string peer_operation with
    | Ok operation_id -> operation_id
    | Error detail -> fail detail
  in
  let keeper_id =
    match Keeper_identity.Keeper_id.of_string peer_name with
    | Some keeper_id -> keeper_id
    | None -> fail "fixture peer must have a canonical Keeper identity"
  in
  Keeper_direct_input_source.of_admitted_input ~operation_id
    ~speaker:(Keeper_input_speaker.Person (Keeper_input_speaker.Keeper keeper_id))
    ~input_marker:(Lazy.force peer_marker)

let prepare ?group_goals config =
  Direct.prepare ?group_goals
    ~direct_input_source:None
    ~active_goal_summaries:(Prompt.active_goal_summaries ~config ~keeper_name:"direct-goal-wire")
    ~current_task:Keeper_world_observation_inputs.No_current_task
    ~workspace_memory:Workspace_memory_ledger.Missing
    ~wiki_contents:Keeper_wiki_contents.Off ~lane_updates:(Ok (`List []))
    ~approval_authority_text:""
    ~recent_direct_conversation_text:"Earlier owner context: inspect the persisted results."
    ~telemetry_feedback_text:"" ~turn_instructions_text:"" ()

let install_prompts base_path =
  let prompts_dir = Filename.concat base_path "prompts" in
  Fs_compat.mkdir_p prompts_dir;
  let synced = Managed_asset_sync.sync ~domain:Managed_asset_sync.Prompts
      ~edit_layer:Managed_asset_sync.No_edit_layer ~read:Embedded_config.read
      ~files:Embedded_config.file_list ~dest_dir:prompts_dir () in
  (match synced.failed with [] -> () | _ -> fail "embedded prompt sync failed");
  Prompt_registry.set_markdown_dir prompts_dir;
  Prompt_defaults.init ()

let install_catalog ~sw =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () -> Llm_provider.Catalog_snapshot.publish previous);
  let source = Printf.sprintf
      "[[models]]\nmodel_id = %S\nprovider_name = \"fixture\"\nbase = \"openai_chat\"\nmax_context_tokens = 8192\nmax_output_tokens = 128\nsupports_tools = true\nsupports_native_streaming = false\n\
       [[models]]\nmodel_id = %S\nprovider_name = \"fixture\"\nbase = \"anthropic\"\nmax_context_tokens = 8192\nmax_output_tokens = 128\nsupports_tools = true\nsupports_native_streaming = false\n"
      model_id anthropic_model_id in
  match Llm_provider.Model_catalog.of_toml_string ~source:"direct-goal-wire" source with
  | Ok catalog -> (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog))))
  | Error detail -> fail detail

let create_goal config =
  match Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config ~title:"Inspect both independent results"
      ~measure:(Goal_measure_fixture.done_when "2/2") ~procedure:"independently inspected persisted results" () with
  | Ok (goal, _, _) -> goal
  | Error error -> fail (Goal_store.write_error_to_string error)

let observe config (goal : Goal_store.goal) =
  match Goal_measurement.record config ~goal_id:goal.id
      ~criterion_revision:goal.criterion_revision ~observed_value:reported_value
      ~evidence:"note:fixture operator inspected the persisted first result"
      ~actor:(Goal_event_row.Person "fixture-operator") with
  | Ok receipt -> receipt.measurement
  | Error error -> fail (Goal_measurement.error_to_string error)

let run_case source () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  install_catalog ~sw;
  let base_path = Filename.temp_dir "direct-goal-wire-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  install_prompts base_path;
  let goal, measurement = match source with
    | Empty -> None, None
    | Current | Revised | Measurement_unavailable | Goal_unavailable ->
      let goal = create_goal config in
      ignore (Masc_test_deps.hold_task_for_goals config ~agent_name:"direct-goal-wire" [goal.id]);
      Some goal, Some (observe config goal) in
  let original = prepare config in
  let goal = match source, goal with
    | Revised, Some goal ->
      (match Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config ~id:goal.id ~measure:(Goal_measure_fixture.done_when "3/3") () with
       | Ok (changed, _, _) -> Some changed
       | Error error -> fail (Goal_store.write_error_to_string error))
    | (Current | Measurement_unavailable | Goal_unavailable | Empty), _ -> goal
    | Revised, None -> fail "revision case requires a Goal" in
  (match source with
   | Measurement_unavailable -> Fs_compat.save_file (Goal_measurement.path config) "invalid JSON"
   | Goal_unavailable -> Fs_compat.save_file (Goal_store.goals_path config) "invalid JSON"
   | Current | Revised | Empty -> ());
  let group_goals =
    match source, goal with
    | Current, Some goal ->
      (* An operator displays titles only. Keep their layout and supply
         the omitted ID as data on that same group row. *)
      let key = Prompt_names.keeper_world_active_goals_row in
      (match Prompt_registry.set_override key "{{title}}" with
       | Error detail -> fail detail
       | Ok () -> Eio.Switch.on_release sw (fun () -> Prompt_registry.clear_prompt_override key));
      [goal.id]
    | Current, None | (Revised | Measurement_unavailable | Goal_unavailable | Empty), _ -> []
  in
  let prepared = prepare ~group_goals config in
  (* An interleaved preparation cannot replace an already captured turn. *)
  (match measurement with
   | Some observation -> check bool "original preparation retains its own observed value" true
       (contains ~needle:observation.id (Direct.project original ~workspace_memory_access:None))
   | None -> ());
  let partition = Direct.project_partition prepared ~workspace_memory_access:None in
  let dynamic = Keeper_context_layers.text partition in
  let base_system_prompt = "Respond to the owner using current workspace observations." in
  let assembled = Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Masc_agent_core ~system:(system_of_text base_system_prompt)
      ~post_tool_round:false ~previous_assembly:None
      ~dynamic_context_partition:(Some partition) ~existing_extra_system_context:None
      ~blocks:[Prompt_block_id.Dynamic_context, dynamic] in
  let hooks = { Agent_core.Hooks.empty with before_turn_params = Some (function
    | Agent_core.Hooks.BeforeTurnParams {current_params; _} ->
      AdjustParams {current_params with extra_system_context = assembled.extra_system_context;
        system_prompt_override = Keeper_context_assembly.system_prompt_override
          ~previous:current_params.system_prompt_override assembled}
    | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _
    | PostToolUseFailure _ | OnStop _ | OnError _ | OnToolError _ -> Continue) } in
  let received = ref [] in
  let response = Printf.sprintf
      "{\"id\":\"direct-goal-wire\",\"model\":%S,\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"fixture answer\"},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":1,\"total_tokens\":2}}"
      model_id in
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun _ body ->
         received := body :: !received; `OK, response)) in
  let provider_cfg = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture"
      ~model_id ~base_url:server.base_url ~request_path:"/v1/chat/completions"
      ~tool_stream:false () in
  let runtime = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:"direct-goal-wire"
      ~provider_cfg ~system_prompt:base_system_prompt
      ~tools:[] in
  let runtime = {runtime with hooks = Some hooks} in
  let result = match Runtime_agent.run ~sw ~net:env#net ~config:runtime
      ~execution_capture:(Runtime_agent.execution_capture runtime) owner_request |> Result.map_error Runtime_agent.run_failure_error with
    | Ok ({stop_reason = Runtime_agent.Completed _; _} as result) -> result
    | Ok _ -> fail "direct request did not complete"
    | Error error -> fail (Agent_core.Error.to_string error) in
  let body = match !received with
    | [body] -> Yojson.Safe.from_string body
    | _ -> fail "expected one actual provider request" in
  let messages = Json.member "messages" body |> Json.to_list in
  let content = List.map (fun message -> Json.member "content" message |> Json.to_string) messages in
  check bool "owner request supplies no Goal ID hint" false
    (match goal with Some goal -> contains ~needle:goal.id owner_request | None -> false);
  check bool "actual wire retains the owner request" true (List.mem owner_request content);
  let context = match List.filter (fun message -> Json.member "role" message = `String "system") messages with
    | [message] -> Json.member "content" message |> Json.to_string
    | _ -> fail "one effective leading system prompt required" in
  check bool "the Active Goals list never appears in the extra User carrier" false
    (List.exists (fun text -> contains ~needle:"[system context]" text &&
       contains ~needle:"### Active Goals" text) content);
  (* Each Goal's latest measurement rides the trailing carrier, not the System
     that precedes the history. *)
  let carrier = String.concat "" (List.filter (contains ~needle:"[system context]") content) in
  (match source, goal, measurement with
   | Current, Some goal, Some observation ->
     let group_rows =
       String.split_on_char '\n' context
       |> List.filter_map (fun line ->
            match Yojson.Safe.from_string line with
            | (`Assoc _ as row) when Json.member "group_reference" row = `Bool true ->
              Some (Json.member "goal_id" row |> Json.to_string,
                    Json.member "row" row |> Json.to_string)
            | _ | exception Yojson.Json_error _ -> None)
     in
     check (list (pair string string)) "receiver sees group membership on the current Goal"
       [goal.id, goal.title] group_rows;
     List.iter (fun needle ->
       check bool "receiver carrier sees the criterion and the measurement provenance" true
         (contains ~needle carrier)) [goal.id; goal.criterion_revision; observation.id; reported_value;
         "note:fixture operator inspected the persisted first result"];
     List.iter (fun needle -> check bool "the System carries no criterion or measurement" false
       (contains ~needle context)) [goal.criterion_revision; observation.id; reported_value]
   | Revised, Some goal, Some observation ->
     check bool "receiver System still sees the Goal" true (contains ~needle:goal.id context);
     List.iter (fun needle -> check bool "receiver sees revised current criterion" true
       (contains ~needle carrier)) [goal.criterion_revision; "3/3"];
     List.iter (fun needle -> check bool "stale measurement never reaches new revision" false
       (contains ~needle context || contains ~needle carrier))
       [observation.id; observation.criterion_revision; reported_value]
   | Measurement_unavailable, Some goal, Some observation ->
     check bool "Goal survives failed measurement source" true (contains ~needle:goal.id context);
     check bool "measurement failure remains explicit on wire" true
       (contains ~needle:"Measurement source unavailable:" carrier);
     check bool "failed read borrows no prior measurement" false
       (contains ~needle:observation.id context || contains ~needle:observation.id carrier)
   | Goal_unavailable, Some goal, _ ->
     check bool "Goal store failure remains explicit on wire" true
       (contains ~needle:"goal_store_unavailable:" context);
     check bool "unreadable primary borrows no mirrored Goal" false (contains ~needle:goal.id context)
   | Empty, None, None ->
     let physical = match assembled.Keeper_context_assembly.system_prompt with
       | Some issued -> issued | None -> fail "empty Goal System receipt missing" in
     check string "empty Goal issuer matches the actual receiver bytes" physical.text context;
     let goal_text = match List.filter (fun (span : Keeper_context_assembly.span) ->
         span.kind = Keeper_context_assembly.Block Prompt_block_id.Active_goals)
         physical.partition.spans with
       | [span] -> String.sub context span.offset span.bytes
       | _ -> fail "one exact Goal partition required for the empty observation" in
     check bool "receiver sees the authoritative empty Goal snapshot" true
       (contains ~needle:"### Active Goals (0)" goal_text);
     List.iter (fun needle ->
       check bool "empty Goal snapshot invents no row, criterion or read failure" false
         (contains ~needle goal_text))
       [ "\n- "; "  Success criterion (stored values;"; "goal_store_unavailable:" ]
   | (Current | Revised | Measurement_unavailable | Goal_unavailable | Empty), _, _ ->
     fail "invalid fixture state");
  (* OpenAI-compatible requests use an ephemeral carrier; the agent's returned
     durable-checkpoint candidate must contain the owner and answer only. *)
  let checkpoint = match result.checkpoint with Some value -> value | None -> fail "checkpoint missing" in
  check (option string) "Goal suffix leaves the durable base instructions unchanged"
    (Some base_system_prompt) checkpoint.system_prompt;
  List.iter (fun (message : Agent_core.Types.message) ->
    List.iter (function
      | Agent_core.Types.Text text ->
        check bool "world context stays out of durable messages" false
          (contains ~needle:"[system context]" text);
        (match goal with Some goal -> check bool "Goal projection is not persisted as conversation" false
           (contains ~needle:goal.id text) | None -> ())
      | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
      | ToolResult _ | ToolReference _ | Image _ | Document _ | Audio _ -> ()) message.content) checkpoint.messages

(* A turn that serves an admitted request and a turn that does not send Agent
   Core the same System, because the provider caches the request from its
   first byte. The source rides the first request's end context only; the
   next test shows the lane that keeps that context in its history. An
   official client still reads it in its System, also one that takes the turn
   over after an Agent Core round.
   A self-woken turn renders no source, and both turn kinds format Active
   Goals with [Keeper_unified_prompt.format_active_goal_summaries] from the
   same store. So the direct renderer without a source stands in for the
   System a self-woken turn sends. *)
let test_admitted_source_leaves_the_agent_core_system () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  install_catalog ~sw;
  let base_path = Filename.temp_dir "admitted-source-system-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  install_prompts base_path;
  let partition source =
    Direct.project_partition ~workspace_memory_access:None
      (Direct.prepare ~direct_input_source:source
         ~active_goal_summaries:(Prompt.active_goal_summaries ~config ~keeper_name:"admitted-source")
         ~current_task:Keeper_world_observation_inputs.No_current_task
         ~workspace_memory:Workspace_memory_ledger.Missing
         ~wiki_contents:Keeper_wiki_contents.Off ~lane_updates:(Ok (`List []))
         ~approval_authority_text:"" ~recent_direct_conversation_text:""
         ~telemetry_feedback_text:"" ~turn_instructions_text:"" ())
  in
  let system = system_of_text "Respond to the request using current observations." in
  let assemble checkpoint_owner partition ~previous =
    Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner ~system
      ~post_tool_round:(Option.is_some previous) ~previous_assembly:previous
      ~dynamic_context_partition:(Some partition) ~existing_extra_system_context:None
      ~blocks:[Prompt_block_id.Dynamic_context, Keeper_context_layers.text partition]
  in
  let effective assembly =
    Keeper_context_assembly.effective_system_prompt ~base_text:system.text assembly in
  let end_context (assembly : Keeper_context_assembly.t) =
    Option.value ~default:"" assembly.extra_system_context in
  let names_source text = contains ~needle:peer_operation text in
  let in_official_system (assembly : Keeper_context_assembly.t) =
    match assembly.system_prompt with
    | None -> false
    | Some issued ->
      List.exists (function
        | Keeper_context_assembly.Direct_input_source text -> names_source text
        | Current_norms _ | Skill_catalog _ | Active_goals _ | Goals_awaiting_proof _ -> false) issued.observations
  in
  let admitted = partition (Some (peer_input_source ())) in
  let self_woken = partition None in
  check bool "the fixture renders the admitted source" true
    (names_source (Keeper_context_layers.text admitted));
  (* A round after tool results gets the partition production passes then:
     the turn's text, unattributed. *)
  let after_tools checkpoint_owner partition previous =
    assemble checkpoint_owner
      (Keeper_context_layers.unattributed Keeper_context_layers.Unprojected_input
         (Keeper_context_layers.text partition))
      ~previous:(Some previous)
  in
  let chat_first = assemble Runtime_execution.Masc_agent_core admitted ~previous:None in
  let woken_first = assemble Runtime_execution.Masc_agent_core self_woken ~previous:None in
  check string "a chat turn and a self-woken turn send Agent Core the same System"
    (effective woken_first) (effective chat_first);
  check bool "the chat turn's first end context carries the source" true
    (names_source (end_context chat_first));
  let chat_later = after_tools Runtime_execution.Masc_agent_core admitted chat_first in
  check bool "a round after tool results carries no source" false
    (names_source (effective chat_later) || names_source (end_context chat_later));
  let official_first = assemble Runtime_execution.Official_client admitted ~previous:None in
  check bool "an official client reads the source in its System" true
    (in_official_system official_first);
  check bool "and not again in its end context" false (names_source (end_context official_first));
  let official_takeover = after_tools Runtime_execution.Official_client admitted chat_later in
  check bool "an official client that takes over after Agent Core rounds reads it too" true
    (in_official_system official_takeover);
  let core_again = after_tools Runtime_execution.Masc_agent_core admitted official_takeover in
  check string "Agent Core after an official round sends its own System again"
    (effective chat_first) (effective core_again)

(* An Anthropic response with signed thinking binds the request it answered,
   so Agent Core keeps that request's end context in its history
   ([Historical_system_context]) and sends it again in place (RFC-AC-041).
   The admitted source rides that first end context, so on this lane it stays
   where the first request put it: never in the System and never a new tail
   after tool results. The checkpoint keeps it in that row too. *)
let test_anthropic_sends_the_first_end_context_again_in_place () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  install_catalog ~sw;
  let base_path = Filename.temp_dir "anthropic-first-context-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  install_prompts base_path;
  let partition =
    Direct.project_partition ~workspace_memory_access:None
      (Direct.prepare ~direct_input_source:(Some (peer_input_source ()))
         ~active_goal_summaries:(Prompt.active_goal_summaries ~config ~keeper_name:"anthropic-first-context")
         ~current_task:Keeper_world_observation_inputs.No_current_task
         ~workspace_memory:Workspace_memory_ledger.Missing
         ~wiki_contents:Keeper_wiki_contents.Off ~lane_updates:(Ok (`List []))
         ~approval_authority_text:"" ~recent_direct_conversation_text:""
         ~telemetry_feedback_text:"" ~turn_instructions_text:"" ())
  in
  let dynamic = Keeper_context_layers.text partition in
  let system_prompt = "Read the metric, then answer." in
  let previous = ref None in
  let hooks = { Agent_core.Hooks.empty with before_turn_params = Some (function
    | Agent_core.Hooks.BeforeTurnParams {current_params; messages; _} ->
      let post_tool_round = Keeper_run_prompt.is_later_round_of_this_turn
          ~injected_this_turn:(Option.is_some !previous) messages in
      let issued = Keeper_run_prompt.assemble_request_context
          ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Masc_agent_core
          ~system:(system_of_text system_prompt) ~post_tool_round
          ~previous_assembly:!previous ~dynamic_context_partition:(Some partition)
          ~existing_extra_system_context:current_params.extra_system_context
          ~blocks:[Prompt_block_id.Dynamic_context, dynamic] in
      previous := Some issued;
      AdjustParams {current_params with extra_system_context = issued.extra_system_context;
        system_prompt_override = Keeper_context_assembly.system_prompt_override
          ~previous:current_params.system_prompt_override issued}
    | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _
    | PostToolUseFailure _ | OnStop _ | OnError _ | OnToolError _ -> Continue) } in
  let read_tool = Agent_core.Tool.create ~name:"Read" ~description:"Read the fixture metric"
      ~parameters:[] (fun _ -> Ok {Agent_core.Types.content = "inspected 1 of 2";
                                  content_blocks = None; _meta = None}) in
  let reply ~id ~stop_reason content = Yojson.Safe.to_string (`Assoc [
      "id", `String id; "type", `String "message"; "role", `String "assistant";
      "model", `String anthropic_model_id; "content", `List content;
      "stop_reason", `String stop_reason; "stop_sequence", `Null;
      "usage", `Assoc ["input_tokens", `Int 1; "output_tokens", `Int 1]]) in
  let responses = [|
    reply ~id:"signed-read" ~stop_reason:"tool_use"
      [ `Assoc ["type", `String "thinking"; "thinking", `String "Read the metric first.";
                "signature", `String "sig-signed-read"]
      ; `Assoc ["type", `String "tool_use"; "id", `String "read-metric"; "name", `String "Read";
                "input", `Assoc []] ];
    reply ~id:"answered" ~stop_reason:"end_turn"
      [ `Assoc ["type", `String "text"; "text", `String "One of two results is inspected."] ] |] in
  let received = ref [] in
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun _ body ->
         let json = Yojson.Safe.from_string body in
         (* A token count carries no [max_tokens]; only completions are kept. *)
         if Json.member "max_tokens" json = `Null then `OK, {|{"input_tokens":1}|}
         else begin
           let index = List.length !received in
           received := json :: !received;
           if index < Array.length responses then `OK, responses.(index)
           else `Bad_request, "unexpected provider request"
         end)) in
  let provider_cfg = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.Anthropic ~provider_id:"fixture"
      ~model_id:anthropic_model_id ~base_url:server.base_url ~request_path:"/v1/messages" () in
  let runtime = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
      ~name:"anthropic-first-context" ~provider_cfg ~system_prompt ~tools:[read_tool] in
  let result = match Runtime_agent.run ~sw ~net:env#net ~config:{runtime with hooks = Some hooks}
      ~execution_capture:(Runtime_agent.execution_capture runtime) owner_request
                     |> Result.map_error Runtime_agent.run_failure_error with
    | Ok ({stop_reason = Runtime_agent.Completed _; _} as result) -> result
    | Ok _ -> fail "the Anthropic tool loop did not complete"
    | Error error -> fail (Agent_core.Error.to_string error) in
  let names_source text = List.exists (fun needle -> contains ~needle text) [peer_name; peer_operation] in
  let bodies = List.rev !received in
  check int "a signed tool call and its answer take two requests" 2 (List.length bodies);
  List.iteri (fun index body ->
    check bool "no request's System carries the source" false
      (names_source (Yojson.Safe.to_string (Json.member "system" body)));
    let messages = Json.member "messages" body |> Json.to_list in
    let carrying = List.filter_map (fun (position, message) ->
        if names_source (Yojson.Safe.to_string message) then Some position else None)
        (List.mapi (fun position message -> position, message) messages) in
    let first_assistant = List.find_index (fun message ->
        Json.member "role" message = `String "assistant") messages in
    let last = List.nth messages (List.length messages - 1) in
    match index, carrying, first_assistant with
    | 0, [position], None ->
      check int "the first request carries the source in its end context"
        (List.length messages - 1) position
    | 1, [position], Some assistant ->
      check bool "a later request sends that context again ahead of the signed call" true
        (position < assistant);
      check bool "tool feedback stays the newest message" true
        (contains ~needle:"tool_result" (Yojson.Safe.to_string last))
    | _, ([] | [_] | _ :: _ :: _), (None | Some _) ->
      failf "request %d carries the source in %d messages" index (List.length carrying)) bodies;
  let checkpoint = match result.checkpoint with Some checkpoint -> checkpoint | None -> fail "checkpoint missing" in
  let kept = List.filter (fun (message : Agent_core.Types.message) ->
      List.exists (function
        | Agent_core.Types.Text text -> names_source text
        | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
        | ToolResult _ | ToolReference _ | Image _ | Document _ | Audio _ -> false) message.content)
      checkpoint.messages in
  match kept with
  | [ message ] ->
    check bool "the checkpoint keeps the source only in the retained first context" true
      (message.origin = Llm_provider.Types.Historical_system_context)
  | [] | _ :: _ :: _ -> failf "the checkpoint keeps the source in %d messages" (List.length kept)

let test_goal_survives_read_then_task_creation ~peer () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  install_catalog ~sw;
  let base_path = Filename.temp_dir "goal-tool-loop-wire-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  (* The real bundled Task writer requires the same initialized workspace as
     a Keeper turn; creating only [.masc] leaves no state or backlog. *)
  ignore (Workspace.init config ~agent_name:(Some "goal-loop-wire"));
  install_prompts base_path;
  let goal = create_goal config in
  let held_task =
    Masc_test_deps.hold_task_for_goals config ~agent_name:"goal-loop-wire" [goal.id] in
  let measurement = observe config goal in
  let turn_ref = Ids.Turn_ref.make ~trace_id:"trace-goal-loop-wire" ~absolute_turn:1 in
  let prepared = Direct.prepare
      ~direct_input_source:(if peer then Some (peer_input_source ()) else None)
      ~active_goal_summaries:(Prompt.active_goal_summaries ~config ~keeper_name:"goal-loop-wire")
      ~current_task:Keeper_world_observation_inputs.No_current_task
      ~workspace_memory:Workspace_memory_ledger.Missing
      ~wiki_contents:Keeper_wiki_contents.Off ~lane_updates:(Ok (`List []))
      ~approval_authority_text:"INITIAL_GATE_SNAPSHOT"
      ~recent_direct_conversation_text:"INITIAL_OWNER_CONVERSATION"
      ~telemetry_feedback_text:"INITIAL_TELEMETRY_SNAPSHOT"
      ~turn_instructions_text:"INITIAL_TURN_INSTRUCTIONS" () in
  let partition = Direct.project_partition prepared ~workspace_memory_access:None in
  let dynamic = Keeper_context_layers.text partition in
  let existing_override = "EXISTING_BASE_OVERRIDE" in
  let previous = ref None in
  let first_issued = ref None in
  let hooks = { Agent_core.Hooks.empty with before_turn_params = Some (function
    | Agent_core.Hooks.BeforeTurnParams {current_params; messages; _} ->
      let post_tool_round = Keeper_run_prompt.is_later_round_of_this_turn
          ~injected_this_turn:(Option.is_some !previous) messages in
      let current_params = {current_params with system_prompt_override=Some existing_override} in
      let issued = Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Masc_agent_core
          ~system:(system_of_text (Option.get current_params.system_prompt_override)) ~post_tool_round
          ~previous_assembly:!previous ~dynamic_context_partition:(Some partition)
          ~existing_extra_system_context:current_params.extra_system_context
          ~blocks:[Prompt_block_id.Dynamic_context, dynamic;
                   Prompt_block_id.Temporal_summary, "INITIAL_CLOCK"] in
      if Option.is_none !previous then first_issued := Some issued;
      previous := Some issued;
      (* The production hook's rule: only a request that does not follow this
         turn's tool results writes the capture. *)
      if not post_tool_round then
        Keeper_prompt_capture.write ~ordinary_memory_ids:None ~config ~keeper:"goal-loop-wire" ~trace_id:"trace-goal-loop-wire"
          ~absolute_turn:1 ~assembly:issued;
      AdjustParams {current_params with extra_system_context = issued.extra_system_context;
        system_prompt_override = Keeper_context_assembly.system_prompt_override
          ~previous:current_params.system_prompt_override issued}
    | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _
    | PostToolUseFailure _ | OnStop _ | OnError _ | OnToolError _ -> Continue) } in
  let meta = match Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String "goal-loop-wire"; "trace_id", `String "trace-goal-loop-wire"]) with
    | Ok meta -> meta | Error detail -> fail detail in
  let bundle = Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle ~config ~meta
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
      ~publication_recovery:{provider=Keeper_publication_recovery_availability.non_runtime_provider;
                             keeper_name=meta.name}
      ~ctx_snapshot:(Keeper_context_runtime.create ~eio:false ~system_prompt:"") () in
  Fun.protect ~finally:bundle.cleanup @@ fun () ->
  let create_tool = match List.find_opt (fun (tool : Agent_core.Tool.t) ->
      tool.schema.name = "keeper_task_create") bundle.tools with
    | Some tool -> tool | None -> fail "actual Task creation tool is unavailable" in
  let metric_path = Filename.concat base_path "metric.json" in
  Fs_compat.save_file metric_path {|{"inspected":1,"required":2}|};
  let read_tool = Agent_core.Tool.create ~name:"Read" ~description:"Read the fixture metric"
      ~parameters:[] (fun _ -> Ok {Agent_core.Types.content=Fs_compat.load_file metric_path;
                                  content_blocks=None; _meta=None}) in
  let answer message finish = Yojson.Safe.to_string (`Assoc ["id",`String "goal-loop";
    "model",`String model_id; "choices",`List [`Assoc ["index",`Int 0;
      "message",message;"finish_reason",`String finish]];
    "usage",`Assoc ["prompt_tokens",`Int 1;"completion_tokens",`Int 1;"total_tokens",`Int 2]]) in
  let call id name args = answer (`Assoc ["role",`String "assistant";"content",`Null;
    "tool_calls",`List [`Assoc ["id",`String id;"type",`String "function";
      "function",`Assoc ["name",`String name;"arguments",`String (Yojson.Safe.to_string args)]]]]) "tool_calls" in
  let responses = [|
    call "read-metric" "Read" (`Assoc []);
    call "create-linked-task" "keeper_task_create" (`Assoc ["title",`String "Inspect the remaining result";
      "description",`String "Inspect the remaining declared Goal result and retain its persisted evidence.";
      "goal_id",`String goal.id]);
    answer (`Assoc ["role",`String "assistant";"content",`String "Task recorded."]) "stop" |] in
  let received = ref [] in
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun index body ->
         received := body :: !received;
         if index < Array.length responses then `OK,responses.(index)
         else `Bad_request,"unexpected provider request")) in
  let provider_cfg = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture" ~model_id
      ~base_url:server.base_url ~request_path:"/v1/chat/completions" ~tool_stream:false () in
  let runtime = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:"goal-loop-wire" ~provider_cfg
      ~system_prompt:"Read the metric, then record the remaining work as a Task."
      ~tools:[read_tool;create_tool] in
  let result = match Runtime_agent.run ~sw ~net:env#net ~config:{runtime with hooks=Some hooks}
      ~execution_capture:(Runtime_agent.execution_capture runtime) owner_request |> Result.map_error Runtime_agent.run_failure_error with
    | Ok ({stop_reason=Runtime_agent.Completed _;_} as result) -> result
    | Ok _ -> fail "tool-loop fixture did not complete"
    | Error error -> fail (Agent_core.Error.to_string error) in
  let bodies = List.rev !received in
  check int "Read and actual Task creation traverse three provider requests" 3 (List.length bodies);
  List.iteri (fun index body ->
    let messages = Json.member "messages" (Yojson.Safe.from_string body) |> Json.to_list in
    let contexts = List.filter_map (fun message -> match Json.member "content" message with
      | `String text when contains ~needle:"[system context]" text -> Some text
      | `String _ | `Null | `List _ | `Assoc _ | `Int _ | `Intlit _ | `Float _ | `Bool _ -> None) messages in
    let context = match List.filter (fun message -> Json.member "role" message = `String "system") messages with
      | [message] -> Json.member "content" message |> Json.to_string
      | _ -> fail "one effective leading system prompt required" in
    check bool "the prior system override survives the Goal suffix" true
      (String.starts_with ~prefix:existing_override context);
    let issued = match !previous with Some issued -> issued | None -> fail "issued assembly missing" in
    let physical = match issued.system_prompt with Some value -> value | None -> fail "system receipt missing" in
    check string "physical system receipt matches receiver bytes" physical.text context;
    check int "physical system receipt covers the exact UTF8 bytes" (String.length context) physical.partition.bytes;
    List.iter (fun (span : Keeper_context_assembly.span) ->
      let bytes = String.sub context span.offset span.bytes in
      check string "every issued physical span matches received bytes" span.sha256
        (Agent_core_sha256.hex bytes)) physical.partition.spans;
    List.iter (fun needle -> check bool "every receiver request's System keeps the Goal" true
      (contains ~needle context)) [goal.id;goal.title];
    List.iter (fun needle ->
      check bool "no receiver System carries the peer source" false
        (contains ~needle context);
      check bool "only the first request's end context carries the peer source" (peer && index = 0)
        (List.exists (contains ~needle) contexts))
      [peer_name; peer_operation; Keeper_input_marker.to_string (Lazy.force peer_marker)];
    check bool "the original request remains unchanged on the wire" true
      (List.exists (fun message -> Json.member "role" message = `String "user"
        && Json.member "content" message = `String owner_request) messages);
    List.iter (fun needle -> check bool "no request's System carries the criterion or the latest measurement" false
      (contains ~needle context)) [goal.criterion_revision;measurement.id;reported_value];
    List.iter (fun needle -> check bool "only the first request's carrier carries them" (index=0)
      (List.exists (contains ~needle) contexts)) [goal.criterion_revision;measurement.id;reported_value];
    check bool "the Active Goals list is not duplicated in the extra User carrier" false
      (List.exists (contains ~needle:"### Active Goals") contexts);
    let extra = String.concat "" contexts in
    List.iter (fun needle -> check bool "other world context stays first-request only" (index=0)
      (contains ~needle extra)) ["INITIAL_GATE_SNAPSHOT";"INITIAL_OWNER_CONVERSATION";
        "INITIAL_TELEMETRY_SNAPSHOT";"INITIAL_TURN_INSTRUCTIONS";"INITIAL_CLOCK"];
    if index > 0 then check bool "tool feedback remains the newest message" true
      (Json.member "role" (List.hd (List.rev messages)) = `String "tool")) bodies;
  let checkpoint = match result.checkpoint with Some checkpoint -> checkpoint | None -> fail "checkpoint missing" in
  let task_results = List.concat_map (fun (message : Agent_core.Types.message) ->
      List.filter_map (function
        | Agent_core.Types.ToolResult {tool_use_id; content; outcome; _}
          when String.equal tool_use_id "create-linked-task" -> Some (content, outcome)
        | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
        | ToolResult _ | ToolReference _ | Image _ | Document _ | Audio _ -> None) message.content)
      checkpoint.messages in
  let task_result, task_outcome = match task_results with
    | [result] -> result
    | _ -> fail "one actual create-linked-task result required in the runtime checkpoint" in
  Printf.printf "actual keeper_task_create callback: %s\n%!" task_result;
  check bool "actual bundled Task creation reports success" false
    (Agent_core.Types.tool_result_outcome_is_error task_outcome);
  let task_payload = match Yojson.Safe.from_string task_result with
    | payload -> payload
    | exception Yojson.Json_error detail ->
      failf "Task creation returned invalid JSON: %s; actual callback: %s" detail task_result in
  check bool "Task creation payload confirms success" true (Json.member "ok" task_payload = `Bool true);
  check bool "Task creation payload confirms the explicit requested Goal" true
    (Json.member "goal_id" task_payload = `String goal.id);
  let links = match Workspace_goal_index.read_goal_task_links_authoritative_r config with
    | Ok links -> links | Error detail -> fail detail in
  check bool "real Task creation persisted its explicit Goal association" true
    (match List.assoc_opt goal.id links with
     | None -> false
     | Some linked -> List.compare_length_with (List.filter (fun id -> id <> held_task) linked) 1 = 0);
  check (option string) "the per-request override is not written into the checkpoint"
    (Some "Read the metric, then record the remaining work as a Task.") checkpoint.system_prompt;
  let capture = match Keeper_prompt_capture.read ~config ~keeper:"goal-loop-wire" with
    | Ok capture -> capture | Error error -> fail (Keeper_prompt_capture.read_error_to_string error) in
  (* The capture is the first request's: the two requests that follow tool
     results do not write it. Agent Core issued no source block. *)
  let expected_blocks =
    [Prompt_block_id.Keeper_instructions; Active_goals; Dynamic_context; Temporal_summary] in
  check int "capture contains exactly the first request's producers"
    (List.length expected_blocks) (List.length capture.blocks);
  List.iter (fun id -> check int ("capture attributes " ^ Prompt_block_id.to_string id ^ " exactly once") 1
      (List.length (List.filter (fun (block : Keeper_prompt_capture.block) ->
        Prompt_block_id.equal block.id id) capture.blocks)))
    expected_blocks;
  let captured_turn = Ids.Turn_ref.make ~trace_id:capture.trace_id ~absolute_turn:capture.absolute_turn in
  check bool "capture and direct preparation identify the same actual fixture turn" true
    (Ids.Turn_ref.equal turn_ref captured_turn);
  check (option string) "capture keeps the first request's extra carrier"
    (Option.bind !first_issued (fun issued -> issued.Keeper_context_assembly.extra_system_context))
    capture.assembled;
  check (option string) "capture records the first request's physical system value"
    (Option.map (fun (issued : Keeper_context_assembly.system_prompt) -> issued.text)
      (Option.bind !first_issued (fun issued -> issued.Keeper_context_assembly.system_prompt))) capture.system_prompt;
  check bool "Goal snapshot carrier stays out of returned durable conversation" false
    (List.exists (fun (message : Agent_core.Types.message) ->
      List.exists (function Agent_core.Types.Text text -> contains ~needle:measurement.id text
        | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
        | ToolResult _ | ToolReference _ | Image _ | Document _ | Audio _ -> false) message.content) checkpoint.messages);
  List.iter (fun needle ->
    check bool "host source observation stays out of durable conversation" false
      (List.exists (fun (message : Agent_core.Types.message) ->
        List.exists (function Agent_core.Types.Text text -> contains ~needle text
          | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
          | ToolResult _ | ToolReference _ | Image _ | Document _ | Audio _ -> false) message.content)
        checkpoint.messages)) [peer_name; peer_operation]

let test_completion_observation_survives_tool_reply approved () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  install_catalog ~sw;
  Masc_test_deps.init_unified_tool_registry ();
  let base_path = Filename.temp_dir "authority-tool-loop-wire-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  install_prompts base_path;
  let meta = match Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String "authority-wire"; "trace_id", `String "trace-authority-wire"]) with
    | Ok meta -> meta | Error detail -> fail detail in
  let authority = Masc_domain.Human_operator {operator_id="fixture-operator"} in
  let task_id = "task-authority-wire" and verification_id = "vrf-authority-wire" in
  let payload, post_id =
    if approved then
      let outcome : Keeper_event_queue.task_outcome =
        {to_task_id=task_id;to_verification_id=verification_id;to_producer=meta.name;to_authority=authority} in
      Keeper_event_queue.Task_outcome outcome, Keeper_event_queue.task_outcome_post_id outcome
    else
      let rejection : Keeper_event_queue.completion_authority_rejection =
        {car_task_id=task_id;car_verification_id=verification_id;
         car_authority=authority;car_reason="required artifact was absent"} in
      Keeper_event_queue.Completion_authority_rejected rejection,
      Keeper_event_queue.completion_authority_rejection_post_id rejection in
  let stimulus : Keeper_event_queue.stimulus =
    {post_id;urgency=Immediate;arrived_at=42.;payload} in
  let pending = Keeper_event_queue.enqueue Keeper_event_queue.empty stimulus in
  let before = Keeper_event_queue.queue_to_yojson pending in
  let event = match Keeper_world_observation.pending_board_event_of_stimulus ~base_path ~meta stimulus with
    | Ok (Some event) -> event | Ok None | Error _ -> fail "authority event was not projected" in
  let observation : Keeper_world_observation.world_observation =
    {pending_messages=[];pending_board_events=[event];idle_seconds=0;active_goals=Ok [];
     unclaimed_task_count=0;claimable_tasks=[];
     scheduled_automation=Keeper_world_observation.empty_scheduled_automation_observation;
     approval_authority={revision=1;state=Approval_authority_complete;pending=[]};
     backlog_revision=Some { version = 1; assignments = Assigned [] };running_keeper_fiber_count=0;connected_surfaces=[];
     connected_surface_failures=[];own_recent_board_posts=[];fleet_messages=[];own_recent_actions=Ok []} in
  let turn_decision = Keeper_world_observation.keeper_cycle_decision ~meta observation in
  let rendered = Prompt.build_prompt ~origin_channel:None ~turn_decision
      ~current_task:Keeper_world_observation_inputs.No_current_task ~observation () in
  let previous = ref None in
  let issued_requests = ref [] in
  let hooks = {Agent_core.Hooks.empty with before_turn_params=Some (function
    | Agent_core.Hooks.BeforeTurnParams {current_params;messages;_} ->
      let issued = Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Masc_agent_core ~system:(system_of_text "BASE_AUTHORITY_WIRE")
          ~post_tool_round:(Keeper_run_prompt.is_later_round_of_this_turn
            ~injected_this_turn:(Option.is_some !previous) messages)
          ~previous_assembly:!previous ~dynamic_context_partition:(Some rendered.world_partition)
          ~existing_extra_system_context:current_params.extra_system_context
          ~blocks:[Prompt_block_id.Dynamic_context,rendered.world_state;
                   Prompt_block_id.Temporal_summary,"INITIAL_CLOCK"] in
      previous := Some issued;
      issued_requests := issued :: !issued_requests;
      AdjustParams {current_params with extra_system_context=issued.extra_system_context;
        system_prompt_override=Keeper_context_assembly.system_prompt_override
          ~previous:current_params.system_prompt_override issued}
    | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _ | PostToolUseFailure _
    | OnStop _ | OnError _ | OnToolError _ -> Continue)} in
  let reply message finish = Yojson.Safe.to_string (`Assoc ["id",`String "authority-wire";
    "model",`String model_id;"choices",`List [`Assoc ["index",`Int 0;"message",message;
      "finish_reason",`String finish]]]) in
  let responses = [|
    reply (`Assoc ["role",`String "assistant";"content",`Null;"tool_calls",`List [`Assoc [
      "id",`String "read-after-verdict";"type",`String "function";"function",`Assoc [
        "name",`String "Read";"arguments",`String "{}"]]]]) "tool_calls";
    reply (`Assoc ["role",`String "assistant";"content",`String "Observed."]) "stop" |] in
  let received = ref [] in
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun index body ->
        received := body :: !received;
        if index < Array.length responses then `OK,responses.(index)
        else `Bad_request,"unexpected provider request")) in
  let provider_cfg = Llm_provider.Provider_config.make ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture"
      ~model_id ~base_url:server.base_url ~request_path:"/v1/chat/completions" ~tool_stream:false () in
  let read_tool = Agent_core.Tool.create ~name:"Read" ~description:"Fixture artifact read"
      ~parameters:[] (fun _ -> Ok {Agent_core.Types.content="artifact read after verdict";
                                  content_blocks=None;_meta=None}) in
  let runtime = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:meta.name ~provider_cfg
      ~system_prompt:"BASE_AUTHORITY_WIRE" ~tools:[read_tool] in
  let result = match Runtime_agent.run ~sw ~net:env#net ~config:{runtime with hooks=Some hooks}
      ~execution_capture:(Runtime_agent.execution_capture runtime) "Inspect the next artifact." |> Result.map_error Runtime_agent.run_failure_error with
    | Ok ({stop_reason=Runtime_agent.Completed _;_} as result) -> result
    | Ok _ -> fail "authority fixture did not complete"
    | Error error -> fail (Agent_core.Error.to_string error) in
  let requests = List.rev !received and assemblies = List.rev !issued_requests in
  check int "verdict followed by a tool result reaches two real HTTP requests" 2 (List.length requests);
  List.iteri (fun index (body, issued) ->
    let messages = Json.member "messages" (Yojson.Safe.from_string body) |> Json.to_list in
    let system = match List.filter (fun message -> Json.member "role" message = `String "system") messages with
      | [message] -> Json.member "content" message |> Json.to_string
      | _ -> fail "one System carrier required" in
    let newest, before_newest = match List.rev messages with
      | newest :: before_newest :: _ -> newest, before_newest
      | [_] | [] -> fail "a context carrier after the conversation required" in
    let carrier = Json.member "content" newest |> Json.to_string in
    check bool "the context carrier is the request's tail" true
      (Json.member "role" newest = `String "user"
       && String.starts_with ~prefix:"[system context] " carrier);
    List.iter (fun marker -> check bool "every request retains exact authority correlation" true
      (contains ~needle:marker carrier))
      [task_id;verification_id;"event_id=\"" ^ post_id ^ "\"";"fixture-operator";"human_operator"];
    check bool "neither provider round offers the verdict as a Board target" false
      (contains ~needle:("post_id=\"" ^ post_id ^ "\"") carrier);
    check bool "the verdict kind is preserved" true
      (contains ~needle:(if approved then "Approved Task Outcomes" else "Completion Authority Decisions") carrier);
    check bool "the System holds no authority event" false (contains ~needle:verification_id system);
    let issued_system = match issued.Keeper_context_assembly.system_prompt with
      | Some issued -> issued | None -> fail "physical System receipt missing" in
    check string "physical issuer bytes match the received System carrier" issued_system.text system;
    let receipt = match issued.Keeper_context_assembly.receipt with
      | Some receipt -> receipt | None -> fail "carrier receipt missing" in
    check int "exactly one completion-authority span in the carrier" 1
      (List.length (List.filter (fun (span : Keeper_context_assembly.span) ->
        span.kind = Keeper_context_assembly.Block Prompt_block_id.Completion_authority) receipt.spans));
    if index > 0 then (
      check bool "tool feedback is the newest conversation message" true
        (Json.member "role" before_newest = `String "tool");
      check bool "clock is not rebroadcast" false (contains ~needle:"INITIAL_CLOCK" body)))
    (List.combine requests assemblies);
  check bool "projection does not acknowledge or rewrite pending events" true
    (Keeper_event_queue.queue_to_yojson pending = before);
  let checkpoint = match result.checkpoint with Some value -> value | None -> fail "checkpoint missing" in
  List.iter (fun (message : Agent_core.Types.message) -> List.iter (function
    | Agent_core.Types.Text text -> check bool "authority observation is absent from durable history" false
        (contains ~needle:verification_id text)
    | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolResult _ | ToolReference _
    | Image _ | Document _ | Audio _ -> ()) message.content) checkpoint.messages

(* Proof state remains visible through the tool loop without appending a
   new User-role state notice after every tool result. *)
let test_goal_under_proof_survives_tool_reply ~current_norms () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  install_catalog ~sw;
  let base_path = Filename.temp_dir "goal-proof-tool-loop-wire-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  install_prompts base_path;
  let goal = { (create_goal config) with phase = Goal_phase.Verifying } in
  Goal_store.write_state config
    { pending_events = []; measurement_revision_bound = None; version = 1
    ; updated_at = Masc_domain.now_iso (); goals = [ goal ] };
  let mark = match Prompt_registry.render_prompt_template
      Prompt_names.keeper_world_goals_awaiting_proof_row [ "goal_id", goal.id ] with
    | Ok text -> text | Error detail -> fail detail in
  (* The live world holds isolated ledger history, so its Systems carry the
     complete current norms on every request. With them, a request that
     follows a tool result must still end with that result. *)
  let norm = match World_constitution_types.make
      ~id:(World_constitution_types.Article_id.generate ())
      ~text:"WIRE_FIXTURE_NORM stays in force." ~author:"proof-wire" ~at:1.0 ~evidence:[] with
    | Ok article -> article
    | Error invalid -> fail (World_constitution_types.invalid_to_string invalid) in
  let norms_notice = Keeper_prompt.constitution_current_block [ norm ] in
  let turn_system =
    let base = system_of_text "BASE_PROOF_WIRE" in
    if current_norms then Keeper_turn_system.with_current_norms [ norm ] base else base in
  (* The Skills the Keeper sees ride the same way as the norms. *)
  let skill_catalog =
    if current_norms
    then Some { Keeper_skill_catalog_block.text = "WIRE_FIXTURE_SKILL: reads the wire"; writers = [] }
    else None in
  let partition = Direct.project_partition (prepare config) ~workspace_memory_access:None in
  let dynamic = Keeper_context_layers.text partition in
  let previous = ref None in
  let issued_requests = ref [] in
  let hooks = {Agent_core.Hooks.empty with before_turn_params=Some (function
    | Agent_core.Hooks.BeforeTurnParams {current_params;messages;_} ->
      let issued = Keeper_run_prompt.assemble_request_context ~skill_catalog ~checkpoint_owner:Runtime_execution.Masc_agent_core ~system:turn_system
          ~post_tool_round:(Keeper_run_prompt.is_later_round_of_this_turn
            ~injected_this_turn:(Option.is_some !previous) messages)
          ~previous_assembly:!previous ~dynamic_context_partition:(Some partition)
          ~existing_extra_system_context:current_params.extra_system_context
          ~blocks:[Prompt_block_id.Dynamic_context,dynamic;
                   Prompt_block_id.Temporal_summary,"INITIAL_CLOCK"] in
      previous := Some issued;
      issued_requests := issued :: !issued_requests;
      AdjustParams {current_params with extra_system_context=issued.extra_system_context;
        system_prompt_override=Keeper_context_assembly.system_prompt_override
          ~previous:current_params.system_prompt_override issued}
    | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _ | PostToolUseFailure _
    | OnStop _ | OnError _ | OnToolError _ -> Continue)} in
  let reply message finish = Yojson.Safe.to_string (`Assoc ["id",`String "proof-wire";
    "model",`String model_id;"choices",`List [`Assoc ["index",`Int 0;"message",message;
      "finish_reason",`String finish]]]) in
  let responses = [|
    reply (`Assoc ["role",`String "assistant";"content",`Null;"tool_calls",`List [`Assoc [
      "id",`String "read-under-proof";"type",`String "function";"function",`Assoc [
        "name",`String "Read";"arguments",`String "{}"]]]]) "tool_calls";
    reply (`Assoc ["role",`String "assistant";"content",`Null;"tool_calls",`List [`Assoc [
      "id",`String "read-under-proof-again";"type",`String "function";"function",`Assoc [
        "name",`String "Read";"arguments",`String "{}"]]]]) "tool_calls";
    reply (`Assoc ["role",`String "assistant";"content",`String "Observed."]) "stop" |] in
  let received = ref [] in
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun index body ->
        received := body :: !received;
        if index < Array.length responses then `OK,responses.(index)
        else `Bad_request,"unexpected provider request")) in
  let provider_cfg = Llm_provider.Provider_config.make ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture"
      ~model_id ~base_url:server.base_url ~request_path:"/v1/chat/completions" ~tool_stream:false () in
  let read_tool = Agent_core.Tool.create ~name:"Read" ~description:"Fixture linked work read"
      ~parameters:[] (fun _ -> Ok {Agent_core.Types.content="linked work read under proof";
                                  content_blocks=None;_meta=None}) in
  let runtime = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
      ~name:"proof-wire" ~provider_cfg ~system_prompt:"BASE_PROOF_WIRE" ~tools:[read_tool] in
  (match Runtime_agent.run ~sw ~net:env#net ~config:{runtime with hooks=Some hooks}
      ~execution_capture:(Runtime_agent.execution_capture runtime) "Keep working the linked Tasks." |> Result.map_error Runtime_agent.run_failure_error with
   | Ok {stop_reason=Runtime_agent.Completed _;_} -> ()
   | Ok _ -> fail "proof fixture did not complete"
   | Error error -> fail (Agent_core.Error.to_string error));
  let requests = List.rev !received and assemblies = List.rev !issued_requests in
  check int "proof state survives two tool results" 3 (List.length requests);
  let systems = List.mapi (fun index (body, issued) ->
    let messages = Json.member "messages" (Yojson.Safe.from_string body) |> Json.to_list in
    let system = match List.filter (fun message -> Json.member "role" message = `String "system") messages with
      | [message] -> Json.member "content" message |> Json.to_string
      | _ -> fail "one System carrier required" in
    let newest = match List.rev messages with
      | newest :: _ -> newest
      | [] -> fail "the request must retain its conversation" in
    List.iter (fun message ->
      if Json.member "role" message = `String "user" then (
        let content = Json.member "content" message |> Json.to_string in
        check bool "no User message repeats the proof notice" false (contains ~needle:mark content);
        check bool "no User message carries the current norms" false
          (contains ~needle:"WIRE_FIXTURE_NORM" content);
        check bool "no User message carries the Skill list" false
          (contains ~needle:"WIRE_FIXTURE_SKILL" content))) messages;
    check bool "every request System carries the complete current norms it was given" current_norms
      (contains ~needle:norms_notice system);
    check bool "every request System carries the Skill list it was given" current_norms
      (contains ~needle:"WIRE_FIXTURE_SKILL" system);
    check bool "the System names the Goal" true (contains ~needle:goal.id system);
    check bool "every request System carries the current proof mark" true (contains ~needle:mark system);
    let issued_system = match issued.Keeper_context_assembly.system_prompt with
      | Some issued -> issued | None -> fail "physical System receipt missing" in
    check string "physical issuer bytes match the received System carrier" issued_system.text system;
    check int "the proof span is attributed to the actual System" 1
      (List.length (List.filter (fun (span : Keeper_context_assembly.span) ->
        span.kind = Keeper_context_assembly.Block Prompt_block_id.Goals_awaiting_proof)
        issued_system.partition.spans));
    check int "the norms span is attributed to the actual System" (if current_norms then 1 else 0)
      (List.length (List.filter (fun (span : Keeper_context_assembly.span) ->
        span.kind = Keeper_context_assembly.Block Prompt_block_id.Constitution_amendments)
        issued_system.partition.spans));
    if index > 0 then (
      check bool "the actual tool result is the request's newest message" true
        (Json.member "role" newest = `String "tool");
      check (option string) "proof state creates no post-tool carrier" None issued.extra_system_context;
      check bool "clock is not rebroadcast" false (contains ~needle:"INITIAL_CLOCK" body));
    system)
    (List.combine requests assemblies) in
  match systems with
  | [first; second; third] ->
    check string "the second request sends the same System" first second;
    check string "the third request sends the same System" first third
  | _ -> fail "three requests expected"

let () = run "direct Goal context on actual provider wire"
  ["direct owner requests",[
    test_case "current criterion and measurement reach HTTP receiver" `Quick (run_case Current);
    test_case "changed criterion never receives a stale measurement" `Quick (run_case Revised);
    test_case "measurement failure is explicit and does not hide Goal" `Quick (run_case Measurement_unavailable);
    test_case "Goal primary failure never borrows recovery context" `Quick (run_case Goal_unavailable);
    test_case "independent work needs no synthetic Goal" `Quick (run_case Empty);
    test_case "Goal survives Read and actual Task creation without other world replay" `Quick
      (test_goal_survives_read_then_task_creation ~peer:false);
    test_case "peer request source rides only the first end context through Read and Task creation" `Quick
      (test_goal_survives_read_then_task_creation ~peer:true);
    test_case "an Anthropic lane sends the first end context again in place, source included" `Quick
      test_anthropic_sends_the_first_end_context_again_in_place;
    test_case "an admitted source leaves the Agent Core System and stays in an official one" `Quick
      test_admitted_source_leaves_the_agent_core_system;
    test_case "Task approval survives the following tool reply" `Quick
      (test_completion_observation_survives_tool_reply true);
    test_case "Task rejection survives the following tool reply" `Quick
      (test_completion_observation_survives_tool_reply false);
    test_case "a Goal under proof survives the following tool reply" `Quick
      (test_goal_under_proof_survives_tool_reply ~current_norms:false);
    test_case "the complete current norms stay in the System and tool feedback stays newest" `Quick
      (test_goal_under_proof_survives_tool_reply ~current_norms:true)]]
