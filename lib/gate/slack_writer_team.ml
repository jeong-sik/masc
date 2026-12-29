let of_message message =
  let writer = Json_util.assoc_string_opt "user_team" message in
  let ordinary () =
    match writer with
    | Some _ -> writer
    | None -> Json_util.assoc_string_opt "team" message
  in
  match Json_util.assoc_string_opt "bot_id" message, Json_util.assoc_object_opt "bot_profile" message with
  | Some id, Some profile ->
    let bot = Json_util.assoc_string_opt "id" profile in
    (match bot, Json_util.assoc_string_opt "team_id" profile with
     | Some other, _ when not (String.equal other id) -> None
     | _, Some team when Option.for_all (String.equal team) writer -> Some team
     | _, Some _ -> None
     | _, None -> ordinary ())
  | _ -> ordinary ()
;;
