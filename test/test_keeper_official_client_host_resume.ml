open Alcotest
open Masc
open Test_keeper_official_client_host_fixture

module Host = Keeper_official_client_host

let carrier_message text : Agent_core.Types.message =
  { origin = Llm_provider.Types.System_context;  role = System
  ; content = [ Text text ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let test_issued_prefix_delivery_preserves_held_semantics () =
  let blocks = [Prompt_block_id.Memory_os_recall,"stable recall"] in
  let issued prefix = Keeper_run_prompt.assemble_extra_system_context ~dynamic_context_partition:None
    ~existing_extra_system_context:prefix ~blocks in
  let message assembly = carrier_message (Option.get assembly.Keeper_context_assembly.extra_system_context) in
  let rendered assembly = "SYSTEM:\n" ^ Host.encode_history_message (message assembly) ^ "\n\nGOAL" in
  List.iter (fun prefix ->
    let first = issued prefix in
    let initial = Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:[] ~composed_context:first [message first] in
    check string "unattributed prefix is delivered with whole carrier" (rendered first) initial.prompt;
    check bool "a whole carrier gives no individual delivery evidence" true
      (initial.block_actions = []);
    let repeated = Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:initial.held_context
      ~composed_context:first [message first] in
    check string "unchanged whole carrier follows existing held policy" "GOAL" repeated.prompt;
    let changed = issued (Some "changed prefix") in
    let replacement = Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:initial.held_context
      ~composed_context:changed [message changed] in
    check string "changed prefix with unchanged blocks is not lost" (rendered changed) replacement.prompt;
    let stale = Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:initial.held_context
      ~composed_context:first [message changed] in
    check string "stale issuer receipt falls back to complete carrier" (rendered changed) stale.prompt)
    [Some "prefix";Some ""];
  let first = issued None in
  let initial = Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:[] ~composed_context:first [message first] in
  let changed = Keeper_run_prompt.assemble_extra_system_context ~dynamic_context_partition:None ~existing_extra_system_context:None
    ~blocks:[Prompt_block_id.Memory_os_recall,"updated recall"] in
  check string "blocks-only change retains typed resend"
    (rendered changed)
    (Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:initial.held_context
       ~composed_context:changed [message changed]).prompt;
  let duplicate = Keeper_run_prompt.assemble_extra_system_context ~dynamic_context_partition:None ~existing_extra_system_context:None
    ~blocks:[Prompt_block_id.Memory_os_recall,"first";Prompt_block_id.Memory_os_recall,"second"] in
  let held = Host.start_held_context ~turn_observation:None ~composed_context:duplicate [message duplicate] in
  check int "duplicate block identities retain a single whole carrier" 1 (List.length held);
  check string "duplicate identities preserve every source byte"
    (rendered duplicate)
    (Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:[] ~composed_context:duplicate [message duplicate]).prompt
;;

(* The two recall blocks resume by their classes: the session holds the body
   it was sent, so the same bytes are not sent again, and the status line names
   its turn, so it goes on every resume. *)
let test_the_recall_blocks_resume_by_their_resend_classes () =
  let issued ~body ~status =
    Keeper_run_prompt.assemble_extra_system_context ~dynamic_context_partition:None
      ~existing_extra_system_context:None
      ~blocks:
        [ Prompt_block_id.Recalled_memory, body
        ; Prompt_block_id.Recalled_memory_status, status
        ]
  in
  let message assembly =
    carrier_message (Option.get assembly.Keeper_context_assembly.extra_system_context)
  in
  let has prompt fragment = String_util.contains_substring prompt fragment in
  let first = issued ~body:"BODY-ONE" ~status:"STATUS-ONE" in
  let initial = Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:[] ~composed_context:first [message first] in
  check bool "the first delivery carries both" true
    (has initial.prompt "BODY-ONE" && has initial.prompt "STATUS-ONE");
  let repeated = Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:initial.held_context
    ~composed_context:first [message first] in
  check bool "the same status line is sent again" true (has repeated.prompt "STATUS-ONE");
  check bool "the same body is not" false (has repeated.prompt "BODY-ONE");
  check bool "equal bytes can mean resend or skip depending on the block" true
    (List.assoc_opt Prompt_block_id.Recalled_memory repeated.block_actions = Some Runtime_prompt_delivery.Held
     && List.assoc_opt Prompt_block_id.Recalled_memory_status repeated.block_actions = Some Runtime_prompt_delivery.Whole);
  let next = issued ~body:"BODY-TWO" ~status:"STATUS-ONE" in
  let replaced = Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:initial.held_context
    ~composed_context:next [message next] in
  check bool "a changed body is sent" true (has replaced.prompt "BODY-TWO")
;;

(* The Skills a Keeper sees go to a resumed session when they changed since it
   was last sent them, and again when it holds nothing, as after a
   compaction. *)
let test_the_skill_list_resumes_only_when_it_changes () =
  let issued text =
    let assembly =
      Keeper_run_prompt.assemble_request_context
        ~skill_catalog:(Some { Keeper_skill_catalog_block.text; writers = [] })
        ~checkpoint_owner:Runtime_execution.Official_client ~system:(system_of_text "BASE")
        ~post_tool_round:false ~previous_assembly:None ~dynamic_context_partition:None
        ~existing_extra_system_context:None ~blocks:[]
    in
    assembly, [ carrier_message (Option.get assembly.Keeper_context_assembly.extra_system_context) ]
  in
  let resume ~held (assembly, messages) =
    Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held ~composed_context:assembly messages
  in
  let action (delivery : Host.resume_delivery) =
    List.assoc_opt Prompt_block_id.Available_skills delivery.block_actions
  in
  let first, first_messages = issued "SKILL-ONE" in
  let held =
    Host.start_held_context ~turn_observation:None ~composed_context:first first_messages
  in
  let same = resume ~held (first, first_messages) in
  check string "an unchanged list is not sent again" "GOAL" same.prompt;
  check bool "the turn records that the session holds it" true
    (action same = Some Runtime_prompt_delivery.Held);
  let changed = resume ~held:same.held_context (issued "SKILL-ONE\nSKILL-TWO") in
  check bool "a changed list is sent whole" true
    (contains changed.prompt "SKILL-ONE" && contains changed.prompt "SKILL-TWO"
     && action changed = Some Runtime_prompt_delivery.Whole);
  let settled = resume ~held:changed.held_context (issued "SKILL-ONE\nSKILL-TWO") in
  check string "and once" "GOAL" settled.prompt;
  let compacted = resume ~held:[] (first, first_messages) in
  check bool "a session that holds nothing is sent the list" true
    (contains compacted.prompt "SKILL-ONE")
;;

(* A turn that chose nothing sends its status line alone. The session still
   holds the body it was last sent, so a later turn that chooses the same
   memories is not sent that body again, and its status line is. *)
let test_a_status_only_turn_between_two_identical_selections_keeps_the_held_body () =
  let issued blocks =
    Keeper_run_prompt.assemble_extra_system_context ~dynamic_context_partition:None
      ~existing_extra_system_context:None ~blocks
  in
  let message assembly =
    carrier_message (Option.get assembly.Keeper_context_assembly.extra_system_context)
  in
  let has prompt fragment = String_util.contains_substring prompt fragment in
  let chosen =
    issued
      [ Prompt_block_id.Recalled_memory, "BODY-ONE"
      ; Prompt_block_id.Recalled_memory_status, "STATUS-ONE"
      ]
  in
  let initial = Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:[] ~composed_context:chosen [message chosen] in
  let quiet = issued [ Prompt_block_id.Recalled_memory_status, "STATUS-NONE" ] in
  let between = Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:initial.held_context
    ~composed_context:quiet [message quiet] in
  check bool "the quiet turn sends its status line" true (has between.prompt "STATUS-NONE");
  check bool "and no body" false (has between.prompt "BODY-ONE");
  let again = Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held:between.held_context
    ~composed_context:chosen [message chosen] in
  check bool "the same status line is sent again" true (has again.prompt "STATUS-ONE");
  check bool "the body the session still holds is not" false (has again.prompt "BODY-ONE")
;;

(* World State sections: a fixture whose standing sections (memory ledger,
   wiki, own Board posts, fleet messages) and per-turn inbox section (board
   activity) can each be held fixed or changed between turns. *)
module Layers = Keeper_context_layers

let world_state ?(wiki = "WIKI-ONE") ?(fleet = "FLEET-ONE") ?board_posts ?board_activity () =
  Layers.assemble ~content_of:(function
    | Layers.Workspace_memory -> Some "## Shared workspace memory ledger\nMEMORY-LEDGER\n\n"
    | Layers.Wiki -> Some ("## Workspace wiki\n" ^ wiki ^ "\n\n")
    | Layers.Own_board_posts ->
      Option.map (fun posts -> "### Your Recent Board Posts (1)\n" ^ posts ^ "\n\n") board_posts
    | Layers.Board_activity ->
      Option.map (fun activity -> "### Board Activity (1)\n" ^ activity ^ "\n\n") board_activity
    | Layers.Fleet_messages -> Some ("### Fleet Messages (1)\n" ^ fleet ^ "\n\n")
    | _ -> None)
  |> Layers.prepend_unattributed World_frame "## Current World State\nWORLD-FRAME\n\n"
;;

let world_state_turn ?partition_known world =
  let partition_known = Option.value partition_known ~default:true in
  let assembly =
    Keeper_context_assembly.assemble
      ~dynamic_context_partition:(if partition_known then Some world else None)
      ~existing_extra_system_context:None
      ~blocks:
        [ Prompt_block_id.Dynamic_context, Layers.text world
        ; Prompt_block_id.Temporal_summary, "CLOCK"
        ]
  in
  carrier_message (Option.get assembly.extra_system_context), assembly
;;

let resume ~held (message, assembly) =
  Host.resume_prompt ~turn_observation:None ~goal:"GOAL" ~held ~composed_context:assembly [ message ]
;;

let start_holding (message, assembly) =
  Host.start_held_context ~turn_observation:None ~composed_context:assembly [ message ]
;;

let section_names sources = List.map Layers.source_name sources

let test_shared_memory_across_direct_and_autonomous_turns () =
  use_markdown_prompts ();
  let module Direct = Keeper_direct_turn_context in
  let module Ledger = Workspace_memory_ledger in
  let reader = "keeper_workspace_memory_read" in
  let access names deferred_names =
    let tool name = Agent_core.Tool.create ~name ~description:"offered here" ~parameters:[]
        (fun _ -> fail "preparing a turn must never perform a lookup") in
    Keeper_request_tool_access.create ~offered:(List.map tool names) ~deferred_names
      ~loader_alive:true
  in
  let wiki_reader = "keeper_wiki_read" in
  let offered = access [reader; wiki_reader] [] in
  let deferred = access ["keeper_tool_search"] [reader; wiki_reader] in
  let ledger id = Ledger.Available
    { ledger_sha256 = id; claim_count = 2; conflict_count = 0
    ; source = World_database; briefing = None } in
  let original = String.make 64 'a' in
  let current = ledger original in
  let wiki_contents = Keeper_wiki_contents.Listed
    [ Wiki_journal.Page { file = "private-heading.md"; title = "PRIVATE-TITLE"; summary = "PRIVATE-BODY" } ] in
  let direct ?(output = "first-output") ?(conversation = "PRIVATE-CONVERSATION") observation access =
    let notice =
      `Assoc
        [ "subscription", `Assoc [ "keeper_name", `String "pilot"; "run_id", `String "demo"
                                 ; "installation_id", `String "demo"; "output_id", `String output ]
        ; "instance_id", `String "01a09f1b-1e11-7000-9e2e-3bf8e3ec79f0"
        ; "after_sequence", `Int 1; "latest_sequence", `Int 3
        ; "new_observations", `Bool true; "replaced", `Bool false ]
    in
    let prepared = Direct.prepare ~direct_input_source:None ~active_goal_summaries:(Ok [])
        ~current_task:Keeper_world_observation_inputs.No_current_task
        ~workspace_memory:observation ~wiki_contents
        ~lane_updates:(Ok (`List [notice])) ~approval_authority_text:"CURRENT-APPROVAL"
        ~recent_direct_conversation_text:conversation
        ~telemetry_feedback_text:"" ~turn_instructions_text:"" () in
    Direct.project_partition prepared ~workspace_memory_access:(Some access)
  in
  let autonomous =
    Layers.assemble ~content_of:(function
      | Layers.Workspace_memory ->
        Keeper_unified_prompt.format_workspace_memory_observation ~access:offered current
      | Layers.Board_activity -> Some "NEW-BOARD-EVENT"
      | _ -> None)
    |> Layers.prepend_unattributed World_frame "WORLD\n\n"
    |> world_state_turn
  in
  let partition = direct current offered in
  let request = world_state_turn partition in
  check bool "a turn with the ledger and the wiki still names every section apart" true
    (Option.is_some (Keeper_context_assembly.dynamic_context_sections (snd request)));
  let host, outside = Keeper_context_assembly.split_outside_context (snd request) in
  check bool "only the host observation carries the ledger identity" true
    (contains (Option.get host) original && not (contains (Option.get outside) original));
  check bool "the conversation stays outside the host observation" true
    (contains (Option.get outside) "PRIVATE-CONVERSATION"
     && not (contains (Option.get host) "PRIVATE-CONVERSATION"));
  let same ~held turn ~present ~absent =
    let next = resume ~held turn in
    check bool "the client names the exact section it kept" true
      (List.mem (Layers.Layer Workspace_memory) next.unchanged_sections);
    List.iter (fun text -> check bool ("resume carries " ^ text) true (contains next.prompt text))
      present;
    List.iter (fun text -> check bool ("resume excludes " ^ text) false (contains next.prompt text))
      (original :: "PRIVATE-TITLE" :: "PRIVATE-BODY" :: absent);
    next.held_context
  in
  let held = same ~held:(start_holding autonomous) request
      ~present:["CURRENT-APPROVAL"; wiki_reader; "first-output"; "PRIVATE-CONVERSATION"] ~absent:[] in
  let held = same ~held autonomous ~present:["NEW-BOARD-EVENT"]
      ~absent:["first-output"; "PRIVATE-CONVERSATION"] in
  let later = direct ~output:"second-output" ~conversation:"CURRENT-CONVERSATION" current offered in
  let held = same ~held (world_state_turn later)
      ~present:[wiki_reader; "second-output"; "CURRENT-CONVERSATION"]
      ~absent:["first-output"; "PRIVATE-CONVERSATION"] in
  let third = resume ~held (world_state_turn (direct ~output:"third-output" current offered)) in
  check bool "a new Lane notice goes out without the wiki the session holds" true
    (contains third.prompt "third-output" && not (contains third.prompt "private-heading")
     && List.mem (Layers.Layer Wiki) third.unchanged_sections);
  let changed = resume ~held (world_state_turn (direct current deferred)) in
  check bool "the same ledger reached through a loader needs new instructions" true
    (contains changed.prompt original
     && not (List.mem (Layers.Layer Workspace_memory) changed.unchanged_sections));
  let replaced = String.make 64 'b' in
  let updated = resume ~held:changed.held_context
      (world_state_turn (direct (ledger replaced) deferred)) in
  check bool "a new ledger is sent even when the route is unchanged" true
    (contains updated.prompt replaced && not (contains updated.prompt original));
  let missing = resume ~held (world_state_turn (direct Ledger.Missing offered)) in
  let restored = resume ~held:missing.held_context request in
  check bool "an absent ledger clears the previous receipt" true (contains restored.prompt original);
  let after_reset = resume ~held:[] request in
  check bool "a session with no receipt needs the full notice" true (contains after_reset.prompt original)
