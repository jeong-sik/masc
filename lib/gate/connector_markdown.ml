let escape_cell value =
  let value = Secret_patterns.redact_text value in
  let out = Buffer.create (String.length value) in
  String.iter (function
    | '\n' | '\r' -> Buffer.add_char out ' '
    | ('\\' | '|' | '`' | '<' | '>' | '[' | ']' | '*' | '_' | '~' | '&') as ch ->
      Buffer.add_char out '\\'; Buffer.add_char out ch
    | ch -> Buffer.add_char out ch) value;
  Buffer.contents out

let table ~header ~rows =
  match header, rows with
  | [], _ | _, [] -> None
  | _ :: _, _ :: _ ->
    let width = List.length header in
    if List.exists (fun row -> List.compare_length_with row width <> 0) rows then None
    else
      let line cells = "| " ^ String.concat " | " (List.map escape_cell cells) ^ " |" in
      let separator = line (List.map (fun _ -> "---") header) in
      Some (String.concat "\n" (line header :: separator :: List.map line rows))
;;
