(** Keeper_chat_discord — Discord delivery adapter for keeper chat events.

    While a run is live, one draft message shows the open provider response
    and the tool trail ({!Keeper_chat_reply_draft}). Edits are paced at
    [transport.connector_preview_interval_sec] and respect Retry-After. At
    [Run_finished] the draft becomes the turn's answer from Reply_details, or
    is deleted when the turn left no answer here. Tool activity stays on
    Discord's native typing surface and never creates standalone messages. *)

type error = Discord_rest_client.error

let pp_error = Discord_rest_client.pp_error

let edit_message ?clock ~token ~channel_id ~message_id ~content () =
  match Discord_rest_client.edit_message
          ?clock ~token ~channel_id ~message_id ~content ()
  with
  | Ok () -> Ok ()
  | Error err ->
      let err_str = Format.asprintf "%a" Discord_rest_client.pp_error err in
      Log.Keeper.warn
        "keeper_chat_discord: edit_message failed (msg=%s): %s"
        message_id err_str;
      Error err

let adapter_loop ~clock ~token ~channel_id ~parent_channel_id ~guild_id ~base_path ~keeper_name
    ?reply_to_message_id ~events ?base_url ?release_reply
    ?on_upload ?on_visible_reply ?(on_send_result = fun _ -> ()) () =
  let installed () =
    Discord_rest_client.permission (Channel_gate_discord_state.current_installation ~base_path ~token) in
  let authorize () =
    Result.bind (Channel_gate_discord_state.check_recipient ~base_path ~keeper_name
      ~channel_id ~parent_channel_id ~guild_id) installed
  in
  Keeper_chat_discord_turn.run ~authorize ?reply_to_message_id ~events
    ~post_message:(fun ~reply_to_message_id ~nonce ~content ->
      Discord_rest_client.send_message ~clock ~token ~channel_id ~content
        ?reply_to_message_id ~nonce ())
    ~edit_message:(fun ~message_id ~content ->
      edit_message ~clock ~token ~channel_id ~message_id ~content ())
    ~delete_message:(fun ~message_id ->
      (* The bot takes back its own message even from a channel that now
         belongs to another Keeper. *)
      Discord_rest_client.if_authorized ~authorize:installed (fun () ->
        Discord_rest_client.delete_message ~clock ~token ~channel_id ~message_id ()))
    ~send_message:(fun ~reply_to_message_id ~content ->
      Discord_rest_client.send_message ~clock ~token ~channel_id ?reply_to_message_id ~content ()
      |> Result.map ignore)
    ~send_embed:(fun ~reply_to_message_id embed ->
      Discord_rest_client.send_embed_message ~clock ~token ~channel_id ~content:""
        ?reply_to_message_id ~embeds:[embed] ()
      |> Result.map (fun _ -> ()))
    ~destination:{ Keeper_chat_discord_media.base_path; keeper_name }
    ~prepare_files:(fun ~reply_to_message_id ~files ->
      let open Result.Syntax in
      let+ document = Discord_rest_client.prepare_files ~channel_id ?reply_to_message_id ~files () in
      fun () -> Discord_rest_client.post_prepared_files ~clock ~token document)
    ~show_activity:(fun () ->
      Discord_rest_client.trigger_typing ~clock ~token ~channel_id ())
    ~clock ?base_url ?release_reply ?on_upload ?on_visible_reply ~on_send_result ()
