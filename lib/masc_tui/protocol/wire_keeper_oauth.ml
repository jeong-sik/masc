open Result.Syntax
open Json_decode_fields
open Wire_common

let oauth_providers_path = "/api/v1/keepers/oauth/providers"

let oauth_attached_tools_path ~keeper =
  "/api/v1/keepers/oauth/attached-tools?keeper=" ^ percent_encode keeper

let oauth_attempt_status_path ~keeper ~provider ~attempt_id =
  Printf.sprintf
    "/api/v1/keepers/oauth/attempt-status?keeper=%s&provider=%s&attempt_id=%s"
    (percent_encode keeper) (percent_encode provider) (percent_encode attempt_id)

let oauth_login_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/oauth-login" (percent_encode keeper)

let oauth_identity_refresh_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/identity-refresh" (percent_encode keeper)

let oauth_identity_switch_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/identity-switch" (percent_encode keeper)

let oauth_disconnect_path = "/api/v1/keepers/oauth/disconnect"

let github_identity_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/github-identity" (percent_encode keeper)

let github_login_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/github-login" (percent_encode keeper)

let github_token_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/github-token" (percent_encode keeper)

type oauth_provider_row = {
  id : string;
  label : string;
  app_state_kind : string;
  problem : string option;
  callback_url : string option;
}

type oauth_providers_snapshot = {
  providers : oauth_provider_row list;
  callback_url : string option;
  callback_problem : string option;
}

(** One account of a service a Keeper holds a catalog for. *)
type oauth_attached_account =
  | Account_held of {
      account : string;
      tool_count : int;
      login_ended_at : float option;
      shared_by : int option;
    }
  | Account_unreadable of { account : string; problem : string }

(** A service's accounts, or why its account folders could not be listed: an
    unlisted service may hold accounts besides [default]. *)
type oauth_attached_accounts =
  | Accounts_listed of oauth_attached_account list
  | Accounts_unlisted of string

(** Where a service's switch stands for a Keeper. Off keeps the login and
    keeps the service's tools out of the Keeper's turns. *)
type oauth_switch =
  | Switch_on
  | Switch_off
  | Switch_unreadable of string
      (** The server could not read its switch file, and refuses a change
          until it can. *)
  | Switch_not_connected
      (** The Keeper holds no account of the service, so there is nothing to
          turn. *)
  | Switch_unreported
      (** The row says nothing of a switch: the service's declaration does
          not read. *)

type oauth_attached_provider = {
  provider : string;
  provider_label : string;
  attached : bool option;
      (** Whether the [default] account is attached; [tools] are its. [None]
          when the server could not read that, and [problem] says why. *)
  accounts : oauth_attached_accounts;
      (** Every account holding a catalog, [default] first. A row of a
          service that keeps one login lists none. *)
  app_state_kind : string;
  switch : oauth_switch;
  also_on : string list;
  discovered_at : float option;
  tools : string list;
  problem : string option;
}

type oauth_attached_tools_snapshot = {
  keeper : string;
  providers : oauth_attached_provider list;
}

type oauth_attempt_state =
  | Oauth_completed
  | Oauth_active
  | Oauth_settled_other
  | Oauth_other of string

let classify_oauth_attempt_kind kind =
  match String.lowercase_ascii (String.trim kind) with
  | "completed" | "complete" -> Oauth_completed
  | "awaiting_consent" | "callback_admitted" -> Oauth_active
  | "failed"
  | "canceled"
  | "cancelled"
  | "expired"
  | "error"
  | "denied"
  | "unavailable"
  | "superseded"
  | "credential_publication_incomplete" ->
      Oauth_settled_other
  | other -> Oauth_other other

type oauth_attempt_status = {
  kind : string;
  expires_in : float option;
  detail : string option;
}

type oauth_login_result =
  | Oauth_login_exchange of {
      provider : string;
      provider_label : string;
      authorize_url : Masc_tui_core.External_url.t;
      attempt_id : string;
      expires_in : float option;
    }
  | Oauth_login_direct of {
      provider : string;
      provider_label : string;
      tool_count : int;
      message : string;
    }

type github_auth_probe = {
  authenticated : bool;
  login : string option;
  scopes : string list;
  error : string option;
}

