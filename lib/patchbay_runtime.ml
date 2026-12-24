module StringMap = Map.Make (String)

(* Durable per-file locking uses File_lock_eio.with_durable_lock_observed
   (Cross_context_mutex + non-blocking flock with unbounded cooperative retry),
   so neither Eio fibers nor non-Eio callers ever hold a Stdlib.Mutex across
   yielding I/O. External effects (Keeper queue admission, lane-addon RPC, SSE) and
   workspace preloads (rosters, task owners) always run outside the lock. *)
let installed : bool Atomic.t = Atomic.make false
let active_config : Workspace.config option Atomic.t = Atomic.make None
let event_seq : int Atomic.t = Atomic.make 0

let hex_of_bytes (b : bytes) : string =
  let len = Bytes.length b in
  let buf = Buffer.create (len * 2) in
  for i = 0 to len - 1 do
    Buffer.add_string buf (Printf.sprintf "%02x" (Char.code (Bytes.get b i)))
  done;
  Buffer.contents buf

let fallback_boot_nonce () : string =
  let rng = Random.State.make_self_init () in
  let seed =
    Printf.sprintf "%d:%.9f:%d:%d" (Unix.getpid ()) (Unix.gettimeofday ())
      (Random.State.bits rng) (Random.State.bits rng)
  in
  String.sub (Agent_core_sha256.(digest_string seed |> to_hex)) 0 16

let fresh_boot_nonce () : string =
  match open_in_bin "/dev/urandom" with
  | ic -> (
      Fun.protect
        ~finally:(fun () -> close_in_noerr ic)
        (fun () ->
          let b = Bytes.create 8 in
          try
            really_input ic b 0 8;
            hex_of_bytes b
          with End_of_file | Sys_error _ -> fallback_boot_nonce ()))
  | exception Sys_error _ -> fallback_boot_nonce ()

let boot_nonce : string = fresh_boot_nonce ()

let next_event_id ~prefix =
  let n = Atomic.fetch_and_add event_seq 1 + 1 in
  Printf.sprintf "pb-%s-%s-%d" boot_nonce prefix n

let config_root_of (config : Workspace.config) =
  (Config_dir_resolver.resolve_for_base_path ~base_path:config.base_path)
    .config_root
    .path

let goal_producer_file_path ~config_root =
  Filename.concat config_root "patchbay-goal-producer.json"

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
   the Keeper's chat turn is under way for as long as it waits. A row queued
   without a wake waits for the periodic boundary, so the Keeper it waits
   for is free: a [carry] cable's row is one, a reaction on the Board
   another. A due cycle with no such row to serve opens no turn either; the
   row its wake was sent for went into the turn that was running. A row the
   heartbeat cannot use ([Keeper_arrived_stimuli.usable_wake_input]: a time
   that is not finite, a malformed Task verdict) stays queued for inspection
   and opens no turn, so it does not count. Neither does a row that opens no
   turn on the Runtime of the person who owns the Keeper
   ([Keeper_person_wake]).

   A queue that cannot be read is taken to hold a row that opens a turn: the
   Keeper is then not handed work ahead of a member whose queue is known to
   hold none. *)
let turn_about_to_open ~base_path ~cycle_due ~meta keeper_name =
  let enabled = Keeper_fork_workspace.may_open_alone meta in
  let opens_a_turn = Keeper_person_wake.opens_a_turn ~keeper_name in
  let trace = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  match Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
  | Error (_ : string) -> true
  | Ok queue ->
      List.exists
        (fun (stimulus : Keeper_event_queue.stimulus) ->
          (Keeper_arrived_stimuli.follows_up_at_once stimulus
           || Keeper_arrived_stimuli.wakes_at_tick stimulus
           || (cycle_due
               && Keeper_arrived_stimuli.usable_wake_input stimulus
               && not (Keeper_keepalive_signal.carried stimulus)))
          && opens_a_turn stimulus
          && Keeper_fork_workspace.may_wake ~base_path ~keeper:keeper_name ~trace ~enabled stimulus)
        (Keeper_event_queue.to_list queue)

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

let cable_event_id payload =
  match Keeper_event_queue.patchbay_event_of_payload payload with
  | Some (event : Keeper_event_queue.patchbay_event) -> Some event.pe_event_id
  | None ->
      Option.map
        (fun (wake : Keeper_event_queue.scheduled_wake) ->
          Patchbay_producer.schedule_tick_event_id
            ~occurrence_id:wake.occurrence_id)
        (Keeper_event_queue.scheduled_wake_of_payload payload)

type cable_turn = { turn_started_at : float; event_ids : string list }

let cable_turn (entry : Keeper_registry.registry_entry) =
  match entry.current_turn_observation with
  | None -> None
  | Some turn -> (
      match turn.wake with
      | Keeper_registry.Proactive_tick | Keeper_registry.Chat_request -> None
      | Keeper_registry.Woken payloads -> (
          match List.filter_map cable_event_id payloads with
          | [] -> None
          | _ :: _ as event_ids ->
              Some { turn_started_at = turn.started_at; event_ids }))

let cable_turns ~base_path =
  Keeper_registry.all ~base_path ()
  |> List.filter_map (fun (entry : Keeper_registry.registry_entry) ->
         Option.map (fun turn -> (entry.name, turn)) (cable_turn entry))
  |> List.sort (fun (a, (_ : cable_turn)) (b, (_ : cable_turn)) ->
         String.compare a b)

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
    | Some snap ->
        let files, claims = List.partition (fun (name, _) ->
          Keeper_types_profile.snapshot_has_file snap name)
          (Keeper_types_profile.snapshot_declarations snap) in
        let aliases = List.filter_map (fun (name, _) ->
          if engine_admits (owner_of name) then Some name else None) claims in
        files, aliases, None
    | None -> [], [], Some "the Keeper directory is unavailable"
    | exception Sys_error detail -> [], [], Some detail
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
          | Patchbay_first_class.In_connector_reply ->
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

(* ------------------------------------------------------------------------- *)
(* Effect executors                                                          *)
(* ------------------------------------------------------------------------- *)

(* The observers read [Query.patchbay] again. The frame names no cable and
   counts no effect: the reader takes both from its own read. A failed
   broadcast is counted and logged by [Workspace_dataset_event.announce]. *)
let broadcast_patchbay_updated ~effect_count:_ =
  Workspace_dataset_event.announce Workspace_dataset_event.Patchbay

