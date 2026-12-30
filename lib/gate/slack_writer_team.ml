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

(* Preserve an ordinary post's author and rich content when only its
   profile identifies the bot. A handoff still requires explicit bot_id. *)
let marker kind message =
  match Json_util.assoc_member_opt "bot_id" message, Json_util.assoc_member_opt "bot_profile" message with
  | None, None -> Ok None
  | Some (`String id), _ -> Ok (Some id)
  | None, Some (`Assoc _ as profile) when kind = `Message ->
    (match Json_util.assoc_string_opt "id" profile with
     | Some _ as bot -> Ok bot
     | None -> invalid)
  | Some _, _ | None, Some _ -> invalid
;;

(* REST pages have passed the key check at parse time, whereas a Socket
   Mode event arrives as decoded JSON. *)
let read ~check_bot kind message =
  let* bot = marker kind message in
  match bot with
  | None -> Ok (None, person_team message)
  | Some id ->
    let* () = check_bot message in
    let+ team = bot_team ~id message in
    Some id, team
;;

let checked_message kind message =
  let check_bot json =
    match Gate_rest_json.of_yojson ~context:"Slack bot message" json with
    | Ok _ -> Ok ()
    | Error _ -> invalid
  in
  read ~check_bot kind message
;;

let history_author message =
  match read ~check_bot:(fun _ -> Ok ()) `Message message with
  | Ok author -> author
  | Error `Invalid_bot_identity ->
    (* Retain an explicit marker on a historical post even when its
       inconsistent workspace cannot be attributed. *)
    Json_util.assoc_string_opt "bot_id" message, None
;;

let of_message message = snd (history_author message)
