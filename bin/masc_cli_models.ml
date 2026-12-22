module Answer = Server_model_answer
module Check = Server_model_check
module Connect = Masc.Models_connect_view
module Connection = Server_model_connection
module Names = Masc.Graphql_models
module Refusal = Server_refusal
module Remote = Masc_cli_runtime_config_remote
module Routes = Server_routes_http_routes_runtime_models
module Schema = Runtime_schema
module View = Masc.Models_view
module Wire = Runtime_models_wire
open Result.Syntax

let print json = print_endline (Yojson.Safe.to_string json)

(* A refusal is an answer too: the server's own words, or the same shape. *)
let refused refusal = Error (Refusal.to_json refusal)
let unavailable message = refused (Refusal.make Refusal.Code.Service_unavailable message)
let or_unavailable result = Result.fold ~ok:Result.ok ~error:unavailable result
let or_unread read = Result.fold ~ok:Result.ok ~error:(fun why -> refused (Answer.unread why)) read

let exit_code answer =
  match answer with
  | Ok () -> 0
  | Error json ->
    print json;
    1
;;

(* A request can hold a key, so it is neither typed nor an argument. *)
let private_request () =
  if Unix.isatty Unix.stdin
  then or_unread (Error "the request comes on a private pipe, as JSON")
  else Ok (In_channel.input_all stdin)
;;

(* RFC-0482 §3.2: the server that runs the workspace is the one writer. *)
let with_writer ~base_path ~port run =
  let* _ = or_unavailable (Runtime_model_catalog_boot.select_standalone ()) in
  let* base_path =
    match Unix.realpath base_path with
    | path -> Ok path
    | exception Unix.Unix_error (error, _, _) ->
      unavailable (Printf.sprintf "%s: %s" base_path (Unix.error_message error))
  in
  Remote.with_client (fun ~clock ->
    let* target = or_unavailable (Remote.find ~clock ~base_path ~port) in
    run ~clock ~base_path target)
;;

(* --- found --- *)

let text value : Yojson.Safe.t = `String value
let texts values : Yojson.Safe.t = `List (List.map text values)
let nullable json = Option.fold ~none:`Null ~some:json

let settings_of text =
  Runtime_toml.parse_string text
  |> Result.map_error (fun errors ->
    Runtime_config_error.to_diagnostic_text
      ~config_path:Config_dir_resolver.runtime_toml_filename
      (Toml_unparsable errors))
  |> or_unavailable
;;

(* The settings a new workspace starts with. *)
let first_settings () =
  Embedded_config.read Config_dir_resolver.runtime_toml_filename
  |> Option.to_result ~none:"this binary carries no runtime.toml"
  |> or_unavailable
  |> Fun.flip Result.bind settings_of
;;

let default_order (config : Schema.config) =
  Option.bind config.default_runtime_id (fun name ->
    List.find_opt
      (fun (order : Schema.order) -> String.equal order.id name)
      config.orders.declared)
;;

let steps_of (order : Schema.order) =
  List.map (fun (answered : Schema.answered_step) -> answered.step) order.steps
;;

(* The accounts the settings came with, while Keepers still call what they
   called then. Somebody who changed the order has decided. *)
let first_accounts ~first (config : Schema.config) (order : Schema.order) =
  match default_order first with
  | Some came when List.equal Schema.equal_order_step (steps_of came) (steps_of order) ->
    List.filter
      (fun account -> List.exists (Schema.equal_provider account) first.providers)
      config.providers
    |> List.map (fun (account : Schema.provider) -> account.id)
  | Some _ | None -> []
;;

(* The calls of the order in turn, each as the step to check its account by. *)
let calls_of (config : Schema.config) (order : Schema.order) =
  let is_on account =
    Schema.provider_of_id config account
    |> Option.fold ~none:false ~some:(fun (account : Schema.provider) -> account.enabled)
  in
  List.concat_map
    (fun ({ step; calls; start = _ } : Schema.answered_step) ->
       List.filter_map
         (fun ({ account; runtime_id = _ } : Schema.step_call) ->
            if is_on account
            then Some (Wire.step_to_yojson { step with accounts = Some [ account ] })
            else None)
         calls)
    order.steps
;;

let default_json ~first config : Yojson.Safe.t =
  match default_order config with
  | None -> `Null
  | Some order ->
    `Assoc
      [ "order", text order.id
      ; "contextLimit", nullable (fun tokens -> `Int tokens) order.max_context
      ; "steps", `List (List.map Wire.step_to_yojson (steps_of order))
      ; "calls", `List (calls_of config order)
      ; "firstAccounts", texts (first_accounts ~first config order)
      ]
