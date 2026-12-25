module Gw = Slack_gateway_state

let ingress_refusal detail = Error (Gw.Retryable_refusal detail)

(* The app a gateway serves: a Keeper's own app (RFC
   a-keeper-has-its-own-slack-app §3.3, §3.4). Every event it receives is
   that Keeper's, and it calls Slack with its own bot token. [team_id] is
   the workspace its [auth.test] named at start. *)
type gateway_app = { keeper_name : string; team_id : string; bot_token : string }

(* A refusal can explain how to obtain access without disclosing a
   Keeper decision. Private follow-ups also require a fresh speaker check.
   Neither callback can undo the decision already recorded on disk. *)
let same_installation (app : gateway_app) check () =
  Slack_apps.permits_delivery ~keeper_name:app.keeper_name ~token:app.bot_token
    (fun ~app_workspace -> String.equal app_workspace app.team_id && check ())

let installation_current app = same_installation app (fun () -> true)
let refusal_notice = installation_current

let socket_status (app : gateway_app) =
  Slack_apps.socket_status ~keeper_name:app.keeper_name ~token:app.bot_token ~team_id:app.team_id

let from_current_socket ~app submit =
  match socket_status app with
  | Current -> submit ()
  | Rechecking -> ingress_refusal "Slack app verification pending"
  | Displaced -> Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed)

(* Controls are not new messages. The caller is the event actor, never the
   app's bot. A missing team in a block action cannot be filled with the
   installation's workspace. Check again after waiting for the Owner. *)
let current_control_app (app : gateway_app) ~event_team_id =
  Option.equal String.equal event_team_id (Some app.team_id)
  && installation_current app ()

let control_authority (app : gateway_app) ~event_team_id ~sender_team_id ~user_id () =
  let { Slack_sender_access.decision; operator_keeper }, registration =
    Slack_sender_access.decide_presser_with_registration (Runtime_account_access.keeper_access_environment ())
      ~keeper:app.keeper_name ~sender_team_id ~sender_user_id:user_id
  in
  match decision with
  | Zone_uncertain uncertain -> Error (Authz_zone.uncertain_to_string uncertain)
  | Linked_and_allowed _ | Linked_not_allowed _ | Guest _ | Guest_refused _
  | Not_linked | Test_operator | No_access_environment | Wrong_installation ->
    let same_team = Option.equal String.equal event_team_id (Some app.team_id) in
    match socket_status app with
    | Rechecking when same_team -> Error "Slack app verification pending"
    | (Current | Rechecking | Displaced) as status ->
      let admitted =
        Connector_laws.admit_control (Slack_sender_access.role decision)
          (same_team && status = Current)
          (Option.equal String.equal sender_team_id (Some app.team_id))
      in
      Ok (admitted, registration, operator_keeper)

let admit_control app ~event_team_id ~sender_team_id ~user_id () =
  control_authority app ~event_team_id ~sender_team_id ~user_id ()
  |> Result.map (fun (admitted, _, _) -> admitted)

let private_follow_up (app : gateway_app) ~sender_team_id ~user_id what =
  same_installation app (fun () ->
    let { Slack_sender_access.decision; operator_keeper } =
      Slack_sender_access.decide_presser (Runtime_account_access.keeper_access_environment ())
        ~keeper:app.keeper_name ~sender_team_id ~sender_user_id:user_id
    in
    Connector_laws.permit_delivery (Slack_sender_access.role decision)
      (Option.equal String.equal sender_team_id (Some app.team_id))
      (what ~operator_keeper))

(* ---------------------------------------------------------------- *)
(* Slack guest and owner admissions                                  *)
(* ---------------------------------------------------------------- *)

(* The verified socket's workspace is independent of the sender's own.
   A wrapper can omit its team, but cannot redirect this installation. *)
let receiver_team (app : gateway_app) ~event_team_id ~gateway_team_id =
  let agrees = Option.fold ~none:true ~some:(String.equal app.team_id) in
  if agrees event_team_id && agrees gateway_team_id && not (String.equal app.team_id "")
  then Some app.team_id
  else None
