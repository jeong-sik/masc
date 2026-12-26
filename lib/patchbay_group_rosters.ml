module StringMap = Map.Make (String)

(* ------------------------------------------------------------------------- *)
(* Live workspace snapshots for routing                                      *)
(* ------------------------------------------------------------------------- *)

(* Whether a turn is about to open for [keeper_name] with no further event.
   A row its heartbeat follows up at once or wakes for at its tick gets a
   turn without one: right after a turn that acknowledged its rows, at the
   tick's deadline, and at the next periodic boundary at the latest. A cycle
   that is due (a wake is latched) or under way and still before its turn
   ([cycle_due]) opens a turn for any row but a carried one
   ([Keeper_keepalive_signal.carried]); a cycle whose request waits behind
   the Keeper's chat turn is under way for as long as it waits. A low row that
   is not followed up waits for the periodic boundary, so the Keeper it waits
   for is free: a [carry] cable's row is one, a reaction on the Board
   another. A channel message is low too, but it is followed up. A due cycle
   with no row to serve opens no turn either; the row its wake was sent for
   went into the turn that was running. A row the
   heartbeat cannot use ([Keeper_arrived_stimuli.usable_wake_input]: a time
   that is not finite, a malformed Task verdict) stays queued for inspection
   and opens no turn, so it does not count. Neither does a row that opens no
   turn on the Runtime of the person who owns the Keeper
   ([Keeper_person_wake]), or a channel message that no turn can take
   ([Keeper_channel_row]).

   A queue that cannot be read is taken to hold a row that opens a turn: the
   Keeper is then not handed work ahead of a member whose queue is known to
   hold none. The same goes for the messages of channel rows when the read
   fails ([Keeper_channel_row.Not_read]). *)
let turn_about_to_open ~base_path ~cycle_due ~meta keeper_name =
  let enabled = Keeper_fork_workspace.may_open_alone meta in
  let opens_a_turn = Keeper_person_wake.opens_a_turn ~keeper_name in
  let trace = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
  | Error (_ : string) -> true
  | Ok queue -> (
      let asks_for_a_turn (stimulus : Keeper_event_queue.stimulus) =
        (Keeper_arrived_stimuli.follows_up_at_once stimulus
         || Keeper_arrived_stimuli.wakes_at_tick stimulus
         || (cycle_due
             && Keeper_arrived_stimuli.usable_wake_input stimulus
             && not (Keeper_keepalive_signal.carried stimulus)))
        && opens_a_turn stimulus
        && Keeper_fork_workspace.may_wake ~base_path ~keeper:keeper_name ~trace ~enabled stimulus
      in
      match
        List.to_seq (Keeper_event_queue.to_list queue)
        |> Seq.filter asks_for_a_turn
        |> Keeper_channel_row.opening ~base_path ~keeper_name
      with
      | Keeper_channel_row.Opens | Keeper_channel_row.Not_read _ -> true
      | Keeper_channel_row.Opens_nothing -> false)

(* Whether a wake reaches [keeper_name] now and whether it is free. The
   conditions that stop a wake are the ones [Keeper_registry.wakeup_running]
   answers with ([Deferred_unregistered], [Deferred_lifecycle],
   [Deferred_not_running]); they are read here without sending the signal.
   A queue a shutdown has closed refuses the row itself, so its Keeper stands
   with the stopped ones. [about_to_open] is asked for a running Keeper with no
   open turn. *)
let member_standing ~about_to_open ~base_path keeper_name :
    Patchbay_engine.member_status =
  match
    ( Keeper_registry.get ~base_path keeper_name,
      Keeper_shutdown_intake_fence.shutdown_operation_id ~base_path
        ~keeper_name )
  with
  | None, (_ : Keeper_shutdown_types.Operation_id.t option)
  | Some (_ : Keeper_registry.registry_entry),
    Some (_ : Keeper_shutdown_types.Operation_id.t) ->
      Patchbay_engine.Member_stopped
  | Some (entry : Keeper_registry.registry_entry), None -> (
      match
        Keeper_lifecycle_admission.admit_autonomous
          (Keeper_lifecycle_admission.state ~paused:entry.meta.paused
             ~latched_reason:entry.meta.latched_reason)
      with
      | Keeper_lifecycle_admission.Autonomous_denied
          (_ : Keeper_lifecycle_admission.autonomous_denial) ->
          Patchbay_engine.Member_stopped
      | Keeper_lifecycle_admission.Autonomous_admitted -> (
          match entry.phase with
          | Keeper_state_machine.Offline
          | Keeper_state_machine.Crashed
          | Keeper_state_machine.Restarting
          | Keeper_state_machine.Draining
          | Keeper_state_machine.Paused
          | Keeper_state_machine.Stopped ->
              Patchbay_engine.Member_stopped
          | Keeper_state_machine.Running ->
              let in_turn =
                Option.is_some entry.current_turn_observation
                || Option.is_some (Atomic.get entry.current_turn_switch)
                || Atomic.get entry.waiting_for_inference
              in
              if in_turn || about_to_open entry
              then Patchbay_engine.Member_busy
              else Patchbay_engine.Member_idle))

