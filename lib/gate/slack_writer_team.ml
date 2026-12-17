let non_blank = function
  | Some s when not (String.equal (String.trim s) "") -> Some s
  | Some _ | None -> None
;;

let string_member key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some (`String s) -> Some s
     | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let of_message message =
  match non_blank (string_member "user_team" message) with
  | Some _ as team -> team
  | None -> non_blank (string_member "team" message)
;;
