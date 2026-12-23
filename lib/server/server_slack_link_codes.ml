(* See the interface. *)

let store = Slack_account.Link_codes.create ()
let owners = Slack_account.Owner_codes.create ()

module Installation = Oidc_login_transaction.Slack_link

(* Only a verified bot chooses the app-specific sign-in client and
   the workspace. No browser-supplied app ID enters this choice. *)
let installation engine =
  let keeper_name = Authz_types.Engine_name.to_string engine in
  match Slack_apps.open_keeper_bot ~keeper_name with
  | Some (bot, _) when bot.bot_app_id <> "" ->
    Authz_types.Slack_team_id.of_string bot.team_id
    |> Result.to_option
    |> Option.map (fun team_id -> { Installation.app_id = bot.bot_app_id; team_id })
  | Some _ | None -> None
;;

let still_installed engine ({ app_id; team_id } : Installation.installation) =
  match installation engine with
  | Some current ->
    String.equal current.app_id app_id && Authz_types.Slack_team_id.equal current.team_id team_id
  | None -> false
;;
