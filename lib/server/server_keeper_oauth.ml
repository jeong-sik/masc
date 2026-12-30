(** See server_keeper_oauth.mli. *)

module Provider = Keeper_oauth_provider
module Session = Keeper_oauth_session
module Store = Keeper_oauth_client_store
module Declarations = Keeper_oauth_declarations
module Attach_answer = Keeper_identity_attach_answer
module Settings = Env_config_runtime.Keeper_oauth

open Result.Syntax

(* Attach-time hops -- discovery, client registration, the code exchange --
   are short JSON round trips bounded by [keeper_oauth.request_timeout_sec]
   and identified by [keeper_oauth.user_agent_product] from runtime.toml.
   Read through thunks so workspace boot overrides apply. *)
let rest_timeout_sec () = Settings.request_timeout_sec.read ()
let oauth_user_agent () = Settings.user_agent_product.read () ^ "/" ^ Build_version.current

let register_with ~clock ~registration_post ~oauth ~registration_url ~client_name ~redirect_uri =
  let module Registration = Keeper_oauth_registration in
  let post =
    match registration_post with
    | Some post -> post
    | None ->
      Keeper_oauth_post.over_http
        ~user_agent:(oauth_user_agent ())
        ~clock
        ~timeout_sec:(rest_timeout_sec ())
        ()
  in
  let application_type =
    if Uri.of_string redirect_uri |> Uri.host |> Host_address.is_loopback_host_opt
    then Registration.Native
    else Registration.Web
  in
  Registration.register ~post ~oauth ~application_type ~registration_url ~client_name ~redirect_uri ()

(* Callbacks, tool discovery and renewal share the process-local owner. *)
let pending_for_base_path = Keeper_oauth_pending.for_base_path

(* One path for every provider. Which login a callback belongs to is the
   state it echoes, not the URL it arrives at, and a state is unguessable and
   redeemable once. *)
let callback_path = Settings.callback_path.read
let client_metadata_path = Settings.cimd_path.read

(* RFC 8252 7.3: a provider that accepts only native-app redirects takes
   http://127.0.0.1:<port>/... or http://[::1]:<port>/... and refuses a
   public host. Those two literals are the whole of what 7.3 names, so a
   server has to have bound one of them, or every interface, for the browser
   that consents to land on it. Bound anywhere else -- 127.0.0.2 included,
   which a provider reads as plain http -- saying so beats a callback that
   lands nowhere.

   A wildcard bind is read as reachable on 127.0.0.1. That holds when the
   operator's browser runs on this machine, which is the case the Identity
   tab and the manual tell the operator they need. *)
let loopback_origin () =
  let host = Env_config_runtime.Transport.host () in
  let port = Env_config_core.masc_http_port () in
  let literal =
    match Ipaddr.of_string host with
    | Ok (Ipaddr.V4 address) when Ipaddr.V4.(compare address any) = 0
                                  || Ipaddr.V4.(compare address localhost) = 0 ->
      Some (Ipaddr.V4.to_string Ipaddr.V4.localhost)
    | Ok (Ipaddr.V6 address) when Ipaddr.V6.(compare address unspecified) = 0 ->
      Some (Ipaddr.V4.to_string Ipaddr.V4.localhost)
    | Ok (Ipaddr.V6 address) when Ipaddr.V6.(compare address localhost) = 0 ->
      Some ("[" ^ Ipaddr.V6.to_string Ipaddr.V6.localhost ^ "]")
    | Ok (Ipaddr.V4 _ | Ipaddr.V6 _) | Error _ -> None
  in
  match literal with
  | Some literal -> Ok (Printf.sprintf "http://%s:%s" literal port)
  | None ->
    Error
      (Printf.sprintf
         "this provider accepts only an RFC 8252 loopback callback \
          (127.0.0.1 or [::1]), and this server listens on %s"
         host)
;;

let origin_of_authority (authority : Server_request_authority.authority) =
  Printf.sprintf
    "%s://%s"
    (Server_request_authority.scheme_to_string
       (Server_request_authority.scheme authority))
    (Server_request_authority.rendered authority)
;;

let configured_https_base_url () =
  match Env_config_core.masc_http_base_url_opt () with
  | Some { Public_base_url.text; origin = { Http_origin.scheme = Http_origin.Https; _ } } ->
    Some text
  | Some { Public_base_url.origin = { Http_origin.scheme = Http_origin.Http; _ }; _ } | None ->
    None
;;

let https_redirect_uri ?request_authority () =
  let authority_https_origin () =
    match request_authority with
    | Some authority ->
      (match Server_request_authority.scheme authority with
       | Server_request_authority.Https ->
         Some
           ( Server_request_authority.trust_class authority
           , origin_of_authority authority ^ callback_path () )
       | Server_request_authority.Http -> None)
    | None -> None
  in
  match authority_https_origin () with
  | Some (Server_request_authority.Explicit_trusted_host, url) -> Ok url
  | Some (Server_request_authority.Configured_bind, local_https_url) ->
    (match configured_https_base_url () with
     | Some base_url -> Ok (base_url ^ callback_path ())
     | None -> Ok local_https_url)
  | Some (Server_request_authority.Webhook_tunnel_host, _)
  | None ->
    (match configured_https_base_url () with
     | Some base_url -> Ok (base_url ^ callback_path ())
     | None ->
       Error
         "this provider requires an https:// callback; set transport.http_base_url in runtime.toml to an https:// URL that reaches this server")
;;

let server_origin ?request_authority () =
  match request_authority with
  | Some authority
    when Server_request_authority.trust_class authority
         <> Server_request_authority.Webhook_tunnel_host ->
    origin_of_authority authority
  | Some _ | None -> Env_config_runtime.Transport.local_base_url ()
;;

(* The provider fetches this without a session. Keep the URL and every
   advertised callback independent of request headers and login state. *)
type client_metadata = { client_id : string; redirect_uris : string list }

let client_metadata () =
  if not (Settings.cimd_enabled.read ()) then None
  else
    match Env_config_core.masc_http_base_url_opt () with
    | Some
        { Public_base_url.text = base_url
        ; origin = ({ Http_origin.scheme = Http_origin.Https; authority } as origin)
        }
      when Server_request_authority.is_public_dns_host authority.host ->
      let public = Server_request_authority.serialized_origin_to_string origin in
      let callback_path = callback_path () in
      let local =
        if not (Settings.cimd_loopback.read ()) then []
        else match loopback_origin () with
        | Error _ -> []
        | Ok origin ->
          [ origin ^ callback_path
          ; "http://localhost:" ^ Env_config_core.masc_http_port () ^ callback_path
          ]
      in
      (* The configured spelling can include an explicit default port. Keep
         it alongside the canonical browser origin for exact URI matching. *)
      let origins = if String.equal public base_url then [ public ] else [ public; base_url ] in
      Some
        { client_id = public ^ client_metadata_path ()
        ; redirect_uris = List.map (fun origin -> origin ^ callback_path) origins @ local
        }
    | Some { Public_base_url.origin = { Http_origin.scheme = Http_origin.Http | Http_origin.Https; _ }; _ }
    | None -> None
;;

let client_metadata_json () =
  Option.map
    (fun { client_id; redirect_uris } ->
      let common =
        Keeper_oauth_registration.client_metadata
          ~client_name:(Settings.cimd_name.read ()) ~redirect_uris
      in
      `Assoc
        ([ "client_id", `String client_id
         ; "token_endpoint_auth_methods_supported", `List [ `String "none" ]
         ; "token_endpoint_auth_method", `String "none"
         ] @ common))
    (client_metadata ())
;;

let metadata_client_id ~redirect_uri =
  match client_metadata () with
  | Some { client_id; redirect_uris } when List.mem redirect_uri redirect_uris -> Some client_id
  | Some _ | None -> None
;;

let redirect_uri ?request_authority () =
  server_origin ?request_authority () ^ callback_path ()
;;

let local_http_callback ?request_authority () =
  let allowed_origin origin =
    match Server_request_authority.parse_serialized_origin origin with
    | Ok { Http_origin.scheme = Http_origin.Http
         ; authority = { host = ("127.0.0.1" | "localhost"); _ } } ->
      Some (origin ^ callback_path ())
    | Ok { Http_origin.scheme = (Http_origin.Http | Http_origin.Https); _ }
    | Error `Malformed -> None
  in
  match request_authority with
  | Some authority
    when Server_request_authority.trust_class authority = Server_request_authority.Webhook_tunnel_host ->
    None
  | Some _ | None ->
    allowed_origin (server_origin ?request_authority ())
;;

(* Resolve the selected kind and the URL together. The address in setup must
   be exactly the one used at login, including when an existing public HTTPS
   deployment is opened from a local browser. *)