;;

(* The vendor retains its first System prompt. A newly issued Goal snapshot
   therefore has to reach its Resume User prompt, independently of the extra
   carrier that the session already holds. This exercises the actual host
   preparation, held projection and codec, not a vendor session or remote
   model. *)
let test_a_changed_system_goal_reaches_a_held_official_session () =
  let module A = Keeper_context_assembly in
  let owner = "Continue with the remaining work." in
  let prepare observation =
    let partition = match observation with
      | None -> Layers.unattributed Direct_turn "TASK GATE LANE"
      | Some text -> Layers.singleton Layers.Active_goals text
          |> fun goals -> Layers.append_unattributed goals Direct_turn "TASK GATE LANE" in
    let assembly = Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Official_client
        ~system:(system_of_text "BASE_INSTRUCTIONS") ~post_tool_round:false ~previous_assembly:None
        ~dynamic_context_partition:(Some partition) ~existing_extra_system_context:None
        ~blocks:[Prompt_block_id.Dynamic_context, Layers.text partition] in
    let hooks = {Agent_core.Hooks.empty with before_turn_params=Some (function
      | Agent_core.Hooks.BeforeTurnParams {current_params;_} ->
        Agent_core.Hooks.AdjustParams {current_params with
          extra_system_context=assembly.extra_system_context;
          system_prompt_override=A.system_prompt_override ~previous:current_params.system_prompt_override assembly}
      | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _ | PostToolUseFailure _
      | OnStop _ | OnError _ | OnToolError _ -> Agent_core.Hooks.Continue)} in
    let prepared = match Host.prepare_turn ~runtime_label:"held-goal-fixture"
        ~composed_context:(Some (fun () -> Some assembly))
        ~keeper_name:"held-goal" ~turn_count:1 ~system_prompt:"BASE_INSTRUCTIONS"
        ~tools:[] ~initial_messages:[Agent_core.Types.user_msg owner]
        ~model_input_projection:None ~hooks:(Some hooks) ~configured_reasoning_effort:None with
      | Ok prepared -> prepared | Error error -> fail (Agent_core.Error.to_string error) in
    assembly, prepared in
  let first_text = "Goal goal-observed; revision one; measurement initial=0/3" in
  let new_text = "Goal goal-observed; revision two; measurement new=1/4\n관측 \"reported_only\"" in
  let first, first_prepared = prepare (Some first_text) in
  check bool "Start actually issues its Goal in the System prompt" true
    (contains first_prepared.system_prompt first_text);
  let held = Host.start_held_context ~turn_observation:None ~composed_context:first first_prepared.messages in
  let resume assembly (prepared : Host.prepared_turn) held =
    Host.resume_prompt ~turn_observation:None ~goal:owner ~held ~composed_context:assembly prepared.messages in
  let same = resume first first_prepared held in
  check string "the first System observation is held without a duplicate Resume" owner same.prompt;
  let second, second_prepared = prepare (Some new_text) in
  check bool "the Goal stays out of the extra carrier's source blocks" false
    (List.mem_assoc Prompt_block_id.Active_goals second.blocks);
  let delivery = resume second second_prepared held in
  check string "changed Goal is a distinct User observation before the owner request"
    ("USER:\n" ^ Host.encode_history_message (Agent_core.Types.user_msg new_text) ^ "\n\n" ^ owner)
    delivery.prompt;
  let goal_action (result : Host.resume_delivery) =
    List.assoc_opt Prompt_block_id.Active_goals result.block_actions
  in
  check bool "a changed Goal carried in User has a delivery record" true
    (goal_action delivery = Some Runtime_prompt_delivery.Whole);
  let separate =
    Host.resume_prompt ~turn_observation:None ~goal:owner ~held ~composed_context:second
      ~system_observations_in_developer:[ A.Active_goals new_text ] second_prepared.messages
  in
  check string "a separately delivered Goal has no User copy" owner separate.prompt;
  check bool "a separately delivered Goal is not recorded as held in User" true
    (Option.is_none (goal_action separate));
  List.iter (fun marker -> check bool "held non-Goal world state is not rebroadcast" false
    (contains delivery.prompt marker)) ["TASK";"GATE";"LANE";"BASE_INSTRUCTIONS";first_text];
  let repeated = resume second second_prepared delivery.held_context in
  check string "the updated revision is subsequently held" owner repeated.prompt;
  check bool "the prior User delivery explains the omission" true
    (goal_action repeated = Some Runtime_prompt_delivery.Held);
  let absent, absent_prepared = prepare None in
  let added = resume second second_prepared
      (Host.start_held_context ~turn_observation:None ~composed_context:absent absent_prepared.messages) in
  check string "a Goal introduced after Start reaches Resume too" delivery.prompt added.prompt
