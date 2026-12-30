module Edit = Runtime_models_edit
module Homes = Runtime_unused_account_homes
module Layout = Runtime_account_home_layout
module Receipt = Runtime_setup_login_receipt
module Keys = Runtime_setup_credentials
module Setup = Server_runtime_setup_actions
module Services = Runtime_model_services
module New_account = Runtime_new_account
module Discovery = Runtime_model_discovery
module Fields = Json_decode_fields
open Result.Syntax

type way_in =
  | Own_login
  | Kept_login of string
  | Finished_login of string
  | Variable of string
  | Pasted_key of string
  | Unasked

type target =
  | Service of
      { row : Services.t
      ; way_in : way_in
      ; label : string option
      }
  | Own_server of
      { address : string
      ; key : string option
      ; label : string
      }

type account =
  { target : target
  ; call : Edit.call option
  }

type wanted =
  | One of account
  | Several of
      { accounts : account list
      ; changes : Edit.change list
      }

type request =
  { expected_revision : Runtime_config_projection.config_source_revision
  ; connection_id : string option
  ; wanted : wanted
  }

(* --- Reading --- *)

let fields ~context allowed json =
  Fields.object_fields ~context ~required:[] ~optional:allowed json
;;

let nonempty = Fields.required_nonempty_string_field

type said_way =
  | Into_a_service of way_in
  | By_address of
      { address : string
      ; key : string option
      }

let ways = "own_login, kept_login, login, variable, key, address with key, or nothing"

(* What is no name of a variable can be a key pasted into the wrong field, so it
   is not said back. *)
let variable_name name =
  if String.for_all (function 'A' .. 'Z' | '0' .. '9' | '_' -> true | _ -> false) name
  then Ok name
  else Error "variable: capital letters, digits and underscores name one"
;;

let said_way json =
  let* fields =
    fields
      ~context:"with"
      [ "own_login"; "kept_login"; "login"; "variable"; "key"; "address" ]
      json
  in
  let named make key = Result.map (fun value -> Into_a_service (make value)) (nonempty json key) in
  match List.sort String.compare (List.map fst fields) with
  | [] -> Ok (Into_a_service Unasked)
  | [ "own_login" ] ->
    let* own = Fields.required_bool_field json "own_login" in
    if own then Ok (Into_a_service Own_login) else Error "own_login: it is true, or left out"
  | [ "kept_login" ] -> named (fun id -> Kept_login id) "kept_login"
  | [ "login" ] -> named (fun id -> Finished_login id) "login"
  | [ "variable" ] ->
    let+ name = Result.bind (nonempty json "variable") variable_name in
    Into_a_service (Variable name)
  | [ "key" ] -> named (fun key -> Pasted_key key) "key"
  | [ "address"; "key" ] ->
    let* address = nonempty json "address" in
    let+ key = Fields.required_nullable_nonblank_string_field json "key" in
    By_address { address; key }
  | _ -> Error ("with: it names one way in: " ^ ways)
;;