type github_identity_observation = {
  keeper : string;
  hostname : string;
  config_dir : string;
  projected_token_env_names : string list;
  stored : github_auth_probe;
  effective : github_auth_probe;
  effective_probe_scope : string;
  checked_at_unix : float;
}

let extract_app_state json =
  match optional_object_field json "app_state" with
  | Ok (Some a) ->
      let kind =
        match optional_nonblank_string a "kind" with
        | Ok (Some s) -> s
        | Ok None | Error _ -> "none"
      in
      let prob =
        match optional_nonblank_string a "problem" with Ok v -> v | Error _ -> None
      in
      (kind, prob)
  | Ok None | Error _ -> ("none", None)

let decode_oauth_provider_row json =
  let* id = required_nonblank_string json "id" in
  let label =
    match optional_nonblank_string json "label" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> id
  in
  let app_state_kind, app_problem = extract_app_state json in
  let top_problem =
    match optional_nonblank_string json "problem" with Ok v -> v | Error _ -> None
  in
  let problem =
    match top_problem with Some _ as p -> p | None -> app_problem
  in
  let callback_url =
    match optional_object_field json "callback" with
    | Ok (Some cb) -> (
        match optional_nonblank_string cb "url" with Ok v -> v | Error _ -> None)
    | Ok None | Error _ -> None
  in
  Ok { id; label; app_state_kind; problem; callback_url }

let decode_oauth_providers json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = optional_list_field body "providers" in
  let* providers = decode_list "providers" decode_oauth_provider_row items in
  let callback_url, callback_problem =
    match optional_object_field body "callback" with
    | Ok (Some cb) ->
        let u =
          match optional_nonblank_string cb "url" with Ok v -> v | Error _ -> None
        in
        let p =
          match optional_nonblank_string cb "problem" with
          | Ok v -> v
          | Error _ -> None
        in
        (u, p)
    | Ok None | Error _ -> (None, None)
  in
  Ok { providers; callback_url; callback_problem }

let default_account = "default"

let oauth_account_name = function
  | Account_held { account; _ } | Account_unreadable { account; _ } -> account

let accounts_apart = function
  | Accounts_unlisted _ -> []
  | Accounts_listed accounts ->
      let apart = function
        | Account_unreadable _ -> true
        | Account_held { account; _ } -> not (String.equal account default_account)
      in
      if List.exists apart accounts then accounts else []

let account_scoped ~provider ~account =
  if String.equal account default_account then provider else provider ^ " · " ^ account

(* How many Keepers use each shared login. *)
let decode_oauth_shared_login json =
  let* account = required_nonblank_string json "account" in
  let* problem = optional_nonblank_string json "problem" in
  match problem with
  | Some _ -> Ok (account, None)
  | None ->
      let* keepers = optional_string_list json "keepers" in
      Ok (account, Some (List.length keepers))

let decode_oauth_attached_account ~shared_logins json =
  let* account = required_nonblank_string json "account" in
  let* problem = optional_nonblank_string json "problem" in
  match problem with
  | Some problem -> Ok (Account_unreadable { account; problem })
  | None ->
      let* tool_count = required_nonnegative_int_field json "tool_count" in
      let* login_ended_at = optional_finite_float json "login_ended_at" in
      let* shared = optional_bool_field json "shared" in
      let shared_by =
        match shared with
        | Some true -> Option.join (List.assoc_opt account shared_logins)
        | Some false | None -> None
      in
      Ok (Account_held { account; tool_count; login_ended_at; shared_by })

let decode_oauth_switch ~attached json =
  let* problem = optional_nonblank_string json "switch_problem" in
  let* enabled = optional_bool_field json "enabled" in
  match problem, enabled with
  | Some problem, None -> Ok (Switch_unreadable problem)
  | None, Some true -> Ok Switch_on
  | None, Some false -> Ok Switch_off
  | None, None -> (
      match attached with
      | Some false -> Ok Switch_not_connected
      | Some true | None -> Ok Switch_unreported)
  | Some _, Some _ -> Error "a service says both enabled and switch_problem"

