open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

(* Runs [undo] for a call that ended in [exn], shielded from the caller's
   cancellation. What [undo] raises is logged and goes no further, so it
   does not replace the exception the caller is owed, a cancellation above
   all. Running out of memory or stack is not the undo's failure and is
   raised. *)
let undo_for ~undo exn =
  try Eio.Cancel.protect undo with
  (* Not failures of the undo: the process is out of memory or stack. *)
  | (Out_of_memory | Stack_overflow) as fatal -> raise fatal
  | undo_failure ->
    Log.Misc.error "Lane Add-on: the undo of a call that ended in %s raised %s"
      (Printexc.to_string exn) (Printexc.to_string undo_failure)

(* Ends a call that raised [exn]: runs [undo], then raises [exn] with the
   backtrace it had. It is called first in a handler: the backtrace read is
   that of the last raise. *)
let raise_after ~undo exn =
  let backtrace = Printexc.get_raw_backtrace () in
  undo_for ~undo exn;
  Printexc.raise_with_backtrace exn backtrace

(* [abandoned] runs on the owner domain when the work ends in an exception,
   after it has stopped: its wait was cut short, or it returned and its
   caller's cancellation took the answer. A caller on another domain is
   cancelled before the work here has stopped, so what the work must undo is
   undone here. An answer the work returned can still be lost on its way to
   a caller on another domain; that caller sees the exception and the work
   does not, so a call that must undo then as well does it at the caller. *)
