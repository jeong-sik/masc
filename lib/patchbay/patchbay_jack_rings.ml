module FC = Patchbay_first_class
module S = Patchbay_signal

type installed_addon = {
  run_id : string;
  installation_id : string;
  outputs : string list;
  acts : bool;
}

type source =
  | Observer
  | Stall_notice
  | Utility_output
  | Addon_output of string
  | Addon_action of string
  | Addon_any

let source ({ owner; port } : FC.out_jack) =
  match port with
  | FC.Out_stalled -> Stall_notice
  | FC.Out_utility_fire | FC.Out_switch_branch _ -> Utility_output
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
  | FC.Out_turn_closed | FC.Out_task_submitted | FC.Out_task_created
  | FC.Out_task_claimed | FC.Out_task_started | FC.Out_task_done
  | FC.Out_task_cancelled | FC.Out_verdict_approved | FC.Out_verdict_rejected
  | FC.Out_artifact_published | FC.Out_group_all_idle
  | FC.Out_goal_phase_changed | FC.Out_goal_executing | FC.Out_goal_verifying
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

type place =
  | Outside_patch
  | In_patch of {
      utilities : (FC.slug * S.utility_spec) list;
      cables : S.cable list;
    }

(* A gate decided by its constants alone. Every other condition reads the
   world when a signal arrives, so it may open and may stay shut. *)
let rec always_opens = function
  | S.Gate_const open_ -> open_
  | S.Gate_not inner -> never_opens inner
  | S.Gate_all conditions -> List.for_all always_opens conditions
  | S.Gate_goal_phase_is _ | S.Gate_group_has_idle _ | S.Gate_approval_clear ->
      false

and never_opens = function
  | S.Gate_const open_ -> not open_
  | S.Gate_not inner -> always_opens inner
  | S.Gate_all conditions -> List.exists never_opens conditions
  | S.Gate_goal_phase_is _ | S.Gate_group_has_idle _ | S.Gate_approval_clear ->
      false

let may_open = function
  | None -> true
  | Some condition -> not (never_opens condition)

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

let same_jack (a : FC.out_jack) (b : FC.out_jack) =
  FC.equal_module_addr a.owner b.owner && FC.equal_out_port a.port b.port

(* What the patch's own cables have been shown to reach: utility outputs
   and add-on action completions. Outside a patch no utility is declared and
   no cable is known, so an add-on's action completes whenever it acts. *)
type reached =
  | Any_action
  | Reached of FC.out_jack list

let rings ~installed ~kinds ~reached (jack : FC.out_jack) =
  let was_reached () =
    match reached with
    | Any_action -> false
    | Reached jacks -> List.exists (same_jack jack) jacks
  in
  Result.is_ok (FC.validate_out_jack ~utilities:kinds jack)
  &&
  match source jack with
  | Observer -> Patchbay_producer.produces jack
  | Stall_notice -> true
  | Utility_output -> was_reached ()
  | Addon_output output_id ->
      declares ~installed jack (fun addon ->
          List.exists (String.equal output_id) addon.outputs)
  | Addon_action _ ->
      declares ~installed jack (fun addon -> addon.acts)
      && (match reached with Any_action -> true | Reached _ -> was_reached ())
  | Addon_any ->
      let acted_on () =
        match reached with
        | Any_action -> true
        | Reached jacks ->
            List.exists
              (fun (reached_jack : FC.out_jack) ->
                FC.equal_module_addr reached_jack.owner jack.owner)
              jacks
      in
      declares ~installed jack (fun addon ->
          (not (List.is_empty addon.outputs)) || (addon.acts && acted_on ()))

(* The least set of jacks the patch's cables reach. It starts empty and
   grows until a round adds nothing, so utilities that only feed one another
   stay silent: a loop rings only when a cable from outside it does. *)
let reached_in_patch ~installed ~kinds ~utilities ~cables =
  let round jacks =
    let rings_now = rings ~installed ~kinds ~reached:(Reached jacks) in
    let carries (cable : S.cable) =
      may_open cable.gate && rings_now cable.from_jack
    in
    let fed target port =
      List.exists
        (fun (cable : S.cable) ->
          FC.equal_module_addr cable.to_jack.target target
          && FC.equal_in_port cable.to_jack.port port
          && carries cable)
        cables
    in
    let utility_outputs =
      List.concat_map
        (fun (utility_id, (spec : S.utility_spec)) ->
          let owner = FC.Mod_utility utility_id in
          let out port = { FC.owner; port } in
          match spec with
          | `Gate condition ->
              if fed owner FC.In_utility_trigger && may_open (Some condition)
              then [ out FC.Out_utility_fire ]
              else []
          | `Switch branches ->
              if fed owner FC.In_utility_trigger then
                List.map
                  (fun (branch, (_ : S.cable_filter)) ->
                    out (FC.Out_switch_branch branch))
                  branches
              else []
          | `Join slots ->
              if
                (not (List.is_empty slots))
                && List.for_all
                     (fun slot -> fed owner (FC.In_utility_slot slot))
                     slots
              then [ out FC.Out_utility_fire ]
              else [])
        utilities
    in
    let completions =
      List.filter_map
        (fun (cable : S.cable) ->
          match cable.to_jack.port with
          | FC.In_addon_act action_id ->
              if carries cable then
                Some
                  {
                    FC.owner = cable.to_jack.target;
                    port = FC.Out_addon_action_completed action_id;
                  }
              else None
          | FC.In_keeper_inbox | FC.In_group_dispatch_one
          | FC.In_group_route_owner | FC.In_group_broadcast
          | FC.In_group_quorum _ | FC.In_fusion_deliberate
          | FC.In_addon_refresh | FC.In_utility_slot _ | FC.In_utility_trigger ->
              None)
        cables
    in
    utility_outputs @ completions
  in
  let rec grow jacks =
    let next = round jacks in
    if List.for_all (fun jack -> List.exists (same_jack jack) jacks) next then
      jacks
    else grow next
  in
  grow []

let can_ring ~installed place =
  match place with
  | Outside_patch -> rings ~installed ~kinds:[] ~reached:Any_action
  | In_patch { utilities; cables } ->
      let kinds =
        List.map
          (fun (utility_id, spec) -> (utility_id, S.utility_kind_of_spec spec))
          utilities
      in
      let reached = reached_in_patch ~installed ~kinds ~utilities ~cables in
      rings ~installed ~kinds ~reached:(Reached reached)
