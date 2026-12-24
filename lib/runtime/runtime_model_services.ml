open Runtime_toml_base
module Effort = Llm_provider.Reasoning_effort

let ( let* ) = Result.bind

type billing =
  | Subscription
  | Per_use

type way =
  | Login
  | Key of
      { variable : string
      ; page : string
      ; billing : billing
      }
  | Open

type first_step =
  { model : string
  ; effort : Effort.t option
  }

type client_model =
  { id : string
  ; max_context : int option
  ; efforts : Effort.t list option
  ; quota_pool : Runtime_schema.Antigravity_pool.t option
  }

type t =
  { service : Runtime_service.t
  ; label : string
  ; way : way
  ; first_step : first_step option
  ; models : client_model list
  ; account : Otoml.t
  }

type file =
  { services : t list
  ; own_server : Otoml.t
  ; names : (string * string) list
  }

let services_key = Runtime_model_services_file.services_key
let own_server_key = "own-server"
let names_key = "names"
let label_key = "label"
let billing_key = "billing"
let variable_key = Runtime_model_services_file.variable_key
let install_key = Runtime_model_services_file.install_key
let page_key = "key-page"
let first_step_key = "first-step"
let models_key = "models"
let quota_pool_key = "quota-pool"
let account_key = "account"

(* --- Fields --- *)

let effort ~path ~key raw = Runtime_toml_bindings.parse_effort_string ~path ~key raw

let text ~path table key =
  required_non_empty_string table ~path ~key ~message:(key ^ " is a non-empty string")
;;

let account ~path fields =
  match List.assoc_opt account_key fields with
  | None -> Error (error (dotted [ path; account_key ]) "states the table of a new account")
  | Some table ->
    let* (_ : (string * Otoml.t) list) =
      table_fields ~path:(dotted [ path; account_key ]) ~what:"an account" table
    in
    Ok table
;;

let billings = [ "subscription", Subscription; "per-use", Per_use ]

let key ~path table =
  let* variable = text ~path table variable_key in
  let* page = text ~path table page_key in
  let* billing = text ~path table billing_key in
  let* billing =
    List.assoc_opt billing billings
    |> Option.to_result
         ~none:
           (error
              (dotted [ path; billing_key ])
              ("expected " ^ String.concat " or " (List.map fst billings)))
  in
  Ok (Key { variable; page; billing })
;;

let first_step ~path fields =
  match List.assoc_opt first_step_key fields with
  | None -> Ok None
  | Some table ->
    let path = dotted [ path; first_step_key ] in
    let* fields = table_fields ~path ~what:"a first step" table in
    let* () = only_keys ~path [ "model"; "effort" ] fields in
    let* model = text ~path table "model" in
    let* raw = typed_find "a string" path table "effort" Otoml.get_string in
    let* effort =
      match raw with
      | None -> Ok None
      | Some raw -> Result.map Option.some (effort ~path ~key:"effort" raw)
    in
    Ok (Some { model; effort })
;;

(* Antigravity alone counts its models in pools of usage. *)
let counts_pools : Runtime_service.t -> bool = function
  | Acp Antigravity -> true
  | Acp (Kimi_code | Mistral_vibe | Muse_code | Grok_build) | Claude_code | Codex | Http _ -> false
;;

let client_model ~service ~path table =
  let max_context_key = Runtime_number_key.(name Max_context) in
  let* fields = table_fields ~path ~what:"a model" table in
  let* () =
    only_keys
      ~path
      ([ "id"; max_context_key; "efforts" ]
       @ if counts_pools service then [ quota_pool_key ] else [])
      fields
  in
  let* id = text ~path table "id" in
  let* max_context =
    Runtime_toml_providers.positive_int_opt_field ~path ~key:max_context_key table
  in
  let* raw = typed_find "an array of efforts" path table "efforts" (Otoml.get_array Otoml.get_string) in
  let* efforts =
    match raw with
    | None -> Ok None
    | Some raw ->
      Result.map
        Option.some
        (partition_results (List.map (effort ~path ~key:"efforts") raw))
  in
  let* raw = typed_find "a string" path table quota_pool_key Otoml.get_string in
  let* quota_pool =
    match raw with
    | None -> Ok None
    | Some raw ->
      Runtime_toml_bindings.parse_antigravity_pool ~path ~key:quota_pool_key raw
      |> Result.map Option.some
  in
  Ok { id; max_context; efforts; quota_pool }
;;