let keeper_status ~base_path keeper_name =
  member_standing ~base_path keeper_name
    ~about_to_open:(fun (entry : Keeper_registry.registry_entry) ->
      let cycle_due =
        Keeper_wake_flag.get entry.fiber_wakeup
        || Keeper_wake_flag.get entry.cycle_before_turn
      in
      turn_about_to_open ~base_path ~cycle_due ~meta:entry.meta keeper_name)

(* A Keeper whose declaration does not read opens no turn
   ([Keeper_unified_turn_pre_dispatch.turn_profile_and_meta]), so a row in its
   queue is no work under way. A turn that was open before is. *)
let unplaced_status ~base_path keeper_name =
  member_standing ~base_path keeper_name
    ~about_to_open:(fun (_ : Keeper_registry.registry_entry) -> false)

let group_table_of (scan : Keeper_group_config.directory_scan) =
  let tbl = Hashtbl.create (max 4 (List.length scan.groups)) in
  let valid_ids =
    List.fold_left
      (fun acc (gid, res) ->
        Hashtbl.replace tbl gid res;
        match res with Ok _ -> gid :: acc | Error _ -> acc)
      [] scan.groups
    |> List.rev
  in
  (tbl, valid_ids)

(* Whether a Keeper with this owner stays a group member: the engine admits a
   Keeper by its owner and does not start one the log names no owner for, or
   whose owner is disabled. While the zone is uncertain the log decides nothing and
   the member stays. A patch with operator authority queues its wake as
   before, and the engine refuses the turn it would start, where the refusal
   is seen. Any other patch's event is withheld from every Keeper until the
   zone can be read ([receiver_of]), and the passage record says so.
   Leaving the member out would drop a broadcast without a trace. *)
let engine_admits (owner : Runtime_account_access.engine_keeper_admission) =
  match owner with
  | Runtime_account_access.Registered_operator_keeper
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Authz_uncertain ->
      true
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper ->
      false

(* The standing of a patch owner, in the reading its Keepers' owners come
   from. *)
let owner_standing_in reading owner : Patchbay_loop_laws.Recipients.standing =
  match Runtime_account_access.patch_owner_standing_of reading owner with
  | Runtime_account_access.Patch_owner_active -> Patchbay_loop_laws.Recipients.Active
  | Runtime_account_access.Patch_owner_inactive -> Patchbay_loop_laws.Recipients.Inactive
  | Runtime_account_access.Patch_owner_unread -> Patchbay_loop_laws.Recipients.Unread_owner

(* What could not be read of the groups and of the Keepers that name them. A
   group whose file did not load is not known to have no member, and a Keeper
   whose declaration did not load may name any group. *)
type members_unread = {
  groups_dir : string option;
      (* Why the groups directory was not listed. *)
  keepers_dir : string option;
  groups_read : Patchbay_first_class.slug list;
      (* The groups whose file was read. *)
  group_files : (Patchbay_first_class.slug * string) list;
  aliases : string list;
      (* Refused claims with no file of their own. Check past delivery
         without counting a second seat or inventing a sender. *)
  memberships : (string * Patchbay_first_class.slug) list;
      (* Confirmed declarations whose own group could not be read. *)
  declarations : (string * string) list;
      (* A Keeper the engine admits, and why its declaration did not load. *)
}

(* A group holds the Keepers the engine runs. A definition it does not admit,
   such as one nobody owns, is no member: a group cable hands it no work and
   a broadcast does not reach it. *)
