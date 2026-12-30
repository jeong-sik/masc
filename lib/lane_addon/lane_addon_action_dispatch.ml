open Lane_addon_types
open Result.Syntax

exception Action_persistence_failed of string
(* The receipt table gave no move where [perform_action] has one to make. The
   message names the request and the place. *)
exception Action_move_refused of string
type 'a patchbay_executor = Package_at_revision of string | Host_webhook of 'a
type patchbay_admission = Worker_unavailable | Admitted of Yojson.Safe.t
let current_receipt = function
  | Lane_addon_instance.Action_in_progress { receipt; saved = _ } | Lane_addon_instance.Action_publication_failed receipt -> receipt
type action_origin =
  | Caller_action
  | Patchbay_action of { run_id : string; installation_id : string; action_id : string;
                         executor : Lane_addon_instance.patchbay_host_action patchbay_executor }
  | Scheduled_action of { take_turn : Lane_addon_instance.take_turn }
let patchbay_action_requester = "patchbay_runtime"
type action_writer = store:Lane_addon_store.t -> instance_id:string -> request_id:string ->
  Yojson.Safe.t -> (unit, string) result
let action_writer_key : action_writer Eio.Fiber.key = Eio.Fiber.create_key ()
let save_action_unlocked m (receipt : Lane_addon_action.receipt) =
  let write = match Eio.Fiber.get action_writer_key with
    | None -> (fun ~store ~instance_id ~request_id json ->
        Lane_addon_store.save_action store ~instance_id ~request_id json)
    | Some write -> write in
  Lane_addon_instance.offload (fun () -> write ~store:m.Lane_addon_instance.store ~instance_id:receipt.instance_id
    ~request_id:receipt.request_id (Lane_addon_action.to_json receipt))
let save_action m receipt = Eio.Mutex.use_ro m.Lane_addon_instance.action_mutex (fun () -> save_action_unlocked m receipt)
(* The receipt after [event], as the table extracted from proofs/lane_action
   decides it, or [None] when the table leaves the receipt as it is. [saved]
   is the state its caller holds as saved: the value a worker keeps for the
   request in hand, the state of a receipt in the queue, or the state a
   reader found in the file. It is not always [receipt.state]:
   [perform_action] keeps provisional receipts in memory. The table sets the
   state alone. Each caller fills detail, executor and result. *)
let move ~saved (receipt : Lane_addon_action.receipt) event =
  Option.map (fun state -> {receipt with Lane_addon_action.state})
    (Lane_action_laws.next saved event)
