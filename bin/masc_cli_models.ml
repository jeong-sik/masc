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
let with_workspace ?(find = Remote.find) ~base_path ~port run =
  let* _ = or_unavailable (Runtime_model_catalog_boot.select_standalone ()) in
  let* base_path =
    match Unix.realpath base_path with
    | path -> Ok path
    | exception Unix.Unix_error (error, _, _) ->
      unavailable (Printf.sprintf "%s: %s" base_path (Unix.error_message error))
  in
  Remote.with_client (fun ~clock ->
    let* target = or_unavailable (find ~clock ~base_path ~port) in
    run ~clock ~base_path target)
;;

let answered body =
  match Yojson.Safe.from_string body with
  | json -> Ok json
  | exception Yojson.Json_error detail ->
    unavailable ("The workspace server did not answer with JSON: " ^ detail)
;;

(* The request as it came, and what the running server says to it. *)
let relay ~clock server ~path body =
  let* status, answer =
    Remote.post_json ~clock server ~path (Yojson.Safe.from_string body)
    |> Result.map_error Remote.send_error_message
    |> or_unavailable
  in
  let* json = answered answer in
  if status = Httpun.Status.to_code `OK then Ok (print json) else Error json
;;

(* --- found --- *)

let text value : Yojson.Safe.t = `String value
let texts values : Yojson.Safe.t = `List (List.map text values)

let settings_of ~path text =
  Runtime_toml.read_text text
  |> Result.map_error (fun unread ->
    Runtime_config_error.to_diagnostic_text ~config_path:path (File_unread unread))
  |> or_unavailable
;;

(* The settings a new workspace starts with. *)
let first_settings () =
  let path = Config_dir_resolver.runtime_toml_filename in
  Embedded_config.read path
  |> Option.to_result ~none:"this binary carries no runtime.toml"
  |> or_unavailable
  |> Fun.flip Result.bind (settings_of ~path)
;;

let order_called (config : Schema.config) name =
  List.find_opt
    (fun (order : Schema.order) -> String.equal order.id name)
    config.orders.declared
;;

(* [None] is a file that says nothing yet. Any other default that is no order
   stays with the person who wrote it: an order put in its place would change
   what every Keeper calls. *)
let default_order ~path (config : Schema.config) =
  let stopped found refusals =
    let settled =
      match config.orders.declared with
      | [] ->
        {|Write what Keepers call as [runtime.orders.<name>] with steps = [{ service = "...", model = "..." }] and name that order there|}
      | _ :: _ as orders ->
        Printf.sprintf
          "Name one of its orders there (%s)"
          (String.concat ", " (List.map (fun (order : Schema.order) -> order.id) orders))
    in
    refused
      (Refusal.make
         ~fields:[ "refusals", `List (List.map Wire.refusal_to_yojson refusals) ]
         (Refusal.Code.Runtime_config Model_settings_refused)
         (Printf.sprintf
            "%s %s. %s, then run setup again. No model setting was changed."
            path
            found
            settled))
  in
  match config.default_runtime_id, config.orders.declared with
  | None, [] -> Ok None
  | None, _ :: _ -> stopped "names no [runtime].default" []
  | Some name, (_ : Schema.order list) ->
    (match order_called config name with
     | Some order -> Ok (Some order)
     | None ->
       stopped
         (Printf.sprintf "has %S as [runtime].default, which is not an order" name)
         [ Runtime_models_edit.Order_absent { order = name; named_by = [ Default_runtime ] } ])
;;

let steps_of (order : Schema.order) =
  List.map (fun (answered : Schema.answered_step) -> answered.step) order.steps
;;

(* The calls of the order in turn: the account, and the step to ask it by. *)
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
            then Some (account, { step with accounts = Some [ account ] })
            else None)
         calls)
    order.steps
;;

(* The accounts the settings came with, while nobody has decided on them.
   Somebody who changed the order or made another has, and so has somebody
   whose own account answers a step, or who said who answers for the service of
   one of them: setup says that of those it keeps. *)
