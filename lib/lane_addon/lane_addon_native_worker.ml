module Protocol = Lane_addon_worker_protocol
type command = { executable : string; arguments : string list }
type release = {
  instance_id : string;
  pid : int;
  started : string option;
  exit_status : Eio.Process.exit_status;
}
type error = Invalid_specification of string | Start_failed of string
  | Admission of Native_addon_lease.error
  | Protocol of Protocol.error | Cleanup_unconfirmed of string | Stopped
let error_to_string = function
  | Invalid_specification detail | Start_failed detail | Cleanup_unconfirmed detail -> detail
  | Admission error -> Native_addon_lease.error_to_string error
  | Protocol (Protocol.Invalid_contract detail | Protocol.Protocol_failed detail | Protocol.Invalid_observation detail) -> detail
  | Protocol (Protocol.Host_refusal (Lane_addon_call_context.Rejected detail | Unavailable detail | Activity_disabled detail | Activity_unobserved detail)) -> detail
  | Protocol Protocol.Stopped | Stopped -> "native Add-on is stopped"
let status_text = function
  | Native_addon_lease.Awaiting_exec -> "awaiting its launcher"
  | Live owner -> Printf.sprintf "live as pid %d" owner.pid
  | Cleanup_pending owner -> Printf.sprintf "waiting for cleanup of pid %d" owner.pid
  | Settled -> "settled"
type phase = Initializing | Validating_owner | Serving | Retired
type t = {
  protocol : Protocol.t;
  admission : Native_addon_lease.t;
  mutable phase : phase;
  mutable process_identity : Lane_addon_lifecycle.resource option;
  mutable confirmed : release option;
  request_stop : unit Eio.Promise.u;
  request_retirement : unit Eio.Promise.u;
  completion : (release, error) result Eio.Promise.t;
}
open Result.Syntax
let phase t = t.phase
let process_identity t = t.process_identity
let request_stop t =
  t.phase <- Retired;
  Protocol.revoke t.protocol;
  ignore (Eio.Promise.try_resolve t.request_retirement ());
  ignore (Eio.Promise.try_resolve t.request_stop ())
let admission_status admission = Systhread_host.run ~label:"addon-native-lease-status" (fun () -> Native_addon_lease.status admission)
let confirm t result = match t.confirmed with
  | Some receipt -> Ok receipt
  | None -> match result with
    | Error error -> Error error
    | Ok receipt ->
        (* Process completion is immutable; durable retirement can fail
           transiently. Retry only this original claim, never its payload. *)
        let* () = Systhread_host.run ~label:"addon-native-lease-retire" (fun () -> Native_addon_lease.retire t.admission)
          |> Result.map_error (fun error -> Cleanup_unconfirmed (Native_addon_lease.error_to_string error)) in
        match admission_status t.admission with
        | Ok Native_addon_lease.Settled -> t.confirmed <- Some receipt;Ok receipt
        | Ok (Native_addon_lease.Awaiting_exec | Live _ | Cleanup_pending _) ->
            Error (Cleanup_unconfirmed "native admission has not settled")
        | Error error -> Error (Cleanup_unconfirmed (Native_addon_lease.error_to_string error))
let release t = Option.map (confirm t) (Eio.Promise.peek t.completion)
let await_completion t = Eio.Promise.await t.completion
let stop t =
  request_stop t;
  Eio.Promise.await t.completion |> confirm t
let protocol_result result = Result.map_error (fun error -> Protocol error) result
let exported_tools t = match t.phase with
  | Serving -> Protocol.exported_tools t.protocol | Initializing | Validating_owner | Retired -> []
let action_schema t = match t.phase with
  | Serving -> Protocol.action_schema t.protocol | Initializing | Validating_owner | Retired -> None
let operator_schema t = match t.phase with
  | Serving -> Protocol.operator_schema t.protocol | Initializing | Validating_owner | Retired -> None
let observation_effect t name = match t.phase with
  | Serving -> Protocol.observation_effect t.protocol name
  | Initializing | Validating_owner | Retired -> Lane_addon_call_context.May_change