(* [action_mutex] protects the receipt and its outstanding repair together.
   Detach can release the entry while a write yields. Keep only the receipt
   until a writer confirms it, independently of that worker's lifetime. *)
let remember_action_repair m (receipt : Lane_addon_action.receipt) =
  Hashtbl.replace m.Lane_addon_instance.action_repairs (receipt.instance_id, receipt.request_id) receipt
let repair_action_unlocked m ~instance_id ~request_id =
  let key = instance_id, request_id in
  match Hashtbl.find_opt m.Lane_addon_instance.action_repairs key with
  | None -> Ok ()
  | Some receipt ->
      let* () = save_action_unlocked m receipt in
      Hashtbl.remove m.Lane_addon_instance.action_repairs key;
      Ok ()
let action_settled_observer =
  ref (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> ())
let install_action_settled_observer observer = action_settled_observer := observer
(* Called with no mutex held, after the terminal receipt is on disk. The
   worker's run loop calls it, so an observer that raises must not end the
   worker. *)
let notify_action_settled m e (receipt : Lane_addon_action.receipt) =
  (* An action, its result, and even the caller's request id can contain
     private data. Report only the state the host has committed. *)
  let level = match receipt.state with
    | Confirmed -> Log.Info
    | Failed_before_effect | Outcome_unknown -> Log.Warn
    | Queued | Running -> Log.Error in
  let outcome = Lane_addon_action.state_name receipt.state in
  Lane_addon_instance.log_event e level ~event:"action" ~outcome ("action " ^ outcome);
  try !action_settled_observer ~base_path:m.Lane_addon_instance.base_path ~instance_id:receipt.instance_id
    ~request_id:receipt.request_id ~requester:receipt.requester
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Log.Misc.warn "Lane action settled observer failed request=%s: %s"
      receipt.request_id (Printexc.to_string exn)
let finalize_actions m e =
  (* The worker's lifetime owns dispatch. Cleanup never replays work against a
     replacement incarnation. Remaining queued work is known not to have run. *)
  let ended ~saved (receipt : Lane_addon_action.receipt) detail =
    Option.map (fun (moved : Lane_addon_action.receipt) ->
        let detail = match receipt.detail with None -> detail | Some previous -> previous ^ "; " ^ detail in
        {moved with detail = Some detail})
      (move ~saved receipt Lane_action_laws.Owner_gone) in
  (* A worker holds a request from its queued receipt to the save of a
     settled one, and the queue holds queued receipts, so the table has a
     move for each. If it has none the receipt is left as it is. *)
  let unmoved (receipt : Lane_addon_action.receipt) =
    Log.Misc.error "Lane action finalization: the receipt table has no move for request %s; receipt left as it is"
      receipt.request_id in
  let finish receipt = function
    | Ok () -> notify_action_settled m e receipt
    | Error message ->
        Lane_addon_instance.log_event e Log.Error ~event:"action" ~outcome:"persistence_failed"
          "action receipt could not be saved";
        Log.Misc.error "Lane action finalization persistence: %s" message in
  (match e.Lane_addon_instance.current_action with
   | None -> ()
   | Some current ->
       let settled = Eio.Mutex.use_ro m.Lane_addon_instance.action_mutex (fun () ->
         let receipt = match current with
           | Lane_addon_instance.Action_publication_failed receipt ->
               (* A reader may already have completed this repair. *)
               Some receipt
           | Lane_addon_instance.Action_in_progress {receipt; saved} ->
               let detail = match saved with
                 | Lane_addon_action.Queued -> "worker lifetime ended before dispatch"
                 | Lane_addon_action.Running | Lane_addon_action.Confirmed
                 | Lane_addon_action.Failed_before_effect | Lane_addon_action.Outcome_unknown ->
                     "worker lifetime ended before a durable action result; no automatic retry" in
               (match ended ~saved receipt detail with
                | Some interrupted -> remember_action_repair m interrupted; Some interrupted
                | None -> unmoved receipt; None) in
         Option.map (fun (receipt : Lane_addon_action.receipt) ->
           receipt, repair_action_unlocked m ~instance_id:receipt.instance_id ~request_id:receipt.request_id)
           receipt) in
       e.Lane_addon_instance.current_action <- None;
       Option.iter (fun (receipt, written) -> finish receipt written) settled);
  Queue.transfer e.Lane_addon_instance.schedule_waiters e.Lane_addon_instance.action_queue;
  Queue.iter (fun queued ->
    match ended ~saved:queued.Lane_addon_instance.receipt.state queued.Lane_addon_instance.receipt "worker lifetime ended while request was queued" with
    | Some receipt -> finish receipt (save_action m receipt)
    | None -> unmoved queued.Lane_addon_instance.receipt) e.Lane_addon_instance.action_queue;
  Queue.clear e.Lane_addon_instance.action_queue
let perform_action m e (c : Lane_addon_instance.connection) ({Lane_addon_instance.receipt = queued; host_action; take_turn} as request) =
  let hold ~saved receipt = e.Lane_addon_instance.current_action <- Some (Lane_addon_instance.Action_in_progress {receipt; saved}) in
  (* [admit_action] saved this receipt before it queued it. *)
  hold ~saved:queued.state queued;
  (* The saved state at each place below has a move for its event. A refusal
     ends the worker before the next step, the call to the worker included,
     and [finalize_actions] then settles the request the worker holds. *)
  let after ~saved place event (receipt : Lane_addon_action.receipt) =
    match move ~saved receipt event with
    | Some receipt -> receipt
    | None -> raise (Action_move_refused (Printf.sprintf
        "request %s: the receipt table has no move at %s" receipt.request_id place)) in
  let settle_unasked place event detail =
    let receipt = {(after ~saved:queued.state place event queued) with detail = Some detail} in
    match save_action m receipt with
    | Ok () -> e.Lane_addon_instance.current_action <- None; notify_action_settled m e receipt
    | Error error -> raise (Action_persistence_failed error) in
  let executor = match host_action with None -> Some c.Lane_addon_instance.resource | Some _ -> None in
  let running = {(after ~saved:queued.state "the dispatch record"
    Lane_action_laws.Dispatch_recorded queued) with executor} in
  (* The start is held as saved before the turn is over. The end of a turn can
     yield, and a stop at that moment has to find a request that started. *)
  let record_start () =
    let* () = save_action m running in
    hold ~saved:running.state running;
    Ok () in
  match take_turn record_start with
  | Lane_addon_instance.Ledger_unread ->
      e.Lane_addon_instance.current_action <- None;
      Queue.add request e.Lane_addon_instance.schedule_waiters
  | Lane_addon_instance.Ledger_busy ->
      (* It waits behind the others, and the loop comes back to it. *)
      e.Lane_addon_instance.current_action <- None;
      Queue.add request e.Lane_addon_instance.action_queue
  | Lane_addon_instance.Taken_back ->
      settle_unasked "a withdrawn request" Lane_action_laws.Withdrawn
        "the schedule no longer owes this action; the worker was not asked"
  | Lane_addon_instance.Start_recorded (Error message) ->
      settle_unasked "a failed dispatch record" Lane_action_laws.Dispatch_record_failed
        ("dispatch record could not be persisted: " ^ message)
  | Lane_addon_instance.Start_recorded (Ok ()) ->
      (* From here to the last save the file says [running.state], whatever
         the receipt in hand says. *)
      let hold_ahead receipt = hold ~saved:running.state receipt in
      let unkept place receipt =
        after ~saved:running.state place Lane_action_laws.Result_not_kept receipt in
      let result = try
        match host_action with
        | None ->
            let arguments = Lane_addon_action.arguments ~instance_id:e.Lane_addon_instance.instance_id
              ~request_id:running.request_id ~action:running.action in
            Result.map (fun answer -> answer, None) (c.Lane_addon_instance.act ~arguments)
        | Some host ->
            let answer, detail = host.Lane_addon_instance.perform ~max_reply_bytes:(Lane_addon_types.max_reply_bytes e.Lane_addon_instance.package) in
            Ok (answer, Some detail)
      with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Printexc.to_string exn) in
      let finished = match result with
        | Error message -> {(unkept "a missing package result" running) with
            detail = Some ("dispatched action has no valid package result: " ^ message)}
        | Ok (package_result, host_detail) ->
            (* Held in memory only. Its state is the one to write if the
               result is not kept. *)
            let received = {(unkept "a received package result" running) with
              result = Some package_result.result;
              detail = Some "package result received; evidence and receipt durability not yet established"} in
            (* Filesystem publication can fail after rename. Preserve the
               received payload before either evidence or receipt writes yield. *)
            hold_ahead received;
            let sources = `Assoc ["kind", `String "lane_action";
              "request", Lane_addon_action.to_json running;
              "package_status", Lane_action_wire.status_json package_result.Lane_addon_action.status] in
            (* A receipt alone never advances the observation sequence.
               An actual packet with empty rows does. *)
            let evidence = match host_action, package_result.output with
              | None, Some output -> Lane_addon_instance_record.commit_output m e ~sources output
              | Some _, _ | None, None -> Ok () in
            (match evidence with
             | Error message -> {(unkept "uncommitted evidence" received) with
                 detail = Some ("package returned a result but its evidence was not committed: " ^ message)}
             | Ok () ->
                 let detail = match host_detail, package_result.output with
                   | Some detail, _ -> detail
                   | None, None -> "package outcome recorded without a new observation"
                   | None, Some _ -> "outcome reported by the package; interpret its result and retained evidence" in
                 {(after ~saved:running.state "a kept package result"
                     (Lane_action_laws.Package_answered package_result.status) received) with
                   detail = Some detail}) in
      hold_ahead finished;
      (* Asked before the save, so that a refusal cannot replace an exception
         the save raises. *)
      let not_kept = unkept "a failed result save" finished in
      let uncertain message =
        let detail = match finished.detail with
          | None -> "action result persistence failed: " ^ message
          | Some previous -> previous ^ "; action result persistence failed: " ^ message in
        let receipt = {not_kept with detail = Some detail} in
        remember_action_repair m receipt;
        e.Lane_addon_instance.current_action <- Some (Lane_addon_instance.Action_publication_failed receipt) in
      (* Publish the save outcome to readers before releasing their serializer.
         A post-rename fsync error must not expose its visible terminal JSON as
         a confirmed result while failure handling yields to other fibers. *)
      let saved = Eio.Mutex.use_ro m.Lane_addon_instance.action_mutex (fun () ->
        match save_action_unlocked m finished with
        | Ok () -> e.Lane_addon_instance.current_action <- None; Ok ()
        | Error message -> uncertain message; Error message
        | exception exn ->
            let backtrace = Printexc.get_raw_backtrace () in
            uncertain (Printexc.to_string exn);
            Printexc.raise_with_backtrace exn backtrace) in
      (match saved with
       | Ok () -> notify_action_settled m e finished
       | Error message -> raise (Action_persistence_failed ("action result persistence: " ^ message)))