let first_accounts ~(first : Schema.config) (config : Schema.config) (order : Schema.order) =
  let is_said (account : Schema.provider) =
    List.exists
      (fun ({ name; accounts; start = _; models = _ } : Schema.service) ->
         Runtime_service.equal name (Schema.service_of_provider account)
         &&
         match accounts with
         | In_order _ -> true
         | Only _ | Nobody | Undecided _ -> false)
      config.orders.services
  in
  match Option.bind first.default_runtime_id (order_called first), config.orders.declared with
  | Some came, [ _ ] when List.equal Schema.equal_order_step (steps_of came) (steps_of order) ->
    let accounts, others =
      List.partition
        (fun account -> List.exists (Schema.equal_provider account) first.providers)
        config.providers
    in
    let answers (account : Schema.provider) =
      List.exists (fun (called, _) -> String.equal called account.id) (calls_of config order)
    in
    if List.exists is_said accounts || List.exists answers others
    then []
    else List.map (fun (account : Schema.provider) -> account.id) accounts
  | (Some _ | None), ([] | _ :: _) -> []
;;

let default_json ~first config (order : Schema.order) : Yojson.Safe.t =
  let call ((_ : string), step) = Wire.step_to_yojson step in
  `Assoc
    [ "order", text order.id
    ; "contextLimit", Json_encode.option (fun tokens -> `Int tokens) order.max_context
    ; "steps", `List (List.map Wire.step_to_yojson (steps_of order))
    ; "calls", `List (List.map call (calls_of config order))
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
    ; "home", Json_encode.option text account.account_home
    ; "address", address
    ; "enabled", `Bool account.enabled
    ]
;;

let found_json ({ service; source; account; login; same_login_as } : Connect.found)
  : Yojson.Safe.t
  =
  let kept_login, variable, server =
    match source with
    | Own_login variable -> `Null, Json_encode.option text variable, []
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
     ; ("login", Json_encode.option (fun login -> text (Runtime_account_email.to_string login)) login)
     ; "sameLoginAs", texts same_login_as
     ; "account", Json_encode.option text account
     ]
     @ server)
;;

let service_json (row : Connect.connectable) : Yojson.Safe.t =
  let suggested ({ model; effort } : Runtime_model_services.first_step) : Yojson.Safe.t =
    `Assoc
      [ "model", text model
      ; ("effort", Json_encode.option (fun effort -> text (Llm_provider.Reasoning_effort.to_string effort)) effort)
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
    [ "service", Json_encode.option (fun service -> text (Runtime_service.name service)) row.service
    ; "label", text row.label
    ; "billing", text (Names.billing_name row.billing)
    ; "by", text (Names.by_name row.by)
    ; "command", command
    ; "variable", variable
    ; "installed", Json_encode.option (fun installed -> `Bool installed) row.installed
    ; "signedIn", Json_encode.option (fun signed_in -> `Bool signed_in) row.signed_in
    ; "page", Json_encode.option text row.page
    ; "connected", `Int row.connected
    ; "suggested", Json_encode.option suggested row.suggested
    ; ( "client"
      , Option.bind row.service Runtime_setup_login_client.official_client
        |> Json_encode.option (fun client -> text (Masc_cli_client_path.client_name client)) )
    ]
;;

let job_json ((job : Schema.exact_output_lane_decl), lacks) : Yojson.Safe.t =
  `Assoc
    [ "name", text (Schema.exact_lane_key job.owner)
    ; "followsDefault", `Bool (Schema.follows_default job)
    ; ("lacks", Json_encode.option (fun lack -> text (Names.job_lack_name lack)) lacks)
    ]
;;

let found base_path port =
  exit_code
    (with_workspace ~base_path ~port (fun ~clock ~base_path target ->
       let* content, revision, path =
         match target with
         | Remote.Running_server server ->
           let+ { Remote.text; revision; path } = or_unavailable (Remote.fetch ~clock server) in
           text, revision, path
         | No_server ->
           let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
           let+ observation =
             or_unavailable (Runtime_config_file.load_config_observation ~runtime_config_path:path ())
           in
           ( observation.source_text
           , Runtime_config_projection.config_source_revision_to_string observation.source_revision
           , path )
       in
       let* config = settings_of ~path content in
       let* default = default_order ~path config in
       let+ first = first_settings () in
       let here = Connect.load ~base_path config in
       let jobs = View.job_lacks config ~called:(Runtime.called_by_jobs config) in
       print
         (`Assoc
             [ "revision", text revision
             ; "default", Json_encode.option (default_json ~first config) default
             ; "accounts", `List (List.map account_json config.providers)
             ; "found", `List (List.map found_json here.found)
             ; "services", `List (List.map service_json here.services)
             ; "jobs", `List (List.map job_json jobs)
             ])))
;;

(* --- connect --- *)

let connect base_path port =
  exit_code
    (let* body = private_request () in
     let* request = or_unread (Connection.request_of_body body) in
     with_workspace ~find:Remote.find_to_save ~base_path ~port (fun ~clock ~base_path target ->
       match target with
       | Remote.Running_server server -> relay ~clock server ~path:Routes.accounts_path body
       | No_server ->
         (match Connection.connect ~base_path ~actor:None request with
          | Error failure -> refused (Answer.not_connected failure)
          | Ok (edit, accounts) ->
            Ok
              (print
                 (`Assoc
                     (Answer.saved ~warnings:[] edit
                      @ Answer.connected request.wanted edit accounts))))))