let client_models ~service ~path table =
  let* rows = typed_find "an array of tables" path table models_key (Otoml.get_array Fun.id) in
  let path = dotted [ path; models_key ] in
  partition_results
    (List.mapi
       (fun index row ->
          client_model ~service ~path:(dotted [ path; Int.to_string (index + 1) ]) row)
       (Option.value rows ~default:[]))
;;

(* --- Services --- *)

(* An official client has a name and a login of its own. Only an ACP client's
   models are listed here: the catalog suggests those of the other two. *)
let keys_of : Runtime_service.t -> string list = function
  | Claude_code | Codex -> [ install_key; first_step_key; account_key ]
  | Acp _ -> [ install_key; first_step_key; models_key; account_key ]
  | Http _ -> [ label_key; billing_key; variable_key; page_key; first_step_key; account_key ]
;;

(* [Runtime_official_cli_install] takes the values, since it is below this
   module. They are read here so that a file without them is refused whole. *)
let install ~path table fields =
  let path = dotted [ path; install_key ] in
  match List.assoc_opt install_key fields with
  | None -> Error (error path "says where the official client comes from")
  | Some install ->
    let* fields = table_fields ~path ~what:"an install" install in
    let* () = only_keys ~path Runtime_model_services_file.install_keys fields in
    (match Runtime_model_services_file.install_of_service table with
     | Ok (_ : Runtime_model_services_file.install) -> Ok ()
     | Error detail -> Error (error path detail))
;;

let service (name, table) =
  let path = dotted [ services_key; name ] in
  let service = Runtime_service.of_name name in
  let* fields = table_fields ~path ~what:"a service" table in
  let* () = only_keys ~path (keys_of service) fields in
  let* label, way =
    match Runtime_service.label service with
    | Some label ->
      let* () = install ~path table fields in
      Ok (label, Login)
    | None ->
      let* label = text ~path table label_key in
      let* way =
        if List.exists (fun key -> List.mem_assoc key fields) [ variable_key; page_key; billing_key ]
        then key ~path table
        else Ok Open
      in
      Ok (label, way)
  in
  let* first_step = first_step ~path fields in
  let* models = client_models ~service ~path table in
  let* account = account ~path fields in
  Ok { service; label; way; first_step; models; account }
;;

let names fields =
  match List.assoc_opt names_key fields with
  | None -> Ok []
  | Some table ->
    let* rows = table_fields ~path:names_key ~what:"the names" table in
    partition_results
      (List.map
         (fun (service, (_ : Otoml.t)) ->
            Result.map (fun label -> service, label) (text ~path:names_key table service))
         rows)
;;

let file toml =
  let* fields = table_fields ~path:"" ~what:"the file" toml in
  let* () = only_keys ~path:"" [ services_key; own_server_key; names_key ] fields in
  let table key =
    List.assoc_opt key fields
    |> Option.to_result ~none:(error key "is missing")
    |> Fun.flip Result.bind (table_fields ~path:key ~what:"this")
  in
  let* services = table services_key in
  let* services = partition_results (List.map service services) in
  let* own = table own_server_key in
  let* () = only_keys ~path:own_server_key [ account_key ] own in
  let* own_server = account ~path:own_server_key own in
  let* names = names fields in
  Ok { services; own_server; names }
;;

let of_string content =
  let* toml = Otoml.Parser.from_string_result content in
  file toml |> Result.map_error text_of_errors
;;

(* --- The file in this binary --- *)

(* Two fibers that race here both read the same bytes and keep an equal
   value. *)
let read : file option Atomic.t = Atomic.make None

let shipped () =
  match Atomic.get read with
  | Some file -> file
  | None ->
    let file =
      match file (Runtime_model_services_file.read ()) with
      | Ok file -> file
      | Error errors -> Runtime_model_services_file.refuse (text_of_errors errors)
    in
    Atomic.set read (Some file);
    file
;;

let find service =
  List.find_opt (fun row -> Runtime_service.equal row.service service) (shipped ()).services
;;

let label service =
  match find service, Runtime_service.label service with
  | Some row, (Some _ | None) -> row.label
  | None, Some label -> label
  | None, None ->
    let name = Runtime_service.name service in
    Option.value (List.assoc_opt name (shipped ()).names) ~default:name
;;

let antigravity_pools () =
  find (Acp Antigravity)
  |> Option.fold ~none:[] ~some:(fun row -> row.models)
  |> List.filter_map (fun { id; quota_pool; max_context = _; efforts = _ } ->
    Option.map (fun pool -> id, pool) quota_pool)
;;
