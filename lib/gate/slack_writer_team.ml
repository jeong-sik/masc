open Result.Syntax

let invalid = Error `Invalid_bot_identity

let optional_id name message =
  match Json_util.assoc_member_opt name message with
  | None -> Ok None
  | Some (`String id) when String.trim id <> "" -> Ok (Some id)
  | Some _ -> invalid
;;

(* The event's [team] may name the host of a shared channel. Only an
   explicit [user_team] must agree with the bot's own workspace. *)
let bot_team ~id message =
  let* writer = optional_id "user_team" message in
  let* team = optional_id "team" message in
  let ordinary = match writer with Some _ -> writer | None -> team in
  match Json_util.assoc_member_opt "bot_profile" message with
  | None -> Ok ordinary
  | Some (`Assoc _ as profile) ->
    let* bot = optional_id "id" profile in
    let* workspace = optional_id "team_id" profile in
    (match bot, workspace with
     | Some other, _ when not (String.equal other id) -> invalid
     | _, Some t when not (Option.for_all (String.equal t) writer) -> invalid
     | _, Some _ -> Ok workspace
     | _, None -> Ok ordinary)
  | Some _ -> invalid
;;

let person_team message =
  match Json_util.assoc_string_opt "user_team" message with
  | Some _ as writer -> writer
  | None -> Json_util.assoc_string_opt "team" message
;;

(* Only omission means a person. Preserve even an empty string marker
   for the bot gate to reject. REST pages have passed the key check at
   parse time, whereas a Socket Mode event arrives as decoded JSON. *)
let read ~check_bot message =
  match Json_util.assoc_member_opt "bot_id" message with
  | None when Option.is_some (Json_util.assoc_member_opt "bot_profile" message) -> invalid
  | None -> Ok (None, person_team message)
  | Some (`String id) ->
    let* () = check_bot message in
    let+ team = bot_team ~id message in
    Some id, team
  | Some _ -> invalid
;;

let checked_message message =
  let check_bot json =
    match Gate_rest_json.of_yojson ~context:"Slack bot message" json with
    | Ok _ -> Ok ()
    | Error _ -> invalid
  in
  read ~check_bot message
;;

let of_message message =
  match read ~check_bot:(fun _ -> Ok ()) message with
  | Ok (_, team) -> team
  | Error `Invalid_bot_identity -> None
;;
