type member_status = Patchbay_loop_laws.Roles.member_status =
  | Member_idle
  | Member_busy
  | Member_stopped

type group_roster = {
  group_id : Patchbay_first_class.slug;
  members : (string * member_status) list;
}

type act_authority =
  | Operator_declared

type cable_ref = {
  ref_patch_id : string;
  ref_cable_id : string;
  ref_ends : Patchbay_signal.cable_ends;
}

type loop_delivery =
  | Loop_wake of {
      keeper_name : string;
      wake : Patchbay_first_class.wake_mode;
    }
  | Loop_act of {
      run_id : string;
      installation_id : string;
      action_id : string;
    }
  | Loop_refresh of { run_id : string; installation_id : string }
  | Loop_walk of { walk_id : Patchbay_first_class.slug }

type delivery_gap = Patchbay_loop_laws.Recipients.gap = Delivery_history | Membership | Sending_group

type prior_delivery = Patchbay_loop_laws.Recipients.receipt =
  | Receipt_found
  | Receipt_absent
  | Receipt_unread

module Cable = Patchbay_loop_laws.Cable
module Capacity = Patchbay_capacity
module Roles = Patchbay_loop_laws.Roles

type gate_reading = Cable.gate =
  | Gate_opens
  | Gate_shuts
  | Gate_unread

type held =
  | Awaits_reading
  | Withheld of Patchbay_loop_laws.Recipients.withhold