;;

(* One session: the wiki, the memory ledger and the Board posts stay the same
   from turn to turn while the fleet messages change. Only the changed section
   goes out, under the frame, and one line names the sections left out. *)
let test_a_resume_sends_only_the_changed_world_state_sections () =
  use_markdown_prompts ();
  let first = world_state_turn (world_state ~board_posts:"POSTS-ONE" ()) in
  let second = world_state_turn (world_state ~fleet:"FLEET-TWO" ~board_posts:"POSTS-ONE" ()) in
  let delivery = resume ~held:(start_holding first) second in
  check bool "only part of World State is in this prompt" true
    (List.assoc_opt Prompt_block_id.Dynamic_context delivery.block_actions = Some Runtime_prompt_delivery.Partial);
  let private_world =
    world_state () |> Layers.prepend_unattributed Connector_personal_memory "personal fixture"
    |> world_state_turn |> resume ~held:[]
  in
  check bool "a projection with omitted connector sections has no public World State decision" false
    (List.mem_assoc Prompt_block_id.Dynamic_context private_world.block_actions);
  check bool "unrelated blocks still have a decision" true
    (List.mem_assoc Prompt_block_id.Temporal_summary private_world.block_actions);
  check (list string) "the unchanged standing sections are left out"
    [ "workspace_memory"; "wiki"; "own_board_posts" ]
    (section_names delivery.unchanged_sections);
  check bool "the unchanged wiki is not sent again" false (contains delivery.prompt "WIKI-ONE");
  check bool "the unchanged memory ledger is not sent again" false
    (contains delivery.prompt "MEMORY-LEDGER");
  check bool "the unchanged Board posts are not sent again" false
    (contains delivery.prompt "POSTS-ONE");
  check bool "the changed fleet messages are sent" true (contains delivery.prompt "FLEET-TWO");
  check bool "the frame heads the sections that are sent" true
    (contains delivery.prompt "WORLD-FRAME");
  let notice =
    Host.unchanged_sections_notice delivery.unchanged_sections |> Result.get_ok
  in
  check bool "the prompt carries the line naming the left-out sections" true
    (contains delivery.prompt notice);
  let wiki_changed =
    world_state_turn (world_state ~wiki:"WIKI-TWO" ~fleet:"FLEET-TWO" ~board_posts:"POSTS-ONE" ())
  in
  let after = resume ~held:delivery.held_context wiki_changed in
  check (list string) "a changed wiki is no longer named as unchanged"
    [ "workspace_memory"; "own_board_posts"; "fleet_messages" ]
    (section_names after.unchanged_sections);
  check bool "the changed wiki is sent" true (contains after.prompt "WIKI-TWO");
  let same = resume ~held:after.held_context wiki_changed in
  check string "a World State the session holds whole sends the goal alone" "GOAL" same.prompt;
  check (list string) "nothing is named when nothing is sent" []
    (section_names same.unchanged_sections)
