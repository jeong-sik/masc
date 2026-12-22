open Runtime_toml_base
module Schema = Runtime_schema
module Number = Runtime_number_key

let ( let* ) = Result.bind
let services_key = "services"
let accounts_key = "accounts"
let start_key = "start"
let models_key = "models"
let services_path = Ns.(path Runtime) services_key
let table_segments service = [ Ns.(key Runtime); services_key; Runtime_service.name service ]
let model_segments service name = table_segments service @ [ models_key; name ]
let service_path service = Toml_line_editor.render_path (table_segments service)
let model_path service name = Toml_line_editor.render_path (model_segments service name)

(* --- Accounts --- *)

let account_refusals ~path ~providers ~service names =
  List.concat
    (List.mapi
       (fun index name ->
          if List.exists (String.equal name) (List.take index names)
          then error path (Printf.sprintf "account %S is written twice" name)
          else (
            match List.find_opt (fun (p : Schema.provider) -> String.equal p.id name) providers with
            | None -> error path (Printf.sprintf "no account is called %S" name)
            | Some provider ->
              let answers = Schema.service_of_provider provider in
              if Runtime_service.equal answers service
              then []
              else
                error
                  path
                  (Printf.sprintf
                     "account %S answers for service %S, not %S"
                     name
                     (Runtime_service.name answers)
                     (Runtime_service.name service))))
       names)
;;

let account_names ~path ~providers ~service tbl =
  let* names =
    typed_find "an array of account ids" path tbl accounts_key (Otoml.get_array Otoml.get_string)
  in
  match names with
  | None -> Ok None
  | Some names ->
    let* () =
      no_errors (account_refusals ~path:(dotted [ path; accounts_key ]) ~providers ~service names)
    in
    Ok (Some names)
;;

(* --- Where a walk enters --- *)

let start_name : Runtime_lane.order -> string = function
  | Fixed -> "first"
  | Spread_by_keeper -> "by_keeper"
;;

let starts =
  List.map (fun start -> start_name start, start) [ Runtime_lane.Fixed; Spread_by_keeper ]
;;

let start_of ~path tbl =
  let* raw = typed_find "a string" path tbl start_key Otoml.get_string in
  match raw with
  | None -> Ok Runtime_lane.Fixed
  | Some raw ->
    List.assoc_opt raw starts
    |> Option.to_result
         ~none:
           (error
              (dotted [ path; start_key ])
              (Printf.sprintf
                 "unknown start %S; expected %s"
                 raw
                 (String.concat " or " (List.map fst starts))))
;;

(* --- Models the catalog does not describe --- *)

let tools_support_key = "tools-support"
let thinking_support_key = "thinking-support"
let client_fact_keys = [ Number.(name Max_context); Number.capabilities_table ]
let price_keys = Number.[ name Price_input; name Price_output ]
let http_fact_keys = (tools_support_key :: thinking_support_key :: "streaming" :: client_fact_keys) @ price_keys

let service_model ~service (name, value) =
  let path = model_path service name in
  let* fields = table_fields ~path ~what:"a model" value in
  let* () =
    match (service : Runtime_service.t) with
    | Claude_code | Codex | Acp _ -> only_keys ~path client_fact_keys fields
    | Http _ ->
      let* () = only_keys ~path http_fact_keys fields in
      if List.mem_assoc tools_support_key fields
      then Ok ()
      else
        (* Left out, the model would answer with no tools and no word why. *)
        Error
          (error
             (dotted [ path; tools_support_key ])
             "say whether the model takes tools: true or false")
  in
  let prices, facts = List.partition (fun (key, _) -> List.mem key price_keys) fields in
  let* spec =
    Result.bind
      (Runtime_toml_models.parse_model_row ~path name (Otoml.TomlTable facts))
      (single_row ~path)
  in
  let* priced =
    Result.bind
      (Runtime_toml_bindings.parse_binding_row
         ~path
         ~table_key:None
         (Runtime_service.name service)
         name
         (Otoml.TomlTable prices))
      (single_row ~path)
  in
  (* The startup check refuses an HTTP model neither the catalog nor the file
     vouches for. A model written down here is vouched for, with or without a
     table of what it can do. *)
  let spec =
    match service, spec.Schema.capabilities with
    | Http _, None -> { spec with capabilities = Some Schema.model_capabilities_default }
    | Http _, Some _ | (Claude_code | Codex | Acp _), (Some _ | None) -> spec
  in
  Ok { Schema.spec; price_input = priced.price_input; price_output = priced.price_output }
;;

(* --- Services --- *)

let accounts_that_are_on ~providers name =
  List.filter_map
    (fun (provider : Schema.provider) ->
       if provider.enabled && Runtime_service.equal (Schema.service_of_provider provider) name
       then Some provider.id
       else None)
    providers
;;

(* The accounts of a service whose file says nothing about them. *)
let unstated_accounts ~providers name : Schema.service_accounts =
  match accounts_that_are_on ~providers name with
  | [] -> Nobody
  | [ account ] -> Only account
  | _ :: _ :: _ as several -> Undecided several
;;

let service ~providers tables name =
  match List.assoc_opt (Runtime_service.name name) tables with
  | None ->
    Ok
      { Schema.name
      ; accounts = unstated_accounts ~providers name
      ; start = Runtime_lane.Fixed
      ; models = []
      }
  | Some value ->
    let path = service_path name in
    let* fields = table_fields ~path ~what:"a service" value in
    let* () = only_keys ~path [ accounts_key; start_key; models_key ] fields in
    let* accounts = account_names ~path ~providers ~service:name value in
    let* start = start_of ~path value in
    let* models =
      match List.assoc_opt models_key fields with
      | None -> Ok []
      | Some value ->
        let path = dotted [ path; models_key ] in
        let* fields = table_fields ~path ~what:"the models of a service" value in
        partition_results (List.map (service_model ~service:name) fields)
    in
    let accounts : Schema.service_accounts =
      match accounts with
      | Some accounts -> In_order accounts
      | None -> unstated_accounts ~providers name
    in
    Ok { Schema.name; accounts; start; models }
;;

let client_name_refusals ~providers =
  let refusal (provider : Schema.provider) =
    match Schema.service_of_provider provider with
    | Claude_code | Codex | Acp _ -> []
    | Http name ->
      (match Runtime_service.of_name name with
       | Http _ -> []
       | Claude_code | Codex | Acp _ ->
         error
           (Ns.(path Providers) provider.id)
           (Printf.sprintf
              "%S is the name of an official client; an HTTP account needs another"
              name))
  in
  List.concat_map refusal providers
;;

let parse ~providers toml =
  let* tables =
    match Otoml.find_opt toml Fun.id [ Ns.(key Runtime); services_key ] with
    | None -> Ok []
    | Some value -> table_fields ~path:services_path ~what:"[runtime.services]" value
  in
  let names =
    List.map Schema.service_of_provider providers
    @ List.map (fun (name, _) -> Runtime_service.of_name name) tables
  in
  let once =
    List.filteri
      (fun index name -> not (List.exists (Runtime_service.equal name) (List.take index names)))
      names
  in
  partition_results (List.map (service ~providers tables) once)
;;
