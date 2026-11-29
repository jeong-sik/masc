open Keeper_meta_contract

exception Stream_recv_error of string

let grpc_client_ref : Masc_grpc_client.t option Atomic.t = Atomic.make None
let grpc_env_ref : Eio_unix.Stdenv.base option Atomic.t = Atomic.make None

(* Transport control remains responsive even when autonomous turns use a
   slower cadence. Control directives received on this stream must not wait
   for the five-minute Keeper work interval. *)
let grpc_control_heartbeat_interval_sec = 30.0

let set_grpc_client ?(env : Eio_unix.Stdenv.base option) c =
  Atomic.set grpc_client_ref (Some c);
  Atomic.set grpc_env_ref env
;;

let make_grpc_heartbeat_ping ~config ~agent_name ~session_id =
  Masc_grpc_types.HeartbeatPing.
    { agent_name
    ; session_id
    ; timestamp_ms = Int64.of_float (Time_compat.now () *. 1000.0)
    ; current_task_id = Keeper_keepalive.current_task_id_for_agent ~config agent_name
    }
;;

let handle_grpc_heartbeat_ack ~base_path ~agent_name (ack : Masc_grpc_types.HeartbeatAck.t) =
  Log.Keeper.debug
    "gRPC bidi heartbeat: agent=%s agents=%d tasks=%d directives=%d"
    agent_name
    ack.active_agent_count
    ack.pending_task_count
    (List.length ack.directives);
  List.iter (Keeper_keepalive.process_directive ~base_path ~agent_name) ack.directives
;;

let run_grpc_heartbeat_stream
      ~sw
      ~stop
      ~close_ref
      ~clock
      ~interval_sec
      ~config
      ~agent_name
      ~session_id
      send
      recv
  =
  (* The response side is independent from ping cadence: the server may push
     an acknowledgement between pings. Keep one reader on the stream so those
     responses are handled in arrival order instead of being consumed by the
     next tick (which would make directives stale and eventually back up the
     bounded response buffer). *)
  let reader_error : exn option Atomic.t = Atomic.make None in
  let read_responses () =
    try
      while not (Atomic.get stop || Atomic.get close_ref) do
        match recv () with
        | Ok ack ->
          handle_grpc_heartbeat_ack ~base_path:config.Workspace.base_path ~agent_name ack
        | Error err ->
          Otel_metric_store.inc_counter
            Keeper_metrics.(to_string HeartbeatFailures)
            ~labels:[ "keeper", agent_name; "site", "grpc_recv" ]
            ();
          Log.Keeper.warn "gRPC heartbeat recv: %s" err;
          raise (Stream_recv_error err)
      done
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | End_of_file as exn -> Atomic.set reader_error (Some exn)
    | exn -> Atomic.set reader_error (Some exn)
  in
  Eio.Fiber.fork ~sw read_responses;
  let raise_reader_error () =
    match Atomic.get reader_error with
    | None -> ()
    | Some exn -> raise exn
  in
  let rec tick () =
    if Atomic.get stop || Atomic.get close_ref
    then ()
    else (
      raise_reader_error ();
      (try
         send (make_grpc_heartbeat_ping ~config ~agent_name ~session_id);
         raise_reader_error ()
       with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | End_of_file -> raise End_of_file
       | Stream_recv_error _ as e -> raise e
       | exn ->
         Otel_metric_store.inc_counter
           Keeper_metrics.(to_string HeartbeatFailures)
           ~labels:[ "keeper", agent_name; "site", "grpc_tick" ]
           ();
         Log.Keeper.error "gRPC heartbeat tick error: %s" (Printexc.to_string exn));
      if not (Atomic.get stop || Atomic.get close_ref)
      then (
        let no_wakeup = Atomic.make false in
        ignore
          (Keeper_keepalive_signal.interruptible_sleep
             ~clock
             ~stop
             ~wakeup:no_wakeup
             ~interrupt_when:(fun () -> Atomic.get close_ref)
             (fun () -> interval_sec)
           : Keeper_keepalive_signal.sleep_outcome);
        raise_reader_error ();
        tick ()))
  in
  tick ()
;;

let log_grpc_heartbeat_stream_failure ~agent_name ~attempts = function
  | `Closed ->
    Log.Keeper.warn
      "gRPC heartbeat stream closed for %s (reconnect=%d)"
      agent_name
      (attempts + 1)
  | `Error exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string HeartbeatFailures)
      ~labels:[ "keeper", agent_name; "site", "grpc_stream" ]
      ();
    Log.Keeper.warn
      "gRPC heartbeat stream error for %s: %s (reconnect=%d)"
      agent_name
      (Printexc.to_string exn)
      (attempts + 1)
;;

let reconnect_backoff_sec = Env_config.KeeperGrpc.reconnect_backoff_sec

