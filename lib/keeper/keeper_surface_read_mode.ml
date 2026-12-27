type surface_read_mode =
  | Local_lane
  | Discord_channel
  | Messages  (* a Discord channel's or a Slack channel's, by [surface] *)
  | Discord_members
  | Discord_member
  | Emojis  (* a Discord server's or the Slack workspace's, by [surface] *)
  | Discord_roles
  | Discord_channels
  | Slack_thread
  | Slack_templates

let surface_read_mode_of_args args =
  let raw_mode =
    match args with
    | `Assoc fields ->
      (match List.assoc_opt "mode" fields with
       | None -> Ok None
       | Some (`String value) -> Ok (Some value)
       | Some _ -> Error "mode must be a string")
    | _ -> Error "tool arguments must be a JSON object"
  in
  match raw_mode with
  | Error message -> Error message
  | Ok None -> Ok Local_lane
  | Ok (Some raw) ->
    (match raw with
     | "local" -> Ok Local_lane
     | "channel" -> Ok Discord_channel
     | "messages" -> Ok Messages
     | "members" -> Ok Discord_members
     | "member" -> Ok Discord_member
     | "emojis" -> Ok Emojis
     | "roles" -> Ok Discord_roles
     | "channels" -> Ok Discord_channels
     | "thread" -> Ok Slack_thread
     | "templates" -> Ok Slack_templates
     | other ->
       Error
         (Printf.sprintf
            "mode %S is invalid; expected local, channel, messages, members, member, \
             emojis, roles, channels, thread, or templates"
            other))
;;

let surface_read_mode_label = function
  | Local_lane -> "local"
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
