(** MCP Protocol Server Implementation - Eio Native

    Direct-style async MCP server using OCaml 5.x Effect Handlers.

    Sub-modules (extracted for maintainability):
    - Mcp_server_eio_types: Shared types (tool_profile)
    - Mcp_server_eio_helpers: Logging, wait_for_message_eio
    - Mcp_server_eio_resource: Resource reading handler
    - Mcp_server_eio_execute: Core execute_tool_eio function
    - Mcp_server_eio_call_tool: Tool call handler (retry, timeout, result envelope)
    - Mcp_server_eio_tool_profile: Profile/schema/annotation/pagination helpers
    - Mcp_server_eio_protocol: JSON-RPC handlers, subscriptions, transport
*)

(** {1 Re-exported Types} *)

type server_state = Mcp_server.server_state

type tool_profile = Mcp_server_eio_types.tool_profile =
  | Full
  | Managed_agent
  | Operator_remote
  | Seat

type eio_net = [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t

(** {1 Eio Context Wrappers} *)

let set_net net = Eio_context.set_net net
let set_clock clock = Eio_context.set_clock clock
let get_clock_opt () = Eio_context.get_clock_opt ()

(** {1 State Construction} *)
let get_clock () = Eio_context.get_clock ()

let tool_schema_component_bytes ~name ~description ~input_schema =
  String.length name
  + String.length description
  + String.length (Yojson.Safe.to_string input_schema)
;;

module For_testing = struct
  let create_state ~base_path () = Mcp_server.For_testing.create_state ~base_path
end

let create_state_eio ~sw ~proc_mgr ~fs ~clock ~mono_clock ~net ~base_path =
  Mcp_server.create_state_eio
    ~sw
    ~proc_mgr
    ~fs
    ~clock
    ~mono_clock
    ~net:(net :> Eio_context.eio_net)
    ~base_path
;;

(* Tag registry initialization. *)
let () =
  let open Tool_dispatch in
  Board_tool.register ();
  (* P0-1 unified tool registry ratchet: fill any gaps left by module-load
     [Tool_spec] registrations and ensure every LLM-visible schema has a tag.
     Safe to call multiple times; existing registrations are preserved. *)
  Unified_tool_registry.register_all ();
  Unified_tool_registry.enforce_visible_tag_coverage ();
  mark_tag_registry_initialized ();
  (* Report exact visible schema-component bytes. Provider tokenization is not
     inferred before dispatch; authoritative token usage arrives in responses. *)
  (let schemas = Config.visible_tool_schemas () in
   let count = List.length schemas in
   let component_bytes =
     List.fold_left
       (fun acc (s : Masc_domain.tool_schema) ->
          acc
          + tool_schema_component_bytes
              ~name:s.name
              ~description:s.description
              ~input_schema:s.input_schema)
       0
       schemas
   in
   Otel_metric_store.set_tool_schema_stats ~count ~component_bytes);
  (* Wire tag-based dispatch for keeper masc_* tools.
     See #4579: keeper_tool_dispatch_runtime uses handler registry (Tool_Board only),
     this callback adds tag-registry dispatch for ~190 more tools. *)
  Keeper_tool_shared_runtime.tag_dispatch_fn := Keeper_tag_dispatch.dispatch;
  Log.Mcp.info "Tag registry initialized: %d tools registered" (tag_registry_count ());
  (* C-4: Register input schema validation pre-hook.
     Validates tool arguments against their declared input_schema
     before dispatch — catches missing required fields and type mismatches. *)
  Tool_input_validation.register_pre_hook ()
;;

(** {1 execute_tool_eio -- included from Mcp_server_eio_execute} *)

include Mcp_server_eio_execute

(** {1 Resource Subscription Re-exports} *)

let clear_resource_subscriptions_for_session =
  Mcp_server_eio_protocol.clear_resource_subscriptions_for_session
;;

(** {1 Public API} *)

let handle_request
      ~(clock : [> float Eio.Time.clock_ty ] Eio.Resource.t)
      ~sw
      ?(profile = Full)
      ?mcp_session_id
      ?otel_mcp_protocol_version
      ?otel_transport_context
      ~sender
      ?keeper_caller
      ?auth_token
      state
      request_str
  =
  Mcp_server_eio_protocol.handle_request
    ~handle_call_tool_eio:
      (fun
        ~sw
        ~clock
        ~profile
        ~protocol
        ?mcp_session_id
        ~bearer
        ?keeper_caller
        state
        id
        call ->
      Mcp_server_eio_call_tool.handle_call_tool_eio
        ~execute_tool_eio
        ~maybe_emit_resource_notifications:
          Mcp_server_eio_protocol.maybe_emit_resource_notifications
        ~broadcast_tools_list_changed:Mcp_server_eio_protocol.broadcast_tools_list_changed
        ~sw
        ~clock
        ~profile
        ~protocol
        ?mcp_session_id
        ~bearer
        ?keeper_caller
        state
        id
        call)
    ~handle_read_resource_eio:Mcp_server_eio_resource.handle_read_resource_eio
    ~clock
    ~sw
    ~profile
    ?mcp_session_id
    ?otel_mcp_protocol_version
    ?otel_transport_context
    ~sender
    ?keeper_caller
    ?auth_token
    state
    request_str
;;

(* The stdio door authenticates each request against the multi-account
   authorization zone (scoped PAT or Service credential). PAT and Service
   tokens never carry [Admin]. The credential names the caller with the name
   HTTP gives it (Auth_gate.actor_of_principal), and that name replaces any a
   [tools/call]'s arguments carry (RFC keeper-events-reach-their-readers
   D7). *)
