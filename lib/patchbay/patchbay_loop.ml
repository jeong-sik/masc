module FC = Patchbay_first_class
module Laws = Patchbay_loop_laws

type receiver =
  | Turn of string
  | Action of {
      run_id : string;
      installation_id : string;
      action_id : string;
    }
  | Refresh of { run_id : string; installation_id : string }
  | Deliberation of { patch_id : string; preset : FC.slug }
  | Walk of { patch_id : string; walk_id : FC.slug }

type turn_end =
  | Keeper_turn_closed of string
  | Group_fell_idle of FC.slug

let keeper_of_addr = function
  | FC.Mod_keeper name -> Some name
  | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
  | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _
  | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ->
      None

let group_of_addr = function
  | FC.Mod_group group -> Some group
  | FC.Mod_keeper _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
  | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _
  | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ->
      None

let turn_end (envelope : Patchbay_signal.trigger_envelope) =
  match envelope.fact with
  | Patchbay_signal.Turn_closed ->
      Option.map
        (fun name -> Keeper_turn_closed name)
        (keeper_of_addr envelope.source)
  | Patchbay_signal.Group_all_idle ->
      Option.map
        (fun group -> Group_fell_idle group)
        (group_of_addr envelope.source)
  | Patchbay_signal.Tool_called _
  | Patchbay_signal.Tool_succeeded _ | Patchbay_signal.Tool_failed _
  | Patchbay_signal.Approval _ | Patchbay_signal.Task_submitted
  | Patchbay_signal.Task_created | Patchbay_signal.Task_transitioned _
  | Patchbay_signal.Goal_phase_changed _
  | Patchbay_signal.Goal_measured | Patchbay_signal.Goal_criterion_reviewed
  | Patchbay_signal.Verification_verdict _
  | Patchbay_signal.Addon_output_committed _
  | Patchbay_signal.Addon_exact_requested _
  | Patchbay_signal.Addon_action_completed _
  | Patchbay_signal.Schedule_tick _
  | Patchbay_signal.Board_post_published
  | Patchbay_signal.Board_comment_published
  | Patchbay_signal.Board_upvoted | Patchbay_signal.Panel_settled
  | Patchbay_signal.Panel_degraded | Patchbay_signal.Walk_ended _
  | Patchbay_signal.Check_ended _ | Patchbay_signal.Connector_message _
  | Patchbay_signal.Connector_answer _ | Patchbay_signal.Owner_mentioned _
  | Patchbay_signal.Tool_input _ ->
      None

let compare_local patch_a id_a patch_b id_b =
  match String.compare patch_a patch_b with
  | 0 -> FC.compare_slug id_a id_b
  | order -> order

let compare_receiver a b =
  match (a, b) with
  | Turn x, Turn y -> String.compare x y
  | Action x, Action y -> (
      match String.compare x.run_id y.run_id with
      | 0 -> (
          match String.compare x.installation_id y.installation_id with
          | 0 -> String.compare x.action_id y.action_id
          | order -> order)
      | order -> order)
  | Refresh x, Refresh y -> (
      match String.compare x.run_id y.run_id with
      | 0 -> String.compare x.installation_id y.installation_id
      | order -> order)
  | Deliberation x, Deliberation y -> compare_local x.patch_id x.preset y.patch_id y.preset
  | Walk x, Walk y -> compare_local x.patch_id x.walk_id y.patch_id y.walk_id
  | (Turn _ | Action _ | Refresh _ | Deliberation _), Walk _ -> -1
  | Walk _, (Turn _ | Action _ | Refresh _ | Deliberation _) -> 1
  | Turn _, (Action _ | Refresh _ | Deliberation _) -> -1
  | Action _, Turn _ -> 1
  | Action _, (Refresh _ | Deliberation _) -> -1
  | Refresh _, (Turn _ | Action _) -> 1
  | Refresh _, Deliberation _ -> -1
  | Deliberation _, (Turn _ | Action _ | Refresh _) -> 1

module Receivers = Map.Make (struct
  type t = receiver

  let compare = compare_receiver
end)

module Owners = Map.Make (struct
  type t = FC.module_addr

  let compare = FC.compare_module_addr
end)