let callback_override ?request_authority (provider : Provider.t) =
  match provider.Provider.callback with
  | Provider.Server_callback -> None
  | Provider.Loopback_callback ->
    Some ("loopback", Result.map (fun origin -> origin ^ callback_path ()) (loopback_origin ()))
  | Provider.Https_callback -> Some ("https", https_redirect_uri ?request_authority ())
  | Provider.Https_or_loopback_callback ->
    (match https_redirect_uri ?request_authority () with
     | Ok url -> Some ("https", Ok url)
     | Error _ ->
       match local_http_callback ?request_authority () with
       | Some url -> Some ("loopback", Ok url)
       | None ->
         Some ("https", Error "Use an HTTPS base URL or open MASC locally at http://127.0.0.1 or http://localhost."))
;;

let redirect_uri_for ?request_authority provider =
  match callback_override ?request_authority provider with
  | None -> Ok (redirect_uri ?request_authority ())
  | Some (_, result) -> result
;;

(* The callback a login started now would name, for a screen to show. An
   operator who makes their own app has to register exactly this URL, and an
   operator who moved the server wants to see what it answers at. *)
let callback_json ?request_authority () =
  `Assoc [ "url", `String (redirect_uri ?request_authority ()) ]
;;

(* A row reports the resolved transport. The client does not need to
   interpret the provider's callback policy. *)
let row_callback_fields ?request_authority (provider : Provider.t) =
  match callback_override ?request_authority provider with
  | None -> []
  | Some (kind, result) ->
    [ ( "callback"
      , `Assoc
          (("kind", `String kind)
           :: (match result with
               | Ok url -> [ "url", `String url ]
               | Error problem -> [ "problem", `String problem ])) )
    ]
;;

let provider_of_id provider_id =
  match Declarations.find provider_id with
  | None -> Error (Printf.sprintf "no identity provider is declared as %S" provider_id)
  | Some (Declarations.Declared provider) -> Ok provider
  | Some (Declarations.Unreadable { problem; _ }) ->
    Error (Printf.sprintf "the %S declaration cannot be read: %s" provider_id problem)
;;

let identity_dir = Keeper_identity_tools.identity_dir

(* A login reaches the accounts of whoever made it, so a Keeper gets one only
   from somebody who may change that Keeper, and only a Keeper that is there. *)
let may_use ~(config : Workspace.config) keeper =
  let* () = Server_settings_secrets.operators ~config keeper in
  let* meta = Keeper_meta_store.read_meta config keeper in
  match meta with
  | Some (_ : Keeper_meta_contract.keeper_meta) -> Ok ()
  | None -> Error "there is no keeper of this name"
;;

(* A request that names no account means the first one: the account every
   login was before a Keeper could hold several. A name that is there and
   malformed is refused, not read as the first account. *)
let account_named = function
  | None -> Ok Keeper_oauth_account.default
  | Some name -> Keeper_oauth_account.of_string name
;;

let account_in_body (args : Yojson.Safe.t) =
  match args with
  | `Assoc pairs ->
    (match List.assoc_opt "account" pairs with
     | None -> account_named None
     | Some (`String name) -> account_named (Some name)
     | Some _ -> Error "account is not a string")
  | _ -> account_named None
;;