let stdio_admission ~zone ~auth_token ~now_ms request_str =
  let principal =
    match auth_token with
    | None ->
      Error (Mcp_error_code.Auth_error, "Unauthorized: bearer token required")
    | Some raw_token ->
      (match Authz_zone.read zone with
       | Error (_ : Authz_zone.uncertain) ->
         Error (Mcp_error_code.Internal_error, "Authorization zone unavailable")
       | Ok trusted ->
         (match Authz_credential_token.read raw_token with
          | Authz_credential_token.Pat_token pat ->
            (match Authz_pat.authenticate trusted ~now_ms pat with
             | Ok { Authz_pat.user_id; pat_id; pat_scope } ->
               let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
               let principal = Authz_types.Principal.Human user_id in
               (* RFC keeper-events-reach-their-readers D7: a PAT whose owner is
                  an Admin reads Operator Keepers like an Admin session when its
                  scope names [Manage_operator_keeper], and that rule is stated
                  for every door that runs the same judgment — HTTP, MCP and
                  stdio. [Keeper_access.pat_operates_operator_keepers] reads the
                  caller's role to decide it, so a stdio PAT that reported
                  [Worker] whatever its owner is could never satisfy it while
                  the same PAT succeeded over HTTP. The role stays
                  [is_admin_session]'s business: it still answers false for
                  every PAT, because it wants [Not_pat]. *)
               let role =
                 if Authz_principal_state.is_player state.Authz_state.principals user_id
                 then Masc_domain.Player
                 else if Authz_principal_state.is_admin state.Authz_state.principals user_id
                 then Masc_domain.Admin
                 else Masc_domain.Worker
               in
               let narrowing = Auth.narrowing_of_principal state principal in
               let allowed_effects =
                 pat_scope.Authz_types.Pat_scope.scope
                   .Authz_types.Authorization_scope.allowed_effects
               in
               (match
                  Auth.check_permission
                    ~role
                    ~narrowing
                    ~permission:Masc_domain.CanReadState
                with
                | Auth.Permission_outside_set { name } ->
                  Error
                    ( Mcp_error_code.Auth_error
                    , Printf.sprintf
                        "Forbidden: stdio (permission set %s lacks %s)"
                        name
                        (Masc_domain.permission_to_string Masc_domain.CanReadState) )
                | Auth.Permission_outside_role ->
                  Error
                    ( Mcp_error_code.Auth_error
                    , "Forbidden: this stdio endpoint requires CanReadState" )
                | Auth.Permission_allowed ->
                  if Authz_types.Effect_scope.mem Authz_types.Effect.Read_state allowed_effects
                  then (
                    let pat_binding = Authz_types.Pat_binding.Pat pat_scope in
                    let authenticated : Auth_gate.authenticated =
                      { Auth_gate.principal
                      ; binding = Auth_gate.Pat pat_id
                      ; pat_binding
                      ; role = Auth_gate.role_of state principal
                      ; narrowing
                      }
                    in
                    Ok
                      ( Auth.request_principal_of_auth_gate
                          ~agent_name:(Auth_gate.actor_of_principal principal)
                          ~role
                          ~pat_binding
                          ~narrowing
                          ~binding_id:(Authz_types.Pat_id.to_string pat_id)
                      , Keeper_access.Caller authenticated ))
                  else
                    Error
                      ( Mcp_error_code.Auth_error
                      , "Forbidden: PAT lacks Read_state effect for stdio" ))
             | Error (_ : Authz_pat.refusal) ->
               Error (Mcp_error_code.Auth_error, "Unauthorized: invalid or expired bearer token"))
          | Authz_credential_token.Service_credential_token svc ->
            (match Authz_service_credential.authenticate trusted svc with
             | Ok { Authz_service_credential.service_id; credential_id } ->
               let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
               let principal = Authz_types.Principal.Service service_id in
               let narrowing = Auth.narrowing_of_principal state principal in
               let authenticated : Auth_gate.authenticated =
                 { Auth_gate.principal
                 ; binding = Auth_gate.Service_credential credential_id
                 ; pat_binding = Authz_types.Pat_binding.Not_pat
                 ; role = Masc_domain.Worker
                 ; narrowing
                 }
               in
               Ok
                 ( Auth.request_principal_of_auth_gate
                     ~agent_name:(Auth_gate.actor_of_principal principal)
                     ~role:Masc_domain.Worker
                     ~pat_binding:Authz_types.Pat_binding.Not_pat
                     ~narrowing
                     ~binding_id:(Authz_types.Service_credential_id.to_string credential_id)
                 , Keeper_access.Caller authenticated )
             | Error (_ : Authz_service_credential.refusal) ->
               Error (Mcp_error_code.Auth_error, "Unauthorized: invalid or expired bearer token"))
          | Authz_credential_token.Player_credential_token (_ : Authz_credential_token.Player_credential.t) ->
            Error
              ( Mcp_error_code.Auth_error
              , "Forbidden: this stdio endpoint requires CanReadState" )
          | Authz_credential_token.Pat_malformed
          | Authz_credential_token.Service_credential_malformed
          | Authz_credential_token.Player_credential_malformed
          | Authz_credential_token.No_prefix ->
            Error (Mcp_error_code.Auth_error, "Unauthorized: invalid or expired bearer token")))
  in
  Result.map
    (fun ((principal : Auth.request_principal), (keeper_caller : Keeper_access.caller)) ->
      ( principal
      , keeper_caller
      , Mcp_actor_injection.inject_agent_name_into_body
          ~agent_name:principal.Auth.agent_name
          request_str ))
    principal