let call_operator t ~admit ~arguments = match t.phase with
  | Initializing | Validating_owner | Retired -> Error Protocol.Operator_unavailable
  | Serving ->
      let dispatched = ref false in
      try
        Protocol.call_operator ~on_dispatch:(fun () -> dispatched := true)
          t.protocol ~admit ~arguments
      with
      | Eio.Cancel.Cancelled _ as exn ->
          if !dispatched then request_stop t;
          raise exn
(* A call cancelled after it wrote to the worker leaves an effect we cannot
   see, so the worker stops. [reached] says whether it wrote anything. *)
let call ?(reached = fun () -> true) t work =
  match t.phase with
  | Initializing | Validating_owner | Retired -> Error (Protocol Protocol.Stopped)
  | Serving ->
      try work () |> protocol_result with Eio.Cancel.Cancelled _ as exn ->
        if reached () then request_stop t;
        raise exn
let observe t ~binding ~sources =
  let dispatched = ref false in
  call ~reached:(fun () -> !dispatched) t (fun () ->
    Protocol.observe ~on_dispatch:(fun () -> dispatched := true) t.protocol ~binding ~sources)
let act t ~arguments =
  let dispatched = ref false in
  call ~reached:(fun () -> !dispatched) t (fun () ->
    Protocol.act ~on_dispatch:(fun () -> dispatched := true) t.protocol ~arguments)
let host_requests t ~after =
  let dispatched = ref false in
  call ~reached:(fun () -> !dispatched) t (fun () ->
    Protocol.host_requests ~on_dispatch:(fun () -> dispatched := true) t.protocol ~after)
let host_result t ~arguments =
  let dispatched = ref false in
  call ~reached:(fun () -> !dispatched) t (fun () ->
    Protocol.host_result ~on_dispatch:(fun () -> dispatched := true) t.protocol ~arguments)
let explain t ~principal ~name ~arguments =
  let dispatched = ref false in
  call ~reached:(fun () -> !dispatched) t (fun () ->
    Protocol.explain ~on_dispatch:(fun () -> dispatched := true) t.protocol ~principal ~name ~arguments)
let call_exported_tool ?on_result ?(on_dispatch = fun () -> Ok ()) ?finalize_result ?stored_files ?authorize ?principal ?model
    t ~name ~arguments =
  let dispatched = ref false in
  call ~reached:(fun () -> !dispatched) t (fun () ->
    Protocol.call_exported_tool ?on_result ~on_dispatch:(fun () ->
      let* () = on_dispatch () in
      dispatched := true; Ok ())
      ?finalize_result ?stored_files ?authorize ?principal ?model t.protocol ~name ~arguments)

let close_quietly flow =
  try Eio.Flow.close flow with
  | Eio.Io _ | Unix.Unix_error _ | Invalid_argument _ -> ()