let retained_action_unlocked m ~instance_id ~request_id =
  (* A failed parent sync can leave a confirmed file visible. Repair before
     reading it, including after the original entry has been detached. *)
  let* () = repair_action_unlocked m ~instance_id ~request_id in
  let* json = Lane_addon_instance.offload (fun () -> Lane_addon_store.load_action m.Lane_addon_instance.store ~instance_id ~request_id) in
  match json with
  | None -> Ok None
  | Some json ->
      let* receipt = Lane_addon_action.of_json json in
      let* () = if receipt.instance_id = instance_id && receipt.request_id = request_id then Ok ()
        else Error "retained receipt belongs to a different request" in
      let active = match Hashtbl.find_opt m.Lane_addon_instance.entries instance_id with
        | Some e when e.Lane_addon_instance.running ->
            let owns (queued : Lane_addon_action.receipt) = queued.request_id = request_id in
            let queued_in = Queue.fold (fun owned queued -> owned || owns queued.Lane_addon_instance.receipt) false in
            Option.fold ~none:false ~some:(fun action -> owns (current_receipt action)) e.Lane_addon_instance.current_action
              || queued_in e.Lane_addon_instance.action_queue
              || queued_in e.Lane_addon_instance.schedule_waiters
        | _ -> false in
      (* The table is asked with the state read from the file, and it leaves a
         settled receipt as it is. The value a worker holds for its own
         request is not changed here. *)
      let* recovered = if active then Ok None else
        match move ~saved:receipt.state receipt Lane_action_laws.Owner_gone with
        | None -> Ok None
        | Some moved ->
            (match receipt.state with
             | Lane_addon_action.Running -> Ok (Some {moved with
                 detail = Some "original worker no longer runs; dispatched outcome is unknown and will not be replayed"})
             | Lane_addon_action.Queued -> Ok (Some {moved with
                 detail = Some "original worker no longer runs; queued request was not dispatched"})
             | Lane_addon_action.Confirmed | Lane_addon_action.Failed_before_effect
             | Lane_addon_action.Outcome_unknown ->
                 Error "the receipt table moved a settled receipt") in
      (match recovered with None -> Ok (Some receipt)
       | Some receipt -> let* () = save_action_unlocked m receipt in Ok (Some receipt))
