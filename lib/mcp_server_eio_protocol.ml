(** Mcp_server_eio_protocol — JSON-RPC protocol handlers and SSE transport

    Extracted from mcp_server_eio.ml.
    Handles initialize, list (tools/resources/prompts), subscribe, request dispatch,
    resource subscriptions, and stdio transport.
*)

module TP = Mcp_server_eio_tool_profile

type tool_profile = Mcp_server_eio_types.tool_profile =
  | Full
  | Managed_agent
  | Operator_remote
  | Seat

let make_response = Mcp_transport_protocol.make_response
let make_error = Mcp_transport_protocol.make_error

let make_error_typed ?data ~id (code : Mcp_error_code.t) message =
  make_error ?data ~id (Mcp_error_code.to_wire_code code) message
;;

let is_jsonrpc_v2 = Mcp_transport_protocol.is_jsonrpc_v2
let is_jsonrpc_response = Mcp_transport_protocol.is_jsonrpc_response
let get_id = Mcp_transport_protocol.get_id
let is_valid_request_id = Mcp_transport_protocol.is_valid_request_id
let jsonrpc_request_of_yojson = Mcp_transport_protocol.jsonrpc_request_of_yojson

let has_unique_jsonrpc_fields = Mcp_transport_protocol.has_unique_jsonrpc_fields

(** {1 Authentication gate}

    Every JSON-RPC method declares its requirement via {!Auth_requirement.t}.
    The gate is the single enforcement point: handlers receive the raw bearer
    token only after it has been verified against the workspace credential
    store.  When authentication is disabled in the workspace config the gate
    still runs, but it allows all requests so the behavior is controlled by
    configuration rather than bypassed by code paths. *)

module Auth_requirement = struct
  type t =
    | Public
    | Requires_auth
end

type auth_rejection_reason =
  | Missing_token
  | Invalid_token
  | Token_expired of string

let auth_rejection_message = function
  | Missing_token -> "Unauthorized: bearer token required"
  | Invalid_token -> "Unauthorized: invalid bearer token"
  | Token_expired agent -> Printf.sprintf "Unauthorized: bearer token expired for %s" agent
;;

let make_auth_error ~id reason =
  make_error_typed ~id Mcp_error_code.Auth_error (auth_rejection_message reason)
;;

(* The credential store's answer for [token] at a method that requires auth. *)
let find_required_credential ~base_path ~id token =
  match Auth_credential_token.find_credential_by_token base_path ~token with
  | Error (Masc_domain.Auth (Masc_domain.Auth_error.TokenExpired agent)) ->
    Error (make_auth_error ~id (Token_expired agent))
  | Error (Masc_domain.Auth (Masc_domain.Auth_error.InvalidToken _)) ->
    Error (make_auth_error ~id Invalid_token)
  | Error
      (( Masc_domain.Task _
       | Masc_domain.Agent _
       | Masc_domain.System _
       | Masc_domain.Auth
           ( Masc_domain.Auth_error.Unauthorized _
           | Masc_domain.Auth_error.Forbidden _
           | Masc_domain.Auth_error.SameOriginBlocked ) ) as err) ->
    let cause = Masc_domain.masc_error_to_string err in
    Log.Auth.error
      "MCP credential-store lookup failed for request %s: %s"
      (Yojson.Safe.to_string id)
      cause;
    Error
      (make_error_typed
         ~id
         Mcp_error_code.Internal_error
         "Internal credential-store error")
  | Ok cred -> Ok (Some token, Some cred)
;;

(* HIGH-RISK-UNREVIEWED: the dispatcher's gate (RFC
   a-request-reads-its-bearer-once-at-the-door, D3). A door already read the
   bearer of an [Admitted] request, so the gate answers from the principal:

   - [Auth_off]: every method passes, as the workspace runs without auth.
   - [Anonymous]: public methods pass; the others answer [Missing_token].
   - a bearer a credential holds: every method passes, with that credential.
   - the internal Keeper bearer: the store holds no credential for the
     internal Keeper token unless one also holds it, so a method that
     requires auth asks the store, as it did before the door named it.

   An [Unadmitted] request carries no bearer and is answered as a request
   without one, reading whether auth is on as before. *)
let require_auth ~base_path ~requirement ~id ~sender ?auth_token () =
  let module T = Mcp_server_eio_types in
  match sender, requirement with
  | T.Admitted Auth.Auth_off, (Auth_requirement.Public | Auth_requirement.Requires_auth) ->
    Ok (auth_token, None)
  | T.Admitted (Auth.Anonymous | Auth.Bearer _), Auth_requirement.Public ->
    Ok (auth_token, None)
  | T.Admitted Auth.Anonymous, Auth_requirement.Requires_auth -> Error (make_auth_error ~id Missing_token)
  | T.Admitted (Auth.Bearer { resolved = Auth.Token_credential credential; token; _ }),
    Auth_requirement.Requires_auth ->
    Ok (Some token, Some (Auth.token_credential_agent_credential credential))
  | T.Admitted (Auth.Bearer { resolved = Auth.Internal_keeper_bearer; token; _ }),
    Auth_requirement.Requires_auth ->
    find_required_credential ~base_path ~id token
  | T.Unadmitted, Auth_requirement.Public -> Ok (auth_token, None)
  | T.Unadmitted, Auth_requirement.Requires_auth ->
    if Auth.is_auth_enabled base_path
    then Error (make_auth_error ~id Missing_token)
    else Ok (auth_token, None)
;;

let with_required_auth ~base_path ~id ~requirement ~sender ?auth_token f =
  match require_auth ~base_path ~requirement ~id ~sender ?auth_token () with
  | Error e -> e
  | Ok (auth_token, _cred) -> f auth_token
;;

(* The credential the gate verified, [None] when the workspace runs without
   auth. A handler that needs the caller's name reads it here; the bearer is a
   secret and never names anyone. *)
let with_required_credential ~base_path ~id ~requirement ~sender ?auth_token f =
  match require_auth ~base_path ~requirement ~id ~sender ?auth_token () with
  | Error e -> e
  | Ok (_auth_token, credential) -> f credential
;;

let unavailable_tool_message name =
  Printf.sprintf "Tool '%s' is not available on this MCP endpoint." name
;;

(** {1 Resource Subscriptions} *)

let resource_subscription_mutex = Eio.Mutex.create ()
let with_resource_subscription_lock f = Eio_guard.with_mutex resource_subscription_mutex f

let resource_subscriptions : (string, (string, unit) Hashtbl.t) Hashtbl.t =
  Hashtbl.create 64
;;

let resource_is_dynamic uri =
  let lower = String.lowercase_ascii uri in
  not
    (String.contains lower '{'
     || String.starts_with ~prefix:"masc://tool-help" lower)
;;

let max_subscription_uri_bytes = 512
let max_subscriptions_per_session = 64
let max_subscription_sessions = 512

let validate_subscription_uri uri =
  let trimmed = String.trim uri in
  if String.equal trimmed "" then Error "Invalid params: uri must not be empty"
  else if String.length trimmed > max_subscription_uri_bytes then
    Error (Printf.sprintf "Invalid params: uri exceeds %d bytes" max_subscription_uri_bytes)
  else if String.exists (fun c -> let code = Char.code c in code < 0x20 || code = 0x7f) trimmed then
    Error "Invalid params: uri contains control characters"
  else if not (String_util.contains_substring trimmed "://") then
    Error "Invalid params: uri must include a scheme"
  else Ok trimmed
;;

let try_subscribe_resource_for_session ~session_id ~uri =
  match validate_subscription_uri uri with
  | Error _ as err -> err
  | Ok uri ->
    with_resource_subscription_lock (fun () ->
      match Hashtbl.find_opt resource_subscriptions session_id with
      | Some uris ->
        if Hashtbl.mem uris uri then Ok ()
        else if Hashtbl.length uris >= max_subscriptions_per_session then
          Error
            (Printf.sprintf
               "Resource subscription limit (%d per session) exceeded"
               max_subscriptions_per_session)
        else (
          Hashtbl.replace uris uri ();
          Ok ())
      | None ->
        if Hashtbl.length resource_subscriptions >= max_subscription_sessions then
          Error
            (Printf.sprintf
               "Global resource subscription session limit (%d) exceeded"
               max_subscription_sessions)
        else (
          let uris = Hashtbl.create 8 in
          Hashtbl.replace uris uri ();
          Hashtbl.replace resource_subscriptions session_id uris;
          Ok ()))
;;

let unsubscribe_resource_for_session ~session_id ~uri =
  let uri = String.trim uri in
  with_resource_subscription_lock (fun () ->
    match Hashtbl.find_opt resource_subscriptions session_id with
    | Some uris ->
      Hashtbl.remove uris uri;
      if Hashtbl.length uris = 0 then Hashtbl.remove resource_subscriptions session_id
    | None -> ())
;;

let clear_resource_subscriptions_for_session session_id =
  with_resource_subscription_lock (fun () ->
    Hashtbl.remove resource_subscriptions session_id)
;;

module For_testing = struct
  let resource_is_subscribed ~session_id ~uri =
    with_resource_subscription_lock (fun () ->
      match Hashtbl.find_opt resource_subscriptions session_id with
      | None -> false
      | Some uris -> Hashtbl.mem uris uri)
end

let jsonrpc_notification = Mcp_transport_protocol.jsonrpc_notification

let resource_updated_notification uri =
  jsonrpc_notification
    "notifications/resources/updated"
    ~params:(`Assoc [ "uri", `String uri ])
;;

let send_resource_updated_notification ~session_id ~uri =
  Sse.send_to session_id (resource_updated_notification uri)
;;

let notify_subscribed_sessions_for_uri ~uri =
  let session_ids =
    with_resource_subscription_lock (fun () ->
      Hashtbl.fold
        (fun session_id uris acc ->
           if Hashtbl.mem uris uri then session_id :: acc else acc)
        resource_subscriptions
        [])
  in
  List.iter
    (fun session_id -> send_resource_updated_notification ~session_id ~uri)
    session_ids
;;

let () =
  Mcp_server_eio_resource.register_session_resource_notifier
    notify_subscribed_sessions_for_uri
;;