;;

(* The line naming the sections a partial World State left out goes out as
   its own System message. *)
let test_a_partial_world_state_sends_its_notice_as_a_system_message () =
  use_markdown_prompts ();
  let first = world_state_turn (world_state ()) in
  let second = world_state_turn (world_state ~fleet:"FLEET-TWO" ()) in
  let delivery = resume ~held:(start_holding first) second in
  let notice = Host.unchanged_sections_notice delivery.unchanged_sections |> Result.get_ok in
  check bool "the host notice remains in the encoded prompt" true
    (contains delivery.prompt ("SYSTEM:\n" ^ Host.encode_history_message (carrier_message notice)))
;;

(* What arrived for this turn is sent again even when its bytes repeat: the
   same words from someone are a new message, not a copy the session holds. *)
let test_an_inbox_section_is_sent_on_every_resume () =
  use_markdown_prompts ();
  let turn = world_state_turn (world_state ~board_activity:"BOARD-EVENT" ()) in
  let delivery = resume ~held:(start_holding turn) turn in
  check bool "the repeated board activity event is sent" true
    (contains delivery.prompt "BOARD-EVENT");
  check (list string) "every standing section is left out"
    [ "workspace_memory"; "wiki"; "fleet_messages" ]
    (section_names delivery.unchanged_sections)
;;

(* RFC §3.4 / §4.2: Pending_mentions and Fleet_messages use row-level framing
   (Head_and_rows) and Sent_when_changed so a resumed session omits unchanged
   mentions/broadcasts and receives only newly arrived rows. *)
let test_pending_mentions_and_fleet_messages_resume_by_row () =
  use_markdown_prompts ();
  let make_world ~mentions ~fleet =
    Layers.assemble_prepared ~content_of:(function
      | Layers.Workspace_memory ->
        Some (Layers.prepare_content "## Shared workspace memory ledger\nMEMORY-LEDGER\n\n")
      | Layers.Pending_mentions ->
        Some
          (Layers.prepare_rows
             ~head:(Printf.sprintf "### Pending Messages (%d)\n" (List.length mentions))
             ~rows:(List.map (fun m -> Printf.sprintf "- mention %s\n" m) mentions)
             ~tail:"\n")
      | Layers.Fleet_messages ->
        Some
          (Layers.prepare_rows
             ~head:(Printf.sprintf "### Fleet Messages (%d)\n" (List.length fleet))
             ~rows:(List.map (fun f -> Printf.sprintf "- fleet %s\n" f) fleet)
             ~tail:"\n")
      | _ -> None)
    |> Layers.prepend_unattributed World_frame "## Current World State\nWORLD-FRAME\n\n"
  in
  let first =
    world_state_turn
      (make_world ~mentions:[ "m1"; "m2" ] ~fleet:[ "f1"; "f2"; "f3" ])
  in
  let held = start_holding first in
  (* Identical mentions & fleet broadcasts are fully held and omitted on resume. *)
  let same = resume ~held first in
  check string "unchanged mentions and fleet send the goal alone" "GOAL" same.prompt;
  (* Appending a new mention and advancing the fleet window sends only the new rows. *)
  let second =
    world_state_turn
      (make_world ~mentions:[ "m1"; "m2"; "m3" ] ~fleet:[ "f2"; "f3"; "f4" ])
  in
  let delivery = resume ~held second in
  check bool "new mention row m3 is sent" true (contains delivery.prompt "- mention m3");
  check bool "held mention rows m1/m2 are omitted" false
    (contains delivery.prompt "- mention m1" || contains delivery.prompt "- mention m2");
  check bool "new fleet row f4 is sent" true (contains delivery.prompt "- fleet f4");
  check bool "held fleet rows f2/f3 are omitted" false
    (contains delivery.prompt "- fleet f2" || contains delivery.prompt "- fleet f3");
  check (list string) "both sections are reported as partly held"
    [ "pending_mentions"; "fleet_messages" ]
    (section_names delivery.partly_held_sections);
  check (list string) "unchanged workspace_memory is omitted"
    [ "workspace_memory" ]
    (section_names delivery.unchanged_sections)
