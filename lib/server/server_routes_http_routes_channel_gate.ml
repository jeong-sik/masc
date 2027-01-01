(** HTTP routes for the Channel Gate.

    Provides the [/api/v1/gate/*] endpoints that the interface lists. None of
    them takes a channel message: a connector runs in this process and hands
    its messages to {!Channel_gate.handle_inbound}.

    Endpoints that change something need [CanAdmin]. Public
    monitoring surfaces stay on [with_ready_read_signed_in], but their JSON responses
    only emit CORS headers for same-origin or explicitly allowlisted local
    dev origins.

    @since 2.217.0 *)

open Server_auth
open Server_utils

module Http = Http_server_eio

(** GET /api/v1/gate/connector/status?name=<connector>&audit_limit=<n>

    Generic connector status. [name=<connector>] is the only accepted form;
    the [channel=<connector>] spelling it replaced is not read. *)
let resolve_connector_status_name ?name () =
  match Option.map String.trim name with
  | Some name when name <> "" -> Some (String.lowercase_ascii name)
  | _ -> None

let handle_gate_connector_status _state request reqd =
  let connector_name =
    resolve_connector_status_name ?name:(query_param request "name") ()
  in
  match connector_name with
  | None | Some "" ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "name or channel is required")
  | Some name -> (
      match Channel_gate_connector.find name with
      | None ->
          respond_json_value_with_cors ~status:`Not_found request reqd
            (Channel_gate.error_json ("unknown connector: " ^ name))
      | Some connector ->
          match int_query_param request "audit_limit" ~default:10 with
          | Error detail ->
              respond_json_value_with_cors ~status:`Bad_request request reqd
                (Channel_gate.error_json detail)
          | Ok audit_limit ->
          let audit_limit = clamp ~min_v:1 ~max_v:50 audit_limit in
          respond_json_value_with_cors ~status:`OK request reqd
            (Channel_gate_connector.reading_status_json
               (Channel_gate_connector.read_connector ~audit_limit connector)))

(* Typed existence from the meta layer. The previous version ran the whole
   masc_keeper_status dispatch and re-derived the store's [Ok None] by
   substring-matching "keeper not found" in the rendered error — a phrase
   its producers spell two ways, so a wording change silently turned 404
   into 502. Invalid names now read as [Ok false] (404)
   instead of surfacing a resolver error. *)
let keeper_exists ~config keeper_name =
  Keeper_status_detail.keeper_exists_config ~config keeper_name

type gate_roster_result =
  | Gate_roster_prepared of Server_cached_read_http.prepared_http
  | Gate_roster_error of Httpun.Status.t * string

(* The observer list already produces structured data. Rendering it to text
   and parsing it again only repeats work on every read. *)
let gate_roster_result ~project (result : Keeper_tool_surface.tool_result) =
  match result with
  | Tool_result.Completed output -> (
      try
        Gate_roster_prepared (Server_cached_read_http.prepare_json (project output.data))
      with
      | Yojson.Json_error err ->
          Log.Misc.error "channel_gate keeper list projection failed: %s" err;
          Gate_roster_error
            ( `Internal_server_error
            , Yojson.Safe.to_string (Channel_gate.error_json "internal error") ))
  | Tool_result.Failed _ | Tool_result.Deferred _ ->
      Gate_roster_error
        ( `Bad_gateway
        , Yojson.Safe.to_string (Channel_gate.error_json (Tool_result.message result)) )

let respond_gate_roster request reqd = function
  | Gate_roster_prepared prepared ->
    Server_cached_read_http.respond_prepared
      ~extra_headers:(admitted_cors_headers request) ~request reqd prepared
  | Gate_roster_error (status, body) ->
    Http.Response.json ~status ~compress:false ~request
      ~extra_headers:(admitted_cors_headers request) body reqd

let current_authz_snapshot () =
  match Runtime_account_access.current_multi_account_zone () with
  | Some (zone, _now_ms) ->
    (match Authz_zone.read zone with
     | Ok trusted ->
       let snap = (trusted :> Authz_zone.snapshot) in
       Some snap.Authz_zone.state, Some (Authz_record.next_seq snap.Authz_zone.head), true
     | Error (_ : Authz_zone.uncertain) -> None, None, false)
  | None ->
    (match Server_auth_context.current () with
     | Some { Server_auth_context.state; _ } -> Some state, None, false
     | None -> None, None, true)

let ownership_json_for_name (authz_state : Authz_state.t option) name =
  match
    Option.bind authz_state (fun state ->
      Authz_keeper_state.engine_owner state.Authz_state.keepers name)
  with
  | Some Authz_keeper_state.Operator ->
    `Assoc [ "kind", `String "operator" ]
  | Some (Authz_keeper_state.Person (owner, _)) ->
    `Assoc
      [ "kind", `String "person"
      ; "owner_account_id", `String (Authz_types.User_id.to_string owner)
      ]
  | None ->
    `Assoc [ "kind", `String "unknown" ]

let attach_ownership_to_row authz_state = function
  | `Assoc fields as row ->
    (match List.assoc_opt "name" fields with
     | Some (`String name) ->
       let ownership = ownership_json_for_name authz_state name in
       `Assoc (("ownership", ownership) :: List.remove_assoc "ownership" fields)
     | Some _ | None -> row)
  | other -> other

let attach_ownership_to_list authz_state = function
  | `List rows -> `List (List.map (attach_ownership_to_row authz_state) rows)
  | other -> other

let with_keeper_ownership authz_state = function
  | `Assoc fields ->
    `Assoc
      (List.map
         (fun (key, value) ->
            if String.equal key "keepers" || String.equal key "items" then
              key, attach_ownership_to_list authz_state value
            else
              key, value)
         fields)
  | other -> other

let registered_phases ~base_path =
  Keeper_registry.all ~base_path ()
  |> List.map (fun (entry : Keeper_registry.registry_entry) -> entry.name, entry.phase)
  |> List.sort (fun (a, _) (b, _) -> String.compare a b)

(* What a roster answer was made from. A phase that moves without a metadata
   write shows in no file. [operator_keeper_readers] is who reads an Operator
   Keeper besides an Admin session. *)
type roster_basis =
  { files : File_version_cache.Strict.Paths.seen
  ; registered : (string * Keeper_state_machine.phase) list
  ; authz_head : int option
  ; operator_keeper_readers : Runtime_keeper_readers.operator_keepers option
  }

let roster_basis ~(config : Workspace.config) ~authz_head =
  let base_path = config.base_path in
  let started = Unix.gettimeofday () in
  File_version_cache.Strict.Paths.see ~started
    [ Config_dir_resolver.keepers_dir_for_base_path ~base_path
    ; Workspace.keepers_runtime_dir config
    ; Candle_ledger.path ~base_path
    ; Config_dir_resolver.candle_toml_path_for_base_path ~base_path
    ]
  |> Option.map (fun files ->
    { files
    ; registered = registered_phases ~base_path
    ; authz_head
    ; operator_keeper_readers = Runtime.operator_keeper_readers ()
    })

let roster_basis_stands ~(config : Workspace.config) ~authz_head basis =
  Option.equal Int.equal basis.authz_head authz_head
  && Option.equal Runtime_keeper_readers.equal_operator_keepers
       basis.operator_keeper_readers
       (Runtime.operator_keeper_readers ())
  && List.equal
       (fun (name_a, (phase_a : Keeper_state_machine.phase)) (name_b, phase_b) ->
          String.equal name_a name_b && phase_a = phase_b)
       basis.registered
       (registered_phases ~base_path:config.base_path)
  && File_version_cache.Strict.Paths.unchanged basis.files

type kept_roster =
  { basis : roster_basis
  ; built_at : float
  ; prepared : Server_cached_read_http.prepared_http
  }

(* Whose answer a kept roster is. A row says the words of a fault to who may
   read that Keeper and to nobody else, so two Admins get different rosters, and
   so do two Members. These are the parts of a caller that
   [Server_auth_context.can_read_keeper_private] and [is_admin_session] read:
   who asks, the token they ask with and what it may do, the role, and what
   narrows it. Two sessions of one person share an answer. *)
type roster_reader =
  Authz_types.Principal.t
  * Authz_types.Pat_binding.t
  * Masc_domain.agent_role
  * Auth.permission_narrowing

let roster_reader_of (caller : Auth_gate.authenticated) : roster_reader =
  caller.principal, caller.pat_binding, caller.role, caller.narrowing

let kept_rosters_mu = Stdlib.Mutex.create ()
let kept_rosters : (string * int * bool * roster_reader option, kept_roster) Hashtbl.t =
  Hashtbl.create 8
let kept_roster_ttl_s = 2.0

(* A client reads the short list or the detailed one, so this holds both for 32
   people and tokens that read within one [kept_roster_ttl_s]. A full table is
   cleared, and the next reader is answered from the row cache of
   [Keeper_tool_surface]. *)
let kept_rosters_max = 64

(* Upper bound on rows in one keeper-list response, and the default. One
   constant so the two cannot drift: before masc#29077 the default was 100
   while the clamp was 200, so an unparameterised caller was capped below what
   the route was willing to serve, and neither number appeared in the answer.
   The response carries [total] and [truncated], so a workspace that outgrows
   this bound says so instead of returning a short list that looks complete. *)
let keeper_list_max_limit = 200

(** GET /api/v1/gate/keepers?limit=200&detailed=true&fresh=true&offset=<position>

    The Keeper roster the native clients read. [limit] only
    narrows: it is clamped to [1, keeper_list_max_limit] and defaults to the
    bound. [name] narrows the roster to that Keeper's row, or to no row when
    it is not listed; that read never uses the list cache and is not cut by
    [limit]. A [name] that is not one Keeper name answers 400, and so does a
    [limit] that is not an integer.
    Every reader gets every Keeper; the row of one they may not read says the
    kind of a fault without its words ({!Keeper_roster_row.row_for_reader}).
    Only a detailed roster without [name] accepts [offset]. Follow
    [next_offset] while [roster_revision] and the observer stay the same. *)
let handle_gate_keepers ~read_candle state request reqd =
  let config = Mcp_server.workspace_config state in
  let instance = Server_observer_instance.id in
  let expected_fields =
    Uri.query (Uri.of_string request.Httpun.Request.target)
    |> List.concat_map (fun (key, values) ->
      let field = match key with
        | "expected_workspace" -> Some "base_path"
        | "expected_masc_root" -> Some "masc_root"
        | _ -> None in
      match field, values with
      | None, _ -> []
      | Some field, [] -> [field, `Null]
      | Some field, values -> List.map (fun value -> field, `String value) values)
  in
  let expected_workspace = match expected_fields with
    | [] -> `Assoc []
    | fields -> `Assoc ["expected_workspace", `Assoc fields] in
  match Workspace.validate_expected_workspace ~config expected_workspace with
  | Error Workspace.Invalid_workspace_precondition ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid expected_workspace precondition; base_path and masc_root are required together")
  | Error Workspace.Workspace_precondition_failed ->
      respond_json_value_with_cors ~status:`Conflict request reqd
        (Channel_gate.error_json "Server workspace changed; refresh its identity before reading Keepers")
  | Ok _ ->
  let fresh =
    Uri.query (Uri.of_string request.Httpun.Request.target)
    |> List.filter (fun (key, _) -> String.equal key "fresh")
    |> function
       | [] | [ (_, [ "false" ]) ] -> Some false
       | [ (_, [ "true" ]) ] -> Some true
       | _ -> None
  in
  match fresh with
  | None ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "fresh must be one boolean value")
  | Some fresh ->
  let named =
    Uri.query (Uri.of_string request.Httpun.Request.target)
    |> List.filter (fun (key, _) -> String.equal key "name")
    |> function
       | [] -> Ok None
       | [ (_, [ raw ]) ] ->
           Result.map Option.some (Keeper_id.Keeper_name.of_string (String.trim raw))
       | _ -> Error "name must be one keeper name"
  in
  match named with
  | Error detail ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json detail)
  | Ok named ->
  match int_query_param request "limit" ~default:keeper_list_max_limit with
  | Error detail ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json detail)
  | Ok limit ->
  let limit = clamp ~min_v:1 ~max_v:keeper_list_max_limit limit in
  let detailed = bool_query_param request "detailed" ~default:true in
  let offset =
    Keeper_roster_page.parse_offset ~detailed ~named:(Option.is_some named)
      (Uri.query (Uri.of_string request.Httpun.Request.target))
  in
  match offset with
  | Error detail ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json detail)
  | Ok offset ->
  let args =
    `Assoc
      ([ ("limit", `Int limit); ("detailed", `Bool detailed); ("fresh", `Bool fresh) ]
       @ match named with
         | None -> []
         | Some name -> [ ("name", `String (Keeper_id.Keeper_name.to_string name)) ])
  in
  (* [read] runs on a worker domain, where no caller is bound. *)
  let caller =
    Option.map (fun { Server_auth_context.caller; _ } -> caller) (Server_auth_context.current ())
  in
  let is_admin = Option.exists Server_auth_context.is_admin_session caller in
  let authz_state, authz_head, authz_cacheable = current_authz_snapshot () in
  (* Judged in the state whose head stamps the cached answer. *)
  let reads keeper =
    match caller, authz_state with
    | Some caller, Some authz_state ->
      Server_auth_context.can_read_keeper_private ~state:authz_state caller ~keeper
    | Some _, None | None, (Some _ | None) -> false
  in
  let read () =
    (* One worker owns this observation. Failures, portraits, accounts and
       the decay basis must all describe the same ledger read. *)
    let candle = if is_admin then Some (lazy (read_candle ~base_path:config.base_path)) else None in
    let project roster =
      let roster = match candle with
        | None -> roster
        | Some observed ->
          Gate_roster_observations.add ~candle:(Lazy.force observed) ~config roster in
      let roster = with_keeper_ownership authz_state roster in
      match roster with
      | `Assoc fields ->
          let fields = Keeper_roster_page.bind_projection ~instance ~admin:is_admin ~authz_head fields in
          `Assoc (("observer_instance_id", `String instance) :: fields)
      | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as other -> other
    in
    gate_roster_result ~project
      (Keeper_tool_surface.observer_list ?candle ?offset ~instance ~reads ~config args)
  in
  let compute () = Pool_work.submit (Pool_work.cpu ~name:__FUNCTION__ read) in
  if fresh || Option.is_some named || Option.is_some offset then
    respond_gate_roster request reqd (compute ())
  else
    let key = instance, limit, detailed, Option.map roster_reader_of caller in
    let now = Time_compat.now () in
    let hit =
      match
        if authz_cacheable
        then Stdlib.Mutex.protect kept_rosters_mu (fun () -> Hashtbl.find_opt kept_rosters key)
        else None
      with
      | Some { basis; built_at; prepared }
        when now -. built_at >= 0.0
             && now -. built_at < kept_roster_ttl_s
             && roster_basis_stands ~config ~authz_head basis -> Some prepared
      | Some _ | None -> None
    in
    match hit with
    | Some prepared ->
      Server_cached_read_http.respond_prepared
        ~extra_headers:(admitted_cors_headers request) ~request reqd prepared
    | None ->
      let basis = if authz_cacheable then roster_basis ~config ~authz_head else None in
      let result = compute () in
      (match result, basis with
       | Gate_roster_prepared prepared, Some basis ->
         let _state_after, authz_head_after, authz_cacheable_after = current_authz_snapshot () in
         if authz_cacheable_after
            && roster_basis_stands ~config ~authz_head:authz_head_after basis
         then
           Stdlib.Mutex.protect kept_rosters_mu (fun () ->
             if Hashtbl.length kept_rosters >= kept_rosters_max
                && not (Hashtbl.mem kept_rosters key)
             then Hashtbl.clear kept_rosters;
             Hashtbl.replace kept_rosters key
               { basis; built_at = Time_compat.now (); prepared })
       | Gate_roster_prepared _, None | Gate_roster_error _, (Some _ | None) -> ());
      respond_gate_roster request reqd result

(** GET /api/v1/gate/keeper-sandbox-logs?name=<keeper>&tail=<n>

    Authenticated host-runtime log read for the selected Keeper. Discovery is
    label-scoped by the sandbox layer; the route never accepts a caller-owned
    container id.

    A profile that keeps no container on this host is a normal answer, not a
    gateway fault: it returns 200 with state="no_local_stream". A 502 means
    that the local log execution context or runtime could not be read. *)
let handle_gate_keeper_sandbox_logs state request reqd =
  let respond ?(status = `OK) value =
    (* Container stdout/stderr can contain credentials. It is deliberately
       not exposed to browser origins, even after token authentication. *)
    Http_server_eio.Response.json_value ~status ~request value reqd
  in
  let keeper_name =
    query_param request "name"
    |> Option.map String.trim
    |> Option.value ~default:""
  in
  if String.equal keeper_name "" then
    respond ~status:`Bad_request (Channel_gate.error_json "name is required")
  else
    Server_auth_gate_wrappers.with_keeper_access
      reqd
      ~scope:Server_auth_context.Sandbox_or_stop
      ~keeper:keeper_name
      (fun () ->
    let config = Mcp_server.workspace_config state in
    match int_query_param request "tail" ~default:Keeper_sandbox_control.default_log_tail with
    | Error detail -> respond ~status:`Bad_request (Channel_gate.error_json detail)
    | Ok tail ->
    let timeout_sec =
      Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ()
    in
    (match Keeper_sandbox_control.logs ~config ~keeper_name ~timeout_sec ~tail with
     | Ok logs -> respond (Keeper_sandbox_control.logs_to_json logs)
     | Error (Keeper_sandbox_control.Sandbox_logs_meta_read_failed detail) ->
       respond ~status:`Service_unavailable (Channel_gate.error_json detail)
     | Error Keeper_sandbox_control.Sandbox_logs_keeper_not_found ->
       respond ~status:`Not_found
         (Channel_gate.error_json ("unknown keeper: " ^ keeper_name))
     | Error (Keeper_sandbox_control.Sandbox_logs_backend_failed detail) ->
       respond ~status:`Bad_gateway (Channel_gate.error_json detail)))

(** GET /api/v1/gate/keeper-shims

    The execution lane of every keeper whose sandbox the caller reaches, as
    this process last saw it: the shim's release and protocol, when that was
    read, and the last dispatch. A person's view of what [keeper_lane_status]
    gives one keeper about itself.
    Read-only; it starts no guest and asks no endpoint, so a lane nobody has
    used since the server started reads as not asked. *)
let handle_gate_keeper_shims state request reqd =
  let config = Mcp_server.workspace_config state in
  (* What [handle_gate_keeper_sandbox_logs] asks of the one keeper it shows. *)
  let reaches_sandbox keeper =
    match Server_auth_context.current () with
    | None -> false
    | Some { Server_auth_context.caller; state = authz } ->
      Result.is_ok
        (Keeper_access.judge ~state:authz ~caller:(Keeper_access.Caller caller)
           ~scope:Server_auth_context.Sandbox_or_stop ~keeper)
  in
  match Keeper_shim_fleet.json ~config ~reaches_sandbox with
  | Ok json -> Http_server_eio.Response.json_value ~request json reqd
  | Error error ->
    Http_server_eio.Response.json_value ~status:`Service_unavailable ~request
      (Channel_gate.error_json (Keeper_shim_fleet.error_detail error))
      reqd

let http_status_of_binding_error (error : Channel_gate_binding_store.mutation_error) :
    Httpun.Status.t =
  match error with
  | Mutation_refused (Invalid_binding _) -> `Bad_request
  | Mutation_refused Binding_missing -> `Not_found
  | Mutation_refused Binding_owner_changed | Mutation_superseded -> `Conflict
  | Mutation_read_failed _ | Mutation_write_failed _ | Mutation_audit_failed _ ->
      `Internal_server_error

(** Bind one target: the shared channel row, or Discord's channel or server
    row with its stance. *)
let bind_with_connector (module C : Channel_gate_connector.ROWS)
    (request : Gate_connector_binding_request.bind) ~actor_name =
  let keeper_name = request.keeper_name in
  match request.target with
  | Gate_connector_binding_request.Shared_channel channel_id ->
      C.bind ~channel_id ~keeper_name ~actor_name
  | Gate_connector_binding_request.Discord_row { target; stance } ->
      Channel_gate_discord_state.bind_target ~target ~keeper_name ~stance
        ~actor_name

let unbind_with_connector (module C : Channel_gate_connector.ROWS)
    (request : Gate_connector_binding_request.unbind) ~actor_name =
  match request.subject, request.expected_keeper_name with
  | Gate_connector_binding_request.Shared_channel_id channel_id, None ->
      C.unbind ~channel_id ~actor_name
  | Gate_connector_binding_request.Shared_channel_id channel_id,
    Some expected_keeper_name ->
      C.unbind_if_keeper ~channel_id ~expected_keeper_name ~actor_name
  | Gate_connector_binding_request.Discord_target target, expected_keeper_name ->
      Channel_gate_discord_state.unbind_target ?expected_keeper_name ~target
        ~actor_name ()

(* Serializes Keeper app CRUD ([GET/POST/DELETE /api/v1/gate/connector/slack/apps])
   and each connector's config CRUD, so duplicate-token checks, atomic TOML
   writes/deletes, and live fiber reloads never interleave. Every exception
   is captured inside the critical section and re-raised outside so the
   mutex can never be poisoned. *)
let with_non_poisoning_lock mu f =
  match
    Eio.Mutex.use_rw ~protect:false mu (fun () ->
      try `Ok (f ()) with
      | Eio.Cancel.Cancelled _ as exn ->
        `Cancelled (exn, Printexc.get_raw_backtrace ())
      | exn ->
        `Raised (exn, Printexc.get_raw_backtrace ()))
  with
  | `Ok result -> result
  | `Cancelled (exn, bt) -> Printexc.raise_with_backtrace exn bt
  | `Raised (exn, bt) -> Printexc.raise_with_backtrace exn bt

let slack_apps_crud_mu = Eio.Mutex.create ()
let discord_config_crud_mu = Eio.Mutex.create ()
let telegram_config_crud_mu = Eio.Mutex.create ()
let imessage_config_crud_mu = Eio.Mutex.create ()

let with_slack_apps_crud_lock f = with_non_poisoning_lock slack_apps_crud_mu f
let with_discord_config_crud_lock f = with_non_poisoning_lock discord_config_crud_mu f
let with_telegram_config_crud_lock f = with_non_poisoning_lock telegram_config_crud_mu f
let with_imessage_config_crud_lock f = with_non_poisoning_lock imessage_config_crud_mu f

(** Shared bind handler: parse body, validate keeper, dispatch to connector. *)
let handle_bind_for_connector ~sw ~clock state request reqd ~connector_name
    ~(connector : (module Channel_gate_connector.ROWS)) =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match
         Gate_connector_binding_request.parse_bind ~connector_id:connector_name json
       with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok bind_request ->
         let keeper_name = bind_request.keeper_name in
         (match keeper_exists ~config:(Mcp_server.workspace_config state) keeper_name with
          | Error err ->
              respond_json_value_with_cors ~status:`Service_unavailable request reqd
                (Channel_gate.error_json err)
          | Ok false ->
              respond_json_value_with_cors ~status:`Not_found request reqd
                (Channel_gate.error_json ("unknown keeper: " ^ keeper_name))
          | Ok true -> (
              let actor_name =
                sanitized_dashboard_actor_for_request request
                |> Option.value ~default:"dashboard"
                |> String.trim
              in
              match bind_with_connector connector bind_request ~actor_name with
                | Ok payload ->
                    if
                      String.equal connector_name
                        Channel_gate_discord_state.connector_id
                    then
                      Server_discord_in_process_gateway.request_directory_refresh
                        ~sw ~clock
                        ~base_dir:(Mcp_server.workspace_config state).base_path;
                    let reply = Gate_connector_binding_request.with_committed_change
                        ~connector_id:connector_name (Bind bind_request) payload in
                    respond_json_value_with_cors ~status:`OK request reqd reply
                | Error error ->
                    respond_json_value_with_cors
                      ~status:(http_status_of_binding_error error)
                      request reqd
                      (Channel_gate.error_json
                         (Channel_gate_binding_store.mutation_error_to_string error))))))

(** Shared unbind handler: parse body, dispatch to connector. *)
let handle_unbind_for_connector request reqd ~connector_name
    ~(connector : (module Channel_gate_connector.ROWS)) =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match
         Gate_connector_binding_request.parse_unbind ~connector_id:connector_name json
       with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok unbind_request ->
         let actor_name =
           sanitized_dashboard_actor_for_request request
           |> Option.value ~default:"dashboard"
           |> String.trim
         in
         let status, response_json =
           match unbind_with_connector connector unbind_request ~actor_name with
           | Ok payload ->
             let reply = Gate_connector_binding_request.with_committed_change
                 ~connector_id:connector_name (Unbind unbind_request) payload in
             (`OK, reply)
           | Error error ->
             ( http_status_of_binding_error error
             , Channel_gate.error_json
                 (Channel_gate_binding_store.mutation_error_to_string error) )
         in
         respond_json_value_with_cors ~status request reqd response_json))

(* The connector a bind or unbind names, from the rows registry. A
   connector registered without rows refuses the request. *)
let with_rows_connector request reqd ~connector_name run =
  match Channel_gate_connector.find_rows connector_name with
  | Some connector -> run connector
  | None ->
    (match Channel_gate_connector.find connector_name with
     | Some _ ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json
              ("connector " ^ connector_name ^ " keeps no binding rows"))
     | None ->
         respond_json_value_with_cors ~status:`Not_found request reqd
           (Channel_gate.error_json ("unknown connector: " ^ connector_name)))

let with_binding_target request reqd run =
  match Uri.query (Uri.of_string request.Httpun.Request.target) with
  | [ "name", [ raw ] ] when String.trim raw <> "" ->
      let connector_name = String.trim raw in
      with_rows_connector request reqd ~connector_name (run ~connector_name)
  | [] | [ "name", [] ] | [ "name", [ _ ] ] ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "name is required")
  | _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "exactly one connector name is required")

let handle_gate_connector_bind ~sw ~clock state request reqd =
  with_binding_target request reqd (fun ~connector_name connector ->
    handle_bind_for_connector ~sw ~clock state request reqd ~connector_name ~connector)

let handle_gate_connector_unbind _state request reqd =
  with_binding_target request reqd (fun ~connector_name connector ->
    handle_unbind_for_connector request reqd ~connector_name ~connector)

type slack_app_upsert_request = {
  keeper_name : string;
  app_token : string;
  bot_token : string;
}

let validate_json_object_keys ~allowed fields =
  let seen = Hashtbl.create (List.length fields) in
  let rec check = function
    | [] -> Ok ()
    | (key, _) :: rest ->
      if not (List.mem key allowed) then Error ("unknown field: " ^ key)
      else if Hashtbl.mem seen key then Error ("duplicate field: " ^ key)
      else (
        Hashtbl.add seen key ();
        check rest)
  in
  check fields

let is_valid_slack_token_chars value =
  String.for_all (fun c -> c > ' ' && c <= '~') value

let parse_slack_token ~field_name ~prefix fields =
  match List.assoc_opt field_name fields with
  | None -> Error (field_name ^ " is required")
  | Some (`String raw) ->
    let trimmed = String.trim raw in
    if
      String.length trimmed > String.length prefix
      && String.starts_with ~prefix trimmed
      && is_valid_slack_token_chars trimmed
    then Ok trimmed
    else
      Error
        (Printf.sprintf "%s must start with %s and contain no whitespace"
           field_name prefix)
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error (field_name ^ " must be a string")

let parse_required_keeper_name fields =
  match List.assoc_opt "keeper_name" fields with
  | None -> Error "keeper_name is required"
  | Some (`String raw) ->
    let trimmed = String.trim raw in
    if String.equal trimmed "" then Error "keeper_name is required"
    else Ok trimmed
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    Error "keeper_name must be a string"

let parse_slack_app_upsert_json json =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let* () =
      validate_json_object_keys
        ~allowed:[ "keeper_name"; "app_token"; "bot_token" ]
        fields
    in
    let* keeper_name = parse_required_keeper_name fields in
    let* app_token = parse_slack_token ~field_name:"app_token" ~prefix:"xapp-" fields in
    let* bot_token = parse_slack_token ~field_name:"bot_token" ~prefix:"xoxb-" fields in
    Ok { keeper_name; app_token; bot_token }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "request body must be a JSON object"

let parse_slack_app_delete_request ~query_keeper ~body_str =
  let open Server_slack_keeper_apps in
  let query_keeper =
    match Option.map String.trim query_keeper with
    | Some value when not (String.equal value "") -> Some value
    | Some _ | None -> None
  in
  let trimmed_body = String.trim body_str in
  if String.equal trimmed_body "" then
    match query_keeper with
    | Some keeper_name -> Ok (keeper_name, Keeper_app)
    | None -> Error "keeper_name is required"
  else
    match Yojson.Safe.from_string trimmed_body with
    | exception Yojson.Json_error _ -> Error "invalid json"
    | `Assoc fields ->
      let open Result.Syntax in
      let* () = validate_json_object_keys ~allowed:[ "keeper_name"; "orphan_only" ] fields in
      let* body_keeper = parse_required_keeper_name fields in
      let* removal =
        match List.assoc_opt "orphan_only" fields with
        | None | Some (`Bool false) -> Ok Keeper_app
        | Some (`Bool true) -> Ok Orphan_only
        | Some (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
          Error "orphan_only must be a boolean"
      in
      (match query_keeper with
       | Some q when not (String.equal q body_keeper) ->
         Error "conflicting keeper_name in query and request body"
       | Some _ | None -> Ok (body_keeper, removal))
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "request body must be a JSON object"

let duplicate_slack_app_response keeper_name =
  ( `Conflict
  , `Assoc
      [ "ok", `Bool false
      ; "code", `String "slack_app_already_assigned"
      ; "keeper_name", `String keeper_name
      ; "error", `String (Printf.sprintf "Slack app already assigned to Keeper %s" keeper_name)
      ] )

(* A token Slack did not accept stops the save before anything is changed.
   A refusal is the caller's input; no answer is Slack's or the network's
   condition, and the same request may pass later. *)
let slack_token_check_response (failure : Server_slack_app_token_check.failure) =
  let status =
    match failure with
    | Server_slack_app_token_check.Refused _ -> `Bad_request
    | Server_slack_app_token_check.No_answer _ -> `Service_unavailable
  in
  ( status
  , `Assoc
      [ "ok", `Bool false
      ; "error", `String (Server_slack_app_token_check.failure_message failure)
      ; "token_check", Server_slack_app_token_check.failure_json failure
      ] )

type slack_app_change = App_saved | App_removed | App_file_absent | Orphan_removed

(* The connector may already be online through a different Keeper. Only
   this mutation says which app changed. The ordinary status read never
   includes a change, and a save says nothing about a socket's hello. *)
let slack_app_receipt ~keeper_name change =
  let result =
    match change with
    | App_saved -> "saved"
    | App_removed -> "removed"
    | App_file_absent -> "file_absent"
    | Orphan_removed -> "orphan_removed"
  in
  let receipt = `Assoc [ "keeper_name", `String keeper_name; "result", `String result ] in
  let snapshot = Channel_gate_slack_state.snapshot () in
  Channel_gate_connector.snapshot_status_json ~channel:Channel_gate_slack_state.channel
    { snapshot with details = ("slack_app_change", receipt) :: snapshot.details }

(** POST /api/v1/gate/connector/slack/apps

    Admin-session-only upsert/rotation for a Keeper's dedicated Slack app.
    Asks Slack about both tokens first ([slack]); only when Slack accepts
    them does it write
    [<base>/.masc/connectors/slack/apps/<keeper>.toml] with [0o600] atomically
    and live hot-reload its Socket Mode gateway fiber without restarting the
    server. Never echoes tokens in responses or errors. *)
let handle_gate_connector_slack_app_upsert
    ~(slack : Server_slack_app_token_check.slack) state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match parse_slack_app_upsert_json json with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok { keeper_name; app_token; bot_token } ->
         let status, response_json =
           with_slack_apps_crud_lock (fun () ->
             if Slack_apps.discovery_pending () then
               ( `Service_unavailable
               , Channel_gate.error_json
                   "Slack app discovery has not finished yet; retry after startup completes" )
             else
               match Slack_apps.startup_error () with
               | Some err -> (`Service_unavailable, Channel_gate.error_json err)
               | None ->
                 (match Env_config_slack.unavailable_reason () with
                  | Some reason -> (`Service_unavailable, Channel_gate.error_json reason)
                 | None ->
                   let config = Mcp_server.workspace_config state in
                   (match keeper_exists ~config keeper_name with
                    | Error err -> (`Service_unavailable, Channel_gate.error_json err)
                    | Ok false ->
                      (`Not_found, Channel_gate.error_json ("unknown keeper: " ^ keeper_name))
                    | Ok true ->
                      (match
                         Server_slack_keeper_apps.check_files
                           ~base_path:config.base_path ~except_keeper:keeper_name
                           { Server_slack_keeper_apps.app_token; bot_token }
                       with
                       | Error detail ->
                         (`Service_unavailable, Channel_gate.error_json detail)
                       | Ok (Server_slack_keeper_apps.Token_conflict owner) ->
                         duplicate_slack_app_response owner
                       | Ok (Server_slack_keeper_apps.Other_reservations other_reservations) ->
                         let write_and_reload (checked : Server_slack_app_token_check.checked) =
                           let { Server_slack_keeper_apps.app_token; bot_token } = checked.tokens in
                           match
                             Server_slack_keeper_apps.write_app_file
                               ~app_id:checked.bot.identity.bot_app_id
                               ~base_path:config.base_path ~keeper_name ~app_token ~bot_token
                           with
                           | Error (Server_connector_secret_file.Write_before_rename detail) ->
                             (`Internal_server_error, Channel_gate.error_json detail)
                           | Error (Server_connector_secret_file.Write_after_rename detail) ->
                             (* File was already atomically published on disk;
                                converge live in-memory and gateway state
                                before surfacing the parent-sync failure. *)
                             ignore
                               (Server_slack_in_process_gateway.reload_keeper_app ~state checked
                                : (unit, string) result);
                             (`Internal_server_error, Channel_gate.error_json detail)
                           | Ok () ->
                             (match
                                Server_slack_in_process_gateway.reload_keeper_app ~state checked
                              with
                              | Ok () -> (`OK, slack_app_receipt ~keeper_name App_saved)
                              | Error detail ->
                                (`Service_unavailable, Channel_gate.error_json detail))
                         in
                         (* Local refusals come first; Slack is asked only for a
                            save that would otherwise go through. The lock stays
                            held meanwhile, so no other Slack settings change can
                            slip between the answer and the write; each call ends
                            at its request timeout. *)
                         (match
                            Server_slack_app_token_check.check ~other_reservations slack ~keeper_name
                              { Server_slack_keeper_apps.app_token; bot_token }
                          with
                          | Ok checked -> Eio.Cancel.protect (fun () -> write_and_reload checked)
                          | Error (Token failure) -> slack_token_check_response failure
                          | Error Identification_pending ->
                            ( `Service_unavailable
                            , Channel_gate.error_json
                                "Slack is identifying an existing app. Retry after identification or remove the old app file." )
                          | Error (Already_assigned other) -> duplicate_slack_app_response other)))))
         in
         respond_json_value_with_cors ~status request reqd response_json))

let handle_gate_connector_slack_app_inventory state request reqd =
  let config = Mcp_server.workspace_config state in
  let status, json =
    with_slack_apps_crud_lock (fun () ->
      match Server_slack_keeper_apps.orphan_apps ~config with
      | Error _ -> (`Service_unavailable, Channel_gate.error_json "cannot list unassigned Slack apps")
      | Ok files ->
        let item (keeper_name, file_name) =
          `Assoc [ "keeper_name", `String keeper_name; "file_name", `String file_name ]
        in
        (`OK, `Assoc [ "orphan_apps", `List (List.map item files) ]))
  in
  respond_json_value_with_cors ~status request reqd json

let remove_slack_app_file ~(config : Workspace.config) ~keeper_name ~removal =
  let unavailable = Error (`Service_unavailable, "cannot verify the Slack app's Keeper") in
  let remove () =
    match Server_slack_keeper_apps.delete_app_file ~config ~keeper_name ~removal with
    | Ok true ->
      Ok (match removal with Keeper_app -> App_removed | Orphan_only -> Orphan_removed)
    | Ok false ->
      (match removal with
       | Keeper_app -> Ok App_file_absent
       | Orphan_only -> Error (`Not_found, "no orphan Slack app for this Keeper"))
    | Error Keeper_conflict -> Error (`Conflict, "Keeper configured or lifecycle change in progress")
    | Error Names_unread -> unavailable
    | Error (Delete_failed detail) -> Error (`Internal_server_error, detail)
  in
  match removal with
  | Keeper_app ->
    (match keeper_exists ~config keeper_name with
     | Error _ -> unavailable
     | Ok false -> Error (`Not_found, "unknown Keeper")
     | Ok true -> remove ())
  | Orphan_only -> remove ()

(** DELETE /api/v1/gate/connector/slack/apps

    Admin-session-only removal for a Keeper's dedicated Slack app. Deletes its
    TOML file, stops its running Socket Mode fiber, and removes its
    {!Slack_apps} entry without restarting the server. An administrator
    may also remove the app left by a Keeper that no longer exists. *)
let handle_gate_connector_slack_app_delete state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match
      parse_slack_app_delete_request
        ~query_keeper:(query_param request "keeper")
        ~body_str
    with
    | Error message ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json message)
    | Ok (keeper_name, removal) ->
      let status, response_json =
        with_slack_apps_crud_lock (fun () ->
          if Slack_apps.discovery_pending () then
            ( `Service_unavailable
            , Channel_gate.error_json
                "Slack app discovery has not finished yet; retry after startup completes" )
          else
            let config = Mcp_server.workspace_config state in
            Eio.Cancel.protect (fun () ->
              match remove_slack_app_file ~config ~keeper_name ~removal with
              | Error (status, detail) -> (status, Channel_gate.error_json detail)
              | Ok change ->
                Server_slack_in_process_gateway.stop_keeper_app ~keeper_name;
                (`OK, slack_app_receipt ~keeper_name change)))
      in
      respond_json_value_with_cors ~status request reqd response_json)

let read_optional_runtime_toml ~runtime_path =
  match Unix.lstat runtime_path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ""
  | exception Unix.Unix_error (code, _, _) -> Error (Unix.error_message code)
  | _ -> Safe_ops.read_file_safe runtime_path

let parse_enabled_json json =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let* () = validate_json_object_keys ~allowed:[ "enabled" ] fields in
    (match List.assoc_opt "enabled" fields with
     | Some (`Bool value) -> Ok value
     | None -> Error "enabled is required"
     | Some (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
       Error "enabled must be a boolean")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "request body must be a JSON object"

let commit_connector_enabled_config ~namespace ~runtime_path ~enabled =
  match Fs_compat.mkdir_p (Filename.dirname runtime_path) with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Error
      ( `Service_unavailable
      , Channel_gate.error_json
          ("config directory preparation failed: " ^ Printexc.to_string exn) )
  | () ->
    (match
       Runtime_config_file.with_config_lock ~runtime_config_path:runtime_path (fun () ->
         let inner =
           match read_optional_runtime_toml ~runtime_path with
           | Error detail ->
             Error
               ( `Service_unavailable
               , Channel_gate.error_json ("runtime.toml read failed: " ^ detail) )
           | Ok current_text ->
             (match
                Toml_line_editor.edit_nested_scalar current_text
                  ~path:[ Runtime_toml_namespace.key namespace ]
                  ~key:"enabled"
                  ~value:(Some (Toml_line_editor.Bool enabled))
              with
              | Error err ->
                Error
                  ( `Bad_request
                  , Channel_gate.error_json
                      ("runtime.toml edit refused: "
                       ^ Toml_line_editor.nested_edit_error_message err) )
              | Ok updated_text ->
                let open Result.Syntax in
                let* () =
                  if enabled && namespace = Runtime_toml_namespace.Imessage then
                    Result.bind (Otoml.Parser.from_string_result updated_text)
                      Server_connector_credentials.parse_imessage_runtime_config
                    |> Result.map ignore
                    |> Result.map_error (fun detail ->
                      (`Bad_request, Channel_gate.error_json detail))
                  else Ok ()
                in
                (match
                   Runtime_config_commit.commit_config_text_locked
                     ~runtime_config_path:runtime_path updated_text
                 with
                 | Ok receipt ->
                   Workspace_dataset_event.announce
                     Workspace_dataset_event.Runtime_config;
                   Ok receipt.Runtime_config_projection.order
                 | Error (Runtime_config_projection.Config_commit_refused detail) ->
                   Error
                     ( `Bad_request
                     , Channel_gate.error_json ("runtime.toml rejected: " ^ detail) )
                 | Error (Runtime_config_projection.Config_commit_write_failed failure) ->
                   Error
                     ( `Service_unavailable
                     , Channel_gate.error_json
                         ("runtime.toml commit failed: "
                          ^ Fs_compat.atomic_replace_failure_to_string failure) )))
         in
         Ok inner)
     with
     | Ok inner -> inner
     | Error detail ->
       Error
         ( `Service_unavailable
         , Channel_gate.error_json ("runtime config lock failed: " ^ detail) ))

let handle_gate_connector_enabled ~label ~namespace ~with_lock ~set_enabled state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match parse_enabled_json json with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok enabled ->
         let status, response_json =
           with_lock (fun () ->
             let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
             let runtime_path =
               Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
             in
             match commit_connector_enabled_config ~namespace ~runtime_path ~enabled with
             | Error err -> err
             | Ok commit_order ->
               (* Runs outside [Runtime_config_file.with_config_lock] to preserve lock
                  ordering while still serialized under [with_lock] and fenced
                  by [commit_order]. *)
               (match set_enabled ~commit_order ~enabled () with
                | Ok () ->
                  ( `OK
                  , `Assoc
                      [ "ok", `Bool true
                      ; "enabled", `Bool enabled
                      ; "reload_scope", `String "hot_reload"
                      ] )
                | Error detail ->
                  ( `Service_unavailable
                  , Channel_gate.error_json
                      (Printf.sprintf
                         "runtime.toml updated, but live %s connector toggle failed: %s"
                         label detail) )))
         in
         respond_json_value_with_cors ~status request reqd response_json))

let parse_bot_token_credentials_json json =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let* () = validate_json_object_keys ~allowed:[ "bot_token" ] fields in
    (match List.assoc_opt "bot_token" fields with
     | None -> Error "bot_token is required"
     | Some (`String raw) ->
       let trimmed = String.trim raw in
       if String.length trimmed > 0 && is_valid_slack_token_chars trimmed then
         Ok trimmed
       else
         Error "bot_token must be a non-empty token containing no whitespace"
     | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
       Error "bot_token must be a string")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "request body must be a JSON object"

let parse_empty_delete_body body_str =
  let trimmed = String.trim body_str in
  if String.equal trimmed "" then Ok ()
  else
    match Yojson.Safe.from_string trimmed with
    | exception Yojson.Json_error _ -> Error "invalid json"
    | `Assoc fields -> validate_json_object_keys ~allowed:[] fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "request body must be an empty JSON object"

let handle_gate_connector_bot_token_upsert ~label ~with_lock ~write ~reload ~credential_source
    state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match parse_bot_token_credentials_json json with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok bot_token ->
         let status, response_json =
           with_lock (fun () ->
             let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
             match write ~base_path ~bot_token with
             | Error (Server_connector_secret_file.Write_before_rename detail) ->
               (`Internal_server_error, Channel_gate.error_json detail)
             | Error (Server_connector_secret_file.Write_after_rename detail) ->
               ignore (reload () : (unit, string) result);
               (`Internal_server_error, Channel_gate.error_json detail)
             | Ok () ->
               (match reload () with
                | Ok () ->
                  ( `OK
                  , `Assoc
                      [ "ok", `Bool true
                      ; "credential_source", `String (credential_source ())
                      ; "reload_scope", `String "hot_reload"
                      ] )
                | Error detail ->
                  ( `Service_unavailable
                  , Channel_gate.error_json
                      (Printf.sprintf
                         "%s credentials saved, but live gateway reload failed: %s"
                         label detail) )))
         in
         respond_json_value_with_cors ~status request reqd response_json))

let handle_gate_connector_bot_token_delete ~label ~with_lock ~delete ~reload ~credential_source
    state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match parse_empty_delete_body body_str with
    | Error message ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json message)
    | Ok () ->
      let status, response_json =
        with_lock (fun () ->
          let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
          match delete ~base_path with
          | Error detail -> (`Internal_server_error, Channel_gate.error_json detail)
          | Ok removed ->
            (match reload () with
             | Ok () ->
               ( `OK
               , `Assoc
                   [ "ok", `Bool true
                   ; "removed", `Bool removed
                   ; "credential_source", `String (credential_source ())
                   ; "reload_scope", `String "hot_reload"
                   ] )
             | Error detail ->
               ( `Service_unavailable
               , Channel_gate.error_json
                   (Printf.sprintf
                      "%s credentials deleted, but live gateway reload failed: %s"
                      label detail) )))
      in
      respond_json_value_with_cors ~status request reqd response_json)

let contains_control_chars s =
  String.exists (fun c -> Char.equal c '\n' || Char.equal c '\r' || Char.equal c '\000') s

let parse_imessage_config_json json =
  let open Result.Syntax in
  let allowed =
    [ "reply_mode"; "poll_interval_sec"; "chat_db_path"; "self_chat_guid"; "cursor_path" ]
  in
  match json with
  | `Assoc fields ->
    let* () = validate_json_object_keys ~allowed fields in
    if List.is_empty fields then
      Error "at least one imessage config field is required"
    else
      let rec parse acc = function
        | [] -> Ok (List.rev acc)
        | (field, value) :: rest ->
          (match field with
           | "reply_mode" ->
             (match value with
              | `String raw ->
                if contains_control_chars raw then
                  Error "reply_mode must not contain control characters"
                else
                  let trimmed = String.trim raw in
                  if String.equal trimmed "" then
                    parse (("reply_mode", None) :: acc) rest
                  else
                    (match Channel_gate_imessage_state.parse_reply_mode trimmed with
                     | Ok mode ->
                       let canonical = Channel_gate_imessage_state.reply_mode_to_string mode in
                       parse (("reply_mode", Some (Toml_line_editor.String canonical)) :: acc) rest
                     | Error detail -> Error detail)
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
                Error "reply_mode must be a string")
           | "poll_interval_sec" ->
             (match value with
              | `Null -> parse (("poll_interval_sec", None) :: acc) rest
              | `Float seconds ->
                if Float.is_finite seconds && seconds >= 0.5 && seconds <= 300.0 then
                  parse (("poll_interval_sec", Some (Toml_line_editor.Float seconds)) :: acc) rest
                else
                  Error "poll_interval_sec must be between 0.5 and 300 seconds"
              | `Int n ->
                let seconds = float_of_int n in
                if seconds >= 0.5 && seconds <= 300.0 then
                  parse (("poll_interval_sec", Some (Toml_line_editor.Float seconds)) :: acc) rest
                else
                  Error "poll_interval_sec must be between 0.5 and 300 seconds"
              | `Bool _ | `Intlit _ | `String _ | `Assoc _ | `List _ ->
                Error "poll_interval_sec must be a number")
           | "chat_db_path" | "self_chat_guid" | "cursor_path" ->
             (match value with
              | `String raw ->
                if contains_control_chars raw then
                  Error (field ^ " must not contain control characters")
                else
                  let trimmed = String.trim raw in
                  if String.equal trimmed "" then
                    parse ((field, None) :: acc) rest
                  else
                    parse ((field, Some (Toml_line_editor.String trimmed)) :: acc) rest
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
                Error (field ^ " must be a string"))
           | unknown -> Error ("unknown field: " ^ unknown))
      in
      parse [] fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "request body must be a JSON object"

let commit_imessage_config ~runtime_path ~edits =
  match Fs_compat.mkdir_p (Filename.dirname runtime_path) with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Error
      ( `Service_unavailable
      , Channel_gate.error_json
          ("config directory preparation failed: " ^ Printexc.to_string exn) )
  | () ->
    (match
       Runtime_config_file.with_config_lock ~runtime_config_path:runtime_path (fun () ->
         let inner =
           match read_optional_runtime_toml ~runtime_path with
           | Error detail ->
             Error
               ( `Service_unavailable
               , Channel_gate.error_json ("runtime.toml read failed: " ^ detail) )
           | Ok current_text ->
             let path = [ Runtime_toml_namespace.(key Imessage) ] in
             let edited =
               List.fold_left
                 (fun acc (key, value) ->
                    match acc with
                    | Error _ as err -> err
                    | Ok text ->
                      Toml_line_editor.edit_nested_scalar text ~path ~key ~value
                      |> Result.map_error Toml_line_editor.nested_edit_error_message)
                 (Ok current_text)
                 edits
             in
             (match edited with
              | Error detail ->
                Error
                  ( `Bad_request
                  , Channel_gate.error_json ("runtime.toml edit refused: " ^ detail) )
              | Ok updated_text ->
                (match Otoml.Parser.from_string_result updated_text with
                 | Error detail ->
                   Error
                     ( `Bad_request
                     , Channel_gate.error_json ("patched runtime.toml invalid: " ^ detail) )
                 | Ok toml ->
                   (match Server_connector_credentials.parse_imessage_runtime_config toml with
                    | Error detail ->
                      Error (`Bad_request, Channel_gate.error_json detail)
                    | Ok runtime_cfg ->
                      (match
                         Runtime_config_commit.commit_config_text_locked
                           ~runtime_config_path:runtime_path updated_text
                       with
                       | Ok receipt ->
                         Workspace_dataset_event.announce
                           Workspace_dataset_event.Runtime_config;
                         Ok (receipt.Runtime_config_projection.order, runtime_cfg)
                       | Error (Runtime_config_projection.Config_commit_refused detail) ->
                         Error
                           ( `Bad_request
                           , Channel_gate.error_json ("runtime.toml rejected: " ^ detail) )
                       | Error (Runtime_config_projection.Config_commit_write_failed failure) ->
                         Error
                           ( `Service_unavailable
                           , Channel_gate.error_json
                               ("runtime.toml commit failed: "
                                ^ Fs_compat.atomic_replace_failure_to_string failure) )))))
         in
         Ok inner)
     with
     | Ok inner -> inner
     | Error detail ->
       Error
         ( `Service_unavailable
         , Channel_gate.error_json ("runtime config lock failed: " ^ detail) ))

let handle_gate_connector_imessage_config state request reqd =
  Http.Request.read_body_async reqd (fun body_str ->
    match Yojson.Safe.from_string body_str with
    | exception Yojson.Json_error _ ->
      respond_json_value_with_cors ~status:`Bad_request request reqd
        (Channel_gate.error_json "invalid json")
    | json ->
      (match parse_imessage_config_json json with
       | Error message ->
         respond_json_value_with_cors ~status:`Bad_request request reqd
           (Channel_gate.error_json message)
       | Ok edits ->
         let status, response_json =
           with_imessage_config_crud_lock (fun () ->
             let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
             let runtime_path =
               Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
             in
             match commit_imessage_config ~runtime_path ~edits with
             | Error err -> err
             | Ok (commit_order, runtime_config) ->
               (match
                  Server_imessage_in_process_gateway.reload_config
                    ~commit_order ~base_path ~runtime_config ()
                with
                | Ok () ->
                  ( `OK
                  , `Assoc
                      [ "ok", `Bool true
                      ; "reload_scope", `String "hot_reload"
                      ] )
                | Error detail ->
                  ( `Service_unavailable
                  , Channel_gate.error_json
                      ("runtime.toml updated, but live iMessage config reload failed: "
                       ^ detail) )))
         in
         respond_json_value_with_cors ~status request reqd response_json))

(** Register all gate routes on the router. *)
let add_gate_keeper_route ~read_candle =
  Server_route.get (Server_route.Tool { tool_name = "channel_gate" }) "/api/v1/gate/keepers"
    (handle_gate_keepers ~read_candle)

module Gate_roster_for_testing = struct
  let add_route = add_gate_keeper_route
end

let add_routes_with ~slack_app_token_check ~sw ~clock router =
  router
  |> Server_route.get (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/gate/connector/status" (fun state request reqd ->
         handle_gate_connector_status state request reqd
       )

  |> add_gate_keeper_route ~read_candle:(Candle_observe.read ~now:Time_compat.now)

  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState) "/api/v1/gate/keeper-sandbox-logs" (fun state _agent_name request reqd ->
           handle_gate_keeper_sandbox_logs state request reqd)

  |> Server_route.get (Server_route.Token_permission Masc_domain.CanReadState) "/api/v1/gate/keeper-shims" (fun state _agent_name request reqd ->
           handle_gate_keeper_shims state request reqd)

  |> Server_connector_check.add_routes ~clock

  (* Generic connector routes — dispatch by ?name=<connector> *)
  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/gate/connector/bind" (fun state request reqd ->
         handle_gate_connector_bind ~sw ~clock state request reqd
       )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/gate/connector/unbind" (fun state request reqd ->
         handle_gate_connector_unbind state request reqd
       )

  |> Server_route.get (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/gate/connector/slack/apps"
       handle_gate_connector_slack_app_inventory

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/gate/connector/slack/apps" (fun state request reqd ->
         handle_gate_connector_slack_app_upsert ~slack:slack_app_token_check
           state request reqd
       )

  |> Server_route.add (Server_route.Permission Masc_domain.CanAdmin)
       ~path:"/api/v1/gate/connector/slack/apps" ~methods:[ `DELETE ]
       (fun state request reqd ->
          handle_gate_connector_slack_app_delete state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/slack/enabled"
       (fun state request reqd ->
          handle_gate_connector_enabled
            ~label:"Slack"
            ~namespace:Runtime_toml_namespace.Slack
            ~with_lock:with_slack_apps_crud_lock
            ~set_enabled:(fun ~commit_order ~enabled () ->
              Server_slack_in_process_gateway.set_enabled ~commit_order ~enabled ())
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/discord/enabled"
       (fun state request reqd ->
          handle_gate_connector_enabled
            ~label:"Discord"
            ~namespace:Runtime_toml_namespace.Discord
            ~with_lock:with_discord_config_crud_lock
            ~set_enabled:(fun ~commit_order ~enabled () ->
              Server_discord_in_process_gateway.set_enabled ~commit_order ~enabled ())
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/telegram/enabled"
       (fun state request reqd ->
          handle_gate_connector_enabled
            ~label:"Telegram"
            ~namespace:Runtime_toml_namespace.Telegram
            ~with_lock:with_telegram_config_crud_lock
            ~set_enabled:(fun ~commit_order ~enabled () ->
              Server_telegram_in_process_gateway.set_enabled ~commit_order ~enabled ())
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/imessage/enabled"
       (fun state request reqd ->
          let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
          handle_gate_connector_enabled
            ~label:"iMessage"
            ~namespace:Runtime_toml_namespace.Imessage
            ~with_lock:with_imessage_config_crud_lock
            ~set_enabled:(fun ~commit_order ~enabled () ->
              Server_imessage_in_process_gateway.set_enabled
                ~commit_order ~base_path ~enabled ())
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/discord/credentials"
       (fun state request reqd ->
          handle_gate_connector_bot_token_upsert
            ~label:"Discord"
            ~with_lock:with_discord_config_crud_lock
            ~write:Server_connector_credentials.write_discord_bot_token
            ~reload:Server_discord_in_process_gateway.reload_credentials
            ~credential_source:(fun () ->
              Env_config_discord.credential_source_to_string
                (Env_config_discord.credential_source ()))
            state request reqd
        )

  |> Server_route.add (Server_route.Permission Masc_domain.CanAdmin)
       ~path:"/api/v1/gate/connector/discord/credentials" ~methods:[ `DELETE ]
       (fun state request reqd ->
          handle_gate_connector_bot_token_delete
            ~label:"Discord"
            ~with_lock:with_discord_config_crud_lock
            ~delete:Server_connector_credentials.delete_discord_bot_token
            ~reload:Server_discord_in_process_gateway.reload_credentials
            ~credential_source:(fun () ->
              Env_config_discord.credential_source_to_string
                (Env_config_discord.credential_source ()))
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/telegram/credentials"
       (fun state request reqd ->
          handle_gate_connector_bot_token_upsert
            ~label:"Telegram"
            ~with_lock:with_telegram_config_crud_lock
            ~write:Server_connector_credentials.write_telegram_bot_token
            ~reload:Server_telegram_in_process_gateway.reload_credentials
            ~credential_source:(fun () ->
              Env_config_telegram.credential_source_to_string
                (Env_config_telegram.credential_source ()))
            state request reqd
        )

  |> Server_route.add (Server_route.Permission Masc_domain.CanAdmin)
       ~path:"/api/v1/gate/connector/telegram/credentials" ~methods:[ `DELETE ]
       (fun state request reqd ->
          handle_gate_connector_bot_token_delete
            ~label:"Telegram"
            ~with_lock:with_telegram_config_crud_lock
            ~delete:Server_connector_credentials.delete_telegram_bot_token
            ~reload:Server_telegram_in_process_gateway.reload_credentials
            ~credential_source:(fun () ->
              Env_config_telegram.credential_source_to_string
                (Env_config_telegram.credential_source ()))
            state request reqd
        )

  |> Server_route.post (Server_route.Permission Masc_domain.CanAdmin)
       "/api/v1/gate/connector/imessage/config"
       (fun state request reqd ->
          handle_gate_connector_imessage_config state request reqd
        )

let add_routes ~sw ~clock router =
  add_routes_with
    ~slack_app_token_check:(Server_slack_app_token_check.slack_api ~clock)
    ~sw ~clock router