let action_status m args =
  let* instance_id = Lane_addon_operation.request_result (Lane_addon_json.text args "instance_id") in let* request_id = Lane_addon_operation.request_result (Lane_addon_json.text args "request_id") in
  Eio.Mutex.use_ro m.Lane_addon_instance.action_mutex (fun () ->
    let* receipt = Lane_addon_operation.runtime_result (retained_action_unlocked m ~instance_id ~request_id) in
    match receipt with None -> Error (Lane_addon_operation.Request_rejected "unknown action request")
    | Some receipt -> Ok (Lane_addon_action.to_json receipt))
type action_reading =
  | Action_held of Lane_addon_action.receipt
  | No_action_held
  | No_instance_record
(* The receipt is read before the binding. [remove_superseded] takes an
   instance's binding before its receipts, so a binding that is on disk after
   a receipt was found missing means the instance never took the request.
   [scheduled_act] also removes a receipt, when a save of its act failed and
   nothing was queued: that request was not taken either. A receipt file
   deleted by hand while its binding stays is outside that order. A binding
   written again after its removal would be too, and [persist] writes none for
   an instance the manager let go ([release_detached]). Read the other way
   round, a removal between the two reads would pass for an instance that never
   took the request. A binding that could not be read shows neither: the open
   can fail on a path that holds no file. *)
let retained_action ~config ~instance_id ~request_id =
  Eio_context.run_on_owner_domain (fun () ->
    let m = Lane_addon_instance.manager config in
    Eio.Mutex.use_ro m.Lane_addon_instance.action_mutex (fun () ->
      let* receipt = retained_action_unlocked m ~instance_id ~request_id in
      match receipt with
      | Some receipt -> Ok (Action_held receipt)
      | None ->
          let* stored = Lane_addon_instance.offload (fun () -> Lane_addon_store.read_binding m.Lane_addon_instance.store ~instance_id) in
          (match stored with
           | { Lane_addon_store.readable = []; unreadable = [] } -> Ok No_instance_record
           | { Lane_addon_store.readable = _ :: _; unreadable = _ } -> Ok No_action_held
           | { Lane_addon_store.readable = []; unreadable = issue :: _ } ->
               Error (issue.Lane_addon_store.path ^ ": " ^ issue.detail))))
let patchbay_connection (e : Lane_addon_instance.entry) ~action_id ~executor =
  let matching_port = match executor, e.Lane_addon_instance.configuration with
    | Package_at_revision expected, Some owner ->
        String.equal owner.Lane_addon_retained_binding.revision expected && not (List.mem action_id e.Lane_addon_instance.webhook_actions)
    | Host_webhook _, Some _ -> List.mem action_id e.Lane_addon_instance.webhook_actions
    | (Package_at_revision _ | Host_webhook _), None -> false in
  match Lane_addon_instance.readiness e with
  | Lane_addon_instance.Ready connection when e.Lane_addon_instance.running && matching_port -> Some connection
  | Lane_addon_instance.Ready _ | Lane_addon_instance.Unready _ | Lane_addon_instance.Gone -> None

let authorize_patchbay_act (e : Lane_addon_instance.entry) (owner : Lane_addon_retained_binding.configuration_owner) = function
  | Package_at_revision revision ->
      let* () = if String.equal owner.Lane_addon_retained_binding.revision revision then Ok ()
        else Error (Lane_addon_operation.Policy_rejected "selected Lane package revision changed") in
      (* The engine sends an act only for a cable of an operator's patch
         ([Patchbay_engine.Operator_declared]). *)
      Lane_addon_visibility.require_visibility_for_caller
        ~access:Lane_addon_sources.Operator_configuration
        ~keeper_caller:Keeper_access.Operator_keeper_turn
        ~scope:Keeper_access_scope.Private_mutate e.Lane_addon_instance.visibility
  | Host_webhook host ->
      (* Only the exact applied operator declaration grants host transport. *)
      let matches_owner = match host.Lane_addon_instance.identity, e.Lane_addon_instance.visibility with
        | Lane_webhook_config.Keeper name, Lane_addon_visibility.Keeper_only owner -> String.equal name owner
        | Installation, (Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only) -> true
        | Keeper _, (Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only) | Installation, Lane_addon_visibility.Keeper_only _ -> false in
      if matches_owner && String.equal owner.Lane_addon_retained_binding.revision host.Lane_addon_instance.configuration_revision
      then Ok () else Error (Lane_addon_operation.Policy_rejected "webhook grant does not own this Lane incarnation")