let broadcast_tools_list_changed () =
  let notification = jsonrpc_notification "notifications/tools/list_changed" in
  Sse.broadcast notification;
  (* 2026-07-28 clients receive this on a subscriptions/listen stream instead
     of the GET endpoint, and only if they asked for toolsListChanged. Both go
     out: the older revisions this server still speaks read the SSE broadcast. *)
  Mcp_subscriptions.notify_tools_list_changed notification
;;

let () = Lane_addon_runtime.register_tool_change_handler broadcast_tools_list_changed

let dedup_strings items = items |> List.sort_uniq String.compare
let core_status_resource_ids = [ "status"; "status.json"; "events"; "events.json" ]

let task_resource_ids =
  dedup_strings (core_status_resource_ids @ [ "tasks"; "tasks.json" ])
;;

let agent_resource_ids =
  dedup_strings (core_status_resource_ids @ [ "who"; "who.json" ])
;;

let message_resource_ids =
  dedup_strings (core_status_resource_ids @ [ "messages"; "messages.json" ])
;;

let resource_id_of_uri uri =
  let resource_id, _uri = Mcp_server.parse_masc_resource_uri uri in
  resource_id
;;

let affected_resource_ids_for_tool = function
  | "masc_add_task"
  | "masc_transition"
  | "masc_update_priority"
  | "masc_plan_set_task"
  | "masc_plan_clear_task" -> task_resource_ids
  | "masc_heartbeat" -> agent_resource_ids
  | "masc_broadcast" ->
    message_resource_ids
  | _ -> core_status_resource_ids
;;

let maybe_emit_resource_notifications ~success ~tool_name =
  if success
  then (
    let affected_ids = affected_resource_ids_for_tool tool_name in
    (* Snapshot matching subscriptions under the lock and emit SSE frames
       outside it so an exception or cancellation during [Sse.send_to] cannot
       poison [resource_subscription_mutex] or block subscribers. *)
    let targets =
      with_resource_subscription_lock (fun () ->
        Hashtbl.fold
          (fun session_id uris acc ->
             Hashtbl.fold
               (fun uri () acc ->
                  if
                    resource_is_dynamic uri
                    && List.mem (resource_id_of_uri uri) affected_ids
                  then (session_id, uri) :: acc
                  else acc)
               uris
               acc)
          resource_subscriptions
          [])
    in
    List.iter
      (fun (session_id, uri) -> send_resource_updated_notification ~session_id ~uri)
      targets;
    (* The session table above is how revisions through 2025-11-25 subscribe.
       A 2026-07-28 client named its URIs on a subscriptions/listen request
       instead, and that registry keeps its own filter. *)
    List.iter
      (fun uri ->
         if resource_is_dynamic uri
            && List.mem (resource_id_of_uri uri) affected_ids
         then
           Mcp_subscriptions.notify_resource_updated ~uri
             (resource_updated_notification uri))
      (Mcp_subscriptions.subscribed_resource_uris ()))
;;

(** {1 Protocol Handlers} *)

(* A seat answers tools and nothing else (see [method_allowed_in_profile]),
   so it advertises only tools: a client told about resources or prompts
   would ask for them and read the refusal as a broken server. It has no
   stream to carry list_changed on. *)
let capabilities_for_profile = function
  | Full | Managed_agent | Operator_remote -> Mcp_server.capabilities
  | Seat -> `Assoc [ "tools", `Assoc [ "listChanged", `Bool false ] ]
;;

let handle_initialize_eio ?(profile = Full) id params =
  match Mcp_transport_protocol.initialize_protocol_version params with
  | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_params msg
  | Ok requested_version ->
    let protocol_version =
      Mcp_transport_protocol.negotiate_legacy_protocol_version requested_version
    in
       make_response
         ~id
         (`Assoc
             [ "protocolVersion", `String protocol_version
             ; "serverInfo", Mcp_server.server_info
             ; "capabilities", capabilities_for_profile profile
             ; ( "instructions"
               , `String
                   (match profile with
                    | Full -> TP.default_instructions ()
                    | Managed_agent -> TP.managed_agent_instructions ()
                    | Operator_remote -> TP.operator_remote_instructions ()
                    | Seat -> TP.seat_instructions ()) )
             ; ( "_meta"
               , `Assoc
                   (Mcp_server.meta_field
                      ~key:Mcp_server.server_meta_key
                      [ "serverStartedAt", `String (Masc_domain.now_iso ())
                      ; "serverVersion", `String Build_version.current
                      ; "profile", `String (Mcp_server_eio_types.tool_profile_to_string profile)
                      ]) )
             ])
;;

let profile_instructions = function
  | Full -> TP.default_instructions ()
  | Managed_agent -> TP.managed_agent_instructions ()
  | Operator_remote -> TP.operator_remote_instructions ()
  | Seat -> TP.seat_instructions ()
;;

let handle_server_discover_eio ?(profile = Full) id =
  make_response
    ~id
    (`Assoc
        ([ "resultType", `String "complete"
         ; ( "supportedVersions"
           , `List
               (List.map
                  (fun version -> `String version)
                  Mcp_transport_protocol.supported_protocol_versions) )
         ; "capabilities", capabilities_for_profile profile
         ; "serverInfo", Mcp_server.server_info
         ; "instructions", `String (profile_instructions profile)
         ]
         (* DiscoverResult extends CacheableResult, so these are as required
            here as they are on the list surfaces.  This handler sits above the
            other five in the file and could not reach the builder while each
            module defined its own; the hints now come from [Mcp_server]. *)
         @ Mcp_server.(cache_hint_fields static_catalogue_cache_hint)))
;;

let public_tool_help_schemas () = Config.visible_tool_schemas ()

(* HIGH-RISK-UNREVIEWED: which Add-on tools this caller may see and call
   (RFC a-request-reads-its-bearer-once-at-the-door, step 3b). A bearer the
   door resolved brings its credential and role, so the listing reads
   neither again. A token no door read is looked up as before. *)
let addon_exports_for_request ~profile ~(bearer : Mcp_server_eio_caller_identity.bearer)
    state =
  let config = Mcp_server.workspace_config state in
  let reserved = List.map (fun (schema : Masc_domain.tool_schema) -> schema.name)
      Config.raw_all_tool_schemas in
  let permitted ~agent_name ~principal ~role access =
      let reading = Lane_addon_runtime.tool_export_snapshot ~config ~access ~reserved in
      (* One role answers every name below. [Auth.authorize_tool] resolved it
         again for each name, reading the auth store once per exported tool;
         under a congested owner domain each read costs seconds. [role] is
         lazy so a listing with no Add-on tools reads nothing, as before. Only
         this call forces it, from one fiber, so Stdlib.Lazy needs no lock. *)
      (* Retained tool metadata owns known permissions even when execution is
         supplied by an Add-on. Unknown package tools use the generic Lane
         action permission; package-provided annotations grant no role. *)
      let permits name =
        let permission_tool = match Tool_catalog.registered_metadata name with
          | Some _ -> name
          | None -> "masc_lane_act" in
        let profile_permits = match profile with
          | Full -> true
          | Seat -> TP.is_seat_tool name
          | Managed_agent | Operator_remote -> false in
        profile_permits
        && (match Lazy.force role with
            | Ok role ->
                Result.is_ok
                  (Auth.authorize_tool_for_role ~agent_name ~role ~tool_name:permission_tool)
            | Error _ -> false) in
      let exports = List.filter (fun (export : Lane_addon_runtime.tool_export) ->
        permits export.tool.name) reading.exports in
      (* An installation that cannot serve keeps only the tools this caller
         could have called, so its reason never names a tool it may not see. *)
      let unready = List.filter_map (fun (unready : Lane_addon_unready.t) ->
        match List.filter permits unready.declared_tools with
        | [] -> None
        | declared_tools -> Some { unready with declared_tools }) reading.unready in
      let conflicts = List.filter (fun (conflict : Lane_addon_tool_export.conflict) ->
        permits conflict.name) reading.conflicts in
      access, principal, reserved,
      ({ exports; conflicts; unready } : Lane_addon_runtime.export_snapshot) in
  (* The role a token resolves to, read only when an Add-on tool asks. *)
  let token_role ~agent_name token =
    lazy (Auth.resolve_role config.base_path ~agent_name ~token) in
  let anonymous token =
    permitted ~agent_name:"anonymous" ~principal:Lane_addon_call_context.Anonymous
      ~role:(token_role ~agent_name:"anonymous" token) Lane_addon_sources.Unauthenticated in
  let credentialed (credential : Masc_domain.agent_credential) ~role =
    let access = match credential.role with
      | Masc_domain.Admin -> Lane_addon_sources.Operator_configuration
      | Masc_domain.Worker ->
          (match Keeper_meta_store.read_meta_resolved config credential.agent_name with
           | Ok (Some (keeper, _)) -> Lane_addon_sources.Keeper keeper
           | Ok None | Error _ -> Lane_addon_sources.Unauthenticated)
      | Masc_domain.Player -> Lane_addon_sources.Unauthenticated in
    let principal = match access with
      | Lane_addon_sources.Keeper keeper -> Lane_addon_call_context.Keeper keeper
      | Operator_configuration | Unauthenticated ->
          Lane_addon_call_context.Authenticated_agent credential.agent_name in
    permitted ~agent_name:credential.agent_name ~principal ~role access in
  match profile with
  | Managed_agent | Operator_remote ->
      Ok (Lane_addon_sources.Unauthenticated, Lane_addon_call_context.Anonymous, reserved,
        ({ exports = []; conflicts = []; unready = [] } : Lane_addon_runtime.export_snapshot))
  | Full | Seat ->
      match bearer with
      (* The door resolved the role the same way [Auth.resolve_role] would
         for this credential's owner and this token. *)
      | Mcp_server_eio_caller_identity.Admitted { credential; role; token = _ } ->
          Ok (credentialed credential ~role:(Lazy.from_val (Ok role)))
      | Mcp_server_eio_caller_identity.Unread { token = None; _ } -> Ok (anonymous None)
      | Mcp_server_eio_caller_identity.Unread { token = Some token as auth_token; _ } ->
          match Auth.find_credential_by_token config.base_path ~token with
          | Error _ when not (Auth.is_auth_enabled config.base_path) ->
              Ok (anonymous auth_token)
          | Error error -> Error (Masc_domain.masc_error_to_string error)
          | Ok credential ->
              Ok (credentialed credential
                    ~role:(token_role ~agent_name:credential.agent_name auth_token))
;;

(* The worker SDK still models 2025 tool execution hints and a legacy [icon].
   Neither is part of the 2026 core Tool shape. Publish the supported standard
   fields explicitly; task extensions require separate host negotiation. *)
let addon_tool_json (tool : Mcp_protocol.Mcp_types.tool) =
  `Assoc (
    ["name", `String tool.name; "inputSchema", tool.input_schema]
    @ TP.maybe_assoc_field "description" (Option.map (fun s -> `String s) tool.description)
    @ TP.maybe_assoc_field "title" (Option.map (fun s -> `String s) tool.title)
    @ TP.maybe_assoc_field "outputSchema" tool.output_schema
    @ TP.maybe_assoc_field "annotations"
        (Option.map Mcp_protocol.Mcp_types.tool_annotations_to_yojson tool.annotations))
;;

let handle_list_tools_eio
      ?(profile = Full)
      ?names
      ?(include_hidden = false)
      ?(include_usage = false)
      ?cursor
      ?agent_id
      ~bearer
      state
      id
  =
  let usage_summary =
    if include_usage
    then
      Some
        (Telemetry_eio.summarize_tool_usage
           ?fs:state.Mcp_server.fs
           (Mcp_server.workspace_config state))
    else None
  in
  match addon_exports_for_request ~profile ~bearer state with
  | Error detail -> make_error_typed ~id Mcp_error_code.Invalid_request detail
  | Ok (_, _, _, (reading : Lane_addon_runtime.export_snapshot)) ->
  let tools =
    (TP.tool_schemas_for_profile ~include_hidden state profile
      |> List.map (fun (schema : Masc_domain.tool_schema) ->
          schema.name, TP.tool_json_for_profile ?usage_summary profile schema))
    @ List.map (fun (export : Lane_addon_runtime.tool_export) ->
        export.tool.name, addon_tool_json export.tool) reading.exports
    |> (match names with
      | None -> Fun.id
      | Some wanted -> List.filter (fun (name, _) -> List.mem name wanted))
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  in
  (match agent_id with
   | Some aid ->
     let tool_names = List.map fst tools in
     let profile_str = Mcp_server_eio_types.tool_profile_to_string profile in
     ignore
       (Tool_assignment_telemetry.emit_assigned
          ~agent_id:aid
          ~profile:profile_str
          ~tool_list:tool_names
          ~reason:"mcp tools/list response"
          ())
   | None -> ());
  let total_count = List.length tools in
  match TP.page_items_with_cursor ~kind:"tools" tools cursor with
  | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_params msg
  | Ok (page, next_cursor) ->
    let result_fields =
      [ "tools", `List (List.map snd page) ]
      @ TP.maybe_assoc_field
          "nextCursor"
          (Option.map (fun value -> `String value) next_cursor)
      @ Mcp_server.(cache_hint_fields live_state_cache_hint)
    in
    (* [ListToolsResult] is as closed as [Tool], so the usage counters and the
       paging pair are not result members: both live in [_meta] under this
       server's own prefix, where a later spec key cannot claim them. *)
    let meta_fields =
      Mcp_server.(
        meta_field
          ~key:list_page_meta_key
          [ "totalCount", `Int total_count; "pageSize", `Int (TP.list_page_size ()) ])
      @ Mcp_server.(
          meta_field
            ~key:tool_usage_meta_key
            (match usage_summary with
             | Some summary ->
               [ "usageTelemetryAvailable", `Bool summary.telemetry_available
               ; "usageTelemetryPath", `String summary.telemetry_path
               ; "usageTotalCalls", `Int summary.total_calls
               ]
             | None -> []))
    in
    let result_fields = result_fields @ [ "_meta", `Assoc meta_fields ] in
    make_response ~id (`Assoc result_fields)