let decode_oauth_attached_provider json =
  let* provider = required_nonblank_string json "provider" in
  let provider_label =
    match optional_nonblank_string json "provider_label" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> provider
  in
  let* attached = optional_bool_field json "attached" in
  let app_state_kind, app_prob = extract_app_state json in
  let* switch = decode_oauth_switch ~attached json in
  let* also_on = optional_string_list json "also_on" in
  let* discovered_at = optional_finite_float json "discovered_at" in
  let* tools = optional_string_list json "tools" in
  let* accounts_problem = optional_nonblank_string json "accounts_problem" in
  let* accounts =
    match accounts_problem with
    | Some problem -> Ok (Accounts_unlisted problem)
    | None ->
        let* shared = optional_list_field json "shared_logins" in
        let* shared_logins = decode_list "shared_logins" decode_oauth_shared_login shared in
        let* items = optional_list_field json "accounts" in
        let* accounts =
          decode_list "accounts" (decode_oauth_attached_account ~shared_logins) items
        in
        Ok (Accounts_listed accounts)
  in
  let top_prob =
    match optional_nonblank_string json "problem" with Ok v -> v | Error _ -> None
  in
  let problem = match top_prob with Some _ as p -> p | None -> app_prob in
  Ok
    {
      provider;
      provider_label;
      attached;
      accounts;
      app_state_kind;
      switch;
      also_on;
      discovered_at;
      tools;
      problem;
    }

let decode_oauth_attached_tools json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* items = required_list_field body "providers" in
  let* providers = decode_list "providers" decode_oauth_attached_provider items in
  Ok { keeper; providers }