let start ~sw ~clock ~grace_seconds ~installation_id ~admission ~launcher ~contract ~command ?cwd ?env
    ?artifact_store ?(on_created = fun _ -> Ok ()) () =
  let instance_id = Native_addon_lease.instance_id admission in
  let* () = if String.trim launcher="" || String.contains launcher '\000' then
      Error (Invalid_specification "launcher must be nonblank without NUL") else Ok () in
  let* () = if Float.is_finite grace_seconds && grace_seconds >= 0. then Ok ()
    else Error (Invalid_specification "grace_seconds must be finite and non-negative") in
  let* () = if String.trim command.executable = "" then
      Error (Invalid_specification "executable must be non-blank") else Ok () in
  let* () = if List.exists (fun text -> String.contains text '\000')
      (command.executable :: command.arguments) then
      Error (Invalid_specification "command arguments cannot contain NUL") else Ok () in
  let* () = match env with
    | Some values when Array.exists (fun text -> String.contains text '\000') values ->
        Error (Invalid_specification "environment entries cannot contain NUL")
    | None | Some _ -> Ok () in
  Eio.Switch.check sw;
  let* state = admission_status admission |> Result.map_error (fun error -> Admission error) in
  let* () = match state with
    | Native_addon_lease.Awaiting_exec -> Ok ()
    | (Live _ | Cleanup_pending _ | Settled) as state ->
        Error (Admission (Native_addon_lease.Stale_claim (Printf.sprintf
          "native instance %s must be awaiting its launcher; it is %s" instance_id (status_text state)))) in
  let arguments = ["--instance";instance_id] @
    List.concat_map (fun directory -> ["--slot";directory]) (Native_addon_lease.directories admission) @
    ["--";command.executable] @ command.arguments in
  let ready, set_ready = Eio.Promise.create () in
  let completion, set_completion = Eio.Promise.create () in
  let stop_requested, set_stop = Eio.Promise.create () in
  let retirement_requested, set_retirement = Eio.Promise.create () in
  let protocol = Protocol.create ~instance_id ~contract ?artifact_store () in
  let worker = {protocol;admission;phase=Initializing;process_identity=None;confirmed=None;
    request_stop=set_stop;request_retirement=set_retirement;completion} in
  Eio.Switch.check sw;
  Eio.Fiber.fork ~sw (fun () ->
    let client = ref None in
    let identity = ref None in
    let failure = ref None in
    let retirement_failure = ref None in
    let cleanup_completed = ref false in
    let finish () = Eio.Cancel.protect (fun () ->
      worker.phase <- Retired;
      Protocol.revoke protocol;
      let terminal = if not !cleanup_completed then
          Error (Cleanup_unconfirmed "native worker owner cleanup did not complete")
        else match !client, !identity with
          | Some client, Some (pid, started) ->
              (try Ok {instance_id;pid;started;exit_status=Agent_core.Mcp.await_exit client}
               with (Eio.Io _ | Unix.Unix_error _ | Sys_error _ | Failure _) as exn ->
                 Error (Cleanup_unconfirmed (Printexc.to_string exn)))
          | None, None | Some _, None | None, Some _ ->
              Error (match !failure with Some error -> error | None -> Stopped) in
      ignore (Eio.Promise.try_resolve set_completion terminal);
      let start_error = match !retirement_failure with
        | Some error -> Cleanup_unconfirmed (Native_addon_lease.error_to_string error)
        | None -> match terminal with
          | Error (Cleanup_unconfirmed _ as error) -> error
          | Ok _ | Error (Invalid_specification _ | Start_failed _ | Admission _ | Protocol _ | Stopped) ->
              (match !failure with Some error -> error | None -> Stopped) in
      ignore (Eio.Promise.try_resolve set_ready (Error start_error))) in
    Fun.protect ~finally:finish (fun () ->
      try
        let run_process () = Fun.protect ~finally:(fun () ->
          ignore (Eio.Promise.try_resolve set_retirement ())) (fun () ->
        try Eio.Switch.run (fun process_sw ->
          if Eio.Promise.is_resolved stop_requested then failure := Some Stopped
          else
            let mgr = Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds in
            (* The child's stderr would otherwise be the server's own, which
               the next server start truncates. The reader holds the owner
               switch so it keeps reading until the child's last write end
               closes, after the process switch is gone. *)
            let stderr_r, stderr_w = Eio.Process.pipe ~sw mgr in
            let origin = { Lane_addon_worker_output.installation_id; instance_id;
                           worker = Host_process } in
            Eio.Fiber.fork_daemon ~sw (fun () ->
              Fun.protect ~finally:(fun () -> close_quietly stderr_r)
                (fun () -> Lane_addon_worker_output.drain origin stderr_r);
              `Stop_daemon);
            match Fun.protect ~finally:(fun () -> close_quietly stderr_w) (fun () ->
              Agent_core.Mcp.connect ~sw:process_sw ~mgr ~command:launcher
                ~args:arguments ?cwd ?env ~max_response_bytes:contract.max_reply_bytes
                ~offload:Protocol.message_offload
                ~stderr:(stderr_w :> Eio.Flow.sink_ty Eio.Resource.t) ()) with
            | Error error -> failure := Some (Start_failed (Agent_core.Error.to_string error))
            | Ok connected ->
                client := Some connected;
                let pid = Agent_core.Mcp.process_id connected in
                let started = Posix_spawn_detached.process_start pid in
                identity := Some (pid, started);
                worker.process_identity <- Some (Lane_addon_lifecycle.Native_resource
                  {pid;started});
                Eio.Switch.on_release process_sw (fun () -> Protocol.close protocol);
                (* Kernel gate I/O cannot be cancelled once its systhread runs.
                   This sibling can still stop the exact owned process while
                   validation is waiting. Switch cancellation also runs finally. *)
                Eio.Switch.check process_sw;
                Eio.Fiber.fork_daemon ~sw:process_sw (fun () ->
                  Fun.protect ~finally:(fun () ->
                    request_stop worker;
                    Agent_core.Mcp.request_stop connected)
                    (fun () -> Eio.Promise.await stop_requested; `Stop_daemon));
                (match on_created worker with
                 | Error detail -> failure := Some (Start_failed detail)
                 | Ok () ->
                     let initialized = Eio.Fiber.first
                       (fun () -> `Initialized (Protocol.initialize protocol connected))
                       (fun () -> Eio.Promise.await stop_requested; `Stopped) in
                     match initialized with
                     | `Stopped -> failure := Some Stopped
                     | `Initialized (Error error) -> failure := Some (Protocol error)
                     | `Initialized (Ok ()) ->
                         (match worker.phase with
                          | Retired | Serving | Validating_owner -> failure := Some Stopped
                          | Initializing ->
                              worker.phase <- Validating_owner;
                              (match admission_status admission with
                               | Ok (Native_addon_lease.Live owner) when owner.pid=pid ->
                                   identity := Some (pid,Some owner.started);
                                   worker.process_identity <- Some (Lane_addon_lifecycle.Native_resource
                                     {pid;started=Some owner.started});
                                   (match worker.phase with
                                    | Retired | Serving | Initializing -> failure := Some Stopped
                                    | Validating_owner when Protocol.revoked protocol -> failure := Some Stopped
                                    | Validating_owner ->
                                        worker.phase <- Serving;
                                        Eio.Promise.resolve set_ready (Ok worker);
                                        Eio.Fiber.first
                                          (fun () -> Eio.Promise.await stop_requested)
                                          (fun () -> ignore (Agent_core.Mcp.await_exit connected : Eio.Process.exit_status));
                                        Protocol.revoke protocol)
                               | Ok ((Awaiting_exec | Live _ | Cleanup_pending _ | Settled) as state) ->
                                   failure := Some (Admission (Native_addon_lease.Stale_claim (Printf.sprintf
                                     "native instance %s must be live as launcher pid %d; it is %s"
                                     (Native_addon_lease.instance_id admission) pid (status_text state))))
                               | Error error -> failure := Some (Admission error)))));
        cleanup_completed := true
        with Eio.Cancel.Cancelled _ as exn -> cleanup_completed := true;raise exn) in
        let retire () = Eio.Cancel.protect (fun () ->
          Eio.Promise.await retirement_requested;
          match Systhread_host.run ~label:"addon-native-lease-retire" (fun () -> Native_addon_lease.retire admission) with
          | Ok () -> () | Error error -> retirement_failure := Some error) in
        Eio.Fiber.both run_process retire
      with
      | Eio.Cancel.Cancelled _ as exn -> failure := Some Stopped; raise exn
      | (Eio.Io _ | Unix.Unix_error _ | Sys_error _ | End_of_file | Failure _ | Invalid_argument _) as exn ->
          failure := Some (Start_failed (Printexc.to_string exn))));
  try Eio.Promise.await ready with Eio.Cancel.Cancelled _ as exn ->
    request_stop worker;
    raise exn