type dispatched_effect =
  | Wake_keeper of {
      keeper_name : string;
      wake : Patchbay_first_class.wake_mode;
      envelope : Patchbay_signal.trigger_envelope;
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      also_via : cable_ref list;
      operator_authority : bool;
    }
  | Withheld_from_keeper of {
      keeper_name : string;
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      wake : Patchbay_first_class.wake_mode;
      envelope : Patchbay_signal.trigger_envelope;
      held : held;
    }
  | Withheld_goal_links_unread of {
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_no_member of {
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_loop of {
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      held : loop_delivery;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_quorum_short of {
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      required : int;
      available : int;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_delivery_unread of {
      gap : delivery_gap;
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_gate_unread of {
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_gate_shut of {
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Passed_on of {
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Trigger_addon_refresh of {
      patch_id : string;
      authority : Patchbay_toml.authority;
      run_id : string;
      installation_id : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
    }
  | Trigger_addon_act of {
      patch_id : string;
      authority : act_authority;
      run_id : string;
      installation_id : string;
      action_id : string;
      subject_key : string;
      revision_digest : string;
      request_id : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
    }
  | Trigger_panel_deliberate of {
      patch_id : string;
      authority : act_authority;
      wiring : Patchbay_panel_wiring.t;
      subject_key : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
    }
  | Trigger_patch_walk of {
      patch_id : string;
      authority : act_authority;
      walk : Patchbay_walks.walk;
      reviewer : Patchbay_walks.reviewer;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
    }

let dedup_roster_members members =
  let rec loop seen acc = function
    | [] -> List.rev acc
    | ((name, _) as entry) :: rest ->
        if List.exists (String.equal name) seen then
          loop seen acc rest
        else
          loop (name :: seen) (entry :: acc) rest
  in
  loop [] [] members

module Roster = Patchbay_heard_at_laws.Roster

let group_of_row (r : group_roster) = r.group_id

let find_roster rosters group_id =
  match Roster.lookup group_of_row Patchbay_first_class.equal_slug group_id rosters with
  | Some r -> dedup_roster_members r.members
  | None -> []

(* Hearing and loop detection must agree about the first row of a group.
   A later membership cannot add a source that the return graph omits. *)
let groups_of_keeper rosters keeper_name =
  Roster.groups group_of_row Patchbay_first_class.equal_slug
    (fun r -> List.exists (fun (name, _) -> String.equal name keeper_name) r.members)
    rosters

let heard_at ~rosters (envelope : Patchbay_signal.trigger_envelope) =
  Patchbay_signal.heard_at
    ~groups_of_keeper:(groups_of_keeper rosters)
    envelope

(* The add-on installation and output of an add-on's committed reading, the
   only event a [steer] cable takes. *)
let addon_output (envelope : Patchbay_signal.trigger_envelope) =
  match envelope.fact with
  | Addon_output_committed { output_id } ->
      Option.map
        (fun installation_id -> (installation_id, output_id))
        (Patchbay_first_class.addon_installation_id envelope.source)
  | Tool_called _ | Tool_succeeded _ | Tool_failed _ | Turn_closed | Approval _
  | Task_submitted | Task_created | Task_transitioned _ | Goal_phase_changed _
  | Goal_measured | Goal_criterion_reviewed | Verification_verdict _
  | Addon_exact_requested _ | Addon_action_completed _
  | Schedule_tick _ | Group_all_idle | Board_post_published
  | Board_comment_published | Board_upvoted | Panel_settled | Panel_degraded
  | Walk_ended _ | Check_ended _ | Connector_message _ | Connector_answer _
  | Owner_mentioned _ | Tool_input _ ->
      None

let steering_output ~wake envelope =
  match wake with
  | Patchbay_first_class.Wake_steer -> addon_output envelope
  | Patchbay_first_class.Wake_now | Patchbay_first_class.Wake_at_tick
  | Patchbay_first_class.Wake_carry ->
      None

let wake_urgency = function
  | Patchbay_first_class.Wake_steer -> 3
  | Patchbay_first_class.Wake_now -> 2
  | Patchbay_first_class.Wake_at_tick -> 1
  | Patchbay_first_class.Wake_carry -> 0

(* What several cables that carry one event to one Keeper in one step become:
   the most urgent wake, and the first cable that asked for it. The other
   cables are kept by name. *)
type merged_wake = {
  m_wake : Patchbay_first_class.wake_mode;
  m_envelope : Patchbay_signal.trigger_envelope;
  m_cable : cable_ref;
  m_others : cable_ref list;
  m_authority : bool;
}

let same_cable (a : cable_ref) (b : cable_ref) =
  String.equal a.ref_patch_id b.ref_patch_id
  && String.equal a.ref_cable_id b.ref_cable_id

(* Each cable once, in the order given, without the cable the wake names. *)
let other_cables ~(named : cable_ref) refs =
  List.fold_left
    (fun acc cable ->
      if same_cable cable named || List.exists (same_cable cable) acc then acc
      else acc @ [ cable ])
    [] refs

let merge_wake_effects (effects : dispatched_effect list) =
  let best_by_key : (string * string, merged_wake) Hashtbl.t =
    Hashtbl.create (List.length effects + 1)
  in
  List.iter
    (function
      | Wake_keeper
          {
            keeper_name;
            wake;
            envelope;
            patch_id;
            cable_id;
            ends;
            also_via;
            operator_authority;
          } -> (
          let key = (keeper_name, envelope.event_id) in
          let cable =
            { ref_patch_id = patch_id; ref_cable_id = cable_id; ref_ends = ends }
          in
          match Hashtbl.find_opt best_by_key key with
          | None ->
              Hashtbl.replace best_by_key key
                {
                  m_wake = wake;
                  m_envelope = envelope;
                  m_cable = cable;
                  m_others = also_via;
                  m_authority = operator_authority;
                }
          | Some prev ->
              (* The merged wake carries the authority when any of its cables
                 does. *)
              let m_authority = prev.m_authority || operator_authority in
              if wake_urgency wake > wake_urgency prev.m_wake then
                Hashtbl.replace best_by_key key
                  {
                    m_wake = wake;
                    m_envelope = envelope;
                    m_cable = cable;
                    m_others = (prev.m_cable :: prev.m_others) @ also_via;
                    m_authority;
                  }
              else
                Hashtbl.replace best_by_key key
                  {
                    prev with
                    m_others = prev.m_others @ (cable :: also_via);
                    m_authority;
                  })
      | Withheld_from_keeper _
      | Withheld_goal_links_unread _
      | Withheld_delivery_unread _
      | Withheld_no_member _
      | Withheld_loop _
      | Withheld_quorum_short _
      | Withheld_gate_unread _
      | Withheld_gate_shut _
      | Passed_on _
      | Trigger_addon_refresh _
      | Trigger_addon_act _
      | Trigger_panel_deliberate _
      | Trigger_patch_walk _ ->
          ())
    effects;
  let emitted : (string * string, unit) Hashtbl.t =
    Hashtbl.create (Hashtbl.length best_by_key + 1)
  in
  List.filter_map
    (function
      | Wake_keeper
          {
            keeper_name;
            wake = _;
            envelope;
            patch_id = _;
            cable_id = _;
            ends = _;
            also_via = _;
            operator_authority = _;
          } ->
          let key = (keeper_name, envelope.event_id) in
          if Hashtbl.mem emitted key then
            None
          else (
            Hashtbl.replace emitted key ();
            match Hashtbl.find_opt best_by_key key with
            | Some merged ->
                Some
                  (Wake_keeper
                     {
                       keeper_name;
                       wake = merged.m_wake;
                       envelope = merged.m_envelope;
                       patch_id = merged.m_cable.ref_patch_id;
                       cable_id = merged.m_cable.ref_cable_id;
                       ends = merged.m_cable.ref_ends;
                       also_via =
                         other_cables ~named:merged.m_cable merged.m_others;
                       operator_authority = merged.m_authority;
                     })
            | None -> None)
      | ( Withheld_from_keeper _
        | Withheld_goal_links_unread _
        | Withheld_delivery_unread _
        | Withheld_no_member _
        | Withheld_loop _
        | Withheld_quorum_short _
        | Withheld_gate_unread _
        | Withheld_gate_shut _
        | Passed_on _
        | Trigger_addon_refresh _
        | Trigger_addon_act _
        | Trigger_panel_deliberate _
        | Trigger_patch_walk _ ) as other ->
          Some other)
    effects

let eligible_members ~exclude_actor ~(actor : string option) members =
  if not exclude_actor then
    members
  else
    match actor with
    | None -> members
    | Some excluded ->
        List.filter (fun (name, _) -> not (String.equal name excluded)) members

(* [sha256 event_id] read as one number, modulo [size]. [size] is above
   zero. *)
let event_index ~event_id ~size =
  String.fold_left
    (fun acc byte -> ((acc * 256) + Char.code byte) mod size)
    0
    Agent_core_sha256.(digest_string event_id |> to_raw_string)

(* The event id turns the name order within each standing. Both
   dispatch_one and quorum use the same order for unfilled seats. *)
let ranked_members ~event_id members () =
  let standing wanted =
    let names =
      List.filter_map
        (fun (name, status) -> if wanted status then Some name else None)
        members
      |> List.sort String.compare
    in
    match names with
    | [] -> []
    | _ :: _ ->
        let first = event_index ~event_id ~size:(List.length names) in
        List.filteri (fun at (_ : string) -> at >= first) names
        @ List.filteri (fun at (_ : string) -> at < first) names
  in
  standing (function
    | Member_idle -> true
    | Member_busy | Member_stopped -> false)
  @ standing (function
      | Member_busy -> true
      | Member_idle | Member_stopped -> false)
  @ standing (function
      | Member_stopped -> true
      | Member_idle | Member_busy -> false)

let recipients ~event_id ~prior_delivery ~required ~possible ~aliases members =
  let names = List.map fst members |> List.sort String.compare in
  Patchbay_loop_laws.Recipients.allocate String.equal prior_delivery required names possible aliases
    (ranked_members ~event_id members)

(* One request per event through one cable. A producer that emits the same
   event again, as a ledger reader does after a restart, names the request it
   named before, so the action is not run twice. The same state reached again
   is another event and asks again. *)
let addon_act_request_id ~patch_id ~cable_id ~subject_key ~event_id =
  let buf = Buffer.create 128 in
  List.iter
    (fun part ->
      Buffer.add_string buf (string_of_int (String.length part));
      Buffer.add_char buf ':';
      Buffer.add_string buf part;
      Buffer.add_char buf ';')
    [ patch_id; cable_id; subject_key; event_id ];
  "patchbay:" ^ Agent_core_sha256.hex (Buffer.contents buf)

type group_candidates = {
  scan : string Roles.roster;
  members : (string * member_status) list;
  eligible : (string * member_status) list;
  withheld_eligible : (string * member_status) list;
  hidden : string list;
  possible : string list;
  aliases : string list;
}

(* Whether the port the cable leaves rings for the event's fact. Whose jack
   it is, is another question. *)
let port_hears (cable : Patchbay_signal.cable)
    (envelope : Patchbay_signal.trigger_envelope) =
  Patchbay_signal.out_port_matches_fact cable.from_jack.port envelope.fact

let some_port_hears ~patches envelope =
  List.exists
    (fun (patch : Patchbay_toml.patch_doc) ->
      patch.enabled
      && List.exists (fun cable -> port_hears cable envelope) patch.cables)
    patches

(* The receipt supplies the patch id for a walk or panel. The source
   address by itself cannot distinguish two declarations of one name. *)
type source_scope = Workspace_event | Walk_end | Panel_end

let source_scope = function
  | Patchbay_first_class.Mod_walk _ -> Walk_end
  | Patchbay_first_class.Mod_panel _ -> Panel_end
  | Patchbay_first_class.Mod_keeper _ | Patchbay_first_class.Mod_group _
  | Patchbay_first_class.Mod_goal _ | Patchbay_first_class.Mod_tasks
  | Patchbay_first_class.Mod_verifier
  | Patchbay_first_class.Mod_board _ | Patchbay_first_class.Mod_schedule _
  | Patchbay_first_class.Mod_addon _ | Patchbay_first_class.Mod_tool _
  | Patchbay_first_class.Mod_utility _ ->
      Workspace_event

let walk_end_cables ~(patch : Patchbay_toml.patch_doc)
    (envelope : Patchbay_signal.trigger_envelope) =
  match source_scope envelope.source with
  | Workspace_event | Panel_end -> []
  | Walk_end ->
      List.filter_map
        (fun (cable : Patchbay_signal.cable) ->
          if
            Patchbay_first_class.equal_module_addr cable.from_jack.owner envelope.source
            && port_hears cable envelope
          then Some cable.id
          else None)
        patch.cables

let onward_cables ~(patch : Patchbay_toml.patch_doc) cable_id =
  let leaving (cable : Patchbay_signal.cable) =
    match cable.to_jack.target with
    | Patchbay_first_class.Mod_utility _ as utility ->
        List.filter
          (fun (next : Patchbay_signal.cable) ->
            Patchbay_first_class.equal_module_addr next.from_jack.owner utility)
          patch.cables
    | Patchbay_first_class.Mod_keeper _ | Patchbay_first_class.Mod_group _
    | Patchbay_first_class.Mod_goal _ | Patchbay_first_class.Mod_tasks
    | Patchbay_first_class.Mod_verifier | Patchbay_first_class.Mod_panel _
    | Patchbay_first_class.Mod_board _ | Patchbay_first_class.Mod_schedule _
    | Patchbay_first_class.Mod_addon _ | Patchbay_first_class.Mod_tool _
    | Patchbay_first_class.Mod_walk _ ->
        []
  in
  let rec follow passed = function
    | [] -> List.rev passed
    | (cable : Patchbay_signal.cable) :: rest ->
        if List.exists (String.equal cable.id) passed then follow passed rest
        else follow (cable.id :: passed) (leaving cable @ rest)
  in
  follow []
    (List.filter
       (fun (cable : Patchbay_signal.cable) -> String.equal cable.id cable_id)
       patch.cables)

let effect_cables = function
  | Wake_keeper { cable_id; also_via; _ } ->
      cable_id :: List.map (fun cable -> cable.ref_cable_id) also_via
  | Withheld_from_keeper { cable_id; _ }
  | Withheld_goal_links_unread { cable_id; _ }
  | Withheld_delivery_unread { cable_id; _ }
  | Withheld_no_member { cable_id; _ }
  | Withheld_loop { cable_id; _ }
  | Withheld_quorum_short { cable_id; _ }
  | Withheld_gate_unread { cable_id; _ }
  | Withheld_gate_shut { cable_id; _ }
  | Passed_on { cable_id; _ }
  | Trigger_addon_refresh { cable_id; _ }
  | Trigger_addon_act { cable_id; _ }
  | Trigger_panel_deliberate { cable_id; _ }
  | Trigger_patch_walk { cable_id; _ } ->
      [ cable_id ]

type skip_reason =
  | Actor_excluded
  | Goal_mismatch
  | Tool_mismatch
  | Reference_missing
  | Filter_mismatch
  | Branch_mismatch

type preview = {
  effects : dispatched_effect list;
  skipped : (string * skip_reason) list;
}

type 'result routing_step =
  patches:Patchbay_toml.patch_doc list ->
  rosters:group_roster list ->
  owner_of_subject:(subject_key:string -> string option) ->
  eval_gate:(assuming:(Patchbay_first_class.slug * string) option ->
             Patchbay_signal.gate_condition -> gate_reading) ->
  ?receiver:(string -> string Patchbay_loop_laws.Recipients.receiver) ->
  ?owner_standing:(string -> Patchbay_loop_laws.Recipients.standing) ->
  ?prior_delivery:(string -> prior_delivery) ->
  ?unread_members:string list ->
  ?unread_aliases:string list ->
  ?source_unread:(Patchbay_first_class.slug -> string -> bool) ->
  ?keeper_absent:(string -> bool) ->
  ?group_scan:(Patchbay_first_class.slug -> string Patchbay_loop_laws.Roles.roster) ->
  ?group_goals:(Patchbay_first_class.slug -> Patchbay_signal.group_goals) ->
  ?goal_links:Patchbay_signal.goal_links ->
  Patchbay_signal.trigger_envelope ->
  'result

type step = dispatched_effect list routing_step

(* A walk's receipt lists the cables still waiting. A panel publishes to
   all listening cables of its patch in one pass. *)
type reach =
  | Every_cable
  | Panel_cables of string
  | Walk_cables of { patch_id : string; cable_ids : string list }

let mismatch : Patchbay_signal.cable_filter -> skip_reason = function
  | Filter_goal_id _ | Filter_group_goals _ -> Goal_mismatch
  | Filter_tool_name _ -> Tool_mismatch
  | Filter_has_ref _ -> Reference_missing
  | Filter_any | Filter_writers _ | Filter_slack_mentions _
  | Filter_channels _ | Filter_effects _ | Filter_verdict _ -> Filter_mismatch

let route ~reach ~collect ~patches ~rosters ~owner_of_subject ~eval_gate
    ?(receiver = fun (_ : string) -> Patchbay_loop_laws.Recipients.Open)
    ?(owner_standing = fun (_ : string) -> Patchbay_loop_laws.Recipients.Inactive)
    ?(prior_delivery = fun (_ : string) -> Receipt_absent)
    ?(unread_members = [])
    ?(unread_aliases = [])
    ?(source_unread = fun (_ : Patchbay_first_class.slug) (_ : string) -> false)
    ?(keeper_absent = fun (_ : string) -> false)
    ?(group_scan = fun gid ->
      if List.exists (fun r -> Patchbay_first_class.equal_slug r.group_id gid) rosters
      then Roles.Listed else Roles.Absent)
    ?group_goals ?(goal_links = Patchbay_signal.Goal_links_read)
    (envelope : Patchbay_signal.trigger_envelope) =
  let explain, finish = collect () in
  let read_filter = Patchbay_signal.read_filter ?group_goals ~goal_links in
  (* One verdict per patch and Keeper: whether the patch's row reaches the
     Keeper, waits for a reading, or is withheld, and whether it vouches for
     the turn. *)
  let verdict = Patchbay_toml.admission ~owner_standing ~receiver in
  let can_wake patch name = Patchbay_loop_laws.Recipients.admitted (verdict patch name) in
  let awaits patch name = Patchbay_loop_laws.Recipients.awaits (verdict patch name) in
  let vouched patch name =
    match verdict patch name with
    | Patchbay_loop_laws.Recipients.Allow vouched -> vouched
    | Await | Withhold _ -> false
  in
  let raw_enabled =
    List.filter (fun (p : Patchbay_toml.patch_doc) -> p.enabled) patches
  in
  let unique_enabled =
    let counts : (string, int) Hashtbl.t =
      Hashtbl.create (List.length raw_enabled + 1)
    in
    List.iter
      (fun (p : Patchbay_toml.patch_doc) ->
        let prev = Option.value (Hashtbl.find_opt counts p.id) ~default:0 in
        Hashtbl.replace counts p.id (prev + 1))
      raw_enabled;
    List.filter
      (fun (p : Patchbay_toml.patch_doc) ->
        match Hashtbl.find_opt counts p.id with
        | Some 1 -> true
        | Some _ | None -> false)
      raw_enabled
  in
  let enabled_patches =
    let union_edges =
      List.map
        (fun (p : Patchbay_toml.patch_doc) ->
          Patchbay_signal.patch_edges ~patch_id:p.id p.cables)
        unique_enabled
    in
    match Patchbay_first_class.validate_turnless_cycles union_edges with
    | Ok () -> unique_enabled
    | Error cycles ->
        let cyclic_ids =
          List.concat_map
            (function
              | Patchbay_first_class.Combinational_utility_cycle
                  { patch_ids; path = _ }
              | Patchbay_first_class.Turnless_async_cycle { patch_ids; path = _ }
                ->
                  patch_ids)
            cycles
          |> List.sort_uniq String.compare
        in
        List.filter
          (fun (p : Patchbay_toml.patch_doc) ->
            not (List.exists (String.equal p.id) cyclic_ids))
          unique_enabled
  in
  (* Match the identity used by [Patchbay_signal.heard_at] without
     changing the persisted event. *)
  let actor = Option.map String.trim envelope.actor in
  (* The capacity check on a pending filter and the actual allocation
     must use the same group and the same exclusions. Claims with no
     file can name prior recipients but cannot supply a seat. *)
  let group_candidates (patch : Patchbay_toml.patch_doc)
      (cable : Patchbay_signal.cable) gid =
    (* The group as this cable reads it. Every count and choice below starts
       from here, so a member the cable does not name is no member for it. *)
    let members =
      List.filter
        (fun (name, _) -> Patchbay_signal.takes_member cable name)
        (find_roster rosters gid)
    in
    let eligible, withheld_eligible =
      eligible_members ~exclude_actor:cable.exclude_actor ~actor members
      |> List.partition (fun (name, _) -> can_wake patch name)
    in
    let scan = group_scan gid in
    let included name =
      Patchbay_signal.takes_member cable name
      && not (cable.exclude_actor && actor = Some name)
    in
    let allowed name = can_wake patch name || awaits patch name in
    let hidden = List.filter included (Roles.hidden scan unread_members) in
    let possible =
      List.fold_left (fun names (name, _) ->
        if awaits patch name then name :: names else names)
        (List.filter allowed hidden) withheld_eligible
    in
    let aliases =
      match scan with
      | Roles.Listed -> List.filter (fun name -> included name && allowed name) unread_aliases
      | Roles.Pending _ | Roles.Absent | Roles.Unlisted -> []
    in
    { scan; members; eligible; withheld_eligible; hidden; possible; aliases }
  in
  let heard_addrs = heard_at ~rosters envelope in
  (* A hypothetical group output can only have been added by
     [heard_at] for the one normalized Keeper in these addresses.
     It is the producer of a verdict, not necessarily its actor. *)
  let source_member = lazy (
    List.find_map (function
        | Patchbay_first_class.Mod_keeper name -> Some name
        | Mod_group _ | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_panel _
        | Mod_board _ | Mod_schedule _ | Mod_addon _ | Mod_tool _
        | Mod_utility _ | Mod_walk _ -> None) heard_addrs)
  in
  let assumption origin (cable : Patchbay_signal.cable) =
    match origin, cable.from_jack.owner with
    | Cable.Possible, Mod_group gid ->
        Option.map (fun name -> (gid, name)) (Lazy.force source_member)
    | (Heard | Silent), _
    | Possible, (Mod_keeper _ | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_panel _
                | Mod_board _ | Mod_schedule _ | Mod_addon _ | Mod_tool _
                | Mod_utility _ | Mod_walk _) -> None
  in
  let owner_target ~forced patch (cable : Patchbay_signal.cable) env gid assumed candidates seat =
    let must_be_member name =
      Patchbay_signal.takes_member cable name &&
      not (cable.exclude_actor && actor = Some name) &&
      (forced = Some name ||
       match candidates.scan, assumed with
       | Roles.Pending confirmed, _ when List.mem name confirmed -> true
       | (Roles.Pending _ | Listed | Absent | Unlisted), Some (source, sender) ->
           Patchbay_first_class.equal_slug source gid && String.equal sender name
       | (Roles.Pending _ | Listed | Absent | Unlisted), None -> false)
    in
    Roles.owner
      (Option.map String.trim (owner_of_subject ~subject_key:env.Patchbay_signal.subject_key))
      (fun k -> List.mem_assoc k candidates.eligible
                || (must_be_member k && can_wake patch k))
      (fun k -> List.mem_assoc k candidates.withheld_eligible
                || (must_be_member k && not (can_wake patch k)))
      (fun k -> List.mem k candidates.hidden || List.mem k candidates.aliases)
      seat
  in
  let capacity source =
    Capacity.start ~scan:group_scan ~read:(eval_gate ~assuming:source)
      ~unread:unread_members ~source
  in
  let ordinary = capacity None in
  let possible_group path patch (cable : Patchbay_signal.cable) env gid candidates =
    (* Never replace a restricted owner who is required to hear the
       source or open a gate in this alternative. Another alternative
       might still work, so check the owner inside the search. *)
    let enough ?accept required =
      Capacity.group ?accept path ~scan:candidates.scan ~gid ~required
        ~eligible:(List.length candidates.eligible) ~possible:candidates.possible
    in
    match cable.to_jack.port with
    | In_group_route_owner ->
        enough 1 ~accept:(fun forced ->
          let target = owner_target ~forced patch cable env gid
              (Capacity.source path) candidates true in
          Roles.viable (awaits patch) true target)
    | In_group_quorum required -> enough required
    | In_group_dispatch_one | In_group_broadcast -> enough 1
    | In_keeper_inbox | In_addon_refresh | In_addon_act _
    | In_panel_deliberate | In_utility_trigger | In_walk_run | In_connector_turn
    | In_connector_reply | In_tool_run ->
        false
  in
  let outgoing (patch : Patchbay_toml.patch_doc) utility port =
    List.filter (fun (next : Patchbay_signal.cable) ->
      Patchbay_first_class.equal_module_addr next.from_jack.owner
        (Patchbay_first_class.Mod_utility utility)
      && Patchbay_first_class.equal_out_port next.from_jack.port port) patch.cables
  in
  let utility_spec (patch : Patchbay_toml.patch_doc) utility =
    List.find_opt (fun (id, _) -> Patchbay_first_class.equal_slug id utility) patch.utilities
  in
  let decision ~origin ~assumed ~trace (cable : Patchbay_signal.cable) (env : Patchbay_signal.trigger_envelope) =
    let excluded =
      cable.exclude_actor &&
      match cable.to_jack.target with
      | Patchbay_first_class.Mod_keeper name -> actor = Some name
      | Mod_group _ | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_panel _
      | Mod_board _ | Mod_schedule _ | Mod_addon _ | Mod_tool _
      | Mod_utility _ | Mod_walk _ -> false
    in
    let condition =
      if excluded then (
        (match trace with None -> () | Some report -> report cable.id Actor_excluded);
        Cable.Filtered)
      else
        match read_filter cable.filter env with
        | Filter_stops ->
            (match trace with None -> () | Some report -> report cable.id (mismatch cable.filter));
            Cable.Filtered
        | Filter_needs_goal_links -> Cable.Needs_links
        | Filter_passes -> Cable.Matches
    in
    Cable.route origin condition (fun () ->
      match cable.gate with
      | None -> Gate_opens
      | Some condition -> eval_gate ~assuming:assumed condition)
  in
  (* For an undecided input, search only for a possible receiver. This
     shares the real filters, utility outputs, membership and owner
     choice. It issues no effect and never probes delivery history. *)
  let rec could_receive path ~passed patch (cable : Patchbay_signal.cable) env =
    let path = match cable.gate with
      | None -> path
      | Some condition -> Capacity.require path condition in
    match cable.to_jack.target with
    | Patchbay_first_class.Mod_keeper name ->
        Capacity.direct path && Cable.direct (can_wake patch name)
          (fun () -> awaits patch name) (fun () -> keeper_absent name)
    | Mod_group gid ->
        possible_group path patch cable env gid (group_candidates patch cable gid)
    | Mod_utility utility ->
        not (List.exists (Patchbay_first_class.equal_slug utility) passed) &&
        let reaches path = could_leave path ~passed patch env utility in
        (match utility_spec patch utility with
         | Some (_, `Gate condition) ->
             eval_gate ~assuming:(Capacity.source path) condition <> Gate_shuts
             && reaches (Capacity.require path condition) Patchbay_first_class.Out_utility_fire
         | Some (_, `Switch branches) ->
             List.exists (fun (branch, filter) ->
               read_filter filter env <> Filter_stops
               && reaches path (Patchbay_first_class.Out_switch_branch branch)) branches
         | Some (_, `Panel_seat _) | None -> false)
    | Mod_addon _ | Mod_panel _ | Mod_walk _ -> Capacity.direct path
    | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_board _ | Mod_schedule _
    | Mod_tool _ -> false
  and could_leave path ~passed patch env utility port =
    let assumed = Capacity.source path in
    List.exists (fun next ->
      match decision ~origin:Cable.Heard ~assumed ~trace:None next env with
      | Skip | Shut -> false
      | Pass | Check_source | Check_gate | Check_links ->
          could_receive path ~passed:(utility :: passed) patch next env)
      (outgoing patch utility port)
  in
  let rec deliver_cable ~trace ~passed ~(patch : Patchbay_toml.patch_doc)
      (cable : Patchbay_signal.cable)
      (env : Patchbay_signal.trigger_envelope) =
    let wake_for keeper_name =
      Wake_keeper
        {
          keeper_name;
          wake = cable.wake;
          envelope = env;
          patch_id = patch.id;
          cable_id = cable.id;
          ends = Patchbay_signal.ends_of_cable cable;
          also_via = [];
          operator_authority = vouched patch keeper_name;
        }
    in
    (* What the row does at [keeper_name]: a wake when the patch is admitted
       there, otherwise why it is held. The names a group withholds from are
       the ones the same verdict did not admit. *)
    let reach keeper_name =
      let withheld held =
        Withheld_from_keeper
          {
            keeper_name;
            patch_id = patch.id;
            cable_id = cable.id;
            ends = Patchbay_signal.ends_of_cable cable;
            wake = cable.wake;
            envelope = env;
            held;
          }
      in
      match verdict patch keeper_name with
      | Patchbay_loop_laws.Recipients.Allow (_ : bool) -> wake_for keeper_name
      | Await -> withheld Awaits_reading
      | Withhold reason -> withheld (Withheld reason)
    in
    match cable.to_jack.target with
    | Patchbay_first_class.Mod_keeper keeper_name -> (
        match cable.to_jack.port with
        | Patchbay_first_class.In_keeper_inbox -> [ reach keeper_name ]
        (* The guest inbox sends the reply; the engine delivers nothing. *)
        | Patchbay_first_class.In_group_dispatch_one
        | Patchbay_first_class.In_group_route_owner
        | Patchbay_first_class.In_group_broadcast
        | Patchbay_first_class.In_group_quorum _
        | Patchbay_first_class.In_addon_refresh
        | Patchbay_first_class.In_addon_act _
        | Patchbay_first_class.In_panel_deliberate
        | Patchbay_first_class.In_utility_trigger
        | Patchbay_first_class.In_walk_run
        | Patchbay_first_class.In_connector_turn
        | Patchbay_first_class.In_connector_reply
        | Patchbay_first_class.In_tool_run ->
            [])
    | Patchbay_first_class.Mod_group gid -> (
        let candidates = group_candidates patch cable gid in
        let {scan; members; eligible; withheld_eligible; hidden; possible; aliases} = candidates in
        let no_member =
          Withheld_no_member
            {
              patch_id = patch.id;
              cable_id = cable.id;
              ends = Patchbay_signal.ends_of_cable cable;
              envelope = env;
            }
        in
        let retry gap =
          Withheld_delivery_unread
            { patch_id = patch.id; cable_id = cable.id; gap;
              ends = Patchbay_signal.ends_of_cable cable; envelope = env }
        in
        let short required =
          Withheld_quorum_short
            { patch_id = patch.id; cable_id = cable.id;
              ends = Patchbay_signal.ends_of_cable cable;
              required; available = List.length eligible; envelope = env }
        in
        let hand_to_group required shortage =
          match recipients ~event_id:env.event_id ~prior_delivery ~required
                  ~possible ~aliases eligible with
          | Assigned names -> List.map wake_for names
          | Wait gap -> [retry gap]
          | Insufficient -> shortage ()
        in
        let hand_to_one () =
          hand_to_group 1 (fun () ->
            match ranked_members ~event_id:env.event_id withheld_eligible () with
            | name :: _ -> [reach name]
            | [] -> (match members with [] -> [no_member] | _ :: _ -> []))
        in
        match scan with
        | Roles.Unlisted | Roles.Pending _ ->
            if possible_group ordinary patch cable env gid candidates
            then [retry Membership]
            else (match cable.to_jack.port with
              | In_group_quorum required -> [short required]
              | In_group_route_owner | In_group_dispatch_one | In_group_broadcast
              | In_keeper_inbox | In_addon_refresh | In_addon_act _
              | In_panel_deliberate | In_utility_trigger | In_walk_run
              | In_connector_turn | In_connector_reply | In_tool_run ->
                  [no_member])
        | Roles.Absent -> [no_member]
        | Roles.Listed ->
            match cable.to_jack.port with
            | Patchbay_first_class.In_group_dispatch_one -> hand_to_one ()
            | Patchbay_first_class.In_group_route_owner -> (
                let seat = Capacity.group ordinary ~scan ~gid ~required:1
                    ~eligible:(List.length eligible) ~possible in
                match owner_target ~forced:None patch cable env gid None candidates seat with
                | Roles.Named owner -> [wake_for owner]
                | Roles.Restricted owner -> [reach owner]
                | Roles.Unresolved -> [retry Membership]
                | Roles.By_rank -> hand_to_one ())
            | Patchbay_first_class.In_group_broadcast ->
                let rest =
                  if List.exists (fun name -> can_wake patch name || awaits patch name) hidden
                  then [retry Membership] else []
                in
                (match members, rest with
                 | [], [] -> [ no_member ]
                 | _ ->
                   List.map (fun (keeper_name, _) -> wake_for keeper_name) eligible
                   @ List.map (fun (keeper_name, _) -> reach keeper_name) withheld_eligible
                   @ rest)
            | Patchbay_first_class.In_group_quorum required ->
                hand_to_group required (fun () ->
                  match members with
                  | [] -> [no_member]
                  | _ :: _ -> [short required])
            | Patchbay_first_class.In_keeper_inbox
            | Patchbay_first_class.In_addon_refresh
            | Patchbay_first_class.In_addon_act _
            | Patchbay_first_class.In_panel_deliberate
            | Patchbay_first_class.In_utility_trigger
            | Patchbay_first_class.In_walk_run
            | Patchbay_first_class.In_connector_turn
            | Patchbay_first_class.In_connector_reply
            | Patchbay_first_class.In_tool_run ->
                [])
    | Patchbay_first_class.Mod_addon { run_id; installation_id } -> (
        match cable.to_jack.port with
        | Patchbay_first_class.In_addon_refresh ->
            [
              Trigger_addon_refresh
                {
                  patch_id = patch.id;
                  authority = patch.authority;
                  run_id;
                  installation_id;
                  envelope = env;
                  cable_id = cable.id;
                  ends = Patchbay_signal.ends_of_cable cable;
                };
            ]
        | Patchbay_first_class.In_addon_act action_id ->
            if not (Patchbay_toml.has_operator_authority patch) then []
            else
              let revision_digest =
                Patchbay_signal.envelope_revision_digest env
              in
              let request_id =
                addon_act_request_id ~patch_id:patch.id ~cable_id:cable.id
                  ~subject_key:env.subject_key ~event_id:env.event_id
              in
              [
                Trigger_addon_act
                  {
                    patch_id = patch.id;
                    authority = Operator_declared;
                    run_id;
                    installation_id;
                    action_id;
                    subject_key = env.subject_key;
                    revision_digest;
                    request_id;
                    envelope = env;
                    cable_id = cable.id;
                    ends = Patchbay_signal.ends_of_cable cable;
                  };
              ]
        | Patchbay_first_class.In_keeper_inbox
        | Patchbay_first_class.In_group_dispatch_one
        | Patchbay_first_class.In_group_route_owner
        | Patchbay_first_class.In_group_broadcast
        | Patchbay_first_class.In_group_quorum _
        | Patchbay_first_class.In_panel_deliberate
        | Patchbay_first_class.In_utility_trigger
        | Patchbay_first_class.In_walk_run
        | Patchbay_first_class.In_connector_turn
        | Patchbay_first_class.In_connector_reply
        | Patchbay_first_class.In_tool_run ->
            [])
    | Patchbay_first_class.Mod_panel preset -> (
        match cable.to_jack.port with
        | Patchbay_first_class.In_panel_deliberate ->
            if not (Patchbay_toml.has_operator_authority patch) then []
            else
              [
                Trigger_panel_deliberate
                  {
                    patch_id = patch.id;
                    authority = Operator_declared;
                    wiring =
                      Patchbay_panel_wiring.of_patch
                        ~utilities:patch.utilities ~cables:patch.cables ~preset;
                    subject_key = env.subject_key;
                    envelope = env;
                    cable_id = cable.id;
                    ends = Patchbay_signal.ends_of_cable cable;
                  };
              ]
        | Patchbay_first_class.In_keeper_inbox
        | Patchbay_first_class.In_group_dispatch_one
        | Patchbay_first_class.In_group_route_owner
        | Patchbay_first_class.In_group_broadcast
        | Patchbay_first_class.In_group_quorum _
        | Patchbay_first_class.In_addon_refresh
        | Patchbay_first_class.In_addon_act _
        | Patchbay_first_class.In_utility_trigger
        | Patchbay_first_class.In_walk_run
        | Patchbay_first_class.In_connector_turn
        | Patchbay_first_class.In_connector_reply
        | Patchbay_first_class.In_tool_run ->
            [])
    (* A Gate or a Switch delivers nothing itself. It passes the same event
       on to the cables that leave it in the same patch, each with its own
       filter and gate, and the cable into it says that the event went on, or
       why it did not. A utility is passed once on a way. A panel seat only
       declares a preset's wiring and passes nothing on. *)
    | Patchbay_first_class.Mod_utility utility -> (
        match cable.to_jack.port with
        | Patchbay_first_class.In_utility_trigger -> (
            if List.exists (Patchbay_first_class.equal_slug utility) passed
            then []
            else
              let leaving port =
                List.concat_map
                  (fun (next : Patchbay_signal.cable) ->
                    pass_cable ~trace ~origin:Cable.Heard ~passed:(utility :: passed) ~patch next env)
                  (outgoing patch utility port)
              in
              let possible path = could_leave path ~passed patch env utility in
              let passed_on =
                Passed_on
                  {
                    patch_id = patch.id;
                    cable_id = cable.id;
                    ends = Patchbay_signal.ends_of_cable cable;
                    envelope = env;
                  }
              in
              match utility_spec patch utility with
              | Some ((_ : Patchbay_first_class.slug), `Gate condition) -> (
                  match eval_gate ~assuming:None condition with
                  | Gate_opens ->
                      passed_on
                      :: leaving Patchbay_first_class.Out_utility_fire
                  | Gate_shuts ->
                      [
                        Withheld_gate_shut
                          {
                            patch_id = patch.id;
                            cable_id = cable.id;
                            ends = Patchbay_signal.ends_of_cable cable;
                            envelope = env;
                          };
                      ]
                  | Gate_unread when not (possible (Capacity.require ordinary condition)
                                            Patchbay_first_class.Out_utility_fire) -> []
                  | Gate_unread ->
                      [
                        Withheld_gate_unread
                          {
                            patch_id = patch.id;
                            cable_id = cable.id;
                            ends = Patchbay_signal.ends_of_cable cable;
                            envelope = env;
                          };
                      ])
              | Some ((_ : Patchbay_first_class.slug), `Switch branches) ->
                  (* One line for the cable whatever the number of branches:
                     that the event went on, and that a branch could not be
                     decided. *)
                  let readings =
                    List.map
                      (fun ((branch : string), when_) ->
                        ( branch,
                          read_filter when_ env ))
                      branches
                  in
                  let some_branch wanted =
                    List.exists
                      (fun ((_ : string), reading) -> wanted reading)
                      readings
                  in
                  let went_on =
                    if
                      some_branch (function
                        | Patchbay_signal.Filter_passes -> true
                        | Patchbay_signal.Filter_needs_goal_links
                        | Patchbay_signal.Filter_stops ->
                            false)
                    then [ passed_on ]
                    else []
                  in
                  let undecided =
                    if
                      List.exists (fun (branch, reading) ->
                        reading = Patchbay_signal.Filter_needs_goal_links
                        && possible ordinary (Patchbay_first_class.Out_switch_branch branch))
                        readings
                    then
                      [
                        Withheld_goal_links_unread
                          {
                            patch_id = patch.id;
                            cable_id = cable.id;
                            ends = Patchbay_signal.ends_of_cable cable;
                            envelope = env;
                          };
                      ]
                    else []
                  in
                  went_on @ undecided
                  @ List.concat_map
                      (fun ((branch : string), reading) ->
                        match reading with
                        | Patchbay_signal.Filter_passes ->
                            leaving
                              (Patchbay_first_class.Out_switch_branch branch)
                        | Patchbay_signal.Filter_needs_goal_links -> []
                        | Patchbay_signal.Filter_stops ->
                            (match trace with
                             | None -> ()
                             | Some report ->
                                 outgoing patch utility (Patchbay_first_class.Out_switch_branch branch)
                                 |> List.iter (fun (next : Patchbay_signal.cable) ->
                                      report next.id Branch_mismatch));
                            [])
                      readings
              | Some
                  ( (_ : Patchbay_first_class.slug),
                    `Panel_seat (_ : Patchbay_panel.t) )
              | None ->
                  [])
        | Patchbay_first_class.In_keeper_inbox
        | Patchbay_first_class.In_group_dispatch_one
        | Patchbay_first_class.In_group_route_owner
        | Patchbay_first_class.In_group_broadcast
        | Patchbay_first_class.In_group_quorum _
        | Patchbay_first_class.In_addon_refresh
        | Patchbay_first_class.In_addon_act _
        | Patchbay_first_class.In_panel_deliberate
        | Patchbay_first_class.In_walk_run
        | Patchbay_first_class.In_connector_turn
        | Patchbay_first_class.In_connector_reply
        | Patchbay_first_class.In_tool_run ->
            [])
    (* The walk is this patch's own: an address to a walk the patch does not
       declare is refused when the patch is read. So is a walk that names a
       reviewer the patch does not declare, and none runs for it here. *)
    | Patchbay_first_class.Mod_walk walk_id -> (
        match cable.to_jack.port with
        | Patchbay_first_class.In_walk_run ->
            if not (Patchbay_toml.has_operator_authority patch) then []
            else
              List.filter_map
                (fun (walk : Patchbay_walks.walk) ->
                  if Patchbay_first_class.equal_slug walk.id walk_id then
                    match Patchbay_walks.reviewer patch.walks walk with
                    | Error (_ : Patchbay_first_class.slug) -> None
                    | Ok reviewer ->
                        Some
                          (Trigger_patch_walk
                             {
                               patch_id = patch.id;
                               authority = Operator_declared;
                               walk;
                               reviewer;
                               envelope = env;
                               cable_id = cable.id;
                               ends = Patchbay_signal.ends_of_cable cable;
                             })
                  else None)
                patch.walks
        | Patchbay_first_class.In_keeper_inbox
        | Patchbay_first_class.In_group_dispatch_one
        | Patchbay_first_class.In_group_route_owner
        | Patchbay_first_class.In_group_broadcast
        | Patchbay_first_class.In_group_quorum _
        | Patchbay_first_class.In_addon_refresh
        | Patchbay_first_class.In_addon_act _
        | Patchbay_first_class.In_panel_deliberate
        | Patchbay_first_class.In_utility_trigger
        | Patchbay_first_class.In_connector_turn
        | Patchbay_first_class.In_connector_reply
        | Patchbay_first_class.In_tool_run ->
            [])
    (* Output-only modules: [validate_in_jack] refuses a cable into them. *)
    | Patchbay_first_class.Mod_goal _
    | Patchbay_first_class.Mod_tasks
    | Patchbay_first_class.Mod_verifier
    | Patchbay_first_class.Mod_schedule _
    | Patchbay_first_class.Mod_board _
    | Patchbay_first_class.Mod_tool _ ->
        []
  (* A cable the event reaches: its filter, its gate, then the delivery. A
     filter that stops the event leaves nothing: the event was not the cable's
     to carry, and its gate is not asked. A gate that is shut delivers nothing
     and says so, as a gate or a filter that cannot be decided does. *)
  and pass_cable ~trace ~origin ~passed ~(patch : Patchbay_toml.patch_doc)
      (cable : Patchbay_signal.cable)
      (env : Patchbay_signal.trigger_envelope) =
    let patch_id = patch.id and cable_id = cable.id in
    let ends = Patchbay_signal.ends_of_cable cable in
    let assumed = assumption origin cable in
    match Cable.restrict (decision ~origin ~assumed ~trace cable env)
            (fun () -> could_receive (capacity assumed) ~passed patch cable env) with
    | Skip -> []
    | Shut -> [Withheld_gate_shut {patch_id; cable_id; ends; envelope = env}]
    | Check_source ->
        [Withheld_delivery_unread {patch_id; cable_id; ends; envelope = env; gap = Sending_group}]
    | Check_links -> [Withheld_goal_links_unread {patch_id; cable_id; ends; envelope = env}]
    | Check_gate -> [Withheld_gate_unread {patch_id; cable_id; ends; envelope = env}]
    | Pass -> deliver_cable ~trace ~passed ~patch cable env
  in
  (* A schedule tick is for one Keeper: only a cable into that Keeper's inbox
     takes it. *)
  let takes_tick (cable : Patchbay_signal.cable) =
    match Patchbay_signal.schedule_tick_of_fact envelope.fact with
    | None -> true
    | Some (keeper_name, (_ : string)) ->
        Patchbay_signal.accepts_schedule_tick ~keeper_name cable.to_jack
  in
  let origin (cable : Patchbay_signal.cable) =
    let matches = Patchbay_first_class.equal_module_addr cable.from_jack.owner in
    if not (takes_tick cable) || not (port_hears cable envelope)
    then Cable.Silent
    else
      Cable.hearing (List.exists matches heard_addrs) (fun () ->
        (* Ask the same hearing function which normalized Keeper could
           ring this source. Its hypothetical address never delivers. *)
        match cable.from_jack.owner with
        | Patchbay_first_class.Mod_group gid ->
            Patchbay_signal.heard_at envelope ~groups_of_keeper:(fun name ->
              if source_unread gid name then [gid] else [])
            |> List.exists matches
        | Mod_keeper _ | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_panel _
        | Mod_board _ | Mod_schedule _ | Mod_addon _ | Mod_tool _
        | Mod_utility _ | Mod_walk _ -> false)
  in
  (* A turn's end and a group falling idle follow a turn with nobody choosing
     them. What one of them would start is kept back when the end of that
     work leads back to the turn that ended: the loop would turn by itself.
     Saving refuses such a patch; the rosters can close one afterwards. Read
     only when such an event has a delivery to make. *)
  let loops =
    lazy
      (Patchbay_loop.read_for_routing
         ~members:(fun group -> List.map fst (find_roster rosters group))
         (List.map
            (fun (patch : Patchbay_toml.patch_doc) ->
              ( { Patchbay_loop.patch_id = patch.id;
                  utilities = patch.utilities;
                  cables = patch.cables },
                can_wake patch ))
            enabled_patches))
  in
  let keep_back_loops effects =
    match Patchbay_loop.turn_end envelope with
    | None -> effects
    | Some ended ->
        let leads_back ~patch_id ~cable_id work =
          Patchbay_loop.leads_back (Lazy.force loops) ended ~patch_id ~cable_id
            work
        in
        List.map
          (function
            | Wake_keeper
                {
                  keeper_name;
                  wake;
                  envelope;
                  patch_id;
                  cable_id;
                  ends;
                  also_via = _;
                  operator_authority = _;
                } as effect_ ->
                if
                  leads_back ~patch_id ~cable_id
                    (Patchbay_loop.Turn keeper_name)
                then
                  Withheld_loop
                    {
                      patch_id;
                      cable_id;
                      ends;
                      held = Loop_wake { keeper_name; wake };
                      envelope;
                    }
                else effect_
            | Trigger_addon_act
                {
                  patch_id;
                  authority = Operator_declared;
                  run_id;
                  installation_id;
                  action_id;
                  subject_key = _;
                  revision_digest = _;
                  request_id = _;
                  envelope;
                  cable_id;
                  ends;
                } as effect_ ->
                if
                  leads_back ~patch_id ~cable_id
                    (Patchbay_loop.Action
                       { run_id; installation_id; action_id })
                then
                  Withheld_loop
                    {
                      patch_id;
                      cable_id;
                      ends;
                      held = Loop_act { run_id; installation_id; action_id };
                      envelope;
                    }
                else effect_
            | Trigger_addon_refresh
                {
                  patch_id;
                  authority = (_ : Patchbay_toml.authority);
                  run_id;
                  installation_id;
                  envelope;
                  cable_id;
                  ends;
                } as effect_ ->
                if
                  leads_back ~patch_id ~cable_id
                    (Patchbay_loop.Refresh { run_id; installation_id })
                then
                  Withheld_loop
                    {
                      patch_id;
                      cable_id;
                      ends;
                      held = Loop_refresh { run_id; installation_id };
                      envelope;
                    }
                else effect_
            | Trigger_patch_walk
                {
                  patch_id;
                  authority = Operator_declared;
                  walk;
                  reviewer = _;
                  envelope;
                  cable_id;
                  ends;
                } as effect_ ->
                if
                  leads_back ~patch_id ~cable_id
                    (Patchbay_loop.Walk { patch_id; walk_id = walk.id })
                then
                  Withheld_loop
                    {
                      patch_id;
                      cable_id;
                      ends;
                      held = Loop_walk { walk_id = walk.id };
                      envelope;
                    }
                else effect_
            | ( Withheld_from_keeper _
              | Withheld_goal_links_unread _
              | Withheld_delivery_unread _
              | Withheld_no_member _
              | Withheld_loop _
              | Withheld_quorum_short _
              | Withheld_gate_unread _
              | Withheld_gate_shut _
              | Passed_on _
              | Trigger_panel_deliberate _ ) as effect_ ->
                effect_)
          effects
  in
  let in_patch patch_id =
    Patch_walk_laws.Fanout.on_patch String.equal
      (fun (patch : Patchbay_toml.patch_doc) -> patch.id) patch_id enabled_patches
  in
  let cables (patch : Patchbay_toml.patch_doc) = patch.cables in
  let reached, first_cables =
    match reach, source_scope envelope.source with
    | Every_cable, Workspace_event -> enabled_patches, cables
    | Panel_cables patch_id, Panel_end -> in_patch patch_id, cables
    | Walk_cables { patch_id; cable_ids }, Walk_end ->
        ( in_patch patch_id,
          fun (patch : Patchbay_toml.patch_doc) ->
            List.filter
              (fun (cable : Patchbay_signal.cable) ->
                List.exists (String.equal cable.id) cable_ids)
              patch.cables )
    | Every_cable, (Panel_end | Walk_end)
    | Panel_cables _, (Workspace_event | Walk_end)
    | Walk_cables _, (Workspace_event | Panel_end) -> [], cables
  in
  List.concat_map
    (fun (patch : Patchbay_toml.patch_doc) ->
      List.concat_map
        (fun cable ->
          match origin cable with
          | Silent -> []
          | (Heard | Possible) as origin ->
              (* A member's event may also reach other groups. Never expose
                 their membership by explaining skips on those paths. *)
              let trace =
                match explain, origin with
                | Some (source, report), Heard ->
                    if Patchbay_first_class.equal_module_addr source cable.from_jack.owner
                    then Some report else None
                | None, _ | Some _, (Possible | Silent) -> None
              in
              keep_back_loops (pass_cable ~trace ~origin ~passed:[] ~patch cable envelope))
        (first_cables patch))
    reached
  |> merge_wake_effects
  |> finish

let effects_only () = None, Fun.id

(* Each application, including either half of a comparison, has its own
   collection. A normal step allocates no trace. Neither returns handles
   for recording observations after the event. *)
module By_cable = Map.Make (String)

let preview_step ~source : preview routing_step =
  let collect () =
    let skipped = ref By_cable.empty in
    let record id reason = skipped := By_cable.add id reason !skipped in
    let finish effects =
      (* Multiple inputs may reach the same utility. An actual effect has
         priority over a skipped path. One report per cable per document. *)
      let remaining = List.fold_left (fun pending decision ->
        List.fold_left (fun pending id -> By_cable.remove id pending)
          pending (effect_cables decision)) !skipped effects
      in
      { effects; skipped = By_cable.bindings remaining }
    in
    Some (source, record), finish
  in
  route ~collect ~reach:Every_cable

let step_trigger : step = route ~collect:effects_only ~reach:Every_cable

let step_panel_end ~patch_id : step = route ~collect:effects_only ~reach:(Panel_cables patch_id)

let step_walk_end ~patch_id ~cable_ids : step =
  route ~collect:effects_only ~reach:(Walk_cables { patch_id; cable_ids })
