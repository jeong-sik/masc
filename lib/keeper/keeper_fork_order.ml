module Store = Keeper_fork_store
module Laws = Keeper_fork_laws
module Chat = Keeper_chat_operation_store
module Channel = Keeper_continuation_channel

let room (operation:Keeper_chat_operation.t) =
  match Keeper_chat_operation_payload.source_of_json operation.source with
  | Error _ -> None (* Other producers. The executor validates the original input. *)
  | Ok source ->
    match source.continuation_channel with
    | Channel.Slack {team_id=Some team; channel_id; thread_ts=Some root;
                     direct_messages_team_id=None;_} ->
      Some (Laws.SlackThread (team,channel_id,root))
    | Discord {guild_id=Some guild;channel_id;_} ->
      Some (Laws.DiscordChannel (guild,channel_id))
    | Discord _ | Slack _ | Unrouted _ | Gate _ | Keeper _ | Dashboard _
    | Imessage _ | Telegram _ -> None
;;

let lifetime (m:Keeper_meta_contract.keeper_meta) =
  Keeper_id.Trace_id.to_string m.runtime.trace_id, Option.map Keeper_id.Uid.to_string m.keeper_id
;;

let lifetime_changed a b = Option.map lifetime a <> Option.map lifetime b

let active ~base_path ~keeper ~meta ~unavailable =
  let lifetime = Option.map lifetime meta in
  let extract (r:Store.row) = match r.input.source with
    | Dialogue d ->
      let same = Option.for_all (fun (trace,uid) -> Keeper_fork.owned ~trace ~uid r.input) lifetime in
      if Laws.room_predecessor same r.phase then Some (Keeper_fork_dialogue.key d.address) else None
    | Panel _ | Panel_delivery _ | Thought _ -> None in
  let rows = match Keeper_fork_installation.find ~base_path with
    | Some runner -> Store.pending_for (Keeper_fork_runner.store runner) ~keeper
    | None ->
      let directory = Common.masc_dir_from_base_path ~base_path in
      Store.inspect_active ~directory ~keeper
      |> Result.map (function None -> [] | Some state -> state.Store.outstanding) in
  match rows with
  | Error reason ->
    unavailable ();
    Log.Keeper.warn ~keeper_name:keeper "channel ordering unavailable: %s" (Store.describe reason);
    None
  | Ok rows -> Some (List.filter_map extract rows)
;;

let may_start ~base_path ~keeper ~meta ~unavailable =
  let rooms = lazy (active ~base_path ~keeper ~meta ~unavailable) in
  fun op ->
    let target = room op in
    let busy = match target with Some _ -> Lazy.force rooms | None -> None in
    Laws.may_claim_turn String.equal target busy
;;

let in_room address rows =
  let key = Keeper_fork_dialogue.key address in
  List.exists (fun op -> Option.exists (Laws.same_conversation String.equal key) (room op)) rows
;;

let waiting_in_room ~path address =
  match Chat.inspect_pending_inputs ~path with
  | Ok (Some rows) -> Ok (in_room address rows)
  | Ok None -> Ok false
  | Error _ as error -> error
;;

let pending_turn store address =
  match Chat.inspect_pending_inputs ~path:(Chat.path store) with
  | Ok (Some rows) -> Ok (in_room address rows)
  | Ok None -> Error (Chat.Store_unavailable "chat operations disappeared during channel intake")
  | Error _ as error -> error
;;
