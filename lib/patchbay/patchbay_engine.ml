type member_status =
  | Member_idle
  | Member_busy

type group_roster = {
  group_id : Patchbay_first_class.slug;
  members : (string * member_status) list;
}

type cable_endpoints = Patchbay_first_class.out_jack * Patchbay_first_class.in_jack
(** The two jacks at selection, independent of later edits to either end. *)

type group_inbox_item = {
  item_id : string;
  endpoints : cable_endpoints option;
  patch_id : string;
  group_id : Patchbay_first_class.slug;
  envelope : Patchbay_signal.trigger_envelope;
  wake : Patchbay_first_class.wake_mode;
  exclude_actor : string option;
  cable_id : string;
}

type act_authority =
  | Operator_declared

type cable_ref = { ref_patch_id : string; ref_cable_id : string }

type wake_receipt = {
  steer : bool;
  primary : cable_ref;
  also_via : cable_ref list;
  active_via : cable_ref list;
  event : Patchbay_signal.trigger_envelope;
}

type keeper_wake = {
  endpoints : cable_endpoints option;
  keeper_name : string;
  wake : Patchbay_first_class.wake_mode;
  envelope : Patchbay_signal.trigger_envelope;
  patch_id : string;
  cable_id : string;
  also_via : cable_ref list;
  active_via : cable_ref list;
}

let cable_of_wake (wake : keeper_wake) =
  { ref_patch_id = wake.patch_id; ref_cable_id = wake.cable_id }

let receipt_of_wake (wake : keeper_wake) =
  { steer = Patchbay_wake_laws.Delivery.cue wake.wake;
    primary = cable_of_wake wake; also_via = wake.also_via; active_via = wake.active_via; event = wake.envelope }

let addon_output (event : Patchbay_signal.trigger_envelope) =
  match event.fact with
  | Addon_output_committed { output_id } ->
      Option.map (fun installation_id -> installation_id, output_id)
        (Patchbay_first_class.addon_installation_id event.source)
  | Tool_called _ | Tool_succeeded _ | Tool_failed _ | Turn_closed
  | Task_submitted | Task_created | Task_transitioned _ | Goal_phase_changed _
  | Goal_criterion_reviewed | Verification_verdict _ | Addon_action_completed _
  | Fusion_finished _ | Schedule_tick _ | Group_all_idle | Patch_stalled _ | Barrier_released _ -> None

let steering_output (receipt : wake_receipt) =
  Patchbay_wake_laws.Cue.marked receipt.steer (addon_output receipt.event)

let roots_of_event (event : Patchbay_signal.trigger_envelope) =
  match event.causes with
  | _ :: _ as roots -> roots
  | [] ->
      [ { Patchbay_signal.root_event_id = event.event_id;
          revision_digest = Patchbay_signal.envelope_revision_digest event; visits = [] } ]

let admitted_causes ~keeper_name ~active (receipt : wake_receipt) =
  let roots = roots_of_event receipt.event in
  if not active then roots else
    let visits = List.map (fun cable ->
        { Patchbay_signal.patch_id = cable.ref_patch_id;
          cable_id = cable.ref_cable_id; recipient = Keeper_visit keeper_name })
        (receipt.primary :: receipt.active_via) in
    List.map (fun (root : Patchbay_signal.causal_root) ->
        { root with visits = List.sort_uniq Stdlib.compare (root.visits @ visits) }) roots
    |> List.sort_uniq Stdlib.compare

type dispatched_effect =
  | Wake_keeper of keeper_wake
  | Enqueued_group_inbox of group_inbox_item
  | Emit_derived_trigger of Patchbay_signal.trigger_envelope
  | Quorum_understaffed of {
      group_id : Patchbay_first_class.slug;
      required : int;
      eligible : int;
      cable_id : string;
    }
  | Trigger_addon_refresh of {
      patch_id : string;
      run_id : string;
      installation_id : string;
      envelope : Patchbay_signal.trigger_envelope;
      endpoints : cable_endpoints;
      cable_id : string;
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
      endpoints : cable_endpoints;
      cable_id : string;
    }
  | Trigger_fusion_deliberate of {
      patch_id : string;
      authority : act_authority;
      preset : Patchbay_first_class.slug;
      graph : Fusion_seat_graph.t option;
      subject_key : string;
      revision_digest : string;
      envelope : Patchbay_signal.trigger_envelope;
      endpoints : cable_endpoints;
      cable_id : string;
    }

type evidence_recipient = Public_input | Unregistered_recipient | Recipient of string

type addon_executor = Package_action of string | Webhook_action of string | Unverified_action

type addon_act_hold =
  | Authority_unverified
  | Authority_unavailable
  | Authority_changed
  | Worker_not_ready
  | Request_target_conflict

type delivery_target =
  | Keeper of {
      name : string; wake : Patchbay_first_class.wake_mode; also_via : cable_ref list;
      active_via : cable_ref list; due_at : float option; evidence_recipient : evidence_recipient;
    }
  | Addon_refresh of { run_id : string; installation_id : string }
  | Addon_observation of { run_id : string; installation_id : string; instance_id : string }
  | Addon_act of {
      authority : act_authority; run_id : string; installation_id : string;
      action_id : string; request_id : string; revision_digest : string; executor : addon_executor;
    }
  | Fusion of { authority : act_authority; preset : Patchbay_first_class.slug; graph : Fusion_seat_graph.t option; revision_digest : string }

type delivery_status =
  | Ready
  | Addon_act_held of addon_act_hold
  | Receiver_refused of string
  | Awaiting_receipt of string
  | Outcome_unknown of string

type pending_delivery = {
  id : int;
  planned_at : float;
  endpoints : cable_endpoints option;
  primary : cable_ref;
  event : Patchbay_signal.trigger_envelope;
  target : delivery_target;
  status : delivery_status;
}

type group_idle_check = {
  close_id : string;
  keeper : string;
  group : Patchbay_first_class.slug;
}
type source_owner = Owner_in_backlog | Owner_at_event of string option
type source_order =
  | Independent_source
  | Requested_addon_output
  | Commits_task of int
  | Commits_turn_task of { revision : int; turn_ref : string }
  | Follows_task of int
type pending_source = {
  sequence : int;
  order : source_order;
  required_board : Board_work_ref.t list;
  required_measurements : Patchbay_causes.Measurement.t list;
  code_turn_ref : string option;
  idle_check : group_idle_check option;
  observed_at : float;
  owner : source_owner;
  envelope : Patchbay_signal.trigger_envelope;
}

type goal_replay = New_event | Already_routed | Identity_conflict

module Delivery_map = Map.Make (Int)

module Scoped_key = struct
  type t = string * string * string

  let compare (p1, a1, b1) (p2, a2, b2) =
    let cp = String.compare p1 p2 in
    if cp <> 0 then
      cp
    else
      let ca = String.compare a1 a2 in
      if ca <> 0 then ca else String.compare b1 b2
end

module Scoped_map = Map.Make (Scoped_key)

module Cable_key = struct
  type t = string * string

  let compare (p1, c1) (p2, c2) =
    let cp = String.compare p1 p2 in
    if cp <> 0 then cp else String.compare c1 c2
end

module Cable_map = Map.Make (Cable_key)

(* [wiring] is the jack pair the recorded input travelled. [None] is a record
   read from a state written before the pair was kept; it is shown on any
   wiring, as it was then. *)
type cable_activity_entry = {
  wiring : cable_endpoints option;
  subject_key : string;
  digest : string;
  fired_at : float option;
}

type cable_activity_reading =
  | Activity_unrecorded
  | Activity_on_wiring of {
      subject_key : string;
      digest : string;
      fired_at : float option;
    }
  | Activity_on_other_wiring

module Group_key = struct
  type t = Patchbay_first_class.slug

  let compare = Patchbay_first_class.compare_slug
end

module Group_map = Map.Make (Group_key)

type join_subject =
  | Referenced_subject of Patchbay_first_class.payload_ref_kind * string
  | Output_revision of { output_id : string; revision_digest : string }
  | Named_subject of string
  | Event_occurrence of { event_id : string; subject_key : string }

let subject_pointer (env : Patchbay_signal.trigger_envelope) =
  let open Patchbay_signal in
  let named ~kind =
    List.find_opt (fun (pointer : Patchbay_first_class.payload_ref) ->
        String.equal pointer.id env.subject_key
        && (match kind with
            | Some kind -> Patchbay_first_class.equal_payload_ref_kind pointer.kind kind
            | None -> true))
      env.refs
  in
  match env.fact with
  | Fusion_finished {subject;_} -> subject
  | Task_submitted | Task_created | Task_transitioned _ | Verification_verdict _ ->
      named ~kind:(Some Patchbay_first_class.Task_ref)
  | Goal_phase_changed _ | Goal_criterion_reviewed -> named ~kind:(Some Patchbay_first_class.Goal_ref)
  | Turn_closed | Group_all_idle | Tool_called _ | Tool_succeeded _ | Tool_failed _
  | Addon_output_committed _ | Schedule_tick _ -> named ~kind:None
  | Addon_action_completed _ ->
      (* The producer prepends its own output. Even an identical textual
         ID cannot turn that new output into the original business input. *)
      (match env.refs with
       | [_output; input] when String.equal input.id env.subject_key -> Some input
       | _ -> None)
  | Patch_stalled (Some subject) | Barrier_released (Some subject) -> Some subject
  | Patch_stalled None | Barrier_released None ->
      (* A derived signal can also name a public ref. Only an unambiguous
         pointer can identify its subject without separate correlation. *)
      (match List.filter (fun (p : Patchbay_first_class.payload_ref) ->
               String.equal p.id env.subject_key) env.refs with
       | [subject] -> Some subject
       | _ -> None)

let input_matches_subject (event : Patchbay_signal.trigger_envelope) input =
  match subject_pointer event with
  | Some pointer ->
      String.equal pointer.id event.subject_key && Patchbay_frozen_input.matches_ref input pointer
  | None -> false

let input_matches_event (event : Patchbay_signal.trigger_envelope) input =
  List.exists (Patchbay_frozen_input.matches_ref input) event.refs || input_matches_subject event input

let join_subject (env : Patchbay_signal.trigger_envelope) =
  let open Patchbay_signal in
  let reference kind = Referenced_subject (kind, env.subject_key) in
  let pointed () =
    Option.map (fun (pointer : Patchbay_first_class.payload_ref) ->
      match pointer.kind with
      | Addon_output_ref ->
          (* A webhook's revision includes the authenticated occurrence ID.
             Its asynchronous answer carries this pointer independently of
             the new result ID, including after a restart. *)
          Output_revision { output_id = pointer.id; revision_digest = pointer.revision_digest }
      | Task_ref | Goal_ref | Verification_ref | Board_post_ref | Fusion_run_ref
      | Schedule_occurrence_ref -> reference pointer.kind)
      (subject_pointer env)
  in
  match env.fact with
  | Task_submitted | Task_created | Task_transitioned _ | Verification_verdict _ ->
      reference Patchbay_first_class.Task_ref
  | Goal_phase_changed _ | Goal_criterion_reviewed -> reference Patchbay_first_class.Goal_ref
  | Turn_closed | Group_all_idle | Tool_called _ | Tool_succeeded _ | Tool_failed _ ->
      (match pointed () with
       | Some subject -> subject
       | None -> Event_occurrence { event_id = env.event_id; subject_key = env.subject_key })
  | Fusion_finished _ | Addon_output_committed _ | Addon_action_completed _
  | Patch_stalled _ | Barrier_released _ | Schedule_tick _ ->
      (match pointed () with
       | Some subject -> subject
       | None -> Named_subject env.subject_key)

let subject_label = function
  | Referenced_subject (kind, id) -> Patchbay_first_class.payload_ref_kind_to_string kind ^ ":" ^ id
  | Output_revision {output_id; revision_digest} ->
      Printf.sprintf "addon_output:%s@%s" output_id revision_digest
  | Named_subject name -> name
  | Event_occurrence { event_id; _ } -> "event:" ^ event_id

module Join_map = Map.Make (struct
  type t = string * string * join_subject
  let compare = Stdlib.compare
end)

type submission_sample = { identity : string; recipients : string list }

(* Each declared Goal phase has its own reading on an all/phase_changed
   cable. A neighbouring phase cannot overwrite the last input of this one. *)
type held_input = {
  latest_revision : string;
  goal_phases : (Patchbay_signal.goal_phase * string) list;
  submission : submission_sample option;
}

module Code_map = Map.Make (String)

type pending_code_source = {
  source_event_id : string;
  required_task : int option;
  required_board : Board_work_ref.t list;
  required_measurements : Patchbay_causes.Measurement.t list;
  observed_at : float;
  envelope : Patchbay_signal.trigger_envelope;
  source : Patchbay_code_obligation.t;
}

type code_turn = {
  close_routed : bool;
  observed_roots : Patchbay_signal.causal_root list;
}

module Input_map = Map.Make (String)

type schedule_wake = {
  primary_cable : cable_ref;
  other_cables : cable_ref list;
  active_cables : cable_ref list;
  wake_at : float;
}

type schedule_decision = Tick_only | Wake_scheduled_keeper of schedule_wake

type terminal_source = { event : Patchbay_signal.trigger_envelope; routed_deliveries : int list option }

type state = {
  terminal_sources : terminal_source Code_map.t;
  code_turns : code_turn Code_map.t;
  code_sources : pending_code_source Code_map.t;
  sources : pending_source Delivery_map.t;
  task_outputs : string Cable_map.t;
  last_task_input : (int * string) option;
  last_task_creation : (int * string) option;
  routed_task_sequence : int;
  inputs : Patchbay_frozen_input.t list Input_map.t;
  last_goal_event : Patchbay_signal.trigger_envelope option;
  last_schedule_occurrences : (string * schedule_decision) Code_map.t;
  last_webhook_receipt : string option;
  addon_observations : (int * string) Code_map.t;
  deliveries : pending_delivery Delivery_map.t;
  join_arrivals : (string * Patchbay_signal.trigger_envelope) list Join_map.t;
  sample_hold_digests : held_input Scoped_map.t;
  stall_announcements : string Scoped_map.t;
  cable_activity : cable_activity_entry Cable_map.t;
  group_rr_cursor : int Group_map.t;
  group_inboxes : group_inbox_item list Group_map.t;
  next_seq : int;
}

let empty_state =
  {
    terminal_sources = Code_map.empty;
    code_turns = Code_map.empty;
    code_sources = Code_map.empty;
    sources = Delivery_map.empty;
    task_outputs = Cable_map.empty;
    last_task_input = None;
    last_task_creation = None;
    routed_task_sequence = 0;
    inputs = Input_map.empty;
    last_goal_event = None;
    last_schedule_occurrences = Code_map.empty;
    last_webhook_receipt = None;
    addon_observations = Code_map.empty;
    deliveries = Delivery_map.empty;
    join_arrivals = Join_map.empty;
    sample_hold_digests = Scoped_map.empty;
    stall_announcements = Scoped_map.empty;
    cable_activity = Cable_map.empty;
    group_rr_cursor = Group_map.empty;
    group_inboxes = Group_map.empty;
    next_seq = 1;
  }

let pending_code_sources st = Code_map.bindings st.code_sources |> List.map snd
let find_code_source st ~source_event_id = Code_map.find_opt source_event_id st.code_sources
let park_code_source st row =
  {st with code_sources = Code_map.add row.source_event_id row st.code_sources}
let remove_code_source st ~source_event_id =
  {st with code_sources = Code_map.remove source_event_id st.code_sources}

let find_join_slots ~patches ~patch_id ~utility_id =
  let rec scan_patches = function
    | [] -> None
    | (p : Patchbay_toml.patch_doc) :: rest ->
        if (not p.enabled) || not (String.equal p.id patch_id) then
          scan_patches rest
        else (
          match List.assoc_opt utility_id p.utilities with
          | Some (`Join slots) -> Some slots
          | Some (`Gate _) | Some (`Switch _) | Some (`Fusion_seat _) | None -> scan_patches rest)
  in
  scan_patches patches

let active_joins st =
  Join_map.bindings st.join_arrivals
  |> List.map (fun ((patch_id, utility_id, subject), arrivals) ->
      patch_id, utility_id, subject_label subject, (List.map fst arrivals |> List.sort String.compare))

let join_progress ~patches st ~patch_id ~utility_id ~subject =
  match find_join_slots ~patches ~patch_id ~utility_id with
  | None -> (0, 0)
  | Some slots ->
      let total = List.length slots in
      let arrivals =
        Option.value
          (Join_map.find_opt
             (patch_id, Patchbay_first_class.slug_to_string utility_id, subject)
             st.join_arrivals)
          ~default:[]
      in
      let arrived =
        List.fold_left
          (fun acc slot ->
            if List.exists (fun (s, _) -> String.equal s slot) arrivals then
              acc + 1
            else
              acc)
          0 slots
      in
      (arrived, total)

let group_inbox st ~group_id =
  Option.value (Group_map.find_opt group_id st.group_inboxes) ~default:[]

let last_sample_hold_digest st ~patch_id ~cable_id ~subject_key =
  Option.map (fun held -> held.latest_revision)
    (Scoped_map.find_opt (patch_id, cable_id, subject_key) st.sample_hold_digests)

let cable_last_activity st ~patch_id ~cable_id =
  match Cable_map.find_opt (patch_id, cable_id) st.cable_activity with
  | None -> None
  | Some entry -> Some (entry.subject_key, entry.digest, entry.fired_at)

let equal_cable_endpoints
    ((from_a, to_a) : cable_endpoints) ((from_b, to_b) : cable_endpoints) =
  let open Patchbay_first_class in
  equal_module_addr from_a.owner from_b.owner
  && equal_out_port from_a.port from_b.port
  && equal_module_addr to_a.target to_b.target
  && equal_in_port to_a.port to_b.port

let cable_activity_on_wiring st ~patch_id ~(cable : Patchbay_signal.cable) =
  match Cable_map.find_opt (patch_id, cable.id) st.cable_activity with
  | None -> Activity_unrecorded
  | Some { wiring; subject_key; digest; fired_at } ->
      let current = (cable.from_jack, cable.to_jack) in
      (match wiring with
       | Some recorded when not (equal_cable_endpoints recorded current) ->
           Activity_on_other_wiring
       | Some _ | None -> Activity_on_wiring { subject_key; digest; fired_at })

let alloc_seq st = (st.next_seq, { st with next_seq = st.next_seq + 1 })

let remember_task_output st ~keeper_name ~task_id ~revision_digest =
  let key = keeper_name, task_id in
  match Cable_map.find_opt key st.task_outputs with
  | Some previous when String.equal previous revision_digest -> st, false
  | None | Some _ -> { st with task_outputs = Cable_map.add key revision_digest st.task_outputs }, true

let same_root (left : Patchbay_signal.causal_root) (right : Patchbay_signal.causal_root) =
  String.equal left.root_event_id right.root_event_id
  && String.equal left.revision_digest right.revision_digest

let identity_of_root (root : Patchbay_signal.causal_root) =
  root.root_event_id, root.revision_digest

let active_roots_digest (env : Patchbay_signal.trigger_envelope) =
  let ids = List.map identity_of_root env.causes |> List.sort_uniq Stdlib.compare in
  let rows = List.map (fun (id, revision) -> `List [`String id; `String revision]) ids in
  Agent_core_sha256.(digest_string (Yojson.Safe.to_string (`List rows)) |> to_hex)

(* A submitter can repeat a submission before any receiver has returned
   its receipt. Keep only this cable's current submission and the actual
   Keepers selected for these roots. A new cause replaces this reading. *)
let submission_identity (env : Patchbay_signal.trigger_envelope) =
  if env.causes = [] || not (Patchbay_signal.out_port_matches_fact
      Patchbay_first_class.Out_task_submitted env.fact) then None
  else Some (Patchbay_task_input.Revision.sha256_hex_parts
      [Patchbay_signal.envelope_revision_digest env; active_roots_digest env])

let submission_with_visits st ~patch_id ~cable_id (env : Patchbay_signal.trigger_envelope) =
  match Scoped_map.find_opt (patch_id,cable_id,env.subject_key) st.sample_hold_digests with
  | Some {submission=Some {identity;recipients=(_::_ as recipients)};_}
    when submission_identity env = Some identity ->
      let visits = List.map (fun keeper ->
        {Patchbay_signal.patch_id; cable_id; recipient=Keeper_visit keeper}) recipients in
      let causes = List.map (fun (root:Patchbay_signal.causal_root) ->
        {root with visits=List.sort_uniq Stdlib.compare (visits @ root.visits)}) env.causes in
      {env with causes=Patchbay_signal.merge_causal_roots causes}
  | Some _ | None -> env

let reserve_submission_delivery st (wake:keeper_wake) =
  if wake.wake = Patchbay_first_class.Wake_carry then st else
  match submission_identity wake.envelope with
  | None -> st
  | Some identity ->
      let reserve samples cable =
        let key = cable.ref_patch_id,cable.ref_cable_id,wake.envelope.subject_key in
        match Scoped_map.find_opt key samples with
        | Some ({submission=Some current;_} as held) when String.equal current.identity identity ->
            let recipients = List.sort_uniq String.compare (wake.keeper_name :: current.recipients) in
            Scoped_map.add key {held with submission=Some {identity;recipients}} samples
        | None | Some _ -> samples in
      let sample_hold_digests = List.fold_left reserve st.sample_hold_digests
          (cable_of_wake wake :: wake.active_via) in
      {st with sample_hold_digests}

(* Only roots already present in this input acquire visits. Separate work
   entering through the same cable remains an independent delivery. *)
let inherit_visits roots learned =
  let shared = List.filter (fun root -> List.exists (same_root root) roots) learned in
  match shared with
  | [] -> roots
  | _ :: _ -> Patchbay_signal.merge_causal_roots (roots @ shared)

let envelope_with_reserved_visits st (env : Patchbay_signal.trigger_envelope) =
  if env.causes = [] || Code_map.is_empty st.code_turns then env else
  let causes = Code_map.fold (fun _ turn roots -> inherit_visits roots turn.observed_roots)
      st.code_turns env.causes in
  { env with causes }

let register_code_source st ~code_turn_ref (env : Patchbay_signal.trigger_envelope) =
  match code_turn_ref with
  | None -> st
  | Some key ->
      let update old =
        let turn = Option.value ~default:{close_routed=false; observed_roots=[]} old in
        Some {turn with observed_roots=Patchbay_signal.merge_causal_roots
          (turn.observed_roots @ env.causes)} in
      {st with code_turns=Code_map.update key update st.code_turns}