let identity_receipt ~keeper ~provider extra json =
  let* () = require_string_value json "keeper" keeper in
  let* () = require_string_value json "provider" provider in
  match json with
  | `Assoc fields ->
      object_members ~context:"Keeper identity"
        ~required:("keeper" :: "provider" :: extra) fields
  | _ -> Error "Expected a Keeper identity receipt"

let decode_identity_switch ~keeper ~provider ~enabled json =
  let* () = identity_receipt ~keeper ~provider [ "ok"; "enabled" ] json in
  let* () = require_write_ok json in
  let* actual = required_bool_field json "enabled" in
  if Bool.equal actual enabled then Ok ()
  else Error "The provider switch did not match the requested state"

let decode_identity_refresh ~keeper ~provider ~account json =
  let* () = identity_receipt ~keeper ~provider
    [ "account"; "provider_label"; "discovered_at"; "tools" ] json in
  let* () = require_string_value json "account" account in
  let* _ = required_nonblank_string json "provider_label" in
  let* _ = required_nonnegative_float json "discovered_at" in
  let* tools = required_string_list json "tools" in
  if List.for_all (fun tool -> not (String.equal (String.trim tool) "")) tools then Ok ()
  else Error "The refreshed catalog contains a blank tool name"

type login_after_detach =
  | Login_left_at_service
  | Shared_login_stays
  | No_login_of_masc

type detach_warning =
  | Disconnect_record_unconfirmed
  | Registration_reset_unconfirmed
  | Revocation_unconfirmed

type oauth_disconnected = {
  login : login_after_detach;
  warnings : detach_warning list;
}

let decode_oauth_disconnected ~keeper ~provider ~account body =
  let* () = match body with
    | `Assoc fields ->
        object_members ~context:"OAuth detachment"
          ~required:[ "keeper"; "provider"; "provider_label"; "account"; "at";
                      "login_kept_here"; "deleted"; "cleared_env" ]
          ~optional:[ "receipt_status"; "registration_reset"; "revocation" ] fields
    | _ -> Error "Expected a detachment receipt"
  in
  let* () = require_string_value body "keeper" keeper in
  let* () = require_string_value body "provider" provider in
  let* () = require_string_value body "account" account in
  let* _ = required_nonblank_string body "provider_label" in
  let* _ = required_nonnegative_float body "at" in
  let* kept_here = required_bool_field body "login_kept_here" in
  let* deleted = required_object_field body "deleted" in
  let* () = match deleted with
    | `Assoc fields ->
        object_members ~context:"deleted"
          ~required:[ "use_of_shared_login"; "refresh_token"; "tool_catalog" ] fields
    | _ -> Error "Expected local deletion details"
  in
  let* shared = required_bool_field deleted "use_of_shared_login" in
  let* _ = required_bool_field deleted "refresh_token" in
  let* _ = required_bool_field deleted "tool_catalog" in
  let* env = required_string_list body "cleared_env" in
  if List.is_empty env || List.exists (fun name -> String.equal (String.trim name) "") env then
    Error "Missing environment cleanup details"
  else
    let login =
      if shared then Shared_login_stays
      else if kept_here then Login_left_at_service
      else No_login_of_masc
    in
    let check key expected warning =
      if Yojson.Safe.equal (member key body) expected then [] else [ warning ]
    in
    let warnings =
      check "receipt_status" (`String "recorded") Disconnect_record_unconfirmed
      @ check "registration_reset" (`String "cleared") Registration_reset_unconfirmed
      @ check "revocation" (`Assoc [ "kind", `String "not_asked" ]) Revocation_unconfirmed
    in
    Ok { login; warnings }

let decode_oauth_attempt_status json =
  let* _, body = unwrap_v2_or_raw json in
  let* kind = required_nonblank_string body "kind" in
  let* expires_in = optional_finite_float body "expires_in" in
  let detail =
    match optional_nonblank_string body "error" with
    | Ok (Some s) -> Some s
    | Ok None | Error _ -> (
        match optional_nonblank_string body "detail" with
        | Ok v -> v
        | Error _ -> None)
  in
  Ok { kind; expires_in; detail }

let decode_oauth_login_result json =
  let* _, body = unwrap_v2_or_raw json in
  let* provider = required_nonblank_string body "provider" in
  let provider_label =
    match optional_nonblank_string body "provider_label" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> provider
  in
  match optional_nonblank_string body "authorize_url" with
  | Ok (Some address) ->
      let* authorize_url =
        Masc_tui_core.External_url.of_string address
        |> Option.to_result
             ~none:"field \"authorize_url\" must be an http(s) address"
      in
      let* attempt_id = required_nonblank_string body "attempt_id" in
      let* expires_in = optional_finite_float body "expires_in" in
      Ok
        (Oauth_login_exchange
           { provider; provider_label; authorize_url; attempt_id; expires_in })
  | Ok None | Error _ ->
      let tool_count = int_or_0_kc body "tool_count" in
      let message =
        match optional_string_field body "message" with
        | Ok (Some s) -> s
        | Ok None | Error _ -> "Connected"
      in
      Ok (Oauth_login_direct { provider; provider_label; tool_count; message })

let decode_github_auth_probe json =
  let authenticated =
    match optional_bool_field json "authenticated" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  let* login = optional_nonblank_string json "login" in
  let* scopes = optional_string_list json "scopes" in
  let* error = optional_nonblank_string json "error" in
  Ok { authenticated; login; scopes; error }

let decode_github_identity json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let hostname =
    match optional_nonblank_string body "hostname" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "github.com"
  in
  let config_dir =
    match optional_string_field body "config_dir" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let* projected_token_env_names =
    optional_string_list body "projected_token_env_names"
  in
  let* stored_obj = required_object_field body "stored" in
  let* stored = decode_github_auth_probe stored_obj in
  let* eff_obj = required_object_field body "effective" in
  let* effective = decode_github_auth_probe eff_obj in
  let effective_probe_scope =
    match optional_string_field body "effective_probe_scope" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let checked_at_unix = float_or_0_kc body "checked_at_unix" in
  Ok
    {
      keeper;
      hostname;
      config_dir;
      projected_token_env_names;
      stored;
      effective;
      effective_probe_scope;
      checked_at_unix;
    }

let account_fields account =
  if String.equal account default_account then [] else [ ("account", `String account) ]

let encode_oauth_provider_body ~provider ~account =
  `Assoc (("provider", `String provider) :: account_fields account)

let encode_oauth_switch_body ~provider ~enabled =
  `Assoc [ ("provider", `String provider); ("enabled", `Bool enabled) ]

let encode_oauth_disconnect_body ~keeper ~provider ~account =
  `Assoc
    ([ ("keeper", `String keeper); ("provider", `String provider) ]
    @ account_fields account)

let encode_github_token_body ~token ?hostname () =
  `Assoc
    (("token", `String token)
    ::
    (match hostname with
    | Some h when not (String.equal (String.trim h) "") ->
        [ ("hostname", `String (String.trim h)) ]
    | Some _ | None -> []))
