module FC = Patchbay_first_class
module S = Patchbay_signal

type action_ports = Package_actions | Webhook_actions of string list

type installed_addon = {
  run_id : string;
  installation_id : string;
  outputs : string list;
  walk_exact : string list;
  actions : action_ports;
}

type source =
  | Observer
  | Connector_path
  | Owner_mention
  | Tool_input
  | Utility_output
  | Addon_output of string
  | Addon_exact of string
  | Addon_action of string
  | Addon_any

let source ({ owner; port } : FC.out_jack) =
  match port with
  | FC.Out_connector_message | FC.Out_connector_answer _ -> Connector_path
  | FC.Out_owner_mention -> Owner_mention
  | FC.Out_tool_input _ -> Tool_input
  | FC.Out_utility_fire | FC.Out_switch_branch _ -> Utility_output
  | FC.Out_addon_output output_id -> Addon_output output_id
  | FC.Out_addon_exact output_id -> Addon_exact output_id
  | FC.Out_addon_action_completed action_id -> Addon_action action_id
  | FC.Out_all -> (
      match owner with
      | FC.Mod_addon _ -> Addon_any
      | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
      | FC.Mod_verifier | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_tool _
      | FC.Mod_utility _ | FC.Mod_walk _ ->
          Observer)
  | FC.Out_turn_closed | FC.Out_approval_requested
  | FC.Out_approval_approved | FC.Out_approval_rejected
  | FC.Out_task_submitted | FC.Out_task_created
  | FC.Out_task_claimed | FC.Out_task_started | FC.Out_task_done
  | FC.Out_task_cancelled | FC.Out_verdict_approved | FC.Out_verdict_rejected
  | FC.Out_verdict_stopped | FC.Out_group_all_idle
  | FC.Out_goal_phase_changed | FC.Out_goal_executing | FC.Out_goal_verifying
  | FC.Out_goal_awaiting_confirmation | FC.Out_goal_completed
  | FC.Out_goal_blocked | FC.Out_goal_paused | FC.Out_goal_dropped
  | FC.Out_goal_measured | FC.Out_goal_criterion_reviewed | FC.Out_panel_settled
  | FC.Out_panel_degraded | FC.Out_board_post_published
  | FC.Out_board_comment_published | FC.Out_board_upvoted | FC.Out_schedule_tick
  | FC.Out_tool_called | FC.Out_tool_succeeded | FC.Out_tool_failed
  | FC.Out_check_passed | FC.Out_check_failed | FC.Out_check_stopped
  | FC.Out_check_invalid
  | FC.Out_walk_answered | FC.Out_walk_blocked | FC.Out_walk_failed ->
      Observer

type place =
  | Outside_patch
  | In_patch of {
      patch : Patchbay_toml.patch_doc;
      others : Patchbay_toml.patch_doc list;
    }

(* A gate decided by its constants alone. Every other condition reads the
   world when a signal arrives, so it may open and may stay shut. *)
let may_open = function
  | None -> true
  | Some condition -> not (S.gate_never_opens condition)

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
  | FC.Mod_verifier | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_tool _
  | FC.Mod_utility _ | FC.Mod_walk _ ->
      None

let declares ~installed (jack : FC.out_jack) wanted =
  Patchbay_producer.produces jack
  &&
  match installed_named ~installed jack.owner with
  | None -> false
  | Some addon -> wanted addon

(* Which add-on actions a cable asks for, as add-on and action id. The
   engine delivers an [in.act] cable only from a patch with operator
   authority, and every patch it runs gets the completion. Whether the
   cable's start rings, or its gate is shut, is not asked: saying an action
   may complete when it never does costs the screen little. *)
type asks =
  | Any_act
  | Asked of (FC.module_addr * string) list

let acts_asked_by (patch : Patchbay_toml.patch_doc) =
  if not (Patchbay_toml.has_operator_authority patch) then []
  else
    List.filter_map
      (fun (cable : S.cable) ->
        match cable.to_jack.port with
        | FC.In_addon_act action_id -> Some (cable.to_jack.target, action_id)
        | FC.In_keeper_inbox | FC.In_group_dispatch_one
        | FC.In_group_route_owner | FC.In_group_broadcast
        | FC.In_group_quorum _ | FC.In_panel_deliberate | FC.In_addon_refresh
        | FC.In_utility_trigger | FC.In_walk_run | FC.In_connector_turn
        | FC.In_connector_reply | FC.In_tool_run ->
            None)
      patch.cables