(* What a routed event tells a Keeper (stages RFC §7.7). A Keeper works on
   Tasks and Goals and does not need the patch that routed the event, so the
   text names the Work, what happened to it and who did it. It names no
   cable, jack, module address, event id or digest. A Task or Goal change
   says what changed. Any other event says what happened and asks the Keeper
   to look for work. Every wake reads the same sentence.

   A signed webhook is the one event whose id is in the text: the Keeper
   reads the delivery's body by that id and has no other place to learn it. *)
type keeper_note =
  | Work_changed of { work : string; change : string }
  | Event_seen of { what : string }
  | Scheduled_work of { occurrence_id : string; message : string }

let ref_id kind (refs : Patchbay_first_class.payload_ref list) =
  List.find_map
    (fun (r : Patchbay_first_class.payload_ref) ->
      if Patchbay_first_class.equal_payload_ref_kind r.kind kind then Some r.id
      else None)
    refs

(* The Work an event is about: the Task or Goal a ref names, else the
   event's subject as it is. *)
let named_task ~refs ~subject =
  match ref_id Patchbay_first_class.Task_ref refs with
  | Some id -> "Task " ^ id
  | None -> subject

let named_goal ~refs ~subject =
  match ref_id Patchbay_first_class.Goal_ref refs with
  | Some id -> "Goal " ^ id
  | None -> subject

let named_work ~refs ~subject =
  match
    ( ref_id Patchbay_first_class.Task_ref refs,
      ref_id Patchbay_first_class.Goal_ref refs )
  with
  | Some id, (Some _ | None) -> "Task " ^ id
  | None, Some id -> "Goal " ^ id
  | None, None -> subject

let task_transition_change = function
  | Patchbay_signal.Task_claimed -> "was claimed"
  | Patchbay_signal.Task_started -> "was started"
  | Patchbay_signal.Task_done -> "was marked done"
  | Patchbay_signal.Task_cancelled -> "was cancelled"
  | Patchbay_signal.Task_released -> "was released back to todo"

let verdict_change = function
  | Patchbay_signal.Verdict_approved -> "was approved in verification"
  | Patchbay_signal.Verdict_rejected -> "was rejected in verification"

(* Only a rejection whose flaws did not shrink says so: it is the one that
   also rings [verdict_stopped]. *)
let flaw_progress_words = function
  | Some Patchbay_signal.Flaw_progress.Not_shrinking ->
      ", and its flaws did not shrink"
  | None
  | Some (Patchbay_signal.Flaw_progress.First | Patchbay_signal.Flaw_progress.Shrunk)
    ->
      ""

let goal_phase_words = function
  | Patchbay_signal.Goal_executing -> "executing"
  | Patchbay_signal.Goal_verifying -> "verifying"
  | Patchbay_signal.Goal_awaiting_confirmation -> "awaiting confirmation"
  | Patchbay_signal.Goal_completed -> "completed"
  | Patchbay_signal.Goal_dropped -> "dropped"
  | Patchbay_signal.Goal_paused -> "paused"
  | Patchbay_signal.Goal_blocked -> "blocked"

(* The tool a Keeper reads a signed webhook's body with, by its event id. *)
let webhook_evidence_tool =
  Tool_schemas_misc.misc_tool_name Tool_schemas_misc.Misc_lane_evidence

let keeper_note ~event_id ~(fact : Patchbay_signal.trigger_fact) ~refs ~subject
    ~actor =
  let by = match actor with Some actor -> " by " ^ actor | None -> "" in
  let task change =
    Work_changed { work = named_task ~refs ~subject; change = change ^ by }
  in
  let seen what = Event_seen { what } in
  match fact with
  | Patchbay_signal.Task_submitted -> task "was submitted for verification"
  | Patchbay_signal.Task_created -> task "was created"
  | Patchbay_signal.Task_transitioned transition ->
      task (task_transition_change transition)
  | Patchbay_signal.Verification_verdict { verdict; producer = _; flaw_progress }
    ->
      Work_changed
        {
          work = named_task ~refs ~subject;
          change = verdict_change verdict ^ by ^ flaw_progress_words flaw_progress;
        }
  | Patchbay_signal.Goal_phase_changed phase ->
      Work_changed
        {
          work = named_goal ~refs ~subject;
          change = "moved to " ^ goal_phase_words phase ^ by;
        }
  | Patchbay_signal.Goal_criterion_reviewed ->
      Work_changed
        {
          work = named_goal ~refs ~subject;
          change = "had its criterion reviewed" ^ by;
        }
  | Patchbay_signal.Turn_closed -> seen (subject ^ " finished a turn")
  | Patchbay_signal.Approval { moment; tool_name } ->
      let call =
        match ref_id Patchbay_first_class.Task_ref refs with
        | Some task_id ->
            Printf.sprintf "A %s call%s for Task %s" tool_name by task_id
        | None -> Printf.sprintf "A %s call%s" tool_name by
      in
      seen
        (call
        ^
        match moment with
        | Patchbay_signal.Approval_requested -> " is waiting for approval"
        | Patchbay_signal.Approval_approved -> " was approved"
        | Patchbay_signal.Approval_rejected -> " was rejected")
  | Patchbay_signal.Tool_called { tool_name } ->
      seen (Printf.sprintf "A %s call%s started" tool_name by)
  | Patchbay_signal.Tool_succeeded { tool_name } ->
      seen (Printf.sprintf "A %s call%s succeeded" tool_name by)
  | Patchbay_signal.Tool_failed { tool_name } ->
      seen (Printf.sprintf "A %s call%s failed" tool_name by)
  | Patchbay_signal.Addon_output_committed { output_id } ->
      if Lane_webhook_ingress_store.is_event_id event_id then
        seen
          (Printf.sprintf
             "Add-on output %s received a webhook. %s with webhook_event_id \
              %s reads it"
             output_id webhook_evidence_tool event_id)
      else seen (Printf.sprintf "Add-on output %s was updated" output_id)
  | Patchbay_signal.Addon_action_completed { action_id } ->
      seen
        (Printf.sprintf "Add-on action %s finished for %s" action_id
           (named_work ~refs ~subject))
  | Patchbay_signal.Schedule_tick { message; keeper_name = _ } ->
      Scheduled_work { occurrence_id = subject; message }
  | Patchbay_signal.Group_all_idle ->
      seen (Printf.sprintf "Every Keeper in group %s is idle" subject)
  | Patchbay_signal.Board_post_published ->
      seen (Printf.sprintf "Board post %s was published%s" subject by)
  | Patchbay_signal.Board_comment_published ->
      seen (Printf.sprintf "A comment was added to Board post %s%s" subject by)
  | Patchbay_signal.Board_upvoted ->
      seen (Printf.sprintf "Board post %s was upvoted%s" subject by)
  | Patchbay_signal.Fusion_settled ->
      seen
        (Printf.sprintf "A deliberation about %s settled"
           (named_work ~refs ~subject))
  | Patchbay_signal.Fusion_degraded ->
      seen
        (Printf.sprintf "A deliberation about %s ended without an answer"
           (named_work ~refs ~subject))
  | Patchbay_signal.Walk_ended ending -> (
      let work = named_work ~refs ~subject in
      match ending with
      | Patchbay_signal.Walk_answered ->
          seen (Printf.sprintf "A walk about %s answered" work)
      | Patchbay_signal.Walk_blocked reason ->
          seen
            (Printf.sprintf
               "A walk about %s ended without an answer: its reviewer blocked \
                the draft (%s)"
               work
               (Patch_walk_names.block_reason_name reason))
      | Patchbay_signal.Walk_failed failure ->
          seen
            (Printf.sprintf "A walk about %s ended without an answer: it failed (%s)"
               work
               (Patch_walk_names.failure_name failure)))
  | Patchbay_signal.Check_ended { check; ending } ->
      let started =
        match actor with
        | Some keeper -> Printf.sprintf ", started by %s," keeper
        | None -> ""
      in
      seen
        (Printf.sprintf "Check %s on %s%s %s"
           (Patchbay_first_class.slug_to_string check)
           (named_task ~refs ~subject) started
           (Keeper_check_ending.Event.text ending))
  | Patchbay_signal.Connector_message _ ->
      seen "A connector user's message opened a turn"
  | Patchbay_signal.Connector_answer _ ->
      seen "A turn's answer was about to go to a connector user"
  | Patchbay_signal.Owner_mentioned _ ->
      seen "A post in a channel called this Keeper's owner"

(* What happened, in one sentence. *)
let note_sentence = function
  | Work_changed { work; change } -> work ^ " " ^ change ^ "."
  | Event_seen { what } -> what ^ "."
  | Scheduled_work { occurrence_id; message } ->
      Printf.sprintf "Patchbay schedule occurrence %s is due. %s" occurrence_id
        message

(* A schedule's message says what to do, so nothing is added to it. *)
let keeper_note_sentence note =
  match note with
  | Work_changed _ | Scheduled_work _ -> note_sentence note
  | Event_seen _ -> note_sentence note ^ " Check whether there is work for you."

let envelope_note (envelope : Patchbay_signal.trigger_envelope) =
  keeper_note ~event_id:envelope.event_id ~fact:envelope.fact
    ~refs:envelope.refs ~subject:envelope.subject_key ~actor:envelope.actor

let named_task_ko ~refs ~subject =
  match ref_id Patchbay_first_class.Task_ref refs with
  | Some id -> "작업 " ^ id
  | None -> subject

let named_goal_ko ~refs ~subject =
  match ref_id Patchbay_first_class.Goal_ref refs with
  | Some id -> "목표 " ^ id
  | None -> subject

let named_work_ko ~refs ~subject =
  match
    ( ref_id Patchbay_first_class.Task_ref refs,
      ref_id Patchbay_first_class.Goal_ref refs )
  with
  | Some id, (Some _ | None) -> "작업 " ^ id
  | None, Some id -> "목표 " ^ id
  | None, None -> subject

let task_transition_change_ko = function
  | Patchbay_signal.Task_claimed -> "담당 지정됨"
  | Patchbay_signal.Task_started -> "시작됨"
  | Patchbay_signal.Task_done -> "완료됨"
  | Patchbay_signal.Task_cancelled -> "취소됨"
  | Patchbay_signal.Task_released -> "대기로 되돌려짐"

let verdict_change_ko = function
  | Patchbay_signal.Verdict_approved -> "검증 승인됨"
  | Patchbay_signal.Verdict_rejected -> "검증 거절됨"

let flaw_progress_words_ko = function
  | Some Patchbay_signal.Flaw_progress.Not_shrinking -> ", 결함이 줄지 않음"
  | None
  | Some
      (Patchbay_signal.Flaw_progress.First | Patchbay_signal.Flaw_progress.Shrunk)
    ->
      ""

let goal_phase_words_ko = function
  | Patchbay_signal.Goal_executing -> "진행 중"
  | Patchbay_signal.Goal_verifying -> "검증 중"
  | Patchbay_signal.Goal_awaiting_confirmation -> "최종 확인 대기"
  | Patchbay_signal.Goal_completed -> "완료"
  | Patchbay_signal.Goal_dropped -> "중단"
  | Patchbay_signal.Goal_paused -> "일시 정지"
  | Patchbay_signal.Goal_blocked -> "차단됨"

let approval_moment_words_ko = function
  | Patchbay_signal.Approval_requested -> "승인 대기 중"
  | Patchbay_signal.Approval_approved -> "승인됨"
  | Patchbay_signal.Approval_rejected -> "거절됨"

let walk_block_reason_ko = function
  | Patch_walk_laws.Private_record -> "비공개 기록 포함"
  | Patch_walk_laws.Another_person -> "다른 사용자 정보 포함"
  | Patch_walk_laws.Secret -> "비밀 정보 포함"
  | Patch_walk_laws.Internal_id -> "내부 식별자 포함"
  | Patch_walk_laws.Off_instructions -> "지시 범위 이탈"

let walk_failure_ko = function
  | Patch_walk_laws.Runtime_refused -> "실행 환경 거절"
  | Patch_walk_laws.Walk_error -> "실행 오류"
  | Patch_walk_laws.Review_runtime_refused -> "검토 실행 환경 거절"
  | Patch_walk_laws.Review_error -> "검토 오류"
  | Patch_walk_laws.Review_no_verdict -> "검토 판정 누락"
  | Patch_walk_laws.Review_many_verdicts -> "검토 판정 중복"

let check_ending_event_ko (ending : Keeper_check_ending.Event.t) =
  let steps_text steps =
    String.concat ", " (Keeper_check_ending.step_names steps)
  in
  match ending with
  | Keeper_check_ending.Event.Passed -> "통과"
  | Keeper_check_ending.Event.Failed
      { steps; progress = Keeper_check_ending.First } ->
      Printf.sprintf "실패 (%s)" (steps_text steps)
  | Keeper_check_ending.Event.Failed
      { steps; progress = Keeper_check_ending.Shrunk } ->
      Printf.sprintf "실패 (%s, 직전 실패 일부만 남음)" (steps_text steps)
  | Keeper_check_ending.Event.Failed
      { steps; progress = Keeper_check_ending.Unread } ->
      Printf.sprintf "실패 (%s, 이전 기록 확인 불가)" (steps_text steps)
  | Keeper_check_ending.Event.Stopped_by_check ->
      "중단됨 (수정으로 해결되지 않는 사유)"
  | Keeper_check_ending.Event.Not_shrinking { previous; current } ->
      Printf.sprintf "중단됨 (실패 단계가 줄지 않음: %s → %s)"
        (steps_text previous) (steps_text current)
  | Keeper_check_ending.Event.No_verdict -> "판정 없이 종료"
  | Keeper_check_ending.Event.Timed_out { limit_sec } ->
      Printf.sprintf "제한 시간 %d초 초과로 판정 없이 종료" limit_sec

let operator_note_sentence_ko (envelope : Patchbay_signal.trigger_envelope) =
  let event_id = envelope.event_id in
  let refs = envelope.refs in
  let subject = envelope.subject_key in
  let actor = envelope.actor in
  let by = match actor with Some actor -> " (" ^ actor ^ ")" | None -> "" in
  match envelope.fact with
  | Patchbay_signal.Task_submitted ->
      Printf.sprintf "%s 검증 제출됨%s." (named_task_ko ~refs ~subject) by
  | Patchbay_signal.Task_created ->
      Printf.sprintf "%s 생성됨%s." (named_task_ko ~refs ~subject) by
  | Patchbay_signal.Task_transitioned transition ->
      Printf.sprintf "%s %s%s." (named_task_ko ~refs ~subject)
        (task_transition_change_ko transition) by
  | Patchbay_signal.Verification_verdict { verdict; producer = _; flaw_progress }
    ->
      Printf.sprintf "%s %s%s%s." (named_task_ko ~refs ~subject)
        (verdict_change_ko verdict) by
        (flaw_progress_words_ko flaw_progress)
  | Patchbay_signal.Goal_phase_changed phase ->
      Printf.sprintf "%s 상태 변경: %s%s." (named_goal_ko ~refs ~subject)
        (goal_phase_words_ko phase) by
  | Patchbay_signal.Goal_criterion_reviewed ->
      Printf.sprintf "%s 성공 조건 심사됨%s." (named_goal_ko ~refs ~subject) by
  | Patchbay_signal.Turn_closed -> Printf.sprintf "%s 턴 종료." subject
  | Patchbay_signal.Approval { moment; tool_name } ->
      let call =
        match ref_id Patchbay_first_class.Task_ref refs with
        | Some task_id -> Printf.sprintf "작업 %s의 %s 호출%s" task_id tool_name by
        | None -> Printf.sprintf "%s 호출%s" tool_name by
      in
      Printf.sprintf "%s %s." call (approval_moment_words_ko moment)
  | Patchbay_signal.Tool_called { tool_name } ->
      Printf.sprintf "%s 호출 시작%s." tool_name by
  | Patchbay_signal.Tool_succeeded { tool_name } ->
      Printf.sprintf "%s 호출 성공%s." tool_name by
  | Patchbay_signal.Tool_failed { tool_name } ->
      Printf.sprintf "%s 호출 실패%s." tool_name by
  | Patchbay_signal.Addon_output_committed { output_id } ->
      if Lane_webhook_ingress_store.is_event_id event_id then
        Printf.sprintf "애드온 출력 %s 웹훅 수신 (%s, 조회 도구: %s)."
          output_id event_id webhook_evidence_tool
      else Printf.sprintf "애드온 출력 %s 갱신됨." output_id
  | Patchbay_signal.Addon_action_completed { action_id } ->
      Printf.sprintf "%s의 애드온 동작 %s 완료."
        (named_work_ko ~refs ~subject) action_id
  | Patchbay_signal.Schedule_tick { message; keeper_name = _ } ->
      if String.trim message = "" then
        Printf.sprintf "예약 실행 %s 도래." subject
      else Printf.sprintf "예약 실행 %s 도래. %s" subject message
  | Patchbay_signal.Group_all_idle ->
      Printf.sprintf "그룹 %s 전체 유휴." subject
  | Patchbay_signal.Board_post_published ->
      Printf.sprintf "게시글 %s 등록됨%s." subject by
  | Patchbay_signal.Board_comment_published ->
      Printf.sprintf "게시글 %s에 댓글 등록됨%s." subject by
  | Patchbay_signal.Board_upvoted ->
      Printf.sprintf "게시글 %s 추천됨%s." subject by
  | Patchbay_signal.Fusion_settled ->
      Printf.sprintf "%s 협의 완료." (named_work_ko ~refs ~subject)
  | Patchbay_signal.Fusion_degraded ->
      Printf.sprintf "%s 협의가 답변 없이 종료됨." (named_work_ko ~refs ~subject)
  | Patchbay_signal.Walk_ended ending -> (
      let work = named_work_ko ~refs ~subject in
      match ending with
      | Patchbay_signal.Walk_answered -> Printf.sprintf "%s 워크 답변 도착." work
      | Patchbay_signal.Walk_blocked reason ->
          Printf.sprintf "%s 워크 답변 없이 종료 (검토 차단: %s)." work
            (walk_block_reason_ko reason)
      | Patchbay_signal.Walk_failed failure ->
          Printf.sprintf "%s 워크 답변 없이 종료 (실패: %s)." work
            (walk_failure_ko failure))
  | Patchbay_signal.Check_ended { check; ending } ->
      let started =
        match actor with
        | Some keeper -> Printf.sprintf " (실행: %s)" keeper
        | None -> ""
      in
      Printf.sprintf "%s의 검사 %s%s: %s."
        (named_task_ko ~refs ~subject)
        (Patchbay_first_class.slug_to_string check)
        started
        (check_ending_event_ko ending)
  | Patchbay_signal.Connector_message _ -> "채널 요청으로 턴을 시작했어요."
  | Patchbay_signal.Connector_answer _ -> "채널에 보낼 답변이 나왔어요."
  | Patchbay_signal.Owner_mentioned _ -> "채널 글이 이 Keeper의 주인을 불렀어요."

(* ------------------------------------------------------------------------- *)
(* Keeper delivery (stages RFC §7.7)                                         *)
(* ------------------------------------------------------------------------- *)

(* The cable's wake in the Keeper side's words. The cable chose it, so the
   table that picks a wake from an input's kind and sender is not asked. *)
let keeper_wake_policy = function
  | Patchbay_first_class.Wake_steer | Patchbay_first_class.Wake_now ->
      Keeper_keepalive_signal.Now
  | Patchbay_first_class.Wake_at_tick -> Keeper_keepalive_signal.At_tick
  | Patchbay_first_class.Wake_carry -> Keeper_keepalive_signal.Carry

(* One routed event as a row of a Keeper's queue. The row's id comes from the
   event alone, so the same event delivered to that Keeper again, by another
   cable or a later pass, names the row already there. The urgency records
   the wake. The payload is the sentence and no patchbay structure, and
   [outcome] for two kinds of end: what a deliberation concluded, as the host
   that published the end read it ([Patchbay_fusion_host.emit]), and the
   reason a check run ended with ([publish_check_end]). A [steer] cable adds
   the add-on output it carried, which a running turn is shown. *)
let keeper_event_stimulus ~now ~wake ~operator_authority ~outcome
    (envelope : Patchbay_signal.trigger_envelope) : Keeper_event_queue.stimulus
    =
  let event : Keeper_event_queue.patchbay_event =
    {
      pe_event_id = envelope.event_id;
      pe_sentence = keeper_note_sentence (envelope_note envelope);
      pe_operator_summary = Some (operator_note_sentence_ko envelope);
      pe_outcome = outcome;
      pe_receiver_admitted = operator_authority;
      pe_cue =
        Option.map
          (fun (cue_installation_id, cue_output_id) ->
            {
              Keeper_event_queue.cue_installation_id;
              cue_output_id;
            })
          (Patchbay_engine.steering_output ~wake envelope);
    }
  in
  {
    post_id = Keeper_event_queue.patchbay_event_post_id event;
    urgency =
      Keeper_keepalive_signal.urgency_of_stimulus_wake_policy
        (keeper_wake_policy wake);
    arrived_at = now;
    payload = Keeper_event_queue.Patchbay_event event;
  }

(* The hint that follows a committed row. The row is durable, so a Keeper
   that is not running loses nothing: it reads the row on its next cycle, and
   an [at_tick] row a restart left wakes it at the next tick boundary. *)
let hint_keeper_wake ~base_path ~now ~keeper_name ~event_id = function
  | Keeper_keepalive_signal.Carry -> ()
  | Keeper_keepalive_signal.At_tick ->
      if Keeper_registry.is_registered ~base_path keeper_name then
        Keeper_keepalive_signal.notify_at_tick_pending ~base_path ~keeper_name
          ~now ()
  | Keeper_keepalive_signal.Now -> (
      match
        Keeper_registry.wakeup_running ~intent:Keeper_registry.Reactive_signal
          ~base_path keeper_name
      with
      | Keeper_registry.Signaled -> ()
      | Keeper_registry.Deferred_unregistered ->
          Log.Keeper.info
            "patchbay_runtime: wake deferred, keeper is not registered \
             keeper=%s event=%s"
            keeper_name event_id
      | Keeper_registry.Deferred_not_running phase ->
          Log.Keeper.info
            "patchbay_runtime: wake deferred keeper=%s phase=%s event=%s"
            keeper_name
            (Keeper_state_machine.phase_to_string phase)
            event_id
      | Keeper_registry.Deferred_lifecycle denial ->
          Log.Keeper.info
            "patchbay_runtime: wake deferred by lifecycle keeper=%s reason=%s \
             event=%s"
            keeper_name
            (Keeper_lifecycle_admission.autonomous_denial_to_wire denial)
            event_id)

(* Whose Keeper a name is, for {!Patchbay_loop_laws.Recipients.admission}. A
   person's Keeper runs on that person's Runtime, so the law admits only a
   patch with authority over it. An access state that cannot be read tells
   no person's Keeper from an operator's, so the name waits until it can. *)
let receiver_of (owner : Runtime_account_access.engine_keeper_admission) =
  match owner with
  | Runtime_account_access.Registered_operator_keeper
  | Runtime_account_access.Unregistered_keeper ->
      Patchbay_loop_laws.Recipients.Open
  | Runtime_account_access.Active_person_keeper { owner; _ } ->
      Patchbay_loop_laws.Recipients.Person (Authz_types.User_id.to_string owner)
  | Runtime_account_access.Owner_disabled _ -> Patchbay_loop_laws.Recipients.Disabled
  | Runtime_account_access.Authz_uncertain -> Patchbay_loop_laws.Recipients.Unread

let keeper_receiver keeper_name =
  receiver_of (Runtime_account_access.engine_keeper_admission keeper_name)

let keeper_receiver_in reading keeper_name =
  receiver_of (Runtime_account_access.engine_keeper_admission_of reading keeper_name)

(* A Keeper is its declaration. A failed lookup for its name settles
   absence only if the parent can still be searched. The declaration
   itself may be unreadable even though this Keeper has a durable queue. *)
module Declaration = Patchbay_loop_laws.Declaration

let keeper_declaration ~(config : Workspace.config) keeper_name =
  let path =
    Config_dir_resolver.keeper_toml_path_for_base_path
      ~base_path:config.base_path keeper_name
  in
  let detail path code =
    Printf.sprintf "stat %s: %s" path (Unix.error_message code) in
  let parent_error () =
    let dir = Filename.dirname path in
    (* Looking up the directory itself only checks its own parent.
       Resolve an entry inside it to verify search access as well. *)
    match Unix.stat (Filename.concat dir ".") with
    | (_ : Unix.stats) -> None
    | exception Unix.Unix_error (code, _, _) -> Some (detail dir code)
  in
  let file =
    match Unix.stat path with
    | stat ->
        if stat.Unix.st_kind = Unix.S_DIR then Declaration.Missing else Declaration.Found
    | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Declaration.Missing
    | exception Unix.Unix_error (code, _, _) -> Declaration.Unread (detail path code)
  in
  Declaration.classify file parent_error

let keeper_absent ~config name = Declaration.absent (keeper_declaration ~config name)

(* Why a row the admission law withholds is not delivered: the reason on the
   passage record, and the sentence in the log. *)
let withheld_because = function
  | Patchbay_loop_laws.Recipients.Operator_patch_required ->
      ( Patchbay_passage.Operator_patch_required,
        "the keeper takes rows only from operator patches and its owner's patches" )
  | Patchbay_loop_laws.Recipients.Owner_mismatch ->
      ( Patchbay_passage.Owner_mismatch,
        "the patch belongs to another person than the keeper" )
  | Patchbay_loop_laws.Recipients.Patch_owner_inactive ->
      ( Patchbay_passage.Patch_owner_inactive,
        "the person the patch belongs to is not active" )

type undelivered_cable = {
  cable_id : string;
  to_jack : Patchbay_first_class.in_jack;
  reason : Patchbay_passage.not_delivered;
}

(* What a pass asks of a row for a Keeper's inbox, in the same order: the
   verdict of the engine, then the declaration of the Keeper. *)
let undelivered_cables ~(config : Workspace.config) ~reading
    (patch : Patchbay_toml.patch_doc) =
  let verdict =
    Patchbay_toml.admission
      ~owner_standing:(owner_standing_in reading)
      ~receiver:(keeper_receiver_in reading) patch
  in
  let reason_at name =
    match verdict name with
    | Patchbay_loop_laws.Recipients.Allow (_ : bool) ->
        if keeper_absent ~config name then Some Patchbay_passage.Keeper_absent
        else None
    | Patchbay_loop_laws.Recipients.Await ->
        Some
          (if keeper_absent ~config name then Patchbay_passage.Keeper_absent
           else Patchbay_passage.Keeper_owner_unread)
    | Patchbay_loop_laws.Recipients.Withhold reason ->
        Some (fst (withheld_because reason))
  in
  List.filter_map
    (fun (cable : Patchbay_signal.cable) ->
      let to_jack = cable.to_jack in
      match to_jack.port, to_jack.target with
      | Patchbay_first_class.In_keeper_inbox, Patchbay_first_class.Mod_keeper name ->
          reason_at name
          |> Option.map (fun reason -> { cable_id = cable.id; to_jack; reason })
      | ( Patchbay_first_class.In_keeper_inbox,
          ( Patchbay_first_class.Mod_group _ | Patchbay_first_class.Mod_goal _
          | Patchbay_first_class.Mod_tasks | Patchbay_first_class.Mod_verifier
          | Patchbay_first_class.Mod_fusion _ | Patchbay_first_class.Mod_board _
          | Patchbay_first_class.Mod_schedule _ | Patchbay_first_class.Mod_addon _
          | Patchbay_first_class.Mod_tool _ | Patchbay_first_class.Mod_utility _
          | Patchbay_first_class.Mod_walk _ ) )
      | ( ( Patchbay_first_class.In_group_dispatch_one
          | Patchbay_first_class.In_group_route_owner
          | Patchbay_first_class.In_group_broadcast
          | Patchbay_first_class.In_group_quorum _
          | Patchbay_first_class.In_fusion_deliberate
          | Patchbay_first_class.In_addon_refresh
          | Patchbay_first_class.In_addon_act _
          | Patchbay_first_class.In_utility_trigger
          | Patchbay_first_class.In_walk_run
          | Patchbay_first_class.In_connector_turn
          | Patchbay_first_class.In_connector_reply ),
          (_ : Patchbay_first_class.module_addr) ) ->
          None)
    patch.cables

(* Whether a receiver's refusal holds an ordered source row for the next pass,
   or leaves a line on the passage record and lets the store move on so one
   stalled or broken target cannot block unrelated receivers behind it. *)
type refusal =
  | Await_members
  | Await_owner
  | Await_gate
  | Await_goal_links
  | Keeper_retryable of string
      (* A Keeper queue storage or reaction-ledger read failure, unreadable
         Keeper identity check, or webhook body grant write failure. *)
  | Settled of string
      (* A Keeper whose shutdown holds its intake, a Keeper not registered for
         a webhook body grant, or an Add-on refresh, Add-on act, or Fusion
         deliberation refusal (whose own host receipt owns retries once
         admitted). *)

let refusal_detail = function
  | Await_members -> "group membership is uncertain"
  | Await_owner -> "whose Keeper or patch it is could not be read"
  | Await_gate -> "a gate could not be decided"
  | Await_goal_links -> "the Task Goal links could not be read"
  | Keeper_retryable detail | Settled detail -> detail

(* What executing one effect came to: every refusal explicitly classifies
   whether a kept source holds its row for the next pass. *)
type delivery_outcome =
  | Delivery_delivered of { row_id : string option }
  | Delivery_already_held of { row_id : string }
  | Delivery_not_delivered of Patchbay_passage.not_delivered
  | Delivery_refused of refusal

let passage_outcome_of = function
  | Delivery_delivered { row_id } -> Patchbay_passage.Delivered { row_id }
  | Delivery_already_held { row_id } -> Patchbay_passage.Already_held { row_id }
  | Delivery_not_delivered reason -> Patchbay_passage.Not_delivered reason
  | Delivery_refused Await_members -> Patchbay_passage.Not_delivered Group_members_unread
  | Delivery_refused Await_owner -> Patchbay_passage.Not_delivered Keeper_owner_unread
  | Delivery_refused Await_gate -> Patchbay_passage.Not_delivered Gate_unread
  | Delivery_refused Await_goal_links -> Patchbay_passage.Not_delivered Goal_links_unread
  | Delivery_refused ((Keeper_retryable _ | Settled _) as refusal) ->
      Patchbay_passage.Refused { detail = refusal_detail refusal }

let settled_delivery_of_passage = function
  | Patchbay_passage.Delivered { row_id } -> Delivery_delivered { row_id }
  | Patchbay_passage.Already_held { row_id } ->
      Delivery_already_held { row_id }
  | Patchbay_passage.Not_delivered reason -> Delivery_not_delivered reason
  | Patchbay_passage.Refused { detail } -> Delivery_refused (Settled detail)

(* A webhook's body is read by the Keeper its connection belongs to, by the
   operator, and by a Keeper the delivery was routed to
   ([Lane_webhook_ingress_store.owned_body]). The third is written here,
   before the row, so no row names a body its Keeper holds no grant for. The
   grant names who the Keeper was when chosen, so a Keeper that takes the
   name later does not read with it. A Keeper whose owner is disabled gets
   the grant and the row, and reads the body once the owner is active again:
   its wait does not hold up the rows behind this one. An event that is not
   a webhook delivery needs none. *)
let give_webhook_body ~config ~keeper_name
    (envelope : Patchbay_signal.trigger_envelope) : (unit, refusal) result =
  match Lane_webhook_ingress_store.source_event_ids envelope with
  | [] -> Ok ()
  | (_ : string) :: (_ : string list) -> (
      match Lane_webhook_binding.keeper_recipient_at_selection keeper_name with
      | `Principal principal -> (
          try
            Lane_webhook_ingress_store.grant_keeper ~config ~keeper:keeper_name
              ~principal_at_selection:principal envelope
            |> Result.map_error (fun detail -> Keeper_retryable detail)
          with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn -> Error (Keeper_retryable (Printexc.to_string exn)))
      | `Unregistered ->
          Error
            (Settled
               "the Keeper is not registered, so nothing names who would read \
                the body")
      | `Uncertain ->
          Error (Keeper_retryable "who the Keeper is could not be read"))

let deliver_to_keeper_classified ~(config : Workspace.config) ~now ?happened_at
    ?outcome ~keeper_name ~wake ~cable_id ~operator_authority
    ?(record = fun (_ : Patchbay_passage.outcome) -> ())
    (envelope : Patchbay_signal.trigger_envelope) : delivery_outcome =
  let base_path = config.base_path in
  let not_before = Option.value happened_at ~default:now in
  let event_id = envelope.event_id in
  let answered outcome =
    record (passage_outcome_of outcome);
    outcome
  in
  let refused refusal =
    Log.Keeper.warn
      "patchbay_runtime: keeper queue refused the event keeper=%s cable=%s \
       event=%s: %s"
      keeper_name cable_id event_id (refusal_detail refusal);
    answered (Delivery_refused refusal)
  in
  match keeper_declaration ~config keeper_name with
  | Declaration.Retry detail -> refused (Keeper_retryable detail)
  | Declaration.Absent ->
      Log.Keeper.warn
        "patchbay_runtime: event not delivered, no keeper has the name \
         keeper=%s cable=%s event=%s"
        keeper_name cable_id event_id;
      answered (Delivery_not_delivered Patchbay_passage.Keeper_absent)
  | Declaration.Enqueue warning ->
    Option.iter
      (fun detail ->
        Log.Keeper.warn
          "patchbay_runtime: keeper declaration not read, the row is queued \
           keeper=%s cable=%s event=%s: %s"
          keeper_name cable_id event_id detail)
      warning;
    match give_webhook_body ~config ~keeper_name envelope with
    | Error refusal ->
        Log.Keeper.warn
          "patchbay_runtime: event not delivered, the webhook's body was not \
           given to the keeper keeper=%s cable=%s event=%s: %s"
          keeper_name cable_id event_id (refusal_detail refusal);
        answered (Delivery_refused refusal)
    | Ok () -> (
        let stimulus =
          keeper_event_stimulus ~now ~wake ~operator_authority ~outcome
            envelope
        in
        let module Intake = Keeper_registry_event_queue in
        let answer =
          try
            (* Preserve carry and tick timing. Only a direct authenticated
               webhook with an immediate wake can ask for a panel fork. *)
            let claim =
              match wake, Lane_webhook_ingress_store.source_event_ids envelope with
              | (Patchbay_first_class.Wake_now | Wake_steer), [event] ->
                Keeper_fork_workspace.offer_panel ~base_path ~keeper:keeper_name ~event
              | (Wake_now | Wake_steer | Wake_at_tick | Wake_carry), _ ->
                (fun () -> Ok None)
            in
            Intake.enqueue_or_claim_once_durable_result
              ~not_before ~base_path keeper_name ~claim stimulus
          with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn ->
              Intake.Ordinary (Stimulus_storage_error (Printexc.to_string exn))
        in
        match answer with
        | Claimed runner ->
            Keeper_fork_runner.signal runner;
            answered (Delivery_delivered { row_id = Some stimulus.post_id })
        | Ordinary Stimulus_enqueued ->
            Log.Keeper.debug
              "patchbay_runtime: event queued keeper=%s cable=%s event=%s wake=%s"
              keeper_name cable_id event_id
              (Patchbay_first_class.wake_mode_to_string wake);
            (* The row is in the queue, so the answer is recorded before the wake,
               which a cancellation of the routing can still stop. *)
            let delivered =
              answered (Delivery_delivered { row_id = Some stimulus.post_id })
            in
            (try
               hint_keeper_wake ~base_path ~now ~keeper_name ~event_id
                 (keeper_wake_policy wake)
             with
            | Eio.Cancel.Cancelled _ as exn -> raise exn
            | exn ->
                Log.Keeper.warn
                  "patchbay_runtime: wake hint failed after the row was queued \
                   keeper=%s cable=%s event=%s: %s"
                  keeper_name cable_id event_id (Printexc.to_string exn));
            delivered
        | Ordinary Stimulus_already_present ->
            (* The Keeper's queue, a fork, or an earlier turn took the event. The
               row there keeps the wake it came with. *)
            Log.Keeper.debug
              "patchbay_runtime: event already delivered keeper=%s cable=%s \
               event=%s"
              keeper_name cable_id event_id;
            answered (Delivery_already_held { row_id = stimulus.post_id })
        | Ordinary (Stimulus_shutdown_reserved operation_id) ->
            refused
              (Settled
                 (Keeper_registry_event_queue.shutdown_reserved_detail
                    operation_id))
        | Ordinary (Stimulus_storage_error detail) ->
            refused (Keeper_retryable detail))

let deliver_to_keeper ~config ~now ?happened_at ?outcome ~keeper_name ~wake
    ~cable_id ~operator_authority ?record envelope : Patchbay_passage.outcome =
  deliver_to_keeper_classified ~config ~now ?happened_at ?outcome ~keeper_name
    ~wake ~cable_id ~operator_authority ?record envelope
  |> passage_outcome_of

let trigger_addon_refresh ~(config : Workspace.config) ~run_id ~installation_id
    ~cable_id : Patchbay_passage.outcome =
  try
    match
      Lane_addon_runtime.dispatch ~caller:"patchbay_runtime"
        ~access:Lane_addon_sources.Operator_configuration ~config
        ~operation:Lane_addon_runtime.Inspect (`Assoc [])
    with
    | Error err ->
        let detail = Lane_addon_runtime.error_to_string err in
        Log.Keeper.info
          "patchbay_runtime: addon refresh inspect skipped cable=%s %s/%s: %s"
          cable_id run_id installation_id detail;
        Patchbay_passage.Refused { detail }
    | Ok snap_json -> (
        match
          Patchbay_addon_chain.resolve_live_instances ~run_id ~installation_id
            snap_json
        with
        | Error detail ->
            Log.Keeper.warn
              "patchbay_runtime: addon refresh inspect unreadable cable=%s \
               %s/%s: %s"
              cable_id run_id installation_id detail;
            Patchbay_passage.Refused { detail }
        | Ok [] ->
            Log.Keeper.info
              "patchbay_runtime: addon refresh target not live cable=%s %s/%s"
              cable_id run_id installation_id;
            Lane_addon_runtime.notify_activity ~config
              ~activity:Lane_addon_sources.Tool_completed;
            Patchbay_passage.Not_delivered Patchbay_passage.Addon_not_live
        | Ok ids -> (
            let failures =
              List.filter_map
                (fun instance_id ->
                  match
                    Lane_addon_runtime.dispatch ~caller:"patchbay_runtime"
                      ~access:Lane_addon_sources.Operator_configuration ~config
                      ~operation:Lane_addon_runtime.Observe
                      (`Assoc [ ("instance_id", `String instance_id) ])
                  with
                  | Ok _ -> None
                  | Error err ->
                      let detail = Lane_addon_runtime.error_to_string err in
                      Log.Keeper.warn
                        "patchbay_runtime: addon refresh observe failed \
                         cable=%s instance=%s: %s"
                        cable_id instance_id detail;
                      Some (Printf.sprintf "instance %s: %s" instance_id detail))
                ids
            in
            match failures with
            | [] -> Patchbay_passage.Delivered { row_id = None }
            | _ :: _ ->
                Patchbay_passage.Refused
                  {
                    detail =
                      Printf.sprintf "%d of %d observes failed: %s"
                        (List.length failures) (List.length ids)
                        (String.concat "; " failures);
                  }))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      let detail = Printexc.to_string exn in
      Log.Keeper.warn
        "patchbay_runtime: addon refresh raised cable=%s %s/%s: %s" cable_id
        run_id installation_id detail;
      Patchbay_passage.Refused { detail }

(* Runs [f] where a cancellation of the calling fiber does not stop it. *)
let uncancelled f =
  match Fs_compat.execution_context () with
  | Fs_compat.Eio_fiber -> Eio.Cancel.protect f
  | Fs_compat.Non_eio -> f ()

(* One line of the passage record. The delivery it describes has already
   happened or been withheld, so the line is written even while the routing
   is being cancelled, and a line that cannot be written is logged and
   changes nothing else. *)
let record_passage ~(config : Workspace.config) ~now ~patch_id ~cable_id ~ends
    ~(envelope : Patchbay_signal.trigger_envelope) ~receiver outcome =
  match
    uncancelled (fun () ->
        Patchbay_passage_store.append ~masc_root:(Workspace.masc_dir config)
          {
            Patchbay_passage.at = now;
            patch_id;
            cable_id;
            ends;
            envelope;
            receiver;
            outcome;
          })
  with
  | Ok () -> ()
  | Error detail ->
      Log.Keeper.warn
        "patchbay_runtime: passage line not written patch=%s cable=%s \
         event=%s: %s"
        patch_id cable_id envelope.event_id detail

(* The cables that merged into one wake carried the same event to the same
   Keeper, so each gets the line of the one delivery. *)
let record_wake ~config ~now ~keeper_name ~wake ~patch_id ~cable_id ~ends
    ~also_via ~envelope outcome =
  let receiver = Patchbay_passage.Keeper { name = keeper_name; wake } in
  record_passage ~config ~now ~patch_id ~cable_id ~ends ~envelope ~receiver
    outcome;
  List.iter
    (fun (via : Patchbay_engine.cable_ref) ->
      record_passage ~config ~now ~patch_id:via.ref_patch_id
        ~cable_id:via.ref_cable_id ~ends:via.ref_ends ~envelope ~receiver
        outcome)
    also_via

(* What a host publishes when the work a cable started ends ([emit_for_host]).
   [happened_at] is when it ended, as the host's receipt recorded it.
   [outcome] is what a deliberation concluded, for the Keepers a cable tells
   of its end. *)
type host_emit =
  happened_at:float ->
  outcome:string option ->
  Patchbay_signal.trigger_envelope ->
  (unit, string) result

let execute_effect ~(config : Workspace.config) ~now ?happened_at ?outcome
    ~(emit : host_emit) ~walk_exits ~members_unread
    (effect_ : Patchbay_engine.dispatched_effect) : delivery_outcome =
  let line ~patch_id ~cable_id ~ends ~envelope ~receiver outcome =
    record_passage ~config ~now ~patch_id ~cable_id ~ends ~envelope ~receiver
      (passage_outcome_of outcome);
    outcome
  in
  match effect_ with
  | Patchbay_engine.Wake_keeper
      { keeper_name
      ; wake
      ; envelope
      ; patch_id
      ; cable_id
      ; ends
      ; also_via
      ; operator_authority
      } ->
      deliver_to_keeper_classified ~config ~now ?happened_at ?outcome
        ~keeper_name ~wake ~cable_id ~operator_authority
        ~record:
          (record_wake ~config ~now ~keeper_name ~wake ~patch_id ~cable_id
             ~ends ~also_via ~envelope)
        envelope
  | Patchbay_engine.Withheld_from_keeper
      { keeper_name; patch_id; cable_id; ends; wake; envelope; held } ->
      let withheld reason detail =
        Log.Keeper.info
          "patchbay_runtime: event withheld, %s keeper=%s patch=%s cable=%s \
           event=%s"
          detail keeper_name patch_id cable_id envelope.event_id;
        Delivery_not_delivered reason
      in
      let decision =
        match held with
        | Patchbay_engine.Awaits_reading when keeper_absent ~config keeper_name ->
            Delivery_not_delivered Patchbay_passage.Keeper_absent
        | Patchbay_engine.Awaits_reading ->
            Log.Keeper.warn
              "patchbay_runtime: event withheld, the authorization records \
               that say whose Keeper or patch it is could not be read \
               keeper=%s patch=%s cable=%s event=%s"
              keeper_name patch_id cable_id envelope.event_id;
            Delivery_refused Await_owner
        | Patchbay_engine.Withheld reason ->
            let reason, detail = withheld_because reason in
            withheld reason detail
      in
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Keeper { name = keeper_name; wake })
        decision
  | Patchbay_engine.Withheld_goal_links_unread
      { patch_id; cable_id; ends; envelope } ->
      Log.Keeper.info
        "patchbay_runtime: event withheld, the cable asks for a Goal pointer \
         and the Task's Goal links were not read patch=%s cable=%s event=%s"
        patch_id cable_id envelope.event_id;
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Delivery_refused Await_goal_links)
  | Patchbay_engine.Withheld_delivery_unread { patch_id; cable_id; ends; envelope; gap } ->
      let refusal = match gap with
        | Delivery_history -> Keeper_retryable "a group member's prior delivery is uncertain"
        | Sending_group ->
            Log.Keeper.warn
              "patchbay_runtime: unknown sending membership at %s patch=%s cable=%s event=%s"
              (Patchbay_first_class.out_jack_to_string ends.from_end)
              patch_id cable_id envelope.event_id;
            Await_members
        | Membership ->
            let detail = Option.bind (group_of_jack ends.to_end) members_unread
              |> Option.value ~default:"Keeper admission unknown" in
            Log.Keeper.warn
              "patchbay_runtime: incomplete group patch=%s cable=%s event=%s: %s"
              patch_id cable_id envelope.event_id detail;
            Await_members
      in
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end) (Delivery_refused refusal)
  | Patchbay_engine.Withheld_no_member { patch_id; cable_id; ends; envelope } ->
      Log.Keeper.info
        "patchbay_runtime: event withheld, the group has no member patch=%s cable=%s event=%s"
        patch_id cable_id envelope.event_id;
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Delivery_not_delivered Patchbay_passage.No_group_member)
  | Patchbay_engine.Withheld_quorum_short
      { patch_id; cable_id; ends; required; available; envelope } ->
      Log.Keeper.info
        "patchbay_runtime: the quorum asks for %d members and the group has %d eligible patch=%s cable=%s event=%s"
        required available patch_id cable_id envelope.event_id;
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Delivery_not_delivered Patchbay_passage.Quorum_short)
  | Patchbay_engine.Withheld_gate_unread { patch_id; cable_id; ends; envelope }
    ->
      Log.Keeper.info
        "patchbay_runtime: event withheld, the cable's condition was not \
         decided patch=%s cable=%s event=%s"
        patch_id cable_id envelope.event_id;
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Delivery_refused Await_gate)
  (* A condition that is shut and an event that went on through a Gate or a
     Switch are what the patch asks for. The record keeps them; the log does
     not. *)
  | Patchbay_engine.Withheld_gate_shut { patch_id; cable_id; ends; envelope }
    ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Delivery_not_delivered Patchbay_passage.Gate_shut)
  | Patchbay_engine.Passed_on { patch_id; cable_id; ends; envelope } ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Cable_end ends.to_end)
        (Delivery_delivered { row_id = None })
  | Patchbay_engine.Withheld_loop { patch_id; cable_id; ends; held; envelope }
    ->
      Log.Keeper.info
        "patchbay_runtime: event withheld, the delivery would close a loop \
         that turns with no Keeper choosing a step patch=%s cable=%s event=%s"
        patch_id cable_id envelope.event_id;
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:
          (match held with
           | Patchbay_engine.Loop_wake { keeper_name; wake } ->
               Patchbay_passage.Keeper { name = keeper_name; wake }
           | Patchbay_engine.Loop_act { run_id; installation_id; action_id } ->
               Patchbay_passage.Addon_act { run_id; installation_id; action_id }
           | Patchbay_engine.Loop_refresh { run_id; installation_id } ->
               Patchbay_passage.Addon_refresh { run_id; installation_id }
           | Patchbay_engine.Loop_walk { walk_id } ->
               Patchbay_passage.Walk { walk_id })
        (Delivery_not_delivered Patchbay_passage.Self_running_loop)
  | Patchbay_engine.Trigger_addon_refresh
      { patch_id; run_id; installation_id; envelope; cable_id; ends } ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Addon_refresh { run_id; installation_id })
        (settled_delivery_of_passage
           (trigger_addon_refresh ~config ~run_id ~installation_id ~cable_id))
  | Patchbay_engine.Trigger_addon_act
      { patch_id
      ; authority = Patchbay_engine.Operator_declared
      ; run_id
      ; installation_id
      ; action_id
      ; subject_key
      ; revision_digest
      ; request_id
      ; envelope
      ; cable_id
      ; ends
      } ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:
          (Patchbay_passage.Addon_act { run_id; installation_id; action_id })
        (settled_delivery_of_passage
           (Patchbay_addon_host.dispatch_act ~config ~emit:(emit ~outcome:None)
              ~event:envelope
              { Patchbay_addon_driver.request_id
              ; patch_id
              ; cable_id
              ; run_id
              ; installation_id
              ; action_id
              ; subject_key
              ; input_revision_digest = revision_digest
              ; source_event_id = envelope.event_id
              ; refs = envelope.refs
              }))
  | Patchbay_engine.Trigger_fusion_deliberate
      { patch_id
      ; authority = Patchbay_engine.Operator_declared
      ; preset
      ; graph
      ; subject_key = (_ : string)
      ; envelope
      ; cable_id
      ; ends
      } ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Fusion { preset })
        (settled_delivery_of_passage
           (Patchbay_fusion_host.dispatch_deliberate
              ~ground:(fun () -> Patchbay_fusion_host.live_ground ~config)
              ~config
              ~emit:(fun ~happened_at ~outcome envelope ->
                emit ~happened_at ~outcome:(Some outcome) envelope)
              ~headline:(note_sentence (envelope_note envelope))
              ~patch_id ~cable_id ~preset ~graph envelope))
  | Patchbay_engine.Trigger_patch_walk
      { patch_id
      ; authority = Patchbay_engine.Operator_declared
      ; walk
      ; reviewer
      ; envelope
      ; cable_id
      ; ends
      } ->
      line ~patch_id ~cable_id ~ends ~envelope
        ~receiver:(Patchbay_passage.Walk { walk_id = walk.id })
        (settled_delivery_of_passage
           (Patchbay_walk_host.dispatch_run
              ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
              ~config ~exits:walk_exits
              ~headline:(note_sentence (envelope_note envelope))
              ~patch_id ~walk ~reviewer envelope))

