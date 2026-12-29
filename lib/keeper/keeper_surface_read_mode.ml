type surface_read_mode =
  | Local_lane
  | Message_file
  | Discord_channel
  | Messages  (* a Discord channel's or a Slack channel's, by [surface] *)
  | Discord_members
  | Discord_member
  | Emojis  (* a Discord server's or the Slack workspace's, by [surface] *)
  | Discord_roles
  | Discord_channels
  | Slack_thread
  | Slack_templates
[@@deriving enumerate]

let surface_read_mode_label = function
  | Local_lane -> "local"
  | Message_file -> "file"
  | Discord_channel -> "channel"
  | Messages -> "messages"
  | Discord_members -> "members"
  | Discord_member -> "member"
  | Emojis -> "emojis"
  | Discord_roles -> "roles"
  | Discord_channels -> "channels"
  | Slack_thread -> "thread"
  | Slack_templates -> "templates"
;;

let surface_read_mode_of_args args =
  let open Result.Syntax in
  let* requested = Keeper_surface_call.strict_string_opt "mode" args in
  match requested with
  | None -> Ok Local_lane
  | Some name ->
    match List.find_opt (fun mode -> surface_read_mode_label mode = name) all_of_surface_read_mode with
    | Some mode -> Ok mode
    | None ->
      Error (Printf.sprintf "mode %S is invalid. Expected one of %s" name
               (String.concat ", " (List.map surface_read_mode_label all_of_surface_read_mode)))
;;
