let spell_cell value =
  let out = Buffer.create (String.length value) in
  String.iter (function
    | '\n' | '\r' -> Buffer.add_char out ' '
    | ('\\' | '|' | '`' | '<' | '>' | '[' | ']' | '*' | '_' | '~' | '&') as ch ->
      Buffer.add_char out '\\'; Buffer.add_char out ch
    | ch -> Buffer.add_char out ch) value;
  Buffer.contents out

(* The mask over the whole message runs later, when the message has a
   Keeper. A token with an underscore then reads [ghp\_...], which no
   pattern knows, and whoever draws the table takes the backslash off. *)
let escape_cell value = spell_cell (Secret_patterns.redact_text value)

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
