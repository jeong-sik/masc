open Alcotest
open Masc
open Test_keeper_official_client_host_fixture

module Host = Keeper_official_client_host

(* World State sections: a fixture whose standing sections (memory ledger,
   wiki, own Board posts, fleet messages) and per-turn inbox section (board
   activity) can each be held fixed or changed between turns. *)
module Layers = Keeper_context_layers

(* Source is issued outside the User body and its Librarian-only metadata.
   Exercise the common assembler and actual official host preparation, then
   the held-session projection. *)
(* A host key in a throwaway folder. *)
let input_marker_key () =
  let dir = Filename.temp_dir "input-marker-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       match Keeper_input_marker.load_or_create ~dir with
       | Ok key -> key
       | Error error -> fail (Keeper_input_marker.error_to_string error))

let test_direct_operation_source_reaches_official_start_and_resume () =
  use_markdown_prompts ();
  let module A = Keeper_context_assembly in
  let module Source = Keeper_direct_input_source in
  let module Speaker = Keeper_input_speaker in
  let module Session = Keeper_official_client_session_store in
  let operation raw = match Keeper_chat_operation.Operation_id.of_string raw with
    | Ok id -> id | Error detail -> fail detail in
  let peer_id = match Keeper_identity.Keeper_id.of_string "peer-source-sender" with
    | Some id -> id | None -> fail "valid fixture Keeper id" in
  let peer = Speaker.Person (Speaker.Keeper peer_id) in
  let local = Speaker.Person Speaker.Owner in
  let host = Speaker.Host_prompt Speaker.Official_client_resume in
  let peer_operation = operation "peer-source-operation" in
  let local_operation = operation "local-source-operation" in
  let body = "Inspect the queued task and report what you find." in
  let goal = "Goal source-observation-fixture; criterion unchanged\n\n" in
  let marker_key = input_marker_key () in
  let source_for operation_id speaker =
    Source.of_admitted_input ~operation_id ~speaker
      ~input_marker:(Keeper_input_marker.of_operation marker_key operation_id) in
  let prepare ?(partition_known = true) source speaker user_message =
    let source_text = Option.map Source.render source in
    let partition = Layers.assemble ~content_of:(function
      | Layers.Active_goals -> Some goal
      | Layers.Direct_input_source -> source_text
      | Layers.Goal_observations | Layers.Goals_awaiting_proof | Layers.Current_task
      | Layers.Approval_authority | Layers.Connected_surfaces | Layers.Namespace_state
      | Layers.Workspace_memory | Layers.Wiki | Layers.Shared_storage | Layers.Lane_updates | Layers.Autonomous_trigger
      | Layers.Scheduled_automation | Layers.Completion_authority | Layers.Task_cancellations
      | Layers.Work_events | Layers.Pending_mentions | Layers.Own_board_posts
      | Layers.Board_activity | Layers.Own_recent_actions | Layers.Recent_work
      | Layers.Fleet_messages -> None)
      |> fun partition -> Layers.append_unattributed partition Direct_turn "TASK GATE LANE" in
    let assembly = Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Official_client
        ~system:(system_of_text "BASE_INSTRUCTIONS") ~post_tool_round:false ~previous_assembly:None
        ~dynamic_context_partition:(if partition_known then Some partition else None) ~existing_extra_system_context:None
        ~blocks:[Prompt_block_id.Dynamic_context, Layers.text partition] in
    let request = Agent_core.Types.make_message ~metadata:(Speaker.metadata speaker)
        ~role:Agent_core.Types.User [Agent_core.Types.Text user_message] in
    let hooks = {Agent_core.Hooks.empty with before_turn_params=Some (function
      | Agent_core.Hooks.BeforeTurnParams {current_params;_} ->
        Agent_core.Hooks.AdjustParams {current_params with
          extra_system_context=assembly.extra_system_context;
          system_prompt_override=A.system_prompt_override ~previous:current_params.system_prompt_override assembly}
      | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _ | PostToolUseFailure _
      | OnStop _ | OnError _ | OnToolError _ -> Agent_core.Hooks.Continue)} in
    let prepared = match Host.prepare_turn ~runtime_label:"direct-input-source-fixture"
        ~composed_context:(Some (fun () -> Some assembly)) ~keeper_name:"source-recipient"
        ~turn_count:1 ~system_prompt:"BASE_INSTRUCTIONS" ~tools:[] ~initial_messages:[request]
        ~model_input_projection:None ~hooks:(Some hooks) ~configured_reasoning_effort:None with
      | Ok prepared -> prepared | Error error -> fail (Agent_core.Error.to_string error) in
    check bool "host preparation preserves the original User body and metadata" true
      (List.exists ((=) request) prepared.messages);
    assembly, prepared in
  let source = source_for peer_operation peer in
  let peer_text = Source.render source in
  let first, first_prepared = prepare (Some source) peer body in
  check bool "Start carries the exact admitted peer source in its System" true
    (contains first_prepared.system_prompt peer_text);
  check bool "the source carries the original operation id" true
    (contains peer_text "\"operation_id\":\"peer-source-operation\"");
  check bool "Start carries the operation's input marker in its System" true
    (contains first_prepared.system_prompt
       ("\"input_marker\":\""
        ^ Keeper_input_marker.to_string (Keeper_input_marker.of_operation marker_key peer_operation)
        ^ "\""));
  check bool "the source carries the typed registered Keeper identity" true
    (contains peer_text "\"speaker\":{\"kind\":\"keeper\",\"keeper_id\":\"peer-source-sender\"}");
  let issued = match first.system_prompt with
    | Some issued -> issued | None -> fail "issued System required" in
  check (list string) "Goal then operation source are independent System observations"
    ["active_goals"; "direct_input_source"]
    (List.map (fun observation -> A.observation_block observation |> fst |> Prompt_block_id.to_string)
       issued.observations);
  check bool "source is removed from the extra context carrier" false
    (contains (Option.value ~default:"" first.extra_system_context) peer_text);
  let after_tool = Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Official_client
      ~system:(system_of_text "BASE_INSTRUCTIONS") ~post_tool_round:true ~previous_assembly:(Some first)
      ~dynamic_context_partition:None ~existing_extra_system_context:None
      ~blocks:[Prompt_block_id.Dynamic_context, "TRANSIENT-WORLD"] in
  check string "tool rounds retain the same Goal and original operation source"
    issued.text (A.effective_system_prompt ~base_text:"BASE_INSTRUCTIONS" after_tool);
  check bool "a tool round does not rebroadcast the transient world" false
    (contains (Option.value ~default:"" after_tool.extra_system_context) "TRANSIENT-WORLD");
  let held = Host.start_held_context ~turn_observation:None ~composed_context:first first_prepared.messages in
  let resume assembly (prepared : Host.prepared_turn) ~goal ~held =
    Host.resume_prompt ~turn_observation:None ~goal ~held ~composed_context:assembly prepared.messages in
  let cue = "Resume the original admitted operation without repeating completed effects." in
  let resumed, resumed_prepared = prepare (Some source) host cue in
  check bool "a host resume cue keeps the admitted operation's original peer source" true
    (contains resumed_prepared.system_prompt peer_text);
  let same = resume resumed resumed_prepared ~goal:cue ~held in
  check string "the same operation source is held without resending it" cue same.prompt;
  let local_source = source_for local_operation local in
  let local_text = Source.render local_source in
  let second, second_prepared = prepare (Some local_source) local body in
  let changed = resume second second_prepared ~goal:body ~held:same.held_context in
  check bool "a local request is explicitly a local request, without an operator claim" true
    (contains local_text "\"speaker\":{\"kind\":\"local_request\"}");
  check bool "peer to local transition delivers the new operation's source" true
    (contains changed.prompt (Host.encode_history_message (Agent_core.Types.user_msg local_text)));
  check bool "the old peer is not carried as the new operation's source" false
    (contains changed.prompt "peer-source-sender");
  let later_peer = source_for (operation "later-peer-operation") peer in
  let later, later_prepared = prepare (Some later_peer) peer body in
  let later_delivery = resume later later_prepared ~goal:body ~held:held in
  check bool "identical peer and User body still distinguish a new operation" true
    (contains later_delivery.prompt
       (Host.encode_history_message (Agent_core.Types.user_msg (Source.render later_peer))));
  let autonomous, autonomous_prepared = prepare None
      (Speaker.Host_prompt (Speaker.Autonomous_wake {answered_asks=[]})) "AUTONOMOUS-CUE" in
  let autonomous_delivery = resume autonomous autonomous_prepared ~goal:"AUTONOMOUS-CUE"
      ~held:changed.held_context in
  check bool "an autonomous turn issues no source for a prior direct operation" false
    (contains autonomous_prepared.system_prompt local_text);
  check bool "an autonomous turn does not deliver a prior direct source as current" false
    (contains autonomous_delivery.prompt "local-source-operation");
  let holds_source held = List.exists (fun (item : Session.held_context) ->
      item.context = Session.Context_block Prompt_block_id.Direct_input_source) held in
  check bool "a known autonomous partition retires the prior direct source's held receipt" false
    (holds_source autonomous_delivery.held_context);
  let reappeared = resume second second_prepared ~goal:body ~held:autonomous_delivery.held_context in
  check bool "a retired operation source is delivered again when it returns" true
    (contains reappeared.prompt (Host.encode_history_message (Agent_core.Types.user_msg local_text)));
  let unknown, unknown_prepared = prepare ~partition_known:false None
      (Speaker.Host_prompt (Speaker.Autonomous_wake {answered_asks=[]})) "UNKNOWN-PARTITION-CUE" in
  let unknown_delivery = resume unknown unknown_prepared ~goal:"UNKNOWN-PARTITION-CUE"
      ~held:changed.held_context in
  check bool "an unavailable renderer partition cannot retire a known source receipt" true
    (holds_source unknown_delivery.held_context);
  let host_observation = Source.render (source_for (operation "host-source-operation")
      (Speaker.Host_prompt (Speaker.Autonomous_wake {answered_asks=[Speaker.Keeper peer_id]}))) in
  check bool "a Host input projects its cue kind" true
    (contains host_observation "\"host_prompt\":\"autonomous_wake\"");
  check bool "a Host source does not forward embedded Ask speakers" false
    (contains host_observation "peer-source-sender");
  let external_speaker = Speaker.Person
      (Speaker.External {channel="chat";user_id=Some "external-7";user_name=Some "A \"quoted\" name"}) in
  let external_source = source_for (operation "external-source-operation") external_speaker in
  let external_assembly, external_prepared = prepare (Some external_source) external_speaker body in
  check bool "an external source keeps its known identity as structured data" true
    (contains external_prepared.system_prompt (Source.render external_source));
  check bool "an external source remains external" true
    (contains (Source.render external_source) "\"kind\":\"external\"");
  check bool "the new operation source has a distinct held identity" true
    (holds_source changed.held_context);
  check bool "the external source is also separate from the extra context" false
    (List.mem_assoc Prompt_block_id.Direct_input_source external_assembly.blocks)
