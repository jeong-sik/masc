open Result.Syntax

let hex = function '0'..'9' | 'a'..'f' | 'A'..'F' -> true | _ -> false

let valid_escapes s =
  let rec loop start =
    match String.index_from_opt s start '%' with
    | None -> true
    | Some i -> i + 2 < String.length s && hex s.[i+1] && hex s.[i+2] && loop (i+3) in
  loop 0

let media_type header =
  let value = match String.index_opt header ';' with
    | None -> header | Some i -> String.sub header 0 i in
  String.lowercase_ascii (String.trim value)

let parse_body body =
  if not (String.is_valid_utf_8 body) then Error "webhook body is not UTF-8"
  else
    try
      let json = Yojson.Safe.from_string body in
      let* _ = Lane_addon_json.canonical json in
      Ok json
    with Yojson.Json_error _ | Stack_overflow -> Error "webhook body is not valid JSON"