let reserve_code_delivery st (wake : keeper_wake) =
  if Code_map.is_empty st.code_turns || wake.wake = Patchbay_first_class.Wake_carry then st
  else
    let receipt = receipt_of_wake wake in
    let visits = admitted_causes ~keeper_name:wake.keeper_name ~active:true receipt in
    let code_turns = Code_map.map (fun turn ->
      {turn with observed_roots = inherit_visits turn.observed_roots visits}) st.code_turns in
    {st with code_turns}

let retire_closed_code_turns st =
  if Code_map.is_empty st.code_turns then st else
  let outstanding key turn =
    let refers (env : Patchbay_signal.trigger_envelope) =
      List.exists (fun root -> List.exists (same_root root) turn.observed_roots) env.causes in
    not turn.close_routed
    || Delivery_map.exists (fun _ (source : pending_source) -> source.code_turn_ref = Some key) st.sources
    || Code_map.exists (fun _ (row : pending_code_source) ->
           String.equal row.source.descriptor.turn_ref key) st.code_sources
    || Delivery_map.exists (fun _ (row : pending_delivery) -> refers row.event) st.deliveries
    || Group_map.exists (fun _ items -> List.exists (fun (row : group_inbox_item) -> refers row.envelope) items) st.group_inboxes
    || Join_map.exists (fun _ slots -> List.exists (fun (_, env) -> refers env) slots) st.join_arrivals in
  {st with code_turns=Code_map.filter outstanding st.code_turns}

let insert_source ?idle_check ?(required_measurements=[]) ?(required_board=[]) ?(order=Independent_source) ?code_turn_ref st ~now ~owner envelope =
  let sequence, st = alloc_seq (register_code_source st ~code_turn_ref envelope) in
  let source = { sequence; order; required_measurements; required_board; code_turn_ref; idle_check; observed_at = now; owner; envelope } in
  { st with sources = Delivery_map.add sequence source st.sources }

let enqueue_source ?required_measurements ?required_board ?order ?code_turn_ref st ~now ~owner env =
  insert_source ?required_measurements ?required_board ?order ?code_turn_ref st ~now ~owner env

let retain_inputs st ~(event:Patchbay_signal.trigger_envelope) inputs =
  let ( let* ) = Result.bind in
  let* rows = Patchbay_frozen_input.merge inputs in
  if rows = [] then Ok st
  else if not (List.for_all (input_matches_event event) rows)
  then Error "private input does not belong to the routed occurrence"
  else
    let all = Input_map.fold (fun _ prior acc -> prior @ acc) st.inputs rows in
    let* _ = Patchbay_frozen_input.merge all in
    match Input_map.find_opt event.event_id st.inputs with
    | Some prior when List.equal Patchbay_frozen_input.equal prior rows -> Ok st
    | Some _ -> Error "the source event already holds a different private input"
    | None -> Ok {st with inputs=Input_map.add event.event_id rows st.inputs}

let retain_input st ~(event:Patchbay_signal.trigger_envelope) input =
  if Patchbay_frozen_input.event_id input <> event.event_id
  then Error "private input does not belong to the routed occurrence"
  else retain_inputs st ~event [input]

(* Live custody, removed only after the producer durably acknowledges emission.
   Routing and the actual receiver obligations are committed in the same state. *)
let retain_terminal_source ?(subject_inputs=[]) st ~now (event : Patchbay_signal.trigger_envelope) =
  let ( let* ) = Result.bind in
  if not (Patchbay_signal.is_native_terminal event) then
    Error "native terminal custody requires a confirmed native output"
  else
      (match Code_map.find_opt event.event_id st.terminal_sources with
       | Some row when row.event = event -> Ok st
       | Some _ -> Error "native terminal identity has different evidence"
       | None ->
           let* () =
             if List.for_all (input_matches_subject event) subject_inputs then Ok ()
             else Error "terminal inputs do not match the original subject" in
           let* inputs =
             if Patchbay_signal.is_addon_action_terminal event then
               let* input = Patchbay_addon_input.completion ~event in
               Ok (Patchbay_frozen_input.Addon input :: subject_inputs)
             else Ok subject_inputs in
           let* st = retain_inputs st ~event inputs in
           let queued = Delivery_map.bindings st.sources |> List.filter_map
             (fun (_, (row:pending_source)) ->
               if String.equal row.envelope.event_id event.event_id then Some row.envelope else None) in
           let* next = match queued with
             | [] -> Ok (enqueue_source st ~now ~owner:Owner_in_backlog event)
             | [original] when original = event -> Ok st
             | _ -> Error "native terminal identity conflicts with a queued source" in
           Ok {next with terminal_sources=Code_map.add event.event_id {event;routed_deliveries=None} next.terminal_sources})

let note_terminal_source_routed st ~(event : Patchbay_signal.trigger_envelope) ~(deliveries : pending_delivery list) =
  match Code_map.find_opt event.event_id st.terminal_sources with
  | Some row when row.event = event && row.routed_deliveries = None ->
      let ids = List.map (fun (delivery:pending_delivery) -> delivery.id) deliveries in
      {st with terminal_sources=Code_map.add event.event_id {row with routed_deliveries=Some ids} st.terminal_sources}
  | Some _ | None -> st

let terminal_source_deliveries st ~event_id =
  match Code_map.find_opt event_id st.terminal_sources with
  | None | Some {routed_deliveries=None;_} -> []
  | Some {routed_deliveries=Some ids;_} -> List.filter_map (fun id -> Delivery_map.find_opt id st.deliveries) ids

let terminal_source_ready st ~event_id =
  match Code_map.find_opt event_id st.terminal_sources with
  | Some {routed_deliveries=Some ids;_} -> List.for_all (fun id -> not (Delivery_map.mem id st.deliveries)) ids
  | None | Some {routed_deliveries=None;_} -> false

let ready_terminal_source st ~event_id =
  match Code_map.find_opt event_id st.terminal_sources with
  | Some row when terminal_source_ready st ~event_id -> Some row.event
  | Some _ | None -> None

let ready_terminal_sources ?delivery_id st =
  Code_map.bindings st.terminal_sources |> List.filter_map (fun (event_id,row) ->
    let belongs = match delivery_id,row.routed_deliveries with
      | None,Some _ -> true
      | Some id,Some ids -> List.mem id ids
      | (None | Some _),None -> false in
    if belongs && terminal_source_ready st ~event_id then Some row.event else None)

let forget_terminal_source st ~event_id =
  if terminal_source_ready st ~event_id then {st with terminal_sources=Code_map.remove event_id st.terminal_sources}
  else st

let valid_receipt_digest digest =
  match Agent_core_sha256.consistent_of_hex_opt digest with
  | Some value -> String.equal (Agent_core_sha256.to_hex value) digest
  | None -> false

let enqueue_observation ~order st ~instance_id ~sequence ~observed_at event =
  let ( let* ) = Result.bind in
  let* input = Patchbay_addon_input.observation ~instance_id ~sequence ~event in
  let* st = retain_input st ~event (Patchbay_frozen_input.Addon input) in
  Ok (enqueue_source ~order st ~now:observed_at ~owner:Owner_in_backlog event)

let enqueue_addon_observation = enqueue_observation ~order:Independent_source

let addon_observation_checkpoint st ~instance_id = Code_map.find_opt instance_id st.addon_observations

let accept_addon_observation st ~instance_id ~previous ~sequence ~digest ~observed_at events =
  let checkpoint = addon_observation_checkpoint st ~instance_id in
  if String.trim instance_id="" || sequence <= 0 || not (valid_receipt_digest digest)
     || not (Float.is_finite observed_at) then
    Error "invalid requested Lane output checkpoint"
  else match checkpoint with
  | Some (n, _) when n > sequence -> Ok st
  | Some (n, known) when n=sequence ->
      if known=digest then Ok st else Error "a different requested Lane output occupies this sequence"
  | None | Some _ ->
      if Option.map fst checkpoint <> previous then Error "requested Lane output does not follow its accepted predecessor"
      else
        let ( let* ) = Result.bind in
        let* next = List.fold_left (fun prior event ->
            let* state = prior in
            enqueue_observation ~order:Requested_addon_output state ~instance_id ~sequence ~observed_at event)
            (Ok st) events in
        Ok {next with addon_observations=Code_map.add instance_id (sequence,digest) next.addon_observations}

let accept_webhook_source state ~previous ~receipt ~observed_at event =
  if not (valid_receipt_digest receipt) then Error "invalid webhook receipt digest"
  else if state.last_webhook_receipt = Some receipt then Ok state
  else if state.last_webhook_receipt <> previous then Error "webhook receipt does not follow the admitted predecessor"
  else
    let next = enqueue_source state ~now:observed_at ~owner:Owner_in_backlog event in
    Ok {next with last_webhook_receipt=Some receipt}

