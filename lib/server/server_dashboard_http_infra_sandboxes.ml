module Http = Http_server_eio
module Env = Server_dashboard_http_v2_envelope

open Sandbox_fleet_types

(* Process-local non-blocking cache per base_path *)
type cache_entry =
  { mutable snapshot : (float * (fleet_snapshot, string) result) option
  ; mutable refreshing : bool
  }

let cache_ttl_sec = 15.0
let cache_mu = Stdlib.Mutex.create ()
let cache_tbl : (string, cache_entry) Hashtbl.t = Hashtbl.create 4

let probe_tcp_rtt ~host ~port ~timeout_sec =
  let started = Mtime_clock.now () in
  let elapsed_s () =
    Mtime.Span.to_float_ns (Mtime.span started (Mtime_clock.now ())) /. 1e9
  in
  let rec wait_writable fd =
    let remaining = timeout_sec -. elapsed_s () in
    if remaining <= 0.0
    then []
    else (
      match Unix.select [] [ fd ] [] remaining with
      | _, writable, _ -> writable
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait_writable fd)
  in
  let check_unix () =
    match Unix.getaddrinfo host (string_of_int port) [ Unix.AI_SOCKTYPE Unix.SOCK_STREAM ] with
    | [] -> Ssh_unreachable { detail = "host resolution returned no addresses"; measured_at = Unix.gettimeofday () }
    | ai :: _ ->
      let fd = Unix.socket ~cloexec:true ai.ai_family ai.ai_socktype ai.ai_protocol in
      Fun.protect
        ~finally:(fun () ->
          try Unix.close fd with Unix.Unix_error _ -> ())
        (fun () ->
          Unix.set_nonblock fd;
          let connect_started =
            try
              Unix.connect fd ai.ai_addr;
              `Connected
            with
            | Unix.Unix_error ((Unix.EINPROGRESS | Unix.EWOULDBLOCK | Unix.EAGAIN), _, _) ->
              `Pending
            | Unix.Unix_error (err, _, _) ->
              `Failed (Unix.error_message err)
          in
          match connect_started with
          | `Connected ->
            let rtt_ms = elapsed_s () *. 1000.0 in
            Ssh_reachable { rtt_ms; measured_at = Unix.gettimeofday () }
          | `Failed msg ->
            Ssh_unreachable { detail = msg; measured_at = Unix.gettimeofday () }
          | `Pending ->
            let writable = wait_writable fd in
            if writable = []
            then
              Ssh_unreachable
                { detail = Printf.sprintf "TCP connect timed out after %.1fs" timeout_sec
                ; measured_at = Unix.gettimeofday ()
                }
            else (
              match Unix.getsockopt_error fd with
              | None ->
                let rtt_ms = elapsed_s () *. 1000.0 in
                Ssh_reachable { rtt_ms; measured_at = Unix.gettimeofday () }
              | Some err ->
                Ssh_unreachable
                  { detail = Unix.error_message err
                  ; measured_at = Unix.gettimeofday ()
                  }))
  in
  let check () =
    match
      Eio_guard.execution_context (), Eio_context.get_net_opt (), Eio_context.get_clock_opt ()
    with
    | Eio_guard.Eio_fiber, Some net, Some clock ->
      (match
         Eio.Time.with_timeout clock timeout_sec (fun () ->
           Eio.Switch.run (fun sw ->
             match Eio.Net.getaddrinfo_stream net host ~service:(string_of_int port) with
             | [] ->
               Ok
                 (Ssh_unreachable
                    { detail = "host resolution returned no addresses"
                    ; measured_at = Unix.gettimeofday ()
                    })
             | addr :: _ ->
               let conn = Eio.Net.connect ~sw net addr in
               Eio.Flow.close conn;
               let rtt_ms = elapsed_s () *. 1000.0 in
               Ok (Ssh_reachable { rtt_ms; measured_at = Unix.gettimeofday () })))
       with
       | Ok result -> result
       | Error `Timeout ->
         Ssh_unreachable
           { detail = Printf.sprintf "TCP connect timed out after %.1fs" timeout_sec
           ; measured_at = Unix.gettimeofday ()
           })
    | Eio_guard.Eio_fiber, Some _, None
    | Eio_guard.Eio_fiber, None, (Some _ | None)
    | Eio_guard.Non_eio, (Some _ | None), (Some _ | None) -> check_unix ()
  in
  try check () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error (err, op, _) ->
    Ssh_unreachable
      { detail = Printf.sprintf "%s: %s" op (Unix.error_message err)
      ; measured_at = Unix.gettimeofday ()
      }
  | exn ->
    Ssh_unreachable
      { detail = Printexc.to_string exn; measured_at = Unix.gettimeofday () }
;;

let run_background_probe ~base_path =
  let now = Time_compat.now () in
  let inventory_timeout_sec = 2.0 in
  let apple_inventory () =
    Keeper_microvm_guest_inventory.read_apple ~timeout_sec:inventory_timeout_sec
    |> Result.map_error Keeper_microvm_guest_inventory.error_message in
  let firecracker_inventory () =
    Sandbox_fleet.read_firecracker_inventory ~base_path ~timeout_sec:inventory_timeout_sec in
  let endpoints =
    Sandbox_fleet.endpoints ~base_path ~observe:(fun ep ->
      probe_tcp_rtt ~host:ep.host ~port:ep.port ~timeout_sec:1.5)
  in
  let tool_ser =
    match Sandbox_fleet.read_24h_tool_series ~now ~base_path with
    | res -> Some res
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> Some (Error (Printexc.to_string exn))
  in
  let snap =
    Sandbox_fleet.build
      ~base_path
      ~probe:{ phase = Probe_fresh; measured_at = now }
      ~endpoints
      ~apple_inventory ~firecracker_inventory
      ?tool_series:tool_ser
      ~volume_gc_report:(Server_sandbox_volume_gc_report.envelope_json ~base_path ())
      ()
  in
  let finished_at = Time_compat.now () in
  let snap = {snap with fs_probe_state = {phase = Probe_fresh; measured_at = finished_at}} in
  Stdlib.Mutex.protect cache_mu (fun () ->
    match Hashtbl.find_opt cache_tbl base_path with
    | Some entry -> entry.snapshot <- Some (finished_at, Ok snap)
    | None -> ());
  Tui_dataset_event.announce ~dataset:"infra_sandboxes" ()
;;

let record_probe_failure ~base_path exn =
  Llm_provider.Reserved_exn.reraise_if_reserved exn;
  let detail = Printexc.to_string exn in
  Log.Server.warn "Sandbox inventory probe failed: %s" detail;
  let now = Time_compat.now () in
  Stdlib.Mutex.protect cache_mu (fun () ->
    Option.iter (fun entry ->
      let snapshot =
        match entry.snapshot with
        | Some (_, Ok held) ->
          let probe = { held.fs_probe_state with phase = Probe_error detail } in
          Ok { held with fs_probe_state = probe }
        | Some (_, Error _) | None -> Error detail
      in
      entry.snapshot <- Some (now, snapshot))
      (Hashtbl.find_opt cache_tbl base_path));
  Tui_dataset_event.announce ~dataset:"infra_sandboxes" ()
;;

let trigger_probe ~sw ~base_path =
  Eio.Switch.check sw;
  let clear_refreshing () =
    Stdlib.Mutex.protect cache_mu (fun () ->
      match Hashtbl.find_opt cache_tbl base_path with
      | Some entry -> entry.refreshing <- false
      | None -> ())
  in
  let should_fork =
    Stdlib.Mutex.protect cache_mu (fun () ->
      match Hashtbl.find_opt cache_tbl base_path with
      | Some entry when entry.refreshing -> false
      | Some entry ->
        entry.refreshing <- true;
        true
      | None ->
        Hashtbl.replace cache_tbl base_path { snapshot = None; refreshing = true };
        true)
  in
  if should_fork
  then (
    let started = Atomic.make false in
    try
      Eio.Fiber.fork ~sw (fun () ->
        Atomic.set started true;
        (* Put [Eio.Fiber.yield ()] inside [Fun.protect] so cancellation before
           work starts still releases the single-flight reservation. *)
        Fun.protect ~finally:clear_refreshing (fun () ->
          Eio.Fiber.yield ();
          try Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            run_background_probe ~base_path)
          with exn -> record_probe_failure ~base_path exn));
      if not (Atomic.get started) && Option.is_some (Eio.Switch.get_error sw)
      then clear_refreshing ()
    with
    | exn ->
      clear_refreshing ();
      raise exn);
  should_fork
;;

let fleet_observation ~sw ~now ~base_path =
  let cached = Stdlib.Mutex.protect cache_mu (fun () ->
    Option.bind (Hashtbl.find_opt cache_tbl base_path) (fun entry -> entry.snapshot))
  in
  match cached with
  | Some (at, snapshot) when now -. at <= cache_ttl_sec -> Some snapshot
  | None | Some _ ->
    ignore (trigger_probe ~sw ~base_path : bool);
    Option.map snd cached
;;

module Console = Server_workspace_pool

let controllers ~sw =
  let lock = Stdlib.Mutex.create () in
  let by_base = Hashtbl.create 1 in
  fun base_path ->
    Stdlib.Mutex.protect lock (fun () ->
      match Hashtbl.find_opt by_base base_path with
      | Some controller -> controller
      | None ->
        let controller =
          Console.create ~sw ~base_path
            ~inspect:Server_workspace_pool_worker.inspect
            ~prepare:Server_workspace_pool_worker.prepare
        in
        Hashtbl.add by_base base_path controller;
        controller)
;;

let reply req reqd status value =
  Http.Response.json_value ~request:req ~status
    ~extra_headers:["cache-control", "no-store"] value reqd
;;

let reject req reqd reason =
  let code, message =
    match reason with
    | Console.Invalid -> Env.Invalid_param, "Unknown workspace action or invalid preview"
    | Changed -> Env.Conflict_cas, "The workspace preference changed. Read it again."
    | Busy -> Env.Conflict_cas, "Another workspace operation is running."
    | Protected -> Env.Validation_failed, "The action does not apply to this workspace pool."
    | Unavailable -> Env.Store_unavailable, "Cannot read the workspace pool configuration."
  in
  reply req reqd (Env.error_status code) (Env.error_json ~code message)
;;

let add_routes ~sw ~transport_sw ~clock router =
  let controller = controllers ~sw in
  Graphql_sandboxes.install_server_fleet_reader (fun ~base_path ->
    match fleet_observation ~sw ~now:(Time_compat.now ()) ~base_path with
    | None -> Graphql_sandboxes.Server_probe_pending
    | Some (Error detail) -> Graphql_sandboxes.Server_unavailable detail
    | Some (Ok snapshot) ->
      Graphql_sandboxes.Server_snapshot (Sandbox_fleet.with_host_storage ~base_path snapshot));
  router
  |> Server_workspace_terminal.add_routes ~transport_sw ~clock ~controller
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/infra/sandboxes/workspace-pool"
       (fun state _actor req reqd ->
         let base = (Mcp_server.workspace_config state).base_path in
         let refresh = Server_utils.query_param req "refresh" = Some "1" in
         match Console.observe ~refresh (controller base) with
         | Ok view -> reply req reqd `OK (Env.ok (Server_workspace_terminal.expose_controls view))
         | Error error -> reject req reqd error)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/infra/sandboxes/workspace-pool"
       (fun state actor req reqd ->
         let config = Mcp_server.workspace_config state in
         let base_path = config.base_path in
         let settled action ~id ~success =
           ignore (trigger_probe ~sw ~base_path : bool);
           match action with
           | Console.Verify -> ()
           | Enable | Disable | Update_shim | Update_worker ->
             Audit_log.log_action config ~agent_id:actor ~action:Audit_log.RuntimeConfigWrite
               ~details:(`Assoc
                 [ "operation", `String "workspace_pool"
                 ; "change", `String (Console.action_name action)
                 ; "id", `String id ])
               ~outcome:(if success then Audit_log.Success else Audit_log.Failure "pool change unconfirmed") ()
         in
         Http.Request.read_body_async reqd (fun body ->
           match Yojson.Safe.from_string body with
           | exception Yojson.Json_error _ -> reject req reqd Invalid
           | input ->
             (match Workspace.validate_expected_workspace ~config input with
              | Error Invalid_workspace_precondition -> reject req reqd Invalid
              | Error Workspace_precondition_failed -> reject req reqd Changed
              | Ok input ->
                match Console.start (controller base_path) input ~settled with
                | Ok accepted -> reply req reqd `Accepted (Env.ok accepted)
                | Error error -> reject req reqd error)))
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/infra/sandboxes/probe"
       (fun state _actor req reqd ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          Console.refresh (controller base_path);
          let started = trigger_probe ~sw ~base_path in
          Http.Response.json_value
            ~status:`Accepted
            ~request:req
            (Env.ok
               (`Assoc
                 [ "accepted", `Bool true
                 ; "refresh_started", `Bool started
                 ; "scope", `String "all"
                 ]))
            reqd)
;;