(* The patch's own cables count even while it is off, so its answers say
   what could ring once it is on. Another patch counts when the engine runs
   it. A stored copy of the patch itself is left out. *)
let asks_around ~(patch : Patchbay_toml.patch_doc) ~others =
  acts_asked_by patch
  @ List.concat_map
      (fun (other : Patchbay_toml.patch_doc) ->
        if other.enabled && not (String.equal other.id patch.id) then
          acts_asked_by other
        else [])
      others

let asked asks owner wanted =
  match asks with
  | Any_act -> true
  | Asked pairs ->
      List.exists
        (fun (target, action_id) ->
          FC.equal_module_addr target owner && wanted action_id)
        pairs

(* A panel's named outputs and its [out.all] have the same scope. *)
let declared_here ~panels = function
  | FC.Mod_panel preset -> List.exists (FC.equal_slug preset) panels
  | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
  | FC.Mod_verifier | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_tool _
  | FC.Mod_addon _ | FC.Mod_utility _ | FC.Mod_walk _ -> true

let rings ~installed ~kinds ~walks ~panels ~asks ~fired (jack : FC.out_jack) =
  Result.is_ok (FC.validate_out_jack ~utilities:kinds ~walks jack)
  &&
  match source jack with
  | Observer -> declared_here ~panels jack.owner && Patchbay_producer.produces ~walks jack
  | Connector_path | Owner_mention | Tool_input -> true
  | Utility_output -> fired jack
  | Addon_output output_id ->
      declares ~installed jack (fun addon ->
          List.exists (String.equal output_id) addon.outputs)
  | Addon_exact output_id ->
      declares ~installed jack (fun addon ->
          List.exists (String.equal output_id) addon.walk_exact)
  | Addon_action action_id ->
      declares ~installed jack (fun addon -> match addon.actions with
          | Package_actions -> true
          | Webhook_actions ids -> List.mem action_id ids)
      && asked asks jack.owner (String.equal action_id)
  | Addon_any ->
      declares ~installed jack (fun addon ->
          (not (List.is_empty addon.outputs))
          || match addon.actions with
             | Package_actions -> asked asks jack.owner (fun (_ : string) -> true)
             | Webhook_actions ids -> List.exists (fun id -> asked asks jack.owner (String.equal id)) ids)

(* Whether [port] is one the utility rings on once it passes something on. *)
let passes_on (spec : S.utility_spec) (port : FC.out_port) =
  List.exists (FC.equal_out_port port) (S.utility_out_ports spec)

let utility_id_of (addr : FC.module_addr) =
  match addr with
  | FC.Mod_utility utility_id -> Some (FC.slug_to_string utility_id)
  | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
  | FC.Mod_verifier | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _
  | FC.Mod_walk _ ->
      None

(* The utilities of the patch that pass something on: the least answer,
   where a utility passes something on only once a cable that rings brings
   it what it waits for. The walk starts from the cables whose start rings
   without a utility, and a utility that starts passing things on sends its
   outgoing cables down the walk once. Each cable enters the walk at most
   once, so the walk is linear in the patch's utilities and cables.

   A saved patch closes no utility loop: [Patchbay_producer.validate_graph]
   refuses one, and the engine leaves out every patch whose cables close
   one. A draft may still hold a loop. The walk then answers [true] for a
   loop a ringing cable feeds; the engine would ring nothing in that
   patch. *)
let utilities_that_fire ~rings_alone ~utilities ~cables =
  let specs = Hashtbl.create (List.length utilities) in
  List.iter
    (fun (utility_id, spec) ->
      Hashtbl.replace specs (FC.slug_to_string utility_id) spec)
    utilities;
  let panel_inputs = Hashtbl.create (List.length utilities) in
  List.iter (fun (uid, (spec : S.utility_spec)) ->
    match spec with
    | `Panel_seat {Patchbay_panel.role=Input; preset} ->
        Hashtbl.add panel_inputs (FC.slug_to_string preset) (FC.slug_to_string uid)
    | `Panel_seat {Patchbay_panel.role=(Model _ | Collect _ | Compare _ | Output); _}
    | `Gate _ | `Switch _ -> ()) utilities;
  let outgoing = Hashtbl.create (List.length cables) in
  let walk = Queue.create () in
  List.iter
    (fun (cable : S.cable) ->
      match (source cable.from_jack, utility_id_of cable.from_jack.owner) with
      | Utility_output, Some utility_id -> Hashtbl.add outgoing utility_id cable
      | Utility_output, None -> ()
      | ( ( Observer | Connector_path | Owner_mention | Tool_input | Addon_output _
          | Addon_exact _ | Addon_action _ | Addon_any ),
          (Some _ | None) ) ->
          if may_open cable.gate && rings_alone cable.from_jack then
            Queue.add cable walk)
    cables;
  let triggered = Hashtbl.create (List.length utilities) in
  let fired = Hashtbl.create (List.length utilities) in
  let passes_something utility_id (spec : S.utility_spec) =
    match spec with
    | `Gate condition ->
        Hashtbl.mem triggered utility_id && may_open (Some condition)
    | `Panel_seat _ | `Switch (_ : (string * S.cable_filter) list) ->
        Hashtbl.mem triggered utility_id
  in
  let arrive_utility utility_id port =
    match Hashtbl.find_opt specs utility_id with
    | None -> ()
    | Some spec ->
        (match port with
        | FC.In_utility_trigger -> Hashtbl.replace triggered utility_id ()
        | FC.In_keeper_inbox | FC.In_group_dispatch_one | FC.In_group_route_owner
        | FC.In_group_broadcast | FC.In_group_quorum _ | FC.In_panel_deliberate
        | FC.In_addon_refresh | FC.In_addon_act _ | FC.In_walk_run
        | FC.In_connector_turn | FC.In_connector_reply | FC.In_tool_run -> ());
        if not (Hashtbl.mem fired utility_id) && passes_something utility_id spec then begin
          Hashtbl.replace fired utility_id ();
          List.iter (fun (out : S.cable) ->
            if may_open out.gate && passes_on spec out.from_jack.port then Queue.add out walk)
            (Hashtbl.find_all outgoing utility_id)
        end
  in
  let arrive (cable : S.cable) =
    match cable.to_jack.target with
    | FC.Mod_utility uid -> arrive_utility (FC.slug_to_string uid) cable.to_jack.port
    | FC.Mod_panel preset ->
        if FC.equal_in_port cable.to_jack.port FC.In_panel_deliberate then
          List.iter (fun uid -> arrive_utility uid FC.In_utility_trigger)
            (Hashtbl.find_all panel_inputs (FC.slug_to_string preset))
    | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
    | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _
    | FC.Mod_walk _ -> ()
  in
  while not (Queue.is_empty walk) do
    arrive (Queue.pop walk)
  done;
  fun (jack : FC.out_jack) ->
    match utility_id_of jack.owner with
    | None -> false
    | Some utility_id -> (
        Hashtbl.mem fired utility_id
        &&
        match Hashtbl.find_opt specs utility_id with
        | Some spec -> passes_on spec jack.port
        | None -> false)

let no_utility_fires (_ : FC.out_jack) = false

let can_ring ~installed place =
  match place with
  | Outside_patch ->
      rings ~installed ~kinds:[] ~walks:[] ~panels:[] ~asks:Any_act
        ~fired:no_utility_fires
  | In_patch { patch; others } ->
      let kinds =
        List.map
          (fun (utility_id, spec) -> (utility_id, S.utility_kind_of_spec spec))
          patch.utilities
      in
      let walks =
        List.map (fun (walk : Patchbay_walks.walk) -> walk.id) patch.walks
      in
      let panels = Patchbay_panel_wiring.presets ~utilities:patch.utilities in
      let asks = Asked (asks_around ~patch ~others) in
      let rings = rings ~installed ~kinds ~walks ~panels ~asks in
      let fired =
        utilities_that_fire
          ~rings_alone:(rings ~fired:no_utility_fires)
          ~utilities:patch.utilities ~cables:patch.cables
      in
      rings ~fired