let login_options_in_body body =
  let options = match body with
    | `Assoc fields -> List.filter_map (fun (k, v) -> if k = "oauth" then Some v else None) fields
    | _ -> []
  in
  match options with
  | [] -> Ok (None, None)
  | [`Assoc [ "client_name", `String name ]] -> Ok (Some name, None)
  | [`Assoc [ "github_login", `Assoc fields ]] ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ "hostname", `String host; "login", `String login ]
       when String.trim host <> "" && String.trim login <> "" ->
       Ok (None, Some { Keeper_github_login_lane.host; login })
     | _ -> Error "github_login requires exactly a hostname and login")
  | _ -> Error "oauth must choose one client_name or github_login"
;;

let keepers_in_body body =
  match Json_util.assoc_member_opt "keepers" body with
  | None -> Ok []
  | Some _ ->
    Option.to_result
      (Json_util.json_string_list_member_strict "keepers" body)
      ~none:"keepers must be a list of keeper names"
;;

(* Whether an operator app is on file for a provider and account. Three
   states, because an unreadable app is not an absent one: an operator invited
   to type an app over an unreadable file would replace credentials that may
   still be good. *)
type app_state =
  | App_on_file of { restricted : bool; validation : (unit, string) result }
  | App_none
  | App_unreadable of string

let validate_saved_app ~provider app =
  Session.validate_app ~provider (Some app)
  |> Result.map_error Session.start_error_to_string
;;

let app_state ~base_path ~provider ~account =
  match Store.load_app ~identity_dir:(identity_dir ~base_path) ~provider ~account with
  | Ok (Some app) ->
    App_on_file
      { restricted = app.Store.App.scopes <> []
      ; validation = validate_saved_app ~provider app
      }
  | Ok None -> App_none
  | Error problem -> App_unreadable problem
;;

let app_state_to_json state =
  let problem message = [ "kind", `String "problem"; "problem", `String message ] in
  match state with
  | App_none -> `Assoc [ "kind", `String "none" ]
  | App_unreadable message -> `Assoc (("scope_state", `String "unreadable") :: problem message)
  | App_on_file { restricted; validation } ->
    let fields =
      match validation with
      | Ok () -> [ "kind", `String "on_file" ]
      | Error message -> problem message
    in
    `Assoc (("scope_state", `String (if restricted then "restricted" else "published")) :: fields)
;;

let setup_step_json = function
  | Provider.Type_in { field; button; entry; say } ->
    `Assoc
      ([ "look", `String "type_in"; "field", `String field; "say", `String say ]
       @ (match button with
          | Some button -> [ "button", `String button ]
          | None -> [])
       @
       match entry with
       | Provider.Text text -> [ "value", `String text ]
       | Provider.Callback_url -> [ "value_from", `String "callback_url" ])
  | Provider.Tick { field; say } ->
    `Assoc [ "look", `String "tick"; "field", `String field; "say", `String say ]
  | Provider.Press { field; say } ->
    `Assoc [ "look", `String "press"; "field", `String field; "say", `String say ]
  | Provider.Copy_back { fields; say } ->
    `Assoc
      [ "look", `String "copy_back"
      ; "fields", `List (List.map (fun field -> `String field) fields)
      ; "say", `String say
      ]
;;

let client_setup_fields (provider : Provider.t) =
  let endpoint =
    match Provider.public_mcp_url provider with
    | None -> []
    | Some url -> [ "mcp_url", `String url ]
  in
  let fields =
    match Provider.registration_names provider with
    | [] -> endpoint
    | names -> ("registration_client_names", `List (List.map (fun name -> `String name) names)) :: endpoint
  in
  match provider.Provider.client_setup with
  | None -> fields
  | Some { Provider.url; steps; limits } ->
    ( "client_setup"
      , `Assoc
          [ "url", `String url
          ; "steps", `List (List.map setup_step_json steps)
          ; "limits", `List (List.map (fun limit -> `String limit) limits)
          ] )
    :: fields
;;

(* Every account name with an app filed for this provider's group, and the
   default account's whatever its state, so a screen can tell an account
   with its own app from one that logs in with the default app. Apps are the
   install's, like this list. When the apps directory cannot be listed the
   default account is still there and [apps_problem] says why the others
   may be missing. *)
let apps_fields ~base_path ~provider =
  let state account = app_state ~base_path ~provider ~account |> app_state_to_json in
  let row account app_state =
    `Assoc
      [ "account", `String (Keeper_oauth_account.to_string account)
      ; "app_state", app_state
      ]
  in
  (* A concurrent save must not give the same account two states in one response. *)
  let default = Keeper_oauth_account.default in
  let default_state = state default in
  let others, problems =
    match Store.app_accounts ~identity_dir:(identity_dir ~base_path) ~provider with
    | Ok accounts ->
      ( List.filter_map
          (fun account ->
            if Keeper_oauth_account.is_default account then None
            else Some (row account (state account)))
          accounts
      , [] )
    | Error problem -> [], [ "apps_problem", `String problem ]
  in
  [ "app_state", default_state
  ; "apps", `List (row default default_state :: others)
  ]
  @ Provider.app_requirement_fields provider.Provider.oauth.app_requirement
  @ problems
;;

(* The listing a screen reads before any Keeper is picked. It carries the
   app-making steps too, so the first app can be made from it. *)
let declarations_json ?request_authority ~base_path () =
  `List
    (List.map
       (function
         | Declarations.Declared provider ->
           `Assoc
             ([ "id", `String provider.Provider.id
              ; "label", `String provider.Provider.label
              ; "client_group", `String provider.Provider.client_group
              ]
              @ apps_fields ~base_path ~provider
              @ client_setup_fields provider
              @ row_callback_fields ?request_authority provider)
         | Declarations.Unreadable { id; problem } ->
           `Assoc [ "id", `String id; "problem", `String problem ])
       (Declarations.all ()))
;;

(* Whether masc makes the login in the browser and keeps its tokens. Only such
   a login uses an app. *)
let login_kept_here (provider : Provider.t) =
  match provider.credential_source with
  | Provider.Oauth_exchange -> true
  | Provider.Github_cli _ | Provider.No_credential | Provider.Operator_bearer -> false
;;

(* An app an operator made themselves, for a provider that registers none or
   whose granted scopes the operator wants to decide. One per client group and
   account name for this install, not one per Keeper. A secret is optional --
   some providers issue an app without one.

   The secret never comes back out once it is on file, so no screen can send
   it again, and a screen without a scope field cannot send the scopes. A save
   that leaves either out keeps what the same app -- the same client id --
   has on file. A different client id is a different app and starts from
   what the save gives: the old app's secret is no use to it, and each app is
   the authority on the scopes it may be granted. A secret given blank says
   "this app has none"; scopes given blank ask for what the service
   publishes. *)
let set_client ~base_path ~provider_id ~account ~client_id ~client_secret ~scopes =
  let* provider = provider_of_id provider_id in
  let trimmed = String.trim client_id in
  if not (login_kept_here provider)
  then
    (* Saved, it would be answered as on file and never be used. *)
    Error
      (Printf.sprintf
         "%s signs in without an app (credential_source in its declaration), so nothing was \
          saved; connect it without one"
         provider.Provider.label)
  else if String.equal trimmed ""
  then Error "a client id is required"
  else
    let dir = identity_dir ~base_path in
    (* The app this client id names, read only when the save leaves a field
       out: a save that gives both says everything the app is. *)
    let* same_app =
      match client_secret, scopes with
      | Some (_ : string), Some (_ : string) -> Ok None
      | None, (Some (_ : string) | None) | Some (_ : string), None ->
        (match Store.load_app ~identity_dir:dir ~provider ~account with
         | Error problem ->
           (* What is left out is kept, and what cannot be read cannot be
              kept: writing over the file would replace credentials that may
              still be good. *)
           Error
             (Printf.sprintf
                "the app on file could not be read (%s), so what this save leaves out cannot \
                 be kept; nothing was saved"
                problem)
         | Ok (Some (app : Store.App.t)) when String.equal app.client_id trimmed -> Ok (Some app)
         | Ok (Some (_ : Store.App.t) | None) -> Ok None)
    in
    let client_secret =
      match client_secret with
      | Some secret ->
        (match String.trim secret with
         | "" -> None
         | secret -> Some secret)
      | None -> Option.bind same_app (fun (app : Store.App.t) -> app.client_secret)
    in
    let scopes =
      match scopes, same_app with
      | Some scopes, (Some (_ : Store.App.t) | None) ->
        List.filter
          (fun scope -> not (String.equal scope ""))
          (String.split_on_char ' ' (String.trim scopes))
      | None, Some app -> app.scopes
      | None, None -> []
    in
    let app = { Store.App.client_id = trimmed; client_secret; scopes } in
    let* () = validate_saved_app ~provider app in
    let* () = Store.save_app ~identity_dir:dir ~provider ~account app in
    Ok
      (`Assoc
        [ "provider", `String provider.Provider.id
        ; "account", `String (Keeper_oauth_account.to_string account)
        ; "provider_label", `String provider.Provider.label
        ; "client_id", `String trimmed
          (* Never the secret back. What an operator needs to know is
             whether one is on file. *)
        ; "has_client_secret", `Bool (client_secret <> None)
          (* Echoed, unlike the secret: an operator needs to see what will
             actually be asked for, and a scope list is not a credential. *)
        ; "scopes", `List (List.map (fun scope -> `String scope) scopes)
        ])
;;

let start ?github_account ?request_authority ?registration_client_name ?transports ?registration_post
    ?(others = []) ~clock ~(config : Workspace.config) ~keeper ~provider_id ~account ~now () =
  let base_path = config.Workspace.base_path in
  let* provider = provider_of_id provider_id in
  let transports =
    match transports with
    | Some transports -> transports
    | None -> Keeper_identity_tools.http_transports ~clock
  in
  let* () = Provider.accepts_account provider account in
  let* () =
    match github_account, provider.Provider.credential_source with
    | None, _ -> Ok ()
    | Some (expected : Keeper_github_login_lane.account), Provider.Github_cli { hostname }
      when String.equal expected.host hostname -> Ok ()
    | Some _, (Provider.Github_cli _ | Oauth_exchange | No_credential | Operator_bearer) ->
      Error "The checked GitHub host does not match this service"
  in
  let* () =
    Keeper_login_sharing.before_login ~base_path ~may_use:(may_use ~config) ~keeper ~provider
      ~account ~others
  in
  let* client_name =
    Provider.registration_name provider ~default:(Settings.registration_name.read ())
      ~requested:registration_client_name
  in
  let subject =
    { Attach_answer.keeper
    ; provider = provider.Provider.id
    ; account
    ; provider_label = provider.Provider.label
    }
  in
  let attach_without_login ~how =
    let attachment =
      Keeper_oauth_pending.capture_attachment (pending_for_base_path base_path)
        ~keeper ~provider_id:provider.id ~account
    in
    let* catalog =
      Keeper_identity_tools.refresh ~attachment ~transports
        ~config ~keeper_name:keeper ~provider ~now:(now ()) ()
    in
    let tool_count = List.length catalog.Keeper_identity_tools.tools in
    Ok
      (Attach_answer.to_json
         (Attach_answer.Attached
            { subject
            ; tool_count
            ; message =
                Printf.sprintf "%s attached %s %s (%d tools discovered)."
                  keeper provider.Provider.label how tool_count
            }))
  in
  match provider.Provider.credential_source with
  | Provider.Github_cli _ ->
    let attachment =
      Keeper_oauth_pending.capture_attachment (pending_for_base_path base_path)
        ~keeper ~provider_id:provider.id ~account
    in
    let* catalog =
      Keeper_identity_tools.refresh ?github_account ~attachment ~transports
        ~config ~keeper_name:keeper ~provider ~now:(now ()) ()
    in
    let tool_count = List.length catalog.Keeper_identity_tools.tools in
    Ok
      (Attach_answer.to_json
         (Attach_answer.Attached
            { subject
            ; tool_count
            ; message =
                Printf.sprintf "%s GitHub CLI login attached (%d tools discovered)."
                  keeper tool_count
            }))
  (* No browser leg: the server takes no credential, or one the operator
     already filed, so attaching is the first tool list itself. A server
     that is not running, or a token that is not filed, fails here and the
     error names it, rather than leaving a login waiting. *)
  | Provider.No_credential -> attach_without_login ~how:"with no sign-in"
  | Provider.Operator_bearer -> attach_without_login ~how:"with the token filed in its secrets"
  | Provider.Oauth_exchange ->
    let login_window_sec = float_of_int (Settings.login_window_sec.read ()) in
    let* redirect_uri = redirect_uri_for ?request_authority provider in
    let register = register_with ~clock ~registration_post ~oauth:provider.Provider.oauth in
    let* app, metadata_client_id =
      match registration_client_name with
      | Some _ -> Ok (None, None)
      | None ->
        let id_dir = identity_dir ~base_path in
        let* app = Store.app_for_login ~identity_dir:id_dir ~provider ~account in
        let cimd =
          match metadata_client_id ~redirect_uri with
          | Some cid when Store.cimd_rejected ~identity_dir:id_dir ~provider ~client_id:cid ->
            None
          | other -> other
        in
        Ok (app, cimd)
    in
    let* started =
      Result.map_error
        (Session.format_start_error ~provider_label:provider.Provider.label
           ~client_name ~redirect_uri)
        (Session.start ?metadata_client_id ~discover:transports.Keeper_identity_tools.discover
           ~register ~provider ~app ~client_name
           ~redirect_uri ~keeper ~others ~account ~pending:(pending_for_base_path base_path) ~now
           ~ttl_sec:login_window_sec ())
    in
    Ok
      (Attach_answer.to_json
         (Attach_answer.Sign_in_at
            { subject
            ; authorize_url = started.Session.authorize_url
            ; attempt_id = started.Session.attempt_id
            ; expires_in_sec = login_window_sec
            ; client =
                (match started.Session.client with
                 | Store.Registered _ -> Attach_answer.Registered_as client_name
                 | Store.Metadata_document _ -> Attach_answer.Client_document
                 | Store.Operator_app _ -> Attach_answer.Operator_app)
            }))
;;

let refresh_tools ~clock ~(config : Workspace.config) ~keeper ~provider_id ~account ~now =
  let* provider = provider_of_id provider_id in
  let* () = Provider.accepts_account provider account in
  let attachment =
    Keeper_oauth_pending.capture_attachment (pending_for_base_path config.base_path)
      ~keeper ~provider_id:provider.id ~account
  in
  let* catalog =
    Keeper_identity_tools.refresh ~attachment
      ~transports:(Keeper_identity_tools.http_transports ~clock)
      ~config ~keeper_name:keeper ~provider ~now ()
  in
  Ok
    (`Assoc
      [ "keeper", `String keeper
      ; "provider", `String catalog.Keeper_identity_tools.provider_id
      ; "account", `String (Keeper_oauth_account.to_string account)
      ; "provider_label", `String catalog.Keeper_identity_tools.provider_label
      ; "discovered_at", `Float catalog.Keeper_identity_tools.discovered_at
      ; ( "tools"
        , `List
            (List.map
               (fun (tool : Mcp_client.tool) -> `String tool.Mcp_client.name)
               catalog.Keeper_identity_tools.tools) )
      ])
