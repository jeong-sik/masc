type member_status =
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

type gate_reading =
  | Gate_opens
  | Gate_shuts
  | Gate_unread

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
  | Trigger_fusion_deliberate of {
      patch_id : string;
      authority : act_authority;
      preset : Patchbay_first_class.slug;
      graph : Fusion_seat_graph.t option;
      subject_key : string;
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
  | Goal_criterion_reviewed | Verification_verdict _ | Addon_action_completed _
  | Schedule_tick _ | Group_all_idle | Board_post_published
  | Board_comment_published | Board_upvoted | Fusion_settled | Fusion_degraded ->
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
      | Withheld_no_member _
      | Withheld_loop _
      | Withheld_quorum_short _
      | Withheld_gate_unread _
      | Withheld_gate_shut _
      | Passed_on _
      | Trigger_addon_refresh _
      | Trigger_addon_act _
      | Trigger_fusion_deliberate _ ->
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
        | Withheld_no_member _
        | Withheld_loop _
        | Withheld_quorum_short _
        | Withheld_gate_unread _
        | Withheld_gate_shut _
        | Passed_on _
        | Trigger_addon_refresh _
        | Trigger_addon_act _
        | Trigger_fusion_deliberate _ ) as other ->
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

(* The members that already took the event, in name order. Handing the event
   to one of them adds no row: its queue names the row it has. *)
let members_that_took ~took members =
  List.filter_map
    (fun (name, (_ : member_status)) -> if took name then Some name else None)
    members
  |> List.sort String.compare

(* The member that can take one event soonest: the idle ones come first,
   then the busy ones, then the stopped ones. In the first of these that has
   a member, the members stand in name order and the event's id picks one.
   Nothing is remembered between events. *)
let soonest_member ~event_id members =
  let named wanted =
    List.filter_map
      (fun (name, status) -> if wanted status then Some name else None)
      members
    |> List.sort String.compare
  in
  let idle =
    named (function
      | Member_idle -> true
      | Member_busy | Member_stopped -> false)
  in
  let busy =
    named (function
      | Member_busy -> true
      | Member_idle | Member_stopped -> false)
  in
  let stopped =
    named (function
      | Member_stopped -> true
      | Member_idle | Member_busy -> false)
  in
  let pool =
    match (idle, busy) with
    | _ :: _, _ -> idle
    | [], _ :: _ -> busy
    | [], [] -> stopped
  in
  match pool with
  | [] -> None
  | _ :: _ ->
      List.nth_opt pool (event_index ~event_id ~size:(List.length pool))

(* The member a group hands one event to. A member that already took the
   event keeps it, whatever its standing: a source that hands its row over
   again, as an outbox does after a restart, then reaches the member it
   reached before, and no second member is told. The row that member holds
   is what makes it busy, so its standing alone would send the event on to
   another. With no such member it is the one that can take the event
   soonest. *)
let chosen_member ~event_id ~took members =
  match members_that_took ~took members with
  | holder :: (_ : string list) -> Some holder
  | [] -> soonest_member ~event_id members

(* The members a quorum hands one event to: [required] of them, each once.
   The members that already took the event come first, as in
   [chosen_member], so an event routed again names the members it named
   before. Then those that can take it soonest. Within one standing the
   members stand in name order, turned by the event's id so that events
   spread over them. Nothing is remembered between events. *)
let quorum_members ~event_id ~took ~required members =
  let holders = members_that_took ~took members in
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
  let soonest_first =
    standing (function
      | Member_idle -> true
      | Member_busy | Member_stopped -> false)
    @ standing (function
        | Member_busy -> true
        | Member_idle | Member_stopped -> false)
    @ standing (function
        | Member_stopped -> true
        | Member_idle | Member_busy -> false)
  in
  let others =
    List.filter
      (fun name -> not (List.exists (String.equal name) holders))
      soonest_first
  in
  List.filteri (fun at (_ : string) -> at < required) (holders @ others)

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
  "patchbay:" ^ Agent_core_sha256.(digest_string (Buffer.contents buf) |> to_hex)

