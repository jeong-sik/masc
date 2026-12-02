(* See the interface. *)

module Http = Http_server_eio
module M = Authz_boot_mode_read
module Table = Server_account_table

let ( let* ) = Result.bind
let ms_per_second = 1000.

type refusal =
  | Http_mode_refused of string
  | Zone_not_opened of Authz_zone.open_error
  | Zone_not_trusted of Authz_zone.uncertain
  | Zone_not_multi_account of Authz_mode_state.t
  | Keeper_definitions_not_named of
      { folder : string
      ; files : string * string list
      }
  | Keeper_definitions_not_read of
      { folder : string
      ; detail : string
      }
  | Keeper_configuration_change_left of { journal : string }
  | Keeper_configuration_journal_not_read of
      { journal : string
      ; detail : string
      }
  | Login_client_refused of Server_account_login.refusal
  | Shared_source_refused of Shared_source.refusal
  | Route_of_another_kind of Table.refusal
  | Https_listener_refused of string
  | Listener_not_bound of
      { host : string
      ; port : int
      ; reason : string
      }
  | Trust_policy_refused of Server_request_authority.trust_policy_error
  | Port_not_announced of Server_startup_takeover.base_path_lock_rejection
  | Access_not_published of Runtime_account_access.publish_error

let refusal_to_string = function
  | Http_mode_refused reason -> reason
  | Zone_not_opened error ->
    "the authorization zone is not opened: " ^ Authz_zone.open_error_to_string error
  | Zone_not_trusted uncertain ->
    "the authorization zone changed since the boot judged it, and cannot be trusted \
     (AuthorizationUncertain): "
    ^ Authz_zone.uncertain_detail uncertain
  | Zone_not_multi_account mode ->
    Printf.sprintf
      "the authorization log changed since the boot judged it Multi_account: its mode is now %s"
      (Authz_mode_state.to_string mode)
  | Keeper_definitions_not_named { folder; files = first, rest } ->
    Printf.sprintf
      "%s holds definitions the authorization log does not name as person Keepers: %s. A multi-account \
       installation currently runs person Keepers, and its boot stops while these files \
       are in the folder"
      folder
      (String.concat ", " (first :: rest))
  | Keeper_definitions_not_read { folder; detail } ->
    Printf.sprintf "the folder of Keeper definitions %s cannot be read: %s" folder detail
  | Keeper_configuration_change_left { journal } ->
    Printf.sprintf
      "%s records a change of a Keeper configuration that did not finish. From a journal \
       that decodes and whose Keeper name and paths fit this installation, the engine would \
       roll the change back, writing or removing a Keeper definition the authorization log \
       does not name. It would not start on any other journal, nor when the rollback fails, \
       possibly after part of it. Removing the journal leaves the Keeper definition and \
       runtime.toml as they are"
      journal
  | Keeper_configuration_journal_not_read { journal; detail } ->
    Printf.sprintf "the Keeper configuration journal %s cannot be read: %s" journal detail
  | Login_client_refused refusal -> Server_account_login.refusal_to_string refusal
  | Shared_source_refused refusal -> Shared_source.refusal_to_string refusal
  | Route_of_another_kind refusal -> Table.refusal_to_string refusal
  | Https_listener_refused reason -> "HTTPS listener: " ^ reason
  | Listener_not_bound { host; port; reason } ->
    Printf.sprintf "%s:%d is not listened on: %s" host port reason
  | Trust_policy_refused error -> Server_request_authority.trust_policy_error_to_string error
  | Port_not_announced rejection ->
    "the port is not announced to the host, so no command could replace this server: "
    ^ Server_startup_takeover.base_path_lock_rejection_to_string rejection
  | Access_not_published error -> Runtime_account_access.publish_error_to_string error
;;

(* The release version and the mode, and nothing of the host or the
   workspace: the answer goes to anyone who reaches the listener.
   [Build_identity.to_yojson] is not part of it, because it carries the path
   of the executable and of its checkout, the commit, and when the process
   started. The server name and the two shared field names are those of
   [Server_health_public]; the mode is this server's own key, which the
   single-user public probe never carries. *)
let health_server_field = Server_health_public.server_field
let health_version_field = Server_health_public.version_field
let health_account_mode_field = "account_mode"
let health_auth_methods_field = Server_health_public.auth_methods_field
let health_server_name = Server_health_public.server_name
let health_account_mode = Masc_domain.account_mode_label Masc_domain.Multi_account

