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

let active ~base_path ~keeper =
  let extract (r:Store.row) = match r.input.source with
    | Dialogue d -> Some (Keeper_fork_dialogue.key d.address)
    | Panel _ | Panel_delivery _ | Thought _ -> None in
  let rows = match Keeper_fork_installation.find ~base_path with
    | Some runner -> Store.pending_for (Keeper_fork_runner.store runner) ~keeper
    | None ->
      let directory = Common.masc_dir_from_base_path ~base_path in
      Store.inspect_active ~directory ~keeper
      |> Result.map (function None -> [] | Some state -> state.Store.outstanding) in
  match rows with
  | Error reason ->
    Log.Keeper.warn ~keeper_name:keeper "channel ordering unavailable: %s" (Store.describe reason);
    None
  | Ok rows -> Some (List.filter_map extract rows)
;;

let may_start ~base_path ~keeper =
  let rooms = lazy (active ~base_path ~keeper) in
  fun op ->
    let target = room op in
    let busy = match target with Some _ -> Lazy.force rooms | None -> None in
    Laws.may_claim_turn String.equal target busy
;;

let pending_turn store address =
  let key = Keeper_fork_dialogue.key address in
  match Chat.inspect_pending_inputs ~path:(Chat.path store) with
  | Ok (Some rows) ->
    Ok (List.exists (fun op ->
      Option.exists (Laws.same_conversation String.equal key) (room op)) rows)
  | Ok None -> Error (Chat.Store_unavailable "chat operations disappeared during channel intake")
  | Error _ as error -> error
;;
