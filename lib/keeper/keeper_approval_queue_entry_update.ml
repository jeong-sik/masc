open Keeper_approval_queue_rules
open Keeper_approval_queue_projection
open Keeper_approval_queue_result
open Keeper_approval_queue_registry
open Keeper_approval_queue_persist

(** Read a pending entry by id. Returns [None] if already resolved. *)
let find_pending_entry_unchecked ~id : pending_approval option =
  SMap.find_opt id (Atomic.get pending)
;;

let await_resolved ~id =
  Eio.Condition.loop_no_mutex pending_written (fun () ->
    match find_pending_entry_unchecked ~id with
    | Some (_ : pending_approval) -> None
    | None -> Some ())
;;

let summary_transition_rejection (entry : pending_approval) =
  match entry.exact_attempt with
  | Exact_unbound -> None
  | Exact_bound binding -> Some (Summary_exact_attempt_bound binding)
;;

let persist_pending_entry_unlocked ~map ~(entry : pending_approval) updated_entry =
  let updated = SMap.add entry.id updated_entry map in
  match
    persist_snapshot_unlocked
      ~base_path:entry.audit_base_path
      ~pending_map:updated
      ~delivery_map:(Atomic.get deliveries)
  with
  | Error _ as error -> error
  | Ok () ->
    write_pending updated;
    Ok true
;;

let notify_waiting_approval ~source (entry : pending_approval) =
  let report exn =
    Log.Keeper.warn "approval waiting inventory notification failed keeper=%s: %s"
      entry.keeper_name (Printexc.to_string exn) in
  match Keeper_waiting_inventory_broadcast.changed ~keeper_name:entry.keeper_name ~source with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    (* The queue is already committed. A subscriber's own cancellation is
       observational; the calling fiber's actual cancellation still wins. *)
    (match Fs_compat.execution_context () with
     | Eio_fiber -> Eio.Fiber.check ()
     | Non_eio -> ());
    report exn
  | exception exn -> report exn
;;

type approval_moment =
  | Approval_requested
  | Approval_decided of decision

let approval_moment_observer
  : (base_path:string
     -> keeper_name:string
     -> approval_id:string
     -> tool_name:string
     -> task_id:string option
     -> approval_moment
     -> unit)
      Atomic.t
  =
  Atomic.make
    (fun ~base_path:_ ~keeper_name:_ ~approval_id:_ ~tool_name:_ ~task_id:_ _ -> ())
;;

let install_approval_moment_observer observer =
  Atomic.set approval_moment_observer observer
;;

let tell_approval_moment moment (entry : pending_approval) =
  let report exn =
    Log.Keeper.warn "approval moment observer failed keeper=%s approval=%s: %s"
      entry.keeper_name entry.id (Printexc.to_string exn) in
  match
    (Atomic.get approval_moment_observer)
      ~base_path:entry.audit_base_path
      ~keeper_name:entry.keeper_name
      ~approval_id:entry.id
      ~tool_name:entry.tool_name
      ~task_id:entry.task_id
      moment
  with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    (* The queue has already committed the moment. An observer's own
       cancellation is observational; the calling fiber's actual cancellation
       still wins. *)
    (match Fs_compat.execution_context () with
     | Eio_fiber -> Eio.Fiber.check ()
     | Non_eio -> ());
    report exn
  | exception exn -> report exn
;;

let publish_summary_update ~id =
  let now = Time_compat.now () in
  match find_pending_entry_unchecked ~id with
  | Some updated ->
    notify_waiting_approval ~source:Approval_detail updated;
    record_summary_updated ~now updated
  | None -> ()
;;

let publish_summary_transition ~id = function
  | Ok true ->
    publish_summary_update ~id;
    Ok true
  | Ok false -> Ok false
  | Error error -> Error error
;;

let publish_exact_attempt_transition ~id = function
  | Ok ({ changed = true; _ } as transition) ->
    publish_summary_update ~id;
    Ok transition
  | Ok transition -> Ok transition
  | Error error -> Error error
;;
