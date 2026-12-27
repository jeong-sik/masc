open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

type binding_writer = store:Lane_addon_store.t -> instance_id:string -> Yojson.Safe.t ->
  (unit, Lane_addon_store.binding_write_error) result
let binding_writer_key : binding_writer Eio.Fiber.key = Eio.Fiber.create_key ()
(* Every binding write names the held observation, if any, so the write that
   lands is its commit.
   A write that fails after its rename is visible and commits too: the staged
   writer's contract converges memory before propagating [After_rename].
   Whichever write commits, the commit converges, applies the held settle to
   the state current at that moment and issues any source wakes before this
   mutex is released. Progress commits notify Patchbay and the dashboard.
   The last read wakes other workers, including readers that connected
   while the write was in flight. *)
let notify_change m =
  Lane_addon_instance.announce_machines m;
  !Lane_addon_instance.change_observer ~base_path:m.Lane_addon_instance.base_path

(* The announcements go out before the observer, whose reads can yield: a
   viewer hears of the new screen without waiting for them. *)
let notify_commit m e =
  Lane_addon_instance.announce_machines m;
  Workspace_dataset_event.announce_lane_addon
    ~instance_id:e.Lane_addon_instance.instance_id ~visibility:(Lane_addon_visibility.visibility_to_json e.Lane_addon_instance.visibility);
  !Lane_addon_instance.change_observer ~base_path:m.Lane_addon_instance.base_path

(* A retained installation's cleanup moved. One whose record names no reader is
   told to operators, who alone are shown it. *)
let notify_retained m ~instance_id fields =
  let visibility = Result.value ~default:Lane_addon_visibility.Operator_only (Lane_addon_retained_binding.read_authority fields) in
  Workspace_dataset_event.announce_lane_addon ~instance_id ~visibility:(Lane_addon_visibility.visibility_to_json visibility);
  notify_change m