;;

(* What a person finds a service by among the ones on offer. *)
let finding_fields (provider : Provider.t) =
  ("keywords", Json_encode.string_list provider.Provider.keywords)
  :: (match provider.Provider.category with
      | Some category -> [ "category", `String (Provider.category_id category) ]
      | None -> [])
;;

(* Every login of the service that Keepers can share, also one that this
   Keeper does not use: it may join it, and one that nobody uses can be deleted.
   Of the Keepers that use it, those the reader may read. *)
let shared_logins_field ~base_path ~reads_keeper (provider : Provider.t) =
  let provider_id = provider.id in
  let row account =
    let name = Keeper_oauth_account.to_string account in
    let users =
      match Keeper_shared_login.users ~base_path ~provider_id ~account with
      | Ok keepers -> "keepers", Json_encode.string_list (List.filter reads_keeper keepers)
      (* The problem holds the path of the record that does not read, and the
         folder there is named after a Keeper the reader may not read. *)
      | Error problem ->
        Log.Server.warn "who uses the shared login %s of %s cannot be read: %s" name provider_id
          problem;
        "problem", `String "who uses this login cannot be read; the server's log says why"
    in
    let ended =
      match
        Keeper_oauth_pending.shared_login_ended_at (pending_for_base_path base_path) ~provider_id
          ~account
      with
      | None -> []
      | Some at -> [ "login_ended_at", `Float at ]
    in
    `Assoc ([ "account", `String name; users ] @ ended)
  in
  match Keeper_shared_login.accounts ~base_path ~provider_id with
  | Ok accounts -> "shared_logins", `List (List.map row accounts)
  | Error problem -> "shared_logins_problem", `String problem
;;

let attached_tools_json ?request_authority ~base_path ~reads_keeper ~keeper () =
  let keepers_with = Keeper_identity_tools.keepers_with ~base_path ~excluding:keeper in
  (* Read once for the listing. The screen this feeds carries the on/off
     switch, so what it shows must be the store's answer — an unreadable
     store is shown as a problem on each attached row, never as "on". *)
  let switched_off =
    Keeper_identity_switch.disabled_providers_for_keeper ~base_path
      ~keeper_name:keeper
  in
  let switch_fields provider_id =
    match switched_off with
    | Ok off -> [ "enabled", `Bool (not (List.mem provider_id off)) ]
    | Error problem -> [ "switch_problem", `String problem ]
  in
  `List
    (List.map
       (fun declaration ->
         let id = Declarations.id_of declaration in
         match declaration with
         | Declarations.Unreadable { problem; _ } ->
           `Assoc [ "provider", `String id; "problem", `String problem ]
         | Declarations.Declared provider ->
           (* The row's tools and state are the default account's. [accounts]
              has every account holding a catalog, each with its tool count
              or why its catalog does not read, so a login made under another
              name is not invisible and can be detached by name. *)
           let listed =
             Keeper_identity_tools.attached_accounts ~base_path ~keeper_name:keeper
               ~provider_id:provider.Provider.id
           in
           let load account =
             Keeper_identity_tools.load ~base_path ~keeper_name:keeper ~provider_id:id ~account
           in
           (* A complete listing already checked for the default file. When
              listing failed, the default can still be read on its own. *)
           let default_catalog =
             match listed with
             | Ok names when not (List.exists Keeper_oauth_account.is_default names) -> Ok None
             | Ok _ | Error _ -> load Keeper_oauth_account.default
           in
           let catalog account =
             if Keeper_oauth_account.is_default account then default_catalog else load account
           in
           let account_row account =
             let name = "account", `String (Keeper_oauth_account.to_string account) in
             let ended =
               match
                 Keeper_oauth_pending.login_ended_at (pending_for_base_path base_path)
                   ~keeper ~provider_id:id ~account
               with
               | None -> []
               | Some at -> [ "login_ended_at", `Float at ]
             in
             let problem message = Some (`Assoc ([ name; "problem", `String message ] @ ended)) in
             match catalog account with
             | Ok None -> None (* Detached after listing. *)
             | Error message -> problem message
             | Ok (Some saved) ->
               (match Keeper_shared_login.used_by ~base_path ~keeper ~provider_id:id ~account with
                | Error message -> problem message
                | Ok shared ->
                  Some
                    (`Assoc
                       ([ name
                        ; "tool_count", `Int (List.length saved.Keeper_identity_tools.tools)
                        ; "discovered_at", `Float saved.discovered_at
                        ; "shared", `Bool shared
                        ]
                        @ ended)))
           in
           let accounts, has_accounts =
             match listed with
             | Ok accounts ->
               let rows = List.filter_map account_row accounts in
               (* The switch applies to every account that still holds a catalog. *)
               ("accounts", `List rows), rows <> []
             | Error problem -> ("accounts_problem", `String problem), false
           in
           (* What every row of a declared service says about its accounts,
              their apps and how it signs in, whether or not the default
              catalog reads. *)
           let account_fields =
             [ accounts
             ; "several_accounts", `Bool (Provider.takes_several_accounts provider)
             ; "login_kept_here", `Bool (login_kept_here provider)
             ; shared_logins_field ~base_path ~reads_keeper provider
             ]
             (* A gh login is made before the service is attached, so a screen
                has to know that the service uses one, and at which host. *)
             @ (match provider.Provider.credential_source with
                | Provider.Github_cli { hostname } -> [ "gh_hostname", `String hostname ]
                | Provider.Oauth_exchange | Provider.No_credential | Provider.Operator_bearer -> [])
             @ apps_fields ~base_path ~provider
           in
           let also_on () =
             ( "also_on"
             , Json_encode.string_list
                 (List.filter reads_keeper (keepers_with ~provider_id:id)) )
           in
           (match default_catalog with
            (* The default account's catalog does not read. The other
               accounts are still listed, so they can be seen and detached. *)
            | Error problem ->
              `Assoc
                ([ "provider", `String id
                 ; "provider_label", `String provider.Provider.label
                 ; "client_group", `String provider.Provider.client_group
                 ; "problem", `String problem
                 ]
                 @ account_fields
                 @ switch_fields provider.Provider.id)
            | Ok None ->
              `Assoc
                ([ "provider", `String id
                 ; "provider_label", `String provider.Provider.label
                 ; "client_group", `String provider.Provider.client_group
                 ; "attached", `Bool false
                 ]
                 @ finding_fields provider
                 @ account_fields
                 @ client_setup_fields provider
                 @ row_callback_fields ?request_authority provider
                 @ (if has_accounts then switch_fields provider.Provider.id else [])
                 @ [ also_on () ])
            | Ok (Some catalog) ->
              `Assoc
                ([ "provider", `String id
                 ; "provider_label", `String provider.Provider.label
                 ; "client_group", `String provider.Provider.client_group
                 ; "attached", `Bool true
                 ]
                 @ finding_fields provider
                 @ account_fields
                 @ client_setup_fields provider
                 @ row_callback_fields ?request_authority provider
                 @ switch_fields provider.Provider.id
                 @ [ also_on ()
                   ; ( "discovered_at"
                     , `Float catalog.Keeper_identity_tools.discovered_at )
                   ; ( "tools"
                     , `List
                         (List.map
                            (fun (tool : Mcp_client.tool) ->
                              `String tool.Mcp_client.name)
                            catalog.Keeper_identity_tools.tools) )
                   ])))
       (Declarations.all ()))
;;

type shared_with = Keeper_oauth_pending.shared_with = {
  users : string list;
  not_added : string list;
  stopped : string option;
  without_tools : (string * string) list;
}

type attached = {
  keeper : string;
  provider_id : string;
  account : Keeper_oauth_account.t;
  provider_label : string;
  expires_at : float option;
  warning : string option;
  tool_discovery : (int, string) result;
  shared : shared_with option;
}

(* One credential write of a finished login, by stage. The order is
   {!Keeper_oauth_pending.publish_login}'s: refresh token, client, access
   token, expiry.

   The refresh token first. Every other write can be repeated by logging in
   again; losing this one means the Keeper works until the access token
   expires and then stops with nothing on disk to say why. The record of the
   client an earlier login used is removed in the same step, before the new
   token lands: a publication interrupted between the token and the client
   then leaves no client record, which renewal reports as "attach again",
   rather than the new token beside the old login's client, which a provider
   refuses with its own wording. *)
let write_finished_credential ~base_path ~(provider : Provider.t)
    ~(finished : Session.finished) stage =
  let keeper_name = finished.Session.keeper in
  let account = finished.Session.account in
  let places = Provider.places provider ~account in
  let binding_path =
    Keeper_identity_tools.client_binding_path ~base_path ~keeper_name
      ~provider_id:provider.Provider.id ~account
  in
  let set_env ~name ~value =
    Keeper_secret_projection.set_env_entry ~base_path ~keeper_name
      ~scope:Keeper_secret_projection.Keeper_secret ~name ~value
  in
  let refresh_token, expires_at = Session.renewal_parts finished.Session.expiry in
  match stage with
  | Keeper_oauth_pending.Refresh_token ->
    let* () = Store.delete_binding ~path:binding_path in
    (match refresh_token with
     | None ->
       Keeper_secret_projection.delete_file_entry ~base_path ~keeper_name
         ~scope:Keeper_secret_projection.Keeper_secret
         ~container_path:places.Provider.refresh_file
     | Some value ->
       Keeper_secret_projection.set_file_entry ~base_path ~keeper_name
         ~scope:Keeper_secret_projection.Keeper_secret
         ~container_path:places.Provider.refresh_file ~value)
  | Keeper_oauth_pending.Client ->
    Store.save_binding ~issuer:finished.Session.issuer ~path:binding_path
      (Store.binding_of_login_client finished.Session.client)
  | Keeper_oauth_pending.Access_token ->
    set_env ~name:places.Provider.token_env ~value:finished.Session.access_token
  | Keeper_oauth_pending.Expiry ->
    (* Clear a previous login's expiry even when this token never expires. *)
    set_env ~name:places.Provider.expiry_env
      ~value:(match expires_at with
        | None -> ""
        | Some expires_at -> Printf.sprintf "%.0f" expires_at)
;;

let google_drive_provider_id = "googledrive"
let google_drive_about_url =
  "https://www.googleapis.com/drive/v3/about?fields=storageQuota,user"
let google_drive_quota_cache_ttl_sec = 60.
let google_drive_quota_cache_max_entries = 256
let google_drive_about_max_body_bytes = 64 * 1024

type google_drive_quota =
  { usage_bytes : int64
  ; limit_bytes : int64 option
  ; usage_in_drive_bytes : int64 option
  ; usage_in_trash_bytes : int64 option
  ; email : string option
  ; display_name : string option
  ; observed_at : float
  }

type cached_google_drive_quota =
  { quota : google_drive_quota
  ; attachment : Keeper_oauth_pending.attachment
  }

type google_drive_quota_fetch =
  access_token:string -> (int * string, string) result

let google_drive_quota_cache
    : (string * string * string, cached_google_drive_quota) Hashtbl.t =
  Hashtbl.create 16
;;

let google_drive_quota_cache_mu = Stdlib.Mutex.create ()

let google_drive_quota_cache_key ~base_path ~keeper ~account =
  base_path, Workspace_utils.safe_filename keeper, Keeper_oauth_account.to_string account
;;

let forget_drive_quota ~base_path ~(provider : Provider.t) ~account keepers =
  if String.equal provider.id google_drive_provider_id
  then
    Stdlib.Mutex.protect google_drive_quota_cache_mu (fun () ->
      List.iter
        (fun keeper ->
          Hashtbl.remove google_drive_quota_cache
            (google_drive_quota_cache_key ~base_path ~keeper ~account))
        keepers)
;;

let read_google_drive_quota_cache ~base_path ~keeper ~account ~now =
  let key = google_drive_quota_cache_key ~base_path ~keeper ~account in
  let cached =
    Stdlib.Mutex.protect google_drive_quota_cache_mu (fun () ->
      Hashtbl.find_opt google_drive_quota_cache key)
  in
  match cached with
  | None -> None
  | Some entry ->
    (* Check [login_goes_on] outside [google_drive_quota_cache_mu]: it
       acquires a [Cross_context_mutex] that may suspend the Eio fiber. *)
    if Keeper_oauth_pending.login_goes_on entry.attachment
       && Float.is_finite entry.quota.observed_at
       && now >= entry.quota.observed_at
       && now -. entry.quota.observed_at < google_drive_quota_cache_ttl_sec
    then Some entry.quota
    else (
      Stdlib.Mutex.protect google_drive_quota_cache_mu (fun () ->
        match Hashtbl.find_opt google_drive_quota_cache key with
        | Some current when current == entry ->
          Hashtbl.remove google_drive_quota_cache key
        | Some _ | None -> ());
      None)
;;

let write_google_drive_quota_cache ~base_path ~keeper ~account ~now ~attachment quota =
  if Keeper_oauth_pending.login_goes_on attachment
  then (
    let key = google_drive_quota_cache_key ~base_path ~keeper ~account in
    let entry = { quota; attachment } in
    Stdlib.Mutex.protect google_drive_quota_cache_mu (fun () ->
      if Hashtbl.length google_drive_quota_cache >= google_drive_quota_cache_max_entries
      then (
        let expired =
          Hashtbl.fold
            (fun k v acc ->
              if now -. v.quota.observed_at >= google_drive_quota_cache_ttl_sec
                 || now < v.quota.observed_at
              then k :: acc
              else acc)
            google_drive_quota_cache []
        in
        List.iter (Hashtbl.remove google_drive_quota_cache) expired;
        if Hashtbl.length google_drive_quota_cache >= google_drive_quota_cache_max_entries
        then Hashtbl.clear google_drive_quota_cache);
      Hashtbl.replace google_drive_quota_cache key entry);
    (* Re-check outside the lock so an entry superseded during insertion does
       not linger; physical equality preserves any newer write. *)
    if not (Keeper_oauth_pending.login_goes_on attachment)
    then
      Stdlib.Mutex.protect google_drive_quota_cache_mu (fun () ->
        match Hashtbl.find_opt google_drive_quota_cache key with
        | Some current when current == entry ->
          Hashtbl.remove google_drive_quota_cache key
        | Some _ | None -> ()))
;;

let non_empty_string_field pairs key =
  match List.assoc_opt key pairs with
  | Some (`String raw) ->
    let trimmed = String.trim raw in
    if String.equal trimmed "" then None else Some trimmed
  | Some _ | None -> None
;;

let parse_non_negative_int64 = function
  | `String raw ->
    (match Int64.of_string_opt (String.trim raw) with
     | Some value when Int64.compare value 0L >= 0 -> Some value
     | Some _ | None -> None)
  | `Int value when value >= 0 -> Some (Int64.of_int value)
  | `Intlit raw ->
    (match Int64.of_string_opt (String.trim raw) with
     | Some value when Int64.compare value 0L >= 0 -> Some value
     | Some _ | None -> None)
  | `Null | `Bool _ | `Int _ | `Float _ | `Assoc _ | `List _ -> None
;;

let non_negative_int64_field pairs key =
  match List.assoc_opt key pairs with
  | Some value -> parse_non_negative_int64 value
  | None -> None
;;

let parse_google_drive_about ~now body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error detail ->
    Error (Printf.sprintf "Google Drive quota response was not valid JSON: %s" detail)
  | `Assoc root ->
    (match List.assoc_opt "storageQuota" root with
     | Some (`Assoc sq) ->
       (match non_negative_int64_field sq "usage" with
        | None ->
          Error "Google Drive storageQuota response did not include a valid usage byte count"
        | Some usage_bytes ->
          let parsed_limit =
            match List.assoc_opt "limit" sq with
            | None | Some `Null -> Ok None
            | Some raw ->
              (match parse_non_negative_int64 raw with
               | Some value -> Ok (Some value)
               | None ->
                 Error "Google Drive storageQuota response contained an invalid limit byte count")
          in
          let* limit_bytes = parsed_limit in
          let usage_in_drive_bytes = non_negative_int64_field sq "usageInDrive" in
          let usage_in_trash_bytes = non_negative_int64_field sq "usageInDriveTrash" in
          let email, display_name =
            match List.assoc_opt "user" root with
            | Some (`Assoc user_fields) ->
              ( non_empty_string_field user_fields "emailAddress"
              , non_empty_string_field user_fields "displayName" )
            | Some _ | None -> None, None
          in
          Ok
            { usage_bytes
            ; limit_bytes
            ; usage_in_drive_bytes
            ; usage_in_trash_bytes
            ; email
            ; display_name
            ; observed_at = now
            })
     | Some _ | None ->
       Error "Google Drive response did not contain a storageQuota object")
  | _ -> Error "Google Drive quota response was not a JSON object"
;;

let google_drive_error_message ~status body =
  let api_message =
    match Yojson.Safe.from_string body with
    | exception Yojson.Json_error _ -> None
    | `Assoc root ->
      (match List.assoc_opt "error" root with
       | Some (`Assoc err_fields) -> non_empty_string_field err_fields "message"
       | Some (`String raw) ->
         let trimmed = String.trim raw in
         if String.equal trimmed "" then None else Some trimmed
       | Some _ | None -> None)
    | _ -> None
  in
  match api_message with
  | Some detail -> Printf.sprintf "Google Drive API HTTP %d: %s" status detail
  | None -> Printf.sprintf "Google Drive API returned HTTP %d" status
;;

;;

let opt_int64_json = function
  | Some n -> `String (Int64.to_string n)
  | None -> `Null
;;

let google_drive_quota_ok_json ~keeper ~account (q : google_drive_quota) =
  `Assoc
    [ "status", `String "ok"
    ; "keeper", `String keeper
    ; "account", `String (Keeper_oauth_account.to_string account)
    ; "email", Json_encode.string_opt q.email
    ; "display_name", Json_encode.string_opt q.display_name
    ; "usage_bytes", `String (Int64.to_string q.usage_bytes)
    ; "limit_bytes", opt_int64_json q.limit_bytes
    ; "usage_in_drive_bytes", opt_int64_json q.usage_in_drive_bytes
    ; "usage_in_trash_bytes", opt_int64_json q.usage_in_trash_bytes
    ; "unlimited", `Bool (Option.is_none q.limit_bytes)
    ; "observed_at", `Float q.observed_at
    ]
;;

let google_drive_quota_error_json ~keeper ~account ~reason =
  `Assoc
    [ "status", `String "error"
    ; "keeper", `String keeper
    ; "account", `String (Keeper_oauth_account.to_string account)
    ; "reason", `String reason
    ]
;;

let default_google_drive_quota_fetch ~clock ~access_token =
  match
    Masc_http_client.get_response_sync ~clock
      ~timeout_sec:(rest_timeout_sec ())
      ~max_body_bytes:google_drive_about_max_body_bytes
      ~url:google_drive_about_url
      ~headers:
        [ "Authorization", "Bearer " ^ access_token
        ; "Accept", "application/json"
        ; "User-Agent", oauth_user_agent ()
        ]
      ()
  with
  | Ok resp -> Ok (resp.Masc_http_client.status, resp.Masc_http_client.body)
  | Error detail -> Error detail
;;

let google_drive_quota_json ?transports ?fetch ?(refresh = false) ~clock
    ~(config : Workspace.config) ~keeper ~account ~now () =
  let base_path = config.Workspace.base_path in
  match provider_of_id google_drive_provider_id with
  | Error reason -> google_drive_quota_error_json ~keeper ~account ~reason
  | Ok provider ->
    (match
       Keeper_identity_tools.load ~base_path ~keeper_name:keeper
         ~provider_id:provider.Provider.id ~account
     with
     | Error reason -> google_drive_quota_error_json ~keeper ~account ~reason
     | Ok None ->
       `Assoc
         [ "status", `String "not_attached"
         ; "keeper", `String keeper
         ; "account", `String (Keeper_oauth_account.to_string account)
         ]
     | Ok (Some _) ->
       (match
          if refresh
          then None
          else read_google_drive_quota_cache ~base_path ~keeper ~account ~now
        with
        | Some cached -> google_drive_quota_ok_json ~keeper ~account cached
        | None ->
          let transports =
            match transports with
            | Some transports -> transports
            | None -> Keeper_identity_tools.http_transports ~clock
          in
          let fetch =
            match fetch with
            | Some fetch -> fetch
            | None -> default_google_drive_quota_fetch ~clock
          in
          let result =
            Keeper_identity_tools.with_fresh_bearer_token ~transports ~config
              ~keeper_name:keeper ~provider ~account ~now (fun ~access_token ->
                match fetch ~access_token with
                | Error detail -> `Error detail
                | Ok (401, _) -> `Unauthorized
                | Ok (status, body) when status >= 200 && status < 300 ->
                  (match parse_google_drive_about ~now body with
                   | Ok quota -> `Ok quota
                   | Error reason -> `Error reason)
                | Ok (status, body) ->
                  `Error (google_drive_error_message ~status body))
          in
          (match result with
           | Ok (quota, attachment) ->
             write_google_drive_quota_cache ~base_path ~keeper ~account ~now ~attachment quota;
             google_drive_quota_ok_json ~keeper ~account quota
           | Error reason -> google_drive_quota_error_json ~keeper ~account ~reason)))
