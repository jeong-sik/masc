module Http = Http_server_eio
module Env = Server_dashboard_http_v2_envelope
module Json = Server_sandbox_fleet_json

type probe_state = Sandbox_fleet_types.probe_phase =
  | Probe_fresh
  | Probe_warming
  | Probe_stale
  | Probe_error of string

let probe_state_to_string = Json.probe_state_to_string

type shim_parity = Sandbox_fleet_types.shim_parity =
  | Shim_matched of { build_identity : string }
  | Shim_mismatch of { shim : string; server : string option }
  | Shim_undeclared
  | Shim_unavailable of string

let check_shim_parity = Sandbox_fleet.check_shim_parity

type ssh_reachability = Sandbox_fleet_types.ssh_reachability =
  | Ssh_probe_pending
  | Ssh_reachable of { rtt_ms : float; measured_at : float }
  | Ssh_unreachable of { detail : string; measured_at : float }

(* Keep one typed observation. Only REST fleet readers need all the encoded
   rows. Concurrent first readers can compute the same immutable fields. *)
type observation =
  { inventory : Sandbox_fleet_types.fleet_snapshot
  ; rest_fields : (string * Yojson.Safe.t) list option Atomic.t
  }

let observation inventory = { inventory; rest_fields = Atomic.make None }

let fields snap =
  match Atomic.get snap.rest_fields with
  | Some encoded -> encoded
  | None ->
    let encoded = Json.fields snap.inventory in
    Atomic.set snap.rest_fields (Some encoded);
    encoded
;;

let build_observation ~now ~probe_state ~base_path ~endpoints ?apple_inventory ?tool_series () =
  let volume_gc_report = Server_sandbox_volume_gc_report.envelope_json ~base_path () in
  Sandbox_fleet.build ~base_path ~probe:{ phase = probe_state; measured_at = now }
    ~endpoints ?apple_inventory ?tool_series ~volume_gc_report ()
  |> observation
;;

let build_snapshot_json
      ?(now = Time_compat.now ())
      ?(probe_state = Probe_warming)
      ?(apple_inventory = None)
      ?(ssh_reachability = [])
      ?(tool_series = None)
      ~base_path
      ()
  =
  let by_name = Hashtbl.create (List.length ssh_reachability) in
  List.iter
    (fun (name, value) ->
      if not (Hashtbl.mem by_name name) then Hashtbl.add by_name name value)
    ssh_reachability;
  let endpoints =
    Sandbox_fleet.endpoints ~base_path ~observe:(fun ep ->
      Option.value ~default:Ssh_probe_pending (Hashtbl.find_opt by_name ep.name))
  in
  let snap =
    build_observation ~now ~probe_state ~base_path ~endpoints ?apple_inventory ?tool_series ()
  in
  Env.ok ~now (`Assoc (fields snap))
;;

(* Process-local non-blocking cache per base_path *)
type cache_entry =
  { mutable snapshot : (float * (observation, string) result) option
  ; mutable refreshing : bool
  }

let cache_ttl_sec = 15.0
let cache_mu = Stdlib.Mutex.create ()
let cache_tbl : (string, cache_entry) Hashtbl.t = Hashtbl.create 4

let clear_cache_for_testing () =
  Stdlib.Mutex.protect cache_mu (fun () -> Hashtbl.clear cache_tbl)
;;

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
  let apple_inv =
    match Keeper_microvm_guest_inventory.read_apple ~timeout_sec:2.0 with
    | Ok inv -> Some (Ok inv)
    | Error err -> Some (Error (Keeper_microvm_guest_inventory.error_message err))
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> Some (Error (Printexc.to_string exn))
  in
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
  let finished_at = Time_compat.now () in
  let snap =
    build_observation
      ~now:finished_at
      ~probe_state:Probe_fresh
      ?apple_inventory:apple_inv
      ~endpoints
      ?tool_series:tool_ser
      ~base_path
      ()
  in
  Stdlib.Mutex.protect cache_mu (fun () ->
    match Hashtbl.find_opt cache_tbl base_path with
    | Some entry -> entry.snapshot <- Some (finished_at, Ok snap)
    | None -> ());
  Env.announce_v2_dataset ~dataset:"infra_sandboxes" ()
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
          let inventory = held.inventory in
          let probe = { inventory.fs_probe_state with phase = Probe_error detail } in
          Ok (observation { inventory with fs_probe_state = probe })
        | Some (_, Error _) | None -> Error detail
      in
      entry.snapshot <- Some (now, snapshot))
      (Hashtbl.find_opt cache_tbl base_path));
  Env.announce_v2_dataset ~dataset:"infra_sandboxes" ()
;;

let trigger_probe ~sw ~clock:_ ~base_path () =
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

let fleet_observation ?sw ?clock ~now ~base_path () =
  let cached = Stdlib.Mutex.protect cache_mu (fun () ->
    Option.bind (Hashtbl.find_opt cache_tbl base_path) (fun entry -> entry.snapshot))
  in
  match cached with
  | Some (at, snapshot) when now -. at <= cache_ttl_sec -> Some snapshot
  | None | Some _ ->
    (match sw, clock with
     | Some sw, Some clock ->
       ignore (trigger_probe ~sw ~clock ~base_path () : bool);
       Option.map snd cached
     | _ ->
       match cached with
       | Some (_, snapshot) -> Some snapshot
       | None ->
         let endpoints = Sandbox_fleet.endpoints ~base_path ~observe:(fun _ -> Ssh_probe_pending) in
         Some (Ok (build_observation ~now ~probe_state:Probe_warming ~base_path ~endpoints ())))
;;

(* A host_disk notice can arrive during a probe. Measure storage for each
   answer, independently of the cached observation and its measurement time. *)
let fleet_json ~base_path snap =
  let storage = Sandbox_fleet.host_storage ~base_path in
  Env.ok ~now:snap.inventory.fs_probe_state.measured_at
    (`Assoc (fields snap @ [ "host_storage", storage ]))