let step_trigger ~patches ~rosters ~owner_of_subject ~eval_gate
    ?(operator_patch_only = fun (_ : string) -> false)
    ?(took = fun (_ : string) -> false)
    ?(goal_links = Patchbay_signal.Goal_links_read)
    (envelope : Patchbay_signal.trigger_envelope) =
  let can_wake (patch : Patchbay_toml.patch_doc) name =
    Patchbay_loop_laws.Recipients.allowed patch.operator_authority
      (fun () -> operator_patch_only name)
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
  (* [passed] is the utilities the event went through on its way to
     [cable]. *)
  let rec deliver_cable ~passed ~(patch : Patchbay_toml.patch_doc)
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
          operator_authority = patch.operator_authority;
        }
    in
    let withheld_from keeper_name =
      Withheld_from_keeper
        {
          keeper_name;
          patch_id = patch.id;
          cable_id = cable.id;
          ends = Patchbay_signal.ends_of_cable cable;
          wake = cable.wake;
          envelope = env;
        }
    in
    match cable.to_jack.target with
    | Patchbay_first_class.Mod_keeper keeper_name -> (
        match cable.to_jack.port with
        | Patchbay_first_class.In_keeper_inbox ->
            let excluded =
              cable.exclude_actor
              &&
              match env.actor with
              | Some a -> String.equal a keeper_name
              | None -> false
            in
            if excluded then []
            else if
              not (can_wake patch keeper_name)
            then [ withheld_from keeper_name ]
            else [ wake_for keeper_name ]
        | Patchbay_first_class.In_group_dispatch_one
        | Patchbay_first_class.In_group_route_owner
        | Patchbay_first_class.In_group_broadcast
        | Patchbay_first_class.In_group_quorum _
        | Patchbay_first_class.In_addon_refresh
        | Patchbay_first_class.In_addon_act _
        | Patchbay_first_class.In_fusion_deliberate
        | Patchbay_first_class.In_utility_trigger
        | Patchbay_first_class.In_walk_run ->
            [])
    | Patchbay_first_class.Mod_group gid -> (
        let members = find_roster rosters gid in
        (* A member that takes rows only from operator patches is no member
           for a patch that does not declare the authority. *)
        let admitted, withheld =
          if patch.operator_authority then
            (members, [])
          else
            List.partition
              (fun (name, _) -> can_wake patch name)
              members
        in
        let eligible =
          eligible_members ~exclude_actor:cable.exclude_actor ~actor:env.actor
            admitted
        in
        let no_member =
          Withheld_no_member
            {
              patch_id = patch.id;
              cable_id = cable.id;
              ends = Patchbay_signal.ends_of_cable cable;
              envelope = env;
            }
        in
        let withheld_eligible =
          eligible_members ~exclude_actor:cable.exclude_actor ~actor:env.actor
            withheld
        in
        (* One member takes the event. When none can take a row from this
           patch, the member the event would have gone to is named, so the
           record says why nothing was delivered. With [exclude_actor] the
           only member may be the one that made the event: the cable then
           delivers nothing, as a cable into that Keeper's own inbox does. *)
        let hand_to_one () =
          match chosen_member ~event_id:env.event_id ~took eligible with
          | Some keeper_name -> [ wake_for keeper_name ]
          | None -> (
              match
                chosen_member ~event_id:env.event_id ~took withheld_eligible
              with
              | Some keeper_name -> [ withheld_from keeper_name ]
              | None -> ( match members with [] -> [ no_member ] | _ :: _ -> []))
        in
        let is_named owner (member, (_ : member_status)) =
          String.equal member owner
        in
        match cable.to_jack.port with
        | Patchbay_first_class.In_group_dispatch_one -> hand_to_one ()
        | Patchbay_first_class.In_group_route_owner -> (
            match owner_of_subject ~subject_key:env.subject_key with
            | Some owner when List.exists (is_named owner) eligible ->
                [ wake_for owner ]
            | Some owner when List.exists (is_named owner) withheld_eligible ->
                (* The event is the owner's. The owner takes no row from this
                   patch, and no other member is told in its place. *)
                [ withheld_from owner ]
            | Some _ | None -> hand_to_one ())
        | Patchbay_first_class.In_group_broadcast -> (
            match members with
            | [] -> [ no_member ]
            | _ :: _ ->
                List.map (fun (keeper_name, _) -> wake_for keeper_name) eligible
                @ List.map
                    (fun (keeper_name, _) -> withheld_from keeper_name)
                    withheld_eligible)
        | Patchbay_first_class.In_group_quorum required -> (
            match members with
            | [] -> [ no_member ]
            | _ :: _ ->
                let available = List.length eligible in
                if available < required then
                  [
                    Withheld_quorum_short
                      {
                        patch_id = patch.id;
                        cable_id = cable.id;
                        ends = Patchbay_signal.ends_of_cable cable;
                        required;
                        available;
                        envelope = env;
                      };
                  ]
                else
                  List.map wake_for
                    (quorum_members ~event_id:env.event_id ~took ~required
                       eligible))
        | Patchbay_first_class.In_keeper_inbox
        | Patchbay_first_class.In_addon_refresh
        | Patchbay_first_class.In_addon_act _
        | Patchbay_first_class.In_fusion_deliberate
        | Patchbay_first_class.In_utility_trigger
        | Patchbay_first_class.In_walk_run ->
            [])
    | Patchbay_first_class.Mod_addon { run_id; installation_id } -> (
        match cable.to_jack.port with
        | Patchbay_first_class.In_addon_refresh ->
            [
              Trigger_addon_refresh
                {
                  patch_id = patch.id;
                  run_id;
                  installation_id;
                  envelope = env;
                  cable_id = cable.id;
                  ends = Patchbay_signal.ends_of_cable cable;
                };
            ]
        | Patchbay_first_class.In_addon_act action_id ->
            if not patch.operator_authority then []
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
        | Patchbay_first_class.In_fusion_deliberate
        | Patchbay_first_class.In_utility_trigger
        | Patchbay_first_class.In_walk_run ->
            [])
    | Patchbay_first_class.Mod_fusion preset -> (
        match cable.to_jack.port with
        | Patchbay_first_class.In_fusion_deliberate ->
            if not patch.operator_authority then []
            else
              [
                Trigger_fusion_deliberate
                  {
                    patch_id = patch.id;
                    authority = Operator_declared;
                    preset;
                    graph =
                      Patchbay_fusion_wiring.of_patch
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
        | Patchbay_first_class.In_walk_run ->
            [])
    (* A Gate or a Switch delivers nothing itself. It passes the same event
       on to the cables that leave it in the same patch, each with its own
       filter and gate, and the cable into it says that the event went on, or
       why it did not. A utility is passed once on a way. A Fusion seat only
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
                    pass_cable ~passed:(utility :: passed) ~patch next env)
                  (List.filter
                     (fun (next : Patchbay_signal.cable) ->
                       Patchbay_first_class.equal_module_addr
                         next.from_jack.owner
                         (Patchbay_first_class.Mod_utility utility)
                       && Patchbay_first_class.equal_out_port
                            next.from_jack.port port)
                     patch.cables)
              in
              let passed_on =
                Passed_on
                  {
                    patch_id = patch.id;
                    cable_id = cable.id;
                    ends = Patchbay_signal.ends_of_cable cable;
                    envelope = env;
                  }
              in
              match
                List.find_opt
                  (fun ((id : Patchbay_first_class.slug),
                        (_ : Patchbay_signal.utility_spec)) ->
                    Patchbay_first_class.equal_slug id utility)
                  patch.utilities
              with
              | Some ((_ : Patchbay_first_class.slug), `Gate condition) -> (
                  match eval_gate condition with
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
                          Patchbay_signal.read_filter ~goal_links when_ env ))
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
                      some_branch (function
                        | Patchbay_signal.Filter_needs_goal_links -> true
                        | Patchbay_signal.Filter_passes
                        | Patchbay_signal.Filter_stops ->
                            false)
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
                        | Patchbay_signal.Filter_needs_goal_links
                        | Patchbay_signal.Filter_stops ->
                            [])
                      readings
              | Some
                  ( (_ : Patchbay_first_class.slug),
                    `Fusion_seat (_ : Patchbay_signal.fusion_seat) )
              | None ->
                  [])
        | Patchbay_first_class.In_keeper_inbox
        | Patchbay_first_class.In_group_dispatch_one
        | Patchbay_first_class.In_group_route_owner
        | Patchbay_first_class.In_group_broadcast
        | Patchbay_first_class.In_group_quorum _
        | Patchbay_first_class.In_addon_refresh
        | Patchbay_first_class.In_addon_act _
        | Patchbay_first_class.In_fusion_deliberate
        | Patchbay_first_class.In_walk_run ->
            [])
    (* Placeholder: a walk delivers nothing until the walk owner and its
       receipt store land (RFC a-patch-cable-runs-a-named-keeper-walk §6
       layer 1). Until then [Patchbay_signal.validate_graph] refuses a cable
       into a walk's in.run as [Walk_not_running]. *)
    | Patchbay_first_class.Mod_walk _ -> []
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
  and pass_cable ~passed ~(patch : Patchbay_toml.patch_doc)
      (cable : Patchbay_signal.cable)
      (env : Patchbay_signal.trigger_envelope) =
    match Patchbay_signal.read_filter ~goal_links cable.filter env with
    | Patchbay_signal.Filter_stops -> []
    | Patchbay_signal.Filter_needs_goal_links ->
        [
          Withheld_goal_links_unread
            {
              patch_id = patch.id;
              cable_id = cable.id;
              ends = Patchbay_signal.ends_of_cable cable;
              envelope = env;
            };
        ]
    | Patchbay_signal.Filter_passes -> (
        match
          match cable.gate with
          | None -> Gate_opens
          | Some condition -> eval_gate condition
        with
        | Gate_opens -> deliver_cable ~passed ~patch cable env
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
  in
  let heard_addrs = heard_at ~rosters envelope in
  (* A schedule tick is for one Keeper: only a cable into that Keeper's inbox
     takes it. *)
  let takes_tick (cable : Patchbay_signal.cable) =
    match Patchbay_signal.schedule_tick_of_fact envelope.fact with
    | None -> true
    | Some (keeper_name, (_ : string)) ->
        Patchbay_first_class.equal_in_port cable.to_jack.port
          Patchbay_first_class.In_keeper_inbox
        && Patchbay_first_class.equal_module_addr cable.to_jack.target
             (Patchbay_first_class.Mod_keeper keeper_name)
  in
  let rings (cable : Patchbay_signal.cable) =
    List.exists
      (Patchbay_first_class.equal_module_addr cable.from_jack.owner)
      heard_addrs
    && Patchbay_signal.out_port_matches_fact cable.from_jack.port envelope.fact
    && takes_tick cable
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
                { patch_id; run_id; installation_id; envelope; cable_id; ends }
              as effect_ ->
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
            | ( Withheld_from_keeper _
              | Withheld_goal_links_unread _
              | Withheld_no_member _
              | Withheld_loop _
              | Withheld_quorum_short _
              | Withheld_gate_unread _
              | Withheld_gate_shut _
              | Passed_on _
              | Trigger_fusion_deliberate _ ) as effect_ ->
                effect_)
          effects
  in
  List.concat_map
    (fun (patch : Patchbay_toml.patch_doc) ->
      List.concat_map
        (fun cable ->
          keep_back_loops (pass_cable ~passed:[] ~patch cable envelope))
        (List.filter rings patch.cables))
    enabled_patches
  |> merge_wake_effects