(* The connection of a worker that takes a scheduled act now. One that is
   starting or leaving takes none. Neither does one whose process ended before
   this runtime noticed: it no longer offers the action port that its package
   declares. *)
let scheduled_connection (e : Lane_addon_instance.entry) = match e.Lane_addon_instance.connection with
  | Some connection when e.Lane_addon_instance.running && e.Lane_addon_instance.started && not e.Lane_addon_instance.stopping ->
      (match e.Lane_addon_instance.package.action_tool, connection.Lane_addon_instance.worker.Lane_addon_instance.action_schema () with
       | Some _, None -> None
       | Some _, Some _ | None, (Some _ | None) -> Some connection)
  | Some _ | None -> None

(* [action_mutex] is held by the caller. *)
let admit_action_unlocked ?caller ~origin m args =
  let* instance_id = Lane_addon_operation.request_result (Lane_addon_json.text args "instance_id") in
  let* incarnation = Lane_addon_operation.request_result (Lane_addon_json.text args "expected_incarnation") in let* request_id = Lane_addon_operation.request_result (Lane_addon_json.text args "request_id") in
  let* requester = match caller with Some value when String.trim value <> "" -> Ok value
    | _ -> Error (Lane_addon_operation.Request_rejected "Lane action requires an authenticated caller") in
  let* () = if incarnation = instance_id then Ok () else Error (Lane_addon_operation.Request_rejected "stale action incarnation") in
  let patch_request_id = Result.is_ok (Patchbay_addon_chain.hex_digest_of_request_id request_id) in
  let* host_action = match origin, patch_request_id with
    | (Caller_action | Scheduled_action _), false -> Ok None
    | (Caller_action | Scheduled_action _), true -> Error (Lane_addon_operation.Policy_rejected "Patchbay owns this action delivery ID")
    | Patchbay_action _, false -> Error (Lane_addon_operation.Request_rejected "invalid Patchbay action delivery ID")
    | Patchbay_action {executor=Package_at_revision _; _}, true -> Ok None
    | Patchbay_action {executor=Host_webhook host; _}, true -> Ok (Some host) in
  let* action = match List.assoc_opt "action" args with Some (`Assoc _ as action) -> Ok action
    | _ -> Error (Lane_addon_operation.Request_rejected "action requires an object") in
  let* action = Lane_addon_operation.request_result (Lane_addon_action.canonical action) in
  let arguments action = Lane_addon_action.arguments ~instance_id ~request_id ~action in
  let retained_action = match host_action with None -> action | Some host -> host.Lane_addon_instance.retained_input in
  let* retained_action = Lane_addon_operation.request_result (Lane_addon_action.canonical retained_action) in
  let* retained_arguments = Lane_addon_operation.request_result (Lane_addon_action.canonical (arguments retained_action)) in
  let input_sha256 = Lane_addon_action.input_digest retained_arguments in
  let take_turn = match origin with
    | Scheduled_action {take_turn} -> take_turn
    | Caller_action | Patchbay_action _ -> fun record -> Lane_addon_instance.Start_recorded (record ()) in
  let* previous = Lane_addon_operation.runtime_result (retained_action_unlocked m ~instance_id ~request_id) in
  let authorize (e : Lane_addon_instance.entry) =
      match origin, e.Lane_addon_instance.configuration with
        | (Caller_action | Scheduled_action _), (Some _ | None) ->
            (match Yojson.Safe.Util.member "action_id" action with
             | `String id when List.mem id e.Lane_addon_instance.webhook_actions ->
                 Error (Lane_addon_operation.Policy_rejected "the declared outbound webhook port requires a Patchbay delivery")
             | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null | `List _ | `Assoc _ -> Ok ())
        | Patchbay_action target, Some owner when String.equal owner.Lane_addon_retained_binding.id target.installation_id
            && String.equal e.Lane_addon_instance.run_id target.run_id -> authorize_patchbay_act e owner target.executor
        | Patchbay_action _, (Some _ | None) ->
            Error (Lane_addon_operation.Policy_rejected "selected Lane incarnation does not own the Patchbay target") in
  let commit (e : Lane_addon_instance.entry) (connection : Lane_addon_instance.owned_connection) =
      let c = connection.Lane_addon_instance.worker in
      let* () = match host_action with
        | Some _ -> Ok () (* The cable and the selected host own this typed action. *)
        | None ->
            let* name, schema = match e.Lane_addon_instance.package.action_tool, c.Lane_addon_instance.action_schema () with
              | Some name, Some schema -> Ok (name, schema)
              | (Some _ | None), (Some _ | None) ->
                  Error (Lane_addon_operation.Request_rejected "worker has no available advertised action port") in
            let* () = Lane_addon_operation.runtime_result (Lane_addon_action.validate_schema schema) in
            let* _ = Lane_addon_operation.request_result (Lane_addon_action.validate_input ~schema ~name (arguments action)) in
            Ok () in
      let receipt : Lane_addon_action.receipt = {instance_id; incarnation; request_id; requester;
        executor = None; input_sha256; action = retained_action; state = Queued; result = None; detail = None} in
      let* () = Lane_addon_operation.runtime_result (save_action_unlocked m receipt) in
      (* Persistence yields. Detach and host shutdown may have completed while
         the file was written; do not queue against a retired owner. *)
      if not e.Lane_addon_instance.running || e.Lane_addon_instance.stopping then (
        let* retired = Lane_addon_operation.runtime_result (Option.to_result
          ~none:"the receipt table has no move for a request whose worker retired"
          (move ~saved:receipt.state receipt Lane_action_laws.Owner_gone)) in
        let receipt = {retired with
          detail = Some "worker retired before the queued request entered its dispatch loop"} in
        let* () = Lane_addon_operation.runtime_result (save_action_unlocked m receipt) in Ok (Admitted (Lane_addon_action.to_json receipt)))
      else (
        Queue.add {Lane_addon_instance.receipt; host_action; take_turn} e.Lane_addon_instance.action_queue;
        Lane_addon_instance.wake ~request:Lane_addon_instance.Run_actions e;
        Ok (Admitted (Lane_addon_action.to_json receipt))) in
  let kept, same_caller, same_input = match previous with
    | Some receipt -> true, receipt.requester = requester, receipt.input_sha256 = input_sha256
    | None -> false, false, false in
  match Lane_action_laws.admission_of kept same_caller same_input, previous with
  | Lane_action_laws.Refuse_other_caller, Some _ ->
      Error (Lane_addon_operation.Request_rejected "request identity belongs to a different authenticated caller")
  | Lane_action_laws.Refuse_other_input, Some _ ->
      Error (Lane_addon_operation.Request_rejected "request_id already names different action input")
  | Lane_action_laws.Return_kept, Some receipt -> Ok (Admitted (Lane_addon_action.to_json receipt))
  (* The table takes a request exactly when no receipt is kept, so no
     request reaches this arm. *)
  | Lane_action_laws.(Refuse_other_caller | Refuse_other_input | Return_kept), None
  | Lane_action_laws.Take_new, Some _ ->
      Error (Lane_addon_operation.Runtime_failed "the admission table disagrees with the retained receipt")
  | Lane_action_laws.Take_new, None ->
      (* Reading the retained receipt yielded. Only now, with the action
         mutex held and no prior receipt, can a lost selection be released. *)
      match origin, Hashtbl.find_opt m.Lane_addon_instance.entries instance_id with
      | (Patchbay_action _ | Scheduled_action _), None -> Ok Worker_unavailable
      | Patchbay_action target, Some e when
          Option.is_none (patchbay_connection e ~action_id:target.action_id ~executor:target.executor) ->
          Ok Worker_unavailable
      | Caller_action, None -> Error (Lane_addon_operation.Request_rejected "unknown active instance")
      | Caller_action, Some e ->
          let* () = authorize e in
          if not e.Lane_addon_instance.running || e.Lane_addon_instance.stopping then Error (Lane_addon_operation.Request_rejected "action worker is stopped or detaching")
          else (match e.Lane_addon_instance.connection with
            | Some connection when e.Lane_addon_instance.started -> commit e connection
            | Some _ when Lane_addon_instance.can_retry_binding e ->
                Error (Lane_addon_operation.Request_rejected
                  "initial observation failed. Resolve the observation error and request Observe before sending an action")
            | Some _ | None -> Error (Lane_addon_operation.Request_rejected "action worker initialization pending"))
      | Scheduled_action _, Some e ->
          let* () = authorize e in
          (match scheduled_connection e with
           | Some connection -> commit e connection
           | None -> Ok Worker_unavailable)
      | Patchbay_action target, Some e ->
          let* () = authorize e in
          (* Checking Keeper access can yield. A retired worker still
             owns nothing until [commit] saves its first receipt. *)
          match patchbay_connection e ~action_id:target.action_id ~executor:target.executor with
          | Some connection -> commit e connection
          | None -> Ok Worker_unavailable