let call json : (Edit.call, string) result =
  let* fields = fields ~context:"call" [ "order"; "model"; "effort" ] json in
  let* order = nonempty json "order" in
  let* model = nonempty json "model" in
  let+ effort =
    match List.assoc_opt "effort" fields with
    | None | Some `Null -> Ok None
    | Some _ ->
      let* raw = nonempty json "effort" in
      Llm_provider.Reasoning_effort.of_string raw
      |> Option.map Option.some
      |> Option.to_result ~none:(Printf.sprintf "effort: %S is no reasoning effort" raw)
  in
  { Edit.order; model; effort }
;;

let service_named name =
  Services.find (Runtime_service.of_name name)
  |> Option.to_result ~none:(Printf.sprintf "service: masc connects no %S" name)
;;

let revision_key = "expected_revision"
let identity_key = "connection_id"
let accounts_key = "accounts"
let changes_key = "changes"

let expected_revision json =
  let* text = nonempty json revision_key in
  Runtime_config_projection.config_source_revision_of_hex text
  |> Result.map_error (fun error -> revision_key ^ ": " ^ Agent_core_sha256.hex_error_to_string error)
;;

(* An account, among the [beside] keys that belong to its request. *)
let account ?(beside = []) json =
  let* said = fields ~context:"an account" (beside @ [ "service"; "with"; "label"; "call" ]) json in
  let* way = Result.bind (Fields.required_object_field json "with") said_way in
  let optional key =
    if List.mem_assoc key said
    then Fields.required_nullable_nonblank_string_field json key
    else Ok None
  in
  let* service = optional "service" in
  let* label = optional "label" in
  let* target =
    match service, way with
    | Some name, Into_a_service way_in ->
      Result.map (fun row -> Service { row; way_in; label }) (service_named name)
    | None, By_address { address; key } ->
      Option.map (fun label -> Own_server { address; key; label }) label
      |> Option.to_result ~none:"label: say what to call the server"
    | None, Into_a_service _ -> Error "service: say which one"
    | Some _, By_address _ -> Error "service: a server connected by its address has none"
  in
  let+ call =
    match Fields.optional_object_field json "call" with
    | Error _ as error -> error
    | Ok None -> Ok None
    | Ok (Some said) -> Result.map Option.some (call said)
  in
  { target; call }
;;

let several json =
  let* _ = fields ~context:"the request" [ revision_key; identity_key; accounts_key; changes_key ] json in
  let* accounts = Fields.required_list_field json accounts_key in
  let* accounts = Fields.decode_list accounts_key (fun json -> account json) accounts in
  let* changes = Fields.required_member json changes_key in
  let+ changes = Runtime_models_wire.changes_of_yojson changes in
  Several { accounts; changes }
;;

(* The parser quotes the text it stopped at, and here that can be a key. *)
let members body =
  Server_json_object_body.fields body
  |> Result.map_error (fun (_ : string) -> "the request is not a JSON object")
;;

let request_of_body body =
  let* body = members body in
  let json = `Assoc body in
  let* expected_revision = expected_revision json in
  let* connection_id =
    if List.mem_assoc identity_key body then (
      let* id = Fields.required_string_field json identity_key in
      match Random_id.parse_uuid_v7 id with
      | Ok canonical when String.equal canonical id -> Ok (Some canonical)
      | Ok _ | Error _ -> Error "connection_id must be a canonical UUIDv7")
    else Ok None
  in
  let+ wanted =
    if List.mem_assoc accounts_key body
    then several json
    else Result.map (fun account -> One account) (account ~beside:[ revision_key; identity_key ] json)
  in
  { expected_revision; connection_id; wanted }
;;

let accounts_and_changes = function
  | One account -> [ account ], []
  | Several { accounts; changes } -> accounts, changes
;;

(* The client whose logins masc keeps, each in a folder of its own. *)
let client_of_logins (row : Services.t) =
  match row.service with
  | Claude_code -> Ok Layout.Claude_home
  | Codex -> Ok Layout.Codex_home
  | Acp _ | Http _ -> Error ("masc keeps no logins of " ^ row.label ^ ".")
;;

type kept_login =
  { client : Runtime_account_home_layout.client
  ; service : Runtime_service.t
  ; account_id : string
  }