let health ~base_path (login : Login_routes.t) (_ : Httpun.Request.t) reqd =
  let auth_methods =
    Server_health_public.auth_methods_to_json
      { Server_health_public.google = Option.is_some login.google
      ; github = Option.is_some login.github
      ; local_operator = Login_routes.local_operator_available login ~base_path
      ; dev_token = false
      }
  in
  Http.Response.json_value
    (`Assoc
       [ health_server_field, `String health_server_name
       ; health_version_field, `String Build_version.current
       ; health_account_mode_field, `String health_account_mode
       ; health_auth_methods_field, auth_methods
       ])
    reqd
;;

(* The release version in an answer of [health], for a command line that
   names the server it is about to replace. Any other body is [None]. *)
let health_version body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> None
  | `Assoc fields ->
    (match
       ( List.assoc_opt health_server_field fields
       , List.assoc_opt health_account_mode_field fields
       , List.assoc_opt health_version_field fields )
     with
     | Some (`String server), Some (`String mode), Some (`String version)
       when String.equal server health_server_name && String.equal mode health_account_mode ->
       Some version
     | _ -> None)
  | _ -> None
;;

(* The listener answers. Nothing of the process or of the host. *)
let liveness (_ : Httpun.Request.t) reqd =
  Http.Response.json_value (`Assoc [ "live", `Bool true ]) reqd
;;

(* Ready once the engine is ready and while a decision can rest on the zone.
   An engine that fails before it is ready ends the process
   ([Server_runtime_bootstrap.start_engine]), so a ready answer before it
   would name a server that may still end, and [masc restart] takes that
   answer for a replacement that serves. Without the zone every route of a
   person that reads it is a 503 ([Login_routes.zone_uncertain]); the home
   and invitation pages do not read it. The reason names paths
   of the server, so the probe says only that the server is not ready. *)