let admit_action ?caller ~origin m args =
  Eio.Mutex.use_ro m.Lane_addon_instance.action_mutex (fun () -> admit_action_unlocked ?caller ~origin m args)

let enqueue_action ?caller m args =
  let* result = admit_action ?caller ~origin:Caller_action m args in
  match result with
  | Admitted receipt -> Ok receipt
  | Worker_unavailable -> Error (Lane_addon_operation.Request_rejected "action worker unavailable")

let dispatch_patchbay_act ~config ~run_id ~installation_id ~action_id ~executor json =
  Eio_context.run_on_owner_domain (fun () ->
    let* fields = Lane_addon_operation.request_result (Lane_addon_json.object_ json) in
    admit_action ~caller:patchbay_action_requester
      ~origin:(Patchbay_action {run_id; installation_id; action_id; executor}) (Lane_addon_instance.manager config) fields)

type scheduled_act_refusal =
  | Given_up of Lane_action_laws.ending
  | Request_id_reused
  | Scheduler_not_allowed of string
  | Action_refused of string
type scheduled_act_error =
  | Scheduled_act_refused of scheduled_act_refusal
  | Scheduled_act_failed of string
type scheduled_act_answer =
  | Act_started of Lane_addon_action.receipt
  | Act_waits of Lane_action_laws.wait
