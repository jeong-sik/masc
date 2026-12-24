module Channel = Keeper_continuation_channel
module Effect = Keeper_tool_effect
module Laws = Outside_text_laws

type destination =
  | Fixed
  | Delivery of Keeper_surface_post.delivery_target
  | Slack_message of { channel_id : string; message_ts : string }
  | Question of Channel.t

type t = { kind : Laws.effect_kind; destination : destination }

let fixed kind = { kind; destination = Fixed }

let private_destination target =
  match target.destination with
  | Fixed -> None
  | Delivery at -> Some (Keeper_surface_post.delivery_target_to_yojson at)
  | Slack_message { channel_id; message_ts } ->
    Some (`Assoc [ "slack_message", `List [`String channel_id; `String message_ts] ])
  | Question route -> Some (`Assoc [ "question", Channel.to_yojson route ])
;;

let still_applies reviewed current =
  Laws.target_matches (Option.equal Yojson.Safe.equal)
    reviewed.kind (private_destination reviewed)
    (Option.map (fun live -> live.kind, private_destination live) current)
;;

(* A Slack reaction names a message, not its thread. A thread root is its
   own timestamp. For replies require the exact stored message and surface.
   Absent or conflicting evidence cannot establish that a reply is local. *)
let slack_reaction ~base_path ~keeper_name ~continuation ~channel_id ~message_ts =
  match (continuation : Channel.t option) with
  | Some (Slack here) when String.equal channel_id here.channel_id ->
    if Option.equal String.equal here.thread_ts (Some message_ts) then Laws.Answers_here
    else
      let destination (row : Keeper_chat_store.chat_message) =
        match row.surface, row.external_message_id with
        | Some (Surface_ref.Slack item), Some id
          when String.equal message_ts id && String.equal channel_id item.channel_id
               && Option.equal String.equal here.team_id item.team_id ->
          Some (Effect.post_effect ~continuation
            (Keeper_surface_post.To_slack { channel_id; thread_ts = item.thread_ts; blocks = None }))
        | None, _ | Some (Surface_ref.Dashboard _ | Discord _ | Slack _ | Webhook _
                            | Agent | Broadcast | Gate _), _ -> None
      in
      (match Keeper_chat_store.load_result ~base_dir:base_path ~keeper_name with
       | Error _ -> Laws.Posts_elsewhere
       | Ok rows ->
         match List.filter_map destination rows with
         | [] -> Laws.Posts_elsewhere
         | (_ :: _) as evidence ->
           if List.for_all (( = ) Laws.Answers_here) evidence
           then Laws.Answers_here
           else Laws.Posts_elsewhere)
  | None
  | Some (Channel.Slack _ | Dashboard _ | Discord _ | Telegram _ | Imessage _
         | Gate _ | Keeper _ | Unrouted _) -> Laws.Posts_elsewhere
;;

let resolve ~config ~(meta : Keeper_meta_contract.keeper_meta) ~continuation ~descriptor ~args =
  let base_path = config.Workspace.base_path and keeper_name = meta.name in
  let resolve = function
    | Effect.Surface action ->
      (match Keeper_tool_in_process_runtime.surface_target ~config ~meta
               ~continuation_channel:continuation ~args action with
       | Error refusal -> Error refusal.Keeper_tool_execution.raw_output
       | Ok (`Target target) ->
         Ok { kind = Effect.post_effect ~continuation target
            ; destination = Delivery (Keeper_surface_post.delivery_target_of_post_target target) }
       | Ok (`Slack_message (channel_id, message_ts)) ->
         Ok { kind = slack_reaction ~base_path ~keeper_name ~continuation ~channel_id ~message_ts
            ; destination = Slack_message { channel_id; message_ts } })
    | Effect.Question ->
      (match Mcp_tool_runtime_ask.prepare_ask ~base_path ~keeper_name
               ~continuation_channel:continuation args with
       | Error detail -> Error detail
       | Ok (_, asked) ->
         Ok { kind = Effect.ask_effect ~continuation ~asked; destination = Question asked })
  in
  Effect.with_destination ~fixed:(fun kind -> Ok (fixed kind)) ~resolve descriptor args
;;
