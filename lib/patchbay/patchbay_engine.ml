type member_status =
  | Member_idle
  | Member_busy

type roster_reading =
  | Every_member_read
  | Members_unread of string

type group_roster = {
  group_id : Patchbay_first_class.slug;
  members : (string * member_status) list;
  reading : roster_reading;
}

type cable_source = {
  patch_id : string;
  cable_id : string;
  from_jack : Patchbay_first_class.out_jack;
}

type group_inbox_item = {
  group_id : Patchbay_first_class.slug;
  envelope : Patchbay_signal.trigger_envelope;
  wake : Patchbay_first_class.wake_mode;
  exclude_actor : string option;
  sources : cable_source * cable_source list;
}

type keeper_wake = {
  keeper_name : string;
  wake : Patchbay_first_class.wake_mode;
  envelope : Patchbay_signal.trigger_envelope;
  wake_id : string;
  sources : cable_source * cable_source list;
}

type act_authority =
  | Operator_declared

type dispatched_effect =
  | Wake_keeper of keeper_wake
  | Enqueued_group_inbox of group_inbox_item
  | Announce_stall of {
      envelope : Patchbay_signal.trigger_envelope;
      stalled : cable_source * cable_source list;
    }
  | Emit_derived_trigger of Patchbay_signal.trigger_envelope
  | Quorum_understaffed of {
      group_id : Patchbay_first_class.slug;
      required : int;
      eligible : int;
      cable_id : string;
    }
  | Trigger_addon_refresh of {
      run_id : string;
      installation_id : string;
      envelope : Patchbay_signal.trigger_envelope;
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
      cable_id : string;
    }
  | Trigger_fusion_deliberate of {
      patch_id : string;
      authority : act_authority;
      preset : Patchbay_first_class.slug;
      subject_key : string;
      revision_digest : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
    }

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

type cable_activity_entry = {
  subject_key : string;
  digest : string;
  fired_at : float option;
}

module Group_key = struct
  type t = Patchbay_first_class.slug

  let compare = Patchbay_first_class.compare_slug
end

module Group_map = Map.Make (Group_key)

type join_arrival = {
  slot : string;
  envelope : Patchbay_signal.trigger_envelope;
  origin : string;
}

type state = {
  join_arrivals : join_arrival list Scoped_map.t;
  guard : Patchbay_wake_guard.t;
  progress : Patchbay_progress.t;
  cable_activity : cable_activity_entry Cable_map.t;
  cable_definitions : string Cable_map.t;
      (** Per cable, the digest of the definition its records were made
          under ({!cable_definition_digest}). *)
  group_rr_cursor : int Group_map.t;
  group_inboxes : group_inbox_item list Group_map.t;
  group_woken : Patchbay_first_class.payload_ref list Group_map.t;
      (** Per group, the Tasks and Goals its members were woken for since the
          group's last all_idle: one pointer per kind and id, latest
          revision last. *)
}

let empty_state =
  {
    join_arrivals = Scoped_map.empty;
    guard = Patchbay_wake_guard.empty;
    progress = Patchbay_progress.empty;
    cable_activity = Cable_map.empty;
    cable_definitions = Cable_map.empty;
    group_rr_cursor = Group_map.empty;
    group_inboxes = Group_map.empty;
    group_woken = Group_map.empty;
  }

(* One pointer per kind and id: a later revision of the same object moves it
   to the end. *)
let add_woken_refs held (refs : Patchbay_first_class.payload_ref list) =
  List.fold_left
    (fun acc (r : Patchbay_first_class.payload_ref) ->
      List.filter
        (fun (h : Patchbay_first_class.payload_ref) ->
          not
            (Patchbay_first_class.equal_payload_ref_kind h.kind r.kind
            && String.equal h.id r.id))
        acc
      @ [ r ])
    held refs

(* A group remembers the work its members were woken for: the Tasks and
   Goals, not the verdicts or posts that pointed at them. *)
let note_group_woken st ~group_id (env : Patchbay_signal.trigger_envelope) =
  match Patchbay_signal.work_refs env.refs with
  | [] -> st
  | _ :: _ as work ->
      let held =
        Option.value (Group_map.find_opt group_id st.group_woken) ~default:[]
      in
      {
        st with
        group_woken =
          Group_map.add group_id (add_woken_refs held work) st.group_woken;
      }