(* Runs the effects of one routing step in order, tells the screens, and
   answers each effect with what became of it. A delivery that is cancelled
   leaves the lines already added as they are, so the screens are told on
   that way out too. *)
let execute_effects ~config ~now ?happened_at ?outcome ~emit ~walk_exits
    ~members_unread ~announce effects =
  match
    List.fold_left
      (fun answered effect_ ->
        ( effect_,
          execute_effect ~config ~now ?happened_at ?outcome ~emit ~walk_exits
            ~members_unread effect_ )
        :: answered)
      [] effects
  with
  | answered ->
      announce ();
      List.rev answered
  | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      uncancelled announce;
      Printexc.raise_with_backtrace exn backtrace

(* What a condition answers as things stand in one routing pass. A record a
   condition asks about is read once, the first time one asks: most patches
   hold no condition. A record that does not read leaves the condition
   unread. It is not taken for shut, and not for open. *)
let gate_reader ~(config : Workspace.config) ~groups =
  let module Cable = Patchbay_loop_laws.Cable in
  let module Roles = Patchbay_loop_laws.Roles in
  let once read =
    let held = ref None in
    fun () ->
      match !held with
      | Some answer -> answer
      | None ->
          let answer = read () in
          held := Some answer;
          answer
  in
  let goals =
    once (fun () ->
        Goal_store.list_goals_result config ()
        |> Result.map_error Goal_store.unavailable_to_string)
  in
  let approvals_clear =
    once (fun () ->
        match
          Keeper_approval_queue.list_pending_entries_with_read_errors_for_workspace
            ~base_path:config.base_path
        with
        | Ok ([], []) -> Ok true
        | Ok (_ :: _, []) -> Ok false
        | Ok (_, _ :: _) -> Error "some pending approvals were not read"
        | Error (_ : Keeper_approval_queue_result.storage_error) ->
            Error "the approval queue was not read")
  in
  let reading opens =
    if opens then Patchbay_engine.Gate_opens else Patchbay_engine.Gate_shuts
  in
  let unread ~what detail =
    Log.Keeper.warn "patchbay_runtime: a condition was not decided, %s: %s"
      what detail;
    Patchbay_engine.Gate_unread
  in
  let rec read ~assuming = function
    | Patchbay_signal.Gate_const opens -> reading opens
    | Patchbay_signal.Gate_goal_phase_is { goal_id; phase } -> (
        match goals () with
        | Error detail -> unread ~what:"the Goals were not read" detail
        | Ok goals -> (
            match
              List.find_opt
                (fun (goal : Goal_store.goal) -> String.equal goal.id goal_id)
                goals
            with
            | None -> Patchbay_engine.Gate_shuts
            | Some goal ->
                reading
                  (Patchbay_signal.equal_goal_phase phase
                     (Patchbay_goal_source.signal_phase
                        (Goal_phase.kind goal.phase)))))
    | Patchbay_signal.Gate_group_has_idle group_id ->
        let rosters, members_unread, group_scan, unread_members = Lazy.force groups in
        let idle = List.exists
          (fun (roster : Patchbay_engine.group_roster) ->
            Patchbay_first_class.equal_slug roster.group_id group_id
            && List.exists (fun (_, status) -> status = Patchbay_engine.Member_idle)
                 roster.members)
          rosters in
        let reserved = Roles.reserve Patchbay_first_class.equal_slug group_id assuming in
        (match Roles.idle String.equal idle reserved (group_scan group_id) unread_members with
         | Cable.Gate_unread ->
             let detail = Option.value (members_unread group_id)
                 ~default:"incomplete Keeper listing" in
             unread ~what:(Printf.sprintf "the members of group %s are not known"
               (Patchbay_first_class.slug_to_string group_id)) detail
         | (Gate_opens | Gate_shuts) as result -> result)
    | Patchbay_signal.Gate_approval_clear -> (
        match approvals_clear () with
        | Ok clear -> reading clear
        | Error detail -> unread ~what:"the approvals that wait" detail)
    | Patchbay_signal.Gate_all conditions ->
        (* One shut condition shuts the whole, whatever the others say. With
           none shut, one unread condition leaves the whole unread. *)
        let rec all answer = function
          | [] -> answer
          | condition :: rest ->
              match Cable.both answer (read ~assuming condition) with
              | Cable.Gate_shuts -> Cable.Gate_shuts
              | (Gate_opens | Gate_unread) as next -> all next rest
        in
        all Cable.Gate_opens conditions
    | Patchbay_signal.Gate_not condition -> Cable.invert (read ~assuming condition)
  in
  read