let idle_event_id check =
  let identity = `List [`String "group_all_idle"; `String check.close_id; `String check.keeper;
                         `String (Patchbay_first_class.slug_to_string check.group)] in
  "idle:" ^ Agent_core_sha256.(digest_string (Yojson.Safe.to_string identity) |> to_hex)

let pending_idle_checks st = Delivery_map.bindings st.sources |> List.filter_map (fun (_, (r:pending_source)) ->
  match r.idle_check with None -> None | Some _ -> Some r)

let enqueue_idle_check state check ~now ~order ~required_board ~required_measurements ~code_turn_ref
    (close : Patchbay_signal.trigger_envelope) =
  let already_staged (r:pending_source) = match r.idle_check with
    | Some first -> String.equal first.close_id check.close_id && String.equal first.keeper check.keeper
    | None -> false in
  if List.exists already_staged (pending_idle_checks state) then state else
  let event = Patchbay_producer.envelope (Group_all_idle {event_id=idle_event_id check;group_id=check.group}) in
  insert_source ~idle_check:check ~required_measurements ~required_board ~order ?code_turn_ref state ~now
    ~owner:Owner_in_backlog {event with causes=close.causes}

let apply_closed_causes state ~close_id causes =
  let sources = Delivery_map.map (fun (row:pending_source) -> match row.idle_check with
    | Some check when String.equal check.close_id close_id ->
        {row with envelope={row.envelope with causes=Patchbay_signal.merge_causal_roots (row.envelope.causes @ causes)}}
    | Some _ | None -> row) state.sources in
  {state with sources}


let first_source st = Option.map snd (Delivery_map.min_binding_opt st.sources)

let board_witnesses st =
  let pending = Delivery_map.fold (fun _ (source:pending_source) acc ->
    List.rev_append source.required_board acc) st.sources [] in
  Code_map.fold (fun _ (row:pending_code_source) acc ->
    List.rev_append row.required_board acc) st.code_sources pending
  |> List.sort_uniq Stdlib.compare

let resolve_board_witness st (witness : Board_work_ref.t) ~confirmed =
  let root = { Patchbay_signal.root_event_id = Board_work_ref.event_id witness;
               revision_digest = witness.revision; visits = [] } in
  let found = ref false in
  let resolve row required_board (envelope : Patchbay_signal.trigger_envelope) update =
    if not (List.mem witness required_board) then row else begin
      found := true;
      let envelope = if confirmed then
        {envelope with causes = List.sort_uniq Stdlib.compare (root :: envelope.causes)}
        else envelope in
      update (List.filter ((<>) witness) required_board) envelope
    end in
  let sources = Delivery_map.map (fun (row:pending_source) ->
    resolve row row.required_board row.envelope (fun required_board envelope ->
      {row with required_board; envelope})) st.sources in
  let code_sources = Code_map.map (fun (row:pending_code_source) ->
    resolve row row.required_board row.envelope (fun required_board envelope ->
      {row with required_board; envelope})) st.code_sources in
  if !found then {st with sources; code_sources} else st

let measurement_witnesses st =
  Delivery_map.fold (fun _ (source : pending_source) all ->
      List.rev_append source.required_measurements all) st.sources [] |> List.sort_uniq Stdlib.compare

let settle_measurement st ((w : Patchbay_causes.Measurement.t),resolution) =
  let changed = ref false in
  let sources = Delivery_map.map (fun (source : pending_source) ->
    if not (List.mem w source.required_measurements) then source else begin
      changed := true;
      let root = { Patchbay_signal.root_event_id=w.measurement_id; revision_digest=w.revision; visits=[] } in
      let envelope = match resolution with
        | Patchbay_causes.Measurement.Recorded -> {source.envelope with causes=Patchbay_signal.merge_causal_roots (root :: source.envelope.causes)}
        | Aborted -> source.envelope in
      {source with envelope; required_measurements = List.filter ((<>) w) source.required_measurements}
    end) st.sources in
  if !changed then {st with sources} else st

module Source_ids = Set.Make (String)
module Source_numbers = Set.Make (Int)

module Pending_tasks = struct
  module By_actor = Map.Make (struct
    type t = string option
    let compare = Option.compare String.compare
  end)

  type t = {
    revisions : Source_numbers.t;
    earliest : int By_actor.t;
    unscoped : int By_actor.t;
  }

  let of_sources sources =
    let remember actor revision =
      By_actor.update actor (function None -> Some revision | Some old -> Some (min old revision)) in
    Delivery_map.fold (fun _ (row:pending_source) acc ->
      let add revision unscoped =
        { revisions = Source_numbers.add revision acc.revisions;
          earliest = remember row.envelope.actor revision acc.earliest;
          unscoped } in
      match row.order with
      | Commits_task revision -> add revision (remember row.envelope.actor revision acc.unscoped)
      | Commits_turn_task {revision;_} -> add revision acc.unscoped
      | Independent_source | Requested_addon_output | Follows_task _ -> acc)
      sources { revisions=Source_numbers.empty; earliest=By_actor.empty; unscoped=By_actor.empty }

  (* A v3 commit without a turn reference may belong to any turn of
     that actor. Absence of an actor cannot establish independence. *)
  let precedes index actor revision =
    let before n = n < revision in
    let earlier key = Option.fold ~none:false ~some:before (By_actor.find_opt key index) in
    match actor with
    | Some _ -> earlier actor || earlier None
    | None -> By_actor.exists (fun _ n -> before n) index
end

let first_ready_source ?(deferred=[]) st =
  (* Moves enter the engine in backlog order. A later move can route first
     only for another Task and another turn. Thus each turn's last observed
     sequence still covers every earlier move in that turn. The persisted
     maximum alone cannot release a follower while its exact row is held.
     The dependency indexes exist only for this pass over pending rows. *)
  let pending = lazy (Pending_tasks.of_sources st.sources) in
  let deferred = Source_numbers.of_list deferred in
  let rec select tasks turns rows =
    match rows () with
    | Seq.Nil -> None
    | Seq.Cons ((_, (source:pending_source)), rest) ->
      let ready = not (Source_numbers.mem source.sequence deferred)
        && Option.is_none source.idle_check && source.required_board = []
        && source.required_measurements = [] in
      let move ?revision turn =
        let task = source.envelope.subject_key in
        let ambiguous revision =
          let index = Lazy.force pending in
          let earlier = if Option.is_none turn then index.earliest else index.unscoped in
          Pending_tasks.precedes earlier source.envelope.actor revision in
        if ready && not (Source_ids.mem task tasks)
           && not (Option.fold ~none:false ~some:(fun id -> Source_ids.mem id turns) turn)
           && (Source_ids.is_empty tasks || not (Option.fold ~none:false ~some:ambiguous revision))
        then Some source
        else select (Source_ids.add task tasks)
          (Option.fold ~none:turns ~some:(fun id -> Source_ids.add id turns) turn) rest in
      match source.order with
      | Independent_source when Patchbay_signal.out_port_matches_fact
          Patchbay_first_class.Out_task_created source.envelope.fact -> move None
      | Commits_task revision -> move ~revision None
      | Commits_turn_task {turn_ref;revision} -> move ~revision (Some turn_ref)
      | Independent_source | Requested_addon_output ->
          if ready then Some source else select tasks turns rest
      | Follows_task required ->
          if ready && required <= st.routed_task_sequence
             && not (Source_numbers.mem required (Lazy.force pending).revisions)
             && not (Pending_tasks.precedes (Lazy.force pending).unscoped source.envelope.actor required)
          then Some source else select tasks turns rest in
  select Source_ids.empty Source_ids.empty (Delivery_map.to_seq st.sources)

let take_source ?(deferred=[]) st sequence =
  match first_ready_source ~deferred st with
  | Some first when first.sequence = sequence ->
      let routed_task_sequence = match first.order with
        | Commits_task revision | Commits_turn_task {revision;_} -> max revision st.routed_task_sequence
        | Independent_source | Requested_addon_output | Follows_task _ -> st.routed_task_sequence in
      let code_turns =
        match first.code_turn_ref with
        | Some key when Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_turn_closed first.envelope.fact ->
            Code_map.update key (Option.map (fun turn -> {turn with close_routed=true})) st.code_turns
        | None | Some _ -> st.code_turns in
      Some {st with code_turns; routed_task_sequence; sources = Delivery_map.remove sequence st.sources}
  | None | Some _ -> None

let frozen_inputs_for_event st ~event_id =
  Option.value ~default:[] (Input_map.find_opt event_id st.inputs)

let goal_inputs_for_event st ~event_id = Patchbay_frozen_input.goals (frozen_inputs_for_event st ~event_id)

let retain_goal_input st ~event input = retain_input st ~event (Patchbay_frozen_input.Goal input)

let retain_task_input st ~(event:Patchbay_signal.trigger_envelope) (input:Patchbay_task_input.evidence) =
  let expected = Patchbay_producer.task_event ~event_id:input.occurrence ~task_id:input.task
      ~work:input.work ~goal_ids:[] ~revision_digest:input.revision ~actor:event.actor in
  if Patchbay_first_class.equal_module_addr event.source expected.source && event.fact = expected.fact
     && String.equal event.subject_key input.task
  then retain_input st ~event (Patchbay_frozen_input.Task input)
  else Error "committed Task input disagrees with its source envelope"

let accept_task_input st (row : Patchbay_task_input.committed) envelope =
  let json = Patchbay_task_input.committed_to_yojson row |> Yojson.Safe.to_string in
  let digest = Agent_core_sha256.(digest_string json |> to_hex) in
  let ( let* ) = Result.bind in
  (* A creation may pass an unrelated move waiting on Goal links. Its
     acceptance must neither advance the move checkpoint nor lose the ACK
     record needed when that move recovers first after a process exit. *)
  let checkpoint = Some (row.sequence, digest) in
  let previous, next, order, owner = match row.input.work with
    | Created -> st.last_task_creation, {st with last_task_creation=checkpoint},
        Independent_source, Owner_in_backlog
    | Approved _ | Rejected _ | Submitted | Completed | Claimed | Started | Cancelled | Released ->
        let order = match row.input.turn_ref with
          | None -> Commits_task row.sequence
          | Some turn_ref -> Commits_turn_task {revision=row.sequence; turn_ref} in
        st.last_task_input, {st with last_task_input=checkpoint},
        order, Owner_at_event row.input.owner in
  match previous with
  | Some (sequence, previous) when sequence = row.sequence ->
      if String.equal previous digest then Ok st else Error "Task source content conflicts with its committed revision"
  | Some (sequence, _) when sequence > row.sequence -> Error "Task source regressed behind the engine checkpoint"
  | None | Some _ ->
      let* evidence = Patchbay_task_input.evidence row.input in
      let* next = match evidence with
        | None -> Ok next
        | Some witness -> retain_task_input next ~event:envelope witness in
      Ok (enqueue_source ~order next ~now:row.input.observed_at ~owner envelope)

let inherit_inputs st ~from (event:Patchbay_signal.trigger_envelope) =
  if Input_map.mem event.event_id st.inputs then st else
    let rows = from |> List.concat_map (fun (source:Patchbay_signal.trigger_envelope) ->
        frozen_inputs_for_event st ~event_id:source.event_id)
      |> List.filter (input_matches_event event)
      |> List.sort_uniq Stdlib.compare in
    match rows with [] -> st | _::_ ->
      {st with inputs=Input_map.add event.event_id rows st.inputs}

let prune_inputs st =
  if Input_map.is_empty st.inputs then st else
  let live = Option.fold ~none:[] ~some:(fun (event:Patchbay_signal.trigger_envelope) -> [event.event_id]) st.last_goal_event in
  let live = Join_map.fold (fun _ slots acc ->
      List.fold_left (fun acc (_, (event:Patchbay_signal.trigger_envelope)) -> event.event_id::acc) acc slots) st.join_arrivals live in
  let live = Group_map.fold (fun _ rows acc ->
      List.fold_left (fun acc (row:group_inbox_item) -> row.envelope.event_id::acc) acc rows) st.group_inboxes live in
  let live = Delivery_map.fold (fun _ (row:pending_delivery) acc -> row.event.event_id::acc) st.deliveries live in
  let live = Delivery_map.fold (fun _ (row : pending_source) acc ->
      row.envelope.event_id :: acc) st.sources live in
  let live = Code_map.fold (fun _ (row : pending_code_source) acc ->
      row.envelope.event_id :: acc) st.code_sources live in
  {st with inputs=Input_map.filter (fun event_id _ -> List.mem event_id live) st.inputs}

let goal_replay st (event : Patchbay_signal.trigger_envelope) =
  match st.last_goal_event with
  | Some prior when String.equal prior.event_id event.event_id ->
      if prior = event then Already_routed else Identity_conflict
  | Some _ | None -> New_event

(* The scheduler already owns this occurrence. Only a passive carry needs
   the ordinary Patchbay outbox. A second one-shot schedule would escape
   the original schedule's cancellation and recurrence rules. *)
let scheduled_inbox ~due_for ~keeper_name ~needs_reply effects =
  let passive () =
    if needs_reply then
      Error "Connect the schedule to its Keeper inbox with wake = now or at_tick to retain the reply destination"
    else Ok (Tick_only, effects)
  in
  match effects with
  | [] -> passive ()
  | [Wake_keeper wake] when String.equal wake.keeper_name keeper_name ->
      (match due_for wake with
       | None -> passive ()
       | Some wake_at ->
           let receipt = receipt_of_wake wake in
           Ok (Wake_scheduled_keeper
                 { primary_cable = receipt.primary; other_cables = receipt.also_via;
                   active_cables = receipt.active_via; wake_at }, []))
  | [Wake_keeper _ | Enqueued_group_inbox _ | Emit_derived_trigger _ | Quorum_understaffed _
     | Trigger_addon_refresh _ | Trigger_addon_act _ | Trigger_fusion_deliberate _]
  | _ :: _ :: _ ->
      Error "a schedule can only route to its own Keeper inbox"

let schedule_decision st ~schedule_id ~occurrence_id =
  match Code_map.find_opt schedule_id st.last_schedule_occurrences with
  | Some (prior, decision) when String.equal prior occurrence_id -> Some decision
  | Some _ | None -> None

let note_schedule_routed st ~schedule_id ~occurrence_id decision =
  { st with last_schedule_occurrences =
      Code_map.add schedule_id (occurrence_id, decision) st.last_schedule_occurrences }

(* An Act ID names the cable's operation on one subject revision. The
   first plan owns its address and executor. A rewired cable cannot make
   a later terminal wait for the wrong receiver's acknowledgement. *)
let existing_act st ~(primary : cable_ref) ~(event : Patchbay_signal.trigger_envelope) target =
  match target with
  | Keeper _ | Addon_refresh _ | Addon_observation _ | Fusion _ -> None, Ready
  | Addon_act current ->
      Delivery_map.fold (fun _ (item : pending_delivery) ((found, _) as result) ->
        match item.target with
        | Addon_act prior when String.equal prior.request_id current.request_id ->
            if String.equal item.primary.ref_patch_id primary.ref_patch_id
               && String.equal item.primary.ref_cable_id primary.ref_cable_id
               && String.equal prior.run_id current.run_id
               && String.equal prior.installation_id current.installation_id
               && String.equal prior.action_id current.action_id
               && String.equal prior.revision_digest current.revision_digest
               && String.equal item.event.subject_key event.subject_key
               && Option.equal Patchbay_first_class.equal_payload_ref
                    (subject_pointer item.event) (subject_pointer event)
            then Some item, item.status
            else if Option.is_some found || item.status = Addon_act_held Request_target_conflict
            then result
            else None, Addon_act_held Request_target_conflict
        | Addon_act _ | Keeper _ | Addon_refresh _ | Addon_observation _ | Fusion _ -> result)
        st.deliveries (None, Ready)

let stage_deliveries ?goal_event ?(recipient_for = fun _ -> Public_input)
    ?(addon_executor_for = fun ~run_id:_ ~installation_id:_ ~action_id:_ -> Unverified_action)
    ~now ~due_for st effects =
  let make ~primary ~endpoints ~event target = Some (primary, endpoints, event, target) in
  let cable patch_id cable_id = { ref_patch_id = patch_id; ref_cable_id = cable_id } in
  let command = function
    | Wake_keeper wake ->
        make ~primary:(cable_of_wake wake) ~endpoints:wake.endpoints ~event:wake.envelope
          (Keeper { name = wake.keeper_name; wake = wake.wake; also_via = wake.also_via; active_via = wake.active_via; due_at = due_for wake; evidence_recipient = recipient_for wake })
    | Trigger_addon_refresh r ->
        make ~primary:(cable r.patch_id r.cable_id) ~endpoints:(Some r.endpoints) ~event:r.envelope
          (Addon_refresh { run_id = r.run_id; installation_id = r.installation_id })
    | Trigger_addon_act r ->
        let executor = addon_executor_for ~run_id:r.run_id ~installation_id:r.installation_id ~action_id:r.action_id in
        make ~primary:(cable r.patch_id r.cable_id) ~endpoints:(Some r.endpoints) ~event:r.envelope
          (Addon_act { authority = r.authority; executor; run_id = r.run_id; installation_id = r.installation_id;
                       action_id = r.action_id; request_id = r.request_id; revision_digest = r.revision_digest })
    | Trigger_fusion_deliberate r ->
        make ~primary:(cable r.patch_id r.cable_id) ~endpoints:(Some r.endpoints) ~event:r.envelope
          (Fusion { authority = r.authority; preset = r.preset; graph = r.graph; revision_digest = r.revision_digest })
    | Enqueued_group_inbox _ | Emit_derived_trigger _ | Quorum_understaffed _ -> None
  in
  let stage (state, staged) action =
    let state = match action with
      | Wake_keeper wake -> reserve_submission_delivery (reserve_code_delivery state wake) wake
      | Trigger_addon_refresh _ | Trigger_addon_act _ | Trigger_fusion_deliberate _
      | Enqueued_group_inbox _ | Emit_derived_trigger _ | Quorum_understaffed _ -> state in
    match command action with
    | None -> (state, staged)
    | Some (primary, endpoints, event, target) ->
        let original, status = existing_act state ~primary ~event target in
        match original with
        | Some item -> state, item :: staged
        | None ->
            let id, state = alloc_seq state in
            let item = { id; planned_at = now; endpoints; primary; event; target; status } in
            ({ state with deliveries = Delivery_map.add id item state.deliveries }, item :: staged)
  in
  let st = match goal_event with None -> st | Some _ -> { st with last_goal_event = goal_event } in
  let state, staged = List.fold_left stage (st, []) effects in
  (prune_inputs (retire_closed_code_turns state), List.rev staged)

let pending_deliveries st = Delivery_map.bindings st.deliveries |> List.map snd
let find_delivery st id = Delivery_map.find_opt id st.deliveries
let settle_delivery st ~id status =
  let update = function
    | None -> None
    | Some item -> Option.map (fun status -> { item with status }) status
  in
  prune_inputs (retire_closed_code_turns {st with deliveries = Delivery_map.update id update st.deliveries})

let bind_refresh_instances st ~id instances =
  match find_delivery st id, instances with
  | Some ({ target = Addon_refresh { run_id; installation_id }; _ } as prior), (_ :: _ as names) ->
      List.fold_left (fun (st, rows) instance_id ->
          let id, st = alloc_seq st in
          let row = { prior with id; target = Addon_observation { run_id; installation_id; instance_id }; status = Ready } in
          ({ st with deliveries = Delivery_map.add id row st.deliveries }, row :: rows))
        ({st with deliveries=Delivery_map.remove id st.deliveries}, []) (List.sort_uniq String.compare names)
      |> fun (st, rows) ->
         let rows = List.rev rows in
         let terminal_sources = Code_map.map (fun source ->
           match source.routed_deliveries with
           | Some ids when List.mem id ids ->
               {source with routed_deliveries=Some (List.concat_map (fun existing ->
                 if existing = id then List.map (fun (row:pending_delivery) -> row.id) rows else [existing]) ids)}
           | None | Some _ -> source) st.terminal_sources in
         ({st with terminal_sources}, rows)
  | Some { target = Keeper _ | Addon_act _ | Fusion _ | Addon_observation _; _ }, _
  | Some { target = Addon_refresh _; _ }, [] | None, _ -> st, []

let reopen_refresh st ~id =
  match find_delivery st id with
  | Some ({ target = Addon_observation { run_id; installation_id; instance_id = _ }; _ } as row) ->
      let row = { row with target = Addon_refresh { run_id; installation_id }; status = Ready } in
      { st with deliveries = Delivery_map.add id row st.deliveries }
  | Some { target = Keeper _ | Addon_refresh _ | Addon_act _ | Fusion _; _ } | None -> st

let is_patch_stalled_fact = function
  | Patchbay_signal.Patch_stalled _ -> true
  | Patchbay_signal.Tool_called _
  | Patchbay_signal.Tool_succeeded _
  | Patchbay_signal.Tool_failed _
  | Patchbay_signal.Turn_closed
  | Patchbay_signal.Task_submitted
  | Patchbay_signal.Task_created
  | Patchbay_signal.Task_transitioned _
  | Patchbay_signal.Goal_phase_changed _
  | Patchbay_signal.Goal_criterion_reviewed
  | Patchbay_signal.Verification_verdict _
  | Patchbay_signal.Addon_output_committed _
  | Patchbay_signal.Addon_action_completed _
  | Patchbay_signal.Fusion_finished _
  | Patchbay_signal.Group_all_idle
  | Patchbay_signal.Barrier_released _
  | Patchbay_signal.Schedule_tick _ ->
      false

(* The Keeper a schedule tick is for, or [None] for every other fact. *)
let schedule_tick_keeper fact =
  Option.map fst (Patchbay_signal.schedule_tick_of_fact fact)

let is_keeper_inbox port =
  Patchbay_first_class.equal_in_port port Patchbay_first_class.In_keeper_inbox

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

let find_roster rosters group_id =
  match
    List.find_opt
      (fun (r : group_roster) ->
        Patchbay_first_class.equal_slug r.group_id group_id)
      rosters
  with
  | Some r -> dedup_roster_members r.members
  | None -> []

let groups_of_keeper rosters keeper_name =
  let rec loop seen acc = function
    | [] -> List.rev acc
    | (r : group_roster) :: rest ->
        let in_group =
          List.exists
            (fun (name, _) -> String.equal name keeper_name)
            r.members
        in
        if
          in_group
          && not (List.exists (Patchbay_first_class.equal_slug r.group_id) seen)
        then
          loop (r.group_id :: seen) (r.group_id :: acc) rest
        else
          loop seen acc rest
  in
  loop [] [] rosters

let heard_at ~rosters (envelope : Patchbay_signal.trigger_envelope) =
  Patchbay_signal.heard_at
    ~groups_of_keeper:(groups_of_keeper rosters)
    envelope

let dedup_refs refs =
  let rec loop acc = function
    | [] -> List.rev acc
    | r :: rest ->
        if List.exists (Patchbay_first_class.equal_payload_ref r) acc then
          loop acc rest
        else
          loop (r :: acc) rest
  in
  loop [] refs

let compare_cable a b =
  match String.compare a.ref_patch_id b.ref_patch_id with
  | 0 -> String.compare a.ref_cable_id b.ref_cable_id
  | order -> order

let merge_wake_effects (effects : dispatched_effect list) =
  let wakes = Hashtbl.create (List.length effects) in
  List.iter
    (function
      | Wake_keeper next ->
          let key = (next.keeper_name, next.envelope.event_id) in
          let merged =
            match Hashtbl.find_opt wakes key with
            | None -> next
            | Some previous ->
                let module Selection = Patchbay_wake_laws.Selection in
                let primary, other =
                  Selection.order (fun (w : keeper_wake) -> w.wake) previous next
                in
                let also_via, active_via =
                  Selection.combine other.wake (cable_of_wake other) other.also_via
                    other.active_via primary.also_via primary.active_via
                in
                let envelope =
                  { primary.envelope with
                    refs = dedup_refs (primary.envelope.refs @ other.envelope.refs);
                    causes = List.sort_uniq Stdlib.compare
                      (primary.envelope.causes @ other.envelope.causes) }
                in
                { primary with envelope; also_via; active_via }
          in
          Hashtbl.replace wakes key merged
      | Enqueued_group_inbox _ | Emit_derived_trigger _ | Quorum_understaffed _
      | Trigger_addon_refresh _ | Trigger_addon_act _ | Trigger_fusion_deliberate _ -> ())
    effects;
  List.filter_map
    (function
      | Wake_keeper wake ->
          let key = (wake.keeper_name, wake.envelope.event_id) in
          Option.map
            (fun merged ->
              Hashtbl.remove wakes key;
              let primary = cable_of_wake merged in
              let also_via =
                List.sort_uniq compare_cable merged.also_via
                |> List.filter (fun cable -> compare_cable primary cable <> 0)
              in
              let active_via = List.filter (fun cable -> List.mem cable merged.active_via) also_via in
              Wake_keeper { merged with also_via; active_via })
            (Hashtbl.find_opt wakes key)
      | ( Enqueued_group_inbox _
        | Emit_derived_trigger _
        | Quorum_understaffed _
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

let rotate_list cursor items =
  let len = List.length items in
  if len = 0 then
    []
  else
    let offset = ((cursor mod len) + len) mod len in
    let rec split idx acc rest =
      if idx = 0 then
        rest @ List.rev acc
      else
        match rest with
        | [] -> List.rev acc
        | x :: xs -> split (idx - 1) (x :: acc) xs
    in
    split offset [] items

let take n items =
  let rec loop k acc rest =
    if k <= 0 then
      List.rev acc
    else
      match rest with
      | [] -> List.rev acc
      | x :: xs -> loop (k - 1) (x :: acc) xs
  in
  loop n [] items

let endpoints_of (cable : Patchbay_signal.cable) = cable.from_jack, cable.to_jack

let dispatch_one_in_group st ~patch_id ~gid ~eligible
    ~(cable : Patchbay_signal.cable) ~(env : Patchbay_signal.trigger_envelope) =
  let idle =
    List.filter_map
      (fun (name, status) ->
        match status with
        | Member_idle -> Some name
        | Member_busy -> None)
      eligible
  in
  match idle with
  | _ :: _ ->
      let cursor =
        Option.value (Group_map.find_opt gid st.group_rr_cursor) ~default:0
      in
      let len = List.length idle in
      let idx = ((cursor mod len) + len) mod len in
      let chosen = List.nth idle idx in
      let st' =
        {
          st with
          group_rr_cursor = Group_map.add gid (cursor + 1) st.group_rr_cursor;
        }
      in
      ( st',
        Wake_keeper
          {
            keeper_name = chosen;
            wake = cable.wake;
            envelope = env;
            patch_id;
            endpoints = Some (endpoints_of cable);
            cable_id = cable.id;
            also_via = []; active_via = [];
          } )
  | [] ->
      let seq, st1 = alloc_seq st in
      let item : group_inbox_item =
        {
          item_id = Printf.sprintf "ginbox-%d" seq;
          endpoints = Some (endpoints_of cable);
          patch_id;
          group_id = gid;
          envelope = env;
          wake = cable.wake;
          exclude_actor = (if cable.exclude_actor then env.actor else None);
          cable_id = cable.id;
        }
      in
      let prev = group_inbox st1 ~group_id:gid in
      let st2 =
        {
          st1 with
          group_inboxes = Group_map.add gid (prev @ [ item ]) st1.group_inboxes;
        }
      in
      (st2, Enqueued_group_inbox item)

(* Both admission and the causal return of a stall are traversals. Identity and content
   come from the producer. Neither the current actor nor a new turn id can
   refresh a returning root. *)
module Root_revision = Set.Make (struct
  type t = string * string
  let compare = Stdlib.compare
end)

let all_roots_visited visit (env : Patchbay_signal.trigger_envelope) =
  let all, reached =
    List.fold_left (fun (all, reached) root ->
        let id = identity_of_root root in
        let reached = if List.mem visit root.visits then Root_revision.add id reached else reached in
        Root_revision.add id all, reached)
      (Root_revision.empty, Root_revision.empty) env.causes
  in
  not (Root_revision.is_empty all) && Root_revision.subset all reached

let all_roots_returned ~patch_id ~cable_id ~recipient =
  all_roots_visited { Patchbay_signal.patch_id; cable_id; recipient = Keeper_visit recipient }

(* The sample, its stall announcement and the next dispatch must address the
   same input. A new upstream turn can carry an unchanged Add-on or Fusion
   revision, so only active Keeper and group wakes follow the roots. *)
type hold_scope =
  | Subject_revision
  | Active_roots of Patchbay_first_class.module_addr

let hold_value scope (env : Patchbay_signal.trigger_envelope) =
  match scope with
  | Subject_revision -> Patchbay_signal.envelope_revision_digest env
  | Active_roots _ -> active_roots_digest env

let goal_phase_of_input (env : Patchbay_signal.trigger_envelope) =
  let open Patchbay_signal in
  match env.fact with
  | Goal_phase_changed phase -> Some phase
  | Goal_criterion_reviewed | Turn_closed | Task_created | Task_submitted
  | Task_transitioned _ | Tool_called _ | Tool_succeeded _ | Tool_failed _
  | Verification_verdict _ | Addon_output_committed _
  | Fusion_finished _ | Addon_action_completed _ | Group_all_idle | Patch_stalled _
  | Barrier_released _ | Schedule_tick _ -> None

let stall_key ~patch_id ~cable_id scope env =
  let channel =
    match scope with
    | Subject_revision ->
        (match goal_phase_of_input env with
         | None -> `List [`String "subject"; `String env.subject_key]
         | Some phase -> `List [`String "goal_phase"; `String env.subject_key;
                                `String (Patchbay_signal.goal_phase_to_string phase)])
    | Active_roots target -> `List [`String "target"; `String
        (Patchbay_first_class.module_addr_to_string target)]
  in
  patch_id, cable_id, Yojson.Safe.to_string channel

let announce_stall st ~patch_id ~cable_id ~scope ~target ~source env =
  let value = hold_value scope env in
  let key = stall_key ~patch_id ~cable_id scope env in
  (* A Fusion or Add-on result can carry a fresh evidence ID while
     answering this very stall. Its causes inherit the traversal. A
     newly committed input has no such visit and can ring again. *)
  let visit = { Patchbay_signal.patch_id; cable_id;
                recipient = Stall_visit (Patchbay_first_class.module_addr_to_string target) } in
  if all_roots_visited visit env || Scoped_map.find_opt key st.stall_announcements = Some value
  then st, None
  else
    (* The same content can be held again after an intervening revision.
       Each announcement owns the evidence and receipt of its own input. *)
    let id = Yojson.Safe.to_string
        (`List [`String patch_id; `String cable_id; `String value; `String env.event_id]) in
    let causes = List.map (fun (root : Patchbay_signal.causal_root) ->
      {root with visits = List.sort_uniq Stdlib.compare (visit :: root.visits)}) (roots_of_event env)
      |> List.sort_uniq Stdlib.compare in
    let stalled = { env with Patchbay_signal.causes;
        event_id = "stalled-" ^ Agent_core_sha256.(digest_string id |> to_hex);
        source; fact = Patchbay_signal.Patch_stalled (subject_pointer env) } in
    let st = inherit_inputs st ~from:[env] stalled in
    { st with stall_announcements = Scoped_map.add key value st.stall_announcements }, Some stalled

let wake_target_kind = function
  | Patchbay_first_class.Mod_keeper _ | Patchbay_first_class.Mod_group _ ->
      Patchbay_wake_laws.Turn_bearing
  | Patchbay_first_class.Mod_addon _ | Patchbay_first_class.Mod_fusion _ ->
      Patchbay_wake_laws.Turnless
  | Patchbay_first_class.Mod_goal _
  | Patchbay_first_class.Mod_tasks
  | Patchbay_first_class.Mod_verifier
  | Patchbay_first_class.Mod_schedule _
  | Patchbay_first_class.Mod_board _
  | Patchbay_first_class.Mod_tool _
  | Patchbay_first_class.Mod_utility _ ->
      (* No sample-hold call site targets these today. answer as turn bearing
         so a future port change stays quiet instead of dropping a stall. *)
      Patchbay_wake_laws.Turn_bearing

let wake_mode_of_cable (cable : Patchbay_signal.cable) = cable.wake

let hold_scope (cable : Patchbay_signal.cable) (env : Patchbay_signal.trigger_envelope) =
  let target = cable.to_jack.target in
  match wake_target_kind target, cable.wake, env.causes with
  | Turn_bearing, (Wake_steer | Wake_now | Wake_at_tick), _ :: _ -> Active_roots target
  | Turn_bearing, (Wake_steer | Wake_now | Wake_at_tick), []
  | Turn_bearing, Wake_carry, _
  | Turnless, _, _ -> Subject_revision