(* --- A cable as the laws read it --- *)

let owner_kind : FC.module_addr -> Laws.owner_kind = function
  | FC.Mod_keeper (_ : string) -> Laws.OK_Keeper
  | FC.Mod_group (_ : FC.slug) -> Laws.OK_Group
  | FC.Mod_addon { run_id = _; installation_id = _ } -> Laws.OK_Addon
  | FC.Mod_panel (_ : FC.slug) -> Laws.OK_Panel
  | FC.Mod_walk _ -> Laws.OK_Walk
  | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier | FC.Mod_board _
  | FC.Mod_schedule _ | FC.Mod_tool _ | FC.Mod_utility _ ->
      Laws.OK_Other

(* The port, and the action whose completion it names. *)
let read_out_port : FC.out_port -> Laws.out_kind * string option = function
  | FC.Out_all -> (Laws.OP_All, None)
  | FC.Out_turn_closed -> (Laws.OP_Turn_closed, None)
  | FC.Out_group_all_idle -> (Laws.OP_All_idle, None)
  | FC.Out_addon_action_completed action_id ->
      (Laws.OP_Action_completed, Some action_id)
  (* The host asks for an exact output after any work of the add-on, so the
     request is heard as the end of that work, as an announced output is. *)
  | FC.Out_addon_output (_ : string) | FC.Out_addon_exact (_ : string) ->
      (Laws.OP_Addon_output, None)
  | FC.Out_panel_settled -> (Laws.OP_Panel_settled, None)
  | FC.Out_panel_degraded -> (Laws.OP_Panel_degraded, None)
  | FC.Out_approval_requested | FC.Out_approval_approved
  | FC.Out_approval_rejected | FC.Out_task_submitted | FC.Out_task_created
  | FC.Out_task_claimed | FC.Out_task_started | FC.Out_task_done
  | FC.Out_task_cancelled | FC.Out_verdict_approved | FC.Out_verdict_rejected
  | FC.Out_verdict_stopped
  | FC.Out_goal_phase_changed | FC.Out_goal_executing | FC.Out_goal_verifying
  | FC.Out_goal_awaiting_confirmation | FC.Out_goal_completed
  | FC.Out_goal_blocked | FC.Out_goal_paused | FC.Out_goal_dropped
  | FC.Out_goal_measured | FC.Out_goal_criterion_reviewed | FC.Out_board_post_published
  | FC.Out_board_comment_published | FC.Out_board_upvoted
  | FC.Out_schedule_tick
  | FC.Out_tool_called | FC.Out_tool_succeeded | FC.Out_tool_failed
  | FC.Out_utility_fire | FC.Out_switch_branch (_ : string)
  (* A check runs because a Keeper asked for it during a turn, and not because
     a cable delivered something. *)
  | FC.Out_check_passed | FC.Out_check_failed | FC.Out_check_stopped
  | FC.Out_check_invalid
  (* A person writes it, and no delivery of a cable does. *)
  | FC.Out_connector_message | FC.Out_owner_mention
  (* The host follows its cable for each answer and each tool call.
     The engine emits nothing on it. *)
  | FC.Out_connector_answer _ | FC.Out_tool_input _ ->
      (Laws.OP_Other, None)
  | FC.Out_walk_answered | FC.Out_walk_blocked | FC.Out_walk_failed ->
      (Laws.OP_Walk_end, None)