;;

(* An answered mention's row stays in what the session holds. A later mention
   with the same speaker and text is a new message whose row names its own
   message id, so the resume sends it instead of reporting the section
   unchanged. The rows come from the shipped template. *)
let test_a_repeated_mention_is_sent_on_resume () =
  use_markdown_prompts ();
  let mention_row message_id =
    match
      Prompt_registry.render_prompt_template
        Prompt_names.keeper_world_pending_messages_mention_row
        [ "message_id", message_id; "speaker", "operator"; "content", "status?" ]
    with
    | Ok row -> row ^ "\n"
    | Error detail -> fail detail
  in
  let turn_with message_id =
    let world =
      Layers.assemble_prepared ~content_of:(function
        | Layers.Pending_mentions ->
          Some
            (Layers.prepare_rows
               ~head:"### Pending Messages (1)\n"
               ~rows:[ mention_row message_id ]
               ~tail:"\n")
        | _ -> None)
      |> Layers.prepend_unattributed World_frame "## Current World State\nWORLD-FRAME\n\n"
    in
    world_state_turn world
  in
  let held = start_holding (turn_with "msg-1") in
  let delivery = resume ~held (turn_with "msg-2") in
  check bool "the new mention is sent" true (contains delivery.prompt "[message msg-2]");
  check bool "the mention section is not reported unchanged" false
    (List.mem "pending_mentions" (section_names delivery.unchanged_sections))
;;

(* A session that holds nothing -- a new session, a reset, a compaction --
   gets every section. A whole World State sent without its partition, and a
   section that left and came back, also make the session's earlier section
   copies stale, so those go out again too. *)
let test_every_world_state_section_goes_out_when_the_session_may_not_hold_it () =
  use_markdown_prompts ();
  let with_posts = world_state_turn (world_state ~board_posts:"POSTS-ONE" ()) in
  let fresh = resume ~held:[] with_posts in
  check (list string) "a session holding nothing is sent every section" []
    (section_names fresh.unchanged_sections);
  List.iter
    (fun body -> check bool (body ^ " is sent to a session holding nothing") true
        (contains fresh.prompt body))
    [ "WORLD-FRAME"; "MEMORY-LEDGER"; "WIKI-ONE"; "POSTS-ONE"; "FLEET-ONE" ];
  let without_posts = world_state_turn (world_state ()) in
  let gone = resume ~held:fresh.held_context without_posts in
  let back = resume ~held:gone.held_context with_posts in
  check bool "a section that came back is sent again" true (contains back.prompt "POSTS-ONE");
  check (list string) "a returning section is not named as unchanged"
    [ "workspace_memory"; "wiki"; "fleet_messages" ]
    (section_names back.unchanged_sections);
  let whole = resume ~held:back.held_context (world_state_turn ~partition_known:false (world_state ())) in
  check bool "the whole World State replaces the held sections" true
    (List.for_all
       (fun (held : Keeper_official_client_session_store.held_context) ->
          match held.context with
          | Keeper_official_client_session_store.(Context_section _ | Context_section_row _) -> false
          | Keeper_official_client_session_store.(
              Context_block _ | Context_memory_row _ | Context_carrier | Librarian_working_state
              | Historical_task_reference | Tool_result_receipts | Codex_system_prompt) -> true)
       whole.held_context);
  let after_whole = resume ~held:whole.held_context (world_state_turn (world_state ())) in
  check (list string) "after a whole World State every section is sent again" []
    (section_names after_whole.unchanged_sections);
  check bool "the wiki is sent again after a whole World State" true
    (contains after_whole.prompt "WIKI-ONE")
;;

(* Recent actions: one row per recorded turn under a head that counts them, as
   [Keeper_unified_prompt] renders it. The window moves one turn at a time. *)
let action_row turn = Printf.sprintf "- [turn %d] Execute -> ok\n" turn

let world_state_with_actions ?(head_note = "") ?(row = action_row) turns =
  let rows = List.map row turns in
  Layers.assemble_prepared ~content_of:(function
    | Layers.Workspace_memory ->
      Some (Layers.prepare_content "## Shared workspace memory ledger\nMEMORY-LEDGER\n\n")
    | Layers.Own_recent_actions ->
      Some
        (Layers.prepare_rows
           ~head:(Printf.sprintf "### Your Recent Actions (%d turns)\n%s" (List.length rows) head_note)
           ~rows ~tail:"\n")
    | Layers.Fleet_messages -> Some (Layers.prepare_content "### Fleet Messages (1)\nFLEET-ONE\n\n")
    | _ -> None)
  |> Layers.prepend_unattributed World_frame "## Current World State\nWORLD-FRAME\n\n"
;;

let sends delivery turn = contains delivery.Host.prompt (Printf.sprintf "[turn %d]" turn)

let held_row_count (delivery : Host.resume_delivery) =
  List.length
    (List.filter
       (fun (held : Keeper_official_client_session_store.held_context) ->
          match held.context with
          | Keeper_official_client_session_store.Context_section_row _ -> true
          | Keeper_official_client_session_store.(
              Context_block _ | Context_section _ | Context_memory_row _ | Context_carrier
              | Librarian_working_state | Historical_task_reference | Tool_result_receipts
              | Codex_system_prompt) -> false)
       delivery.held_context)
;;

(* #45131: the window of recent actions changes on every turn, so compared as
   one text it went out whole on every resume and piled up in the session.
   Compared row by row, a resume sends the head, the rows the session lacks
   and the tail, and one line says the earlier rows still hold. *)
