type t =
  | Person of { team_id : string }
  | Bot
  | Unknown

let of_user_info (info : Slack_rest_client.user_info_ok) =
  match info.is_bot, info.team_id with
  | Some true, (Some _ | None) -> Bot
  | Some false, Some team_id -> Person { team_id }
  | Some false, None | None, (Some _ | None) -> Unknown
;;