(* ------------------------------------------------------------------------- *)
(* Public routing entrypoints                                                *)
(* ------------------------------------------------------------------------- *)

(* Who owns the routed envelope's subject, for a cable into a group's
   [route_owner] jack. *)
type subject_owner =
  | Owner_in_backlog
      (** The performer the backlog names when routing runs. *)
  | Owner_at_event of string option
      (** The performer the event itself names: a Task move's, as the move
          committed it. [None] when it names none. *)

(* The patches a routing pass reads. [unread] names each patch folder or file
   that could not be read. It is not an empty rack: any cable may be in it.
   A file that was read and refused has a definite meaning and is not in
   [unread]. A pass whose source keeps its event routes nothing while a patch
   is unread ([kept_pass]). *)
type patches_read = {
  enabled : Patchbay_toml.patch_doc list;
  unread : string list;
}

let read_patches ~config_root =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let scan = Patchbay_toml.scan_dir ~config_root in
  let unread =
    List.filter_map
      (fun (row : Patchbay_toml.refused_patch) ->
        match row.reason with
        | Patchbay_toml.Refused_dir_error | Patchbay_toml.Refused_io_error ->
            Some (row.id_or_file ^ ": " ^ row.detail)
        | Patchbay_toml.Refused_invalid_filename
        | Patchbay_toml.Refused_not_regular_file
        | Patchbay_toml.Refused_invalid_toml
        | Patchbay_toml.Refused_invalid_schema
        | Patchbay_toml.Refused_invalid_graph
        | Patchbay_toml.Refused_walk_law
        | Patchbay_toml.Refused_duplicate_id ->
            None)
      scan.refused_patches
  in
  {
    enabled =
      List.filter
        (fun (p : Patchbay_toml.patch_doc) -> p.enabled)
        scan.active_patches;
    unread;
  }

let patches_unread_detail unread =
  "the patches could not be read: " ^ String.concat "; " unread

(* Probe the queue, transition outbox, panel fork and reaction ledger
   once per eligible Keeper. Only a durable queue read can see a turn
   that removed the pending row but has yet to publish its receipt.
   The intake transaction rechecks its own recipient under the same
   owner lock. An unread record may block a new recipient. *)
let prior_delivery ~(config : Workspace.config) ~not_before
    (envelope : Patchbay_signal.trigger_envelope) =
  let base_path = config.base_path in
  (* The row a delivery of this event would write: its id and kind are what
     the Keeper's record is asked for. Wake, authority and wording are not
     part of either. *)
  let row =
    keeper_event_stimulus ~now:not_before
      ~wake:Patchbay_first_class.Wake_carry ~operator_authority:false
      ~outcome:None envelope
  in
  let unread ~keeper_name ~what detail =
    Log.Keeper.warn
      "patchbay_runtime: whether the keeper took the event was not read \
       keeper=%s event=%s %s: %s"
      keeper_name envelope.event_id what detail;
    Patchbay_engine.Receipt_unread
  in
  let read keeper_name =
    match Keeper_registry_event_queue.prior_delivery_result
        ~not_before ~base_path keeper_name row with
    | Ok true -> Patchbay_engine.Receipt_found
    | Ok false -> Patchbay_engine.Receipt_absent
    | Error detail -> unread ~keeper_name ~what:"delivery" detail
  in
  let answers = Hashtbl.create 4 in
  fun keeper_name ->
    match Hashtbl.find_opt answers keeper_name with
    | Some answer -> answer
    | None ->
        let answer =
          try read keeper_name with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn -> unread ~keeper_name ~what:"record" (Printexc.to_string exn)
        in
        Hashtbl.replace answers keeper_name answer;
        answer

(* One routing pass in two steps: what the engine names for the event as
   things stand, and running some of it. The first step only reads. The
   second writes the rows and the lines, and uses what the first read. *)
type pass = {
  passed_at : float;
  unread : string list;
      (* The patch folder or files that could not be read
         ([patches_read]). *)
  receiver : string -> string Patchbay_loop_laws.Recipients.receiver;
      (* Whose Keeper a name is, in the reading the effects were chosen
         with. *)
  effects : Patchbay_engine.dispatched_effect list;
  run :
    Patchbay_engine.dispatched_effect list ->
    (Patchbay_engine.dispatched_effect * delivery_outcome) list;
}

(* What the source of a kept row does with the row when a receiver refused
   its event. *)
module Source = Patchbay_loop_laws.Source

type on_refusal = Source.policy =
  | Keep_every_refusal
      (* The source hands the row over again on any refusal, including a
         Keeper shutdown fence. For a row that is for one Keeper alone:
         nothing else waits behind it. *)
  | Keep_retryable
      (* A retryable Keeper delivery failure (queue storage or reaction-ledger
         read failure, uncertain membership or Keeper identity, webhook body grant write
         failure) keeps the row in its source so the next pass delivers it. A
         settled refusal (a Keeper whose shutdown holds its intake, a Keeper
         not registered for a webhook body grant, or an Add-on refresh, Add-on
         act, Fusion deliberation or walk refusal) leaves a line in the passage
         record and lets the ordered store move on so other receivers are not
         held behind it, except during the server's own shutdown when every
         receiver refuses and the next start routes the row again. *)

type keep_reason =
  | Kept_server_stopping of string
  | Kept_receiver_refused of string

type kept_row = Row_done | Row_kept of keep_reason

let server_stopping =
  "the server is shutting down, so the row stays for the next start"

let after_pass ~on_refusal routed =
  let report = function
    | Delivery_refused ((Keeper_retryable _ | Await_owner | Await_members | Await_gate | Await_goal_links) as why) ->
        Source.Retry why
    | Delivery_refused (Settled _ as why) -> Source.Final why
    | Delivery_delivered _ | Delivery_already_held _ | Delivery_not_delivered _ ->
        Source.Clear
  in
  let result =
    List.fold_left
      (fun held ((_ : Patchbay_engine.dispatched_effect), outcome) ->
        Source.combine held (report outcome))
      Source.Clear routed
  in
  match Source.after on_refusal Shutdown.is_shutting_down_global result with
  | Advance -> Row_done
  | Keep reason ->
      Row_kept (Kept_receiver_refused
        ("a receiver refused the event: " ^ refusal_detail reason))
  | Stopping reason ->
      Row_kept (Kept_server_stopping
        (server_stopping ^ "; a receiver refused the event: " ^ refusal_detail reason))

(* A routing pass for an event whose source keeps it until the pass answers
   [Ok]: the Task outbox, a webhook's store, the scheduler, a host's receipt.
   The source hands it over again after an [Error]. A Keeper queue takes an
   event id once and an add-on act, a deliberation or a walk its request once, and
   the pass looks for an earlier delivery from the day the event happened
   on, so the second pass adds no row to a receiver the first one reached.
   An add-on refresh reads again, and the passage record gains a line for
   each pass. While a patch is unread the pass routes nothing, so no cable in
   it misses the event. A pass that raised is an [Error], and it may have
   reached some receivers before it raised. An event that arrives while the
   server shuts down is an [Error] too, and nothing is routed then. *)
