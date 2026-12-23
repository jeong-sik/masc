open Board_types

type ('observation, 'row, 'row_error, 'diagnostic, 'failure) t =
  | Complete of { observation : 'observation; rows : 'row list;
                  diagnostics : 'diagnostic list; entries : Source_file.entries }
  | Partial of { observation : 'observation; rows : 'row list;
                 errors : 'row_error list; diagnostics : 'diagnostic list;
                 entries : Source_file.entries }
  | Unavailable of { failure : 'failure; diagnostics : 'diagnostic list;
                     seen : Source_file.seen }

let of_bytes ~row_of_json ~invalid_json ~invalid_row ~observation ~diagnostics ~entries bytes =
  let rows = ref [] and errors = ref [] in
  String.split_on_char '\n' bytes |> List.iteri (fun index text ->
    let line = index + 1 in
    if String.trim text <> "" then
      match Yojson.Safe.from_string text with
      | json ->
        (match row_of_json json with
         | Some row -> rows := row :: !rows
         | None -> errors := invalid_row ~line :: !errors)
      | exception Yojson.Json_error detail -> errors := invalid_json ~line ~detail :: !errors);
  let rows = List.rev !rows in
  match List.rev !errors with
  | [] -> Complete { observation; rows; diagnostics; entries }
  | errors -> Partial { observation; rows; errors; diagnostics; entries }

let diagnostics = function
  | Complete { diagnostics; _ } | Partial { diagnostics; _ } | Unavailable { diagnostics; _ } -> diagnostics

let row_count = function
  | Complete { rows; _ } -> Some (List.length rows)
  | Partial _ | Unavailable _ -> None
