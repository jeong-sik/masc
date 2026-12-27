module Gw = Slack_gateway_state
open Result.Syntax

(* Slack threads share the parent channel id, so the conversation id is keyed
   on the channel alone (unlike Discord's guild:channel). Consumed by the gate
   recorder to thread the persisted user line. *)
let slack_conversation_id ~channel_id = Printf.sprintf "slack:channel:%s" channel_id

(* RFC a-keeper-has-its-own-slack-app §3.8: every DM of a Keeper's own app
   is that Keeper's, so a DM carries the app's workspace in its
   continuation and [keeper_surface_post] can answer in it. [app_mention]
   carries no conversation kind; Slack sends a DM as [message.im], so
   [None] is a channel. *)
let slack_continuation ~(app : Server_slack_gateway_app.gateway_app) ~registration ~conversation ~channel_id ~thread_ts
    ~user_id ~sender_team_id =
  let team_id = Some app.team_id in
  let* channel =
    match (conversation : Gw.conversation_kind option) with
    | Some (Gw.Direct_message | Gw.App_home_messages) ->
      Keeper_continuation_channel.slack_direct_message ~sender_team_id
        ~direct_messages_team_id:app.team_id ~team_id ~channel_id ~thread_ts ~user_id
    | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message)
    | None ->
      Keeper_continuation_channel.slack ~sender_team_id ~team_id ~channel_id ~thread_ts ~user_id
  in
  match registration with
  | Some id -> Keeper_continuation_channel.with_slack_registration channel id
  | None -> Ok channel

(* A fork answers in a channel thread, so only a channel message is a
   candidate. A DM, a group DM and the app's Home tab stay ordinary turns.
   [None] is a channel only for an [app_mention]: the event carries no
   [channel_type], and Slack does not send it for a DM
   (docs.slack.dev/reference/events/app_mention). A message event whose
   [channel_type] is absent or unnamed is not known to be a channel. *)
let fork_conversation ~conversation ~is_app_mention =
  match conversation, is_app_mention with
  | Some (Gw.Public_channel | Gw.Private_channel), _ -> true
  | Some (Gw.Direct_message | Gw.Group_direct_message | Gw.App_home_messages), _ -> false
  | None, true -> true
  | None, false -> false

(* A guest enters the Keeper's ordinary queue. Forks cannot carry guest
   authority, and only an owner's message brings what its writer was viewing,
   gets a receipt reaction, or makes the app ask Slack for a name. A guest's
   reads by the names on record. *)
type writer = Owner_message | Guest_message

let slack_delivery ~(app : Server_slack_gateway_app.gateway_app) ~writer ~registration ~bot_user_id ~conversation ~is_app_mention ~channel_id
    ~channel_name ~reply_to_thread_ts ~user_id ~sender_team_id ~ts ~mentions ~source_has_attachments
    ~attachments
  : (Gate_keeper_backend.connector_delivery, string) result
  =
  let open Result.Syntax in
  let eligible =
    writer = Owner_message && fork_conversation ~conversation ~is_app_mention
    && not source_has_attachments && attachments = []
  in
  let* fork_candidate =
    if not eligible then Ok None
    else
      match bot_user_id with
      | Some receiver ->
        Keeper_fork_dialogue.address
          ~route:(Keeper_fork_dialogue.Slack
                    { root = reply_to_thread_ts; sender_team = sender_team_id })
          ~workspace:app.team_id ~channel:channel_id ~speaker:user_id ~receiver ~message:ts
        |> Result.map Option.some
      | None -> Ok None
  in
  Result.map
    (fun continuation_channel ->
       { Gate_keeper_backend.continuation_channel
       ; fork_candidate
       ; mention_source = Gate_keeper_backend.Recorded_mentions mentions
       ; surface =
           Surface_ref.Slack
             { team_id = Some app.team_id
             ; channel_id
             ; channel_name
             ; thread_ts = Some reply_to_thread_ts
             }
       ; conversation_id = Some (slack_conversation_id ~channel_id)
       ; external_message_id = Some ts
       ; attachments
       ; workspace_id = Some app.team_id
       })
    (slack_continuation ~app ~registration ~conversation
       ~channel_id ~thread_ts:(Some reply_to_thread_ts) ~user_id ~sender_team_id)
