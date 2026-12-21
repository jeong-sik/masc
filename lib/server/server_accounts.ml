(* See the interface. *)

module Http = Http_server_eio
module M = Authz_boot_mode_read
module Table = Server_account_table

let ( let* ) = Result.bind
let ms_per_second = 1000.

type refusal =
  | Http_mode_refused of string
  | Access_change_ring_refused of string
  | Zone_not_opened of Authz_zone.open_error
  | Zone_not_trusted of Authz_zone.uncertain
  | Zone_not_multi_account of Authz_mode_state.t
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
  | Access_change_ring_refused reason -> reason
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
let health_server_name = Server_health_public.server_name
let health_account_mode = Masc_domain.account_mode_label Masc_domain.Multi_account

let health ~base_path (login : Login_routes.t) request reqd =
  Server_routes_http_runtime.multi_account_health_handler ~base_path ~login request reqd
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
  let not_ready ?extra_headers () =
    Http.Response.json_value
      ~status:`Service_unavailable
      ?extra_headers
      (`Assoc [ "ready", `Bool false ])
      reqd
  in
  if not (Eio.Promise.is_resolved engine)
  then not_ready ~extra_headers:Server_auth.not_initialized_headers ()
  else (
    match Authz_zone.read zone with
    | Ok (_ : Authz_zone.trusted) ->
      Http.Response.json_value (`Assoc [ "ready", `Bool true ]) reqd
    | Error (_ : Authz_zone.uncertain) -> not_ready ())
;;

(* The owner signs in using the server's OpenID client. The Keeper
   determines the app and team, both at start and after the exchange. *)
let slack_installation engine =
  let keeper_name = Authz_types.Engine_name.to_string engine in
  match Slack_apps.keeper_app ~keeper_name with
  | Some (Slack_app.Started (Open { bot; connected = _ })) when bot.bot_app_id <> "" ->
    Authz_types.Slack_team_id.of_string bot.team_id |> Result.to_option
    |> Option.map (fun team_id -> { Oidc_login_transaction.Slack_link.app_id = bot.bot_app_id; team_id })
  | Some (Slack_app.Started (Open _ | Closed _ | Verifying) | Not_started _) | None -> None
;;

let add_routes_of_people login ~slack ~sw ~env ~base_path ~observer_cursor router =
  router
  |> Server_login_http.add_routes login
  |> Server_login_http.add_slack_link_routes
       { Slack_link_routes.login; slack; installation = slack_installation; codes = Server_slack_link_codes.store }
  |> Server_login_http.add_slack_guest_routes (Server_login_http.slack_guest_routes login)
  |> Server_login_http.add_person_routes login ~sw ~env ~base_path ~observer_cursor
  |> Server_account_console.add_routes
;;

let register
      ?person_keeper_routes
      ?(dashboard_state = fun () -> None)
      ~sw
      ~transport_sw
      ~login
      ~slack
      ~env
      ~base_path
      ~engine
      zone
      router
  =
  let clock = Eio.Stdenv.clock env in
  let router =
    router
    |> Server_routes_http.add_routes_with_transport ~port:0 ~host:"" ~sw ~transport_sw ~clock
    |> Server_route.get Server_route.Always_public Server_health_paths.health (health ~base_path login)
    |> Server_route.Serving.get Server_route.Always_public Server_health_paths.liveness liveness
    |> Server_route.get
         Server_route.Always_public
         Server_health_paths.readiness
         (readiness ~engine zone)
    |> add_routes_of_people
         login
         ~slack
         ~sw
         ~env
         ~base_path
         ~observer_cursor:
           (Server_account_dashboard_bridge.observer_cursor ~engine_state:dashboard_state)
    |> Server_account_dashboard_bridge.add_routes
         ~sw
         ~clock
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

(* The ring of access changes that the zone fills for the Account activity tab.
   A size that the setting does not give, or a size below one, stops the boot
   here as well. *)
let access_change_ring () =
  match Env_config.Dashboard.access_change_ring_entries () with
  | capacity ->
    (match Authz_change_view.create ~capacity with
     | Ok ring -> Ok ring
     | Error `Capacity_not_positive ->
       Error
         (Access_change_ring_refused
            (Printf.sprintf
               "%s is %d, and it must be at least 1"
               Env_config.Dashboard.access_change_ring_entries_toml_key
               capacity)))
  | exception Env_config_core.Config_error reason -> Error (Access_change_ring_refused reason)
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

type keeper_migration_refusal =
  | Boot_check_refused of refusal
  | Invalid_definition of { path : string; detail : string }

let keeper_migration_refusal_to_string = function
  | Boot_check_refused refusal -> refusal_to_string refusal
  | Invalid_definition { path; detail } -> Printf.sprintf "%s: %s" path detail
;;

let keeper_definition_paths folder =
  let not_read detail = Error (Keeper_definitions_not_read { folder; detail }) in
  match Unix.stat folder with
  | exception Unix.Unix_error (Unix.ENOENT, (_ : string), (_ : string)) -> Ok []
  | exception Unix.Unix_error (error, (_ : string), (_ : string)) ->
    not_read (Unix.error_message error)
  | (_ : Unix.stats) ->
    (match Keeper_types_profile_toml.keeper_toml_files folder with
     | exception Sys_error detail -> not_read detail
     | Some files -> Ok files
     | None -> not_read "expected a directory")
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

(* A definition the authorization log does not name does not stop the boot:
   the engine admits each Keeper by its owner
   ([Runtime_account_access.engine_keeper_admission]) and does not start one
   it finds no owner for, and a Patchbay group does not count it. The folder
   is still listed. One the boot cannot read hides whether it holds a
   definition, and the engine would read it as holding none, so the boot
   stops instead of starting over an empty roster it cannot confirm. *)
let validate_keepers_for_boot ~base_path =
  let folder = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let* (_ : string list) = keeper_definition_paths folder in
  no_keeper_configuration_change ~base_path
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
    | Ok engine_name ->
      Ok
        (if Person_keeper_declaration.written_for_a_person contents
         then names
         else engine_name :: names)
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
    Printf.sprintf "no validated operator Keeper definition for %S" (Engine_name.to_string name)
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
      ?on_listening
      ?person_keeper_routes
      ?dashboard_state
      ~(start_engine : Runtime_account_access.published -> engine Eio.Promise.t)
      multi_account
  =
  let clock = Eio.Stdenv.clock env in
  let net = Eio.Stdenv.net env in
  let base_path = M.multi_account_base_path multi_account in
  let* http_mode = http_mode () in
  let* changes = access_change_ring () in
  let* zone =
    Result.map_error
      (fun error -> Zone_not_opened error)
      (Authz_zone.open_at_start
         ~now_ms:(fun () -> int_of_float (Eio.Time.now clock *. ms_per_second))
         ~changes:(Some changes)
         ~log_path:(Authz_log.path_of_base_path ~base_path)
         ~store_path:(M.multi_account_external_store multi_account))
  in
  let* (_ : Authz_state.t) = judged_again zone in
  let* () = validate_keepers_for_boot ~base_path in
  let log_login_refusal refusal =
    let provider, reason = Server_account_login.disabled_reason_of_refusal refusal in
    Log.Server.warn
      "multi-account login preflight refused: provider=%s reason=%s detail=%s"
      (Server_account_login.provider_name provider)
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
  let build_table ~transport_sw =
    Table.make
      (register
         ?person_keeper_routes
         ?dashboard_state
         ~sw
         ~transport_sw
         ~login
         ~slack:login_clients.Server_account_login.slack
         ~env
         ~base_path
         ~engine:engine_ready
         zone)
  in
  let initial_table = build_table ~transport_sw:sw in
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
  let bind_and_serve ~serving_sw ~reuse_initial_table ~isolate_serving_domain =
    let on_owner f =
      if isolate_serving_domain then Eio_context.run_on_owner_domain f else f ()
    in
    (* The port is bound here and accepted on in [serve], below. *)
    let* socket =
      Result.map_error
        (fun reason -> Listener_not_bound { host = config.host; port = config.port; reason })
        (Server_bootstrap_http.listen_socket_result ~sw:serving_sw ~net ~address config)
    in
    let https_listener =
      Server_bootstrap_http.listen_https_socket ~sw:serving_sw ~net ~address ~config https
    in
    (* The port of the TLS listener that bound, as the single-user server
       reads it: a configured port that did not bind is no trusted identity. *)
    let https_port =
      Option.map
        (fun ((listener : Server_bootstrap_http.https_listener), _socket) -> listener.https_port)
        https_listener
    in
    let table =
      if reuse_initial_table then initial_table
      else on_owner (fun () -> build_table ~transport_sw:serving_sw)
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
        Server_account_login.redirects_on_the_operator_base_url
          ~operator_base_url
          ~trust_policy
          login_clients
      with
      | Error refusal ->
        log_login_refusal refusal;
        Error (Login_client_refused refusal)
      | Ok Server_account_login.Compared_with_the_base_url -> Ok ()
      | Ok Server_account_login.No_base_url ->
        (match login_clients with
         | { Server_account_login.google = None; github = None; slack = None } -> ()
         | { Server_account_login.google = Some _; github = _; slack = _ }
         | { Server_account_login.google = None; github = Some _; slack = _ }
         | { Server_account_login.google = None; github = None; slack = Some _ } ->
           Log.Server.info
             "no base URL is set (%s): the redirect_uri of a client in config.json is not \
              compared with the address of this server"
             Env_config_core.http_base_url_setting);
        Ok ()
    in
    (match login_clients with
     | { Server_account_login.google = None; github = None; slack = None } ->
       Log.Server.warn
         "multi-account login preflight: provider=google status=disabled reason=%s \
          provider=github status=disabled reason=%s (the login routes answer 404 and nobody logs in)"
         (Server_account_login.disabled_reason_code Server_account_login.Not_configured)
         (Server_account_login.disabled_reason_code Server_account_login.Not_configured)
     | { Server_account_login.google = None; github = None; slack = Some _ } ->
       Log.Server.warn
         "multi-account login preflight: provider=google status=disabled reason=%s \
          provider=github status=disabled reason=%s (the login routes answer 404 and nobody logs in \
          with a provider; the slack client links a Slack account to a person who signed in, and \
          signs nobody in)"
         (Server_account_login.disabled_reason_code Server_account_login.Not_configured)
         (Server_account_login.disabled_reason_code Server_account_login.Not_configured)
     | { Server_account_login.google = None; github = Some _; slack = _ } ->
       Log.Server.info
         "multi-account login preflight: provider=google status=disabled reason=%s provider=github \
          status=enabled"
         (Server_account_login.disabled_reason_code Server_account_login.Not_configured)
     | { Server_account_login.google = Some _; github = None; slack = _ } ->
       Log.Server.info
         "multi-account login preflight: provider=google status=enabled provider=github \
          status=disabled reason=%s"
         (Server_account_login.disabled_reason_code Server_account_login.Not_configured)
     | { Server_account_login.google = Some _; github = Some _; slack = _ } ->
       Log.Server.info
         "multi-account login preflight: provider=google status=enabled provider=github \
          status=enabled");
    (match login_clients with
     | { Server_account_login.google = None; github = None; slack = None } -> ()
     | { Server_account_login.google = Some _; github = _; slack = _ }
     | { Server_account_login.google = None; github = Some _; slack = _ }
     | { Server_account_login.google = None; github = None; slack = Some _ } ->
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
             ~withdraw_with:(Eio.Switch.on_release serving_sw))
    in
    let* access =
      on_owner (fun () ->
        Result.map_error
          (fun error -> Access_not_published error)
          (Runtime_account_access.publish
             (Runtime_account_access.Multi_account
                { zone; base_path; now = (fun () -> Eio.Time.now clock) })))
    in
    (* Nothing below refuses: a boot that stops records no port and leaves no
       fiber behind. *)
    on_owner (fun () ->
      Eio_context.set_env env;
      Eio_context.set_switch sw;
      let engine = start_engine access in
      Eio.Fiber.fork ~sw (fun () ->
        let (_ : engine) = Eio.Promise.await engine in
        Eio.Promise.resolve engine_became_ready ());
      record_port ~base_path config;
      Rate_limit.start_global_cleanup_loop ~sw ~clock;
      Server_stopped_work.start ~sw ~env ~zone ~base_path;
      Log.Server.info
        "the account server of the multi-account installation listens on %s:%d (https port %s); it \
         serves the %d route(s) of its unified table"
        config.host
        config.port
        (match https_port with
         | Some port -> string_of_int port
         | None -> "off")
        (Table.route_count table);
      (* Both listeners are bound and the port is recorded: the listening
         line names the address a client reaches. *)
      Option.iter
        (fun on_listening ->
          on_listening ~config ~https:(Option.map fst https_listener))
        on_listening;
      List.iter
        (fun line -> Log.Server.warn "%s" line)
        (Server_person_integrations.start_lines ~base_path);
      Option.iter (fun on_ready -> on_ready ()) on_ready);
    serve ~sw:serving_sw ~clock ~http_mode ~config ~socket ~https_listener ~trust_policy table;
    Ok ()
  in
  if Env_config.Transport.serving_domain_enabled () then (
    Log.Server.info
      "HTTP serving domain isolation enabled (RFC-0204 Phase 3): accept loop isolated on dedicated domain";
    let domain_mgr = Eio.Stdenv.domain_mgr env in
    let mono_clock = Eio.Stdenv.mono_clock env in
    Eio_context.set_switch sw;
    Eio.Domain_manager.run (Minor_heap.domain_mgr Minor_heap.Tuned domain_mgr) (fun () ->
      Eio.Switch.run (fun serving_sw ->
        Eio.Fiber.fork_daemon ~sw:serving_sw (fun () ->
          Eio.Switch.run (fun probe_sw ->
            Scheduler_lag.start ~sw:probe_sw ~mono_clock Scheduler_lag.serving);
          `Stop_daemon);
        Eio_context.with_turn_switch serving_sw (fun () ->
          bind_and_serve
            ~serving_sw
            ~reuse_initial_table:false
            ~isolate_serving_domain:true))))
  else
    bind_and_serve
      ~serving_sw:sw
      ~reuse_initial_table:true
      ~isolate_serving_domain:false
;;
