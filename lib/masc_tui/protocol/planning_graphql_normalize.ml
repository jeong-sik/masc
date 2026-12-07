let rec normalize_unions : Yojson.Safe.t -> Yojson.Safe.t = function
  | `Assoc fields -> (
      let normalized =
        List.map (fun (key, value) -> (key, normalize_unions value)) fields
      in
      let typename =
        List.fold_left
          (fun acc (key, value) ->
            if String.equal key "__typename" then
              match value with
              | `String tag -> Some tag
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _
              | `List _ ->
                  None
            else acc)
          None normalized
      in
      match typename with
      | Some tag ->
          let rest =
            List.filter (fun (key, _) -> not (String.equal key "__typename")) normalized
          in
          `List [ `String tag; `Assoc rest ]
      | None -> `Assoc normalized)
  | `List items -> `List (List.map normalize_unions items)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _) as scalar ->
      scalar

let first_error_message = function
  | `Assoc fields -> (
      match List.assoc_opt "message" fields with
      | Some (`String msg) when not (String.equal (String.trim msg) "") ->
          String.trim msg
      | Some _ | None -> "GraphQL query returned an error")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      "GraphQL query returned an error"

let extract_normalized_data (envelope : Yojson.Safe.t) =
  match envelope with
  | `Assoc fields -> (
      match List.assoc_opt "errors" fields with
      | Some (`List (first :: _)) -> Error (first_error_message first)
      | Some (`List []) | Some `Null | None -> (
          match List.assoc_opt "data" fields with
          | Some (`Assoc _ as data) -> Ok (normalize_unions data)
          | Some _ | None ->
              Error "GraphQL response must contain a JSON object 'data' field")
      | Some _ -> Error "GraphQL response 'errors' field must be an array")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "GraphQL response envelope must be a JSON object"
