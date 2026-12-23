module Store = Server_provider_dispatch_store
module Account = Store.Account
module Digest = Store.Digest
module Json = Run_registry_core.Json
module Http = Http_server_eio

let ( let* ) = Result.bind
let prefix = "/api/v1/provider-dispatch/"

let id_field name fields = Result.bind (Json.string_field name fields) Store.id_of_string
let account_field fields = Result.bind (Json.string_field "account" fields) Account.of_string
let digest_field name fields =
  let* raw = Json.string_field name fields in
  match Digest.consistent_of_hex_opt raw with
  | Some value when String.equal raw (Digest.to_hex value) -> Ok value
  | Some _ | None -> Error "Invalid SHA-256"

type action =
  | Provision
  | Delegate of Store.id * Account.t * Authz_types.Service_id.t * bool
  | Claim of Store.id * Store.binding
  | Inspect of Store.id * Store.id
  | Outstanding of Store.id * Account.t
  | Settle of Store.id * Store.id * Store.settlement_key * Digest.t

let claim json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"claim"
      ~required:["authority_id"; "call_id"; "account"; "request_sha256"; "key_sha256"]
      json
  in
  let* authority = id_field "authority_id" fields in
  let* call_id = id_field "call_id" fields in
  let* account = account_field fields in
  let* request_sha256 = digest_field "request_sha256" fields in
  let* key_sha256 = digest_field "key_sha256" fields in
  Ok (Claim (authority, { call_id; account; request_sha256; key_sha256 }))

let settle json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"settlement"
      ~required:["authority_id"; "call_id"; "settlement_key"; "terminal_sha256"]
      json
  in
  let* authority = id_field "authority_id" fields in
  let* call_id = id_field "call_id" fields in
  let* key = Result.bind (Json.string_field "settlement_key" fields) Store.settlement_key_of_string in
  let* terminal = digest_field "terminal_sha256" fields in
  Ok (Settle (authority, call_id, key, terminal))