let with_tool_call_owner ?(abandoned = fun () -> ()) work =
  let cancelled, signal_cancelled = Eio.Promise.create () in
  try Eio_context.run_on_owner_domain (fun () ->
    (* The general owner dispatcher deliberately outlives its waiter. Tool
       invocations explicitly carry their caller's cancellation across domains. *)
    match Eio.Promise.peek cancelled with
    | Some exn -> raise exn
    | None ->
        match Eio.Fiber.first work (fun () -> raise (Eio.Promise.await cancelled)) with
        | answer ->
            (* A caller on another domain can be gone while the work runs on
               to its answer without stopping anywhere. That answer has
               nowhere to go, and the caller's own undo may have looked
               before there was anything to undo. *)
            (match Eio.Promise.peek cancelled with
             (* Not in a handler: there is no backtrace of this exception to keep. *)
             | Some exn -> undo_for ~undo:abandoned exn; raise exn
             | None -> answer)
        | exception exn -> raise_after ~undo:abandoned exn)
  with Eio.Cancel.Cancelled _ as exn ->
    ignore (Eio.Promise.try_resolve signal_cancelled exn);
    raise exn

let with_operator_connection ~config ~access ~instance_id ~expected_incarnation use =
  let* () = match access with
    | Lane_addon_sources.Operator_configuration -> Ok ()
    | Keeper _ | Unauthenticated -> Error Lane_addon_instance.Operator_rejected in
  let* () = if instance_id = expected_incarnation then Ok () else Error Lane_addon_instance.Operator_unavailable in
  with_tool_call_owner (fun () ->
    let root = Lane_addon_instance.store_directory config in
    let* m = Option.to_result ~none:Lane_addon_instance.Operator_unavailable (Hashtbl.find_opt Lane_addon_instance.managers root) in
    (* Capture the original generative owner before a fresh disk read yields.
       No global serializer is acquired under the per-worker RPC mutex: the
       captured-request path acquires those in the opposite order. *)
    let* e, original = match List.find_opt (fun ((e : Lane_addon_instance.entry), _) ->
        e.Lane_addon_instance.instance_id = instance_id) (Lane_addon_instance.live_reading m access).Lane_addon_instance.ready with
      | Some pair -> Ok pair | None -> Error Lane_addon_instance.Operator_unavailable in
    let original_configuration = e.Lane_addon_instance.configuration in
    let confirm () =
      let still_original () = match Hashtbl.find_opt m.Lane_addon_instance.entries instance_id with
        | Some current when current == e && current.Lane_addon_instance.configuration=original_configuration ->
            (match Lane_addon_instance.readiness current with
             | Lane_addon_instance.Ready connection when Lane_addon_tool_export.equal_owner
                 original.Lane_addon_instance.export_owner connection.Lane_addon_instance.export_owner -> Ok connection.Lane_addon_instance.worker
             | Lane_addon_instance.Ready _ | Lane_addon_instance.Gone | Lane_addon_instance.Unready _ -> Error Lane_addon_instance.Operator_unavailable)
        | Some _ | None -> Error Lane_addon_instance.Operator_unavailable in
      let* _ = still_original () in
      let* () = match original_configuration with
        | None -> Ok ()
        | Some owner ->
            let* reading = Option.to_result ~none:Lane_addon_instance.Operator_unavailable m.Lane_addon_instance.configuration_status in
            let snapshot = Lane_addon_instance.offload (fun () -> Lane_addon_config.load ~packages:(Lane_addon_instance.carried_packages m) ~workspace:m.Lane_addon_instance.base_path ~directory:reading.Lane_addon_instance.directory) in
            if snapshot.complete && List.exists (fun (d : Lane_addon_config.declaration) ->
                d.id=owner.Lane_addon_retained_binding.id && d.source_path=owner.Lane_addon_retained_binding.source_path && d.revision=owner.Lane_addon_retained_binding.revision
                && d.enabled && same_execution_package d.package e.Lane_addon_instance.package) snapshot.declarations
            then Ok () else Error Lane_addon_instance.Operator_unavailable in
      still_original () in
    let* connection = confirm () in
    let admit () = confirm () |> Result.map (fun _ -> ()) in
    use m e connection ~admit)

let operator_schema ~config ~access ~instance_id ~expected_incarnation =
  with_operator_connection ~config ~access ~instance_id ~expected_incarnation
    (fun _m _e connection ~admit:_ -> Ok (connection.Lane_addon_instance.operator_schema ()))

(* A call whose effect on the worker is unknown ends its instance: nothing
   more is admitted, the installation turns failed with [detail], and the
   worker is stopped on the server's switch. A call can end after its
   instance was detached, since a Detach does not wait for calls in flight.
   That instance has already ended, its cleanup having reached its verdict,
   so it is left as it is: it is not turned failed again, and its cleanup
   does not run a second time. The log line is what the instance's side keeps
   of that call. The caller gets its own error either way. *)
let end_after_unknown_effect ~sw m e detail =
  if Lane_addon_instance.is_detached e.Lane_addon_instance.state then
    Log.Misc.warn "Lane Add-on instance %s was already detached when a call ended with an unknown effect: %s"
      e.Lane_addon_instance.instance_id detail
  else (
    Lane_addon_instance.retire_admission e;
    e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e (Lifecycle.Effect_outcome_unknown detail);
    Lane_addon_instance.notify_exports m e;
    (match Lane_addon_instance_record.persist m e with Ok () -> () | Error error ->
      Log.Misc.error "Lane Add-on instance %s state after a call with an unknown effect was not saved: %s"
        e.Lane_addon_instance.instance_id error);
    Lane_addon_instance_run.stop_entry ~sw ~backend:(Lane_addon_worker_backend.backend ~store:m.Lane_addon_instance.store ~artifact_store:m.Lane_addon_instance.artifact_store ()) m e)
let call_operator ~config ~access ~instance_id ~expected_incarnation ~arguments =
  with_operator_connection ~config ~access ~instance_id ~expected_incarnation
    (fun m e connection ~admit ->
      let* _ = Option.to_result ~none:Lane_addon_instance.Operator_unavailable (connection.Lane_addon_instance.operator_schema ()) in
      let* sw = Option.to_result ~none:Lane_addon_instance.Operator_unavailable (Eio_context.get_root_switch_opt ()) in
      let retire () =
        (* No provider error, request or result enters retained lifecycle state. *)
        end_after_unknown_effect ~sw m e "private operator call outcome unknown" in
      e.Lane_addon_instance.active_tool_calls <- e.Lane_addon_instance.active_tool_calls + 1;
      Fun.protect ~finally:(fun () -> Lane_addon_instance_inputs.finish_tool_call m e 1) (fun () ->
        try
          match connection.Lane_addon_instance.call_operator ~admit ~arguments with
          | Ok reply ->
              let declared, payload = Lane_addon_call_context.inspect_operator_reply reply in
              (match declared with
               | Some Lane_addon_call_context.Reads_only -> ()
               | Some Lane_addon_call_context.May_change | None -> if not e.Lane_addon_instance.stopping then Lane_addon_instance.wake e);
              Ok payload
          | Error (Lane_addon_instance.Operator_unavailable | Lane_addon_instance.Operator_rejected) as error -> error
          | Error Lane_addon_instance.Operator_outcome_unknown as error -> Eio.Cancel.protect retire; error
        with Eio.Cancel.Cancelled _ as exn ->
          Eio.Cancel.protect retire;
          raise exn))

let retain_tool_request_owner ~config ~access ~reserved ~(export : Lane_addon_exports.tool_export) ~scope ~request_id ~summary ~request =
  with_tool_call_owner (fun () ->
    let root = Lane_addon_instance.store_directory config in
    let* m = match Hashtbl.find_opt Lane_addon_instance.managers root with
      | Some m -> Ok m | None -> Error (Lane_addon_exports.Unavailable "Add-on owner is unavailable") in
    let reading = Lane_addon_instance.live_reading m access in
    let* () = if Lane_addon_exports.export_current ~reserved reading export
      then Ok () else Error (Lane_addon_exports.ended_export ~ended:Lane_addon_exports.installation_ended reading export) in
    let* e = match Hashtbl.find_opt m.Lane_addon_instance.entries export.Lane_addon_exports.instance_id with
      | Some e -> Ok e | None -> Error (Lane_addon_exports.Unavailable "Add-on tool connection is unavailable") in
    let installation_id = Lane_addon_tool_request_owner.installation_id (match e.Lane_addon_instance.configuration with
      | Some owner -> Lane_addon_tool_request_owner.Configuration owner.Lane_addon_retained_binding.id
      | None -> Lane_addon_tool_request_owner.Manual e.Lane_addon_instance.instance_id) in
    Eio.Mutex.use_ro m.Lane_addon_instance.action_mutex (fun () ->
      Lane_addon_instance.offload (fun () -> Lane_addon_tool_request_owner.hold ~store:m.Lane_addon_instance.store ~scope ~request_id
        ~installation_id ~package_id:e.Lane_addon_instance.package.id ~tool:export.Lane_addon_exports.tool.name ~summary ~request)
      |> Result.map_error (function
        | Lane_addon_tool_request_owner.Store_unavailable detail -> Lane_addon_exports.Unavailable detail
        | (Binding_conflict | Invalid_identity _ | Invalid_request _) as error ->
          Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected (Lane_addon_tool_request_owner.error_to_string error)))))

