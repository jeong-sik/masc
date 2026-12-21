(* A render fails only when a template and its call disagree about variables.
   As in Keeper_unified_prompt, the failure is placed in the text rather than
   dropped, so a broken line does not read as an absent condition. *)
let render_fragment key vars =
  match Prompt_registry.render_prompt_template key vars with
  | Ok text -> text
  | Error detail -> key ^ ": " ^ detail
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

let render ~origin_channel =
  match origin_channel with
  | None -> render_fragment Prompt_names.keeper_context_wake_reply_delivery_operator_view []
  | Some channel ->
    let origin = Keeper_continuation_channel.describe channel in
    (match origin_post_surface channel with
     | Some surface ->
       String.concat "\n\n"
         (render_fragment Prompt_names.keeper_context_wake_reply_delivery_posts_to_origin
            [ "origin", origin; "surface", surface ]
          :: origin_drawing channel)
     | None ->
       render_fragment Prompt_names.keeper_context_wake_reply_delivery_names_origin
         [ "origin", origin ])
;;
