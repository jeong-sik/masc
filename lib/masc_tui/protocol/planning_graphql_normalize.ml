let rec normalize_unions : Yojson.Safe.t -> Yojson.Safe.t = function
  | `Assoc fields -> (
      let typename = ref None in
      let rev_rest =
        List.fold_left
          (fun acc (key, value) ->
            if String.equal key "__typename" then (
              (match value with
              | `String tag -> typename := Some tag
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _
              | `List _ ->
                  typename := None);
              acc)
            else (key, normalize_unions value) :: acc)
          [] fields
      in
      let normalized_fields = List.rev rev_rest in
      match !typename with
      | Some tag -> `List [ `String tag; `Assoc normalized_fields ]
      | None ->
          if List.exists (fun (k, _) -> String.equal k "__typename") fields then
            `Assoc
              (List.map (fun (k, v) -> (k, normalize_unions v)) fields)
          else `Assoc normalized_fields)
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