let check_sample_hold ?(returned = false) st ~patch_id ~(cable : Patchbay_signal.cable)
    ~(env : Patchbay_signal.trigger_envelope) =
  if Option.is_some (Patchbay_signal.schedule_tick_of_fact env.fact) then
    (* The scheduler checkpoint dedupes this occurrence before routing. *)
    `Deliver None
  else if is_patch_stalled_fact env.fact then
    if returned then `Quiet else `Deliver None
  else
    let scope = hold_scope cable env in
    let digest = hold_value scope env in
    let repeated =
      match scope with
      | Active_roots _ -> returned
      | Subject_revision ->
        match Scoped_map.find_opt (patch_id, cable.id, env.subject_key) st.sample_hold_digests with
        | None -> false
        | Some held ->
            (match goal_phase_of_input env with
             | None -> String.equal held.latest_revision digest
             | Some phase -> List.assoc_opt phase held.goal_phases = Some digest)
    in
    let announced = Scoped_map.find_opt (stall_key ~patch_id ~cable_id:cable.id scope env)
        st.stall_announcements = Some digest in
    let hold = if repeated then Patchbay_wake_laws.Held_same announced
               else Patchbay_wake_laws.No_hold in
    let decision =
      Patchbay_wake_laws.decide (wake_mode_of_cable cable) (wake_target_kind cable.to_jack.target) false hold
    in
    match decision with
    | Patchbay_wake_laws.Deliver -> `Deliver (Some digest)
    | Patchbay_wake_laws.Coalesce -> `Deliver (Some digest)
    | Patchbay_wake_laws.Block_announce -> `Stalled
    | Patchbay_wake_laws.Block_quiet -> `Quiet

let submission_sample scope env previous =
  match scope with
  | Subject_revision -> None
  | Active_roots _ ->
      Option.map (fun identity ->
        match Option.bind previous (fun held -> held.submission) with
        | Some current when String.equal current.identity identity -> current
        | Some _ | None -> {identity; recipients=[]}) (submission_identity env)

let record_sample_hold st ~patch_id ~cable_id ~scope (env : Patchbay_signal.trigger_envelope)
    ~latest_revision =
  let key = patch_id, cable_id, env.subject_key in
  let update previous =
    let phases = Option.fold ~none:[] ~some:(fun held -> held.goal_phases) previous in
    let goal_phases = match goal_phase_of_input env with
      | None -> phases
      | Some phase -> (phase, latest_revision) :: List.remove_assoc phase phases in
    Some { latest_revision; goal_phases; submission=submission_sample scope env previous }
  in
  { st with sample_hold_digests = Scoped_map.update key update st.sample_hold_digests }

let sanitize_now_unix = function
  | Some ts when Float.is_finite ts -> Some ts
  | Some _ | None -> None

(* Routing reads the cable as it is wired now, so its record replaces any
   other. A queued group input carries the jack pair it was routed over. When
   it is taken later, the cable may have been rewired under the same id and
   may already carry a record of the new wiring; that record stays, and the
   late input leaves no record. *)
type activity_write =
  | Routed_now of Patchbay_signal.cable
  | Queued_input of cable_endpoints option

let record_cable_activity st ~(patch_id : string) ~(cable_id : string)
    ~(write : activity_write) ~(subject_key : string) ~(digest : string)
    ~(fired_at : float option) =
  let key = (patch_id, cable_id) in
  let wiring, keep_existing =
    match write with
    | Routed_now cable -> (Some (endpoints_of cable), false)
    | Queued_input wiring ->
        let other_wiring_recorded =
          match wiring, Cable_map.find_opt key st.cable_activity with
          | Some carried, Some { wiring = Some recorded; _ } ->
              not (equal_cable_endpoints carried recorded)
          (* A restored input with no jack pair cannot identify the
             wiring whose activity it would otherwise overwrite. *)
          | None, Some { wiring = Some _; _ } -> true
          | _, None | _, Some { wiring = None; _ } -> false
        in
        (wiring, other_wiring_recorded)
  in
  if keep_existing then st
  else
    {
      st with
      cable_activity =
        Cable_map.add key { wiring; subject_key; digest; fired_at }
          st.cable_activity;
    }

let record_dispatch st ~patch_id ~(cable : Patchbay_signal.cable)
    ~(env : Patchbay_signal.trigger_envelope) ~fired_at digest_opt =
  let cable_id = cable.id in
  let clear_changed_announcement st scope value =
    let key = stall_key ~patch_id ~cable_id scope env in
    match Scoped_map.find_opt key st.stall_announcements with
    | Some previous when not (String.equal previous value) ->
        { st with stall_announcements = Scoped_map.remove key st.stall_announcements }
    | None | Some _ -> st
  in
  let st, digest =
    match digest_opt with
    | None -> st, Patchbay_signal.envelope_revision_digest env
    | Some digest ->
        (* A changed Task creates a root. A later unchanged submission from
           outside a turn has no root. Record the content in both cases so
           the subject comparison and its announcement use one key space.
           Causal visits and the activity trace still follow the active roots. *)
        let scope = hold_scope cable env in
        let st, latest_revision =
          match scope with
          | Subject_revision -> st, digest
          | Active_roots _ ->
              clear_changed_announcement st scope digest,
              Patchbay_signal.envelope_revision_digest env
        in
        let st = clear_changed_announcement st Subject_revision latest_revision in
        record_sample_hold st ~patch_id ~cable_id ~scope env ~latest_revision, digest
  in
  record_cable_activity st ~patch_id ~cable_id ~write:(Routed_now cable)
    ~subject_key:env.subject_key ~digest ~fired_at

let upsert_slot ~slot ~env arrivals =
  match
    Patchbay_join_laws.upsert_decide
      (List.exists (fun (existing, _) -> String.equal existing slot) arrivals)
  with
  | Patchbay_join_laws.UD_Replace ->
      List.filter (fun (existing, _) -> not (String.equal existing slot)) arrivals
      @ [ (slot, env) ]
  | Patchbay_join_laws.UD_Append -> arrivals @ [ (slot, env) ]

let gate_allows ~eval_gate = function
  | None -> true
  | Some cond -> eval_gate cond

let addon_act_request_id ~patch_id ~cable_id ~subject_key ~revision_digest =
  let buf = Buffer.create 128 in
  List.iter
    (fun part ->
      Buffer.add_string buf (string_of_int (String.length part));
      Buffer.add_char buf ':';
      Buffer.add_string buf part;
      Buffer.add_char buf ';')
    [ patch_id; cable_id; subject_key; revision_digest ];
  "patchbay:" ^ Agent_core_sha256.(digest_string (Buffer.contents buf) |> to_hex)

let enabled_routes patches =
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
              | Patchbay_first_class.Combinational_utility_cycle { patch_ids; path = _ }
              | Patchbay_first_class.Turnless_async_cycle { patch_ids; path = _ } ->
                  patch_ids)
            cycles
          |> List.sort_uniq String.compare
        in
        List.filter
          (fun (p : Patchbay_toml.patch_doc) ->
            not (List.exists (String.equal p.id) cyclic_ids))
          unique_enabled

let source_matches ~require_membership ~eval_gate ~heard_addrs ~stalled_only (env : Patchbay_signal.trigger_envelope)
    (c : Patchbay_signal.cable) =
  let port_ok =
    if stalled_only then Patchbay_first_class.equal_out_port c.from_jack.port Patchbay_first_class.Out_stalled
    else Patchbay_signal.out_port_matches_fact c.from_jack.port env.fact in
  let recipient_ok =
    match schedule_tick_keeper env.fact with
    | None -> true
    | Some keeper_name ->
        is_keeper_inbox c.to_jack.port
        && Patchbay_first_class.equal_module_addr c.to_jack.target
             (Patchbay_first_class.Mod_keeper keeper_name)
  in
  port_ok && recipient_ok && Patchbay_signal.filter_matches_envelope c.filter env
  && (match c.from_jack.owner with
      | Patchbay_first_class.Mod_group group_id when not (Patchbay_first_class.equal_module_addr env.source c.from_jack.owner) ->
          require_membership ~group_id env;
          List.exists (Patchbay_first_class.equal_module_addr c.from_jack.owner) heard_addrs
          && gate_allows ~eval_gate c.gate
      | Mod_group _ | Mod_keeper _ | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_fusion _
      | Mod_board _ | Mod_schedule _ | Mod_addon _ | Mod_tool _ | Mod_utility _ ->
          List.exists (Patchbay_first_class.equal_module_addr c.from_jack.owner) heard_addrs
          && gate_allows ~eval_gate c.gate)

let has_matching_source ?(require_membership=(fun ~group_id:_ _ -> ())) ~patches ~eval_gate ~rosters env =
  let heard_addrs = heard_at ~rosters env in
  List.exists (fun (patch : Patchbay_toml.patch_doc) ->
    List.exists (source_matches ~require_membership ~eval_gate ~heard_addrs ~stalled_only:false env) patch.cables)
    (enabled_routes patches)

type join_occurrence_state = Arrived_slots of string list | Released_round

let step_trigger ?(require_membership=(fun ~group_id:_ _ -> ())) ?(require_roster=ignore) ~patches ~eval_gate ~rosters ~owner_of_subject ?now_unix
    initial_state (initial_env : Patchbay_signal.trigger_envelope) =
  let initial_env = envelope_with_reserved_visits initial_state initial_env in
  (* A pulse can ring several slots in one routing pass. It does not leave
     an arrival that an unrelated later turn or tool invocation can satisfy. *)
  let occurrence_joins = ref Join_map.empty in
  (* Routes from the same occurrence may fill different slots of one round.
     After release, later aliases still ring their cables but cannot start
     the next round with an occurrence the Join has already consumed. *)
  let join_occurrences = Hashtbl.create (List.length patches) in
  let first_join_arrival key event_id slot =
    let occurrence = key, event_id in
    match Option.value (Hashtbl.find_opt join_occurrences occurrence) ~default:(Arrived_slots []) with
    | Released_round -> false
    | Arrived_slots seen when List.mem slot seen -> false
    | Arrived_slots seen ->
        Hashtbl.replace join_occurrences occurrence (Arrived_slots (slot :: seen));
        true
  in
  let derived_subjects = Hashtbl.create (List.length patches) in
  let subject_of_event (env : Patchbay_signal.trigger_envelope) =
    match Hashtbl.find_opt derived_subjects env.event_id with
    | Some subject -> subject
    | None -> join_subject env
  in
  let arrivals_for st ((_, _, subject) as key) =
    match subject with
    | Referenced_subject _ | Output_revision _ | Named_subject _ -> Join_map.find_opt key st.join_arrivals
    | Event_occurrence _ ->
        (match Join_map.find_opt key !occurrence_joins with
         | Some _ as found -> found
         | None -> Join_map.find_opt key st.join_arrivals)
  in
  let store_arrivals st ((_, _, subject) as key) arrivals =
    let update map = match arrivals with
      | [] -> Join_map.remove key map
      | _ :: _ -> Join_map.add key arrivals map
    in
    match subject with
    | Event_occurrence _ ->
        occurrence_joins := update !occurrence_joins;
        { st with join_arrivals = Join_map.remove key st.join_arrivals }
    | Referenced_subject _ | Output_revision _ | Named_subject _ ->
        { st with join_arrivals = update st.join_arrivals }
  in
  let fired_at = sanitize_now_unix now_unix in
  let enabled_patches = enabled_routes patches in
  let rec route_envelope ~allow_stall_route ~stalled_only st
      (env : Patchbay_signal.trigger_envelope) =
    let heard_addrs = heard_at ~rosters env in
    List.fold_left
      (fun (acc_st, acc_fx) (patch : Patchbay_toml.patch_doc) ->
        let matching =
          List.filter
            (source_matches ~require_membership ~eval_gate ~heard_addrs ~stalled_only env)
            patch.cables
        in
        List.fold_left
          (fun (s, fx) (cable : Patchbay_signal.cable) ->
            let s', new_fx =
              deliver_cable ~allow_stall_route
                ~stall_source:cable.from_jack.owner ~visited_utilities:[] ~patch
                s cable env
            in
            (s', fx @ new_fx))
          (acc_st, acc_fx) matching)
      (st, []) enabled_patches
  and emit_stalled_for_cable ~allow_stall_route ~stall_source ~patch_id st
      ~(cable : Patchbay_signal.cable) ~(env : Patchbay_signal.trigger_envelope)
      =
    let target = cable.to_jack.target in
    let source = match wake_target_kind target with
      | Patchbay_wake_laws.Turn_bearing -> target
      | Patchbay_wake_laws.Turnless -> stall_source in
    match announce_stall st ~patch_id ~cable_id:cable.id ~scope:(hold_scope cable env) ~target ~source env with
    | next, None -> next, []
    | next, Some stalled ->
        Hashtbl.replace derived_subjects stalled.event_id (subject_of_event env);
        if allow_stall_route then
          let next, routed = route_envelope ~allow_stall_route:false ~stalled_only:true next stalled in
          next, Emit_derived_trigger stalled :: routed
        else next, [ Emit_derived_trigger stalled ]
  and route_from_utility_port ~allow_stall_route ~stall_source
      ~visited_utilities ~(patch : Patchbay_toml.patch_doc) ~utility_id ~port st
      env =
    let outgoing =
      List.filter
        (fun (c : Patchbay_signal.cable) ->
          Patchbay_first_class.equal_module_addr c.from_jack.owner
            (Patchbay_first_class.Mod_utility utility_id)
          && Patchbay_first_class.equal_out_port c.from_jack.port port
          && Patchbay_signal.filter_matches_envelope c.filter env
          && gate_allows ~eval_gate c.gate)
        patch.cables
    in
    List.fold_left
      (fun (s, fx) cable ->
        let s', new_fx =
          deliver_cable ~allow_stall_route ~stall_source ~visited_utilities
            ~patch s cable env
        in
        (s', fx @ new_fx))
      (st, []) outgoing
  and deliver_cable ~allow_stall_route ~stall_source ~visited_utilities
      ~(patch : Patchbay_toml.patch_doc) st (cable : Patchbay_signal.cable)
      (env : Patchbay_signal.trigger_envelope) =
    let env = match hold_scope cable env with
      | Active_roots _ -> submission_with_visits st ~patch_id:patch.id ~cable_id:cable.id env
      | Subject_revision -> env in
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
            if excluded then
              (st, [])
            else (
              let returned = all_roots_returned ~patch_id:patch.id ~cable_id:cable.id
                  ~recipient:keeper_name env in
              match check_sample_hold ~returned st ~patch_id:patch.id ~cable ~env with
              | `Stalled ->
                  emit_stalled_for_cable ~allow_stall_route ~stall_source
                    ~patch_id:patch.id st ~cable ~env
              | `Quiet -> (st, [])
              | `Deliver digest_opt ->
                  let st' =
                    record_dispatch st ~patch_id:patch.id ~cable
                      ~env ~fired_at digest_opt
                  in
                  ( st',
                    [
                      Wake_keeper
                        {
                          keeper_name;
                          wake = cable.wake;
                          envelope = env;
                          patch_id = patch.id;
                          endpoints = Some (endpoints_of cable);
                          cable_id = cable.id;
                          also_via = []; active_via = [];
                        };
                    ] ))
        | Patchbay_first_class.In_group_dispatch_one
        | Patchbay_first_class.In_group_route_owner
        | Patchbay_first_class.In_group_broadcast
        | Patchbay_first_class.In_group_quorum _
        | Patchbay_first_class.In_addon_refresh
        | Patchbay_first_class.In_addon_act _
        | Patchbay_first_class.In_utility_slot _
        | Patchbay_first_class.In_fusion_deliberate
        | Patchbay_first_class.In_utility_trigger ->
            (st, []))
    | Patchbay_first_class.Mod_group gid -> (
        require_roster gid;
        let members = find_roster rosters gid in
        let roster = eligible_members ~exclude_actor:cable.exclude_actor ~actor:env.actor members in
        let can_receive name =
          cable.wake = Patchbay_first_class.Wake_carry
          || not (all_roots_returned ~patch_id:patch.id ~cable_id:cable.id ~recipient:name env)
        in
        let eligible = List.filter (fun (name, _) -> can_receive name) roster in
        let owner = lazy (owner_of_subject ~subject_key:env.subject_key) in
        let owner_already_received =
          Patchbay_first_class.equal_in_port cable.to_jack.port
            Patchbay_first_class.In_group_route_owner
          && Option.fold ~none:false ~some:(fun name ->
               List.mem_assoc name roster && not (can_receive name)) (Lazy.force owner)
        in
        let hold_returned () =
          match check_sample_hold ~returned:true st ~patch_id:patch.id ~cable ~env with
          | `Stalled ->
              emit_stalled_for_cable ~allow_stall_route ~stall_source ~patch_id:patch.id st ~cable ~env
          | `Quiet | `Deliver _ -> st, []
        in
        if (roster <> [] && eligible = []) || owner_already_received
        then hold_returned ()
        else
        match cable.to_jack.port with
        | Patchbay_first_class.In_group_dispatch_one -> (
            match check_sample_hold st ~patch_id:patch.id ~cable ~env with
            | `Stalled ->
                emit_stalled_for_cable ~allow_stall_route ~stall_source
                  ~patch_id:patch.id st ~cable ~env
            | `Quiet -> (st, [])
            | `Deliver digest_opt ->
                let st1, fx =
                  dispatch_one_in_group st ~patch_id:patch.id ~gid ~eligible ~cable ~env
                in
                let st2 =
                  record_dispatch st1 ~patch_id:patch.id ~cable ~env
                    ~fired_at digest_opt
                in
                (st2, [ fx ]))
        | Patchbay_first_class.In_group_route_owner -> (
            match check_sample_hold st ~patch_id:patch.id ~cable ~env with
            | `Stalled ->
                emit_stalled_for_cable ~allow_stall_route ~stall_source
                  ~patch_id:patch.id st ~cable ~env
            | `Quiet -> (st, [])
            | `Deliver digest_opt -> (
                match Lazy.force owner with
                | Some owner
                  when List.exists
                         (fun (m, _) -> String.equal m owner)
                         eligible ->
                    let st1 =
                      record_dispatch st ~patch_id:patch.id ~cable
                        ~env ~fired_at digest_opt
                    in
                    ( st1,
                      [
                        Wake_keeper
                          {
                            keeper_name = owner;
                            wake = cable.wake;
                            envelope = env;
                            patch_id = patch.id;
                            endpoints = Some (endpoints_of cable);
                            cable_id = cable.id;
                            also_via = []; active_via = [];
                          };
                      ] )
                | Some _ | None ->
                    let st1, fx =
                      dispatch_one_in_group st ~patch_id:patch.id ~gid ~eligible ~cable ~env
                    in
                    let st2 =
                      record_dispatch st1 ~patch_id:patch.id ~cable
                        ~env ~fired_at digest_opt
                    in
                    (st2, [ fx ])))
        | Patchbay_first_class.In_group_broadcast -> (
            match eligible with
            | [] -> (st, [])
            | _ :: _ -> (
                match check_sample_hold st ~patch_id:patch.id ~cable ~env with
                | `Stalled ->
                    emit_stalled_for_cable ~allow_stall_route ~stall_source
                      ~patch_id:patch.id st ~cable ~env
                | `Quiet -> (st, [])
                | `Deliver digest_opt ->
                    let st1 =
                      record_dispatch st ~patch_id:patch.id ~cable
                        ~env ~fired_at digest_opt
                    in
                    let wakes =
                      List.map
                        (fun (keeper_name, _) ->
                          Wake_keeper
                            {
                              keeper_name;
                              wake = cable.wake;
                              envelope = env;
                              patch_id = patch.id;
                              endpoints = Some (endpoints_of cable);
                              cable_id = cable.id;
                              also_via = []; active_via = [];
                            })
                        eligible
                    in
                    (st1, wakes)))
        | Patchbay_first_class.In_group_quorum k ->
            let eligible_count = List.length roster in
            if k < 1 || eligible_count < k then
              ( st,
                [
                  Quorum_understaffed
                    {
                      group_id = gid;
                      required = k;
                      eligible = eligible_count;
                      cable_id = cable.id;
                    };
                ] )
            else if List.length eligible < k then hold_returned ()
            else (
              match check_sample_hold st ~patch_id:patch.id ~cable ~env with
              | `Stalled ->
                  emit_stalled_for_cable ~allow_stall_route ~stall_source
                    ~patch_id:patch.id st ~cable ~env
              | `Quiet -> (st, [])
              | `Deliver digest_opt ->
                  let cursor =
                    Option.value
                      (Group_map.find_opt gid st.group_rr_cursor)
                      ~default:0
                  in
                  let idle =
                    List.filter_map
                      (fun (name, status) ->
                        match status with
                        | Member_idle -> Some name
                        | Member_busy -> None)
                      eligible
                  in
                  let busy =
                    List.filter_map
                      (fun (name, status) ->
                        match status with
                        | Member_idle -> None
                        | Member_busy -> Some name)
                      eligible
                  in
                  let ordered =
                    rotate_list cursor idle @ rotate_list cursor busy
                  in
                  let chosen = take k ordered in
                  let st1 =
                    {
                      st with
                      group_rr_cursor =
                        Group_map.add gid (cursor + k) st.group_rr_cursor;
                    }
                  in
                  let st2 =
                    record_dispatch st1 ~patch_id:patch.id ~cable
                      ~env ~fired_at digest_opt
                  in
                  let wakes =
                    List.map
                      (fun keeper_name ->
                        Wake_keeper
                          {
                            keeper_name;
                            wake = cable.wake;
                            envelope = env;
                            patch_id = patch.id;
                            endpoints = Some (endpoints_of cable);
                            cable_id = cable.id;
                            also_via = []; active_via = [];
                          })
                      chosen
                  in
                  (st2, wakes))
        | Patchbay_first_class.In_keeper_inbox
        | Patchbay_first_class.In_addon_refresh
        | Patchbay_first_class.In_addon_act _
        | Patchbay_first_class.In_utility_slot _
        | Patchbay_first_class.In_fusion_deliberate
        | Patchbay_first_class.In_utility_trigger ->
            (st, []))
    | Patchbay_first_class.Mod_utility uid -> (
        if List.exists (Patchbay_first_class.equal_slug uid) visited_utilities then
          (st, [])
        else
          let visited' = uid :: visited_utilities in
          match List.assoc_opt uid patch.utilities with
          | None | Some (`Fusion_seat _) -> (st, [])
          | Some (`Gate cond) -> (
              match cable.to_jack.port with
              | Patchbay_first_class.In_utility_trigger ->
                  if eval_gate cond then
                    let st_act =
                      record_cable_activity st ~patch_id:patch.id
                        ~cable_id:cable.id ~write:(Routed_now cable)
                        ~subject_key:env.subject_key
                        ~digest:(Patchbay_signal.envelope_revision_digest env)
                        ~fired_at
                    in
                    route_from_utility_port ~allow_stall_route ~stall_source
                      ~visited_utilities:visited' ~patch ~utility_id:uid
                      ~port:Patchbay_first_class.Out_utility_fire st_act env
                  else
                    (st, [])
              | Patchbay_first_class.In_keeper_inbox
              | Patchbay_first_class.In_group_dispatch_one
              | Patchbay_first_class.In_group_route_owner
              | Patchbay_first_class.In_group_broadcast
              | Patchbay_first_class.In_group_quorum _
              | Patchbay_first_class.In_addon_refresh
              | Patchbay_first_class.In_addon_act _
              | Patchbay_first_class.In_fusion_deliberate
              | Patchbay_first_class.In_utility_slot _ ->
                  (st, []))
          | Some (`Switch branches) -> (
              match cable.to_jack.port with
              | Patchbay_first_class.In_utility_trigger ->
                  let matched, st_routed, out_fx =
                    List.fold_left
                      (fun (any_match, s, fx) (branch_name, branch_filter) ->
                        if
                          Patchbay_signal.filter_matches_envelope branch_filter
                            env
                        then
                          let s', new_fx =
                            route_from_utility_port ~allow_stall_route
                              ~stall_source ~visited_utilities:visited' ~patch
                              ~utility_id:uid
                              ~port:
                                (Patchbay_first_class.Out_switch_branch branch_name)
                              s env
                          in
                          (true, s', fx @ new_fx)
                        else
                          (any_match, s, fx))
                      (false, st, []) branches
                  in
                  let st_final =
                    if matched then
                      record_cable_activity st_routed ~patch_id:patch.id
                        ~cable_id:cable.id ~write:(Routed_now cable)
                        ~subject_key:env.subject_key
                        ~digest:(Patchbay_signal.envelope_revision_digest env)
                        ~fired_at
                    else
                      st_routed
                  in
                  (st_final, out_fx)
              | Patchbay_first_class.In_keeper_inbox
              | Patchbay_first_class.In_group_dispatch_one
              | Patchbay_first_class.In_group_route_owner
              | Patchbay_first_class.In_group_broadcast
              | Patchbay_first_class.In_group_quorum _
              | Patchbay_first_class.In_addon_refresh
              | Patchbay_first_class.In_addon_act _
              | Patchbay_first_class.In_fusion_deliberate
              | Patchbay_first_class.In_utility_slot _ ->
                  (st, []))
          | Some (`Join slots) -> (
              match cable.to_jack.port with
              | Patchbay_first_class.In_utility_slot slot ->
                  if not (List.exists (String.equal slot) slots) then
                    (st, [])
                  else
                    let subject = subject_of_event env in
                    let key = (patch.id, Patchbay_first_class.slug_to_string uid, subject) in
                    let st_act =
                      record_cable_activity st ~patch_id:patch.id
                        ~cable_id:cable.id ~write:(Routed_now cable)
                        ~subject_key:env.subject_key
                        ~digest:(Patchbay_signal.envelope_revision_digest env)
                        ~fired_at
                    in
                    if not (first_join_arrival key env.event_id slot) then (st_act, []) else
                    let prev = Option.value (arrivals_for st_act key) ~default:[] in
                    let updated = upsert_slot ~slot ~env prev in
                    let complete =
                      match
                        Patchbay_join_laws.join_decide
                          (slots <> [])
                          (List.for_all
                             (fun req_slot ->
                               List.exists
                                 (fun (s, _) -> String.equal s req_slot)
                                 updated)
                             slots)
                      with
                      | Patchbay_join_laws.JD_Release -> true
                      | Patchbay_join_laws.JD_Accumulate -> false
                    in
                    if not complete then
                      ( store_arrivals st_act key updated,
                        [] )
                    else
                      let combined_refs =
                        slots
                        |> List.concat_map (fun req_slot ->
                               match List.assoc_opt req_slot updated with
                               | Some slot_env -> slot_env.refs
                               | None -> [])
                        |> dedup_refs
                      in
                      let cleared =
                        List.iter (fun (_, (arrival : Patchbay_signal.trigger_envelope)) ->
                            Hashtbl.replace join_occurrences (key, arrival.event_id) Released_round)
                          updated;
                        store_arrivals st_act key []
                      in
                      let seq, st1 = alloc_seq cleared in
                      let derived : Patchbay_signal.trigger_envelope =
                        { causes = updated |> List.concat_map (fun (_, arrival) -> roots_of_event arrival)
                                   |> List.sort_uniq Stdlib.compare;
                          event_id =
                            Printf.sprintf "barrier-%s-%s-%d" patch.id
                              (Patchbay_first_class.slug_to_string uid)
                              seq;
                          source = Patchbay_first_class.Mod_utility uid;
                          subject_key = env.subject_key;
                          fact = Patchbay_signal.Barrier_released (subject_pointer env);
                          refs = combined_refs;
                          actor = env.actor;
                        }
                      in
                      let st1 = inherit_inputs st1 ~from:(List.map snd updated) derived in
                      Hashtbl.replace derived_subjects derived.event_id subject;
                      let st2, routed_fx =
                        route_from_utility_port ~allow_stall_route
                          ~stall_source:(Patchbay_first_class.Mod_utility uid)
                          ~visited_utilities:visited' ~patch ~utility_id:uid
                          ~port:Patchbay_first_class.Out_utility_fire st1 derived
                      in
                      (st2, Emit_derived_trigger derived :: routed_fx)
              | Patchbay_first_class.In_keeper_inbox
              | Patchbay_first_class.In_group_dispatch_one
              | Patchbay_first_class.In_group_route_owner
              | Patchbay_first_class.In_group_broadcast
              | Patchbay_first_class.In_group_quorum _
              | Patchbay_first_class.In_addon_refresh
              | Patchbay_first_class.In_addon_act _
              | Patchbay_first_class.In_fusion_deliberate
              | Patchbay_first_class.In_utility_trigger ->
                  (st, [])))
    | Patchbay_first_class.Mod_addon { run_id; installation_id } -> (
        match cable.to_jack.port with
        | Patchbay_first_class.In_addon_refresh -> (
            match check_sample_hold st ~patch_id:patch.id ~cable ~env with
            | `Stalled ->
                emit_stalled_for_cable ~allow_stall_route ~stall_source
                  ~patch_id:patch.id st ~cable ~env
            | `Quiet -> (st, [])
            | `Deliver digest_opt ->
                let st' =
                  record_dispatch st ~patch_id:patch.id ~cable ~env
                    ~fired_at digest_opt
                in
                ( st',
                  [
                    Trigger_addon_refresh
                      {
                        patch_id = patch.id;
                        run_id;
                        installation_id;
                        envelope = env;
                        endpoints = endpoints_of cable;
                        cable_id = cable.id;
                      };
                  ] ))
        | Patchbay_first_class.In_addon_act action_id ->
            if not patch.operator_authority then
              (st, [])
            else (
              match check_sample_hold st ~patch_id:patch.id ~cable ~env with
              | `Stalled ->
                  emit_stalled_for_cable ~allow_stall_route ~stall_source
                    ~patch_id:patch.id st ~cable ~env
              | `Quiet -> (st, [])
              | `Deliver digest_opt ->
                  let revision_digest =
                    match digest_opt with
                    | Some d -> d
                    | None -> Patchbay_signal.envelope_revision_digest env
                  in
                  let request_id =
                    addon_act_request_id ~patch_id:patch.id ~cable_id:cable.id
                      ~subject_key:env.subject_key ~revision_digest
                  in
                  let st' =
                    record_dispatch st ~patch_id:patch.id ~cable
                      ~env ~fired_at digest_opt
                  in
                  ( st',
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
                          endpoints = endpoints_of cable;
                          cable_id = cable.id;
                        };
                    ] ))
        | Patchbay_first_class.In_keeper_inbox
        | Patchbay_first_class.In_group_dispatch_one
        | Patchbay_first_class.In_group_route_owner
        | Patchbay_first_class.In_group_broadcast
        | Patchbay_first_class.In_group_quorum _
        | Patchbay_first_class.In_utility_slot _
        | Patchbay_first_class.In_fusion_deliberate
        | Patchbay_first_class.In_utility_trigger ->
            (st, []))
    | Patchbay_first_class.Mod_fusion preset -> (
        match cable.to_jack.port with
        | Patchbay_first_class.In_fusion_deliberate ->
            if not patch.operator_authority then
              (st, [])
            else (
              match check_sample_hold st ~patch_id:patch.id ~cable ~env with
              | `Stalled ->
                  emit_stalled_for_cable ~allow_stall_route ~stall_source
                    ~patch_id:patch.id st ~cable ~env
              | `Quiet -> (st, [])
              | `Deliver digest_opt ->
                  let revision_digest =
                    match digest_opt with
                    | Some d -> d
                    | None -> Patchbay_signal.envelope_revision_digest env
                  in
                  let st' =
                    record_dispatch st ~patch_id:patch.id ~cable
                      ~env ~fired_at digest_opt
                  in
                  ( st',
                    [
                      Trigger_fusion_deliberate
                        {
                          patch_id = patch.id;
                          authority = Operator_declared;
                          preset;
                          graph = Patchbay_fusion_wiring.of_patch ~utilities:patch.utilities
                            ~cables:patch.cables ~preset;
                          subject_key = env.subject_key;
                          revision_digest;
                          envelope = env;
                          endpoints = endpoints_of cable;
                          cable_id = cable.id;
                        };
                    ] ))
        | Patchbay_first_class.In_keeper_inbox
        | Patchbay_first_class.In_group_dispatch_one
        | Patchbay_first_class.In_group_route_owner
        | Patchbay_first_class.In_group_broadcast
        | Patchbay_first_class.In_group_quorum _
        | Patchbay_first_class.In_addon_refresh
        | Patchbay_first_class.In_addon_act _
        | Patchbay_first_class.In_utility_slot _
        | Patchbay_first_class.In_utility_trigger ->
            (st, []))
    (* Output-only modules: [validate_in_jack] refuses a cable into them. *)
    | Patchbay_first_class.Mod_goal _
    | Patchbay_first_class.Mod_tasks
    | Patchbay_first_class.Mod_verifier
    | Patchbay_first_class.Mod_schedule _
    | Patchbay_first_class.Mod_board _
    | Patchbay_first_class.Mod_tool _ ->
        (st, [])
  in
  let final_st, raw_fx =
    if is_patch_stalled_fact initial_env.Patchbay_signal.fact then
      route_envelope ~allow_stall_route:false ~stalled_only:true initial_state
        initial_env
    else
      route_envelope ~allow_stall_route:true ~stalled_only:false initial_state
        initial_env
  in
  (final_st, merge_wake_effects raw_fx)