let kept_login_of_body body =
  let* body = Server_json_object_body.fields body in
  let json = `Assoc body in
  let* _ = fields ~context:"the request" [ "service"; "kept_login" ] json in
  let* row = Result.bind (nonempty json "service") service_named in
  let* client = client_of_logins row in
  let+ account_id = nonempty json "kept_login" in
  { client; service = row.service; account_id }
;;

let name_of_target = function
  | Service { row; _ } -> Runtime_service.name row.service
  | Own_server _ -> New_account.own_server_name
;;

(* --- Ways in --- *)

type refusal =
  | Login_not_finished
  | Not_on_this_computer of string
  | Variable_unset of string
  | Not_a_key
  | Key_refused
  | Not_a_model_server of string
  | Unfit of string
  | Unavailable of string

type failure =
  | Refused of refusal
  | Not_saved of Runtime_models_commit.models_edit_error

let has_client (row : Services.t) =
  match Runtime_setup_login_client.official_client row.service with
  | None -> Ok ()
  | Some client ->
    let command = Runtime_official_cli_install.name client in
    Runtime_official_cli_install.locate client ~command
    |> Option.map ignore
    |> Option.to_result ~none:(Not_on_this_computer command)
;;

let setup_failed error = Unavailable (Setup.error_message error)
let settings ~base_path = Setup.config ~base_path |> Result.map_error setup_failed

(* A folder an account already runs on comes back too: that account is what
   the save then names. *)
let kept_home ~base_path (row : Services.t) account_id =
  let* client = Result.map_error (fun detail -> Unfit detail) (client_of_logins row) in
  let* config = settings ~base_path in
  let runtime_root = Common.masc_dir_from_base_path ~base_path in
  let declared = Homes.declared config in
  match
    Eio_guard.run_in_systhread ~label:"kept-login" (fun () ->
      Homes.unused_home ~runtime_root ~declared client ~account_id)
  with
  | Ok home -> Ok home
  | Error Declared ->
    Layout.home ~runtime_root client ~account_id |> Result.map_error (fun detail -> Unavailable detail)
  | Error Not_a_home -> Error (Not_on_this_computer account_id)
  | Error (Unreadable _ as unread) -> Error (Unavailable (Homes.refusal_message unread))
;;

(* A login of a new account is recorded under the name of its service. *)
let finished_login ~base_path ~actor (row : Services.t) login_id =
  let* agent = Option.to_result ~none:Login_not_finished actor in
  let* receipt =
    Receipt.load ~workspace:base_path ~actor:(Runtime_setup_login_session.Agent agent) ~login_id
    |> Result.map_error (function
      | Receipt.Not_found -> Login_not_finished
      | Unavailable -> Unavailable "The record of the login could not be read.")
  in
  if not (String.equal receipt.integration_id (Runtime_service.name row.service))
  then Error (Unfit ("The login was not one of a new account of " ^ row.label ^ "."))
  else (
    match receipt.status, receipt.account with
    | Complete Authenticated, Published reference ->
      let* target =
        Setup.login_target_of_service row.service |> Result.map_error setup_failed
      in
      Runtime_setup_accounts.resolve
        ~workspace:base_path
        ~integration_id:receipt.integration_id
        ~cli_path:target.cli_path
        reference
      |> Result.map (fun (Runtime_setup_accounts.Native_home { account_home }) ->
        New_account.Login_home account_home)
      |> Result.map_error (fun error -> Unavailable (Runtime_setup_accounts.error_message error))
    | Complete (Authenticated | Login_completed), Keyring_host -> Ok New_account.Unstated
    | Complete (Authenticated | Login_completed), (Unselected | Linked)
    | Complete Login_completed, Published _
    | (Running | Failed | Cancelled | Interrupted), (Unselected | Published _ | Linked | Keyring_host)
      -> Error Login_not_finished)
;;

let entry ~base_path ~actor (row : Services.t) way_in key =
  match row.way, way_in with
  | Login, Own_login -> Result.map (fun () -> New_account.Unstated) (has_client row)
  | Login, Kept_login id ->
    let* () = has_client row in
    Result.map (fun home -> New_account.Login_home home) (kept_home ~base_path row id)
  | Login, Finished_login id -> finished_login ~base_path ~actor row id
  | Key _, Variable name ->
    Runtime_credential_selection.resolve_explicit (Env name)
    |> Result.map (fun _ -> New_account.Key_variable name)
    |> Result.map_error (fun _ -> Variable_unset name)
  | Key _, Pasted_key _ ->
    Option.map (fun pending -> New_account.Key_file (Keys.reference_path pending)) key
    |> Option.to_result ~none:Not_a_key
  | Open, Unasked -> Ok Unstated
  | Login, (Variable _ | Pasted_key _ | Unasked)
  | Key _, (Own_login | Kept_login _ | Finished_login _ | Unasked)
  | Open, (Own_login | Kept_login _ | Finished_login _ | Variable _ | Pasted_key _) ->
    Error (Unfit (row.label ^ " does not take that way in."))
;;

(* Asked again where the account is saved: a login is taken away under the same
   lock, which can happen while this connection waits for it. *)
let login_is_there : New_account.entry -> (unit, string) result = function
  | Unstated | Key_variable _ | Key_file _ -> Ok ()
  | Login_home home ->
    let there =
      Eio_guard.run_in_systhread ~label:"connected-login" (fun () ->
        match Runtime_account_home_folder.directory ~private_:true home with
        | Ok () -> true
        | Error (_ : string) -> false
        | exception Unix.Unix_error _ -> false)
    in
    if there
    then Ok ()
    else Error "This login is no longer on this computer. Sign in again to connect it."
;;

(* People copy the address of a server with or without the version its API
   sits under, and the catalog has some without it. *)
let api_version = "/v1"

let versioned address =
  let address = Host_address.trim_trailing_slashes address in
  if String.ends_with ~suffix:api_version address then None else Some (address ^ api_version)
;;

let wants_a_key = function
  | Discovery.Http_error status ->
    List.exists (fun known -> Httpun.Status.to_code known = status) [ `Unauthorized; `Forbidden ]
  | Discovery.Credential_unavailable -> true
  | Discovery.Invalid_connection
  | Discovery.Request_failed
  | Discovery.Invalid_response
  | Discovery.Repeated_page -> false
;;

(* The first of the addresses that lists its models, with the list. A server
   can ask for a key under a path it does not serve, so the others are asked
   before the key is blamed. *)
let first_listing (connection : Discovery.connection) addresses =
  match Eio_context.get_net_opt () with
  | None -> Error (Unavailable "The network of this server is not up yet.")
  | Some net ->
    let ask endpoint =
      Eio.Switch.run (fun sw -> Discovery.list_models ~sw ~net { connection with endpoint })
    in
    let rec first_of errors = function
      | [] ->
        Error
          (if List.exists wants_a_key errors
           then Key_refused
           else
             Not_a_model_server
               (match errors with
                | last :: _ -> Discovery.error_message last
                | [] -> Discovery.error_message Discovery.Invalid_connection))
      | address :: rest ->
        (match ask address with
         | Ok models -> Ok (address, models)
         | Error error -> first_of (error :: errors) rest)
    in
    first_of [] addresses
;;

let answering_address ~credential address =
  let address = Host_address.trim_trailing_slashes address in
  let connection =
    { Discovery.protocol = Openai; provider = Anonymous_endpoint; endpoint = address; credential }
  in
  first_listing connection (Option.to_list (versioned address) @ [ address ])
;;

let account_of_body body =
  let* body = Server_json_object_body.fields body in
  let request = `Assoc body in
  let* _ = Fields.object_fields ~context:"the request" ~required:[ "account" ] request in
  nonempty request "account"
