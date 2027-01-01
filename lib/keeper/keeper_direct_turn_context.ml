type t =
  { direct_input_source : string option
  ; goal_context : string option
  ; goal_observations : string option
  ; goals_awaiting_proof : string option
  ; task_context : string option
  ; host_observations : string list
      (** The Lane references and the approval authority, after the memory and
          wiki layers the request renders. *)
  ; conversation : string option
  ; host_notes : string option  (** The telemetry feedback. *)
  ; turn_instructions : string option
  ; workspace_memory : Workspace_memory_ledger.observation
  ; wiki_contents : Keeper_wiki_contents.t
  ; shared_storage : ((string * Keeper_storage.access) list, Keeper_storage.error) result
  }

let nonempty fragments =
  List.filter (fun text -> String.trim text <> "") fragments

let prepare_common fragments =
  match nonempty fragments with
  | [] -> None
  | fragments -> Some (String.concat "\n\n" fragments)

let direct_turn_task_context
      ~(current_task : Keeper_world_observation_inputs.current_task_observation)
  : string
  =
  match Keeper_unified_prompt.format_current_task_observation current_task with
  | Some rendered -> rendered
  | None -> ""

let prepare ~direct_input_source ?group_goals ~active_goal_summaries ~current_task
    ~workspace_memory ~wiki_contents ?(shared_storage = Ok []) ~lane_updates ~approval_authority_text
    ~recent_direct_conversation_text ~telemetry_feedback_text
    ~turn_instructions_text () =
  let direct_input_source = Option.map
      (fun source -> Keeper_direct_input_source.render source ^ "\n\n") direct_input_source in
  let goal_context =
    Keeper_unified_prompt.format_active_goal_summaries ?group_goals active_goal_summaries
  in
  let goal_observations =
    Keeper_unified_prompt.format_goal_observation_summaries active_goal_summaries in
  let goals_awaiting_proof =
    Keeper_unified_prompt.format_goals_awaiting_proof_summaries active_goal_summaries in
  let task_context = prepare_common
      [direct_turn_task_context ~current_task] in
  let host_observations =
    nonempty (Option.to_list (Lane_addon_subscription.render lane_updates) @ [approval_authority_text]) in
  let conversation = prepare_common [recent_direct_conversation_text] in
  let host_notes = prepare_common [telemetry_feedback_text] in
  let turn_instructions = prepare_common [turn_instructions_text] in
  { direct_input_source; goal_context; goal_observations; goals_awaiting_proof; task_context
  ; host_observations; conversation; host_notes; turn_instructions
  ; workspace_memory; wiki_contents; shared_storage }

let project_partition prepared ~workspace_memory_access =
  let memory =
    Keeper_unified_prompt.format_workspace_memory_observation
      ?access:workspace_memory_access prepared.workspace_memory in
  let wiki =
    Keeper_unified_prompt.format_wiki_observation
      ?access:workspace_memory_access prepared.wiki_contents in
  (* The direct renderer prefixes each fragment with a separator. The
     autonomous renderer carries the memory notice and the wiki paragraph
     verbatim. Put the separator in the frame so both issue the same layer and
     digest. Each of the two ends with a blank line, so one frame in front of
     them is enough. A second one would leave two sections with one source, and
     then {!Keeper_context_assembly.dynamic_context_sections} names none. *)
  let piece fragments = String.concat "" (List.map (fun text -> "\n\n" ^ text) fragments) in
  let append source fragments rendered =
    match fragments with
    | [] -> rendered
    | _ :: _ -> Keeper_context_layers.append_unattributed rendered source (piece fragments)
  in
  let shared_storage =
    Keeper_unified_prompt.format_shared_storage_observation
      ?access:workspace_memory_access prepared.shared_storage in
  let observations = Keeper_context_layers.assemble ~content_of:(function
    | Active_goals -> prepared.goal_context
    | Direct_input_source -> prepared.direct_input_source
    | Goal_observations -> prepared.goal_observations
    | Goals_awaiting_proof -> prepared.goals_awaiting_proof
    | Shared_storage -> shared_storage
    | Current_task | Approval_authority | Connected_surfaces | Namespace_state
    | Workspace_memory | Wiki | Lane_updates | Autonomous_trigger
    | Scheduled_automation | Completion_authority | Task_cancellations | Work_events
    | Pending_mentions | Own_board_posts | Board_activity | Own_recent_actions | Recent_work
    | Fleet_messages -> None) in
  let with_task = append Direct_task (Option.to_list prepared.task_context) observations in
  let shared =
    List.filter_map
      (fun (layer, content) ->
         match content with
         | Some text when String.trim text <> "" -> Some (layer, text)
         | Some _ | None -> None)
      [ Keeper_context_layers.Workspace_memory, memory; Keeper_context_layers.Wiki, wiki ]
  in
  let with_wiki =
    match shared with
    | [] -> with_task
    | _ :: _ ->
      List.fold_left
        (fun rendered (layer, text) -> Keeper_context_layers.append_layer rendered layer text)
        (Keeper_context_layers.append_unattributed with_task World_frame "\n\n")
        shared
  in
  Keeper_context_layers.append_unattributed with_wiki Direct_turn
    (piece prepared.host_observations)
  |> append Direct_conversation (Option.to_list prepared.conversation)
  |> append Direct_host_notes (Option.to_list prepared.host_notes)
  |> append Direct_turn_instructions (Option.to_list prepared.turn_instructions)

let project prepared ~workspace_memory_access =
  project_partition prepared ~workspace_memory_access |> Keeper_context_layers.text
