type fields =
  | Stream_only
  | Stream_with_usage

let members = function
  | Stream_only -> [ "stream", `Bool true ]
  | Stream_with_usage ->
    [ "stream_options", `Assoc [ "include_usage", `Bool true ]; "stream", `Bool true ]
;;

let encode ~fields json =
  match json with
  | `Assoc request ->
    let added = members fields in
    let kept = List.filter (fun (key, _) -> not (List.mem_assoc key added)) request in
    Ok (Compact_json.to_string (`Assoc (added @ kept)))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "request body is not a JSON object"
;;
