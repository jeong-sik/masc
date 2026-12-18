(** See refusal_sentence.mli. *)

let field = "error"

let of_body body =
  match Yojson.Safe.from_string body with
  | `Assoc fields ->
    (match List.filter (fun (name, _) -> String.equal name field) fields with
     | [ (_, `String sentence) ] -> Some (Tui_terminal_text.sanitize_terminal_text sentence)
     | [ (_, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)) ]
     | [] | _ :: _ :: _ -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
  | exception Yojson.Json_error (_ : string) -> None