let find_join_slots ~patches ~patch_id ~utility_id =
  let rec scan_patches = function
    | [] -> None
    | (p : Patchbay_toml.patch_doc) :: rest ->
        if (not p.enabled) || not (String.equal p.id patch_id) then
          scan_patches rest
        else (
          match List.assoc_opt utility_id p.utilities with
          | Some (`Join slots) -> Some slots
          | Some (`Gate _) | Some (`Switch _) | None -> scan_patches rest)
  in
  scan_patches patches

let join_progress ~patches st ~patch_id ~utility_id ~subject_key =
  match find_join_slots ~patches ~patch_id ~utility_id with
  | None -> (0, 0)
  | Some slots ->
      let total = List.length slots in
      let arrivals =
        Option.value
          (Scoped_map.find_opt
             (patch_id, Patchbay_first_class.slug_to_string utility_id, subject_key)
             st.join_arrivals)
          ~default:[]
      in
      let arrived =
        List.fold_left
          (fun acc slot ->
            if List.exists (fun (a : join_arrival) -> String.equal a.slot slot) arrivals then
              acc + 1
            else
              acc)
          0 slots
      in
      (arrived, total)

let group_inbox_items group_inboxes group_id =
  Option.value (Group_map.find_opt group_id group_inboxes) ~default:[]

let group_inbox st ~group_id = group_inbox_items st.group_inboxes group_id

let last_sample_hold_digest st ~patch_id ~cable_id ~subject_key ~actor =
  Patchbay_wake_guard.held_value st.guard
    { patch_id; cable_id; subject_key; actor }

let record_progress st ~keeper_name ~kind ~ref_id ~content_digest =
  Result.map
    (fun (progress, step) -> ({ st with progress }, step))
    (Patchbay_progress.record st.progress ~keeper_name ~kind ~ref_id
       ~content_digest)

(* A deleted Task leaves nothing behind (RFC §7.5): its progress rows, and
   the compared values and sent wakes of every cable for it. *)
let forget_deleted_task st ~task_id =
  {
    st with
    progress = Patchbay_progress.forget_task st.progress ~task_id;
    guard =
      Patchbay_wake_guard.forget_keys st.guard
        ~drop:(fun (key : Patchbay_wake_guard.key) ->
          String.equal key.subject_key task_id);
  }

(* A deleted Keeper leaves nothing behind either: its progress, and the
   compared values and sent wakes of every cable for envelopes it sent or
   that are about it, such as its turn_closed. A Keeper made again under the
   same name starts with none of them. *)
let forget_deleted_keeper st ~keeper_name =
  {
    st with
    progress = Patchbay_progress.forget_keeper st.progress ~keeper_name;
    guard =
      Patchbay_wake_guard.forget_keys st.guard
        ~drop:(fun (key : Patchbay_wake_guard.key) ->
          String.equal key.subject_key keeper_name
          || Option.equal String.equal key.actor (Some keeper_name));
  }

let forget_task_progress st ~task_id =
  { st with progress = Patchbay_progress.forget_task st.progress ~task_id }

let holds_envelope ~event_id (item : group_inbox_item) =
  String.equal item.envelope.event_id event_id

(* Whether [group_id]'s item for the envelope [event_id] still waits in its
   inbox: what a wake that went into the inbox waits on. *)
let item_queued st ~group_id ~event_id =
  List.exists (holds_envelope ~event_id) (group_inbox st ~group_id)

let cable_last_activity st ~patch_id ~cable_id =
  match Cable_map.find_opt (patch_id, cable_id) st.cable_activity with
  | None -> None
  | Some entry -> Some (entry.subject_key, entry.digest, entry.fired_at)

(* A cable's definition, every field in a fixed order. The dashboard can give
   a new cable the id of one it deleted: the definition tells them apart. The
   fields are named without [_], so a field added to the cable stops the
   build here until the digest reads it. *)
let cable_definition_digest (cable : Patchbay_signal.cable) =
  let { Patchbay_signal.id; from_jack; to_jack; wake; filter; exclude_actor; gate }
      =
    cable
  in
  Patchbay_progress.digest_parts
    [
      "patchbay-cable-definition";
      id;
      Patchbay_first_class.out_jack_to_string from_jack;
      Patchbay_first_class.in_jack_to_string to_jack;
      Patchbay_first_class.wake_mode_to_string wake;
      Patchbay_toml.filter_to_string filter;
      (if exclude_actor then "exclude-actor" else "keep-actor");
      (match gate with
      | None -> "no-gate"
      | Some gate -> "gate:" ^ Patchbay_toml.gate_to_string gate);
    ]

(* Each cable of [patches] by patch and cable id. Two patch files with the
   same patch id can hold one cable id twice: if the two definitions differ,
   the pair names no one cable, so it is left out. *)
let cable_definitions_of (patches : Patchbay_toml.patch_doc list) =
  List.fold_left
    (fun acc (patch : Patchbay_toml.patch_doc) ->
      List.fold_left
        (fun acc (cable : Patchbay_signal.cable) ->
          let digest = cable_definition_digest cable in
          Cable_map.update (patch.id, cable.id)
            (function
              | None -> Some (Some digest)
              | Some (Some known) ->
                  if String.equal known digest then Some (Some known)
                  else Some None
              | Some None -> Some None)
            acc)
        acc patch.cables)
    Cable_map.empty patches
  |> Cable_map.filter_map (fun _ digest -> digest)

let forget_changed_cables ~patches st =
  let current = cable_definitions_of patches in
  let unchanged ~patch_id ~cable_id =
    match
      ( Cable_map.find_opt (patch_id, cable_id) st.cable_definitions,
        Cable_map.find_opt (patch_id, cable_id) current )
    with
    | Some made_under, Some now -> String.equal made_under now
    | Some _, None | None, Some _ | None, None -> false
  in
  {
    st with
    cable_activity =
      Cable_map.filter
        (fun (patch_id, cable_id) _ -> unchanged ~patch_id ~cable_id)
        st.cable_activity;
    guard = Patchbay_wake_guard.forget_cables st.guard ~keep:unchanged;
    cable_definitions = current;
  }

(* Every id the engine makes is read from what it names, never counted: a
   reset state cannot hand out an id it handed out before, and reading the
   same envelope again makes the same id. *)
(* 24 hex digits are 96 bits: ids made within one state file do not meet. *)
let content_id_hex_length = 24

let content_id kind parts =
  kind ^ "-"
  ^ String.sub
      (Patchbay_progress.digest_parts (kind :: parts))
      0 content_id_hex_length

(* A group holds one inbox item per envelope: two cables that queue the same
   envelope for the group share it, so no member takes it twice. The id is
   read from the two whenever it is asked for and never stored, so no item
   can be written under another id. *)
let inbox_item_id ~group_id ~event_id =
  content_id "ginbox" [ Patchbay_first_class.slug_to_string group_id; event_id ]

let source_of ~patch_id (cable : Patchbay_signal.cable) =
  { patch_id; cable_id = cable.id; from_jack = cable.from_jack }

let equal_source (a : cable_source) (b : cable_source) =
  String.equal a.patch_id b.patch_id && String.equal a.cable_id b.cable_id

let sources_list ((first, rest) : cable_source * cable_source list) = first :: rest

(* [sources] with [more] after it, each cable once, in the order first
   seen. *)
let add_sources sources more =
  let first, rest = sources in
  let rest =
    List.fold_left
      (fun acc src ->
        if List.exists (equal_source src) (first :: acc) then acc
        else acc @ [ src ])
      rest (sources_list more)
  in
  (first, rest)

let is_patch_stalled_fact = function
  | Patchbay_signal.Patch_stalled -> true
  | Patchbay_signal.Turn_opened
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
  | Patchbay_signal.Artifact_published
  | Patchbay_signal.Addon_output_committed _
  | Patchbay_signal.Addon_action_completed _
  | Patchbay_signal.Group_all_idle
  | Patchbay_signal.Barrier_released
  | Patchbay_signal.Quorum_settled ->
      false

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

let listed_roster rosters group_id =
  List.find_opt
    (fun (r : group_roster) -> Patchbay_first_class.equal_slug r.group_id group_id)
    rosters

let find_roster rosters group_id =
  match listed_roster rosters group_id with
  | Some r -> dedup_roster_members r.members
  | None -> []

(* How [group_id]'s members were read. A group the rosters do not list has no
   group file, so it has no members. *)
let roster_reading rosters group_id =
  match listed_roster rosters group_id with
  | Some r -> r.reading
  | None -> Every_member_read

(* An item some member of its group can take: one that does not leave that
   member out. A member busy now takes it at its idle drain. *)
let someone_can_take ~members (item : group_inbox_item) =
  List.exists
    (fun name ->
      match item.exclude_actor with
      | None -> true
      | Some excluded -> not (String.equal excluded name))
    members

(* An item no member of its group can take would wait for good, and every
   wake waiting on it would hold its cable: the group was deleted, its
   members all left, or the only members left are the one the item leaves
   out. Such an item leaves the inbox, and so do the wait and the value of
   every cable that waited on it (RFC §7.8). Only a group whose members were
   all read can be said to have no such member: while one could not be read,
   the items wait. *)
let drop_items_no_member_can_take ~rosters st =
  Group_map.fold
    (fun gid items st ->
      match roster_reading rosters gid with
      | Members_unread _ -> st
      | Every_member_read -> (
          let members = List.map fst (find_roster rosters gid) in
          match List.partition (someone_can_take ~members) items with
          | _, [] -> st
          | kept, (_ :: _ as dropped) ->
              {
                st with
                guard =
                  List.fold_left
                    (fun guard (item : group_inbox_item) ->
                      Patchbay_wake_guard.inbox_dropped guard ~group_id:gid
                        ~event_id:item.envelope.event_id)
                    st.guard dropped;
                group_inboxes =
                  (match kept with
                  | [] -> Group_map.remove gid st.group_inboxes
                  | _ :: _ -> Group_map.add gid kept st.group_inboxes);
              }))
    st.group_inboxes st

let with_unlisted_inbox_groups ~reason rosters st =
  rosters
  @ List.rev
      (Group_map.fold
         (fun gid _ acc ->
           match listed_roster rosters gid with
           | Some _ -> acc
           | None ->
               { group_id = gid; members = []; reading = Members_unread reason }
               :: acc)
         st.group_inboxes [])

let waiting_on_unread_rosters ~rosters st =
  List.rev
    (Group_map.fold
       (fun gid items acc ->
         match (items, roster_reading rosters gid) with
         | _ :: _, Members_unread reason -> (gid, reason) :: acc
         | [], (Every_member_read | Members_unread _)
         | _ :: _, Every_member_read ->
             acc)
       st.group_inboxes [])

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

(* The ids a wake of one Keeper for the envelope [event_id] can carry: the
   envelope's own, for a wake a cable sent, and the item id of each of
   [groups], for a wake handed from that group's inbox. *)
let wake_ids ~groups ~event_id =
  event_id
  :: List.map (fun group_id -> inbox_item_id ~group_id ~event_id) groups

(* The wake through which [keeper_name] holds the envelope [event_id]: one
   that waits or that a turn took. A Keeper holds an envelope through at most
   one wake, whichever cable or inbox it came from. *)
let held_wake ~(wakes : Patchbay_wake_guard.wake_fates) ~groups ~keeper_name
    ~event_id =
  List.find_map
    (fun wake_id ->
      if Patchbay_wake_guard.wake_holds (wakes ~keeper_name ~wake_id) then
        Some { Patchbay_wake_guard.keeper = keeper_name; wake_id }
      else None)
    (wake_ids ~groups ~event_id)

(* The groups a wake of a Keeper can have been handed from: every group, not
   only the Keeper's own now. A Keeper that moved from g to h still holds the
   wake g handed it. *)
let wake_groups ~rosters st =
  List.fold_left
    (fun acc (r : group_roster) ->
      if List.exists (Patchbay_first_class.equal_slug r.group_id) acc then acc
      else r.group_id :: acc)
    (List.map fst (Group_map.bindings st.group_inboxes))
    rosters

let heard_at ~rosters (envelope : Patchbay_signal.trigger_envelope) =
  Patchbay_signal.heard_at
    ~groups_of_keeper:(groups_of_keeper rosters)
    envelope

let wake_urgency = function
  | Patchbay_first_class.Wake_now -> 2
  | Patchbay_first_class.Wake_at_tick -> 1
  | Patchbay_first_class.Wake_carry -> 0

let more_urgent a b = if wake_urgency b > wake_urgency a then b else a

(* One wake per Keeper and wake id, one stall notice per stall and one
   report per queued item: the first keeps its place and takes the most
   urgent wake mode and every cable that made the others. An item is
   reported as the step left it, since a later cable that joins it already
   wrote the joined item to the inbox. *)
let merge_effects (effects : dispatched_effect list) =
  let item_key (item : group_inbox_item) =
    inbox_item_id ~group_id:item.group_id ~event_id:item.envelope.event_id
  in
  (* A Keeper and a wake id name one wake, so one envelope. *)
  let wakes : (string * string, keeper_wake) Hashtbl.t =
    Hashtbl.create (List.length effects + 1)
  in
  let stalls : (string, cable_source * cable_source list) Hashtbl.t =
    Hashtbl.create 4
  in
  let items : (string, group_inbox_item) Hashtbl.t = Hashtbl.create 4 in
  List.iter
    (function
      | Wake_keeper wake -> (
          let key = (wake.keeper_name, wake.wake_id) in
          match Hashtbl.find_opt wakes key with
          | None -> Hashtbl.replace wakes key wake
          | Some prev ->
              Hashtbl.replace wakes key
                {
                  prev with
                  wake = more_urgent prev.wake wake.wake;
                  sources = add_sources prev.sources wake.sources;
                })
      | Announce_stall { envelope; stalled } -> (
          match Hashtbl.find_opt stalls envelope.event_id with
          | None -> Hashtbl.replace stalls envelope.event_id stalled
          | Some prev ->
              Hashtbl.replace stalls envelope.event_id (add_sources prev stalled))
      | Enqueued_group_inbox item -> Hashtbl.replace items (item_key item) item
      | Emit_derived_trigger _
      | Quorum_understaffed _
      | Trigger_addon_refresh _
      | Trigger_addon_act _
      | Trigger_fusion_deliberate _ ->
          ())
    effects;
  (* [find_and_remove] hands each merged effect out once, at the place of
     the first effect it merged. *)
  let find_and_remove tbl key =
    let found = Hashtbl.find_opt tbl key in
    Hashtbl.remove tbl key;
    found
  in
  List.filter_map
    (function
      | Wake_keeper wake ->
          Option.map
            (fun merged -> Wake_keeper merged)
            (find_and_remove wakes (wake.keeper_name, wake.wake_id))
      | Announce_stall { envelope; stalled = _ } ->
          Option.map
            (fun stalled -> Announce_stall { envelope; stalled })
            (find_and_remove stalls envelope.event_id)
      | Enqueued_group_inbox item ->
          Option.map
            (fun latest -> Enqueued_group_inbox latest)
            (find_and_remove items (item_key item))
      | ( Emit_derived_trigger _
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

(* A [dispatch_one] delivery no eligible member holds the envelope of. The
   next idle member by round-robin takes it through [wake_member]. When every
   eligible member is busy, the group's item for the envelope waits for the
   first of them to go idle; the caller delivers nothing when nobody is
   eligible. A second cable queueing the same envelope joins the item already
   there: it keeps its place, takes the more urgent wake, and leaves out the
   sender if either cable does. *)
let dispatch_one_in_group st ~patch_id ~gid ~eligible ~wake_member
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
      let fx, woke = wake_member chosen in
      (st', fx, Patchbay_wake_guard.Awaiting_turn { first = woke; others = [] })
  | [] ->
      let source = source_of ~patch_id cable in
      let exclude_actor = if cable.exclude_actor then env.actor else None in
      let prev = group_inbox st ~group_id:gid in
      let item, items =
        match
          List.find_opt (holds_envelope ~event_id:env.event_id) prev
        with
        | None ->
            let item : group_inbox_item =
              {
                group_id = gid;
                envelope = env;
                wake = cable.wake;
                exclude_actor;
                sources = (source, []);
              }
            in
            (item, prev @ [ item ])
        | Some queued ->
            let item =
              {
                queued with
                wake = more_urgent queued.wake cable.wake;
                exclude_actor =
                  (match queued.exclude_actor with
                  | Some _ as excluded -> excluded
                  | None -> exclude_actor);
                sources = add_sources queued.sources (source, []);
              }
            in
            ( item,
              List.map
                (fun (q : group_inbox_item) ->
                  if holds_envelope ~event_id:env.event_id q then item else q)
                prev )
      in
      ( { st with group_inboxes = Group_map.add gid items st.group_inboxes },
        [ Enqueued_group_inbox item ],
        Patchbay_wake_guard.Awaiting_inbox
          { group_id = gid; event_id = env.event_id } )

let sanitize_now_unix = function
  | Some ts when Float.is_finite ts -> Some ts
  | Some _ | None -> None

let record_cable_activity st ~(patch_id : string) ~(cable_id : string)
    ~(subject_key : string) ~(digest : string) ~(fired_at : float option) =
  {
    st with
    cable_activity =
      Cable_map.add (patch_id, cable_id)
        { subject_key; digest; fired_at }
        st.cable_activity;
  }

let record_delivery st ~patch_id ~cable_id
    ~(env : Patchbay_signal.trigger_envelope) ~fired_at =
  record_cable_activity st ~patch_id ~cable_id ~subject_key:env.subject_key
    ~digest:(Patchbay_signal.envelope_revision_digest env)
    ~fired_at

let upsert_slot (arrival : join_arrival) arrivals =
  match
    Patchbay_join_laws.upsert_decide
      (List.exists
         (fun (existing : join_arrival) -> String.equal existing.slot arrival.slot)
         arrivals)
  with
  | Patchbay_join_laws.UD_Replace ->
      List.filter
        (fun (existing : join_arrival) ->
          not (String.equal existing.slot arrival.slot))
        arrivals
      @ [ arrival ]
  | Patchbay_join_laws.UD_Append -> arrivals @ [ arrival ]

(* How a cable delivers once the laws let an envelope through. A delivery
   into turns names whose turn takes the wake, so the kind of target and what
   a pending wake waits on cannot disagree. *)
type delivery =
  | Into_turns of
      (state -> state * dispatched_effect list * Patchbay_wake_guard.awaiting)
  | Into_turnless of (state -> state * dispatched_effect list)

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

(* [keeper_name]'s turn at [group_id]'s inbox, oldest item first, until a
   turn is coming for it.
   - An item whose envelope the Keeper already holds leaves the inbox into
     the wake it holds it through: no second wake, and no item that only such
     a Keeper could take is left behind. When [sent_now] says this routing
     sent that wake, the item and its cables join the wake's effect, so the
     wake takes the item's urgency.
   - Any other item is handed to it as a new wake whose id is the item's, so
     an earlier wake of the same envelope that ended without a turn is no
     obstacle.
   - A [carry] wake starts no turn and leaves the Keeper idle, so the walk
     goes on after one. It stops at the first [now] or [at_tick] item handed
     or joined.
   The sender passes over an item that leaves it out. Every wake that waited
   on an item that left waits on the wake it left into from then on. The
   group's [all_idle] refs were noted when the item was queued, so taking it
   notes nothing. *)
let take_waiting_item ~(wakes : Patchbay_wake_guard.wake_fates) ~sent_now
    ~groups ~fired_at st ~group_id ~keeper_name =
  let groups =
    if List.exists (Patchbay_first_class.equal_slug group_id) groups then groups
    else group_id :: groups
  in
  let left_into st (item : group_inbox_item) woke =
    {
      st with
      guard =
        List.fold_left
          (fun guard (src : cable_source) ->
            Patchbay_wake_guard.inbox_drained guard
              (Patchbay_wake_guard.key_of ~patch_id:src.patch_id
                 ~cable_id:src.cable_id item.envelope)
              ~group_id ~event_id:item.envelope.event_id ~woke)
          st.guard (sources_list item.sources);
    }
  in
  let handed st (item : group_inbox_item) =
    let wake_id = inbox_item_id ~group_id ~event_id:item.envelope.event_id in
    let st1 =
      left_into st item { Patchbay_wake_guard.keeper = keeper_name; wake_id }
    in
    let st2 =
      match fired_at with
      | None -> st1
      | Some ts ->
          let digest = Patchbay_signal.envelope_revision_digest item.envelope in
          List.fold_left
            (fun st (src : cable_source) ->
              record_cable_activity st ~patch_id:src.patch_id
                ~cable_id:src.cable_id ~subject_key:item.envelope.subject_key
                ~digest ~fired_at:(Some ts))
            st1 (sources_list item.sources)
    in
    ( st2,
      Wake_keeper
        {
          keeper_name;
          wake = item.wake;
          envelope = item.envelope;
          wake_id;
          sources = item.sources;
        } )
  in
  let joined (item : group_inbox_item) (holding : Patchbay_wake_guard.wake) =
    if sent_now holding then
      [
        Wake_keeper
          {
            keeper_name;
            wake = item.wake;
            envelope = item.envelope;
            wake_id = holding.wake_id;
            sources = item.sources;
          };
      ]
    else []
  in
  let starts_turn = function
    | Patchbay_first_class.Wake_now | Patchbay_first_class.Wake_at_tick -> true
    | Patchbay_first_class.Wake_carry -> false
  in
  let rec walk st kept fx = function
    | [] -> (st, List.rev kept, fx)
    | (item : group_inbox_item) :: rest ->
        let excluded =
          match item.exclude_actor with
          | None -> false
          | Some excluded -> String.equal excluded keeper_name
        in
        if excluded then walk st (item :: kept) fx rest
        else
          let st', more =
            match
              held_wake ~wakes ~groups ~keeper_name
                ~event_id:item.envelope.event_id
            with
            | Some holding -> (left_into st item holding, joined item holding)
            | None ->
                let st', wake = handed st item in
                (st', [ wake ])
          in
          let turn_coming =
            match more with [] -> false | _ :: _ -> starts_turn item.wake
          in
          let fx = fx @ more in
          if turn_coming then (st', List.rev_append kept rest, fx)
          else walk st' kept fx rest
  in
  let st', remaining, fx = walk st [] [] (group_inbox st ~group_id) in
  let group_inboxes =
    match remaining with
    | [] -> Group_map.remove group_id st'.group_inboxes
    | _ :: _ -> Group_map.add group_id remaining st'.group_inboxes
  in
  ({ st' with group_inboxes }, fx)

let step_trigger ~patches ~eval_gate ~rosters ~owner_of_subject
    ~(wakes : Patchbay_wake_guard.wake_fates) ?now_unix initial_state
    (initial_env : Patchbay_signal.trigger_envelope) =
  let initial_state =
    forget_changed_cables ~patches initial_state
    |> drop_items_no_member_can_take ~rosters
  in
  let fired_at = sanitize_now_unix now_unix in
  (* Wakes this step sends, by Keeper and wake id. The caller schedules them
     after the step, so the caller cannot show them yet: to the rest of the
     step each waits. *)
  let sent_now : (string * string, unit) Hashtbl.t = Hashtbl.create 8 in
  (* Keepers a wake of this step starts a turn for. Whichever cable or inbox
     woke them, they count as busy for the rest of the step: no group hands
     them a second item and no [dispatch_one] picks them as idle. A [carry]
     wake starts no turn. *)
  let woken_now : (string, unit) Hashtbl.t = Hashtbl.create 8 in
  let note_sent effects =
    List.iter
      (function
        | Wake_keeper wake -> (
            Hashtbl.replace sent_now (wake.keeper_name, wake.wake_id) ();
            match wake.wake with
            | Patchbay_first_class.Wake_now | Patchbay_first_class.Wake_at_tick
              ->
                Hashtbl.replace woken_now wake.keeper_name ()
            | Patchbay_first_class.Wake_carry -> ())
        | Enqueued_group_inbox _
        | Announce_stall _
        | Emit_derived_trigger _
        | Quorum_understaffed _
        | Trigger_addon_refresh _
        | Trigger_addon_act _
        | Trigger_fusion_deliberate _ ->
            ())
      effects
  in
  let wakes : Patchbay_wake_guard.wake_fates =
   fun ~keeper_name ~wake_id ->
    if Hashtbl.mem sent_now (keeper_name, wake_id) then
      Patchbay_wake_guard.Wake_waits
    else
      wakes ~keeper_name ~wake_id
  in
  let held ~keeper_name ~event_id =
    held_wake ~wakes ~groups:(wake_groups ~rosters initial_state) ~keeper_name
      ~event_id
  in
  let status_now (name, status) =
    if Hashtbl.mem woken_now name then (name, Member_busy) else (name, status)
  in
  (* Wake [keeper_name] with [env] on [cable], or, when the Keeper already
     holds the envelope, let the cable join the wake it holds it through. A
     wake this step sends takes the cable in; one written before keeps what it
     says. Returns the effects and the wake the cable waits on. *)
  let wake_member ~patch_id (cable : Patchbay_signal.cable)
      (env : Patchbay_signal.trigger_envelope) keeper_name =
    let sources = (source_of ~patch_id cable, []) in
    match held ~keeper_name ~event_id:env.event_id with
    | Some (holding : Patchbay_wake_guard.wake) ->
        let fx =
          if Hashtbl.mem sent_now (holding.keeper, holding.wake_id) then
            [
              Wake_keeper
                {
                  keeper_name;
                  wake = cable.wake;
                  envelope = env;
                  wake_id = holding.wake_id;
                  sources;
                };
            ]
          else []
        in
        (fx, holding)
    | None ->
        ( [
            Wake_keeper
              {
                keeper_name;
                wake = cable.wake;
                envelope = env;
                wake_id = env.event_id;
                sources;
              };
          ],
          { Patchbay_wake_guard.keeper = keeper_name; wake_id = env.event_id } )
  in
  let wake_members ~patch_id cable env first rest =
    let fx, woke = wake_member ~patch_id cable env first in
    let fx, others =
      List.fold_left
        (fun (fx, others) name ->
          let more, w = wake_member ~patch_id cable env name in
          (fx @ more, others @ [ w ]))
        (fx, []) rest
    in
    (fx, Patchbay_wake_guard.Awaiting_turn { first = woke; others })
  in
  (* A routing into a group can find a member idle while items still wait in
     the group's inbox: the roster the item was queued on was read before that
     member's idle drain ran. Each member idle and not yet woken in this step
     takes its turn at the inbox, as its idle drain would have. *)
  let hand_waiting_items st gid =
    List.fold_left
      (fun (st, handed) member ->
        match status_now member with
        | _, Member_busy -> (st, handed)
        | name, Member_idle -> (
            let st', taken =
              take_waiting_item ~wakes
                ~sent_now:(fun (w : Patchbay_wake_guard.wake) ->
                  Hashtbl.mem sent_now (w.keeper, w.wake_id))
                ~groups:(wake_groups ~rosters st) ~fired_at st
                ~group_id:gid ~keeper_name:name
            in
            note_sent taken;
            (st', handed @ taken)))
      (st, []) (find_roster rosters gid)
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
  in
  let group_members gid = List.map fst (find_roster rosters gid) in
  (* Stall notices routed in this step, by event id. Two cables from one
     source into one Keeper block on the same value; both holds are marked
     announced and both cables are named on the notice, but it is routed once,
     so a group listening on out.stalled does not wake two members for one
     stall. *)
  let stalls_sent : (string, unit) Hashtbl.t = Hashtbl.create 4 in
  let keeper_value st ~origin keeper_name =
    Patchbay_wake_guard.turn_bearing_value ~origin
      ~target_progress:(Patchbay_progress.keeper_digest st.progress ~keeper_name)
  in
  let group_value st ~origin gid =
    Patchbay_wake_guard.turn_bearing_value ~origin
      ~target_progress:
        (Patchbay_progress.group_digest st.progress ~members:(group_members gid))
  in
  let rec route_envelope ~allow_stall_route ~stalled_only st
      (env : Patchbay_signal.trigger_envelope) =
    let heard_addrs = heard_at ~rosters env in
    let origin = Patchbay_wake_guard.origin st.progress ~group_members env in
    List.fold_left
      (fun (acc_st, acc_fx) (patch : Patchbay_toml.patch_doc) ->
        let matching =
          List.filter
            (fun (c : Patchbay_signal.cable) ->
              let port_ok =
                if stalled_only then
                  Patchbay_first_class.equal_out_port c.from_jack.port
                    Patchbay_first_class.Out_stalled
                else
                  Patchbay_signal.out_port_matches_fact c.from_jack.port env.fact
              in
              List.exists
                (Patchbay_first_class.equal_module_addr c.from_jack.owner)
                heard_addrs
              && port_ok
              && Patchbay_signal.filter_matches_envelope c.filter env
              && gate_allows ~eval_gate c.gate)
            patch.cables
        in
        List.fold_left
          (fun (s, fx) (cable : Patchbay_signal.cable) ->
            let s', new_fx =
              deliver_cable ~allow_stall_route
                ~stall_source:cable.from_jack.owner ~visited_utilities:[] ~patch
                ~origin s cable env
            in
            (s', fx @ new_fx))
          (acc_st, acc_fx) matching)
      (st, []) enabled_patches
  and emit_stalled ~allow_stall_route ~patch_id ~stall_at ~value st
      (cable : Patchbay_signal.cable) (env : Patchbay_signal.trigger_envelope) =
    (* One stall per (patch, module, subject, compared value) and envelope
       that met the block: the same value blocked again by a later envelope
       is a new stall with its own id. *)
    let event_id =
      content_id "stalled"
        [
          patch_id;
          Patchbay_first_class.module_addr_to_string stall_at;
          env.subject_key;
          value;
          env.event_id;
        ]
    in
    let stalled_env : Patchbay_signal.trigger_envelope =
      {
        event_id;
        source = stall_at;
        subject_key = env.subject_key;
        fact = Patchbay_signal.Patch_stalled;
        refs = env.refs;
        actor = env.actor;
      }
    in
    let notice =
      [ Announce_stall { envelope = stalled_env; stalled = (source_of ~patch_id cable, []) } ]
    in
    if Hashtbl.mem stalls_sent event_id then
      (st, notice)
    else (
      Hashtbl.replace stalls_sent event_id ();
      if allow_stall_route then
        let st1, routed_fx =
          route_envelope ~allow_stall_route:false ~stalled_only:true st
            stalled_env
        in
        (st1, notice @ routed_fx)
      else
        (st, notice))
  (* [Patchbay_wake_laws.decide] makes the call; this only carries it out.
     [deliver] returns the state after delivery, the effects, and who a
     delivered wake waits on. *)
  and deliver_guarded ~allow_stall_route ~(patch : Patchbay_toml.patch_doc)
      ~stall_at ~value st (cable : Patchbay_signal.cable)
      (env : Patchbay_signal.trigger_envelope) delivery =
    let record st =
      record_delivery st ~patch_id:patch.id ~cable_id:cable.id ~env ~fired_at
    in
    let deliver st =
      match delivery with
      | Into_turns f ->
          let st1, fx, awaiting = f st in
          note_sent fx;
          (st1, fx, Patchbay_wake_guard.Woke awaiting)
      | Into_turnless f ->
          let st1, fx = f st in
          (st1, fx, Patchbay_wake_guard.Reached_turnless)
    in
    if is_patch_stalled_fact env.fact then
      (* RFC §6.2-4: a stall notice is not checked again. It already fires
         once per held value. *)
      let st1, fx, _delivered = deliver st in
      (record st1, fx)
    else
      let target =
        match delivery with
        | Into_turns _ -> Patchbay_wake_laws.Turn_bearing
        | Into_turnless _ -> Patchbay_wake_laws.Turnless
      in
      let key =
        Patchbay_wake_guard.key_of ~patch_id:patch.id ~cable_id:cable.id env
      in
      (* The same event read again, as a producer replays it after a
         restart: the cable's sent wake already carries this envelope, as the
         event id or as the id of a group's item for it. It is not a second
         value, so it is held back quietly and changes nothing the first
         delivery recorded. *)
      let replayed =
        Patchbay_wake_guard.sent_with_envelope st.guard key
          ~event_id:env.event_id ~carries:(fun wake_id ->
            String.equal wake_id env.event_id
            || List.exists
                 (fun (r : group_roster) ->
                   String.equal wake_id
                     (inbox_item_id ~group_id:r.group_id ~event_id:env.event_id))
                 rosters)
      in
      if replayed then (st, [])
      else
      let pending =
        Patchbay_wake_guard.pending st.guard key wakes
          ~item_queued:(item_queued st)
      in
      let decision =
        Patchbay_wake_guard.judge st.guard key ~pending ~wake:cable.wake ~target
          ~value
      in
      let withheld st held =
        {
          st with
          guard =
            Patchbay_wake_guard.settle_withheld st.guard key ~pending
              ~wake:cable.wake ~target ~value held;
        }
      in
      match decision with
      | Patchbay_wake_laws.Deliver ->
          let st1, fx, delivered = deliver st in
          let st2 =
            {
              st1 with
              guard =
                Patchbay_wake_guard.settle_delivered st1.guard key ~pending
                  ~wake:cable.wake ~value delivered;
            }
          in
          (record st2, fx)
      | Patchbay_wake_laws.Coalesce ->
          (withheld st Patchbay_wake_guard.Coalesced, [])
      | Patchbay_wake_laws.Block_quiet ->
          (withheld st Patchbay_wake_guard.Blocked_quietly, [])
      | Patchbay_wake_laws.Block_announce ->
          emit_stalled ~allow_stall_route ~patch_id:patch.id ~stall_at ~value
            (withheld st Patchbay_wake_guard.Blocked_with_notice)
            cable env
  and route_from_utility_port ~allow_stall_route ~stall_source
      ~visited_utilities ~(patch : Patchbay_toml.patch_doc) ~utility_id ~port
      ~origin st env =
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
            ~patch ~origin s cable env
        in
        (s', fx @ new_fx))
      (st, []) outgoing
  and deliver_cable ~allow_stall_route ~stall_source ~visited_utilities
      ~(patch : Patchbay_toml.patch_doc) ~origin st
      (cable : Patchbay_signal.cable) (env : Patchbay_signal.trigger_envelope) =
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
            else
              deliver_guarded ~allow_stall_route ~patch
                ~stall_at:(Patchbay_first_class.Mod_keeper keeper_name)
                ~value:(keeper_value st ~origin keeper_name)
                st cable env
                (Into_turns
                   (fun s ->
                     let fx, woke =
                       wake_member ~patch_id:patch.id cable env keeper_name
                     in
                     ( s,
                       fx,
                       Patchbay_wake_guard.Awaiting_turn
                         { first = woke; others = [] } )))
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
    | Patchbay_first_class.Mod_group gid ->
        let st, handed = hand_waiting_items st gid in
        let eligible =
          eligible_members ~exclude_actor:cable.exclude_actor ~actor:env.actor
            (List.map status_now (find_roster rosters gid))
        in
        (* Whatever a group delivery does (wake a member, join the wake a
           member holds the envelope through, or queue the item) the group
           notes the envelope's Task and Goal refs for its next [all_idle], in
           the order the envelopes are routed. *)
        let deliver_to_group st deliver =
          deliver_guarded ~allow_stall_route ~patch
            ~stall_at:(Patchbay_first_class.Mod_group gid)
            ~value:(group_value st ~origin gid)
            st cable env
            (Into_turns
               (fun s ->
                 let s1, fx, awaiting = deliver s in
                 (note_group_woken s1 ~group_id:gid env, fx, awaiting)))
        in
        let one_member s keeper_name =
          let fx, woke = wake_member ~patch_id:patch.id cable env keeper_name in
          (s, fx, Patchbay_wake_guard.Awaiting_turn { first = woke; others = [] })
        in
        (* One member per group and envelope: an eligible member that already
           holds the envelope takes the delivery in the wake it holds it
           through, so a second cable into the group, or a cable whose member
           a direct cable already woke, adds no second member and queues no
           item. *)
        let dispatch_one s =
          match
            List.find_opt
              (fun (name, _) ->
                Option.is_some (held ~keeper_name:name ~event_id:env.event_id))
              eligible
          with
          | Some (holder, _) -> one_member s holder
          | None ->
              dispatch_one_in_group s ~patch_id:patch.id ~gid ~eligible
                ~wake_member:(wake_member ~patch_id:patch.id cable env)
                ~cable ~env
        in
        let st', fx =
          match cable.to_jack.port with
          (* No member can take the envelope: deliver nothing, as a broadcast
             with no eligible member does. An item queued for nobody would
             wait for a member that does not exist and hold its cable. When
             a member could not be read, it may be one that can: the item is
             queued and waits. *)
          | Patchbay_first_class.In_group_dispatch_one
          | Patchbay_first_class.In_group_route_owner
            when eligible = []
                 &&
                 match roster_reading rosters gid with
                 | Every_member_read -> true
                 | Members_unread _ -> false ->
              (st, [])
          | Patchbay_first_class.In_group_dispatch_one ->
              deliver_to_group st dispatch_one
          | Patchbay_first_class.In_group_route_owner ->
              deliver_to_group st (fun s ->
                  match owner_of_subject ~subject_key:env.subject_key with
                  | Some owner
                    when List.exists (fun (m, _) -> String.equal m owner) eligible
                    ->
                      one_member s owner
                  | Some _ | None -> dispatch_one s)
          | Patchbay_first_class.In_group_broadcast -> (
              match List.map fst eligible with
              | [] -> (st, [])
              | first :: rest ->
                  deliver_to_group st (fun s ->
                      let fx, awaiting =
                        wake_members ~patch_id:patch.id cable env first rest
                      in
                      (s, fx, awaiting)))
          | Patchbay_first_class.In_group_quorum k -> (
              let cursor =
                Option.value (Group_map.find_opt gid st.group_rr_cursor) ~default:0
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
              (* [take] gives k members only when k >= 1 and at least k are
                 eligible; anything shorter is understaffed. *)
              match take k (rotate_list cursor idle @ rotate_list cursor busy) with
              | first :: rest when List.length rest + 1 = k ->
                  deliver_to_group st (fun s ->
                      let s1 =
                        {
                          s with
                          group_rr_cursor =
                            Group_map.add gid (cursor + k) s.group_rr_cursor;
                        }
                      in
                      let fx, awaiting =
                        wake_members ~patch_id:patch.id cable env first rest
                      in
                      (s1, fx, awaiting))
              | _ :: _ | [] ->
                  ( st,
                    [
                      Quorum_understaffed
                        {
                          group_id = gid;
                          required = k;
                          eligible = List.length eligible;
                          cable_id = cable.id;
                        };
                    ] ))
          | Patchbay_first_class.In_keeper_inbox
          | Patchbay_first_class.In_addon_refresh
          | Patchbay_first_class.In_addon_act _
          | Patchbay_first_class.In_utility_slot _
          | Patchbay_first_class.In_fusion_deliberate
          | Patchbay_first_class.In_utility_trigger ->
              (st, [])
        in
        (st', handed @ fx)
    | Patchbay_first_class.Mod_utility uid -> (
        if List.exists (Patchbay_first_class.equal_slug uid) visited_utilities then
          (st, [])
        else
          let visited' = uid :: visited_utilities in
          match List.assoc_opt uid patch.utilities with
          | None -> (st, [])
          | Some (`Gate cond) -> (
              match cable.to_jack.port with
              | Patchbay_first_class.In_utility_trigger ->
                  if eval_gate cond then
                    let st_act =
                      record_cable_activity st ~patch_id:patch.id
                        ~cable_id:cable.id ~subject_key:env.subject_key
                        ~digest:(Patchbay_signal.envelope_revision_digest env)
                        ~fired_at
                    in
                    route_from_utility_port ~allow_stall_route ~stall_source
                      ~visited_utilities:visited' ~patch ~utility_id:uid
                      ~port:Patchbay_first_class.Out_utility_fire ~origin st_act
                      env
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
                              ~origin s env
                          in
                          (true, s', fx @ new_fx)
                        else
                          (any_match, s, fx))
                      (false, st, []) branches
                  in
                  let st_final =
                    if matched then
                      record_cable_activity st_routed ~patch_id:patch.id
                        ~cable_id:cable.id ~subject_key:env.subject_key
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
                    let key =
                      ( patch.id,
                        Patchbay_first_class.slug_to_string uid,
                        env.subject_key )
                    in
                    let prev =
                      Option.value
                        (Scoped_map.find_opt key st.join_arrivals)
                        ~default:[]
                    in
                    let updated =
                      upsert_slot { slot; envelope = env; origin } prev
                    in
                    let arrival_of req_slot =
                      List.find_opt
                        (fun (a : join_arrival) -> String.equal a.slot req_slot)
                        updated
                    in
                    let complete =
                      match
                        Patchbay_join_laws.join_decide
                          (slots <> [])
                          (List.for_all
                             (fun req_slot -> Option.is_some (arrival_of req_slot))
                             slots)
                      with
                      | Patchbay_join_laws.JD_Release -> true
                      | Patchbay_join_laws.JD_Accumulate -> false
                    in
                    let st_act =
                      record_cable_activity st ~patch_id:patch.id
                        ~cable_id:cable.id ~subject_key:env.subject_key
                        ~digest:(Patchbay_signal.envelope_revision_digest env)
                        ~fired_at
                    in
                    if not complete then
                      ( {
                          st_act with
                          join_arrivals =
                            Scoped_map.add key updated st_act.join_arrivals;
                        },
                        [] )
                    else
                      let released = List.filter_map arrival_of slots in
                      let combined_refs =
                        released
                        |> List.concat_map (fun (a : join_arrival) ->
                               a.envelope.refs)
                        |> dedup_refs
                      in
                      let release_origin =
                        Patchbay_wake_guard.join_origin
                          (List.map
                             (fun (a : join_arrival) -> (a.slot, a.origin))
                             released)
                      in
                      let cleared =
                        {
                          st_act with
                          join_arrivals =
                            Scoped_map.remove key st_act.join_arrivals;
                        }
                      in
                      (* The id names the sender too: the same arrivals
                         completed by another sender are another release,
                         and one event id always carries one subject and one
                         sender. *)
                      let derived : Patchbay_signal.trigger_envelope =
                        {
                          event_id =
                            content_id "barrier"
                              (patch.id
                              :: Patchbay_first_class.slug_to_string uid
                              :: env.subject_key
                              :: (match env.actor with
                                 | Some actor -> "actor:" ^ actor
                                 | None -> "no-actor")
                              :: List.concat_map
                                   (fun (a : join_arrival) ->
                                     [ a.slot; a.envelope.event_id ])
                                   released);
                          source = Patchbay_first_class.Mod_utility uid;
                          subject_key = env.subject_key;
                          fact = Patchbay_signal.Barrier_released;
                          refs = combined_refs;
                          actor = env.actor;
                        }
                      in
                      let st2, routed_fx =
                        route_from_utility_port ~allow_stall_route
                          ~stall_source:(Patchbay_first_class.Mod_utility uid)
                          ~visited_utilities:visited' ~patch ~utility_id:uid
                          ~port:Patchbay_first_class.Out_utility_fire
                          ~origin:release_origin cleared derived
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
        let deliver_to_addon st deliver =
          deliver_guarded ~allow_stall_route ~patch ~stall_at:stall_source
            ~value:(Patchbay_wake_guard.turnless_value env)
            st cable env (Into_turnless deliver)
        in
        match cable.to_jack.port with
        | Patchbay_first_class.In_addon_refresh ->
            deliver_to_addon st (fun s ->
                ( s,
                  [
                    Trigger_addon_refresh
                      { run_id; installation_id; envelope = env; cable_id = cable.id };
                  ] ))
        | Patchbay_first_class.In_addon_act action_id ->
            if not patch.operator_authority then
              (st, [])
            else
              deliver_to_addon st (fun s ->
                  let revision_digest =
                    Patchbay_signal.envelope_revision_digest env
                  in
                  let request_id =
                    addon_act_request_id ~patch_id:patch.id ~cable_id:cable.id
                      ~subject_key:env.subject_key ~revision_digest
                  in
                  ( s,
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
            else
              deliver_guarded ~allow_stall_route ~patch ~stall_at:stall_source
                ~value:(Patchbay_wake_guard.turnless_value env)
                st cable env
                (Into_turnless
                   (fun s ->
                     ( s,
                       [
                         Trigger_fusion_deliberate
                           {
                             patch_id = patch.id;
                             authority = Operator_declared;
                             preset;
                             subject_key = env.subject_key;
                             revision_digest =
                               Patchbay_signal.envelope_revision_digest env;
                             envelope = env;
                             cable_id = cable.id;
                           };
                       ] )))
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
    | Patchbay_first_class.Mod_board _
    | Patchbay_first_class.Mod_schedule _
    | Patchbay_first_class.Mod_connector _
    | Patchbay_first_class.Mod_tool _
    | Patchbay_first_class.Mod_artifacts
    | Patchbay_first_class.Mod_candle ->
        (st, [])
  in
  (* A group's all_idle carries what its members were woken for since its
     last all_idle, and the next round starts empty. *)
  let initial_state, initial_env =
    match Patchbay_signal.all_idle_group initial_env with
    | None -> (initial_state, initial_env)
    | Some gid ->
        let woken =
          Option.value (Group_map.find_opt gid initial_state.group_woken)
            ~default:[]
        in
        ( {
            initial_state with
            group_woken = Group_map.remove gid initial_state.group_woken;
          },
          { initial_env with refs = add_woken_refs initial_env.refs woken } )
  in
  let final_st, raw_fx =
    if is_patch_stalled_fact initial_env.Patchbay_signal.fact then
      route_envelope ~allow_stall_route:false ~stalled_only:true initial_state
        initial_env
    else
      route_envelope ~allow_stall_route:true ~stalled_only:false initial_state
        initial_env
  in
  (final_st, merge_effects raw_fx)

let drain_group_on_member_idle ~group_id ~keeper_name ~rosters ~wakes ?now_unix
    st =
  take_waiting_item ~wakes
    ~sent_now:(fun (_ : Patchbay_wake_guard.wake) -> false)
    ~groups:(wake_groups ~rosters st)
    ~fired_at:(sanitize_now_unix now_unix) st ~group_id ~keeper_name

(* --- Strict Yojson 3.x serialization (zero Yojson.Safe.Util opens) --- *)

open Patchbay_strict_json

let payload_ref_to_yojson (r : Patchbay_first_class.payload_ref) : Yojson.Safe.t =
  `Assoc
    [
      ("kind", `String (Patchbay_first_class.payload_ref_kind_to_string r.kind));
      ("id", `String r.id);
      ("revision_digest", `String r.revision_digest);
    ]

let payload_ref_of_yojson ~ctx j =
  let* fields = expect_assoc ~ctx j in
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

(* A module address is written by its parts, not as the [kind:id] string a
   patch spells it with. A patch's jack string ends in [.out.<port>], so the
   string form refuses '.' in an id. An envelope's source comes from the
   server, and a Keeper name may hold '.' ([Keeper_id]): written by its parts
   it reads back as written. *)
(* The kinds a written module address names. Each kind's name is written
   once, below; the decoder finds a kind by that name and builds the address
   in a match that names every kind. *)
type addr_kind =
  | Keeper_addr
  | Group_addr
  | All_goals_addr
  | Goal_addr
  | Tasks_addr
  | Verifier_addr
  | Fusion_addr
  | All_boards_addr
  | Board_addr
  | Schedule_addr
  | Connector_addr
  | Addon_addr
  | Tool_addr
  | Artifacts_addr
  | Candle_addr
  | Utility_addr
[@@deriving enumerate]

let addr_kind_name = function
  | Keeper_addr -> "keeper"
  | Group_addr -> "group"
  | All_goals_addr -> "goals"
  | Goal_addr -> "goal"
  | Tasks_addr -> "tasks"
  | Verifier_addr -> "verifier"
  | Fusion_addr -> "fusion"
  | All_boards_addr -> "boards"
  | Board_addr -> "board"
  | Schedule_addr -> "schedule"
  | Connector_addr -> "connector"
  | Addon_addr -> "addon"
  | Tool_addr -> "tool"
  | Artifacts_addr -> "artifacts"
  | Candle_addr -> "candle"
  | Utility_addr -> "utility"

let module_addr_to_yojson (a : Patchbay_first_class.module_addr) : Yojson.Safe.t
    =
  let id v = [ ("id", `String v) ] in
  let slug s = id (Patchbay_first_class.slug_to_string s) in
  let kind, fields =
    match a with
    | Patchbay_first_class.Mod_keeper name -> (Keeper_addr, id name)
    | Patchbay_first_class.Mod_group g -> (Group_addr, slug g)
    | Patchbay_first_class.Mod_goal Patchbay_first_class.All_goals ->
        (All_goals_addr, [])
    | Patchbay_first_class.Mod_goal (Patchbay_first_class.Specific_goal g) ->
        (Goal_addr, id g)
    | Patchbay_first_class.Mod_tasks -> (Tasks_addr, [])
    | Patchbay_first_class.Mod_verifier -> (Verifier_addr, [])
    | Patchbay_first_class.Mod_fusion f -> (Fusion_addr, slug f)
    | Patchbay_first_class.Mod_board Patchbay_first_class.All_boards ->
        (All_boards_addr, [])
    | Patchbay_first_class.Mod_board (Patchbay_first_class.Sub_board b) ->
        (Board_addr, slug b)
    | Patchbay_first_class.Mod_schedule sid -> (Schedule_addr, id sid)
    | Patchbay_first_class.Mod_connector c ->
        (Connector_addr, id (Patchbay_first_class.connector_kind_to_string c))
    | Patchbay_first_class.Mod_addon { run_id; installation_id } ->
        ( Addon_addr,
          [
            ("run_id", `String run_id);
            ("installation_id", `String installation_id);
          ] )
    | Patchbay_first_class.Mod_tool name -> (Tool_addr, id name)
    | Patchbay_first_class.Mod_artifacts -> (Artifacts_addr, [])
    | Patchbay_first_class.Mod_candle -> (Candle_addr, [])
    | Patchbay_first_class.Mod_utility u -> (Utility_addr, slug u)
  in
  `Assoc (("kind", `String (addr_kind_name kind)) :: fields)

let module_addr_of_yojson ~ctx j =
  let* fields = expect_assoc ~ctx j in
  let* name = require_string ~ctx fields "kind" in
  let only allowed = check_allowed_fields ~ctx ~allowed:("kind" :: allowed) fields in
  let bare addr =
    let+ () = only [] in
    addr
  in
  let with_id make =
    let* () = only [ "id" ] in
    let+ v = require_non_blank_string ~ctx fields "id" in
    make v
  in
  let with_slug make =
    let* () = only [ "id" ] in
    let+ s = require_slug ~ctx fields "id" in
    make s
  in
  match
    List.find_opt
      (fun kind -> String.equal (addr_kind_name kind) name)
      all_of_addr_kind
  with
  | None -> Error (Printf.sprintf "%s.kind: unknown module kind '%s'" ctx name)
  | Some Keeper_addr -> with_id (fun n -> Patchbay_first_class.Mod_keeper n)
  | Some Group_addr -> with_slug (fun g -> Patchbay_first_class.Mod_group g)
  | Some All_goals_addr ->
      bare (Patchbay_first_class.Mod_goal Patchbay_first_class.All_goals)
  | Some Goal_addr ->
      with_id (fun g ->
          Patchbay_first_class.Mod_goal (Patchbay_first_class.Specific_goal g))
  | Some Tasks_addr -> bare Patchbay_first_class.Mod_tasks
  | Some Verifier_addr -> bare Patchbay_first_class.Mod_verifier
  | Some Fusion_addr -> with_slug (fun f -> Patchbay_first_class.Mod_fusion f)
  | Some All_boards_addr ->
      bare (Patchbay_first_class.Mod_board Patchbay_first_class.All_boards)
  | Some Board_addr ->
      with_slug (fun b ->
          Patchbay_first_class.Mod_board (Patchbay_first_class.Sub_board b))
  | Some Schedule_addr ->
      with_id (fun sid -> Patchbay_first_class.Mod_schedule sid)
  | Some Connector_addr -> (
      let* () = only [ "id" ] in
      let* raw = require_string ~ctx fields "id" in
      match Patchbay_first_class.connector_kind_of_string raw with
      | Some c -> Ok (Patchbay_first_class.Mod_connector c)
      | None ->
          Error (Printf.sprintf "%s.id: unknown connector kind '%s'" ctx raw))
  | Some Addon_addr ->
      let* () = only [ "run_id"; "installation_id" ] in
      let* run_id = require_non_blank_string ~ctx fields "run_id" in
      let+ installation_id =
        require_non_blank_string ~ctx fields "installation_id"
      in
      Patchbay_first_class.Mod_addon { run_id; installation_id }
  | Some Tool_addr -> with_id (fun name -> Patchbay_first_class.Mod_tool name)
  | Some Artifacts_addr -> bare Patchbay_first_class.Mod_artifacts
  | Some Candle_addr -> bare Patchbay_first_class.Mod_candle
  | Some Utility_addr ->
      with_slug (fun u -> Patchbay_first_class.Mod_utility u)

let trigger_fact_to_yojson (f : Patchbay_signal.trigger_fact) : Yojson.Safe.t =
  match f with
  | Patchbay_signal.Turn_opened -> `Assoc [ ("kind", `String "turn_opened") ]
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
  | Patchbay_signal.Artifact_published ->
      `Assoc [ ("kind", `String "artifact_published") ]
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
  | Patchbay_signal.Group_all_idle ->
      `Assoc [ ("kind", `String "group_all_idle") ]
  | Patchbay_signal.Patch_stalled ->
      `Assoc [ ("kind", `String "patch_stalled") ]
  | Patchbay_signal.Barrier_released ->
      `Assoc [ ("kind", `String "barrier_released") ]
  | Patchbay_signal.Quorum_settled ->
      `Assoc [ ("kind", `String "quorum_settled") ]

let trigger_fact_of_yojson ~ctx j =
  let only_kind fields value =
    let+ () = check_allowed_fields ~ctx ~allowed:[ "kind" ] fields in
    value
  in
  let* fields = expect_assoc ~ctx j in
  let* kind = require_string ~ctx fields "kind" in
  match kind with
  | "turn_opened" -> only_kind fields Patchbay_signal.Turn_opened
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
            let* opt = expect_string_opt ~ctx:(ctx ^ ".producer") v in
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
  | "artifact_published" -> only_kind fields Patchbay_signal.Artifact_published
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
  | "goal_criterion_reviewed" ->
      only_kind fields Patchbay_signal.Goal_criterion_reviewed
  | "group_all_idle" -> only_kind fields Patchbay_signal.Group_all_idle
  | "patch_stalled" -> only_kind fields Patchbay_signal.Patch_stalled
  | "barrier_released" -> only_kind fields Patchbay_signal.Barrier_released
  | "quorum_settled" -> only_kind fields Patchbay_signal.Quorum_settled
  | other ->
      Error (Printf.sprintf "%s.kind: unknown trigger_fact '%s'" ctx other)

let envelope_to_yojson (env : Patchbay_signal.trigger_envelope) : Yojson.Safe.t
    =
  `Assoc
    [
      ("event_id", `String env.event_id);
      ("source", module_addr_to_yojson env.source);
      ("subject_key", `String env.subject_key);
      ("fact", trigger_fact_to_yojson env.fact);
      ("refs", `List (List.map payload_ref_to_yojson env.refs));
      ( "actor",
        match env.actor with
        | None -> `Null
        | Some a -> `String a );
    ]

let envelope_of_yojson ~ctx j =
  let* fields = expect_assoc ~ctx j in
  let* () =
    check_allowed_fields ~ctx
      ~allowed:[ "event_id"; "source"; "subject_key"; "fact"; "refs"; "actor" ]
      fields
  in
  let* event_id = require_non_blank_string ~ctx fields "event_id" in
  let* source_v = require_field ~ctx fields "source" in
  let* source = module_addr_of_yojson ~ctx:(ctx ^ ".source") source_v in
  let* subject_key = require_non_blank_string ~ctx fields "subject_key" in
  let* fact_v = require_field ~ctx fields "fact" in
  let* fact = trigger_fact_of_yojson ~ctx:(ctx ^ ".fact") fact_v in
  let* ref_items = require_list ~ctx fields "refs" in
  let* refs =
    map_result_indexed
      (fun i rj ->
        payload_ref_of_yojson ~ctx:(Printf.sprintf "%s.refs[%d]" ctx i) rj)
      ref_items
  in
  let+ actor = require_non_blank_string_opt ~ctx fields "actor" in
  { Patchbay_signal.event_id; source; subject_key; fact; refs; actor }

let source_to_yojson (src : cable_source) : Yojson.Safe.t =
  `Assoc
    [
      ("patch_id", `String src.patch_id);
      ("cable_id", `String src.cable_id);
      ("from_jack", `String (Patchbay_first_class.out_jack_to_string src.from_jack));
    ]

(* An item is written inside its group's row and names neither its group nor
   its id: both are read from where it sits and from its envelope. *)
let inbox_item_to_yojson (item : group_inbox_item) : Yojson.Safe.t =
  `Assoc
    [
      ("envelope", envelope_to_yojson item.envelope);
      ("wake", `String (Patchbay_first_class.wake_mode_to_string item.wake));
      ( "exclude_actor",
        match item.exclude_actor with
        | None -> `Null
        | Some a -> `String a );
      ("sources", `List (List.map source_to_yojson (sources_list item.sources)));
    ]

(* A jack as the engine writes it: parsed and rendered back to the same text,
   so a hand-edited spelling of the same jack is refused like any other
   change. *)
let out_jack_of_string ~ctx raw =
  match Patchbay_first_class.parse_out_jack raw with
  | Ok jack when String.equal (Patchbay_first_class.out_jack_to_string jack) raw
    ->
      Ok jack
  | Ok _ ->
      Error (Printf.sprintf "%s: '%s' is not a jack as the engine writes it" ctx raw)
  | Error detail -> Error (Printf.sprintf "%s: '%s': %s" ctx raw detail)

let source_of_yojson ~ctx j =
  let* fields = expect_assoc ~ctx j in
  let* () =
    check_allowed_fields ~ctx ~allowed:[ "patch_id"; "cable_id"; "from_jack" ]
      fields
  in
  let* patch_id = require_patch_id ~ctx fields "patch_id" in
  let* cable_id = require_non_blank_string ~ctx fields "cable_id" in
  let* from_jack_raw = require_non_blank_string ~ctx fields "from_jack" in
  let+ from_jack = out_jack_of_string ~ctx:(ctx ^ ".from_jack") from_jack_raw in
  { patch_id; cable_id; from_jack }

(* A non-empty list of cables, each named once. *)
let sources_of_yojson ~ctx rows =
  let* sources =
    map_result_indexed
      (fun i row -> source_of_yojson ~ctx:(Printf.sprintf "%s[%d]" ctx i) row)
      rows
  in
  match sources with
  | [] -> Error (Printf.sprintf "%s: no cable" ctx)
  | first :: rest ->
      let rec unique seen = function
        | [] -> Ok (first, rest)
        | (src : cable_source) :: more ->
            if List.exists (equal_source src) seen then
              Error
                (Printf.sprintf "%s: cable (%s, %s) twice" ctx src.patch_id
                   src.cable_id)
            else
              unique (src :: seen) more
      in
      unique [] sources

let inbox_item_of_yojson ~ctx ~group_id j =
  let* fields = expect_assoc ~ctx j in
  let* () =
    check_allowed_fields ~ctx
      ~allowed:[ "envelope"; "wake"; "exclude_actor"; "sources" ]
      fields
  in
  let* env_v = require_field ~ctx fields "envelope" in
  let* envelope = envelope_of_yojson ~ctx:(ctx ^ ".envelope") env_v in
  let* wake_raw = require_string ~ctx fields "wake" in
  let* wake =
    match Patchbay_first_class.wake_mode_of_string wake_raw with
    | Some w -> Ok w
    | None -> Error (Printf.sprintf "%s.wake: unknown wake '%s'" ctx wake_raw)
  in
  let* exclude_actor = require_non_blank_string_opt ~ctx fields "exclude_actor" in
  let* source_rows = require_list ~ctx fields "sources" in
  let+ sources = sources_of_yojson ~ctx:(ctx ^ ".sources") source_rows in
  { group_id; envelope; wake; exclude_actor; sources }

let check_unique_slots ~ctx (arrivals : join_arrival list) =
  let rec loop seen = function
    | [] -> Ok ()
    | (a : join_arrival) :: rest ->
        if List.exists (String.equal a.slot) seen then
          Error (Printf.sprintf "%s.arrivals: duplicate slot '%s'" ctx a.slot)
        else
          loop (a.slot :: seen) rest
  in
  loop [] arrivals

let decode_join_arrival_row i row =
  let rctx = Printf.sprintf "join_arrivals[%d]" i in
  let* rf = expect_assoc ~ctx:rctx row in
  let* () =
    check_allowed_fields ~ctx:rctx
      ~allowed:[ "patch_id"; "utility_id"; "subject_key"; "arrivals" ]
      rf
  in
  let* patch_id = require_patch_id ~ctx:rctx rf "patch_id" in
  let* utility_id = require_non_blank_string ~ctx:rctx rf "utility_id" in
  let* subject_key = require_non_blank_string ~ctx:rctx rf "subject_key" in
  let* arows = require_list ~ctx:rctx rf "arrivals" in
  let* arrivals =
    map_result_indexed
      (fun j arow ->
        let actx = Printf.sprintf "%s.arrivals[%d]" rctx j in
        let* af = expect_assoc ~ctx:actx arow in
        let* () =
          check_allowed_fields ~ctx:actx
            ~allowed:[ "slot"; "envelope"; "origin" ]
            af
        in
        let* slot = require_non_blank_string ~ctx:actx af "slot" in
        let* ev = require_field ~ctx:actx af "envelope" in
        let* envelope = envelope_of_yojson ~ctx:(actx ^ ".envelope") ev in
        let+ origin = require_non_blank_string ~ctx:actx af "origin" in
        { slot; envelope; origin })
      arows
  in
  let+ () = check_unique_slots ~ctx:rctx arrivals in
  ((patch_id, utility_id, subject_key), arrivals)

let decode_cable_activity_row i row =
  let rctx = Printf.sprintf "cable_activity[%d]" i in
  let* rf = expect_assoc ~ctx:rctx row in
  let* () =
    check_allowed_fields ~ctx:rctx
      ~allowed:[ "patch_id"; "cable_id"; "subject_key"; "digest"; "fired_at" ]
      rf
  in
  let* patch_id = require_patch_id ~ctx:rctx rf "patch_id" in
  let* cable_id = require_non_blank_string ~ctx:rctx rf "cable_id" in
  let* subject_key = require_non_blank_string ~ctx:rctx rf "subject_key" in
  let* digest = require_non_blank_string ~ctx:rctx rf "digest" in
  let+ fired_at = require_float_opt ~ctx:rctx rf "fired_at" in
  ((patch_id, cable_id), { subject_key; digest; fired_at })

let decode_cable_definition_row i row =
  let rctx = Printf.sprintf "cable_definitions[%d]" i in
  let* rf = expect_assoc ~ctx:rctx row in
  let* () =
    check_allowed_fields ~ctx:rctx ~allowed:[ "patch_id"; "cable_id"; "digest" ]
      rf
  in
  let* patch_id = require_patch_id ~ctx:rctx rf "patch_id" in
  let* cable_id = require_non_blank_string ~ctx:rctx rf "cable_id" in
  let+ digest = require_sha256_hex ~ctx:rctx rf "digest" in
  ((patch_id, cable_id), digest)

let decode_cursor_row i row =
  let rctx = Printf.sprintf "group_rr_cursor[%d]" i in
  let* rf = expect_assoc ~ctx:rctx row in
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
  let* rf = expect_assoc ~ctx:rctx row in
  let* () =
    check_allowed_fields ~ctx:rctx ~allowed:[ "group_id"; "items" ] rf
  in
  let* g_raw = require_string ~ctx:rctx rf "group_id" in
  let* gid = Patchbay_first_class.validate_slug g_raw in
  let* irows = require_list ~ctx:rctx rf "items" in
  let* items =
    map_result_indexed
      (fun j irow ->
        let ictx = Printf.sprintf "%s.items[%d]" rctx j in
        inbox_item_of_yojson ~ctx:ictx ~group_id:gid irow)
      irows
  in
  (* A group holds one item per envelope. *)
  let rec one_per_envelope seen = function
    | [] -> Ok (gid, items)
    | (item : group_inbox_item) :: rest ->
        let event_id = item.envelope.event_id in
        if List.exists (String.equal event_id) seen then
          Error
            (Printf.sprintf "%s: two items for the envelope '%s'" rctx event_id)
        else
          one_per_envelope (event_id :: seen) rest
  in
  one_per_envelope [] items

let decode_woken_row i row =
  let rctx = Printf.sprintf "group_woken_refs[%d]" i in
  let* rf = expect_assoc ~ctx:rctx row in
  let* () =
    check_allowed_fields ~ctx:rctx ~allowed:[ "group_id"; "refs" ] rf
  in
  let* g_raw = require_string ~ctx:rctx rf "group_id" in
  let* gid = Patchbay_first_class.validate_slug g_raw in
  let* rrows = require_list ~ctx:rctx rf "refs" in
  let+ refs =
    map_result_indexed
      (fun j rj ->
        payload_ref_of_yojson ~ctx:(Printf.sprintf "%s.refs[%d]" rctx j) rj)
      rrows
  in
  (gid, refs)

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

(* A wake that waits in an inbox waits on the item queued there for its
   envelope, by a cable of its slot: a wait on an item nobody can drain would
   hold its cable for good. *)
let check_inbox_waits ~guard ~group_inboxes =
  let waits_on key gid event_id =
    List.exists
      (fun (item : group_inbox_item) ->
        holds_envelope ~event_id item
        && List.exists
             (fun (src : cable_source) ->
               Patchbay_wake_guard.equal_key key
                 (Patchbay_wake_guard.key_of ~patch_id:src.patch_id
                    ~cable_id:src.cable_id item.envelope))
             (sources_list item.sources))
      (group_inbox_items group_inboxes gid)
  in
  List.fold_left
    (fun acc (key, gid, event_id) ->
      let* () = acc in
      if waits_on key gid event_id then
        Ok ()
      else
        Error
          (Printf.sprintf
             "sent_wakes: %s waits on the envelope '%s' in group '%s', which \
              holds no such item for it"
             (Patchbay_wake_guard.describe_key key)
             event_id
             (Patchbay_first_class.slug_to_string gid)))
    (Ok ())
    (Patchbay_wake_guard.inbox_waits guard)

(* 3: a Sample & Hold entry remembers whether it announced a stall, a cable
   remembers which Keepers its last wake went to, a group inbox item holds
   one envelope and every cable that queued it with the jack each leaves, a
   Join arrival keeps its origin digest, a group keeps what its members were
   woken for since its last all_idle, the state carries Keeper progress, and
   each cable's records name the definition they were made under.
   Ids are read from content, so there is no counter. Turn feedback digests
   are gone. *)
let state_version = 3
let state_file_name = "patchbay-state.json"

let state_to_yojson (st : state) : Yojson.Safe.t =
  let joins =
    Scoped_map.bindings st.join_arrivals
    |> List.map (fun ((patch_id, utility_id, subject_key), arrivals) ->
           `Assoc
             [
               ("patch_id", `String patch_id);
               ("utility_id", `String utility_id);
               ("subject_key", `String subject_key);
               ( "arrivals",
                 `List
                   (List.map
                      (fun (a : join_arrival) ->
                        `Assoc
                          [
                            ("slot", `String a.slot);
                            ("envelope", envelope_to_yojson a.envelope);
                            ("origin", `String a.origin);
                          ])
                      arrivals) );
             ])
  in
  let activity =
    Cable_map.bindings st.cable_activity
    |> List.map (fun ((patch_id, cable_id), (entry : cable_activity_entry)) ->
           `Assoc
             [
               ("patch_id", `String patch_id);
               ("cable_id", `String cable_id);
               ("subject_key", `String entry.subject_key);
               ("digest", `String entry.digest);
               ( "fired_at",
                 match entry.fired_at with
                 | None -> `Null
                 | Some ts -> `Float ts );
             ])
  in
  let definitions =
    Cable_map.bindings st.cable_definitions
    |> List.map (fun ((patch_id, cable_id), digest) ->
           `Assoc
             [
               ("patch_id", `String patch_id);
               ("cable_id", `String cable_id);
               ("digest", `String digest);
             ])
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
  let woken =
    Group_map.bindings st.group_woken
    |> List.map (fun (gid, refs) ->
           `Assoc
             [
               ("group_id", `String (Patchbay_first_class.slug_to_string gid));
               ("refs", `List (List.map payload_ref_to_yojson refs));
             ])
  in
  `Assoc
    ([
       ("version", `Int state_version);
       ("join_arrivals", `List joins);
     ]
    @ Patchbay_wake_guard.to_fields st.guard
    @ [
        ("progress", Patchbay_progress.to_yojson st.progress);
        ("cable_activity", `List activity);
        ("cable_definitions", `List definitions);
        ("group_rr_cursor", `List cursors);
        ("group_inboxes", `List inboxes);
        ("group_woken_refs", `List woken);
      ])

let state_of_yojson j =
  let ctx = "patchbay_state" in
  let* fields = expect_assoc ~ctx j in
  (* The version is read first, so an older file names its version instead
     of the first field this build no longer knows. *)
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
        ([
           "version";
           "join_arrivals";
           "progress";
           "cable_activity";
           "cable_definitions";
           "group_rr_cursor";
           "group_inboxes";
           "group_woken_refs";
         ]
        @ Patchbay_wake_guard.field_names)
      fields
  in
  let* join_rows = require_list ~ctx fields "join_arrivals" in
  let* joins = map_result_indexed decode_join_arrival_row join_rows in
  let* guard = Patchbay_wake_guard.of_fields fields in
  let* progress_json = require_field ~ctx fields "progress" in
  let* progress = Patchbay_progress.of_yojson progress_json in
  let* activity_rows = require_list ~ctx fields "cable_activity" in
  let* activity_entries =
    map_result_indexed decode_cable_activity_row activity_rows
  in
  let* definition_rows = require_list ~ctx fields "cable_definitions" in
  let* definition_entries =
    map_result_indexed decode_cable_definition_row definition_rows
  in
  let* cursor_rows = require_list ~ctx fields "group_rr_cursor" in
  let* cursors = map_result_indexed decode_cursor_row cursor_rows in
  let* inbox_rows = require_list ~ctx fields "group_inboxes" in
  let* inboxes = map_result_indexed decode_inbox_row inbox_rows in
  let* woken_rows = require_list ~ctx fields "group_woken_refs" in
  let* woken = map_result_indexed decode_woken_row woken_rows in
  let* join_arrivals =
    build_unique_scoped_map ~section:"join_arrivals" joins
  in
  let* cable_activity =
    build_unique_cable_map ~section:"cable_activity" activity_entries
  in
  let* cable_definitions =
    build_unique_cable_map ~section:"cable_definitions" definition_entries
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
  let* group_woken =
    build_unique_group_map ~section:"group_woken_refs"
      ~keep_value:(fun refs -> refs <> [])
      woken
  in
  let+ () = check_inbox_waits ~guard ~group_inboxes in
  {
    join_arrivals;
    guard;
    progress;
    cable_activity;
    cable_definitions;
    group_rr_cursor;
    group_inboxes;
    group_woken;
  }