type tool_request_destination = {
  installation_id : string; package_id : string; tool : string;
  source_revision : Agent_core_sha256.t; configuration_revision : string; max_reply_bytes : int;
}
let with_tool_request_destination_on_owner ~config ~access ~reserved ~(export : Lane_addon_exports.tool_export) ~prepare ~use =
    let root = Lane_addon_instance.store_directory config in
    let* m = match Hashtbl.find_opt Lane_addon_instance.managers root with
      | Some m -> Ok m | None -> Error (Lane_addon_exports.Unavailable "Add-on owner is unavailable") in
    Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
    Eio.Mutex.use_ro m.Lane_addon_instance.action_mutex (fun () ->
    let* prepared=Eio.Cancel.protect (fun () ->
      (* Acquiring the serializer can yield. Inspect authority only afterwards. *)
      let reading = Lane_addon_instance.live_reading m access in
      let* () = if Lane_addon_exports.export_current ~reserved reading export
        then Ok () else Error (Lane_addon_exports.ended_export ~ended:Lane_addon_exports.installation_ended reading export) in
      let* e, owner = match Hashtbl.find_opt m.Lane_addon_instance.entries export.Lane_addon_exports.instance_id with
        | Some ({Lane_addon_instance.configuration=Some owner;connection=Some connection;_} as e)
          when Lane_addon_tool_export.equal_owner connection.Lane_addon_instance.export_owner export.Lane_addon_exports.owner -> Ok (e,owner)
        | _ -> Error (Lane_addon_exports.Unavailable "New captured work requires its configured live installation") in
      let* directory = match m.Lane_addon_instance.configuration_status with
        | None -> Error (Lane_addon_exports.Unavailable "Add-on configuration has not been observed")
        | Some reading -> Ok reading.Lane_addon_instance.directory in
      let snapshot = Lane_addon_instance.offload (fun () -> Lane_addon_config.load ~packages:(Lane_addon_instance.carried_packages m) ~workspace:m.Lane_addon_instance.base_path ~directory) in
      let* () = if snapshot.complete then Ok ()
        else Error (Lane_addon_exports.Unavailable "New work requires a complete fresh Add-on declaration reading") in
      let* declaration = match List.find_opt (fun (d : Lane_addon_config.declaration) ->
          d.id=owner.Lane_addon_retained_binding.id && d.source_path=owner.Lane_addon_retained_binding.source_path && d.revision=owner.Lane_addon_retained_binding.revision
          && d.enabled && same_execution_package d.package e.Lane_addon_instance.package) snapshot.declarations with
        | Some declaration -> Ok declaration
        | None -> Error (Lane_addon_exports.Unavailable "Fresh Add-on declaration no longer permits the configured installation") in
      let reading = Lane_addon_instance.live_reading m access in
      let* ()=if Lane_addon_exports.export_current ~reserved reading export
        then Ok () else Error (Lane_addon_exports.ended_export ~ended:"Add-on export ended during declaration confirmation" reading export) in
      let destination = {
        installation_id=Lane_addon_tool_request_owner.installation_id
          (Lane_addon_tool_request_owner.Configuration owner.Lane_addon_retained_binding.id);
        package_id=e.Lane_addon_instance.package.id;tool=export.Lane_addon_exports.tool.name;
        source_revision=declaration.source_revision;configuration_revision=owner.Lane_addon_retained_binding.revision;
        max_reply_bytes=Lane_addon_types.max_reply_bytes e.Lane_addon_instance.package} in
      prepare destination) in
    (* Local publication is protected; the worker RPC is cancellable while
       these same serializers still preserve the admitted configuration. *)
    Eio.Fiber.check ();
    use prepared))
