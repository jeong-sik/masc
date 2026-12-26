open Result.Syntax

type receipt_route =
  | Route_ready
  | Route_unpublished
  | Route_cannot_consume

let receipt_route (meta : Keeper_meta_contract.keeper_meta) =
  let candidate_can_consume id =
    match Runtime.get_runtime_by_id id with
    | None -> false
    | Some runtime ->
      match runtime.Runtime_instance.execution with
      | Runtime_execution.Codex_app_server _ | Runtime_execution.Claude_code _
      | Runtime_execution.Acp _ -> true
      | Runtime_execution.Agent_core _ -> true
  in
  match Keeper_meta_contract.runtime_route_of_keeper_name meta.name with
  | None ->
    (match Runtime_startup_state.get () with
     | Not_initialized | Setup_required _ -> Route_unpublished
     | Available -> Route_cannot_consume)
  | Some route ->
    match Runtime.resolve_assignment route with
    | `Missing -> Route_cannot_consume
    | `Lane lane ->
      (* Dispatch may reorder candidates after quota/auth failure, and an
         operator Keeper's walk goes on into its spare candidates. Every
         reachable owner must be able to consume the receipt. *)
      match
        Runtime_lane.walk_ids
          (Runtime.lane_walk ~keeper_name:meta.name
             ~spill:(Runtime.spill_of_keeper ~keeper_name:meta.name) lane)
      with
      | _ :: _ as candidates when List.for_all candidate_can_consume candidates -> Route_ready
      | [] | _ :: _ -> Route_cannot_consume

let route_can_consume meta =
  match receipt_route meta with
  | Route_ready -> true
  | Route_unpublished | Route_cannot_consume -> false

let wake_hint ~base_path ~keeper_name =
  try
    match Keeper_registry.wakeup_running ~intent:Keeper_registry.Reactive_signal
        ~base_path keeper_name with
    | Keeper_registry.Signaled -> ()
    | Deferred_unregistered | Deferred_not_running _ | Deferred_lifecycle _ -> ()
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Log.Keeper.warn ~keeper_name "tool result wake hint failed: %s"
      (Printexc.to_string exn)

type notify_error =
  | Intake_shutdown_reserved of Keeper_shutdown_types.Operation_id.t
  | Notify_failed of string

let notify_error_to_string = function
  | Intake_shutdown_reserved operation_id ->
    Keeper_registry_event_queue.shutdown_reserved_detail operation_id
  | Notify_failed detail -> detail

let failed result = Result.map_error (fun detail -> Notify_failed detail) result

module Outbox = Keeper_client_tool_outbox
module Ids = Set_util.StringSet

