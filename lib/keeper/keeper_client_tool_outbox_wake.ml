open Result.Syntax

type receipt_route =
  | Route_ready
  | Route_unpublished
  | Route_catalog_unavailable of Runtime.missing_catalog_model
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
    | `Unavailable missing -> Route_catalog_unavailable missing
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
  | Route_unpublished | Route_catalog_unavailable _ | Route_cannot_consume -> false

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

(* The shutdown waits for admitted intake. Take the snapshot and publish
   its channel pointers in that same intake, so no pointer can outlive a
   purge and enter the next Keeper's queue. *)
let enqueue_receipts ~base_path ~keeper_name intake_token =
  let config = Workspace.default_config base_path in
  let* meta = Keeper_meta_store.read_effective_meta config keeper_name |> failed in
  match meta with
  | None -> Ok `No_route
  | Some meta when not (String.equal meta.name keeper_name) ->
    Error (Notify_failed "the stored Keeper name does not match the receipt queue")
  | Some meta when not (route_can_consume meta) -> Ok `No_route
  | Some _ ->
    (* A stimulus asks any run to read the receipt, so it covers only the
       receipts no execution owns. *)
    let* snapshot =
      Keeper_client_tool_outbox.load ~base_path ~keeper_name
        ~viewer:Keeper_client_tool_outbox.Unowned_only |> failed in
    let receipt_ids = Keeper_client_tool_outbox.receipt_ids snapshot in
    let* () = List.fold_left (fun acc receipt_id ->
      let* () = acc in
      (* The channel is the receipt's own origin, so every notify of one
         receipt builds the same payload and the queue keeps one row. *)
      let* tr_channel =
        Keeper_client_tool_outbox.receipt_origin snapshot ~receipt_id |> failed in
      let stimulus : Keeper_event_queue.stimulus =
        {post_id="keeper-tool-result:" ^ receipt_id;
         urgency=Immediate;arrived_at=Time_compat.now ();
         payload=Tool_result_ready {tr_receipt_id=receipt_id; tr_channel}} in
      (* A queue turn-start is not receipt delivery. Unlike once-delivery,
         pending/outbox dedup permits notification again after a refused or
         failed model turn, until that client ACKs its actual snapshot. *)
      match Keeper_registry_event_queue.enqueue_stimulus_durable_result
          ~intake_token ~base_path keeper_name stimulus with
      | Keeper_registry_event_queue.Stimulus_enqueued | Stimulus_already_present -> Ok ()
      (* The receipt stays in the outbox until its client ACKs it, so the
         first pass after the shutdown releases the intake notifies it. *)
      | Stimulus_shutdown_reserved operation_id -> Error (Intake_shutdown_reserved operation_id)
      | Stimulus_storage_error detail -> Error (Notify_failed detail))
        (Ok ()) receipt_ids in
    Ok (`Ready (not (List.is_empty receipt_ids)))

let notify ~base_path ~keeper_name =
  match Keeper_shutdown_intake_fence.run_durable_intake_if_open ~base_path ~keeper_name
          (enqueue_receipts ~base_path ~keeper_name) with
  | Intake_shutdown_reserved operation_id -> Error (Intake_shutdown_reserved operation_id)
  | Intake_committed (Error error) -> Error error
  | Intake_committed (Ok `No_route) -> Ok ()
  | Intake_committed (Ok (`Ready has_hints)) ->
    (* The live hint and Owner command run after intake is released. *)
    if has_hints then wake_hint ~base_path ~keeper_name;
    (* A receipt an execution owns is not offered to any run, so it gets no
       stimulus. The Owner is told instead, and it starts the execution's
       claim. *)
    Keeper_receipt_wait_resolution.arrived ~base_path ~keeper_name |> failed

type settle_lost_waits = base_path:string -> keeper_name:string -> (unit, string) result

type t =
  { config : Workspace.config
  ; settle_lost_waits : settle_lost_waits
  ; mutable discovering : bool
  }

let create ~config ~settle_lost_waits = {config;settle_lost_waits;discovering=false}

let reconcile supervisor =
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
        (Printexc.to_string exn))) names;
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