let scheduled_act_refusal_label = function
  | Given_up Lane_action_laws.Declaration_missing -> "declaration_missing"
  | Given_up Lane_action_laws.Declaration_off -> "declaration_disabled"
  | Given_up Lane_action_laws.Start_not_recorded -> "start_not_recorded"
  | Request_id_reused -> "request_id_reused"
  | Scheduler_not_allowed _ -> "scheduler_not_allowed"
  | Action_refused _ -> "action_refused"
let scheduled_installation m ~declaration_id =
  match m.Lane_addon_instance.configuration_status with
  | None -> Lane_action_laws.Unread
  | Some reading ->
    match List.find_opt (fun (d : Lane_addon_config.declaration) -> String.equal d.id declaration_id)
            reading.Lane_addon_instance.snapshot.declarations with
    | None when not reading.Lane_addon_instance.snapshot.complete -> Lane_action_laws.Unread
    | None -> Lane_action_laws.Not_declared
    | Some d when not d.enabled -> Lane_action_laws.Switched_off
    | Some _ ->
      match List.find_opt (fun (e : Lane_addon_instance.entry) ->
        Option.is_some (scheduled_connection e)
        && match e.Lane_addon_instance.configuration with
           | Some owner -> String.equal owner.Lane_addon_retained_binding.id declaration_id
           | None -> false) (Lane_addon_instance.entries m) with
      | Some e -> Lane_action_laws.With_worker e
      | None -> Lane_action_laws.Without_worker
(* The schedule ledger is held from the look at it to the record of the start.
   A cancel, a change and an expiry hold it from their own look to their write,
   so an act does not start after one of them, and a change or an expiry does
   not miss a start. No primary reading means neither start nor withdrawal. *)
let take_scheduled_turn ~config ~request_id record =
  match Schedule_store.with_ledger_lock_r config (fun () ->
    match !Lane_addon_instance.owed_scheduled_acts ~config with
    | Ok owed when List.exists (String.equal request_id) owed ->
        Lane_addon_instance.Start_recorded (record ())
    | Ok _ -> Lane_addon_instance.Taken_back
    | Error detail ->
        Log.Misc.warn "Lane act %s waits for a reading of its schedule: %s" request_id detail;
        Lane_addon_instance.Ledger_unread) with
  | Ok turn -> turn
  | Error error ->
      match error with
      | Masc_domain.System (Masc_domain.System_error.LockContention _) ->
          Log.Misc.warn "Lane act %s waits for its next turn: the schedule ledger stayed busy" request_id;
          Lane_addon_instance.Ledger_busy
      | Masc_domain.System
          ( Masc_domain.System_error.NotInitialized | Masc_domain.System_error.IoError _
          | Masc_domain.System_error.StorageUnavailable _ ) ->
          Log.Misc.warn "Lane act %s waits for its schedule lock: %s"
            request_id (Masc_domain.masc_error_to_string error);
          Lane_addon_instance.Ledger_unread
      | Masc_domain.System
          (Masc_domain.System_error.ValidationError _ | Masc_domain.System_error.StructuredValidation _)
      | Masc_domain.Task _ | Masc_domain.Agent _ | Masc_domain.Auth _ ->
          Lane_addon_instance.Start_recorded (Error (Masc_domain.masc_error_to_string error))
let resume_scheduled_acts ~config =
  Eio_context.run_on_owner_domain (fun () ->
    match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
    | None -> ()
    | Some m ->
        Lane_addon_instance.entries m |> List.iter (fun e ->
          if e.Lane_addon_instance.running && not e.Lane_addon_instance.stopping
             && not (Queue.is_empty e.Lane_addon_instance.schedule_waiters) then (
            Queue.transfer e.Lane_addon_instance.schedule_waiters e.Lane_addon_instance.action_queue;
            Lane_addon_instance.wake ~request:Lane_addon_instance.Run_actions e)))
let act_state (receipt : Lane_addon_action.receipt) = receipt.state
let act_asked (receipt : Lane_addon_action.receipt) = Option.is_some receipt.executor
(* RFC operator-quiz §4.7. An occurrence keeps one request id with every worker
   it is given to, so its receipts say what became of it. A receipt whose worker
   is gone is settled before it is read. [action_mutex] is held by the caller. *)
