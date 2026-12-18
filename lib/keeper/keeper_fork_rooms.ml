module C = Keeper_continuation_channel
module Store = Keeper_chat_operation_store
module Names = Keeper_connector_names

type room =
  { workspace : string
  ; workspace_name : string option
  ; channel : string
  ; channel_name : string option
  }

type t = { slack : room list; discord : room list; unreadable : int }

type connector = Slack | Discord

type address = { connector : connector; workspace : string; channel : string }

(* The same coordinates the gateways give a fork address: the Slack team and
   channel, or the Discord server and the channel the message was in. A Slack
   group DM or App Home message has a channel continuation, so it passes here
   though it never forks (see the .mli). *)
let address : C.t -> address option = function
  | C.Slack { team_id = Some workspace; channel_id; direct_messages_team_id = None; _ } ->
    Some { connector = Slack; workspace; channel = channel_id }
  | C.Slack { team_id = None; _ } | C.Slack { direct_messages_team_id = Some _; _ } -> None
  | C.Discord { guild_id = Some workspace; channel_id; _ } ->
    Some { connector = Discord; workspace; channel = channel_id }
  | C.Discord { guild_id = None; _ } -> None
  | C.Dashboard _ | C.Telegram _ | C.Imessage _ | C.Gate _ | C.Keeper _ | C.Unrouted _ -> None
;;

let equal_connector a b =
  match a, b with
  | Slack, Slack | Discord, Discord -> true
  | Slack, Discord | Discord, Slack -> false
;;

let same a b =
  equal_connector a.connector b.connector
  && String.equal a.workspace b.workspace && String.equal a.channel b.channel
;;

let room ~base_path ~connector ~workspace ~channel =
  let recall scope id = Names.recall ~base_dir:base_path ~connector ~scope ~id in
  { workspace; workspace_name = recall Names.Server workspace
  ; channel; channel_name = recall Names.Channel channel }
;;

let read ~base_path ~keeper =
  let path =
    Store.path_for_keeper ~keepers_runtime_dir:(Common.keepers_runtime_dir_of_base ~base_path)
      ~keeper_name:(Keeper_id.Keeper_name.to_string keeper) in
  match Store.inspect_durable_records ~path with
  | Error error -> Error (Store.error_to_string error)
  | Ok Store.Missing_durable_store -> Ok { slack = []; discord = []; unreadable = 0 }
  | Ok (Store.Stored_durable_records { chat_operations; _ }) ->
    (* Operations come oldest first. *)
    let addresses, unreadable =
      List.fold_left (fun (addresses, unreadable) (operation : Keeper_chat_operation.t) ->
          match Keeper_chat_operation_payload.source_of_json operation.source with
          | Error _ -> addresses, unreadable + 1
          | Ok source ->
            (match address source.continuation_channel with
             | Some found when not (List.exists (same found) addresses) -> found :: addresses, unreadable
             | Some _ | None -> addresses, unreadable))
        ([], 0) (List.rev chat_operations) in
    let addresses = List.rev addresses in
    let rooms connector name =
      List.filter_map (fun found ->
          if equal_connector found.connector connector
          then Some (room ~base_path ~connector:name ~workspace:found.workspace ~channel:found.channel)
          else None) addresses in
    let slack = rooms Slack Channel_gate_slack_state.channel in
    let discord = rooms Discord Channel_gate_discord_state.channel in
    Ok { slack; discord; unreadable }
;;