let whole_pass (plan : unit -> pass) =
  if Shutdown.is_shutting_down_global () then Error server_stopping
  else
    match
      let pass = plan () in
      match pass.unread with
      | _ :: _ as unread -> Error (patches_unread_detail unread)
      | [] -> Ok (pass.run pass.effects)
    with
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> Error (Printexc.to_string exn)
    | answer -> answer

let kept_pass_outcomes ~on_refusal plan =
  match whole_pass plan with
  | Error held -> Error held
  | Ok routed -> (
      match after_pass ~on_refusal routed with
      | Row_kept (Kept_server_stopping why | Kept_receiver_refused why) ->
          Error why
      | Row_done -> Ok (List.map snd routed))

let kept_pass ~on_refusal plan =
  Result.map
    (fun (_ : delivery_outcome list) -> ())
    (kept_pass_outcomes ~on_refusal plan)

(* Whether the receiver has a row for the event, added now or by an earlier
   pass. *)
let left_a_row = function
  | Delivery_delivered { row_id = Some (_ : string) }
  | Delivery_already_held { row_id = (_ : string) } ->
      true
  | Delivery_delivered { row_id = None }
  | Delivery_not_delivered (_ : Patchbay_passage.not_delivered)
  | Delivery_refused (_ : refusal) ->
      false

(* A line for an event that went on through a Gate or a Switch says
   delivered, and no receiver has it yet. *)
let reaches_a_receiver = function
  | Patchbay_engine.Passed_on _ -> false
  | Patchbay_engine.Wake_keeper _
  | Patchbay_engine.Withheld_from_keeper _
  | Patchbay_engine.Withheld_goal_links_unread _
  | Patchbay_engine.Withheld_delivery_unread _
  | Patchbay_engine.Withheld_no_member _
  | Patchbay_engine.Withheld_loop _
  | Patchbay_engine.Withheld_quorum_short _
  | Patchbay_engine.Withheld_gate_unread _
  | Patchbay_engine.Withheld_gate_shut _
  | Patchbay_engine.Trigger_addon_refresh _
  | Patchbay_engine.Trigger_addon_act _
  | Patchbay_engine.Trigger_fusion_deliberate _
  | Patchbay_engine.Trigger_patch_walk _ ->
      true

(* What one cable of a walk's end came to, read from the whole step: past a
   Gate or a Switch the line names the last cable, so every cable the event
   could go on through is this one's. A receiver that has to be asked again
   keeps the cable waiting, whatever the others on its way answered: one that
   took the event finds it held the next time. A cable whose filter, Gate or
   Switch let nothing through reached nobody. *)
let walk_send_result ~patch routed cable_id =
  let way =
    match patch with
    | None -> []
    | Some patch -> Patchbay_engine.onward_cables ~patch cable_id
  in
  let on_way =
    List.filter
      (fun (effect_, (_ : delivery_outcome)) ->
        List.exists
          (fun id -> List.exists (String.equal id) way)
          (Patchbay_engine.effect_cables effect_))
      routed
  in
  match after_pass ~on_refusal:Keep_retryable on_way with
  | Row_kept (Kept_server_stopping _ | Kept_receiver_refused _) ->
      Patch_walk_laws.Send_retry_later
  | Row_done ->
      let answered wanted =
        List.exists
          (fun (effect_, outcome) ->
            reaches_a_receiver effect_ && wanted outcome)
          on_way
      in
      if
        answered (function
          | Delivery_delivered _ -> true
          | Delivery_already_held _ | Delivery_not_delivered _
          | Delivery_refused _ ->
              false)
      then Patch_walk_laws.Send_accepted
      else if
        answered (function
          | Delivery_already_held _ -> true
          | Delivery_delivered _ | Delivery_not_delivered _
          | Delivery_refused _ ->
              false)
      then Patch_walk_laws.Send_already_accepted
      else Patch_walk_laws.Send_refused

(* Which cables a pass starts from. [Every_cable] is every cable of the
   patches as they stand when the pass starts. A walk's end goes only through
   cables of the patch that declares the walk, in the patches its host
   read. *)
type via =
  | Every_cable
  | Walk_cables of {
      patches : patches_read;
      patch_id : string;
      cable_ids : string list;
    }

