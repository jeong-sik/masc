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
  let module Laws = Slack_turn_admission_laws in
  let named = String.trim channel_user_id <> "" in
  let account =
    { Keeper_input_speaker.channel =
        (let ch = String.trim channel in
         if ch = "" then "gate" else ch)
    ; user_id = (if named then Some channel_user_id else None)
    ; user_name =
        (let name = String.trim channel_user_name in
         if name = "" then None else Some name)
    }
  in
  let from =
    match sender with
    | Sender_keeper keeper_id -> Laws.Sent_by_keeper keeper_id
    | Agent_session name -> Laws.Sent_by_session name
    | Route_speaker -> Laws.Sent_by_route (account, named)
  in
  match Laws.spoken_by_of from (chat_writer : Keeper_chat_writer.t) with
  | Laws.By_keeper keeper_id -> Keeper_input_speaker.Keeper keeper_id
  | Laws.By_session name -> Keeper_input_speaker.Agent_session name
  | Laws.By_guest account -> Keeper_input_speaker.Guest account
  | Laws.By_owner_account account -> Keeper_input_speaker.Owner_account account
  | Laws.By_account account -> Keeper_input_speaker.External account
  | Laws.By_owner -> Keeper_input_speaker.Owner
;;

let person_of_source ~chat_writer (source : Keeper_chat_operation_payload.decoded_source) =
  person_of_parts
    ~chat_writer
    ~sender:(sender_of_source source)
    ~channel:source.channel
    ~channel_user_id:source.channel_user_id
    ~channel_user_name:source.channel_user_name
;;