let run_grpc_heartbeat_fiber
      ~sw
      ~stop
      ~(grpc_client : Masc_grpc_client.t)
      ~(config : Workspace.config)
      ~(agent_name : string)
      ~(session_id : string)
      ~(interval_sec : float)
      ~(clock : _ Eio.Time.clock)
  =
  match Atomic.get grpc_env_ref with
  | None ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string HeartbeatFailures)
      ~labels:[ "keeper", agent_name; "site", "grpc_no_env" ]
      ();
    Log.Keeper.warn "gRPC heartbeat: Eio env not available";
    None
  | Some env ->
    let close_ref = Atomic.make false in
    let active_stream_close = Atomic.make None in
    let close_active_stream () =
      match Atomic.exchange active_stream_close None with
      | None -> Ok ()
      | Some close_stream ->
        Eio.Cancel.protect (fun () ->
          try
            close_stream ();
            Ok ()
          with
          | exn -> Error exn) (* cancel-guard-ok: the body is Eio.Cancel.protect, so the ambient cancellation cannot fire inside it. *)
    in
    let report_close_error = function
      | Ok () -> ()
      | Error exn ->
        Otel_metric_store.inc_counter
          Keeper_metrics.(to_string HeartbeatFailures)
          ~labels:[ "keeper", agent_name; "site", "grpc_stream_close" ]
          ();
        Log.Keeper.warn
          "gRPC heartbeat stream close failed for %s: %s"
          agent_name
          (Printexc.to_string exn)
    in
    Eio.Fiber.fork ~sw (fun () ->
      let rec connect_loop attempts =
        if Atomic.get stop || Atomic.get close_ref
        then ()
        else (
          let stream_outcome =
            try
              Eio.Switch.run (fun attempt_sw ->
                let send, recv, close_stream =
                  Masc_grpc_client.heartbeat_stream grpc_client ~sw:attempt_sw ~env
                in
                let installed_close = Some close_stream in
                Atomic.set active_stream_close installed_close;
                Fun.protect
                  ~finally:(fun () ->
                    if Atomic.compare_and_set active_stream_close installed_close None
                    then
                      report_close_error
                        (Eio.Cancel.protect (fun () ->
                           try
                             close_stream ();
                             Ok ()
                           with
                           | exn -> Error exn)))
                  (fun () ->
                    run_grpc_heartbeat_stream
                      ~sw:attempt_sw
                      ~stop
                      ~close_ref
                      ~clock
                      ~interval_sec
                      ~config
                      ~agent_name
                      ~session_id
                      send
                      recv);
                `Completed)
            with
            | Eio.Cancel.Cancelled _ as exn -> `Cancelled exn
            | End_of_file ->
              log_grpc_heartbeat_stream_failure ~agent_name ~attempts `Closed;
              `Reconnect
            | exn ->
              log_grpc_heartbeat_stream_failure ~agent_name ~attempts (`Error exn);
              `Reconnect
          in
          (match stream_outcome with
           | `Cancelled exn -> raise exn
           | `Completed | `Reconnect -> ());
          if not (Atomic.get stop || Atomic.get close_ref)
          then (
            let no_wakeup = Atomic.make false in
            ignore
              (Keeper_keepalive_signal.interruptible_sleep
                 ~clock
                 ~stop
                 ~wakeup:no_wakeup
                 ~interrupt_when:(fun () -> Atomic.get close_ref)
                 (fun () -> reconnect_backoff_sec)
               : Keeper_keepalive_signal.sleep_outcome);
            connect_loop (attempts + 1)))
      in
      connect_loop 0);
    Some (fun () ->
      Atomic.set close_ref true;
      report_close_error (close_active_stream ()))
;;

let start_keeper_grpc_heartbeat
      ~(ctx : _ Keeper_types_profile.context)
      ~(m : keeper_meta)
      ~(stop : bool Atomic.t)
  : (unit -> unit) option
  =
  match Masc_grpc_transport.from_env (), Atomic.get grpc_client_ref with
  | Masc_grpc_transport.Grpc, Some client ->
    Log.Keeper.info "keeper %s: starting gRPC heartbeat fiber" m.name;
    let session_id =
      Printf.sprintf
        "keeper-%s-%Ld"
        m.name
        (Int64.of_float (Time_compat.now () *. 1000.0))
    in
    run_grpc_heartbeat_fiber
      ~sw:ctx.sw
      ~stop
      ~grpc_client:client
      ~config:ctx.config
      ~agent_name:m.name
      ~session_id
      ~interval_sec:grpc_control_heartbeat_interval_sec
      ~clock:ctx.clock
  | Masc_grpc_transport.Grpc, None ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string HeartbeatFailures)
      ~labels:[ "keeper", m.name; "site", "grpc_no_client" ]
      ();
    Log.Keeper.warn "keeper %s: gRPC transport requested but no client configured" m.name;
    None
  | ( Masc_grpc_transport.Http
    | Masc_grpc_transport.Ws
    | Masc_grpc_transport.Local ), (Some _ | None) -> None
;;

let () =
  Keeper_keepalive_signal.register_grpc_heartbeat_starter { Keeper_keepalive_signal.f = start_keeper_grpc_heartbeat }
;;
