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

let entries client catalog =
  let suggested = match client with
    | Claude_code -> Catalog.Claude_code
    | Codex -> Catalog.Codex in
  Catalog.model_entries catalog
  |> List.filter (fun (entry : Catalog.model_entry) -> List.mem suggested entry.suggested_clients)

let exact_entries ~prefer_bare model entries =
  let requested = Model_id.of_string model in
  let exact = List.filter (fun (entry : Catalog.model_entry) ->
      match requested with
      | Error _ -> false
      | Ok requested ->
        let same raw = match Model_id.of_string raw with
          | Ok id -> Model_id.equal id requested
          | Error _ -> false in
        Model_id.equal entry.model_id requested
        || Option.fold ~none:false ~some:(List.exists same) entry.supported_models)
      entries in
  if prefer_bare then
    match List.filter (fun (entry : Catalog.model_entry) -> Option.is_none entry.provider_name) exact with
    | [] -> exact
    | bare -> bare
  else exact

let image_input ~prefer_bare model entries =
  let values = exact_entries ~prefer_bare model entries
    |> List.map (fun (entry : Catalog.model_entry) ->
         match entry.supports_image_input with
         | Some _ as declared -> declared
         | None ->
           Option.bind entry.base_label (fun preset ->
             (Llm_provider.Capability_profile.capabilities_of_preset preset).declared_image_input))
    |> List.sort_uniq (Option.compare Bool.compare) in
  match values with [ value ] -> value | [] | _ :: _ -> None

let context ?(prefer_bare = false) model entries =
  let contexts = exact_entries ~prefer_bare model entries
    |> List.filter_map (fun (entry : Catalog.model_entry) ->
         match entry.max_context_tokens with
         | Some context when context > 0 -> Some context
         | Some _ | None -> None)
    |> List.sort_uniq Int.compare in
  match contexts with [ context ] -> Some context | [] | _ :: _ -> None

let client_efforts ~prefer_bare model entries =
  let values = exact_entries ~prefer_bare model entries
    |> List.map (fun (entry : Catalog.model_entry) -> entry.suggested_client_efforts)
    |> List.sort_uniq (List.compare Llm_provider.Reasoning_effort.compare) in
  match values with
  | [ efforts ] -> Some efforts
  | [] -> Some []
  | _ :: _ :: _ -> None

let models client catalog =
  let entries = entries client catalog in
  (* Bare rows describe the native Codex client; a provider-scoped row is a
     direct API with its own limits. *)
  let prefer_bare, entries = match client with
    | Codex ->
      true, List.filter (fun (entry : Catalog.model_entry) -> Option.is_none entry.provider_name) entries
    | Claude_code -> false, entries in
  entries
  |> List.map (fun (entry : Catalog.model_entry) -> Model_id.to_string entry.model_id)
  |> List.sort_uniq String.compare
  |> List.concat_map (fun api_name ->
       match context ~prefer_bare api_name entries, client_efforts ~prefer_bare api_name entries with
       | Some max_context, Some efforts ->
         let supports_image_input = image_input ~prefer_bare api_name entries in
         (match efforts with
          | [] ->
            [ { id = api_name; api_name; reasoning_effort = None; max_context; supports_image_input } ]
          | _ :: _ ->
            List.map (fun effort ->
              { id = api_name ^ "-" ^ Llm_provider.Reasoning_effort.to_string effort
              ; api_name
              ; reasoning_effort = Some effort
              ; max_context
              ; supports_image_input
              }) efforts)
       | None, _ | _, None -> [])