let delegate json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"delegation"
      ~required:["authority_id"; "account"; "service_id"; "permitted"]
      json
  in
  let* authority = id_field "authority_id" fields in
  let* account = account_field fields in
  let* raw = Json.string_field "service_id" fields in
  let* service = Authz_types.Service_id.of_string raw |> Result.map_error Authz_id.error_to_string in
  match List.assoc_opt "permitted" fields with
  | Some (`Bool allowed) -> Ok (Delegate (authority, account, service, allowed))
  | Some _ | None -> Error "Expected a permission decision"

let inspect_query request =
  let query = Uri.query (Uri.of_string request.Httpun.Request.target) in
  match List.sort compare query with
  | [ "authority_id", [authority]; "call_id", [call] ] ->
      let* authority = Store.id_of_string authority in
      let* call = Store.id_of_string call in
      Ok (Inspect (authority, call))
  | _ -> Error "Expected authority_id and call_id"

let outstanding_query request =
  match List.sort compare (Uri.query (Uri.of_string request.Httpun.Request.target)) with
  | [ "account", [name]; "authority_id", [id] ] ->
      let* authority = Store.id_of_string id in
      let* account = Account.of_string name in
      Ok (Outstanding (authority, account))
  | _ -> Error "Expected authority_id and account"

let receipt_json authority (r : Store.receipt) =
  let outcome = match r.state with
    | Store.Outstanding -> ["state", `String "outstanding"]
    | Confirmed digest -> ["state", `String "confirmed"; "terminal_sha256", `String (Digest.to_hex digest)] in
  `Assoc (["authority_id", `String (Store.id_to_string authority);
           "call_id", `String (Store.id_to_string r.call_id);
           "account", `String (Account.to_string r.account);
           "request_sha256", `String (Digest.to_hex r.request_sha256)] @ outcome)

let error_response = function
  | Store.Wrong_authority -> `Conflict, "wrong_authority"
  | Unknown_account -> `Not_found, "unknown_admission_account"
  | Not_delegated -> `Forbidden, "not_delegated"
  | Binding_conflict -> `Conflict, "different_call_binding"
  | Call_not_found -> `Not_found, "call_not_found"
  | Invalid_settlement_key -> `Forbidden, "invalid_settlement_key"
  | Conflicting_terminal -> `Conflict, "different_terminal_evidence"
  | Store_unavailable detail ->
      Log.Server.warn "Provider dispatch ledger unavailable: %s" detail;
      `Service_unavailable, "dispatch_ledger_unavailable"

let sender (context : Server_auth_context.caller_context) =
  let caller = context.caller in
  match caller.principal, caller.binding with
  | Authz_types.Principal.Human id, Auth_gate.Session _
    when Server_auth_context.is_local_operator_session ~state:context.state caller ->
      Some (Store.Operator id, Masc_domain.CanAdmin)
  | Service id, Service_credential _ -> Some (Store.Service id, Masc_domain.CanReadState)
  | (Human _ | Service _), (Session _ | Pat _ | Service_credential _ | Player_credential _) -> None

let known_service (context : Server_auth_context.caller_context) service =
  Authz_service_credential_state.bindings context.state.service_credentials
  |> List.exists (fun (_, (cred : Authz_service_credential_state.credential)) ->
    cred.status = Open && Authz_types.Service_id.equal cred.service_id service)

let run ~root ~context ~sender action =
  (* SQLite can wait on a writer in another process. Keep that wait off the
     executor domain. Check cancellation after BEGIN IMMEDIATE before a new
     claim uses the published allowance. *)
  let result = Eio_guard.run_in_systhread_with_cancel_check ~label:__FUNCTION__ (fun ~check ->
    let capacity account = check (); Runtime.host_admission_capacity account in
    check ();
    match action with
    | Provision ->
        (match sender with
         | Store.Service _ -> Error Store.Not_delegated
         | Operator _ ->
             Store.provision ~root |> Result.map (fun id ->
               `OK, `Assoc ["authority_id", `String (Store.id_to_string id)]))
    | Delegate (authority, account, service, permitted) ->
        (match sender with
         | Store.Service _ -> Error Store.Not_delegated
         | Operator _ when permitted && not (known_service context service) -> Error Store.Not_delegated
         | Operator _ ->
             Store.set_delegation ~root ~authority ~capacity ~account ~service ~permitted
             |> Result.map (fun () -> `OK, `Assoc ["permitted", `Bool permitted]))
    | Claim (authority, binding) ->
        Store.claim ~root ~authority ~sender ~capacity binding |> Result.map (function
          | Store.Send_once receipt ->
              `Created, `Assoc ["disposition", `String "send_once"; "receipt", receipt_json authority receipt]
          | Existing receipt ->
              `OK, `Assoc ["disposition", `String "existing"; "receipt", receipt_json authority receipt]
          | At_capacity -> `Too_many_requests, `Assoc ["error", `String "at_capacity"])
    | Inspect (authority, call_id) ->
        Store.inspect ~root ~authority ~sender ~call_id
        |> Result.map (fun receipt -> `OK, receipt_json authority receipt)
    | Outstanding (authority, account) ->
        (match sender with
         | Store.Service _ -> Error Store.Not_delegated
         | Operator _ ->
             let* rows = Store.outstanding ~root ~authority ~account in
             let held (row : Store.held) = `Assoc [
               "call_id", `String (Store.id_to_string row.id); "owner", `String row.owner;
               "request_sha256", `String (Digest.to_hex row.input)] in
             Ok (`OK, `Assoc ["authority_id", `String (Store.id_to_string authority);
                             "account", `String (Account.to_string account);
                             "outstanding", `List (List.map held rows)]))
    | Settle (authority, call_id, key, terminal) ->
        Store.settle ~root ~authority ~sender ~call_id ~key ~terminal
        |> Result.map (fun receipt -> `OK, receipt_json authority receipt))
  in
  match result with
  | Ok response -> response
  | Error error -> let status, code = error_response error in status, `Assoc ["error", `String code]

let respond reqd status json =
  Http.Response.bytes ~status ~content_type:Http.Response.json_content_type
    ~headers:["cache-control", "no-store"] (Yojson.Safe.to_string json) reqd

let handle state reqd decoded =
  match decoded, Server_auth_context.current () with
  | Error _, _ -> respond reqd `Bad_request (`Assoc ["error", `String "invalid_dispatch_request"])
  | Ok action, Some context ->
      (match sender context with
       | Some (sender, permission) ->
           let root = Workspace.masc_dir (Mcp_server.workspace_config state) in
           let status, json = Executor_pool_ref.submit_or_inline ~name:__FUNCTION__ (fun () ->
             if Server_auth_context.multi_account_binding_active ~permission context.caller.binding
             then run ~root ~context ~sender action
             else `Forbidden, `Assoc ["error", `String "inactive_dispatch_principal"]) in
           respond reqd status json
       | None -> respond reqd `Forbidden (`Assoc ["error", `String "dispatch_principal_required"]))
  | Ok _, None -> respond reqd `Forbidden (`Assoc ["error", `String "dispatch_principal_required"])

let post decode state _actor _req reqd =
  Http.Request.read_body_async reqd (fun body ->
    let decoded =
      try decode (Yojson.Safe.from_string body)
      with Yojson.Json_error _ -> Error "Invalid JSON" in
    handle state reqd decoded)

let add_routes router =
  let admin = Server_route.Token_permission Masc_domain.CanAdmin in
  let member = Server_route.Token_permission Masc_domain.CanReadState in
  router
  |> Server_route.post admin (prefix ^ "authority")
       (post (fun json ->
          Json_decode_fields.object_fields ~context:"authority" ~required:[] json
          |> Result.map (fun _ -> Provision)))
  |> Server_route.post admin (prefix ^ "delegations") (post delegate)
  |> Server_route.post member (prefix ^ "claims") (post claim)
  |> Server_route.get member (prefix ^ "receipt")
       (fun state _actor req reqd -> handle state reqd (inspect_query req))
  |> Server_route.get admin (prefix ^ "outstanding")
       (fun state _actor req reqd -> handle state reqd (outstanding_query req))
  |> Server_route.post member (prefix ^ "settlements") (post settle)