let with_tool_request_destination ~config ~access ~reserved ~export ~publish =
  Eio_context.run_on_owner_domain_joined (fun () ->
    with_tool_request_destination_on_owner ~config ~access ~reserved ~export
      ~prepare:publish ~use:(fun value -> Ok value))
let capture_tool_request_owner ~config ~access ~reserved ~export ~scope ~request_id ~capture =
  with_tool_request_destination ~config ~access ~reserved ~export ~publish:(fun destination ->
    let* value,request,summary = capture destination |> Result.map_error (fun detail ->
      Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected detail)) in
    let store=Lane_addon_store.of_config config in
    let* () = Lane_addon_instance.offload (fun () -> Lane_addon_tool_request_owner.retain ~store ~scope ~request_id
      ~installation_id:destination.installation_id ~package_id:destination.package_id
      ~tool:destination.tool ~summary ~request)
      |> Result.map_error (function
        | Lane_addon_tool_request_owner.Store_unavailable detail -> Lane_addon_exports.Unavailable detail
        | (Binding_conflict | Invalid_identity _ | Invalid_request _) as error ->
          Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected (Lane_addon_tool_request_owner.error_to_string error))) in
    Ok value)

let call_exported_tool_on_owner ~webhook ~on_complete ~on_result ~authorize ~principal ~config ~access ~reserved ~(export : Lane_addon_exports.tool_export) ~arguments =
    Fun.protect ~finally:on_complete (fun () ->
    let root = Lane_addon_instance.store_directory config in
    let* m = match Hashtbl.find_opt Lane_addon_instance.managers root with
      | Some m -> Ok m | None -> Error (Lane_addon_exports.Unavailable "Add-on owner is unavailable") in
    let reading = Lane_addon_instance.live_reading m access in
    let current = match webhook with
      | None -> Lane_addon_exports.export_current ~reserved reading export
      | Some route ->
        List.exists (fun candidate -> candidate == export)
          (Lane_addon_exports.directed_exports reading ~reserved ~route).exports in
    let* () = if current then Ok ()
      else Error (Lane_addon_exports.ended_export ~ended:Lane_addon_exports.installation_ended reading export) in
    let* e, original = match Hashtbl.find_opt m.Lane_addon_instance.entries export.Lane_addon_exports.instance_id with
      | Some ({Lane_addon_instance.connection=Some connection; _} as e)
        when Lane_addon_tool_export.equal_owner connection.Lane_addon_instance.export_owner export.Lane_addon_exports.owner -> Ok (e, connection)
      | _ -> Error (Lane_addon_exports.Unavailable "Add-on tool connection is unavailable") in
    let* sw = match Eio_context.get_root_switch_opt () with
      | Some sw -> Ok sw | None -> Error (Lane_addon_exports.Unavailable "Add-on background owner is unavailable") in
    (* The worker declares, on its private effect port, which exports leave its
       observation as it was; the host cannot see worker-owned state and takes
       that word as it takes the worker's rows. A declared read neither marks
       the observation refreshing nor holds back a machine consumer's capture
       while it runs. Every other call is counted, and a consumer refused as
       "refreshing" meanwhile is woken again when it ends: through the
       observation it schedules, through [failed], or directly on a refusal. *)
    let declared = original.Lane_addon_instance.worker.Lane_addon_instance.observation_effect export.Lane_addon_exports.tool.name in
    let in_flight = match declared with
      | Lane_addon_call_context.Reads_only -> 0
      | Lane_addon_call_context.May_change -> 1 in
    e.Lane_addon_instance.active_tool_calls <- e.Lane_addon_instance.active_tool_calls + in_flight;
    (* Whether this call wrote anything to the worker. *)
    let reached = ref false in
    let wake_after_return = ref false in
    let on_dispatch () = reached := true in
    Fun.protect ~finally:(fun () ->
      e.Lane_addon_instance.active_tool_calls <- e.Lane_addon_instance.active_tool_calls - in_flight;
      if !wake_after_return && not e.Lane_addon_instance.stopping then
        Eio.Cancel.protect (fun () -> Lane_addon_instance_inputs.wake_dependents m e)
      else Lane_addon_instance_inputs.resume_captures m e) (fun () ->
    try
      let principal = match principal with
        | Some principal -> principal
        | None -> match access with
          | Lane_addon_sources.Keeper name -> Lane_addon_call_context.Keeper name
          | Lane_addon_sources.Operator_configuration -> Lane_addon_call_context.Operator
          | Lane_addon_sources.Unauthenticated -> Lane_addon_call_context.Anonymous in
      let connection=original.Lane_addon_instance.worker in
      let result = connection.Lane_addon_instance.call_exported_tool ~on_result ~on_dispatch ~authorize ~principal ~name:export.Lane_addon_exports.tool.name ~arguments in
      (* Worker-owned state is not an input source, so source-change hints alone
         cannot reveal a tool's effect. Refresh its observation after a completed
         reply, including a worker error that may have changed machine state.
         A successful reply from a declared read skips that refresh: by the
         worker's word the call changed nothing, so the last observation still
         stands. An error reply from that tool still refreshes.
         Any reply can also have admitted a durable host request. Signal the
         same instance's host cycle after RPC serialization has unwound; merely
         observing its rows never lists or dispatches that request. That cycle
         ends with an observation, so a worker with a host port still observes
         after a declared read; the skip holds only for a worker without one. *)
      (match result with
       | Ok reply -> if not e.Lane_addon_instance.stopping then (
           (match declared, reply.Mcp_protocol.Mcp_types.is_error with
            | Lane_addon_call_context.Reads_only, (None | Some false) -> ()
            | Lane_addon_call_context.Reads_only, Some true
            | Lane_addon_call_context.May_change, (None | Some true | Some false) -> Lane_addon_instance.wake e);
           if Option.is_some connection.Lane_addon_instance.host then Lane_addon_instance.wake_host e)
       | Error (Lane_addon_call_context.Host_refusal _) ->
           (* The requested mutation was refused and schedules nothing, but
              while it was counted a consumer may have been refused. *)
           (match declared with
            | Lane_addon_call_context.Reads_only -> ()
            | Lane_addon_call_context.May_change -> wake_after_return := true)
       | Error (Lane_addon_call_context.Transport_error detail) ->
           if not e.Lane_addon_instance.stopping then Lane_addon_instance_record.outcome_unknown m e ("tool outcome unknown: " ^ detail));
      result |> Result.map_error (function
        | Lane_addon_call_context.Host_refusal refusal -> Lane_addon_exports.Host_refusal refusal
        | Transport_error detail -> Lane_addon_exports.Outcome_unknown detail)
    with Eio.Cancel.Cancelled _ as exn ->
      (* A call cancelled before it wrote to the worker, such as one waiting
         behind another call, changed nothing there; the worker keeps serving.
         Otherwise this caller has a shorter lifetime than the observer:
         retire both projections before handing cleanup to the server-owned
         switch. *)
      if !reached then Eio.Cancel.protect (fun () ->
        end_after_unknown_effect ~sw m e "exported tool call cancelled; effect outcome unknown")
      else (match declared with
        | Lane_addon_call_context.Reads_only -> ()
        | Lane_addon_call_context.May_change -> wake_after_return := true);
      raise exn))