let rec plan ~(config : Workspace.config) ?now ?happened_at ?goal_links
    ?outcome ?(via = Every_cable) ~subject_owner
    (envelope : Patchbay_signal.trigger_envelope) : pass =
  let config_root = config_root_of config in
  let { enabled = enabled_patches; unread = patches_unread }, step =
    match via with
    | Every_cable -> (read_patches ~config_root, Patchbay_engine.step_trigger)
    | Walk_cables { patches; patch_id; cable_ids } ->
        (patches, Patchbay_engine.step_walk_end ~patch_id ~cable_ids)
  in
  let now = match now with Some t -> t | None -> Time_compat.now () in
  (* A pass runs for every tool call that settles, and most patches listen to
     no tool. The rosters are read only for an event some cable can hear. *)
  if not (Patchbay_engine.some_port_hears ~patches:enabled_patches envelope)
  then
      {
        passed_at = now;
        unread = patches_unread;
        receiver = keeper_receiver;
        effects = [];
        run = (fun (_ : Patchbay_engine.dispatched_effect list) -> []);
      }
  else
      (* One reading of the authorization records for the step: who is a
         group's member, whose Keeper each one is, the standing of each patch
         owner and the reason the passage record gives come from the same
         records. *)
      let reading = Runtime_account_access.read_once () in
      let owner_of = Runtime_account_access.engine_keeper_admission_of reading in
      let receiver keeper_name = receiver_of (owner_of keeper_name) in
      let members, unread =
        read_group_members ~owner_of ~base_path:config.base_path ~config_root
      in
      let rosters = rosters_of ~base_path:config.base_path members in
      let owner_of_subject =
        match subject_owner with
        | Owner_at_event owner ->
            (* One routing step asks only for the routed envelope's subject. *)
            fun ~subject_key:_ -> owner
        | Owner_in_backlog ->
            make_owner_of_subject
              ~task_owners:
                (if routes_by_owner enabled_patches then
                   preload_task_owners ~config
                 else StringMap.empty)
      in
      let members_unread = members_unread_of unread in
      let group_scan = group_scan unread in
      let unread_members = List.map fst unread.declarations in
      let effects =
        step ~patches:enabled_patches ~rosters
          ~owner_of_subject
          ~eval_gate:(gate_reader ~config
            ~groups:(Lazy.from_val (rosters, members_unread, group_scan, unread_members)))
          ~receiver
          ~owner_standing:(owner_standing_in reading)
          ~unread_members
          ~unread_aliases:unread.aliases
          ~source_unread:(source_unread ~owner_of unread)
          ~group_scan
          ~keeper_absent:(keeper_absent ~config)
          ~prior_delivery:
            (prior_delivery ~config
               ~not_before:(Option.value happened_at ~default:now)
               envelope)
          ?goal_links envelope
      in
      let run effects =
        execute_effects ~config ~now ?happened_at ?outcome
          ~emit:(emit_for_host ~config) ~walk_exits:(walk_exits ~config)
          ~members_unread
          ~announce:(fun () ->
            match effects with
            | [] -> ()
            | _ :: _ ->
                broadcast_patchbay_updated ~effect_count:(List.length effects))
          effects
      in
      {
        passed_at = now;
        unread = patches_unread;
        receiver;
        effects;
        run;
      }

(* A pass for an event no source hands over again: it routes through the
   patches it read. *)
and route ~config ?now ?happened_at ?goal_links ?outcome ~subject_owner
    envelope : (Patchbay_engine.dispatched_effect * delivery_outcome) list =
  let pass =
    plan ~config ?now ?happened_at ?goal_links ?outcome ~subject_owner envelope
  in
  pass.run pass.effects

(* What a host publishes when the work a cable started ends: an add-on act's
   completion, a deliberation's end. A walk's end goes by [walk_exits]. It
   starts a routing pass of its own. The host keeps its receipt owing the
   signal until this answers [Ok], and publishes the signal again on the next
   maintenance tick ([offer_host_signals]). *)
and emit_for_host ~config : host_emit =
 fun ~happened_at ~outcome envelope ->
  kept_pass ~on_refusal:Keep_retryable (fun () ->
      plan ~config ~happened_at ?outcome ~subject_owner:Owner_in_backlog
        envelope)

(* How a walk's result leaves. The host compares the patch read here with the
   one its receipt settled with, and the result is routed by the same
   reading. Were the patches read again, one saved in between could lead a
   waiting cable to another receiver. The host keeps its receipt owing the
   result until every cable it settled with has an answer, and asks again on
   the next maintenance tick for the cables that have none. *)
and walk_exits ~config : Patchbay_walk_host.exits =
 fun ~patch_id ->
  let patches = read_patches ~config_root:(config_root_of config) in
  match patches.unread with
  | _ :: _ as unread -> Error (patches_unread_detail unread)
  | [] ->
      let patch =
        List.find_opt
          (fun (patch : Patchbay_toml.patch_doc) ->
            String.equal patch.id patch_id)
          patches.enabled
      in
      let send ~cable_ids ~happened_at ~outcome envelope =
        whole_pass (fun () ->
            plan ~config ~happened_at ?outcome
              ~via:(Walk_cables { patches; patch_id; cable_ids })
              ~subject_owner:Owner_in_backlog envelope)
        |> Result.map (fun routed ->
               List.map
                 (fun cable_id ->
                   (cable_id, walk_send_result ~patch routed cable_id))
                 cable_ids)
      in
      Ok { patch; send }

let route_trigger ~config ?now ?goal_links ~subject_owner envelope =
  List.map fst (route ~config ?now ?goal_links ~subject_owner envelope)

let emit_trigger ~config ?now envelope =
  route_trigger ~config ?now ~subject_owner:Owner_in_backlog envelope

let emit_best_effort ~label ~config ?now ?goal_links
    ?(subject_owner = Owner_in_backlog) envelope =
  try
    let (_ : Patchbay_engine.dispatched_effect list) =
      route_trigger ~config ?now ?goal_links ~subject_owner envelope
    in
    ()
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn "patchbay_runtime: %s raised: %s" label
        (Printexc.to_string exn)

(* The groups whose idle signal is held back, each under its workspace. A
   restart ends the turn that a signal waits for, and forgets the signal. *)
let held_idle_signals : (string * Patchbay_first_class.slug) list Atomic.t =
  Atomic.make []

let is_idle_signal_of ~base_path group_id (path, held) =
  String.equal path base_path && Patchbay_first_class.equal_slug held group_id

let idle_signal_held ~base_path group_id =
  List.exists
    (is_idle_signal_of ~base_path group_id)
    (Atomic.get held_idle_signals)

(* Holds the group's signal back or lets it go, and answers whether it was held
   back until now. *)
let rec hold_idle_signal ~base_path group_id hold =
  let before = Atomic.get held_idle_signals in
  let held, others =
    List.partition (is_idle_signal_of ~base_path group_id) before
  in
  let after = if hold then (base_path, group_id) :: others else others in
  if Atomic.compare_and_set held_idle_signals before after then
    not (List.is_empty held)
  else hold_idle_signal ~base_path group_id hold

(* A Keeper whose declaration could not be read may be in any group. Its open
   turn holds the signal of each back. The end of any turn asks again for a
   signal held back: the Keeper it waits for may end its turn without this
   question, or be placed or gone by then. A group's members are looked at
   right before its answer: the signal of the group before it may have given
   one of them work. *)
let on_keeper_idle ~(config : Workspace.config) ?now ~keeper_name () : unit =
  let module Roles = Patchbay_loop_laws.Roles in
  let now = match now with Some t -> t | None -> Time_compat.now () in
  let base_path = config.base_path in
  let owner_of =
    Runtime_account_access.engine_keeper_admission_of
      (Runtime_account_access.read_once ())
  in
  match owner_of keeper_name with
  | Runtime_account_access.Authz_uncertain ->
      (* Nobody's membership is known. What is held stays held. *)
      ()
  | Runtime_account_access.Registered_operator_keeper
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper ->
      (* A Keeper the engine does not start now, such as one whose owner was
         disabled during its turn, is in no roster. The end of its turn asks
         for the held signals alone. *)
      let members, unread =
        read_group_members ~owner_of ~base_path
          ~config_root:(config_root_of config)
      in
      let unplaced = List.map fst unread.declarations @ unread.aliases in
      List.iter
        (fun (group_id, names) ->
          let asks held = Roles.end_asks String.equal keeper_name names held in
          if asks (idle_signal_held ~base_path group_id) then
            let scan = group_scan unread group_id in
            let hidden = Roles.hidden scan unplaced in
            match
              Roles.all_idle scan
                (List.map (keeper_status ~base_path) names)
                (List.map (unplaced_status ~base_path) hidden)
            with
            | Patchbay_engine.Gate_opens ->
                (* Of two turns that end at once, one takes the held signal. *)
                if asks (hold_idle_signal ~base_path group_id false) then
                  emit_best_effort ~label:"group_all_idle" ~config ~now
                    (Patchbay_producer.envelope
                       (Patchbay_producer.Group_all_idle
                          { event_id = next_event_id ~prefix:"idle"; group_id }))
            | Patchbay_engine.Gate_shuts -> ()
            | Patchbay_engine.Gate_unread ->
                if not (hold_idle_signal ~base_path group_id true) then
                  Log.Keeper.warn
                    "patchbay_runtime: all_idle of group %s is held back: the \
                     declaration of %s was not read"
                    (Patchbay_first_class.slug_to_string group_id)
                    (String.concat ", " hidden))
        members

(* ------------------------------------------------------------------------- *)
(* A connector user's message, and the answer to it                             *)
(* ------------------------------------------------------------------------- *)

type connector_path_shut =
  | Connector_path_not_wired
  | Connector_path_unread
  | Connector_path_off of { patch_id : string }
  | Connector_path_not_vouched of {
      patch_id : string;
      reason : Patchbay_passage.not_delivered;
    }

(* Why the patch does not authorize the Keeper's channel path now. A save asked the
   same, but whose Keeper it is and whether the patch's owner is active can
   change after it. An operator's patch opens every Keeper, and the accounts
   are not read for one. *)
let withheld_from_connector (patch : Patchbay_toml.patch_doc) ~keeper_name =
  let reading = lazy (Runtime_account_access.read_once ()) in
  match
    Patchbay_toml.admission
      ~owner_standing:(fun owner -> owner_standing_in (Lazy.force reading) owner)
      ~receiver:(fun name -> keeper_receiver_in (Lazy.force reading) name)
      patch keeper_name
  with
  | Patchbay_loop_laws.Recipients.Allow true -> None
  | Allow false -> Some Patchbay_passage.Operator_patch_required
  | Withhold reason -> Some (fst (withheld_because reason))
  | Await -> Some Patchbay_passage.Keeper_owner_unread

(* The account decision precedes this selection. A cable cannot grant access.
   Only a condition about a group pays for a directory and roster scan. *)
let connector_gate ~(config : Workspace.config) condition =
  let groups = lazy (
    let owner_of =
      Runtime_account_access.engine_keeper_admission_of
        (Runtime_account_access.read_once ())
    in
    let members, unread =
      read_group_members ~owner_of ~base_path:config.base_path
        ~config_root:(config_root_of config)
    in
    (rosters_of ~base_path:config.base_path members, members_unread_of unread,
     group_scan unread, List.map fst unread.declarations))
  in
  match gate_reader ~config ~groups ~assuming:None condition with
  | Patchbay_engine.Gate_opens -> None
  | Gate_shuts -> Some Patchbay_passage.Gate_shut
  | Gate_unread -> Some Patchbay_passage.Gate_unread

let connector_path ~keeper_name ~required ~writer ~gate path =
  match Patchbay_connector_path.choose ~required ~writer path with
  | Outside_text_laws.Ordinary_route -> Ok None
  | (Path_required | Test_gate) as decision -> (
      match path with
      | Not_wired -> Error Connector_path_not_wired
      | Turned_off patch -> Error (Connector_path_off { patch_id = patch.id })
      | Carried { patch; cable } ->
          let withheld =
            match decision with
            | Path_required -> Some Patchbay_passage.Writer_filtered
            | Test_gate -> (
                match withheld_from_connector patch ~keeper_name with
                | Some reason -> Some reason
                | None -> Option.bind cable.gate gate)
            | Ordinary_route -> None
          in
          Ok (Some (patch, cable, withheld)))

let not_vouched (patch : Patchbay_toml.patch_doc) reason =
  Connector_path_not_vouched { patch_id = patch.id; reason }

(* The guest list reflects the wiring, both writer selections and the
   authority over this Keeper. A dynamic gate is sampled at passage time. *)
let connector_path_shut ~keeper_name patches =
  let closed path =
    match connector_path ~keeper_name ~required:true ~writer:Guest
            ~gate:(fun _ -> None) (path ~keeper_name patches) with
    | Error shut -> Some shut
    | Ok None -> None
    | Ok (Some (patch, _, withheld)) -> Option.map (not_vouched patch) withheld
  in
  match closed Patchbay_connector_path.message_path with
  | Some shut -> Some shut
  | None -> closed Patchbay_connector_path.answer_path

let changes_connector_paths = function
  (* A held person acts for no patch, and the publication does not name who is
     held. *)
  | Authz_zone.Held -> true
  | Authz_zone.Recorded kind -> (
      let module K = Authz_record.Kind in
      match kind with
      (* A code grant belongs to its owner's registration. Unlinking or
         replacing it can hide every guest without writing a guest record. *)
      | K.Slack_guest | K.Slack_link -> true
      (* Whether the owner of a patch acts. A cancel lifts a hold, and so does
         the end of an Admin assignment that is written again after its first
         try was given up. A deletion ends the guests of the person's Keepers
         too. *)
      | K.Principal | K.Revocation_cancel | K.Admin_assignment -> true
      (* A Keeper is on record before its first guest, and keeps its owner. *)
      | K.Keeper | K.Operator_keeper -> false
      (* A person who joins owns no patch yet. *)
      | K.Admission -> false
      (* Who may read the list, not what it holds. *)
      | K.Invite | K.Registration | K.Session | K.Pat | K.Permission_set
      | K.Permission_set_attachment ->
          false
      (* Provider accounts and Runtimes. *)
      | K.Provider_account | K.Purge | K.Runtime | K.Runtime_grant
      | K.Permission_revocation
      | K.Internal_service_credential | K.Player_credential ->
          false
      (* No zone of a serving server publishes these
         ({!Provider_accounts_view.changes_the_list}). *)
      | K.Mode_event | K.Delegate_policy | K.Trigger_evidence
      | K.Lease_terminal_evidence | K.Preauthorized_expiry | K.Local_recovery ->
          false)

let subscribe_connector_paths_changed changed =
  Authz_zone.subscribe (fun publication ->
      if changes_connector_paths publication then changed ())

let read_connector_path ~config ~keeper_name ~writer side =
  Patchbay_connector_path.read ~config_root:(config_root_of config) ~keeper_name ~writer side
  |> Result.map_error (fun () -> Connector_path_unread)

let selected_connector_path ~config ~keeper_name ~writer side =
  Result.bind (read_connector_path ~config ~keeper_name ~writer side)
    (connector_path ~keeper_name ~required:true ~writer ~gate:(connector_gate ~config))

let follows_connector_message ~config ~keeper_name ~writer =
  read_connector_path ~config ~keeper_name ~writer `Message
  |> Result.map (fun path ->
         Patchbay_connector_path.choose ~required:false ~writer path = Outside_text_laws.Test_gate)

let follow_connector_message ~writer ~(config : Workspace.config)
    ~keeper_name ~arrived =
  match selected_connector_path ~config ~keeper_name ~writer `Message with
  | Error shut -> Error shut
  | Ok None -> Error Connector_path_not_wired
  | Ok (Some (patch, cable, withheld)) ->
      let now = Time_compat.now () in
      let record operation_id =
        record_passage ~config ~now ~patch_id:patch.id ~cable_id:cable.id
          ~ends:(Patchbay_signal.ends_of_cable cable)
          ~envelope:(Patchbay_connector_path.message_event ~writer ~keeper_name ~operation_id)
          ~receiver:(Patchbay_passage.Connector_turn { keeper = keeper_name })
          (match withheld with
          | None -> Patchbay_passage.Delivered { row_id = Some operation_id }
          | Some reason -> Patchbay_passage.Not_delivered reason)
      in
      (match arrived with
      | [] -> ()
      | _ :: _ ->
          List.iter record arrived;
          Workspace_dataset_event.announce Workspace_dataset_event.Patchbay);
      (match withheld with
      | None -> Ok ()
      | Some reason -> Error (not_vouched patch reason))

let owner_mention_cable ~config ~keeper_name ~channel_id =
  Patchbay_connector_path.read_owner_mention ~config_root:(config_root_of config)
    ~keeper_name ~channel_id
  |> Result.map_error (fun () -> Connector_path_unread)

let owner_mention_withheld ~config ({ cable; _ } : Patchbay_connector_path.owner_mention) =
  Option.bind cable.gate (connector_gate ~config)

let record_owner_mention ~(config : Workspace.config) ~keeper_name ~channel_id ~event_id
    ({ patch; cable; channels = _ } : Patchbay_connector_path.owner_mention) outcome =
  record_passage ~config ~now:(Time_compat.now ()) ~patch_id:patch.id ~cable_id:cable.id
    ~ends:(Patchbay_signal.ends_of_cable cable)
    ~envelope:(Patchbay_connector_path.owner_mention_event ~keeper_name ~channel_id ~event_id)
    ~receiver:(Patchbay_passage.Keeper { name = keeper_name; wake = cable.wake })
    outcome;
  Workspace_dataset_event.announce Workspace_dataset_event.Patchbay

type connector_answer_refusal =
  | Review_blocked of Patch_walk_laws.block_reason
  | Review_failed of Patch_walk_laws.failure
  | Connector_review_changed
  | Connector_not_receiving
  | Connector_standing_unread

type connector_answer_held =
  | Connector_answer_path_shut of connector_path_shut
  | Connector_answer_refused of connector_answer_refusal

type connector_standing = Connector_let_in | Connector_let_out | Connector_unread

(* What the cable's passage line says of a refused answer, in the words the
   log has for a walk's end. It holds nothing of the answer: the whole
   workspace reads the line. *)
let connector_answer_refusal_ko = function
  | Review_blocked reason -> "검토 차단: " ^ walk_block_reason_ko reason
  | Review_failed failure -> "검토 실패: " ^ walk_failure_ko failure
  | Connector_review_changed -> "검토 중 답장 경로가 바뀜"
  | Connector_not_receiving -> "받는 사람의 권한이 바뀜"
  | Connector_standing_unread -> "받는 사람의 권한을 읽지 못함"

let guards_connector_answer ~config ~keeper_name ~writer =
  read_connector_path ~config ~keeper_name ~writer `Answer
  |> Result.map (fun path ->
         match Patchbay_connector_path.choose ~required:false ~writer path, path with
         | Test_gate, Carried { patch; cable } ->
             Option.is_some cable.gate
             || Option.is_some (Patchbay_first_class.connector_review cable.from_jack)
             || Option.is_some (withheld_from_connector patch ~keeper_name)
         | (Ordinary_route | Path_required), _
         | Test_gate, (Not_wired | Turned_off _) -> false)

let follow_connector_answer ~writer ~ground ~(config : Workspace.config) ~keeper_name
    ~operation_id ~event ~draft ~standing =
  (* Once held, the draft needs a matching cable on release, including when
     this writer would ordinarily have streamed without one. *)
  let current () = selected_connector_path ~config ~keeper_name ~writer `Answer in
  match current () with
  | Error shut -> Error (Connector_answer_path_shut shut)
  | Ok None -> Error (Connector_answer_path_shut Connector_path_not_wired)
  | Ok (Some (patch, cable, withheld)) ->
      let settled outcome result =
        record_passage ~config ~now:(Time_compat.now ()) ~patch_id:patch.id
          ~cable_id:cable.id
          ~ends:(Patchbay_signal.ends_of_cable cable)
          ~envelope:(Patchbay_connector_path.answer_event ~writer ~keeper_name ~operation_id)
          ~receiver:(Patchbay_passage.Connector_reply { keeper = keeper_name })
          outcome;
        Workspace_dataset_event.announce Workspace_dataset_event.Patchbay;
        result
      in
      let refused refusal =
        settled
          (Patchbay_passage.Refused { detail = connector_answer_refusal_ko refusal })
          (Error (Connector_answer_refused refusal))
      in
      let denied reason =
        settled
          (Patchbay_passage.Not_delivered reason)
          (Error (Connector_answer_path_shut (not_vouched patch reason)))
      in
      let admitted action =
        match standing () with
        | Connector_let_in -> action ()
        | Connector_let_out -> refused Connector_not_receiving
        | Connector_unread -> refused Connector_standing_unread
      in
      let release () =
        admitted (fun () ->
            settled
              (Patchbay_passage.Delivered { row_id = Some operation_id })
              (Ok ()))
      in
      let before_review reviewer action =
        match reviewer with
        | Patchbay_walks.Not_reviewed -> action ()
        | Reviewed_by _ -> admitted action
      in
      match (withheld, Patchbay_connector_path.answer_reviewer patch cable) with
      | Some reason, _ -> denied reason
      | None, Error (_ : Patchbay_first_class.slug) ->
          refused (Review_failed Patch_walk_laws.Review_error)
      | None, Ok reviewer -> before_review reviewer (fun () ->
          match
            Patchbay_walk_host.connector_answer ~ground ~config ~patch_id:patch.id
              ~reviewer ~operation_id ~event ~draft
          with
          | Patch_walk_laws.Blocked reason -> refused (Review_blocked reason)
          | Patch_walk_laws.Failed failure -> refused (Review_failed failure)
          | Patch_walk_laws.Answered (_ : string) -> release ()
          | Patch_walk_laws.Answered_reviewed (_ : string) -> (
              (* A walk may suspend. Read the gate and reviewer again after
                 it returns. No earlier approval applies to a different walk. *)
              match current () with
              | Error _ | Ok None -> refused Connector_review_changed
              | Ok (Some (_, _, Some reason)) -> denied reason
              | Ok (Some (now, link, None)) ->
                  if String.equal patch.id now.id && String.equal cable.id link.id
                     && Patchbay_connector_path.answer_reviewer now link = Ok reviewer
                  then release ()
                  else refused Connector_review_changed))

(* ------------------------------------------------------------------------- *)
(* Lifecycle hook wiring                                                     *)
(* ------------------------------------------------------------------------- *)

(* The Goals [task_id] is linked to, sorted and without repeats. The Task
   record names none; the Goal-Task link registry holds them. The read takes
   no file lock. An unreadable registry is logged and told apart from an
   empty one: the event goes out with no [goal] pointer, and a registry that
   read as "nothing is linked" when it is damaged would let a [goal:<id>]
   cable pass the event over without a trace. *)
let goals_of_task config ~task_id : Patchbay_producer.task_goals =
  match Workspace_goal_index.read_task_goal_map_r config with
  | Ok by_task ->
      Patchbay_producer.Goals_linked
        (Workspace_goal_index.goals_for_task_in_map by_task ~task_id
        |> List.sort_uniq String.compare)
  | Error reason ->
      Log.Keeper.warn
        "patchbay_runtime: goal links unreadable, sent with no goal pointer \
         task=%s: %s"
        task_id reason;
      Patchbay_producer.Goals_unread

(* The same Goals for an event whose row is kept until it is routed: from the
   primary registry alone, since the row is closed for good once they are read.
   A recovery copy may be older, and could pass a [goal:<id>] cable over or
   ring one whose Goal was unlinked. *)
let goals_of_kept_task config ~task_id : Patchbay_producer.task_goals =
  match Workspace_goal_index.task_goals_authoritative_r config ~task_id with
  | Ok goal_ids -> Patchbay_producer.Goals_linked goal_ids
  | Error reason ->
      Log.Keeper.warn
        "patchbay_runtime: goal links unreadable, the event is kept for the \
         cables that ask for one task=%s: %s"
        task_id reason;
      Patchbay_producer.Goals_unread

(* [happened_at] is when the event happened: an earlier delivery of it is
   looked for from that day on, whenever the row is routed. *)
let route_kept_row ~config ?now ~happened_at ?goal_links ?outcome
    ~subject_owner ~on_refusal envelope =
  kept_pass ~on_refusal (fun () ->
      plan ~config ?now ~happened_at ?goal_links ?outcome ~subject_owner
        envelope)

(* A group check run's end. Its record keeps the run owing this signal until
   the pass answers [Ok]. The reason the end has goes beside the event, to the
   Keepers a cable tells of it. *)
let publish_check_end ~config ~happened_at
    (finish : Patchbay_producer.check_finish) =
  let fact =
    Patchbay_producer.Check_finished
      { finish; goals = goals_of_kept_task config ~task_id:finish.task_id }
  in
  route_kept_row ~config ~happened_at
    ~goal_links:(Patchbay_producer.goal_links fact)
    ?outcome:(Keeper_check_ending.words finish.ending)
    ~subject_owner:Owner_in_backlog ~on_refusal:Keep_retryable
    (Patchbay_producer.envelope fact)

(* The same for a producer that keeps a cursor of its own and notes a pass
   that raised itself. *)
let emit_kept ~config ?now ~happened_at envelope =
  if Shutdown.is_shutting_down_global () then Error `Server_stopping
  else
    let pass =
      plan ~config ?now ~happened_at ~subject_owner:Owner_in_backlog envelope
    in
    match pass.unread with
    | _ :: _ as unread -> Error (`Patches_unread (patches_unread_detail unread))
    | [] -> (
        let routed = pass.run pass.effects in
        match after_pass ~on_refusal:Keep_retryable routed with
        | Row_done -> Ok (List.map fst routed)
        | Row_kept (Kept_server_stopping (_ : string)) -> Error `Server_stopping
        | Row_kept (Kept_receiver_refused detail) ->
            Error (`Receiver_refused detail))

(* What becomes of a due occurrence of a schedule. The scheduler keeps the
   occurrence until it is accepted and hands it over again otherwise. *)
type schedule_tick =
  | Scheduler_wakes of {
      wake_at : float;
      settle : Patchbay_passage.outcome -> unit;
    }
      (* A cable that wakes joins the schedule to the inbox of an operator's
         Keeper. The scheduler queues the occurrence itself, as it does for a
         schedule no patch routes: the row keeps the schedule's reply
         destination, and the next occurrence waits while the Keeper still
         holds this one. [wake_at] is when the cable lets the turn open: the
         time the occurrence was due, or the Keeper's first tick boundary
         after it. [settle] writes what the scheduler's queueing came to on
         the lines of the cables. *)
  | Tick_only of { deliver : unit -> (bool, string) result }
      (* No cable wakes the Keeper, or the Keeper belongs to a person.
         [deliver] routes the tick as any other event: the cable adds a row
         with its own wake and the verdict on its patch, for which alone a
         person's Keeper opens a turn. It answers whether the Keeper has the
         row. A row the Keeper's queue refused answers [Error], and the
         occurrence is for one Keeper, so it stays with the scheduler. *)

type schedule_tick_refusal =
  | Tick_not_decided of string
  | Reply_needs_a_waking_cable
  | Reply_has_no_row

let schedule_tick_refusal_to_string = function
  | Tick_not_decided detail -> detail
  | Reply_needs_a_waking_cable ->
      "Connect the schedule to its Keeper inbox with wake = now or at_tick to \
       retain the reply destination"
  | Reply_has_no_row ->
      "The schedule answers in the conversation it was made in. Its Keeper \
       belongs to a person and takes a schedule only as the row of a cable, \
       which does not keep that place. Make the schedule outside a \
       conversation, for example on the dashboard"

(* Reads the patches and decides, and delivers nothing: the scheduler asks
   before it claims an occurrence and again when it does. The tick's id
   comes from the occurrence, and a Keeper takes an event id once, looked
   for from the day the occurrence was due. [needs_reply] says the schedule
   names where its result goes. Who queues the row is the law's answer
   ({!Patchbay_loop_laws.Tick.writer_of}). *)
let schedule_tick ~(config : Workspace.config) ~now ~due_at ~schedule_id
    ~occurrence_id ~keeper_name ~message ~needs_reply =
  let module Tick = Patchbay_loop_laws.Tick in
  if Shutdown.is_shutting_down_global () then
    Error (Tick_not_decided server_stopping)
  else
    match
      plan ~config ~now ~happened_at:due_at ~subject_owner:Owner_in_backlog
        (Patchbay_producer.envelope
           (Schedule_due { schedule_id; occurrence_id; keeper_name; message }))
    with
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> Error (Tick_not_decided (Printexc.to_string exn))
    | { unread = _ :: _ as unread; _ } ->
        Error (Tick_not_decided (patches_unread_detail unread))
    | pass -> (
        (* The engine merges the cables that carry one event to one Keeper
           into one wake, so at most one effect wakes for the tick. *)
        let waking = function
          | Patchbay_engine.Wake_keeper
              { keeper_name = name
              ; wake
              ; envelope
              ; patch_id
              ; cable_id
              ; ends
              ; also_via
              ; operator_authority = (_ : bool)
              }
            when String.equal name keeper_name -> (
              let record =
                record_wake ~config ~now:pass.passed_at ~keeper_name ~wake
                  ~patch_id ~cable_id ~ends ~also_via ~envelope
              in
              match wake with
              | Patchbay_first_class.Wake_steer | Patchbay_first_class.Wake_now
                ->
                  Some (due_at, record)
              | Patchbay_first_class.Wake_at_tick ->
                  Some
                    ( Keeper_keepalive_signal.next_turn_tick ~now:due_at
                        ~keeper_name,
                      record )
              | Patchbay_first_class.Wake_carry -> None)
          | Patchbay_engine.Wake_keeper _
          | Patchbay_engine.Withheld_from_keeper _
          | Patchbay_engine.Withheld_goal_links_unread _
          | Patchbay_engine.Withheld_delivery_unread _
          | Patchbay_engine.Withheld_no_member _
          | Patchbay_engine.Withheld_loop _
          | Patchbay_engine.Withheld_quorum_short _
          | Patchbay_engine.Withheld_gate_unread _
          | Patchbay_engine.Withheld_gate_shut _
          | Patchbay_engine.Passed_on _
          | Patchbay_engine.Trigger_addon_refresh _
          | Patchbay_engine.Trigger_addon_act _
          | Patchbay_engine.Trigger_fusion_deliberate _
          | Patchbay_engine.Trigger_patch_walk _ ->
              None
        in
        match
          Tick.writer_of
            (List.find_map waking pass.effects)
            needs_reply
            (pass.receiver keeper_name)
        with
        | Tick.Scheduler_writes (wake_at, record) ->
            let others =
              List.filter
                (fun effect_ -> Option.is_none (waking effect_))
                pass.effects
            in
            Ok
              (Scheduler_wakes
                 {
                   wake_at;
                   settle =
                     (fun outcome ->
                       record outcome;
                       (* Running the other effects tells the screens. With
                          none, the line just written is told here. *)
                       match others with
                       | [] -> broadcast_patchbay_updated ~effect_count:1
                       | _ :: _ ->
                           let (_ :
                                 (Patchbay_engine.dispatched_effect
                                 * delivery_outcome)
                                 list) =
                             pass.run others
                           in
                           ());
                 })
        | Tick.Cable_writes ->
            Ok
              (Tick_only
                 {
                   deliver =
                     (fun () ->
                       (* The pass was read when the tick was decided, with
                          every patch read. A schedule's cable ends at a
                          Keeper's inbox, and the engine hands a tick to its
                          own Keeper alone, so any row is that Keeper's. *)
                       kept_pass_outcomes ~on_refusal:Keep_every_refusal
                         (fun () -> pass)
                       |> Result.map (List.exists left_a_row));
                 })
        | Tick.Owner_not_read ->
            Error (Tick_not_decided (refusal_detail Await_owner))
        | Tick.Reply_needs_a_waking_cable -> Error Reply_needs_a_waking_cable
        | Tick.Reply_has_no_row -> Error Reply_has_no_row)

(* A Task row's flaw progress as the Patchbay hears it: its kind, without the
   baseline's flaws. *)
let flaw_progress_tag :
    Masc_domain.Flaw_rejection.progress -> Patchbay_task_input.Flaw_progress.t =
  function
  | Masc_domain.Flaw_rejection.First -> Patchbay_task_input.Flaw_progress.First
  | Masc_domain.Flaw_rejection.Shrunk -> Patchbay_task_input.Flaw_progress.Shrunk
  | Masc_domain.Flaw_rejection.Not_shrinking { previous = _ } ->
      Patchbay_task_input.Flaw_progress.Not_shrinking

(* What a Task fact leaves in the backlog's outbox, written by the commit
   that makes it true: a move, a creation, or a verdict. The row holds the
   event's id, its revision, and the performer and the Goal links as the
   commit leaves them. A server that stops after the commit routes the row
   when it starts again. With no patch directory nothing listens, and no row
   is written.

   The outbox reads [canonical_details] again when the backlog is loaded and
   refuses a row whose fields do not match it
   ({!Patchbay_task_input.evidence}), so each kind writes the fields its
   check names. *)
let prepare_patchbay_task_source config
    (observation : Workspace_hooks.patchbay_task_observation) =
  if
    not
      (Sys.file_exists
         (Patchbay_toml.patches_dir ~config_root:(config_root_of config)))
  then None
  else
    let named = function
      | Some name when not (String.equal (String.trim name) "") -> Some name
      | Some _ | None -> None
    in
    (* The row is part of the backlog, which refuses to load a row whose
       links are blank or repeated, so the links come from the read the
       backlog's own writes use: it answers only exact identities. A
       registry it cannot answer from is written as "not read yet": the
       commit that next changes the Task's links stores them on the row
       ([Workspace_patchbay_task_outbox.freeze_links]), and a row routed
       before that reads them then. *)
    let links_now ~task_id =
      match Workspace_goal_index.task_goals_authoritative_r config ~task_id with
      | Ok linked -> Patchbay_task_input.Known linked
      | Error reason ->
          Log.Keeper.warn
            "patchbay_runtime: goal links not read, left to the routing pass \
             task=%s: %s"
            task_id reason;
          Patchbay_task_input.Awaiting_index
    in
    let row ~event_id ~task_id ~work ~actor ~owner ~goal_ids ~revision_digest
        ~details =
      let input : Patchbay_task_input.intent =
        {
          event_id;
          observed_at = Time_compat.now ();
          task_id;
          work;
          actor;
          owner;
          goal_ids;
          revision_digest;
          canonical_details = Some (Yojson.Safe.to_string details);
          causes = [];
          turn_ref = None;
        }
      in
      Some (input, fun (_ : Patchbay_task_input.committed) -> ())
    in
    match observation with
    | Workspace_hooks.Transition (Workspace_hooks.Task_moved m as move) ->
        (* The revision digest is taken over this JSON. *)
        let details = Workspace_task_observation.details_json move in
        row
          ~event_id:(next_event_id ~prefix:"task")
          ~task_id:m.task_id
          ~work:(Patchbay_task_input.move m.action)
          ~actor:(named (Some m.agent_name))
            (* The owner is the one this move committed. A later move of the
               Task may have changed the backlog before this one is routed. *)
          ~owner:(Masc_domain.task_performer_of_status m.to_status)
          ~goal_ids:(links_now ~task_id:m.task_id)
          ~revision_digest:
            (Patchbay_revision.task_transition_revision_digest
               ~task_id:m.task_id
               ~action_tag:(Masc_domain.task_action_to_string m.action)
               ~details)
          ~details:(Patchbay_revision.canonicalize_json_for_digest details)
    | Workspace_hooks.Creation { task; goal_id } ->
        row
          ~event_id:(next_event_id ~prefix:"task")
          ~task_id:task.id ~work:Patchbay_task_input.Created
          ~actor:(named task.created_by) ~owner:None
            (* The creation names the Goal it linked, so the registry is not
               read. *)
          ~goal_ids:(Patchbay_task_input.Known (Option.to_list goal_id))
          ~revision_digest:
            (Patchbay_revision.task_created_revision_digest ~task_id:task.id)
          ~details:
            (`Assoc
               [
                 ("task_id", `String task.id);
                 ("title", `String task.title);
                 ("priority", `Int task.priority);
                 ("created_by", Json_util.string_opt_to_json task.created_by);
                 ("goal_id", Json_util.string_opt_to_json goal_id);
                 ( "predecessor_task_id",
                   Json_util.string_opt_to_json task.predecessor_task_id );
               ])
    | Workspace_hooks.Decision
        { task_id; producer; verification_id; authority; outcome; details } ->
        (* A rejection that named flaws writes their progress into the row's
           source too, so the outbox's own check reads it there. *)
        let work, details =
          match outcome with
          | Workspace_hooks.Decided_approval ->
              (Patchbay_task_input.Approved producer, details)
          | Workspace_hooks.Decided_rejection ->
              (Patchbay_task_input.Rejected producer, details)
          | Workspace_hooks.Decided_flaw_rejection progress ->
              let progress = flaw_progress_tag progress in
              ( Patchbay_task_input.Rejected_with_flaws { producer; progress },
                details
                @ [
                    ( Patchbay_task_input.flaw_progress_key,
                      `String (Patchbay_task_input.Flaw_progress.to_string progress)
                    );
                  ] )
        in
        (* A verification is answered at most once: a verdict is admitted
           only while the Task awaits that verification, and a resubmission
           opens a new one. So its id names this event and its revision. *)
        row ~event_id:verification_id ~task_id ~work
          ~actor:(Some (Masc_domain.completion_authority_actor authority))
          ~owner:(Some producer)
          ~goal_ids:(links_now ~task_id)
          ~revision_digest:verification_id ~details:(`Assoc details)

(* A row written while the link registry could not be read is read again
   here. When it still cannot be read the event carries no Goal pointer, and
   a cable that asks for one says so in its passage record. *)
let route_task_row ~config (row : Patchbay_task_input.committed) =
  let input = row.input in
  let goals =
    match input.goal_ids with
    | Patchbay_task_input.Known linked -> Patchbay_producer.Goals_linked linked
    | Patchbay_task_input.Awaiting_index ->
        (* The same primary-only read as admission. *)
        goals_of_kept_task config ~task_id:input.task_id
  in
  let fact =
    Patchbay_producer.of_task_work ~event_id:input.event_id
      ~task_id:input.task_id ~work:input.work ~goals
      ~revision_digest:input.revision_digest ~actor:input.actor
  in
  route_kept_row ~config ~happened_at:input.observed_at
    ~goal_links:(Patchbay_producer.goal_links fact)
    ~subject_owner:(Owner_at_event input.owner) ~on_refusal:Keep_retryable
    (Patchbay_producer.envelope fact)

(* A webhook delivery the ingress store holds, routed as the event its row
   is. *)
let route_webhook_row ~config (row : Lane_webhook_ingress_store.row) =
  Result.bind (Lane_webhook_ingress_store.envelope row)
    (route_kept_row ~config
       ~happened_at:row.Lane_webhook_ingress_store.observed_at
       ~subject_owner:Owner_in_backlog ~on_refusal:Keep_retryable)

(* One pass over a store at a time. A call that arrives during a pass asks
   for one more after it, so a row committed while the pass was reading its
   last one is not left until the next commit. *)
type drain_state = Drain_idle | Draining | Draining_asked_again

let coalesced_drain ~label drain =
  let state = Atomic.make Drain_idle in
  let rec pass ~config =
    (match drain ~config with
     | Ok () -> ()
     | Error detail ->
         Log.Keeper.warn
           "patchbay_runtime: %s not routed, the rows stay in their store: %s"
           label detail
     | exception (Eio.Cancel.Cancelled _ as exn) ->
         Atomic.set state Drain_idle;
         raise exn
     | exception exn ->
         Log.Keeper.warn "patchbay_runtime: %s raised: %s" label
           (Printexc.to_string exn));
    if not (Atomic.compare_and_set state Draining Drain_idle) then begin
      Atomic.set state Draining;
      pass ~config
    end
  in
  let rec ask ~config =
    if Atomic.compare_and_set state Drain_idle Draining then pass ~config
    else if Atomic.compare_and_set state Draining Draining_asked_again then ()
    else
      match Atomic.get state with
      | Draining_asked_again -> ()
      | Drain_idle | Draining -> ask ~config
  in
  ask

let drain_task_rows =
  coalesced_drain ~label:"Task moves" (fun ~config ->
      Workspace_patchbay_task_outbox.drain config
        ~accept:(route_task_row ~config))

let drain_webhook_rows =
  coalesced_drain ~label:"webhook deliveries" (fun ~config ->
      Lane_webhook_ingress_store.drain ~config
        ~accept:(route_webhook_row ~config))

(* Runs [work] on a fiber of the server, after the caller's next pause: a
   Task write and a webhook request do not wait for routing. With no server
   switch (a standalone run, a unit test) it runs here. While the server
   shuts down it does not run: the row stays in its store, and the next start
   routes it. *)
let on_server_fiber ~label work =
  let guarded () =
    try work () with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
        Log.Keeper.warn "patchbay_runtime: %s raised: %s" label
          (Printexc.to_string exn)
  in
  match Eio_context.get_owner_root_switch_opt () with
  | Some sw -> (
      match Eio.Switch.check sw with
      | exception Eio.Cancel.Cancelled _ -> ()
      | exception Invalid_argument _ -> ()
      | () -> (
          try
            Eio.Fiber.fork ~sw (fun () ->
                Eio.Fiber.yield ();
                guarded ())
          with Eio.Cancel.Cancelled _ -> ()))
  | None -> (
      match Eio_context.owner_post () with
      | Some post -> (
          (* Another domain owns the server's switch. *)
          match Eio_context.get_root_switch_opt () with
          | None -> ()
          | Some (_ : Eio.Switch.t) -> (
              try post guarded with
              | Eio.Cancel.Cancelled _ -> ()
              | exn ->
                  Log.Keeper.warn
                    "patchbay_runtime: %s was not handed over: %s" label
                    (Printexc.to_string exn)))
      | None ->
          (* This domain owns the switch, and it is stopping; or there is no
             server. *)
          if Eio_context.root_switch_on_current_domain () then ()
          else guarded ())

let offer_task_sources ~config =
  on_server_fiber ~label:"Task moves" (fun () -> drain_task_rows ~config)

let offer_webhook_sources ~config =
  on_server_fiber ~label:"webhook deliveries" (fun () ->
      drain_webhook_rows ~config)

(* A host lists the signals it still owes, so with none listed this reads
   no receipt and no patch. Each host publishes on a fiber of its own, one
   pass at a time: an add-on act's dispatch holds that host's ledger while
   the worker answers, and a deliberation's end waits behind it only when a
   cable carries the end into an add-on act. *)
let drain_addon_signals =
  coalesced_drain ~label:"add-on completed signals" (fun ~config ->
      Patchbay_addon_host.publish_owed ~config
        ~emit:(emit_for_host ~config ~outcome:None);
      Ok ())

let drain_fusion_signals =
  coalesced_drain ~label:"deliberation end signals" (fun ~config ->
      Patchbay_fusion_host.publish_owed ~config
        ~emit:(fun ~happened_at ~outcome envelope ->
          emit_for_host ~config ~happened_at ~outcome:(Some outcome) envelope);
      Ok ())

let drain_walk_signals =
  coalesced_drain ~label:"walk end signals" (fun ~config ->
      Patchbay_walk_host.publish_owed
        ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
        ~config ~exits:(walk_exits ~config);
      Ok ())

let offer_host_signals ~config =
  on_server_fiber ~label:"add-on completed signals" (fun () ->
      drain_addon_signals ~config);
  on_server_fiber ~label:"deliberation end signals" (fun () ->
      drain_fusion_signals ~config);
  on_server_fiber ~label:"walk end signals" (fun () ->
      drain_walk_signals ~config)

let recover_sources ~config =
  offer_task_sources ~config;
  offer_webhook_sources ~config;
  offer_host_signals ~config

let current_keeper_safe () =
  try Dispatch_caller.current_keeper () with Effect.Unhandled _ -> None

(* In-memory queue that keeps observe_tool_dispatch off file I/O on the
   tool-dispatch caller's fiber when a server Eio root switch is active. One
   drainer routes the events in the order the tools settled.
   [tool_queue_mutex] only guards non-yielding Queue/ref operations — never I/O,
   logging, or Eio suspension.

   The queue has no cap. A tool call does not wait for the patchbay, and an
   event left out would be a cable that does not ring with nothing to say
   why. Its length is how far the tools settling run ahead of one event
   routing. It is lost with the process, as every event of a source the
   patchbay does not keep is. *)
let tool_queue_mutex = Stdlib.Mutex.create ()

let tool_queue : (Workspace.config * Patchbay_signal.trigger_envelope) Queue.t =
  Queue.create ()

let tool_drainer_sw : Eio.Switch.t option ref = ref None

let clear_tool_drainer ~sw =
  Stdlib.Mutex.protect tool_queue_mutex (fun () ->
      match !tool_drainer_sw with
      | Some active when active == sw -> tool_drainer_sw := None
      | Some _ | None -> ())

(* Whether the caller starts the drainer: none drains under [sw] yet. *)
let enqueue_tool_item ~sw item : bool =
  Stdlib.Mutex.protect tool_queue_mutex (fun () ->
      Queue.push item tool_queue;
      match !tool_drainer_sw with
      | Some active when active == sw -> false
      | Some _ | None ->
          tool_drainer_sw := Some sw;
          true)

let drain_tool_queue ~sw =
  Fun.protect
    ~finally:(fun () -> clear_tool_drainer ~sw)
    (fun () ->
      (* Yield first so observe_tool_dispatch returns before any I/O runs. *)
      Eio.Fiber.yield ();
      let rec loop () =
        let next_opt =
          Stdlib.Mutex.protect tool_queue_mutex (fun () ->
              match Queue.take_opt tool_queue with
              | Some item -> Some item
              | None ->
                  (match !tool_drainer_sw with
                  | Some active when active == sw -> tool_drainer_sw := None
                  | Some _ | None -> ());
                  None)
        in
        match next_opt with
        | None -> ()
        | Some (config, envelope) ->
            emit_best_effort ~label:"tool_dispatch" ~config envelope;
            loop ()
      in
      loop ())

let fork_tool_drainer ~sw =
  try Eio.Fiber.fork ~sw (fun () -> drain_tool_queue ~sw) with
  | Eio.Cancel.Cancelled _ -> clear_tool_drainer ~sw
  | exn ->
      clear_tool_drainer ~sw;
      Log.Keeper.warn "patchbay_runtime: tool_dispatch fork failed: %s"
        (Printexc.to_string exn)

let dispatch_tool_envelope ~config envelope =
  match Eio_context.get_owner_root_switch_opt () with
  | Some sw -> (
      match Eio.Switch.check sw with
      | exception Eio.Cancel.Cancelled _ -> ()
      | exception Invalid_argument _ -> ()
      | () ->
          if enqueue_tool_item ~sw (config, envelope) then
            fork_tool_drainer ~sw)
  | None -> (
      match (Eio_context.get_root_switch_opt (), Eio_context.owner_post ()) with
      | Some sw, Some post ->
          if enqueue_tool_item ~sw (config, envelope) then (
            try post (fun () -> drain_tool_queue ~sw) with
            | Eio.Cancel.Cancelled _ -> clear_tool_drainer ~sw
            | exn ->
                clear_tool_drainer ~sw;
                Log.Keeper.warn
                  "patchbay_runtime: tool_dispatch owner_post failed: %s"
                  (Printexc.to_string exn))
      | Some _, None ->
          (* Root switch exists on this domain but is no longer live; drop
             without blocking the tool-dispatch caller during shutdown. *)
          ()
      | None, (Some _ | None) ->
          (* Standalone / unit-test context with no active server root switch. *)
          emit_best_effort ~label:"tool_dispatch" ~config envelope)

(* [observer_id] is this module's tool-dispatch registration. Returning it
   tells the tool path that this success was routed here, so the dispatch
   observer does not route the same call a second time. *)
let observe_lane_tool_success observer_id ~config ~keeper_name ~tool_name content =
  match Json_util.assoc_member_opt "patchbay_subject" content with
  | Some (`String subject)
    when String_util.is_lowercase_sha256_hex subject ->
      let attempt =
        match Json_util.assoc_member_opt "patchbay_retry" content with
        | Some (`Bool true) -> next_event_id ~prefix:"act"
        | _ -> "initial"
      in
      let actor = Some keeper_name in
      let envelope =
        Patchbay_producer.envelope
          (Tool_settled
             { event_id = "addon-tool-" ^ tool_name ^ "-" ^ subject ^ "-" ^ attempt
             ; tool_name
             ; outcome = Succeeded
             ; actor
             })
      in
      dispatch_tool_envelope ~config { envelope with subject_key = subject };
      Some observer_id
  | _ -> None

let observe_tool_dispatch outcome result =
  match (outcome, result) with
  | Dispatch_outcome.No_handler, _ | Dispatch_outcome.Handled, None -> ()
  | Dispatch_outcome.Handled, Some r -> (
      match Atomic.get active_config with
      | None -> ()
      | Some config -> (
          let tool_name = Tool_result.tool_name r in
          (* Do not collapse Tool_result.Deferred into Tool_succeeded
             (lib/tool_types/tool_result.mli: deferred calls have not settled). *)
          let outcome_opt =
            match r with
            | Tool_result.Completed _ -> Some Patchbay_producer.Succeeded
            | Tool_result.Deferred _ -> None
            | Tool_result.Failed _ -> Some Patchbay_producer.Failed
          in
          match outcome_opt with
          | None -> ()
          | Some outcome ->
              let actor = current_keeper_safe () in
              let event_id = next_event_id ~prefix:"tool" in
              Patchbay_producer.Tool_settled
                { event_id; tool_name; outcome; actor }
              |> Patchbay_producer.envelope
              |> dispatch_tool_envelope ~config))

let rec chain_atomic_hook cell wrap =
  let prev = Atomic.get cell in
  if not (Atomic.compare_and_set cell prev (wrap prev)) then
    chain_atomic_hook cell wrap

let register_active_config (config : Workspace.config) =
  Atomic.set active_config (Some config)

let active_config_for ~base_path =
  match Atomic.get active_config with
  | Some cfg when String.equal cfg.base_path base_path -> Some cfg
  | Some _ | None -> None

(* The Lane add-on runtime calls its observers on the worker's own fiber, so
   the work runs on a fiber of the server instead, which yields first to let
   the worker go on. With no server switch nothing runs. *)
let fork_for_addon ~base_path (work : Workspace.config -> unit) =
  match
    (active_config_for ~base_path, Eio_context.get_owner_root_switch_opt ())
  with
  | Some config, Some sw -> (
      try
        Eio.Switch.check sw;
        Eio.Fiber.fork ~sw (fun () ->
            Eio.Fiber.yield ();
            work config)
      with Eio.Cancel.Cancelled _ -> ())
  | Some _, None | None, Some _ | None, None -> ()

(* A settle that does not run leaves the receipt owing it until
   [recover_addon_acts]. *)
let on_addon_action_settled ~base_path ~instance_id:_ ~request_id ~requester =
  if String.equal requester Patchbay_addon_host.requester then
    fork_for_addon ~base_path (fun config ->
        Patchbay_addon_host.settle ~config
          ~emit:(emit_for_host ~config ~outcome:None) ~request_id)

(* The outputs some enabled patch draws a cable from. This is the source side
   of the engine's own match, without the cable's filter, so an output
   left out here would have routed nowhere. An add-on commits far more often
   than a patch listens, and a routing pass whose port some cable leaves reads
   every roster.
   Nothing keeps a commit to route it later, so a patch that could not be read
   is not asked, as the routing pass does not ask it. *)
let cabled_addon_outputs ~(config : Workspace.config) ~run_id ~installation_id
    output_ids =
  let owner = Patchbay_first_class.Mod_addon { run_id; installation_id } in
  let patches = (read_patches ~config_root:(config_root_of config)).enabled in
  let listens output_id =
    let fact = Patchbay_signal.Addon_output_committed { output_id } in
    List.exists
      (fun (patch : Patchbay_toml.patch_doc) ->
        List.exists
          (fun (cable : Patchbay_signal.cable) ->
            Patchbay_first_class.equal_module_addr cable.from_jack.owner owner
            && Patchbay_signal.out_port_matches_fact cable.from_jack.port fact)
          patch.cables)
      patches
  in
  List.filter listens output_ids

let on_addon_observation_committed ~base_path ~run_id ~installation_id
    ~instance_id ~seq ~output_ids =
  fork_for_addon ~base_path (fun config ->
      match cabled_addon_outputs ~config ~run_id ~installation_id output_ids with
      | [] -> ()
      | _ :: _ as output_ids ->
          Patchbay_addon_host.publish_outputs
            ~emit:(fun envelope ->
              emit_best_effort ~label:"addon output" ~config envelope)
            ~run_id ~installation_id
            ~instance_id ~seq ~output_ids)

let recover_addon_acts ~(config : Workspace.config) =
  Patchbay_addon_host.recover ~config
    ~emit:(emit_for_host ~config ~outcome:None)

let recover_fusion_runs ~(config : Workspace.config) =
  Patchbay_fusion_host.recover ~config
    ~emit:(fun ~happened_at ~outcome envelope ->
      emit_for_host ~config ~happened_at ~outcome:(Some outcome) envelope)

let recover_walks ~(config : Workspace.config) =
  Patchbay_walk_host.recover
    ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
    ~config ~exits:(walk_exits ~config)

(* A moment of an approval request, as the approval queue tells it. The
   request's Keeper is the source, so the moment is heard at that Keeper's
   jack and at its groups'. With no Keeper declared under that name there is
   no address to hear it. The event names no owner, so a cable into a group's
   [route_owner] jack hands it out as [dispatch_one] does: the Keeper that
   asked is told the decision by the approval queue itself. *)
let observe_approval_moment ~base_path ~keeper_name ~approval_id ~tool_name
    ~task_id (moment : Keeper_approval_queue.approval_moment) =
  match active_config_for ~base_path with
  | None -> ()
  | Some config -> (
      match keeper_declaration ~config keeper_name with
      | Declaration.Absent ->
          Log.Keeper.info
            "patchbay_runtime: approval moment not routed, no keeper has the \
             name keeper=%s approval=%s"
            keeper_name approval_id
      | Declaration.Retry detail ->
          (* Approval moments have no retained source row. *)
          Log.Keeper.warn
            "patchbay_runtime: approval source directory not read keeper=%s approval=%s: %s"
            keeper_name approval_id detail
      | Declaration.Enqueue _ ->
          let moment =
            match moment with
            | Keeper_approval_queue.Approval_requested ->
                Patchbay_signal.Approval_requested
            | Keeper_approval_queue.Approval_decided
                Keeper_approval_queue_rules_types.Decision.Approve ->
                Patchbay_signal.Approval_approved
            | Keeper_approval_queue.Approval_decided
                (Keeper_approval_queue_rules_types.Decision.Reject
                   (_ : string)) ->
                Patchbay_signal.Approval_rejected
          in
          let task =
            Option.map
              (fun task_id -> (task_id, goals_of_task config ~task_id))
              task_id
          in
          let moved =
            Patchbay_producer.Approval_moved
              { approval_id; keeper_name; tool_name; moment; task }
          in
          emit_best_effort ~label:"approval" ~config
            ~goal_links:(Patchbay_producer.goal_links moved)
            ~subject_owner:(Owner_at_event None)
            (Patchbay_producer.envelope moved))

(* What a Board signal is to the patchbay. An edit, a reaction, a downvote
   and a vote on a comment ring no jack. *)
let board_move_of_signal (signal : Board_dispatch.board_signal) :
    Patchbay_producer.board_move option =
  match signal.kind with
  | Board_dispatch.Board_post_created -> Some Patchbay_producer.Post_published
  | Board_dispatch.Board_comment_added { comment_id; parent_id = _ } ->
      Some
        (Patchbay_producer.Comment_published
           { comment_id = Board.Comment_id.to_string comment_id })
  | Board_dispatch.Board_vote_cast
      {
        target = Board_dispatch.Vote_on_post (_ : string);
        direction = Board.Up;
        voter;
        target_author = _;
      } ->
      Some (Patchbay_producer.Post_upvoted { voter })
  | Board_dispatch.Board_vote_cast
      {
        target = Board_dispatch.Vote_on_post (_ : string);
        direction = Board.Down;
        voter = _;
        target_author = _;
      }
  | Board_dispatch.Board_vote_cast
      {
        target = Board_dispatch.Vote_on_comment (_ : string);
        direction = Board.Up | Board.Down;
        voter = _;
        target_author = _;
      }
  | Board_dispatch.Board_post_updated { content_updated_at = _ }
  | Board_dispatch.Board_reaction_changed
      (_ : Board_dispatch.board_reaction_change) ->
      None

(* The Board tells each write once, after its store took it, so a counter
   names the event. The event carries the post's id and no text of it. A
   sub-board whose name is no patchbay slug has no [board:<slug>] jack: its
   posts are heard at [domain:board].

   A write on a Direct post is no event. Only its author and the Keepers it
   names can open it, and the Board tells them itself; a cable would tell
   another Keeper that the post exists and who wrote it. The post is read as
   a reader the Board names nowhere, who opens every post but a Direct one.

   A write on an Unlisted post is no event either. The Board keeps such a
   post out of every Keeper's feed ([Board_audience]): the runtime writes
   verification requests, verdict receipts and the results of deliberations
   a Keeper asked for this way. A submission and a verdict ring the Task and
   verifier jacks.

   Nothing raised here leaves, but a cancellation: the server's Board hook
   wakes Keepers after this returns. *)
let observe_board_signal ~(config : Workspace.config)
    ({ signal; audience = _ } : Board_dispatch.addressed_board_signal) =
  match board_move_of_signal signal with
  | None -> ()
  | Some move -> (
      try
        match
          Board_dispatch.read_post
            ~reader:Masc_board_handlers.Board_access.Anonymous
            ~post_id:signal.post_id
        with
        | Error (Board.Read_post_not_found (_ : string)) ->
            (* A Direct post, or one the Board dropped since the write. *)
            ()
        | Error
            (( Board.Read_invalid_id (_ : string)
             | Board.Read_comment_not_found (_ : string)
             | Board.Read_source_unavailable (_ : Board.board_error) ) as
             error) ->
            Log.Keeper.warn
              "patchbay_runtime: board write not routed, post %s was not \
               read: %s"
              signal.post_id
              (Board.show_board_read_error error)
        | Ok (post : Board.post) -> (
            match post.visibility with
            | Board.Unlisted | Board.Direct -> ()
            | Board.Public | Board.Internal ->
                let board =
                  Option.bind signal.hearth (fun hearth ->
                      Result.to_option
                        (Patchbay_first_class.validate_slug hearth))
                in
                let (_ : Patchbay_engine.dispatched_effect list) =
                  Patchbay_producer.Board_moved
                    {
                      event_id = next_event_id ~prefix:"board";
                      board;
                      post_id = signal.post_id;
                      move;
                      actor = Some signal.author;
                    }
                  |> Patchbay_producer.envelope
                  |> route_trigger ~config ~subject_owner:(Owner_at_event None)
                in
                ())
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
          Log.Keeper.warn "patchbay_runtime: board write of post %s raised: %s"
            signal.post_id (Printexc.to_string exn))

(* The thunk runs after the commit that wrote the outbox row, with the
   backlog lock released. *)
let chain_task_publication prev config observation =
  let published = prev config observation in
  fun () ->
    published ();
    offer_task_sources ~config

(* A creation and a verdict tell their observers after every lock of the
   commit is released. The commit wrote the outbox row; this routes it. *)
let chain_task_created prev config ~created_by ~task_id ~goal_id =
  prev config ~created_by ~task_id ~goal_id;
  offer_task_sources ~config

let chain_verification_verdict prev config ~task_id ~producer ~authority
    ~verification_id ~decision =
  prev config ~task_id ~producer ~authority ~verification_id ~decision;
  offer_task_sources ~config

let install () =
  if Atomic.compare_and_set installed false true then begin
    Atomic.set Workspace_hooks.prepare_patchbay_task_source_fn
      prepare_patchbay_task_source;
    chain_atomic_hook Workspace_hooks.prepare_task_publication_fn
      chain_task_publication;
    chain_atomic_hook Workspace_hooks.observe_task_created_fn chain_task_created;
    chain_atomic_hook Workspace_hooks.verification_notify_verdict_fn
      chain_verification_verdict;
    let observer_id =
      Tool_dispatch.register_identified_observer observe_tool_dispatch
    in
    Keeper_approval_queue.install_approval_moment_observer
      observe_approval_moment;
    Keeper_lane_addon_runtime.install_success_observer
      (observe_lane_tool_success observer_id);
    Lane_addon_runtime.install_action_settled_observer on_addon_action_settled;
    Lane_addon_runtime.install_observation_committed_observer
      on_addon_observation_committed
  end

(* Runs [work] with the registered config in a fiber of the root switch, after
   the caller's next pause. The caller is a turn that is ending or the loop
   that ran it, and neither waits for routing. Nothing runs when uninstalled,
   shutting down, or [config]'s workspace is not the registered one. *)
let after_turn ~(config : Workspace.config) work =
  if Atomic.get installed then
    match
      ( active_config_for ~base_path:config.base_path,
        Eio_context.get_root_switch_opt () )
    with
    | Some active, Some sw -> (
        try
          Eio.Switch.check sw;
          Eio.Fiber.fork ~sw (fun () ->
              Eio.Fiber.yield ();
              work active)
        with Eio.Cancel.Cancelled _ -> ())
    | Some _, None | None, Some _ | None, None -> ()

let emit_turn_closed ~config ~keeper_name ~turn =
  (* A turn that built its first request is named by its ref, the join key
     its turn record carries. One that ended before then passed no ref and
     gets a minted id. *)
  let event_id =
    match turn with
    | Some turn -> Ids.Turn_ref.to_string turn
    | None -> next_event_id ~prefix:"turn"
  in
  Patchbay_producer.Keeper_turn_closed { event_id; keeper_name }
  |> Patchbay_producer.envelope
  |> emit_best_effort ~label:"turn_closed" ~config

let look_for_idle_group ~config ~keeper_name =
  try on_keeper_idle ~config ~keeper_name () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn "patchbay_runtime: on_keeper_idle raised keeper=%s: %s"
        keeper_name (Printexc.to_string exn)

let on_keeper_turn_closed ~config ~keeper_name ~turn =
  after_turn ~config (fun active ->
      emit_turn_closed ~config:active ~keeper_name ~turn)

let on_keeper_rows_settled ~config ~keeper_name =
  after_turn ~config (fun active ->
      look_for_idle_group ~config:active ~keeper_name)

let on_keeper_turn_finished ~config ~keeper_name ~turn =
  after_turn ~config (fun active ->
      emit_turn_closed ~config:active ~keeper_name ~turn;
      look_for_idle_group ~config:active ~keeper_name)
