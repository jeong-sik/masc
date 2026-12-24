type sender =
  | Route_speaker
  | Sender_keeper of Keeper_identity.Keeper_id.t
  | Agent_session of string

(* Only [Keeper_tool_surface_ops.submit_agent_operation] writes the Agent
   surface, and it writes a sender Keeper exactly for a Keeper's own turn, so
   the Agent surface without one is a [Named_caller]: an MCP client or an HTTP
   tool route. Its [submitted_by] is the name it gave. The Agent surface never
   carries a connector speaker ([Keeper_chat_operation_payload] refuses one). *)
let sender_of_source (source : Keeper_chat_operation_payload.decoded_source) =
  match source.sender_keeper with
  | Some keeper_id -> Sender_keeper keeper_id
  | None ->
    (match source.surface with
     | Surface_ref.Agent -> Agent_session source.submitted_by
     | Surface_ref.Dashboard _
     | Surface_ref.Discord _
     | Surface_ref.Slack _
     | Surface_ref.Webhook _
     | Surface_ref.Broadcast
     | Surface_ref.Gate _ -> Route_speaker)
;;

let person_of_parts ~chat_writer ~sender ~channel ~channel_user_id ~channel_user_name =
  let account () =
    { Keeper_input_speaker.channel =
        (let ch = String.trim channel in
         if ch = "" then "gate" else ch)
    ; user_id = (if String.trim channel_user_id = "" then None else Some channel_user_id)
    ; user_name =
        (let name = String.trim channel_user_name in
         if name = "" then None else Some name)
    }
  in
  match sender, (chat_writer : Keeper_chat_writer.t) with
  | Sender_keeper keeper_id, _ -> Keeper_input_speaker.Keeper keeper_id
  | Agent_session name, _ -> Keeper_input_speaker.Agent_session name
  | Route_speaker, Slack_turn_admission_laws.Guest -> Keeper_input_speaker.Guest (account ())
  | ( Route_speaker
    , ( Slack_turn_admission_laws.Allowed (_ : Authz_types.User_id.t)
      | Slack_turn_admission_laws.Refused
      | Slack_turn_admission_laws.Zone_unreadable
      | Slack_turn_admission_laws.Links_off
      | Slack_turn_admission_laws.No_environment
      | Slack_turn_admission_laws.Not_slack ) ) ->
    if String.trim channel_user_id <> ""
    then Keeper_input_speaker.External (account ())
    else Keeper_input_speaker.Owner
;;

let person_of_source ~chat_writer (source : Keeper_chat_operation_payload.decoded_source) =
  person_of_parts
    ~chat_writer
    ~sender:(sender_of_source source)
    ~channel:source.channel
    ~channel_user_id:source.channel_user_id
    ~channel_user_name:source.channel_user_name
;;