;;

let publish_finished ~clock ~(config : Workspace.config) ~state ~finished ~now =
  let base_path = config.Workspace.base_path in
  (* Which provider is the exchange's own answer, not the URL's: the
     declaration that named where these tokens go is the one that started
     this login. *)
  let* provider = provider_of_id finished.Session.provider_id in
  let keeper_name = finished.Session.keeper in
  let _, expires_at = Session.renewal_parts finished.Session.expiry in
  (* All credential writes run inside [publish_login]: a newer start for this
     Keeper and provider supersedes the admitted callback only between two
     publications, never in the middle of one, and a publication that was
     superseded before its first write writes nothing. Superseding the table
     entry alone would only make the final [finish] a no-op after the older
     exchange had already overwritten the newer attempt's tokens. *)
  let its_own stage =
    write_finished_credential ~base_path ~provider ~finished stage
    |> Result.map_error (fun detail ->
      "credential publication did not complete; stored values may have changed: " ^ detail)
  in
  let* attachment, joined =
    match
      Keeper_oauth_pending.publish_login (pending_for_base_path base_path) ~state
        ~decide:(fun () ->
          Keeper_login_sharing.store_finished ~base_path ~may_use:(may_use ~config) ~provider
            ~finished ~its_own)
    with
    | Keeper_oauth_pending.Published published -> Ok published
    | Keeper_oauth_pending.Publication_failed detail -> Error detail
    | Keeper_oauth_pending.Publication_superseded ->
      Error
        "this login was superseded by disconnect or a newer attempt for the same Keeper and \
         provider; its credentials were not written"
  in
  let for_the_others ~without_tools (joined : Keeper_login_sharing.joined) =
    { users = List.filter (fun user -> not (String.equal user keeper_name)) joined.users
    ; not_added =
        Keeper_login_sharing.not_joined joined (keeper_name :: finished.Session.others)
    ; stopped = joined.stopped
    ; without_tools
    }
  in
  let* users =
    match joined with
    | None -> Ok [ keeper_name ]
    | Some { Keeper_login_sharing.users; _ } when List.mem keeper_name users -> Ok users
    | Some ({ Keeper_login_sharing.stopped; _ } as joined) ->
      (* Recorded here: past this point only the text of the error is left. *)
      ignore
        (Keeper_oauth_pending.finish
           ~shared:(for_the_others ~without_tools:[] joined)
           (pending_for_base_path base_path) ~state (Error ()));
      Error
        (Printf.sprintf
           "the shared login is stored, but %s could not be added to it: %s; add it from the \
            keeper's settings, without a new login"
           keeper_name
           (Option.value stopped ~default:"no reason was given"))
  in
  forget_drive_quota ~base_path ~provider ~account:finished.Session.account users;
  (match finished.Session.client with
   | Store.Metadata_document _ ->
     ignore (Store.clear_cimd_rejected ~identity_dir:(identity_dir ~base_path) ~provider)
   | Store.Operator_app _ | Store.Registered _ -> ());
  (* The credentials are on disk by now, so this can fail without undoing
     the attachment. Its outcome is carried rather than logged: the operator
     is looking at a page right now. *)
  let discovered =
    match
      Keeper_identity_tools.refresh ~attachment
        ~transports:(Keeper_identity_tools.http_transports ~clock)
        ~config ~keeper_name ~provider ~now ()
    with
    | result -> result
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      (* All credential writes completed before discovery began. Keep
         that fact even if discovery is cancelled or raises. *)
      ignore
        (Keeper_oauth_pending.finish
           ?shared:(Option.map (for_the_others ~without_tools:[]) joined)
           (pending_for_base_path base_path) ~state
           (Ok Keeper_oauth_pending.Credentials_published_discovery_failed));
      Printexc.raise_with_backtrace exn backtrace
  in
  let shared =
    Option.map
      (fun joined ->
        let stored = for_the_others ~without_tools:[] joined in
        match discovered with
        | Error _ -> stored
        | Ok catalog ->
          { stored with
            without_tools =
              Keeper_login_sharing.give_tools ~base_path ~account:finished.Session.account
                ~catalog stored.users
          })
      joined
  in
  Ok
    { keeper = keeper_name
    ; provider_id = provider.Provider.id
    ; account = finished.Session.account
    ; provider_label = provider.Provider.label
    ; expires_at
    ; warning = Session.expiry_warning finished.Session.expiry
    ; tool_discovery =
        Result.map (fun catalog -> List.length catalog.Keeper_identity_tools.tools) discovered
    ; shared
    }
;;

type client_document_refusal =
  | No_login_awaiting
  | Not_the_client_document
  | No_registration_fallback
  | Record_failed of string

let client_document_refusal_message = function
  | No_login_awaiting ->
    "no login with this attempt is waiting for consent; start the connection again"
  | Not_the_client_document ->
    "this login did not use masc's client document, so there is no refusal to record"
  | No_registration_fallback ->
    "this provider takes no app registration; save your own app for it in Keeper Identity ('앱 설정') and start the login again"
  | Record_failed detail -> "the refusal was not recorded: " ^ detail

let record_client_document_refused ~base_path ~now ~keeper ~provider_id ~account ~attempt_id =
  let module Discovery = Keeper_oauth_discovery in
  match
    Keeper_oauth_pending.awaiting (pending_for_base_path base_path) ~now ~attempt_id ~keeper
      ~provider_id ~account
  with
  | None -> Error No_login_awaiting
  | Some held ->
    (match held.Keeper_oauth_pending.client,
           held.Keeper_oauth_pending.discovered.Discovery.registration_url with
     | ( (Store.Registered _ | Store.Operator_app _)
       , (Discovery.Not_offered | Discovery.Offered _ | Discovery.Unusable _) ) ->
       Error Not_the_client_document
     | Store.Metadata_document _, (Discovery.Not_offered | Discovery.Unusable _) ->
       Error No_registration_fallback
     | Store.Metadata_document { client_id }, Discovery.Offered _ ->
       (match provider_of_id provider_id with
        | Error detail -> Error (Record_failed detail)
        | Ok provider ->
          Result.map_error
            (fun detail -> Record_failed detail)
            (Store.mark_cimd_rejected ~identity_dir:(identity_dir ~base_path) ~provider
               ~client_id ~now)))

let record_cimd_rejection ~base_path ~provider_id ~client_id ~now =
  match provider_of_id provider_id with
  | Ok provider ->
    Result.is_ok
      (Store.mark_cimd_rejected ~identity_dir:(identity_dir ~base_path)
         ~provider ~client_id ~now)
  | Error _ -> false
;;

let finish ?iss ?token_post ~clock ~(config : Workspace.config) ~state ~code ~now () =
  let pending = pending_for_base_path config.Workspace.base_path in
  let finish_result result =
    let shared =
      match result with
      | Ok attached -> attached.shared
      | Error _ -> None
    in
    let settlement = Keeper_oauth_pending.finish ?shared pending ~state
      (match result with
       | Error _ -> Error ()
       | Ok attached -> Ok (match attached.tool_discovery with
           | Ok count -> Keeper_oauth_pending.Tools_discovered count
           | Error _ -> Keeper_oauth_pending.Credentials_published_discovery_failed)) in
    match settlement with
    | Keeper_oauth_pending.Recorded -> result
    | Keeper_oauth_pending.Not_admitted ->
        (match result with
         | Error _ -> result
         | Ok _ -> Error "this login was superseded by disconnect or a newer attempt; it is no longer admitted")
  in
  let post =
    match token_post with
    | Some post -> post
    | None ->
      Keeper_oauth_post.over_http
        ~user_agent:(oauth_user_agent ())
        ~clock
        ~timeout_sec:(rest_timeout_sec ())
        ()
  in
  match Session.finish ~post ?iss ~pending ~state ~code ~now () with
  | Error (Session.Cimd_rejected { provider_id; client_id; error } as cimd_error) ->
    let recorded =
      record_cimd_rejection ~base_path:config.Workspace.base_path ~provider_id
        ~client_id ~now
    in
    if recorded then Error (Session.finish_error_to_string cimd_error)
    else Error (Session.finish_error_to_string (Session.Exchange_failed error))
  | Error ((Session.Unknown_state | Session.Exchange_failed _) as error) ->
    Error (Session.finish_error_to_string error)
  | Ok finished ->
      (match publish_finished ~clock ~config ~state ~finished ~now with
       | result -> finish_result result
       | exception exn ->
           let backtrace = Printexc.get_raw_backtrace () in
           ignore (Keeper_oauth_pending.finish pending ~state (Error ()));
           Printexc.raise_with_backtrace exn backtrace)

let without_tools_json keepers =
  `List
    (List.map
       (fun (keeper, reason) -> `Assoc [ "keeper", `String keeper; "reason", `String reason ])
       keepers)