;;

let account_json (account : Schema.provider) : Yojson.Safe.t =
  let address =
    match account.transport with
    | Http address -> text address
    | Cli (_ : string) -> `Null
  in
  `Assoc
    [ "name", text account.id
    ; "label", text account.display_name
    ; "service", text (Runtime_service.name (Schema.service_of_provider account))
    ; "home", nullable text account.account_home
    ; "address", address
    ]
;;

let found_json ({ service; source; account; login; same_login_as } : Connect.found)
  : Yojson.Safe.t
  =
  let kept_login, variable, server =
    match source with
    | Own_login -> `Null, `Null, []
    | Kept_login login -> text login, `Null, []
    | Environment variable -> `Null, text variable, []
    | Local_server { address; models } ->
      `Null, `Null, [ "address", text address; "models", Answer.listed models ]
  in
  `Assoc
    ([ "service", text (Runtime_service.name service.service)
     ; "label", text service.label
     ; "source", text (Names.source_name source)
     ; "keptLogin", kept_login
     ; "variable", variable
     ; ("login", nullable (fun login -> text (Runtime_account_email.to_string login)) login)
     ; "sameLoginAs", texts same_login_as
     ; "account", nullable text account
     ]
     @ server)
;;

let service_json (row : Connect.connectable) : Yojson.Safe.t =
  let suggested ({ model; effort } : Runtime_model_services.first_step) : Yojson.Safe.t =
    `Assoc
      [ "model", text model
      ; ("effort", nullable (fun effort -> text (Llm_provider.Reasoning_effort.to_string effort)) effort)
      ]
  in
  let command =
    match row.by with
    | Terminal command -> text command
    | Login | Key | Address | Nothing -> `Null
  in
  let variable =
    match Option.bind row.service Runtime_model_services.find with
    | Some { way = Key { variable; page = _; billing = _ }; _ } -> text variable
    | Some { way = Login | Open; _ } | None -> `Null
  in
  `Assoc
    [ "service", nullable (fun service -> text (Runtime_service.name service)) row.service
    ; "label", text row.label
    ; "billing", text (Names.billing_name row.billing)
    ; "by", text (Names.by_name row.by)
    ; "command", command
    ; "variable", variable
    ; "installed", nullable (fun installed -> `Bool installed) row.installed
    ; "page", nullable text row.page
    ; "connected", `Int row.connected
    ; "suggested", nullable suggested row.suggested
    ; ( "client"
      , Option.bind row.service Runtime_setup_login_client.official_client
        |> nullable (fun client -> text (Masc_cli_client_path.client_name client)) )
    ]
;;

let job_json ((job : Schema.exact_output_lane_decl), lacks) : Yojson.Safe.t =
  `Assoc
    [ "name", text (Schema.exact_lane_key job.owner)
    ; "followsDefault", `Bool (Schema.follows_default job)
    ; ("lacks", nullable (fun lack -> text (Names.job_lack_name lack)) lacks)
    ]
;;

let found base_path port =
  exit_code
    (with_writer ~base_path ~port (fun ~clock ~base_path target ->
       let* content, revision =
         match target with
         | Remote.Running_server server ->
           let+ { Remote.text; revision; path = _ } =
             or_unavailable (Remote.fetch ~clock server)
           in
           text, revision
         | No_server ->
           let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
           let+ observation =
             or_unavailable (Runtime.load_config_observation ~runtime_config_path:path ())
           in
           ( observation.source_text
           , Runtime.config_source_revision_to_string observation.source_revision )
       in
       let* config = settings_of content in
       let+ first = first_settings () in
       let here = Connect.load ~base_path config in
       let jobs = View.job_lacks config ~called:(Runtime.called_by_jobs config) in
       print
         (`Assoc
             [ "revision", text revision
             ; "default", default_json ~first config
             ; "accounts", `List (List.map account_json config.providers)
             ; "found", `List (List.map found_json here.found)
             ; "services", `List (List.map service_json here.services)
             ; "jobs", `List (List.map job_json jobs)
             ])))
