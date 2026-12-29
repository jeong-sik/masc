module Chat_operation = Keeper_chat_operation
module Operation_id = Chat_operation.Operation_id
module Actor = Keeper_owner_actor
module Handle = Keeper_owner_handle

let metadata_fault_detail (Actor.Metadata_persistence_failure detail) = detail

(* The integrity prefix matches [owner_error_of_operation_error], so the
   first refusal and every later one read the same. *)
let operation_fault_detail = function
  | Actor.Operation_availability_failure detail -> detail
  | Actor.Operation_integrity_failure detail ->
    "Keeper chat operation integrity failure: " ^ detail

let retain_operation_fault fault previous =
  match previous with
  | Some (Actor.Operation_integrity_failure _) -> previous
  | None | Some (Actor.Operation_availability_failure _) -> Some fault

let set_metadata_fault (a : Actor.t) ~moves_roster detail =
  let keeper_name = Actor.keeper_name a in
  match a.metadata_error with
  | Some _ -> () (* Sticky until restart; the first detail is the cause. *)
  | None ->
    a.metadata_error <- Some (Actor.Metadata_persistence_failure detail);
    Atomic.set a.owner.meta_write_unsettled true;
    Log.Keeper.error ~keeper_name
      "keeper Owner metadata store fenced: %s" detail;
    (* A failed durable replace or remove can still have changed the file
       before its durability became uncertain. Revalidate that observation. *)
    Keeper_row_broadcast.changed ~keeper_name;
    if moves_roster then Keeper_row_broadcast.roster_changed ();
    Keeper_meta_commit.memory_health_moved Inventory ~base_path:a.owner.base_path ~keeper_name
;;

let set_operation_fault (a : Actor.t) fault =
  let keeper_name = Actor.keeper_name a in
  let previous = a.operation_error in
  let next = retain_operation_fault fault previous in
  a.operation_error <- next;
  match previous, next with
  | None, Some fault ->
    Log.Keeper.error ~keeper_name
      "keeper Owner operation store fenced: %s" (operation_fault_detail fault)
  | Some before, Some after
    when operation_fault_detail before <> operation_fault_detail after ->
    Log.Keeper.error ~keeper_name
      "keeper Owner operation store fault replaced: %s" (operation_fault_detail after)
  | Some _, Some _ | None, None | Some _, None -> ()
;;

let commit_metadata (a : Actor.t) transition =
  let keeper_name = Actor.keeper_name a in
  let base_path = a.owner.base_path in
  let moves_roster = Keeper_meta_commit.creates_or_removes_meta transition.Keeper_owner_reducer.persistence in
  match
    Keeper_meta_commit.commit
      ~on_uncertain:
        (Keeper_meta_commit.observe_uncertain_write
           ~unsettled:a.owner.meta_write_unsettled
           ~base_path
           ~keeper_name
           ~moves_roster)
      a.meta_store transition
  with
  | Error (Keeper_owner_error.Store_unavailable detail as error) ->
    set_metadata_fault a ~moves_roster detail;
    Error error
  | Error
      (Keeper_owner_error.Reducer_rejected _ | Keeper_owner_error.Operation_rejected _ | Keeper_owner_error.Store_fenced _ | Keeper_owner_error.Owner_stopping
      | Keeper_owner_error.Owner_closed as error) ->
    Error error
  | Ok state ->
    let before = Actor.meta a in
    let after = transition.projection.meta in
    let pause_identity = Option.map (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.paused, meta.latched_reason) in
    (* Creating or deleting the meta moves the identity between [None] and
       [Some], so those commits rotate the token too. The turns answer lists
       the Keepers whose meta is stored, so the signal below also tells its
       readers that a Keeper appeared or left. *)
    let token_rotated = pause_identity before <> pause_identity after in
    if token_rotated then
      Atomic.set a.owner.chat_control_token (Random_id.uuid_v7 ());
    a.state <- state;
    Atomic.set a.owner.projection transition.projection;
    if token_rotated then
      Keeper_turn_broadcast.changed ~keeper_name;
    (match transition.persistence with
     | Keeper_owner_reducer.No_persistence -> ()
     | Keeper_owner_reducer.Create_snapshot _ | Keeper_owner_reducer.Replace_snapshot _
     | Keeper_owner_reducer.Remove_snapshot _ ->
       Keeper_row_broadcast.changed ~keeper_name;
       if moves_roster then Keeper_row_broadcast.roster_changed ());
    (* Only a new trace, a created meta or a removed one moves the memory
       health row. *)
    let trace =
      Option.map (fun (meta : Keeper_meta_contract.keeper_meta) ->
        meta.Keeper_meta_contract.runtime.trace_id)
    in
    if not (Option.equal Keeper_id.Trace_id.equal (trace before) (trace after))
    then Keeper_meta_commit.memory_health_moved
      (if moves_roster then Inventory else Health_only) ~base_path ~keeper_name;
    Ok ()