;;

let shared_fields ~keeper_too = function
  | None -> []
  | Some { users; not_added; stopped; without_tools } ->
    let names = Json_encode.string_list in
    [ ( "shared"
      , `Assoc
          ([ "keepers", names (keeper_too @ users)
           ; "not_added", names not_added
           ; "without_tools", without_tools_json without_tools
           ]
           @ Option.fold ~none:[] ~some:(fun reason -> [ "stopped", `String reason ]) stopped) )
    ]
;;

let attempt_status_json ~base_path ~now ~keeper ~provider_id ~account ~attempt_id =
  let fields = match Keeper_oauth_pending.status (pending_for_base_path base_path)
      ~now ~keeper ~provider_id ~account ~attempt_id with
    | None -> ["kind", `String "unavailable"]
    | Some (Awaiting_consent expires_at) ->
        ["kind", `String "awaiting_consent"; "expires_in", `Float (expires_at -. now)]
    | Some Callback_admitted -> ["kind", `String "callback_admitted"]
    | Some (Completed { completion; shared }) -> ["kind", `String "completed";
        "credential_publication", `String "published";
        "tool_discovery", (match completion with
          | Tools_discovered count -> `Assoc ["kind", `String "discovered"; "count", `Int count]
          | Credentials_published_discovery_failed -> `Assoc ["kind", `String "failed"])]
        @ shared_fields ~keeper_too:[ keeper ] shared
    | Some (Failed { shared }) -> ("kind", `String "failed") :: shared_fields ~keeper_too:[] shared
    | Some (Credential_publication_incomplete progress) ->
        let name = function
          | Keeper_oauth_pending.Refresh_token -> "refresh_token"
          | Keeper_oauth_pending.Client -> "client"
          | Keeper_oauth_pending.Access_token -> "access_token"
          | Keeper_oauth_pending.Expiry -> "expiry" in
        ["kind", `String "credential_publication_incomplete";
         "completed_writes", `List (List.map (fun stage -> `String (name stage)) progress.completed_writes);
         "interrupted_write", `String (name progress.interrupted_write);
         "interrupted_write_effect", `String "unknown"]
    | Some Expired -> ["kind", `String "expired"]
    | Some Superseded -> ["kind", `String "superseded"] in
  `Assoc fields

let reject_callback ?provider_error ?iss ~base_path ~state ~now () =
  let pending = pending_for_base_path base_path in
  match Keeper_oauth_pending.take pending ~now ~state with
  | None -> false
  | Some in_flight ->
    ignore (Keeper_oauth_pending.finish pending ~state (Error ()));
    let is_invalid_client =
      match provider_error with
      | Some code -> String.equal (String.trim code) "invalid_client"
      | None -> false
    in
    let has_dcr_fallback =
      Keeper_oauth_discovery.takes_registrations in_flight.Keeper_oauth_pending.discovered
    in
    let iss_ok =
      Result.is_ok
        (Keeper_oauth_flow.verify_callback_iss
           ~discovered:in_flight.Keeper_oauth_pending.discovered
           ~allow_missing_iss:in_flight.Keeper_oauth_pending.allow_missing_callback_iss
           iss)
    in
    (match in_flight.Keeper_oauth_pending.client with
     | Store.Metadata_document { client_id }
       when is_invalid_client && has_dcr_fallback && iss_ok ->
       record_cimd_rejection ~base_path
         ~provider_id:in_flight.Keeper_oauth_pending.pending.Keeper_oauth_flow.provider_id
         ~client_id ~now
     | Store.Metadata_document _ | Store.Operator_app _ | Store.Registered _ -> false)

(* Detaching one Keeper from one provider. Three separate acts, reported
   separately because they can disagree: the local token is deleted, the
   tool catalog that made the attachment visible to the Keeper's runtime is
   deleted, and the provider is asked to forget the token. The first two
   always happen; the third is best effort and its outcome is carried, not
   assumed. An operator told "the provider could not be reached" still has a
   Keeper with no token, which is the part this process controls. *)

type revocation =
  | Revoke_not_asked
      (** the operator did not ask for it. Google ends every login of a
          project when one of its tokens is revoked, so a request can cut off
          other Keepers *)
  | Revoke_not_published
      (** the provider publishes no revocation endpoint, or there was no
          token of ours to revoke (a GitHub CLI provider's credential belongs
          to [gh]) *)
  | Revoke_not_sent of string
      (** no request was sent because discovery failed, the revocation
          endpoint is no https address, or the login's client could not be
          named *)
  | Revoke_revoked  (** the endpoint answered a success *)
  | Revoke_failed of string  (** the endpoint answered a refusal, or nothing *)

let revocation_to_json = function
  | Revoke_not_asked -> `Assoc [ "kind", `String "not_asked" ]
  | Revoke_not_published -> `Assoc [ "kind", `String "not_published" ]
  | Revoke_not_sent detail ->
    `Assoc [ "kind", `String "not_sent"; "detail", `String detail ]
  | Revoke_revoked -> `Assoc [ "kind", `String "revoked" ]
  | Revoke_failed detail ->
    `Assoc [ "kind", `String "failed"; "detail", `String detail ]
;;

(* Why a disconnect could not name the client its token was issued to. The
   store's own wording ends in "attach it again", which is advice for a
   renewal, not for a Keeper being disconnected. *)
let unnamed_client_reason : Store.redeem_error -> string = function
  | Store.Not_bound -> "no record of the client this keeper's login used"
  | Store.Binding_unreadable problem ->
    Printf.sprintf "the record of the login's client cannot be read: %s" problem
  | Store.App_unreadable problem ->
    Printf.sprintf "the app on file cannot be read: %s" problem
  | Store.App_gone { client_id } ->
    Printf.sprintf "the login's app %s is no longer on file" client_id
  | Store.App_replaced { bound; current } ->
    Printf.sprintf "the login used app %s and the app on file is now %s" bound current
  | Store.Registration_lapsed { client_id } ->
    Printf.sprintf "the login's client %s has an expired secret" client_id
  | Store.Issuer_changed { bound; current } ->
    Printf.sprintf
      "the login's authorization server (%s) no longer matches discovery (%s)"
      bound current
;;

let disconnect_receipt_path ~base_path ~keeper_name ~provider_id ~account =
  Filename.concat
    (Keeper_oauth_account.within account
       ~dir:
         (Filename.concat
            (Filename.concat (identity_dir ~base_path) "disconnects")
            (Workspace_utils.safe_filename keeper_name)))
    (provider_id ^ ".json")
;;

(* The receipt is the record an operator can read after the screen has moved
   on: what was deleted, and what the provider said. Written after the local
   deletion so a receipt never describes work that did not happen. *)
let write_disconnect_receipt ~base_path ~keeper_name ~provider_id ~account json =
  let path = disconnect_receipt_path ~base_path ~keeper_name ~provider_id ~account in
  Keeper_identity_tools.write_json_snapshot ~path json
;;

(* Ask the service to revoke a login whose files are already gone here. *)
let revoke_login ?transports ~clock ~(config : Workspace.config) ~(provider : Provider.t)
    ~refresh_token ~client ~client_issuer ~now () =
  let base_path = config.Workspace.base_path in
  let token =
    match refresh_token with
    | Some value when not (String.equal (String.trim value) "") -> Some value
    | Some _ | None -> None
  in
  match provider.Provider.credential_source, token with
  (* [gh] minted and holds this credential; masc never wrote a token of its
     own and cannot revoke one it does not have. Clearing the account store is
     the operator's act, in [gh]. No other credential was issued to masc, or
     the operator issued it elsewhere and keeps it. *)
  | (Provider.Github_cli _ | Provider.No_credential | Provider.Operator_bearer), (Some _ | None)
  | Provider.Oauth_exchange, None -> Revoke_not_published
  | Provider.Oauth_exchange, Some token ->
    let transports =
      match transports with
      | Some transports -> transports
      | None -> Keeper_identity_tools.http_transports ~clock
    in
    (match transports.Keeper_identity_tools.discover ~mcp_url:provider.Provider.mcp_url with
     | Error err ->
       (* Discovery failed, so we cannot tell whether the provider publishes
          a revocation endpoint; no request was sent, and the receipt records
          why instead of claiming the endpoint is absent. *)
       Revoke_not_sent
         (Printf.sprintf "could not discover revocation endpoint: %s"
            (Keeper_oauth_discovery.error_to_string err))
     | Ok discovered ->
       (match discovered.Keeper_oauth_discovery.revocation_endpoint with
        | Keeper_oauth_discovery.Not_offered -> Revoke_not_published
        | Keeper_oauth_discovery.Unusable requirement ->
          Revoke_not_sent requirement
        | Keeper_oauth_discovery.Offered url ->
          (* RFC 7009 has the client identify itself, and the token belongs to
             the client this login used. When that client cannot be named, a
             request with an empty client_id would only come back as the
             provider's refusal and hide the reason, so none is sent and the
             receipt says why. The deletion never depended on this. *)
          let client =
            match client with
            | Ok None -> Error Store.Not_bound
            | Error problem -> Error (Store.Binding_unreadable problem)
            | Ok (Some binding) ->
              Store.redeeming_client_for_issuer ~identity_dir:(identity_dir ~base_path)
                ~provider
                ~stored:{ Store.binding; issuer = client_issuer }
                ~expected_issuer:discovered.Keeper_oauth_discovery.issuer
                ~now
          in
          (match client with
           | Error reason -> Revoke_not_sent (unnamed_client_reason reason)
           | Ok (client_id, client_secret) ->
             let auth_method =
               Keeper_oauth_flow.select_token_auth_method
                 ~preferred:provider.Provider.oauth.token_endpoint_auth_method
                 ~discovered ~client_secret ()
             in
             (match
                Keeper_oauth_flow.revoke
                  ~post:transports.Keeper_identity_tools.token_post
                  ?client_secret ~auth_method ~url ~client_id ~token
                  ~token_type_hint:"refresh_token" ()
              with
              | Ok () -> Revoke_revoked
              | Error error ->
                Revoke_failed (Keeper_oauth_flow.revoke_error_to_string error)))))
;;

let disconnect ?transports ~clock ~(config : Workspace.config) ~keeper ~provider_id
    ~account ~revoke ~now () =
  let base_path = config.Workspace.base_path in
  let before result =
    Result.map_error (fun reason -> Keeper_identity_tools.Detach_refused reason) result
  in
  let* provider = before (provider_of_id provider_id) in
  let* () = before (Provider.accepts_account provider account) in
  (* What a login leaves lies in folders of the Keeper's name, and beside them
     are folders that every Keeper reads. *)
  let* name = before (Keeper_id.Keeper_name.of_string keeper) in
  let keeper_name = Keeper_id.Keeper_name.to_string name in
  let* detached =
    Keeper_identity_tools.detach_local ~base_path ~keeper_name ~provider ~account ~revoke
  in
  forget_drive_quota ~base_path ~provider ~account [ keeper_name ];
  let registration_reset =
    match Store.clear_cimd_rejected ~identity_dir:(identity_dir ~base_path) ~provider with
    | Ok () -> "cleared"
    | Error reason ->
        Log.Server.warn "failed to clear OAuth client metadata rejection for %s: %s"
          provider.Provider.id reason;
        "unconfirmed"
  in
  let refresh_token = detached.Keeper_identity_tools.refresh_token in
  let tools_removed = detached.Keeper_identity_tools.tools_removed in
  let had_refresh_token =
    match refresh_token with
    | Some value -> not (String.equal (String.trim value) "")
    | None -> false
  in
  let revocation =
    if revoke
    then
      revoke_login ?transports ~clock ~config ~provider ~refresh_token
        ~client:detached.Keeper_identity_tools.client
        ~client_issuer:detached.Keeper_identity_tools.client_issuer ~now ()
    else Revoke_not_asked
  in
  let receipt status =
    `Assoc
      [ "receipt_status", `String status
      ; "registration_reset", `String registration_reset
      ; "keeper", `String keeper_name
      ; "provider", `String provider.Provider.id
      ; "account", `String (Keeper_oauth_account.to_string account)
      ; "provider_label", `String provider.Provider.label
      ; "at", `Float now
      ; "login_kept_here", `Bool (login_kept_here provider)
      ; ( "deleted"
        , `Assoc
            [ "refresh_token", `Bool had_refresh_token
            ; "tool_catalog", `Bool tools_removed
            ; "use_of_shared_login", `Bool detached.Keeper_identity_tools.left_a_shared_login
            ] )
      ; "cleared_env", Json_encode.string_list (Keeper_login_files.cleared_env_names ~provider ~account)
      ; "revocation", revocation_to_json revocation
      ]
  in
  let recorded = receipt "recorded" in
  match write_disconnect_receipt ~base_path ~keeper_name
          ~provider_id:provider.Provider.id ~account recorded with
  | Ok () -> Ok recorded
  | Error reason ->
      (* Local detachment and any provider request have already happened.
         An operator must not retry them to repair an audit file. *)
      Log.Server.warn "failed to record OAuth detachment for %s/%s: %s"
        keeper_name provider.Provider.id reason;
      Ok (receipt "unconfirmed")
;;

