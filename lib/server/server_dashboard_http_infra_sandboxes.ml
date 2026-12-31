module Http = Http_server_eio
module Env = Server_dashboard_http_v2_envelope

open Sandbox_fleet_types

(* Process-local non-blocking cache per base_path *)
type active = Idle | Measuring_fleet | Measuring_keeper

type cache_entry =
  { mutable snapshot : (float * (fleet_snapshot, string) result) option
  ; mutable keepers : (probe_state * keeper_sandbox_detail) list
  ; mutable active : active
  ; mutable fleet_refresh_waiting : bool
  }

let cache_ttl_sec = 15.0
let cache_mu = Stdlib.Mutex.create ()
let cache_tbl : (string, cache_entry) Hashtbl.t = Hashtbl.create 4

(* All updates to these entries run under cache_mu. A named reading
   neither advances the fleet timestamp nor replaces another Keeper. *)
let locked_entry base_path =
  match Hashtbl.find_opt cache_tbl base_path with
  | Some entry -> entry
  | None ->
      let entry = { snapshot = None; keepers = []; active = Idle; fleet_refresh_waiting = false } in
      Hashtbl.add cache_tbl base_path entry;
      entry

let recent ~now at = now >= at && now -. at <= cache_ttl_sec

let fresh_keepers ~now keepers =
  List.filter (fun ((probe : probe_state), _) -> recent ~now probe.measured_at) keepers

let keeper_observations ~base_path =
  let now = Time_compat.now () in
  Stdlib.Mutex.protect cache_mu (fun () ->
    match Hashtbl.find_opt cache_tbl base_path with
    | None -> []
    | Some entry -> fresh_keepers ~now entry.keepers)
  |> Sandbox_fleet.current_details ~base_path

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

let inventory_timeout_sec = 2.0

let apple_inventory () =
  Keeper_microvm_guest_inventory.read_apple ~timeout_sec:inventory_timeout_sec
  |> Result.map_error Keeper_microvm_guest_inventory.error_message

let firecracker_inventory ~base_path () =
  Sandbox_fleet.read_firecracker_inventory ~base_path ~timeout_sec:inventory_timeout_sec

let observe (ep : Exec_ssh_endpoint.t) =
  probe_tcp_rtt ~host:ep.host ~port:ep.port ~timeout_sec:1.5

let run_background_probe ~base_path =
  let now = Time_compat.now () in
  let endpoints = Sandbox_fleet.endpoints ~base_path ~observe in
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
      ~apple_inventory ~firecracker_inventory:(firecracker_inventory ~base_path)
      ?tool_series:tool_ser
      ~volume_gc_report:(Server_sandbox_volume_gc_report.envelope_json ~base_path ())
      ()
  in
  let finished_at = Time_compat.now () in
  let snap = {snap with fs_probe_state = {phase = Probe_fresh; measured_at = finished_at}} in
  Stdlib.Mutex.protect cache_mu (fun () ->
    match Hashtbl.find_opt cache_tbl base_path with
    | Some entry ->
        entry.snapshot <- Some (finished_at, Ok snap);
        entry.keepers <- []
    | None -> ())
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
      (Hashtbl.find_opt cache_tbl base_path))
;;

type admission = Started | In_progress | Keeper_busy

let trigger_probe ~sw ~base_path ~queue_if_busy =
  Eio.Switch.check sw;
  let entry, admission =
    Stdlib.Mutex.protect cache_mu (fun () ->
      let entry = locked_entry base_path in
      match entry.active with
      | Measuring_fleet -> entry, In_progress
      | Measuring_keeper ->
          if queue_if_busy then entry.fleet_refresh_waiting <- true;
          entry, Keeper_busy
      | Idle ->
          entry.active <- Measuring_fleet;
          entry, Started)
  in
  match admission with
  | In_progress | Keeper_busy -> admission
  | Started ->
      let clear () = Stdlib.Mutex.protect cache_mu (fun () -> entry.active <- Idle) in
      let started = Atomic.make false in
      (try
         Eio.Fiber.fork ~sw (fun () ->
           Atomic.set started true;
           Fun.protect ~finally:clear (fun () ->
             Eio.Fiber.yield ();
             try Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
               run_background_probe ~base_path)
             with exn -> record_probe_failure ~base_path exn);
           (* A client responding to this event must see the finished state. *)
           Tui_dataset_event.announce ~dataset:"infra_sandboxes" ());
         if not (Atomic.get started) then Eio.Switch.check sw;
         Started
       with exn ->
         if not (Atomic.get started) then clear ();
         raise exn)
;;

