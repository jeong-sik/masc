module Request = Gate_connector_binding_request

type bind_error =
  | Bind_invalid of string
  | Bind_keeper_unreadable of string
  | Bind_unknown_keeper of string
  | Bind_failed of string

type unbind_error =
  | Unbind_invalid of string
  | Unbind_not_found
  | Unbind_owner_changed
  | Unbind_failed of string

(* Every connector's unbind reports a missing row and a changed owner with
   these two strings (Channel_gate_connector.S, Channel_gate_discord_state,
   Channel_gate_slack_state). This is the one place that reads them. *)
let unbind_error_of_detail = function
  | "binding not found" -> Unbind_not_found
  | "binding changed" -> Unbind_owner_changed
  | detail -> Unbind_failed detail

(* The shared channel row, Discord's channel or server row with its stance,
   or Slack's row for a workspace's direct messages. *)
let bind_row (module C : Channel_gate_connector.S) (request : Request.bind) ~actor_name =
  let keeper_name = request.keeper_name in
  match request.target with
  | Request.Shared_channel channel_id -> C.bind ~channel_id ~keeper_name ~actor_name
  | Request.Discord_row { target; stance } ->
    Channel_gate_discord_state.bind_target ~target ~keeper_name ~stance ~actor_name
  | Request.Slack_direct_messages { team_id } ->
    Channel_gate_slack_state.bind_direct_messages ~team_id ~keeper_name ~actor_name
;;

let unbind_row (module C : Channel_gate_connector.S) (request : Request.unbind) ~actor_name =
  match request.subject, request.expected_keeper_name with
  | Request.Shared_channel_id channel_id, None -> C.unbind ~channel_id ~actor_name
  | Request.Shared_channel_id channel_id, Some expected_keeper_name ->
    C.unbind_if_keeper ~channel_id ~expected_keeper_name ~actor_name
  | Request.Discord_target target, expected_keeper_name ->
    Channel_gate_discord_state.unbind_target ?expected_keeper_name ~target ~actor_name ()
  | Request.Slack_direct_messages_team team_id, expected_keeper_name ->
    Channel_gate_slack_state.unbind_direct_messages
      ?expected_keeper_name
      ~team_id
      ~actor_name
      ()
;;

let bind ~config ~actor_name (module C : Channel_gate_connector.S) json =
  match Request.parse_bind ~connector_id:C.connector_id json with
  | Error message -> Error (Bind_invalid message)
  | Ok request ->
    (match Keeper_status_detail.keeper_exists_config ~config request.keeper_name with
     | Error detail -> Error (Bind_keeper_unreadable detail)
     | Ok false -> Error (Bind_unknown_keeper request.keeper_name)
     | Ok true ->
       bind_row (module C) request ~actor_name
       |> Result.map_error (fun detail -> Bind_failed detail))
;;

let unbind ~actor_name (module C : Channel_gate_connector.S) json =
  match Request.parse_unbind ~connector_id:C.connector_id json with
  | Error message -> Error (Unbind_invalid message)
  | Ok request ->
    unbind_row (module C) request ~actor_name |> Result.map_error unbind_error_of_detail
;;