let readiness ~engine zone (_ : Httpun.Request.t) reqd =
  let not_ready () =
    Http.Response.json_value
      ~status:`Service_unavailable
      (`Assoc [ "ready", `Bool false ])
      reqd
  in
  if not (Eio.Promise.is_resolved engine)
  then not_ready ()
  else (
    match Authz_zone.read zone with
    | Ok (_ : Authz_zone.trusted) ->
      Http.Response.json_value (`Assoc [ "ready", `Bool true ]) reqd
    | Error (_ : Authz_zone.uncertain) -> not_ready ())
;;

let add_routes_of_people ~shared_source login ~env ~base_path router =
  router
  |> Server_login_http.add_routes
       ~reads_shared_source:(Option.is_some shared_source)
       login
  |> Server_login_http.add_person_routes login ~env ~base_path
  |> Server_account_console.add_routes
;;

let register
      ?person_keeper_routes
      ?(dashboard_state = fun () -> None)
      ~shared_source
      ~sw
      ~login
      ~env
      ~base_path
      ~engine
      zone
      router
  =
  let router =
    router
    |> Server_route.get Server_route.Always_public Server_health_paths.health (health ~base_path login)
    |> Server_route.get Server_route.Always_public Server_health_paths.liveness liveness
    |> Server_route.get
         Server_route.Always_public
         Server_health_paths.readiness
         (readiness ~engine zone)
    |> add_routes_of_people ~shared_source login ~env ~base_path
    |> Server_account_dashboard_bridge.add_routes
         ~shared_source
         ~sw
         ~clock:(Eio.Stdenv.clock env)
         ~login
         ~engine_state:dashboard_state
  in
  (* The routes whose subject is a Keeper of the engine are added by the layer
     that holds the engine: the caller supplies [person_keeper_routes], so this
     module composes them without naming [Mcp_server.server_state]. *)
  match person_keeper_routes with
  | None -> router
  | Some add -> add ~base_path router
;;

(* A value of the HTTP mode that is not in its vocabulary stops the boot here,
   before [run] opens a file or binds a port. *)
let http_mode () =
  match Env_config.Transport.configure_h2_from_env () with
  | mode -> Ok mode
  | exception Env_config_core.Config_error reason -> Error (Http_mode_refused reason)
;;

(* The zone that is served is the one the boot judged. The judgment read the
   files and the zone read them again when it opened: a file that changed
   between the two leaves a zone that cannot be trusted, or a log in another
   mode, and the boot stops. The install record and config.json are not read
   again: the zone is opened over the store path the judgment read, and the
   mode is the mode of the log. *)
let judged_again zone =
  match Authz_zone.read zone with
  | Error uncertain -> Error (Zone_not_trusted uncertain)
  | Ok trusted ->
    let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
    (match state.Authz_state.mode with
     | Authz_mode_state.Multi_account (_ : Authz_types.Workspace_id.t) -> Ok state
     | (Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t))
       as mode -> Error (Zone_not_multi_account mode))
;;

let keeper_definition_paths folder =
  let not_read detail = Error (Keeper_definitions_not_read { folder; detail }) in
  match Unix.stat folder with
  | exception Unix.Unix_error (Unix.ENOENT, (_ : string), (_ : string)) -> Ok []
  | exception Unix.Unix_error (error, (_ : string), (_ : string)) ->
    not_read (Unix.error_message error)
  | (_ : Unix.stats) ->
    (match Keeper_types_profile_toml_io.keeper_toml_files folder with
     | exception Sys_error detail -> not_read detail
     | Some files -> Ok files
     | None -> not_read "expected a directory")
;;

(* Every TOML under keepers/ must be registered in authz.jsonl either as a
   Person Keeper or as an Operator Keeper (#55931). Unregistered TOMLs on an
   already-bootstrapped workspace stay fail-closed. *)
let no_keeper_definition ~base_path ~(authz_state : Authz_state.t) =
  let folder = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let* paths = keeper_definition_paths folder in
  let named path =
    match Filename.chop_suffix_opt ~suffix:".toml" (Filename.basename path) with
    | None -> false
    | Some name ->
      (match Authz_keeper_state.engine_owner authz_state.Authz_state.keepers name with
       | Some (Authz_keeper_state.Person _) | Some Authz_keeper_state.Operator -> true
       | None -> false)
  in
  match List.filter (fun path -> not (named path)) paths |> List.map Filename.basename with
  | [] -> Ok ()
  | first :: rest -> Error (Keeper_definitions_not_named { folder; files = first, rest })
;;

(* The journal of a change of a Keeper configuration that did not finish.
   After this check, the first step of the engine rolls the change back when
   the journal decodes and passes its target check: it writes the definition
   the journal recorded, or removes the one the change wrote
   ([Keeper_config_journal.recover_interrupted]). On any other journal, or
   when the rollback fails, the engine does not start. So the boot stops on
   a journal whichever process left it, without reading it. *)
let no_keeper_configuration_change ~base_path =
  let journal = Keeper_config_journal.journal_path_for_base_path ~base_path in
  match Unix.lstat journal with
  | exception Unix.Unix_error (Unix.ENOENT, (_ : string), (_ : string)) -> Ok ()
  | exception Unix.Unix_error (error, (_ : string), (_ : string)) ->
    Error (Keeper_configuration_journal_not_read { journal; detail = Unix.error_message error })
  | (_ : Unix.stats) -> Error (Keeper_configuration_change_left { journal })
;;

type keeper_migration_refusal =
  | Boot_check_refused of refusal
  | Invalid_definition of { path : string; detail : string }

let keeper_migration_refusal_to_string = function
  | Boot_check_refused refusal -> refusal_to_string refusal
  | Invalid_definition { path; detail } -> Printf.sprintf "%s: %s" path detail
;;

let preflight_operator_keepers ~base_path =
  let boot_check result = Result.map_error (fun refusal -> Boot_check_refused refusal) result in
  let* () = boot_check (no_keeper_configuration_change ~base_path) in
  let folder = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let* paths = boot_check (keeper_definition_paths folder) in
  let read names path =
    let* names = names in
    let invalid detail = Error (Invalid_definition { path; detail }) in
    let* () =
      match Unix.stat path with
      | exception Unix.Unix_error (error, (_ : string), (_ : string)) ->
        invalid (Unix.error_message error)
      | stats ->
        if stats.Unix.st_kind = Unix.S_REG then Ok () else invalid "expected a regular TOML file"
    in
    let* contents =
      match Fs_compat.load_file path with
      | contents -> Ok contents
      | exception Sys_error detail -> invalid detail
    in
    let* (_ : Keeper_types_profile.keeper_profile_defaults) =
      Keeper_types_profile.materialization_defaults_of_content ~path contents
      |> Result.map_error (fun error ->
        Invalid_definition
          { path; detail = Keeper_types_profile.keeper_toml_load_error_to_string error })
    in
    let name = Filename.remove_extension (Filename.basename path) in
    match Authz_types.Engine_name.of_string name with
    | Ok engine_name -> Ok (engine_name :: names)
    | Error error -> invalid (Authz_id.error_to_string error)
  in
  Result.map List.rev (List.fold_left read (Ok []) paths)
;;

type operator_registration =
  | Registered of Authz_types.Engine_name.t
  | Already_registered of Authz_types.Engine_name.t

type operator_registration_error =
  | Migration_preflight_refused of keeper_migration_refusal
  | Registration_zone_refused of refusal
  | Definition_not_found of Authz_types.Engine_name.t
  | Name_owned_by_person of Authz_types.Engine_name.t
  | Registration_body_refused of Authz_body.error
  | Registration_write_failed of
      { engine_name : Authz_types.Engine_name.t
      ; registered_before_failure : Authz_types.Engine_name.t list
      ; error : Authz_zone.error
      }

module Engine_name = Authz_types.Engine_name
module Engine_name_set = Set.Make (Engine_name)

let operator_registration_error_to_string = function
  | Migration_preflight_refused error -> keeper_migration_refusal_to_string error
  | Registration_zone_refused error -> refusal_to_string error
  | Definition_not_found name ->
    Printf.sprintf "no validated Keeper definition for %S" (Engine_name.to_string name)
  | Name_owned_by_person name ->
    Printf.sprintf "Keeper engine name %S already belongs to a user" (Engine_name.to_string name)
  | Registration_body_refused error -> Authz_body.error_to_string error
  | Registration_write_failed { engine_name; registered_before_failure; error } ->
    let earlier_names =
      String.concat ", " (List.map (fun name -> Printf.sprintf "%S" (Engine_name.to_string name))
                            registered_before_failure)
    in
    Printf.sprintf
      "stopped while registering %S. Earlier confirmed registrations: [%s]. %s"
      (Engine_name.to_string engine_name)
      earlier_names
      (Authz_zone.error_detail error)
;;

let register_operator_keepers ~base_path ~zone names =
  let* state = Result.map_error (fun error -> Registration_zone_refused error) (judged_again zone) in
  let* definitions =
    Result.map_error
      (fun error -> Migration_preflight_refused error)
      (preflight_operator_keepers ~base_path)
  in
  let definitions = Engine_name_set.of_list definitions in
  let check name =
    if not (Engine_name_set.mem name definitions)
    then Error (Definition_not_found name)
    else (
      match Authz_keeper_state.engine_owner state.Authz_state.keepers (Engine_name.to_string name) with
      | Some (Authz_keeper_state.Person _) -> Error (Name_owned_by_person name)
      | Some Authz_keeper_state.Operator -> Ok (name, None)
      | None ->
        let event = Authz_keeper_event.Operator_registered name in
        let* body =
          Result.map_error
            (fun error -> Registration_body_refused error)
            (Authz_keeper_event.to_body event)
        in
        let draft =
          { Authz_zone.author = Authz_records.Author.Local_operator
          ; kind = Authz_keeper_event.record_kind event
          ; body
          }
        in
        Ok (name, Some draft))
  in
  let rec plan checked = function
    | [] -> Ok (List.rev checked)
    | name :: rest ->
      let* entry = check name in
      plan (entry :: checked) rest
  in
  let rec write results = function
    | [] -> Ok (List.rev results)
    | (name, None) :: rest ->
      write (Already_registered name :: results) rest
    | (name, Some draft) :: rest ->
      (match Authz_zone.commit zone draft with
       | Ok (_ : Authz_zone.committed) ->
         write (Registered name :: results) rest
       | Error error ->
         let registered_before_failure =
           List.fold_left
             (fun names -> function
                | Registered name -> name :: names
                | Already_registered _ -> names)
             [] results
         in
         Error (Registration_write_failed { engine_name = name; registered_before_failure; error }))
  in
  let* checked = plan [] (List.sort_uniq Engine_name.compare names) in
  write [] checked
;;

(* The port the CLI of the workspace reads when none is given
   ([Workspace_connection.resolve]): what was asked for, not a readiness. *)
let record_port ~base_path (config : Http.config) =
  match Workspace_connection.port config.port with
  | Error error -> Log.Server.warn "%s" (Workspace_connection.error_message error)
  | Ok port ->
    (match Workspace_connection.save ~base_path ~port with
     | Ok () -> ()
     | Error error -> Log.Server.warn "%s" (Workspace_connection.error_message error))
;;

let serve ~sw ~clock ~http_mode ~(config : Http.config) ~socket ~https_listener ~trust_policy table =
  let request_handler = Server_http_ingress.http1_table_handler ~trust_policy table in
  let h2_request_handler = Server_h2_gateway.make_table_request_handler ~trust_policy ~table in
  let h2_error_handler = Server_h2_gateway.make_error_handler () in
  Option.iter
    (fun ((https : Server_bootstrap_http.https_listener), https_socket) ->
      Eio.Fiber.fork ~sw (fun () ->
        Server_bootstrap_http.serve_tls
          ~sw
          ~clock
          ~socket:https_socket
          ~addr_label:(Printf.sprintf "%s:%d" config.host https.https_port)
          ~tls:https.tls
          ~request_handler
          ~h2_request_handler
          ~h2_error_handler))
    https_listener;
  let addr_label = Printf.sprintf "%s:%d" config.host config.port in
  match http_mode with
  | Env_config.Transport.H2_only ->
    Server_bootstrap_http.serve_h2 ~sw ~clock ~socket ~addr_label ~h2_request_handler ~h2_error_handler
  | Env_config.Transport.H1_only ->
    Server_bootstrap_http.serve ~sw ~clock ~socket ~addr_label ~request_handler
  | Env_config.Transport.Auto ->
    Server_bootstrap_http.serve_auto
      ~sw
      ~clock
      ~socket
      ~addr_label
      ~request_handler
      ~h2_request_handler
      ~h2_error_handler
;;

let run
      (type engine)
      ~sw
      ~env
      ~address
      ~port
      ~lease
      ?on_ready
      ?person_keeper_routes
      ?dashboard_state
      ~(start_engine : Runtime_account_access.published -> engine Eio.Promise.t)
      multi_account
  =
  let clock = Eio.Stdenv.clock env in
  let net = Eio.Stdenv.net env in
  let base_path = M.multi_account_base_path multi_account in
  let* http_mode = http_mode () in
  let* zone =
    Result.map_error
      (fun error -> Zone_not_opened error)
      (Authz_zone.open_at_start
         ~now_ms:(fun () -> int_of_float (Eio.Time.now clock *. ms_per_second))
         ~log_path:(Authz_log.path_of_base_path ~base_path)
         ~store_path:(M.multi_account_external_store multi_account))
  in
  let* authz_state = judged_again zone in
  let* () = no_keeper_definition ~base_path ~authz_state in
  let* () = no_keeper_configuration_change ~base_path in
  let log_login_refusal refusal =
    let provider, reason = Server_account_login.disabled_reason_of_refusal refusal in
    let provider_name =
      match provider with
      | Login_routes.Google -> "google"
      | Login_routes.Github -> "github"
    in
    Log.Server.warn
      "multi-account login preflight refused: provider=%s reason=%s detail=%s"
      provider_name
      (Server_account_login.disabled_reason_code reason)
      (Server_account_login.disabled_reason_detail reason)
  in
  let* login_clients =
    match
      Server_account_login.clients_of_config
        ~getenv:Sys.getenv_opt
        (M.multi_account_login_clients multi_account)
    with
    | Ok clients -> Ok clients
    | Error refusal ->
      log_login_refusal refusal;
      Error (Login_client_refused refusal)
  in
  let* shared_source =
    match M.multi_account_shared_source multi_account with
    | None -> Ok None
    | Some declared ->
      (match Shared_source.of_config declared with
       | Ok source ->
         Log.Server.info
           "the account server shows the shared records of the installation at %s, and no \
            Board, wiki page, published artifact or attachment of its own base path"
           (Shared_source.origin_to_string source);
         Ok (Some source)
       | Error refusal -> Error (Shared_source_refused refusal))
  in
  let login = Server_account_login.routes ~clock ~zone login_clients in
  (* Said once, here: the page that stands in for the console names no reason
     to the browser, and the route is open to everyone, so a request does not
     write the log. *)
  (match Server_account_console.unreadable () with
   | None -> ()
   | Some reason ->
     Log.Server.warn "%s answers 503: %s" Server_account_console.dashboard_path reason);
  (* The probe of readiness is in the table, and the engine starts only once
     the access is published, below. So the probe reads this promise, which
     is resolved when the one of the engine is. *)
  let engine_ready, engine_became_ready = Eio.Promise.create () in
  let* table =
    Result.map_error
      (fun refusal -> Route_of_another_kind refusal)
      (Table.checked
         (register
            ?person_keeper_routes
            ?dashboard_state
            ~shared_source
            ~sw
            ~login
            ~env
            ~base_path
            ~engine:engine_ready
            zone))
  in
  (* Read before [make_http_config], which writes the address the listener
     binds into this variable when the operator left it unset: after it, a
     base URL of the operator and that address read the same. *)
  let operator_base_url = Env_config_core.masc_http_base_url_opt () in
  let config = Server_bootstrap_http.make_http_config ~address ~port in
  let* https =
    Result.map_error
      (fun reason -> Https_listener_refused reason)
      (Server_bootstrap_http.https_listener_of_env ~base_path ~bind_host:config.host)
  in
  (* The port is bound here and accepted on in [serve], below. *)
  let* socket =
    Result.map_error
      (fun reason -> Listener_not_bound { host = config.host; port = config.port; reason })
      (Server_bootstrap_http.listen_socket_result ~sw ~net ~address config)
  in
  let https_listener =
    Server_bootstrap_http.listen_https_socket ~sw ~net ~address ~config https
  in
  (* The port of the TLS listener that bound, as the single-user server
     reads it: a configured port that did not bind is no trusted identity. *)
  let https_port =
    Option.map
      (fun ((listener : Server_bootstrap_http.https_listener), _socket) -> listener.https_port)
      https_listener
  in
  let* trust_policy =
    Result.map_error
      (fun error -> Trust_policy_refused error)
      (Server_request_authority.make_trust_policy
         ~bind_host:config.host
         ~bind_port:config.port
         ~https_port
         ~explicit_base_url:(Env_config_core.masc_http_base_url_opt ()))
  in
  let* () =
    match
      Server_account_login.redirects_on_the_server
        ~base_url:
          (* [make_http_config] keeps a base URL that is set, so the
             identity the policy projects is the operator's. *)
          (Option.map
             (fun (_ : string) -> Server_request_authority.projection_context trust_policy)
             operator_base_url)
        login_clients
    with
    | Error refusal ->
      log_login_refusal refusal;
      Error (Login_client_refused refusal)
    | Ok Server_account_login.Compared_with_the_base_url -> Ok ()
    | Ok Server_account_login.No_base_url ->
      (match login_clients with
       | { Server_account_login.google = None; github = None } -> ()
       | { Server_account_login.google = Some _; github = Some _ | None }
       | { Server_account_login.google = None; github = Some _ } ->
         Log.Server.info
           "no base URL is set (%s): the redirect_uri of a login client is not compared with \
            the address of this server"
           Env_config_core.http_base_url_setting_names);
      Ok ()
  in
  (match login_clients with
   | { Server_account_login.google = None; github = None } ->
     Log.Server.warn
       "multi-account login preflight: provider=google status=disabled reason=%s \
        provider=github status=disabled reason=%s (the login routes answer 404 and nobody logs in)"
       (Server_account_login.disabled_reason_code Server_account_login.Not_configured)
       (Server_account_login.disabled_reason_code Server_account_login.Not_configured)
   | { Server_account_login.google = None; github = Some _ } ->
     Log.Server.info
       "multi-account login preflight: provider=google status=disabled reason=%s provider=github \
        status=enabled"
       (Server_account_login.disabled_reason_code Server_account_login.Not_configured)
   | { Server_account_login.google = Some _; github = None } ->
     Log.Server.info
       "multi-account login preflight: provider=google status=enabled provider=github \
        status=disabled reason=%s"
       (Server_account_login.disabled_reason_code Server_account_login.Not_configured)
   | { Server_account_login.google = Some _; github = Some _ } ->
     Log.Server.info
       "multi-account login preflight: provider=google status=enabled provider=github \
        status=enabled");
  (match login_clients with
   | { Server_account_login.google = None; github = None } -> ()
   | { Server_account_login.google = Some _; github = Some _ | None }
   | { Server_account_login.google = None; github = Some _ } ->
     let transport =
       Server_request_authority.projection_context trust_policy
       |> Server_login_http.cookie_transport_of_authority
     in
     (match Authz_browser_request.cookie_transport_warning transport with
      | None -> ()
      | Some warning ->
        Log.Server.warn
          "multi-account login cookie transport=%s: %s"
          (Authz_browser_request.cookie_transport_code transport)
          warning));
  (* The host reads the port of this server from the kernel
     ([Server_startup_takeover.announce_account_server]). The probes say
     nothing of the workspace, so [masc restart] stops only an owner that
     announces the port it was asked about, and takes a replacement for
     ready only once it announces. A server that cannot announce could not
     be replaced by a command, so its boot stops.

     Only a socket that a command line reaches at the loopback origin is
     announced. A server bound elsewhere serves without an announcement:
     commands on this host dial 127.0.0.1 and could reach another process
     there. [sw] owns [socket], so the withdrawal registered on it runs
     before the socket closes.

     It comes after every check that can stop a boot: a command that reads
     the announcement reads a server that goes on to serve. The one step
     after it that can refuse is the publication, which refuses a process
     that published before, and a boot publishes once. *)
  let* () =
    match Server_startup_takeover.loopback_listener ~address ~port:config.port with
    | Error unreached ->
      Log.Server.warn
        "the port of the account server is not announced to the host (%s): a command line \
         on this host finds no server for this workspace"
        (Server_startup_takeover.loopback_unreached_to_string unreached);
      Ok ()
    | Ok listener ->
      Result.map_error
        (fun rejection -> Port_not_announced rejection)
        (Server_startup_takeover.announce_account_server
           lease
           listener
           ~withdraw_with:(Eio.Switch.on_release sw))
  in
  let* access =
    Result.map_error
      (fun error -> Access_not_published error)
      (Runtime_account_access.publish
         (Runtime_account_access.Multi_account
            { zone; base_path; now = (fun () -> Eio.Time.now clock) }))
  in
  (* Nothing below refuses: a boot that stops records no port and leaves no
     fiber behind. *)
  (* A login reaches its provider over [Masc_http_client], which makes its
     connections from the environment and under the switch of the process
     ([Eio_context]). The single-user boot sets the two in its owner state.
     The engine below sets them again when it builds its own, and a login
     does not wait for it. *)
  Eio_context.set_env env;
  Eio_context.set_switch sw;
  (* The engine starts on the access published above, in a fiber
     ([Server_runtime_bootstrap.start_engine]). The boot does not wait for
     it: the routes serve while it initializes. The fiber below resolves the
     promise the probe of readiness reads once the engine is ready. *)
  let engine = start_engine access in
  Eio.Fiber.fork ~sw (fun () ->
    let (_ : engine) = Eio.Promise.await engine in
    Eio.Promise.resolve engine_became_ready ());
  record_port ~base_path config;
  Rate_limit.start_global_cleanup_loop ~sw ~clock;
  (* What a stopped server left ends beside the routes. The access is
     published above. *)
  Server_stopped_work.start ~sw ~env ~zone ~base_path;
  Log.Server.info
    "the account server of the multi-account installation listens on %s:%d (https port %s); it \
     serves the %d route(s) of its own table, and no route that reads the credentials of a \
     single user"
    config.host
    config.port
    (match https_port with
     | Some port -> string_of_int port
     | None -> "off")
    (Table.route_count table);
  (* Said once, here, for the operator: which providers offer people no model
     to check. The access is published, which the calls of a provider are
     read from. The routes read runtime.toml again at each request, so an
     edit after the start is not said here. *)
  List.iter
    (fun line -> Log.Server.warn "%s" line)
    (Server_person_integrations.start_lines ~base_path);
  Option.iter (fun on_ready -> on_ready ()) on_ready;
  serve ~sw ~clock ~http_mode ~config ~socket ~https_listener ~trust_policy table;
  Ok ()
;;