let call_checked_webhook ~route ~on_complete ~on_result ~authorize ~principal
    ~config ~access ~reserved ~export ~arguments =
  with_tool_call_owner (fun () -> call_exported_tool_on_owner ~webhook:(Some route)
    ~on_complete ~on_result ~authorize:(Some authorize) ~principal:(Some principal)
    ~config ~access ~reserved ~export ~arguments)

let call_exported_tool_with_authority ~on_complete ~on_result ~authorize ~principal
    ~config ~access ~reserved ~export ~arguments =
  with_tool_call_owner (fun () -> call_exported_tool_on_owner ~webhook:None ~on_complete ~on_result
    ~authorize ~principal ~config ~access ~reserved ~export ~arguments)

let call_captured_tool_request ~config ~access ~reserved ~export ~installation_id
    ~package_id ~tool ~configuration_revision ~(original : Lane_addon_tool_request_owner.Record.t)
    ~prepare_arguments =
  with_tool_call_owner (fun () ->
    with_tool_request_destination_on_owner ~config ~access ~reserved ~export
      ~prepare:(fun destination ->
        let* () = if destination.installation_id=installation_id
            && destination.package_id=package_id && destination.tool=tool
            && destination.configuration_revision=configuration_revision
            && Lane_addon_tool_request_owner.Record.installation_id original=installation_id
            && Lane_addon_tool_request_owner.Record.package_id original=package_id
            && Lane_addon_tool_request_owner.Record.tool original=tool
          then Ok () else Error (Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected
            "Captured request no longer owns this configured tool destination")) in
        let store=Lane_addon_store.of_config config in
        (* The caller retained this original before it could reach a call, so
           the call writes nothing: it reads the record again and checks that
           it still names what the caller holds. *)
        let* ()=Lane_addon_instance.offload (fun () -> Lane_addon_tool_request_owner.confirm_listed ~store original)
          |> Result.map_error (fun error ->
            Lane_addon_exports.Unavailable (Lane_addon_tool_request_owner.error_to_string error)) in
        Lane_addon_instance.offload (fun () -> prepare_arguments ~max_reply_bytes:destination.max_reply_bytes)
        |> Result.map_error (fun detail -> Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected detail)))
      ~use:(fun arguments -> call_exported_tool_on_owner ~webhook:None ~on_complete:(fun () -> ()) ~on_result:(fun _ -> ())
          ~authorize:None ~principal:(Some Lane_addon_call_context.Operator)
          ~config ~access ~reserved ~export ~arguments))