let has_pending_group_inputs st = not (Group_map.is_empty st.group_inboxes)

module Inbox_ids = Set.Make (String)

let reserved_inbox_item st (item : group_inbox_item) =
  let envelope = envelope_with_reserved_visits st item.envelope in
  let envelope = if item.wake = Patchbay_first_class.Wake_carry then envelope else
    submission_with_visits st ~patch_id:item.patch_id ~cable_id:item.cable_id envelope in
  {item with envelope}

let reconcile_group_inboxes ~observed ~rosters ~unreadable_members ?idle_group ~now st =
  let settle_group next (roster : group_roster) =
    let gid = roster.group_id in
    let previous = group_inbox observed ~group_id:gid
      |> List.to_seq |> Seq.map (fun (item : group_inbox_item) -> item.item_id) |> Inbox_ids.of_seq in
    let can_settle (item : group_inbox_item) =
      let possible name = item.exclude_actor <> Some name in
      let members = List.filter_map (fun (name, _) -> if possible name then Some name else None) roster.members in
      let visited name = all_roots_returned ~patch_id:item.patch_id ~cable_id:item.cable_id
          ~recipient:name item.envelope in
      item.wake <> Patchbay_first_class.Wake_carry && item.envelope.causes <> []
      && members <> [] && List.for_all visited members
      && List.for_all (fun name -> not (possible name) || visited name) unreadable_members
    in
    let classify (item : group_inbox_item) =
      if not (Inbox_ids.mem item.item_id previous) then Either.Right item
      else
        let current = reserved_inbox_item next item in
        if can_settle current then Either.Left current else Either.Right item
    in
    let exhausted, waiting = List.partition_map classify (group_inbox next ~group_id:gid) in
    match exhausted with
    | [] -> next
    | _ :: _ ->
        let group_inboxes = match waiting with
          | [] -> Group_map.remove gid next.group_inboxes
          | _ :: _ -> Group_map.add gid waiting next.group_inboxes in
        let source = Patchbay_first_class.Mod_group gid in
        let next = List.fold_left (fun acc (item : group_inbox_item) ->
            match announce_stall acc ~patch_id:item.patch_id ~cable_id:item.cable_id
                    ~scope:(Active_roots source) ~target:source ~source item.envelope with
            | updated, None -> updated
            | updated, Some stalled -> enqueue_source updated ~now ~owner:Owner_in_backlog stalled)
          { next with group_inboxes } exhausted in
        (* A close already owns the simultaneous idle decision for its group,
           including when that close was recovered before its inputs settled. *)
        let close_owns_idle = Delivery_map.exists (fun _ (row : pending_source) ->
            match row.idle_check with
            | Some check -> Patchbay_first_class.equal_slug check.group gid
            | None -> false) next.sources in
        if waiting <> [] || idle_group = Some gid || close_owns_idle || unreadable_members <> []
           || not (List.for_all (fun (_, status) -> status = Member_idle) roster.members)
        then next
        else
          let ids = List.map (fun (item : group_inbox_item) -> `String item.item_id) exhausted in
          let event_id = "idle-" ^ Agent_core_sha256.(digest_string
            (Yojson.Safe.to_string (`List [ `String (Patchbay_first_class.slug_to_string gid); `List ids ])) |> to_hex) in
          let event = Patchbay_producer.envelope (Group_all_idle {event_id; group_id=gid}) in
          let causes = List.concat_map (fun (item : group_inbox_item) -> roots_of_event item.envelope) exhausted
              |> List.sort_uniq Stdlib.compare in
          enqueue_source next ~now ~owner:(Owner_at_event None) {event with causes}
  in
  List.fold_left settle_group st rosters

let can_take_inbox_item keeper_name (item : group_inbox_item) =
  item.exclude_actor <> Some keeper_name
  && (item.wake = Patchbay_first_class.Wake_carry
      || not (all_roots_returned ~patch_id:item.patch_id ~cable_id:item.cable_id
                ~recipient:keeper_name item.envelope))

let drain_group_on_member_idle ~group_id ~keeper_name ?now_unix st =
  let items = group_inbox st ~group_id in
  let rec pop acc = function
    | [] -> None
    | (item : group_inbox_item) :: rest ->
        let item = reserved_inbox_item st item in
        if can_take_inbox_item keeper_name item then
          Some (item, List.rev_append acc rest)
        else
          pop (item :: acc) rest
  in
  match pop [] items with
  | None -> (st, None)
  | Some (item, remaining) ->
      let group_inboxes =
        match remaining with
        | [] -> Group_map.remove group_id st.group_inboxes
        | _ :: _ -> Group_map.add group_id remaining st.group_inboxes
      in
      let st1 = { st with group_inboxes } in
      let st2 =
        match sanitize_now_unix now_unix with
        | None -> st1
        | Some ts ->
            let digest =
              Patchbay_signal.envelope_revision_digest item.envelope
            in
            record_cable_activity st1 ~patch_id:item.patch_id
              ~cable_id:item.cable_id ~write:(Queued_input item.endpoints)
              ~subject_key:item.envelope.subject_key
              ~digest ~fired_at:(Some ts)
      in
      let fx =
        Wake_keeper
          {
            keeper_name;
            wake = item.wake;
            envelope = item.envelope;
            patch_id = item.patch_id;
            endpoints = item.endpoints;
            cable_id = item.cable_id;
            also_via = []; active_via = [];
          }
      in
      (st2, Some fx)

(* Check the same source again after roster I/O. It can drain the idle member's
   waiting item while code evidence is pending. A later close cannot issue a
   second check after this one consumed or declined the group opportunity. *)
let decide_idle_check state ~(expected : pending_source) ~roster ~complete =
  match Delivery_map.find_opt expected.sequence state.sources, expected.idle_check with
  | Some current, Some check when current = expected ->
    let remove st = {st with sources=Delivery_map.remove current.sequence st.sources} in
    (match roster with
     | None -> if complete then retire_closed_code_turns (remove state), None else state,None
     | Some (r:group_roster) ->
       if not (Patchbay_first_class.equal_slug r.group_id check.group) then state,None
       else
         (* Prefer the Keeper that closed. The durable check belongs to its
            group; removal of that Keeper cannot discard another member's work. *)
         let closing, others = List.partition (fun (name,_) -> String.equal name check.keeper) r.members in
         let waiting = group_inbox state ~group_id:check.group in
         let ready = match waiting with
           | [] -> None
           | _ :: _ -> List.find_map (function
               | _, Member_busy -> None
               | keeper_name, Member_idle ->
                   let next, wake = drain_group_on_member_idle ~group_id:check.group
                       ~keeper_name ~now_unix:current.observed_at state in
                   Option.map (fun w -> next,w) wake) (closing @ others) in
         (match ready with
          | Some (next,wake) -> remove next,Some wake
          | None when not complete -> state,None
          | None when waiting <> [] ->
              let waiting = List.map (reserved_inbox_item state) waiting in
              let may_take_later = List.exists (function
                | _, Member_idle -> false
                | keeper, Member_busy -> List.exists (can_take_inbox_item keeper) waiting) r.members in
              if may_take_later then state,None else retire_closed_code_turns (remove state),None
          | None when List.assoc_opt check.keeper r.members <> Some Member_idle
                    || List.exists (fun (_,s) -> s=Member_busy) r.members ->
              retire_closed_code_turns (remove state),None
          | None when Code_map.mem check.close_id state.code_sources -> state,None
          | None ->
              let base = remove state in
              let env = envelope_with_reserved_visits base current.envelope in
              enqueue_source ~required_measurements:current.required_measurements ~required_board:current.required_board
                ~order:current.order ?code_turn_ref:current.code_turn_ref base ~now:current.observed_at ~owner:current.owner env, None))
  | (Some _ | None),(Some _ | None) -> state,None

(* --- Strict Yojson 3.x serialization (zero Yojson.Safe.Util opens) --- *)

let ( let* ) = Result.bind
let ( let+ ) x f = Result.map f x

let json_kind : Yojson.Safe.t -> string = function
  | `Null -> "null"
  | `Bool _ -> "bool"
  | `Int _ -> "int"
  | `Intlit _ -> "intlit"
  | `Float _ -> "float"
  | `String _ -> "string"
  | `Assoc _ -> "object"
  | `List _ -> "array"

let expect_json_assoc ~ctx :
    Yojson.Safe.t -> ((string * Yojson.Safe.t) list, string) result = function
  | `Assoc fields -> Ok fields
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as v
    ->
      Error (Printf.sprintf "%s: expected object, got %s" ctx (json_kind v))

let expect_json_list ~ctx : Yojson.Safe.t -> (Yojson.Safe.t list, string) result
    = function
  | `List items -> Ok items
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) as
    v ->
      Error (Printf.sprintf "%s: expected array, got %s" ctx (json_kind v))

