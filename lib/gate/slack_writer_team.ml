let of_message message =
  match Json_util.assoc_string_opt "user_team" message with
  | Some _ as team -> team
  | None -> Json_util.assoc_string_opt "team" message
;;
