(* A gateway takes its policy from runtime.toml before it checks its token,
   so a connector without one still shows what the file says. Until then these
   hold what the shipped runtime.toml says. *)
let discord_policy = Atomic.make Discord_gateway_state.Mention_or_thread
let slack_policy = Atomic.make Slack_gateway_state.Mention_or_thread
let discord () = Atomic.get discord_policy
let slack () = Atomic.get slack_policy

let put cell ~connector_id policy =
  if Atomic.exchange cell policy <> policy
  then Gate_connector_announce.changed ~connector_id
;;

let set_discord = put discord_policy ~connector_id:Gate_connector_announce.discord
let set_slack = put slack_policy ~connector_id:Gate_connector_announce.slack