let expect_json_string ~ctx : Yojson.Safe.t -> (string, string) result =
  function
  | `String s -> Ok s
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as v
    ->
      Error (Printf.sprintf "%s: expected string, got %s" ctx (json_kind v))

let expect_json_string_opt ~ctx :
    Yojson.Safe.t -> (string option, string) result = function
  | `Null -> Ok None
  | `String s -> Ok (Some s)
  | (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as v ->
      Error
        (Printf.sprintf "%s: expected string or null, got %s" ctx (json_kind v))

let expect_json_int ~ctx : Yojson.Safe.t -> (int, string) result = function
  | `Int n -> Ok n
  | (`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) as
    v ->
      Error (Printf.sprintf "%s: expected int, got %s" ctx (json_kind v))

let expect_json_float_opt ~ctx :
    Yojson.Safe.t -> (float option, string) result = function
  | `Null -> Ok None
  | `Float f ->
      if Float.is_finite f then
        Ok (Some f)
      else
        Error (Printf.sprintf "%s: float must be finite" ctx)
  | `Int n -> Ok (Some (float_of_int n))
  | (`Bool _ | `Intlit _ | `String _ | `Assoc _ | `List _) as v ->
      Error
        (Printf.sprintf "%s: expected number or null, got %s" ctx (json_kind v))

let check_allowed_fields ~ctx ~allowed fields =
  let rec loop seen = function
    | [] -> Ok ()
    | (k, _) :: rest ->
        if List.exists (String.equal k) seen then
          Error (Printf.sprintf "%s: duplicate field '%s'" ctx k)
        else if not (List.exists (String.equal k) allowed) then
          Error (Printf.sprintf "%s: unknown field '%s'" ctx k)
        else
          loop (k :: seen) rest
  in
  loop [] fields

let require_field ~ctx fields key =
  match List.assoc_opt key fields with
  | Some v -> Ok v
  | None -> Error (Printf.sprintf "%s: missing required field '%s'" ctx key)

let is_blank s = String.equal (String.trim s) ""

let require_string ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_json_string ~ctx:(ctx ^ "." ^ key) v

let require_non_blank_string ~ctx fields key =
  let* s = require_string ~ctx fields key in
  if is_blank s then
    Error (Printf.sprintf "%s.%s: must not be blank" ctx key)
  else
    Ok s

let require_non_blank_string_opt ~ctx fields key =
  let* v = require_field ~ctx fields key in
  let* opt = expect_json_string_opt ~ctx:(ctx ^ "." ^ key) v in
  match opt with
  | None -> Ok None
  | Some s ->
      if is_blank s then
        Error (Printf.sprintf "%s.%s: must not be blank when non-null" ctx key)
      else
        Ok (Some s)

let require_patch_id ~ctx fields key =
  let* raw = require_string ~ctx fields key in
  match Patchbay_toml.validate_patch_id raw with
  | Ok id -> Ok id
  | Error msg -> Error (Printf.sprintf "%s.%s: %s" ctx key msg)

let require_int ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_json_int ~ctx:(ctx ^ "." ^ key) v

let require_float_opt ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_json_float_opt ~ctx:(ctx ^ "." ^ key) v

let require_list ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_json_list ~ctx:(ctx ^ "." ^ key) v

let map_result_indexed fn items =
  let rec loop idx acc = function
    | [] -> Ok (List.rev acc)
    | x :: xs ->
        let* v = fn idx x in
        loop (idx + 1) (v :: acc) xs
  in
  loop 0 [] items

let payload_ref_to_yojson (r : Patchbay_first_class.payload_ref) : Yojson.Safe.t =
  `Assoc
    [
      ("kind", `String (Patchbay_first_class.payload_ref_kind_to_string r.kind));
      ("id", `String r.id);
      ("revision_digest", `String r.revision_digest);
    ]

let payload_ref_of_yojson ~ctx j =
  let* fields = expect_json_assoc ~ctx j in
  let* () =
    check_allowed_fields ~ctx ~allowed:[ "kind"; "id"; "revision_digest" ]
      fields
  in
  let* kind_raw = require_string ~ctx fields "kind" in
  let* kind =
    match Patchbay_first_class.payload_ref_kind_of_string kind_raw with
    | Some k -> Ok k
    | None -> Error (Printf.sprintf "%s.kind: unknown kind '%s'" ctx kind_raw)
  in
  let* id = require_non_blank_string ~ctx fields "id" in
  let+ revision_digest =
    require_non_blank_string ~ctx fields "revision_digest"
  in
  { Patchbay_first_class.kind; id; revision_digest }

let module_addr_to_yojson (a : Patchbay_first_class.module_addr) : Yojson.Safe.t =
  `String (Patchbay_first_class.module_addr_to_string a)

let module_addr_of_yojson ~ctx j =
  let* raw = expect_json_string ~ctx j in
  match Patchbay_first_class.parse_module_addr raw with
  | Ok addr -> Ok addr
  | Error msg -> Error (Printf.sprintf "%s: %s" ctx msg)

let trigger_fact_to_yojson (f : Patchbay_signal.trigger_fact) : Yojson.Safe.t =
  match f with
  | Patchbay_signal.Tool_called { tool_name } ->
      `Assoc
        [ ("kind", `String "tool_called"); ("tool_name", `String tool_name) ]
  | Patchbay_signal.Tool_succeeded { tool_name } ->
      `Assoc
        [ ("kind", `String "tool_succeeded"); ("tool_name", `String tool_name) ]
  | Patchbay_signal.Tool_failed { tool_name } ->
      `Assoc
        [ ("kind", `String "tool_failed"); ("tool_name", `String tool_name) ]
  | Patchbay_signal.Turn_closed -> `Assoc [ ("kind", `String "turn_closed") ]
  | Patchbay_signal.Task_submitted ->
      `Assoc [ ("kind", `String "task_submitted") ]
  | Patchbay_signal.Task_created ->
      `Assoc [ ("kind", `String "task_created") ]
  | Patchbay_signal.Task_transitioned transition ->
      `Assoc
        [
          ("kind", `String "task_transitioned");
          ( "to_status",
            `String (Patchbay_signal.task_transition_to_string transition) );
        ]
  | Patchbay_signal.Goal_phase_changed phase ->
      `Assoc
        [
          ("kind", `String "goal_phase_changed");
          ("to_phase", `String (Patchbay_signal.goal_phase_to_string phase));
        ]
  | Patchbay_signal.Goal_criterion_reviewed ->
      `Assoc [ ("kind", `String "goal_criterion_reviewed") ]
  | Patchbay_signal.Verification_verdict { verdict; producer } ->
      let base =
        [
          ("kind", `String "verification_verdict");
          ("verdict", `String (Patchbay_signal.verdict_to_string verdict));
        ]
      in
      `Assoc
        (match producer with
        | None -> base
        | Some p -> base @ [ ("producer", `String p) ])
  | Patchbay_signal.Addon_output_committed { output_id } ->
      `Assoc
        [
          ("kind", `String "addon_output_committed");
          ("output_id", `String output_id);
        ]
  | Patchbay_signal.Addon_action_completed { action_id } ->
      `Assoc
        [
          ("kind", `String "addon_action_completed");
          ("action_id", `String action_id);
        ]
  | Patchbay_signal.Fusion_finished {result;subject} ->
      `Assoc ["kind",`String "fusion_finished";
        "result",`String (match result with Fusion_settled -> "settled" | Fusion_degraded -> "degraded");
        "subject",Option.fold ~none:`Null ~some:payload_ref_to_yojson subject]
  | Patchbay_signal.Schedule_tick { keeper_name; message } ->
      `Assoc [ "kind", `String "schedule_tick"; "keeper_name", `String keeper_name;
               "message", `String message ]
  | Patchbay_signal.Group_all_idle ->
      `Assoc [ ("kind", `String "group_all_idle") ]
  | (Patchbay_signal.Patch_stalled subject | Patchbay_signal.Barrier_released subject) as fact ->
      `Assoc (("kind", `String (Patchbay_signal.trigger_fact_to_string fact)) ::
        Option.to_list (Option.map (fun pointer -> "subject",payload_ref_to_yojson pointer) subject))

let trigger_fact_of_yojson ~ctx j =
  let only_kind fields value =
    let+ () = check_allowed_fields ~ctx ~allowed:[ "kind" ] fields in
    value
  in
  let* fields = expect_json_assoc ~ctx j in
  let* kind = require_string ~ctx fields "kind" in
  match kind with
  | "tool_called" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "tool_name" ] fields
      in
      let+ tool_name = require_non_blank_string ~ctx fields "tool_name" in
      Patchbay_signal.Tool_called { tool_name }
  | "tool_succeeded" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "tool_name" ] fields
      in
      let+ tool_name = require_non_blank_string ~ctx fields "tool_name" in
      Patchbay_signal.Tool_succeeded { tool_name }
  | "tool_failed" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "tool_name" ] fields
      in
      let+ tool_name = require_non_blank_string ~ctx fields "tool_name" in
      Patchbay_signal.Tool_failed { tool_name }
  | "turn_closed" -> only_kind fields Patchbay_signal.Turn_closed
  | "task_submitted" -> only_kind fields Patchbay_signal.Task_submitted
  | "task_created" -> only_kind fields Patchbay_signal.Task_created
  | "task_transitioned" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "to_status" ] fields
      in
      let* raw = require_string ~ctx fields "to_status" in
      (match Patchbay_signal.task_transition_of_string raw with
      | Some transition -> Ok (Patchbay_signal.Task_transitioned transition)
      | None ->
          Error (Printf.sprintf "%s.to_status: unknown status '%s'" ctx raw))
  | "goal_phase_changed" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "to_phase" ] fields
      in
      let* raw = require_string ~ctx fields "to_phase" in
      (match Patchbay_signal.goal_phase_of_string raw with
      | Some phase -> Ok (Patchbay_signal.Goal_phase_changed phase)
      | None -> Error (Printf.sprintf "%s.to_phase: unknown phase '%s'" ctx raw))
  | "verification_verdict" ->
      let* () =
        check_allowed_fields ~ctx
          ~allowed:[ "kind"; "verdict"; "producer" ] fields
      in
      let* raw = require_string ~ctx fields "verdict" in
      let* producer =
        match List.assoc_opt "producer" fields with
        | None -> Ok None
        | Some v -> (
            let* opt = expect_json_string_opt ~ctx:(ctx ^ ".producer") v in
            match opt with
            | None -> Ok None
            | Some s ->
                if is_blank s then
                  Error
                    (Printf.sprintf
                       "%s.producer: must not be blank when non-null" ctx)
                else
                  Ok (Some s))
      in
      (match Patchbay_signal.verdict_of_string raw with
      | Some verdict ->
          Ok (Patchbay_signal.Verification_verdict { verdict; producer })
      | None ->
          Error (Printf.sprintf "%s.verdict: unknown verdict '%s'" ctx raw))
  | "addon_output_committed" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "output_id" ] fields
      in
      let+ output_id = require_non_blank_string ~ctx fields "output_id" in
      Patchbay_signal.Addon_output_committed { output_id }
  | "addon_action_completed" ->
      let* () =
        check_allowed_fields ~ctx ~allowed:[ "kind"; "action_id" ] fields
      in
      let+ action_id = require_non_blank_string ~ctx fields "action_id" in
      Patchbay_signal.Addon_action_completed { action_id }
  | "fusion_finished" ->
      let* () = check_allowed_fields ~ctx ~allowed:["kind";"result";"subject"] fields in
      let* raw = require_string ~ctx fields "result" in
      let* result = match raw with
        | "settled" -> Ok Patchbay_signal.Fusion_settled
        | "degraded" -> Ok Patchbay_signal.Fusion_degraded
        | _ -> Error (ctx ^ ": unknown Fusion result") in
      let* raw = require_field ~ctx fields "subject" in
      let+ subject = match raw with `Null -> Ok None | raw ->
        let+ pointer = payload_ref_of_yojson ~ctx:(ctx ^ ".subject") raw in Some pointer in
      Patchbay_signal.Fusion_finished {result;subject}
  | "goal_criterion_reviewed" ->
      only_kind fields Patchbay_signal.Goal_criterion_reviewed
  | "schedule_tick" ->
      let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "keeper_name"; "message" ] fields in
      let* keeper_name = require_non_blank_string ~ctx fields "keeper_name" in
      let+ message = require_string ~ctx fields "message" in
      Patchbay_signal.Schedule_tick { keeper_name; message }
  | "group_all_idle" -> only_kind fields Patchbay_signal.Group_all_idle
  | "patch_stalled" | "barrier_released" ->
      let* () = check_allowed_fields ~ctx ~allowed:["kind";"subject"] fields in
      let+ subject = match List.assoc_opt "subject" fields with
        | None -> Ok None
        | Some raw -> Result.map Option.some (payload_ref_of_yojson ~ctx:(ctx ^ ".subject") raw) in
      if String.equal kind "patch_stalled" then Patchbay_signal.Patch_stalled subject
      else Patchbay_signal.Barrier_released subject
  | other ->
      Error (Printf.sprintf "%s.kind: unknown trigger_fact '%s'" ctx other)

let causal_roots_to_yojson = Patchbay_task_input.roots_to_yojson
let causal_roots_of_yojson = Patchbay_task_input.roots_of_yojson

let envelope_to_yojson (env : Patchbay_signal.trigger_envelope) : Yojson.Safe.t
    =
  `Assoc
    ([
      ("event_id", `String env.event_id);
      ("source", module_addr_to_yojson env.source);
      ("subject_key", `String env.subject_key);
      ("fact", trigger_fact_to_yojson env.fact);
      ("refs", `List (List.map payload_ref_to_yojson env.refs));
      ( "actor",
        match env.actor with
        | None -> `Null
        | Some a -> `String a );
    ] @ (match env.causes with [] -> [] | roots -> [ "causes", causal_roots_to_yojson roots ]))

let envelope_of_yojson ~ctx j =
  let* fields = expect_json_assoc ~ctx j in
  let* () =
    check_allowed_fields ~ctx
      ~allowed:[ "event_id"; "source"; "subject_key"; "fact"; "refs"; "actor"; "causes" ]
      fields
  in
  let* event_id = require_non_blank_string ~ctx fields "event_id" in
  let* source_v = require_field ~ctx fields "source" in
  let* source = module_addr_of_yojson ~ctx:(ctx ^ ".source") source_v in
  let* subject_key = require_non_blank_string ~ctx fields "subject_key" in
  let* fact_v = require_field ~ctx fields "fact" in
  let* fact = trigger_fact_of_yojson ~ctx:(ctx ^ ".fact") fact_v in
  let* () = match fact with
    | Fusion_finished {subject=Some p;_} | Patch_stalled (Some p) | Barrier_released (Some p)
      when not (String.equal p.id subject_key) -> Error (ctx ^ ": derived subject does not match its key")
    | Tool_called _ | Tool_succeeded _ | Tool_failed _ | Turn_closed | Task_created
    | Task_submitted | Task_transitioned _ | Verification_verdict _ | Group_all_idle
    | Goal_phase_changed _ | Goal_criterion_reviewed | Addon_output_committed _
    | Addon_action_completed _ | Fusion_finished _ | Barrier_released _ | Patch_stalled _
    | Schedule_tick _ -> Ok () in
  let* ref_items = require_list ~ctx fields "refs" in
  let* refs =
    map_result_indexed
      (fun i rj ->
        payload_ref_of_yojson ~ctx:(Printf.sprintf "%s.refs[%d]" ctx i) rj)
      ref_items
  in
  let* causes = match List.assoc_opt "causes" fields with
    | None -> Ok [] | Some raw -> causal_roots_of_yojson raw in
  let+ actor = require_non_blank_string_opt ~ctx fields "actor" in
  { Patchbay_signal.event_id; source; subject_key; fact; refs; actor; causes }

let cable_ref_to_yojson cable =
  `Assoc [ "patch_id", `String cable.ref_patch_id; "cable_id", `String cable.ref_cable_id ]

let cable_ref_of_yojson ~ctx json =
  let* fields = expect_json_assoc ~ctx json in
  let* () = check_allowed_fields ~ctx ~allowed:[ "patch_id"; "cable_id" ] fields in
  let* ref_patch_id = require_patch_id ~ctx fields "patch_id" in
  let+ ref_cable_id = require_non_blank_string ~ctx fields "cable_id" in
  { ref_patch_id; ref_cable_id }

let wake_cables_to_yojson (receipt : wake_receipt) =
  `List (List.map cable_ref_to_yojson (receipt.primary :: receipt.also_via))

let wake_cables_of_yojson ~ctx json =
  let* rows = expect_json_list ~ctx:(ctx ^ ".cables") json in
  let* cables = map_result_indexed
      (fun i -> cable_ref_of_yojson ~ctx:(Printf.sprintf "%s.cables[%d]" ctx i)) rows in
  match cables with
  | [] -> Error (ctx ^ " requires a cable")
  | primary :: also_via ->
      if List.compare_lengths cables (List.sort_uniq compare_cable cables) <> 0
      then Error (ctx ^ " repeats a cable")
      else Ok (primary, also_via)

let active_via_fields = function
  | [] -> []
  | cables -> [ "active_via", `List (List.map cable_ref_to_yojson cables) ]

let read_active_via ~ctx fields also_via =
  match List.assoc_opt "active_via" fields with
  | None -> Ok []
  | Some raw ->
      let* items = expect_json_list ~ctx:(ctx ^ ".active_via") raw in
      let* cables = map_result_indexed (fun i -> cable_ref_of_yojson ~ctx:(Printf.sprintf "%s.active_via[%d]" ctx i)) items in
      if List.for_all (fun c -> List.mem c also_via) cables &&
         List.compare_lengths cables (List.sort_uniq compare_cable cables) = 0 then Ok cables
      else Error (ctx ^ ": active_via must name unique secondary cables")

let schedule_wake_to_yojson route =
  `Assoc ([ "cables", `List (List.map cable_ref_to_yojson (route.primary_cable :: route.other_cables));
            "wake_at", `Float route.wake_at ] @ active_via_fields route.active_cables)

let schedule_wake_of_yojson json =
  let ctx = "scheduled Patchbay wake" in
  let* fields = expect_json_assoc ~ctx json in
  let* () = check_allowed_fields ~ctx ~allowed:["cables"; "wake_at"; "active_via"] fields in
  let* raw = require_field ~ctx fields "cables" in
  let* primary_cable, other_cables = wake_cables_of_yojson ~ctx raw in
  let* active_cables = read_active_via ~ctx fields other_cables in
  let* wake_at = require_float_opt ~ctx fields "wake_at" in
  match wake_at with
  | Some wake_at when Float.is_finite wake_at ->
      Ok { primary_cable; other_cables; active_cables; wake_at }
  | None | Some _ -> Error (ctx ^ ": invalid wake_at")

let wake_receipt_to_yojson (receipt : wake_receipt) =
  `Assoc ([ "cables", wake_cables_to_yojson receipt;
            "event", envelope_to_yojson receipt.event ]
          @ active_via_fields receipt.active_via
          @ (if receipt.steer then [ "steer", `Bool true ] else []))

let wake_receipt_of_yojson json =
  let ctx = "patchbay wake receipt" in
  let* fields = expect_json_assoc ~ctx json in
  let* () = check_allowed_fields ~ctx ~allowed:[ "cables"; "active_via"; "event"; "steer" ] fields in
  let* rows = require_field ~ctx fields "cables" in
  let* primary, also_via = wake_cables_of_yojson ~ctx rows in
  let* raw = require_field ~ctx fields "event" in
  let* event = envelope_of_yojson ~ctx:(ctx ^ ".event") raw in
  let* steer =
    match List.assoc_opt "steer" fields with
    | None | Some (`Bool false) -> Ok false
    | Some (`Bool true) ->
        if Option.is_some (addon_output event) then Ok true
        else Error (ctx ^ ": only a committed add-on output may steer")
    | Some _ -> Error (ctx ^ ": steer must be a boolean")
  in
  let+ active_via = read_active_via ~ctx fields also_via in
  { steer; primary; also_via; active_via; event }

let endpoint_fields = function
  | None -> []
  | Some (from_jack, to_jack) ->
      ["from_jack", `String (Patchbay_first_class.out_jack_to_string from_jack);
       "to_jack", `String (Patchbay_first_class.in_jack_to_string to_jack)]

let read_endpoints ~ctx fields =
  match List.assoc_opt "from_jack" fields, List.assoc_opt "to_jack" fields with
  | None, None -> Ok None
  | Some (`String source), Some (`String target) ->
      let* from_jack = Patchbay_first_class.parse_out_jack source in
      let+ to_jack = Patchbay_first_class.parse_in_jack target in
      Some (from_jack, to_jack)
  | _ -> Error (ctx ^ ": original jacks must be a pair")

let check_receiving_jack ~ctx endpoints accepts =
  match endpoints with
  | None -> Ok ()
  | Some (_, jack) ->
      if accepts jack then Ok ()
      else Error (Printf.sprintf "%s: original input %s disagrees with its receiver"
                    ctx (Patchbay_first_class.in_jack_to_string jack))

let accepts_delivery (target : delivery_target) (jack : Patchbay_first_class.in_jack) =
  let open Patchbay_first_class in
  let matches owner port = equal_module_addr jack.target owner && equal_in_port jack.port port in
  match target with
  | Keeper {name; _} ->
      (* A group selected this member at the time of dispatch. Its current
         roster cannot prove or disprove that earlier selection. *)
      (match jack.target with
       | Mod_group _ -> true
       | Mod_keeper keeper -> String.equal keeper name
       | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_fusion _ | Mod_board _
       | Mod_schedule _ | Mod_addon _ | Mod_tool _ | Mod_utility _ -> false)
  | Addon_refresh {run_id; installation_id}
  | Addon_observation {run_id; installation_id; _} ->
      matches (Mod_addon {run_id; installation_id}) In_addon_refresh
  | Addon_act {run_id; installation_id; action_id; _} ->
      matches (Mod_addon {run_id; installation_id}) (In_addon_act action_id)
  | Fusion {preset; _} -> matches (Mod_fusion preset) In_fusion_deliberate

let direct_output (item : pending_delivery) name =
  let open Patchbay_first_class in
  let selected =
    match item.endpoints with
    | Some (src, dst) when allows_steer src dst ->
        Some ((src.owner, src.port), dst.target)
    | None | Some _ -> None in
  let output =
    Option.map (fun (_, id) -> item.event.source, Out_addon_output id) (addon_output item.event) in
  let same_source (a, p) (b, q) = equal_module_addr a b && equal_out_port p q in
  Patchbay_wake_laws.Delivery.bound same_source equal_module_addr selected output (Mod_keeper name)

let keeper_offer (item : pending_delivery) =
  let module D = Patchbay_wake_laws.Delivery in
  match item.target with
  | Keeper {name; wake; active_via; due_at; _} ->
      let* () = check_receiving_jack ~ctx:"Keeper delivery" item.endpoints (accepts_delivery item.target) in
      let direct = D.cue wake && direct_output item name in
      (match D.replay Float.is_finite Float.equal ( <= ) wake direct
               (active_via <> []) item.planned_at due_at with
       | Some offer -> Ok offer
       | None when D.cue wake && not direct ->
           Error "steer needs its original matching direct output and Keeper inbox"
       | None -> Error "Keeper delivery timing or active contributors disagree with its wake mode")
  | Addon_refresh _ | Addon_observation _ | Addon_act _ | Fusion _ -> Error "expected a Keeper delivery"

let check_delivery (item : pending_delivery) =
  match item.target with
  | Keeper _ -> Result.map ignore (keeper_offer item)
  | Addon_refresh _ | Addon_observation _ | Addon_act _ | Fusion _ ->
      if Float.is_finite item.planned_at then
        check_receiving_jack ~ctx:"delivery" item.endpoints (accepts_delivery item.target)
      else Error "invalid planned_at"

let inbox_item_to_yojson (item : group_inbox_item) : Yojson.Safe.t =
  `Assoc
    ([
      ("item_id", `String item.item_id);
      ("patch_id", `String item.patch_id);
      ("group_id", `String (Patchbay_first_class.slug_to_string item.group_id));
      ("envelope", envelope_to_yojson item.envelope);
      ("wake", `String (Patchbay_first_class.wake_mode_to_string item.wake));
      ( "exclude_actor",
        match item.exclude_actor with
        | None -> `Null
        | Some a -> `String a );
      ("cable_id", `String item.cable_id);
    ] @ endpoint_fields item.endpoints)

let inbox_item_of_yojson ~ctx ~expected_group_id j =
  let* fields = expect_json_assoc ~ctx j in
  let* () =
    check_allowed_fields ~ctx
      ~allowed:
        [
          "item_id";
          "from_jack"; "to_jack";
          "patch_id";
          "group_id";
          "envelope";
          "wake";
          "exclude_actor";
          "cable_id";
        ]
      fields
  in
  let* endpoints = read_endpoints ~ctx fields in
  let* item_id = require_non_blank_string ~ctx fields "item_id" in
  let* patch_id = require_patch_id ~ctx fields "patch_id" in
  let* gid_raw = require_string ~ctx fields "group_id" in
  let* group_id = Patchbay_first_class.validate_slug gid_raw in
  let* () =
    if Patchbay_first_class.equal_slug group_id expected_group_id then
      Ok ()
    else
      Error
        (Printf.sprintf "%s.group_id '%s' does not match enclosing group '%s'"
           ctx gid_raw
           (Patchbay_first_class.slug_to_string expected_group_id))
  in
  let* () = check_receiving_jack ~ctx endpoints (fun (jack : Patchbay_first_class.in_jack) ->
      Patchbay_first_class.equal_module_addr jack.target (Patchbay_first_class.Mod_group group_id)) in
  let* env_v = require_field ~ctx fields "envelope" in
  let* envelope = envelope_of_yojson ~ctx:(ctx ^ ".envelope") env_v in
  let* wake_raw = require_string ~ctx fields "wake" in
  let* wake =
    match Patchbay_first_class.wake_mode_of_string wake_raw with
    | Some w when Patchbay_wake_laws.Delivery.cue w ->
        Error (ctx ^ ": group inbox items cannot steer")
    | Some w -> Ok w
    | None -> Error (Printf.sprintf "%s.wake: unknown wake '%s'" ctx wake_raw)
  in
  let* exclude_actor = require_non_blank_string_opt ~ctx fields "exclude_actor" in
  let+ cable_id = require_non_blank_string ~ctx fields "cable_id" in
  { item_id; endpoints; patch_id; group_id; envelope; wake; exclude_actor; cable_id }

let check_unique_slots ~ctx slots =
  let rec loop seen = function
    | [] -> Ok ()
    | (slot, _) :: rest ->
        if List.exists (String.equal slot) seen then
          Error (Printf.sprintf "%s.arrivals: duplicate slot '%s'" ctx slot)
        else
          loop (slot :: seen) rest
  in
  loop [] slots

let decode_join_arrival_row i row =
  let rctx = Printf.sprintf "join_arrivals[%d]" i in
  let* rf = expect_json_assoc ~ctx:rctx row in
  let* () =
    check_allowed_fields ~ctx:rctx
      ~allowed:[ "patch_id"; "utility_id"; "subject_key"; "arrivals" ]
      rf
  in
  let* patch_id = require_patch_id ~ctx:rctx rf "patch_id" in
  let* utility_id = require_non_blank_string ~ctx:rctx rf "utility_id" in
  let* subject_key = require_non_blank_string ~ctx:rctx rf "subject_key" in
  let* arows = require_list ~ctx:rctx rf "arrivals" in
  let* slots =
    map_result_indexed
      (fun j arow ->
        let actx = Printf.sprintf "%s.arrivals[%d]" rctx j in
        let* af = expect_json_assoc ~ctx:actx arow in
        let* () =
          check_allowed_fields ~ctx:actx ~allowed:[ "slot"; "envelope" ] af
        in
        let* slot = require_non_blank_string ~ctx:actx af "slot" in
        let* ev = require_field ~ctx:actx af "envelope" in
        let+ env = envelope_of_yojson ~ctx:(actx ^ ".envelope") ev in
        (slot, env))
      arows
  in
  let+ () = check_unique_slots ~ctx:rctx slots in
  ((patch_id, utility_id, subject_key), slots)

let decode_digest_row ~section i row =
  let rctx = Printf.sprintf "%s[%d]" section i in
  let* rf = expect_json_assoc ~ctx:rctx row in
  let* () =
    check_allowed_fields ~ctx:rctx
      ~allowed:[ "patch_id"; "cable_id"; "subject_key"; "digest" ]
      rf
  in
  let* patch_id = require_patch_id ~ctx:rctx rf "patch_id" in
  let* cable_id = require_non_blank_string ~ctx:rctx rf "cable_id" in
  let* subject_key = require_non_blank_string ~ctx:rctx rf "subject_key" in
  let+ digest = require_non_blank_string ~ctx:rctx rf "digest" in
  ((patch_id, cable_id, subject_key), digest)

let decode_held_input i row =
  let ctx = Printf.sprintf "sample_hold_digests[%d]" i in
  let* fields = expect_json_assoc ~ctx row in
  let* key, latest_revision =
    let base = fields |> List.remove_assoc "goal_phases" |> List.remove_assoc "submission" in
    decode_digest_row ~section:"sample_hold_digests" i (`Assoc base) in
  let* submission = match List.assoc_opt "submission" fields with
    | None -> Ok None
    | Some raw ->
        let ctx = ctx ^ ".submission" in
        let* fields = expect_json_assoc ~ctx raw in
        let* () = check_allowed_fields ~ctx ~allowed:["identity";"recipients"] fields in
        let* identity = require_string ~ctx fields "identity" in
        let* names = require_list ~ctx fields "recipients" in
        let* recipients = map_result_indexed (fun _ -> expect_json_string ~ctx) names in
        if valid_receipt_digest identity && not (List.exists is_blank recipients)
           && recipients = List.sort_uniq String.compare recipients
        then Ok (Some {identity;recipients}) else Error (ctx ^ ": invalid submission receipt") in
  let* goal_phases = match List.assoc_opt "goal_phases" fields with
    | None -> Ok []
    | Some raw ->
        let* phases = expect_json_assoc ~ctx:(ctx ^ ".goal_phases") raw in
        let rec read acc = function
          | [] -> Ok (List.rev acc)
          | (label, value) :: rest ->
              let* digest = expect_json_string ~ctx value in
              match Patchbay_signal.goal_phase_of_string label with
              | Some phase when not (is_blank digest) && not (List.mem_assoc phase acc) ->
                  read ((phase, digest) :: acc) rest
              | Some _ | None -> Error (ctx ^ ": invalid or repeated Goal phase " ^ label)
        in read [] phases
  in
  Ok (key, {latest_revision; goal_phases; submission})

let decode_cable_activity_row i row =
  let rctx = Printf.sprintf "cable_activity[%d]" i in
  let* rf = expect_json_assoc ~ctx:rctx row in
  let* () =
    check_allowed_fields ~ctx:rctx
      ~allowed:[ "patch_id"; "cable_id"; "from_jack"; "to_jack"; "subject_key";
                 "digest"; "fired_at" ]
      rf
  in
  let* patch_id = require_patch_id ~ctx:rctx rf "patch_id" in
  let* cable_id = require_non_blank_string ~ctx:rctx rf "cable_id" in
  let* wiring = read_endpoints ~ctx:rctx rf in
  let* subject_key = require_non_blank_string ~ctx:rctx rf "subject_key" in
  let* digest = require_non_blank_string ~ctx:rctx rf "digest" in
  let+ fired_at = require_float_opt ~ctx:rctx rf "fired_at" in
  ((patch_id, cable_id), { wiring; subject_key; digest; fired_at })

let decode_cursor_row i row =
  let rctx = Printf.sprintf "group_rr_cursor[%d]" i in
  let* rf = expect_json_assoc ~ctx:rctx row in
  let* () =
    check_allowed_fields ~ctx:rctx ~allowed:[ "group_id"; "cursor" ] rf
  in
  let* g_raw = require_string ~ctx:rctx rf "group_id" in
  let* gid = Patchbay_first_class.validate_slug g_raw in
  let* cursor = require_int ~ctx:rctx rf "cursor" in
  if cursor < 0 then
    Error (Printf.sprintf "%s.cursor must be >= 0, got %d" rctx cursor)
  else
    Ok (gid, cursor)

let decode_inbox_row i row =
  let rctx = Printf.sprintf "group_inboxes[%d]" i in
  let* rf = expect_json_assoc ~ctx:rctx row in
  let* () =
    check_allowed_fields ~ctx:rctx ~allowed:[ "group_id"; "items" ] rf
  in
  let* g_raw = require_string ~ctx:rctx rf "group_id" in
  let* gid = Patchbay_first_class.validate_slug g_raw in
  let* irows = require_list ~ctx:rctx rf "items" in
  let+ items =
    map_result_indexed
      (fun j irow ->
        let ictx = Printf.sprintf "%s.items[%d]" rctx j in
        inbox_item_of_yojson ~ctx:ictx ~expected_group_id:gid irow)
      irows
  in
  (gid, items)

(* The complete envelope in each row owns its work identity. Rows of a
   Task and Goal with the same raw id are independent, including on restart. *)
let build_join_arrivals rows =
  let insert ~patch_id ~utility_id ~subject_key acc (slot, (env : Patchbay_signal.trigger_envelope)) =
    let* map = acc in
    if not (String.equal subject_key env.subject_key) then
      Error "join_arrivals: row subject differs from the arrival"
    else
      let subject = join_subject env in
      let key = (patch_id, utility_id, subject) in
      let slots = Option.value (Join_map.find_opt key map) ~default:[] in
      Ok (Join_map.add key ((slot, env) :: slots) map)
  in
  let read_row acc ((patch_id, utility_id, subject_key), arrivals) =
    let* map = acc in
    let* groups =
      List.fold_left (insert ~patch_id ~utility_id ~subject_key)
        (Ok Join_map.empty) arrivals
    in
    Join_map.fold
      (fun ((_, _, subject) as key) slots acc ->
        let* map = acc in
        if Join_map.mem key map then
          Error (Printf.sprintf "join_arrivals: duplicate key (%s, %s, %s)"
                   patch_id utility_id (subject_label subject))
        else Ok (Join_map.add key (List.rev slots) map))
      groups (Ok map)
  in
  List.fold_left read_row (Ok Join_map.empty) rows

let build_unique_scoped_map ~section rows =
  let rec loop acc = function
    | [] -> Ok acc
    | (((patch_id, item_id, subject_key) as key), value) :: rest ->
        if Scoped_map.mem key acc then
          Error
            (Printf.sprintf "%s: duplicate key (%s, %s, %s)" section patch_id
               item_id subject_key)
        else
          loop (Scoped_map.add key value acc) rest
  in
  loop Scoped_map.empty rows

let build_unique_cable_map ~section rows =
  let rec loop acc = function
    | [] -> Ok acc
    | (((patch_id, cable_id) as key), value) :: rest ->
        if Cable_map.mem key acc then
          Error
            (Printf.sprintf "%s: duplicate key (%s, %s)" section patch_id
               cable_id)
        else
          loop (Cable_map.add key value acc) rest
  in
  loop Cable_map.empty rows

let build_unique_group_map ~section ~keep_value rows =
  let rec loop seen acc = function
    | [] -> Ok acc
    | (gid, value) :: rest ->
        if List.exists (Patchbay_first_class.equal_slug gid) seen then
          Error
            (Printf.sprintf "%s: duplicate group_id '%s'" section
               (Patchbay_first_class.slug_to_string gid))
        else
          let acc' = if keep_value value then Group_map.add gid value acc else acc in
          loop (gid :: seen) acc' rest
  in
  loop [] Group_map.empty rows

let encode_digest_map entry map =
  Scoped_map.bindings map
  |> List.map (fun ((patch_id, cable_id, subject_key), value) ->
         let digest, extra = entry value in
         `Assoc
           ([
             ("patch_id", `String patch_id);
             ("cable_id", `String cable_id);
             ("subject_key", `String subject_key);
             ("digest", `String digest);
           ] @ extra))

(* 2: a module address is its jack string and a fact names a closed Task
   transition or Goal phase. *)
let status_json = function
  | Ready -> `Assoc [ "kind", `String "ready" ]
  | Addon_act_held reason ->
      let reason = match reason with
        | Authority_unverified -> "authority_unverified"
        | Authority_unavailable -> "authority_unavailable"
        | Authority_changed -> "authority_changed"
        | Request_target_conflict -> "request_target_conflict"
        | Worker_not_ready -> "worker_not_ready" in
      `Assoc [ "kind", `String "addon_act_held"; "reason", `String reason ]
  | Receiver_refused detail -> `Assoc [ "kind", `String "receiver_refused"; "detail", `String detail ]
  | Awaiting_receipt detail -> `Assoc [ "kind", `String "awaiting_receipt"; "detail", `String detail ]
  | Outcome_unknown detail -> `Assoc [ "kind", `String "outcome_unknown"; "detail", `String detail ]

let delivery_json (item : pending_delivery) =
  let target =
    match item.target with
    | Keeper { name; wake; also_via; active_via; due_at; evidence_recipient } ->
        let recipient = match evidence_recipient with
          | Public_input -> []
          | Unregistered_recipient -> ["evidence_recipient", `Assoc ["kind", `String "unregistered"]]
          | Recipient fingerprint -> ["evidence_recipient", `Assoc ["kind", `String "keeper"; "fingerprint", `String fingerprint]] in
        recipient @ [ "kind", `String "keeper"; "name", `String name;
          "wake", `String (Patchbay_first_class.wake_mode_to_string wake);
          "also_via", `List (List.map cable_ref_to_yojson also_via);
          "due_at", Option.fold ~none:`Null ~some:(fun t -> `Float t) due_at ] @ active_via_fields active_via
    | Addon_refresh { run_id; installation_id } ->
        [ "kind", `String "addon_refresh"; "run_id", `String run_id; "installation_id", `String installation_id ]
    | Addon_observation { run_id; installation_id; instance_id } ->
        [ "kind", `String "addon_observation"; "run_id", `String run_id;
          "installation_id", `String installation_id; "instance_id", `String instance_id ]
    | Addon_act { authority = Operator_declared; executor; run_id; installation_id; action_id; request_id; revision_digest } ->
        let executor = match executor with
          | Unverified_action -> []
          | Package_action digest -> ["executor", `Assoc ["package_revision", `String digest]]
          | Webhook_action digest -> ["executor", `Assoc ["webhook_authority_revision", `String digest]] in
        executor @ [ "kind", `String "addon_act"; "authority", `String "operator_declared"; "run_id", `String run_id; "installation_id", `String installation_id;
          "action_id", `String action_id; "request_id", `String request_id; "revision_digest", `String revision_digest ]
    | Fusion { authority = Operator_declared; preset; graph; revision_digest } ->
        [ "kind", `String "fusion"; "authority", `String "operator_declared"; "preset", `String (Patchbay_first_class.slug_to_string preset);
          "revision_digest", `String revision_digest ]
        @ Option.fold ~none:[] ~some:(fun graph -> ["graph", Fusion_seat_graph.to_yojson graph]) graph
  in
  `Assoc ([ "id", `Int item.id; "planned_at", `Float item.planned_at; "primary", cable_ref_to_yojson item.primary;
           "event", envelope_to_yojson item.event; "target", `Assoc target; "status", status_json item.status ] @ endpoint_fields item.endpoints)

let delivery_of_json index json =
  let ctx = Printf.sprintf "pending_deliveries[%d]" index in
  let* f = expect_json_assoc ~ctx json in
  let* () = check_allowed_fields ~ctx ~allowed:[ "id"; "planned_at"; "primary"; "event"; "target"; "status"; "from_jack"; "to_jack" ] f in
  let* endpoints = read_endpoints ~ctx f in
  let* id = require_int ~ctx f "id" in
  let* planned_at = require_float_opt ~ctx f "planned_at" in
  let* planned_at = match planned_at with Some t when Float.is_finite t -> Ok t | None | Some _ -> Error (ctx ^ ": invalid planned_at") in
  let* raw = require_field ~ctx f "primary" in
  let* primary = cable_ref_of_yojson ~ctx:(ctx ^ ".primary") raw in
  let* raw = require_field ~ctx f "event" in
  let* event = envelope_of_yojson ~ctx:(ctx ^ ".event") raw in
  let* raw = require_field ~ctx f "target" in
  let* target =
    let ctx = ctx ^ ".target" in
    let* t = expect_json_assoc ~ctx raw in
    let exact fields = check_allowed_fields ~ctx ~allowed:("kind" :: fields) t in
    let text = require_non_blank_string ~ctx t in
    let authority () =
      let* value = text "authority" in
      if String.equal value "operator_declared" then Ok Operator_declared
      else Error (ctx ^ ": invalid operator authority")
    in
    let* kind = text "kind" in
    match kind with
    | "keeper" ->
        let* () = exact [ "name"; "wake"; "due_at"; "also_via"; "active_via"; "evidence_recipient" ] in
        let* evidence_recipient = match List.assoc_opt "evidence_recipient" t with
          | None -> Ok Public_input
          | Some raw ->
              let ctx = ctx ^ ".evidence_recipient" in
              let* fields = expect_json_assoc ~ctx raw in
              let* kind = require_string ~ctx fields "kind" in
              (match kind with
               | "unregistered" ->
                   let+ () = check_allowed_fields ~ctx ~allowed:["kind"] fields in Unregistered_recipient
               | "keeper" ->
                   let* () = check_allowed_fields ~ctx ~allowed:["kind";"fingerprint"] fields in
                   let* digest = require_non_blank_string ~ctx fields "fingerprint" in
                   if valid_receipt_digest digest then Ok (Recipient digest) else Error (ctx ^ ": invalid fingerprint")
               | _ -> Error (ctx ^ ": unknown recipient kind")) in
        let* name = text "name" in
        let* wake = text "wake" in
        let* wake = Option.to_result ~none:(ctx ^ ": unknown wake mode") (Patchbay_first_class.wake_mode_of_string wake) in
        let* raw = require_list ~ctx t "also_via" in
        let* also_via = map_result_indexed (fun n -> cable_ref_of_yojson ~ctx:(Printf.sprintf "%s.also_via[%d]" ctx n)) raw in
        let* active_via = read_active_via ~ctx t also_via in
        let cables = primary :: also_via in
        let* () = if List.compare_lengths cables (List.sort_uniq compare_cable cables) = 0 then Ok ()
          else Error (ctx ^ ": repeated cable") in
        let+ due_at = require_float_opt ~ctx t "due_at" in
        Keeper { name; wake; also_via; active_via; due_at; evidence_recipient }
    | "addon_refresh" ->
        let* () = exact [ "run_id"; "installation_id" ] in
        let* run_id = text "run_id" in
        let+ installation_id = text "installation_id" in
        Addon_refresh { run_id; installation_id }
    | "addon_observation" ->
        let* () = exact [ "run_id"; "installation_id"; "instance_id" ] in
        let* run_id = text "run_id" in
        let* installation_id = text "installation_id" in
        let+ instance_id = text "instance_id" in Addon_observation { run_id; installation_id; instance_id }
    | "addon_act" ->
        let* () = exact [ "authority"; "run_id"; "installation_id"; "action_id"; "request_id"; "revision_digest"; "executor" ] in
        let* authority = authority () in
        let* executor = match List.assoc_opt "executor" t with
          (* Missing proof can never authorize a new dispatch. Recovery may
             still acknowledge a receipt that already belongs to Lane. *)
          | None -> Ok Unverified_action
          | Some (`Assoc ["package_revision", `String digest])
            when valid_receipt_digest digest -> Ok (Package_action digest)
          | Some (`Assoc ["webhook_authority_revision", `String digest])
            when valid_receipt_digest digest -> Ok (Webhook_action digest)
          | Some _ -> Error (ctx ^ ": invalid Act executor") in
        let* run_id = text "run_id" in
        let* installation_id = text "installation_id" in
        let* action_id = text "action_id" in
        let* request_id = text "request_id" in
        let+ revision_digest = text "revision_digest" in
        Addon_act { authority; executor; run_id; installation_id; action_id; request_id; revision_digest }
    | "fusion" ->
        let* () = exact [ "authority"; "preset"; "revision_digest"; "graph" ] in
        let* authority = authority () in
        let* preset = text "preset" in
        let* preset = Patchbay_first_class.validate_slug preset in
        let* graph = match List.assoc_opt "graph" t with
          | None -> Ok None
          | Some raw -> Result.map Option.some (Fusion_seat_graph.of_yojson raw) in
        let+ revision_digest = text "revision_digest" in Fusion { authority; preset; graph; revision_digest }
    | _ -> Error (ctx ^ ": unknown delivery target " ^ kind)
  in
  let* raw = require_field ~ctx f "status" in
  let* status =
    let ctx = ctx ^ ".status" in
    let* fields = expect_json_assoc ~ctx raw in
    let* kind = require_string ~ctx fields "kind" in
    let detail make =
      let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "detail" ] fields in
      let+ detail = require_non_blank_string ~ctx fields "detail" in make detail
    in
    match kind with
    | "ready" -> let+ () = check_allowed_fields ~ctx ~allowed:[ "kind" ] fields in Ready
    | "addon_act_held" ->
        let* () = check_allowed_fields ~ctx ~allowed:["kind"; "reason"] fields in
        let* reason = require_string ~ctx fields "reason" in
        (match target, reason with
         | Addon_act {executor; _}, "authority_unverified" ->
             (match executor with
              | Unverified_action -> Ok (Addon_act_held Authority_unverified)
              | Package_action _ | Webhook_action _ -> Error (ctx ^ ": inconsistent Act authority"))
         | Addon_act _, "authority_unavailable" -> Ok (Addon_act_held Authority_unavailable)
         | Addon_act _, "authority_changed" -> Ok (Addon_act_held Authority_changed)
         | Addon_act _, "request_target_conflict" -> Ok (Addon_act_held Request_target_conflict)
         | Addon_act _, "worker_not_ready" -> Ok (Addon_act_held Worker_not_ready)
         | (Addon_act _ | Keeper _ | Addon_refresh _ | Addon_observation _ | Fusion _), _ ->
             Error (ctx ^ ": invalid Act hold"))
    | "receiver_refused" -> detail (fun s -> Receiver_refused s)
    | "awaiting_receipt" -> detail (fun s -> Awaiting_receipt s)
    | "outcome_unknown" -> detail (fun s -> Outcome_unknown s)
    | _ -> Error (ctx ^ ": unknown delivery status " ^ kind)
  in
  let item = { id; planned_at; endpoints; primary; event; target; status } in
  let+ () = check_delivery item |> Result.map_error (fun why -> ctx ^ ": " ^ why) in
  item

let state_version = 3

let source_to_yojson (source:pending_source) =
  let owner = match source.owner with
    | Owner_in_backlog -> `Assoc [ "kind", `String "backlog" ]
    | Owner_at_event name -> `Assoc [ "kind", `String "at_event";
        "name", Option.fold ~none:`Null ~some:(fun name -> `String name) name ] in
  let order = match source.order with
    | Requested_addon_output -> `Assoc ["kind", `String "requested_addon_output"]
    | Independent_source -> `Assoc ["kind", `String "independent"]
    | Commits_task revision -> `Assoc ["kind", `String "commits_task"; "revision", `Int revision]
    | Commits_turn_task {revision;turn_ref} ->
        `Assoc ["kind", `String "commits_turn_task"; "revision", `Int revision; "turn_ref", `String turn_ref]
    | Follows_task revision -> `Assoc ["kind", `String "follows_task"; "revision", `Int revision] in
  let idle_check = Option.map (fun check -> `Assoc ["close_id",`String check.close_id;
      "keeper",`String check.keeper; "group",`String (Patchbay_first_class.slug_to_string check.group)]) source.idle_check in
  `Assoc [ "sequence", `Int source.sequence; "order", order; "idle_check", Option.value ~default:`Null idle_check;
           "required_board", `List (List.map Board_work_ref.to_yojson source.required_board);
           "required_measurements", `List (List.map Patchbay_causes.Measurement.to_yojson source.required_measurements);
           "code_turn_ref", Option.fold ~none:`Null ~some:(fun key -> `String key) source.code_turn_ref;
           "observed_at", `Float source.observed_at;
           "owner", owner; "envelope", envelope_to_yojson source.envelope ]

let source_of_yojson i raw =
  let ctx = Printf.sprintf "pending_sources[%d]" i in
  let* fields = expect_json_assoc ~ctx raw in
  let* () = check_allowed_fields ~ctx ~allowed:[ "sequence"; "order"; "required_board"; "required_measurements"; "code_turn_ref"; "idle_check"; "observed_at"; "owner"; "envelope" ] fields in
  let* code_turn_ref = require_non_blank_string_opt ~ctx fields "code_turn_ref" in
  let* sequence = require_int ~ctx fields "sequence" in
  let* raw_measurements = require_list ~ctx fields "required_measurements" in
  let* required_measurements = map_result_indexed (fun _ -> Patchbay_causes.Measurement.of_yojson) raw_measurements in
  let* witnesses = require_list ~ctx fields "required_board" in
  let* required_board = map_result_indexed (fun _ -> Board_work_ref.of_yojson) witnesses in
  let* raw_order = require_field ~ctx fields "order" in
  let* order =
    let ctx = ctx ^ ".order" in
    let* fields = expect_json_assoc ~ctx raw_order in
    let* kind = require_string ~ctx fields "kind" in
    match kind with
    | "requested_addon_output" -> let+ () = check_allowed_fields ~ctx ~allowed:["kind"] fields in Requested_addon_output
    | "independent" -> let+ () = check_allowed_fields ~ctx ~allowed:["kind"] fields in Independent_source
    | "commits_turn_task" ->
        let* () = check_allowed_fields ~ctx ~allowed:["kind";"revision";"turn_ref"] fields in
        let* revision = require_int ~ctx fields "revision" in
        let* turn_ref = require_non_blank_string ~ctx fields "turn_ref" in
        if revision > 0 then Ok (Commits_turn_task {revision;turn_ref})
        else Error (ctx ^ ": expected a committed Task revision")
    | "commits_task" | "follows_task" ->
        let* () = check_allowed_fields ~ctx ~allowed:["kind";"revision"] fields in
        let* n = require_int ~ctx fields "revision" in
        if n <= 0 then Error (ctx ^ ": expected a committed Task revision")
        else if String.equal kind "commits_task" then Ok (Commits_task n) else Ok (Follows_task n)
    | value -> Error (ctx ^ ": unknown source order " ^ value) in
  let* stamp = require_float_opt ~ctx fields "observed_at" in
  let* observed_at = match stamp with Some t when Float.is_finite t -> Ok t
    | Some _ | None -> Error (ctx ^ ": invalid observed_at") in
  let* raw = require_field ~ctx fields "owner" in
  let* owner =
    let ctx = ctx ^ ".owner" in
    let* fields = expect_json_assoc ~ctx raw in
    let* kind = require_string ~ctx fields "kind" in
    match kind with
    | "backlog" -> let+ () = check_allowed_fields ~ctx ~allowed:[ "kind" ] fields in Owner_in_backlog
    | "at_event" ->
        let* () = check_allowed_fields ~ctx ~allowed:[ "kind"; "name" ] fields in
        let+ name = require_non_blank_string_opt ~ctx fields "name" in Owner_at_event name
    | value -> Error (ctx ^ ": unknown kind " ^ value) in
  let* raw = require_field ~ctx fields "envelope" in
  let* envelope = envelope_of_yojson ~ctx:(ctx ^ ".envelope") raw in
  let* () = if order<>Requested_addon_output || Result.is_ok (Patchbay_addon_input.observation_output envelope) then Ok ()
    else Error (ctx ^ ": requested Add-on output has another source or fact") in
  let* raw_check = require_field ~ctx fields "idle_check" in
  let+ idle_check = match raw_check with
    | `Null -> Ok None
    | json ->
      let* f = expect_json_assoc ~ctx json in
      let* () = check_allowed_fields ~ctx ~allowed:["close_id";"keeper";"group"] f in
      let* close_id = require_non_blank_string ~ctx f "close_id" in
      let* keeper = require_non_blank_string ~ctx f "keeper" in
      let* raw_group = require_non_blank_string ~ctx f "group" in
      let* group = Patchbay_first_class.validate_slug raw_group in
      let check = {close_id;keeper;group} in
      if envelope.source=Patchbay_first_class.Mod_group group &&
         Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_group_all_idle envelope.fact &&
         String.equal envelope.event_id (idle_event_id check) then Ok (Some check)
      else Error (ctx ^ ": idle check does not match its original group and event") in
  { sequence; order; required_measurements; required_board; code_turn_ref; idle_check; observed_at; owner; envelope }

let terminal_source_to_yojson (_, row) =
  `Assoc ["event",envelope_to_yojson row.event;
    "deliveries",Option.fold ~none:`Null ~some:(fun ids -> `List (List.map (fun id -> `Int id) ids)) row.routed_deliveries]

let read_terminal_sources ~ctx ~accept rows =
  List.fold_left (fun result raw ->
    let* entries = result in
    let* fields = expect_json_assoc ~ctx raw in
    let* () = check_allowed_fields ~ctx ~allowed:["event";"deliveries"] fields in
    let* raw = require_field ~ctx fields "event" in
    let* event = envelope_of_yojson ~ctx:(ctx ^ ".event") raw in
    let* () = if accept event then Ok ()
      else Error (ctx ^ ": unexpected source") in
    let* raw = require_field ~ctx fields "deliveries" in
    let* routed_deliveries = match raw with
      | `Null -> Ok None
      | `List rows ->
          let* ids = List.fold_left (fun result raw ->
            let* ids = result in
            match raw with `Int id when id > 0 && not (List.mem id ids) -> Ok (id::ids)
            | _ -> Error (ctx ^ ": invalid or repeated delivery")) (Ok []) rows in
          Ok (Some (List.rev ids))
      | _ -> Error (ctx ^ ": invalid deliveries") in
    if Code_map.mem event.event_id entries then Error (ctx ^ ": repeated event")
    else Ok (Code_map.add event.event_id {event;routed_deliveries} entries)) (Ok Code_map.empty) rows

let code_turn_to_yojson (key, turn) =
  `Assoc ["turn_ref", `String key; "close_routed", `Bool turn.close_routed;
          "roots", causal_roots_to_yojson turn.observed_roots]

let read_code_turns rows =
  let ctx = "code_turns" in
  List.fold_left (fun result raw ->
    let* turns = result in
    let* fields = expect_json_assoc ~ctx raw in
    let* () = check_allowed_fields ~ctx ~allowed:["turn_ref"; "close_routed"; "roots"] fields in
    let* key = require_string ~ctx fields "turn_ref" in
    let* flag = require_field ~ctx fields "close_routed" in
    let* close_routed = match flag with `Bool value -> Ok value | _ -> Error "code_turns: invalid close_routed" in
    let* raw = require_field ~ctx fields "roots" in
    let* observed_roots = causal_roots_of_yojson raw in
    if String.trim key = "" || Code_map.mem key turns then Error "code_turns: blank or repeated turn reference"
    else Ok (Code_map.add key {close_routed; observed_roots} turns)) (Ok Code_map.empty) rows

let code_source_to_yojson row =
  `Assoc ["source_event_id",`String row.source_event_id;"observed_at",`Float row.observed_at;
    "required_task",(match row.required_task with None -> `Null | Some revision -> `Int revision);
    "required_board",`List (List.map Board_work_ref.to_yojson row.required_board);
    "required_measurements",`List (List.map Patchbay_causes.Measurement.to_yojson row.required_measurements);
    "envelope",envelope_to_yojson row.envelope;
    "source",Patchbay_code_obligation.to_yojson row.source]

let code_source_of_yojson raw =
  let ctx = "code_source" in
  let* fields = expect_json_assoc ~ctx raw in
  let* () = check_allowed_fields ~ctx ~allowed:["source_event_id";"observed_at";"required_task";"required_board";"required_measurements";"envelope";"source"] fields in
  let* raw_measurements = require_list ~ctx fields "required_measurements" in
  let* required_measurements = map_result_indexed (fun _ -> Patchbay_causes.Measurement.of_yojson) raw_measurements in
  let* board_rows = require_list ~ctx fields "required_board" in
  let* required_board = map_result_indexed (fun _ -> Board_work_ref.of_yojson) board_rows in
  let* required_task_json = require_field ~ctx fields "required_task" in
  let* required_task = match required_task_json with
    | `Null -> Ok None
    | `Int revision when revision > 0 -> Ok (Some revision)
    | _ -> Error "code_source: invalid required Task revision" in
  let* source_event_id = require_string ~ctx fields "source_event_id" in
  let* observed_at = require_float_opt ~ctx fields "observed_at" in
  let* observed_at = match observed_at with Some value when Float.is_finite value -> Ok value | Some _ | None -> Error "code source time is absent or invalid" in
  let* event = require_field ~ctx fields "envelope" in
  let* envelope = envelope_of_yojson ~ctx:(ctx ^ ".envelope") event in
  let* raw_source = require_field ~ctx fields "source" in
  let* source = Patchbay_code_obligation.of_yojson raw_source in
  if source_event_id = "" || not (String.equal source_event_id envelope.event_id) then
    Error "code_source: event id does not identify its immutable source"
  else Ok {source_event_id;required_task;required_measurements;required_board;observed_at;envelope;source}

let state_to_yojson (st : state) : Yojson.Safe.t =
  let joins =
    Join_map.bindings st.join_arrivals
    |> List.map (fun ((patch_id, utility_id, subject), slots) ->
           let subject_key = match subject with
             | Referenced_subject (_, id) | Named_subject id -> id
             | Output_revision {output_id; _} -> output_id
             | Event_occurrence { subject_key; _ } -> subject_key in
           `Assoc
             [
               ("patch_id", `String patch_id);
               ("utility_id", `String utility_id);
               ("subject_key", `String subject_key);
               ( "arrivals",
                 `List
                   (List.map
                      (fun (slot, env) ->
                        `Assoc
                          [
                            ("slot", `String slot);
                            ("envelope", envelope_to_yojson env);
                          ])
                      slots) );
             ])
  in
  let digests = encode_digest_map (fun held ->
    let extra = match held.goal_phases with
      | [] -> []
      | phases ->
          ["goal_phases", `Assoc (List.map (fun (phase, digest) ->
            Patchbay_signal.goal_phase_to_string phase, `String digest) phases)] in
    let extra = match held.submission with
      | None -> extra
      | Some {identity;recipients} ->
          ("submission", `Assoc ["identity",`String identity;
            "recipients",`List (List.map (fun name -> `String name) recipients)]) :: extra in
    held.latest_revision, extra) st.sample_hold_digests in
  let announcements = encode_digest_map (fun d -> d, []) st.stall_announcements in
  let activity =
    Cable_map.bindings st.cable_activity
    |> List.map (fun ((patch_id, cable_id), (entry : cable_activity_entry)) ->
           `Assoc
             ([ ("patch_id", `String patch_id);
                ("cable_id", `String cable_id) ]
             @ endpoint_fields entry.wiring
             @ [ ("subject_key", `String entry.subject_key);
                 ("digest", `String entry.digest);
                 ( "fired_at",
                   match entry.fired_at with
                   | None -> `Null
                   | Some ts -> `Float ts ) ]))
  in
  let cursors =
    Group_map.bindings st.group_rr_cursor
    |> List.map (fun (gid, cursor) ->
           `Assoc
             [
               ("group_id", `String (Patchbay_first_class.slug_to_string gid));
               ("cursor", `Int cursor);
             ])
  in
  let inboxes =
    Group_map.bindings st.group_inboxes
    |> List.map (fun (gid, items) ->
           `Assoc
             [
               ("group_id", `String (Patchbay_first_class.slug_to_string gid));
               ("items", `List (List.map inbox_item_to_yojson items));
             ])
  in
  let webhook = match st.last_webhook_receipt with
    | None -> []
    | Some digest -> ["last_webhook_receipt", `String digest] in
  let task_checkpoint (sequence,digest) =
    `Assoc ["sequence", `Int sequence; "digest", `String digest] in
  let creation = match st.last_task_creation with
    | None -> []
    | Some checkpoint -> ["last_task_creation", task_checkpoint checkpoint] in
  let terminals key accept = match Code_map.bindings st.terminal_sources
      |> List.filter (fun (_,row) -> accept row.event) with
    | [] -> []
    | rows -> [key, `List (List.map terminal_source_to_yojson rows)] in
  let observations = if Code_map.is_empty st.addon_observations then [] else
    ["addon_observations", `List (Code_map.bindings st.addon_observations |> List.map (fun (id,(seq,digest)) ->
       `Assoc ["instance",`String id;"sequence",`Int seq;"digest",`String digest]))] in
  let schedules = if Code_map.is_empty st.last_schedule_occurrences then [] else
    [ "last_schedule_occurrences",
      `Assoc (Code_map.bindings st.last_schedule_occurrences
              |> List.map (fun (schedule_id, (occurrence_id, decision)) ->
                  schedule_id, match decision with
                  | Tick_only -> `String occurrence_id
                  | Wake_scheduled_keeper route ->
                      `Assoc ["occurrence", `String occurrence_id; "route", schedule_wake_to_yojson route])) ]
  in
  `Assoc (observations @ webhook @ creation @ schedules @ terminals "addon_terminal_sources" Patchbay_signal.is_addon_action_terminal
    @ terminals "fusion_sources" Patchbay_signal.is_fusion_terminal @
    [
      ("version", `Int state_version);
      ("next_seq", `Int st.next_seq);
      ("code_turns", `List (List.map code_turn_to_yojson (Code_map.bindings st.code_turns)));
      ("code_sources", `List (List.map code_source_to_yojson (pending_code_sources st)));
      ("task_outputs", `List (Cable_map.bindings st.task_outputs |> List.map (fun ((keeper, task), digest) ->
         `Assoc ["keeper", `String keeper; "task_id", `String task; "revision_digest", `String digest])));
      ("routed_task_sequence", `Int st.routed_task_sequence);
      ("last_task_input", Option.fold ~none:`Null ~some:task_checkpoint st.last_task_input);
      ("pending_sources", `List (List.map (fun (_, source) -> source_to_yojson source) (Delivery_map.bindings st.sources)));
      ("goal_inputs", `List (Input_map.bindings st.inputs |> List.map (fun (event_id, rows) ->
        `Assoc ["event_id",`String event_id;"rows",`List (List.map Patchbay_frozen_input.to_yojson rows)])));
      ("last_goal_event", Option.fold ~none:`Null ~some:envelope_to_yojson st.last_goal_event);
      ("pending_deliveries", `List (List.map delivery_json (pending_deliveries st)));
      ("join_arrivals", `List joins);
      ("sample_hold_digests", `List digests);
      ("stall_announcements", `List announcements);
      ("cable_activity", `List activity);
      ("group_rr_cursor", `List cursors);
      ("group_inboxes", `List inboxes);
    ])

let state_of_yojson j =
  let ctx = "patchbay_state" in
  let* fields = expect_json_assoc ~ctx j in
  let* ver = require_int ~ctx fields "version" in
  let* () =
    if ver = state_version then
      Ok ()
    else
      Error
        (Printf.sprintf "unsupported patchbay state version %d (this build reads %d)"
           ver state_version)
  in
  let* () =
    check_allowed_fields ~ctx
      ~allowed:
        [
          "version";
          "next_seq";
          "task_outputs";
          "routed_task_sequence";
          "last_task_input";
          "last_task_creation";
          "pending_sources";
          "code_sources";
          "code_turns";
          "addon_terminal_sources";
          "fusion_sources";
          "goal_inputs";
          "last_goal_event";
          "last_schedule_occurrences";
          "last_webhook_receipt";
          "addon_observations";
          "pending_deliveries";
          "join_arrivals";
          "sample_hold_digests";
          "stall_announcements";
          "cable_activity";
          "group_rr_cursor";
          "group_inboxes";
        ]
      fields
  in
  let* addon_observations = match List.assoc_opt "addon_observations" fields with
    | None -> Ok Code_map.empty
    | Some (`List (_::_ as rows)) ->
        List.fold_left (fun result row ->
          let* known = result in
          let* f = expect_json_assoc ~ctx:"addon_observations" row in
          let* () = check_allowed_fields ~ctx ~allowed:["instance";"sequence";"digest"] f in
          let* instance = require_non_blank_string ~ctx f "instance" in
          let* sequence = require_int ~ctx f "sequence" in
          let* digest = require_non_blank_string ~ctx f "digest" in
          if sequence <= 0 || not (valid_receipt_digest digest) || Code_map.mem instance known
          then Error "invalid or repeated Lane output checkpoint"
          else Ok (Code_map.add instance (sequence,digest) known)) (Ok Code_map.empty) rows
    | Some _ -> Error "addon_observations requires nonempty checkpoints" in
  let* last_schedule_occurrences =
    let ctx = "last_schedule_occurrences" in
    match List.assoc_opt ctx fields with
    | None -> Ok Code_map.empty
    | Some raw ->
        let* rows = expect_json_assoc ~ctx raw in
        List.fold_left (fun result (schedule_id, raw) ->
          let* checkpoints = result in
          let* occurrence_id, decision = match raw with
            | `String id -> Ok (id, Tick_only)
            | `Null | `Int _ | `Intlit _ | `Float _ | `Bool _ | `List _ ->
                Error (ctx ^ ": invalid schedule checkpoint")
            | `Assoc fields ->
                let* () = check_allowed_fields ~ctx ~allowed:["occurrence"; "route"] fields in
                let* id = require_non_blank_string ~ctx fields "occurrence" in
                let* wire = require_field ~ctx fields "route" in
                let+ route = schedule_wake_of_yojson wire in
                id, Wake_scheduled_keeper route in
          if String.trim schedule_id = "" || String.trim occurrence_id = ""
             || Code_map.mem schedule_id checkpoints
          then Error (ctx ^ ": invalid or repeated Schedule checkpoint")
          else Ok (Code_map.add schedule_id (occurrence_id, decision) checkpoints))
          (Ok Code_map.empty) rows
  in
  let* last_webhook_receipt =
    match List.assoc_opt "last_webhook_receipt" fields with
    | None -> Ok None
    | Some value ->
        let* digest = expect_json_string ~ctx:"last_webhook_receipt" value in
        if valid_receipt_digest digest then Ok (Some digest)
        else Error "last_webhook_receipt: invalid receipt digest" in
  let terminal_family ctx accept = match List.assoc_opt ctx fields with
    | None -> Ok Code_map.empty
    | Some (`List rows) ->
        read_terminal_sources ~ctx ~accept rows
    | Some _ -> Error (ctx ^ ": expected a list") in
  let* addon_sources = terminal_family "addon_terminal_sources" Patchbay_signal.is_addon_action_terminal in
  let* fusion_sources = terminal_family "fusion_sources" Patchbay_signal.is_fusion_terminal in
  let* terminal_sources = Code_map.fold (fun id row result ->
    let* combined = result in
    if Code_map.mem id combined then Error "terminal_sources: repeated event across producer families"
    else Ok (Code_map.add id row combined)) fusion_sources (Ok addon_sources) in
  let* raw_turns = require_list ~ctx fields "code_turns" in
  let* code_turns = read_code_turns raw_turns in
  let* raw_closures = require_list ~ctx fields "code_sources" in
  let* code_sources = List.fold_left (fun result raw ->
    let* rows = result in
    let* row = code_source_of_yojson raw in
    if Code_map.mem row.source_event_id rows then Error "code_sources: repeated source event id"
    else Ok (Code_map.add row.source_event_id row rows)) (Ok Code_map.empty) raw_closures in
  let* input_rows = require_list ~ctx fields "goal_inputs" in
  let* inputs = List.fold_left (fun result raw ->
    let* inputs = result in
    let* fields = expect_json_assoc ~ctx:"goal_inputs" raw in
    let* () = check_allowed_fields ~ctx:"goal_inputs" ~allowed:["event_id";"rows"] fields in
    let* event_id = require_non_blank_string ~ctx:"goal_inputs" fields "event_id" in
    let* raw = require_list ~ctx:"goal_inputs" fields "rows" in
    let* rows = map_result_indexed (fun _ -> Patchbay_frozen_input.of_yojson) raw in
    if Input_map.mem event_id inputs || rows=[] then Error "goal_inputs repeats an event or contains no row"
    else Ok (Input_map.add event_id rows inputs)) (Ok Input_map.empty) input_rows in
  let* _ = Patchbay_frozen_input.merge (Input_map.bindings inputs |> List.concat_map snd) in
  let* next_seq = require_int ~ctx fields "next_seq" in
  let* raw = require_field ~ctx fields "last_goal_event" in
  let* last_goal_event =
    match raw with
    | `Null -> Ok None
    | _ ->
        let* event = envelope_of_yojson ~ctx:"last_goal_event" raw in
        let goal_fact =
          Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_goal_phase_changed event.fact
          || Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_goal_criterion_reviewed event.fact
        in
        if goal_fact && Patchbay_first_class.equal_module_addr event.source (Mod_goal (Specific_goal event.subject_key))
        then Ok (Some event) else Error "last_goal_event: not a Goal producer envelope"
  in
  let* rows = require_list ~ctx fields "task_outputs" in
  let* rows = map_result_indexed (fun i row ->
      let ctx = Printf.sprintf "task_outputs[%d]" i in
      let* fields = expect_json_assoc ~ctx row in
      let* () = check_allowed_fields ~ctx ~allowed:["keeper"; "task_id"; "revision_digest"] fields in
      let* keeper = require_non_blank_string ~ctx fields "keeper" in
      let* task = require_non_blank_string ~ctx fields "task_id" in
      let+ digest = require_non_blank_string ~ctx fields "revision_digest" in
      (keeper, task), digest) rows in
  let* task_outputs = build_unique_cable_map ~section:"task_outputs" rows in
  let task_checkpoint ~ctx raw =
    let* f = expect_json_assoc ~ctx raw in
    let* () = check_allowed_fields ~ctx ~allowed:["sequence"; "digest"] f in
    let* seq = require_int ~ctx f "sequence" in
    let* digest = require_non_blank_string ~ctx f "digest" in
    if seq > 0 then Ok (Some (seq, digest)) else Error "invalid Task source commit sequence" in
  let* raw = require_field ~ctx fields "last_task_input" in
  let* last_task_input = match raw with
    | `Null -> Ok None
    | _ -> task_checkpoint ~ctx:"last_task_input" raw in
  let* last_task_creation = match List.assoc_opt "last_task_creation" fields with
    | None -> Ok None
    | Some raw -> task_checkpoint ~ctx:"last_task_creation" raw in
  let* routed_task_sequence = require_int ~ctx fields "routed_task_sequence" in
  let* () = if routed_task_sequence >= 0 && routed_task_sequence <= Option.fold ~none:0 ~some:fst last_task_input
    then Ok () else Error "routed Task revision exceeds the accepted source checkpoint" in
  let* source_rows = require_list ~ctx fields "pending_sources" in
  let* source_rows = map_result_indexed source_of_yojson source_rows in
  let* sources = List.fold_left (fun acc source ->
      let* map = acc in
      if source.sequence < 1 || source.sequence >= next_seq || Delivery_map.mem source.sequence map
      then Error "pending_sources: repeated or unallocated sequence"
      else Ok (Delivery_map.add source.sequence source map)) (Ok Delivery_map.empty) source_rows in
  let* () =
    if Delivery_map.exists (fun _ (source : pending_source) ->
      match source.code_turn_ref with Some key -> not (Code_map.mem key code_turns) | None -> false) sources
    then Error "pending source names an absent code turn"
    else Ok () in
  let* rows = require_list ~ctx fields "pending_deliveries" in
  let* items = map_result_indexed delivery_of_json rows in
  let* deliveries =
    List.fold_left (fun acc item ->
        let* map = acc in
        if item.id < 1 || item.id >= next_seq || Delivery_map.mem item.id map then
          Error "pending_deliveries: repeated or unallocated identity"
        else Ok (Delivery_map.add item.id item map)) (Ok Delivery_map.empty) items
  in
  let* () =
    if next_seq >= 1 then
      Ok ()
    else
      Error (Printf.sprintf "next_seq must be >= 1, got %d" next_seq)
  in
  let* join_rows = require_list ~ctx fields "join_arrivals" in
  let* joins = map_result_indexed decode_join_arrival_row join_rows in
  let* digest_rows = require_list ~ctx fields "sample_hold_digests" in
  let* digests =
    map_result_indexed
      decode_held_input digest_rows
  in
  let* announcement_rows = require_list ~ctx fields "stall_announcements" in
  let* announcements =
    map_result_indexed
      (decode_digest_row ~section:"stall_announcements")
      announcement_rows
  in
  let* activity_rows = require_list ~ctx fields "cable_activity" in
  let* activity_entries =
    map_result_indexed decode_cable_activity_row activity_rows
  in
  let* cursor_rows = require_list ~ctx fields "group_rr_cursor" in
  let* cursors = map_result_indexed decode_cursor_row cursor_rows in
  let* inbox_rows = require_list ~ctx fields "group_inboxes" in
  let* inboxes = map_result_indexed decode_inbox_row inbox_rows in
  let* join_arrivals =
    build_join_arrivals joins
  in
  let* sample_hold_digests =
    build_unique_scoped_map ~section:"sample_hold_digests" digests
  in
  let* stall_announcements =
    build_unique_scoped_map ~section:"stall_announcements" announcements
  in
  let* cable_activity =
    build_unique_cable_map ~section:"cable_activity" activity_entries
  in
  let* group_rr_cursor =
    build_unique_group_map ~section:"group_rr_cursor"
      ~keep_value:(fun _ -> true)
      cursors
  in
  let* group_inboxes =
    build_unique_group_map ~section:"group_inboxes"
      ~keep_value:(fun items -> items <> [])
      inboxes
  in
  let* () =
    if Delivery_map.exists (fun _ (source : pending_source) ->
         Patchbay_signal.is_fusion_terminal source.envelope
         && not (Code_map.mem source.envelope.event_id terminal_sources)) sources
    then Error "fusion_sources: queued terminal has no producer custody"
    else Ok () in
  let* () = Code_map.fold (fun _ row result ->
    let* () = result in
    let queued = Delivery_map.bindings sources |> List.filter (fun (_, (source:pending_source)) ->
      source.envelope.event_id = row.event.event_id) in
    match row.routed_deliveries,queued with
    | None,[_,source] when source.envelope = row.event -> Ok ()
    | Some ids,[] when List.for_all (fun id -> id < next_seq) ids -> Ok ()
    | _ -> Error "terminal_sources: custody does not match its queued source or allocated deliveries") terminal_sources (Ok ()) in
  Ok {
    terminal_sources;
    code_turns;
    code_sources;
    sources;
    last_task_input;
    last_task_creation;
    routed_task_sequence;
    task_outputs;
    inputs;
    last_goal_event;
    last_schedule_occurrences;
    last_webhook_receipt; addon_observations;
    deliveries;
    join_arrivals;
    sample_hold_digests;
    stall_announcements;
    cable_activity;
    group_rr_cursor;
    group_inboxes;
    next_seq;
  }
