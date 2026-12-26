module Chat_operation = Keeper_chat_operation
module Operation_id = Chat_operation.Operation_id

type operation_projection =
  { queued_count : int
  ; oldest_queued_created_at : float option
  ; has_claimable_queued : bool
  ; channel_observation_due : bool
  ; next_runtime_retry_wake : float option
  ; running_operation_id : Operation_id.t option
  ; terminal_count : int
  ; interrupted_count : int
  ; store_unavailable : bool
  }

type operation_acceptance =
  { operation : Chat_operation.t
  ; existing : bool
  ; queued_count : int
  }

type connector_acceptance =
  | Ordinary_turn of operation_acceptance
  | Channel_fork of Keeper_fork_admission.receipt

let operation_projection_equal
      (left : operation_projection)
      (right : operation_projection)
  =
  Int.equal left.queued_count right.queued_count
  && Option.equal Float.equal left.oldest_queued_created_at right.oldest_queued_created_at
  && Bool.equal left.has_claimable_queued right.has_claimable_queued
  && Bool.equal left.channel_observation_due right.channel_observation_due
  && Option.equal Float.equal left.next_runtime_retry_wake right.next_runtime_retry_wake
  && Option.equal Operation_id.equal left.running_operation_id right.running_operation_id
  && Int.equal left.terminal_count right.terminal_count
  && Int.equal left.interrupted_count right.interrupted_count
  && Bool.equal left.store_unavailable right.store_unavailable
;;

let run_operation_store ~label f =
  try Systhread_host.run ~label f with
  (* [Systhread_host.run] awaits — a cancellation point. Folding Cancelled
     into [Store_unavailable] misreported keeper cancellation as a store
     outage and let the owner continue past its own cancellation. *)
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Error
      (Keeper_chat_operation_store.Store_unavailable
         (Printf.sprintf "%s raised: %s" label (Printexc.to_string exn)))
;;

let operation_projection_of_inventory ~channel_observation_due ~has_claimable_queued ~next_runtime_retry_wake inventory =
  { queued_count = inventory.Keeper_chat_operation_store.queued_count
  ; oldest_queued_created_at = inventory.oldest_queued_created_at
  ; has_claimable_queued
  ; channel_observation_due
  ; next_runtime_retry_wake
  ; running_operation_id = inventory.running_operation_id
  ; terminal_count = inventory.terminal_count
  ; interrupted_count = inventory.interrupted_count
  ; store_unavailable = false
  }
;;

let read_operation_projection ~meta ~base_path ~keeper operation_store ~now =
  run_operation_store ~label:"keeper chat operation projection" (fun () ->
    let open Result.Syntax in
    let* inventory = Keeper_chat_operation_store.inventory operation_store in
    let stale = ref false in
    let* has_claimable_queued =
      if inventory.Keeper_chat_operation_store.queued_count = 0 then Ok false
      else Keeper_chat_operation_queue.has_claimable_queued
        ~may_start:(Keeper_fork_order.may_start ~base_path ~keeper ~meta
          ~unavailable:(fun () -> stale := true)) operation_store ~now
    in
    (* Read eligibility and its next time transition using the same instant.
       If the deadline passes before the sleeper is armed, the cached deadline
       still schedules an immediate wake instead of disappearing from a scan. *)
    let* next_runtime_retry_wake =
      Keeper_chat_operation_queue.next_runtime_retry_wake operation_store ~now
    in
    Ok (operation_projection_of_inventory
          ~channel_observation_due:!stale ~has_claimable_queued ~next_runtime_retry_wake inventory))
;;

(* Every batch a restart settlement just failed, read back as committed. The
   settlement interrupts a batch's head; the store fails its members with it. *)
let interrupted_batches operation_store interrupted =
  let open Result.Syntax in
  let* reversed =
    List.fold_left
      (fun result (operation : Chat_operation.t) ->
         let* reversed = result in
         let* members =
           Keeper_chat_operation_store.batch_operations operation_store
             ~operation_id:operation.operation_id
         in
         Ok (List.rev_append members reversed))
      (Ok []) interrupted
  in
  Ok (List.rev reversed)
;;

(* Remove the retained files that the store's confirmed commits released.
   This runs in the Owner fiber after the store call returns and before the
   command's caller resumes, so the caller cannot retain the same file again
   while it is being removed.

   The session lock is tried, never waited for. Its holder may be a long
   canonical save, a Librarian publication or another process, and waiting
   would stall every command in this mailbox behind it, with no bound across
   processes. A released file is named by no execution, so leaving it is
   safe and [Keeper_retained_checkpoint_sweep] removes it at the next startup.
   A failed removal is logged the same way; the command result stands. *)
let release_committed_checkpoints ~keeper_name ~session_root operation_store =
  List.iter (fun released ->
    let sha256 = Agent_core_sha256.to_hex
        (Keeper_chat_operation_store.released_reference released).Keeper_checkpoint_ref.sha256 in
    match Keeper_checkpoint_store.release_retained ~session_root released with
    | Ok () -> ()
    | Error Keeper_checkpoint_store.Lock_held_elsewhere ->
      Log.Keeper.info ~keeper_name
        "released retained checkpoint %s is left for the startup sweep: its session lock is held"
        sha256
    | Error (Keeper_checkpoint_store.Release_failed detail) ->
      Log.Keeper.warn ~keeper_name "released retained checkpoint %s was not removed: %s"
        sha256 detail)
    (Keeper_chat_operation_store.take_released_checkpoints operation_store)
;;

(* What one restart settlement did with the calls it found Active on Running
   rows, for the operator. [routine] entries stay below the level the log file
   keeps, so this one is Info. A requeued operation ends in the operation
   store like any other; the same id in the next start's entry is an operation
   that was cut off again. Nothing reads the entry back to decide anything. *)
let log_restart_settlement ~keeper_name ~observations ~interrupted_here =
  let ids keep =
    List.filter_map
      (fun ((observed : Keeper_chat_operation_settlement.restart_native_call), _) ->
         if keep observed
         then Some (`String (Operation_id.to_string observed.operation.operation_id))
         else None)
      observations
  in
  let requeued = ids (fun observed -> not (interrupted_here observed)) in
  let failed = ids interrupted_here in
  let unreadable =
    List.length (List.filter (fun (_, terminal) -> Result.is_error terminal) observations)
  in
  Log.Keeper.emit Log.Info ~keeper_name
    ~details:
      (`Assoc
         [ "event_kind", `String "keeper_restart_settlement"
         ; "requeued", `List requeued
         ; "failed", `List failed
         ; "unreadable_journals", `Int unreadable
         ])
    (Printf.sprintf
       "restart settlement requeued %d and failed %d chat operation(s) holding an active native call; %d journal(s) unreadable"
       (List.length requeued) (List.length failed) unreadable)
;;
