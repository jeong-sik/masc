(* See the interface. *)

module Line = Keeper_slack_guest_inbox_line
module Conversation = Keeper_slack_guest_conversation
module Message = Server_slack_guest_message

let run ~ground ~config { Patchbay_runtime.patch_id; walk; reviewer } (received : Line.received) ~guest
  : Message.patch_run
  =
  match
    Conversation.recent
      ~base_path:config.Workspace.base_path
      received.conversation
      ~max_exchanges:(Env_config_keeper.KeeperSlackGuests.history_exchanges ())
      ~max_bytes:(Env_config_keeper.KeeperSlackGuests.history_bytes ())
  with
  | Error error ->
    { answer = Error ("the conversation was not read: " ^ Conversation.error_to_string error)
    ; stopped_at = None
    }
  | Ok { Conversation.exchanges; stopped_at } ->
    { answer =
        Patchbay_walk_host.reviewed_answer
          ~ground
          ~config
          ~exits:(Patchbay_runtime.walk_exits ~config)
          ~patch_id
          ~walk
          ~reviewer
          ~event_id:(Line.Event_id.to_string received.event_id)
          ~event:(Keeper_slack_guest_walk_parts.event_text ~earlier:exchanges guest)
    ; stopped_at
    }
;;

let find ~ground ~config ~engine_name =
  Patchbay_runtime.guest_walk ~config ~keeper:engine_name
  |> Result.map (Option.map (run ~ground ~config))
;;