let read_group_members ~owner_of ~base_path ~config_root :
    (Patchbay_first_class.slug * string list) list * members_unread =
  (* The scan of the group files and the match of Keepers to groups are one
     pool job. The Keeper snapshot, a pool job of its own, runs inside it. *)
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let scan = Keeper_group_config.scan_dir ~config_root in
  let group_table, valid_ids = group_table_of scan in
  let indexed, aliases, keepers_dir =
    match Keeper_types_profile.read_available_keeper_profile_snapshot ~base_path with
    | Ok snap ->
        let files, claims = List.partition (fun (name, _) ->
          Keeper_types_profile.snapshot_has_file snap name)
          (Keeper_types_profile.snapshot_declarations snap) in
        let aliases = List.filter_map (fun (name, _) ->
          if engine_admits (owner_of name) then Some name else None) claims in
        files, aliases, None
    | Error detail -> [], [], Some detail
  in
  (* Include refused file identities. A mismatched name is not proof
     that the former holder of this event has left the group. *)
  let admitted =
    List.filter (fun (name, _) -> engine_admits (owner_of name)) indexed
  in
  let by_group, declarations, memberships =
    List.fold_left
      (fun (by_group, unread, unknown) (keeper_name, declaration) ->
        match declaration with
        | Error error ->
            ( by_group,
              ( keeper_name,
                Keeper_types_profile.keeper_toml_load_error_to_string error )
              :: unread, unknown )
        | Ok (decl : Keeper_types_profile.keeper_declaration) -> (
            match
              Keeper_group_config.resolve_membership ~groups:group_table
                ~raw_group:decl.declared_group
            with
            | Keeper_group_config.Member group ->
                ( StringMap.update
                    (Patchbay_first_class.slug_to_string group.id)
                    (fun members ->
                      Some (keeper_name :: Option.value members ~default:[]))
                    by_group,
                  unread, unknown )
            | Keeper_group_config.Unreadable_group (id, _) ->
                by_group, unread, (keeper_name,id) :: unknown
            | Keeper_group_config.Missing_group id when Option.is_some scan.dir_error ->
                by_group, unread, (keeper_name,id) :: unknown
            | Keeper_group_config.No_group
            | Keeper_group_config.Missing_group _
            | Keeper_group_config.Invalid_group_reference _ ->
                by_group, unread, unknown))
      (StringMap.empty, [], []) admitted
  in
  let members =
    List.map
      (fun gid ->
        ( gid,
          Option.value ~default:[]
            (StringMap.find_opt
               (Patchbay_first_class.slug_to_string gid)
               by_group)
          |> List.sort String.compare ))
      valid_ids
  in
  let group_files =
    List.filter_map
      (fun (gid, res) ->
        match res with
        | Ok (_ : Keeper_group_config.t) -> None
        | Error error ->
            Some (gid, Keeper_group_config.read_error_to_string error))
      scan.groups
  in
  ( members,
    {
      groups_dir = scan.dir_error;
      keepers_dir;
      groups_read = valid_ids;
      group_files;
      aliases;
      memberships;
      declarations = List.rev declarations;
    } )

let load_group_members ~base_path ~config_root =
  fst
    (read_group_members
       ~owner_of:
         (Runtime_account_access.engine_keeper_admission_of
            (Runtime_account_access.read_once ()))
       ~base_path ~config_root)

(* Only a failed roster scan obscures the entire group. A declaration
   that could not be read is considered separately, after each cable's
   exclusions. An absent group cannot acquire members from that list. *)
let roster_error (unread : members_unread) group_id =
  match unread.groups_dir with
  | Some detail ->
      Some (Printf.sprintf "the groups directory was not listed: %s" detail)
  | None ->
      let same = Patchbay_first_class.equal_slug group_id in
      match List.find_opt (fun (gid, _) -> same gid) unread.group_files with
      | Some (_, detail) -> Some (Printf.sprintf "the group's file was not read: %s" detail)
      | None -> if List.exists same unread.groups_read then unread.keepers_dir else None

(* A directory error in the groups tree hides definitions, not the
   identities in the Keeper tree. Count only files naming this group
   and those whose own declaration is unread. *)