;;

(* The issuer carries Completion Authority as a block of its
   context carrier, so the Agent Core System holds standing instructions only.
   An official client keeps the System-role carrier in the vendor's persistent
   System, so its turn takes the block out and delivers it as current-turn
   input on Start and on every Resume. *)
let test_carrier_authority_is_current_turn_input_on_official_start_and_resume () =
  let module A = Keeper_context_assembly in
  let block = Prompt_block_id.Completion_authority in
  let text = "Approved task-approved; verification vrf-approved; authority operator-fixture" in
  let issue ?goal authority =
    let partition = Layers.assemble ~content_of:(function
      | Layers.Active_goals -> goal
      | Layers.Completion_authority -> authority
      | Layers.Fleet_messages -> Some "FLEET-WORLD"
      | _ -> None) in
    Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Official_client ~system:(system_of_text "BASE")
      ~post_tool_round:false ~previous_assembly:None ~dynamic_context_partition:(Some partition)
      ~existing_extra_system_context:None
      ~blocks:[Prompt_block_id.Dynamic_context, Layers.text partition] in
  let prepare ?(goal = "OWNER") ?(issuer = Option.some) assembly =
    let reads = ref 0 in
    let hooks = {Agent_core.Hooks.empty with before_turn_params=Some (function
      | Agent_core.Hooks.BeforeTurnParams {current_params;_} ->
        Agent_core.Hooks.AdjustParams {current_params with
          extra_system_context=assembly.A.extra_system_context;
          system_prompt_override=A.system_prompt_override
            ~previous:current_params.system_prompt_override assembly}
      | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _ | PostToolUseFailure _
      | OnStop _ | OnError _ | OnToolError _ -> Agent_core.Hooks.Continue)} in
    let prepared = match Host.prepare_turn ~runtime_label:"carrier-authority-fixture"
        ~composed_context:(Some (fun () -> incr reads; issuer assembly))
        ~keeper_name:"carrier-authority" ~turn_count:1 ~system_prompt:"BASE" ~tools:[]
        ~initial_messages:[Agent_core.Types.user_msg goal] ~model_input_projection:None
        ~hooks:(Some hooks) ~configured_reasoning_effort:None with
      | Ok prepared -> prepared | Error error -> fail (Agent_core.Error.to_string error) in
    check int "issuer acquired once per prepared turn" 1 !reads;
    prepared in
  let assembly = issue (Some text) in
  check string "the Agent Core System carries no authority" "BASE"
    (A.effective_system_prompt ~base_text:"BASE" assembly);
  check (option string) "the Agent Core carrier holds the authority block" (Some text)
    (List.assoc_opt block assembly.blocks);
  let prepared = prepare assembly in
  check string "the fixed Start System contains only standing instructions" "BASE"
    prepared.system_prompt;
  check bool "the System-role carrier no longer holds the authority" false
    (List.exists (fun message -> contains (Host.encode_history_message message) text)
       prepared.messages);
  check bool "the rest of the carrier stays" true
    (List.exists (fun message -> contains (Host.encode_history_message message) "FLEET-WORLD")
       prepared.messages);
  let start_text = Host.start_prompt prepared "OWNER" in
  check bool "the initial event is delivered once in front of the Start prompt" true
    (String.starts_with ~prefix:"SYSTEM:\n" start_text
     && String.ends_with ~suffix:"\n\nOWNER" start_text && contains start_text text);
  let turn_observation = prepared.turn_observation in
  let composed_context = prepared.composed_context in
  let held = Host.start_held_context ~turn_observation ?composed_context prepared.messages in
  check bool "the session never holds the authority" false
    (List.exists (fun (held : Keeper_official_client_session_store.held_context) ->
       held.context = Context_block block) held);
  let deliver held =
    Host.resume_prompt ~goal:"OWNER" ~held ~turn_observation ?composed_context prepared.messages in
  let first = deliver held in
  let second = deliver first.held_context in
  check bool "authority keeps its Sent_every_resume semantics" true
    (Prompt_block_id.resent_when_held block);
  check string "the authority is sent again with identical bytes" first.prompt second.prompt;
  check bool "Resume actually contains the authority" true (contains second.prompt text);
  check bool "held world state is not rebroadcast" false (contains second.prompt "FLEET-WORLD");
  let next = prepare ~goal:"NEXT" (issue None) in
  check string "a turn without an event has no Start observation" "NEXT"
    (Host.start_prompt next "NEXT");
  check bool "a turn without an event carries no turn observation" true
    (Option.is_none next.turn_observation);
  let next_resume = Host.resume_prompt ~turn_observation:None ~goal:"NEXT" ~held:second.held_context
      ?composed_context:next.composed_context next.messages in
  check bool "the next turn cannot replay the old approval" false (contains next_resume.prompt text);
  let changed_text = "Rejected task-other verification vrf-new authority operator-second" in
  let changed = prepare ~goal:"NEXT" (issue ~goal:"GOAL revision2" (Some changed_text)) in
  check string "the Goal keeps its Start System surface" "BASE\n\nGOAL revision2"
    changed.system_prompt;
  let changed_start = Host.start_prompt changed "NEXT" in
  check bool "new correlation keys reach the Start prompt" true (contains changed_start changed_text);
  check bool "old correlation keys are not borrowed" false (contains changed_start text);
  let changed_resume = Host.resume_prompt ~goal:"NEXT" ~held:next_resume.held_context
      ~turn_observation:changed.turn_observation ?composed_context:changed.composed_context
      changed.messages in
  check bool "new correlation keys reach Resume" true (contains changed_resume.prompt changed_text);
  List.iter (fun (label, issuer) ->
    let unknown = prepare ~goal:"NEXT" ~issuer (issue (Some changed_text)) in
    check string (label ^ ": no Start observation is invented") "NEXT"
      (Host.start_prompt unknown "NEXT");
    check bool (label ^ ": the carrier is kept whole") true
      (List.exists (fun message -> contains (Host.encode_history_message message) changed_text)
         unknown.messages);
    check bool (label ^ ": an old event is not borrowed on Resume") false
      (contains (Host.resume_prompt ~turn_observation:None ~goal:"NEXT" ~held:[] ?composed_context:unknown.composed_context
                   unknown.messages).prompt text))
    ["missing issuer", (fun _ -> None); "stale issuer", (fun _ -> Some assembly)]