;;

let read_projection_of (a : Actor.t) store =
  Keeper_operation_inventory.read_operation_projection ~meta:(Handle.projection a.owner).meta
    ~base_path:a.owner.base_path ~keeper:(Actor.keeper_name a) store ~now:(a.now ())
;;

let reopen_if_missing (a : Actor.t) =
  let open Result.Syntax in
  let run ~label f =
    Keeper_operation_inventory.run_operation_store ~label f
    |> Result.map_error Keeper_owner_error.owner_error_of_operation_error
  in
  let path = Keeper_chat_operation_store.path a.operation_store in
  let* path_exists =
    run ~label:"probe Keeper chat operation store path" (fun () -> Ok (Sys.file_exists path))
  in
  if path_exists
  then Ok ()
  else
    let* () =
      run ~label:"recreate Keeper chat operation store parent" (fun () ->
        let parent = Filename.dirname path in
        (try Unix.mkdir parent 0o755 with
         | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
        if Sys.is_directory parent
        then Ok ()
        else
          Error
            (Keeper_chat_operation_store.Store_unavailable
               (Printf.sprintf
                  "Keeper chat operation store parent is not a directory: %s"
                  parent)))
    in
    let* () =
      run ~label:"close purged Keeper chat operation store" (fun () ->
        Keeper_chat_operation_store.close a.operation_store)
    in
    let* operation_store =
      run ~label:"reopen purged Keeper chat operation store" (fun () ->
        Keeper_chat_operation_store.open_or_create ~path)
    in
    match read_projection_of a operation_store with
    | Error error ->
      ignore (Keeper_chat_operation_store.close operation_store : (unit, _) result);
      Error (Keeper_owner_error.owner_error_of_operation_error error)
    | Ok projection ->
      a.operation_store <- operation_store;
      a.pending_projection <- None;
      a.operation_error <- None;
      Handle.publish_operation_projection a.owner projection;
      Ok ()
;;

let mark_unavailable a =
  Handle.publish_operation_projection a.Actor.owner
    { (Actor.inventory a) with Keeper_operation_inventory.store_unavailable = true }
;;

let record_error a error =
  (match error with
   | Keeper_chat_operation_store.Store_unavailable detail ->
     set_operation_fault a (Actor.Operation_availability_failure detail);
     mark_unavailable a
   | Keeper_chat_operation_store.Integrity_error detail ->
     set_operation_fault a (Actor.Operation_integrity_failure detail);
     mark_unavailable a
   | Invalid_input _ | Unknown_operation _ | Not_queued _ | Not_running _
   | Idempotency_conflict _ | Native_call_unsettled -> ());
  Keeper_owner_error.owner_error_of_operation_error error
;;

(* Run on the store as it is, with no look at the fence. *)
let run (a : Actor.t) ~label f =
  Keeper_operation_inventory.run_operation_store ~label (fun () -> f a.operation_store)
;;

(* Only a Chat_operation child claims operation rows and can leave a Running
   row mid-settlement; an Autonomous or Maintenance turn reaches the operation
   store only through this Owner fiber, which reopens serially. The reopen
   guard is therefore the chat lane, not "any child in flight": fencing
   recovery behind every lane is what kept msx-retro-mania fenced for 25
   minutes while its autonomous turn ran without pause (2026-09-14, #36203). *)
let chat_child_in_flight a =
  match Actor.turn_in_flight a with
  | Some { Keeper_turn_slot.lane = Keeper_turn_slot.Chat_operation; _ } -> true
  | Some { Keeper_turn_slot.lane = Keeper_turn_slot.Autonomous | Keeper_turn_slot.Maintenance; _ } | None -> false
;;

let project_execution (a : Actor.t) ~claimed_operation_id ~operations execution =
  match a.operation_runner with
  | None -> ()
  | Some runner ->
    let keeper_name = Actor.keeper_name a in
    (try runner.Keeper_operation_runner.on_execution_settled ~keeper_name
       ~claimed_operation_id ~operations ~execution
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn -> Log.Keeper.error ~keeper_name
         "operation projection raised: %s" (Printexc.to_string exn))
;;

(* The store allows one Running leader. Until recovery lifts the fence no
   other child can claim it. A second recovery may find no Running row if the
   first commit actually landed. Keep only the identity, never an assumed
   failure or the operation's input. *)
let remember_projection (a : Actor.t) claimed =
  match a.operation_runner, claimed with
  | Some _, Some id -> a.pending_projection <- Some id
  | None, _ | Some _, None -> ()
;;

let remember_if_fenced (a : Actor.t) claimed =
  match a.operation_error with
  | Some (Actor.Operation_availability_failure _) -> remember_projection a claimed
  | None | Some (Actor.Operation_integrity_failure _) -> ()
;;

(* Recovery runs before the command it guards touches the store, so whatever
   recovery meets, that command wrote nothing and the fence still stands:
   every recovery failure is [Store_fenced], never [Store_unavailable], whose
   commit may have landed, and never [Operation_rejected], which a client
   reads as an answer about its own request (#36205). An integrity failure
   names itself as [operation_fault_detail] does, so this refusal and every
   later one read the same. *)
let fenced_by_recovery a (error : Keeper_chat_operation_store.error) =
  let (_ : Keeper_owner_error.error) = record_error a error in
  match error with
  | Keeper_chat_operation_store.Store_unavailable detail -> Keeper_owner_error.Store_fenced detail
  | Integrity_error detail ->
    Keeper_owner_error.Store_fenced (operation_fault_detail (Actor.Operation_integrity_failure detail))
  | Invalid_input _ | Unknown_operation _ | Not_queued _ | Not_running _
  | Idempotency_conflict _ | Native_call_unsettled ->
    Keeper_owner_error.Store_fenced (Keeper_chat_operation_store.error_to_string error)
;;

(* What a reopened store holds once its interrupted rows are settled: the
   inventory, the batch whose projection an outage cut off, and how many rows
   were settled. *)
let settle_reopened_store (a : Actor.t) =
  let open Result.Syntax in
  let store = a.operation_store in
  let* () = Keeper_chat_preparation_wait.block_preparing_operations store ~now:(a.now ()) in
  (* No chat child is in flight. An active native call may have been
     left by an outage while closing it. Store recovery closes it as
     unknown, while a stored wait returns to the queue. *)
  let* running = run a ~label:"read operation before store recovery" Keeper_chat_operation_store.running_operation_id in
  remember_projection a running;
  let cause = Keeper_chat_operation_settlement.After_store_recovery in
  let* concluded =
    Keeper_operation_runner.settle_concluded store ~keeper_name:(Actor.keeper_name a)
      ~stored_answer:a.stored_answer ~cause ~now:(a.now ())
  in
  let* settled =
    run a ~label:"settle Keeper chat operations after store recovery" (fun store ->
      Keeper_chat_operation_settlement.settle_running_without_executor store ~cause ~now:(a.now ()))
  in
  let* projection = read_projection_of a store in
  match projection.Keeper_operation_inventory.running_operation_id with
  | Some operation_id ->
    Error (Keeper_chat_operation_store.Integrity_error
      (Printf.sprintf "operation %s is still Running after store recovery settled it"
         (Operation_id.to_string operation_id)))
  | None ->
    let* pending = match a.pending_projection with
      | None -> Ok None
      | Some id ->
        run a ~label:"read store recovery settlement" (fun store ->
          Keeper_operation_runner.read_pending_projection store id)
    in
    Ok (projection, pending, List.length concluded + List.length settled)
;;

let recover (a : Actor.t) =
  match a.operation_error with
  | None -> Ok ()
  | Some (Actor.Operation_integrity_failure _ as fault) ->
    Error (Keeper_owner_error.Store_fenced (operation_fault_detail fault))
  | Some (Actor.Operation_availability_failure detail) when chat_child_in_flight a ->
    Error (Keeper_owner_error.Store_fenced detail)
  | Some (Actor.Operation_availability_failure _) ->
    (* The Owner mailbox excludes all store commands here, and no Chat_operation
       child holds the handle (an Autonomous or Maintenance turn reaches the
       store only through this fiber). Reopening is not permission to replay a
       command: only authoritative queued/terminal rows determine the next
       action. *)
    let reopened =
      run a ~label:"recover Keeper operation store" (fun store ->
        let open Result.Syntax in
        let path = Keeper_chat_operation_store.path store in
        let* () = Keeper_chat_operation_store.close store in
        Keeper_chat_operation_store.open_existing ~path)
    in
    let settled =
      Result.bind reopened (fun operation_store ->
        a.operation_store <- operation_store;
        settle_reopened_store a)
    in
    (match settled with
     | Error error -> Error (fenced_by_recovery a error)
     | Ok (projection, pending, count) ->
       a.pending_projection <- None;
       a.operation_error <- None;
       Handle.publish_operation_projection a.owner projection;
       Option.iter (fun (operation_id, operations, execution) ->
         project_execution a ~claimed_operation_id:(Some operation_id) ~operations execution)
         pending;
       Log.Keeper.info ~keeper_name:(Actor.keeper_name a)
         "keeper Owner operation store recovered queued=%d settled=%d"
         projection.Keeper_operation_inventory.queued_count count;
       Ok ())
;;

let release_committed_checkpoints (a : Actor.t) =
  Keeper_operation_inventory.release_committed_checkpoints ~keeper_name:(Actor.keeper_name a)
    ~session_root:a.session_root a.operation_store
;;

let read_projection (a : Actor.t) =
  read_projection_of a a.operation_store |> Result.map_error (record_error a)
;;

let publish_queue_change (a : Actor.t) projection =
  Handle.publish_operation_projection a.owner projection;
  Keeper_waiting_inventory_broadcast.changed
    ~keeper_name:(Actor.keeper_name a)
    ~source:Keeper_waiting_inventory_broadcast.Chat_operation
;;

(* A command can commit before it fails, so its releases are taken
   whatever it returns. *)
let finish_write a result =
  let open Result.Syntax in
  release_committed_checkpoints a;
  let* value = Result.map_error (record_error a) result in
  let* projection = read_projection a in
  publish_queue_change a projection;
  Ok value
;;

(* A command re-examines the fence before it touches the store, so a
   submission is never refused with a stale detail (msx-retro-mania,
   2026-09-14 16:45 KST). An availability fault is retried here while no
   child holds the handle; the other faults stay fenced. The Owner also
   retries an availability fence on its own wake
   ([Keeper_owner_retry_waits.store_recovery_retry_sec]), since a client waiting
   for the lift sends no command (#36205). *)
let write a ~label f =
  Result.bind (recover a) (fun () -> finish_write a (run a ~label f))
;;

let refresh_readiness a =
  write a ~label:"refresh Keeper operation readiness" (fun _ -> Ok ())
;;

(* A read must not be what discovers a closed handle. [recover]
   closes before it reopens, so a reopen that fails leaves this field naming a
   closed database; every command is guarded, so the read then fails with
   "database handle is closed". That string is the closure, not the cause, and
   [retain_operation_fault] lets a new availability failure replace an older
   one -- so the reopen's real reason (the file gone, permission withdrawn, the
   disk full) was overwritten by its own consequence the first time a dashboard
   read or a TUI refresh read the store. The operator was left with a sentence
   that says only that the handle is shut.

   These reads run while the fence is up -- unlike a child, which
   [Keeper_owner_slot.start_next_turn] holds back -- so they are the ones that
   reach it. The recorded fault is returned instead, and the handle is left
   alone; the command path reopens it under its own guard. *)
let read (a : Actor.t) ~label f =
  match a.operation_error with
  | Some fault when not (Keeper_chat_operation_store.is_open a.operation_store) ->
    Error (Keeper_owner_error.Store_fenced (operation_fault_detail fault))
  | Some _ | None -> run a ~label f |> Result.map_error (record_error a)
;;
