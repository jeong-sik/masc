(* A render fails only when a template and its call disagree about variables.
   As in Keeper_unified_prompt, the failure is placed in the text rather than
   dropped, so a broken line does not read as an absent condition. *)
let render_fragment key vars =
  match Prompt_registry.render_prompt_template key vars with
  | Ok text -> text
  | Error detail -> key ^ ": " ^ detail
;;

type origin =
  | Takes_posts of Keeper_continuation_channel.t
  | Takes_no_posts of Keeper_continuation_channel.t

let origin ~keeper_name channel =
  match Keeper_chat_writer.takes_posts ~keeper_name (Some channel) with
  | Ok (_ : Keeper_chat_writer.t) -> Takes_posts channel
  | Error (_ : Keeper_chat_writer.no_posts) -> Takes_no_posts channel
;;

(* The surface keeper_surface_post names to answer where the work came from.
   Discord and Slack take the channel from the continuation when channel_id is
   omitted; Telegram and iMessage post only to the originating conversation.
   A dashboard origin is the operator view itself, and a Gate or Keeper route
   is not a keeper_surface_post surface. *)
let origin_post_surface (channel : Keeper_continuation_channel.t) =
  match channel with
  | Keeper_continuation_channel.Discord _ | Keeper_continuation_channel.Slack _
  | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _ ->
    Some (Keeper_continuation_channel.kind_label channel)
  | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Gate _
  | Keeper_continuation_channel.Keeper _ | Keeper_continuation_channel.Unrouted _ -> None
;;

(* A wake can post to its origin. Its instructions must not imply that the
   operator-view response itself goes to the channel. *)
let origin_drawing (channel : Keeper_continuation_channel.t) =
  match channel with
  | Keeper_continuation_channel.Slack _ ->
    [ render_fragment Prompt_names.keeper_context_wake_slack_drawing [] ]
  | Keeper_continuation_channel.Discord _ ->
    [ render_fragment Prompt_names.keeper_context_discord_drawing [] ]
  | Keeper_continuation_channel.Telegram _
  | Keeper_continuation_channel.Imessage _ | Keeper_continuation_channel.Dashboard _
  | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
  | Keeper_continuation_channel.Unrouted _ -> []
;;

let names_origin channel =
  render_fragment Prompt_names.keeper_context_wake_reply_delivery_names_origin
    [ "origin", Keeper_continuation_channel.describe channel ]
;;

let render ~origin_channel =
  match origin_channel with
  | None -> render_fragment Prompt_names.keeper_context_wake_reply_delivery_operator_view []
  | Some (Takes_no_posts channel) -> names_origin channel
  | Some (Takes_posts channel) ->
    (match origin_post_surface channel with
     | Some surface ->
       String.concat "\n\n"
         (render_fragment Prompt_names.keeper_context_wake_reply_delivery_posts_to_origin
            [ "origin", Keeper_continuation_channel.describe channel; "surface", surface ]
          :: origin_drawing channel)
     | None -> names_origin channel)
;;
