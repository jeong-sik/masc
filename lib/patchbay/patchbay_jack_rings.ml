module FC = Patchbay_first_class

type installed_addon = {
  run_id : string;
  installation_id : string;
  outputs : string list;
  actions : string list;
}

type source =
  | Observer
  | Engine
  | Addon_output of string
  | Addon_action of string
  | Addon_any

let source ({ owner; port } : FC.out_jack) =
  match port with
  | FC.Out_stalled | FC.Out_utility_fire | FC.Out_switch_branch _ -> Engine
  | FC.Out_addon_output output_id -> Addon_output output_id
  | FC.Out_addon_action_completed action_id -> Addon_action action_id
  | FC.Out_all -> (
      match owner with
      | FC.Mod_addon _ -> Addon_any
      | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
      | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _
      | FC.Mod_connector _ | FC.Mod_tool _ | FC.Mod_artifacts | FC.Mod_candle
      | FC.Mod_utility _ ->
          Observer)
  | FC.Out_turn_closed | FC.Out_task_submitted | FC.Out_task_claimed
  | FC.Out_task_started | FC.Out_task_done | FC.Out_task_cancelled
  | FC.Out_verdict_approved | FC.Out_verdict_rejected
  | FC.Out_artifact_published | FC.Out_group_all_idle
  | FC.Out_goal_phase_changed | FC.Out_goal_verifying
  | FC.Out_goal_awaiting_confirmation | FC.Out_goal_completed
  | FC.Out_goal_blocked | FC.Out_goal_paused | FC.Out_goal_dropped
  | FC.Out_goal_criterion_reviewed | FC.Out_fusion_settled
  | FC.Out_fusion_degraded | FC.Out_board_post_published
  | FC.Out_board_comment_published | FC.Out_board_upvoted
  | FC.Out_schedule_tick | FC.Out_schedule_completed | FC.Out_schedule_failed
  | FC.Out_connector_message_received | FC.Out_connector_mention_received
  | FC.Out_tool_called | FC.Out_tool_succeeded | FC.Out_tool_failed
  | FC.Out_candle_payout_recorded ->
      Observer

(* The add-on [owner] names, when the server runs it. *)
let installed_named ~installed (owner : FC.module_addr) =
  match owner with
  | FC.Mod_addon { run_id; installation_id } ->
      List.find_opt
        (fun (addon : installed_addon) ->
          String.equal addon.run_id run_id
          && String.equal addon.installation_id installation_id)
        installed
  | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
  | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _
  | FC.Mod_connector _ | FC.Mod_tool _ | FC.Mod_artifacts | FC.Mod_candle
  | FC.Mod_utility _ ->
      None

let declares ~installed (jack : FC.out_jack) wanted =
  Patchbay_producer.produces jack
  &&
  match installed_named ~installed jack.owner with
  | None -> false
  | Some addon -> wanted addon

let can_ring ~installed ?utilities (jack : FC.out_jack) =
  Result.is_ok (FC.validate_out_jack ?utilities jack)
  &&
  match source jack with
  | Observer -> Patchbay_producer.produces jack
  | Engine -> true
  | Addon_output output_id ->
      declares ~installed jack (fun addon ->
          List.exists (String.equal output_id) addon.outputs)
  | Addon_action action_id ->
      declares ~installed jack (fun addon ->
          List.exists (String.equal action_id) addon.actions)
  | Addon_any ->
      declares ~installed jack (fun addon ->
          not (List.is_empty addon.outputs && List.is_empty addon.actions))