(* An add-on's event carries one pointer to a record of its own, an
   [addon_output] or an [exact_request], a panel's end one
   [panel_run] pointer and a walk's answer one [walk_result] pointer
   ([Patchbay_producer]); a turn's end and a group falling idle carry none. *)
let filter_kind : Patchbay_signal.cable_filter -> Laws.filter_kind = function
  | Patchbay_signal.Filter_any -> Laws.FL_None
  | Patchbay_signal.Filter_has_ref (FC.Addon_output_ref | FC.Exact_request_ref) ->
      Laws.FL_Addon_output_ref
  | Patchbay_signal.Filter_has_ref FC.Panel_run_ref -> Laws.FL_Panel_run_ref
  | Patchbay_signal.Filter_has_ref FC.Walk_result_ref -> Laws.FL_Walk_result_ref
  | Patchbay_signal.Filter_has_ref
      ( FC.Task_ref | FC.Goal_ref | FC.Verification_ref | FC.Board_post_ref
      | FC.Schedule_occurrence_ref | FC.Check_ref )
  | Patchbay_signal.Filter_writers _ | Patchbay_signal.Filter_slack_mentions _ | Patchbay_signal.Filter_channels _
  | Patchbay_signal.Filter_effects _ | Patchbay_signal.Filter_verdict _ | Patchbay_signal.Filter_tool_name _
  | Patchbay_signal.Filter_goal_id _ | Patchbay_signal.Filter_group_goals _ ->
      Laws.FL_Other

(* A [steer] row opens a turn as a [now] row does. That it is also shown to
   a turn that runs does not change what it starts. *)
let wake_kind : FC.wake_mode -> Laws.wake_kind = function
  | FC.Wake_steer | FC.Wake_now -> Laws.WK_Now
  | FC.Wake_at_tick -> Laws.WK_At_tick
  | FC.Wake_carry -> Laws.WK_Carry

(* What a delivery of [cable] starts. A quorum hands the event to members of
   the group as the other group jacks do. *)
let started_by (cable : Patchbay_signal.cable) =
  let wake = wake_kind cable.wake in
  match cable.to_jack.port with
  | FC.In_keeper_inbox -> Laws.starts Laws.IP_Keeper_inbox wake
  | FC.In_group_dispatch_one | FC.In_group_route_owner | FC.In_group_broadcast
  | FC.In_group_quorum (_ : int) ->
      Laws.starts Laws.IP_Group wake
  | FC.In_addon_act (_ : string) -> Laws.starts Laws.IP_Addon_act wake
  | FC.In_addon_refresh -> Laws.starts Laws.IP_Addon_refresh wake
  | FC.In_panel_deliberate -> Laws.starts Laws.IP_Panel_deliberate wake
  (* A Gate or a Switch starts no work: it passes the event on ([ways_in]). *)
  | FC.In_utility_trigger -> Laws.S_Nothing
  (* The reply goes to the guest and opens no turn of the Keeper. *)
  | FC.In_connector_reply -> Laws.S_Nothing
  (* The call that runs belongs to the turn that made it. *)
  | FC.In_tool_run -> Laws.S_Nothing
  (* The host opens the connector turn from the chat queue; no delivery reaches
     this jack, and only a person's message is plugged into it. *)
  | FC.In_connector_turn -> Laws.S_Nothing
  | FC.In_walk_run -> Laws.starts Laws.IP_Walk_run wake

(* The work a delivery of [cable] can start. A group's jack reaches each of
   its members the cable takes: [dispatch_one] and [route_owner] can hand the
   event to any of them. *)
let started_work ~members ~patch_id (cable : Patchbay_signal.cable) started =
  match (started, cable.to_jack.target) with
  | Laws.S_Nothing, (_ : FC.module_addr) -> []
  | Laws.S_Turn, FC.Mod_keeper name -> [ Turn name ]
  | Laws.S_Turn, FC.Mod_group group ->
      members group
      |> List.filter (Patchbay_signal.takes_member cable)
      |> List.map (fun name -> Turn name)
  | Laws.S_Action, FC.Mod_addon { run_id; installation_id } -> (
      match cable.to_jack.port with
      | FC.In_addon_act action_id ->
          [ Action { run_id; installation_id; action_id } ]
      | FC.In_keeper_inbox | FC.In_group_dispatch_one
      | FC.In_group_route_owner | FC.In_group_broadcast
      | FC.In_group_quorum (_ : int) | FC.In_addon_refresh
      | FC.In_panel_deliberate | FC.In_utility_trigger | FC.In_walk_run
      | FC.In_connector_turn | FC.In_connector_reply | FC.In_tool_run ->
          [])
  | Laws.S_Refresh, FC.Mod_addon { run_id; installation_id } ->
      [ Refresh { run_id; installation_id } ]
  | Laws.S_Deliberation, FC.Mod_panel preset -> [ Deliberation { patch_id; preset } ]
  | Laws.S_Walk, FC.Mod_walk walk_id -> [ Walk { patch_id; walk_id } ]
  (* A port of another kind of module: [validate_in_jack] refuses the cable. *)
  | ( Laws.S_Turn,
      ( FC.Mod_addon _ | FC.Mod_panel _ | FC.Mod_goal _ | FC.Mod_tasks
      | FC.Mod_verifier | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_tool _
      | FC.Mod_utility _ | FC.Mod_walk _ ) )
  | ( (Laws.S_Action | Laws.S_Refresh),
      ( FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_panel _ | FC.Mod_goal _
      | FC.Mod_tasks | FC.Mod_verifier | FC.Mod_board _ | FC.Mod_schedule _
      | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ) )
  | ( Laws.S_Deliberation,
      ( FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_addon _ | FC.Mod_goal _
      | FC.Mod_tasks | FC.Mod_verifier | FC.Mod_board _ | FC.Mod_schedule _
      | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ) )
  | ( Laws.S_Walk,
      ( FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_addon _ | FC.Mod_goal _
      | FC.Mod_tasks | FC.Mod_verifier | FC.Mod_board _ | FC.Mod_schedule _
      | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_panel _ ) ) ->
      []

(* --- The deliveries of a set of patches --- *)

type patch = {
  patch_id : string;
  utilities : (FC.slug * Patchbay_signal.utility_spec) list;
  cables : Patchbay_signal.cable list;
}

(* The way an event takes to a delivery: the cable that hears it, and the
   cable that makes the delivery. They differ when a Gate or a Switch stands
   between them. The utility passes the same event on, so every filter on
   the way reads it. *)
type way_in = {
  hearing : Patchbay_signal.cable;
  filters : Patchbay_signal.cable_filter list;
  delivering : Patchbay_signal.cable;
}

let may_open (cable : Patchbay_signal.cable) =
  match cable.gate with
  | None -> true
  | Some condition -> not (Patchbay_signal.gate_never_opens condition)

(* A condition counts as open unless its constants shut it: a Goal's phase or
   a cleared approval is no Keeper choosing the step. A panel seat passes
   nothing on. A utility is passed once on a way, as the engine passes it. *)
let ways_in (patch : patch) =
  let leaving utility port =
    List.filter
      (fun (cable : Patchbay_signal.cable) ->
        FC.equal_module_addr cable.from_jack.owner (FC.Mod_utility utility)
        && FC.equal_out_port cable.from_jack.port port
        && may_open cable)
      patch.cables
  in
  let rec onward ~hearing ~filters ~passed (cable : Patchbay_signal.cable) =
    let filters = cable.filter :: filters in
    match cable.to_jack.target with
    | FC.Mod_utility utility -> (
        if List.exists (FC.equal_slug utility) passed then []
        else
          let passed = utility :: passed in
          let pass ~filters port =
            List.concat_map
              (onward ~hearing ~filters ~passed)
              (leaving utility port)
          in
          match
            List.find_opt
              (fun ((id : FC.slug), (_ : Patchbay_signal.utility_spec)) ->
                FC.equal_slug id utility)
              patch.utilities
          with
          | Some ((_ : FC.slug), `Gate condition) ->
              if Patchbay_signal.gate_never_opens condition then []
              else pass ~filters FC.Out_utility_fire
          | Some ((_ : FC.slug), `Switch branches) ->
              List.concat_map
                (fun (branch, when_) ->
                  pass ~filters:(when_ :: filters)
                    (FC.Out_switch_branch branch))
                branches
          | Some ((_ : FC.slug), `Panel_seat (_ : Patchbay_panel.t))
          | None ->
              [])
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
    | FC.Mod_verifier | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _
    | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_walk _ ->
        [ { hearing; filters; delivering = cable } ]
  in
  List.concat_map
    (fun (cable : Patchbay_signal.cable) ->
      match cable.from_jack.owner with
      (* What leaves a utility is on the way of the cable that entered it. *)
      | FC.Mod_utility (_ : FC.slug) -> []
      | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
      | FC.Mod_verifier | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _
      | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_walk _ ->
          if may_open cable then
            onward ~hearing:cable ~filters:[] ~passed:[] cable
          else [])
    patch.cables

let walks_asked patch ~asks =
  List.filter_map
    (fun way ->
      let source = way.hearing.from_jack in
      match FC.exact_output_of_port source.port with
      | Some output_id when asks source.owner ~output_id -> (
          match way.delivering.to_jack.target with
          | FC.Mod_walk walk_id -> Some walk_id
          | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
          | FC.Mod_verifier | FC.Mod_panel _ | FC.Mod_board _
          | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _
          | FC.Mod_utility _ ->
              None)
      | Some _ | None -> None)
    (ways_in patch)

(* What the way hears, and the action whose completion its first cable
   names. One filter that never reads the event shuts the way. *)
let heard_on (way : way_in) =
  let owner = owner_kind way.hearing.from_jack.owner in
  let out_kind, completes = read_out_port way.hearing.from_jack.port in
  let heard =
    List.fold_left
      (fun heard filter ->
        match Laws.hears owner out_kind (filter_kind filter) with
        | Laws.H_Nothing -> Laws.H_Nothing
        | Laws.H_Turn_end | Laws.H_All_idle | Laws.H_Turn_end_and_all_idle
        | Laws.H_Action_end | Laws.H_Addon_work_end | Laws.H_Panel_end
        | Laws.H_Walk_end ->
            heard)
      (Laws.hears owner out_kind (filter_kind way.hearing.filter))
      way.filters
  in
  (heard, completes)

(* [w_source] is where the event is heard and [w_cable] the cable that makes
   the delivery. *)
type wired = {
  w_patch_id : string;
  w_source : FC.module_addr;
  w_cable : Patchbay_signal.cable;
  w_heard : Laws.heard;
  w_completes : string option;
  w_started : Laws.started;
  w_work : receiver list;
  w_can_wake : (string -> bool) option;
}

(* One delivery: the cable that makes it and the work it starts, by number. *)
type edge = {
  e_patch_id : string;
  e_cable_id : string;
  e_target : int;
}

(* Every piece of work a cable can start has a number. [out] is the
   deliveries that follow the end of each, [targets] the work those start,
   each once. [reached] keeps what {!Laws.reached_from} answered. *)
type t = {
  members : FC.slug -> string list;
  ids : int Receivers.t;
  receivers : receiver array;
  out : edge list array;
  targets : int list array;
  all : int list;
  reached : int list option array;
}

let build ~members patches =
  let wired =
    List.concat_map
      (fun ((patch : patch), can_wake) ->
        List.map
          (fun (way : way_in) ->
            let w_heard, w_completes = heard_on way in
            let w_started = started_by way.delivering in
            {
              w_patch_id = patch.patch_id;
              w_source = way.hearing.from_jack.owner;
              w_cable = way.delivering;
              w_heard;
              w_completes;
              w_started;
              w_work = started_work ~members ~patch_id:patch.patch_id way.delivering w_started;
              w_can_wake = can_wake;
            })
          (ways_in patch))
      patches
  in
  let ids, count =
    List.fold_left
      (fun numbered w ->
        List.fold_left
          (fun (ids, next) work ->
            if Receivers.mem work ids then (ids, next)
            else (Receivers.add work next ids, next + 1))
          numbered w.w_work)
      (Receivers.empty, 0) wired
  in
  let by_owner =
    List.fold_right
      (fun w acc ->
        match w.w_heard with
        | Laws.H_Nothing -> acc
        | Laws.H_Turn_end | Laws.H_All_idle | Laws.H_Turn_end_and_all_idle
        | Laws.H_Action_end | Laws.H_Addon_work_end | Laws.H_Panel_end
        | Laws.H_Walk_end ->
            Owners.update w.w_source
              (fun heard -> Some (w :: Option.value heard ~default:[]))
              acc)
      wired Owners.empty
  in
  let heard_at owner =
    Option.value (Owners.find_opt owner by_owner) ~default:[]
  in
  (* The index holds the slug alone. An output in a different patch can
     have the same address without hearing this end. *)
  let heard_in patch_id owner =
    heard_at owner
    |> Patch_walk_laws.Fanout.on_patch String.equal (fun w -> w.w_patch_id) patch_id
  in
  (* The groups a cable leaves, with their members: a turn's end is heard at
     the Keeper's address and at its groups'. *)
  let groups =
    Owners.fold
      (fun owner (_ : wired list) acc ->
        match group_of_addr owner with
        | Some group -> (group, members group) :: acc
        | None -> acc)
      by_owner []
  in
  let after work =
    let follow kind ~same_action ~is_actor cables =
      List.concat_map
        (fun w ->
          let admit = function
            | Turn name -> Option.fold ~none:true ~some:(fun f -> f name) w.w_can_wake
            | Action _ | Refresh _ | Deliberation _ | Walk _ -> true
          in
          let continues next =
            Laws.continues kind w.w_heard (same_action w) w.w_started
              w.w_cable.exclude_actor (is_actor next)
          in
          let enough targets =
            match w.w_can_wake, w.w_cable.to_jack.port with
            | Some _, FC.In_group_quorum required -> List.length targets >= required
            | None, FC.In_group_quorum _
            | _, (FC.In_keeper_inbox | FC.In_group_broadcast | FC.In_group_dispatch_one
                 | FC.In_group_route_owner | FC.In_addon_act _ | FC.In_addon_refresh
                 | FC.In_panel_deliberate | FC.In_utility_trigger
                 | FC.In_walk_run | FC.In_connector_turn | FC.In_connector_reply
                 | FC.In_tool_run) -> true
          in
          Laws.Recipients.targets admit continues enough w.w_work
          |> List.map (fun next -> w, next))
        cables
    in
    (* Module events have no Keeper actor to exclude. *)
    let nobody (_ : receiver) = false in
    match work with
    | Turn name ->
        let at_groups =
          List.concat_map
            (fun (group, names) ->
              if List.exists (String.equal name) names then
                heard_at (FC.Mod_group group)
              else [])
            groups
        in
        follow Laws.W_Turn
          ~same_action:(fun (_ : wired) -> false)
          ~is_actor:(function
            | Turn next -> String.equal next name
            | Action _ | Refresh _ | Deliberation _ | Walk _ -> false)
          (heard_at (FC.Mod_keeper name) @ at_groups)
    | Action { run_id; installation_id; action_id } ->
        follow Laws.W_Action
          ~same_action:(fun w ->
            match w.w_completes with
            | Some named -> String.equal named action_id
            | None -> false)
          ~is_actor:nobody
          (heard_at (FC.Mod_addon { run_id; installation_id }))
    | Refresh { run_id; installation_id } ->
        follow Laws.W_Refresh
          ~same_action:(fun (_ : wired) -> false)
          ~is_actor:nobody
          (heard_at (FC.Mod_addon { run_id; installation_id }))
    | Deliberation { patch_id; preset } ->
        follow Laws.W_Deliberation
          ~same_action:(fun (_ : wired) -> false)
          ~is_actor:nobody
          (heard_in patch_id (FC.Mod_panel preset))
    | Walk { patch_id; walk_id } ->
        follow Laws.W_Walk ~same_action:(fun _ -> false) ~is_actor:nobody
          (heard_in patch_id (FC.Mod_walk walk_id))
  in
  let receivers =
    Receivers.bindings ids
    |> List.sort (fun ((_ : receiver), a) ((_ : receiver), b) ->
           Int.compare a b)
    |> List.map fst |> Array.of_list
  in
  let out =
    Array.map
      (fun work ->
        List.filter_map
          (fun (w, next) ->
            Option.map
              (fun e_target ->
                {
                  e_patch_id = w.w_patch_id;
                  e_cable_id = w.w_cable.id;
                  e_target;
                })
              (Receivers.find_opt next ids))
          (after work))
      receivers
  in
  let targets =
    Array.map
      (fun edges ->
        List.sort_uniq Int.compare (List.map (fun e -> e.e_target) edges))
      out
  in
  {
    members;
    ids;
    receivers;
    out;
    targets;
    all = List.init count Fun.id;
    reached = Array.make count None;
  }

let read ~members patches =
  build ~members (List.map (fun patch -> patch, None) patches)

let read_for_routing ~members patches =
  build ~members (List.map (fun (patch, allowed) -> patch, Some allowed) patches)

(* The work [start] leads to, [start] among it. [t.all] holds every number
   and [t.targets] names only numbers, which is what
   [Laws.reached_from]'s completeness asks. *)
let reached t start =
  match t.reached.(start) with
  | Some work -> work
  | None ->
      let work =
        Laws.reached_from Int.equal (fun node -> t.targets.(node)) t.all start
      in
      t.reached.(start) <- Some work;
      work

let leads_back t ended ~patch_id ~cable_id receiver =
  match Receivers.find_opt receiver t.ids with
  | None -> false
  | Some target ->
      let ended_turns =
        match ended with
        | Keeper_turn_closed name -> [ name ]
        | Group_fell_idle group -> t.members group
      in
      List.exists
        (fun name ->
          match Receivers.find_opt (Turn name) t.ids with
          | None -> false
          | Some turn ->
              let edge =
                List.exists
                  (fun e ->
                    Int.equal e.e_target target
                    && String.equal e.e_patch_id patch_id
                    && String.equal e.e_cable_id cable_id)
                  t.out.(turn)
              in
              Laws.hold Int.equal edge turn (fun () -> reached t target))
        ended_turns

type step = {
  patch_id : string;
  cable_id : string;
  receiver : receiver;
}

(* The deliveries that lead from [start] to [goal], the fewest there are;
   none when [start] is [goal]. Whether [goal] is reached at all is
   [reached]'s to say: this only names the way for the error. *)
let way t ~start ~goal =
  let count = Array.length t.out in
  let seen = Array.make count false in
  let came_by : (int * edge) option array = Array.make count None in
  let queue = Queue.create () in
  seen.(start) <- true;
  Queue.push start queue;
  let rec search () =
    match Queue.take_opt queue with
    | None -> ()
    | Some node ->
        if not (Int.equal node goal) then (
          List.iter
            (fun e ->
              if not seen.(e.e_target) then (
                seen.(e.e_target) <- true;
                came_by.(e.e_target) <- Some (node, e);
                Queue.push e.e_target queue))
            t.out.(node);
          search ())
  in
  search ();
  let rec back node acc =
    if Int.equal node start then acc
    else
      match came_by.(node) with
      | None -> acc
      | Some (before, e) -> back before (e :: acc)
  in
  back goal []

let loop_through t ~patch_id =
  let closing =
    Seq.find_map
      (fun (from, edges) ->
        List.find_map
          (fun e ->
            if
              String.equal e.e_patch_id patch_id
              && List.exists (Int.equal from) (reached t e.e_target)
            then Some (from, e)
            else None)
          edges)
      (Array.to_seqi t.out)
  in
  Option.map
    (fun (from, e) ->
      List.map
        (fun e ->
          {
            patch_id = e.e_patch_id;
            cable_id = e.e_cable_id;
            receiver = t.receivers.(e.e_target);
          })
        (e :: way t ~start:e.e_target ~goal:from))
    closing

let receiver_to_string = function
  | Turn name -> Printf.sprintf "a turn of keeper '%s'" name
  | Action { run_id; installation_id; action_id } ->
      Printf.sprintf "action '%s' of %s" action_id
        (FC.module_addr_to_string (FC.Mod_addon { run_id; installation_id }))
  | Refresh { run_id; installation_id } ->
      "a new reading of "
      ^ FC.module_addr_to_string (FC.Mod_addon { run_id; installation_id })
  | Deliberation { patch_id; preset } ->
      Printf.sprintf "panel '%s' in patch '%s'" (FC.slug_to_string preset) patch_id
  | Walk { patch_id; walk_id } ->
      Printf.sprintf "walk '%s' in patch '%s'" (FC.slug_to_string walk_id) patch_id

let loop_to_string steps =
  Printf.sprintf
    "self-running loop: %s. Each step follows the end of the one before, the \
     first follows the last, and no Keeper chooses any of them. Taking one \
     of these cables out ends the loop. A cable into a Keeper or a group \
     with wake = \"carry\" is saved, and the round then moves one step at \
     each periodic check of its receiver, which opens a turn for the row."
    (String.concat ", then "
       (List.map
          (fun { patch_id; cable_id; receiver } ->
            Printf.sprintf "cable '%s' of patch '%s' starts %s" cable_id
              patch_id
              (receiver_to_string receiver))
          steps))
