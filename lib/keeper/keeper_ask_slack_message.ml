let text = Keeper_ask_prompt.fallback

let interactive ~redaction (ask : Keeper_ask.ask) =
  (* [Slack_ask_choice] puts the question in a [plain_text] section. *)
  Option.bind (Keeper_ask_prompt.single ~redaction ~format:Plain ask) (fun question ->
    let body = question.content ^ "\n\n글로 답하려면 대시보드를 열어 주세요." in
    Slack_ask_choice.blocks ~ask_id:ask.ask_id ~body ~labels:question.labels ~multiple:question.multiple
    |> Option.map (fun blocks -> body, blocks))
;;

type edit =
  channel_id:string -> ts:string -> text:string -> blocks:Yojson.Safe.t list ->
  (unit, Slack_rest_client.error) result

let retire_controls ?edit ?clock ~token ~authorize ~channel_id ~ts ~body ~notice ~on_failure () =
  let section value =
    `Assoc [ "type", `String "section"; "text",
      `Assoc [ "type", `String "plain_text"; "text", `String value; "emoji", `Bool false ] ]
  in
  let update blocks =
    try
      match edit with
      | None ->
        Slack_rest_client.edit_message ~authorize ?clock ~token ~channel_id ~ts ~text:notice ~blocks ()
      | Some send ->
        if authorize () then send ~channel_id ~ts ~text:notice ~blocks
        else Error Slack_rest_client.Delivery_withdrawn
    with exn ->
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      Error (Slack_rest_client.Other "question edit unavailable")
  in
  match update [ section body; section notice ] with
  | Ok () -> true
  | Error error ->
    on_failure ();
    (* An update to the same timestamp is idempotent. Clear the controls
       explicitly, without retrying a refused token or a rate limit. *)
    match error with
    | Delivery_withdrawn | Slack_api { outcome = Applied_nothing; _ } -> false
    | Http_status { code; _ } when code = Slack_rest_client.http_too_many_requests -> false
    | Network _ | Http_status _ | Slack_api { outcome = Refused_request | May_have_applied; _ }
    | Other _ -> Result.is_ok (update [])
;;

let post_args (ask : Keeper_ask.ask) =
  match ask.continuation with
  | Keeper_continuation_channel.Slack { channel_id; thread_ts; _ } ->
      let thread =
        match thread_ts with
        | None -> []
        | Some thread_ts -> [ ("thread_ts", `String thread_ts) ]
      in
      Some
        (`Assoc
          ([ ("surface", `String Keeper_surface_post.slack_label)
           ; ("channel_id", `String channel_id)
           ; ("content", `String (text ask))
           ]
          @ thread))
  | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
  | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
  | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
  | Keeper_continuation_channel.Unrouted _ ->
      None

let outcome_json (execution : Keeper_tool_execution.t) =
  let outcome state fields = `Assoc (("state", `String state) :: fields) in
  let detail = [ ("detail", `String execution.raw_output) ] in
  match execution.disposition with
  | Tool_result.Completed () -> outcome "posted" []
  | Tool_result.Deferred () -> (
      match execution.deferred_kind with
      | Some (Keeper_tool_execution.External_effect_deferred { approval_id = Some approval_id }) ->
          outcome "waiting_for_approval" [ ("approval_id", `String approval_id) ]
      | Some
          ( Keeper_tool_execution.External_effect_deferred { approval_id = None }
          | Keeper_tool_execution.Generic_deferred
          | Keeper_tool_execution.Owned_job_result_wait _ )
      | None ->
          outcome "waiting_for_approval" detail)
  | Tool_result.Failed _ -> (
      match execution.failure_effect_disposition with
      | Tool_result.Proven_pre_effect -> outcome "not_posted" detail
      | Tool_result.Proven_post_effect -> outcome "posted" detail
      | Tool_result.Effect_outcome_unknown -> outcome "unconfirmed" detail)

let same_conversation ~app_team_id ~channel_id ~thread_ts = function
  | Keeper_continuation_channel.Slack route ->
    String.equal route.channel_id channel_id && route.thread_ts = thread_ts
    && (match route.direct_messages_team_id with
        | Some dm_team -> String.equal dm_team app_team_id
        | None -> route.team_id = Some app_team_id)
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Keeper _ | Gate _ | Unrouted _ -> false
;;
