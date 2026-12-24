let interactive ~redaction (ask : Keeper_ask.ask) =
  match ask.discord_origin with
  | Some (Triggered_by opener) when Keeper_ask_interaction.operator ~keeper_name:ask.keeper_name ->
    Option.bind (Keeper_ask_prompt.single ~redaction ~format:Markdown ask) (fun q ->
      Discord_question.make ~ask_id:ask.ask_id ~opener ~body:q.content
        ~multiple:q.multiple ~free_text:q.free_text ~labels:q.labels)
  | Some (Triggered_by _ | Not_triggered) | None -> None
;;

let post_args (ask : Keeper_ask.ask) =
  match ask.continuation with
  | Keeper_continuation_channel.Discord { channel_id; reply_to_message_id; _ } ->
      let reply =
        match reply_to_message_id with
        | None -> []
        | Some message_id -> [ ("reply_to_message_id", `String message_id) ]
      in
      Some
        (`Assoc
          ([ ("surface", `String Keeper_surface_post.discord_label)
           ; ("channel_id", `String channel_id)
           ; ("content", `String (Keeper_ask_prompt.fallback ask))
           ]
          @ reply))
  | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Slack _
  | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
  | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
  | Keeper_continuation_channel.Unrouted _ ->
      None

let outcome_json = Keeper_ask_slack_message.outcome_json