(* The outputs an observation fills. A webhook's output is filled by the
   request it receives, and rings there. A package whose ports a binding
   names (Lane_webhook_config.is_dynamic_port_package) fills none: each
   binding's request rings its own output. *)
let observed_outputs e =
  if Lane_webhook_config.is_dynamic_port_package e.Lane_addon_instance.package.id then []
  else List.filter (fun (id, _) -> not (List.mem id e.Lane_addon_instance.webhook_outputs)) e.Lane_addon_instance.package.outputs

let observation_committed_observer =
  ref (fun ~base_path:_ ~run_id:_ ~installation_id:_ ~instance_id:_ ~seq:_ ~output_ids:_ -> ())
let install_observation_committed_observer observer = observation_committed_observer := observer
(* Only a declared installation has the id a patch cable names it by, and an
   observation that changed no output's rows has nothing to tell. *)
let notify_observation_committed m (e : Lane_addon_instance.entry) ~seq ~output_ids =
  match e.Lane_addon_instance.configuration, output_ids with
  | None, _ | Some _, [] -> ()
  | Some (owner : Lane_addon_retained_binding.configuration_owner), _ :: _ ->
      try !observation_committed_observer ~base_path:m.Lane_addon_instance.base_path ~run_id:e.Lane_addon_instance.run_id
        ~installation_id:owner.Lane_addon_retained_binding.id ~instance_id:e.Lane_addon_instance.instance_id ~seq ~output_ids
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Log.Misc.warn "Lane observation committed observer failed instance=%s seq=%d: %s"
          e.Lane_addon_instance.instance_id seq (Printexc.to_string exn)
(* Whether the manager holds this entry: [attach_live_entry] puts it in
   [m.entries] and [release_detached] takes it out. *)
let holds m e = match Hashtbl.find_opt m.Lane_addon_instance.entries e.Lane_addon_instance.instance_id with
  | Some held -> held == e
  | None -> false
(* Errors returned to the owner include a filesystem path. Record the
   stage and the operating system's reason before converting to text. *)
let log_publication_failure e (failure : Fs_compat.atomic_replace_failure) =
  let outcome, message = match failure.stage with
    | Before_rename -> "before_rename", "binding was not published"
    | After_rename -> "after_rename", "binding published but durability unconfirmed"
  in
  let reason = match failure.exception_ with
    | Unix.Unix_error (code, _, _) -> Unix.error_message code
    | exn -> Printexc.exn_slot_name exn
  in
  Lane_addon_instance.log_event e Log.Error ~event:"binding" ~outcome (message ^ ": " ^ reason)

(* An instance's record belongs to its entry while the manager holds the
   entry, and to the store afterwards ([release_detached]). [attaching] is
   the one write before that: [attach_live_entry] saves the first record and
   only then lets readers see the entry. *)
let persist ?(attaching = false) m e =
  let committed = ref None in
  let result = Eio.Mutex.use_ro e.Lane_addon_instance.persistence_mutex (fun () ->
  (* Capture mutable state on the owning domain after serializing writes.
     The I/O thread sees only the immutable snapshot. Every write, including
     a late one after detach, derives the file from the same state under this
     mutex, so the last write leaves the record that state calls for.
     An entry the manager let go writes nothing: a configuration pass may
     already have deleted its record. This is read under the mutex, where
     [release_detached] takes the entry out. *)
  if not (attaching || holds m e) then Ok () else
  let held = e.Lane_addon_instance.held in
  let seq, output, refresh_dependents = match held with
    | Some row -> row.Lane_addon_instance.sequence, row.Lane_addon_instance.rows_output, row.Lane_addon_instance.refresh_dependents
    | None -> e.Lane_addon_instance.seq, e.Lane_addon_instance.output, true in
  if Lane_addon_instance.leaves_no_record ~seq ~resource:(Option.map (fun c -> c.Lane_addon_instance.worker.Lane_addon_instance.resource) e.Lane_addon_instance.connection) e.Lane_addon_instance.state
  then (
    let removed = Lane_addon_instance.offload (fun () ->
        Lane_addon_store.remove_binding m.Lane_addon_instance.store ~instance_id:e.Lane_addon_instance.instance_id) in
    Result.iter_error (fun _ ->
        Lane_addon_instance.log_event e Log.Error ~event:"binding" ~outcome:"removal_failed"
          "could not remove the empty worker record") removed;
    removed)
  else
    let proposed = match held with
      | Some row when not e.Lane_addon_instance.stopping -> row.Lane_addon_instance.settle e.Lane_addon_instance.state
      | Some _ | None -> e.Lane_addon_instance.state in
    let json = `Assoc (Lane_addon_instance.entry_fields_with ~state:proposed ~seq ~output
      ~action_schema:(Lane_addon_instance.advertised_action_schema e) e) in
    let write = match Eio.Fiber.get binding_writer_key with
      | Some write -> write
      | None -> (fun ~store ~instance_id json -> Lane_addon_store.save_binding_staged store ~instance_id json) in
    let commit ~unconfirmed = Option.iter (fun row ->
      e.Lane_addon_instance.seq <- seq; e.Lane_addon_instance.output <- output; e.Lane_addon_instance.held <- None;
      if not e.Lane_addon_instance.stopping then e.Lane_addon_instance.state <- unconfirmed (row.Lane_addon_instance.settle e.Lane_addon_instance.state);
      if refresh_dependents then Lane_addon_instance_inputs.wake_dependents m e;
      committed := Some (seq, row.Lane_addon_instance.changed_ports)) held in
    match Lane_addon_instance.offload (fun () -> write ~store:m.Lane_addon_instance.store ~instance_id:e.Lane_addon_instance.instance_id json) with
    | Ok () ->
        commit ~unconfirmed:Fun.id;
        (* The first publication identifies a replacement for open package
           questions. A retry also restores any withdrawn result address. *)
        let first_publication = seq = 1 && Option.is_none e.Lane_addon_instance.package.presentation.study in
        if Option.is_some !committed && (first_publication || e.Lane_addon_instance.observation_failed)
           && not e.Lane_addon_instance.stopping && e.Lane_addon_instance.state = Lifecycle.Attached then (
          e.Lane_addon_instance.observation_failed <- false;
          Lane_addon_instance.notify_question_target e);
        notify_commit m e;
        Ok ()
    | Error (Lane_addon_store.Binding_rejected detail) ->
        Lane_addon_instance.log_event e Log.Error ~event:"binding" ~outcome:"rejected"
          "worker record rejected before publication";
        Error detail
    | Error (Lane_addon_store.Binding_publication_failed failure) ->
        let detail = Fs_compat.atomic_replace_failure_to_string failure in
        let detail = match failure.Fs_compat.stage, held with
          | Fs_compat.Before_rename, (Some _ | None) | Fs_compat.After_rename, None -> detail
          | Fs_compat.After_rename, Some _ ->
              let detail = "binding published with unconfirmed durability: " ^ detail in
              commit ~unconfirmed:(fun state -> Lane_addon_instance.failed_state state (Lifecycle.Persistence_failed detail));
              detail in
        (match failure.Fs_compat.stage with
         | Fs_compat.After_rename -> notify_commit m e
         | Fs_compat.Before_rename -> ());
        (match failure.exception_ with
         | Eio.Cancel.Cancelled _ -> Printexc.raise_with_backtrace failure.exception_ failure.backtrace
         | _ -> log_publication_failure e failure; Error detail)) in
  (* Told after the mutex is released, so the observer never runs inside the
     commit's no-yield step. *)
  Option.iter (fun (seq, output_ids) -> notify_observation_committed m e ~seq ~output_ids) !committed;
  result
let failed ?(refresh_dependents = true) m e cause =
  if not e.Lane_addon_instance.stopping then (e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e cause; Lane_addon_instance.notify_exports m e);
  match persist m e with
  | Ok () -> if refresh_dependents then Lane_addon_instance_inputs.wake_dependents m e
  | Error error ->
    if not e.Lane_addon_instance.stopping then
      e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e (Lifecycle.Persistence_failed (Lifecycle.failure_to_string cause ^ "; binding persistence: " ^ error))
    else Log.Misc.error "Lane stopped binding persistence: %s" error
(* A command whose outcome is unknown marks its installation failed and owes
   it one observation: the worker lives, and what it lists next says what the
   command did. An entry is failed with a live worker and no end in sight
   only through here ([standing] reads it as [Recovering]), so every wait on
   such an entry ends with the observation asked for here. [failed] writes
   the binding, and a caller cancelled in that write owes the observation
   all the same: [wake] neither yields nor raises. *)
let outcome_unknown m e detail =
  Fun.protect ~finally:(fun () -> Lane_addon_instance.wake e)
    (fun () -> failed m e (Lifecycle.Effect_outcome_unknown detail))
(* A detached worker is settled once a cleanup attempt has ended, whichever
   way. Its fiber may still be winding down or waiting for a retry; what the
   declaration depends on is the verdict on the container. Detach waits for
   this before it touches the declaration. *)
let settled (e : Lane_addon_instance.entry) =
  not e.Lane_addon_instance.cleanup_running
  (* A start that is still running owns the create it has not resolved, the
     same rule [stop_entry] follows. When that start fails, the state turns
     Failed before the run fiber ends and before the cleanup is forked, so the
     state alone would let a waiting Detach report a failure of its own. *)
  && not (e.Lane_addon_instance.running && Option.is_none e.Lane_addon_instance.connection)
  && (match e.Lane_addon_instance.state with
      | Lifecycle.Detached _ | Lifecycle.Failed _ -> true
      | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ -> false)
let rec await_settled (e : Lane_addon_instance.entry) =
  if settled e then
    (match e.Lane_addon_instance.state with
     | Lifecycle.Failed failed -> Error (Lifecycle.failed_to_string failed)
     | Lifecycle.Detached _ | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ -> Ok ())
  else (Eio.Condition.await_no_mutex e.Lane_addon_instance.changed; await_settled e)
let fork_isolated ~sw f =
  Eio.Switch.check sw;
  Eio.Fiber.fork ~sw (fun () ->
  try f () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Log.Misc.error "Lane Add-on background boundary: %s" (Printexc.to_string exn))
(* Lets a detached entry go. From then on the instance's record belongs to
   the store: a configuration pass deletes the binding of an instance this
   process no longer holds when a newer one supersedes it, and its receipts
   after it ([remove_superseded]). [retained_action] reads a binding with no
   receipt as an instance that never took the request, so a binding written
   again after that removal would turn a request the worker ran into one that
   never reached it. The entry therefore leaves [m.entries] under the
   persistence mutex: a binding write that began earlier lands first, and
   [persist] writes nothing for an entry it does not find there. The wait is
   the persists already queued on that mutex, and it is not cancelled, so
   every caller lets the entry go as it did when this did not wait. The
   run and the cleanup of one entry both come here, and the entry is let go
   once: the second finds it no longer held. *)
let release_detached m e =
  let let_go = Eio.Cancel.protect (fun () -> Eio.Mutex.use_ro e.Lane_addon_instance.persistence_mutex (fun () ->
    let ended = holds m e && Lane_addon_instance.is_detached e.Lane_addon_instance.state && not e.Lane_addon_instance.running && not e.Lane_addon_instance.cleanup_running in
    if ended then Hashtbl.remove m.Lane_addon_instance.entries e.Lane_addon_instance.instance_id;
    ended)) in
  if let_go then (Lane_addon_instance_inputs.wake_dependents m e; Lane_addon_instance.announce_machines m; m.Lane_addon_instance.configuration_nudge ())
let publish_resource lifecycle e resource detail =
  Lane_addon_resource_events.publish lifecycle
    { instance_id = e.Lane_addon_instance.instance_id; run_id = e.Lane_addon_instance.run_id;
      package_id = e.Lane_addon_instance.package.id; package_revision = e.Lane_addon_instance.package.revision;
      resource; detail }
let namespace ~instance_id seq output =
  let prefix value = Lane_addon_types.observation_prefix ~instance_id seq ^ value in
  { output with rows = List.map (fun (row : row) -> { row with
      id = prefix row.id; lane_id = instance_id ^ "/" ^ row.lane_id;
      related_ids = List.map prefix row.related_ids }) output.rows }
let add_output_bytes left right =
  if left > Int64.sub Int64.max_int right
  then Error "namespaced observation size overflow"
  else Ok (Int64.add left right)
let namespace_allowance ~instance_id seq output =
  let escaped_bytes value =
    Int64.of_int (String.length (Yojson.Safe.to_string (`String value)) - 2) in
  let lane_prefix = escaped_bytes (instance_id ^ "/") in
  let row_prefix = escaped_bytes (Lane_addon_types.observation_prefix ~instance_id seq) in
  List.fold_left (fun total (row : row) ->
    let* total = total in
    let* total = add_output_bytes total lane_prefix in
    let* total = add_output_bytes total row_prefix in
    List.fold_left (fun total _ -> let* total = total in add_output_bytes total row_prefix)
      (Ok total) row.related_ids) (Ok 0L) output.rows
type observation_writer = store:Lane_addon_store.t -> instance_id:string -> seq:int ->
  sources:Yojson.Safe.t -> output -> (unit, Lane_addon_store.observation_write_error) result
let observation_writer_key : observation_writer Eio.Fiber.key = Eio.Fiber.create_key ()
(* [output] as the instance's observation [seq], and the [ports] whose rows it
   changes. The committed observation is [committed], of [committed_seq]. *)
let named_observation ~instance_id ~max_bytes ~ports ~committed_seq ~committed ~seq output =
  (* The declared observation envelope also bounds the host representation:
     package-controlled relation lists cannot manufacture extra retained
     capacity. The allowance is never negative, so this one check also covers
     the package's own bytes. *)
  let* allowance = namespace_allowance ~instance_id seq output in
  let* namespaced_bytes = add_output_bytes
    (Int64.of_int (String.length (Yojson.Safe.to_string (output_to_json output)))) allowance in
  let* () =
    if namespaced_bytes <= Int64.of_int max_bytes
    then Ok () else Error "namespaced observation exceeds the declared host observation envelope" in
  (* Judged against the committed observation, which the write that follows does
     not move. A row id carries its observation's sequence, so the new rows
     take the committed sequence to be compared. *)
  let changed = match ports with
    | [] -> []
    | _ :: _ ->
        changed_outputs ~instance_id ports ~committed
          ~next:(namespace ~instance_id committed_seq output).rows in
  Ok (changed, namespace ~instance_id seq output)
(* What the installation observed last before this worker: the record of the
   instance that did and the rows. [None] when no worker of it has observed.
   An unreadable record of the installation may hold that observation unless
   its instance is older than the one found. *)
let previous_observation ~store ~run_id ~(owner : Lane_addon_retained_binding.configuration_owner) =
  let* stored = Lane_addon_store.read_bindings store in
  let reading = Lane_addon_retained_binding.split_retained stored.Lane_addon_store.readable in
  let last = Lane_addon_retained_binding.Installation_map.find_opt (run_id, owner.id)
    (Lane_addon_retained_binding.last_observed reading.Lane_addon_retained_binding.readable) in
  let may_hold_it (fault : Lane_addon_retained_binding.retained_fault) =
    Lane_addon_retained_binding.owner_concerns ~id:owner.id ~source_path:owner.source_path fault.fault_owner
    && (match last, fault.fault_instance with
        | Some found, Some unreadable ->
            String.compare unreadable found.Lane_addon_retained_binding.instance_id > 0
        | Some _, None | None, (Some _ | None) -> true) in
  let faults = reading.Lane_addon_retained_binding.faults
    @ List.map Lane_addon_retained_binding.fault_of_unreadable stored.Lane_addon_store.unreadable in
  match List.find_opt may_hold_it faults, last with
  | Some fault, (Some _ | None) -> Error (Lane_addon_retained_binding.blocking_fault_detail fault)
  | None, None -> Ok None
  | None, Some last ->
      let* output = Lane_addon_store.read_observation ~instance_id:last.instance_id ~seq:last.committed
        ~max_bytes:last.max_reply_bytes store in
      Ok (Some (last, output.rows))
(* The named outputs of the package that a retained record ran. *)
let declared_outputs (record : Lane_addon_retained_binding.retained_binding) =
  let* package = Json_decode_fields.required_member (`Assoc record.binding_fields) "package" in
  let* outputs = Json_decode_fields.required_member package "outputs" in
  Lane_addon_json.object_ outputs
(* A worker that has observed nothing changes every output that selects rows.
   Its first observation does not announce the ones that the earlier package
   had too, over the same Lanes, and whose rows are the ones observed last, so
   a restart does not ring a cable again for rows it rang for. An output that
   the earlier package did not have told nobody of its rows, also when they
   were there. An output that selects no rows yet, such as one that waits for
   another installation, stays silent and rings once it has some. *)
let changed_since_previous_worker m e ~changed output =
  match e.Lane_addon_instance.configuration with
  | Some owner when e.Lane_addon_instance.seq = 0 && changed <> [] ->
      let store = m.Lane_addon_instance.store and run_id = e.Lane_addon_instance.run_id in
      let ports = e.Lane_addon_instance.package.outputs in
      let compared = Lane_addon_instance.offload (fun () ->
        let* previous = previous_observation ~store ~run_id ~owner in
        match previous with
        | None -> Ok changed
        | Some (last, committed) ->
            let* before = declared_outputs last in
            let instance_id = last.Lane_addon_retained_binding.instance_id in
            let next = (namespace ~instance_id last.committed output).rows in
            let repeated = List.filter (fun (id, selection) ->
              (match List.assoc_opt id before with
               | Some declared -> output_selection_of_json declared = Ok selection
               | None -> false)
              && changed_outputs ~instance_id [id, selection] ~committed ~next = []) ports in
            Ok (List.filter (fun id -> not (List.mem_assoc id repeated)) changed)) in
      (match compared with
       | Ok changed -> changed
       | Error detail ->
           Log.Misc.warn "Lane instance %s announces every output that selects rows: the last observation of installation %s could not be read: %s"
             e.Lane_addon_instance.instance_id owner.Lane_addon_retained_binding.id detail;
           changed)
  | Some _ | None -> changed
let commit_output ?(refresh_dependents = true) m e ~sources output =
  (* A held observation is committed before another is written, so at most
     one is held and the next sequence follows the committed one. *)
  let* () = match e.Lane_addon_instance.held with None -> Ok () | Some _ -> persist m e in
  let seq = e.Lane_addon_instance.seq + 1 in
  let instance_id = e.Lane_addon_instance.instance_id in
  let write = match Eio.Fiber.get observation_writer_key with
    | Some write -> write
    | None -> (fun ~store ~instance_id ~seq ~sources output ->
        Lane_addon_store.append_observation store ~instance_id ~seq ~sources output) in
  (* Only the entry's own loop commits rows, so [e.seq] and [e.output] stay
     what they are here until this commit is written. A loop cancelled while its
     answer is named, or during the write below, never publishes it. *)
  let* changed, output =
    let committed_seq = e.Lane_addon_instance.seq and committed = e.Lane_addon_instance.output.rows in
    let max_bytes = Lane_addon_types.max_reply_bytes e.Lane_addon_instance.package in
    let ports = match e.Lane_addon_instance.configuration with None -> [] | Some _ -> observed_outputs e in
    let* changed, named = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      named_observation ~instance_id ~max_bytes ~ports ~committed_seq ~committed ~seq output) in
    Ok (changed_since_previous_worker m e ~changed output, named) in
  let published = Lane_addon_instance.offload (fun () -> write ~store:m.Lane_addon_instance.store ~instance_id ~seq ~sources output) in
  (* A renamed file reserves its sequence: it is held, never rewritten, and
     published by the binding write that names it. *)
  let hold settle =
    e.Lane_addon_instance.held <- Some {Lane_addon_instance.sequence = seq; rows_output = output; changed_ports = changed;
                    refresh_dependents; settle} in
  match published with
  | Ok () ->
    (* Commit and the chosen wakes are one step. Preserve a newer state,
       such as a failure that arrived during the binding write. *)
    let held_from = e.Lane_addon_instance.state in
    hold (fun current -> if current = held_from then Lifecycle.Attached else current);
    persist m e
  | Error (Lane_addon_store.Observation_rejected detail) -> Error detail
  | Error (Lane_addon_store.Publication_failed {failure;verification_error}) ->
    let cause=Lane_addon_store.observation_write_error_to_string
      (Lane_addon_store.Publication_failed {failure;verification_error}) in
    let detail = match failure.Fs_compat.stage with
      | Fs_compat.Before_rename -> cause
      | Fs_compat.After_rename -> "observation published with unconfirmed durability: " ^ cause in
    let saved = match failure.stage with
      | Fs_compat.Before_rename -> Ok ()
      | Fs_compat.After_rename ->
        hold (fun current -> Lane_addon_instance.failed_state current (Lifecycle.Persistence_failed detail));
        persist m e in
    if refresh_dependents then Lane_addon_instance_inputs.wake_dependents m e;
    (match failure.exception_ with
     | Eio.Cancel.Cancelled _ -> Printexc.raise_with_backtrace failure.exception_ failure.backtrace
     | _ -> match saved with
       | Ok () -> Error detail
       | Error error -> Error (detail ^ "; binding persistence: " ^ error))
