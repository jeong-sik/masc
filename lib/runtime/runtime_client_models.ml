module Catalog = Llm_provider.Model_catalog
module Model_id = Llm_provider.Model_identifiers.Model_id

(* Catalog model families are selectable suggestions, not account entitlement.
   Broad fallback rows such as [gpt], [cc:] or [claude_code] are not
   concrete CLI model ids. *)
type client =
  | Claude_code
  | Codex

type model =
  { id : string
  ; api_name : string
  ; reasoning_effort : Llm_provider.Reasoning_effort.t option
  ; max_context : int
  ; supports_image_input : bool option
  }

let model_fields (model : model) : (string * Yojson.Safe.t) list =
  [ "id", `String model.id
  ; "api_name", `String model.api_name
  ; ( "reasoning_effort"
    , match model.reasoning_effort with
      | Some effort -> `String (Llm_provider.Reasoning_effort.to_string effort)
      | None -> `Null )
  ; "max_context", `Int model.max_context
  ; ( "supports_image_input"
    , match model.supports_image_input with
      | Some value -> `Bool value
      | None -> `Null )
  ]
;;

let suggested_entries ?provider client rows =
  let suggested = match client with
    | Claude_code -> Catalog.Claude_code
    | Codex -> Catalog.Codex
  in
  (* A direct HTTP row can name the same model with different limits.
     Only a provider-qualified query asks for that surface. *)
  List.filter (fun (entry : Catalog.model_entry) ->
    List.mem suggested entry.suggested_clients
    && (match client, provider with
        | Codex, None -> Option.is_none entry.provider_name
        | Claude_code, _ | Codex, Some _ -> true)) rows
;;

let names (entry : Catalog.model_entry) =
  let supported = match entry.supported_models with
    | None -> []
    | Some names -> List.filter_map (fun name ->
        Model_id.of_string name |> Result.to_option) names
  in
  entry.model_id :: supported
;;

let agreed equal = function
  | first :: rest when List.for_all (equal first) rest -> Some first
  | [] | _ :: _ -> None
;;

let context entries =
  List.filter_map (fun (entry : Catalog.model_entry) ->
    match entry.max_context_tokens with
    | Some count when count > 0 -> Some count
    | Some _ | None -> None) entries
  |> agreed Int.equal
;;

let image_input entries =
  List.map (fun (entry : Catalog.model_entry) ->
    match entry.supports_image_input with
    | Some _ as declared -> declared
    | None -> Option.bind entry.base_label (fun preset ->
        (Llm_provider.Capability_profile.capabilities_of_preset preset).declared_image_input))
    entries
  |> agreed (Option.equal Bool.equal)
  |> Option.join
;;

let client_efforts entries =
  List.map (fun (entry : Catalog.model_entry) -> entry.suggested_client_efforts) entries
  |> agreed (List.equal Llm_provider.Reasoning_effort.equal)
;;

let models client catalog =
  let module Index = Runtime_declaration_index in
  let entries = suggested_entries client (Catalog.model_entries catalog) in
  (* Suggestions keep the catalog's spelling. Lookup also includes aliases
     from [supported_models], using the same equality as a one-model query. *)
  let key id = (Model_id.equality_key id :> string) in
  let index =
    List.concat_map (fun row -> List.map (fun name -> key name, row) (names row)) entries
    |> Index.make ~key:fst
  in
  let choices = entries
  |> List.map (fun (entry : Catalog.model_entry) -> entry.model_id)
  |> List.sort_uniq (fun a b -> String.compare (Model_id.to_string a) (Model_id.to_string b))
  |> List.concat_map (fun model_id ->
       let api_name = Model_id.to_string model_id in
       let group = Index.matching index (key model_id) |> List.map snd in
       match context group, client_efforts group with
       | Some max_context, Some efforts ->
         let supports_image_input = image_input group in
         let model id reasoning_effort =
           { id; api_name; reasoning_effort; max_context; supports_image_input }
         in
         (match efforts with
          | [] -> [model api_name None]
          | _ :: _ -> List.map (fun effort ->
              model (api_name ^ "-" ^ Llm_provider.Reasoning_effort.to_string effort)
                (Some effort)) efforts)
       | None, _ | _, None -> [])
  in
  (* A wire model called "alpha-high" and the "high" setting on "alpha"
     have the same selection id. Neither can be requested unambiguously. *)
  let choices_by_id = Index.make ~key:(fun (m : model) -> m.id) choices in
  List.filter (fun row -> match Index.matching choices_by_id row.id with
      | [_] -> true
      | [] | _ :: _ :: _ -> false) choices
;;

let models_for_snapshot client declarations =
  match Llm_provider.Catalog_snapshot.models declarations with
  | Some catalog -> Ok (models client catalog)
  | None -> Error "The selected catalog has no model declarations."
;;

let accepted_efforts entries =
  List.map
    (fun (entry : Catalog.model_entry) ->
       Option.map
         (List.filter_map Llm_provider.Reasoning_effort.of_string)
         entry.accepted_reasoning_efforts)
    entries
  |> agreed (Option.equal (List.equal Llm_provider.Reasoning_effort.equal))
  |> Option.join
;;

(* The rows that describe one exact model. *)
let rows_in_snapshot ?client ?provider declarations model =
  let module Snapshot = Llm_provider.Catalog_snapshot in
  let for_client rows = match client with
    | None -> rows
    | Some client -> suggested_entries ?provider client rows
  in
  let matching requested rows =
    List.filter (fun row -> List.exists (Model_id.equal requested) (names row)) (for_client rows)
  in
  match Model_id.of_string model with
  | Error _ -> []
  | Ok requested ->
    match provider with
    | None ->
      (match Snapshot.models declarations with
       | None -> []
       | Some catalog -> matching requested (Catalog.model_entries catalog))
    | Some id ->
      let provider = Catalog.Declared_provider id in
      match Snapshot.find declarations id, Snapshot.model_catalog_for_provider declarations provider with
      | None, _ | Some _, None -> []
      | Some _, Some catalog ->
        (* The same exact row owns lookup and listing. Only an absent row
           allows another model's explicit supported name to supply a fact. *)
        (match Catalog.lookup_model_for_provider catalog ~provider ~model_id:requested with
         | Some row -> for_client [row]
         | None -> matching requested (Catalog.model_entries_for_provider catalog ~provider))
;;

let context_in_snapshot ?client ?provider declarations model =
  context (rows_in_snapshot ?client ?provider declarations model)
;;

let efforts_in_snapshot ?client ?provider declarations model =
  accepted_efforts (rows_in_snapshot ?client ?provider declarations model)
;;

let recommended_temperature_in_snapshot ~provider declarations model =
  List.map
    (fun (entry : Catalog.model_entry) -> entry.recommended_temperature)
    (rows_in_snapshot ~provider declarations model)
  |> agreed (Option.equal Float.equal)
  |> Option.join
;;