;;

(* The authority leaves the carrier on the carrier's own evidence. A turn
   whose sent System is not the issued one (no Goal observation, so nothing
   overrides the configured System) still keeps the authority out of the
   vendor's persistent System. *)
let prepare_authority_turn ~system_prompt assembly =
  let module A = Keeper_context_assembly in
  let hooks = {Agent_core.Hooks.empty with before_turn_params=Some (function
    | Agent_core.Hooks.BeforeTurnParams {current_params;_} ->
      Agent_core.Hooks.AdjustParams {current_params with
        extra_system_context=assembly.A.extra_system_context;
        system_prompt_override=A.system_prompt_override
          ~previous:current_params.system_prompt_override assembly}
    | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _ | PostToolUseFailure _
    | OnStop _ | OnError _ | OnToolError _ -> Agent_core.Hooks.Continue)} in
  match Host.prepare_turn ~runtime_label:"carrier-authority-fixture"
      ~composed_context:(Some (fun () -> Some assembly))
      ~keeper_name:"carrier-authority" ~turn_count:1 ~system_prompt ~tools:[]
      ~initial_messages:[Agent_core.Types.user_msg "OWNER"] ~model_input_projection:None
      ~hooks:(Some hooks) ~configured_reasoning_effort:None with
  | Ok prepared -> prepared
  | Error error -> fail (Agent_core.Error.to_string error)
;;

let authority_text = "Approved task-approved; verification vrf-approved; authority operator-fixture"

(* As a carrier block the authority text goes through [sanitize_text_utf8]:
   an official client JSON-encodes the carrier, and Yojson writes bytes from
   0x80 up as given. *)
let test_carrier_authority_block_is_valid_utf8 () =
  let module A = Keeper_context_assembly in
  let truncated_dash = "\xE2\x80" in
  let partition = Layers.assemble ~content_of:(function
    | Layers.Completion_authority ->
      Some ("Approved task-cut " ^ truncated_dash ^ "; verification vrf-cut")
    | _ -> None) in
  let assembly = Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Official_client ~system:(system_of_text "BASE")
      ~post_tool_round:false ~previous_assembly:None ~dynamic_context_partition:(Some partition)
      ~existing_extra_system_context:None
      ~blocks:[Prompt_block_id.Dynamic_context, Layers.text partition] in
  let authority = match List.filter (fun (id, _) ->
      Prompt_block_id.equal id Prompt_block_id.Completion_authority) assembly.A.blocks with
    | [(_, text)] -> text
    | _ -> fail "one authority block required" in
  check bool "the authority block is valid UTF-8" true (String.is_valid_utf_8 authority);
  check bool "the authority block keeps its text" true
    (contains authority "verification vrf-cut");
  match assembly.A.extra_system_context with
  | Some carrier -> check bool "the carrier is valid UTF-8" true (String.is_valid_utf_8 carrier)
  | None -> fail "carrier missing"
;;

let test_authority_leaves_the_carrier_when_the_sent_system_is_not_the_issued_one () =
  let partition = Layers.assemble ~content_of:(function
    | Layers.Completion_authority -> Some authority_text
    | Layers.Fleet_messages -> Some "FLEET-WORLD"
    | _ -> None) in
  let assembly = Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Official_client ~system:(system_of_text "ISSUED BASE")
      ~post_tool_round:false ~previous_assembly:None ~dynamic_context_partition:(Some partition)
      ~existing_extra_system_context:None
      ~blocks:[Prompt_block_id.Dynamic_context, Layers.text partition] in
  let prepared = prepare_authority_turn ~system_prompt:"SENT BASE" assembly in
  check string "the sent System is the configured one" "SENT BASE" prepared.system_prompt;
  check bool "the System evidence does not borrow the issuer" true
    (Option.is_none prepared.composed_context);
  check bool "the System-role carrier no longer holds the authority" false
    (List.exists (fun message -> contains (Host.encode_history_message message) authority_text)
       prepared.messages);
  check bool "the rest of the carrier stays" true
    (List.exists (fun message -> contains (Host.encode_history_message message) "FLEET-WORLD")
       prepared.messages);
  check bool "the authority goes out with the Start prompt" true
    (contains (Host.start_prompt prepared "NEXT") authority_text)
;;

(* A System kept with older articles sends the articles
   changed since it was rendered in the end context, on the turn's first
   round and again on every later round. *)
let amended_system () =
  use_markdown_prompts ();
  let article text =
    match
      World_constitution_types.make ~id:(World_constitution_types.Article_id.generate ()) ~text
        ~author:"lane-smith" ~at:1.0 ~evidence:[]
    with
    | Ok article -> article
    | Error invalid -> fail (World_constitution_types.invalid_to_string invalid) in
  let kept = article "open before you record" in
  let written = article "cite the ledger row, not the frame" in
  (* The first turn reads the ledger with [kept] alone; that position reads
     back the same list. *)
  let at_of articles : World_constitution_store.position =
    { end_offset = List.length articles; digest = "official-host-amendments" } in
  let articles_at (position : World_constitution_store.position) =
    Ok (if position.end_offset = 1 then Some [kept] else None) in
  let issue ~held front current =
    match
      Keeper_turn_system.issue ~held
        ~lane:(Keeper_turn_system.Agent_core { runtime_id = "official-host-amendments"; front })
        ~render:(fun articles -> "BASE\n" ^ World_constitution_render.articles articles) ~current
        ~status:World_constitution_store.Resolved ~at:(at_of current) ~articles_at
    with
    | Ok issued -> issued
    | Error () -> fail "the in-memory ledger does not fail" in
  let (_ : Keeper_turn_system.t), held =
    issue ~held:None Keeper_turn_system.No_previous_request [kept] in
  fst (issue ~held:(Some held) Keeper_turn_system.Same_front [kept; written]), written

let amendments_blocks (assembly : Keeper_context_assembly.t) =
  List.filter_map (fun (id, text) ->
      if Prompt_block_id.equal id Prompt_block_id.Constitution_amendments then Some text else None)
    assembly.blocks

let assemble_world_round ~system ~post_tool_round previous_assembly =
  let partition = Layers.assemble ~content_of:(function
    | Layers.Fleet_messages -> Some "FLEET-WORLD"
    | _ -> None) in
  Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Official_client ~system ~post_tool_round ~previous_assembly
    ~dynamic_context_partition:(Some partition) ~existing_extra_system_context:None
    ~blocks:[Prompt_block_id.Dynamic_context, Layers.text partition]

let test_the_amendments_ride_every_round_of_the_turn () =
  let system, written = amended_system () in
  let amendments = match system.Keeper_turn_system.amendments with
    | Some text -> text
    | None -> fail "the written article is an amendment" in
  let first = assemble_world_round ~system ~post_tool_round:false None in
  check (list string) "the first round carries the block" [amendments] (amendments_blocks first);
  check bool "the block reaches the end context" true
    (match first.extra_system_context with
     | Some carrier -> contains carrier amendments
     | None -> false);
  check bool "the block names the written article" true
    (contains amendments (World_constitution_types.Article_id.to_string written.id));
  let later = assemble_world_round ~system ~post_tool_round:true (Some first) in
  check (list string) "a later round carries it again" [amendments] (amendments_blocks later)
;;

let test_a_system_without_amendments_carries_no_block () =
  let first = assemble_world_round ~system:(system_of_text "BASE") ~post_tool_round:false None in
  check int "no amendments, no block" 0 (List.length (amendments_blocks first));
  let later = assemble_world_round ~system:(system_of_text "BASE") ~post_tool_round:true (Some first) in
  check int "on no round" 0 (List.length (amendments_blocks later))
;;

(* A carrier whose only block is the authority leaves the messages whole; the
   carrier presence the turn expects agrees with what it hands the client. *)
let test_an_authority_only_carrier_is_not_expected_among_the_messages () =
  let module A = Keeper_context_assembly in
  let assembly =
    A.assemble ~dynamic_context_partition:None ~existing_extra_system_context:None
      ~blocks:[Prompt_block_id.Completion_authority, authority_text]
    |> A.with_system_observations ~base_text:"BASE" ~observations:[] in
  check bool "the issuer has a carrier" true (Option.is_some assembly.receipt);
  let prepared = prepare_authority_turn ~system_prompt:"BASE" assembly in
  check bool "no System-role carrier is handed to the client" false
    (List.exists (fun (message : Agent_core.Types.message) ->
         message.origin = Agent_core.Types.System_context) prepared.messages);
  let expected = Option.is_some (Host.transmitted_carrier_receipt assembly) in
  check bool "the turn expects no carrier" false expected;
  match Keeper_agent_prompt_metrics.provider_content_of_transmitted
      ~outside_context_present:false ~prompt_context_present:expected ~messages:prepared.messages with
  | Ok _ -> ()
  | Error failure ->
    fail ("transmitted input provenance: "
          ^ Keeper_agent_prompt_metrics.provenance_failure_reason failure)
;;

(* The Goals awaiting proof leave the official carrier with the
   authority, so the vendor's persistent System never keeps a Goal's phase
   past its turn. Both go out as current-turn input on Start, in carrier
   order, and again on every Resume. *)
let test_goals_awaiting_proof_are_current_turn_input_on_official_start_and_resume () =
  let module A = Keeper_context_assembly in
  let awaiting_text = "### Goals Awaiting Proof (1)\n- goal-under-proof [proof pending]" in
  (* An official client JSON-encodes each message, so a containment check
     looks for a line of the block, not the block with its newline. *)
  let awaiting_line = "- goal-under-proof [proof pending]" in
  let issue ~awaiting =
    let partition = Layers.assemble ~content_of:(function
      | Layers.Goals_awaiting_proof -> awaiting
      | Layers.Completion_authority -> Some authority_text
      | Layers.Fleet_messages -> Some "FLEET-WORLD"
      | _ -> None) in
    Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Official_client ~system:(system_of_text "BASE")
      ~post_tool_round:false ~previous_assembly:None ~dynamic_context_partition:(Some partition)
      ~existing_extra_system_context:None
      ~blocks:[Prompt_block_id.Dynamic_context, Layers.text partition] in
  let assembly = issue ~awaiting:(Some awaiting_text) in
  check string "the official issuer System carries no Goal phase" "BASE"
    (A.effective_system_prompt ~base_text:"BASE" assembly);
  check (option string) "the official issuer carrier holds the block" (Some awaiting_text)
    (List.assoc_opt Prompt_block_id.Goals_awaiting_proof assembly.blocks);
  let prepared = prepare_authority_turn ~system_prompt:"BASE" assembly in
  let carried needle = List.exists (fun message ->
      contains (Host.encode_history_message message) needle) prepared.messages in
  check bool "the System-role carrier no longer holds the Goals under proof" false
    (carried awaiting_line);
  check bool "nor the authority" false (carried authority_text);
  check bool "the rest of the carrier stays" true (carried "FLEET-WORLD");
  let start_text = Host.start_prompt prepared "OWNER" in
  check bool "the Start prompt carries both, the Goals under proof first" true
    (match String_util.find_substring start_text "goal-under-proof",
           String_util.find_substring start_text "vrf-approved" with
     | Some awaiting, Some authority -> awaiting < authority
     | None, _ | _, None -> false);
  check bool "and ends with the owner's prompt" true
    (String.starts_with ~prefix:"SYSTEM:\n" start_text
     && String.ends_with ~suffix:"\n\nOWNER" start_text);
  let turn_observation = prepared.turn_observation in
  let composed_context = prepared.composed_context in
  let held = Host.start_held_context ~turn_observation ?composed_context prepared.messages in
  check bool "the session never holds the Goals under proof" false
    (List.exists (fun (held : Keeper_official_client_session_store.held_context) ->
       held.context = Context_block Prompt_block_id.Goals_awaiting_proof) held);
  let deliver held =
    Host.resume_prompt ~goal:"OWNER" ~held ~turn_observation ?composed_context prepared.messages in
  let first = deliver held in
  let second = deliver first.held_context in
  check bool "every Resume carries the Goals under proof" true
    (contains first.prompt awaiting_line && contains second.prompt awaiting_line);
  check string "with the same bytes" first.prompt second.prompt;
  let next = prepare_authority_turn ~system_prompt:"BASE" (issue ~awaiting:None) in
  check bool "a turn without a Goal under proof starts without the block" false
    (contains (Host.start_prompt next "NEXT") awaiting_line);
  check bool "and resumes without the old one" false
    (contains (Host.resume_prompt ~goal:"NEXT" ~held:second.held_context
                 ~turn_observation:next.turn_observation ?composed_context:next.composed_context
                 next.messages).prompt awaiting_line);
  let only_turn_blocks =
    A.assemble ~dynamic_context_partition:None ~existing_extra_system_context:None
      ~blocks:[Prompt_block_id.Goals_awaiting_proof, awaiting_text;
               Prompt_block_id.Completion_authority, authority_text]
    |> A.with_system_observations ~base_text:"BASE" ~observations:[] in
  check bool "a carrier holding only turn blocks is not expected among the messages" false
    (Option.is_some (Host.transmitted_carrier_receipt only_turn_blocks))
;;

let suites =
  [ ( "current-turn input on Start and Resume"
    , [ test_case "direct operation source reaches official Start and Resume" `Quick
            test_direct_operation_source_reaches_official_start_and_resume
      ; test_case "carrier authority is current-turn input on official Start and Resume" `Quick
            test_carrier_authority_is_current_turn_input_on_official_start_and_resume
      ; test_case "the carrier authority block is valid UTF-8" `Quick
            test_carrier_authority_block_is_valid_utf8
      ; test_case "authority leaves the carrier when the sent System is not the issued one" `Quick
            test_authority_leaves_the_carrier_when_the_sent_system_is_not_the_issued_one
      ; test_case "(f) the constitution amendments ride every round of the turn" `Quick
            test_the_amendments_ride_every_round_of_the_turn
      ; test_case "a System without amendments carries no block" `Quick
            test_a_system_without_amendments_carries_no_block
      ; test_case "an authority-only carrier is not expected among the messages" `Quick
            test_an_authority_only_carrier_is_not_expected_among_the_messages
      ; test_case "Goals awaiting proof are current-turn input on official Start and Resume" `Quick
            test_goals_awaiting_proof_are_current_turn_input_on_official_start_and_resume
      ] )
  ]