let measure_keeper ~sw ~base_path ~keeper =
  let reserved = Stdlib.Mutex.protect cache_mu (fun () ->
    let entry = locked_entry base_path in
    match entry.active with
    | Measuring_fleet | Measuring_keeper -> None
    | Idle ->
        entry.active <- Measuring_keeper;
        Some entry)
  in
  match reserved with
  | None -> Error (Env.Conflict_cas, "A sandbox measurement is running. Try again after it finishes.")
  | Some entry ->
      let release () =
        let waiting = Stdlib.Mutex.protect cache_mu (fun () ->
          let waiting = entry.fleet_refresh_waiting in
          entry.active <- Idle;
          entry.fleet_refresh_waiting <- false;
          waiting)
        in
        (* A stale read or a settled pool operation can request a fleet pass. *)
        if waiting && Option.is_none (Eio.Switch.get_error sw) then
          ignore (trigger_probe ~sw ~base_path ~queue_if_busy:true : admission)
      in
      Fun.protect ~finally:release (fun () ->
        let result =
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Sandbox_fleet.observe_keeper ~base_path ~keeper ~observe ~apple_inventory
              ~firecracker_inventory:(firecracker_inventory ~base_path) ~now:(Time_compat.now ()))
        in
        match result with
        | Error Sandbox_fleet.Missing_keeper ->
            Error (Env.Not_found, "Keeper sandbox declaration not found.")
        | Error (Sandbox_fleet.Unreadable_profile detail) ->
            Log.Server.warn "Cannot read sandbox for %s: %s" keeper detail;
            Error (Env.Store_unavailable, "Cannot read the Keeper sandbox declaration.")
        | Error (Sandbox_fleet.Backend_unavailable { backend; detail }) ->
            Error (Env.Store_unavailable, Printf.sprintf "Cannot read %s inventory. %s" backend detail)
        | Ok detail ->
            let measured_at = Time_compat.now () in
            let probe = { phase = Probe_fresh; measured_at } in
            Stdlib.Mutex.protect cache_mu (fun () ->
              let others =
                fresh_keepers ~now:measured_at entry.keepers
                |> List.filter (fun (_, old) ->
                     not (String.equal keeper (Sandbox_fleet.keeper_of_detail old)))
              in
              entry.keepers <- (probe, detail) :: others);
            Ok measured_at)
;;

let fleet_observation ~sw ~now ~base_path =
  let cached, measuring = Stdlib.Mutex.protect cache_mu (fun () ->
    match Hashtbl.find_opt cache_tbl base_path with
    | Some entry -> entry.snapshot, entry.active = Measuring_fleet
    | None -> None, false)
  in
  let current = Option.exists (fun (at, _) -> recent ~now at) cached in
  if not current then
    ignore (trigger_probe ~sw ~base_path ~queue_if_busy:true : admission);
  Option.map (fun (_, snapshot) ->
    if current && not measuring then snapshot
    else Result.map (fun held ->
      let probe = held.fs_probe_state in
      match probe.phase with
      | Probe_fresh -> { held with fs_probe_state = { probe with phase = Probe_stale } }
      | Probe_stale | Probe_warming | Probe_error _ -> held) snapshot)
    cached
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

let refuse_probe req reqd (code, message) =
  reply req reqd (Env.error_status code) (Env.error_json ~code message)

let with_probe_request ~config req reqd run =
  let invalid () = refuse_probe req reqd (Env.Invalid_param, "Invalid sandbox probe request.") in
  Http.Request.read_body_async reqd (fun body ->
    match Yojson.Safe.from_string body with
    | exception Yojson.Json_error _ -> invalid ()
    | input ->
        match Workspace.validate_expected_workspace ~config input with
        | Error reason ->
            let status, body = Server_refusal.expected_workspace_error reason in
            reply req reqd status body
        | Ok input -> run ~invalid input)

let add_routes ~sw ~transport_sw ~clock router =
  let controller = controllers ~sw in
  Graphql_sandboxes.install_server_fleet_reader ~keepers:keeper_observations (fun ~base_path ->
    match fleet_observation ~sw ~now:(Time_compat.now ()) ~base_path with
    | None -> Graphql_sandboxes.Server_probe_pending
    | Some (Error detail) -> Graphql_sandboxes.Server_unavailable detail
    | Some (Ok snapshot) ->
      Graphql_sandboxes.Server_snapshot (Sandbox_fleet.current ~base_path snapshot));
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
           ignore (trigger_probe ~sw ~base_path ~queue_if_busy:true : admission);
           match action with
           | Console.Verify -> ()
           | Enable | Disable | Update_shim | Update_worker | Internet _ ->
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
         let config = Mcp_server.workspace_config state in
         let base_path = config.base_path in
         with_probe_request ~config req reqd (fun ~invalid -> function
           | `Assoc ["scope", `String "all"] ->
               (match trigger_probe ~sw ~base_path ~queue_if_busy:false with
                | Keeper_busy ->
                    refuse_probe req reqd (Env.Conflict_cas, "A Keeper measurement is running. Try again after it finishes.")
                | (Started | In_progress) as admission ->
                    Console.refresh (controller base_path);
                    reply req reqd `Accepted
                      (Env.ok (`Assoc
                        [ "accepted", `Bool true
                        ; "refresh_started", `Bool (admission = Started)
                        ; "scope", `String "all" ])))
           | _ -> invalid ()))
  (* A named observation must never be routed to a fleet-only handler. *)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/infra/sandboxes/keeper-probe"
       (fun state _actor req reqd ->
         let config = Mcp_server.workspace_config state in
         let base_path = config.base_path in
         with_probe_request ~config req reqd (fun ~invalid -> function
           | `Assoc ["keeper", `String keeper]
             when String.equal keeper (String.trim keeper) && Keeper_config.validate_name keeper ->
               Server_auth_gate_wrappers.with_keeper_access reqd
                 ~scope:Server_auth_context.Sandbox_or_stop ~keeper (fun () ->
                   match measure_keeper ~sw ~base_path ~keeper with
                   | Error reason -> refuse_probe req reqd reason
                   | Ok measured_at ->
                       reply req reqd `OK (Env.ok (`Assoc
                         [ "status", `String "observed"
                         ; "keeper", `String keeper
                         ; "measured_at_unix", `Float measured_at ])))
           | _ -> invalid ()))
;;