let test_a_resume_sends_only_the_recent_action_rows_the_session_lacks () =
  use_markdown_prompts ();
  let first = world_state_turn (world_state_with_actions [ 1; 2; 3 ]) in
  let second = world_state_turn (world_state_with_actions [ 2; 3; 4 ]) in
  let delivery = resume ~held:(start_holding first) second in
  check bool "the new row is sent" true (sends delivery 4);
  List.iter
    (fun turn ->
       check bool (Printf.sprintf "held row %d is not sent again" turn) false (sends delivery turn))
    [ 2; 3 ];
  check bool "the head goes out with the new row" true
    (contains delivery.prompt "### Your Recent Actions (3 turns)");
  check (list string) "recent actions is named as sent in part" [ "own_recent_actions" ]
    (section_names delivery.partly_held_sections);
  check (list string) "the unchanged standing sections are left out"
    [ "workspace_memory"; "fleet_messages" ]
    (section_names delivery.unchanged_sections);
  let notice = Host.held_rows_notice delivery.partly_held_sections |> Result.get_ok in
  check bool "the prompt carries the line naming the section sent in part" true
    (contains delivery.prompt notice);
  let same = resume ~held:delivery.held_context second in
  check string "a session holding the head and every row is sent the goal alone" "GOAL"
    same.prompt;
  (* Turn 5 ran outside this session, so the session lacks two rows. *)
  let later = resume ~held:delivery.held_context (world_state_turn (world_state_with_actions [ 4; 5; 6 ])) in
  check bool "every row the session lacks is sent" true (sends later 5 && sends later 6);
  check bool "the row the session holds is not sent" false (sends later 4);
  check int "the session names only the rows of the current window" 3 (held_row_count later)
;;

(* A head that changed while the rows did not -- a new rejected-call digest --
   goes out alone with its tail. *)
let test_a_changed_head_goes_out_without_the_rows_the_session_holds () =
  use_markdown_prompts ();
  let first = world_state_turn (world_state_with_actions [ 1; 2 ]) in
  let noted = world_state_turn (world_state_with_actions ~head_note:"REJECTED-DIGEST\n" [ 1; 2 ]) in
  let delivery = resume ~held:(start_holding first) noted in
  check bool "the changed head is sent" true (contains delivery.prompt "REJECTED-DIGEST");
  check bool "no held row is sent" false (sends delivery 1 || sends delivery 2);
  check (list string) "recent actions is named as sent in part" [ "own_recent_actions" ]
    (section_names delivery.partly_held_sections)
;;

(* A session that holds none of the rows -- a new session, a compaction, or a
   copy held as one text before rows were named -- gets the section whole. *)
let test_recent_actions_go_out_whole_when_the_session_holds_no_row () =
  use_markdown_prompts ();
  let turn = world_state_with_actions [ 1; 2; 3 ] in
  let fresh = resume ~held:[] (world_state_turn turn) in
  check bool "every row is sent to a session holding nothing" true
    (List.for_all (sends fresh) [ 1; 2; 3 ]);
  check (list string) "nothing is named as sent in part" []
    (section_names fresh.partly_held_sections);
  let as_one_text =
    [ { Keeper_official_client_session_store.context =
          Keeper_official_client_session_store.Context_section
            (Layers.Layer Layers.Own_recent_actions)
      ; sha256 = Agent_core_sha256.hex (Layers.text turn)
      } ]
  in
  let old_copy = resume ~held:as_one_text (world_state_turn (world_state_with_actions [ 2; 3; 4 ])) in
  check bool "a copy held as one text names no row, so every row is sent" true
    (List.for_all (sends old_copy) [ 2; 3; 4 ])
;;

(* A session that holds only the recent-action rows and head sends every other
   section whole, so no section is named as left out. *)
let test_a_rows_only_omission_names_no_section () =
  use_markdown_prompts ();
  let first = world_state_turn (world_state_with_actions [ 1; 2; 3 ]) in
  let only_recent_actions =
    List.filter
      (fun (held : Keeper_official_client_session_store.held_context) ->
         match held.context with
         | Keeper_official_client_session_store.Context_section_row _ -> true
         | Keeper_official_client_session_store.Context_section section ->
           section = Layers.Layer Layers.Own_recent_actions
         | Keeper_official_client_session_store.(
             Context_block _ | Context_memory_row _ | Context_carrier | Librarian_working_state
             | Historical_task_reference | Tool_result_receipts | Codex_system_prompt) -> false)
      (start_holding first)
  in
  let delivery =
    resume ~held:only_recent_actions (world_state_turn (world_state_with_actions [ 2; 3; 4 ]))
  in
  check (list string) "no section is left out whole" [] (section_names delivery.unchanged_sections)
;;

(* A turn's row is written again when the keeper selects another task: the
   row's task relation is relative to this turn's task. A session that holds
   the old version of that row must not be told its copy still holds, so the
   section goes out whole even though an unchanged row is still held. *)
let test_a_row_written_again_in_place_sends_the_section_whole () =
  use_markdown_prompts ();
  let other_task turn =
    if turn = 1 then action_row turn
    else Printf.sprintf "- [turn %d] Execute -> ok OTHER-TASK\n" turn
  in
  let first = world_state_turn (world_state_with_actions [ 1; 2; 3 ]) in
  let reselected = world_state_turn (world_state_with_actions ~row:other_task [ 1; 2; 3; 4 ]) in
  let delivery = resume ~held:(start_holding first) reselected in
  check (list string) "nothing is named as sent in part" []
    (section_names delivery.partly_held_sections);
  check bool "every row goes out, the unchanged one included" true
    (List.for_all (sends delivery) [ 1; 2; 3; 4 ]);
  check bool "the rewritten rows go out in their new form" true
    (contains delivery.prompt "[turn 2] Execute -> ok OTHER-TASK")
;;

(* Rows that repeat one text cannot be named apart, so the section is compared
   as one text and goes out whole. *)
let test_repeated_rows_are_compared_as_one_text () =
  use_markdown_prompts ();
  let first = world_state_turn (world_state_with_actions [ 1; 1; 2 ]) in
  let second = world_state_turn (world_state_with_actions [ 1; 1; 2; 3 ]) in
  let delivery = resume ~held:(start_holding first) second in
  check (list string) "nothing is named as sent in part" []
    (section_names delivery.partly_held_sections);
  check bool "every row goes out" true (List.for_all (sends delivery) [ 1; 2; 3 ]);
  check int "no row is held by name" 0 (held_row_count delivery)
;;