;;

let handle_list_resources_eio ~base_path id cursor =
  let tool_help_resources =
    public_tool_help_schemas ()
    |> List.sort (fun (a : Masc_domain.tool_schema) (b : Masc_domain.tool_schema) ->
      String.compare a.name b.name)
    |> List.map (fun (schema : Masc_domain.tool_schema) ->
      let entry = Tool_help_registry.entry_of_schema schema in
      Mcp_server.make_resource
        ~uri:("masc://tool-help/" ^ schema.name)
        ~name:(schema.name ^ Mcp_surface_toml.tool_help_name_suffix)
        ~description:entry.short_description
        ~mime_type:"text/markdown"
        ())
  in
  let resources =
    Mcp_server.resources
    @ tool_help_resources
    @ Mcp_server_eio_resource.wiki_resources ~base_path
    |> List.sort (fun (a : Mcp_server.mcp_resource) b -> String.compare a.uri b.uri)
  in
  match TP.page_items_with_cursor ~kind:"resources" resources cursor with
  | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_params msg
  | Ok (page, next_cursor) ->
    let resources_json = List.map Mcp_server.resource_to_json page in
    let result_fields =
      [ "resources", `List resources_json ]
      @ TP.maybe_assoc_field
          "nextCursor"
          (Option.map (fun value -> `String value) next_cursor)
      @ Mcp_server.(cache_hint_fields live_state_cache_hint)
    in
    make_response ~id (`Assoc result_fields)
;;

let handle_list_resource_templates_eio id cursor =
  let templates =
    Mcp_server.resource_templates
    |> List.sort (fun (a : Mcp_server.mcp_resource_template) b ->
      String.compare a.uri_template b.uri_template)
  in
  match TP.page_items_with_cursor ~kind:"resourceTemplates" templates cursor with
  | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_params msg
  | Ok (page, next_cursor) ->
    let templates_json = List.map Mcp_server.resource_template_to_json page in
    let result_fields =
      [ "resourceTemplates", `List templates_json ]
      @ TP.maybe_assoc_field
          "nextCursor"
          (Option.map (fun value -> `String value) next_cursor)
      @ Mcp_server.(cache_hint_fields static_catalogue_cache_hint)
    in
    make_response ~id (`Assoc result_fields)
;;

let handle_list_prompts_eio id cursor =
  let prompts =
    Mcp_prompt_surface.prompt_defs
    |> List.sort
         (fun (a : Mcp_prompt_surface.prompt_def) (b : Mcp_prompt_surface.prompt_def) ->
            String.compare a.name b.name)
  in
  match TP.page_items_with_cursor ~kind:"prompts" prompts cursor with
  | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_params msg
  | Ok (page, next_cursor) ->
    let prompts_json = List.map Mcp_prompt_surface.prompt_json page in
    let result_fields =
      [ "prompts", `List prompts_json ]
      @ TP.maybe_assoc_field
          "nextCursor"
          (Option.map (fun value -> `String value) next_cursor)
      @ Mcp_server.(cache_hint_fields static_catalogue_cache_hint)
    in
    make_response ~id (`Assoc result_fields)
;;

let handle_get_prompt_eio state id params =
  match params with
  | None -> make_error_typed ~id Mcp_error_code.Invalid_params "Missing params"
  | Some (`Assoc _ as payload) ->
    (match Json_util.assoc_member_opt "name" payload with
     | Some (`String name) ->
       let arguments =
         match Option.value ~default:`Null (Json_util.assoc_member_opt "arguments" payload) with
         | `Assoc _ as args -> args
         | `Null -> `Assoc []
         | _ -> `Assoc []
       in
       (match
          Mcp_prompt_surface.get_json
            ~config:(Mcp_server.workspace_config state)
            ~name
            ~arguments
            Config.raw_all_tool_schemas
        with
        | Ok json -> make_response ~id json
        | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_params msg)
     | _ -> make_error_typed ~id Mcp_error_code.Invalid_params "Invalid params: name must be a string")
  | Some _ -> make_error_typed ~id Mcp_error_code.Invalid_params "Invalid params: expected object"
;;

let handle_resources_subscribe_eio id ?mcp_session_id params =
  match mcp_session_id, params with
  | None, _ -> make_error_typed ~id Mcp_error_code.Invalid_request "resources/subscribe requires an MCP session"
  | Some session_id, Some (`Assoc _ as payload) ->
    (match Json_util.assoc_member_opt "uri" payload with
     | Some (`String uri) ->
       (match try_subscribe_resource_for_session ~session_id ~uri with
        | Ok () -> make_response ~id (`Assoc [])
        | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_params msg)
     | _ -> make_error_typed ~id Mcp_error_code.Invalid_params "Invalid params: uri must be a string")
  | Some _, None -> make_error_typed ~id Mcp_error_code.Invalid_params "Missing params"
  | Some _, Some _ -> make_error_typed ~id Mcp_error_code.Invalid_params "Invalid params: expected object"
;;

let handle_resources_unsubscribe_eio id ?mcp_session_id params =
  match mcp_session_id, params with
  | None, _ -> make_error_typed ~id Mcp_error_code.Invalid_request "resources/unsubscribe requires an MCP session"
  | Some session_id, Some (`Assoc _ as payload) ->
    (match Json_util.assoc_member_opt "uri" payload with
     | Some (`String uri) ->
       unsubscribe_resource_for_session ~session_id ~uri;
       make_response ~id (`Assoc [])
     | _ -> make_error_typed ~id Mcp_error_code.Invalid_params "Invalid params: uri must be a string")
  | Some _, None -> make_error_typed ~id Mcp_error_code.Invalid_params "Missing params"
  | Some _, Some _ -> make_error_typed ~id Mcp_error_code.Invalid_params "Invalid params: expected object"
;;

let optional_string_member key fields =
  match List.assoc_opt key fields with
  | Some (`String value) ->
    let trimmed = String.trim value in
    if trimmed = "" then None else Some trimmed
  | Some `Null | None -> None
  | Some _ -> None
;;

let string_list_member key fields =
  match List.assoc_opt key fields with
  | Some (`List values) ->
    values
    |> List.filter_map (function
      | `String value ->
        let trimmed = String.trim value in
        if trimmed = "" then None else Some trimmed
      | _ -> None)
  | _ -> []
;;

let dashboard_hello_handler =
  ref (fun ~base_path:_ ~session_id:_ ?token:_ () -> Error "Dashboard WS not integrated")

let dashboard_subscribe_handler =
  ref (fun ~session_id:_ ?route:_ ~slices:_ () -> Error "Dashboard WS not integrated")

let dashboard_unsubscribe_handler =
  ref (fun ~session_id:_ ?slices:_ () -> Error "Dashboard WS not integrated")

let dashboard_ping_handler =
  ref (fun ~session_id:_ () -> Error "Dashboard WS not integrated")

let register_dashboard_ws_handlers ~hello ~subscribe ~unsubscribe ~ping =
  dashboard_hello_handler := hello;
  dashboard_subscribe_handler := subscribe;
  dashboard_unsubscribe_handler := unsubscribe;
  dashboard_ping_handler := ping
;;

let dashboard_ack_callback =
  ref (fun ~session_id:_ ~seq:_ ?buffered_amount:_ () -> Error "Dashboard WS not integrated")

let register_dashboard_ack fn =
  dashboard_ack_callback := fn


let dashboard_response_or_error id = function
  | Ok result -> make_response ~id result
  | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_request msg
;;

let handle_dashboard_hello_eio state id ?mcp_session_id params =
  match mcp_session_id, params with
  | None, _ -> make_error_typed ~id Mcp_error_code.Invalid_request "dashboard/hello requires a WebSocket session"
  | Some session_id, Some (`Assoc fields) ->
    let token = optional_string_member "token" fields in
    !dashboard_hello_handler
      ~base_path:(Mcp_server.workspace_config state).base_path
      ~session_id
      ?token
      ()
    |> dashboard_response_or_error id
  | Some _, None -> make_error_typed ~id Mcp_error_code.Invalid_params "Missing params"
  | Some _, Some _ -> make_error_typed ~id Mcp_error_code.Invalid_params "Invalid params: expected object"
;;

let handle_dashboard_subscribe_eio id ?mcp_session_id params =
  match mcp_session_id, params with
  | None, _ -> make_error_typed ~id Mcp_error_code.Invalid_request "dashboard/subscribe requires a WebSocket session"
  | Some session_id, Some (`Assoc fields) ->
    let route = optional_string_member "route" fields in
    let slices = string_list_member "slices" fields in
    (* Server-side copy of the dashboard's GLOBAL_DASHBOARD_PUSH_SLICES, for a
       caller that subscribes without naming slices. "shell" was here until
       #27027 deleted the snapshot provider that was its only filler; keeping it
       would hand such a caller a slice no event can ever be routed to. *)
    let slices = if slices = [] then [ "namespace"; "transport" ] else slices in
    !dashboard_subscribe_handler ~session_id ?route ~slices ()
    |> dashboard_response_or_error id
  | Some _, None -> make_error_typed ~id Mcp_error_code.Invalid_params "Missing params"
  | Some _, Some _ -> make_error_typed ~id Mcp_error_code.Invalid_params "Invalid params: expected object"
;;

let handle_dashboard_unsubscribe_eio id ?mcp_session_id params =
  match mcp_session_id, params with
  | None, _ ->
    make_error_typed ~id Mcp_error_code.Invalid_request "dashboard/unsubscribe requires a WebSocket session"
  | Some session_id, Some (`Assoc fields) ->
    let slices = string_list_member "slices" fields in
    let slices_opt = if slices = [] then None else Some slices in
    !dashboard_unsubscribe_handler ~session_id ?slices:slices_opt ()
    |> dashboard_response_or_error id
  | Some session_id, None ->
    !dashboard_unsubscribe_handler ~session_id ()
    |> dashboard_response_or_error id
  | Some _, Some _ -> make_error_typed ~id Mcp_error_code.Invalid_params "Invalid params: expected object"
;;

let handle_dashboard_ping_eio id ?mcp_session_id params =
  match mcp_session_id, params with
  | None, _ -> make_error_typed ~id Mcp_error_code.Invalid_request "dashboard/ping requires a WebSocket session"
  | Some session_id, None | Some session_id, Some (`Assoc _) ->
    !dashboard_ping_handler ~session_id ()
    |> dashboard_response_or_error id
  | Some _, Some _ -> make_error_typed ~id Mcp_error_code.Invalid_params "Invalid params: expected object"
;;

let handle_dashboard_ack_eio id ?mcp_session_id params =
  match mcp_session_id, params with
  | None, _ -> make_error_typed ~id Mcp_error_code.Invalid_request "dashboard/ack requires a WebSocket session"
  | Some session_id, Some (`Assoc fields) ->
    let seq =
      match List.assoc_opt "seq" fields with
      | Some (`Int n) -> n
      | _ -> 0
    in
    (* Client reports WebSocket.bufferedAmount alongside every ack so the
         server can observe when a dashboard is falling behind.  The key is
         camelCase to match the TypeScript client's wire representation; the
         value is dropped when negative or absent so a malformed client
         cannot poison the gauge. *)
    let buffered_amount =
      match List.assoc_opt "bufferedAmount" fields with
      | Some (`Int n) when n >= 0 -> Some n
      | Some (`Float f) when f >= 0.0 && Float.is_finite f -> Some (int_of_float f)
      | _ -> None
    in
    (!dashboard_ack_callback) ~session_id ~seq ?buffered_amount ()
    |> dashboard_response_or_error id
  | Some _, None -> make_error_typed ~id Mcp_error_code.Invalid_params "Missing params"
  | Some _, Some _ -> make_error_typed ~id Mcp_error_code.Invalid_params "Invalid params: expected object"
;;

let handle_dashboard_ack_notification ?mcp_session_id params =
  ignore (handle_dashboard_ack_eio `Null ?mcp_session_id params);
  `Null
;;

let tool_call_outcome (json : Yojson.Safe.t) : Tool_result.tool_call_outcome =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "error" fields with
     | Some _ -> Tool_result.Error
     | None ->
       (match List.assoc_opt "result" fields with
        | Some (`Assoc result_fields) ->
          (match List.assoc_opt "isError" result_fields with
           | Some (`Bool true) -> Tool_result.Error
           | Some (`Bool false) -> Tool_result.Ok
           | _ -> Tool_result.Unknown)
        | _ -> Tool_result.Unknown))
  | _ -> Tool_result.Unknown
;;

let jsonrpc_id_label = function
  | `String s -> s
  | `Int i -> string_of_int i
  | `Intlit s -> s
  | `Float f -> Printf.sprintf "%0.0f" f
  | _ -> "?"
;;

let jsonrpc_request_id_attr = function
  | `String s ->
    let s = String.trim s in
    if s = "" then None else Some s
  | `Int i -> Some (string_of_int i)
  | `Intlit s ->
    let s = String.trim s in
    if s = "" then None else Some s
  | `Float f -> Some (Printf.sprintf "%0.0f" f)
  | `Null -> None
  | _ -> None
;;

let nonempty_opt = function
  | Some value ->
    let trimmed = String.trim value in
    if trimmed = "" then None else Some trimmed
  | None -> None
;;

let otel_tool_request_context
      ~id
      ?mcp_session_id
      ?mcp_protocol_version
      ?otel_transport_context
      request_json
  =
  let mcp_protocol_version =
    match
      Mcp_transport_protocol.protocol_version_from_request_meta_json request_json
    with
    | Some value -> Some value
    | None -> nonempty_opt mcp_protocol_version
  in
  { Otel_dispatch_hook.jsonrpc_request_id = jsonrpc_request_id_attr id
  ; mcp_session_id = nonempty_opt mcp_session_id
  ; mcp_protocol_version
  ; transport = otel_transport_context
  }
;;

(* The seat door answers only what a player needs: the handshake (initialize,
   or server/discover on the stateless protocol), ping, its tool list and its
   tool calls. The other methods here admit any valid credential (Requires_auth) or
   none (the dashboard ones), and a seat's credential is an invitee's, so they
   are not reachable through it. A method not named here is refused on this
   door, so a method added to the dispatcher stays off the seat until named. *)
let method_allowed_in_profile profile method_ =
  match profile with
  | Full | Managed_agent | Operator_remote -> true
  | Seat ->
    (match method_ with
     | "initialize"
     | "notifications/initialized"
     | "server/discover"
     | "ping"
     | "tools/list"
     | "tools/call" -> true
     | _ -> false)
;;

let mcp_tool_call_log_details ?outcome ~phase ~profile ~tool_name ~id ?mcp_session_id () =
  `Assoc
    ([ "event_family", `String "tool_call"
     ; "tool_name", `String tool_name
     ; "phase", `String phase
     ; "request_id", `String (jsonrpc_id_label id)
     ; ( "session_id", Json_util.string_opt_to_json mcp_session_id )
     ; "profile", `String (Mcp_server_eio_types.tool_profile_to_string profile)
     ]
     @
     match outcome with
     | Some value -> [ "outcome", `String value ]
     | None -> [])
;;

let resource_caller_for ~base_path ~(sender : Mcp_server_eio_types.sender)
      (credential : Masc_domain.agent_credential option)
  : Mcp_server_eio_resource.resource_caller
  =
  match credential with
  | Some cred ->
    (match cred.Masc_domain.role with
     | Masc_domain.Admin -> Mcp_server_eio_resource.Operator_admin
     | Masc_domain.Worker | Masc_domain.Player ->
       Mcp_server_eio_resource.Authenticated_reader
         { agent_name = cred.agent_name
         ; board_reader = Masc_board_handlers.Board_access.named cred.agent_name
         })
  | None ->
    (match sender with
     | Mcp_server_eio_types.Admitted Auth.Auth_off ->
       Mcp_server_eio_resource.Operator_admin
     | Mcp_server_eio_types.Unadmitted ->
       if Auth.is_auth_enabled base_path
       then Mcp_server_eio_resource.Anonymous_reader
       else Mcp_server_eio_resource.Operator_admin
     | Mcp_server_eio_types.Admitted Auth.Anonymous ->
       Mcp_server_eio_resource.Anonymous_reader
     | Mcp_server_eio_types.Admitted (Auth.Bearer { agent_name; role; _ }) ->
       (match role with
        | Masc_domain.Admin -> Mcp_server_eio_resource.Operator_admin
        | Masc_domain.Worker | Masc_domain.Player ->
          Mcp_server_eio_resource.Authenticated_reader
            { agent_name
            ; board_reader = Masc_board_handlers.Board_access.named agent_name
            }))
;;

let request_protocol_error_response = Mcp_request_admission.protocol_error

(** Handle incoming JSON-RPC request - Pure Eio Native *)
let handle_request
      ~handle_call_tool_eio
      ~handle_read_resource_eio
      ~(clock : [> float Eio.Time.clock_ty ] Eio.Resource.t)
      ~sw
      ?(profile = Full)
      ?mcp_session_id
      ?otel_mcp_protocol_version
      ?otel_transport_context
      ~sender
      ?auth_token
      ?(internal_keeper_runtime = false)
      state
      request_str
  =
  (* Every method below asks the gate with this request's [sender]. *)
  let with_required_auth = with_required_auth ~sender in
  let with_required_credential = with_required_credential ~sender in
  try
    match
      Mcp_request_admission.admit
        ~method_allowed:(method_allowed_in_profile profile)
        ~endpoint:(Mcp_server_eio_types.tool_profile_to_string profile)
        request_str
    with
    | Mcp_request_admission.Answer answer -> answer
    | Mcp_request_admission.Notification req ->
      (match req.method_ with
       | "dashboard/ack" ->
         with_required_auth
           ~base_path:(Mcp_server.workspace_config state).Workspace.base_path
           ~id:(get_id req)
           ~requirement:Auth_requirement.Public
           ?auth_token
           (fun _auth_token -> handle_dashboard_ack_notification ?mcp_session_id req.params)
       | _ -> `Null)
    | Mcp_request_admission.Request
        { id; message = json; request = req; protocol } ->
      let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
      (try
              match req.method_ with
              | "server/discover" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Public
                  ?auth_token
                  (fun _auth_token -> handle_server_discover_eio ~profile id)
              | "initialize" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Public
                  ?auth_token
                  (fun _auth_token -> handle_initialize_eio ~profile id req.params)
              | "ping" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Public
                  ?auth_token
                  (fun _auth_token ->
                    let valid_params =
                      match req.params with
                      | None -> true
                      | Some (`Assoc fields) ->
                        (match List.filter_map
                                 (fun (key, value) -> if String.equal key "_meta" then Some value else None)
                                 fields with
                         | [] -> true
                         | [ `Assoc meta ] ->
                           (match List.filter_map
                                    (fun (key, value) -> if String.equal key "progressToken" then Some value else None)
                                    meta with
                            | [] | [ `String _ ] | [ `Int _ ] | [ `Intlit _ ] -> true
                            | [ `Float value ] -> Float.is_finite value && Float.floor value = value
                            | _ -> false)
                         | _ -> false)
                      | Some _ -> false
                    in
                    if valid_params then
                      `Assoc [ "jsonrpc", `String "2.0"; "id", id; "result", `Assoc [] ]
                    else
                      make_error_typed ~id Mcp_error_code.Invalid_params
                        "Ping params or progress metadata are invalid")
              | "notifications/initialized" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Public
                  ?auth_token
                  (fun _auth_token -> make_response ~id `Null)
              | "resources/list" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Requires_auth
                  ?auth_token
                  (fun _auth_token ->
                     match TP.parse_cursor_only_params req.params with
                     | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_params msg
                     | Ok { cursor } ->
                       handle_list_resources_eio ~base_path id cursor)
              | "resources/read" ->
                with_required_credential
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Requires_auth
                  ?auth_token
                  (fun credential ->
                     let caller = resource_caller_for ~base_path ~sender credential in
                     handle_read_resource_eio ?caller:(Some caller) state id req.params)
              | "resources/templates/list" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Requires_auth
                  ?auth_token
                  (fun _auth_token ->
                     match TP.parse_cursor_only_params req.params with
                     | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_params msg
                     | Ok { cursor } -> handle_list_resource_templates_eio id cursor)
              | "subscriptions/listen" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Requires_auth
                  ?auth_token
                  (fun _auth_token ->
                     match Mcp_transport_protocol.validate_subscription_filter_params req.params with
                     | Error message ->
                       make_error_typed ~id Mcp_error_code.Invalid_params message
                     | Ok _filter ->
                       (* The transport opens the long-lived stream only after
                          this common admission succeeds. *)
                       make_response
                         ~id
                         (`Assoc
                           [ ( "_meta"
                             , `Assoc
                                 [ ( Mcp_transport_protocol
                                     .subscription_id_meta_key
                                   , id )
                                 ] )
                           ]))
              | "resources/subscribe" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Requires_auth
                  ?auth_token
                  (fun _auth_token ->
                     handle_resources_subscribe_eio id ?mcp_session_id req.params)
              | "resources/unsubscribe" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Requires_auth
                  ?auth_token
                  (fun _auth_token ->
                     handle_resources_unsubscribe_eio id ?mcp_session_id req.params)
              | "dashboard/hello" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Public
                  ?auth_token
                  (fun _auth_token ->
                     handle_dashboard_hello_eio state id ?mcp_session_id req.params)
              | "dashboard/subscribe" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Public
                  ?auth_token
                  (fun _auth_token ->
                     handle_dashboard_subscribe_eio id ?mcp_session_id req.params)
              | "dashboard/unsubscribe" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Public
                  ?auth_token
                  (fun _auth_token ->
                     handle_dashboard_unsubscribe_eio id ?mcp_session_id req.params)
              | "dashboard/ping" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Public
                  ?auth_token
                  (fun _auth_token ->
                     handle_dashboard_ping_eio id ?mcp_session_id req.params)
              | "dashboard/ack" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Public
                  ?auth_token
                  (fun _auth_token ->
                     handle_dashboard_ack_eio id ?mcp_session_id req.params)
              | "prompts/list" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Requires_auth
                  ?auth_token
                  (fun _auth_token ->
                     match TP.parse_cursor_only_params req.params with
                     | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_params msg
                     | Ok { cursor } -> handle_list_prompts_eio id cursor)
              | "prompts/get" ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Requires_auth
                  ?auth_token
                  (fun _auth_token -> handle_get_prompt_eio state id req.params)
              | "tools/list" ->
                with_required_credential
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Requires_auth
                  ?auth_token
                  (fun credential ->
                     match TP.requested_tool_list_params req.params with
                     | Error msg -> make_error_typed ~id Mcp_error_code.Invalid_params msg
                     | Ok { include_usage = true; _ } when profile = Seat ->
                       (* Usage telemetry counts every agent's calls and names
                          the host path it is read from. *)
                       make_error_typed
                         ~id
                         Mcp_error_code.Invalid_params
                         "include_usage is not available on the seat endpoint"
                     | Ok { names; include_hidden; include_usage; cursor }
                       ->
                       let list_profile =
                         match profile with
                         | Managed_agent | Operator_remote | Seat -> profile
                         | Full -> Full
                       in
                       handle_list_tools_eio
                         ~profile:list_profile
                         ~bearer:
                           (Mcp_server_eio_caller_identity.of_sender sender
                              ~auth_token ~internal_keeper_runtime)
                         ?names
                         ~include_hidden
                         ~include_usage
                         ?cursor
                         (* The same name tools/call looks the assignment
                            up by. *)
                         ?agent_id:
                           (Option.map
                              (fun (credential : Masc_domain.agent_credential) ->
                                 credential.agent_name)
                              credential)
                         state
                         id)
              | "tools/call" ->
                let handle_tools_call auth_token =
                  let operation_start_time = Eio.Time.now clock in
                  (* What the executor knows about the bearer: the door's
                     answer when it resolved one, the token otherwise. *)
                  let bearer =
                    Mcp_server_eio_caller_identity.of_sender sender ~auth_token
                      ~internal_keeper_runtime
                  in
                let otel_context =
                  otel_tool_request_context
                    ~id
                    ?mcp_session_id
                    ?mcp_protocol_version:otel_mcp_protocol_version
                    ?otel_transport_context
                    json
                in
                let failed_tool_call_error ?(tool_name = "") code message =
                  Otel_dispatch_hook.with_request_context
                    otel_context
                    (fun () ->
                       Mcp_server_eio_call_tool
                       .record_mcp_server_operation_duration_sample
                         ~tool_name
                         ~success:false
                         ~duration_seconds:
                           (max 0.0 (Eio.Time.now clock -. operation_start_time));
                       make_error_typed ~id code message)
	                in
	                (match Mcp_server_eio_call_request.decode req.params with
	                 | Error error ->
	                   failed_tool_call_error
	                     ~tool_name:
	                       (Option.value
	                          ~default:""
	                          (Mcp_server_eio_call_request.error_requested_name error))
	                     Mcp_error_code.Invalid_params
	                     (Mcp_server_eio_call_request.error_message error)
	                 | Ok call ->
	                   let name = Mcp_server_eio_call_request.requested_name call in
	                   (try
	                      (* Issue #8699: exhaustive match on tool_profile.
	                               Catch-all `_ -> Full` would silently elevate any
	                               future restricted profile to full tool access
                               (fail-OPEN). Listing every constructor turns a
                               new profile into a compile error so the access
                               decision is reviewed at the boundary. *)
                      let call_profile =
                        match profile with
                        | Operator_remote | Managed_agent | Seat -> profile
                        | Full -> Full
                      in
                      let addon =
                        if Config.is_raw_tool_name name then Ok (None, None)
                        else addon_exports_for_request ~profile:call_profile ~bearer state
                          |> Result.map (fun (access, principal, reserved, (reading : Lane_addon_runtime.export_snapshot)) ->
                              Option.map (fun export -> access, principal, reserved, export)
                                (List.find_opt (fun (export : Lane_addon_runtime.tool_export) ->
                                  String.equal export.tool.name name) reading.exports),
                              (match List.find_opt (fun (conflict : Lane_addon_tool_export.conflict) ->
                                 String.equal conflict.name name) reading.conflicts with
                               | Some conflict -> Some (Lane_addon_tool_export.conflict_to_string conflict)
                               | None -> Lane_addon_unready.summary (Lane_addon_unready.declaring ~name reading.unready))) in
                      match addon with
                      | Error detail -> failed_tool_call_error ~tool_name:name Mcp_error_code.Invalid_request detail
                      | Ok (None, Some reason) ->
                          (* Like tools/list, the endpoint has no callable tool
                             of this name; a name claimed twice names its
                             claimants, and an installation that declares it
                             and cannot serve now is named with why. *)
                          failed_tool_call_error ~tool_name:name Mcp_error_code.Method_not_found reason
                      | Ok (Some (access, principal, reserved, export), _) ->
                          let wire_result = ref None in
                          let execute ~sw:_ ~clock:_ ~workspace_scope ?profile:_ ?mcp_session_id
                              ?invocation_ref:_ ~bearer ?on_caller_resolved state ~name ~arguments =
                            let config = workspace_scope.Mcp_server.config in
                            let identity = Client_registry_eio.get_or_create_identity ?mcp_session_id arguments in
                            let caller = Mcp_server_eio_caller_identity.resolve ~config ~tool_name:name ~arguments
                              ~identity ~cached_resolved_agent:(Option.bind mcp_session_id Client_registry_eio.get_resolved_name)
                              ~bearer
                              ~direct_call_authority:Mcp_server_eio_caller_identity.Restricted_profile
                              ~workspace_initialized:(fun () -> Workspace.is_initialized config)
                              ~log_mcp_exn:Mcp_server_eio_helpers.log_mcp_exn in
                            Option.iter (fun observe -> observe caller) on_caller_resolved;
                            let _ = state in
                            Tool_dispatch.guarded_external_dispatch
                              ~name ~schema:export.tool.input_schema
                              ~args:(Mcp_server_eio_caller_identity.without_caller_marker arguments)
                              ~handler:(fun ~name ~args:arguments ->
                            let start_time = Tool_timing.start () in
                            match Machine_addon_host.call ~principal ~config ~access ~reserved ~export ~arguments with
                            | Ok result ->
                                wire_result := Some result;
                                let data = Mcp_protocol.Mcp_types.tool_result_to_yojson result in
                                (match result.is_error with
                                 | Some true ->
                                     let class_, effect_disposition = Lane_addon_tool_result.failure result in
                                     Tool_result.make_err ~tool_name:name ~start_time ~class_ ~effect_disposition
                                       ?metadata:result._meta ~data (Agent_core.Mcp.text_of_tool_result result)
                                 | None | Some false -> Tool_result.make_ok ~tool_name:name ~start_time ~data ())
                            | Error (Lane_addon_runtime.Host_refusal refusal) ->
                                let class_, detail = match refusal with
                                  | Lane_addon_call_context.Rejected detail | Activity_disabled detail -> Tool_result.Workflow_rejection, detail
                                  | Unavailable detail | Activity_unobserved detail -> Tool_result.Runtime_failure, detail in
                                Tool_result.make_err ~tool_name:name ~start_time ~class_
                                  ~effect_disposition:Tool_result.Proven_pre_effect detail
                            | Error (Lane_addon_runtime.Unavailable detail) ->
                                Tool_result.make_err ~tool_name:name ~start_time
                                  ~class_:Tool_result.Workflow_rejection
                                  ~effect_disposition:Tool_result.Proven_pre_effect detail
                            | Error (Lane_addon_runtime.Outcome_unknown detail) ->
                                Tool_result.make_err ~tool_name:name ~start_time
                                  ~class_:Tool_result.Runtime_failure detail) () in
                          Mcp_server_eio_call_tool.handle_call_tool_eio
                            ~execute_tool_eio:execute ~maybe_emit_resource_notifications
                            ~broadcast_tools_list_changed ~wire_result:(fun () -> !wire_result)
                            ~protocol ~sw ~clock ~profile:call_profile ?mcp_session_id ~bearer
                            state id call
                      | Ok (None, None) ->
                      if
                        not
                          (TP.tool_allowed_in_profile state
                             call_profile
                             name)
                      then
                        failed_tool_call_error
                          ~tool_name:name
                          Mcp_error_code.Method_not_found
                          (unavailable_tool_message name)
                      else (
                        let stateless =
                          match protocol with
                          | Mcp_transport_protocol.Stateless_protocol _ -> true
                          | Mcp_transport_protocol.Legacy_protocol -> false
                        in
                        let elicitation_owner, audit_agent =
                          match sender with
                          | Mcp_server_eio_types.Admitted
                              (Auth.Bearer { agent_name; token; resolved = Auth.Token_credential _; _ }) ->
                            let owner =
                              if stateless && Mcp_elicitation.needs_confirmation name
                              then
                                Some (Mcp_elicitation.owner
                                  ~workspace:base_path
                                  ~profile:(Mcp_server_eio_types.tool_profile_to_string call_profile)
                                  ~agent_name ~credential:token)
                              else None
                            in
                            owner, agent_name
                          | Mcp_server_eio_types.Admitted
                              (Auth.Bearer { resolved = Auth.Internal_keeper_bearer; _ }
                              | Auth.Auth_off | Auth.Anonymous)
                          | Mcp_server_eio_types.Unadmitted -> None, "unauthenticated"
                        in
                        let elicitation_outcome =
                          Mcp_elicitation.evaluate
                            ~stateless
                            ~supports_form_elicitation:
                              (Mcp_transport_protocol.request_supports_form_elicitation req.params)
                            ~owner:elicitation_owner
                            ~tool_name:name
                            ~arguments:
                              (Mcp_server_eio_call_request.arguments call)
                            ~request_state:
                              (Mcp_server_eio_call_request.request_state call)
                            ~input_responses:
                              (Mcp_server_eio_call_request.input_responses call)
                        in
                        let audit_elicitation ~action ~outcome ~state_id =
                          Audit_log.log_action
                            (Mcp_server.workspace_config state)
                            ~agent_id:audit_agent
                            ~action:(Audit_log.Custom action)
                            ~details:
                              (`Assoc
                                [
                                  ("event_family", `String "elicitation");
                                  ("tool_name", `String name);
                                  ("arguments", Mcp_server_eio_call_request.arguments call);
                                  ("outcome", `String outcome);
                                  ( "request_state"
                                  , match state_id with
                                    | Some value -> `String value
                                    | None -> `Null );
                                ])
                            ~outcome:Audit_log.Success
                            ()
                        in
                        let proceed () =
                          Log.Mcp.emit
                            Log.Info
                            ~details:
                              (mcp_tool_call_log_details
                                 ~phase:"started"
                                 ~profile:call_profile
                                 ~tool_name:name
                                 ~id
                                 ?mcp_session_id
                                 ())
                            (Printf.sprintf
                               "tools/call: %s (id=%s, session=%s)"
                               name
                               (jsonrpc_id_label id)
                               (match mcp_session_id with
                                | Some s -> s
                                | None -> "none"));
                          let result =
                            Otel_dispatch_hook.with_request_context
                              otel_context
                              (fun () ->
                                 handle_call_tool_eio
                                   ~sw
                                   ~clock
                                   ~profile
                                   ~protocol
                                   ?mcp_session_id
                                   ~bearer
                                   state
                                   id
                                   call)
                          in
                          let outcome = tool_call_outcome result in
                          let outcome_s = Tool_result.string_of_tool_call_outcome outcome in
                          Log.Mcp.emit
                            (Tool_result.log_level_of_tool_call_outcome outcome)
                            ~details:
                              (mcp_tool_call_log_details
                                 ~phase:"completed"
                                 ~profile:call_profile
                                 ~tool_name:name
                                 ~id
                                 ?mcp_session_id
                                 ~outcome:outcome_s
                                 ())
                            (Printf.sprintf
                               "tools/call completed: %s (outcome=%s)"
                               name
                               outcome_s);
                          result
                        in
                        match elicitation_outcome with
                        | Proceed false -> proceed ()
                        | Proceed true ->
                            audit_elicitation
                              ~action:"elicitation_accepted"
                              ~outcome:"accepted"
                              ~state_id:
                                (Mcp_server_eio_call_request.request_state call);
                            proceed ()
                        | Ask pending ->
                            audit_elicitation
                              ~action:"elicitation_requested"
                              ~outcome:"requested"
                              ~state_id:(Some pending.id);
                            Otel_dispatch_hook.with_request_context
                              otel_context
                              (fun () ->
                                 Mcp_server_eio_call_tool.record_mcp_server_operation_duration_sample
                                   ~tool_name:name
                                   ~success:true
                                   ~duration_seconds:
                                     (max 0.0 (Eio.Time.now clock -. operation_start_time));
                                 make_response
                                   ~id
                                   (`Assoc
                                     [
                                       ("resultType", `String "input_required");
                                       ( "inputRequests"
                                       , Mcp_elicitation.input_requests_json pending );
                                       ("requestState", `String pending.id);
                                       ( "content"
                                       , `List
                                           [
                                             `Assoc
                                               [
                                                 ("type", `String "text");
                                                 ( "text"
                                                 , `String
                                                     (Mcp_elicitation.confirmation_message
                                                        ~tool_name:name) );
                                               ];
                                           ] );
                                       ("isError", `Bool false);
                                     ]))
                        | Refuse { message; decision } ->
                            let action, outcome =
                              match decision with
                              | Some Mcp_elicitation.Decline ->
                                  "elicitation_declined", "declined"
                              | Some Mcp_elicitation.Cancel ->
                                  "elicitation_cancelled", "cancelled"
                              | Some Mcp_elicitation.Accept -> "elicitation_error", "error"
                              | None -> "elicitation_refused", "refused"
                            in
                            audit_elicitation
                              ~action
                              ~outcome
                              ~state_id:
                                (Mcp_server_eio_call_request.request_state call);
                            Log.Mcp.info "tools/call elicitation refused: %s" name;
                            Otel_dispatch_hook.with_request_context
                              otel_context
                              (fun () ->
                                 Mcp_server_eio_call_tool.record_mcp_server_operation_duration_sample
                                   ~tool_name:name
                                   ~success:false
                                   ~duration_seconds:
                                     (max 0.0 (Eio.Time.now clock -. operation_start_time));
                                 make_response
                                   ~id
                                   (`Assoc
                                     [
                                       ("resultType", `String "complete");
                                       ( "content"
                                       , `List
                                           [ `Assoc [ ("type", `String "text"); ("text", `String message) ] ] );
                                       ("isError", `Bool true);
                                     ])))
	                    with
	                    | Mcp_server_eio_call_tool.Managed_agent_translation_failed
		                        reason ->
		                      (* The sentence the caller reads. It carried the
		                         dispatch decision before; now it only carries
		                         the words, so rewording it cannot change which
		                         error code comes back. *)
		                      failed_tool_call_error
		                        ~tool_name:name
		                        Mcp_error_code.Invalid_params
	                        (Printf.sprintf
	                           "managed agent tool translation failed: %s"
	                           reason)))
                in
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Requires_auth
                  ?auth_token
                  handle_tools_call
              | method_ when Mcp_sdk_adapter_masc.handles_method method_ ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Requires_auth
                  ?auth_token
                  (fun _auth_token ->
                     match
                       Mcp_sdk_adapter_masc.dispatch_request
                         ~handle_call_tool_eio
                         ~state
                         ~profile
                         ~sw
                         ~clock
                         ?mcp_session_id
                         json
                     with
                     | Some response -> response
                     | None -> `Null)
              | method_ ->
                with_required_auth
                  ~base_path
                  ~id
                  ~requirement:Auth_requirement.Public
                  ?auth_token
                  (fun _auth_token ->
                     make_error_typed
                       ~id
                       Mcp_error_code.Method_not_found
                       ("Method not found: " ^ method_))
            with
            | Workspace.Not_initialized ->
              make_error_typed
                ~id
                Mcp_error_code.Internal_error
                (Masc_domain.masc_error_to_string
                   (Masc_domain.System Masc_domain.System_error.NotInitialized))
            | Eio.Cancel.Cancelled _ as exn -> raise exn
            | Auth.Auth_config_error _ ->
              make_error_typed
                ~id
                Mcp_error_code.Internal_error
                "Authentication configuration unavailable"
            | exn ->
              let err = Printexc.to_string exn in
              Log.Mcp.error "Request handling failed: method=%s: %s" req.method_ err;
              make_error_typed ~id Mcp_error_code.Internal_error (Printf.sprintf "Internal error: %s" err))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Auth.Auth_config_error _ ->
    make_error_typed
      ~id:`Null
      Mcp_error_code.Internal_error
      "Authentication configuration unavailable"
  | exn ->
    make_error_typed
      ~id:`Null
      ~data:(`String (Printexc.to_string exn))
      Mcp_error_code.Internal_error
      "Internal error"
;;

(** {1 Transport} *)

type transport_mode =
  | Framed (* Content-Length prefixed - MCP stdio mode *)
  | LineDelimited (* One JSON per line - simple mode *)

type legacy_stdio_state =
  | Awaiting_initialize
  | Awaiting_initialized
  | Legacy_ready

type stdio_request_control =
  { mutable cancelled : bool
  ; mutable response_committed : bool
  ; mutable cancel : (unit -> unit) option
  }

exception Stdio_request_cancelled
exception Stdio_output_failed

let detect_mode first_line =
  let lower = String.lowercase_ascii first_line in
  if String.starts_with lower ~prefix:"content-length" then Framed else LineDelimited
;;

(** Read newline-delimited message from Eio flow *)
let read_line_message buf =
  try Some (Eio.Buf_read.line buf) with
  | End_of_file -> None
;;

(** Write Content-Length prefixed message to Eio flow *)
let write_framed_message flow json =
  let body = Yojson.Safe.to_string json in
  let header = Printf.sprintf "Content-Length: %d\r\n\r\n" (String.length body) in
  Eio.Flow.copy_string header flow;
  Eio.Flow.copy_string body flow
;;

(** Write newline-delimited message to Eio flow *)
let write_line_message flow json =
  let body = Yojson.Safe.to_string json in
  Eio.Flow.copy_string body flow;
  Eio.Flow.copy_string "\n" flow
;;

(** Run MCP server in stdio mode with Eio *)
let run_stdio ~handle_request ~sw ~env state =
  if not (Eio_guard.is_ready ()) then
    invalid_arg "run_stdio requires Eio_guard.enable () for its entire lifetime";
  let stdin = Eio.Stdenv.stdin env in
  let stdout = Eio.Stdenv.stdout env in
  let clock = Eio.Stdenv.clock env in
  let transport_session_id = Mcp_session.generate () in
  Log.Mcp.info "MASC MCP Server (Eio stdio mode)";
  Log.Mcp.info "Default workspace: %s" (Mcp_server.workspace_config state).Workspace.base_path;
  let buf = Eio.Buf_read.of_flow stdin ~max_size:(16 * 1024 * 1024) in
  let max_stdio_headers = 64 in
  let read_framed_message_after_first_line first_line =
    let rec read_headers count acc =
      if count >= max_stdio_headers
      then (
        Log.Mcp.warn "stdio framed message exceeded %d headers; closing stream" max_stdio_headers;
        None)
      else
        let line = Eio.Buf_read.line buf in
        if String.length line = 0 || line = "\r"
        then Some (List.rev acc)
        else read_headers (count + 1) (line :: acc)
    in
    match read_headers 1 [ first_line ] with
    | None -> None
    | Some headers ->
      let content_length =
        headers
        |> List.find_map (fun header ->
          let header = String.trim header in
          if
            String.length header > 15
            && String.lowercase_ascii (String.sub header 0 15) = "content-length:"
          then (
            let len_str = String.trim (String.sub header 15 (String.length header - 15)) in
            int_of_string_opt len_str)
          else None)
        |> Option.value ~default:0
      in
      if content_length > 0 then Some (Eio.Buf_read.take content_length buf) else None
  in
  (* One channel carries every response and every subscription's
     notifications, and a notification is written by whichever fiber the change
     happened on. Two interleaved writes would splice one message into another,
     so every write to stdout goes through here. *)
  let write_mutex = Eio.Mutex.create () in
  let output_failed = Atomic.make false in
  let output_error = Atomic.make None in
  let output_failure, signal_output_failure = Eio.Promise.create () in
  let write_json_unlocked ~mode json =
    if Atomic.get output_failed then raise Stdio_output_failed;
    try
      match mode with
      | Framed -> write_framed_message stdout json
      | LineDelimited -> write_line_message stdout json
    with exn ->
      (* Some bytes may already be visible. No later writer may append to an
         unknown partial frame, even if this sink later becomes writable. *)
      let backtrace = Printexc.get_raw_backtrace () in
      ignore (Atomic.compare_and_set output_error None (Some (exn, backtrace)));
      Atomic.set output_failed true;
      ignore (Eio.Promise.try_resolve signal_output_failure ());
      Printexc.raise_with_backtrace exn backtrace
  in
  let with_output_lock f =
    (* Parent cancellation and write errors must not poison the output lock. *)
    match Eio.Mutex.use_rw ~protect:false write_mutex (fun () ->
      try Ok (f ()) with exn -> Error exn) with
    | Ok result -> result
    | Error exn -> raise exn
  in
  let write_json ~mode json =
    with_output_lock (fun () -> write_json_unlocked ~mode json)
  in
  (* A subscription publisher can be a fiber outside this stdio switch. Keep
     a cancellation scope for each send so a cancelled owner can stop and
     physically drain those sends without cancelling their whole publisher. *)
  let output_stopping = Atomic.make false in
  let active_sends = Atomic.make [] in
  let rec update_sends f =
    let old = Atomic.get active_sends in
    if not (Atomic.compare_and_set active_sends old (f old)) then update_sends f
  in
  let track_send f =
    let key = ref () in
    let stop, signal_stop = Eio.Promise.create () in
    let finished, finish = Eio.Promise.create () in
    update_sends (fun sends -> (key, signal_stop, finished) :: sends);
    Fun.protect
      ~finally:(fun () ->
        update_sends (List.filter (fun (other, _, _) -> other != key));
        Eio.Promise.resolve finish ())
      (fun () ->
        (* A send that entered concurrently with retirement must not escape
           the stopping owner's snapshot. Promises are safe across domains;
           cancellation contexts belong to their original domain. *)
        if Atomic.get output_stopping then false
        else
          (* Start the stop watcher first: if shutdown already signalled this
             send, it must not start a new write before observing that signal. *)
          Eio.Fiber.first
            (fun () -> Eio.Promise.await stop; false)
            (fun () -> if Atomic.get output_stopping then false else f ()))
  in
  let respond ~mode response =
    match response with `Null -> () | json -> write_json ~mode json
  in
  (* Live subscriptions/listen streams on this process's stdio channel, keyed
     by the request id that opened each one. On stdio the loop does not park on
     the request the way HTTP does -- the client keeps sending on the same
     channel -- so a subscription ends when the client cancels it or at EOF. *)
  let listen_tokens : (string, Mcp_subscriptions.token) Hashtbl.t =
    Hashtbl.create 4
  in
  (* Retirements remain owned here until their in-flight send has left its
     lock, including when cancellation interrupts a previous drain. *)
  let retired_listens = ref [] in
  let retire_listen token =
    let entry = Mcp_subscriptions.retire token in
    retired_listens := entry :: !retired_listens;
    entry
  in
  let await_listen entry =
    Mcp_subscriptions.await_retired entry;
    retired_listens := List.filter (fun other -> other != entry) !retired_listens
  in
  let active_requests : (string, stdio_request_control) Hashtbl.t = Hashtbl.create 8 in
  let cancel_request control =
    if not control.cancelled && not control.response_committed then (
      control.cancelled <- true;
      Option.iter (fun cancel -> cancel ()) control.cancel)
  in
  let cancel_active key =
    match Hashtbl.find_opt active_requests key with
    | None -> false
    | Some control -> cancel_request control; true
  in
  let cancel_all_active () =
    Hashtbl.iter (fun _ control -> cancel_request control) active_requests
  in
  (* Legacy initialization belongs to this stdio process. Modern requests
     remain stateless even when the process also serves a legacy client. *)
  let legacy_state = ref Awaiting_initialize in
  let cancellation_target = function
    | Some (`Assoc fields) ->
      let values key =
        List.filter_map (fun (name, value) ->
          if String.equal name key then Some value else None) fields
      in
      (match values "requestId", values "reason" with
       | [ id ], ([] | [ `String _ ]) when is_valid_request_id id -> Some id
       | _, _ -> None)
    | Some _ | None -> None
  in
  let close_listen key =
    match Hashtbl.find_opt listen_tokens key with
    | None -> false
    | Some token ->
      let retired = Eio.Cancel.protect (fun () ->
        Hashtbl.remove listen_tokens key;
        retire_listen token) in
      await_listen retired;
      true
  in
  let serve_stdio_listen ~mode ~subscription_id ~params =
      let key = Yojson.Safe.to_string subscription_id in
      let filter =
        Mcp_subscriptions.honoured_filter
          (Mcp_transport_protocol.subscription_filter_of_params params)
      in
      let send json = track_send (fun () -> write_json ~mode json; true) in
      (match
         Mcp_subscriptions.register_after_ack ~subscription_id ~filter ~send
           ~acknowledge:(fun () ->
             send (Mcp_subscriptions.acknowledgement ~subscription_id filter))
       with
       | Some token -> Hashtbl.replace listen_tokens key token
       | None -> ())
  in
  let close_all_listens () =
    Eio.Cancel.protect (fun () ->
      Hashtbl.iter (fun _ token -> ignore (retire_listen token)) listen_tokens;
      Hashtbl.reset listen_tokens;
    );
    try List.iter await_listen !retired_listens with
    | Eio.Cancel.Cancelled _ as cancelled ->
      Eio.Cancel.protect (fun () ->
        Atomic.set output_stopping true;
        let sends = Atomic.get active_sends in
        List.iter (fun (_, stop, _) -> ignore (Eio.Promise.try_resolve stop ())) sends;
        List.iter (fun (_, _, finished) -> Eio.Promise.await finished) sends;
        List.iter await_listen !retired_listens);
      raise cancelled
  in
  let start_request ~request_sw ~mode ~mcp_session_id ~id request_str =
    let key = Yojson.Safe.to_string id in
    let control = { cancelled = false; response_committed = false; cancel = None } in
    Hashtbl.add active_requests key control;
    let respond_if_live response =
      match response with
      | `Null -> ()
      | json ->
        with_output_lock (fun () ->
          if not control.cancelled then (
            (* Once output begins, a concurrent cancellation may no longer
               withdraw an already-committed JSON-RPC message. *)
            control.response_committed <- true;
            write_json_unlocked ~mode json))
    in
    Eio.Fiber.fork ~sw:request_sw (fun () ->
      Fun.protect
        ~finally:(fun () ->
          control.cancel <- None;
          Hashtbl.remove active_requests key)
        (fun () ->
          try
            if not control.cancelled then
              Eio.Cancel.sub (fun context ->
                control.cancel <- Some (fun () -> Eio.Cancel.cancel context Stdio_request_cancelled);
                if control.cancelled then Eio.Cancel.cancel context Stdio_request_cancelled;
                let response =
                  Eio.Switch.run (fun call_sw ->
                    handle_request ~clock ~sw:call_sw ~mcp_session_id state request_str)
                in
                respond_if_live response)
          with
          | Eio.Cancel.Cancelled _ when control.cancelled -> ()
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn ->
            Log.Mcp.error "Stdio request failed: %s" (Printexc.to_string exn);
            if control.response_committed then raise exn
            else respond_if_live
              (make_error_typed ~id Mcp_error_code.Internal_error "Internal error")))
  in
  let rec loop request_sw mode_opt =
    match read_line_message buf with
    | None ->
      Log.Mcp.info "EOF received, shutting down"
    | Some first_line ->
      let first_line = String.trim first_line in
      if first_line = ""
      then loop request_sw mode_opt
      else (
        let mode =
          match mode_opt with
          | Some mode -> mode
          | None ->
            let detected = detect_mode first_line in
            let mode_name =
              match detected with
              | Framed -> "framed (Content-Length)"
              | LineDelimited -> "line-delimited JSON"
            in
            Log.Mcp.debug "Transport mode: %s" mode_name;
            detected
        in
        let request_opt =
          match mode with
          | Framed -> read_framed_message_after_first_line first_line
          | LineDelimited -> Some first_line
        in
        match request_opt with
        | None ->
          Log.Mcp.info "EOF received, shutting down"
        | Some "" -> loop request_sw (Some mode)
        | Some request_str -> (
          let parsed =
            match Yojson.Safe.from_string request_str with
            | json -> Some json
            | exception Yojson.Json_error _ -> None
          in
          let request =
            match parsed with
            | Some json when is_jsonrpc_v2 json && has_unique_jsonrpc_fields json
                             && not (is_jsonrpc_response json) ->
              Result.to_option (jsonrpc_request_of_yojson json)
            | Some _ | None -> None
          in
          (match request, !legacy_state with
           | Some req, Awaiting_initialized
             when Mcp_transport_protocol.is_notification req
                  && String.equal req.method_ "notifications/initialized" ->
             legacy_state := Legacy_ready
           | (Some _ | None), (Awaiting_initialize | Awaiting_initialized | Legacy_ready) -> ());
          let cancelled =
            match request with
            | Some req when Mcp_transport_protocol.is_notification req
                            && String.equal req.method_ "notifications/cancelled" ->
              (match cancellation_target req.params with
               | Some id ->
                 let key = Yojson.Safe.to_string id in
                 close_listen key || cancel_active key
               | None -> false)
            | Some _ | None -> false
          in
          if cancelled then loop request_sw (Some mode)
          else (
            let admission_error =
              match request with
              | Some req when not (Mcp_transport_protocol.is_notification req)
                              && is_valid_request_id (get_id req) ->
                let id = get_id req in
                if Hashtbl.mem listen_tokens (Yojson.Safe.to_string id)
                   || Hashtbl.mem active_requests (Yojson.Safe.to_string id) then
                  Some
                    (make_error_typed ~id:`Null Mcp_error_code.Invalid_request
                       "Request id is already in use")
                else
                  let allow_legacy =
                    match !legacy_state with
                    | Legacy_ready -> true
                    | Awaiting_initialized -> String.equal req.method_ "ping"
                    | Awaiting_initialize -> false
                  in
                  (match
                     Mcp_transport_protocol.classify_request_protocol
                       ~require_stateless:
                         (not allow_legacy && not (String.equal req.method_ "initialize"))
                       ~method_:req.method_ ~params:req.params
                   with
                   | Error error -> Some (request_protocol_error_response ~id error)
                   | Ok (Legacy_protocol | Stateless_protocol _) -> None)
              | Some _ | None -> None
            in
            match admission_error with
            | Some response ->
              respond ~mode response;
              loop request_sw (Some mode)
            | None ->
              let mcp_session_id =
                match request with
                | Some req ->
                  (match Mcp_transport_protocol.classify_request_protocol
                           ~require_stateless:false ~method_:req.method_ ~params:req.params with
                   | Ok (Stateless_protocol _) -> None
                   | Ok Legacy_protocol | Error _ -> Some transport_session_id)
                | None -> Some transport_session_id
              in
              (match request with
               | Some req
                 when not (Mcp_transport_protocol.is_notification req)
                      && is_valid_request_id (get_id req)
                      && List.mem req.method_ [ "tools/call"; "resources/read"; "prompts/get" ] ->
                 start_request ~request_sw ~mode ~mcp_session_id ~id:(get_id req) request_str
               | Some _ | None ->
              let response =
                handle_request
                  ~clock
                  ~sw
                  ~mcp_session_id
                  state
                  request_str
              in
              (match request, response with
               | Some req, `Assoc fields
                 when String.equal req.method_ "subscriptions/listen"
                      && not (Mcp_transport_protocol.is_notification req)
                      && is_valid_request_id (get_id req)
                      && List.mem_assoc "result" fields ->
                 (* The ordinary handler owns JSON-RPC, protocol, profile and
                    auth admission. Its success is only permission to open the
                    transport stream, not the final response to the client. *)
                 serve_stdio_listen ~mode ~subscription_id:(get_id req)
                   ~params:req.params
               | Some req, `Assoc fields when String.equal req.method_ "initialize" ->
                 (match List.assoc_opt "result" fields with
                  | Some (`Assoc result) ->
                    (match List.assoc_opt "protocolVersion" result with
                     | Some (`String version)
                       when not (Mcp_transport_protocol.is_stateless_protocol_version version) ->
                       legacy_state := Awaiting_initialized
                     | Some _ | None -> ())
                  | Some _ | None -> ());
                 respond ~mode response
               | (Some _ | None), _ -> respond ~mode response));
              loop request_sw (Some mode))))
  in
  let result =
    try Ok (
      Eio.Switch.run (fun request_sw ->
        Fun.protect
          ~finally:(fun () -> Eio.Cancel.protect cancel_all_active)
          (fun () ->
            try Eio.Fiber.first
              (fun () -> loop request_sw None)
              (fun () -> Eio.Promise.await output_failure; raise Stdio_output_failed)
            with
            | End_of_file -> Log.Mcp.info "Connection closed"
            | Eio.Cancel.Cancelled _ as exn -> raise exn
            | Stdio_output_failed as exn -> raise exn
            | exn ->
              if Atomic.get output_failed then raise exn
              else Log.Mcp.error "Server error: %s" (Printexc.to_string exn))))
    with exn -> Error (exn, Printexc.get_raw_backtrace ())
  in
  let close_result =
    try Ok (close_all_listens ())
    with exn -> Error (exn, Printexc.get_raw_backtrace ())
  in
  let clear_result =
    try Ok (Eio.Cancel.protect (fun () ->
      clear_resource_subscriptions_for_session transport_session_id;
      Client_registry_eio.unregister_mcp_session transport_session_id))
    with exn -> Error (exn, Printexc.get_raw_backtrace ())
  in
  (* Keep the original parent cancellation; a drain failure must not wrap it
     in Fun.Finally_raised or hide it. Session cleanup still runs. *)
  match result, close_result, clear_result, Atomic.get output_error with
  | Error (Stdio_output_failed, _), _, _, Some (exn, bt) ->
    Printexc.raise_with_backtrace exn bt
  | Error (exn, bt), _, _, _
  | Ok (), Error (exn, bt), _, _
  | Ok (), Ok (), Error (exn, bt), _
  | Ok (), Ok (), Ok (), Some (exn, bt) -> Printexc.raise_with_backtrace exn bt
  | Ok (), Ok (), Ok (), None -> Eio.Fiber.check ()
;;
