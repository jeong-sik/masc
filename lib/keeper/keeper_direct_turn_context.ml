type t =
  { direct_input_source : string option
  ; goal_context : string option
  ; goal_observations : string option
  ; goals_awaiting_proof : string option
  ; task_context : string option
  ; remaining_context : string option
  ; carry : string option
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

let prepare ~direct_input_source ~active_goal_summaries ~current_task
    ~workspace_memory ~wiki_contents ?(shared_storage = Ok []) ~lane_updates ~approval_authority_text
    ~recent_direct_conversation_text ~worktree_text ~telemetry_feedback_text
    ~turn_instructions_text ~carry_text () =
  let direct_input_source = Option.map
      (fun source -> Keeper_direct_input_source.render source ^ "\n\n") direct_input_source in
  let goal_context = Keeper_unified_prompt.format_active_goal_summaries active_goal_summaries in
  let goal_observations =
    Keeper_unified_prompt.format_goal_observation_summaries active_goal_summaries in
  let goals_awaiting_proof =
    Keeper_unified_prompt.format_goals_awaiting_proof_summaries active_goal_summaries in
  let task_context = prepare_common
      [direct_turn_task_context ~current_task] in
  let remaining_context = prepare_common
      (Option.to_list (Lane_addon_subscription.render lane_updates)
       @ [approval_authority_text; recent_direct_conversation_text; worktree_text;
          telemetry_feedback_text; turn_instructions_text]) in
  { direct_input_source; goal_context; goal_observations; goals_awaiting_proof; task_context; remaining_context
  ; carry = prepare_common [carry_text]; workspace_memory; wiki_contents; shared_storage }

let project_partition prepared ~workspace_memory_access =
  let dynamic =
    Option.to_list (Keeper_unified_prompt.format_workspace_memory_observation
      ?access:workspace_memory_access prepared.workspace_memory)
    @ Option.to_list (Keeper_unified_prompt.format_wiki_observation
      ?access:workspace_memory_access prepared.wiki_contents)
    |> nonempty in
  (* Common fragments have already been filtered and coalesced. Do not scan
     their text again for each request; concatenation retains the original
     Goal / Task / memory / wiki / Lane-and-conversation order and exact separators. *)
  let remaining = String.concat "\n\n"
      (Option.to_list prepared.task_context @ dynamic @ Option.to_list prepared.remaining_context) in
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
    | Scheduled_automation | Completion_authority | Task_cancellations | Pending_mentions
    | Own_board_posts | Board_activity | Own_recent_actions | Recent_work
    | Fleet_messages -> None) in
  let direct_turn = Keeper_context_layers.append_unattributed observations Direct_turn
    (if remaining = "" then "" else "\n\n" ^ remaining) in
  (* The carry block follows the direct turn's text in a section of its own.
     A resumed session is sent it on every resume, while the direct turn's
     text goes out only when it changed ({!Keeper_context_layers.resend_on_resume}):
     two carry blocks can read the same and still name different receipts. *)
  match prepared.carry with
  | None -> direct_turn
  | Some carry -> Keeper_context_layers.append_unattributed direct_turn Patchbay_carry ("\n\n" ^ carry)

let project prepared ~workspace_memory_access =
  project_partition prepared ~workspace_memory_access |> Keeper_context_layers.text