let reconcile_captured_exact_replacement ~config ~access ~reserved ~export
    ~(original:Lane_addon_tool_request_owner.Record.t) ~(request:Lane_addon_exact.request) =
  Eio_context.run_on_owner_domain_joined (fun () ->
    let* prepared=with_tool_request_destination_on_owner ~config ~access ~reserved ~export
      ~prepare:(fun destination ->
        let* ()=if Lane_addon_tool_request_owner.Record.installation_id original=destination.installation_id
            && Lane_addon_tool_request_owner.Record.package_id original=destination.package_id
            && Lane_addon_tool_request_owner.Record.tool original=destination.tool
            && Lane_addon_tool_request_owner.Record.request_id original=request.request_id
          then Ok () else Error (Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected
            "Original Exact ending belongs to another configured tool owner")) in
        let* m=match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
          | Some m -> Ok m | None -> Error (Lane_addon_exports.Unavailable "Original Add-on Runtime owner is unavailable") in
        let* e,owner=match Hashtbl.find_opt m.Lane_addon_instance.entries export.Lane_addon_exports.instance_id with
          | Some ({Lane_addon_instance.configuration=Some owner;_} as e) -> Ok (e,owner)
          | None | Some {Lane_addon_instance.configuration=None;_} ->
            Error (Lane_addon_exports.Unavailable "Original Exact ending requires its configured installation") in
        let* ()=Lane_addon_instance.offload (fun () -> Lane_addon_tool_request_owner.confirm_listed ~store:m.Lane_addon_instance.store original)
          |> Result.map_error (fun error -> Lane_addon_exports.Unavailable (Lane_addon_tool_request_owner.error_to_string error)) in
        let* authorize_request=match !Lane_addon_host_cycle.exact_runner with
          | Some (_,authorize_request) -> Ok authorize_request
          | None -> Error (Lane_addon_exports.Unavailable "Original Exact host authority is unavailable") in
        let* _=authorize_request ~store:m.Lane_addon_instance.store ~declaration_id:owner.Lane_addon_retained_binding.id ~package:e.Lane_addon_instance.package request
          |> Result.map_error (function
            | Lane_addon_exact.Unowned {reason} -> Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected reason)
            | Undecided {detail} -> Lane_addon_exports.Unavailable detail) in
        let* schema=Option.to_result ~none:(Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected
          "Original Exact ending lacks its captured schema")) request.schema in
        Ok (m.Lane_addon_instance.store,owner.Lane_addon_retained_binding.id,e.Lane_addon_instance.package,authorize_request,schema))
      ~use:(fun value -> Ok value) in
    let store,declaration_id,package,authorize_request,schema=prepared in
    Lane_addon_exact.reconcile_replaced ~store ~declaration_id ~schema ~package ~authorize_request request
    |> Result.map_error (function
      | Lane_addon_exact.Recovery_invalid detail -> Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected detail)
      | Recovery_unavailable detail -> Lane_addon_exports.Unavailable detail))

let call_exported_tool_with_principal = call_exported_tool_with_authority ~on_complete:(fun () -> ()) ~on_result:(fun _ -> ()) ~authorize:None

let call_exported_tool = call_exported_tool_with_principal ~principal:None
