module L = Outside_text_laws
module Layers = Keeper_context_layers

(* A row that keeps no record of who wrote it. *)
let rows = L.entry_writers (L.Carried_row None)

let section_writers : Layers.source -> Outside_text_writer.identity list = function
  (* Ids, counts, routes, presence, schedule summaries: the host's facts. *)
  | Layers.Layer
      ( Layers.Direct_input_source | Goals_awaiting_proof | Approval_authority
      | Connected_surfaces | Namespace_state | Workspace_memory | Wiki | Shared_storage
      | Lane_updates | Autonomous_trigger | Scheduled_automation )
  | Layers.Unattributed (Layers.World_frame | Direct_turn | Direct_host_notes) ->
    []
  (* This Keeper's own calls and work. What this conversation did holds only
     writers the record has, and both leave out the rows of an earlier one
     ({!Keeper_session_record.holds_row}). *)
  | Layers.Layer (Layers.Own_recent_actions | Recent_work) -> []
  (* The turn recorded each line's writer before it ran
     ({!Keeper_world_observation_message_scope.writers} and
     [pending_writers]). *)
  | Layers.Unattributed Layers.Direct_conversation | Layers.Layer Layers.Pending_mentions -> []
  (* Goal, Task, Board, broadcast and event rows, memory facts, and
     turn instructions the request carried. A Discord message that woke the
     Keeper, a quoted webhook and another Keeper's reply name their writers,
     and the turn recorded those before it ran
     ({!Keeper_unified_prompt.pending_event_writers}). No other row does, and a
     section is one text, so it adds an unknown writer whichever rows it holds.
     A section the renderer did not partition cannot be named. *)
  | Layers.Layer
      ( Layers.Active_goals | Goal_observations | Current_task | Completion_authority
      | Task_cancellations | Work_events | Own_board_posts
      | Board_activity | Fleet_messages )
  | Layers.Unattributed
      ( Layers.Direct_task | Direct_turn_instructions | Host_workspace_recall
      | Connector_personal_memory | Unprojected_input ) ->
    rows
;;

let block_writers : Prompt_block_id.t -> Outside_text_writer.identity list = function
  (* The installed instructions, the clock, recall's verdict line, the
     meter and the ids of the Goals awaiting proof. *)
  | Prompt_block_id.Keeper_instructions | Temporal_summary | Recalled_memory_status
  | Meter | Goals_awaiting_proof | Direct_input_source ->
    []
  (* The articles this block names are ones the System carries, named by
     {!system_writers} from the articles themselves: the block's frame
     renders even when it lists none. *)
  | Prompt_block_id.Constitution_amendments -> []
  (* Named by {!Keeper_skill_catalog_block.carried} from the list itself: the
     block also says that no Skill is listed. *)
  | Prompt_block_id.Available_skills -> []
  (* Goal rows, completion verdicts, memories, the Librarian's index, an
     operator note (its author is a name nobody verified) and queue rows that
     arrived during the turn. *)
  | Prompt_block_id.Active_goals | Completion_authority
  | Memory_os_recall | Librarian_working_context | Recalled_memory | Operator_note
  | Arrived_stimuli ->
    rows
  (* Named section by section by [of_assembly]. *)
  | Prompt_block_id.Dynamic_context -> rows
;;

(* An article names its author as a string nobody verified
   ({!World_constitution_types.t}), so each one is a row without a record.
   Bytes whose articles are not known may hold any. *)
let system_writers (system : Keeper_turn_system.t) =
  match system.carried_articles with
  | Keeper_turn_system.Articles [] -> []
  | Keeper_turn_system.Articles (_ :: _) | Keeper_turn_system.Not_known -> rows
;;

let has_text text = String.trim text <> ""

let dynamic_writers assembly =
  match Keeper_context_assembly.dynamic_context_sections assembly with
  | None -> rows
  | Some sections ->
    List.concat_map
      (fun (section : Layers.section) ->
         if has_text section.section_text then section_writers section.section_source else [])
      sections
;;

let of_assembly assembly =
  Keeper_context_assembly.logical_blocks assembly
  |> List.concat_map (fun (block, text) ->
    if not (has_text text)
    then []
    else
      match block with
      | Prompt_block_id.Dynamic_context -> dynamic_writers assembly
      | Prompt_block_id.Keeper_instructions | Active_goals | Direct_input_source
      | Completion_authority | Goals_awaiting_proof | Constitution_amendments | Available_skills
      | Temporal_summary | Memory_os_recall | Librarian_working_context
      | Recalled_memory | Recalled_memory_status | Operator_note | Arrived_stimuli | Meter ->
        block_writers block)
  |> fun writers ->
  let held acc writer = L.mem_identity Authz_types.User_id.equal String.equal acc writer in
  List.rev
    (List.fold_left (fun acc writer -> if held acc writer then acc else writer :: acc) [] writers)
;;