let group_scan (unread : members_unread) gid =
  let module Roles = Patchbay_loop_laws.Roles in
  let same = Patchbay_first_class.equal_slug gid in
  match roster_error unread gid with
  | None -> if List.exists same unread.groups_read then Roles.Listed else Roles.Absent
  | Some _ when Option.is_some unread.keepers_dir -> Roles.Unlisted
  | Some _ ->
      Roles.Pending (List.filter_map (fun (name, id) ->
        if same id then Some name else None) unread.memberships)

let members_unread_of (unread : members_unread) group_id =
  match roster_error unread group_id with
  | Some _ as error -> error
  | None ->
      if List.exists (Patchbay_first_class.equal_slug group_id) unread.groups_read then
        match unread.declarations with
        | (name, detail) :: _ ->
            Some (Printf.sprintf "the declaration of keeper %s was not read: %s" name detail)
        | [] -> None
      else None

(* The signal's own hearing rule selected this Keeper and this group.
   A declaration for somebody else cannot make this output possible. *)
let source_unread ~owner_of unread group keeper =
  let same = Patchbay_first_class.equal_slug group in
  let may_exist =
    Option.is_some unread.groups_dir || List.exists same unread.groups_read
    || List.exists (fun (id, _) -> same id) unread.group_files in
  may_exist &&
    (List.mem_assoc keeper unread.declarations
     || (Option.is_some unread.keepers_dir && engine_admits (owner_of keeper))
     || List.exists (fun (name, id) -> String.equal name keeper && same id)
          unread.memberships)

(* The group a cable's jack belongs to, when it is a group's. *)
let group_of_jack (jack : Patchbay_first_class.in_jack) =
  match jack.target with
  | Patchbay_first_class.Mod_group group_id -> Some group_id
  | Patchbay_first_class.Mod_keeper _
  | Patchbay_first_class.Mod_goal _
  | Patchbay_first_class.Mod_tasks
  | Patchbay_first_class.Mod_verifier
  | Patchbay_first_class.Mod_fusion _
  | Patchbay_first_class.Mod_board _
  | Patchbay_first_class.Mod_schedule _
  | Patchbay_first_class.Mod_addon _
  | Patchbay_first_class.Mod_tool _
  | Patchbay_first_class.Mod_utility _
  | Patchbay_first_class.Mod_walk _ ->
      None

(* Each group with whether a wake reaches each of its members now. *)
let rosters_of ~base_path members : Patchbay_engine.group_roster list =
  List.map
    (fun (group_id, names) ->
      {
        Patchbay_engine.group_id;
        members =
          List.map (fun name -> (name, keeper_status ~base_path name)) names;
      })
    members

let load_rosters ~base_path ~config_root =
  rosters_of ~base_path (load_group_members ~base_path ~config_root)

(* Only a cable into a group's [in.route_owner] asks who owns the subject. *)
let routes_by_owner (patches : Patchbay_toml.patch_doc list) =
  List.exists
    (fun (patch : Patchbay_toml.patch_doc) ->
      List.exists
        (fun (cable : Patchbay_signal.cable) ->
          match cable.to_jack.port with
          | Patchbay_first_class.In_group_route_owner -> true
          | Patchbay_first_class.In_keeper_inbox
          | Patchbay_first_class.In_group_dispatch_one
          | Patchbay_first_class.In_group_broadcast
          | Patchbay_first_class.In_group_quorum _
          | Patchbay_first_class.In_fusion_deliberate
          | Patchbay_first_class.In_addon_refresh
          | Patchbay_first_class.In_addon_act _
          | Patchbay_first_class.In_utility_trigger
          | Patchbay_first_class.In_walk_run
          | Patchbay_first_class.In_connector_turn
          | Patchbay_first_class.In_connector_reply
          | Patchbay_first_class.In_tool_run ->
              false)
        patch.cables)
    patches

let preload_task_owners ~(config : Workspace.config) : string StringMap.t =
  Workspace.get_tasks_safe config
  |> List.fold_left
       (fun acc (task : Masc_domain.task) ->
         match Masc_domain.task_performer_of_status task.task_status with
         | Some performer -> StringMap.add task.id performer acc
         | None -> acc)
       StringMap.empty

let make_owner_of_subject ~(task_owners : string StringMap.t) :
    subject_key:string -> string option =
  fun ~subject_key -> StringMap.find_opt subject_key task_owners