;;

(* --- connect --- *)

let answered body =
  match Yojson.Safe.from_string body with
  | json -> Ok json
  | exception Yojson.Json_error detail ->
    unavailable ("The workspace server did not answer with JSON: " ^ detail)
;;

let connect base_path port =
  exit_code
    (let* body = private_request () in
     let* request = or_unread (Connection.request_of_body body) in
     with_writer ~base_path ~port (fun ~clock ~base_path target ->
       match target with
       | Remote.Running_server server ->
         let* status, answer =
           Remote.post_json
             ~clock
             server
             ~path:Routes.accounts_path
             (Yojson.Safe.from_string body)
           |> Result.map_error Remote.send_error_message
           |> or_unavailable
         in
         let* json = answered answer in
         if status = Httpun.Status.to_code `OK then Ok (print json) else Error json
       | No_server ->
         (match Connection.connect ~base_path ~actor:None request with
          | Error failure -> refused (Answer.not_connected failure)
          | Ok (edit, accounts) ->
            (* It says what a running server does not follow, and none runs. *)
            let edit = { edit with unapplied = [] } in
            Ok
              (print
                 (`Assoc
                     (Answer.saved ~warnings:[] edit
                      @ Answer.connected request.wanted edit accounts))))))
;;

(* --- check --- *)

let ready_to_ask ~base_path =
  match
    Runtime_account_access.publish_host_tool
      ~base_path
      ~config_dir:(Env_config_core.masc_config_dir_opt ())
  with
  | Error (first, rest) -> Error (first :: rest)
  | Ok () ->
    (* The question is a managed prompt, and the registry is filled only by a
       boot. A command does not own the runtime prompt directory, so it loads
       the prompts the way the probes do: this binary's own, unpacked into a
       private directory, then the overrides saved under [base_path]. *)
    Ok (Server_runtime_bootstrap.bootstrap_prompt_registry_from_binary ~base_path)
;;

let check base_path port =
  exit_code
    (let* body = private_request () in
     let* steps = or_unread (Check.steps_of_body body) in
     with_writer ~base_path ~port (fun ~clock ~base_path target ->
       match target with
       | Remote.Running_server server ->
         Remote.post_json_events
           ~clock
           server
           ~path:Routes.check_path
           (Yojson.Safe.from_string body)
           ~emit:print
         |> or_unavailable
       | No_server ->
         let* settings = or_unavailable (Check.settings ~base_path) in
         let* () =
           ready_to_ask ~base_path
           |> Result.map_error (String.concat "; ")
           |> or_unavailable
         in
         let+ env =
           Eio_context.get_env_opt ()
           |> Option.to_result ~none:"The command has no network to ask over."
           |> or_unavailable
         in
         Check.run ~env ~say:print settings steps))
;;

let cmd ~base_path ~port =
  let subcommand name doc run =
    Cmdliner.Cmd.v
      (Cmdliner.Cmd.info name ~doc)
      Cmdliner.Term.(const run $ base_path $ port)
  in
  Cmdliner.Cmd.group
    (Cmdliner.Cmd.info "models" ~doc:"Connect model accounts for masc setup, as JSON.")
    [ subcommand
        "found"
        "Print the logins, keys and model servers this computer has, every service an account \
         can be connected to, and what Keepers call now."
        found
    ; subcommand
        "connect"
        "Connect accounts and change the orders in one save. The request comes on standard \
         input."
        connect
    ; subcommand
        "check"
        "Ask each step of the request on standard input one short question, and print a line \
         for each answer."
        check
    ]
;;
