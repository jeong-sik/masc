(** See keeper_oauth_session.mli. This is the operation; storing what comes
    out of it belongs to the caller. *)

module Provider = Keeper_oauth_provider
module Discovery = Keeper_oauth_discovery
module Registration = Keeper_oauth_registration
module Flow = Keeper_oauth_flow
module Pending = Keeper_oauth_pending
module Store = Keeper_oauth_client_store

type start_error =
  | Missing_app
  | Missing_app_secret
  | Discovery_failed of Discovery.error
  | Registration_failed of Registration.error
  | No_pkce_s256 of string
  | No_registration of { issuer : string; unusable : string option }
  | Superseded_by_newer_start

let guidance_of_refusal_reason = function
  | Registration.Client_not_admitted ->
    "This service restricts dynamic client registration to pre-approved or allowlisted clients. Confirm that this client name is admitted by the provider (or configure keeper_oauth.registration_name in runtime.toml / [oauth].client_name in the provider declaration), or save an approved OAuth app in Keeper Identity ('앱 설정') or POST /api/v1/keepers/oauth/client."
  | Registration.Registration_unsupported ->
    "This service does not support RFC 7591 dynamic client registration at the advertised endpoint. Create an OAuth app in the provider's developer console and save it in Keeper Identity ('앱 설정') or POST /api/v1/keepers/oauth/client."
  | Registration.Registration_auth_required ->
    "The registration endpoint requires provider authentication (an initial access token) that open dynamic registration does not supply. Save a pre-registered OAuth app in Keeper Identity ('앱 설정') or POST /api/v1/keepers/oauth/client."
  | Registration.Redirect_uri_rejected ->
    "The authorization server rejected this callback URL. Check transport.http_base_url and keeper_oauth.callback_path in runtime.toml (and whether this provider requires HTTPS or loopback), or save a pre-registered app with this callback in Keeper Identity ('앱 설정') or POST /api/v1/keepers/oauth/client."
  | Registration.Metadata_rejected ->
    "The authorization server rejected the registration metadata (client_name, scope, token_endpoint_auth_method, or redirect_uris). Check the provider declaration and keeper_oauth.registration_name in runtime.toml, or save a pre-registered app in Keeper Identity ('앱 설정') or POST /api/v1/keepers/oauth/client."
  | Registration.Rate_limited ->
    "The registration endpoint rate-limited this request. Wait briefly and retry, or save a pre-registered app in Keeper Identity ('앱 설정') or POST /api/v1/keepers/oauth/client."
  | Registration.Server_unavailable ->
    "The provider's registration endpoint returned a server error. Retry shortly; if it persists, save a pre-registered app in Keeper Identity ('앱 설정') or POST /api/v1/keepers/oauth/client."
  | Registration.Other_refusal ->
    "Check the registration name and callback in Keeper Identity, or save a pre-registered app using '앱 설정' or POST /api/v1/keepers/oauth/client."

let format_registration_failure = function
  | Registration.Transport _ as err ->
    ( Registration.error_to_string err
    , "Check network connectivity, DNS/TLS or proxy settings and retry. If dynamic registration stays unreachable, save a pre-registered app in Keeper Identity ('앱 설정') or POST /api/v1/keepers/oauth/client." )
  | Registration.Malformed _ as err ->
    ( Registration.error_to_string err
    , "The registration endpoint answered without the expected client credentials (check [oauth] token_endpoint_auth_method in the provider declaration). You can also save a pre-registered app in Keeper Identity ('앱 설정') or POST /api/v1/keepers/oauth/client." )
  | Registration.Refused { status; body } as err ->
    let reason, _ = Registration.classify_refusal ~status ~body in
    ( Registration.error_to_string err
    , guidance_of_refusal_reason reason )