(* The window moves one turn per resume for several resumes in a row; each
   resume sends that turn's row alone. *)
let test_partial_resumes_in_a_row_send_one_row_each () =
  use_markdown_prompts ();
  let windows = [ [ 2; 3; 4 ]; [ 3; 4; 5 ]; [ 4; 5; 6 ] ] in
  let _ =
    List.fold_left
      (fun held window ->
         let newest = List.nth window 2 in
         let delivery = resume ~held (world_state_turn (world_state_with_actions window)) in
         check bool (Printf.sprintf "row %d is sent" newest) true (sends delivery newest);
         check bool (Printf.sprintf "the rows before %d are not sent again" newest) false
           (List.exists (sends delivery) (List.filter (fun turn -> turn <> newest) window));
         check int "the session names the rows of the current window" 3
           (held_row_count delivery);
         delivery.held_context)
      (start_holding (world_state_turn (world_state_with_actions [ 1; 2; 3 ])))
      windows
  in
  ()
;;

(* The memory block as its renderer divides it: a head that names the revision,
   one row per listed fact, and the text under them. *)
let fact_row id = Printf.sprintf "\n- [fact memory_id=%s] claim" id

let memory_turn ?prefix ?(divided = true) ?(row = fact_row) ~revision listed =
  let block =
    { Keeper_context_assembly.memory_head = Printf.sprintf "MEMORY-REVISION-%d" revision
    ; memory_rows = List.map (fun id -> id, row id) listed
    ; memory_tail = "\n\nMEMORY-GUIDE"
    }
  in
  let text =
    block.memory_head ^ String.concat "" (List.map snd block.memory_rows) ^ block.memory_tail
  in
  let assembly =
    Keeper_context_assembly.assemble ~dynamic_context_partition:None
      ~existing_extra_system_context:prefix
      ~blocks:
        [ Prompt_block_id.Memory_os_recall, text; Prompt_block_id.Temporal_summary, "CLOCK" ]
    |> Keeper_context_assembly.with_memory_block (if divided then Some block else None)
  in
  carrier_message (Option.get assembly.extra_system_context), assembly
;;

let lists (delivery : Host.resume_delivery) id =
  contains delivery.prompt (Printf.sprintf "memory_id=%s]" id)
;;

let names (delivery : Host.resume_delivery) id = contains delivery.prompt id

let still_current_line ids =
  match
    Prompt_registry.render_prompt_template
      Prompt_names.keeper_context_memory_os_recall_still_current
      [ "memory_id_prefix", ""; "memory_ids", String.concat " " ids ]
  with
  | Ok line -> line
  | Error detail -> fail detail
;;

(* The head of the memory block names the snapshot's revision, so compared as
   one text the block went out whole after every Librarian commit and the
   session kept every copy. *)
let test_a_resume_sends_only_the_facts_the_session_lacks () =
  use_markdown_prompts ();
  let second = memory_turn ~revision:2 [ "fact-d"; "fact-a" ] in
  let delivery =
    resume ~held:(start_holding (memory_turn ~revision:1 [ "fact-a"; "fact-b"; "fact-c" ])) second
  in
  check bool "the new fact is sent" true (lists delivery "fact-d");
  check bool "the head and the text under the rows go with it" true
    (contains delivery.prompt "MEMORY-REVISION-2" && contains delivery.prompt "MEMORY-GUIDE");
  check bool "the row of a held fact is not sent again" false (lists delivery "fact-a");
  check bool "one line names the held fact as still current" true
    (contains delivery.prompt (still_current_line [ "fact-a" ]));
  check bool "a fact the block does not list is not named" false
    (names delivery "fact-b" || names delivery "fact-c");
  check string "the same memory sends the goal alone" "GOAL"
    (resume ~held:delivery.held_context second).prompt;
  let returned = resume ~held:delivery.held_context (memory_turn ~revision:3 [ "fact-a"; "fact-b" ]) in
  check bool "a fact that is listed again is sent again" true (lists returned "fact-b");
  check string "an id is named by the first digits of its digest" "sha256:aaaaaaaaaaaa"
    (Keeper_memory_os_types.short_memory_id ("sha256:" ^ String.make 64 'a'))
;;

let test_held_memory_prefixes_preserve_identity () =
  use_markdown_prompts ();
  let module Types = Keeper_memory_os_types in
  let make digits = Types.ordinary_memory_id_of_digest digits in
  let a = make (String.make 64 'a') and b = make (String.make 64 'b') in
  let other_a = make (String.make 12 'a' ^ String.make 52 'c') in
  let added = make (String.make 64 'd') in
  let ids = [ b; a ] in
  let prefix, values = Types.held_memory_id_prefixes ~known:(added :: ids) ids in
  let matches value =
    List.filter (String.starts_with ~prefix:(prefix ^ value)) (added :: ids)
  in
  check (list (list string)) "each compact name selects its original in delivery order"
    [ [ b ]; [ a ] ] (List.map matches values);
  let held = start_holding (memory_turn ~revision:1 ids) in
  let second = memory_turn ~revision:2 (added :: ids) in
  let delivery = resume ~held second in
  check bool "only the new fact needs its full row" true
    (lists delivery added && not (List.exists (lists delivery) ids)
     && contains delivery.prompt (String.concat " " values));
  check bool "the resumed recall sends only some of its rows" true
    (List.assoc_opt Prompt_block_id.Memory_os_recall delivery.block_actions = Some Runtime_prompt_delivery.Partial);
  check bool "holding a short name does not replace the full row identity" true
    (delivery.held_context = start_holding second);
  let after_retirement = resume
      ~held:(start_holding (memory_turn ~revision:1 [ a; other_a ]))
      (memory_turn ~revision:2 [ a ]) in
  check bool "a retired row with the same prefix cannot be mistaken for the held one" true
    (not (lists after_retirement a) && names after_retirement (String.make 64 'a')
     && not (names after_retirement (String.make 52 'c')));
  let after_addition = resume ~held (memory_turn ~revision:3 [ a; other_a ]) in
  check bool "a new row sharing an old prefix arrives intact beside an unambiguous reference" true
    (lists after_addition other_a && not (lists after_addition a)
     && names after_addition (String.make 64 'a'));
  let key = Prompt_names.keeper_context_memory_os_recall_still_current in
  let override template =
    match Prompt_registry.set_override key template with
    | Ok () -> resume ~held second
    | Error detail -> fail detail
  in
  Fun.protect ~finally:(fun () -> Prompt_registry.clear_prompt_override key) (fun () ->
    let legacy = override "Still present {{memory_ids}}" in
    check bool "the old template receives independently usable prefixes" true
      (List.for_all (fun id -> names legacy (Types.short_memory_id id)) ids
       && lists legacy added && not (List.exists (lists legacy) ids));
    let missing = override "The session holds earlier facts" in
    check bool "the fallback that sends the whole recall reports it whole" true
      (List.assoc_opt Prompt_block_id.Memory_os_recall missing.block_actions = Some Runtime_prompt_delivery.Whole);
    check bool "without the names every row is sent again" true
      (List.for_all (lists missing) (added :: ids)))
;;

(* A new session, a compacted one, and one whose copy was sent as one text hold
   no fact by name, so each gets the block whole and no fact is only named. *)
let test_memory_goes_out_whole_when_the_session_holds_no_fact () =
  use_markdown_prompts ();
  let ids = [ "fact-a"; "fact-b" ] in
  let whole delivery = List.for_all (lists delivery) ids in
  let undivided = memory_turn ~divided:false ~revision:1 ids in
  List.iter
    (fun (label, held) ->
       check bool (label ^ ": every fact is sent") true
         (whole (resume ~held (memory_turn ~revision:2 ids))))
    [ "nothing held", []; "held as one text", start_holding undivided ];
  check bool "a block without its division goes out whole" true
    (whole
       (resume ~held:(start_holding (memory_turn ~revision:1 ids))
          (memory_turn ~divided:false ~revision:2 ids)))
;;

(* A row can go back to words the session was sent before. A block that went out
   as one text in between brought newer words, so the older copy is not what the
   session last read and the row goes out again. *)
let test_a_memory_block_sent_as_one_text_replaces_the_held_facts () =
  use_markdown_prompts ();
  let row version id = Printf.sprintf "\n- [fact memory_id=%s] claim v%d" id version in
  let first = memory_turn ~row:(row 0) ~revision:1 [ "fact-a" ] in
  List.iter
    (fun (label, between) ->
       let { Host.held_context = held; _ } = resume ~held:(start_holding first) between in
       check bool (label ^ ": the row is sent again") true
         (lists (resume ~held (memory_turn ~row:(row 0) ~revision:3 [ "fact-a" ])) "fact-a"))
    [ "one text", memory_turn ~divided:false ~row:(row 1) ~revision:2 [ "fact-a" ]
    ; "whole carrier", memory_turn ~prefix:"PREFIX" ~row:(row 1) ~revision:2 [ "fact-a" ]
    ]
;;

(* Over a run of random commits, every listed fact is either sent as it now
   reads or named, a named one is one the session received in those words, and
   no other fact is named. Facts leave and return, rows are rewritten, and now
   and then the lane forgets what the session holds while the session keeps it,
   as after a turn the owner stopped. *)
let test_a_resume_names_only_listed_facts_the_session_received () =
  use_markdown_prompts ();
  let random = Random.State.make [| 20261223 |] in
  let one_in n = Random.State.int random n = 0 in
  let pool = List.init 12 (Printf.sprintf "fact-%04d") in
  let shuffled ids =
    List.map (fun id -> Random.State.bits random, id) ids |> List.sort compare |> List.map snd
  in
  let rec run ~left revision ~stored ~versions ~held ~received =
    if revision > 300
    then left
    else (
      let stored =
        List.filter (fun id -> if List.mem id stored then not (one_in 6) else one_in 6) pool
      in
      let versions =
        List.map (fun (id, version) -> id, if one_in 10 then 1 - version else version) versions
      in
      let row id =
        Printf.sprintf "\n- [fact memory_id=%s] claim v%d" id (List.assoc id versions)
      in
      let listed = List.filteri (fun index _ -> index < 5) (shuffled stored) in
      let held = if one_in 10 then [] else held in
      let delivery =
        resume ~held (memory_turn ~divided:(not (one_in 15)) ~row ~revision listed)
      in
      let sent, left_out =
        List.partition (fun id -> contains delivery.prompt (String.trim (row id))) listed
      in
      check (list string) "a fact left out is named and was received as it now reads" []
        (List.filter
           (fun id -> not (names delivery id && List.assoc_opt id received = Some (row id)))
           left_out);
      check (list string) "no other fact is named" []
        (List.filter (fun id -> names delivery id && not (List.mem id listed)) pool);
      run ~left:(left + List.length left_out) (revision + 1) ~stored ~versions
        ~held:delivery.held_context
        ~received:(List.map (fun id -> id, row id) sent @ received))
  in
  let left =
    run ~left:0 1 ~stored:[] ~versions:(List.map (fun id -> id, 0) pool) ~held:[] ~received:[]
  in
  check bool "the run left rows out" true (left > 0)
;;

let suites =
  [ ( "carried context summaries"
    , [ test_case "issued prefix and held delivery" `Quick
            test_issued_prefix_delivery_preserves_held_semantics
      ; test_case "recall blocks resume by their resend classes" `Quick
            test_the_recall_blocks_resume_by_their_resend_classes
      ; test_case "the Skill list resumes only when it changes" `Quick
            test_the_skill_list_resumes_only_when_it_changes
      ; test_case "a status-only turn between two identical selections keeps the held body" `Quick
            test_a_status_only_turn_between_two_identical_selections_keeps_the_held_body
      ] )
  ; ( "World State sections on resume"
    , [ test_case "changed System Goal reaches a held session" `Quick
            test_a_changed_system_goal_reaches_a_held_official_session
      ; test_case "shared memory across direct and autonomous turns" `Quick
            test_shared_memory_across_direct_and_autonomous_turns
      ; test_case
            "a resume sends only the changed sections"
            `Quick
            test_a_resume_sends_only_the_changed_world_state_sections
      ; test_case
            "a partial World State sends its notice as a System message"
            `Quick
            test_a_partial_world_state_sends_its_notice_as_a_system_message
      ; test_case
            "an inbox section is sent on every resume"
            `Quick
            test_an_inbox_section_is_sent_on_every_resume
      ; test_case
            "pending mentions and fleet messages resume by row"
            `Quick
            test_pending_mentions_and_fleet_messages_resume_by_row
      ; test_case
            "a repeated mention is sent on resume"
            `Quick
            test_a_repeated_mention_is_sent_on_resume
      ; test_case
            "every section goes out when the session may not hold it"
            `Quick
            test_every_world_state_section_goes_out_when_the_session_may_not_hold_it
      ; test_case
            "a resume sends only the recent action rows the session lacks"
            `Quick
            test_a_resume_sends_only_the_recent_action_rows_the_session_lacks
      ; test_case
            "a changed head goes out without the rows the session holds"
            `Quick
            test_a_changed_head_goes_out_without_the_rows_the_session_holds
      ; test_case
            "recent actions go out whole when the session holds no row"
            `Quick
            test_recent_actions_go_out_whole_when_the_session_holds_no_row
      ; test_case
            "a rows-only omission names no section"
            `Quick
            test_a_rows_only_omission_names_no_section
      ; test_case
            "a row written again in place sends the section whole"
            `Quick
            test_a_row_written_again_in_place_sends_the_section_whole
      ; test_case
            "repeated rows are compared as one text"
            `Quick
            test_repeated_rows_are_compared_as_one_text
      ; test_case
            "partial resumes in a row send one row each"
            `Quick
            test_partial_resumes_in_a_row_send_one_row_each
      ] )
  ; ( "memory on resume"
    , [ test_case "a resume sends only the facts the session lacks" `Quick
            test_a_resume_sends_only_the_facts_the_session_lacks
      ; test_case "held memory prefixes preserve identity through additions, withdrawals and overrides"
          `Quick test_held_memory_prefixes_preserve_identity
      ; test_case "memory goes out whole when the session holds no fact" `Quick
            test_memory_goes_out_whole_when_the_session_holds_no_fact
      ; test_case "a memory block sent as one text replaces the held facts" `Quick
            test_a_memory_block_sent_as_one_text_replaces_the_held_facts
      ; test_case "a resume names only listed facts the session received" `Quick
            test_a_resume_names_only_listed_facts_the_session_received
      ] )
  ]