;;

(* --- listed --- *)

let listed base_path port =
  exit_code
    (let* body = private_request () in
     let* account = or_unread (Connection.account_of_body body) in
     with_workspace ~base_path ~port (fun ~clock ~base_path target ->
       match target with
       | Remote.Running_server server -> relay ~clock server ~path:Routes.listed_path body
       | No_server ->
         (match Connection.listed ~base_path account with
          | Error refusal -> refused (Answer.not_connected (Refused refusal))
          | Ok models -> Ok (print (`Assoc [ "models", Answer.listed_by_account models ])))))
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

let no_network = "The command has no network to ask over."

(* The answers of the running server, each given to [say] as it comes. *)
let ask_server ~clock server steps ~say =
  let answers = ref [] in
  let* () =
    Remote.post_json_events
      ~clock
      server
      ~path:Routes.check_path
      (`Assoc [ "steps", `List (List.map Wire.step_to_yojson steps) ])
      ~emit:(fun answer ->
        answers := answer :: !answers;
        say answer)
  in
  (* The stream of a server that stops ends like one that said it all. *)
  if List.compare_lengths !answers steps < 0
  then Error "The workspace server stopped before every account had answered."
  else Ok !answers
;;

let check base_path port =
  exit_code
    (let* body = private_request () in
     let* steps = or_unread (Check.steps_of_body body) in
     with_workspace ~base_path ~port (fun ~clock ~base_path target ->
       match target with
       | Remote.Running_server server ->
         ask_server ~clock server steps ~say:print |> Result.map ignore |> or_unavailable
       | No_server ->
         let* settings = or_unavailable (Check.settings ~base_path) in
         let* () =
           ready_to_ask ~base_path
           |> Result.map_error (String.concat "; ")
           |> or_unavailable
         in
         let+ env =
           Eio_context.get_env_opt () |> Option.to_result ~none:no_network |> or_unavailable
         in
         Check.run ~env ~say:print settings steps))
;;

(* --- The last check of setup --- *)

(* Why a running server put no question to an account: its settings or its
   catalog do not take the step. *)
let refusal_codes answer =
  match Json_util.get_array answer "refusals" with
  | Some (`List refusals) ->
    List.filter_map (fun refusal -> Json_util.get_string refusal "code") refusals
  | Some _ | None -> []
;;

(* Says what came of a question. Whether Keepers can work with the account. *)
let tell answer =
  let usable = Check.is_usable answer in
  (match Json_util.get_string answer "code", Json_util.get_string answer "message" with
   | Some code, Some message ->
     Printf.eprintf "%s: %s\n%!" code message;
     Option.iter (Printf.eprintf "  %s\n%!") (Json_util.get_string answer "detail");
     if usable then prerr_endline "The account is connected, so setup goes on."
   | (Some _ | None), (Some _ | None) ->
     if usable
     then
       print_endline
         (Masc_cli_setup.ok_line "Model response and harmless tool roundtrip verified.")
     else
       match refusal_codes answer with
       | [] -> prerr_endline "The running server could not ask this account and gave no reason."
       | codes ->
         Printf.eprintf "The running server could not ask this account (%s).\n%!"
           (String.concat ", " codes));
  usable
;;

(* A turn goes on to the next call when one does not answer, so one account
   that can work is enough. A server that runs the workspace asks for an order,
   as the model screens have it ask: Keepers use its keys, and this process can
   have others. *)
let one_can_work ~clock ~base_path ~port (config : Schema.config) runtimes lanes =
  let asking ~label ~model = Printf.printf "Model connection: %s / %s\n%!" label model in
  let failed why =
    prerr_endline why;
    false
  in
  let through server order =
    List.exists
      (fun (account, (step : Schema.order_step)) ->
         let label =
           Schema.provider_of_id config account
           |> Option.fold ~none:account ~some:(fun (account : Schema.provider) ->
             account.display_name)
         in
         asking ~label ~model:step.model;
         match ask_server ~clock server [ step ] ~say:ignore with
         | Ok answers -> List.exists tell answers
         | Error why -> failed why)
      (calls_of config order)
  in
  let here () =
    match ready_to_ask ~base_path, Eio_context.get_env_opt () with
    | Error reasons, _ -> failed (String.concat "; " reasons)
    | Ok (), None -> failed no_network
    | Ok (), Some env ->
      Option.to_list config.default_runtime_id
      |> List.concat_map (fun default_runtime_id ->
        Runtime_verification.default_runtime_ids ~default_runtime_id ~lanes)
      |> List.filter_map (fun id ->
        List.find_opt
          (fun (runtime : Runtime_instance.t) -> String.equal runtime.id id)
          runtimes)
      |> List.exists (fun (runtime : Runtime_instance.t) ->
        asking ~label:runtime.provider.display_name ~model:runtime.model.api_name;
        tell (Check.ask_runtime ~env runtime))
  in
  match Option.bind config.default_runtime_id (order_called config) with
  | None -> here ()
  | Some order ->
    (match Remote.find ~clock ~base_path ~port with
     | Ok (Remote.Running_server server) -> through server order
     (* Nothing is written, so whoever holds the workspace does not matter. *)
     | Ok No_server | Error (_ : string) -> here ())
;;

let last_check ~base_path ~port =
  let base_path = Unix.realpath base_path in
  let works =
    let* (start : Runtime_config_load.as_server) =
      Runtime_model_catalog_boot.load_standalone_as_server
        ~config_path:(Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
      |> Result.map_error (fun detail ->
        Server_runtime_bootstrap.config_load_failure_diagnostic ~detail)
    in
    Option.iter prerr_endline (Runtime_config_load.goes_past_text start);
    let { source_config; runtimes; lanes; _ } : Runtime_config_load.materialized_config =
      start.loaded
    in
    if
      Remote.with_client (fun ~clock ->
        one_can_work ~clock ~base_path ~port source_config runtimes lanes)
    then Ok ()
    else Error "No model Keepers would call answered. Run masc setup to connect another."
  in
  match works with
  | Ok () -> 0
  | Error why ->
    prerr_endline why;
    1
;;

(* --- The server setup leaves running --- *)

(* Setup checked the file under [config_root]. The server loads it by a save
   with no change, and what waited for a model starts with that save. *)
let load_saved ~config_root ~base_path ~port =
  let checked = Filename.concat config_root Config_dir_resolver.runtime_toml_filename in
  let loaded =
    Remote.with_client (fun ~clock ->
      let* target = Remote.find ~clock ~base_path ~port in
      let* server =
        match target with
        | Remote.Running_server server -> Ok server
        | No_server -> Error "No server runs this workspace, so nothing read the saved settings."
      in
      let* { Remote.text = _; revision; path } = Remote.fetch ~clock server in
      let* () =
        if Fs_compat.same_path path checked
        then Ok ()
        else
          Error
            "The running server reads its settings from a different configuration directory. \
             Stop it with masc stop and run setup again."
      in
      let* status, answer =
        Remote.post_json
          ~clock
          server
          ~path:Routes.models_path
          (`Assoc [ "expected_revision", text revision; "changes", `List [] ])
        |> Result.map_error Remote.send_error_message
      in
      if status = Httpun.Status.to_code `OK
      then Ok (Json_util.get_string_list (Yojson.Safe.from_string answer) "warnings")
      else Error (Remote.refusal ~action:"the saved model settings" ~status answer))
  in
  match loaded with
  | Ok warnings ->
    print_endline "The running workspace has loaded your saved model settings.";
    List.iter print_endline warnings;
    0
  | Error why ->
    prerr_endline why;
    1
;;

let cmd =
  let subcommand name doc run =
    Cmdliner.Cmd.v
      (Cmdliner.Cmd.info name ~doc)
      Cmdliner.Term.(const run $ Masc_cli_workspace.base_path $ Masc_cli_workspace.port)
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
        "listed"
        "Print the models that the server of an account says it has. The account comes on \
         standard input."
        listed
    ; subcommand
        "check"
        "Ask each step of the request on standard input one short question, and print a line \
         for each answer."
        check
    ; subcommand
        "check-default"
        "Ask the configured default order until an account answers, without changing settings."
        (fun base_path port -> last_check ~base_path ~port)
    ]
;;