let quote_utf8 value = Yojson.Safe.to_string (`String value)

let registration_context ?provider_label ?client_name ?redirect_uri () =
  let subject =
    match String_util.option_trim provider_label with
    | Some label -> " for " ^ label
    | None -> ""
  in
  let pairs =
    List.filter_map Fun.id
      [ Option.map (fun name -> "client_name=" ^ quote_utf8 name) (String_util.option_trim client_name)
      ; Option.map (fun uri -> "redirect_uri=" ^ quote_utf8 uri) (String_util.option_trim redirect_uri)
      ]
  in
  let details =
    match pairs with
    | [] -> ""
    | items -> " (" ^ String.concat ", " items ^ ")"
  in
  subject ^ details

let format_start_error ?provider_label ?client_name ?redirect_uri = function
  | Missing_app ->
    "This provider requires a pre-registered app. Save it under Keeper Identity (앱 설정) before connecting."
  | Missing_app_secret ->
    "This service requires a Client Secret. Set it under Keeper Identity (앱 설정) before connecting."
  | Discovery_failed err ->
    Printf.sprintf "could not find out where authorization lives: %s"
      (Discovery.error_to_string err)
  | Registration_failed err ->
    let cause, guidance = format_registration_failure err in
    Printf.sprintf
      "could not register a client%s: %s. %s"
      (registration_context ?provider_label ?client_name ?redirect_uri ())
      cause
      guidance
  | No_pkce_s256 issuer ->
    Printf.sprintf
      "%s publishes no S256 challenge method; without PKCE the code is bearer \
       material in a redirect and this client holds no secret to fall back on"
      issuer
  | No_registration { issuer; unusable } ->
    let missing =
      match unusable with
      | None -> issuer ^ " offers no registration endpoint"
      | Some requirement -> requirement
    in
    Printf.sprintf
      "no usable client is configured and %s. For CIMD, check the public HTTPS base URL and callback. Otherwise save your app in Keeper Identity ('앱 설정') or POST /api/v1/keepers/oauth/client"
      missing
  | Superseded_by_newer_start ->
    "a newer login for this Keeper and service started while this one was \
     still being prepared; finish that one instead"

let start_error_to_string err = format_start_error err

let validate_app ~(provider : Provider.t) app =
  match provider.oauth.app_requirement, app with
  | (Provider.App_id | App_id_and_secret), None -> Error Missing_app
  | App_id_and_secret, Some (app : Store.App.t) ->
    (match String_util.option_trim app.client_secret with
     | None -> Error Missing_app_secret
     | Some _ -> Ok ())
  | App_id, Some _ | Optional_app, _ -> Ok ()

type started = {
  authorize_url : string;
  state : string;
  attempt_id : string;
  client : Store.login_client;
}

open Result.Syntax

let start
      ?metadata_client_id
      ~discover
      ~register
      ~(provider : Provider.t)
      ~app
      ~client_name
      ~redirect_uri
      ~keeper
      ?(others = [])
      ~account
      ~pending
      ~now
      ~ttl_sec
      ()
  =
  (* The provider declaration decides what an operator must supply.
     A failed local setup must not displace a pending consent. *)
  let* () = validate_app ~provider (Option.map (fun filed -> filed.Store.app) app) in
  (* Admitted before any network call, so a restart's order is the order the
     operator asked in rather than the order discovery happened to answer. *)
  let admission =
    Pending.admit pending ~keeper ~provider_id:provider.Provider.id ~account in
  let* discovered =
    Result.map_error
      (fun err -> Discovery_failed err)
      (discover ~mcp_url:provider.Provider.mcp_url)
  in
  (* Refused, not downgraded. A public client that cannot prove the
     redemption has nothing else to prove it with. *)
  if not discovered.Discovery.supports_pkce_s256
  then Error (No_pkce_s256 discovered.Discovery.issuer)
  else
    let* client =
      match app, metadata_client_id with
      | Some filed, _ -> Ok (Store.Operator_app filed)
      | None, Some client_id when discovered.Discovery.supports_public_cimd ->
        Ok (Store.Metadata_document { client_id })
      (* Dynamic registration binds the new client to this login's callback. *)
      | None, (None | Some _) ->
        let no_registration unusable =
          Error (No_registration { issuer = discovered.Discovery.issuer; unusable })
        in
        (match discovered.Discovery.registration_url with
         | Discovery.Not_offered -> no_registration None
         | Discovery.Unusable requirement -> no_registration (Some requirement)
         | Discovery.Offered registration_url ->
           Result.map
             (fun (r : Registration.registered) ->
               Store.Registered
                 { Store.Registered.client_id = r.Registration.client_id
                 ; client_secret = r.Registration.client_secret
                 ; secret_expires_at = r.Registration.secret_expires_at
                 })
             (Result.map_error
                (fun err -> Registration_failed err)
                (register ~registration_url ~client_name ~redirect_uri)))
    in
    let scopes =
      match client with
      | Store.Operator_app filed -> filed.Store.app.Store.App.scopes
      | Store.Metadata_document _ | Store.Registered _ -> provider.Provider.oauth.scopes
    in
    let flow_pending =
      Flow.begin_authorization ~provider ~discovered
        ~client_id:(Store.login_client_id client) ~scopes ~redirect_uri ~keeper ~account
    in
    let* attempt_id =
      Result.map_error
        (fun Pending.Newer_start_admitted -> Superseded_by_newer_start)
        (Pending.remember pending admission ~now:(now ()) ~ttl_sec
           { Pending.pending = flow_pending
           ; discovered
           ; client
           ; token_auth_method = provider.Provider.oauth.token_endpoint_auth_method
           ; allow_missing_callback_iss = provider.Provider.oauth.allow_missing_callback_iss
           ; others
           })
    in
    Ok
      { authorize_url = flow_pending.Flow.authorize_url
      ; attempt_id
      ; state = flow_pending.Flow.state
      ; client
      }

type finish_error =
  | Unknown_state
  | Exchange_failed of Flow.exchange_error
  | Cimd_rejected of
      { provider_id : string
      ; client_id : string
      ; error : Flow.exchange_error
      }

let finish_error_to_string = function
  | Unknown_state ->
    "no login is waiting on this state; it may have been finished already, or \
     taken longer than the window, or started before a restart"
  | Exchange_failed err ->
    Printf.sprintf "the exchange did not complete: %s"
      (Flow.exchange_error_to_string err)
  | Cimd_rejected { client_id; error; _ } ->
    Printf.sprintf
      "the provider rejected MASC's public client metadata document (%s): %s. \
       Start the login again to automatically fall back to dynamic client registration."
      client_id
      (Flow.exchange_error_to_string error)

type expiry =
  | Never
  | Renewable of { expires_at : float option; refresh_token : string }
  | Expiring_without_renewal of float

(* Only the shape that ends in a lost provider gets a warning. Saying
   something about every one of them trains an operator to skip the line
   that mattered. *)
let expiry_warning = function
  | Never | Renewable _ -> None
  | Expiring_without_renewal expires_at ->
    Some
      (Printf.sprintf
         "This credential expires (%s) and the provider returned no refresh \
          token, so it cannot be renewed. The Keeper will stop reaching this \
          provider at that point and you will have to attach it again."
         (let t = Unix.gmtime expires_at in
          Printf.sprintf "%04d-%02d-%02d %02d:%02d UTC" (t.Unix.tm_year + 1900)
            (t.Unix.tm_mon + 1) t.Unix.tm_mday t.Unix.tm_hour t.Unix.tm_min))

type finished = {
  keeper : string;
  provider_id : string;
  account : Keeper_oauth_account.t;
  issuer : string;
  access_token : string;
  expiry : expiry;
  client : Store.login_client;
  others : string list;
}

let renewal_parts = function
  | Never -> None, None
  | Renewable { expires_at; refresh_token } -> Some refresh_token, expires_at
  | Expiring_without_renewal expires_at -> None, Some expires_at

let finish ~post ?iss ~pending ~state ~code ~now () =
  match Pending.take pending ~now ~state with
  | None -> Error Unknown_state
  | Some in_flight ->
    let flow_pending = in_flight.Pending.pending in
    let map_exchange_error err =
      ignore (Pending.finish pending ~state (Error ()));
      match in_flight.Pending.client with
      | Store.Metadata_document { client_id }
        when Flow.is_invalid_client err
             && Discovery.takes_registrations in_flight.Pending.discovered ->
        Cimd_rejected { provider_id = flow_pending.Flow.provider_id; client_id; error = err }
      | Store.Metadata_document _ | Store.Operator_app _ | Store.Registered _ ->
        Exchange_failed err
    in
    let* tokens =
      Result.map_error map_exchange_error
        (match Flow.complete ~post ~discovered:in_flight.Pending.discovered
           ~client_id:(Store.login_client_id in_flight.Pending.client)
           ?client_secret:(Store.login_client_secret in_flight.Pending.client)
           ~auth_method:in_flight.Pending.token_auth_method
           ?iss
           ~allow_missing_iss:in_flight.Pending.allow_missing_callback_iss
           ~pending:flow_pending
           ~code ~state ~now () with
         | result -> result
         | exception exn ->
             let backtrace = Printexc.get_raw_backtrace () in
             ignore (Pending.finish pending ~state (Error ()));
             Printexc.raise_with_backtrace exn backtrace)
    in
    (* The four pairings the answer can carry, read into the three that mean
       something different to whoever stores them. A token with no expiry
       and no refresh token is not a failed login: it is a credential that
       lasts until the provider revokes it. *)
    let expiry =
      match tokens.Flow.refresh_token, tokens.Flow.expires_at with
      | Some refresh_token, expires_at -> Renewable { expires_at; refresh_token }
      | None, None -> Never
      | None, Some expires_at -> Expiring_without_renewal expires_at
    in
    Ok
      { keeper = flow_pending.Flow.keeper
      ; provider_id = flow_pending.Flow.provider_id
      ; account = flow_pending.Flow.account
      ; issuer = in_flight.Pending.discovered.Discovery.issuer
      ; access_token = tokens.Flow.access_token
      ; expiry
      ; client = in_flight.Pending.client
      ; others = in_flight.Pending.others
      }