;;

let listed ~base_path account =
  let* config = settings ~base_path in
  let* provider =
    Runtime_schema.provider_of_id config account
    |> Option.to_result ~none:(Unfit (Printf.sprintf "no account is called %S" account))
  in
  let* connection =
    Discovery.connection_of_provider provider
    |> Result.map_error (fun (_ : Discovery.error) ->
      Unfit (Printf.sprintf "%s has no list of models to ask for" provider.display_name))
  in
  let others =
    match connection.protocol with
    | Openai -> Option.to_list (versioned connection.endpoint)
    | Anthropic | Kimi | Ollama -> []
  in
  let+ (_ : string), models = first_listing connection (connection.endpoint :: others) in
  (* A server can list hundreds of models. *)
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let thinking =
      Runtime_model_thinking.at_service
        ~accounts:[ provider ]
        (Llm_provider.Catalog_snapshot.current ())
        config
        (Runtime_schema.service_of_provider provider)
    in
    List.map (fun (model : Discovery.model) -> model, thinking ~model:model.id) models)
;;

(* --- The account --- *)

let saved_key target =
  match target with
  | Service { way_in = Pasted_key secret; _ } | Own_server { key = Some secret; _ } ->
    Keys.save ~secret ()
    |> Result.map Option.some
    |> Result.map_error (function
      | Keys.Invalid_secret -> Not_a_key
      | ( Private_storage_unavailable | Provider_not_http | Configuration_rejected
        | Configuration_changed ) as error ->
        Unavailable (Keys.error_message error))
  | Service
      { way_in = Own_login | Kept_login _ | Finished_login _ | Variable _ | Unasked; _ }
  | Own_server { key = None; _ } -> Ok None
;;

let account_maker ~base_path ~actor target key =
  match target with
  | Service { row; way_in; label } ->
    let+ entry = entry ~base_path ~actor row way_in key in
    let make config =
      let* () = login_is_there entry in
      New_account.of_service config row ~label entry
    in
    make, None
  | Own_server { address; key = _; label } ->
    let file = Option.map Keys.reference_path key in
    let credential = Option.map (fun path -> Runtime_schema.File path) file in
    let+ address, models = answering_address ~credential address in
    let entry =
      Option.fold ~none:New_account.Unstated ~some:(fun path -> New_account.Key_file path) file
    in
    (fun config -> New_account.of_address config ~address ~label entry), Some models
;;

type connected =
  { account : Runtime_schema.provider
  ; models : Discovery.model list option
  }

let in_turn read items =
  List.fold_left
    (fun read_so_far item ->
       let* rest = read_so_far in
       let+ one = read item in
       one :: rest)
    (Ok [])
    items
  |> Result.map List.rev
;;

let connect ~base_path ~actor { expected_revision; wanted; _ } =
  let accounts, changes = accounts_and_changes wanted in
  let keys = ref [] in
  let forget () = List.iter Keys.remove_uncommitted !keys in
  let ready { target; call } =
    let* key = saved_key target in
    keys := Option.to_list key @ !keys;
    let+ make, models = account_maker ~base_path ~actor target key in
    let connection config =
      make config
      |> Result.map (fun account -> { Edit.account; call })
      |> Result.map_error (fun message -> [ Edit.Invalid { path = ""; message } ])
    in
    connection, models
  in
  match in_turn ready accounts with
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    forget ();
    Printexc.raise_with_backtrace exn backtrace
  | Error refusal ->
    forget ();
    Error (Refused refusal)
  | Ok ready ->
    let connections, listings = List.split ready in
    (* A save cut short may have landed, so only an answer decides whether the
       keys go. *)
    (match
       Runtime_models_commit.connect_accounts
         ~runtime_config_path:(Setup.config_path ~base_path)
         ~expected_source_revision:expected_revision
         connections
         changes
     with
     | Ok (edit, accounts) ->
       List.iter Keys.retain !keys;
       Ok (edit, List.map2 (fun account models -> { account; models }) accounts listings)
     | Error error ->
       forget ();
       Error (Not_saved error))
;;
