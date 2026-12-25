module Provider = Keeper_oauth_provider
module Declarations = Keeper_oauth_declarations
module Tools = Keeper_identity_tools
module Pending = Keeper_oauth_pending

type target = {
  keeper : string;
  provider : Provider.t;
  account : Keeper_oauth_account.t;
}

let keeper t = t.keeper

let parse body =
  match Yojson.Safe.from_string body with
  | `Assoc fields ->
      (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
       | ["account", `String name; "keeper", `String keeper; "provider", `String id]
         when Keeper_config.validate_name keeper ->
          (match Declarations.find id, Keeper_oauth_account.of_string name with
           | Some (Declared provider), Ok account ->
               if Result.is_ok (Provider.accepts_account provider account)
               then Some {keeper; provider; account}
               else None
           | (None | Some (Unreadable _)), _
           | Some (Declared _), Error _ -> None)
       | _ -> None)
  | _ -> None
  | exception Yojson.Json_error _ -> None

let rec protocol_error = function
  | Mcp_client.Unauthorized _ | Http {status=401; _} -> "unauthorized"
  | Http {status=403; _} -> "forbidden"
  | Http {status=429; _} -> "rate_limited"
  | Http _ | Transport _ | Unsent _ | Unsendable _ -> "unavailable"
  | Rpc _ -> "refused"
  | Input_required _ -> "input_required"
  | Malformed _ | Tool_schema_changed | Tool_not_in_catalog -> "invalid_response"
  | Before_tool_call error -> protocol_error error

let summary = function
  | Error `Timeout -> "timeout", []
  | Ok (Error problem) ->
      let code = match problem with
        | Tools.Check_changed -> "changed"
        | Check_disabled -> "disabled"
        | Check_unattached -> "not_attached"
        | Check_storage -> "unreadable"
        | Check_credential -> "credential_unavailable"
        | Check_expired -> "expired"
        | Check_protocol error -> protocol_error error in
      code, []
  | Ok (Ok (result : Tools.catalog_check)) ->
      "listed", ["protocol", `String result.protocol; "stored", `Int result.stored;
                 "live", `Int result.live; "added", `Int result.added; "removed", `Int result.removed]

let check ~clock ~(config : Workspace.config) ~(caller : Auth_gate.authenticated) {keeper; provider; account} =
  let subject () =
    if Server_auth_context.multi_account_binding_active ~permission:Masc_domain.CanAdmin caller.binding
    then Keeper_connection_subject.authorized_subject ~caller:(Keeper_access.Caller caller) ~keeper
    else None in
  match subject () with
  | None -> None
  | Some owner ->
      let provider_id = provider.id in
      let authority = Tools.provider_authority_sha256 provider in
      let admitted () =
        subject () = Some owner &&
        match Declarations.find provider_id with
        | Some (Declared current) ->
          Agent_core_sha256.equal authority (Tools.provider_authority_sha256 current)
        | Some (Unreadable _) | None -> false in
      let attachment = Pending.capture_attachment (Pending.for_base_path config.base_path)
        ~keeper ~provider_id ~account in
      let transports = Tools.http_transports ~clock in
      let attempt = Eio.Time.with_timeout clock Masc_http_client.default_request_timeout_sec (fun () ->
        Ok (Tools.check_catalog ~attachment ~transports ~config ~provider ~admitted ~now:(fun () -> Eio.Time.now clock) ())) in
      if not (admitted ()) then None
      else
        let status, fields = summary attempt in
        (* NDT-OK: observation time only. *)
        let at = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ()) in
        Some (`Assoc (["schema", `String "masc.mcp_catalog_check.v1";
                      "keeper", `String keeper; "provider", `String provider_id;
                      "account", `String (Keeper_oauth_account.to_string account);
                      "checked_at", `String at; "status", `String status] @ fields))
