open Keeper_connector_post_replay

(* The receipt and the conversation row use the same destination observed
   before dispatch. The bot's guild list and past chat rows cannot establish
   where a different channel belongs. *)
type discord_post_destination =
  { guild_id : string option
  ; parent_channel_id : string option
  ; thread_id : string option
  ; conversation_id : string option
  ; current : Discord_rest_client.authorization
  }

let discord_post_destination ~base_path ~keeper_name ~continuation_channel ~channel_id =
  let conversation guild_id =
    Some (Keeper_discord_conversation.id ~guild_id ~channel_id)
  in
  match continuation_channel with
  | Some (Keeper_continuation_channel.Discord route)
    when String.equal channel_id route.channel_id ->
    { guild_id = route.guild_id
    ; parent_channel_id = route.parent_channel_id
    ; thread_id = route.thread_id
    ; conversation_id = conversation route.guild_id
    ; current = Keeper_surface_channel.discord_recipient ~base_path ~keeper_name ~continuation_channel ~channel_id
    }
  | Some (Discord _ | Slack _ | Dashboard _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _)
  | None ->
    let lookup () =
      Channel_gate_discord_state.check_post_location ~base_path ~keeper_name ~channel_id
    in
    let destination = lookup () in
    let current () =
      let open Result.Syntax in
      let* original = destination in
      let* current = lookup () in
      Discord_rest_client.permission (original = current)
    in
    match Result.to_option destination with
    | Some { guild_id = Some _ as guild_id; parent_channel_id } ->
      { guild_id
      ; parent_channel_id
      ; thread_id = Option.map (fun _ -> channel_id) parent_channel_id
      ; conversation_id = conversation guild_id
      ; current
      }
    | Some { guild_id = None; _ } | None ->
      (* A binding without a recorded guild can authorize a post but
         cannot prove that this is a direct message. *)
      { guild_id = None; parent_channel_id = None; thread_id = None
      ; conversation_id = None; current }
;;

let sent_file ~name ~title ~media_type ~bytes =
  Keeper_chat_review.File { name = Some name; title; media_type; bytes; stand_in = None }
;;

type discord_delivery =
  | Ordinary of string * Channel_gate_discord_state.post_attachments option
  | Presentation of
      Discord_document.t
      * Discord_rest_client.document
      * (Agent_core_sha256.t * Discord_rest_client.upload) list

let prepare_discord_delivery ~base_path ~channel_id ~reply_to_message_id
    ~content ~files replay =
  let open Result.Syntax in
  match replay with
  | Replay_discord_post { document = Some document; _ } ->
    let* request, uploads = Keeper_discord_post_files.prepare_document
      ~base_path ~channel_id ?reply_to_message_id ~files document in
    Ok (Presentation (document, request, uploads))
  | Replay_discord_post { document = None; mention_user_ids; approved; _ } ->
    let* attachments = Keeper_discord_post_files.prepare ~approved ~base_path files in
    let text, attachments = Keeper_discord_post_files.with_figures ?reply_to_message_id ~mention_user_ids ~content attachments in
    Ok (Ordinary (text, attachments))
  | Replay_discord_ask_post _ -> Ok (Ordinary (content, None))
  | Replay_slack_post _ | Replay_native_post _ -> Error "not a Discord post"
;;

(* The text is read as it was written: a table or a figure in it can go out
   as a picture. The text of a presentation leaves out its controls, so the
   authored layout goes along and a button's label is read too. A file behind
   a spoiler goes along as well: everybody in the channel can open it. *)
let release_discord_delivery ~release_post in_hand ~content ~mention_user_ids delivery =
  let file upload =
    sent_file ~name:(Discord_rest_client.upload_filename upload) ~title:None
      ~media_type:(Discord_rest_client.upload_media_type upload)
      ~bytes:(Discord_rest_client.upload_byte_size upload)
  in
  match delivery with
  | Ordinary (_, attachments) ->
    Keeper_surface_answer_cable.release_text ~release_post in_hand
      ~text:(Discord_components.with_mentions ~user_ids:mention_user_ids content)
      ~parts:
        (List.map file
           (Option.fold ~none:[] ~some:Keeper_discord_post_files.sent_files attachments))
  | Presentation (document, _, uploads) ->
    Keeper_surface_answer_cable.release_text ~release_post in_hand ~text:content
      ~parts:
        (List.map (fun node -> Keeper_chat_review.Layout node)
           (Discord_document.authored document)
         @ List.map (fun (_, upload) -> file upload) uploads)
;;