let scheduled_receipts_unlocked m ~request_id =
  let* found = Lane_addon_instance.offload (fun () -> Lane_addon_store.actions_of_request m.Lane_addon_instance.store ~request_id) in
  List.fold_left (fun kept (_folder, json) ->
    let* kept = kept in
    let* (stored : Lane_addon_action.receipt) = Lane_addon_action.of_json json in
    let* receipt = retained_action_unlocked m ~instance_id:stored.instance_id ~request_id in
    let* receipt = Option.to_result ~none:"a Lane action receipt is not in its own instance's folder" receipt in
    Ok (receipt :: kept)) (Ok []) found
let scheduled_act_may_have_started ~config ~request_id =
  Eio_context.run_on_owner_domain (fun () ->
    let m = Lane_addon_instance.manager config in
    let* kept = Eio.Mutex.use_ro m.Lane_addon_instance.action_mutex (fun () -> scheduled_receipts_unlocked m ~request_id) in
    Ok (List.exists (Lane_action_laws.began act_state act_asked) kept))
(* The answer is [Lane_action_laws.due_act_of] over the receipts. One hold of
   [action_mutex] covers the receipts, the answer and the hand-over: no receipt
   is written without that mutex. *)
let scheduled_act ~config ~access ~keeper_caller ~requester ~declaration_id ~request_id ~action =
  Eio_context.run_on_owner_domain (fun () ->
    let m = Lane_addon_instance.manager config in
    let refused reason = Error (Scheduled_act_refused reason) in
    match Lane_addon_action.canonical action with
    | Error detail -> refused (Action_refused detail)
    | Ok action ->
      Eio.Mutex.use_ro m.Lane_addon_instance.action_mutex (fun () ->
        match scheduled_receipts_unlocked m ~request_id with
        | Error detail -> Error (Scheduled_act_failed detail)
        | Ok kept when List.exists (fun (receipt : Lane_addon_action.receipt) ->
            not (String.equal receipt.requester requester && Yojson.Safe.equal receipt.action action)) kept ->
          refused Request_id_reused
        | Ok kept ->
          match Lane_action_laws.due_act_of act_state act_asked
                  (fun (e : Lane_addon_instance.entry) (receipt : Lane_addon_action.receipt) ->
                    String.equal e.Lane_addon_instance.instance_id receipt.instance_id)
                  kept (scheduled_installation m ~declaration_id) with
          | Lane_action_laws.Over receipt -> Ok (Act_started receipt)
          | Lane_action_laws.Wait wait -> Ok (Act_waits wait)
          | Lane_action_laws.Give_up ending -> refused (Given_up ending)
          | Lane_action_laws.Give_to e ->
            match Lane_addon_visibility.require_visibility_for_caller ~access ~keeper_caller
                    ~scope:Keeper_access_scope.Private_mutate e.Lane_addon_instance.visibility with
            | Error (Lane_addon_operation.Request_rejected detail | Lane_addon_operation.Policy_rejected detail) -> refused (Scheduler_not_allowed detail)
            (* [Authorization_unread]: who may act is not known now, which
               refuses nobody. The occurrence is asked for again. *)
            | Error (Lane_addon_operation.Runtime_failed detail | Lane_addon_operation.Authorization_unread detail) -> Error (Scheduled_act_failed detail)
            | Ok () ->
              let args = [ "instance_id", `String e.Lane_addon_instance.instance_id; "expected_incarnation", `String e.Lane_addon_instance.instance_id
                         ; "request_id", `String request_id; "action", action ] in
              match admit_action_unlocked ~caller:requester
                      ~origin:(Scheduled_action {take_turn = take_scheduled_turn ~config ~request_id}) m args with
              | Error (Lane_addon_operation.Request_rejected detail | Lane_addon_operation.Policy_rejected detail) -> refused (Action_refused detail)
              | Error (Lane_addon_operation.Runtime_failed detail) ->
                  (* Nothing was queued, and this worker had no receipt of the
                     act before. A save can fail after its file is in place,
                     and that receipt would say that this worker had the act. *)
                  let detail = match Lane_addon_instance.offload (fun () ->
                    Lane_addon_store.remove_action m.Lane_addon_instance.store ~instance_id:e.Lane_addon_instance.instance_id ~request_id) with
                    | Ok () -> detail
                    | Error left -> detail ^ "; its receipt may still be there: " ^ left in
                  Error (Scheduled_act_failed detail)
              (* Nobody was judged and nothing was stored, so the same act may be
                 offered again. *)
              | Error (Authorization_unread detail) -> Error (Scheduled_act_failed detail)
              | Ok Worker_unavailable -> Ok (Act_waits Lane_action_laws.Until_a_worker_attaches)
              (* The receipt is stored and, unless the worker retired
                 meanwhile, queued. The next question reads which. *)
              | Ok (Admitted _) -> Ok (Act_waits Lane_action_laws.Until_its_turn)))
