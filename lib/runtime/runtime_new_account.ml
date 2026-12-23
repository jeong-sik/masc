open Runtime_toml_base
module Schema = Runtime_schema
module Editor = Toml_line_editor

let ( let* ) = Result.bind

type t =
  { provider : Schema.provider
  ; table : string
  }

type entry =
  | Unstated
  | Login_home of string
  | Key_variable of string
  | Key_file of string

let provider account = account.provider
let table account = account.table

(* --- The same way in --- *)

(* A key can be in a variable for one account and in a file for the other. *)
let same_key (left : Schema.provider) (right : Schema.provider) =
  let key_of (provider : Schema.provider) =
    Option.bind provider.credentials (fun credential ->
      Runtime_credential_selection.resolve_explicit credential |> Result.to_option)
    |> Fun.flip Option.bind Llm_provider.Secret.identity
  in
  Option.equal Schema.equal_credential left.credentials right.credentials
  ||
  match key_of left, key_of right with
  | Some left, Some right -> Llm_provider.Secret.equal_identity left right
  | None, (Some _ | None) | Some _, None -> false
;;

let same_home client (left : Schema.provider) (right : Schema.provider) =
  let home_of (provider : Schema.provider) =
    Runtime_official_account.resolve_home ~client ~declaration:provider.account_home
    |> Result.to_option
  in
  match home_of left, home_of right with
  | Some left, Some right -> String.equal left right
  | None, (Some _ | None) | Some _, None -> false
;;

let same_place (left : Schema.provider) (right : Schema.provider) =
  match left.transport, right.transport with
  | Http left, Http right ->
    String.equal
      (Host_address.normalize_loopback_base_url left)
      (Host_address.normalize_loopback_base_url right)
  | Http _, Cli _ | Cli _, Http _ -> false
  | Cli _, Cli _ ->
    let service = Schema.service_of_provider left in
    Runtime_service.equal service (Schema.service_of_provider right)
    &&
    (match service with
     | Claude_code -> same_home Runtime_official_account.Claude_code left right
     | Codex -> same_home Runtime_official_account.Codex left right
     (* An ACP client keeps one login for this computer. *)
     | Acp _ | Http _ -> true)
;;

(* Two services of the catalog can answer at one address on one key, each with
   models of its own. *)
let connected_already (config : Schema.config) { provider; table = _ } =
  let in_catalog = Runtime_service_catalog.knows (Llm_provider.Catalog_snapshot.current ()) in
  let service = Schema.service_of_provider provider in
  let is_another_service known =
    let other = Schema.service_of_provider known in
    (not (Runtime_service.equal service other)) && in_catalog service && in_catalog other
  in
  List.find_opt
    (fun known ->
       same_place known provider && same_key known provider && not (is_another_service known))
    config.providers
;;

(* --- The table as text --- *)

(* The editor's spelling, so a number the loader reads is the one written. *)
let part ~path (key, (value : Otoml.t)) =
  let line value = Ok (Either.Left (Editor.value_line ~key ~value)) in
  let refused detail = Error (error (dotted [ path; key ]) detail) in
  match value with
  | TomlString text -> line (String text)
  | TomlInteger number -> line (Int number)
  | TomlFloat number -> line (Float number)
  | TomlBoolean flag -> line (Bool flag)
  | TomlArray _ ->
    (match Otoml.get_array Otoml.get_string value with
     | texts -> line (String_list texts)
     | exception Otoml.Type_error detail -> refused detail)
  | TomlTable fields | TomlInlineTable fields -> Ok (Either.Right (key, fields))
  | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _ | TomlLocalTime _
  | TomlTableArray _ -> refused "an account has no such value"
;;

let rec sections segments fields =
  let path = Editor.render_path segments in
  let* parts = partition_results (List.map (part ~path) fields) in
  let lines, tables = List.partition_map Fun.id parts in
  let* below =
    partition_results (List.map (fun (key, fields) -> sections (segments @ [ key ]) fields) tables)
  in
  Ok (String.concat "\n" (Printf.sprintf "[%s]" path :: lines) :: List.concat below)
;;

(* --- Names --- *)

let free ~taken name ~numbered =
  let is_taken name = List.exists (Runtime_name_case.equal_but_for_case name) taken in
  let rec next count =
    let name = numbered count in
    if is_taken name then next (count + 1) else name
  in
  if is_taken name then next 2 else name
;;

let free_id (config : Schema.config) name =
  free
    name
    ~taken:(List.map (fun (known : Schema.provider) -> known.id) config.providers)
    ~numbered:(Printf.sprintf "%s-%d" name)
;;

let free_label (config : Schema.config) label =
  free
    label
    ~taken:(List.map (fun (known : Schema.provider) -> known.display_name) config.providers)
    ~numbered:(Printf.sprintf "%s %d" label)
;;

(* --- Accounts --- *)

let text value = Otoml.TomlString value

let entry_fields = function
  | Unstated -> []
  | Login_home home -> [ "account-home", text home ]
  | Key_variable name ->
    [ "credentials", Otoml.TomlTable [ "type", text "env"; "key", text name ] ]
  | Key_file path -> [ "credentials", Otoml.TomlTable [ "type", text "file"; "path", text path ] ]
;;

let make ~id ~label ~entry ~stated template =
  let made =
    let* template = table_fields ~path:id ~what:"an account" template in
    let* sections =
      sections
        [ Ns.(key Providers); id ]
        ((("display-name", text label) :: template) @ stated @ entry_fields entry)
    in
    let table = String.concat "\n\n" sections ^ "\n" in
    let* toml = Otoml.Parser.from_string_result table |> Result.map_error (error id) in
    let* providers =
      Runtime_toml_providers.parse_providers ~home:(Env_config_core.home_dir_opt ()) toml
    in
    let* provider = single_row ~path:id providers in
    Ok { provider; table }
  in
  Result.map_error
    (fun errors ->
       String.concat "; " (List.map (fun { path; message } -> path ^ ": " ^ message) errors))
    made
;;

let of_service config (row : Runtime_model_services.t) ~label entry =
  let name = Runtime_service.name row.service in
  let id = free_id config name in
  let label =
    match label with
    | Some label -> label
    | None -> free_label config row.label
  in
  (* An HTTP account speaks as the catalog provider of its own id unless it
     names another. *)
  let stated =
    match row.service with
    | Http provider when not (String.equal provider id) -> [ Schema.catalog_provider_key, text provider ]
    | Http _ | Claude_code | Codex | Acp _ -> []
  in
  make ~id ~label ~entry ~stated row.account
;;

let address_of_service (config : Schema.config) service =
  let is_of_service account = Runtime_service.equal (Schema.service_of_provider account) service in
  let* account =
    match List.find_opt is_of_service config.providers with
    | Some account -> Ok account
    | None ->
      let* row =
        Runtime_model_services.find service
        |> Option.to_result
             ~none:
               (Printf.sprintf
                  "no account is connected to %S, and masc lists no such service"
                  (Runtime_service.name service))
      in
      let entry =
        match row.way with
        | Key { variable; _ } -> Key_variable variable
        | Login | Open -> Unstated
      in
      Result.map provider (of_service config row ~label:None entry)
  in
  match account.transport with
  | Http address -> Ok address
  | Cli command ->
    Error (Printf.sprintf "account %S runs %s on this computer and has no address" account.id command)
;;

let own_server_name = "own-server"

let of_address config ~address ~label entry =
  make
    ~id:(free_id config own_server_name)
    ~label
    ~entry
    ~stated:[ "endpoint", text address ]
    (Runtime_model_services.shipped ()).own_server
;;