;;

let run_stdio ~zone ?auth_token ~sw ~env state =
  let handle_request ~clock ~sw ~mcp_session_id state request_str =
    let authorization =
      stdio_admission
        ~zone
        ~auth_token
        ~now_ms:(int_of_float (Eio.Time.now clock *. 1000.0))
        request_str
    in
    let rejection ~code ~message =
      match Yojson.Safe.from_string request_str with
      | json when Mcp_transport_protocol.is_jsonrpc_v2 json
                  && Mcp_transport_protocol.has_unique_jsonrpc_fields json ->
        (match Mcp_transport_protocol.jsonrpc_request_of_yojson json with
         | Ok request when Mcp_transport_protocol.is_notification request -> Some `Null
         | Ok request ->
           let id = Mcp_transport_protocol.get_id request in
           if Mcp_transport_protocol.is_valid_request_id id then
             Some (Mcp_transport_protocol.make_error ~id
               (Mcp_error_code.to_wire_code code) message)
           else None
         | Error _ -> None)
      | _ | exception Yojson.Json_error _ -> None
    in
    match authorization with
    | Ok (principal, keeper_caller, named_request) ->
      handle_request ~clock ~sw ?mcp_session_id ~sender:principal ~keeper_caller
        ?auth_token state named_request
    | Error (code, message) ->
      (match rejection ~code ~message with
       | Some response -> response
       | None ->
         (* A message no rejection can answer: the dispatcher's admission
            answers it before any method runs, a parse error or an invalid
            request. Stdio runs the [Full] profile, which allows every
            method. *)
         (match
            Mcp_request_admission.admit
              ~method_allowed:(fun _ -> true)
              ~endpoint:(Mcp_server_eio_types.tool_profile_to_string Full)
              request_str
          with
          | Mcp_request_admission.Answer answer -> answer
          | Mcp_request_admission.Notification _ -> `Null
          | Mcp_request_admission.Request { id; _ } ->
            Mcp_transport_protocol.make_error ~id (Mcp_error_code.to_wire_code code) message))
  in
  Mcp_server_eio_protocol.run_stdio ~handle_request ~sw ~env state
;;