(* The outbox owns delivery. A failed autonomous turn can retire only
   the right of its particular inputs to start another turn on their own.
   A new turn, including an Owner's turn, still carries the original bytes. *)
type automatic_wakes = { unowned : Outbox.snapshot; held : Ids.t }

type eligibility =
  | Can_wake
  | Held
  | No_unowned_result

let eligibility view ~receipt_id =
  if not (Outbox.contains_receipt view.unowned ~receipt_id) then No_unowned_result
  else if Ids.mem receipt_id view.held then Held
  else Can_wake
;;

let read_wakes ~base_path ~keeper_name ~prune =
  let* unowned = Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Unowned_only in
  let held =
    match Keeper_registry.get ~base_path keeper_name with
    | None -> Ids.empty
    | Some entry ->
      let { Keeper_registry_types.held_result_wakes; _ } = Keeper_registry.turns_here entry in
      let held = Atomic.get held_result_wakes in
      if not prune || Ids.is_empty held then held
      else (
        (* Only discovery, under the wake lock, can retire a hold.
           Consumed results and owned results have no automatic wake. *)
        let pending = Ids.filter (fun receipt_id ->
            Outbox.contains_receipt unowned ~receipt_id) held in
        if pending != held then Atomic.set held_result_wakes pending;
        pending)
  in
  Ok { unowned; held }
;;

let automatic_wakes ~base_path ~keeper_name =
  read_wakes ~base_path ~keeper_name ~prune:false
;;

(* A closing tool reaches a Terminal_effect case only for a post-effect
   or unknown outcome. A proven pre-effect refusal is Contract_violation.
   An unavailable attempt observation alone does not prove dispatch. *)
let stops_automatic_replay : Keeper_runtime_failure_route.route -> bool = function
  | Wait_for_stated_release _ | Retry_after_observed _ | Rotate_now _ -> false
  | Exhausted_visible_alive { terminal } ->
    match terminal with
    | Provider_attempt_effect_fenced Fenced_effect_attempted
    | Tool_correction_lost Fenced_effect_attempted
    | Terminal_effect_dependency_unavailable | Terminal_effect_policy_rejection
    | Terminal_effect_runtime_failure | Terminal_effect_workflow_rejection
    | Terminal_effect_operator_cancelled -> true
    | Provider_attempt_effect_fenced Fenced_observation_unavailable
    | Tool_correction_lost Fenced_observation_unavailable
    | Deterministic_request | Session_claim_refused | Transcript_refused
    | Contract_violation | Protocol_error | Config_mismatch | Provider_integration
    | Unmodeled_empty_completion | Internal_opaque -> false
;;

let selected_result (selection : Keeper_event_queue_state.pending_selection) =
  match selection.source.payload with
  | Tool_result_ready { tr_receipt_id; _ } -> Some tr_receipt_id
  | Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
  | Schedule_due _ | Connector_attention _ | Hitl_resolved _ | Ask_answered _
  | Completion_authority_rejected _ | Task_cancelled _ | Workspace_message _
  | Delegate_completed _ | Composition_completed _ | Fork_completed _
  | Check_run_finished _ | Task_outcome _ | Patchbay_event _ -> None
;;

(* Serialize a hold with discovery from its outbox read through enqueue.
   There is no second store to commit on the failure path. The exact lane
   that attempted the effect owns the set, even if a same-name Keeper has
   already taken over. Discovery takes this lock inside its intake. A failed
   turn takes only this lock, so it never waits for an intake to open. *)
module Base = Keeper_registry_types.Registry_base_path

let with_wake_lock ~owner ~keeper_name f =
  let base_path = Base.to_string owner in
  let* path = Keeper_official_client_paths.outbox_dir ~base_path ~keeper_name in
  Ok (Keeper_receipt_admission.with_lock ~path f)
;;

let after_failure ~(entry : Keeper_registry.registry_entry) ~route ~selections =
  if not (stops_automatic_replay route) then Ok ()
  else
    match List.filter_map selected_result selections with
    | [] -> Ok ()
    | ids ->
      let* () =
        with_wake_lock ~owner:(Base.of_entry entry) ~keeper_name:entry.name (fun () ->
          let { Keeper_registry_types.held_result_wakes = held; _ } =
            Keeper_registry.turns_here entry
          in
          Atomic.set held (List.fold_left (fun acc id -> Ids.add id acc) (Atomic.get held) ids))
      in
      Log.Keeper.info ~keeper_name:entry.name
        "turn failure: held tool result wakes keeper=%s lane=%s failure=%s receipts=%s"
        entry.name
        (Keeper_lane.Id.to_string (Keeper_lane.id entry.lane))
        (Keeper_runtime_failure_route.route_class_label route)
        (String.concat "," ids);
      Ok ()
;;

(* Every eligible receipt is committed in one queue transaction. *)
let enqueue_unowned ~intake_token ~base_path ~keeper_name =
  let* view = read_wakes ~base_path ~keeper_name ~prune:true in
  let snapshot = view.unowned in
  let rec collect acc = function
    | [] -> Ok (List.rev acc)
    | id :: rest when Ids.mem id view.held -> collect acc rest
    | receipt_id :: rest ->
      let* tr_channel = Outbox.receipt_origin snapshot ~receipt_id in
      collect ({ Keeper_event_queue.tr_receipt_id = receipt_id; tr_channel } :: acc) rest
  in
  let* results = collect [] (Outbox.receipt_ids snapshot) in
  match results with
  | [] -> Ok { Keeper_event_queue_state.wake_pending = false; deferred = false }
  | _ :: _ ->
    Keeper_registry_event_queue.enqueue_tool_results ~intake_token ~base_path keeper_name results
;;

(* The shutdown waits for admitted intake. Read the stored name, take the
   snapshot and publish its channel pointers in that same intake, so no
   pointer can outlive a purge and enter the next Keeper's queue. *)
let discover ~base_path ~keeper_name intake_token =
  let config = Workspace.default_config base_path in
  let* meta = Keeper_meta_store.read_effective_meta config keeper_name |> failed in
  match meta with
  | None -> Ok `No_route
  | Some meta when not (String.equal meta.name keeper_name) ->
    Error (Notify_failed "the stored Keeper name does not match the receipt queue")
  | Some meta when not (route_can_consume meta) -> Ok `No_route
  | Some _ ->
    let queued =
      with_wake_lock ~owner:(Base.of_input_exn base_path) ~keeper_name (fun () ->
        enqueue_unowned ~intake_token ~base_path ~keeper_name)
    in
    Ok (`Ready (Result.join queued))
;;

let notify_here ~base_path ~keeper_name =
  match Keeper_shutdown_intake_fence.run_durable_intake_if_open ~base_path ~keeper_name
          (discover ~base_path ~keeper_name) with
  | Intake_shutdown_reserved operation_id -> Error (Intake_shutdown_reserved operation_id)
  | Intake_committed (Error error) -> Error error
  | Intake_committed (Ok `No_route) -> Ok ()
  | Intake_committed (Ok (`Ready queued)) ->
    (* The live hint and Owner command run after intake is released. *)
    let queued =
      match queued with
      | Error _ as error -> error
      | Ok { Keeper_event_queue_state.wake_pending; deferred } ->
        (* The signal can be lost after commit. Every replay repairs it
           for matching pending rows, even when no new row fits. *)
        if wake_pending then wake_hint ~base_path ~keeper_name;
        if deferred then Error Keeper_event_queue_state.capacity_error else Ok ()
    in
    (* A receipt an execution owns is not offered to any run, so it gets no
       stimulus. The Owner is told instead, and it starts the execution's
       claim. A failure to queue the other receipts does not decide whether
       that execution may resume its wait. *)
    match queued, Keeper_receipt_wait_resolution.arrived ~base_path ~keeper_name with
    | Ok (), informed -> failed informed
    | Error detail, Ok () -> Error (Notify_failed detail)
    | Error detail, Error other ->
      Error (Notify_failed (detail ^ "; owner notice: " ^ other))
;;

(* Its queue and the results it holds back are in its process. A shutdown is
   reserved here. *)
let rec notify ~base_path ~keeper_name =
  match Keeper_own_process.find ~base_path ~keeper_name with
  | None -> notify_here ~base_path ~keeper_name
  | Some process ->
    (match Keeper_shutdown_intake_fence.shutdown_operation_id ~base_path ~keeper_name with
     | Some operation_id -> Error (Intake_shutdown_reserved operation_id)
     | None ->
       (match process.command Take_tool_results with
        | Ok taken -> failed taken
        | Error (Rejected error) -> Error (Notify_failed (Keeper_owner_error.error_to_string error))
        | Error (Not_taken detail) -> Error (Notify_failed detail)
        | Error Ended_without_it ->
          Eio.Promise.await process.given_back;
          notify ~base_path ~keeper_name))
;;

type settle_open_runs = base_path:string -> unit
type settle_lost_waits = base_path:string -> keeper_name:string -> (unit, string) result

type t =
  { config : Workspace.config
  ; settle_open_runs : settle_open_runs
  ; settle_lost_waits : settle_lost_waits
  ; mutable discovering : bool
  }

let create ~config ~settle_open_runs ~settle_lost_waits =
  {config;settle_open_runs;settle_lost_waits;discovering=false}

let reconcile supervisor =
  (* First, so the receipts written now are notified by this same pass. *)
  (match supervisor.settle_open_runs ~base_path:supervisor.config.base_path with
   | () -> ()
   | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
   | exception exn -> Log.Server.warn "open background runs were not settled: %s"
       (Printexc.to_string exn));
  let* names = Keeper_meta_store.retained_keeper_names_read_only_result supervisor.config in
  List.iter (fun keeper_name ->
    (match notify ~base_path:supervisor.config.base_path ~keeper_name with
    | Ok () -> ()
    (* The shutdown announces itself, and this pass repeats while the hold
       lasts, so the hold is a routine line rather than a warning. *)
    | Error (Intake_shutdown_reserved operation_id) ->
      Log.Keeper.routine ~keeper_name "unread tool result held by shutdown operation=%s"
        (Keeper_shutdown_types.Operation_id.to_string operation_id)
    | Error (Notify_failed detail) -> Log.Keeper.warn ~keeper_name "unread tool result retained: %s" detail
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> Log.Keeper.warn ~keeper_name "unread tool result recovery raised: %s"
        (Printexc.to_string exn));
    (match supervisor.settle_lost_waits ~base_path:supervisor.config.base_path ~keeper_name with
    | Ok () -> ()
    | Error detail -> Log.Keeper.warn ~keeper_name "receipt wait not settled: %s" detail
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> Log.Keeper.warn ~keeper_name "receipt wait settlement raised: %s"
        (Printexc.to_string exn)))
    (List.filter
       (fun keeper_name ->
          Keeper_own_process.is_here ~base_path:supervisor.config.base_path ~keeper_name)
       names);
  Ok ()

let pulse ~sw supervisor =
  Eio.Switch.check sw;
  if not supervisor.discovering then (
    supervisor.discovering <- true;
    let release () = supervisor.discovering <- false in
    try
      Eio.Switch.check sw;
      Eio.Fiber.fork ~sw (fun () ->
        Fun.protect ~finally:release (fun () ->
          Eio.Fiber.yield ();
          match reconcile supervisor with
          | Ok () -> ()
          | Error detail -> Log.Server.warn "unread tool result discovery failed: %s" detail
          | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
          | exception exn -> Log.Server.warn "unread tool result discovery raised: %s"
              (Printexc.to_string exn)))
    with exn ->
      let bt = Printexc.get_raw_backtrace () in
      release ();
      Printexc.raise_with_backtrace exn bt)