;;

let get_fleet_json ?sw ?clock ?(now = Time_compat.now ()) ~base_path () =
  match fleet_observation ?sw ?clock ~now ~base_path () with
  | Some (Ok snapshot) -> Ok (fleet_json ~base_path snapshot)
  | Some (Error detail) -> Error (Env.error_status Env.Store_unavailable,
      Env.error_json ~code:Env.Store_unavailable detail)
  | None -> Ok (Env.ok ~now (`Assoc [ "observation", `String "pending" ]))
;;

let get_keeper_json ?sw ?clock ?(now = Time_compat.now ()) ~base_path ~keeper () =
  let keeper = String.trim keeper in
  if not (Keeper_config.validate_name keeper)
  then
    Error
      ( Env.error_status Env.Invalid_param
      , Env.error_json ~field:"keeper" ~code:Env.Invalid_param "invalid keeper name" )
  else (
    match fleet_observation ?sw ?clock ~now ~base_path () with
    | None ->
      Error (Env.error_status Env.Sandbox_probe_pending,
             Env.error_json ~code:Env.Sandbox_probe_pending "Sandbox inventory has not been observed yet")
    | Some (Error detail) ->
      Error (Env.error_status Env.Store_unavailable, Env.error_json ~code:Env.Store_unavailable detail)
    | Some (Ok fleet) ->
      (match Sandbox_fleet.find_keeper_sandbox ~keeper fleet.inventory with
       | None ->
         Error
           ( Env.error_status Env.Sandbox_telemetry_missing
           , Env.error_json
               ~code:Env.Sandbox_telemetry_missing
               (Printf.sprintf "sandbox telemetry for keeper %S not found" keeper) )
       | Some detail -> Ok (Env.ok ~now (Json.keeper ~keeper fleet.inventory.fs_probe_state detail))))
;;

let sandbox_keeper_prefix = "/api/v1/infra/sandboxes/"

let add_routes ~sw ~clock router =
  Graphql_sandboxes.install_server_fleet_reader (fun ~base_path ->
    match fleet_observation ~sw ~clock ~now:(Time_compat.now ()) ~base_path () with
    | None -> Graphql_sandboxes.Server_probe_pending
    | Some (Error detail) -> Graphql_sandboxes.Server_unavailable detail
    | Some (Ok snapshot) ->
      Graphql_sandboxes.Server_snapshot (Sandbox_fleet.with_host_storage ~base_path snapshot.inventory));
  router
  |> Server_route.get
       (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/infra/sandboxes"
       (fun state req reqd ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          match get_fleet_json ~sw ~clock ~base_path () with
          | Ok json -> Http.Response.json_value ~compress:true ~request:req json reqd
          | Error (status, json) -> Http.Response.json_value ~status ~request:req json reqd)
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/infra/sandboxes/probe"
       (fun state _actor req reqd ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          let started = trigger_probe ~sw ~clock ~base_path () in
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
  |> Server_route.prefix_get
       (Server_route.Permission Masc_domain.CanReadState)
       sandbox_keeper_prefix
       (fun state req reqd ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          match
            Server_utils.extract_path_param
              ~prefix:sandbox_keeper_prefix
              (Http.Request.path req)
          with
          | None ->
            Http.Response.json_value
              ~status:`Bad_request
              ~request:req
              (Env.error_json
                 ~field:"keeper"
                 ~code:Env.Invalid_param
                 "keeper name is required")
              reqd
          | Some raw ->
            let keeper = Uri.pct_decode raw |> String.trim in
            Server_auth_gate_wrappers.with_keeper_access
              reqd
              ~scope:Server_auth_context.Sandbox_or_stop
              ~keeper
              (fun () ->
                 match get_keeper_json ~sw ~clock ~base_path ~keeper () with
                 | Ok json ->
                   Http.Response.json_value ~compress:true ~request:req json reqd
                 | Error (status, json) ->
                   Http.Response.json_value ~status ~compress:true ~request:req json reqd))
;;
